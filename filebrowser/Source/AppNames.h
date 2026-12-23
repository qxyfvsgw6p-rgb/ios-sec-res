#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Returns a localized app display name for a bundle identifier or an app-group
/// identifier when one can be found via LaunchServices. Returns nil otherwise.
/// The lookup is best-effort and never required for file operations.
NSString * _Nullable WQDisplayNameForIdentifier(NSString * _Nullable identifier);

NS_ASSUME_NONNULL_END
