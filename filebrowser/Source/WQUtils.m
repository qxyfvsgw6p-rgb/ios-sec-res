#import "WQUtils.h"
#import <dispatch/dispatch.h>
#import <errno.h>
#import <limits.h>
#import <string.h>
#import <sys/stat.h>

static NSString *gCopiedPath = nil;

static NSObject *WQCopyLock(void) {
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        lock = [NSObject new];
    });
    return lock;
}

void WQAfterDelay(NSTimeInterval delay, dispatch_block_t block) {
    if (!block) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), block);
}

void WQShowAlert(UIViewController *viewController, NSString *title, NSString *message) {
    if (!viewController) return;
    void (^present)(void) = ^{
        UIViewController *presenter = viewController;
        while (presenter.presentedViewController) {
            presenter = presenter.presentedViewController;
        }
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                       message:message
                                                                preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:@"好" style:UIAlertActionStyleDefault handler:nil]];
        [presenter presentViewController:alert animated:YES completion:nil];
    };
    if ([NSThread isMainThread]) {
        present();
    } else {
        dispatch_async(dispatch_get_main_queue(), present);
    }
}

void WQShowError(UIViewController *viewController, NSString *title, NSError *error) {
    NSString *message = error.localizedDescription ?: @"操作失败。";
    WQShowAlert(viewController, title, message);
}

NSString *WQFormatSize(unsigned long long size) {
    NSByteCountFormatter *formatter = [[NSByteCountFormatter alloc] init];
    formatter.countStyle = NSByteCountFormatterCountStyleFile;
    return [formatter stringFromByteCount:(long long)size];
}

NSString *WQFormatDate(NSDate *date) {
    if (!date) return @"";
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm";
    return [formatter stringFromDate:date];
}

NSArray<NSDictionary<NSString *, id> *> *WQListDirectory(NSString *path, NSError **error) {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *listError = nil;
    NSArray<NSString *> *names = [fm contentsOfDirectoryAtPath:path error:&listError];
    if (!names) {
        if (error) *error = listError;
        return nil;
    }

    NSMutableArray<NSDictionary<NSString *, id> *> *result = [NSMutableArray array];
    for (NSString *name in names) {
        NSString *child = [path stringByAppendingPathComponent:name];
        struct stat st;
        if (lstat(child.fileSystemRepresentation, &st) != 0) {
            continue;
        }
        BOOL isLink = S_ISLNK(st.st_mode) ? YES : NO;
        BOOL isDir = S_ISDIR(st.st_mode) ? YES : NO;
        NSDictionary *item = @{
            @"name": name,
            @"path": child,
            @"isDirectory": @(isDir),
            @"isSymlink": @(isLink),
            @"size": @((unsigned long long)st.st_size),
            @"modificationDate": [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)st.st_mtime],
        };
        [result addObject:item];
    }

    [result sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        BOOL aDir = [a[@"isDirectory"] boolValue];
        BOOL bDir = [b[@"isDirectory"] boolValue];
        if (aDir != bDir) return aDir ? NSOrderedAscending : NSOrderedDescending;
        return [a[@"name"] localizedCaseInsensitiveCompare:b[@"name"]];
    }];
    return result;
}

BOOL WQIsPathInside(NSString *path, NSString *root) {
    if (path.length == 0 || root.length == 0) return NO;
    NSString *p = [path stringByStandardizingPath];
    NSString *r = [root stringByStandardizingPath];
    if (p.length == 0 || r.length == 0) return NO;
    while (r.length > 1 && [r hasSuffix:@"/"]) {
        r = [r substringToIndex:r.length - 1];
    }
    if ([r isEqualToString:@"/"]) return [p hasPrefix:@"/"];
    if ([p isEqualToString:r]) return YES;
    return [p hasPrefix:[r stringByAppendingString:@"/"]];
}

NSString *WQUniqueDestinationPath(NSString *directory, NSString *name, BOOL isDirectory) {
    NSFileManager *fm = [NSFileManager defaultManager];
    if (name.length == 0) name = isDirectory ? @"Folder" : @"File";

    NSString *base = name;
    NSString *extension = @"";
    if (!isDirectory) {
        NSString *ext = [name pathExtension];
        if (ext.length > 0) {
            base = [name stringByDeletingPathExtension];
            extension = [@"." stringByAppendingString:ext];
        }
    }

    NSString *candidate = [directory stringByAppendingPathComponent:name];
    if (![fm fileExistsAtPath:candidate]) return candidate;

    for (int i = 2; i < 10000; i++) {
        NSString *candidateName = [NSString stringWithFormat:@"%@ (%d)%@", base, i, extension];
        candidate = [directory stringByAppendingPathComponent:candidateName];
        if (![fm fileExistsAtPath:candidate]) return candidate;
    }

    NSString *fallback = [NSString stringWithFormat:@"%@-%@%@", base, [[NSUUID UUID] UUIDString], extension];
    return [directory stringByAppendingPathComponent:fallback];
}

