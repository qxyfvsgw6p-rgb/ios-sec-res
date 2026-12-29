#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Global keyword search over container names/keywords and every reachable
/// file/directory discovered by WQIndex. The scope selector switches between
/// "容器" (fast, no file scan) and "文件" (recursive index).
@interface SearchIndexViewController : UIViewController

- (instancetype)init;

@end

NS_ASSUME_NONNULL_END
