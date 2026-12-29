// WQFileBrowser display names, built-in names, search keywords and user aliases.
//
// Attribution and license:
//   * The LaunchServices lookup is retained from the original AppNames helper,
//     informed by Regitela's AppNames (ichitaso, GPL-3.0).
//   * Built-in Apple app/service names and keywords live in WQKnownNames.m and
//     are adapted from WQFiles' wq_builtin_names() (Copyright (C) 2026 Taj C
//     (forcequit), GPL-3.0).
//   * This file is part of WQFileBrowser (GPL-3.0); see LICENSE.
//
// Resolution summary:
//   identifier: user alias (exact) -> LaunchServices (exact) -> built-in
//               (exact). For `group.`/`systemgroup.` identifiers: user alias /
//               LaunchServices / built-in for the stripped suffix and its
//               known parents, formatted as "<Name> (Group)". For other
//               identifiers: longest known dot-delimited parent, so extension
//               and iLoader instance ids (com.tencent.xin.ShareExtension,
//               com.iosaresearch.wqfilebrowser.534NAW8TFA) resolve through
//               their app; bare top-level components are never matched.
//   path:       canonical path alias -> identifier resolution (uses the
//               identifier argument, or the container xattr when it is empty).
//   aliases:    Documents/container-aliases.json, a UTF-8 JSON object mapping
//               bundle/group ID or canonical absolute container path -> display
//               name. An empty value removes a key; WQSetUserAliases merges by
//               default and overwrites when replace is YES.

#import "AppNames.h"
#import "WQCore.h"
#import "WQKnownNames.h"

#import <dispatch/dispatch.h>

#pragma mark - Shared helpers

static NSString *WQTrimmedNonEmptyString(id value) {
    if (![value isKindOfClass:[NSString class]]) return nil;
    NSString *trimmed = [(NSString *)value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return trimmed.length > 0 ? trimmed : nil;
}

#pragma mark - LaunchServices (best effort)

// Private LaunchServices classes are resolved at runtime so the app links only
// public frameworks and degrades to the built-in table when LS is unavailable
// (iOS 27.x fails with OSStatus -54).
@interface NSObject (WQPrivateLaunchServices)
+ (id)defaultWorkspace;
- (NSArray *)allApplications;
- (NSArray *)allInstalledApplications;
+ (id)applicationProxyForIdentifier:(NSString *)identifier;
- (instancetype)initWithBundleIdentifier:(NSString *)bundleIdentifier
                        allowPlaceholder:(BOOL)allowPlaceholder
                                   error:(NSError **)error;
- (NSString *)applicationIdentifier;
- (NSString *)bundleIdentifier;
- (NSString *)localizedName;
- (NSURL *)bundleURL;
- (NSURL *)URL;
@end

static NSDictionary<NSString *, NSString *> *gWorkspaceAppNames = nil;
static NSMutableDictionary<NSString *, id> *gLSProbeCache = nil;
static NSObject *gLSLock = nil;
static NSUInteger gLSProbeFailures = 0;
static BOOL gLSProbesDisabled = NO;
// On releases where LaunchServices is broken, workspace enumeration is empty
// and per-app probes fail too; stop probing after this many consecutive misses
// so container scans do not pay for a doomed XPC round-trip per identifier.
static const NSUInteger kWQMaxFailedLSProbes = 16;

static NSObject *WQLaunchServicesLock(void) {
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [[NSObject alloc] init];
    });
    return lock;
}

static NSString *WQNameFromBundleURL(NSURL *bundleURL) {
    if (![bundleURL isKindOfClass:[NSURL class]]) return nil;
    NSString *bundlePath = bundleURL.path;
    if (bundlePath.length == 0) return nil;
    NSString *infoPath = [bundlePath stringByAppendingPathComponent:@"Info.plist"];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:infoPath];
    if (![info isKindOfClass:[NSDictionary class]]) return nil;
    NSString *name = WQTrimmedNonEmptyString(info[@"CFBundleDisplayName"]);
    if (name.length == 0) {
        name = WQTrimmedNonEmptyString(info[@"CFBundleName"]);
    }
    return name;
}

