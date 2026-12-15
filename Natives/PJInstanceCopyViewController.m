#import "PJInstanceCopyViewController.h"
#import "ModernUITheme.h"
#import "PocketJSymbols.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

typedef NS_ENUM(NSInteger, PJCopySection) {
    PJCopySectionTarget = 0,
    PJCopySectionMode = 1,
    PJCopySectionFullOptions = 2,
    PJCopySectionEstimate = 3,
};

@interface PJInstanceCopyViewController () <UITextFieldDelegate>
@property(nonatomic, strong) PJInstanceSnapshot *sourceSnapshot;
@property(nonatomic, strong) PJInstanceManager *instanceManager;
@property(nonatomic, strong) PJInstanceCopyOptions *cloneOptions;
@property(nonatomic, copy) NSString *targetName;
@property(nonatomic, strong) UITextField *nameField;
@property(nonatomic, strong) UISegmentedControl *modeControl;
@property(nonatomic) unsigned long long estimatedBytes;
@property(nonatomic) BOOL estimating;
@property(nonatomic) BOOL copying;
@property(nonatomic) NSUInteger estimateGeneration;
@end

@implementation PJInstanceCopyViewController

- (instancetype)initWithSourceSnapshot:(PJInstanceSnapshot *)snapshot
                       instanceManager:(PJInstanceManager *)manager {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _sourceSnapshot = snapshot;
        _instanceManager = manager;
        _cloneOptions = [PJInstanceCopyOptions quickCopyOptions];
        NSString *preferred = [NSString stringWithFormat:@"%@ %@",
            snapshot.instanceName ?: localize(@"实例", nil), localize(@"副本", nil)];
        _targetName = [manager availableInstanceNameFromPreferredName:preferred];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = localize(@"复制实例", nil);
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];
    self.tableView.keyboardDismissMode = UIScrollViewKeyboardDismissModeInteractive;

    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemCancel
        target:self action:@selector(actionCancel)];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithTitle:localize(@"开始复制", nil)
        style:UIBarButtonItemStyleDone
        target:self action:@selector(actionCopy)];

    self.modeControl = [[UISegmentedControl alloc] initWithItems:@[
        localize(@"快速复制", nil),
        localize(@"完整复制", nil),
    ]];
    self.modeControl.selectedSegmentIndex = 0;
    [self.modeControl addTarget:self action:@selector(modeChanged:)
               forControlEvents:UIControlEventValueChanged];

    [self refreshDiskEstimate];
}

- (void)actionCancel {
    if (self.copying) return;
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)modeChanged:(UISegmentedControl *)sender {
    if (sender.selectedSegmentIndex == 0) {
        self.cloneOptions = [PJInstanceCopyOptions quickCopyOptions];
    } else {
        self.cloneOptions = [PJInstanceCopyOptions fullCopyOptions];
    }
    [self.tableView reloadData];
    [self refreshDiskEstimate];
}

- (void)refreshDiskEstimate {
    self.estimating = YES;
    NSUInteger generation = ++self.estimateGeneration;
    PJInstanceCopyOptions *snapshotOptions = [self.cloneOptions copy];
    NSString *sourcePath = self.sourceSnapshot.instancePath;
    PJInstanceManager *manager = self.instanceManager;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        unsigned long long bytes = [manager estimateAdditionalDiskBytesForCopyingInstanceAtPath:sourcePath
                                                                                        options:snapshotOptions];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.estimateGeneration != generation) return;
            self.estimatedBytes = bytes;
            self.estimating = NO;
            NSInteger estimateSection = [self sectionIndexForEstimate];
            if (estimateSection < [self numberOfSectionsInTableView:self.tableView]) {
                [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:(NSUInteger)estimateSection]
                              withRowAnimation:UITableViewRowAnimationNone];
            }
        });
    });
}

- (void)actionCopy {
    if (self.copying) return;
    if (self.nameField) {
        self.targetName = self.nameField.text ?: @"";
        [self.nameField resignFirstResponder];
    }
    NSString *trimmed = [self.targetName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length || [trimmed hasPrefix:@"."] || [trimmed containsString:@"/"] || [trimmed containsString:@"\\"]) {
        showDialog(localize(@"实例名称无效", nil), localize(@"实例名称不能为空，也不能包含斜杠。", nil));
        return;
    }

    self.copying = YES;
    self.navigationItem.leftBarButtonItem.enabled = NO;
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    [spinner startAnimating];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithCustomView:spinner];

    PJInstanceSnapshot *snapshot = self.sourceSnapshot;
    PJInstanceCopyOptions *options = [self.cloneOptions copy];
    PJInstanceManager *manager = self.instanceManager;

    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSError *error = nil;
        PJInstanceSnapshot *created = [manager copyInstanceFromSnapshot:snapshot
                                                              toNewName:trimmed
                                                                options:options
                                                                  error:&error];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.copying = NO;
            self.navigationItem.leftBarButtonItem.enabled = YES;
            self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
                initWithTitle:localize(@"开始复制", nil)
                style:UIBarButtonItemStyleDone
                target:self action:@selector(actionCopy)];
            if (!created || error) {
                showDialog(localize(@"复制失败", nil), error.localizedDescription ?: localize(@"无法复制实例。", nil));
                return;
            }
            void (^completion)(NSString *) = self.didFinishCopying;
            [self dismissViewControllerAnimated:YES completion:^{
                if (completion) completion(created.instanceName);
            }];
        });
    });
}

#pragma mark - Table Data Source

