// WQFileBrowser core.
//
// The worse_query access primitive and the fsgetpath/pathleak enumeration are
// derived from worse_query/pathleak, Copyright (C) 2026 Taj C (forcequit),
// licensed GPL-3.0. This file is part of WQFileBrowser (GPL-3.0); see LICENSE.
// App Group detection and container-scanning design are informed by Regitela
// (ichitaso, GPL-3.0).

#import "WQCore.h"

#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <dispatch/dispatch.h>
#import <errno.h>
#import <pthread.h>
#import <limits.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <unistd.h>
#import <sys/fsgetpath.h>
#import <sys/mount.h>
#import <sys/stat.h>
#import <sys/xattr.h>
#import <dirent.h>

NSString * const WQErrorDomain = @"WQFileBrowserError";
NSString * const WQDefaultAppGroup = @"group.com.iosaresearch.wqfilebrowser";

typedef void *(*container_query_create_fn)(void);
typedef void (*container_query_set_class_fn)(void *, uint64_t);
typedef void (*container_query_set_group_identifiers_fn)(void *, void *);
typedef void (*container_query_set_flags_fn)(void *, uint64_t);
typedef void (*container_query_set_part_fn)(void *, uint64_t);
typedef void *(*container_query_get_single_result_fn)(void *);
typedef void (*container_query_free_fn)(void *);
typedef char *(*container_copy_sandbox_token_fn)(void *);
typedef int64_t (*sandbox_extension_consume_fn)(const char *);
typedef int (*sandbox_extension_release_fn)(int64_t);
typedef void *(*xpc_string_create_fn)(const char *);
typedef void (*container_query_iterate_results_sync_fn)(void *, bool (^)(void *));
typedef const char *(*container_object_get_path_fn)(void *);
typedef const char *(*container_object_get_identifier_fn)(void *);

typedef void *(*sec_task_create_from_self_fn)(CFAllocatorRef);
typedef CFTypeRef (*sec_task_copy_value_for_entitlement_fn)(void *, CFStringRef, CFErrorRef *);

static pthread_mutex_t gAccessMutex = PTHREAD_MUTEX_INITIALIZER;

// Defined in WQUtils.m. Declared here so the core can append timing lines to
// Documents/wqfs-debug.log without importing UIKit.
extern void WQDebugLog(NSString *format, ...);

NSString *WQCanonicalPath(NSString *path) {
    if (path.length == 0) return path;
    NSString *result = [path stringByStandardizingPath];
    // /var is a symlink to /private/var on iOS. Standardizing does not resolve
    // symlinks, so normalize the prefix lexically for MCM/store comparisons.
    if ([result hasPrefix:@"/var/"]) {
        result = [@"/private" stringByAppendingString:result];
    }
    while (result.length > 1 && [result hasSuffix:@"/"]) {
        result = [result substringToIndex:result.length - 1];
    }
    return result;
}

static NSString *WQNormalizePath(NSString *path) {
    return WQCanonicalPath(path);
}

static BOOL WQPathHasPrefix(NSString *path, NSString *root) {
    if (path.length == 0 || root.length == 0) return NO;
    if ([path isEqualToString:root]) return YES;
    return [path hasPrefix:[root stringByAppendingString:@"/"]];
}

static void WQSetError(NSError * _Nullable * _Nullable error, WQErrorCode code, NSString *message) {
    if (!error) return;
    *error = [NSError errorWithDomain:WQErrorDomain
                                 code:code
                             userInfo:@{NSLocalizedDescriptionKey: message ?: @"未知错误"}];
}

static xpc_string_create_fn WQXPCStringCreate(void) {
    static xpc_string_create_fn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *lib = dlopen("/usr/lib/system/libxpc.dylib", RTLD_NOW | RTLD_LOCAL);
        if (lib) fn = (xpc_string_create_fn)dlsym(lib, "xpc_string_create");
        if (!fn) fn = (xpc_string_create_fn)dlsym(RTLD_DEFAULT, "xpc_string_create");
    });
    return fn;
}

static sandbox_extension_consume_fn WQConsumeExtensionFunction(void) {
    static sandbox_extension_consume_fn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (sandbox_extension_consume_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_consume");
        if (!fn) {
            void *lib = dlopen("/usr/lib/system/libsystem_sandbox.dylib", RTLD_NOW | RTLD_LOCAL);
            if (lib) fn = (sandbox_extension_consume_fn)dlsym(lib, "sandbox_extension_consume");
        }
    });
    return fn;
}

static sandbox_extension_release_fn WQReleaseExtensionFunction(void) {
    static sandbox_extension_release_fn fn = NULL;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        fn = (sandbox_extension_release_fn)dlsym(RTLD_DEFAULT, "sandbox_extension_release");
        if (!fn) {
            void *lib = dlopen("/usr/lib/system/libsystem_sandbox.dylib", RTLD_NOW | RTLD_LOCAL);
            if (lib) fn = (sandbox_extension_release_fn)dlsym(lib, "sandbox_extension_release");
        }
    });
    return fn;
}

