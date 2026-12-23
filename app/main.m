// IOSATest — benign Stage-1/Stage-2 research app for iPadOS 27.2 (iPad16,3 / t8132)
// Build: unsigned arm64 IPA in GitHub Actions (see .github/workflows/build.yml)
// Install: signed + sideloaded on-device with iLoader (Apple ID).
//
// This baseline version only performs benign calls:
//   * direct IOKit open of AppleM2ScalerCSCDriver (type 0) + selector 5 (GetID)
//   * private IOSurfaceAccelerator.framework dlopen + symbol probe (+ Create/GetID if present)
//   * public IOSurface.framework: create two 64x64 BGRA surfaces, read metadata
// No out-of-bounds parameters, no stress testing, no kernel writes.
//
// Results: Documents/stage1_app_result.txt + NSLog (unified log, prefix [IOSATest]).

#import <UIKit/UIKit.h>
#import <Foundation/Foundation.h>
#import <CoreFoundation/CoreFoundation.h>
#import <dlfcn.h>
#import <mach/mach.h>
#import <sys/time.h>
#import <stdarg.h>

static NSMutableString *gLog;
static UITextView *gTextView;
static NSString *gResultPath;

static void appendLine(NSString *fmt, ...) {
    va_list ap;
    va_start(ap, fmt);
    NSString *s = [[NSString alloc] initWithFormat:fmt arguments:ap];
    va_end(ap);
    @synchronized (gLog) {
        [gLog appendString:s];
        [gLog appendString:@"\n"];
        [gLog writeToFile:gResultPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    }
    NSLog(@"[IOSATest] %@", s);
    dispatch_async(dispatch_get_main_queue(), ^{
        if (gTextView) {
            gTextView.text = gLog;
            NSRange r = NSMakeRange(gTextView.text.length, 0);
            [gTextView scrollRangeToVisible:r];
        }
    });
}

static void *sym2(void *h, const char *name) {
    if (!h) return NULL;
    void *p = dlsym(h, name);
    if (p) return p;
    char buf[256];
    snprintf(buf, sizeof(buf), "_%s", name);
    return dlsym(h, buf);
}

static void *sym3(void *h, const char *name) {
    if (!h) return NULL;
    void *p = dlsym(h, name);
    if (p) return p;
    char buf[256];
    snprintf(buf, sizeof(buf), "_%s", name);
    return dlsym(h, buf);
}

typedef int32_t (*IOConnectCallScalar_t)(uint32_t, uint32_t, const uint64_t *, uint32_t, uint64_t *, uint32_t *);
typedef int32_t (*IOConnectCallStruct_t)(uint32_t, uint32_t, const void *, size_t, void *, size_t *);
typedef int32_t (*IOServiceOpen_t)(uint32_t, uint32_t, uint32_t, uint32_t *);
typedef int32_t (*IOServiceClose_t)(uint32_t);

typedef void *(*IOServiceMatching_t)(const char *);
typedef uint32_t (*IOServiceGetMatchingService_t)(uint32_t, void *);
typedef void *(*IOSurfaceCreate_t)(CFDictionaryRef);
typedef uint32_t (*IOSurfaceGetID_t)(void *);
typedef size_t (*IOSurfaceGetWidth_t)(void *);
typedef size_t (*IOSurfaceGetHeight_t)(void *);
typedef size_t (*IOSurfaceGetBytesPerRow_t)(void *);
typedef void *(*IOSurfaceGetBaseAddress_t)(void *);
typedef int32_t (*IOACreate_t)(void *, void *, void **);
typedef int32_t (*IOAGetID_t)(void *, uint32_t *);
typedef int32_t (*IOAGetSO_t)(void *, uint32_t *, uint32_t *);

static void runTests(void) {
    appendLine(@"============================================================");
    appendLine(@"IOSATest benign probe (custom app)");
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyy-MM-dd'T'HH:mm:ssZZZZZ";
    appendLine(@"time: %@", [df stringFromDate:[NSDate date]]);
    appendLine(@"device: %@ %@ (%@) iOS %@ build %@", [[UIDevice currentDevice] model],
               [[UIDevice currentDevice] name], [[UIDevice currentDevice] identifierForVendor],
               [[UIDevice currentDevice] systemVersion], [[UIDevice currentDevice] systemName]);
    appendLine(@"ulimit: pid=%d", getpid());
    appendLine(@"bundle: %@ %@", [[NSBundle mainBundle] bundleIdentifier],
               [[NSBundle mainBundle] objectForInfoDictionaryKey:@"CFBundleShortVersionString"]);
    appendLine(@"docs: %@", gResultPath);
    appendLine(@"============================================================");

    // ---------- 1. IOKit direct ----------
    void *iokit = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW | RTLD_LOCAL);
    appendLine(@"IOKit dlopen: %s", iokit ? "OK" : dlerror());
    if (iokit) {
        IOServiceMatching_t pMatch = (IOServiceMatching_t)sym2(iokit, "IOServiceMatching");
        IOServiceGetMatchingService_t pGet = (IOServiceGetMatchingService_t)sym2(iokit, "IOServiceGetMatchingService");
        IOServiceOpen_t pOpen = (IOServiceOpen_t)sym2(iokit, "IOServiceOpen");
        IOServiceClose_t pClose = (IOServiceClose_t)sym2(iokit, "IOServiceClose");
        IOConnectCallScalar_t pScalar = (IOConnectCallScalar_t)sym2(iokit, "IOConnectCallScalarMethod");
        IOConnectCallStruct_t pStruct = (IOConnectCallStruct_t)sym2(iokit, "IOConnectCallStructMethod");
        appendLine(@"IOKit syms: match=%p get=%p open=%p close=%p scalar=%p struct=%p",
                   pMatch, pGet, pOpen, pClose, pScalar, pStruct);
        if (pMatch && pGet && pOpen && pScalar) {
            void *matching = pMatch("AppleM2ScalerCSCDriver");
            appendLine(@"IOServiceMatching(AppleM2ScalerCSCDriver)=%p", matching);
            uint32_t service = matching ? pGet(0, matching) : 0;
            appendLine(@"IOServiceGetMatchingService=%#x", service);
            if (service) {
                uint32_t conn = 0;
                int32_t kr = pOpen(service, mach_task_self(), 0, &conn);
                appendLine(@"IOServiceOpen(type=0) kr=%#x conn=%#x", kr, conn);
                if (kr == 0 && conn) {
                    uint64_t out = 0;
                    uint32_t outCnt = 1;
                    int32_t kr2 = pScalar(conn, 5, NULL, 0, &out, &outCnt);
                    appendLine(@"IOConnectCallScalarMethod(sel=5) kr=%#x out=%#llx cnt=%u", kr2, out, outCnt);
                    int32_t kr3 = pClose ? pClose(conn) : -1;
                    appendLine(@"IOServiceClose kr=%#x", kr3);
                }
            }
        } else {
            appendLine(@"IOKit symbols incomplete");
        }
    }

    // ---------- 2. private IOSurfaceAccelerator framework ----------
    void *fw = dlopen("/System/Library/PrivateFrameworks/IOSurfaceAccelerator.framework/IOSurfaceAccelerator", RTLD_NOW | RTLD_LOCAL);
    appendLine(@"IOSurfaceAccelerator dlopen: %s", fw ? "OK" : dlerror());
    if (fw) {
        const char *names[] = {
            "IOSurfaceAcceleratorCreate", "IOSurfaceAcceleratorTransformSurface",
            "IOSurfaceAcceleratorGetID", "IOSurfaceAcceleratorGetServiceObject",
            "IOSurfaceAcceleratorGetDiag", "IOSurfaceAcceleratorGetFrameworkInfo",
            "IOSurfaceAcceleratorSetProperty", "IOSurfaceAcceleratorTransferSurface",
            "IOSurfaceAcceleratorKernelTests", "IOSurfaceAcceleratorGetTypeID",
            "IOSurfaceAcceleratorBlitSurface", "IOSurfaceAcceleratorGetRunLoopSource"
        };
        for (size_t i = 0; i < sizeof(names)/sizeof(names[0]); i++) {
            void *p = sym2(fw, names[i]);
            appendLine(@"fw sym %-42s %s", names[i], p ? "OK" : "MISSING");
        }
        IOACreate_t pCreate = (IOACreate_t)sym2(fw, "IOSurfaceAcceleratorCreate");
        IOAGetID_t pGetID = (IOAGetID_t)sym2(fw, "IOSurfaceAcceleratorGetID");
        IOAGetSO_t pGetSO = (IOAGetSO_t)sym2(fw, "IOSurfaceAcceleratorGetServiceObject");
        if (pCreate) {
            NSDictionary *empty = @{};
            void *ref = NULL;
            int32_t ret = pCreate(NULL, (__bridge void *)empty, &ref);
            appendLine(@"framework Create(empty) ret=%#x ref=%p", ret, ref);
            if (ret == 0 && ref) {
                if (pGetSO) {
                    uint32_t a = 0, b = 0;
                    int32_t r = pGetSO(ref, &a, &b);
                    appendLine(@"framework GetServiceObject ret=%#x a=%#x b=%#x", r, a, b);
                }
                if (pGetID) {
                    uint32_t id = 0;
                    int32_t r = pGetID(ref, &id);
                    appendLine(@"framework GetID ret=%#x id=%#x", r, id);
                }
            }
        }
    }

    // ---------- 3. IOSurface public API (benign) ----------
    void *ios = dlopen("/System/Library/Frameworks/IOSurface.framework/IOSurface", RTLD_NOW | RTLD_LOCAL);
    appendLine(@"IOSurface dlopen: %s", ios ? "OK" : dlerror());
    if (ios) {
        IOSurfaceCreate_t pCreate = (IOSurfaceCreate_t)sym2(ios, "IOSurfaceCreate");
        IOSurfaceGetID_t pGetID = (IOSurfaceGetID_t)sym2(ios, "IOSurfaceGetID");
        IOSurfaceGetWidth_t pW = (IOSurfaceGetWidth_t)sym2(ios, "IOSurfaceGetWidth");
        IOSurfaceGetHeight_t pH = (IOSurfaceGetHeight_t)sym2(ios, "IOSurfaceGetHeight");
        IOSurfaceGetBytesPerRow_t pBPR = (IOSurfaceGetBytesPerRow_t)sym2(ios, "IOSurfaceGetBytesPerRow");
        IOSurfaceGetBaseAddress_t pBase = (IOSurfaceGetBaseAddress_t)sym2(ios, "IOSurfaceGetBaseAddress");
        appendLine(@"IOSurface syms: create=%p id=%p w=%p h=%p bpr=%p base=%p",
                   pCreate, pGetID, pW, pH, pBPR, pBase);
        if (pCreate) {
            NSDictionary *props = @{
                @"IOSurfaceWidth": @64,
                @"IOSurfaceHeight": @64,
                @"IOSurfaceBytesPerElement": @4,
                @"IOSurfacePixelFormat": @0x42475241, // 'BGRA'
            };
            void *sa = pCreate((__bridge CFDictionaryRef)props);
            void *sb = pCreate((__bridge CFDictionaryRef)props);
            appendLine(@"IOSurfaceCreate A=%p B=%p", sa, sb);
            if (sa) {
                appendLine(@"surface A: id=%u w=%zu h=%zu bpr=%zu base=%p",
                           pGetID ? pGetID(sa) : 0, pW ? pW(sa) : 0, pH ? pH(sa) : 0,
                           pBPR ? pBPR(sa) : 0, pBase ? pBase(sa) : NULL);
            }
            if (sb) {
                appendLine(@"surface B: id=%u w=%zu h=%zu bpr=%zu base=%p",
                           pGetID ? pGetID(sb) : 0, pW ? pW(sb) : 0, pH ? pH(sb) : 0,
                           pBPR ? pBPR(sb) : 0, pBase ? pBase(sb) : NULL);
            }
        }
    }

    appendLine(@"============================================================");
    appendLine(@"DONE");
}

