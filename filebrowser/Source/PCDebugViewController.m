// WQFileBrowser PC debug screen implementation.
//
// Public UIKit only (no storyboards, no private APIs). This file is part of
// WQFileBrowser (GPL-3.0); see LICENSE.

#import "PCDebugViewController.h"
#import "WQDebugServer.h"
#import "WQIndex.h"
#import "WQUtils.h"

#import <math.h>

@interface PCDebugViewController ()
@property (nonatomic, strong) UIScrollView *scrollView;
@property (nonatomic, strong) UIStackView *contentStack;
@property (nonatomic, strong) UIView *statusDot;
@property (nonatomic, strong) UILabel *statusLabel;
@property (nonatomic, strong) UILabel *endpointLabel;
@property (nonatomic, strong) UILabel *errorLabel;
@property (nonatomic, strong) UISwitch *serverSwitch;
@property (nonatomic, strong) UITextView *tokenTextView;
@property (nonatomic, strong) NSLayoutConstraint *tokenHeightConstraint;
@property (nonatomic, strong) UITextView *forwardCommandTextView;
@property (nonatomic, strong) NSLayoutConstraint *forwardHeightConstraint;
@property (nonatomic, strong) UITextView *clientCommandTextView;
@property (nonatomic, strong) NSLayoutConstraint *clientHeightConstraint;
@property (nonatomic, strong) UILabel *indexStatusLabel;
@end

@implementation PCDebugViewController

- (instancetype)init {
    self = [super initWithNibName:nil bundle:nil];
    return self;
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = @"PC 调试接口";
    self.view.backgroundColor = [UIColor systemGroupedBackgroundColor];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    [self buildInterface];
    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(serverStateDidChange:)
                                                 name:WQDebugServerStateDidChangeNotification
                                               object:nil];
    [self refreshState];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self refreshState];
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [self updateTextViewHeights];
}

#pragma mark - Layout helpers

- (UILabel *)sectionLabel:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = text;
    label.font = [UIFont systemFontOfSize:16 weight:UIFontWeightSemibold];
    label.textColor = [UIColor labelColor];
    label.numberOfLines = 0;
    return label;
}

- (UILabel *)bodyLabel:(NSString *)text {
    UILabel *label = [[UILabel alloc] init];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    label.text = text;
    label.font = [UIFont systemFontOfSize:13];
    label.textColor = [UIColor secondaryLabelColor];
    label.numberOfLines = 0;
    return label;
}

- (UIButton *)actionButtonWithTitle:(NSString *)title action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button setTitle:title forState:UIControlStateNormal];
    [button setTitleColor:[UIColor systemBlueColor] forState:UIControlStateNormal];
    button.titleLabel.font = [UIFont systemFontOfSize:15 weight:UIFontWeightMedium];
    button.titleLabel.adjustsFontSizeToFitWidth = YES;
    button.titleLabel.minimumScaleFactor = 0.75;
    button.backgroundColor = [UIColor tertiarySystemFillColor];
    button.layer.cornerRadius = 10;
    button.clipsToBounds = YES;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button.heightAnchor constraintEqualToConstant:44].active = YES;
    [button addTarget:self action:action forControlEvents:UIControlEventTouchUpInside];
    return button;
}

- (UIStackView *)buttonRow:(NSArray<UIButton *> *)buttons {
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:buttons];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.axis = UILayoutConstraintAxisHorizontal;
    row.distribution = UIStackViewDistributionFillEqually;
    row.alignment = UIStackViewAlignmentFill;
    row.spacing = 10;
    return row;
}