static void WQCleanGroupCaches(NSString *group) {
    if (group.length == 0) return;
    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *groupRoot = [fm containerURLForSecurityApplicationGroupIdentifier:group];
    if (!groupRoot) return;
    NSURL *library = [groupRoot URLByAppendingPathComponent:@"Library"];
    [fm createDirectoryAtURL:library withIntermediateDirectories:YES attributes:nil error:nil];
    NSURL *caches = [groupRoot URLByAppendingPathComponent:@"Library/Caches"];
    [fm removeItemAtURL:caches error:nil];
    [fm createDirectoryAtURL:caches withIntermediateDirectories:YES attributes:nil error:nil];
}

static NSString *WQFindAccessibleGroup(void) {
    NSMutableArray<NSString *> *candidates = [NSMutableArray array];

    void *security = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_NOW | RTLD_LOCAL);
    if (security) {
        sec_task_create_from_self_fn create_task =
            (sec_task_create_from_self_fn)dlsym(security, "SecTaskCreateFromSelf");
        sec_task_copy_value_for_entitlement_fn copy_value =
            (sec_task_copy_value_for_entitlement_fn)dlsym(security, "SecTaskCopyValueForEntitlement");
        if (create_task && copy_value) {
            void *task = create_task(kCFAllocatorDefault);
            if (task) {
                CFTypeRef value = copy_value(task, CFSTR("com.apple.security.application-groups"), NULL);
                if (value) {
                    if (CFGetTypeID(value) == CFArrayGetTypeID()) {
                        NSArray *groups = (__bridge NSArray *)value;
                        for (id object in groups) {
                            if ([object isKindOfClass:[NSString class]]) {
                                [candidates addObject:object];
                            }
                        }
                    }
                    CFRelease(value);
                }
                CFRelease((CFTypeRef)task);
            }
        }
        dlclose(security);
    }

    [candidates addObject:WQDefaultAppGroup];

    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSString *group in candidates) {
        if (group.length == 0) continue;
        NSURL *url = [fm containerURLForSecurityApplicationGroupIdentifier:group];
        if (url) {
            NSLog(@"[WQFileBrowser] using app group %@ at %@", group, url.path);
            return group;
        }
    }
    NSLog(@"[WQFileBrowser] no usable app group (expected %@)", WQDefaultAppGroup);
    return nil;
}

NSString *WQAccessibleGroup(void) {
    static NSString *group = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        group = WQFindAccessibleGroup();
    });
    return group;
}

BOOL WQPathIsInOwnSandbox(NSString *path) {
    if (path.length == 0) return NO;
    NSString *canonical = WQCanonicalPath(path);
    NSString *home = WQCanonicalPath(NSHomeDirectory());
    if (home.length > 0 && WQPathHasPrefix(canonical, home)) return YES;

    NSString *group = WQAccessibleGroup();
    if (group.length > 0) {
        NSURL *groupURL = [[NSFileManager defaultManager]
            containerURLForSecurityApplicationGroupIdentifier:group];
        if (groupURL.path.length > 0) {
            NSString *groupRoot = WQCanonicalPath(groupURL.path);
            if (WQPathHasPrefix(canonical, groupRoot)) return YES;
        }
    }
    return NO;
}

BOOL WQResolveContainerRoot(NSString *path,
                            NSString * _Nullable * _Nullable outRoot,
                            BOOL * _Nullable outNeedsExtension,
                            NSError * _Nullable * _Nullable error) {
    if (path.length == 0 || ![path hasPrefix:@"/"]) {
        WQSetError(error, WQErrorTargetMissing, @"路径为空或不是绝对路径。");
        return NO;
    }

    NSString *canonical = WQCanonicalPath(path);
    if (WQPathIsInOwnSandbox(canonical)) {
        if (outRoot) *outRoot = canonical;
        if (outNeedsExtension) *outNeedsExtension = NO;
        return YES;
    }

    // Container roots that require a sandbox extension. The parent itself may
    // be directly listable; paths inside it resolve to the first child.
    static NSArray<NSString *> *parents = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        parents = @[
            @"/private/var/mobile/Containers/Data/Application",
            @"/private/var/mobile/Containers/Shared/AppGroup",
            @"/private/var/containers/Shared/SystemGroup",
            @"/private/var/containers/Data/System",
            @"/private/var/mobile/Containers/Data/InternalDaemon",
            @"/private/var/mobile/Containers/Data/PluginKitPlugin",
            @"/private/var/containers/Bundle/Application",
            @"/Applications",
        ];
    });

    for (NSString *parent in parents) {
        if ([canonical isEqualToString:parent]) {
            if (outRoot) *outRoot = canonical;
            if (outNeedsExtension) *outNeedsExtension = YES;
            return YES;
        }
        if (![canonical hasPrefix:[parent stringByAppendingString:@"/"]]) continue;
        NSString *remainder = [canonical substringFromIndex:parent.length + 1];
        NSRange slash = [remainder rangeOfString:@"/"];
        NSString *child = slash.location == NSNotFound ? remainder : [remainder substringToIndex:slash.location];
        if (child.length == 0) break;
        NSString *root = [parent stringByAppendingPathComponent:child];
        if (outRoot) *outRoot = root;
        if (outNeedsExtension) *outNeedsExtension = YES;
        return YES;
    }

    WQSetError(error, WQErrorUnsupported,
               [NSString stringWithFormat:@"路径不属于可识别的容器根：%@", canonical]);
    return NO;
}