static void WQBuildLaunchServicesMap(void) {
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];

    @try {
        id workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
        id workspace = nil;
        if (workspaceClass && [workspaceClass respondsToSelector:@selector(defaultWorkspace)]) {
            workspace = [workspaceClass defaultWorkspace];
        }

        id applications = nil;
        if (workspace) {
            if ([workspace respondsToSelector:@selector(allApplications)]) {
                applications = [workspace allApplications];
            }
            if (![applications isKindOfClass:[NSArray class]] || [(NSArray *)applications count] == 0) {
                if ([workspace respondsToSelector:@selector(allInstalledApplications)]) {
                    applications = [workspace allInstalledApplications];
                }
            }
        }

        if ([applications isKindOfClass:[NSArray class]]) {
            for (id proxy in (NSArray *)applications) {
                NSString *bundleID = nil;
                if ([proxy respondsToSelector:@selector(applicationIdentifier)]) {
                    bundleID = WQTrimmedNonEmptyString([proxy applicationIdentifier]);
                }
                if (bundleID.length == 0 && [proxy respondsToSelector:@selector(bundleIdentifier)]) {
                    bundleID = WQTrimmedNonEmptyString([proxy bundleIdentifier]);
                }
                NSString *name = nil;
                if ([proxy respondsToSelector:@selector(localizedName)]) {
                    name = WQTrimmedNonEmptyString([proxy localizedName]);
                }
                if (bundleID.length > 0 && name.length > 0) {
                    map[bundleID] = name;
                }
            }
        }
    } @catch (id exception) {
        // A private API that throws must never take the app down; keep whatever
        // was collected so far and let the built-in table fill the gaps.
        (void)exception;
    }

    gWorkspaceAppNames = [map copy];
    NSLog(@"[WQFileBrowser] LaunchServices app display names: %lu",
          (unsigned long)gWorkspaceAppNames.count);
}

static void WQEnsureLaunchServicesLoaded(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        gLSProbeCache = [NSMutableDictionary dictionary];
        WQBuildLaunchServicesMap();
    });
}

// Per-identifier LaunchServices probe (LSApplicationRecord, then
// LSApplicationProxy + Info.plist). Bounded and exception-safe; results,
// including misses, are cached for the process lifetime.
static NSString *WQLaunchServicesProbeName(NSString *identifier) {
    NSString *name = nil;
    @try {
        id recordClass = NSClassFromString(@"LSApplicationRecord");
        if (recordClass &&
            [recordClass respondsToSelector:@selector(instancesRespondToSelector:)] &&
            [recordClass instancesRespondToSelector:@selector(initWithBundleIdentifier:allowPlaceholder:error:)]) {
            NSError *recordError = nil;
            id record = [[recordClass alloc] initWithBundleIdentifier:identifier
                                                     allowPlaceholder:NO
                                                                error:&recordError];
            if (record) {
                if ([record respondsToSelector:@selector(localizedName)]) {
                    name = WQTrimmedNonEmptyString([record localizedName]);
                }
                if (name.length == 0 && [record respondsToSelector:@selector(URL)]) {
                    name = WQNameFromBundleURL([record URL]);
                }
            }
        }

        if (name.length == 0) {
            id proxyClass = NSClassFromString(@"LSApplicationProxy");
            if (proxyClass && [proxyClass respondsToSelector:@selector(applicationProxyForIdentifier:)]) {
                id proxy = [proxyClass applicationProxyForIdentifier:identifier];
                if (proxy) {
                    if ([proxy respondsToSelector:@selector(localizedName)]) {
                        name = WQTrimmedNonEmptyString([proxy localizedName]);
                    }
                    if (name.length == 0 && [proxy respondsToSelector:@selector(bundleURL)]) {
                        name = WQNameFromBundleURL([proxy bundleURL]);
                    }
                }
            }
        }
    } @catch (id exception) {
        (void)exception;
        name = nil;
    }
    return name;
}