- (UIView *)cardWithViews:(NSArray<UIView *> *)views {
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:views];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.alignment = UIStackViewAlignmentFill;
    stack.spacing = 10;

    UIView *card = [[UIView alloc] init];
    card.translatesAutoresizingMaskIntoConstraints = NO;
    card.backgroundColor = [UIColor secondarySystemGroupedBackgroundColor];
    card.layer.cornerRadius = 14;
    card.clipsToBounds = YES;
    [card addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.topAnchor constraintEqualToAnchor:card.topAnchor constant:14],
        [stack.leadingAnchor constraintEqualToAnchor:card.leadingAnchor constant:16],
        [stack.trailingAnchor constraintEqualToAnchor:card.trailingAnchor constant:-16],
        [stack.bottomAnchor constraintEqualToAnchor:card.bottomAnchor constant:-14],
    ]];
    return card;
}

- (UITextView *)codeTextViewWithFont:(UIFont *)font {
    UITextView *textView = [[UITextView alloc] init];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.selectable = YES;
    textView.scrollEnabled = NO;
    textView.backgroundColor = [UIColor systemBackgroundColor];
    textView.textColor = [UIColor labelColor];
    textView.font = font;
    textView.textContainerInset = UIEdgeInsetsMake(10, 10, 10, 10);
    textView.textContainer.lineFragmentPadding = 0;
    textView.dataDetectorTypes = UIDataDetectorTypeNone;
    textView.layer.cornerRadius = 8;
    textView.clipsToBounds = YES;
    return textView;
}

- (void)buildInterface {
    self.scrollView = [[UIScrollView alloc] init];
    self.scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    self.scrollView.alwaysBounceVertical = YES;
    self.scrollView.keyboardDismissMode = UIScrollViewKeyboardDismissModeOnDrag;
    [self.view addSubview:self.scrollView];

    self.contentStack = [[UIStackView alloc] init];
    self.contentStack.translatesAutoresizingMaskIntoConstraints = NO;
    self.contentStack.axis = UILayoutConstraintAxisVertical;
    self.contentStack.alignment = UIStackViewAlignmentFill;
    self.contentStack.spacing = 16;
    [self.scrollView addSubview:self.contentStack];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [self.scrollView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [self.scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.scrollView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
        [self.contentStack.topAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.topAnchor constant:16],
        [self.contentStack.leadingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.leadingAnchor constant:16],
        [self.contentStack.trailingAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.trailingAnchor constant:-16],
        [self.contentStack.bottomAnchor constraintEqualToAnchor:self.scrollView.contentLayoutGuide.bottomAnchor constant:-24],
        [self.contentStack.widthAnchor constraintEqualToAnchor:self.scrollView.frameLayoutGuide.widthAnchor constant:-32],
    ]];

    [self.contentStack addArrangedSubview:[self buildStatusCard]];
    [self.contentStack addArrangedSubview:[self buildTokenCard]];
    [self.contentStack addArrangedSubview:[self buildIndexCard]];
    [self.contentStack addArrangedSubview:[self buildInstructionsCard]];
    [self.contentStack addArrangedSubview:[self buildSecurityCard]];
}

