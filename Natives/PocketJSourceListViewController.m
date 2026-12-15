#import "PocketJSourceListViewController.h"
#import "PocketJSourceRegistry.h"
#import "ModernUITheme.h"
#import "PocketJSymbols.h"
#import "utils.h"

#pragma mark - Formatting Helpers

static NSString *PJFormatLatency(NSTimeInterval latency) {
    if (latency <= 0) return localize(@"尚未测试", nil);
    if (latency < 1.0) {
        return [NSString stringWithFormat:@"%d ms", (int)llround(latency * 1000.0)];
    }
    return [NSString stringWithFormat:@"%.1f s", latency];
}

static NSString *PJFormatSpeed(double bytesPerSecond) {
    if (bytesPerSecond <= 0) return localize(@"尚未测试", nil);
    double megabytes = bytesPerSecond / 1048576.0;
    if (megabytes >= 0.1) {
        return [NSString stringWithFormat:@"%.1f MB/s", megabytes];
    }
    return [NSString stringWithFormat:@"%.0f KB/s", MAX(1.0, bytesPerSecond / 1024.0)];
}

static NSString *PJFormatDataEstimate(NSUInteger bytes) {
    if (bytes < 1024) {
        return [NSString stringWithFormat:@"%lu B", (unsigned long)bytes];
    }
    double kb = (double)bytes / 1024.0;
    if (kb < 1024.0) {
        return [NSString stringWithFormat:@"%.0f KB", MAX(1.0, kb)];
    }
    return [NSString stringWithFormat:@"%.1f MB", kb / 1024.0];
}

static NSString *PJFormatDate(NSDate * _Nullable date) {
    if (!date) return localize(@"暂无", nil);
    static NSDateFormatter *formatter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        formatter = [NSDateFormatter new];
        formatter.dateStyle = NSDateFormatterShortStyle;
        formatter.timeStyle = NSDateFormatterMediumStyle;
    });
    return [formatter stringFromDate:date];
}

static NSString *PJActivePolicyDescription(PJSourceMode mode) {
    switch (mode) {
        case PJSourceModeOfficial:
            return localize(@"当前生效：严格仅官方（禁用第三方镜像）", nil);
        case PJSourceModeOfficialPreferred:
            return localize(@"当前生效：官方优先，不可用时回退镜像", nil);
        case PJSourceModeMirror:
            return localize(@"当前生效：镜像优先，不支持时回退官方", nil);
        case PJSourceModeAutomatic:
        default:
            return localize(@"当前生效：自动选择与健康回退", nil);
    }
}

static void PJConfirmCellularProbeIfNeeded(UIViewController *presenter,
                                           NSString * _Nullable providerKey,
                                           void (^proceed)(void)) {
    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
    if (![registry isOnCellularNetwork]) {
        proceed();
        return;
    }
    NSUInteger estimated = [registry estimatedProbeBytesForProviderKey:providerKey];
    NSString *msg = [NSString stringWithFormat:localize(@"当前使用蜂窝网络，本次测速预计消耗约 %@ 流量。", nil),
                     PJFormatDataEstimate(estimated)];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"蜂窝网络测速提示", nil)
                                                                   message:msg
                                                            preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"继续测速", nil)
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        proceed();
    }]];
    [presenter presentViewController:alert animated:YES completion:nil];
}

#pragma mark - Provider Detail Controller

@interface PocketJSourceDetailViewController : UITableViewController
@property(nonatomic, copy) NSString *providerKey;
@property(nonatomic, strong, nullable) PJSourceProviderOverview *overview;
@property(nonatomic, copy, nullable) void (^onStateChanged)(NSString *providerKey);
- (instancetype)initWithProviderKey:(NSString *)providerKey;
@end

@implementation PocketJSourceDetailViewController

- (instancetype)initWithProviderKey:(NSString *)providerKey {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _providerKey = [providerKey copy];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 52;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 150000
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 10;
    }
#endif
    [self reloadOverview];
}

