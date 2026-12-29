// WQFileBrowser PC debug server implementation.
//
// Loopback-only (127.0.0.1) HTTP/1.1 JSON API for PC-side inspection. The
// implementation uses Foundation and POSIX sockets only; it has no UIKit
// dependency of its own. Request handling is serialized on a single queue so
// sandbox extension acquire/release and WQIndex builds never overlap.
//
// This file is part of WQFileBrowser (GPL-3.0); see LICENSE.

#import "WQDebugServer.h"
#import "AppNames.h"
#import "WQCore.h"
#import "WQIndex.h"
#import "WQUtils.h"

#import <arpa/inet.h>
#import <errno.h>
#import <fcntl.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <poll.h>
#import <stdint.h>
#import <stdlib.h>
#import <string.h>
#import <sys/socket.h>
#import <sys/stat.h>
#import <sys/time.h>
#import <unistd.h>

NSInteger const WQDebugServerDefaultPort = 8787;
NSString * const WQDebugServerTokenDefaultsKey = @"WQDebugServerToken";
NSNotificationName const WQDebugServerStateDidChangeNotification = @"WQDebugServerStateDidChangeNotification";

static NSString * const WQDebugErrorDomain = @"WQDebugServerError";
static const NSUInteger WQMaxHeaderBytes = 64u * 1024u;
static const unsigned long long WQMaxBodyBytes = 128ull * 1024ull * 1024ull;
static const NSUInteger WQMaxLogTail = 5000u;
static const NSUInteger WQMaxDrainBytes = 4u * 1024u * 1024u;
static const int WQRequestTimeoutSeconds = 60;

#pragma mark - Small helpers

static NSString *WQAppVersionString(void) {
    NSString *version = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"];
    return version.length > 0 ? version : @"unknown";
}

static NSISO8601DateFormatter *WQISO8601Formatter(void) {
    static NSISO8601DateFormatter *formatter = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        formatter = [[NSISO8601DateFormatter alloc] init];
        formatter.formatOptions = NSISO8601DateFormatWithInternetDateTime | NSISO8601DateFormatWithFractionalSeconds;
        formatter.timeZone = [NSTimeZone timeZoneWithAbbreviation:@"UTC"];
    });
    return formatter;
}

static id WQJSONDateValue(NSDate *date) {
    if (!date) return [NSNull null];
    NSString *text = [WQISO8601Formatter() stringFromDate:date];
    return text.length > 0 ? text : (id)[NSNull null];
}

static id WQJSONUnixDateValue(NSDate *date) {
    if (!date) return [NSNull null];
    return @([date timeIntervalSince1970]);
}

static NSString *WQGenerateRandomToken(void) {
    uint8_t bytes[24];
    arc4random_buf(bytes, sizeof(bytes));
    NSMutableString *token = [NSMutableString stringWithCapacity:sizeof(bytes) * 2];
    for (size_t i = 0; i < sizeof(bytes); i++) {
        [token appendFormat:@"%02x", (unsigned int)bytes[i]];
    }
    return token;
}

static BOOL WQTokenLooksValid(NSString *token) {
    if (![token isKindOfClass:[NSString class]]) return NO;
    if (token.length < 24 || token.length > 256) return NO;
    for (NSUInteger i = 0; i < token.length; i++) {
        unichar c = [token characterAtIndex:i];
        BOOL hex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') || (c >= 'A' && c <= 'F');
        if (!hex) return NO;
    }
    return YES;
}

static BOOL WQTokenEqualsConstantTime(NSString *left, NSString *right) {
    if (left.length == 0 || right.length == 0) return NO;
    NSData *leftData = [left dataUsingEncoding:NSUTF8StringEncoding];
    NSData *rightData = [right dataUsingEncoding:NSUTF8StringEncoding];
    if (!leftData || !rightData || leftData.length != rightData.length) return NO;
    const uint8_t *leftBytes = leftData.bytes;
    const uint8_t *rightBytes = rightData.bytes;
    uint8_t difference = 0;
    for (NSUInteger i = 0; i < leftData.length; i++) {
        difference |= (uint8_t)(leftBytes[i] ^ rightBytes[i]);
    }
    return difference == 0;
}

static NSError *WQDebugError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:WQDebugErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"error"}];
}

static BOOL WQStringContainsNUL(NSString *string) {
    for (NSUInteger i = 0; i < string.length; i++) {
        if ([string characterAtIndex:i] == 0) return YES;
    }
    return NO;
}

