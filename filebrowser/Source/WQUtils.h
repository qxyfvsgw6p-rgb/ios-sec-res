#import <UIKit/UIKit.h>
#import <dispatch/dispatch.h>

NS_ASSUME_NONNULL_BEGIN

void WQAfterDelay(NSTimeInterval delay, dispatch_block_t block);

/// Directory listing. Each dictionary has:
///   name (NSString), path (NSString), isDirectory (NSNumber BOOL),
///   isSymlink (NSNumber BOOL), size (NSNumber uint64), modificationDate (NSDate),
///   isUnknown (NSNumber BOOL: metadata could not be read; entry is still listed).
/// Uses opendir/readdir and never drops an entry solely because lstat fails.
NSArray<NSDictionary<NSString *, id> *> * _Nullable WQListDirectory(
    NSString *path, NSError * _Nullable * _Nullable error);

/// Append a timestamped diagnostic line to Documents/wqfs-debug.log.
void WQDebugLog(NSString *format, ...) NS_FORMAT_FUNCTION(1, 2);
NSString *WQDebugLogPath(void);

NSString *WQFormatSize(unsigned long long size);
NSString *WQFormatDate(NSDate * _Nullable date);

void WQShowAlert(UIViewController *viewController, NSString *title, NSString *message);
void WQShowError(UIViewController *viewController, NSString *title, NSError * _Nullable error);

/// Prefix test that avoids the /foo/bar-baz prefix bug. Paths are standardized
/// lexically (symlinks are not resolved).
BOOL WQIsPathInside(NSString *path, NSString *root);

NSString *WQUniqueDestinationPath(NSString *directory, NSString *name, BOOL isDirectory);

BOOL WQCopyItemToDirectory(NSString *source,
                           NSString *destinationDirectory,
                           NSError * _Nullable * _Nullable error,
                           NSString * _Nullable * _Nullable destination);

BOOL WQExportToMyFiles(NSString *source,
                       NSError * _Nullable * _Nullable error,
                       NSString * _Nullable * _Nullable destination);

/// Copies an item into a hidden clipboard staging folder in the app's Documents
/// tree so it remains readable after leaving the source container. Use the
/// returned path with WQSetCopiedFilePath() for later paste operations.
BOOL WQStageCopyOfPath(NSString *source,
                       NSError * _Nullable * _Nullable error,
                       NSString * _Nullable * _Nullable stagedPath);

/// Reads a text preview. For binary content returns YES with *isText = NO and
/// no error. Truncates previews at 512 KiB; *truncated tells whether that
/// happened. Editing should only be enabled for non-truncated text files.
BOOL WQReadTextFile(NSString *path,
                    NSString * _Nullable * _Nullable text,
                    BOOL * _Nullable isText,
                    BOOL * _Nullable truncated,
                    NSError * _Nullable * _Nullable error);

BOOL WQWriteTextFile(NSString *path, NSString *text, NSError * _Nullable * _Nullable error);
BOOL WQIsImagePath(NSString *path);

void WQSetCopiedFilePath(NSString * _Nullable path);
NSString * _Nullable WQCopiedFilePath(void);

NS_ASSUME_NONNULL_END