- (void)reloadOverview {
    self.overview = [PocketJSourceRegistry.shared providerOverviewForKey:self.providerKey];
    self.title = self.overview.displayName ?: localize(@"来源详情", nil);
    [self.tableView reloadData];
}

- (NSArray<NSDictionary<NSString *, NSString *> *> *)metricRows {
    PJSourceProviderOverview *ov = self.overview;
    if (!ov) return @[];

    NSString *statusText = localize(@"尚未测试", nil);
    if (ov.disabled) {
        statusText = localize(@"已暂时禁用", nil);
    } else if (ov.probing) {
        statusText = localize(@"测速中…", nil);
    } else if (ov.isCoolingDown) {
        NSTimeInterval rem = ov.cooldownUntil ? MAX(0, [ov.cooldownUntil timeIntervalSinceNow]) : 0;
        statusText = [NSString stringWithFormat:localize(@"冷却中（约 %d 秒）", nil), (int)ceil(rem)];
    } else if (ov.hasMeasuredData) {
        statusText = ov.isAvailable ? localize(@"可用", nil) : localize(@"暂不可用", nil);
    }

    NSString *speedText = ov.apiOnly
        ? localize(@"仅测响应延迟", nil)
        : PJFormatSpeed(ov.throughputBytesPerSecond);

    NSString *availabilityText = ov.availabilityRate >= 0
        ? [NSString stringWithFormat:@"%.0f%%", ov.availabilityRate * 100.0]
        : localize(@"暂无", nil);

    NSString *cooldownText = localize(@"未冷却", nil);
    if (ov.isCoolingDown && ov.cooldownUntil) {
        NSTimeInterval rem = MAX(0, [ov.cooldownUntil timeIntervalSinceNow]);
        cooldownText = [NSString stringWithFormat:localize(@"冷却中（剩余 %d 秒）", nil), (int)ceil(rem)];
    }

    NSMutableArray<NSDictionary<NSString *, NSString *> *> *rows = [@[
        @{@"title": localize(@"当前状态", nil), @"value": statusText},
        @{@"title": localize(@"最近成功", nil), @"value": PJFormatDate(ov.lastSuccessDate)},
        @{@"title": localize(@"首字节延迟", nil), @"value": PJFormatLatency(ov.latency)},
        @{@"title": localize(@"实际下载速度", nil), @"value": speedText},
        @{@"title": localize(@"可用率", nil), @"value": availabilityText},
        @{@"title": localize(@"冷却状态", nil), @"value": cooldownText},
    ] mutableCopy];

    if (ov.hashPassRate >= 0) {
        [rows addObject:@{
            @"title": localize(@"校验通过率", nil),
            @"value": [NSString stringWithFormat:@"%.0f%%", ov.hashPassRate * 100.0],
        }];
    }
    if (ov.lastErrorMessage.length) {
        [rows addObject:@{
            @"title": localize(@"最近错误", nil),
            @"value": ov.lastErrorMessage,
        }];
    }
    return rows;
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return (NSInteger)[self metricRows].count;
    if (section == 1) return 2;
    return (NSInteger)self.overview.endpointSnapshots.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return localize(@"健康状态", nil);
    if (section == 1) return localize(@"操作", nil);
    return localize(@"支持的资源类型", nil);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"metric"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:@"metric"];
        }
        [ModernUITheme styleCell:cell destructive:NO];
        NSDictionary<NSString *, NSString *> *row = [self metricRows][(NSUInteger)indexPath.row];
        cell.textLabel.text = row[@"title"];
        cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.text = row[@"value"];
        cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.numberOfLines = 0;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessoryView = nil;
        return cell;
    }

    if (indexPath.section == 1) {
        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"action"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:@"action"];
        }
        [ModernUITheme styleCell:cell destructive:NO];
        cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryNone;

        if (indexPath.row == 0) {
            BOOL busy = PocketJSourceRegistry.shared.probing;
            cell.textLabel.text = busy ? localize(@"停止测试", nil) : localize(@"单独测试", nil);
            cell.textLabel.textColor = busy ? UIColor.systemRedColor : [ModernUITheme accentColor];
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            if (self.overview.probing) {
                UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
                    initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
                [spinner startAnimating];
                cell.accessoryView = spinner;
            }
        } else {
            cell.textLabel.text = localize(@"暂时禁用", nil);
            cell.textLabel.textColor = UIColor.labelColor;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            UISwitch *toggle = [UISwitch new];
            toggle.on = self.overview.disabled;
            [toggle addTarget:self action:@selector(disableSwitchChanged:) forControlEvents:UIControlEventValueChanged];
            cell.accessoryView = toggle;
        }
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"resource"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"resource"];
    }
    [ModernUITheme styleCell:cell destructive:NO];
    PJSourceHealthSnapshot *snap = self.overview.endpointSnapshots[(NSUInteger)indexPath.row];
    NSString *title = snap.identifier;
    BOOL isAPI = NO;
    for (PJSourceEndpoint *ep in PocketJSourceRegistry.shared.endpoints) {
        if ([ep.identifier isEqualToString:snap.identifier]) {
            title = ep.displayName;
            isAPI = ep.isAPIEndpoint;
            break;
        }
    }
    NSURL *baseURL = [NSURL URLWithString:snap.baseURL];
    NSString *host = baseURL.host ?: snap.baseURL;

    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:host];
    if (!snap.hasMeasuredData) {
        [parts addObject:localize(@"尚未测试", nil)];
    } else if (snap.isCoolingDown) {
        [parts addObject:localize(@"冷却中", nil)];
    } else if (snap.consecutiveFailures > 0) {
        [parts addObject:snap.lastErrorMessage.length ? snap.lastErrorMessage : localize(@"暂不可用", nil)];
    } else {
        if (!isAPI && snap.effectiveThroughput > 0) {
            [parts addObject:PJFormatSpeed(snap.effectiveThroughput)];
        }
        if (snap.firstByteLatency > 0) {
            [parts addObject:PJFormatLatency(snap.firstByteLatency)];
        }
    }

    cell.textLabel.text = title;
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.text = [parts componentsJoinedByString:@" · "];
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.detailTextLabel.numberOfLines = 0;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1 || indexPath.row != 0) return;

    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
    if (registry.probing) {
        [registry cancelProbing];
        [self reloadOverview];
        if (self.onStateChanged) self.onStateChanged(self.providerKey);
        return;
    }

    __weak typeof(self) weakSelf = self;
    PJConfirmCellularProbeIfNeeded(self, self.providerKey, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [registry probeProviderWithKey:strongSelf.providerKey
                              progress:^(NSString *updatedKey) {
            typeof(self) inner = weakSelf;
            if (!inner) return;
            [inner reloadOverview];
            if (inner.onStateChanged) inner.onStateChanged(updatedKey);
        } completion:^{
            typeof(self) inner = weakSelf;
            if (!inner) return;
            [inner reloadOverview];
            if (inner.onStateChanged) inner.onStateChanged(inner.providerKey);
        }];
    });
}