static NSString *WQTrimmed(NSString *string) {
    return [string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

static NSString *WQURLDecode(NSString *raw, BOOL plusAsSpace) {
    if (raw == nil) return nil;
    NSString *work = plusAsSpace ? [raw stringByReplacingOccurrencesOfString:@"+" withString:@" "] : raw;
    return [work stringByRemovingPercentEncoding];
}

static BOOL WQParseDecimalULL(NSString *string, unsigned long long *outValue) {
    if (![string isKindOfClass:[NSString class]] || string.length == 0) return NO;
    const char *utf8 = string.UTF8String;
    if (utf8 == NULL) return NO;
    for (const char *cursor = utf8; *cursor != '\0'; cursor++) {
        if (*cursor < '0' || *cursor > '9') return NO;
    }
    errno = 0;
    char *end = NULL;
    unsigned long long value = strtoull(utf8, &end, 10);
    if (errno == ERANGE || end == NULL || *end != '\0') return NO;
    if (outValue) *outValue = value;
    return YES;
}

static BOOL WQParseUnsignedInteger(NSString *string, NSUInteger *outValue) {
    unsigned long long value = 0;
    if (!WQParseDecimalULL(string, &value)) return NO;
    if (value > (unsigned long long)NSUIntegerMax) return NO;
    if (outValue) *outValue = (NSUInteger)value;
    return YES;
}

static BOOL WQParseBoolParameter(NSString *string, BOOL *outValue) {
    if (![string isKindOfClass:[NSString class]]) return NO;
    NSString *value = [string lowercaseString];
    if ([value isEqualToString:@"1"] || [value isEqualToString:@"true"] ||
        [value isEqualToString:@"yes"] || [value isEqualToString:@"on"]) {
        if (outValue) *outValue = YES;
        return YES;
    }
    if ([value isEqualToString:@"0"] || [value isEqualToString:@"false"] ||
        [value isEqualToString:@"no"] || [value isEqualToString:@"off"]) {
        if (outValue) *outValue = NO;
        return YES;
    }
    return NO;
}

static NSString *WQHeaderSafeValue(NSString *value) {
    if (value.length == 0) return @"";
    NSMutableString *safe = [value mutableCopy];
    [safe replaceOccurrencesOfString:@"\r" withString:@" " options:0 range:NSMakeRange(0, safe.length)];
    [safe replaceOccurrencesOfString:@"\n" withString:@" " options:0 range:NSMakeRange(0, safe.length)];
    return safe;
}

static NSString *WQContentDispositionValue(NSString *filename) {
    if (filename.length == 0) return @"attachment";
    NSMutableString *ascii = [NSMutableString string];
    for (NSUInteger i = 0; i < filename.length; i++) {
        unichar c = [filename characterAtIndex:i];
        if (c >= 0x20 && c < 0x7f && c != '"' && c != '\\' && c != ';') {
            [ascii appendFormat:@"%C", c];
        } else {
            [ascii appendString:@"_"];
        }
    }
    if (ascii.length == 0) [ascii appendString:@"download"];

    NSData *utf8 = [filename dataUsingEncoding:NSUTF8StringEncoding] ?: [NSData data];
    NSMutableString *encoded = [NSMutableString string];
    const uint8_t *bytes = utf8.bytes;
    for (NSUInteger i = 0; i < utf8.length; i++) {
        uint8_t byte = bytes[i];
        BOOL unreserved = (byte >= 'A' && byte <= 'Z') || (byte >= 'a' && byte <= 'z') ||
                          (byte >= '0' && byte <= '9') || byte == '-' || byte == '.' ||
                          byte == '_' || byte == '~';
        if (unreserved) {
            [encoded appendFormat:@"%c", (int)byte];
        } else {
            [encoded appendFormat:@"%%%02X", (unsigned int)byte];
        }
    }
    return [NSString stringWithFormat:@"attachment; filename=\"%@\"; filename*=UTF-8''%@", ascii, encoded];
}

static NSString *WQHTTPReasonPhrase(NSInteger status) {
    switch (status) {
        case 200: return @"OK";
        case 400: return @"Bad Request";
        case 401: return @"Unauthorized";
        case 403: return @"Forbidden";
        case 404: return @"Not Found";
        case 405: return @"Method Not Allowed";
        case 408: return @"Request Timeout";
        case 409: return @"Conflict";
        case 413: return @"Payload Too Large";
        case 431: return @"Request Header Fields Too Large";
        case 500: return @"Internal Server Error";
        case 507: return @"Insufficient Storage";
        default: return status >= 500 ? @"Server Error" : @"Error";
    }
}

static BOOL WQFindHeaderTerminator(NSData *data, NSUInteger *outEnd) {
    const uint8_t *bytes = data.bytes;
    NSUInteger length = data.length;
    if (!bytes || length < 2) return NO;
    for (NSUInteger i = 0; i < length; i++) {
        if (bytes[i] == '\n') {
            if (i + 1 < length && bytes[i + 1] == '\n') {
                if (outEnd) *outEnd = i + 2;
                return YES;
            }
        } else if (bytes[i] == '\r') {
            if (i + 3 < length && bytes[i + 1] == '\n' && bytes[i + 2] == '\r' && bytes[i + 3] == '\n') {
                if (outEnd) *outEnd = i + 4;
                return YES;
            }
        }
    }
    return NO;
}

static NSString *WQLogSafePath(NSString *path) {
    if (path.length == 0) return @"-";
    NSString *safe = path;
    if (safe.length > 120) {
        safe = [[safe substringToIndex:120] stringByAppendingString:@"..."];
    }
    NSMutableString *result = [safe mutableCopy];
    [result replaceOccurrencesOfString:@"\r" withString:@" " options:0 range:NSMakeRange(0, result.length)];
    [result replaceOccurrencesOfString:@"\n" withString:@" " options:0 range:NSMakeRange(0, result.length)];
    return result;
}

static NSDictionary<NSString *, NSString *> *WQCleanAliases(NSDictionary *raw) {
    NSMutableDictionary<NSString *, NSString *> *clean = [NSMutableDictionary dictionary];
    if ([raw isKindOfClass:[NSDictionary class]]) {
        for (id key in raw) {
            id value = raw[key];
            if ([key isKindOfClass:[NSString class]] && [value isKindOfClass:[NSString class]]) {
                clean[(NSString *)key] = (NSString *)value;
            }
        }
    }
    return [clean copy];
}

#pragma mark - Internal model objects

typedef NS_ENUM(NSInteger, WQHeaderReadResult) {
    WQHeaderReadOK = 0,
    WQHeaderReadTooLarge,
    WQHeaderReadClosed,
    WQHeaderReadTimeout,
    WQHeaderReadFailed,
};

@interface WQDebugRequest : NSObject
@property (nonatomic, copy) NSString *method;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *query;
@property (nonatomic, copy) NSDictionary<NSString *, NSString *> *headers;
@property (nonatomic, strong) NSData *body;
@end

@implementation WQDebugRequest
- (instancetype)init {
    self = [super init];
    if (self) {
        _method = @"";
        _path = @"";
        _query = @{};
        _headers = @{};
        _body = [NSData data];
    }
    return self;
}
@end

@interface WQDebugResponse : NSObject
@property (nonatomic, assign) NSInteger status;
@property (nonatomic, strong) NSData *body;
@property (nonatomic, copy) NSString *contentType;
@property (nonatomic, copy, nullable) NSString *downloadFilename;
@property (nonatomic, copy, nullable) NSDictionary<NSString *, NSString *> *additionalHeaders;
+ (instancetype)jsonObject:(id)object;
+ (instancetype)jsonObject:(id)object status:(NSInteger)status;
+ (instancetype)errorMessage:(NSString *)message status:(NSInteger)status;
+ (instancetype)fileData:(NSData *)data filename:(NSString *)filename;
@end

@implementation WQDebugResponse
- (instancetype)init {
    self = [super init];
    if (self) {
        _status = 200;
        _body = [NSData data];
        _contentType = @"application/json; charset=utf-8";
    }
    return self;
}
+ (instancetype)jsonObject:(id)object {
    return [self jsonObject:object status:200];
}
+ (instancetype)jsonObject:(id)object status:(NSInteger)status {
    WQDebugResponse *response = [[self alloc] init];
    response.status = status;
    id payload = object ?: @{@"ok": @NO, @"error": @"internal error: empty response"};
    NSError *error = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:payload options:0 error:&error];
    if (data) {
        response.body = data;
    } else {
        response.status = 500;
        response.body = [@"{\"ok\":false,\"error\":\"internal error: cannot encode JSON response\"}" dataUsingEncoding:NSUTF8StringEncoding];
        WQDebugLog(@"debug server JSON encode failed: %@", error.localizedDescription ?: @"unknown");
    }
    return response;
}
+ (instancetype)errorMessage:(NSString *)message status:(NSInteger)status {
    NSString *text = message.length > 0 ? message : @"error";
    return [self jsonObject:@{@"ok": @NO, @"error": text} status:status];
}
+ (instancetype)fileData:(NSData *)data filename:(NSString *)filename {
    WQDebugResponse *response = [[self alloc] init];
    response.status = 200;
    response.body = data ?: [NSData data];
    response.contentType = @"application/octet-stream";
    response.downloadFilename = filename;
    return response;
}
@end

@interface WQResolvedTarget : NSObject
@property (nonatomic, copy) NSString *path;
@property (nonatomic, copy) NSString *root;
@property (nonatomic, assign) BOOL needsExtension;
@property (nonatomic, assign) int64_t handle;
- (void)releaseAccess;
@end

@implementation WQResolvedTarget
- (instancetype)init {
    self = [super init];
    if (self) {
        _path = @"";
        _root = @"";
        _handle = -1;
    }
    return self;
}
- (void)releaseAccess {
    if (self.handle >= 0) {
        WQReleaseAccess(self.handle);
        self.handle = -1;
    }
}
- (void)dealloc {
    [self releaseAccess];
}
@end

typedef WQDebugResponse * (^WQTargetsBlock)(NSArray<WQResolvedTarget *> *targets);

#pragma mark - Server

@interface WQDebugServer () {
    NSCondition *_lock;
    NSLock *_tokenLock;
    dispatch_queue_t _handlerQueue;
    int _listenFD;
    NSThread *_acceptThread;
    NSUInteger _generation;
    BOOL _running;
    NSInteger _port;
    NSString *_token;
    NSString *_lastError;
}
- (BOOL)isRunning;
- (NSInteger)port;
- (NSString *)token;
- (NSString *)lastError;
- (NSString *)loadOrCreateToken;
- (void)postStateDidChange;
- (void)configureClientSocket:(int)fd;
- (void)acceptLoop:(NSArray<NSNumber *> *)arguments;
- (void)finishAcceptLoopForGeneration:(NSUInteger)generation
                             listenFD:(int)listenFD
                                fatal:(BOOL)fatal
                              message:(NSString *)message;
- (void)handleConnection:(int)clientFD;
- (void)processConnection:(int)clientFD;
- (WQHeaderReadResult)readHeadersFromFD:(int)fd
                             intoBuffer:(NSMutableData *)buffer
                              headerEnd:(NSUInteger *)outHeaderEnd;
- (WQDebugRequest *)parseRequestHeaderData:(NSData *)data errorMessage:(NSString **)errorMessage;
- (NSData *)readBodyFromFD:(int)fd
               initialData:(NSData *)initialData
                  expected:(unsigned long long)expected
              errorMessage:(NSString **)errorMessage
               errorStatus:(NSInteger *)errorStatus;
- (BOOL)writeAllBytes:(const void *)bytes length:(NSUInteger)length toFD:(int)fd;
- (BOOL)writeResponse:(WQDebugResponse *)response toFD:(int)fd;
- (void)finishConnection:(int)fd drain:(BOOL)drain;
- (void)sendErrorResponse:(WQDebugResponse *)response toFD:(int)fd drain:(BOOL)drain;
- (BOOL)isAuthorizedForRequest:(WQDebugRequest *)request;
- (WQDebugResponse *)routeRequest:(WQDebugRequest *)request;
- (WQDebugResponse *)methodNotAllowedWithAllow:(NSString *)allow;
- (WQDebugResponse *)handlePing;
- (WQDebugResponse *)handleContainers;
- (WQDebugResponse *)handleList:(WQDebugRequest *)request;
- (WQDebugResponse *)handleRead:(WQDebugRequest *)request;
- (WQDebugResponse *)handleWrite:(WQDebugRequest *)request;
- (WQDebugResponse *)handleMkdir:(WQDebugRequest *)request;
- (WQDebugResponse *)handleDelete:(WQDebugRequest *)request;
- (WQDebugResponse *)handleRename:(WQDebugRequest *)request;
- (WQDebugResponse *)handleCopy:(WQDebugRequest *)request;
- (WQDebugResponse *)handleMove:(WQDebugRequest *)request;
- (WQDebugResponse *)handleSearch:(WQDebugRequest *)request;
- (WQDebugResponse *)handleFiles:(WQDebugRequest *)request;
- (WQDebugResponse *)handleAliasesGet;
- (WQDebugResponse *)handleAliasesPost:(WQDebugRequest *)request;
- (WQDebugResponse *)handleLogs:(WQDebugRequest *)request;
- (WQDebugResponse *)handleIndex:(WQDebugRequest *)request;
- (WQResolvedTarget *)resolveRawPath:(NSString *)rawPath error:(NSError **)error;
- (BOOL)acquireTargets:(NSArray<WQResolvedTarget *> *)targets error:(NSError **)error;
- (WQDebugResponse *)withTargets:(NSArray<NSString *> *)rawPaths block:(WQTargetsBlock)block;
- (NSString *)accessBoundaryForTarget:(WQResolvedTarget *)target;
- (BOOL)source:(WQResolvedTarget *)source sharesContainerWithDestination:(WQResolvedTarget *)destination;
- (WQDebugResponse *)validateTransferSource:(WQResolvedTarget *)source
                                destination:(WQResolvedTarget *)destination
                                     isMove:(BOOL)isMove;
- (WQDebugResponse *)errorResponseForError:(NSError *)error
                                  fallback:(NSString *)fallback
                            fallbackStatus:(NSInteger)fallbackStatus;
- (WQDebugResponse *)posixErrorResponse:(int)code action:(NSString *)action path:(NSString *)path;
- (NSInteger)statusForError:(NSError *)error;
- (NSInteger)statusForPOSIXError:(int)code;
- (NSDictionary *)currentIndexSummary;
- (NSDictionary *)jsonForFileEntry:(WQFileEntry *)entry;
- (NSDictionary *)jsonForContainerInfo:(WQContainerInfo *)info;
- (NSDictionary *)jsonForListEntry:(NSDictionary<NSString *, id> *)entry;
@end

@implementation WQDebugServer

+ (instancetype)shared {
    static WQDebugServer *shared = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        shared = [[WQDebugServer alloc] init];
    });
    return shared;
}

- (instancetype)init {
    self = [super init];
    if (self) {
        _lock = [[NSCondition alloc] init];
        _tokenLock = [[NSLock alloc] init];
        _handlerQueue = dispatch_queue_create("com.iosaresearch.wqfilebrowser.debugserver", DISPATCH_QUEUE_SERIAL);
        _listenFD = -1;
        _port = WQDebugServerDefaultPort;
        _token = [self loadOrCreateToken];
    }
    return self;
}

#pragma mark - Public state

- (BOOL)isRunning {
    [_lock lock];
    BOOL running = _running;
    [_lock unlock];
    return running;
}

- (NSInteger)port {
    return _port;
}

- (NSString *)token {
    [_tokenLock lock];
    NSString *token = _token;
    [_tokenLock unlock];
    return token ?: @"";
}

- (NSString *)lastError {
    [_lock lock];
    NSString *error = _lastError;
    [_lock unlock];
    return error;
}

- (NSString *)loadOrCreateToken {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id stored = [defaults objectForKey:WQDebugServerTokenDefaultsKey];
    if ([stored isKindOfClass:[NSString class]] && WQTokenLooksValid((NSString *)stored)) {
        return [(NSString *)stored copy];
    }
    NSString *token = WQGenerateRandomToken();
    [defaults setObject:token forKey:WQDebugServerTokenDefaultsKey];
    return token;
}

- (void)invalidateToken {
    NSString *token = WQGenerateRandomToken();
    [_tokenLock lock];
    _token = token;
    [_tokenLock unlock];
    [[NSUserDefaults standardUserDefaults] setObject:token forKey:WQDebugServerTokenDefaultsKey];
    WQDebugLog(@"debug server token rotated");
    [self postStateDidChange];
}

- (void)postStateDidChange {
    dispatch_async(dispatch_get_main_queue(), ^{
        [[NSNotificationCenter defaultCenter] postNotificationName:WQDebugServerStateDidChangeNotification object:self];
    });
}

#pragma mark - Start / stop

