#import "RootsViewController.h"
#import "ContainerListViewController.h"
#import "FileBrowserViewController.h"
#import "WQCore.h"
#import "WQSession.h"
#import "WQUtils.h"

@interface RootsViewController ()
@property (nonatomic, copy) NSString *appGroup;
@property (nonatomic, copy) NSArray<NSArray<NSDictionary<NSString *, NSString *> *> *> *sections;
@property (nonatomic, copy) NSArray<NSString *> *sectionTitles;
@property (nonatomic, assign) BOOL warnedAboutGroup;
@end

@implementation RootsViewController

- (instancetype)init {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"WQ 文件浏览器";
    self.navigationController.navigationBar.prefersLargeTitles = YES;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAlways;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.appGroup = WQAccessibleGroup();
    [self rebuildSections];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self rebuildSections];
    [self.tableView reloadData];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (self.appGroup.length == 0 && !self.warnedAboutGroup) {
        self.warnedAboutGroup = YES;
        WQShowAlert(self,
                    @"未检测到 App Group",
                    [NSString stringWithFormat:@"沙盒逃逸需要 App Group entitlement（%@）。\n\n请用 iLoader 或 AltStore Classic 重新安装本 IPA；Sideloadly 会丢失 App Group。\n\n当前只有“我的文件”可用。", WQDefaultAppGroup]);
    }
}

- (void)rebuildSections {
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *files = [NSMutableArray array];
    [files addObject:@{
        @"title": @"我的文件",
        @"subtitle": @"本 App 的 Documents 目录",
        @"kind": @"myfiles",
        @"image": @"folder.fill",
    }];

    if (self.appGroup.length > 0) {
        NSURL *groupURL = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:self.appGroup];
        if (groupURL) {
            [files addObject:@{
                @"title": @"我的 App Group",
                @"subtitle": self.appGroup,
                @"kind": @"mygroup",
                @"image": @"square.stack.3d.up.fill",
                @"path": groupURL.path,
            }];
        }
    }

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *containers = [NSMutableArray array];
    [containers addObject:@{
        @"title": @"App 数据容器",
        @"subtitle": @"/private/var/mobile/Containers/Data/Application",
        @"kind": @"category",
        @"image": @"shippingbox.fill",
        @"parent": @"/private/var/mobile/Containers/Data/Application",
        @"direct": @"0",
        @"listTitle": @"App 数据容器",
    }];
    [containers addObject:@{
        @"title": @"App Group 容器",
        @"subtitle": @"/private/var/mobile/Containers/Shared/AppGroup",
        @"kind": @"category",
        @"image": @"square.stack.3d.up",
        @"parent": @"/private/var/mobile/Containers/Shared/AppGroup",
        @"direct": @"1",
        @"listTitle": @"App Group 容器",
    }];
    [containers addObject:@{
        @"title": @"System 数据容器",
        @"subtitle": @"/private/var/containers/Data/System",
        @"kind": @"category",
        @"image": @"internaldrive.fill",
        @"parent": @"/private/var/containers/Data/System",
        @"direct": @"1",
        @"listTitle": @"System 数据容器",
    }];
    [containers addObject:@{
        @"title": @"System Group 容器",
        @"subtitle": @"/private/var/containers/Shared/SystemGroup",
        @"kind": @"category",
        @"image": @"gearshape.2.fill",
        @"parent": @"/private/var/containers/Shared/SystemGroup",
        @"direct": @"0",
        @"listTitle": @"System Group 容器",
    }];
    [containers addObject:@{
        @"title": @"内部 daemon 容器",
        @"subtitle": @"/private/var/mobile/Containers/Data/InternalDaemon",
        @"kind": @"category",
        @"image": @"gearshape.fill",
        @"parent": @"/private/var/mobile/Containers/Data/InternalDaemon",
        @"direct": @"0",
        @"listTitle": @"内部 daemon 容器",
    }];
    [containers addObject:@{
        @"title": @"PlugInKit 容器",
        @"subtitle": @"/private/var/mobile/Containers/Data/PluginKitPlugin",
        @"kind": @"category",
        @"image": @"puzzlepiece.extension.fill",
        @"parent": @"/private/var/mobile/Containers/Data/PluginKitPlugin",
        @"direct": @"0",
        @"listTitle": @"PlugInKit 容器",
    }];

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *tools = [NSMutableArray array];
    [tools addObject:@{
        @"title": @"打开路径…",
        @"subtitle": @"手动输入可访问的目录路径",
        @"kind": @"openpath",
        @"image": @"magnifyingglass",
    }];

    self.sections = @[files, containers, tools];
    self.sectionTitles = @[@"文件", @"可浏览的容器", @"工具"];
}