- (void)disableSwitchChanged:(UISwitch *)sender {
    [PocketJSourceRegistry.shared setProviderKey:self.providerKey disabled:sender.isOn];
    [self reloadOverview];
    if (self.onStateChanged) self.onStateChanged(self.providerKey);
}

@end

#pragma mark - Main Source List Controller

@interface PocketJSourceListViewController ()
@property(nonatomic, copy) NSArray<PJSourceProviderOverview *> *overviews;
@property(nonatomic, strong) UIBarButtonItem *probeButton;
@property(nonatomic, strong) UIActivityIndicatorView *navSpinner;
@property(nonatomic, strong) UIBarButtonItem *spinnerItem;
@end

@implementation PocketJSourceListViewController

- (instancetype)init {
    return [self initWithStyle:UITableViewStyleInsetGrouped];
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = localize(@"下载源", nil);
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 58;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 150000
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 10;
    }
#endif

    self.navSpinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.spinnerItem = [[UIBarButtonItem alloc] initWithCustomView:self.navSpinner];

    // 13.2: Never trigger an automatic full probe or wipe cached data when opening.
    [PocketJSourceRegistry.shared refreshNetworkContextIfNeeded];
    self.overviews = [PocketJSourceRegistry.shared providerOverviews];
    [self updateNavigationItems];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [PocketJSourceRegistry.shared refreshNetworkContextIfNeeded];
    self.overviews = [PocketJSourceRegistry.shared providerOverviews];
    [self updateNavigationItems];
    [self.tableView reloadData];
}