// Returns the LaunchServices name only; user aliases and built-in names are
// handled by the caller. Group identifiers are not applications, so they are
// never probed (the caller resolves their stripped suffix instead).
static NSString *WQLaunchServicesNameForIdentifier(NSString *identifier) {
    if (identifier.length == 0) return nil;
    WQEnsureLaunchServicesLoaded();

    NSString *name = WQTrimmedNonEmptyString(gWorkspaceAppNames[identifier]);
    if (name.length > 0) return name;

    if (WQStripGroupIdentifierPrefix(identifier) != nil) return nil;

    NSObject *lock = WQLaunchServicesLock();
    id cached = nil;
    BOOL probesDisabled = NO;
    @synchronized (lock) {
        cached = gLSProbeCache[identifier];
        probesDisabled = gLSProbesDisabled;
    }
    if (cached != nil) {
        return [cached isKindOfClass:[NSString class]] ? (NSString *)cached : nil;
    }
    if (probesDisabled) return nil;

    name = WQLaunchServicesProbeName(identifier);
    NSString *result = name.length > 0 ? name : nil;

    @synchronized (lock) {
        if (result.length > 0) {
            gLSProbeCache[identifier] = result;
            gLSProbeFailures = 0;
        } else {
            gLSProbeCache[identifier] = [NSNull null];
            if (!gLSProbesDisabled) {
                gLSProbeFailures += 1;
                if (gWorkspaceAppNames.count == 0 && gLSProbeFailures >= kWQMaxFailedLSProbes) {
                    gLSProbesDisabled = YES;
                    NSLog(@"[WQFileBrowser] LaunchServices unavailable; using built-in names");
                }
            }
        }
    }
    return result;
}

// Resolves an identifier through its dot-delimited parents, longest first,
// never matching bare top-level components ("com", "apple", ...). At each
// parent level a user alias wins over a LaunchServices name, which wins over
// the built-in exact name. Used so extension/instance ids such as
// com.tencent.xin.ShareExtension or com.iosaresearch.wqfilebrowser.534NAW8TFA
// resolve through their app. Returns nil when no parent yields a value.
static NSString *WQResolveParentIdentifier(NSString *identifier,
                                           NSDictionary<NSString *, NSString *> *aliases) {
    if (identifier.length == 0) return nil;
    NSString *candidate = identifier;
    while (candidate.length > 0) {
        NSRange dot = [candidate rangeOfString:@"." options:NSBackwardsSearch];
        if (dot.location == NSNotFound || dot.location == 0) break;
        candidate = [candidate substringToIndex:dot.location];
        if ([candidate rangeOfString:@"."].location == NSNotFound) break;

        NSString *alias = WQTrimmedNonEmptyString(aliases[candidate]);
        if (alias.length > 0) return alias;
        NSString *name = WQTrimmedNonEmptyString(gWorkspaceAppNames[candidate]);
        if (name.length > 0) return name;
        name = WQKnownExactNameForIdentifier(candidate);
        if (name.length > 0) return name;
    }
    return nil;
}

static NSString *WQGroupDisplayName(NSString *base) {
    if (base.length == 0) return nil;
    if ([base hasSuffix:@"(Group)"] || [base hasSuffix:@"（Group）"]) return base;
    return [base stringByAppendingString:@" (Group)"];
}

#pragma mark - User aliases

static NSString *const WQNamesErrorDomain = @"WQFileBrowserAppNames";
static const NSInteger kWQNamesErrorInvalidArgument = 1;
static const NSInteger kWQNamesErrorReadFailed = 2;
static const NSInteger kWQNamesErrorCorruptFile = 3;
static const NSInteger kWQNamesErrorWriteFailed = 4;

static NSError *WQNamesError(NSInteger code, NSString *message, NSError *underlying) {
    NSMutableDictionary<NSString *, id> *info = [NSMutableDictionary dictionary];
    info[NSLocalizedDescriptionKey] = message ?: @"别名操作失败";
    if (underlying) info[NSUnderlyingErrorKey] = underlying;
    return [NSError errorWithDomain:WQNamesErrorDomain code:code userInfo:[info copy]];
}

static NSObject *WQAliasLock(void) {
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [[NSObject alloc] init];
    });
    return lock;
}

static NSString *WQAliasFileDirectory(void) {
    NSArray<NSString *> *paths = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documents = paths.firstObject;
    if (documents.length == 0) {
        documents = [NSHomeDirectory() stringByAppendingPathComponent:@"Documents"];
    }
    return documents;
}

static NSString *WQAliasFilePath(void) {
    return [WQAliasFileDirectory() stringByAppendingPathComponent:@"container-aliases.json"];
}

// File identity used to decide whether the cached alias table is still valid.
// Atomic writes replace the inode, and the modification date carries sub-second
// precision, so mtime + size + inode catches both in-place and atomic edits.
typedef struct {
    BOOL valid;
    unsigned long long size;
    unsigned long long fileNumber;
    NSTimeInterval modificationTime;
} WQAliasSignature;