- (BOOL)startIfNeeded {
    [_lock lock];
    if (_running) {
        [_lock unlock];
        return YES;
    }
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
    while (_acceptThread != nil) {
        if (![_lock waitUntilDate:deadline]) break;
    }
    if (_acceptThread != nil) {
        _lastError = @"previous listener thread did not exit";
        [_lock unlock];
        [self postStateDidChange];
        return NO;
    }
    _lastError = nil;

    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        _lastError = [NSString stringWithFormat:@"socket() failed: %s", strerror(errno)];
        [_lock unlock];
        WQDebugLog(@"debug server start failed: %@", _lastError);
        [self postStateDidChange];
        return NO;
    }
    int one = 1;
    (void)setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));
    (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));

    struct sockaddr_in address;
    memset(&address, 0, sizeof(address));
    address.sin_len = (uint8_t)sizeof(address);
    address.sin_family = AF_INET;
    address.sin_port = htons((uint16_t)_port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);

    BOOL failed = NO;
    if (bind(fd, (const struct sockaddr *)&address, sizeof(address)) != 0) {
        _lastError = [NSString stringWithFormat:@"cannot bind 127.0.0.1:%ld: %s", (long)_port, strerror(errno)];
        failed = YES;
    } else if (listen(fd, 16) != 0) {
        _lastError = [NSString stringWithFormat:@"cannot listen on 127.0.0.1:%ld: %s", (long)_port, strerror(errno)];
        failed = YES;
    }
    if (failed) {
        close(fd);
        [_lock unlock];
        WQDebugLog(@"debug server start failed: %@", _lastError);
        [self postStateDidChange];
        return NO;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) (void)fcntl(fd, F_SETFL, flags | O_NONBLOCK);

    _listenFD = fd;
    _running = YES;
    _generation += 1;
    NSUInteger generation = _generation;
    NSThread *thread = [[NSThread alloc] initWithTarget:self
                                                selector:@selector(acceptLoop:)
                                                  object:@[@(generation), @(fd)]];
    thread.name = @"WQDebugServerAccept";
    _acceptThread = thread;
    [_lock unlock];

    [thread start];
    WQDebugLog(@"debug server listening on 127.0.0.1:%ld (token required)", (long)_port);
    [self postStateDidChange];
    return YES;
}

- (void)stop {
    BOOL wasRunning = NO;
    [_lock lock];
    wasRunning = _running;
    if (_running || _acceptThread != nil) {
        _running = NO;
        _generation += 1;
        _listenFD = -1;
        _lastError = nil;
        NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:3.0];
        while (_acceptThread != nil) {
            if (![_lock waitUntilDate:deadline]) break;
        }
    }
    [_lock unlock];
    if (wasRunning) {
        WQDebugLog(@"debug server stopped");
        [self postStateDidChange];
    }
}

#pragma mark - Accept loop

- (void)configureClientSocket:(int)fd {
    int one = 1;
    (void)setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
    (void)setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct timeval timeout;
    timeout.tv_sec = WQRequestTimeoutSeconds;
    timeout.tv_usec = 0;
    (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
    (void)setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, sizeof(timeout));
    int flags = fcntl(fd, F_GETFL, 0);
    if (flags >= 0) (void)fcntl(fd, F_SETFL, flags & ~O_NONBLOCK);
}

- (void)acceptLoop:(NSArray<NSNumber *> *)arguments {
    NSUInteger generation = arguments.count > 0 ? arguments[0].unsignedIntegerValue : 0;
    int listenFD = arguments.count > 1 ? arguments[1].intValue : -1;
    BOOL fatal = NO;
    NSString *fatalMessage = nil;
    if (listenFD < 0) {
        [self finishAcceptLoopForGeneration:generation listenFD:listenFD fatal:YES message:@"no listening socket"];
        return;
    }

    for (;;) {
        @autoreleasepool {
            BOOL active = NO;
            [_lock lock];
            active = (_running && _generation == generation);
            [_lock unlock];
            if (!active) break;

            struct pollfd descriptor;
            descriptor.fd = listenFD;
            descriptor.events = POLLIN;
            descriptor.revents = 0;
            int pollResult = poll(&descriptor, 1, 200);
            if (pollResult < 0) {
                if (errno == EINTR) continue;
                fatal = YES;
                fatalMessage = [NSString stringWithFormat:@"poll() failed: %s", strerror(errno)];
                break;
            }
            if (pollResult == 0) continue;
            if (descriptor.revents & (POLLERR | POLLHUP | POLLNVAL)) {
                BOOL stillActive = NO;
                [_lock lock];
                stillActive = (_running && _generation == generation);
                [_lock unlock];
                if (!stillActive) break;
                fatal = YES;
                fatalMessage = @"listening socket reported an error";
                break;
            }
            if (!(descriptor.revents & POLLIN)) continue;

            int clientFD = accept(listenFD, NULL, NULL);
            if (clientFD < 0) {
                int acceptError = errno;
                if (acceptError == EINTR || acceptError == EAGAIN || acceptError == EWOULDBLOCK ||
                    acceptError == ECONNABORTED) {
                    continue;
                }
                if (acceptError == EMFILE || acceptError == ENFILE || acceptError == ENOBUFS || acceptError == ENOMEM) {
                    usleep(100 * 1000);
                    continue;
                }
                fatal = YES;
                fatalMessage = [NSString stringWithFormat:@"accept() failed: %s", strerror(acceptError)];
                break;
            }
            [self configureClientSocket:clientFD];
            dispatch_async(_handlerQueue, ^{
                [self handleConnection:clientFD];
            });
        }
    }
    [self finishAcceptLoopForGeneration:generation listenFD:listenFD fatal:fatal message:(fatalMessage ?: @"")];
}

- (void)finishAcceptLoopForGeneration:(NSUInteger)generation
                             listenFD:(int)listenFD
                                fatal:(BOOL)fatal
                              message:(NSString *)message {
    if (listenFD >= 0) close(listenFD);
    BOOL changed = NO;
    [_lock lock];
    if (_generation == generation) {
        if (_listenFD == listenFD) _listenFD = -1;
        if (_running) {
            _running = NO;
            changed = YES;
        }
        if (fatal) {
            _lastError = message.length > 0 ? message : @"listener stopped unexpectedly";
            changed = YES;
        }
    }
    if (_acceptThread == [NSThread currentThread]) {
        _acceptThread = nil;
    }
    [_lock broadcast];
    [_lock unlock];
    if (changed) {
        if (fatal) {
            WQDebugLog(@"debug server listener failed: %@", message.length > 0 ? message : @"unknown error");
        }
        [self postStateDidChange];
    }
}

#pragma mark - Connection handling

- (void)handleConnection:(int)clientFD {
    @autoreleasepool {
        [self processConnection:clientFD];
        close(clientFD);
    }
}

- (void)processConnection:(int)clientFD {
    NSTimeInterval started = [NSDate timeIntervalSinceReferenceDate];
    NSMutableData *buffer = [NSMutableData data];
    NSUInteger headerEnd = 0;
    WQHeaderReadResult headerResult = [self readHeadersFromFD:clientFD intoBuffer:buffer headerEnd:&headerEnd];
    if (headerResult != WQHeaderReadOK) {
        if (headerResult == WQHeaderReadClosed && buffer.length == 0) return;
        NSInteger status = 400;
        NSString *message = @"connection closed before request headers completed";
        if (headerResult == WQHeaderReadTooLarge) {
            status = 431;
            message = @"request headers too large (limit 64 KiB)";
        } else if (headerResult == WQHeaderReadTimeout) {
            status = 408;
            message = @"timed out waiting for request headers";
        } else if (headerResult == WQHeaderReadFailed) {
            status = 500;
            message = @"failed to read request headers";
        }
        [self sendErrorResponse:[WQDebugResponse errorMessage:message status:status] toFD:clientFD drain:YES];
        return;
    }

    NSData *headerData = [buffer subdataWithRange:NSMakeRange(0, headerEnd)];
    NSData *initialBody = [buffer subdataWithRange:NSMakeRange(headerEnd, buffer.length - headerEnd)];
    NSString *parseError = nil;
    WQDebugRequest *request = [self parseRequestHeaderData:headerData errorMessage:&parseError];
    if (!request) {
        NSString *message = parseError.length > 0 ? parseError : @"malformed request";
        [self sendErrorResponse:[WQDebugResponse errorMessage:message status:400] toFD:clientFD drain:YES];
        return;
    }

    if (![self isAuthorizedForRequest:request]) {
        WQDebugResponse *unauthorized = [WQDebugResponse errorMessage:@"unauthorized: missing or invalid token" status:401];
        unauthorized.additionalHeaders = @{@"WWW-Authenticate": @"Bearer realm=\"WQDebugServer\""};
        WQDebugLog(@"api unauthorized %@ %@", request.method, WQLogSafePath(request.path));
        [self sendErrorResponse:unauthorized toFD:clientFD drain:YES];
        return;
    }

    NSString *transferEncoding = request.headers[@"transfer-encoding"];
    if (transferEncoding.length > 0 && ![[transferEncoding lowercaseString] isEqualToString:@"identity"]) {
        [self sendErrorResponse:[WQDebugResponse errorMessage:@"unsupported Transfer-Encoding; send a Content-Length instead" status:400] toFD:clientFD drain:YES];
        return;
    }
    unsigned long long contentLength = 0;
    NSString *contentLengthHeader = request.headers[@"content-length"];
    if (contentLengthHeader.length > 0) {
        if (!WQParseDecimalULL(contentLengthHeader, &contentLength)) {
            [self sendErrorResponse:[WQDebugResponse errorMessage:@"invalid Content-Length header" status:400] toFD:clientFD drain:YES];
            return;
        }
    }
    if (contentLength > WQMaxBodyBytes) {
        [self sendErrorResponse:[WQDebugResponse errorMessage:@"request body too large (limit 128 MiB)" status:413] toFD:clientFD drain:YES];
        return;
    }

    NSString *expect = request.headers[@"expect"];
    if (contentLength > 0 && expect.length > 0 && [[expect lowercaseString] containsString:@"100-continue"]) {
        static const char continueResponse[] = "HTTP/1.1 100 Continue\r\n\r\n";
        if (![self writeAllBytes:continueResponse length:sizeof(continueResponse) - 1 toFD:clientFD]) {
            [self finishConnection:clientFD drain:NO];
            return;
        }
    }

    NSString *bodyError = nil;
    NSInteger bodyStatus = 400;
    NSData *body = [self readBodyFromFD:clientFD initialData:initialBody expected:contentLength errorMessage:&bodyError errorStatus:&bodyStatus];
    if (!body) {
        WQDebugLog(@"api body error %@ %@ -> %ld", request.method, WQLogSafePath(request.path), (long)bodyStatus);
        NSString *message = bodyError.length > 0 ? bodyError : @"failed to read request body";
        [self sendErrorResponse:[WQDebugResponse errorMessage:message status:bodyStatus] toFD:clientFD drain:YES];
        return;
    }
    request.body = body;

    WQDebugResponse *response = nil;
    @try {
        response = [self routeRequest:request];
    } @catch (NSException *exception) {
        WQDebugLog(@"api exception %@ %@: %@", request.method, WQLogSafePath(request.path), exception.name);
        response = [WQDebugResponse errorMessage:@"internal server error" status:500];
    }
    if (!response) {
        response = [WQDebugResponse errorMessage:@"internal server error" status:500];
    }
    (void)[self writeResponse:response toFD:clientFD];
    [self finishConnection:clientFD drain:NO];
    NSTimeInterval elapsed = [NSDate timeIntervalSinceReferenceDate] - started;
    WQDebugLog(@"api %@ %@ -> %ld (%.0f ms)", request.method, WQLogSafePath(request.path), (long)response.status, elapsed * 1000.0);
}