- (BOOL)isFullMode {
    return self.cloneOptions.mode == PJInstanceCopyModeFull;
}

- (NSInteger)sectionIndexForEstimate {
    return [self isFullMode] ? 3 : 2;
}

- (NSArray<NSDictionary *> *)fullCopyOptionRows {
    return @[
        @{@"key": @"includeMods", @"title": localize(@"模组", nil), @"icon": @"shippingbox"},
        @{@"key": @"includeConfig", @"title": localize(@"配置文件", nil), @"icon": @"slider.horizontal.3"},
        @{@"key": @"includeResourcePacks", @"title": localize(@"资源包", nil), @"icon": @"photo.on.rectangle"},
        @{@"key": @"includeShaderPacks", @"title": localize(@"光影包", nil), @"icon": @"sparkles"},
        @{@"key": @"includeSaves", @"title": localize(@"世界存档", nil), @"icon": @"globe.asia.australia"},
        @{@"key": @"includeServers", @"title": localize(@"服务器列表", nil), @"icon": @"server.rack"},
        @{@"key": @"includeScreenshots", @"title": localize(@"截图", nil), @"icon": @"camera"},
        @{@"key": @"includeControls", @"title": localize(@"控制布局", nil), @"icon": @"hand.tap"},
        @{@"key": @"includeVariants", @"title": localize(@"全部运行配置", nil), @"icon": @"square.stack.3d.up"},
    ];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return [self isFullMode] ? 4 : 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return localize(@"目标实例", nil);
    if (section == 1) return localize(@"复制模式", nil);
    if ([self isFullMode] && section == 2) return localize(@"选择要复制的内容", nil);
    return localize(@"存储估算", nil);
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) {
        return [self isFullMode]
            ? localize(@"可按需勾选要复制的用户数据，修改副本不会影响源实例。", nil)
            : localize(@"仅复制版本、加载器、启动参数与实例配置，不复制历史存档、截图和日志。", nil);
    }
    if (section == [self sectionIndexForEstimate]) {
        return localize(@"相同的游戏核心与共享运行库无需重新下载，也不会重复占用核心空间。", nil);
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 2;
    if (section == 1) return 1;
    if ([self isFullMode] && section == 2) return [self fullCopyOptionRows].count;
    return 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0 && indexPath.row == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = localize(@"源实例", nil);
        NSString *mc = self.sourceSnapshot.minecraftVersion.length ? self.sourceSnapshot.minecraftVersion : @"";
        cell.detailTextLabel.text = mc.length
            ? [NSString stringWithFormat:@"%@ (%@)", self.sourceSnapshot.instanceName, mc]
            : self.sourceSnapshot.instanceName;
        [ModernUITheme styleCell:cell destructive:NO];
        return cell;
    }
    if (indexPath.section == 0 && indexPath.row == 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UITextField *field = [[UITextField alloc] init];
        field.translatesAutoresizingMaskIntoConstraints = NO;
        field.placeholder = localize(@"输入新实例名称", nil);
        field.text = self.targetName;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
        field.returnKeyType = UIReturnKeyDone;
        field.delegate = self;
        [field addTarget:self action:@selector(nameDidChange:) forControlEvents:UIControlEventEditingChanged];
        [cell.contentView addSubview:field];
        [NSLayoutConstraint activateConstraints:@[
            [field.leadingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.leadingAnchor],
            [field.trailingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.trailingAnchor],
            [field.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:11],
            [field.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-11],
        ]];
        self.nameField = field;
        [ModernUITheme styleCell:cell destructive:NO];
        return cell;
    }
    if (indexPath.section == 1) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        self.modeControl.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:self.modeControl];
        [NSLayoutConstraint activateConstraints:@[
            [self.modeControl.leadingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.leadingAnchor],
            [self.modeControl.trailingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.trailingAnchor],
            [self.modeControl.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [self.modeControl.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
        ]];
        [ModernUITheme styleCell:cell destructive:NO];
        return cell;
    }
    if ([self isFullMode] && indexPath.section == 2) {
        NSDictionary *row = [self fullCopyOptionRows][indexPath.row];
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.textLabel.text = row[@"title"];
        cell.imageView.image = [UIImage pj_symbolNamed:row[@"icon"]];
        UISwitch *toggle = [UISwitch new];
        toggle.on = [[self.cloneOptions valueForKey:row[@"key"]] boolValue];
        toggle.tag = indexPath.row;
        [toggle addTarget:self action:@selector(optionSwitchChanged:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        [ModernUITheme styleCell:cell destructive:NO];
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    cell.textLabel.text = localize(@"预计新增磁盘占用", nil);
    cell.detailTextLabel.text = self.estimating
        ? localize(@"正在计算…", nil)
        : [NSByteCountFormatter stringFromByteCount:(long long)self.estimatedBytes
                                         countStyle:NSByteCountFormatterCountStyleFile];
    [ModernUITheme styleCell:cell destructive:NO];
    return cell;
}

- (void)optionSwitchChanged:(UISwitch *)sender {
    NSArray<NSDictionary *> *rows = [self fullCopyOptionRows];
    if (sender.tag < 0 || sender.tag >= (NSInteger)rows.count) return;
    NSString *key = rows[sender.tag][@"key"];
    [self.cloneOptions setValue:@(sender.on) forKey:key];
    [self refreshDiskEstimate];
}

- (void)nameDidChange:(UITextField *)sender {
    self.targetName = sender.text ?: @"";
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [textField resignFirstResponder];
    return YES;
}

@end