- (UIView *)buildStatusCard {
    self.statusDot = [[UIView alloc] init];
    self.statusDot.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusDot.backgroundColor = [UIColor systemGrayColor];
    self.statusDot.layer.cornerRadius = 5;
    [NSLayoutConstraint activateConstraints:@[
        [self.statusDot.widthAnchor constraintEqualToConstant:10],
        [self.statusDot.heightAnchor constraintEqualToConstant:10],
    ]];

    self.statusLabel = [[UILabel alloc] init];
    self.statusLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.statusLabel.font = [UIFont systemFontOfSize:17 weight:UIFontWeightSemibold];
    self.statusLabel.textColor = [UIColor labelColor];
    self.statusLabel.text = @"已停止";

    self.serverSwitch = [[UISwitch alloc] init];
    self.serverSwitch.translatesAutoresizingMaskIntoConstraints = NO;
    self.serverSwitch.onTintColor = [UIColor systemGreenColor];
    self.serverSwitch.accessibilityLabel = @"启用 PC 调试服务";
    [self.serverSwitch addTarget:self
                          action:@selector(serverSwitchChanged:)
                forControlEvents:UIControlEventValueChanged];

    UIStackView *statusRow = [[UIStackView alloc] initWithArrangedSubviews:@[
        self.statusDot, self.statusLabel, self.serverSwitch
    ]];
    statusRow.translatesAutoresizingMaskIntoConstraints = NO;
    statusRow.axis = UILayoutConstraintAxisHorizontal;
    statusRow.alignment = UIStackViewAlignmentCenter;
    statusRow.spacing = 10;

    self.endpointLabel = [[UILabel alloc] init];
    self.endpointLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.endpointLabel.font = [UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular];
    self.endpointLabel.textColor = [UIColor secondaryLabelColor];
    self.endpointLabel.numberOfLines = 0;

    self.errorLabel = [[UILabel alloc] init];
    self.errorLabel.translatesAutoresizingMaskIntoConstraints = NO;
    self.errorLabel.font = [UIFont systemFontOfSize:13];
    self.errorLabel.textColor = [UIColor systemRedColor];
    self.errorLabel.numberOfLines = 0;
    self.errorLabel.hidden = YES;

    UILabel *note = [self bodyLabel:@"仅监听本机回环地址 127.0.0.1，不监听局域网，也不需要“本地网络”权限。App 进入后台或锁屏后连接会中断，连接期间请保持本 App 在前台。"];

    return [self cardWithViews:@[statusRow, self.endpointLabel, self.errorLabel, note]];
}

- (UIView *)buildTokenCard {
    self.tokenTextView = [self codeTextViewWithFont:[UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightMedium]];
    self.tokenHeightConstraint = [self.tokenTextView.heightAnchor constraintEqualToConstant:44];
    self.tokenHeightConstraint.active = YES;

    UIButton *copyButton = [self actionButtonWithTitle:@"复制 Token" action:@selector(copyTokenTapped)];
    UIButton *resetButton = [self actionButtonWithTitle:@"重置 Token" action:@selector(resetTokenTapped)];
    [resetButton setTitleColor:[UIColor systemRedColor] forState:UIControlStateNormal];

    UILabel *hint = [self bodyLabel:@"请求头 X-WQ-Token: <token>，或 Authorization: Bearer <token>；也支持 ?token=<token>（仅便于 curl）。重置后旧 Token 立即失效。"];

    return [self cardWithViews:@[
        [self sectionLabel:@"访问令牌 Token"],
        self.tokenTextView,
        [self buttonRow:@[copyButton, resetButton]],
        hint,
    ]];
}

- (UIView *)buildIndexCard {
    self.indexStatusLabel = [self bodyLabel:@"容器索引：未构建\n文件索引：未构建"];

    UIButton *rebuildButton = [self actionButtonWithTitle:@"重建搜索索引" action:@selector(rebuildIndexTapped)];

    UILabel *hint = [self bodyLabel:@"清空当前索引缓存；下次搜索、/api/search 或 /api/files 会重新扫描容器与文件，可能耗时。PC 端也可调用 GET /api/index?rebuild=1。"];

    return [self cardWithViews:@[
        [self sectionLabel:@"搜索索引"],
        self.indexStatusLabel,
        rebuildButton,
        hint,
    ]];
}

