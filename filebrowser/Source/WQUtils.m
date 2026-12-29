#import "WQUtils.h"
#import "WQCore.h"
#import <dirent.h>
#import <dispatch/dispatch.h>
#import <errno.h>
#import <limits.h>
#import <stdarg.h>
#import <stdio.h>
#import <string.h>
#import <sys/stat.h>

static NSObject *WQLogLock(void) {
    static NSObject *lock = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [NSObject new]; });
    return lock;
}

NSString *WQDebugLogPath(void) {
    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documents = dirs.firstObject;
    if (documents.length == 0) return @"";
    return [documents stringByAppendingPathComponent:@"wqfs-debug.log"];
}

void WQDebugLog(NSString *format, ...) {
    if (format.length == 0) return;
    va_list args;
    va_start(args, format);
    NSString *message = [[NSString alloc] initWithFormat:format arguments:args];
    va_end(args);
    if (message.length == 0) return;

    NSString *logPath = WQDebugLogPath();
    if (logPath.length == 0) return;
    static NSDateFormatter *formatter = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [[NSDateFormatter alloc] init];
        formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss.SSS";
        formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    });

    @synchronized (WQLogLock()) {
        NSString *line = [NSString stringWithFormat:@"%@ %@\n", [formatter stringFromDate:[NSDate date]], message];
        NSFileManager *fm = [NSFileManager defaultManager];
        // Keep the debug log small; rotate once it exceeds ~2 MiB.
        NSDictionary *attributes = [fm attributesOfItemAtPath:logPath error:nil];
        if ([attributes[NSFileSize] unsignedLongLongValue] > 2u * 1024u * 1024u) {
            [fm removeItemAtPath:logPath error:nil];
        }
        NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
        if (![fm fileExistsAtPath:logPath]) {
            [data writeToFile:logPath atomically:YES];
            return;
        }
        NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:logPath];
        if (!handle) return;
        @try {
            [handle seekToEndOfFile];
            [handle writeData:data];
        } @catch (NSException *exception) {
            // Logging must never break a file operation.
        } @finally {
            [handle closeFile];
        }
    }
}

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
    if (path.length == 0) {
        if (error) {
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain
                                         code:ENOENT
                                     userInfo:@{NSLocalizedDescriptionKey: @"目录路径为空。"}];
        }
        return nil;
    }

    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSMutableArray<NSDictionary<NSString *, id> *> *result = [NSMutableArray array];

    // Use opendir/readdir instead of NSFileManager so entries are never hidden
    // by Foundation's error handling. The old implementation dropped an entry
    // whenever lstat() failed, which made some protected dirs (e.g. a foreign
    // container's Library/Documents) disappear from the listing.
    DIR *dir = opendir(path.fileSystemRepresentation);
    if (dir) {
        struct dirent *entry = NULL;
        while ((entry = readdir(dir)) != NULL) {
            if (entry->d_name[0] == '.' &&
                (entry->d_name[1] == '\0' || (entry->d_name[1] == '.' && entry->d_name[2] == '\0'))) {
                continue;
            }
            NSString *name = [[NSString alloc] initWithBytes:entry->d_name
                                                      length:strlen(entry->d_name)
                                                    encoding:NSUTF8StringEncoding];
            if (name.length > 0) [names addObject:name];
        }
        closedir(dir);
    } else {
        int savedErrno = errno;
        NSError *listError = nil;
        NSArray<NSString *> *fallback = [[NSFileManager defaultManager]
            contentsOfDirectoryAtPath:path error:&listError];
        if (!fallback) {
            if (error) {
                *error = listError ?: [NSError errorWithDomain:NSPOSIXErrorDomain
                                                           code:savedErrno
                                                       userInfo:@{
                    NSLocalizedDescriptionKey: [NSString stringWithFormat:@"无法打开目录：%s", strerror(savedErrno)]
                }];
            }
            return nil;
        }
        [names addObjectsFromArray:fallback];
    }

    for (NSString *name in names) {
        NSString *child = [path stringByAppendingPathComponent:name];
        struct stat st;
        BOOL haveMetadata = NO;
        BOOL isLink = NO;
        BOOL isDir = NO;
        BOOL isUnknown = NO;

        if (lstat(child.fileSystemRepresentation, &st) == 0) {
            haveMetadata = YES;
            isLink = S_ISLNK(st.st_mode) ? YES : NO;
            isDir = S_ISDIR(st.st_mode) ? YES : NO;
        } else if (stat(child.fileSystemRepresentation, &st) == 0) {
            // lstat failed (e.g. a metadata restriction) but the target is
            // still identifiable. Keep the entry.
            haveMetadata = YES;
            isDir = S_ISDIR(st.st_mode) ? YES : NO;
        } else {
            // Metadata is unavailable. Probe whether it can be opened as a
            // directory; either way, list the entry instead of hiding it.
            DIR *probe = opendir(child.fileSystemRepresentation);
            if (probe) {
                closedir(probe);
                isDir = YES;
            }
            isUnknown = YES;
        }

        unsigned long long size = haveMetadata ? (unsigned long long)st.st_size : 0;
        NSDate *date = haveMetadata ? [NSDate dateWithTimeIntervalSince1970:(NSTimeInterval)st.st_mtime] : nil;
        NSMutableDictionary *item = [@{
            @"name": name,
            @"path": child,
            @"isDirectory": @(isDir),
            @"isSymlink": @(isLink),
            @"isUnknown": @(isUnknown),
            @"size": @(size),
        } mutableCopy];
        if (date) item[@"modificationDate"] = date;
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
    // Do NOT use stringByStandardizingPath alone here: on iOS it may strip
    // "/private" from one side (e.g. a directory root becomes /var/... while a
    // file under it stays /private/var/...), causing false containment
    // failures for foreign container file paths. WQCanonicalPath normalizes
    // /var -> /private/var on both sides and never resolves symlinks.
    NSString *p = WQCanonicalPath(path);
    NSString *r = WQCanonicalPath(root);
    if (p.length == 0 || r.length == 0) return NO;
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
