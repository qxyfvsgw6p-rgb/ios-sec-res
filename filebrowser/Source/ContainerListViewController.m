#import "ContainerListViewController.h"
#import "AppNames.h"
#import "FileBrowserViewController.h"
#import "WQCore.h"
#import "WQSession.h"
#import "WQUtils.h"

@interface ContainerListViewController () <UISearchResultsUpdating>
@property (nonatomic, copy) NSString *listTitle;
@property (nonatomic, copy) NSString *parentPath;
@property (nonatomic, assign) BOOL directlyListable;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, NSString *> *> *containers;
@property (nonatomic, copy, nullable) NSArray<NSDictionary<NSString *, NSString *> *> *filteredContainers;
@property (nonatomic, strong, nullable) NSError *scanError;
@property (nonatomic, assign) BOOL scanning;
@property (nonatomic, assign) BOOL scanned;
@property (nonatomic, strong) UIBarButtonItem *refreshItem;
@property (nonatomic, strong) UISearchController *searchController;
@end

static NSString *WQContainerTitle(NSDictionary<NSString *, NSString *> *item) {
    NSString *path = item[@"path"] ?: @"";
    NSString *identifier = item[@"identifier"] ?: @"";
    if (identifier.length == 0 && path.length > 0) {
        identifier = WQContainerIdentifierForPath(path) ?: @"";
    }
    NSString *name = WQDisplayNameForPath(path, identifier);
    if (name.length > 0) return name;
    if (identifier.length > 0) return identifier;
    return path.lastPathComponent.length > 0 ? path.lastPathComponent : @"未识别容器";
}

static BOOL WQContainerMatchesQuery(NSDictionary<NSString *, NSString *> *item, NSString *query) {
    if (query.length == 0) return YES;
    NSString *path = item[@"path"] ?: @"";
    NSString *identifier = item[@"identifier"] ?: @"";
    NSArray<NSString *> *keywords = WQSearchKeywordsForContainer(path, identifier);
    NSMutableArray<NSString *> *parts = [keywords mutableCopy] ?: [NSMutableArray array];
    [parts addObjectsFromArray:@[WQContainerTitle(item), identifier, path]];
    NSString *text = [parts componentsJoinedByString:@"\n"];
    NSCharacterSet *separators = [NSCharacterSet whitespaceAndNewlineCharacterSet];
    for (NSString *token in [query componentsSeparatedByCharactersInSet:separators]) {
        if (token.length == 0) continue;
        if ([text rangeOfString:token options:NSCaseInsensitiveSearch].location == NSNotFound) {
            return NO;
        }
    }
    return YES;
}

@implementation ContainerListViewController

- (instancetype)initWithTitle:(NSString *)title
                   parentPath:(NSString *)parentPath
             directlyListable:(BOOL)directlyListable {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _listTitle = [title copy];
        _parentPath = [parentPath copy];
        _directlyListable = directlyListable;
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = self.listTitle;
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 64;
    self.tableView.cellLayoutMarginsFollowReadableWidth = YES;

    self.refreshItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemRefresh
                                                                     target:self
                                                                     action:@selector(refreshTapped)];
    self.refreshItem.accessibilityLabel = @"重新扫描";
    self.navigationItem.rightBarButtonItem = self.refreshItem;

    self.searchController = [[UISearchController alloc] initWithSearchResultsController:nil];
    self.searchController.searchResultsUpdater = self;
    self.searchController.obscuresBackgroundDuringPresentation = NO;
    self.searchController.searchBar.placeholder = @"搜索名称、bundle ID 或关键词";
    self.searchController.searchBar.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.navigationItem.searchController = self.searchController;
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
    self.definesPresentationContext = YES;

    [self startScan];
}

- (void)refreshTapped {
    [self startScan];
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)visibleContainers {
    NSString *query = self.searchController.searchBar.text ?: @"";
    if (query.length == 0) return self.containers ?: @[];
    if (self.filteredContainers) return self.filteredContainers;
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *matches = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *item in self.containers ?: @[]) {
        if (WQContainerMatchesQuery(item, query)) [matches addObject:item];
    }
    self.filteredContainers = matches;
    return matches;
}

- (void)applySearchFilter {
    NSString *query = self.searchController.searchBar.text ?: @"";
    if (query.length == 0) {
        self.filteredContainers = nil;
        return;
    }
    NSMutableArray<NSDictionary<NSString *, NSString *> *> *matches = [NSMutableArray array];
    for (NSDictionary<NSString *, NSString *> *item in self.containers ?: @[]) {
        if (WQContainerMatchesQuery(item, query)) [matches addObject:item];
    }
    self.filteredContainers = matches;
}

- (void)updateSearchResultsForSearchController:(UISearchController *)searchController {
    [self applySearchFilter];
    [self.tableView reloadData];
}

