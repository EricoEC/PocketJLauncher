#import "PocketJSourceListViewController.h"
#import "PocketJSourceRegistry.h"
#import "ModernUITheme.h"
#import "PocketJSymbols.h"
#import "utils.h"

@interface PocketJSourceListViewController ()
@property(nonatomic, strong) UIActivityIndicatorView *spinner;
@end

@implementation PocketJSourceListViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = localize(@"下载源", nil);
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];
    self.tableView.rowHeight = 56;

    self.spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithCustomView:self.spinner];
    [self removeEmptySeparators];
    [self probe];
}

/// Measure every candidate. The list is not editable, so there is no other
/// action on this screen.
- (void)probe {
    [self.spinner startAnimating];
    __weak typeof(self) weakSelf = self;
    [PocketJSourceRegistry.shared probeWithCompletion:^{
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf) return;
        [strongSelf.spinner stopAnimating];
        [strongSelf.tableView reloadData];
    }];
}

- (void)removeEmptySeparators {
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 150000
    if (@available(iOS 15.0, *)) {
        self.tableView.sectionHeaderTopPadding = 8;
    }
#endif
}

#pragma mark - Data

- (PJSourceMode)mode {
    return PocketJSourceRegistry.shared.mode;
}

- (NSArray<PJSourceEndpoint *> *)endpoints {
    return PocketJSourceRegistry.shared.endpoints;
}

#pragma mark - Table

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1 + (NSInteger)self.endpoints.count;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 3;
    return (NSInteger)self.endpoints[(NSUInteger)(section - 1)].allBases.count;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return localize(@"模式", nil);
    return self.endpoints[(NSUInteger)(section - 1)].displayName;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    // One short line, only where it explains a choice.
    if (section == 0) {
        return localize(@"自动：实测后选最快；官方：只走官方地址；镜像：只走镜像。", nil);
    }
    return nil;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell"];
    if (!cell) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle
                                      reuseIdentifier:@"cell"];
    }
    [ModernUITheme styleCell:cell destructive:NO];
    cell.accessoryView = nil;
    cell.detailTextLabel.text = nil;
    cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
    cell.textLabel.textColor = UIColor.labelColor;

    if (indexPath.section == 0) {
        NSArray<NSString *> *titles = @[
            localize(@"自动", nil),
            localize(@"仅官方", nil),
            localize(@"仅镜像", nil),
        ];
        cell.textLabel.text = titles[(NSUInteger)indexPath.row];
        cell.detailTextLabel.text = nil;
        cell.accessoryType = (NSInteger)self.mode == indexPath.row
            ? UITableViewCellAccessoryCheckmark : UITableViewCellAccessoryNone;
        cell.selectionStyle = UITableViewCellSelectionStyleDefault;
        return cell;
    }

    PJSourceEndpoint *endpoint = self.endpoints[(NSUInteger)(indexPath.section - 1)];
    NSArray<NSString *> *bases = endpoint.allBases;
    NSString *base = bases[(NSUInteger)indexPath.row];
    BOOL official = indexPath.row == 0;
    NSURL *url = [NSURL URLWithString:base];
    double speed = [PocketJSourceRegistry.shared
        measuredThroughputForBase:base identifier:endpoint.identifier];
    double latency = [PocketJSourceRegistry.shared
        measuredLatencyForBase:base identifier:endpoint.identifier];
    BOOL answered = [PocketJSourceRegistry.shared
        didRespondForBase:base identifier:endpoint.identifier];
    BOOL measured = PocketJSourceRegistry.shared.probing ||
        speed > 0 || latency > 0;

    cell.textLabel.text = url.host ?: base;
    cell.detailTextLabel.text = [self detailForOfficial:official
                                              answered:answered
                                              measured:measured
                                               latency:latency];
    cell.detailTextLabel.textColor = [self colorForAnswered:answered
                                                    measured:measured];
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.selectionStyle = UITableViewCellSelectionStyleNone;
    if (speed > 0) {
        cell.accessoryView = [self speedLabelWithBytesPerSecond:speed
                                                      answered:answered];
    }
    return cell;
}

- (NSString *)detailForOfficial:(BOOL)official
                        answered:(BOOL)answered
                        measured:(BOOL)measured
                         latency:(double)latency {
    NSString *kind = official ? localize(@"官方", nil) : localize(@"镜像", nil);
    if (!measured) return kind;
    if (!answered) return [NSString stringWithFormat:@"%@ · %@", kind, localize(@"超时", nil)];
    if (latency <= 0) return kind;
    if (latency < 1) {
        return [NSString stringWithFormat:@"%@ · %d ms", kind, (int)llround(latency * 1000)];
    }
    return [NSString stringWithFormat:@"%@ · %.1f s", kind, latency];
}

/// Green when the source is fast, orange when it answers slowly, red when the
/// last probe timed out, grey before the first probe.
- (UIColor *)colorForAnswered:(BOOL)answered measured:(BOOL)measured {
    if (measured && !answered) return UIColor.systemRedColor;
    if (!answered) return UIColor.secondaryLabelColor;
    return UIColor.systemGreenColor;
}

- (UILabel *)speedLabelWithBytesPerSecond:(double)bytesPerSecond answered:(BOOL)answered {
    UILabel *label = [UILabel new];
    label.font = [UIFont monospacedDigitSystemFontOfSize:13 weight:UIFontWeightMedium];
    label.textAlignment = NSTextAlignmentRight;
    double megabytes = bytesPerSecond / 1048576.0;
    if (megabytes >= 0.05) {
        label.text = [NSString stringWithFormat:@"%.1f MB/s", megabytes];
    } else {
        label.text = [NSString stringWithFormat:@"%.0f KB/s", bytesPerSecond / 1024.0];
    }
    label.textColor = megabytes >= 3.0 ? UIColor.systemGreenColor
                                       : UIColor.systemOrangeColor;
    [label sizeToFit];
    return label;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section != 0) return;
    PocketJSourceRegistry.shared.mode = (PJSourceMode)indexPath.row;
    [tableView reloadSections:[NSIndexSet indexSetWithIndex:0]
             withRowAnimation:UITableViewRowAnimationNone];
    [self probe];
}

@end