static WQAliasSignature WQAliasSignatureForFile(NSString *path) {
    WQAliasSignature signature = { NO, 0, 0, 0 };
    NSDictionary<NSFileAttributeKey, id> *attributes =
        [[NSFileManager defaultManager] attributesOfItemAtPath:path error:NULL];
    if (![attributes isKindOfClass:[NSDictionary class]]) return signature;

    signature.valid = YES;
    id size = attributes[NSFileSize];
    if ([size isKindOfClass:[NSNumber class]]) {
        signature.size = [(NSNumber *)size unsignedLongLongValue];
    }
    id fileNumber = attributes[NSFileSystemFileNumber];
    if ([fileNumber isKindOfClass:[NSNumber class]]) {
        signature.fileNumber = [(NSNumber *)fileNumber unsignedLongLongValue];
    }
    id date = attributes[NSFileModificationDate];
    if ([date isKindOfClass:[NSDate class]]) {
        signature.modificationTime = [(NSDate *)date timeIntervalSinceReferenceDate];
    }
    return signature;
}

static BOOL WQAliasSignaturesEqual(WQAliasSignature a, WQAliasSignature b) {
    if (a.valid != b.valid) return NO;
    if (!a.valid) return YES;
    return a.size == b.size && a.fileNumber == b.fileNumber && a.modificationTime == b.modificationTime;
}

static NSDictionary<NSString *, NSString *> *gAliasCache = nil;
static WQAliasSignature gAliasSignature = { NO, 0, 0, 0 };

// Reads and validates the alias JSON. Missing file -> empty dictionary.
// Returns nil and sets *outError on I/O or JSON errors. Non-string or empty
// entries are skipped so a hand-edited file never breaks name resolution.
static NSDictionary<NSString *, NSString *> *WQReadAliasFile(NSString *path,
                                                             NSError * _Nullable * _Nullable outError) {
    if (outError) *outError = nil;
    NSFileManager *manager = [NSFileManager defaultManager];
    if (![manager fileExistsAtPath:path]) return @{};

    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path options:0 error:&readError];
    if (!data) {
        if (outError) *outError = WQNamesError(kWQNamesErrorReadFailed, @"无法读取别名文件。", readError);
        return nil;
    }
    if (data.length == 0) return @{};

    NSError *jsonError = nil;
    id root = [NSJSONSerialization JSONObjectWithData:data options:0 error:&jsonError];
    if (![root isKindOfClass:[NSDictionary class]]) {
        if (outError) *outError = WQNamesError(kWQNamesErrorCorruptFile, @"别名文件不是有效的 JSON 对象。", jsonError);
        return nil;
    }

    NSMutableDictionary<NSString *, NSString *> *result = [NSMutableDictionary dictionary];
    [(NSDictionary *)root enumerateKeysAndObjectsUsingBlock:^(id key, id value, BOOL *stop) {
        (void)stop;
        NSString *cleanKey = WQTrimmedNonEmptyString(key);
        NSString *cleanValue = WQTrimmedNonEmptyString(value);
        if (cleanKey.length > 0 && cleanValue.length > 0) {
            result[cleanKey] = cleanValue;
        }
    }];
    return [result copy];
}

NSDictionary<NSString *, NSString *> *WQUserAliases(void) {
    NSObject *lock = WQAliasLock();
    @synchronized (lock) {
        NSString *path = WQAliasFilePath();
        WQAliasSignature signature = WQAliasSignatureForFile(path);
        if (gAliasCache == nil || !WQAliasSignaturesEqual(signature, gAliasSignature)) {
            NSError *readError = nil;
            NSDictionary<NSString *, NSString *> *fresh = WQReadAliasFile(path, &readError);
            if (fresh) {
                gAliasCache = fresh;
                gAliasSignature = signature;
            } else {
                if (readError) {
                    NSLog(@"[WQFileBrowser] user aliases unreadable: %@", readError.localizedDescription);
                }
                gAliasCache = @{};
                if (readError && readError.code == kWQNamesErrorCorruptFile) {
                    // Cache the failure for this file version; a fix changes mtime/inode.
                    gAliasSignature = signature;
                } else {
                    // I/O failure: retry on the next call instead of trusting the empty cache.
                    gAliasSignature = (WQAliasSignature){ NO, 0, 0, 0 };
                }
            }
        }
        return [gAliasCache copy] ?: @{};
    }
}

