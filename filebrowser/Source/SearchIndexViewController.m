// SearchIndexViewController.m
// Global container/file search for WQFileBrowser (GPL-3.0).

#import "SearchIndexViewController.h"
#import "FileBrowserViewController.h"
#import "FileDetailViewController.h"
#import "WQCore.h"
#import "WQIndex.h"
#import "WQSession.h"
#import "WQUtils.h"
#import <math.h>

@interface SearchIndexViewController () <UITableViewDataSource, UITableViewDelegate, UISearchResultsUpdating>
@property (nonatomic, strong) UITableView *tableView;
@property (nonatomic, strong) UISegmentedControl *scopeControl;
@property (nonatomic, strong) UISearchController *searchController;
@property (nonatomic, strong) UIBarButtonItem *refreshItem;
@property (nonatomic, assign) NSInteger scope; // 0 = containers, 1 = files
@property (nonatomic, assign) BOOL containersLoaded;
@property (nonatomic, assign) BOOL filesLoaded;
@property (nonatomic, assign) BOOL loadingContainers;
@property (nonatomic, assign) BOOL loadingFiles;
@property (nonatomic, copy, nullable) NSArray<WQContainerInfo *> *containers;
@property (nonatomic, copy, nullable) NSArray<WQFileEntry *> *files;
@property (nonatomic, copy, nullable) NSArray<WQContainerInfo *> *filteredContainers;
@property (nonatomic, copy, nullable) NSArray<WQFileEntry *> *filteredFiles;
@end

@implementation SearchIndexViewController

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    if (self) {
        _scope = 1; // show the file index first: it is the main "all reachable files" view
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"搜索与索引";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];

    self.tableView = [[UITableView alloc] initWithFrame:self.view.bounds style:UITableViewStylePlain];
    self.tableView.autoresizingMask = UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
    self.tableView.dataSource = self;
    self.tableView.delegate = self;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:self.tableView];

    UIView *header = [[UIView alloc] initWithFrame:CGRectMake(0, 0, self.view.bounds.size.width, 52)];
    header.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    self.scopeControl = [[UISegmentedControl alloc] initWithItems:@[@"容器", @"文件"]];
    self.scopeControl.selectedSegmentIndex = 1;
    self.scopeControl.autoresizingMask = UIViewAutoresizingFlexibleWidth;
    [self.scopeControl addTarget:self action:@selector(scopeChanged:) forControlEvents:UIControlEventValueChanged];
    [header addSubview:self.scopeControl];
    self.tableView.tableHeaderView = header;

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.searchController.searchBar.placeholder = @"搜索文件名、路径或容器关键词";
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    self.refreshItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                     target:self
                                                                     action:@selector(refreshTapped)];
    self.refreshItem.accessibilityLabel = @"重建索引";
    self.navigationItem.rightBarButtonItem = self.refreshItem;

    __weak typeof(self) weakSelf = self;
    [WQIndex shared].buildProgress = ^(NSUInteger done, NSUInteger total, NSUInteger fileCount) {
        dispatch_async(dispatch_get_main_queue(), ^{
            __strong typeof(weakSelf) strongSelf = weakSelf;
            if (!strongSelf || !strongSelf.loadingFiles) return;
            if (total > 0 && done < total) {
                strongSelf.navigationItem.prompt = [NSString stringWithFormat:@"建立文件索引 %lu/%lu（%lu 项）",
                                                    (unsigned long)done, (unsigned long)total, (unsigned long)fileCount];
            } else if (total > 0) {
                strongSelf.navigationItem.prompt = nil;
            }
        });
    };

    [self loadContainers];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    UIView *header = self.tableView.tableHeaderView;
    if (!header) return;
    CGFloat width = self.tableView.bounds.size.width;
    if (fabs(header.frame.size.width - width) > 0.5) {
        header.frame = CGRectMake(0, 0, width, 52);
        self.scopeControl.frame = CGRectMake(16, 8, MAX(0, width - 32), 36);
        self.tableView.tableHeaderView = header;
    } else if (self.scopeControl.frame.size.width <= 0.5 || self.scopeControl.frame.size.height <= 0.5) {
        self.scopeControl.frame = CGRectMake(16, 8, MAX(0, width - 32), 36);
    }
}

