// WQIndex.m
// Container and recursive file index for WQFileBrowser (GPL-3.0).
// The index powers the global search screen and the PC debug API. It only
// reads paths the app has already shown to be reachable; writes still go
// through the same sandbox-extension primitive as the browser.

#import "WQIndex.h"
#import "AppNames.h"
#import "WQCore.h"
#import "WQUtils.h"

static const NSUInteger kWQMaxIndexedFiles = 500000;
static const NSUInteger kWQMaxIndexDepth = 32;
static const unsigned long long kWQMaxContentSearchBytes = 1024ull * 1024ull;

@interface WQContainerInfo ()
@property (nonatomic, copy, readwrite) NSString *path;
@property (nonatomic, copy, readwrite) NSString *kind;
@property (nonatomic, copy, readwrite) NSString *identifier;
@property (nonatomic, copy, readwrite) NSString *title;
@property (nonatomic, copy, readwrite) NSArray<NSString *> *keywords;
@end

@implementation WQContainerInfo
- (instancetype)initWithPath:(NSString *)path
                        kind:(NSString *)kind
                  identifier:(NSString *)identifier
                       title:(NSString *)title
                    keywords:(NSArray<NSString *> *)keywords {
    self = [super init];
    if (self) {
        _path = [path copy];
        _kind = [kind copy];
        _identifier = [identifier copy];
        _title = [title copy];
        _keywords = [keywords copy] ?: @[];
    }
    return self;
}
@end

@interface WQFileEntry ()
@property (nonatomic, copy, readwrite) NSString *path;
@property (nonatomic, copy, readwrite) NSString *name;
@property (nonatomic, copy, readwrite) NSString *containerPath;
@property (nonatomic, copy, readwrite) NSString *containerTitle;
@property (nonatomic, assign, readwrite) BOOL isDirectory;
@property (nonatomic, assign, readwrite) BOOL isSymlink;
@property (nonatomic, assign, readwrite) BOOL isUnknown;
@property (nonatomic, assign, readwrite) unsigned long long size;
@property (nonatomic, strong, readwrite, nullable) NSDate *modificationDate;
@end

@implementation WQFileEntry
- (instancetype)initWithPath:(NSString *)path
                        name:(NSString *)name
               containerPath:(NSString *)containerPath
              containerTitle:(NSString *)containerTitle
                 isDirectory:(BOOL)isDirectory
                   isSymlink:(BOOL)isSymlink
                   isUnknown:(BOOL)isUnknown
                        size:(unsigned long long)size
            modificationDate:(NSDate *)modificationDate {
    self = [super init];
    if (self) {
        _path = [path copy];
        _name = [name copy];
        _containerPath = [containerPath copy];
        _containerTitle = [containerTitle copy];
        _isDirectory = isDirectory;
        _isSymlink = isSymlink;
        _isUnknown = isUnknown;
        _size = size;
        _modificationDate = modificationDate;
    }
    return self;
}
@end

@interface WQIndex ()
@property (nonatomic, strong) NSArray<WQContainerInfo *> *containerCache;
@property (nonatomic, strong) NSArray<WQFileEntry *> *fileCache;
@property (nonatomic, assign) BOOL containerBuilt;
@property (nonatomic, assign) BOOL fileBuilt;
@property (nonatomic, assign) BOOL fileTruncated;
@end

@implementation WQIndex

+ (instancetype)shared {
    static WQIndex *shared = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[WQIndex alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _containerCache = @[];
        _fileCache = @[];
    }
    return self;
}

- (BOOL)hasContainerIndex {
    @synchronized (self) {
        return self.containerBuilt;
    }
}

- (BOOL)hasFileIndex {
    @synchronized (self) {
        return self.fileBuilt;
    }
}

- (BOOL)fileIndexTruncated {
    @synchronized (self) {
        return self.fileTruncated;
    }
}

- (NSUInteger)containerCount {
    @synchronized (self) {
        return self.containerCache.count;
    }
}

- (NSUInteger)fileCount {
    @synchronized (self) {
        return self.fileCache.count;
    }
}

