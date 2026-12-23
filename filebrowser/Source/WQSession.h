#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Holds one sandbox extension handle for a browsed container root. All file
/// browser/detail/editor controllers under that root share the session so the
/// extension stays alive while navigating. The handle is released when the last
/// reference goes away.
@interface WQSession : NSObject

@property (nonatomic, copy, readonly) NSString *rootPath;
@property (nonatomic, copy, readonly) NSString *displayName;
@property (nonatomic, assign, readonly) int64_t handle;
@property (nonatomic, assign, readonly) BOOL ownsExtension;

- (instancetype)initWithRootPath:(NSString *)rootPath
                     displayName:(NSString *)displayName
                          handle:(int64_t)handle
                  ownsExtension:(BOOL)ownsExtension;

- (void)invalidate;

@end

NS_ASSUME_NONNULL_END
