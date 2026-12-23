#import "FileBrowserViewController.h"
#import "FileDetailViewController.h"
#import "TextEditorViewController.h"
#import "WQCore.h"
#import "WQSession.h"
#import "WQUtils.h"

@interface FileBrowserViewController ()
@property (nonatomic, strong) WQSession *session;
@property (nonatomic, copy) NSString *currentPath;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, id> *> *entries;
@property (nonatomic, strong, nullable) NSError *loadError;
@property (nonatomic, assign) BOOL loading;
@property (nonatomic, assign) BOOL needsReload;
@end

@implementation FileBrowserViewController

- (instancetype)initWithSession:(WQSession *)session path:(NSString *)path {
    self = [super initWithStyle:UITableViewStylePlain];
    if (self) {
        _session = session;
        _currentPath = [path copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.allowsMultipleSelection = NO;
    [self updateTitle];
    [self updateMenu];
    [self reload];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self updateTitle];
    [self updateMenu];
    [self reload];
}

- (void)updateTitle {
    if ([self.currentPath isEqualToString:self.session.rootPath] && self.session.displayName.length > 0) {
        self.title = self.session.displayName;
    } else {
        NSString *last = self.currentPath.lastPathComponent;
        self.title = last.length > 0 ? last : self.session.displayName;
    }
}

#pragma mark - Loading

- (void)reload {
    if (self.loading) {
        self.needsReload = YES;
        return;
    }
    self.loading = YES;
    self.loadError = nil;
    self.entries = nil;
    [self.tableView reloadData];

    NSString *path = [self.currentPath copy];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSError *error = nil;
            NSArray<NSDictionary<NSString *, id> *> *items = WQListDirectory(path, &error);
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf.entries = items;
                strongSelf.loadError = error;
                strongSelf.loading = NO;
                [strongSelf.tableView reloadData];
                if (strongSelf.needsReload) {
                    strongSelf.needsReload = NO;
                    [strongSelf reload];
                }
            });
        }
    });
}

- (UITableViewCell *)messageCellWithText:(NSString *)text showSpinner:(BOOL)showSpinner {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = text;
    cell.textLabel.font = [UIFont systemFontOfSize:15];
    cell.textLabel.textColor = [UIColor secondaryLabelColor];
    cell.textLabel.numberOfLines = 0;
    if (showSpinner) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    } else if (self.loadError) {
        cell.textLabel.textColor = [UIColor systemRedColor];
    }
    return cell;
}

#pragma mark - Table view data source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.loading || self.loadError || self.entries.count == 0) return 1;
    return (NSInteger)self.entries.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.loading) return self.currentPath;
    if (self.loadError) return self.currentPath;
    return [NSString stringWithFormat:@"%@\n长按项目可复制、导出、重命名或删除；点 ＋ 可新建、粘贴或刷新。", self.currentPath];
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.loading) {
        return [self messageCellWithText:@"正在读取文件夹…" showSpinner:YES];
    }
    if (self.loadError || self.entries.count == 0) {
        NSString *text = self.loadError ? self.loadError.localizedDescription : @"空文件夹";
        return [self messageCellWithText:text showSpinner:NO];
    }

    static NSString *identifier = @"FileCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
    }

    NSDictionary<NSString *, id> *entry = self.entries[(NSUInteger)indexPath.row];
    NSString *name = entry[@"name"];
    NSString *path = entry[@"path"];
    BOOL isDir = [entry[@"isDirectory"] boolValue];
    BOOL isLink = [entry[@"isSymlink"] boolValue];
    unsigned long long size = [entry[@"size"] unsignedLongLongValue];
    NSDate *date = entry[@"modificationDate"];

    cell.textLabel.text = name;
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    cell.textLabel.textColor = [UIColor labelColor];

    if (isLink) {
        cell.detailTextLabel.text = @"符号链接";
    } else if (isDir) {
        cell.detailTextLabel.text = @"文件夹";
    } else {
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@", WQFormatSize(size), WQFormatDate(date)];
    }
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];

    NSString *imageName = @"doc.text";
    if (isLink) {
        imageName = @"link";
    } else if (isDir) {
        imageName = @"folder.fill";
    } else if (WQIsImagePath(path)) {
        imageName = @"photo";
    }
    cell.imageView.image = [UIImage systemImageNamed:imageName];
    cell.imageView.tintColor = [UIColor systemBlueColor];

    if (isDir && !isLink) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        cell.accessoryType = UITableViewCellAccessoryNone;
    }
    return cell;
}