- (void)startScan {
    if (self.scanning) return;
    self.scanning = YES;
    self.scanned = NO;
    self.scanError = nil;
    self.containers = nil;
    self.filteredContainers = nil;
    self.refreshItem.enabled = NO;
    [self.tableView reloadData];

    NSString *parent = self.parentPath;
    BOOL direct = self.directlyListable;
    __weak typeof(self) weakSelf = self;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        @autoreleasepool {
            NSError *error = nil;
            NSArray<NSDictionary<NSString *, NSString *> *> *found =
                WQScanContainers(parent, direct, &error);

            NSArray<NSDictionary<NSString *, NSString *> *> *sorted = nil;
            if (found) {
                sorted = [found sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                    NSString *titleA = WQContainerTitle(a);
                    NSString *titleB = WQContainerTitle(b);
                    NSComparisonResult result = [titleA localizedCaseInsensitiveCompare:titleB];
                    if (result != NSOrderedSame) return result;
                    return [(a[@"path"] ?: @"") localizedCaseInsensitiveCompare:(b[@"path"] ?: @"")];
                }];
            }

            dispatch_async(dispatch_get_main_queue(), ^{
                __strong typeof(weakSelf) strongSelf = weakSelf;
                if (!strongSelf) return;
                strongSelf.containers = sorted;
                strongSelf.scanError = error;
                strongSelf.scanning = NO;
                strongSelf.scanned = YES;
                strongSelf.refreshItem.enabled = YES;
                [strongSelf applySearchFilter];
                [strongSelf.tableView reloadData];
            });
        }
    });
}

#pragma mark - Table view data source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (self.scanning || !self.scanned) return 1;
    if (self.containers.count == 0) return 1;
    NSArray *visible = [self visibleContainers];
    if (visible.count == 0) return 1;
    return (NSInteger)visible.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.scanning) {
        return @"正在扫描容器，App 容器可能需要几十秒。";
    }
    if (self.scanError) {
        return self.parentPath;
    }
    if (self.containers.count == 0) {
        return self.parentPath;
    }
    NSArray *visible = [self visibleContainers];
    NSString *query = self.searchController.searchBar.text ?: @"";
    if (query.length > 0) {
        return [NSString stringWithFormat:@"%@\n匹配 %lu / 共 %lu 个容器",
                self.parentPath, (unsigned long)visible.count, (unsigned long)self.containers.count];
    }
    return [NSString stringWithFormat:@"%@\n发现 %lu 个可访问容器", self.parentPath, (unsigned long)self.containers.count];
}

- (UITableViewCell *)messageCellWithText:(NSString *)text showSpinner:(BOOL)showSpinner {
    static NSString *identifier = @"MessageCell";
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:identifier];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = text;
    cell.textLabel.font = [UIFont systemFontOfSize:15];
    cell.textLabel.textColor = [UIColor secondaryLabelColor];
    cell.textLabel.numberOfLines = 0;

    if (showSpinner) {
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
    } else if (!self.scanning && self.scanError) {
        cell.textLabel.textColor = [UIColor systemRedColor];
    }
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (self.scanning || !self.scanned) {
        return [self messageCellWithText:@"正在扫描容器…" showSpinner:YES];
    }

    NSArray<NSDictionary<NSString *, NSString *> *> *visible = [self visibleContainers];
    if (self.containers.count == 0) {
        NSString *text = self.scanError ? self.scanError.localizedDescription : @"未发现可访问容器";
        return [self messageCellWithText:text showSpinner:NO];
    }
    if (visible.count == 0) {
        return [self messageCellWithText:@"没有匹配的容器" showSpinner:NO];
    }

    static NSString *identifier = @"ContainerCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:identifier];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:identifier];
    }

    NSDictionary<NSString *, NSString *> *item = visible[(NSUInteger)indexPath.row];
    NSString *identifierValue = item[@"identifier"] ?: @"";
    NSString *folder = (item[@"path"] ?: @"").lastPathComponent;
    NSString *title = WQContainerTitle(item);

    cell.textLabel.text = title;
    cell.textLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightMedium];
    cell.textLabel.textColor = [UIColor labelColor];

    if (identifierValue.length > 0) {
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@\n%@", identifierValue, folder];
    } else {
        cell.detailTextLabel.text = folder;
    }
    cell.detailTextLabel.numberOfLines = 2;
    cell.detailTextLabel.textColor = [UIColor secondaryLabelColor];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.imageView.image = [UIImage systemImageNamed:@"shippingbox"];
    cell.imageView.tintColor = [UIColor systemBlueColor];
    return cell;
}

#pragma mark - Table view delegate

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.scanning || !self.scanned || self.containers.count == 0) return;
    NSArray<NSDictionary<NSString *, NSString *> *> *visible = [self visibleContainers];
    if (visible.count == 0) return;

    NSDictionary<NSString *, NSString *> *item = visible[(NSUInteger)indexPath.row];
    NSString *path = item[@"path"];
    if (path.length == 0) return;

    NSError *error = nil;
    WQSession *session = [WQSession sessionForRootPath:path
                                           displayName:WQContainerTitle(item)
                                                 error:&error];
    if (!session) {
        WQShowError(self, @"无法打开容器", error);
        return;
    }

    FileBrowserViewController *vc = [[FileBrowserViewController alloc] initWithSession:session path:path];
    [self.navigationController pushViewController:vc animated:YES];
}

@end
