// WQFileBrowser PC debug screen.
//
// "PC 调试接口": status, loopback endpoint, token, start/stop switch, copy
// buttons for the USB port-forward and client commands, and index cache reset.
// This file is part of WQFileBrowser (GPL-3.0); see LICENSE.

#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Push this controller from RootsViewController; the lead wires the row and
/// starts the server from AppDelegate via [[WQDebugServer shared] startIfNeeded].
@interface PCDebugViewController : UIViewController

- (instancetype)init;

@end

NS_ASSUME_NONNULL_END