- (WQHeaderReadResult)readHeadersFromFD:(int)fd
                             intoBuffer:(NSMutableData *)buffer
                              headerEnd:(NSUInteger *)outHeaderEnd {
    uint8_t chunk[4096];
    for (;;) {
        NSUInteger end = 0;
        if (WQFindHeaderTerminator(buffer, &end)) {
            if (end <= WQMaxHeaderBytes) {
                if (outHeaderEnd) *outHeaderEnd = end;
                return WQHeaderReadOK;
            }
            return WQHeaderReadTooLarge;
        }
        if (buffer.length > WQMaxHeaderBytes) return WQHeaderReadTooLarge;

        ssize_t received = recv(fd, chunk, sizeof(chunk), 0);
        if (received > 0) {
            [buffer appendBytes:chunk length:(NSUInteger)received];
            continue;
        }
        if (received == 0) return WQHeaderReadClosed;
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) return WQHeaderReadTimeout;
        return WQHeaderReadFailed;
    }
}

- (WQDebugRequest *)parseRequestHeaderData:(NSData *)data errorMessage:(NSString **)errorMessage {
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!text) text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
    if (text.length == 0) {
        if (errorMessage) *errorMessage = @"empty request";
        return nil;
    }

    NSMutableArray<NSString *> *lines = [NSMutableArray array];
    for (NSString *rawLine in [text componentsSeparatedByString:@"\n"]) {
        NSString *line = rawLine;
        if ([line hasSuffix:@"\r"]) line = [line substringToIndex:line.length - 1];
        if (line.length == 0) continue;
        [lines addObject:line];
    }
    if (lines.count == 0) {
        if (errorMessage) *errorMessage = @"empty request";
        return nil;
    }

    NSArray<NSString *> *rawTokens = [lines[0] componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    NSMutableArray<NSString *> *tokens = [NSMutableArray array];
    for (NSString *token in rawTokens) {
        if (token.length > 0) [tokens addObject:token];
    }
    if (tokens.count != 3) {
        if (errorMessage) *errorMessage = @"malformed request line";
        return nil;
    }
    NSString *method = tokens[0];
    NSString *target = tokens[1];
    NSString *version = tokens[2];
    if (![version isEqualToString:@"HTTP/1.1"] && ![version isEqualToString:@"HTTP/1.0"]) {
        if (errorMessage) *errorMessage = @"unsupported HTTP version (use HTTP/1.1)";
        return nil;
    }

    NSMutableDictionary<NSString *, NSString *> *headers = [NSMutableDictionary dictionary];
    for (NSUInteger i = 1; i < lines.count; i++) {
        NSString *line = lines[i];
        NSRange colon = [line rangeOfString:@":"];
        if (colon.location == NSNotFound) {
            if (errorMessage) *errorMessage = @"malformed header line";
            return nil;
        }
        NSString *name = WQTrimmed([line substringToIndex:colon.location]);
        NSString *value = WQTrimmed([line substringFromIndex:colon.location + 1]);
        if (name.length == 0) {
            if (errorMessage) *errorMessage = @"empty header name";
            return nil;
        }
        NSString *key = name.lowercaseString;
        NSString *existing = headers[key];
        if ([key isEqualToString:@"content-length"] && existing.length > 0 && ![existing isEqualToString:value]) {
            if (errorMessage) *errorMessage = @"conflicting Content-Length headers";
            return nil;
        }
        headers[key] = value;
    }

    if (![target hasPrefix:@"/"]) {
        if (errorMessage) *errorMessage = @"unsupported request target";
        return nil;
    }
    NSRange question = [target rangeOfString:@"?"];
    NSString *rawPath = question.location == NSNotFound ? target : [target substringToIndex:question.location];
    NSString *rawQuery = question.location == NSNotFound ? @"" : [target substringFromIndex:question.location + 1];
    NSString *path = WQURLDecode(rawPath, NO);
    if (path.length == 0) {
        if (errorMessage) *errorMessage = @"invalid percent-encoding in request path";
        return nil;
    }

    NSMutableDictionary<NSString *, NSString *> *query = [NSMutableDictionary dictionary];
    for (NSString *pair in [rawQuery componentsSeparatedByString:@"&"]) {
        if (pair.length == 0) continue;
        NSRange equals = [pair rangeOfString:@"="];
        NSString *rawKey = equals.location == NSNotFound ? pair : [pair substringToIndex:equals.location];
        NSString *rawValue = equals.location == NSNotFound ? @"" : [pair substringFromIndex:equals.location + 1];
        NSString *key = WQURLDecode(rawKey, YES);
        NSString *value = WQURLDecode(rawValue, YES);
        if (key == nil || value == nil) {
            if (errorMessage) *errorMessage = @"invalid percent-encoding in query string";
            return nil;
        }
        if (key.length > 0) query[key] = value;
    }

    WQDebugRequest *request = [[WQDebugRequest alloc] init];
    request.method = method;
    request.path = path;
    request.query = query;
    request.headers = headers;
    return request;
}

- (NSData *)readBodyFromFD:(int)fd
               initialData:(NSData *)initialData
                  expected:(unsigned long long)expected
              errorMessage:(NSString **)errorMessage
               errorStatus:(NSInteger *)errorStatus {
    if (expected == 0) return [NSData data];
    NSMutableData *body = [NSMutableData data];
    if (initialData.length > 0) {
        unsigned long long take = MIN((unsigned long long)initialData.length, expected);
        [body appendBytes:initialData.bytes length:(NSUInteger)take];
    }
    uint8_t chunk[16384];
    while ((unsigned long long)body.length < expected) {
        ssize_t received = recv(fd, chunk, sizeof(chunk), 0);
        if (received > 0) {
            unsigned long long remaining = expected - (unsigned long long)body.length;
            NSUInteger take = (NSUInteger)MIN((unsigned long long)received, remaining);
            [body appendBytes:chunk length:take];
            continue;
        }
        if (received == 0) {
            if (errorMessage) *errorMessage = @"request body ended early";
            if (errorStatus) *errorStatus = 400;
            return nil;
        }
        if (errno == EINTR) continue;
        if (errno == EAGAIN || errno == EWOULDBLOCK) {
            if (errorMessage) *errorMessage = @"timed out while reading request body";
            if (errorStatus) *errorStatus = 408;
            return nil;
        }
        if (errorMessage) *errorMessage = [NSString stringWithFormat:@"failed to read request body: %s", strerror(errno)];
        if (errorStatus) *errorStatus = 500;
        return nil;
    }
    return body;
}

- (BOOL)isAuthorizedForRequest:(WQDebugRequest *)request {
    NSString *presented = nil;
    NSString *headerToken = request.headers[@"x-wq-token"];
    if (headerToken.length > 0) {
        presented = WQTrimmed(headerToken);
    }
    if (presented.length == 0) {
        NSString *authorization = request.headers[@"authorization"];
        if (authorization.length > 0) {
            NSString *trimmedAuth = WQTrimmed(authorization);
            NSRange space = [trimmedAuth rangeOfString:@" "];
            if (space.location != NSNotFound) {
                NSString *scheme = [trimmedAuth substringToIndex:space.location];
                if ([scheme caseInsensitiveCompare:@"Bearer"] == NSOrderedSame) {
                    presented = WQTrimmed([trimmedAuth substringFromIndex:space.location + 1]);
                }
            }
        }
    }
    if (presented.length == 0) {
        presented = WQTrimmed(request.query[@"token"] ?: @"");
    }
    if (presented.length == 0) return NO;
    return WQTokenEqualsConstantTime(presented, self.token);
}

#pragma mark - Socket I/O

- (BOOL)writeAllBytes:(const void *)bytes length:(NSUInteger)length toFD:(int)fd {
    if (length == 0) return YES;
    if (bytes == NULL) return NO;
    const uint8_t *pointer = (const uint8_t *)bytes;
    NSUInteger remaining = length;
    while (remaining > 0) {
        ssize_t sent = send(fd, pointer, remaining, 0);
        if (sent > 0) {
            pointer += (NSUInteger)sent;
            remaining -= (NSUInteger)sent;
            continue;
        }
        if (sent < 0 && errno == EINTR) continue;
        return NO;
    }
    return YES;
}

- (BOOL)writeResponse:(WQDebugResponse *)response toFD:(int)fd {
    NSMutableString *head = [NSMutableString string];
    [head appendFormat:@"HTTP/1.1 %ld %@\r\n", (long)response.status, WQHTTPReasonPhrase(response.status)];
    [head appendString:@"Server: WQDebugServer\r\n"];
    [head appendString:@"Connection: close\r\n"];
    [head appendString:@"Cache-Control: no-store\r\n"];
    [head appendString:@"X-Content-Type-Options: nosniff\r\n"];
    [head appendFormat:@"Content-Type: %@\r\n", WQHeaderSafeValue(response.contentType)];
    if (response.downloadFilename.length > 0) {
        [head appendFormat:@"Content-Disposition: %@\r\n", WQContentDispositionValue(response.downloadFilename)];
    }
    [head appendFormat:@"Content-Length: %lu\r\n", (unsigned long)response.body.length];
    for (NSString *key in response.additionalHeaders) {
        NSString *value = response.additionalHeaders[key];
        if (key.length == 0 || value.length == 0) continue;
        [head appendFormat:@"%@: %@\r\n", WQHeaderSafeValue(key), WQHeaderSafeValue(value)];
    }
    [head appendString:@"\r\n"];

    NSData *headData = [head dataUsingEncoding:NSUTF8StringEncoding];
    if (![self writeAllBytes:headData.bytes length:headData.length toFD:fd]) return NO;
    if (response.body.length > 0) {
        if (![self writeAllBytes:response.body.bytes length:response.body.length toFD:fd]) return NO;
    }
    return YES;
}

- (void)finishConnection:(int)fd drain:(BOOL)drain {
    if (drain) {
        (void)shutdown(fd, SHUT_WR);
        struct timeval timeout;
        timeout.tv_sec = 0;
        timeout.tv_usec = 200 * 1000;
        (void)setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, sizeof(timeout));
        uint8_t scratch[16384];
        NSUInteger drained = 0;
        while (drained < WQMaxDrainBytes) {
            ssize_t received = recv(fd, scratch, sizeof(scratch), 0);
            if (received <= 0) break;
            drained += (NSUInteger)received;
        }
    } else {
        (void)shutdown(fd, SHUT_WR);
    }
}

