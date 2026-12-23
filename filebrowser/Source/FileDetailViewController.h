#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@class WQSession;

@interface FileDetailViewController : UIViewController

- (instancetype)initWithSession:(WQSession *)session path:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
