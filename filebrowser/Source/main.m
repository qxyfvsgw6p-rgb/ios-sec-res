#import <UIKit/UIKit.h>
#import "RootsViewController.h"
#import "WQDebugServer.h"

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation AppDelegate

- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    self.window.tintColor = [UIColor systemBlueColor];

    RootsViewController *root = [[RootsViewController alloc] init];
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:root];
    self.window.rootViewController = nav;
    [self.window makeKeyAndVisible];

    // Loopback-only PC debug API (127.0.0.1:8787). PC reaches it through
    // `pymobiledevice3 usbmux forward`; every route requires the random token.
    [[WQDebugServer shared] startIfNeeded];

    NSLog(@"[WQFileBrowser] launched on %@ %@", [[UIDevice currentDevice] systemName], [[UIDevice currentDevice] systemVersion]);
    return YES;
}

@end

int main(int argc, char *argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