- (void)invalidate {
    @synchronized (self) {
        self.containerCache = @[];
        self.fileCache = @[];
        self.containerBuilt = NO;
        self.fileBuilt = NO;
        self.fileTruncated = NO;
    }
}

#pragma mark - Container index

static NSArray<NSDictionary<NSString *, id> *> *WQContainerCategories(void) {
    static NSArray *categories = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        categories = @[
            @{@"kind": @"appdata", @"parent": @"/private/var/mobile/Containers/Data/Application", @"direct": @NO, @"label": @"App 数据容器"},
            @{@"kind": @"appgroup", @"parent": @"/private/var/mobile/Containers/Shared/AppGroup", @"direct": @YES, @"label": @"App Group 容器"},
            @{@"kind": @"systemdata", @"parent": @"/private/var/containers/Data/System", @"direct": @YES, @"label": @"System 数据容器"},
            @{@"kind": @"systemgroup", @"parent": @"/private/var/containers/Shared/SystemGroup", @"direct": @NO, @"label": @"System Group 容器"},
            @{@"kind": @"internaldaemon", @"parent": @"/private/var/mobile/Containers/Data/InternalDaemon", @"direct": @NO, @"label": @"内部 daemon 容器"},
            @{@"kind": @"pluginkit", @"parent": @"/private/var/mobile/Containers/Data/PluginKitPlugin", @"direct": @NO, @"label": @"PlugInKit 容器"},
        ];
    });
    return categories;
}

static NSString *WQKindLabel(NSString *kind) {
    NSDictionary<NSString *, NSString *> *labels = @{
        @"appdata": @"App 数据容器",
        @"appgroup": @"App Group 容器",
        @"systemdata": @"System 数据容器",
        @"systemgroup": @"System Group 容器",
        @"internaldaemon": @"内部 daemon 容器",
        @"pluginkit": @"PlugInKit 容器",
        @"myfiles": @"我的文件",
        @"myappgroup": @"我的 App Group",
        @"myappdata": @"我的 App 数据容器",
    };
    return labels[kind] ?: kind;
}

- (WQContainerInfo *)ownContainerWithPath:(NSString *)path
                                     kind:(NSString *)kind
                                identifier:(NSString *)identifier
                                     title:(NSString *)title {
    NSMutableArray<NSString *> *keywords = nil;
    NSArray<NSString *> *fromNames = WQSearchKeywordsForContainer(path, identifier);
    keywords = [fromNames mutableCopy] ?: [NSMutableArray array];
    for (NSString *extra in @[title, identifier ?: @"", path, WQKindLabel(kind)]) {
        if (extra.length > 0 && ![keywords containsObject:extra]) [keywords addObject:extra];
    }
    return [[WQContainerInfo alloc] initWithPath:path
                                            kind:kind
                                      identifier:identifier ?: @""
                                           title:title
                                        keywords:keywords];
}

