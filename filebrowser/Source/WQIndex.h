#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One browsable container root with a human-readable title and search keywords.
@interface WQContainerInfo : NSObject

@property (nonatomic, copy, readonly) NSString *path;
@property (nonatomic, copy, readonly) NSString *kind;        // e.g. appdata, appgroup, systemgroup
@property (nonatomic, copy, readonly) NSString *identifier;  // bundle/group id, or empty
@property (nonatomic, copy, readonly) NSString *title;
@property (nonatomic, copy, readonly) NSArray<NSString *> *keywords;

- (instancetype)initWithPath:(NSString *)path
                        kind:(NSString *)kind
                  identifier:(NSString *)identifier
                       title:(NSString *)title
                    keywords:(NSArray<NSString *> *)keywords;

@end

/// One reachable file or directory found by the recursive index.
@interface WQFileEntry : NSObject

@property (nonatomic, copy, readonly) NSString *path;
@property (nonatomic, copy, readonly) NSString *name;
@property (nonatomic, copy, readonly) NSString *containerPath;   // root used for access
@property (nonatomic, copy, readonly) NSString *containerTitle;
@property (nonatomic, assign, readonly) BOOL isDirectory;
@property (nonatomic, assign, readonly) BOOL isSymlink;
@property (nonatomic, assign, readonly) BOOL isUnknown;
@property (nonatomic, assign, readonly) unsigned long long size;
@property (nonatomic, strong, readonly, nullable) NSDate *modificationDate;

- (instancetype)initWithPath:(NSString *)path
                        name:(NSString *)name
               containerPath:(NSString *)containerPath
              containerTitle:(NSString *)containerTitle
                 isDirectory:(BOOL)isDirectory
                   isSymlink:(BOOL)isSymlink
                   isUnknown:(BOOL)isUnknown
                        size:(unsigned long long)size
            modificationDate:(nullable NSDate *)modificationDate;

@end

/// Process-wide container and file index used by the global search screen and
/// the PC debug API. Both builds are lazy and cached. Callers should invoke
/// -containers / -files off the main thread for the first build; the methods
/// themselves are thread-safe and will wait for an in-progress build.
@interface WQIndex : NSObject

+ (instancetype)shared;

/// Optional progress callback for the recursive file build. Invoked on the
/// building thread after each container (and at the end with done == total).
@property (nonatomic, copy, nullable) void (^buildProgress)(NSUInteger containersDone,
                                                            NSUInteger containersTotal,
                                                            NSUInteger fileCount);

/// Container roots from all supported categories. Builds on first use.
- (NSArray<WQContainerInfo *> *)containers;

/// Recursively enumerates all reachable files and directories under every
/// container root. Builds on first use; may take a while on a used device.
- (NSArray<WQFileEntry *> *)files;

- (BOOL)hasContainerIndex;
- (BOOL)hasFileIndex;
- (BOOL)fileIndexTruncated;
- (NSUInteger)containerCount;
- (NSUInteger)fileCount;

/// Drops cached container/file entries (e.g. after installing apps or changing
/// aliases). Existing WQContainerInfo/WQFileEntry objects remain valid.
- (void)invalidate;

/// Recomputes cached titles and search keywords from the current user aliases,
/// without rescanning containers or files. File entries keep their paths and
/// metadata; only their container titles are refreshed.
- (void)refreshAliases;

/// Case-insensitive keyword search. File search matches names, full paths,
/// container titles/identifiers and user aliases. content=YES additionally
/// scans small text files for the keywords.
- (NSArray<WQContainerInfo *> *)searchContainers:(NSString *)query;
- (NSArray<WQFileEntry *> *)searchFiles:(NSString *)query
                                content:(BOOL)content
                                  limit:(NSUInteger)limit;

@end

NS_ASSUME_NONNULL_END
