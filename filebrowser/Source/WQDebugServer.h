// WQFileBrowser PC debug server.
//
// A loopback-only HTTP/1.1 JSON API used to inspect and modify reachable
// container files from a PC over USB port forwarding. This file is part of
// WQFileBrowser (GPL-3.0); see LICENSE.
//
// Security model:
//   * The listener binds 127.0.0.1 only (never the LAN). PC access requires
//     `pymobiledevice3 usbmux forward` over a trusted USB connection.
//   * Every /api route requires the random per-install token, supplied as
//     X-WQ-Token, Authorization: Bearer, or (for curl convenience) ?token=.
//   * The token is generated with arc4random_buf and persisted in
//     NSUserDefaults under WQDebugServerTokenDefaultsKey. It is never logged.
//   * Filesystem access still goes through WQResolveContainerRoot() and
//     WQAcquireAccess()/WQReleaseAccess(); the sandbox extension is the real
//     boundary. Paths outside known container roots are rejected.

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Default loopback TCP port (also the port the PC forwards to the device).
extern NSInteger const WQDebugServerDefaultPort;

/// NSUserDefaults key holding the persistent random access token.
extern NSString * const WQDebugServerTokenDefaultsKey;

/// Posted on the main queue when the server starts/stops, fails to start, or
/// rotates its token. `object` is the WQDebugServer instance.
extern NSNotificationName const WQDebugServerStateDidChangeNotification;

/// Loopback-only (127.0.0.1) HTTP/1.1 JSON debug API.
///
/// The server is a process-wide singleton. AppDelegate should call
/// `[[WQDebugServer shared] startIfNeeded]` at launch; the "PC 调试接口" screen
/// (PCDebugViewController) can stop/start it and rotate the token. The server
/// keeps accepting requests until `stop` is called (or the app is suspended).
/// Request handling is serialized on an internal queue, so sandbox extension
/// acquire/release and WQIndex builds never overlap.
@interface WQDebugServer : NSObject

+ (instancetype)shared;

/// YES while the listener is bound and accepting connections.
@property (nonatomic, readonly, getter=isRunning) BOOL running;

/// Loopback port the server binds (and attempts to bind while stopped).
@property (nonatomic, readonly) NSInteger port;

/// Current random access token (48 lowercase hex characters). Generated and
/// persisted on first use; never hard-coded or logged.
@property (nonatomic, copy, readonly) NSString *token;

/// Human-readable reason the last start/accept attempt failed, or nil.
/// Cleared when `startIfNeeded` succeeds or `stop` is called explicitly.
@property (nonatomic, copy, readonly, nullable) NSString *lastError;

/// Starts the listener if it is not already running. Bind is loopback-only
/// (127.0.0.1:<port>) with SO_REUSEADDR. Safe to call repeatedly from the main
/// thread. Returns NO and sets `lastError` when the port cannot be bound (for
/// example because another process owns 8787). Does not acquire any sandbox
/// extension and does not build the index.
- (BOOL)startIfNeeded;

/// Stops accepting new connections and releases the loopback port. Waits
/// briefly (up to ~3 s) for the accept thread to exit. An in-flight request is
/// allowed to finish. Safe to call when already stopped.
- (void)stop;

/// Generates a new random token, persists it immediately and makes the old
/// token invalid for subsequent requests. The listener is left running.
/// Posted WQDebugServerStateDidChangeNotification on the main queue.
- (void)invalidateToken;

@end

NS_ASSUME_NONNULL_END