#pragma mark - Table view data source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return (NSInteger)self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return (NSInteger)self.sections[(NSUInteger)section].count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.sectionTitles[(NSUInteger)section];
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        if (self.appGroup.length > 0) {
            return [NSString stringWithFormat:@"App Group: %@", self.appGroup];
        }
        return [NSString stringWithFormat:@"App Group: 未检测到（需要 %@）", WQDefaultAppGroup];
    }
    if (section == (NSInteger)self.sections.count - 1) {
        return @"仅用于已授权设备的安全研究。写入、重命名或删除会影响其它 App/daemon 的数据，请先确认风险并保留备份。";
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    static NSString *identifier = @"RootCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
    }
    NSDictionary<NSString *, NSString *> *item = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];

    cell.textLabel.text = item[@"title"];
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    cell.textLabel.textColor = [UIColor labelColor];

    cell.detailTextLabel.text = item[@"subtitle"];
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.detailTextLabel.numberOfLines = 2;

    NSString *imageName = item[@"image"];
    cell.imageView.image = imageName.length > 0 ? [UIImage systemImageNamed:imageName] : nil;
    cell.imageView.tintColor = [UIColor systemBlueColor];

    if ([item[@"kind"] isEqualToString:@"category"] || [item[@"kind"] isEqualToString:@"openpath"] || [item[@"kind"] isEqualToString:@"mygroup"]) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        cell.accessoryType = UITableViewCellAccessoryNone;
    }
    return cell;
}

#pragma mark - Table view delegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary<NSString *, NSString *> *item = self.sections[(NSUInteger)indexPath.section][(NSUInteger)indexPath.row];
    NSString *kind = item[@"kind"];

    if ([kind isEqualToString:@"myfiles"]) {
        NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
        NSString *documents = dirs.firstObject;
        if (documents.length == 0) {
            WQShowAlert(self, @"无法打开", @"找不到本 App 的 Documents 目录。");
            return;
        }
        WQSession *session = [[WQSession alloc] initWithRootPath:documents
                                                     displayName:@"我的文件"
                                                          handle:-1
                                                  ownsExtension:NO];
        FileBrowserViewController *vc = [[FileBrowserViewController alloc] initWithSession:session path:documents];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }

    if ([kind isEqualToString:@"mygroup"]) {
        WQSession *session = [[WQSession alloc] initWithRootPath:item[@"path"] ?: @""
                                                     displayName:@"我的 App Group"
                                                          handle:-1
                                                  ownsExtension:NO];
        FileBrowserViewController *vc = [[FileBrowserViewController alloc] initWithSession:session path:session.rootPath];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }

    if ([kind isEqualToString:@"category"]) {
        ContainerListViewController *vc = [[ContainerListViewController alloc]
            initWithTitle:item[@"listTitle"] ?: item[@"title"]
               parentPath:item[@"parent"] ?: @""
          directlyListable:[item[@"direct"] isEqualToString:@"1"]];
        [self.navigationController pushViewController:vc animated:YES];
        return;
    }

    if ([kind isEqualToString:@"openpath"]) {
        [self promptForPath];
    }
}

- (void)promptForPath {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"打开路径"
                                                                   message:@"输入目录路径。容器路径必须是完整路径，例如 /private/var/mobile/Containers/Shared/AppGroup。"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addTextFieldWithConfigurationHandler:^(UITextField *textField) {
        textField.placeholder = @"/private/var/mobile/Containers/Shared/AppGroup";
        textField.autocapitalizationType = UITextAutocapitalizationTypeNone;
        textField.autocorrectionType = UITextAutocorrectionTypeNo;
        textField.clearButtonMode = UITextFieldViewModeWhileEditing;
        textField.text = @"/private/var/mobile/Containers/Shared/AppGroup";
    }];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"打开" style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *path = alert.textFields.firstObject.text ?: @"";
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.15 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [weakSelf openArbitraryPath:path];
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)openArbitraryPath:(NSString *)rawPath {
    NSString *path = [rawPath stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    while (path.length > 1 && [path hasSuffix:@"/"]) {
        path = [path substringToIndex:path.length - 1];
    }
    if (path.length == 0 || ![path hasPrefix:@"/"]) {
        WQShowAlert(self, @"路径无效", @"请输入以 / 开头的绝对目录路径。");
        return;
    }

    NSArray<NSString *> *dirs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES);
    NSString *documents = dirs.firstObject ?: @"";
    NSString *groupPath = nil;
    if (self.appGroup.length > 0) {
        groupPath = [[NSFileManager defaultManager] containerURLForSecurityApplicationGroupIdentifier:self.appGroup].path;
    }

    BOOL alreadyAccessible = WQIsPathInside(path, documents) ||
        (groupPath.length > 0 && WQIsPathInside(path, groupPath));

    int64_t handle = -1;
    BOOL ownsHandle = NO;
    if (!alreadyAccessible) {
        NSError *error = nil;
        handle = WQAcquireAccess(path, &error);
        if (handle < 0) {
            WQShowError(self, @"无法打开路径", error);
            return;
        }
        ownsHandle = YES;
    }

    BOOL isDir = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:path isDirectory:&isDir] || !isDir) {
        if (ownsHandle) WQReleaseAccess(handle);
        WQShowAlert(self, @"无法打开路径", @"目标不存在或不是目录。");
        return;
    }

    WQSession *session = [[WQSession alloc] initWithRootPath:path
                                                 displayName:path.lastPathComponent.length > 0 ? path.lastPathComponent : path
                                                      handle:handle
                                              ownsExtension:ownsHandle];
    FileBrowserViewController *vc = [[FileBrowserViewController alloc] initWithSession:session path:path];
    [self.navigationController pushViewController:vc animated:YES];
}

@end