- (NSArray<WQContainerInfo *> *)buildContainers {
    NSMutableArray<WQContainerInfo *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    // The app's own Documents and App Group are reachable without an extension
    // and are useful search roots too.
    NSArray<NSString *> *documents = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documentsPath = WQCanonicalPath(documents.firstObject ?: @"");
    if (documentsPath.length > 0) {
        WQContainerInfo *own = [self ownContainerWithPath:documentsPath kind:@"myfiles" identifier:@"" title:@"我的文件"];
        [result addObject:own];
        [seen addObject:documentsPath];
    }
    NSString *group = WQAccessibleGroup();
    if (group.length > 0) {
        NSURL *groupURL = [[NSFileManager defaultManager]
            containerURLForSecurityApplicationGroupIdentifier:group];
        NSString *groupPath = WQCanonicalPath(groupURL.path ?: @"");
        if (groupPath.length > 0) {
            WQContainerInfo *own = [self ownContainerWithPath:groupPath kind:@"myappgroup" identifier:group title:@"我的 App Group"];
            [result addObject:own];
            [seen addObject:groupPath];
        }
    }

    // The app's own data container (Library/tmp as well as Documents) is also
    // reachable. Files already seen under My Files are deduplicated later.
    NSString *ownDataPath = WQCanonicalPath(NSHomeDirectory());
    if (ownDataPath.length > 0 && ![seen containsObject:ownDataPath]) {
        NSString *ownBundleID = [[NSBundle mainBundle] bundleIdentifier] ?: @"";
        WQContainerInfo *own = [self ownContainerWithPath:ownDataPath
                                                     kind:@"myappdata"
                                               identifier:ownBundleID
                                                    title:@"我的 App 数据容器"];
        [result addObject:own];
        [seen addObject:ownDataPath];
    }

    for (NSDictionary<NSString *, id> *category in WQContainerCategories()) {
        NSString *parent = category[@"parent"];
        BOOL direct = [category[@"direct"] boolValue];
        NSString *kind = category[@"kind"];
        NSError *scanError = nil;
        NSArray<NSDictionary<NSString *, NSString *> *> *found = WQScanContainers(parent, direct, &scanError);
        if (!found) {
            WQDebugLog(@"index: scan %@ failed: %@", parent, scanError.localizedDescription ?: @"unknown");
            continue;
        }
        for (NSDictionary<NSString *, NSString *> *item in found) {
            NSString *path = WQCanonicalPath(item[@"path"] ?: @"");
            if (path.length == 0 || [seen containsObject:path]) continue;
            if (WQPathIsInOwnSandbox(path)) continue;
            [seen addObject:path];

            NSString *identifier = item[@"identifier"] ?: @"";
            if (identifier.length == 0) identifier = WQContainerIdentifierForPath(path) ?: @"";
            NSString *title = WQDisplayNameForPath(path, identifier);
            if (title.length == 0) title = identifier.length > 0 ? identifier : path.lastPathComponent;

            NSMutableArray<NSString *> *keywords = nil;
            NSArray<NSString *> *fromNames = WQSearchKeywordsForContainer(path, identifier);
            keywords = [fromNames mutableCopy] ?: [NSMutableArray array];
            for (NSString *extra in @[title, identifier, path, WQKindLabel(kind)]) {
                if (extra.length > 0 && ![keywords containsObject:extra]) [keywords addObject:extra];
            }

            WQContainerInfo *info = [[WQContainerInfo alloc] initWithPath:path
                                                                    kind:kind
                                                              identifier:identifier
                                                                   title:title
                                                                keywords:keywords];
            [result addObject:info];
        }
    }

    [result sortUsingComparator:^NSComparisonResult(WQContainerInfo *a, WQContainerInfo *b) {
        NSComparisonResult r = [a.title localizedCaseInsensitiveCompare:b.title];
        if (r != NSOrderedSame) return r;
        return [a.path localizedCaseInsensitiveCompare:b.path];
    }];
    WQDebugLog(@"index: %lu containers", (unsigned long)result.count);
    return result;
}

- (NSArray<WQContainerInfo *> *)containers {
    @synchronized (self) {
        if (!self.containerBuilt) {
            self.containerCache = [self buildContainers];
            self.containerBuilt = YES;
        }
        return self.containerCache;
    }
}