BOOL WQSetUserAliases(NSDictionary<NSString *, NSString *> *aliases,
                      BOOL replace,
                      NSError * _Nullable * _Nullable error) {
    if (error) *error = nil;
    NSDictionary<NSString *, NSString *> *incoming = aliases ?: @{};
    if (![incoming isKindOfClass:[NSDictionary class]]) {
        if (error) *error = WQNamesError(kWQNamesErrorInvalidArgument, @"别名必须是字典。", nil);
        return NO;
    }

    // Validate and normalize the incoming batch before touching the file so a
    // bad entry can never leave a half-applied table behind.
    NSMutableDictionary<NSString *, NSString *> *updates = [NSMutableDictionary dictionaryWithCapacity:incoming.count];
    for (id rawKey in incoming) {
        id rawValue = [incoming objectForKey:rawKey];
        if (![rawKey isKindOfClass:[NSString class]] || ![rawValue isKindOfClass:[NSString class]]) {
            if (error) *error = WQNamesError(kWQNamesErrorInvalidArgument, @"别名的键和值都必须是字符串。", nil);
            return NO;
        }
        NSString *key = WQTrimmedNonEmptyString(rawKey);
        if (key.length == 0) {
            if (error) *error = WQNamesError(kWQNamesErrorInvalidArgument, @"别名不能使用空键。", nil);
            return NO;
        }
        NSString *value = WQTrimmedNonEmptyString(rawValue);
        // An empty value is a removal tombstone.
        updates[key] = value ?: @"";
    }

    // Path-like keys are canonicalized so an alias set for /var/... matches the
    // /private/var/... paths reported by the index.
    NSMutableDictionary<NSString *, NSString *> *normalized = [NSMutableDictionary dictionaryWithCapacity:updates.count];
    for (NSString *key in updates) {
        NSString *normalizedKey = [key hasPrefix:@"/"] ? WQCanonicalPath(key) : key;
        if (normalizedKey.length == 0) normalizedKey = key;
        normalized[normalizedKey] = updates[key];
    }

    if (!replace && normalized.count == 0) {
        // Nothing to merge; leave the file untouched.
        return YES;
    }

    NSObject *lock = WQAliasLock();
    @synchronized (lock) {
        NSString *path = WQAliasFilePath();
        NSMutableDictionary<NSString *, NSString *> *merged = [NSMutableDictionary dictionary];

        if (!replace) {
            NSError *readError = nil;
            NSDictionary<NSString *, NSString *> *existing = WQReadAliasFile(path, &readError);
            if (!existing) {
                if (error) *error = readError;
                return NO;
            }
            // Normalize keys from an externally edited file before merging, so
            // removing a /var/... alias also removes a previously stored
            // /private/var/... entry.
            for (NSString *key in existing) {
                NSString *normalizedKey = [key hasPrefix:@"/"] ? WQCanonicalPath(key) : key;
                if (normalizedKey.length == 0) normalizedKey = key;
                merged[normalizedKey] = existing[key];
            }
        }

        for (NSString *key in normalized) {
            NSString *value = normalized[key];
            if (value.length == 0) {
                [merged removeObjectForKey:key];
            } else {
                merged[key] = value;
            }
        }

        NSError *directoryError = nil;
        NSString *directory = WQAliasFileDirectory();
        if (![[NSFileManager defaultManager] createDirectoryAtPath:directory
                                       withIntermediateDirectories:YES
                                                        attributes:nil
                                                             error:&directoryError]) {
            if (error) {
                *error = WQNamesError(kWQNamesErrorWriteFailed,
                                      [NSString stringWithFormat:@"无法创建 Documents 目录：%@",
                                       directoryError.localizedDescription ?: @"未知错误"],
                                      directoryError);
            }
            return NO;
        }

        NSError *jsonError = nil;
        NSData *data = [NSJSONSerialization dataWithJSONObject:merged
                                                       options:(NSJSONWritingPrettyPrinted |
                                                                NSJSONWritingSortedKeys |
                                                                NSJSONWritingWithoutEscapingSlashes)
                                                         error:&jsonError];
        if (!data) {
            if (error) {
                *error = WQNamesError(kWQNamesErrorWriteFailed,
                                      [NSString stringWithFormat:@"无法序列化别名：%@",
                                       jsonError.localizedDescription ?: @"未知错误"],
                                      jsonError);
            }
            return NO;
        }

        NSError *writeError = nil;
        if (![data writeToFile:path options:NSDataWritingAtomic error:&writeError]) {
            if (error) {
                *error = WQNamesError(kWQNamesErrorWriteFailed,
                                      [NSString stringWithFormat:@"无法写入别名文件：%@",
                                       writeError.localizedDescription ?: @"未知错误"],
                                      writeError);
            }
            return NO;
        }

        // Publish the new table immediately; WQUserAliases returns this copy
        // until the file signature changes again.
        gAliasCache = [merged copy];
        WQAliasSignature signature = WQAliasSignatureForFile(path);
        if (signature.valid) {
            gAliasSignature = signature;
        } else {
            gAliasSignature = (WQAliasSignature){ NO, 0, 0, 0 };
        }
        return YES;
    }
}