static NSString *WQAcquireErrorMessage(int64_t code, NSString *target) {
    NSString *reason = nil;
    switch (code) {
        case -1:
            reason = [NSString stringWithFormat:@"未检测到可用的 App Group。请用 iLoader 或 AltStore Classic 安装，并确认保留了 %@ entitlement。", WQDefaultAppGroup];
            break;
        case -2:
            reason = @"无法解析 container manager / sandbox extension 私有函数（系统版本可能不匹配）。";
            break;
        case -3:
            reason = @"container_query_create 失败。";
            break;
        case -4:
            reason = @"无法在 App Group 的 Library/Caches 创建 symlink。";
            break;
        case -5:
            reason = @"container manager 拒绝了查询（目标不是可识别的容器或当前系统已修复 worse_query）。";
            break;
        case -6:
            reason = @"kernel 拒绝签发 sandbox extension（目标不可达或漏洞已修复）。";
            break;
        case -255:
            reason = @"目标路径不存在或不可访问。";
            break;
        default:
            reason = [NSString stringWithFormat:@"unknown error (%lld)", (long long)code];
            break;
    }
    if (target.length > 0) {
        return [NSString stringWithFormat:@"%@\n目标：%@", reason, target];
    }
    return reason;
}

static WQErrorCode WQErrorCodeForRawCode(int64_t code) {
    switch (code) {
        case -1: return WQErrorNoAppGroup;
        case -2: return WQErrorUnsupported;
        case -3: return WQErrorQueryCreate;
        case -4: return WQErrorSymlink;
        case -5: return WQErrorQueryRejected;
        case -6: return WQErrorTokenRefused;
        case -255: return WQErrorTargetMissing;
        default: return WQErrorUnsupported;
    }
}