- (void)sendErrorResponse:(WQDebugResponse *)response toFD:(int)fd drain:(BOOL)drain {
    BOOL wrote = [self writeResponse:response toFD:fd];
    [self finishConnection:fd drain:(wrote && drain)];
}

#pragma mark - Routing

- (WQDebugResponse *)methodNotAllowedWithAllow:(NSString *)allow {
    WQDebugResponse *response = [WQDebugResponse errorMessage:@"method not allowed" status:405];
    response.additionalHeaders = @{@"Allow": allow};
    return response;
}

- (WQDebugResponse *)routeRequest:(WQDebugRequest *)request {
    NSString *path = request.path;
    while (path.length > 1 && [path hasSuffix:@"/"]) {
        path = [path substringToIndex:path.length - 1];
    }
    BOOL isGET = [request.method isEqualToString:@"GET"];
    BOOL isPOST = [request.method isEqualToString:@"POST"];

    if ([path isEqualToString:@"/api/ping"]) {
        if (!isGET) return [self methodNotAllowedWithAllow:@"GET"];
        return [self handlePing];
    }
    if ([path isEqualToString:@"/api/containers"]) {
        if (!isGET) return [self methodNotAllowedWithAllow:@"GET"];
        return [self handleContainers];
    }
    if ([path isEqualToString:@"/api/list"]) {
        if (!isGET) return [self methodNotAllowedWithAllow:@"GET"];
        return [self handleList:request];
    }
    if ([path isEqualToString:@"/api/read"]) {
        if (!isGET) return [self methodNotAllowedWithAllow:@"GET"];
        return [self handleRead:request];
    }
    if ([path isEqualToString:@"/api/write"]) {
        if (!isPOST) return [self methodNotAllowedWithAllow:@"POST"];
        return [self handleWrite:request];
    }
    if ([path isEqualToString:@"/api/mkdir"]) {
        if (!isPOST) return [self methodNotAllowedWithAllow:@"POST"];
        return [self handleMkdir:request];
    }
    if ([path isEqualToString:@"/api/delete"]) {
        if (!isPOST) return [self methodNotAllowedWithAllow:@"POST"];
        return [self handleDelete:request];
    }
    if ([path isEqualToString:@"/api/rename"]) {
        if (!isPOST) return [self methodNotAllowedWithAllow:@"POST"];
        return [self handleRename:request];
    }
    if ([path isEqualToString:@"/api/copy"]) {
        if (!isPOST) return [self methodNotAllowedWithAllow:@"POST"];
        return [self handleCopy:request];
    }
    if ([path isEqualToString:@"/api/move"]) {
        if (!isPOST) return [self methodNotAllowedWithAllow:@"POST"];
        return [self handleMove:request];
    }
    if ([path isEqualToString:@"/api/search"]) {
        if (!isGET) return [self methodNotAllowedWithAllow:@"GET"];
        return [self handleSearch:request];
    }
    if ([path isEqualToString:@"/api/files"]) {
        if (!isGET) return [self methodNotAllowedWithAllow:@"GET"];
        return [self handleFiles:request];
    }
    if ([path isEqualToString:@"/api/aliases"]) {
        if (isGET) return [self handleAliasesGet];
        if (isPOST) return [self handleAliasesPost:request];
        return [self methodNotAllowedWithAllow:@"GET, POST"];
    }
    if ([path isEqualToString:@"/api/logs"]) {
        if (!isGET) return [self methodNotAllowedWithAllow:@"GET"];
        return [self handleLogs:request];
    }
    if ([path isEqualToString:@"/api/index"]) {
        if (!isGET) return [self methodNotAllowedWithAllow:@"GET"];
        return [self handleIndex:request];
    }
    return [WQDebugResponse errorMessage:@"not found" status:404];
}

#pragma mark - Simple routes

- (NSDictionary *)currentIndexSummary {
    WQIndex *index = [WQIndex shared];
    BOOL containersBuilt = [index hasContainerIndex];
    BOOL filesBuilt = [index hasFileIndex];
    NSUInteger containers = containersBuilt ? [index containerCount] : 0;
    NSUInteger files = filesBuilt ? [index fileCount] : 0;
    return @{
        @"containers": @(containers),
        @"files": @(files),
        @"containersBuilt": @(containersBuilt),
        @"filesBuilt": @(filesBuilt),
        @"filesTruncated": @(filesBuilt ? [index fileIndexTruncated] : NO),
    };
}

- (WQDebugResponse *)handlePing {
    return [WQDebugResponse jsonObject:@{
        @"ok": @YES,
        @"app": @"WQFileBrowser",
        @"version": WQAppVersionString(),
        @"authenticated": @YES,
        @"port": @(_port),
        @"index": [self currentIndexSummary],
    }];
}

- (NSDictionary *)jsonForContainerInfo:(WQContainerInfo *)info {
    NSArray<NSString *> *keywords = info.keywords ?: @[];
    return @{
        @"path": info.path ?: @"",
        @"kind": info.kind ?: @"",
        @"identifier": info.identifier ?: @"",
        @"title": info.title ?: @"",
        @"keywords": keywords,
    };
}

- (NSDictionary *)jsonForFileEntry:(WQFileEntry *)entry {
    NSDate *date = entry.modificationDate;
    return @{
        @"path": entry.path ?: @"",
        @"name": entry.name ?: @"",
        @"containerPath": entry.containerPath ?: @"",
        @"containerTitle": entry.containerTitle ?: @"",
        @"isDirectory": @(entry.isDirectory),
        @"isSymlink": @(entry.isSymlink),
        @"isUnknown": @(entry.isUnknown),
        @"size": @(entry.size),
        @"modificationDate": WQJSONDateValue(date),
        @"modificationDateUnix": WQJSONUnixDateValue(date),
    };
}

- (NSDictionary *)jsonForListEntry:(NSDictionary<NSString *, id> *)entry {
    NSString *name = [entry[@"name"] isKindOfClass:[NSString class]] ? entry[@"name"] : @"";
    NSString *path = [entry[@"path"] isKindOfClass:[NSString class]] ? entry[@"path"] : @"";
    NSNumber *directoryValue = [entry[@"isDirectory"] isKindOfClass:[NSNumber class]] ? entry[@"isDirectory"] : nil;
    NSNumber *symlinkValue = [entry[@"isSymlink"] isKindOfClass:[NSNumber class]] ? entry[@"isSymlink"] : nil;
    NSNumber *unknownValue = [entry[@"isUnknown"] isKindOfClass:[NSNumber class]] ? entry[@"isUnknown"] : nil;
    NSNumber *sizeValue = [entry[@"size"] isKindOfClass:[NSNumber class]] ? entry[@"size"] : nil;
    NSDate *date = [entry[@"modificationDate"] isKindOfClass:[NSDate class]] ? entry[@"modificationDate"] : nil;
    return @{
        @"name": name,
        @"path": path,
        @"isDirectory": @(directoryValue.boolValue),
        @"isSymlink": @(symlinkValue.boolValue),
        @"isUnknown": @(unknownValue.boolValue),
        @"size": @(sizeValue.unsignedLongLongValue),
        @"modificationDate": WQJSONDateValue(date),
        @"modificationDateUnix": WQJSONUnixDateValue(date),
    };
}

- (WQDebugResponse *)handleContainers {
    NSArray<WQContainerInfo *> *containers = [[WQIndex shared] containers];
    NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:containers.count];
    for (WQContainerInfo *info in containers) {
        [items addObject:[self jsonForContainerInfo:info]];
    }
    return [WQDebugResponse jsonObject:@{
        @"ok": @YES,
        @"containers": items,
        @"count": @(items.count),
    }];
}

#pragma mark - Path resolution and sandbox access

- (WQResolvedTarget *)resolveRawPath:(NSString *)rawPath error:(NSError **)error {
    if (rawPath.length == 0) {
        if (error) *error = WQDebugError(400, @"missing path");
        return nil;
    }
    if (WQStringContainsNUL(rawPath)) {
        if (error) *error = WQDebugError(400, @"path contains a NUL character");
        return nil;
    }
    if (![rawPath hasPrefix:@"/"]) {
        if (error) *error = WQDebugError(400, @"path must be absolute (start with /)");
        return nil;
    }

    NSString *canonical = WQCanonicalPath(rawPath);
    if (canonical.length == 0 || ![canonical hasPrefix:@"/"] || WQStringContainsNUL(canonical)) {
        if (error) *error = WQDebugError(400, @"cannot canonicalize path");
        return nil;
    }

    NSString *root = nil;
    BOOL needsExtension = NO;
    NSError *resolveError = nil;
    BOOL resolved = WQResolveContainerRoot(canonical, &root, &needsExtension, &resolveError);

    // WQResolveContainerRoot is lexical today, but keep a fallback for
    // create-type operations in case a future resolver requires an existing
    // target: resolve the nearest existing ancestor and re-check containment.
    if ((!resolved || root.length == 0) && canonical.length > 1) {
        NSString *ancestor = canonical;
        while (ancestor.length > 1) {
            ancestor = [ancestor stringByDeletingLastPathComponent];
            if (ancestor.length == 0) break;
            if (![[NSFileManager defaultManager] fileExistsAtPath:ancestor]) continue;
            NSString *ancestorRoot = nil;
            BOOL ancestorNeedsExtension = NO;
            NSError *ancestorError = nil;
            if (WQResolveContainerRoot(ancestor, &ancestorRoot, &ancestorNeedsExtension, &ancestorError) &&
                ancestorRoot.length > 0) {
                root = ancestorRoot;
                needsExtension = ancestorNeedsExtension;
                resolved = YES;
                resolveError = nil;
                break;
            }
        }
    }

    if (!resolved || root.length == 0) {
        NSString *detail = resolveError.localizedDescription;
        NSString *message = detail.length > 0
            ? [NSString stringWithFormat:@"path is outside known container roots (%@)", detail]
            : @"path is outside known container roots";
        if (error) *error = WQDebugError(403, message);
        return nil;
    }

    NSString *canonicalRoot = WQCanonicalPath(root);
    if (canonicalRoot.length == 0) canonicalRoot = root;
    BOOL insideRoot = [canonical isEqualToString:canonicalRoot] || WQIsPathInside(canonical, canonicalRoot);
    if (!insideRoot) {
        NSString *prefix = [canonicalRoot hasSuffix:@"/"] ? canonicalRoot : [canonicalRoot stringByAppendingString:@"/"];
        BOOL lexicalInside = [canonical hasPrefix:prefix];
        WQDebugLog(@"resolve containment mismatch: path=%@ root=%@ stdPath=%@ stdRoot=%@ legacy=%d lexical=%d",
                   canonical, canonicalRoot, [canonical stringByStandardizingPath],
                   [canonicalRoot stringByStandardizingPath], (int)insideRoot, (int)lexicalInside);
        insideRoot = lexicalInside;
    }
    if (!insideRoot) {
        if (error) *error = WQDebugError(403, @"path is outside the resolved container root");
        return nil;
    }

    WQResolvedTarget *target = [[WQResolvedTarget alloc] init];
    target.path = canonical;
    target.root = canonicalRoot;
    target.needsExtension = needsExtension;
    target.handle = -1;
    return target;
}

