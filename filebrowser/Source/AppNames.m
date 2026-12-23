// LaunchServices display-name lookup, informed by Regitela's AppNames helper
// (ichitaso, GPL-3.0). This file is part of WQFileBrowser (GPL-3.0).

#import "AppNames.h"
#import <dispatch/dispatch.h>

// Best-effort LaunchServices lookup. The private classes are resolved at runtime,
// so the app links only public frameworks and falls back to bundle identifiers.
@interface NSObject (WQPrivateLaunchServices)
+ (id)defaultWorkspace;
- (NSArray *)allApplications;
- (NSArray *)allInstalledApplications;
- (NSString *)applicationIdentifier;
- (NSString *)bundleIdentifier;
- (NSString *)localizedName;
@end

static NSDictionary<NSString *, NSString *> *gAppNames = nil;

static void WQBuildAppNames(void) {
    NSMutableDictionary<NSString *, NSString *> *map = [NSMutableDictionary dictionary];

    Class workspaceClass = NSClassFromString(@"LSApplicationWorkspace");
    id workspace = workspaceClass ? [(id)workspaceClass defaultWorkspace] : nil;
    if (workspace) {
        NSArray *apps = nil;
        if ([workspace respondsToSelector:@selector(allApplications)]) {
            apps = [workspace allApplications];
        }
        if (apps.count == 0 && [workspace respondsToSelector:@selector(allInstalledApplications)]) {
            apps = [workspace allInstalledApplications];
        }

        for (id proxy in apps) {
            NSString *bundleID = nil;
            if ([proxy respondsToSelector:@selector(applicationIdentifier)]) {
                bundleID = [proxy applicationIdentifier];
            }
            if (bundleID.length == 0 && [proxy respondsToSelector:@selector(bundleIdentifier)]) {
                bundleID = [proxy bundleIdentifier];
            }
            NSString *name = nil;
            if ([proxy respondsToSelector:@selector(localizedName)]) {
                name = [proxy localizedName];
            }
            if (bundleID.length > 0 && name.length > 0) {
                map[bundleID] = name;
            }
        }
    }

    gAppNames = [map copy];
    NSLog(@"[WQFileBrowser] app display names: %lu", (unsigned long)gAppNames.count);
}

NSString *WQDisplayNameForIdentifier(NSString *identifier) {
    if (identifier.length == 0) return nil;

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        WQBuildAppNames();
    });

    NSString *name = gAppNames[identifier];
    if (name.length > 0) return name;

    for (NSString *prefix in @[@"group.", @"systemgroup."]) {
        if ([identifier hasPrefix:prefix]) {
            NSString *suffix = [identifier substringFromIndex:prefix.length];
            name = gAppNames[suffix];
            if (name.length > 0) {
                return [NSString stringWithFormat:@"%@ (Group)", name];
            }
        }
    }
    return nil;
}
