#import "FileDetailViewController.h"
#import "TextEditorViewController.h"
#import "WQSession.h"
#import "WQUtils.h"
#import <sys/stat.h>

@interface FileDetailViewController ()
@property (nonatomic, strong) WQSession *session;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) UILabel *metaLabel;
@property (nonatomic, strong) UIStackView *actionsStack;
@property (nonatomic, strong, nullable) UIView *contentView;
@property (nonatomic, strong, nullable) UIButton *editButton;
@property (nonatomic, copy, nullable) NSString *previewText;
@property (nonatomic, strong, nullable) UIImage *previewImage;
@property (nonatomic, strong, nullable) NSError *loadError;
@property (nonatomic, assign) BOOL isText;
@property (nonatomic, assign) BOOL isImage;
@property (nonatomic, assign) BOOL isSymlink;
@property (nonatomic, assign) BOOL truncated;
@property (nonatomic, assign) BOOL editable;
@property (nonatomic, assign) unsigned long long fileSize;
@property (nonatomic, strong, nullable) NSDate *modificationDate;
@end

@implementation FileDetailViewController

- (instancetype)initWithSession:(WQSession *)session path:(NSString *)path {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _session = session;
        _path = [path copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = [UIColor systemBackgroundColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    self.metaLabel = [[UILabel alloc] init];
    self.metaLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.metaLabel.font = [UIFont systemFontOfSize:12];
    self.metaLabel.textColor = [UIColor secondaryLabelColor];
    self.metaLabel.numberOfLines = 2;
    self.metaLabel.text = @"正在读取…";
    [self.view addSubview:self.metaLabel];

    UIButton *copyButton = [self actionButtonWithTitle:@"复制" action:@selector(copyTapped)];
    UIButton *exportButton = [self actionButtonWithTitle:@"导出" action:@selector(exportTapped)];
    self.editButton = [self actionButtonWithTitle:@"编辑" action:@selector(editTapped)];
    UIButton *shareButton = [self actionButtonWithTitle:@"分享" action:@selector(shareTapped:)];
    UIButton *renameButton = [self actionButtonWithTitle:@"重命名" action:@selector(renameTapped)];
    UIButton *deleteButton = [self actionButtonWithTitle:@"删除" action:@selector(deleteTapped)];
    [deleteButton setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];
    self.editButton.enabled = NO;

    self.actionsStack = [[UIStackView alloc] initWithArrangedSubviews:@[
        copyButton, exportButton, self.editButton, shareButton, renameButton, deleteButton
    ]];
    self.actionsStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.actionsStack.axis = UILayoutConstraintAxisHorizontal;
    self.actionsStack.distribution = UIStackViewDistributionFillEqually;
    self.actionsStack.alignment = UIStackViewAlignmentFill;
    self.actionsStack.spacing = 6;
    [self.view addSubview:self.actionsStack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.metaLabel.topAnchor constraintEqualToAnchor:safe.topAnchor constant:8],
        [self.metaLabel.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:16],
        [self.metaLabel.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-16],
        [self.actionsStack.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:12],
        [self.actionsStack.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-12],
        [self.actionsStack.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-8],
        [self.actionsStack.heightAnchor constraintEqualToConstant:44],
    ]];

    [self updateTitle];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateTitle];
    [self reloadFile];
}

- (void)updateTitle {
    self.title = self.path.lastPathComponent.length > 0 ? self.path.lastPathComponent : @"文件";
}