#pragma mark - Table view delegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.loading || self.loadError || self.entries.count == 0) return;

    NSDictionary<NSString *, id> *entry = self.entries[(NSUInteger)indexPath.row];
    NSString *path = entry[@"path"];
    BOOL isDir = [entry[@"isDirectory"] boolValue];
    BOOL isLink = [entry[@"isSymlink"] boolValue];

    if (isDir && !isLink) {
        FileBrowserViewController *vc = [[FileBrowserViewController alloc] initWithSession:self.session path:path];
        [self.navigationController pushViewController:vc animated:YES];
    } else {
        FileDetailViewController *vc = [[FileDetailViewController alloc] initWithSession:self.session path:path];
        [self.navigationController pushViewController:vc animated:YES];
    }
}

- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                                        point:(CGPoint)point {
    if (self.loading || self.loadError || self.entries.count == 0) return nil;
    NSDictionary<NSString *, id> *entry = self.entries[(NSUInteger)indexPath.row];
    NSString *path = entry[@"path"];
    __weak typeof(self) weakSelf = self;

    return [UIContextMenuConfiguration configurationWithIdentifier:nil
                                                    previewProvider:nil
                                                     actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggestedActions) {
        UIAction *copy = [UIAction actionWithTitle:@"复制"
                                             image:[UIImage systemImageNamed:@"doc.on.doc"]
                                        identifier:nil
                                           handler:^(__kindof UIAction *action) {
            WQAfterDelay(0.15, ^{ [weakSelf copyPath:path]; });
        }];
        UIAction *exportAction = [UIAction actionWithTitle:@"导出到我的文件"
                                                      image:[UIImage systemImageNamed:@"square.and.arrow.up"]
                                                 identifier:nil
                                                    handler:^(__kindof UIAction *action) {
            WQAfterDelay(0.15, ^{ [weakSelf exportPath:path]; });
        }];
        UIAction *rename = [UIAction actionWithTitle:@"重命名"
                                               image:[UIImage systemImageNamed:@"pencil"]
                                          identifier:nil
                                             handler:^(__kindof UIAction *action) {
            WQAfterDelay(0.15, ^{ [weakSelf promptRenamePath:path]; });
        }];
        UIAction *deleteAction = [UIAction actionWithTitle:@"删除"
                                                     image:[UIImage systemImageNamed:@"trash"]
                                                identifier:nil
                                                   handler:^(__kindof UIAction *action) {
            WQAfterDelay(0.15, ^{ [weakSelf confirmDeletePath:path]; });
        }];
        deleteAction.attributes = UIMenuElementAttributesDestructive;
        return [UIMenu menuWithTitle:@"" children:@[copy, exportAction, rename, deleteAction]];
    }];
}

#pragma mark - Plus menu / new / paste / rename / delete