BOOL WQCopyItemToDirectory(NSString *source,
                           NSString *destinationDirectory,
                           NSError **error,
                           NSString **destination) {
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL isDir = NO;
    if (![fm fileExistsAtPath:source isDirectory:&isDir]) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:ENOENT
                                     userInfo:@{NSLocalizedDescriptionKey: @"源项目不存在。"}];
        }
        return NO;
    }

    BOOL destIsDir = NO;
    if (![fm fileExistsAtPath:destinationDirectory isDirectory:&destIsDir] || !destIsDir) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:ENOENT
                                     userInfo:@{NSLocalizedDescriptionKey: @"目标文件夹不存在。"}];
        }
        return NO;
    }

    NSString *destinationPath = WQUniqueDestinationPath(destinationDirectory, source.lastPathComponent, isDir);
    if (isDir && WQIsPathInside(destinationPath, source)) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:EINVAL
                                     userInfo:@{NSLocalizedDescriptionKey: @"不能把文件夹复制到它自己内部。"}];
        }
        return NO;
    }

    if (![fm copyItemAtPath:source toPath:destinationPath error:error]) {
        return NO;
    }
    if (destination) *destination = destinationPath;
    return YES;
}

BOOL WQExportToMyFiles(NSString *source, NSError **error, NSString **destination) {
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documents = dirs.firstObject;
    if (documents.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:ENOENT
                                     userInfo:@{NSLocalizedDescriptionKey: @"找不到应用 Documents 目录。"}];
        }
        return NO;
    }

    NSString *exports = [documents stringByAppendingPathComponent:@"Exports"];
    NSError *createError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:exports
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&createError]) {
        if (error) *error = createError;
        return NO;
    }
    return WQCopyItemToDirectory(source, exports, error, destination);
}

BOOL WQStageCopyOfPath(NSString *source, NSError **error, NSString **stagedPath) {
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documents = dirs.firstObject;
    if (documents.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:ENOENT
                                     userInfo:@{NSLocalizedDescriptionKey: @"找不到应用 Documents 目录。"}];
        }
        return NO;
    }

    NSString *clipboard = [documents stringByAppendingPathComponent:@".Clipboard"];
    if (WQIsPathInside(source, clipboard)) {
        if (stagedPath) *stagedPath = source;
        return YES;
    }
    if (WQIsPathInside(clipboard, source)) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:EINVAL
                                     userInfo:@{NSLocalizedDescriptionKey: @"不能把该文件夹放入剪贴板。"}];
        }
        return NO;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    if ([fm fileExistsAtPath:clipboard]) {
        NSError *removeError = nil;
        if (![fm removeItemAtPath:clipboard error:&removeError]) {
            if (error) *error = removeError;
            return NO;
        }
    }
    NSError *createError = nil;
    if (![fm createDirectoryAtPath:clipboard
       withIntermediateDirectories:YES
                        attributes:nil
                             error:&createError]) {
        if (error) *error = createError;
        return NO;
    }

    return WQCopyItemToDirectory(source, clipboard, error, stagedPath);
}

BOOL WQReadTextFile(NSString *path,
                    NSString **text,
                    BOOL *isText,
                    BOOL *truncated,
                    NSError **error) {
    if (text) *text = nil;
    if (isText) *isText = NO;
    if (truncated) *truncated = NO;

    NSFileManager *fm = [NSFileManager defaultManager];
    NSError *attrError = nil;
    NSDictionary<NSFileAttributeKey, id> *attrs = [fm attributesOfItemAtPath:path error:&attrError];
    if (!attrs) {
        if (error) *error = attrError;
        return NO;
    }

    unsigned long long fileSize = [attrs[NSFileSize] unsignedLongLongValue];
    const NSUInteger previewLimit = 512 * 1024;
    NSUInteger readLength = (NSUInteger)MIN(fileSize, (unsigned long long)previewLimit);

    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:EIO
                                     userInfo:@{NSLocalizedDescriptionKey: @"无法打开文件。"}];
        }
        return NO;
    }
    NSData *data = [handle readDataOfLength:readLength];
    [handle closeFile];

    if (memchr(data.bytes, 0, data.length) != NULL) {
        if (isText) *isText = NO;
        if (truncated) *truncated = (fileSize > data.length);
        return YES;
    }

    BOOL wasTruncated = (fileSize > data.length);
    NSString *string = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (!string && wasTruncated) {
        for (NSUInteger trim = 1; trim <= 3 && trim < data.length; trim++) {
            NSData *prefix = [data subdataWithRange:NSMakeRange(0, data.length - trim)];
            string = [[NSString alloc] initWithData:prefix encoding:NSUTF8StringEncoding];
            if (string) break;
        }
    }
    if (!string) {
        if (isText) *isText = NO;
        if (truncated) *truncated = wasTruncated;
        return YES;
    }

    if (text) *text = string;
    if (isText) *isText = YES;
    if (truncated) *truncated = wasTruncated;
    return YES;
}

BOOL WQWriteTextFile(NSString *path, NSString *text, NSError **error) {
    NSData *data = [text dataUsingEncoding:NSUTF8StringEncoding];
    if (!data) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:EINVAL
                                     userInfo:@{NSLocalizedDescriptionKey: @"文本无法编码为 UTF-8。"}];
        }
        return NO;
    }
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

BOOL WQIsImagePath(NSString *path) {
    NSString *ext = path.pathExtension.lowercaseString;
    static NSSet<NSString *> *extensions = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        extensions = [NSSet setWithArray:@[@"png", @"jpg", @"jpeg", @"gif", @"heic", @"heif", @"webp", @"bmp", @"tif", @"tiff"]];
    });
    return [extensions containsObject:ext];
}

void WQSetCopiedFilePath(NSString *path) {
    @synchronized (WQCopyLock()) {
        gCopiedPath = [path copy];
    }
}

NSString *WQCopiedFilePath(void) {
    @synchronized (WQCopyLock()) {
        return [gCopiedPath copy];
    }
}