@interface AppDelegate : UIResponder <UIApplicationDelegate>
@property (strong, nonatomic) UIWindow *window;
@end

@implementation AppDelegate
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)launchOptions {
    gLog = [NSMutableString string];
    NSArray *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *docs = dirs.firstObject ?: NSTemporaryDirectory();
    gResultPath = [docs stringByAppendingPathComponent:@"stage1_app_result.txt"];

    self.window = [[UIWindow alloc] initWithFrame:[UIScreen mainScreen].bounds];
    UIViewController *vc = [[UIViewController alloc] init];
    vc.view.backgroundColor = [UIColor whiteColor];
    gTextView = [[UITextView alloc] initWithFrame:vc.view.bounds];
    gTextView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    gTextView.editable = NO;
    gTextView.font = [UIFont monospacedSystemFontOfSize:11 weight:UIFontWeightRegular];
    gTextView.text = @"IOSATest running...\n";
    [vc.view addSubview:gTextView];
    self.window.rootViewController = vc;
    [self.window makeKeyAndVisible];

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @try {
            runTests();
        } @catch (NSException *e) {
            appendLine(@"EXC: %@ %@", e.name, e.reason);
        }
    });
    return YES;
}
@end

int main(int argc, char * argv[]) {
    @autoreleasepool {
        return UIApplicationMain(argc, argv, nil, NSStringFromClass([AppDelegate class]));
    }
}