- (UIButton *)actionButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:14 weight:UIFontWeightMedium];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.75;
    button.backgroundColor = [UIColor secondarySystemBackgroundColor];
    button.layer.cornerRadius = 8;
    button.clipsToBounds = YES;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (void)reloadFile {
    NSString *path = self.path;
    __weak typeof(self) weakSelf = self;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSFileManager *fm = [NSFileManager defaultManager];
            NSError *attrError = nil;
            NSDictionary<NSFileAttributeKey, id> *attrs = [fm attributesOfItemAtPath:path error:&attrError];
            unsigned long long size = [attrs[NSFileSize] unsignedLongLongValue];
            NSDate *date = attrs[NSFileModificationDate];

            struct stat st;
            BOOL isLink = (lstat(path.fileSystemRepresentation, &st) == 0 && S_ISLNK(st.st_mode));

            BOOL isImagePath = WQIsImagePath(path);
            UIImage *image = nil;
            NSString *text = nil;
            BOOL isText = NO;
            BOOL truncated = NO;
            NSError *readError = nil;

            if (isImagePath) {
                image = [UIImage imageWithContentsOfFile:path];
            }
            if (!image) {
                BOOL ok = WQReadTextFile(path, &text, &isText, &truncated, &readError);
                if (!ok && !readError) readError = attrError;
            }
            if (!attrs && attrError && !readError) readError = attrError;

            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;

                strongSelf.fileSize = size;
                strongSelf.modificationDate = date;
                strongSelf.isSymlink = isLink;
                strongSelf.isImage = (image != nil);
                strongSelf.previewImage = image;
                strongSelf.previewText = text;
                strongSelf.isText = isText;
                strongSelf.truncated = truncated;
                strongSelf.loadError = readError;
                strongSelf.editable = isText && !truncated && !isLink && size <= (2ULL * 1024ULL * 1024ULL);

                [strongSelf updateMeta];
                [strongSelf updateContent];
            });
        }
    });
}

- (void)updateMeta {
    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (self.isSymlink) [parts addObject:@"符号链接"];
    if (self.fileSize > 0 || !self.isSymlink) [parts addObject:WQFormatSize(self.fileSize)];
    if (self.modificationDate) [parts addObject:WQFormatDate(self.modificationDate)];
    self.metaLabel.text = parts.count > 0 ? [parts componentsJoinedByString:@" · "] : @"";
}