- (UIView *)buildInstructionsCard {
    self.forwardCommandTextView = [self codeTextViewWithFont:[UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular]];
    self.forwardHeightConstraint = [self.forwardCommandTextView.heightAnchor constraintEqualToConstant:44];
    self.forwardHeightConstraint.active = YES;

    self.clientCommandTextView = [self codeTextViewWithFont:[UIFont monospacedSystemFontOfSize:13 weight:UIFontWeightRegular]];
    self.clientHeightConstraint = [self.clientCommandTextView.heightAnchor constraintEqualToConstant:44];
    self.clientHeightConstraint.active = YES;

    UIButton *copyForwardButton = [self actionButtonWithTitle:@"复制转发命令" action:@selector(copyForwardTapped)];
    UIButton *copyClientButton = [self actionButtonWithTitle:@"复制客户端命令" action:@selector(copyClientTapped)];

    UILabel *step1 = [self bodyLabel:@"1. 用 USB 数据线连接 iPad 与 PC，保持本 App 在前台（锁屏或切后台会断开）。"];
    UILabel *step2 = [self bodyLabel:@"2. 在 PC 上打开 PowerShell，进入项目目录（例如 E:\\ipad jallbreak）。"];
    UILabel *step3 = [self bodyLabel:@"3. 手动启动端口转发；若客户端命令带 --usb 可跳过此步（本地端口未打开时客户端会自动启动转发）："];
    UILabel *step4 = [self bodyLabel:@"4. 运行客户端示例（--usb 自动转发；--token 也可改用环境变量 WQFS_TOKEN；完整命令见 testapp/filebrowser/PC_DEBUG.md）："];
    UILabel *step5 = [self bodyLabel:@"仅支持 USB 连接（pymobiledevice3 usbmux forward），不经过局域网。"];

    return [self cardWithViews:@[
        [self sectionLabel:@"USB 连接步骤"],
        step1,
        step2,
        step3,
        self.forwardCommandTextView,
        copyForwardButton,
        step4,
        self.clientCommandTextView,
        copyClientButton,
        step5,
    ]];
}

- (UIView *)buildSecurityCard {
    UILabel *body = [self bodyLabel:
        @"• 服务只绑定 127.0.0.1，不监听局域网。\n"
        @"• 所有 /api 路由都需要 Token；Token 随机生成并保存在本机 NSUserDefaults（键 WQDebugServerToken），不会写入日志。\n"
        @"• 仅用于你拥有且获授权的设备；调试完成后请关闭开关。\n"
        @"• 卸载并清除 App 数据后 Token 会重新生成；仅覆盖安装/重装但保留数据时 Token 不变。"];
    return [self cardWithViews:@[
        [self sectionLabel:@"安全说明"],
        body,
    ]];
}

#pragma mark - State

- (void)refreshState {
    WQDebugServer *server = [WQDebugServer shared];
    BOOL running = server.running;
    self.serverSwitch.on = running;
    self.statusLabel.text = running ? @"运行中" : @"已停止";
    self.statusDot.backgroundColor = running ? [UIColor systemGreenColor] : [UIColor systemGrayColor];
    self.endpointLabel.text = running
        ? [NSString stringWithFormat:@"监听 127.0.0.1:%ld（仅本机回环）", (long)server.port]
        : [NSString stringWithFormat:@"未监听；启动后绑定 127.0.0.1:%ld", (long)server.port];

    NSString *lastError = server.lastError;
    self.errorLabel.text = lastError;
    self.errorLabel.hidden = (lastError.length == 0);

    self.tokenTextView.text = server.token;
    self.forwardCommandTextView.text = [self forwardCommandString];
    self.clientCommandTextView.text = [self clientCommandString];

    [self refreshIndexSummary];
    [self updateTextViewHeights];
    [self.view setNeedsLayout];
}

- (void)refreshIndexSummary {
    WQIndex *index = [WQIndex shared];
    NSString *containers = [index hasContainerIndex]
        ? [NSString stringWithFormat:@"已构建（%lu 项）", (unsigned long)[index containerCount]]
        : @"未构建";
    NSString *files = [index hasFileIndex]
        ? [NSString stringWithFormat:@"已构建（%lu 项）", (unsigned long)[index fileCount]]
        : @"未构建";
    self.indexStatusLabel.text = [NSString stringWithFormat:@"容器索引：%@\n文件索引：%@", containers, files];
}

- (NSString *)forwardCommandString {
    NSInteger port = [WQDebugServer shared].port;
    return [NSString stringWithFormat:@".\\.venv\\Scripts\\python.exe -m pymobiledevice3 usbmux forward %ld %ld",
            (long)port, (long)port];
}

- (NSString *)clientCommandString {
    WQDebugServer *server = [WQDebugServer shared];
    return [NSString stringWithFormat:@".\\.venv\\Scripts\\python.exe scripts/device/wqfs_client.py --usb --token %@ ping",
            server.token];
}