- (void)refreshAliases {
    @synchronized (self) {
        if (!self.containerBuilt || self.containerCache.count == 0) return;

        NSMutableArray<WQContainerInfo *> *updated = [NSMutableArray arrayWithCapacity:self.containerCache.count];
        NSMutableDictionary<NSString *, WQContainerInfo *> *byPath = [NSMutableDictionary dictionaryWithCapacity:self.containerCache.count];
        for (WQContainerInfo *info in self.containerCache) {
            BOOL ownContainer = [info.kind hasPrefix:@"my"];
            NSString *title = ownContainer ? info.title : WQDisplayNameForPath(info.path, info.identifier);
            if (title.length == 0) {
                title = info.identifier.length > 0 ? info.identifier : info.path.lastPathComponent;
            }
            NSMutableArray<NSString *> *keywords = nil;
            NSArray<NSString *> *fromNames = WQSearchKeywordsForContainer(info.path, info.identifier);
            keywords = [fromNames mutableCopy] ?: [NSMutableArray array];
            for (NSString *extra in @[title, info.identifier ?: @"", info.path, WQKindLabel(info.kind)]) {
                if (extra.length > 0 && ![keywords containsObject:extra]) [keywords addObject:extra];
            }
            WQContainerInfo *replacement = [[WQContainerInfo alloc] initWithPath:info.path
                                                                           kind:info.kind
                                                                     identifier:info.identifier
                                                                          title:title
                                                                       keywords:keywords];
            [updated addObject:replacement];
            byPath[info.path] = replacement;
        }
        [updated sortUsingComparator:^NSComparisonResult(WQContainerInfo *a, WQContainerInfo *b) {
            NSComparisonResult r = [a.title localizedCaseInsensitiveCompare:b.title];
            if (r != NSOrderedSame) return r;
            return [a.path localizedCaseInsensitiveCompare:b.path];
        }];
        self.containerCache = updated;

        if (self.fileBuilt && self.fileCache.count > 0) {
            NSMutableArray<WQFileEntry *> *files = [NSMutableArray arrayWithCapacity:self.fileCache.count];
            for (WQFileEntry *entry in self.fileCache) {
                WQContainerInfo *info = byPath[entry.containerPath];
                NSString *title = info.title.length > 0 ? info.title : entry.containerTitle;
                if ([title isEqualToString:entry.containerTitle]) {
                    [files addObject:entry];
                    continue;
                }
                WQFileEntry *replacement = [[WQFileEntry alloc] initWithPath:entry.path
                                                                        name:entry.name
                                                               containerPath:entry.containerPath
                                                              containerTitle:title
                                                                 isDirectory:entry.isDirectory
                                                                   isSymlink:entry.isSymlink
                                                                   isUnknown:entry.isUnknown
                                                                        size:entry.size
                                                            modificationDate:entry.modificationDate];
                [files addObject:replacement];
            }
            self.fileCache = files;
        }
        WQDebugLog(@"index: refreshed aliases for %lu containers", (unsigned long)updated.count);
    }
}

#pragma mark - File index

- (void)indexContainer:(WQContainerInfo *)container
              intoArray:(NSMutableArray<WQFileEntry *> *)result
                    seen:(NSMutableSet<NSString *> *)seen
                  budget:(NSUInteger *)budget {
    if (*budget == 0) return;

    int64_t handle = -1;
    BOOL own = WQPathIsInOwnSandbox(container.path);
    if (!own) {
        NSError *error = nil;
        handle = WQAcquireAccess(container.path, &error);
        if (handle < 0) {
            WQDebugLog(@"index: cannot open %@ (%@): %@", container.title, container.path,
                       error.localizedDescription ?: @"acquire failed");
            return;
        }
    }

    NSMutableArray<NSDictionary *> *stack = [NSMutableArray arrayWithObject:@{
        @"path": container.path,
        @"depth": @(0),
    }];

    while (stack.count > 0 && *budget > 0) {
        @autoreleasepool {
            NSDictionary *frame = stack.lastObject;
            [stack removeLastObject];
            NSString *dirPath = frame[@"path"];
            NSUInteger depth = [frame[@"depth"] unsignedIntegerValue];

            NSError *listError = nil;
            NSArray<NSDictionary<NSString *, id> *> *entries = WQListDirectory(dirPath, &listError);
            if (!entries) {
                WQDebugLog(@"index: list failed %@: %@", dirPath, listError.localizedDescription ?: @"unknown");
                continue;
            }

            for (NSDictionary<NSString *, id> *item in entries) {
                if (*budget == 0) break;
                NSString *path = item[@"path"];
                if (path.length == 0 || [seen containsObject:path]) continue;
                [seen addObject:path];

                BOOL isDir = [item[@"isDirectory"] boolValue];
                BOOL isLink = [item[@"isSymlink"] boolValue];
                BOOL isUnknown = [item[@"isUnknown"] boolValue];
                NSDate *date = item[@"modificationDate"];
                unsigned long long size = [item[@"size"] unsignedLongLongValue];

                WQFileEntry *entry = [[WQFileEntry alloc] initWithPath:path
                                                                  name:item[@"name"] ?: path.lastPathComponent
                                                         containerPath:container.path
                                                        containerTitle:container.title
                                                           isDirectory:isDir
                                                             isSymlink:isLink
                                                             isUnknown:isUnknown
                                                                  size:size
                                                      modificationDate:date];
                [result addObject:entry];
                (*budget)--;

                if (isDir && !isLink && depth < kWQMaxIndexDepth) {
                    [stack addObject:@{@"path": path, @"depth": @(depth + 1)}];
                }
            }
        }
    }

    if (handle >= 0) WQReleaseAccess(handle);
}