- (BOOL)acquireTargets:(NSArray<WQResolvedTarget *> *)targets error:(NSError **)error {
    NSMutableSet<NSString *> *acquiredRoots = [NSMutableSet set];
    NSMutableArray<WQResolvedTarget *> *acquiredTargets = [NSMutableArray array];
    for (WQResolvedTarget *target in targets) {
        if (!target.needsExtension) continue;
        if ([acquiredRoots containsObject:target.root]) continue;
        NSError *acquireError = nil;
        int64_t handle = WQAcquireAccess(target.root, &acquireError);
        if (handle < 0) {
            for (WQResolvedTarget *acquired in acquiredTargets) {
                [acquired releaseAccess];
            }
            if (error) {
                *error = acquireError ?: WQDebugError(403, [NSString stringWithFormat:@"WQAcquireAccess failed for %@", target.root]);
            }
            return NO;
        }
        target.handle = handle;
        [acquiredRoots addObject:target.root];
        [acquiredTargets addObject:target];
    }
    return YES;
}

- (WQDebugResponse *)withTargets:(NSArray<NSString *> *)rawPaths block:(WQTargetsBlock)block {
    NSMutableArray<WQResolvedTarget *> *targets = [NSMutableArray arrayWithCapacity:rawPaths.count];
    for (NSString *rawPath in rawPaths) {
        NSError *error = nil;
        WQResolvedTarget *target = [self resolveRawPath:rawPath error:&error];
        if (!target) {
            NSInteger status = (error.code == 400) ? 400 : 403;
            NSString *message = error.localizedDescription.length > 0 ? error.localizedDescription : @"cannot resolve path";
            return [WQDebugResponse errorMessage:message status:status];
        }
        [targets addObject:target];
    }

    NSError *acquireError = nil;
    if (![self acquireTargets:targets error:&acquireError]) {
        NSString *detail = acquireError.localizedDescription;
        NSString *message = detail.length > 0
            ? [NSString stringWithFormat:@"cannot acquire sandbox access: %@", detail]
            : @"cannot acquire sandbox access";
        return [WQDebugResponse errorMessage:message status:403];
    }

    WQDebugResponse *response = nil;
    @try {
        response = block(targets);
    } @finally {
        for (WQResolvedTarget *target in targets) {
            [target releaseAccess];
        }
    }
    return response ?: [WQDebugResponse errorMessage:@"internal server error: empty response" status:500];
}

// The container boundary used for root-protection and same-container move
// detection. For foreign containers this is the resolver root (the path that
// holds the sandbox extension). WQResolveContainerRoot reports own-sandbox
// paths with root == the requested path, so for those we use the real app
// data container / App Group container root instead.
- (NSString *)accessBoundaryForTarget:(WQResolvedTarget *)target {
    if (target.needsExtension) return target.root;

    NSString *home = WQCanonicalPath(NSHomeDirectory());
    if (home.length > 0 && WQIsPathInside(target.path, home)) return home;

    NSString *group = WQAccessibleGroup();
    if (group.length > 0) {
        NSURL *groupURL = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:group];
        NSString *groupRoot = WQCanonicalPath(groupURL.path ?: @"");
        if (groupRoot.length > 0 && WQIsPathInside(target.path, groupRoot)) return groupRoot;
    }
    return nil;
}

- (BOOL)source:(WQResolvedTarget *)source sharesContainerWithDestination:(WQResolvedTarget *)destination {
    if (source.needsExtension || destination.needsExtension) {
        return source.needsExtension && destination.needsExtension &&
               [source.root isEqualToString:destination.root];
    }
    NSString *sourceBoundary = [self accessBoundaryForTarget:source];
    NSString *destinationBoundary = [self accessBoundaryForTarget:destination];
    return sourceBoundary.length > 0 && [sourceBoundary isEqualToString:destinationBoundary];
}

#pragma mark - Error mapping

- (NSInteger)statusForPOSIXError:(int)code {
    switch (code) {
        case ENOENT: return 404;
        case EEXIST:
        case ENOTEMPTY:
        case EISDIR:
        case EXDEV:
            return 409;
        case EACCES:
        case EPERM:
        case EROFS:
            return 403;
        case ENOTDIR:
        case ENAMETOOLONG:
        case EINVAL:
        case ELOOP:
            return 400;
        case ENOSPC:
        case EDQUOT:
            return 507;
        default:
            return 500;
    }
}

- (NSInteger)statusForError:(NSError *)error {
    NSInteger posixCode = 0;
    NSError *current = error;
    for (NSUInteger depth = 0; current != nil && depth < 6; depth++) {
        if ([current.domain isEqualToString:NSPOSIXErrorDomain]) {
            posixCode = current.code;
            break;
        }
        if ([current.domain isEqualToString:NSCocoaErrorDomain]) {
            switch (current.code) {
                case NSFileNoSuchFileError:
                case NSFileReadNoSuchFileError:
                    return 404;
                case NSFileWriteFileExistsError:
                    return 409;
                case NSFileWriteNoPermissionError:
                case NSFileReadNoPermissionError:
                case NSFileWriteVolumeReadOnlyError:
                    return 403;
                case NSFileWriteOutOfSpaceError:
                    return 507;
                case NSFileReadInvalidFileNameError:
                case NSFileWriteInvalidFileNameError:
                case NSFileReadTooLargeError:
                    return 400;
                default:
                    break;
            }
        }
        id underlying = current.userInfo[NSUnderlyingErrorKey];
        current = [underlying isKindOfClass:[NSError class]] ? (NSError *)underlying : nil;
    }
    if (posixCode != 0) return [self statusForPOSIXError:(int)posixCode];
    return 0;
}

- (WQDebugResponse *)errorResponseForError:(NSError *)error
                                  fallback:(NSString *)fallback
                            fallbackStatus:(NSInteger)fallbackStatus {
    NSString *message = error.localizedDescription;
    if (message.length == 0) message = fallback;
    NSInteger status = [self statusForError:error];
    if (status == 0) status = fallbackStatus;
    if (message.length == 0) message = @"operation failed";
    return [WQDebugResponse errorMessage:message status:status];
}

- (WQDebugResponse *)posixErrorResponse:(int)code action:(NSString *)action path:(NSString *)path {
    NSString *message = [NSString stringWithFormat:@"cannot %@ '%@': %s", action, path, strerror(code)];
    return [WQDebugResponse errorMessage:message status:[self statusForPOSIXError:code]];
}

#pragma mark - File operations

- (WQDebugResponse *)handleList:(WQDebugRequest *)request {
    NSString *rawPath = request.query[@"path"];
    if (rawPath.length == 0) return [WQDebugResponse errorMessage:@"missing path parameter" status:400];
    return [self withTargets:@[rawPath] block:^WQDebugResponse *(NSArray<WQResolvedTarget *> *targets) {
        WQResolvedTarget *target = targets.firstObject;
        struct stat info;
        if (stat(target.path.fileSystemRepresentation, &info) != 0) {
            return [self posixErrorResponse:errno action:@"list" path:target.path];
        }
        if (!S_ISDIR(info.st_mode)) {
            return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"not a directory: %@", target.path] status:400];
        }
        NSError *listError = nil;
        NSArray<NSDictionary<NSString *, id> *> *entries = WQListDirectory(target.path, &listError);
        if (!entries) {
            return [self errorResponseForError:listError fallback:@"cannot list directory" fallbackStatus:500];
        }
        NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:entries.count];
        for (NSDictionary<NSString *, id> *entry in entries) {
            [items addObject:[self jsonForListEntry:entry]];
        }
        return [WQDebugResponse jsonObject:@{
            @"ok": @YES,
            @"path": target.path,
            @"count": @(items.count),
            @"entries": items,
        }];
    }];
}

- (WQDebugResponse *)handleRead:(WQDebugRequest *)request {
    NSString *rawPath = request.query[@"path"];
    if (rawPath.length == 0) return [WQDebugResponse errorMessage:@"missing path parameter" status:400];
    return [self withTargets:@[rawPath] block:^WQDebugResponse *(NSArray<WQResolvedTarget *> *targets) {
        WQResolvedTarget *target = targets.firstObject;
        struct stat info;
        if (stat(target.path.fileSystemRepresentation, &info) != 0) {
            return [self posixErrorResponse:errno action:@"read" path:target.path];
        }
        if (S_ISDIR(info.st_mode)) {
            return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"cannot read a directory as a file: %@", target.path] status:400];
        }
        if (!S_ISREG(info.st_mode)) {
            return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"not a regular file: %@", target.path] status:400];
        }
        unsigned long long fileSize = info.st_size > 0 ? (unsigned long long)info.st_size : 0;
        if (fileSize > WQMaxBodyBytes) {
            return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"file is too large (%llu bytes; limit %llu bytes)", fileSize, WQMaxBodyBytes] status:413];
        }
        NSError *readError = nil;
        NSData *data = [NSData dataWithContentsOfFile:target.path options:NSDataReadingUncached error:&readError];
        if (!data) {
            return [self errorResponseForError:readError fallback:@"cannot read file" fallbackStatus:500];
        }
        if ((unsigned long long)data.length > WQMaxBodyBytes) {
            return [WQDebugResponse errorMessage:@"file is too large (limit 128 MiB)" status:413];
        }
        return [WQDebugResponse fileData:data filename:target.path.lastPathComponent];
    }];
}