#pragma mark - Loading

- (void)loadContainers {
    if (self.loadingContainers || self.containersLoaded) return;
    self.loadingContainers = YES;
    self.refreshItem.enabled = NO;
    self.navigationItem.prompt = @"正在扫描容器…";

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSArray<WQContainerInfo *> *found = [[WQIndex shared] containers];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf.containers = found;
                strongSelf.containersLoaded = YES;
                strongSelf.loadingContainers = NO;
                [strongSelf applyFilters];
                [strongSelf.tableView reloadData];
                if (strongSelf.scope == 1) {
                    if (strongSelf.filesLoaded) {
                        strongSelf.navigationItem.prompt = nil;
                        strongSelf.refreshItem.enabled = YES;
                    } else {
                        [strongSelf loadFilesIfNeeded];
                    }
                } else {
                    strongSelf.navigationItem.prompt = nil;
                    strongSelf.refreshItem.enabled = YES;
                }
            });
        }
    });
}

- (void)loadFilesIfNeeded {
    if (self.loadingFiles || self.filesLoaded) return;
    self.loadingFiles = YES;
    self.refreshItem.enabled = NO;
    self.navigationItem.prompt = @"正在建立文件索引…";
    [self.tableView reloadData];

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSArray<WQFileEntry *> *found = [[WQIndex shared] files];
            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf.files = found;
                strongSelf.filesLoaded = YES;
                strongSelf.loadingFiles = NO;
                strongSelf.navigationItem.prompt = nil;
                strongSelf.refreshItem.enabled = YES;
                [strongSelf applyFilters];
                [strongSelf.tableView reloadData];
            });
        }
    });
}

- (void)refreshTapped {
    if (self.loadingContainers || self.loadingFiles) return;
    [[WQIndex shared] invalidate];
    self.containers = nil;
    self.files = nil;
    self.filteredContainers = nil;
    self.filteredFiles = nil;
    self.containersLoaded = NO;
    self.filesLoaded = NO;
    self.navigationItem.prompt = nil;
    self.refreshItem.enabled = NO;
    [self.tableView reloadData];
    [self loadContainers];
}

#pragma mark - Search / filtering

- (void)scopeChanged:(UISegmentedControl *)sender {
    self.scope = sender.selectedSegmentIndex;
    self.searchController.searchBar.placeholder = self.scope == 0
        ? @"搜索容器名称、bundle ID 或关键词"
        : @"搜索文件名、路径或容器关键词";
    [self applyFilters];
    [self.tableView reloadData];
    if (self.scope == 1) {
        [self loadFilesIfNeeded];
    } else if (!self.loadingContainers && !self.loadingFiles) {
        self.navigationItem.prompt = nil;
    }
}

- (void)applyFilters {
    NSString *query = self.searchController.searchBar.text ?: @"";
    if (query.length == 0) {
        self.filteredContainers = nil;
        self.filteredFiles = nil;
        return;
    }
    if (self.containersLoaded && self.containers) {
        self.filteredContainers = [[WQIndex shared] searchContainers:query];
    } else {
        self.filteredContainers = nil;
    }
    if (self.filesLoaded && self.files) {
        self.filteredFiles = [[WQIndex shared] searchFiles:query content:NO limit:0];
    } else {
        self.filteredFiles = nil;
    }
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self applyFilters];
    [self.tableView reloadData];
}

- (NSArray<WQContainerInfo *> *)visibleContainers {
    NSString *query = self.searchController.searchBar.text ?: @"";
    if (query.length == 0) return self.containers ?: @[];
    return self.filteredContainers ?: @[];
}

- (NSArray<WQFileEntry *> *)visibleFiles {
    NSString *query = self.searchController.searchBar.text ?: @"";
    if (query.length == 0) return self.files ?: @[];
    return self.filteredFiles ?: @[];
}