- (UIBarButtonItem *)makePlusItem {
    __weak typeof(self) weakSelf = self;

    UIAction *newFile = [UIAction actionWithTitle:@"新建文件"
                                            image:[UIImage systemImageNamed:@"doc.badge.plus"]
                                       identifier:nil
                                          handler:^(__kindof UIAction *action) {
        WQAfterDelay(0.15, ^{ [weakSelf promptNewFile]; });
    }];
    UIAction *newFolder = [UIAction actionWithTitle:@"新建文件夹"
                                              image:[UIImage systemImageNamed:@"folder.badge.plus"]
                                         identifier:nil
                                            handler:^(__kindof UIAction *action) {
        WQAfterDelay(0.15, ^{ [weakSelf promptNewFolder]; });
    }];

    NSString *copied = WQCopiedFilePath();
    NSString *pasteTitle = copied.length > 0
        ? [NSString stringWithFormat:@"粘贴 %@", copied.lastPathComponent]
        : @"粘贴";
    UIAction *paste = [UIAction actionWithTitle:pasteTitle
                                          image:[UIImage systemImageNamed:@"doc.on.clipboard"]
                                     identifier:nil
                                        handler:^(__kindof UIAction *action) {
        WQAfterDelay(0.15, ^{ [weakSelf paste]; });
    }];
    if (copied.length == 0) {
        paste.attributes = UIMenuElementAttributesDisabled;
    }

    UIAction *refresh = [UIAction actionWithTitle:@"刷新"
                                            image:[UIImage systemImageNamed:@"arrow.clockwise"]
                                       identifier:nil
                                          handler:^(__kindof UIAction *action) {
        [weakSelf reload];
    }];

    UIBarButtonItem *item = [[UIBarButtonItem alloc] initWithImage:[UIImage systemImageNamed:@"plus"]
                                                               menu:[UIMenu menuWithTitle:@"" children:@[newFile, newFolder, paste, refresh]]];
    item.accessibilityLabel = @"操作";
    return item;
}

- (void)updateMenu {
    self.navigationItem.rightBarButtonItem = [self makePlusItem];
}

- (NSString *)trimmedInput:(NSString *)input {
    return [input stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

- (BOOL)isValidName:(NSString *)name {
    if (name.length == 0) return NO;
    if ([name isEqualToString:@"."] || [name isEqualToString:@".."]) return NO;
    if ([name containsString:@"/"]) return NO;
    if (name.length > 240) return NO;
    return YES;
}

- (void)promptWithTitle:(NSString *)title
                message:(NSString *)message
            defaultText:(NSString *)defaultText
             submitTitle:(NSString *)submitTitle
                 handler:(void (^)(NSString *input))handler {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:title
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.text = defaultText;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:submitTitle style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *input = alert.textFields.firstObject.text ?: @"";
        WQAfterDelay(0.12, ^{ handler(input); });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)promptNewFile {
    __weak typeof(self) weakSelf = self;
    [self promptWithTitle:@"新建文件" message:@"输入文件名" defaultText:@"new.txt" submitTitle:@"创建"
                  handler:^(NSString *input) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf createNewFileWithName:input];
    }];
}

- (void)promptNewFolder {
    __weak typeof(self) weakSelf = self;
    [self promptWithTitle:@"新建文件夹" message:@"输入文件夹名" defaultText:@"新建文件夹" submitTitle:@"创建"
                  handler:^(NSString *input) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf createNewFolderWithName:input];
    }];
}

- (void)createNewFileWithName:(NSString *)rawName {
    NSString *name = [self trimmedInput:rawName];
    if (![self isValidName:name]) {
        WQShowAlert(self, @"名称无效", @"文件名不能为空，不能是 . 或 ..，且不能包含 /。");
        return;
    }
    NSString *path = [self.currentPath stringByAppendingPathComponent:name];
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
        WQShowAlert(self, @"已存在", [NSString stringWithFormat:@"“%@”已存在。", name]);
        return;
    }
    NSError *error = nil;
    if (![[NSData data] writeToFile:path options:NSDataWritingAtomic error:&error]) {
        WQShowError(self, @"创建失败", error);
        return;
    }
    [self reload];
    TextEditorViewController *vc = [[TextEditorViewController alloc] initWithSession:self.session path:path];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)createNewFolderWithName:(NSString *)rawName {
    NSString *name = [self trimmedInput:rawName];
    if (![self isValidName:name]) {
        WQShowAlert(self, @"名称无效", @"文件夹名不能为空，不能是 . 或 ..，且不能包含 /。");
        return;
    }
    NSString *path = [self.currentPath stringByAppendingPathComponent:name];
    if ([[NSFileManager defaultManager] fileExistsAtPath:path]) {
        WQShowAlert(self, @"已存在", [NSString stringWithFormat:@"“%@”已存在。", name]);
        return;
    }
    NSError *error = nil;
    if (![[NSFileManager defaultManager] createDirectoryAtPath:path
                                  withIntermediateDirectories:NO
                                                   attributes:nil
                                                        error:&error]) {
        WQShowError(self, @"创建失败", error);
        return;
    }
    [self reload];
}

