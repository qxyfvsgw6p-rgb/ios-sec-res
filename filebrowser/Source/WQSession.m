#import "WQSession.h"
#import "WQCore.h"

@interface WQSession ()
@property (nonatomic, copy, readwrite) NSString *rootPath;
@property (nonatomic, copy, readwrite) NSString *displayName;
@property (nonatomic, assign, readwrite) int64_t handle;
@property (nonatomic, assign, readwrite) BOOL ownsExtension;
@end

@implementation WQSession

- (instancetype)initWithRootPath:(NSString *)rootPath
                     displayName:(NSString *)displayName
                          handle:(int64_t)handle
                  ownsExtension:(BOOL)ownsExtension {
    self = [super init];
    if (self) {
        _rootPath = [rootPath copy];
        _displayName = [displayName copy];
        _handle = handle;
        _ownsExtension = ownsExtension;
    }
    return self;
}

+ (instancetype)sessionForRootPath:(NSString *)rootPath
                       displayName:(NSString *)displayName
                             error:(NSError * _Nullable * _Nullable)error {
    if (rootPath.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:WQErrorDomain
                                         code:WQErrorTargetMissing
                                     userInfo:@{NSLocalizedDescriptionKey: @"容器根路径为空。"}];
        }
        return nil;
    }

    if (WQPathIsInOwnSandbox(rootPath)) {
        return [[self alloc] initWithRootPath:rootPath
                                  displayName:displayName
                                       handle:-1
                               ownsExtension:NO];
    }

    NSError *acquireError = nil;
    int64_t handle = WQAcquireAccess(rootPath, &acquireError);
    if (handle < 0) {
        if (error) *error = acquireError;
        return nil;
    }
    return [[self alloc] initWithRootPath:rootPath
                              displayName:displayName
                                   handle:handle
                           ownsExtension:YES];
}

- (void)invalidate {
    if (self.ownsExtension && self.handle >= 0) {
        WQReleaseAccess(self.handle);
        self.handle = -1;
        self.ownsExtension = NO;
    }
}

- (void)dealloc {
    [self invalidate];
}

@end