#pragma mark - Display names

NSString *WQDisplayNameForIdentifier(NSString *identifier) {
    NSString *key = WQTrimmedNonEmptyString(identifier);
    if (key.length == 0) return nil;

    // 1. Exact user alias wins over everything.
    NSDictionary<NSString *, NSString *> *aliases = WQUserAliases();
    NSString *alias = WQTrimmedNonEmptyString(aliases[key]);
    if (alias.length > 0) return alias;

    WQEnsureLaunchServicesLoaded();

    // 2. Exact LaunchServices name.
    NSString *name = WQLaunchServicesNameForIdentifier(key);
    if (name.length > 0) return name;

    NSString *suffix = WQStripGroupIdentifierPrefix(key);
    if (suffix == nil) {
        // 3. Exact built-in name. Known exact ids win over any parent fallback.
        name = WQKnownExactNameForIdentifier(key);
        if (name.length > 0) return name;

        // 4. Parent fallback for other identifiers: PluginKit / extension ids
        //    (com.tencent.xin.ShareExtension) and iLoader instance ids
        //    (com.iosaresearch.wqfilebrowser.534NAW8TFA). At each parent level a
        //    user alias wins over LaunchServices, which wins over the built-in
        //    name; known exact ids already won above and bare components such as
        //    "com" or "apple" are never matched.
        return WQResolveParentIdentifier(key, aliases);
    }

    // 5. group./systemgroup. identifier: resolve through the stripped suffix,
    //    preferring a user alias, then LaunchServices, then the built-in table.
    //    All non-user-alias group titles carry a " (Group)" suffix so they are
    //    distinguishable from app data containers with the same name.
    NSString *current = key;
    while ((suffix = WQStripGroupIdentifierPrefix(current)) != nil) {
        // 5a. Exact user alias for the suffix.
        alias = WQTrimmedNonEmptyString(aliases[suffix]);
        if (alias.length > 0) return WQGroupDisplayName(alias);

        // 5b. Exact LaunchServices name for the suffix.
        name = WQLaunchServicesNameForIdentifier(suffix);
        if (name.length > 0) return WQGroupDisplayName(name);

        // 5c. Exact built-in name: a group-specific entry first, then the
        //     suffix itself. These win over less specific parent fallbacks.
        name = WQKnownExactNameForIdentifier(current);
        if (name.length > 0) return WQGroupDisplayName(name);
        name = WQKnownExactNameForIdentifier(suffix);
        if (name.length > 0) return WQGroupDisplayName(name);

        // 5d. Parent fallbacks for the suffix (user alias > LaunchServices >
        //     built-in at each dot level, longest parent first, never bare).
        name = WQResolveParentIdentifier(suffix, aliases);
        if (name.length > 0) return WQGroupDisplayName(name);

        current = suffix;
    }
    return nil;
}