- (void)updateContent {
    [self.contentView removeFromSuperview];
    self.contentView = nil;

    UIView *content = [[UIView alloc] init];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    content.backgroundColor = [UIColor secondarySystemBackgroundColor];
    content.layer.cornerRadius = 10;
    content.clipsToBounds = YES;
    [self.view addSubview:content];
    self.contentView = content;

    [NSLayoutConstraint activateConstraints:@[
        [content.topAnchor constraintEqualToAnchor:self.metaLabel.bottomAnchor constant:8],
        [content.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor constant:8],
        [content.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-8],
        [content.bottomAnchor constraintEqualToAnchor:self.actionsStack.topAnchor constant:-8],
    ]];

    if (self.isImage && self.previewImage) {
        UIImageView *imageView = [[UIImageView alloc] initWithImage:self.previewImage];
        imageView.translatesAutoresizingMaskIntoConstraints = NO;
        imageView.contentMode = UIViewContentModeScaleAspectFit;
        imageView.backgroundColor = [UIColor secondarySystemBackgroundColor];
        [content addSubview:imageView];
        [NSLayoutConstraint activateConstraints:@[
            [imageView.topAnchor constraintEqualToAnchor:content.topAnchor],
            [imageView.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [imageView.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [imageView.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        ]];
    } else {
        UITextView *textView = [[UITextView alloc] init];
        textView.translatesAutoresizingMaskIntoConstraints = NO;
        textView.editable = NO;
        textView.selectable = YES;
        textView.backgroundColor = [UIColor clearColor];
        textView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
        textView.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
        textView.textColor = [UIColor labelColor];

        if (self.loadError) {
            textView.text = [NSString stringWithFormat:@"无法读取文件：%@", self.loadError.localizedDescription];
        } else if (self.isText) {
            NSString *display = self.previewText ?: @"";
            if (self.truncated) {
                display = [display stringByAppendingString:@"\n\n[预览已截断，仅显示前 512 KiB；编辑已禁用]"];
            }
            textView.text = display;
        } else {
            textView.text = @"该文件不是可预览的 UTF-8 文本，也不是受支持的图片格式。\n\n可以使用“复制”、“导出”或“分享”处理它。";
        }

        [content addSubview:textView];
        [NSLayoutConstraint activateConstraints:@[
            [textView.topAnchor constraintEqualToAnchor:content.topAnchor],
            [textView.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [textView.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
            [textView.bottomAnchor constraintEqualToAnchor:content.bottomAnchor],
        ]];
    }

    self.editButton.enabled = self.editable;
    [self.view setNeedsLayout];
}

#pragma mark - Actions

- (void)copyTapped {
    NSError *error = nil;
    NSString *staged = nil;
    if (!WQStageCopyOfPath(self.path, &error, &staged)) {
        WQShowError(self, @"复制失败", error);
        return;
    }
    WQSetCopiedFilePath(staged);
    WQShowAlert(self, @"已复制", @"已暂存到应用内剪贴板。前往目标文件夹后点右上角 ＋ → 粘贴。");
}

- (void)exportTapped {
    NSError *error = nil;
    NSString *dest = nil;
    if (!WQExportToMyFiles(self.path, &error, &dest)) {
        WQShowError(self, @"导出失败", error);
        return;
    }
    WQShowAlert(self, @"已导出", [NSString stringWithFormat:@"已保存到“我的文件”/Exports/%@。", dest.lastPathComponent]);
}

- (void)editTapped {
    if (!self.editable) {
        WQShowAlert(self, @"不可编辑", @"该文件不是可编辑的 UTF-8 文本，或内容过大/被截断。");
        return;
    }
    TextEditorViewController *vc = [[TextEditorViewController alloc] initWithSession:self.session path:self.path];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)shareTapped:(UIButton *)sender {
    NSString *shareDir = [NSTemporaryDirectory() stringByAppendingPathComponent:@"Share"];
    NSError *dirError = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:shareDir
                                   withIntermediateDirectories:YES
                                                    attributes:nil
                                                         error:&dirError]) {
        WQShowError(self, @"分享失败", dirError);
        return;
    }

    NSError *error = nil;
    NSString *tempPath = nil;
    if (!WQCopyItemToDirectory(self.path, shareDir, &error, &tempPath)) {
        WQShowError(self, @"分享失败", error);
        return;
    }

    UIActivityViewController *activity = [[UIActivityViewController alloc]
        initWithActivityItems:@[[NSURL fileURLWithPath:tempPath]]
        applicationActivities:nil];
    if (activity.popoverPresentationController) {
        activity.popoverPresentationController.sourceView = sender ?: self.view;
        activity.popoverPresentationController.sourceRect = sender ? sender.bounds : CGRectMake(self.view.bounds.size.width / 2, self.view.bounds.size.height / 2, 1, 1);
        activity.popoverPresentationController.permittedArrowDirections = UIPopoverArrowDirectionAny;
    }
    [self presentViewController:activity animated:YES completion:nil];
}

- (void)renameTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"重命名"
                                                                   message:@"输入新名称"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.text = self.path.lastPathComponent;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"保存" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *input = alert.textFields.firstObject.text ?: @"";
        WQAfterDelay(0.12, ^{ [weakSelf renameToName:input]; });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (BOOL)isValidName:(NSString *)name {
    if (name.length == 0) return NO;
    if ([name isEqualToString:@"."] || [name isEqualToString:@".."]) return NO;
    if ([name containsString:@"/"]) return NO;
    if (name.length > 240) return NO;
    return YES;
}

- (void)renameToName:(NSString *)rawName {
    NSString *name = [rawName stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (![self isValidName:name]) {
        WQShowAlert(self, @"名称无效", @"名称不能为空，不能是 . 或 ..，且不能包含 /。");
        return;
    }
    if ([name isEqualToString:self.path.lastPathComponent]) return;

    NSString *directory = [self.path stringByDeletingLastPathComponent];
    NSString *destination = [directory stringByAppendingPathComponent:name];
    if ([[NSFileManager defaultManager] fileExistsAtPath:destination]) {
        WQShowAlert(self, @"已存在", [NSString stringWithFormat:@"“%@”已存在。", name]);
        return;
    }
    NSError *error = nil;
    if (![[NSFileManager defaultManager] moveItemAtPath:self.path toPath:destination error:&error]) {
        WQShowError(self, @"重命名失败", error);
        return;
    }
    self.path = destination;
    [self updateTitle];
    [self reloadFile];
}

- (void)deleteTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"确认删除"
                                                                   message:[NSString stringWithFormat:@"将删除“%@”。此操作不可撤销。", self.path.lastPathComponent]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSError *error = nil;
        if (![[NSFileManager defaultManager] removeItemAtPath:strongSelf.path error:&error]) {
            WQAfterDelay(0.12, ^{ WQShowError(strongSelf, @"删除失败", error); });
            return;
        }
        [strongSelf.navigationController popViewControllerAnimated:YES];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