- (void)updateNavigationItems {
    BOOL running = PocketJSourceRegistry.shared.probing;
    if (running) {
        [self.navSpinner startAnimating];
        self.probeButton = [[UIBarButtonItem alloc]
            initWithTitle:localize(@"停止", nil)
                    style:UIBarButtonItemStylePlain
                   target:self
                   action:@selector(toggleProbe)];
        self.probeButton.tintColor = UIColor.systemRedColor;
        self.navigationItem.rightBarButtonItems = @[self.probeButton, self.spinnerItem];
    } else {
        [self.navSpinner stopAnimating];
        self.probeButton = [[UIBarButtonItem alloc]
            initWithTitle:localize(@"测速", nil)
                    style:UIBarButtonItemStylePlain
                   target:self
                   action:@selector(toggleProbe)];
        self.navigationItem.rightBarButtonItems = @[self.probeButton];
    }
}

#pragma mark - On-Demand Probe Actions

- (void)toggleProbe {
    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
    if (registry.probing) {
        [registry cancelProbing];
        self.overviews = [registry providerOverviews];
        [self updateNavigationItems];
        [self reloadVisibleProviderRows];
        return;
    }

    __weak typeof(self) weakSelf = self;
    PJConfirmCellularProbeIfNeeded(self, nil, ^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [registry probeAllWithProgress:^(NSString *providerKey) {
            typeof(self) inner = weakSelf;
            if (!inner) return;
            [inner updateNavigationItems];
            [inner refreshSingleProviderRow:providerKey];
        } completion:^{
            typeof(self) inner = weakSelf;
            if (!inner) return;
            inner.overviews = [registry providerOverviews];
            [inner updateNavigationItems];
            [inner reloadVisibleProviderRows];
        }];
        [strongSelf updateNavigationItems];
    });
}

/// Row-level incremental update to prevent full-table flickering during probing (13.2).
- (void)refreshSingleProviderRow:(NSString *)providerKey {
    if (!providerKey.length) return;
    PJSourceProviderOverview *fresh = [PocketJSourceRegistry.shared providerOverviewForKey:providerKey];
    if (!fresh) return;
    NSMutableArray<PJSourceProviderOverview *> *updated = [self.overviews mutableCopy];
    NSInteger matchedRow = NSNotFound;
    for (NSUInteger i = 0; i < updated.count; i++) {
        if ([updated[i].providerKey isEqualToString:providerKey]) {
            updated[i] = fresh;
            matchedRow = (NSInteger)i;
            break;
        }
    }
    if (matchedRow == NSNotFound) return;
    self.overviews = updated;
    NSIndexPath *path = [NSIndexPath indexPathForRow:matchedRow inSection:1];
    [UIView performWithoutAnimation:^{
        [self.tableView reloadRowsAtIndexPaths:@[path] withRowAnimation:UITableViewRowAnimationNone];
    }];
}

- (void)reloadVisibleProviderRows {
    NSMutableArray<NSIndexPath *> *paths = [NSMutableArray array];
    for (NSUInteger i = 0; i < self.overviews.count; i++) {
        [paths addObject:[NSIndexPath indexPathForRow:(NSInteger)i inSection:1]];
    }
    if (!paths.count) return;
    [UIView performWithoutAnimation:^{
        [self.tableView reloadRowsAtIndexPaths:paths withRowAnimation:UITableViewRowAnimationNone];
    }];
}