#pragma mark - Table view

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.scope == 0) {
        if (!self.containersLoaded) return 1;
        NSInteger count = (NSInteger)[self visibleContainers].count;
        return count > 0 ? count : 1;
    }
    if (!self.filesLoaded) return 1;
    NSInteger count = (NSInteger)[self visibleFiles].count;
    return count > 0 ? count : 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    NSString *query = self.searchController.searchBar.text ?: @"";
    if (self.scope == 0) {
        if (!self.containersLoaded) return @"正在扫描所有容器类别，App 容器可能需要一些时间。";
        NSUInteger total = self.containers.count;
        NSUInteger shown = [self visibleContainers].count;
        if (total == 0) return @"未发现可访问容器。";
        if (query.length > 0) {
            return [NSString stringWithFormat:@"匹配 %lu / 共 %lu 个容器", (unsigned long)shown, (unsigned long)total];
        }
        return [NSString stringWithFormat:@"共 %lu 个容器；可按 App 名称、bundle ID、group ID 或中文关键词搜索。", (unsigned long)total];
    }

    if (!self.filesLoaded) {
        return @"正在递归建立所有可达文件与目录的索引；容器和文件较多时需要一会儿。";
    }
    NSUInteger total = self.files.count;
    NSUInteger shown = [self visibleFiles].count;
    if (total == 0) return @"未发现可达文件或目录。";
    NSString *truncation = [WQIndex shared].fileIndexTruncated
        ? @"\n（已达到索引上限 500,000 项；优先包含 App 数据/App Group/系统容器，部分 PlugInKit 扩展容器可能未纳入文件索引。）"
        : @"";
    if (query.length > 0) {
        return [NSString stringWithFormat:@"匹配 %lu / 共 %lu 项（含目录）%@", (unsigned long)shown, (unsigned long)total, truncation];
    }
    return [NSString stringWithFormat:@"共 %lu 个可达文件与目录（含 Library、Documents 等）；输入关键词过滤。%@", (unsigned long)total, truncation];
}

- (UITableViewCell *)messageCellWithText:(NSString *)text showSpinner:(BOOL)showSpinner {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = text;
    cell.textLabel.font = [UIFont systemFontOfSize:15];
    cell.textLabel.textColor = [UIColor secondaryLabelColor];
    cell.textLabel.numberOfLines = 0;
    if (showSpinner) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    }
    return cell;
}

static NSString *WQRelativePath(NSString *path, NSString *root) {
    if (path.length == 0 || root.length == 0) return path ?: @"";
    NSString *prefix = [root hasSuffix:@"/"] ? root : [root stringByAppendingString:@"/"];
    if ([path hasPrefix:prefix]) return [path substringFromIndex:prefix.length];
    return path;
}

- (UITableViewCell *)containerCellForRow:(NSInteger)row {
    static NSString *identifier = @"SearchContainerCell";
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
    }
    WQContainerInfo *info = [self visibleContainers][(NSUInteger)row];
    cell.textLabel.text = info.title;
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    cell.textLabel.textColor = [UIColor labelColor];

    NSMutableArray<NSString *> *parts = [NSMutableArray array];
    if (info.identifier.length > 0) [parts addObject:info.identifier];
    if (info.path.length > 0) [parts addObject:info.path];
    cell.detailTextLabel.text = [parts componentsJoinedByString:@"\n"];
    cell.detailTextLabel.numberOfLines = 2;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.imageView.image = [UIImage systemImageNamed:@"shippingbox.fill"];
    cell.imageView.tintColor = [UIColor systemBlueColor];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    return cell;
}

