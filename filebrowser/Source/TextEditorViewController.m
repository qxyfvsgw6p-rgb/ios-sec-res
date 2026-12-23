#import "TextEditorViewController.h"
#import "WQSession.h"
#import "WQUtils.h"

@interface TextEditorViewController ()
@property (nonatomic, strong) WQSession *session;
@property (nonatomic, copy) NSString *path;
@property (nonatomic, strong) UITextView *textView;
@property (nonatomic, strong, nullable) UIBarButtonItem *saveItem;
@property (nonatomic, assign) BOOL canSave;
@end

@implementation TextEditorViewController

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
    self.title = [NSString stringWithFormat:@"编辑 %@", self.path.lastPathComponent];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;

    self.textView = [[UITextView alloc] init];
    self.textView.translatesAutoresizingMaskIntoConstraints = NO;
    self.textView.editable = YES;
    self.textView.selectable = YES;
    self.textView.backgroundColor = [UIColor systemBackgroundColor];
    self.textView.textColor = [UIColor labelColor];
    self.textView.font = [UIFont monospacedSystemFontOfSize:14 weight:UIFontWeightRegular];
    self.textView.textContainerInset = UIEdgeInsetsMake(12, 12, 12, 12);
    self.textView.autocorrectionType = UITextAutocorrectionTypeNo;
    self.textView.autocapitalizationType = UITextAutocapitalizationTypeNone;
    self.textView.smartQuotesType = UITextSmartQuotesTypeNo;
    self.textView.smartDashesType = UITextSmartDashesTypeNo;
    self.textView.smartInsertDeleteType = UITextSmartInsertDeleteTypeNo;
    [self.view addSubview:self.textView];

    [NSLayoutConstraint activateConstraints:@[
        [self.textView.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor],
        [self.textView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [self.textView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [self.textView.bottomAnchor constraintEqualToAnchor:self.view.keyboardLayoutGuide.topAnchor],
    ]];

    self.saveItem = [[UIBarButtonItem alloc] initWithTitle:@"保存"
                                                     style:UIBarButtonItemStyleDone
                                                    target:self
                                                    action:@selector(saveTapped)];
    self.navigationItem.rightBarButtonItem = self.saveItem;

    [self loadFile];
}

- (void)loadFile {
    NSError *error = nil;
    NSString *text = nil;
    BOOL isText = NO;
    BOOL truncated = NO;
    BOOL ok = WQReadTextFile(self.path, &text, &isText, &truncated, &error);
    if (!ok || !isText || truncated) {
        self.canSave = NO;
        self.saveItem.enabled = NO;
        self.textView.editable = NO;
        NSString *message = nil;
        if (!ok) {
            message = error.localizedDescription ?: @"无法读取文件。";
        } else if (!isText) {
            message = @"该文件不是 UTF-8 文本，不能用文本编辑器修改。";
        } else {
            message = @"文件超过 512 KiB，已禁用编辑以避免截断。";
        }
        self.textView.text = message;
        dispatch_async(dispatch_get_main_queue(), ^{
            WQShowAlert(self, @"无法编辑", message);
        });
        return;
    }
    self.canSave = YES;
    self.saveItem.enabled = YES;
    self.textView.text = text ?: @"";
}

- (void)saveTapped {
    if (!self.canSave) return;
    [self.textView resignFirstResponder];
    NSError *error = nil;
    if (!WQWriteTextFile(self.path, self.textView.text, &error)) {
        WQShowError(self, @"保存失败", error);
        return;
    }
    [self.navigationController popViewControllerAnimated:YES];
}

@end
