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