static int64_t WQAcquireRaw(NSString *target, NSString *group) {
    if (target.length == 0 || group.length == 0) return -1;

    // App bundle containers live under /private/var/containers/Bundle/Application.
    // The bundle container root is the UUID directory (the .app is a child), so
    // this can be queried as an MCM container just like a data container; the
    // pre-acquire lstat is not permitted for those roots.
    BOOL isBundleTarget = [target hasPrefix:@"/private/var/containers/Bundle/Application/"] ||
                          [target hasPrefix:@"/Applications/"];
    if (!isBundleTarget) {
        struct stat targetStat;
        if (lstat(target.fileSystemRepresentation, &targetStat) != 0) {
            return -255;
        }
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSURL *groupRoot = [fm containerURLForSecurityApplicationGroupIdentifier:group];
    if (!groupRoot) return -1;
    NSString *caches = [[groupRoot URLByAppendingPathComponent:@"Library/Caches"] path];

    void *mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!mgr) {
        mgr = dlopen("/usr/lib/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    }
    if (!mgr) return -2;

    container_query_create_fn query_create =
        (container_query_create_fn)dlsym(mgr, "container_query_create");
    container_query_set_class_fn query_set_class =
        (container_query_set_class_fn)dlsym(mgr, "container_query_set_class");
    container_query_set_group_identifiers_fn query_set_group_identifiers =
        (container_query_set_group_identifiers_fn)dlsym(mgr, "container_query_set_group_identifiers");
    container_query_set_flags_fn query_set_flags =
        (container_query_set_flags_fn)dlsym(mgr, "container_query_operation_set_flags");
    container_query_set_part_fn query_set_part =
        (container_query_set_part_fn)dlsym(mgr, "container_query_operation_set_part");
    container_query_get_single_result_fn query_get_single_result =
        (container_query_get_single_result_fn)dlsym(mgr, "container_query_get_single_result");
    container_query_free_fn query_free =
        (container_query_free_fn)dlsym(mgr, "container_query_free");
    container_copy_sandbox_token_fn copy_sandbox_token =
        (container_copy_sandbox_token_fn)dlsym(mgr, "container_copy_sandbox_token");
    xpc_string_create_fn xpc_string_create = WQXPCStringCreate();
    sandbox_extension_consume_fn consume_extension = WQConsumeExtensionFunction();

    if (!query_create || !query_set_class || !query_set_group_identifiers || !query_set_flags ||
        !query_set_part || !query_get_single_result || !query_free || !copy_sandbox_token ||
        !xpc_string_create || !consume_extension) {
        dlclose(mgr);
        return -2;
    }

    void *query = query_create();
    if (!query) {
        dlclose(mgr);
        return -3;
    }

    query_set_class(query, 7); // app-group container class
    void *identifier = xpc_string_create(group.UTF8String);
    if (!identifier) {
        query_free(query);
        dlclose(mgr);
        return -2;
    }
    query_set_group_identifiers(query, identifier);
    query_set_part(query, 3); // Library/Caches part
    query_set_flags(query, 0x0000008000000000ULL); // iOS 27 default

    NSURL *library = [groupRoot URLByAppendingPathComponent:@"Library"];
    [fm createDirectoryAtURL:library withIntermediateDirectories:YES attributes:nil error:nil];
    [fm removeItemAtPath:caches error:nil];
    if (![fm createSymbolicLinkAtPath:caches withDestinationPath:target error:nil]) {
        query_free(query);
        dlclose(mgr);
        return -4;
    }

    void *result = query_get_single_result(query);
    if (!result) {
        query_free(query);
        dlclose(mgr);
        WQCleanGroupCaches(group);
        return -5;
    }

    char *token = copy_sandbox_token(result);
    if (!token) {
        query_free(query);
        dlclose(mgr);
        WQCleanGroupCaches(group);
        return -6;
    }

    int64_t handle = consume_extension(token);
    free(token);
    query_free(query);
    dlclose(mgr);
    WQCleanGroupCaches(group);

    if (handle < 0) return -6;
    return handle;
}

int64_t WQAcquireAccess(NSString *target, NSError * _Nullable * _Nullable error) {
    if (target.length == 0) {
        WQSetError(error, WQErrorTargetMissing, @"目标路径为空。");
        return -255;
    }
    target = WQNormalizePath(target);

    NSString *group = WQAccessibleGroup();
    if (!group) {
        NSString *message = WQAcquireErrorMessage(-1, target);
        WQSetError(error, WQErrorNoAppGroup, message);
        return -1;
    }

    pthread_mutex_lock(&gAccessMutex);
    int64_t handle = WQAcquireRaw(target, group);
    pthread_mutex_unlock(&gAccessMutex);

    if (handle < 0) {
        if (handle == -1) {
            WQSetError(error, WQErrorNoAppGroup, WQAcquireErrorMessage(-1, target));
        } else {
            WQSetError(error, WQErrorCodeForRawCode(handle), WQAcquireErrorMessage(handle, target));
        }
        NSLog(@"[WQFileBrowser] acquire failed code=%lld target=%@", (long long)handle, target);
    } else {
        NSLog(@"[WQFileBrowser] acquired handle=%lld target=%@", (long long)handle, target);
    }
    return handle;
}

void WQReleaseAccess(int64_t handle) {
    if (handle < 0) return;
    sandbox_extension_release_fn release_extension = WQReleaseExtensionFunction();
    if (release_extension) {
        release_extension(handle);
    }
}

uint64_t WQBaselineInode(void) {
    NSString *tmp = NSTemporaryDirectory();
    if (tmp.length == 0) return 0;
    NSString *path = [tmp stringByAppendingPathComponent:
        [NSString stringWithFormat:@".wq-baseline-%@", [[NSUUID UUID] UUIDString]]];
    NSData *data = [@"wq" dataUsingEncoding:NSUTF8StringEncoding];
    if (![data writeToFile:path options:0 error:nil]) return 0;

    struct stat st;
    uint64_t inode = 0;
    if (stat(path.fileSystemRepresentation, &st) == 0 && st.st_ino > 0) {
        inode = (uint64_t)st.st_ino;
    }
    [[NSFileManager defaultManager] removeItemAtPath:path error:nil];
    return inode;
}

// Container parents that need fsgetpath fallback enumeration. A single parallel
// inode scan covers all of them; running one full scan per category made the
// first container list take several minutes on iOS 27.2.
#define WQ_PATHLEAK_PARENT_COUNT 6
static NSString * const kPathLeakParents[WQ_PATHLEAK_PARENT_COUNT] = {
    @"/private/var/mobile/Containers/Data/Application",
    @"/private/var/mobile/Containers/Shared/AppGroup",
    @"/private/var/containers/Shared/SystemGroup",
    @"/private/var/containers/Data/System",
    @"/private/var/mobile/Containers/Data/InternalDaemon",
    @"/private/var/mobile/Containers/Data/PluginKitPlugin",
};
static char gPathLeakPrefixBuf[WQ_PATHLEAK_PARENT_COUNT][PATH_MAX];
static size_t gPathLeakPrefixLen[WQ_PATHLEAK_PARENT_COUNT];

static pthread_mutex_t gPathLeakCacheMutex = PTHREAD_MUTEX_INITIALIZER;
static NSDictionary<NSString *, NSArray<NSString *> *> *gPathLeakCache = nil;

static NSDictionary<NSString *, NSArray<NSString *> *> *WQBuildPathLeakCache(void) {
    NSTimeInterval started = [NSDate timeIntervalSinceReferenceDate];
    uint64_t baseline = WQBaselineInode();
    NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *all = [NSMutableDictionary dictionary];
    for (size_t i = 0; i < WQ_PATHLEAK_PARENT_COUNT; i++) {
        all[kPathLeakParents[i]] = [NSMutableArray array];
    }
    if (baseline == 0) {
        WQDebugLog(@"pathleak: no baseline inode");
        return @{};
    }

    struct statfs sfs;
    const char *fsParent = "/private/var/mobile/Containers/Data/Application";
    if (statfs(fsParent, &sfs) != 0) {
        WQDebugLog(@"pathleak: statfs failed (%d)", errno);
        return @{};
    }
    fsid_t fsid = sfs.f_fsid;
    uint64_t maxInode = baseline + 1024;
    static const uint64_t chunkSize = 65536;
    size_t tasks = (size_t)((maxInode + chunkSize - 1) / chunkSize);
    NSLock *mergeLock = [[NSLock alloc] init];
    for (size_t i = 0; i < WQ_PATHLEAK_PARENT_COUNT; i++) {
        if (![kPathLeakParents[i] getFileSystemRepresentation:gPathLeakPrefixBuf[i]
                                                   maxLength:sizeof(gPathLeakPrefixBuf[i])]) {
            gPathLeakPrefixLen[i] = 0;
            continue;
        }
        gPathLeakPrefixLen[i] = strlen(gPathLeakPrefixBuf[i]);
    }

    dispatch_apply(tasks, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t task) {
        @autoreleasepool {
            uint64_t start = 1 + (uint64_t)task * chunkSize;
            uint64_t end = start + chunkSize - 1;
            if (end > maxInode) end = maxInode;
            NSMutableDictionary<NSString *, NSMutableArray<NSString *> *> *local = [NSMutableDictionary dictionary];
            char buffer[PATH_MAX];
            for (uint64_t inode = start; inode <= end; inode++) {
                ssize_t length = fsgetpath(buffer, sizeof(buffer), &fsid, inode);
                if (length <= 0) continue;
                for (size_t i = 0; i < WQ_PATHLEAK_PARENT_COUNT; i++) {
                    size_t plen = gPathLeakPrefixLen[i];
                    if (plen == 0) continue;
                    if (strncmp(buffer, gPathLeakPrefixBuf[i], plen) != 0) continue;
                    if (buffer[plen] != '/') continue;
                    if (strchr(buffer + plen + 1, '/') != NULL) continue;
                    NSString *path = [[NSString alloc] initWithBytes:buffer
                                                               length:(NSUInteger)strlen(buffer)
                                                             encoding:NSUTF8StringEncoding];
                    if (path.length == 0) continue;
                    NSMutableArray<NSString *> *list = local[kPathLeakParents[i]];
                    if (!list) {
                        list = [NSMutableArray array];
                        local[kPathLeakParents[i]] = list;
                    }
                    [list addObject:path];
                }
            }
            if (local.count == 0) return;
            [mergeLock lock];
            for (NSString *parent in local) {
                [all[parent] addObjectsFromArray:local[parent]];
            }
            [mergeLock unlock];
        }
    });

    NSMutableDictionary<NSString *, NSArray<NSString *> *> *result = [NSMutableDictionary dictionary];
    for (NSString *parent in all) {
        result[parent] = [all[parent] sortedArrayUsingSelector:@selector(compare:)];
    }
    NSUInteger total = 0;
    for (NSString *parent in result) total += result[parent].count;
    WQDebugLog(@"pathleak cache: %lu paths via %zu parallel tasks in %.2fs",
               (unsigned long)total, tasks, [NSDate timeIntervalSinceReferenceDate] - started);
    return [result copy];
}

static NSArray<NSString *> *WQPathLeakCachedForParent(NSString *parent) {
    NSString *canonicalParent = WQCanonicalPath(parent);
    if (canonicalParent.length == 0) return @[];
    pthread_mutex_lock(&gPathLeakCacheMutex);
    if (gPathLeakCache == nil) {
        gPathLeakCache = WQBuildPathLeakCache();
    }
    NSDictionary<NSString *, NSArray<NSString *> *> *cache = gPathLeakCache;
    pthread_mutex_unlock(&gPathLeakCacheMutex);
    return cache[canonicalParent] ?: @[];
}

NSArray<NSString *> *WQPathLeak(NSString *parent, uint64_t maxInode) {
    if (parent.length == 0 || maxInode < 1) return nil;

    NSString *dir = WQNormalizePath(parent);
    struct statfs sfs;
    if (statfs(dir.fileSystemRepresentation, &sfs) != 0) return nil;
    fsid_t fsid = sfs.f_fsid;

    char prefix[PATH_MAX];
    if (![dir getFileSystemRepresentation:prefix maxLength:sizeof(prefix)]) return nil;
    size_t prefixLength = strlen(prefix);
    if (prefixLength == 1 && prefix[0] == '/') prefixLength = 0;

    NSMutableArray<NSString *> *result = [NSMutableArray array];
    char buffer[PATH_MAX];

    for (uint64_t inode = 1; inode <= maxInode; inode++) {
        ssize_t length = fsgetpath(buffer, sizeof(buffer), &fsid, inode);
        if (length <= 0) continue;

        if (strncmp(buffer, prefix, prefixLength) != 0) continue;
        if (buffer[prefixLength] != '/') continue;
        if (strchr(buffer + prefixLength + 1, '/') != NULL) continue;

        NSString *path = [[NSFileManager defaultManager]
            stringWithFileSystemRepresentation:buffer length:strlen(buffer)];
        if (path.length > 0) [result addObject:path];
    }
    return result;
}

NSString *WQIdentityIdentifierFromAttribute(NSData *value) {
    if (value.length == 0 || value.length > 4096) return nil;
    NSString *text = [[NSString alloc] initWithData:value encoding:NSUTF8StringEncoding];
    if (!text) return nil;
    NSString *found = nil;
    for (NSString *raw in [text componentsSeparatedByString:@"\n"]) {
        NSString *line = [raw stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (![line hasPrefix:@"identifier:"]) continue;
        NSString *ident = [[line substringFromIndex:11]
            stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
        if (ident.length == 0 ||
            [ident rangeOfCharacterFromSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]].location != NSNotFound) {
            return nil;
        }
        if (found) return nil;
        found = ident;
    }
    return found;
}

static pthread_mutex_t gMCMMutex = PTHREAD_MUTEX_INITIALIZER;
static NSDictionary<NSString *, NSString *> *gMCMIdentifiers = nil;
static NSArray<NSString *> *gMCMPaths = nil;

static void WQBuildMCMMapLocked(void) {
    if (gMCMPaths != nil) return;
    NSTimeInterval mapStart = [NSDate timeIntervalSinceReferenceDate];
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *paths = [NSMutableSet set];

    void *mgr = dlopen("/usr/lib/system/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!mgr) mgr = dlopen("/usr/lib/libsystem_containermanager.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!mgr) {
        gMCMIdentifiers = @{};
        gMCMPaths = @[];
        return;
    }

    container_query_create_fn create = (container_query_create_fn)dlsym(mgr, "container_query_create");
    container_query_set_class_fn setClass = (container_query_set_class_fn)dlsym(mgr, "container_query_set_class");
    container_query_set_flags_fn setFlags =
        (container_query_set_flags_fn)dlsym(mgr, "container_query_operation_set_flags");
    container_query_iterate_results_sync_fn iterate =
        (container_query_iterate_results_sync_fn)dlsym(mgr, "container_query_iterate_results_sync");
    container_query_free_fn freeQuery = (container_query_free_fn)dlsym(mgr, "container_query_free");
    container_object_get_path_fn getPath =
        (container_object_get_path_fn)dlsym(mgr, "container_object_get_path");
    if (!getPath) getPath = (container_object_get_path_fn)dlsym(mgr, "container_result_get_path");
    container_object_get_identifier_fn getIdentifier =
        (container_object_get_identifier_fn)dlsym(mgr, "container_object_get_identifier");
    if (!getIdentifier) getIdentifier = (container_object_get_identifier_fn)dlsym(mgr, "container_result_get_identifier");

    WQDebugLog(@"mcm symbols: create=%d setClass=%d setFlags=%d iterate=%d free=%d getPath=%d getID=%d",
               create != NULL, setClass != NULL, setFlags != NULL, iterate != NULL,
               freeQuery != NULL, getPath != NULL, getIdentifier != NULL);

    if (create && setClass && iterate && freeQuery && getPath) {
        // The default query flags sometimes return no containers on iOS 27.2;
        // try the metadata-only and standard read-write flag sets before
        // falling back to the expensive pathleak inode scan.
        const uint64_t flagCandidates[] = {
            0,
            0x0000000100000000ULL, // metadata-only
            0x0000008000000000ULL, // standard read/write
            0x000000A300000000ULL, // include info/creator style
        };
        for (size_t flagIndex = 0; flagIndex < sizeof(flagCandidates) / sizeof(flagCandidates[0]); flagIndex++) {
            if (flagCandidates[flagIndex] != 0 && !setFlags) continue;
            for (uint64_t cls = 0; cls <= 14; cls++) {
                void *query = create();
                if (!query) continue;
                setClass(query, cls);
                if (flagCandidates[flagIndex] != 0) setFlags(query, flagCandidates[flagIndex]);
                __block NSUInteger classCount = 0;
                @try {
                    iterate(query, ^bool(void *object) {
                        const char *path = object ? getPath(object) : NULL;
                        if (!path || !path[0]) return true;
                        classCount++;
                        NSString *pathString = [NSString stringWithUTF8String:path];
                        if (pathString.length == 0) return true;
                        NSString *canonical = WQCanonicalPath(pathString);
                        if (canonical.length == 0) return true;
                        [paths addObject:canonical];
                        if (getIdentifier) {
                            const char *ident = getIdentifier(object);
                            if (ident && ident[0]) {
                                NSString *identifier = [NSString stringWithUTF8String:ident];
                                if (identifier.length > 0) map[canonical] = identifier;
                            }
                        }
                        return true;
                    });
                } @catch (NSException *exception) {
                    WQDebugLog(@"mcm class %llu flags %llu failed: %@",
                               (unsigned long long)cls, (unsigned long long)flagCandidates[flagIndex],
                               exception.reason ?: @"exception");
                }
                if (classCount > 0) {
                    WQDebugLog(@"mcm class %llu flags 0x%llx: %lu results",
                               (unsigned long long)cls, (unsigned long long)flagCandidates[flagIndex],
                               (unsigned long)classCount);
                }
                freeQuery(query);
            }
            WQDebugLog(@"mcm flags 0x%llx pass: %lu paths",
                       (unsigned long long)flagCandidates[flagIndex], (unsigned long)paths.count);
        }
    }
    dlclose(mgr);

    gMCMIdentifiers = [map copy];
    gMCMPaths = [paths.allObjects sortedArrayUsingSelector:@selector(compare:)];
    WQDebugLog(@"mcm map: %lu paths, %lu identifiers (%.2fs)",
               (unsigned long)gMCMPaths.count, (unsigned long)gMCMIdentifiers.count,
               [NSDate timeIntervalSinceReferenceDate] - mapStart);
    NSLog(@"[WQFileBrowser] MCM map: %lu paths, %lu identifiers",
          (unsigned long)gMCMPaths.count, (unsigned long)gMCMIdentifiers.count);
}

NSDictionary<NSString *, NSString *> *WQMCMPathIdentifierMap(void) {
    pthread_mutex_lock(&gMCMMutex);
    WQBuildMCMMapLocked();
    NSDictionary<NSString *, NSString *> *map = gMCMIdentifiers;
    pthread_mutex_unlock(&gMCMMutex);
    return map ?: @{};
}

NSArray<NSString *> *WQMCMPathsUnderParent(NSString *parent) {
    NSString *canonicalParent = WQCanonicalPath(parent);
    if (canonicalParent.length == 0) return @[];
    NSString *prefix = [canonicalParent stringByAppendingString:@"/"];
    NSMutableArray<NSString *> *result = [NSMutableArray array];

    pthread_mutex_lock(&gMCMMutex);
    WQBuildMCMMapLocked();
    for (NSString *path in gMCMPaths ?: @[]) {
        if (![path hasPrefix:prefix]) continue;
        NSString *remainder = [path substringFromIndex:prefix.length];
        if (remainder.length == 0 || [remainder containsString:@"/"]) continue;
        [result addObject:path];
    }
    pthread_mutex_unlock(&gMCMMutex);

    [result sortUsingSelector:@selector(compare:)];
    return result;
}

NSString *WQContainerIdentifierForPath(NSString *path) {
    if (path.length == 0) return nil;
    NSString *canonical = WQCanonicalPath(path);

    char buffer[2048];
    memset(buffer, 0, sizeof(buffer));
    ssize_t length = getxattr(canonical.fileSystemRepresentation,
                              "com.apple.containermanager.identifier",
                              buffer,
                              sizeof(buffer) - 1,
                              0,
                              0);
    if (length > 0) {
        buffer[length] = '\0';
        NSString *identifier = [NSString stringWithUTF8String:buffer];
        identifier = [identifier stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (identifier.length > 0) return identifier;
    }

    // iOS 27.2+ replaced the identifier attribute with a text identity blob.
    char identity[4096];
    memset(identity, 0, sizeof(identity));
    length = getxattr(canonical.fileSystemRepresentation,
                      "com.apple.containermanager.identity",
                      identity,
                      sizeof(identity) - 1,
                      0,
                      0);
    if (length > 0) {
        NSData *data = [NSData dataWithBytes:identity length:(NSUInteger)length];
        NSString *identifier = WQIdentityIdentifierFromAttribute(data);
        if (identifier.length > 0) return identifier;
    }

    NSDictionary<NSString *, NSString *> *map = WQMCMPathIdentifierMap();
    NSString *mapped = map[canonical];
    if (mapped.length > 0) return mapped;

    // Last resort: the container metadata plist, when readable.
    NSString *metadataPath = [canonical stringByAppendingPathComponent:
        @".com.apple.mobile_container_manager.metadata.plist"];
    NSDictionary *metadata = [NSDictionary dictionaryWithContentsOfFile:metadataPath];
    if ([metadata isKindOfClass:[NSDictionary class]]) {
        id value = metadata[@"MCMMetadataIdentifier"];
        if ([value isKindOfClass:[NSString class]] && [(NSString *)value length] > 0) {
            return (NSString *)value;
        }
    }
    return nil;
}

NSArray<NSDictionary<NSString *, NSString *> *> *WQScanContainers(
    NSString *parent,
    BOOL directlyListable,
    NSError * _Nullable * _Nullable error) {

    parent = WQNormalizePath(parent);
    if (parent.length == 0) {
        WQSetError(error, WQErrorScanFailed, @"容器父目录为空。");
        return nil;
    }

    NSString *group = WQAccessibleGroup();
    if (!group) {
        WQSetError(error, WQErrorNoAppGroup, WQAcquireErrorMessage(-1, parent));
        return nil;
    }

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *result = [NSMutableArray array];
    NSArray<NSString *> *mcmPaths = WQMCMPathsUnderParent(parent);

    if (directlyListable) {
        NSError *acquireError = nil;
        int64_t handle = WQAcquireAccess(parent, &acquireError);
        if (handle < 0) {
            if (error) *error = acquireError;
            return nil;
        }

        NSError *listError = nil;
        NSArray<NSString *> *names = [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:parent error:&listError];

        NSMutableOrderedSet<NSString *> *candidates = [NSMutableOrderedSet orderedSet];
        for (NSString *name in names ?: @[]) {
            if (name.length == 0) continue;
            [candidates addObject:[parent stringByAppendingPathComponent:name]];
        }
        for (NSString *path in mcmPaths) {
            [candidates addObject:path];
        }

        if (candidates.count == 0 && !names) {
            WQReleaseAccess(handle);
            if (error) {
                *error = listError ?: [NSError errorWithDomain:WQErrorDomain
                                                          code:WQErrorScanFailed
                                                      userInfo:@{NSLocalizedDescriptionKey: @"无法列出容器目录。"}];
            }
            return nil;
        }

        for (NSString *child in candidates) {
            NSString *identifier = WQContainerIdentifierForPath(child);
            if (identifier.length == 0) identifier = @"";
            [result addObject:@{@"path": child, @"identifier": identifier}];
        }
        WQReleaseAccess(handle);
        return result;
    }

    NSTimeInterval scanStart = [NSDate timeIntervalSinceReferenceDate];
    NSMutableOrderedSet<NSString *> *candidates = [NSMutableOrderedSet orderedSet];
    BOOL usedPathleak = NO;

    // Container manager enumeration returns every container and its identifier
    // in one pass. pathleak's inode scan is only a fallback for releases where
    // MCM lists just the caller's own containers; running it unconditionally
    // made a scan take minutes on a well-used device. The fallback scan is
    // shared by all container parents and parallelized.
    if (mcmPaths.count < 2) {
        usedPathleak = YES;
        NSArray<NSString *> *paths = WQPathLeakCachedForParent(parent);
        if (paths.count == 0) {
            // Different container parents can live on a different APFS volume
            // (different fsid); the shared cache scans one volume. Fall back to
            // a parent-specific scan with the right fsid.
            uint64_t baseline = WQBaselineInode();
            if (baseline > 0) paths = WQPathLeak(parent, baseline + 1024);
        }
        for (NSString *path in paths ?: @[]) {
            [candidates addObject:path];
        }
    }
    for (NSString *path in mcmPaths) {
        [candidates addObject:path];
    }

    if (candidates.count == 0) {
        WQSetError(error, WQErrorScanFailed, @"container manager 与 pathleak 都没有找到容器。");
        return nil;
    }

    NSDictionary<NSString *, NSString *> *identifierMap = WQMCMPathIdentifierMap();
    NSUInteger verified = 0;
    for (NSString *child in candidates) {
        NSString *canonical = WQCanonicalPath(child);
        NSString *identifier = identifierMap[canonical] ?: @"";
        if (identifier.length == 0) {
            // No identifier from MCM: acquire the extension to read the
            // identity xattr (and to prove that this path is reachable).
            int64_t handle = WQAcquireAccess(child, NULL);
            if (handle < 0) continue;
            identifier = WQContainerIdentifierForPath(child);
            if (identifier.length == 0) identifier = @"";
            WQReleaseAccess(handle);
            verified++;
        }
        [result addObject:@{@"path": child, @"identifier": identifier}];
    }
    WQDebugLog(@"scan %@: %lu containers in %.2fs (mcm=%lu, pathleak=%d, verified=%lu)",
               parent.lastPathComponent, (unsigned long)result.count,
               [NSDate timeIntervalSinceReferenceDate] - scanStart,
               (unsigned long)mcmPaths.count, usedPathleak ? 1 : 0, (unsigned long)verified);
    return result;
}
