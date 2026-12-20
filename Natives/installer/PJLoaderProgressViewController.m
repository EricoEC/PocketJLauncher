#import "PJLoaderProgressViewController.h"

@interface PJLoaderProgressViewController ()
@property(nonatomic,copy) NSString *workspace;
@property(nonatomic) UILabel *phase, *elapsed;
@property(nonatomic) UIProgressView *bar;
@property(nonatomic) UIButton *pauseButton, *cancelButton;
@property(nonatomic) NSTimer *timer;
@property(nonatomic) NSTimeInterval started;
@property(nonatomic) BOOL pauseRequested, cancelRequested;
@end

@implementation PJLoaderProgressViewController
- (instancetype)initWithName:(NSString *)name workspace:(NSString *)workspace {
    if ((self = [super init])) {
        self.title = name;
        _workspace = workspace.copy;
        self.modalPresentationStyle = UIModalPresentationFormSheet;
        self.modalInPresentation = YES;
        self.preferredContentSize = CGSizeMake(420, 310);
    }
    return self;
}
- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *heading = [UILabel new];
    heading.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    heading.text = self.title;
    self.phase = [UILabel new];
    self.elapsed = [UILabel new];
    self.elapsed.textColor = UIColor.secondaryLabelColor;
    self.elapsed.font = [UIFont monospacedDigitSystemFontOfSize:14 weight:UIFontWeightRegular];
    self.bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
    self.pauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.cancelButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.pauseButton setTitle:NSLocalizedString(@"暂停",nil) forState:UIControlStateNormal];
    [self.cancelButton setTitle:NSLocalizedString(@"取消安装",nil) forState:UIControlStateNormal];
    self.cancelButton.tintColor = UIColor.systemRedColor;
    [self.pauseButton addTarget:self action:@selector(togglePause) forControlEvents:UIControlEventTouchUpInside];
    [self.cancelButton addTarget:self action:@selector(cancel) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *buttons = [[UIStackView alloc] initWithArrangedSubviews:@[self.pauseButton,self.cancelButton]];
    buttons.distribution = UIStackViewDistributionFillEqually;
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[heading,self.phase,self.bar,self.elapsed,buttons]];
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    for (UILabel *label in @[heading,self.phase,self.elapsed]) {
        label.numberOfLines = 0;
        label.adjustsFontForContentSizeCategory = YES;
    }
    [self.view addSubview:stack];
    UILayoutGuide *guide = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor constant:24],
        [stack.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-24],
        [stack.centerYAnchor constraintEqualToAnchor:guide.centerYAnchor], [buttons.heightAnchor constraintGreaterThanOrEqualToConstant:44]]];
    self.started = NSProcessInfo.processInfo.systemUptime;
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer scheduledTimerWithTimeInterval:0.35 repeats:YES block:^(NSTimer *timer){ [weakSelf refresh]; }];
    [self refresh];
}
- (BOOL)flag:(NSString *)name enabled:(BOOL)enabled {
    NSString *path = [self.workspace stringByAppendingPathComponent:name];
    NSError *error = nil;
    BOOL ok = enabled ? [[NSData data] writeToFile:path options:NSDataWritingAtomic error:&error] :
        [NSFileManager.defaultManager removeItemAtPath:path error:&error];
    if (!ok) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:NSLocalizedString(@"操作失败",nil) message:error.localizedDescription preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:NSLocalizedString(@"好",nil) style:UIAlertActionStyleDefault handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
    }
    return ok;
}
- (void)togglePause {
    if (![self flag:@"pause" enabled:!self.pauseRequested]) return;
    self.pauseRequested = !self.pauseRequested;
    [self.pauseButton setTitle:self.pauseRequested ? NSLocalizedString(@"继续",nil) : NSLocalizedString(@"暂停",nil) forState:UIControlStateNormal];
    [self refresh];
}
- (void)cancel {
    if (![self flag:@"cancel" enabled:YES]) return;
    self.cancelRequested = YES;
    self.pauseButton.enabled = self.cancelButton.enabled = NO;
    [self refresh];
}
- (void)refresh {
    NSString *status = [NSString stringWithContentsOfFile:[self.workspace stringByAppendingPathComponent:@"progress"] encoding:NSUTF8StringEncoding error:NULL];
    NSArray *fields = [status componentsSeparatedByString:@":"];
    NSString *phase = NSLocalizedString(@"正在启动 Java…",nil);
    // Stage milestones, not an estimate based on elapsed time.
    float value = 0;
    if ([status isEqual:@"start"]) { phase = NSLocalizedString(@"读取安装清单",nil); value = .05; }
    if ([status isEqual:@"libraries"]) { phase = NSLocalizedString(@"检查运行库",nil); value = .12; }
    if ([status isEqual:@"prepare"]) { phase = NSLocalizedString(@"准备补丁",nil); value = .2; }
    if (fields.count == 3 && [fields[0] isEqual:@"processor"]) {
        NSInteger index = [fields[1] integerValue], total = MAX(index,[fields[2] integerValue]);
        phase = [NSString stringWithFormat:NSLocalizedString(@"正在生成客户端 · 步骤 %ld/%ld",nil),(long)index,(long)total];
        value = .2 + .68 * index / (total + 1.0);
    }
    if ([status isEqual:@"mapping"]) { phase = NSLocalizedString(@"读取映射表",nil); value = .57; }
    if ([status isEqual:@"remap"]) { phase = NSLocalizedString(@"重命名客户端类",nil); value = .65; }
    if ([status isEqual:@"patch"]) { phase = NSLocalizedString(@"应用客户端补丁",nil); value = .76; }
    if ([status isEqual:@"write"]) { phase = NSLocalizedString(@"写入客户端文件",nil); value = .83; }
    if ([status isEqual:@"profile"]) { phase = NSLocalizedString(@"正在写入版本配置",nil); value = .9; }
    if ([status isEqual:@"verify"]) { phase = NSLocalizedString(@"正在验证生成文件",nil); value = .96; self.pauseButton.enabled = self.cancelButton.enabled = NO; }
    if (self.pauseRequested) phase = [status isEqual:@"paused"] ? NSLocalizedString(@"已暂停",nil) : NSLocalizedString(@"当前步骤结束后暂停…",nil);
    if (self.cancelRequested) phase = NSLocalizedString(@"正在安全停止，保留已下载文件…",nil);
    self.phase.text = phase;
    [self.bar setProgress:MAX(value,self.bar.progress) animated:!UIAccessibilityIsReduceMotionEnabled()];
    NSInteger seconds = NSProcessInfo.processInfo.systemUptime - self.started;
    self.elapsed.text = [NSString stringWithFormat:NSLocalizedString(@"已用 %02ld:%02ld · 请保持前台",nil),(long)seconds/60,(long)seconds%60];
}
- (void)finishMonitoring {
    [self.timer invalidate];
    self.pauseButton.enabled = self.cancelButton.enabled = NO;
    self.phase.text = NSLocalizedString(@"请重新打开 PocketJ 以验证安装结果",nil);
}
- (void)dealloc { [_timer invalidate]; }
@end