static NSInteger WQKindPriority(NSString *kind) {
    // User-facing data first. If the global budget is ever exhausted, the app
    // data / App Group / system containers are all represented before the many
    // PlugInKit extension containers.
    NSDictionary<NSString *, NSNumber *> *priorities = @{
        @"myfiles": @0,
        @"myappdata": @1,
        @"myappgroup": @2,
        @"appdata": @3,
        @"appgroup": @4,
        @"systemgroup": @5,
        @"internaldaemon": @6,
        @"systemdata": @7,
        @"pluginkit": @8,
    };
    return priorities[kind].integerValue;
}

- (NSArray<WQFileEntry *> *)buildFiles {
    NSArray<WQContainerInfo *> *containers = [self containers];
    NSArray<WQContainerInfo *> *ordered = [containers sortedArrayUsingComparator:^NSComparisonResult(WQContainerInfo *a, WQContainerInfo *b) {
        NSInteger pa = WQKindPriority(a.kind);
        NSInteger pb = WQKindPriority(b.kind);
        if (pa != pb) return pa < pb ? NSOrderedAscending : NSOrderedDescending;
        NSComparisonResult r = [a.title localizedCaseInsensitiveCompare:b.title];
        if (r != NSOrderedSame) return r;
        return [a.path localizedCaseInsensitiveCompare:b.path];
    }];
    NSMutableArray<WQFileEntry *> *result = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    NSUInteger budget = kWQMaxIndexedFiles;
    NSUInteger total = ordered.count;

    for (NSUInteger i = 0; i < ordered.count; i++) {
        if (budget == 0) break;
        @autoreleasepool {
            [self indexContainer:ordered[i] intoArray:result seen:seen budget:&budget];
        }
        void (^progress)(NSUInteger, NSUInteger, NSUInteger) = self.buildProgress;
        if (progress) progress(i + 1, total, result.count);
    }

    // Final callback, including the case of an empty container list.
    void (^progress)(NSUInteger, NSUInteger, NSUInteger) = self.buildProgress;
    if (progress && total == 0) progress(0, 0, result.count);

    self.fileTruncated = (budget == 0);
    if (budget == 0) {
        WQDebugLog(@"index: truncated at %lu files (budget exhausted)", (unsigned long)result.count);
    } else {
        WQDebugLog(@"index: %lu files across %lu containers", (unsigned long)result.count, (unsigned long)total);
    }
    return result;
}

- (NSArray<WQFileEntry *> *)files {
    @synchronized (self) {
        if (!self.fileBuilt) {
            self.fileCache = [self buildFiles];
            self.fileBuilt = YES;
        }
        return self.fileCache;
    }
}

#pragma mark - Search

static NSArray<NSString *> *WQQueryTokens(NSString *query) {
    if (query.length == 0) return @[];
    NSCharacterSet *separators = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    for (NSString *part in [query componentsSeparatedByCharactersInSet:separators]) {
        if (part.length > 0) [tokens addObject:part];
    }
    return tokens;
}

static BOOL WQTextMatchesTokens(NSString *text, NSArray<NSString *> *tokens) {
    if (text.length == 0) return tokens.count == 0;
    for (NSString *token in tokens) {
        if ([text rangeOfString:token options:NSCaseInsensitiveSearch].location == NSNotFound) {
            return NO;
        }
    }
    return YES;
}