- (UITableViewCell *)fileCellForRow:(NSInteger)row {
    static NSString *identifier = @"SearchFileCell";
    UITableViewCell *cell = [self.tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
        cell.textLabel.numberOfLines = 1;
        cell.detailTextLabel.numberOfLines = 2;
    }
    WQFileEntry *entry = [self visibleFiles][(NSUInteger)row];
    cell.textLabel.text = entry.name;
    cell.textLabel.font = [UIFont systemFontOfSize:16 weight:UIFontWeightMedium];
    cell.textLabel.textColor = [UIColor labelColor];

    NSString *relative = WQRelativePath(entry.path, entry.containerPath);
    NSString *subtitle = entry.containerTitle.length > 0
        ? [NSString stringWithFormat:@"%@ · %@", entry.containerTitle, relative]
        : relative;
    if (entry.isUnknown) {
        subtitle = [subtitle stringByAppendingString:@"（元数据不可读）"];
    }
    cell.detailTextLabel.text = subtitle;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];

    NSString *imageName = @"doc.text";
    if (entry.isUnknown) {
        imageName = entry.isDirectory ? @"folder" : @"doc.text";
    } else if (entry.isSymlink) {
        imageName = @"link";
    } else if (entry.isDirectory) {
        imageName = @"folder.fill";
    } else if (WQIsImagePath(entry.path)) {
        imageName = @"photo";
    }
    cell.imageView.image = [UIImage systemImageNamed:imageName];
    cell.imageView.tintColor = [UIColor systemBlueColor];
    cell.accessoryType = (entry.isDirectory && !entry.isSymlink)
        ? UITableViewCellAccessoryDisclosureIndicator
        : UITableViewCellAccessoryNone;
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.scope == 0) {
        if (!self.containersLoaded) {
            return [self messageCellWithText:@"正在扫描容器…" showSpinner:YES];
        }
        if (self.containers.count == 0) {
            return [self messageCellWithText:@"未发现可访问容器" showSpinner:NO];
        }
        if ([self visibleContainers].count == 0) {
            return [self messageCellWithText:@"没有匹配的容器" showSpinner:NO];
        }
        return [self containerCellForRow:indexPath.row];
    }

    if (!self.filesLoaded) {
        return [self messageCellWithText:@"正在建立文件索引…" showSpinner:YES];
    }
    if (self.files.count == 0) {
        return [self messageCellWithText:@"未发现可达文件或目录" showSpinner:NO];
    }
    if ([self visibleFiles].count == 0) {
        return [self messageCellWithText:@"没有匹配的文件或目录" showSpinner:NO];
    }
    return [self fileCellForRow:indexPath.row];
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.scope == 0) {
        if (!self.containersLoaded || self.containers.count == 0) return;
        NSArray<WQContainerInfo *> *visible = [self visibleContainers];
        if (visible.count == 0) return;
        [self openContainer:visible[(NSUInteger)indexPath.row]];
        return;
    }
    if (!self.filesLoaded || self.files.count == 0) return;
    NSArray<WQFileEntry *> *visible = [self visibleFiles];
    if (visible.count == 0) return;
    [self openFileEntry:visible[(NSUInteger)indexPath.row]];
}

#pragma mark - Opening results

- (void)openContainer:(WQContainerInfo *)info {
    NSError *error = nil;
    WQSession *session = [WQSession sessionForRootPath:info.path displayName:info.title error:&error];
    if (!session) {
        WQShowError(self, @"无法打开容器", error);
        return;
    }
    FileBrowserViewController *vc = [[FileBrowserViewController alloc] initWithSession:session path:info.path];
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)openFileEntry:(WQFileEntry *)entry {
    NSError *error = nil;
    WQSession *session = [WQSession sessionForRootPath:entry.containerPath
                                           displayName:entry.containerTitle
                                                 error:&error];
    if (!session) {
        WQShowError(self, @"无法打开文件所在容器", error);
        return;
    }
    UIViewController *vc = nil;
    if (entry.isDirectory && !entry.isSymlink) {
        vc = [[FileBrowserViewController alloc] initWithSession:session path:entry.path];
    } else {
        vc = [[FileDetailViewController alloc] initWithSession:session path:entry.path];
    }
    [self.navigationController pushViewController:vc animated:YES];
}

@end