// Exact path alias lookup. The table is keyed by canonical paths, but aliases
// written by other tools may use /var/... or a trailing slash, so path-like
// keys are canonicalized for comparison as well.
static NSString *WQPathAliasFromMap(NSDictionary<NSString *, NSString *> *aliases,
                                    NSString *canonicalPath,
                                    NSString *rawPath) {
    if (aliases.count == 0 || canonicalPath.length == 0) return nil;

    NSString *alias = WQTrimmedNonEmptyString(aliases[canonicalPath]);
    if (alias.length > 0) return alias;

    if (rawPath.length > 0 && ![rawPath isEqualToString:canonicalPath]) {
        alias = WQTrimmedNonEmptyString(aliases[rawPath]);
        if (alias.length > 0) return alias;
        NSString *rawCanonical = WQCanonicalPath(rawPath);
        if (rawCanonical.length > 0 && ![rawCanonical isEqualToString:canonicalPath]) {
            alias = WQTrimmedNonEmptyString(aliases[rawCanonical]);
            if (alias.length > 0) return alias;
        }
    }

    for (NSString *key in aliases) {
        if (![key hasPrefix:@"/"]) continue;
        if ([WQCanonicalPath(key) isEqualToString:canonicalPath]) {
            alias = WQTrimmedNonEmptyString(aliases[key]);
            if (alias.length > 0) return alias;
        }
    }
    return nil;
}

NSString *WQDisplayNameForPath(NSString *path, NSString *identifier) {
    if (path.length == 0) return nil;
    NSString *canonical = WQCanonicalPath(path);
    if (canonical.length == 0) canonical = path;

    // 1. Exact path-specific user alias.
    NSDictionary<NSString *, NSString *> *aliases = WQUserAliases();
    NSString *alias = WQPathAliasFromMap(aliases, canonical, path);
    if (alias.length > 0) return alias;

    // 2. Identifier alias / LaunchServices / built-in name. When the caller
    //    has no identifier, read it from the container xattrs once and reuse
    //    it for the alias lookup as well.
    NSString *ident = WQTrimmedNonEmptyString(identifier);
    if (ident.length == 0) {
        ident = WQTrimmedNonEmptyString(WQContainerIdentifierForPath(canonical));
    }
    if (ident.length > 0) {
        NSString *name = WQDisplayNameForIdentifier(ident);
        if (name.length > 0) return name;
    }
    return nil;
}

#pragma mark - Search keywords

static void WQAddKeyword(NSMutableArray<NSString *> *keywords,
                         NSMutableSet<NSString *> *seen,
                         id value) {
    NSString *keyword = WQTrimmedNonEmptyString(value);
    if (keyword.length == 0) return;
    if ([seen containsObject:keyword]) return;
    [seen addObject:keyword];
    [keywords addObject:keyword];
}

// Adds the dot-delimited parents of `identifier` to `keys` (never the
// identifier itself and never bare top-level components like "com"/"apple").
// Mirrors the parent fallback in WQDisplayNameForIdentifier().
static void WQAddParentIdentifierKeys(NSMutableSet<NSString *> *keys, NSString *identifier) {
    NSString *candidate = identifier;
    while (candidate.length > 0) {
        NSRange dot = [candidate rangeOfString:@"." options:NSBackwardsSearch];
        if (dot.location == NSNotFound || dot.location == 0) break;
        candidate = [candidate substringToIndex:dot.location];
        if ([candidate rangeOfString:@"."].location == NSNotFound) break;
        [keys addObject:candidate];
    }
}