- (NSArray<WQContainerInfo *> *)searchContainers:(NSString *)query {
    NSArray<WQContainerInfo *> *all = [self containers];
    NSArray<NSString *> *tokens = WQQueryTokens(query);
    if (tokens.count == 0) return all;
    NSMutableArray<WQContainerInfo *> *matches = [NSMutableArray array];
    for (WQContainerInfo *info in all) {
        NSMutableArray<NSString *> *parts = [info.keywords mutableCopy] ?: [NSMutableArray array];
        for (NSString *extra in @[info.title, info.identifier, info.path, WQKindLabel(info.kind)]) {
            if (extra.length > 0) [parts addObject:extra];
        }
        if (WQTextMatchesTokens([parts componentsJoinedByString:@"\n"], tokens)) {
            [matches addObject:info];
        }
    }
    return matches;
}

- (int64_t)handleForContainerPath:(NSString *)containerPath
                            cache:(NSMutableDictionary<NSString *, NSNumber *> *)cache {
    NSNumber *cached = cache[containerPath];
    if (cached) return cached.longLongValue;
    if (WQPathIsInOwnSandbox(containerPath)) {
        cache[containerPath] = @(-1);
        return -1;
    }
    int64_t handle = WQAcquireAccess(containerPath, NULL);
    cache[containerPath] = @(handle);
    return handle;
}

- (NSArray<WQFileEntry *> *)searchFiles:(NSString *)query
                                content:(BOOL)content
                                  limit:(NSUInteger)limit {
    NSArray<WQFileEntry *> *all = [self files];
    NSArray<NSString *> *tokens = WQQueryTokens(query);
    if (tokens.count == 0) {
        if (limit == 0 || all.count <= limit) return all;
        return [all subarrayWithRange:NSMakeRange(0, limit)];
    }

    // Cache the searchable text of each container (title, id, aliases, etc.).
    NSMutableDictionary<NSString *, NSString *> *containerTexts = [NSMutableDictionary dictionary];
    for (WQContainerInfo *info in [self containers]) {
        NSMutableArray<NSString *> *parts = [info.keywords mutableCopy] ?: [NSMutableArray array];
        for (NSString *extra in @[info.title, info.identifier, info.path, WQKindLabel(info.kind)]) {
            if (extra.length > 0) [parts addObject:extra];
        }
        containerTexts[info.path] = [parts componentsJoinedByString:@"\n"];
    }

    NSMutableArray<WQFileEntry *> *matches = [NSMutableArray array];
    NSMutableDictionary<NSString *, NSNumber *> *handles = [NSMutableDictionary dictionary];

    for (WQFileEntry *entry in all) {
        if (limit > 0 && matches.count >= limit) break;

        NSString *containerText = containerTexts[entry.containerPath] ?: entry.containerTitle ?: @"";
        NSString *pathText = [@[entry.path ?: @"", entry.name ?: @"", entry.containerTitle ?: @"", entry.containerPath ?: @"", containerText]
            componentsJoinedByString:@"\n"];
        BOOL matched = WQTextMatchesTokens(pathText, tokens);

        if (!matched && content && !entry.isDirectory && !entry.isSymlink &&
            (entry.size == 0 || entry.size <= kWQMaxContentSearchBytes)) {
            int64_t handle = [self handleForContainerPath:entry.containerPath cache:handles];
            if (handle >= 0 || WQPathIsInOwnSandbox(entry.containerPath)) {
                NSString *text = nil;
                BOOL isText = NO;
                BOOL truncated = NO;
                NSError *readError = nil;
                if (WQReadTextFile(entry.path, &text, &isText, &truncated, &readError) && isText && text.length > 0) {
                    matched = WQTextMatchesTokens(text, tokens);
                }
            }
        }

        if (matched) [matches addObject:entry];
    }

    for (NSString *containerPath in handles) {
        int64_t handle = [handles[containerPath] longLongValue];
        if (handle >= 0) WQReleaseAccess(handle);
    }
    return matches;
}

@end