#pragma mark - Policy Controls

- (NSInteger)segmentedIndexForMode:(PJSourceMode)mode {
    switch (mode) {
        case PJSourceModeOfficial:
        case PJSourceModeOfficialPreferred:
            return 1;
        case PJSourceModeMirror:
            return 2;
        case PJSourceModeAutomatic:
        default:
            return 0;
    }
}

- (void)policySegmentChanged:(UISegmentedControl *)sender {
    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
    switch (sender.selectedSegmentIndex) {
        case 1:
            // Preserve strict official if already strict; otherwise select official preferred.
            if (registry.mode != PJSourceModeOfficial) {
                registry.mode = PJSourceModeOfficialPreferred;
            }
            break;
        case 2:
            registry.mode = PJSourceModeMirror;
            break;
        case 0:
        default:
            registry.mode = PJSourceModeAutomatic;
            break;
    }
    // 13.2: Switching mode never triggers an automatic speed test.
    [UIView performWithoutAnimation:^{
        [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0]
                      withRowAnimation:UITableViewRowAnimationNone];
    }];
}

- (void)strictOfficialSwitchChanged:(UISwitch *)sender {
    PocketJSourceRegistry *registry = PocketJSourceRegistry.shared;
    registry.strictOfficialOnly = sender.isOn;
    [UIView performWithoutAnimation:^{
        [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:0]
                      withRowAnimation:UITableViewRowAnimationNone];
    }];
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 2;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 2;
    return (NSInteger)self.overviews.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return localize(@"网络策略", nil);
    return localize(@"来源概览", nil);
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 0) {
        return PJActivePolicyDescription(PocketJSourceRegistry.shared.mode);
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        if (indexPath.row == 0) {
            UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"policy-segment"];
            UISegmentedControl *segment = nil;
            if (!cell) {
                cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault
                                              reuseIdentifier:@"policy-segment"];
                segment = [[UISegmentedControl alloc] initWithItems:@[
                    localize(@"自动选择", nil),
                    localize(@"官方优先", nil),
                    localize(@"镜像优先", nil),
                ]];
                segment.tag = 1001;
                segment.translatesAutoresizingMaskIntoConstraints = NO;
                [segment addTarget:self
                            action:@selector(policySegmentChanged:)
                  forControlEvents:UIControlEventValueChanged];
                [cell.contentView addSubview:segment];
                [NSLayoutConstraint activateConstraints:@[
                    [segment.leadingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.leadingAnchor],
                    [segment.trailingAnchor constraintEqualToAnchor:cell.contentView.layoutMarginsGuide.trailingAnchor],
                    [segment.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:10],
                    [segment.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-10],
                ]];
            } else {
                segment = (UISegmentedControl *)[cell.contentView viewWithTag:1001];
            }
            [ModernUITheme styleCell:cell destructive:NO];
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
            segment.selectedSegmentIndex = [self segmentedIndexForMode:PocketJSourceRegistry.shared.mode];
            return cell;
        }

        UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"policy-strict"];
        if (!cell) {
            cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                          reuseIdentifier:@"policy-strict"];
        }
        [ModernUITheme styleCell:cell destructive:NO];
        cell.textLabel.text = localize(@"仅使用官方来源", nil);
        cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
        cell.textLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.text = localize(@"高级选项：禁用第三方镜像回退", nil);
        cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
        cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISwitch *strictSwitch = [UISwitch new];
        strictSwitch.on = PocketJSourceRegistry.shared.strictOfficialOnly;
        [strictSwitch addTarget:self
                         action:@selector(strictOfficialSwitchChanged:)
               forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = strictSwitch;
        return cell;
    }

    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"provider-row"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"provider-row"];
    }
    [ModernUITheme styleCell:cell destructive:NO];
    PJSourceProviderOverview *overview = self.overviews[(NSUInteger)indexPath.row];

    cell.textLabel.text = overview.displayName;
    cell.textLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    cell.textLabel.adjustsFontForContentSizeCategory = YES;
    cell.textLabel.numberOfLines = 0;

    cell.detailTextLabel.text = [self subtitleForOverview:overview];
    cell.detailTextLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    cell.detailTextLabel.adjustsFontForContentSizeCategory = YES;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.textColor = [self subtitleColorForOverview:overview];

    UIImageSymbolConfiguration *symCfg = [UIImageSymbolConfiguration configurationWithTextStyle:UIFontTextStyleBody];
    cell.imageView.image = [UIImage pj_symbolNamed:overview.symbolName withConfiguration:symCfg];
    cell.imageView.tintColor = [self iconTintForOverview:overview];

    if (overview.probing) {
        UIActivityIndicatorView *rowSpinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [rowSpinner startAnimating];
        cell.accessoryView = rowSpinner;
        cell.accessoryType = UITableViewCellAccessoryNone;
    } else {
        cell.accessoryView = nil;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    }
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    return cell;
}