- (WQDebugResponse *)handleWrite:(WQDebugRequest *)request {
    NSString *rawPath = request.query[@"path"];
    if (rawPath.length == 0) return [WQDebugResponse errorMessage:@"missing path parameter" status:400];
    if ((unsigned long long)request.body.length > WQMaxBodyBytes) {
        return [WQDebugResponse errorMessage:@"request body too large (limit 128 MiB)" status:413];
    }
    return [self withTargets:@[rawPath] block:^WQDebugResponse *(NSArray<WQResolvedTarget *> *targets) {
        WQResolvedTarget *target = targets.firstObject;
        BOOL useAtomic = YES;
        struct stat linkInfo;
        if (lstat(target.path.fileSystemRepresentation, &linkInfo) == 0) {
            if (S_ISLNK(linkInfo.st_mode)) {
                struct stat targetInfo;
                if (stat(target.path.fileSystemRepresentation, &targetInfo) != 0) {
                    return [self posixErrorResponse:errno action:@"write" path:target.path];
                }
                if (!S_ISREG(targetInfo.st_mode)) {
                    return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"symlink does not point to a regular file: %@", target.path] status:400];
                }
                useAtomic = NO;
            } else if (S_ISDIR(linkInfo.st_mode)) {
                return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"cannot write a directory: %@", target.path] status:409];
            } else if (!S_ISREG(linkInfo.st_mode)) {
                return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"not a regular file: %@", target.path] status:400];
            }
        } else if (errno != ENOENT) {
            return [self posixErrorResponse:errno action:@"write" path:target.path];
        }

        NSString *parent = [target.path stringByDeletingLastPathComponent];
        struct stat parentInfo;
        if (parent.length == 0 || stat(parent.fileSystemRepresentation, &parentInfo) != 0) {
            int parentError = parent.length == 0 ? ENOENT : errno;
            return [self posixErrorResponse:parentError action:@"write" path:target.path];
        }
        if (!S_ISDIR(parentInfo.st_mode)) {
            return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"parent path is not a directory: %@", parent] status:400];
        }

        NSError *writeError = nil;
        BOOL wrote = NO;
        if (useAtomic) {
            wrote = [request.body writeToFile:target.path options:NSDataWritingAtomic error:&writeError];
            if (!wrote) {
                NSError *atomicError = writeError;
                NSError *directError = nil;
                if ([request.body writeToFile:target.path options:0 error:&directError]) {
                    wrote = YES;
                    WQDebugLog(@"write fell back to non-atomic for %@: %@", target.path, atomicError.localizedDescription ?: @"unknown");
                } else {
                    writeError = directError ?: atomicError;
                }
            }
        } else {
            wrote = [request.body writeToFile:target.path options:0 error:&writeError];
        }
        if (!wrote) {
            return [self errorResponseForError:writeError fallback:@"cannot write file" fallbackStatus:500];
        }
        return [WQDebugResponse jsonObject:@{
            @"ok": @YES,
            @"path": target.path,
            @"bytes": @(request.body.length),
        }];
    }];
}

- (WQDebugResponse *)handleMkdir:(WQDebugRequest *)request {
    NSString *rawPath = request.query[@"path"];
    if (rawPath.length == 0) return [WQDebugResponse errorMessage:@"missing path parameter" status:400];
    return [self withTargets:@[rawPath] block:^WQDebugResponse *(NSArray<WQResolvedTarget *> *targets) {
        WQResolvedTarget *target = targets.firstObject;
        struct stat linkInfo;
        if (lstat(target.path.fileSystemRepresentation, &linkInfo) == 0) {
            return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"already exists: %@", target.path] status:409];
        }
        if (errno != ENOENT) {
            return [self posixErrorResponse:errno action:@"mkdir" path:target.path];
        }
        NSString *parent = [target.path stringByDeletingLastPathComponent];
        struct stat parentInfo;
        if (parent.length == 0 || stat(parent.fileSystemRepresentation, &parentInfo) != 0) {
            int parentError = parent.length == 0 ? ENOENT : errno;
            return [self posixErrorResponse:parentError action:@"mkdir" path:target.path];
        }
        if (!S_ISDIR(parentInfo.st_mode)) {
            return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"parent path is not a directory: %@", parent] status:400];
        }
        NSError *createError = nil;
        if (![[NSFileManager defaultManager] createDirectoryAtPath:target.path
                                         withIntermediateDirectories:NO
                                                          attributes:nil
                                                               error:&createError]) {
            return [self errorResponseForError:createError fallback:@"cannot create directory" fallbackStatus:500];
        }
        return [WQDebugResponse jsonObject:@{@"ok": @YES, @"path": target.path}];
    }];
}

- (WQDebugResponse *)handleDelete:(WQDebugRequest *)request {
    NSString *rawPath = request.query[@"path"];
    if (rawPath.length == 0) return [WQDebugResponse errorMessage:@"missing path parameter" status:400];
    return [self withTargets:@[rawPath] block:^WQDebugResponse *(NSArray<WQResolvedTarget *> *targets) {
        WQResolvedTarget *target = targets.firstObject;
        NSString *boundary = [self accessBoundaryForTarget:target];
        if (boundary.length > 0 && [target.path isEqualToString:boundary]) {
            return [WQDebugResponse errorMessage:@"refusing to delete a container root; delete its contents instead" status:403];
        }
        struct stat linkInfo;
        if (lstat(target.path.fileSystemRepresentation, &linkInfo) != 0) {
            return [self posixErrorResponse:errno action:@"delete" path:target.path];
        }
        NSError *removeError = nil;
        if (![[NSFileManager defaultManager] removeItemAtPath:target.path error:&removeError]) {
            return [self errorResponseForError:removeError fallback:@"cannot delete path" fallbackStatus:500];
        }
        return [WQDebugResponse jsonObject:@{@"ok": @YES, @"path": target.path}];
    }];
}

- (WQDebugResponse *)handleRename:(WQDebugRequest *)request {
    NSString *rawPath = request.query[@"path"];
    NSString *newName = request.query[@"newName"];
    if (rawPath.length == 0) return [WQDebugResponse errorMessage:@"missing path parameter" status:400];
    if (newName.length == 0) return [WQDebugResponse errorMessage:@"missing newName parameter" status:400];
    if ([newName isEqualToString:@"."] || [newName isEqualToString:@".."] ||
        [newName containsString:@"/"] || WQStringContainsNUL(newName)) {
        return [WQDebugResponse errorMessage:@"invalid newName: must be a single path component (no '/', not '.' or '..')" status:400];
    }
    if ([newName lengthOfBytesUsingEncoding:NSUTF8StringEncoding] > 255) {
        return [WQDebugResponse errorMessage:@"invalid newName: name is too long (max 255 UTF-8 bytes)" status:400];
    }
    return [self withTargets:@[rawPath] block:^WQDebugResponse *(NSArray<WQResolvedTarget *> *targets) {
        WQResolvedTarget *target = targets.firstObject;
        NSString *boundary = [self accessBoundaryForTarget:target];
        if (boundary.length > 0 && [target.path isEqualToString:boundary]) {
            return [WQDebugResponse errorMessage:@"refusing to rename a container root" status:403];
        }
        struct stat linkInfo;
        if (lstat(target.path.fileSystemRepresentation, &linkInfo) != 0) {
            return [self posixErrorResponse:errno action:@"rename" path:target.path];
        }
        NSString *oldName = target.path.lastPathComponent;
        if ([oldName isEqualToString:newName]) {
            return [WQDebugResponse jsonObject:@{@"ok": @YES, @"path": target.path, @"from": target.path}];
        }
        NSString *directory = [target.path stringByDeletingLastPathComponent];
        NSString *newPath = [directory stringByAppendingPathComponent:newName];
        if (boundary.length > 0 && ![newPath isEqualToString:boundary] && !WQIsPathInside(newPath, boundary)) {
            return [WQDebugResponse errorMessage:@"rename target escapes the container root" status:403];
        }
        struct stat destinationInfo;
        if (lstat(newPath.fileSystemRepresentation, &destinationInfo) == 0) {
            return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"destination already exists: %@", newPath] status:409];
        }
        if (errno != ENOENT) {
            return [self posixErrorResponse:errno action:@"rename" path:newPath];
        }
        NSError *moveError = nil;
        if (![[NSFileManager defaultManager] moveItemAtPath:target.path toPath:newPath error:&moveError]) {
            return [self errorResponseForError:moveError fallback:@"cannot rename path" fallbackStatus:500];
        }
        return [WQDebugResponse jsonObject:@{@"ok": @YES, @"path": newPath, @"from": target.path}];
    }];
}

- (WQDebugResponse *)validateTransferSource:(WQResolvedTarget *)source
                                destination:(WQResolvedTarget *)destination
                                     isMove:(BOOL)isMove {
    NSString *operation = isMove ? @"move" : @"copy";
    NSString *sourceBoundary = [self accessBoundaryForTarget:source];
    if (isMove && sourceBoundary.length > 0 && [source.path isEqualToString:sourceBoundary]) {
        return [WQDebugResponse errorMessage:@"refusing to move a container root" status:403];
    }
    struct stat sourceInfo;
    if (lstat(source.path.fileSystemRepresentation, &sourceInfo) != 0) {
        return [self posixErrorResponse:errno action:operation path:source.path];
    }
    struct stat destinationInfo;
    if (lstat(destination.path.fileSystemRepresentation, &destinationInfo) == 0) {
        return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"destination already exists: %@", destination.path] status:409];
    }
    if (errno != ENOENT) {
        return [self posixErrorResponse:errno action:operation path:destination.path];
    }
    NSString *parent = [destination.path stringByDeletingLastPathComponent];
    struct stat parentInfo;
    if (parent.length == 0 || stat(parent.fileSystemRepresentation, &parentInfo) != 0) {
        int parentError = parent.length == 0 ? ENOENT : errno;
        return [self posixErrorResponse:parentError action:operation path:destination.path];
    }
    if (!S_ISDIR(parentInfo.st_mode)) {
        return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"destination parent is not a directory: %@", parent] status:400];
    }
    if (S_ISDIR(sourceInfo.st_mode) && WQIsPathInside(destination.path, source.path)) {
        return [WQDebugResponse errorMessage:@"destination must not be inside the source directory" status:400];
    }
    return nil;
}

- (WQDebugResponse *)handleCopy:(WQDebugRequest *)request {
    NSString *source = request.query[@"source"];
    NSString *destination = request.query[@"destination"];
    if (source.length == 0 || destination.length == 0) {
        return [WQDebugResponse errorMessage:@"missing source or destination parameter" status:400];
    }
    return [self withTargets:@[source, destination] block:^WQDebugResponse *(NSArray<WQResolvedTarget *> *targets) {
        WQResolvedTarget *sourceTarget = targets[0];
        WQResolvedTarget *destinationTarget = targets[1];
        WQDebugResponse *validation = [self validateTransferSource:sourceTarget destination:destinationTarget isMove:NO];
        if (validation) return validation;
        NSError *copyError = nil;
        if (![[NSFileManager defaultManager] copyItemAtPath:sourceTarget.path toPath:destinationTarget.path error:&copyError]) {
            return [self errorResponseForError:copyError fallback:@"cannot copy path" fallbackStatus:500];
        }
        return [WQDebugResponse jsonObject:@{
            @"ok": @YES,
            @"source": sourceTarget.path,
            @"destination": destinationTarget.path,
        }];
    }];
}

