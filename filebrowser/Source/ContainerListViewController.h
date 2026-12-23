#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

@interface ContainerListViewController : UITableViewController

- (instancetype)initWithTitle:(NSString *)title
                   parentPath:(NSString *)parentPath
             directlyListable:(BOOL)directlyListable;

@end

NS_ASSUME_NONNULL_END