- (NSString *)subtitleForOverview:(PJSourceProviderOverview *)overview {
    if (overview.disabled) {
        return localize(@"已停用", nil);
    }
    if (overview.probing) {
        if (overview.hasMeasuredData && overview.latency > 0) {
            return [NSString stringWithFormat:@"%@ · %@", localize(@"测速中…", nil), PJFormatLatency(overview.latency)];
        }
        return localize(@"测速中…", nil);
    }
    if (!overview.hasMeasuredData) {
        return localize(@"尚未测试", nil);
    }
    if (overview.isCoolingDown) {
        return localize(@"冷却中", nil);
    }
    if (!overview.isAvailable) {
        return localize(@"暂不可用", nil);
    }

    // 13.2: API providers show latency only; file providers show speed + latency.
    NSMutableArray<NSString *> *parts = [NSMutableArray arrayWithObject:localize(@"可用", nil)];
    if (!overview.apiOnly && overview.throughputBytesPerSecond > 0) {
        [parts addObject:PJFormatSpeed(overview.throughputBytesPerSecond)];
    }
    if (overview.latency > 0) {
        [parts addObject:PJFormatLatency(overview.latency)];
    }
    return [parts componentsJoinedByString:@" · "];
}

/// Color is an auxiliary cue only: unmeasured stays neutral grey, slow speed is
/// still healthy/available and never painted red.
- (UIColor *)subtitleColorForOverview:(PJSourceProviderOverview *)overview {
    if (overview.disabled || !overview.hasMeasuredData) {
        return UIColor.secondaryLabelColor;
    }
    if (overview.isCoolingDown) {
        return UIColor.systemOrangeColor;
    }
    if (!overview.isAvailable) {
        return UIColor.systemOrangeColor;
    }
    return UIColor.secondaryLabelColor;
}

- (UIColor *)iconTintForOverview:(PJSourceProviderOverview *)overview {
    if (overview.disabled) {
        return UIColor.tertiaryLabelColor;
    }
    if (!overview.hasMeasuredData) {
        return [ModernUITheme accentColor];
    }
    if (overview.isCoolingDown || !overview.isAvailable) {
        return UIColor.systemOrangeColor;
    }
    return UIColor.systemGreenColor;
}

#pragma mark - Selection

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 1) return;
    PJSourceProviderOverview *overview = self.overviews[(NSUInteger)indexPath.row];
    PocketJSourceDetailViewController *detail =
        [[PocketJSourceDetailViewController alloc] initWithProviderKey:overview.providerKey];
    __weak typeof(self) weakSelf = self;
    detail.onStateChanged = ^(NSString *updatedKey) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf updateNavigationItems];
        [strongSelf refreshSingleProviderRow:updatedKey];
    };
    [self.navigationController pushViewController:detail animated:YES];
}

@end