- (WQDebugResponse *)handleMove:(WQDebugRequest *)request {
    NSString *source = request.query[@"source"];
    NSString *destination = request.query[@"destination"];
    if (source.length == 0 || destination.length == 0) {
        return [WQDebugResponse errorMessage:@"missing source or destination parameter" status:400];
    }
    return [self withTargets:@[source, destination] block:^WQDebugResponse *(NSArray<WQResolvedTarget *> *targets) {
        WQResolvedTarget *sourceTarget = targets[0];
        WQResolvedTarget *destinationTarget = targets[1];
        WQDebugResponse *validation = [self validateTransferSource:sourceTarget destination:destinationTarget isMove:YES];
        if (validation) return validation;

        NSFileManager *fileManager = [NSFileManager defaultManager];
        BOOL sameContainer = [self source:sourceTarget sharesContainerWithDestination:destinationTarget];
        NSError *moveError = nil;
        if (sameContainer) {
            if (![fileManager moveItemAtPath:sourceTarget.path toPath:destinationTarget.path error:&moveError]) {
                return [self errorResponseForError:moveError fallback:@"cannot move path" fallbackStatus:500];
            }
        } else {
            if (![fileManager copyItemAtPath:sourceTarget.path toPath:destinationTarget.path error:&moveError]) {
                return [self errorResponseForError:moveError fallback:@"cannot copy path during move" fallbackStatus:500];
            }
            NSError *removeError = nil;
            if (![fileManager removeItemAtPath:sourceTarget.path error:&removeError]) {
                NSString *detail = removeError.localizedDescription ?: @"unknown error";
                return [WQDebugResponse errorMessage:[NSString stringWithFormat:@"copied to '%@' but could not remove source '%@': %@", destinationTarget.path, sourceTarget.path, detail] status:500];
            }
        }
        return [WQDebugResponse jsonObject:@{
            @"ok": @YES,
            @"source": sourceTarget.path,
            @"destination": destinationTarget.path,
        }];
    }];
}

#pragma mark - Index routes

- (WQDebugResponse *)handleSearch:(WQDebugRequest *)request {
    NSString *query = request.query[@"q"] ?: @"";
    NSString *scope = [request.query[@"scope"] lowercaseString] ?: @"all";
    if (scope.length == 0) scope = @"all";
    if (![scope isEqualToString:@"all"] && ![scope isEqualToString:@"containers"] && ![scope isEqualToString:@"files"]) {
        return [WQDebugResponse errorMessage:@"scope must be one of: all, containers, files" status:400];
    }
    BOOL content = NO;
    NSString *contentParam = request.query[@"content"];
    if (contentParam.length > 0 && !WQParseBoolParameter(contentParam, &content)) {
        return [WQDebugResponse errorMessage:@"content must be 0 or 1" status:400];
    }
    NSUInteger limit = 1000;
    NSString *limitParam = request.query[@"limit"];
    if (limitParam.length > 0 && !WQParseUnsignedInteger(limitParam, &limit)) {
        return [WQDebugResponse errorMessage:@"limit must be a non-negative integer (0 = unlimited)" status:400];
    }

    BOOL wantContainers = [scope isEqualToString:@"all"] || [scope isEqualToString:@"containers"];
    BOOL wantFiles = [scope isEqualToString:@"all"] || [scope isEqualToString:@"files"];
    WQIndex *index = [WQIndex shared];
    NSMutableArray<NSDictionary *> *containers = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *files = [NSMutableArray array];

    if (wantContainers) {
        [index containers];
        for (WQContainerInfo *info in [index searchContainers:query]) {
            [containers addObject:[self jsonForContainerInfo:info]];
        }
    }
    if (wantFiles) {
        [index files];
        for (WQFileEntry *entry in [index searchFiles:query content:content limit:limit]) {
            [files addObject:[self jsonForFileEntry:entry]];
        }
    }

    return [WQDebugResponse jsonObject:@{
        @"ok": @YES,
        @"query": query,
        @"scope": scope,
        @"content": @(content),
        @"limit": @(limit),
        @"containers": containers,
        @"files": files,
    }];
}

- (WQDebugResponse *)handleFiles:(WQDebugRequest *)request {
    NSUInteger limit = 1000;
    NSUInteger offset = 0;
    NSString *limitParam = request.query[@"limit"];
    if (limitParam.length > 0 && !WQParseUnsignedInteger(limitParam, &limit)) {
        return [WQDebugResponse errorMessage:@"limit must be a non-negative integer (0 = unlimited)" status:400];
    }
    NSString *offsetParam = request.query[@"offset"];
    if (offsetParam.length > 0 && !WQParseUnsignedInteger(offsetParam, &offset)) {
        return [WQDebugResponse errorMessage:@"offset must be a non-negative integer" status:400];
    }

    NSArray<WQFileEntry *> *all = [[WQIndex shared] files];
    NSUInteger total = all.count;
    NSArray<WQFileEntry *> *slice = @[];
    if (offset < total) {
        NSUInteger available = total - offset;
        NSUInteger count = limit == 0 ? available : MIN(available, limit);
        slice = [all subarrayWithRange:NSMakeRange(offset, count)];
    }
    NSMutableArray<NSDictionary *> *items = [NSMutableArray arrayWithCapacity:slice.count];
    for (WQFileEntry *entry in slice) {
        [items addObject:[self jsonForFileEntry:entry]];
    }
    return [WQDebugResponse jsonObject:@{
        @"ok": @YES,
        @"total": @(total),
        @"offset": @(offset),
        @"limit": @(limit),
        @"count": @(items.count),
        @"files": items,
    }];
}

- (WQDebugResponse *)handleIndex:(WQDebugRequest *)request {
    BOOL rebuild = NO;
    NSString *rebuildParam = request.query[@"rebuild"];
    if (rebuildParam.length > 0 && !WQParseBoolParameter(rebuildParam, &rebuild)) {
        return [WQDebugResponse errorMessage:@"rebuild must be 0 or 1" status:400];
    }
    WQIndex *index = [WQIndex shared];
    if (rebuild) {
        [index invalidate];
        [index containers];
        [index files];
    }
    NSDictionary *summary = [self currentIndexSummary];
    NSMutableDictionary *result = [NSMutableDictionary dictionaryWithDictionary:summary];
    result[@"ok"] = @YES;
    result[@"rebuild"] = @(rebuild);
    result[@"index"] = summary;
    return [WQDebugResponse jsonObject:result];
}

#pragma mark - Aliases, logs

- (WQDebugResponse *)handleAliasesGet {
    NSDictionary<NSString *, NSString *> *aliases = WQCleanAliases(WQUserAliases());
    return [WQDebugResponse jsonObject:@{
        @"ok": @YES,
        @"aliases": aliases,
        @"count": @(aliases.count),
    }];
}

- (WQDebugResponse *)handleAliasesPost:(WQDebugRequest *)request {
    if (request.body.length == 0) {
        return [WQDebugResponse errorMessage:@"request body must be JSON" status:400];
    }
    id object = [NSJSONSerialization JSONObjectWithData:request.body options:0 error:NULL];
    if (![object isKindOfClass:[NSDictionary class]]) {
        return [WQDebugResponse errorMessage:@"request body must be a JSON object" status:400];
    }
    NSDictionary *payload = (NSDictionary *)object;
    id aliasesObject = payload[@"aliases"];
    if (![aliasesObject isKindOfClass:[NSDictionary class]]) {
        return [WQDebugResponse errorMessage:@"JSON field 'aliases' must be an object mapping keys to names" status:400];
    }
    NSMutableDictionary<NSString *, NSString *> *aliases = [NSMutableDictionary dictionary];
    NSDictionary *aliasDictionary = (NSDictionary *)aliasesObject;
    for (id key in aliasDictionary) {
        id value = aliasDictionary[key];
        if (![key isKindOfClass:[NSString class]] || ![value isKindOfClass:[NSString class]]) {
            return [WQDebugResponse errorMessage:@"alias keys and values must be strings" status:400];
        }
        aliases[(NSString *)key] = (NSString *)value;
    }
    BOOL replace = NO;
    id replaceObject = payload[@"replace"];
    if (replaceObject != nil && replaceObject != [NSNull null]) {
        if (![replaceObject isKindOfClass:[NSNumber class]]) {
            return [WQDebugResponse errorMessage:@"JSON field 'replace' must be a boolean" status:400];
        }
        replace = [(NSNumber *)replaceObject boolValue];
    }

    NSError *setError = nil;
    if (!WQSetUserAliases(aliases, replace, &setError)) {
        return [self errorResponseForError:setError fallback:@"cannot save aliases" fallbackStatus:500];
    }
    // Recompute titles/keywords in place instead of forcing a full container
    // and file rescan; sync-names uploads hundreds of aliases.
    [[WQIndex shared] refreshAliases];
    NSDictionary<NSString *, NSString *> *updated = WQCleanAliases(WQUserAliases());
    WQDebugLog(@"api aliases updated (%lu keys, replace=%d)", (unsigned long)updated.count, replace ? 1 : 0);
    return [WQDebugResponse jsonObject:@{
        @"ok": @YES,
        @"aliases": updated,
        @"count": @(updated.count),
        @"replace": @(replace),
    }];
}

- (WQDebugResponse *)handleLogs:(WQDebugRequest *)request {
    NSUInteger tail = 200;
    NSString *tailParam = request.query[@"tail"];
    if (tailParam.length > 0 && !WQParseUnsignedInteger(tailParam, &tail)) {
        return [WQDebugResponse errorMessage:@"tail must be a non-negative integer" status:400];
    }
    if (tail > WQMaxLogTail) tail = WQMaxLogTail;

    NSString *logPath = WQDebugLogPath() ?: @"";
    NSMutableArray<NSString *> *allLines = [NSMutableArray array];
    NSError *readError = nil;
    if (logPath.length > 0 && [[NSFileManager defaultManager] fileExistsAtPath:logPath]) {
        NSData *data = [NSData dataWithContentsOfFile:logPath options:0 error:&readError];
        if (!data) {
            return [self errorResponseForError:readError fallback:@"cannot read debug log" fallbackStatus:500];
        }
        NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
        if (!text) text = [[NSString alloc] initWithData:data encoding:NSISOLatin1StringEncoding];
        if (text.length > 0) {
            for (NSString *rawLine in [text componentsSeparatedByString:@"\n"]) {
                NSString *line = rawLine;
                if ([line hasSuffix:@"\r"]) line = [line substringToIndex:line.length - 1];
                if (line.length > 0) [allLines addObject:line];
            }
        }
    }

    NSUInteger count = allLines.count;
    NSUInteger start = 0;
    if (tail == 0) {
        if (count > WQMaxLogTail) start = count - WQMaxLogTail;
    } else if (count > tail) {
        start = count - tail;
    }
    NSArray<NSString *> *selected = start > 0
        ? [allLines subarrayWithRange:NSMakeRange(start, count - start)]
        : [allLines copy];
    return [WQDebugResponse jsonObject:@{
        @"ok": @YES,
        @"path": logPath,
        @"tail": @(tail),
        @"count": @(selected.count),
        @"lines": selected,
    }];
}

@end