- (void)copyPath:(NSString *)path {
    NSError *error = nil;
    NSString *staged = nil;
    if (!WQStageCopyOfPath(path, &error, &staged)) {
        WQShowError(self, @"复制失败", error);
        return;
    }
    WQSetCopiedFilePath(staged);
    [self updateMenu];
    WQShowAlert(self, @"已复制", @"已暂存到应用内剪贴板。前往目标文件夹后点右上角 ＋ → 粘贴。");
}

- (void)paste {
    NSString *source = WQCopiedFilePath();
    if (source.length == 0) {
        WQShowAlert(self, @"剪贴板为空", @"请先长按一个项目并选择“复制”。");
        return;
    }
    NSError *error = nil;
    NSString *dest = nil;
    if (!WQCopyItemToDirectory(source, self.currentPath, &error, &dest)) {
        WQShowError(self, @"粘贴失败", error);
        return;
    }
    [self reload];
    WQShowAlert(self, @"已粘贴", [NSString stringWithFormat:@"已粘贴为“%@”。", dest.lastPathComponent]);
}

- (void)exportPath:(NSString *)path {
    NSError *error = nil;
    NSString *dest = nil;
    if (!WQExportToMyFiles(path, &error, &dest)) {
        WQShowError(self, @"导出失败", error);
        return;
    }
    WQShowAlert(self, @"已导出", [NSString stringWithFormat:@"已保存到“我的文件”/Exports/%@。", dest.lastPathComponent]);
}

- (void)promptRenamePath:(NSString *)path {
    __weak typeof(self) weakSelf = self;
    [self promptWithTitle:@"重命名" message:@"输入新名称" defaultText:path.lastPathComponent submitTitle:@"保存"
                  handler:^(NSString *input) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf renamePath:path toName:input];
    }];
}

- (void)renamePath:(NSString *)path toName:(NSString *)rawName {
    NSString *name = [self trimmedInput:rawName];
    if (![self isValidName:name]) {
        WQShowAlert(self, @"名称无效", @"名称不能为空，不能是 . 或 ..，且不能包含 /。");
        return;
    }
    if ([name isEqualToString:path.lastPathComponent]) return;
    NSString *destination = [self.currentPath stringByAppendingPathComponent:name];
    if ([[NSFileManager defaultManager] fileExistsAtPath:destination]) {
        WQShowAlert(self, @"已存在", [NSString stringWithFormat:@"“%@”已存在。", name]);
        return;
    }
    NSError *error = nil;
    if (![[NSFileManager defaultManager] moveItemAtPath:path toPath:destination error:&error]) {
        WQShowError(self, @"重命名失败", error);
        return;
    }
    [self reload];
}

- (void)confirmDeletePath:(NSString *)path {
    NSString *name = path.lastPathComponent;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"确认删除"
                                                                   message:[NSString stringWithFormat:@"将删除“%@”。此操作不可撤销。", name]
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"删除" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        NSError *error = nil;
        if (![[NSFileManager defaultManager] removeItemAtPath:path error:&error]) {
            WQAfterDelay(0.12, ^{ WQShowError(strongSelf, @"删除失败", error); });
        } else {
            [strongSelf reload];
        }
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

@end