#pragma mark - Dynamic text view heights

- (void)updateTextViewHeights {
    [self updateHeightForTextView:self.tokenTextView constraint:self.tokenHeightConstraint];
    [self updateHeightForTextView:self.forwardCommandTextView constraint:self.forwardHeightConstraint];
    [self updateHeightForTextView:self.clientCommandTextView constraint:self.clientHeightConstraint];
}

- (void)updateHeightForTextView:(UITextView *)textView constraint:(NSLayoutConstraint *)constraint {
    if (!textView || !constraint) return;
    CGFloat width = textView.bounds.size.width;
    if (width <= 1.0) return;
    CGSize fitted = [textView sizeThatFits:CGSizeMake(width, CGFLOAT_MAX)];
    CGFloat height = MAX(44.0, ceil(fitted.height));
    if (fabs(constraint.constant - height) > 0.5) {
        constraint.constant = height;
    }
}

#pragma mark - Notifications

- (void)serverStateDidChange:(NSNotification *)notification {
    (void)notification;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self refreshState];
    });
}

#pragma mark - Actions

- (void)serverSwitchChanged:(UISwitch *)sender {
    WQDebugServer *server = [WQDebugServer shared];
    if (sender.isOn) {
        if (![server startIfNeeded]) {
            sender.on = NO;
            [self refreshState];
            NSString *message = server.lastError.length > 0 ? server.lastError : @"无法绑定 127.0.0.1:8787。";
            WQShowAlert(self, @"启动失败", message);
            return;
        }
        WQDebugLog(@"UI: debug server started on 127.0.0.1:%ld", (long)server.port);
    } else {
        [server stop];
        WQDebugLog(@"UI: debug server stopped");
    }
    [self refreshState];
}

- (void)copyTokenTapped {
    NSString *token = [WQDebugServer shared].token;
    if (token.length == 0) {
        WQShowAlert(self, @"无法复制", @"当前没有可用的 Token。");
        return;
    }
    [UIPasteboard generalPasteboard].string = token;
    WQShowAlert(self, @"已复制 Token", @"已复制到剪贴板。PC 端可用 --token 或环境变量 WQFS_TOKEN 传入。");
}

- (void)copyForwardTapped {
    [UIPasteboard generalPasteboard].string = [self forwardCommandString];
    WQShowAlert(self, @"已复制转发命令", @"在 PC 的 PowerShell 中运行；仅当客户端命令未使用 --usb 时需要手动转发。");
}

- (void)copyClientTapped {
    [UIPasteboard generalPasteboard].string = [self clientCommandString];
    WQShowAlert(self, @"已复制客户端命令", @"命令已包含当前 Token；请在项目目录（例如 E:\\ipad jallbreak）的 PowerShell 中运行。--usb 会自动启动端口转发。");
}

- (void)resetTokenTapped {
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:@"重置 Token"
                                                                   message:@"旧 Token 会立即失效，PC 端需要改用新 Token。继续？"
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:@"取消" style:UIAlertActionStyleCancel handler:nil]];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:@"重置" style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        (void)action;
        __strong typeof(weakSelf) strongSelf = weakSelf;
        if (!strongSelf) return;
        [[WQDebugServer shared] invalidateToken];
        [strongSelf refreshState];
        WQAfterDelay(0.12, ^{
            WQShowAlert(strongSelf, @"Token 已重置", @"旧 Token 已失效；请重新复制 Token 或客户端命令。");
        });
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)rebuildIndexTapped {
    [[WQIndex shared] invalidate];
    WQDebugLog(@"UI: search index cache invalidated");
    [self refreshIndexSummary];
    [self.view setNeedsLayout];
    WQShowAlert(self, @"搜索索引缓存已清空", @"下次搜索、/api/search 或 /api/files 会重新扫描容器与文件，可能耗时。PC 端也可调用 GET /api/index?rebuild=1。");
}

@end