NSArray<NSString *> *WQSearchKeywordsForContainer(NSString *path, NSString *identifier) {
    NSString *rawPath = path.length > 0 ? path : @"";
    NSString *canonical = rawPath.length > 0 ? WQCanonicalPath(rawPath) : @"";
    if (canonical.length == 0) canonical = rawPath;

    // Resolve the effective identifier once: callers such as the container
    // list may pass an empty identifier for containers whose xattr is the only
    // source. Keywords must still include it for unknown containers.
    NSString *effectiveIdentifier = WQTrimmedNonEmptyString(identifier);
    if (effectiveIdentifier.length == 0 && canonical.length > 0) {
        effectiveIdentifier = WQTrimmedNonEmptyString(WQContainerIdentifierForPath(canonical));
    }

    NSMutableArray<NSString *> *keywords = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];

    // 1. Display title (path alias > identifier alias > LaunchServices > built-in).
    WQAddKeyword(keywords, seen, WQDisplayNameForPath(canonical, effectiveIdentifier));

    // 2. Identifier, path and last path components. Always present, so search
    //    still works for unknown identifiers and containers without xattrs.
    WQAddKeyword(keywords, seen, effectiveIdentifier);
    WQAddKeyword(keywords, seen, canonical);
    if (rawPath.length > 0 && ![rawPath isEqualToString:canonical]) {
        WQAddKeyword(keywords, seen, rawPath);
    }
    WQAddKeyword(keywords, seen, canonical.lastPathComponent);
    if (rawPath.length > 0 && ![rawPath isEqualToString:canonical]) {
        WQAddKeyword(keywords, seen, rawPath.lastPathComponent);
    }

    // 3. Identifier variants for group containers (group.x / systemgroup.x -> x).
    NSMutableArray<NSString *> *identifierVariants = [NSMutableArray array];
    if (effectiveIdentifier.length > 0) {
        [identifierVariants addObject:effectiveIdentifier];
        NSString *current = effectiveIdentifier;
        NSString *suffix = nil;
        while ((suffix = WQStripGroupIdentifierPrefix(current)) != nil) {
            [identifierVariants addObject:suffix];
            current = suffix;
        }
    }
    for (NSString *variant in identifierVariants) {
        WQAddKeyword(keywords, seen, variant);
    }

    // 4. Built-in name and keywords (English + Chinese), including the
    //    group-stripped and parent variants handled by WQKnownNames.
    if (effectiveIdentifier.length > 0) {
        WQAddKeyword(keywords, seen, WQKnownNameForIdentifier(effectiveIdentifier));
        for (NSString *keyword in WQKnownKeywordsForIdentifier(effectiveIdentifier)) {
            WQAddKeyword(keywords, seen, keyword);
        }
    }

    // 5. Generic group terms so searches like "App Group" or "系统组" find the
    //    shared/system-group containers even when their id is unknown.
    if (WQStripGroupIdentifierPrefix(effectiveIdentifier) != nil) {
        for (NSString *keyword in @[@"App Group", @"App Group 容器", @"共享容器",
                                    @"群组", @"分组", @"group", @"appgroup", @"group container"]) {
            WQAddKeyword(keywords, seen, keyword);
        }
        if ([effectiveIdentifier hasPrefix:@"systemgroup."]) {
            for (NSString *keyword in @[@"System Group", @"System Group 容器", @"系统组",
                                        @"系统容器", @"systemgroup"]) {
                WQAddKeyword(keywords, seen, keyword);
            }
        }
    }

    // 6. User aliases that apply to this path or identifier. Matching mirrors
    //    the title resolution: exact path (canonicalized), exact identifier,
    //    group-stripped identifiers, and known parent prefixes of group suffixes.
    NSDictionary<NSString *, NSString *> *aliases = WQUserAliases();
    if (aliases.count > 0) {
        NSMutableSet<NSString *> *identifierAliasKeys = [NSMutableSet set];
        if (effectiveIdentifier.length > 0) {
            [identifierAliasKeys addObject:effectiveIdentifier];
            NSString *suffix = WQStripGroupIdentifierPrefix(effectiveIdentifier);
            if (suffix == nil) {
                // Non-group identifiers also fall back to parent aliases
                // (e.g. an alias for com.iosaresearch.wqfilebrowser applies to
                // its iLoader instance container).
                WQAddParentIdentifierKeys(identifierAliasKeys, effectiveIdentifier);
            } else {
                NSString *current = effectiveIdentifier;
                while ((suffix = WQStripGroupIdentifierPrefix(current)) != nil) {
                    [identifierAliasKeys addObject:suffix];
                    WQAddParentIdentifierKeys(identifierAliasKeys, suffix);
                    current = suffix;
                }
            }
        }

        for (NSString *key in aliases) {
            NSString *value = WQTrimmedNonEmptyString(aliases[key]);
            if (value.length == 0) continue;
            BOOL matches = NO;
            if ([key hasPrefix:@"/"]) {
                if (canonical.length > 0 && [WQCanonicalPath(key) isEqualToString:canonical]) {
                    matches = YES;
                } else if (rawPath.length > 0 && [key isEqualToString:rawPath]) {
                    matches = YES;
                }
            } else if (identifierAliasKeys.count > 0 && [identifierAliasKeys containsObject:key]) {
                matches = YES;
            }
            if (matches) {
                // Include the alias value (the user's name for the container)
                // and the matched key (useful for parent-prefix aliases).
                WQAddKeyword(keywords, seen, value);
                WQAddKeyword(keywords, seen, key);
            }
        }
    }

    return [keywords copy] ?: @[];
}
