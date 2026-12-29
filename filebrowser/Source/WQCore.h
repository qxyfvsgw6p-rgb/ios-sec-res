#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

extern NSString * const WQErrorDomain;
extern NSString * const WQDefaultAppGroup;

typedef NS_ENUM(NSInteger, WQErrorCode) {
    WQErrorNoAppGroup = 1,
    WQErrorUnsupported = 2,
    WQErrorQueryCreate = 3,
    WQErrorSymlink = 4,
    WQErrorQueryRejected = 5,
    WQErrorTokenRefused = 6,
    WQErrorTargetMissing = 7,
    WQErrorScanFailed = 8,
};

/// Returns the app group whose container is actually available to this process.
/// It reads com.apple.security.application-groups from the code signature and
/// falls back to the build-time group identifier.
NSString * _Nullable WQAccessibleGroup(void);

/// Acquires a process-wide sandbox extension for an existing target path using
/// the worse_query technique. Returns a non-negative handle on success, or a
/// negative error code. The matching WQReleaseAccess() must be called later.
int64_t WQAcquireAccess(NSString *target, NSError * _Nullable * _Nullable error);

/// Releases a handle returned by WQAcquireAccess(). Safe for negative values.
void WQReleaseAccess(int64_t handle);

/// Creates a temporary file and returns its inode. Regitela-style pathleak
/// scanning uses this as a conservative upper bound for inode enumeration.
uint64_t WQBaselineInode(void);

/// Enumerates the direct children of a directory by brute-forcing inodes with
/// fsgetpath (the public pathleak technique). Does not require directory read
/// permission for `parent`, only a file system id.
NSArray<NSString *> * _Nullable WQPathLeak(NSString *parent, uint64_t maxInode);

/// Reads the container's identifier from its xattrs (identifier/identity) or
/// the container-manager path map. Returns nil when none is available.
NSString * _Nullable WQContainerIdentifierForPath(NSString *path);

/// Canonical lexical form used for container path comparisons: standardized,
/// /var -> /private/var, no trailing slash. Does not resolve symlinks.
NSString *WQCanonicalPath(NSString *path);

/// YES when path is inside this app's own data container or its own App Group
/// container (already covered by the app's own sandbox; no extension needed).
BOOL WQPathIsInOwnSandbox(NSString *path);

/// Resolves any path inside a container to the container root that must hold
/// the sandbox extension. Sets *outNeedsExtension to NO for the app's own
/// sandbox/App Group. Returns NO and sets error for paths outside known
/// container roots.
BOOL WQResolveContainerRoot(NSString *path,
                            NSString * _Nullable * _Nullable outRoot,
                            BOOL * _Nullable outNeedsExtension,
                            NSError * _Nullable * _Nullable error);

/// Paths of all containers the container manager reports under one parent.
/// This supplements pathleak (fast, but may only return the caller's own
/// containers on some releases) and is also used for identifier lookup.
NSArray<NSString *> *WQMCMPathsUnderParent(NSString *parent);

/// Picks the identifier from the iOS 27.2+ identity xattr text, if present.
NSString * _Nullable WQIdentityIdentifierFromAttribute(NSData *value);

/// container manager path -> identifier map, built by iterating container
/// classes 0..14. Cached for the process lifetime.
NSDictionary<NSString *, NSString *> *WQMCMPathIdentifierMap(void);

/// Scans a container parent directory. If directlyListable is YES, an extension
/// for the parent is acquired and the directory is listed. Otherwise pathleak
/// enumerates children and each child is verified with its own extension.
/// Returns an array of @{@"path": ..., @"identifier": ...} dictionaries.
NSArray<NSDictionary<NSString *, NSString *> *> * _Nullable WQScanContainers(
    NSString *parent,
    BOOL directlyListable,
    NSError * _Nullable * _Nullable error);

NS_ASSUME_NONNULL_END
