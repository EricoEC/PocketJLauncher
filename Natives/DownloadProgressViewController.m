#import <QuartzCore/QuartzCore.h>
#import <math.h>
#import "DownloadProgressViewController.h"
#import "ModernUITheme.h"
#import "PocketJDownloadManager.h"
#import "utils.h"

// Byte-weighted progress can reach 1 before small files or verification finish.
static long PJBatchPercentage(long completed, long total, double fraction, int batchFinished) {
    if (total <= 0) return 0;
    if (completed == total && batchFinished) return 100;
    if (!isfinite(fraction) || fraction <= 0) return 0;
    return fraction >= 1 ? 99 : (long)floor(fraction * 100);
}

// Use public UIKit/Core Animation APIs so the ring works without WorkflowUIServices.
@interface PJDownloadRing : UIView
@property(nonatomic) CAShapeLayer *fillRing;
@property(nonatomic) CAShapeLayer *checkmark;
@end

@implementation PJDownloadRing
- (instancetype)initWithFrame:(CGRect)frame {
    if (!(self = [super initWithFrame:frame])) return nil;
    self.userInteractionEnabled = NO;
    UIBezierPath *circle = [UIBezierPath bezierPathWithArcCenter:CGPointMake(15, 15)
        radius:12 startAngle:-M_PI_2 endAngle:3 * M_PI_2 clockwise:YES];
    CAShapeLayer *track = [CAShapeLayer layer];
    _fillRing = [CAShapeLayer layer];
    for (CAShapeLayer *ring in @[track, _fillRing]) {
        ring.path = circle.CGPath;
        ring.fillColor = nil;
        ring.lineWidth = 2.5;
        ring.strokeColor = ModernUITheme.accentColor.CGColor;
        [self.layer addSublayer:ring];
    }
    track.opacity = 0.16;
    _fillRing.strokeEnd = 0;
    _fillRing.lineCap = kCALineCapRound;
    UIBezierPath *tick = [UIBezierPath bezierPath];
    [tick moveToPoint:CGPointMake(9,15)];
    [tick addLineToPoint:CGPointMake(13,19)];
    [tick addLineToPoint:CGPointMake(21,11)];
    _checkmark = [CAShapeLayer layer];
    _checkmark.path = tick.CGPath;
    _checkmark.lineJoin = kCALineJoinRound;
    _checkmark.lineCap = kCALineCapRound;
    _checkmark.fillColor = nil;
    _checkmark.strokeColor = _fillRing.strokeColor;
    _checkmark.lineWidth = 2.5;
    _checkmark.strokeEnd = 0;
    [self.layer addSublayer:_checkmark];
    return self;
}

- (void)showProgress:(NSProgress *)progress animated:(BOOL)animated {
    BOOL finished = progress.finished;
    CGFloat value = finished ? 1 : fmin(0.99, fmax(0, progress.fractionCompleted));
    BOOL animate = animated && !UIAccessibilityIsReduceMotionEnabled();
    if (!animate || !finished) [self.checkmark removeAllAnimations];
    if (!animate) [self.fillRing removeAnimationForKey:@"strokeEnd"];
    if (self.fillRing.strokeEnd == value) return;
    CAShapeLayer *visible = self.fillRing.presentationLayer ?: self.fillRing;
    CGFloat start = visible.strokeEnd;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    self.fillRing.strokeEnd = value;
    self.checkmark.strokeEnd = finished ? 1 : 0;
    [CATransaction commit];
    if (animate) {
        CABasicAnimation *change = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
        change.fromValue = @(start);
        change.toValue = @(value);
        change.duration = 0.25;
        change.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        [self.fillRing addAnimation:change forKey:@"strokeEnd"];
        if (finished) {
            CABasicAnimation *draw = [CABasicAnimation animationWithKeyPath:@"strokeEnd"];
            draw.fromValue = @0; draw.toValue = @1;
            draw.beginTime = [self.checkmark convertTime:CACurrentMediaTime() fromLayer:nil] + change.duration;
            draw.fillMode = kCAFillModeBackwards;
            draw.duration = 0.19;
            draw.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseOut];
            [self.checkmark addAnimation:draw forKey:@"drawCheck"];
        }
    }
}
@end

@interface DownloadProgressViewController ()
@property(nonatomic) CFTimeInterval deferReorderUntil;
@property(nonatomic) NSString *progressSummary;
@property(nonatomic) NSArray<NSString *> *displayFiles;
@property(nonatomic) NSArray<NSProgress *> *displayProgresses;
@property(nonatomic) NSArray<id> *displaySourceInfos;
@property(nonatomic) NSTimer *refreshTimer;
@property(nonatomic) BOOL observingSourceChanges;
@property(nonatomic, weak) UIAlertController *presentedSourceAlert;
@property(nonatomic, copy, nullable) NSString *inspectedFileName;
@end

@implementation DownloadProgressViewController

+ (NSString *)sourceBadgeTextForInfo:(nullable PJDownloadSourceInfo *)info {
    if (!info) return @"";
    if (info.kind == PJDownloadSourceKindUnknown) return info.host.length ? localize(@"直连", nil) : @"";
    NSString *base = info.isMirror ? localize(@"镜像", nil) : localize(@"官方", nil);
    if (info.didFallback) {
        return [NSString stringWithFormat:@"%@（%@）", base, localize(@"已回退", nil)];
    }
    return base;
}

+ (NSString *)sourceDetailMessageForFileName:(NSString *)fileName
                                  sourceInfo:(nullable PJDownloadSourceInfo *)info {
    (void)fileName;
    if (!info.host.length) {
        return [@[
            [NSString stringWithFormat:@"%@：%@", localize(@"来源类型", nil), localize(@"等待分配", nil)],
            [NSString stringWithFormat:@"%@：%@", localize(@"提供方", nil), localize(@"暂未开始", nil)],
            [NSString stringWithFormat:@"%@：%@", localize(@"真实域名", nil), localize(@"等待连接", nil)],
        ] componentsJoinedByString:@"\n"];
    }

    NSString *kindText = info.kind == PJDownloadSourceKindUnknown ? localize(@"直连", nil) : info.isMirror ? localize(@"镜像", nil) : localize(@"官方", nil);
    NSString *providerText = info.providerName.length
        ? info.providerName
        : (info.isMirror ? localize(@"镜像源", nil) : localize(@"官方直连", nil));
    NSString *hostText = info.host.length ? info.host : localize(@"未知", nil);

    NSMutableArray<NSString *> *lines = [NSMutableArray arrayWithArray:@[
        [NSString stringWithFormat:@"%@：%@", localize(@"来源类型", nil), kindText],
        [NSString stringWithFormat:@"%@：%@", localize(@"提供方", nil), providerText],
        [NSString stringWithFormat:@"%@：%@", localize(@"真实域名", nil), hostText],
    ]];

    NSString *candidateHost = info.candidateURL.host.lowercaseString;
    if (candidateHost.length && ![candidateHost isEqualToString:info.host.lowercaseString]) {
        [lines addObject:[NSString stringWithFormat:@"%@：%@", localize(@"原始域名", nil), candidateHost]];
    }

    if (info.didFallback) {
        NSUInteger count = MAX((NSUInteger)1, info.fallbackCount);
        if (info.previousProviderName.length && info.previousHost.length) {
            [lines addObject:[NSString stringWithFormat:
                localize(@"回退状态：已回退（第 %lu 次，原来源：%@ · %@）", nil),
                (unsigned long)count, info.previousProviderName, info.previousHost]];
        } else if (info.previousHost.length) {
            [lines addObject:[NSString stringWithFormat:
                localize(@"回退状态：已回退（第 %lu 次，原域名：%@）", nil),
                (unsigned long)count, info.previousHost]];
        } else {
            [lines addObject:[NSString stringWithFormat:
                localize(@"回退状态：已回退（第 %lu 次）", nil),
                (unsigned long)count]];
        }
    }

    if (info.candidateCount > 1) {
        [lines addObject:[NSString stringWithFormat:
            localize(@"候选进度：第 %lu / %lu 个来源", nil),
            (unsigned long)(info.candidateIndex + 1),
            (unsigned long)info.candidateCount]];
    }

    return [lines componentsJoinedByString:@"\n"];
}

- (instancetype)initWithTask:(MinecraftResourceDownloadTask *)task {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    self.task = task;
    return self;
}

- (void)dealloc {
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)loadView {
    [super loadView];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemClose target:self action:@selector(actionClose)];
    self.title = localize(@"下载进度", nil);
    self.tableView.allowsSelection = YES;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60.0;
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];

    BOOL nativeGlass = ModernUITheme.usesNativeLiquidGlass;
    UIColor *background = nativeGlass ? UIColor.clearColor : UIColor.systemGroupedBackgroundColor;
    self.view.backgroundColor = background;
    self.tableView.backgroundColor = background;
    self.tableView.backgroundView = nil;
    self.navigationController.view.backgroundColor = background;

    UINavigationBarAppearance *appearance = [UINavigationBarAppearance new];
    if (nativeGlass) {
        [appearance configureWithTransparentBackground];
        appearance.backgroundColor = UIColor.clearColor;
        appearance.shadowColor = UIColor.clearColor;
    } else {
        [appearance configureWithDefaultBackground];
        appearance.backgroundColor = UIColor.systemBackgroundColor;
    }
    self.navigationController.navigationBar.standardAppearance = appearance;
    self.navigationController.navigationBar.scrollEdgeAppearance = appearance;
    self.navigationController.navigationBar.compactAppearance = appearance;
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    if (!self.observingSourceChanges) {
        [NSNotificationCenter.defaultCenter addObserver:self
                                               selector:@selector(downloadSourceDidChange:)
                                                   name:PocketJDownloadSourceDidChangeNotification
                                                 object:PocketJDownloadManager.shared];
        self.observingSourceChanges = YES;
    }
    [self refreshProgressUI];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self refreshProgressUI];
    [self.refreshTimer invalidate];
    self.refreshTimer = [NSTimer timerWithTimeInterval:0.25
        target:self selector:@selector(refreshProgressUI)
        userInfo:nil repeats:YES];
    [NSRunLoop.mainRunLoop addTimer:self.refreshTimer forMode:NSRunLoopCommonModes];
}

- (void)viewDidDisappear:(BOOL)animated {
    [super viewDidDisappear:animated];
    [self.refreshTimer invalidate];
    self.refreshTimer = nil;
    if (self.observingSourceChanges) {
        [NSNotificationCenter.defaultCenter removeObserver:self
                                                      name:PocketJDownloadSourceDidChangeNotification
                                                    object:PocketJDownloadManager.shared];
        self.observingSourceChanges = NO;
    }
}

- (void)actionClose {
    [self.navigationController dismissViewControllerAnimated:YES completion:nil];
}

- (nullable PJDownloadSourceInfo *)sourceInfoForFileName:(NSString *)fileName {
    if (!fileName.length) return nil;
    return [self.task sourceForFileName:fileName];
}

- (nullable PJDownloadSourceInfo *)cachedSourceInfoAtRow:(NSInteger)row {
    if (row < 0 || row >= (NSInteger)self.displaySourceInfos.count) return nil;
    id item = self.displaySourceInfos[(NSUInteger)row];
    return [item isKindOfClass:PJDownloadSourceInfo.class] ? (PJDownloadSourceInfo *)item : nil;
}

- (NSArray<id> *)snapshotSourceInfosForFiles:(NSArray<NSString *> *)files {
    return [self.task sourceSnapshotForNames:files];
}

- (NSString *)buildProgressSummaryWithFiles:(NSArray<NSString *> *)files
                                 progresses:(NSArray<NSProgress *> *)progresses
                                sourceInfos:(NSArray<id> *)sourceInfos {
    NSInteger completedFiles = 0;
    NSString *currentFile = nil;
    PJDownloadSourceInfo *currentSourceInfo = nil;
    BOOL sawOfficial = NO;
    BOOL sawMirror = NO;
    BOOL sawFallback = NO;

    for (NSUInteger index = 0; index < progresses.count; index++) {
        NSProgress *fileProgress = progresses[index];
        id rawInfo = index < sourceInfos.count ? sourceInfos[index] : NSNull.null;
        PJDownloadSourceInfo *info = [rawInfo isKindOfClass:PJDownloadSourceInfo.class]
            ? (PJDownloadSourceInfo *)rawInfo : nil;
        if (info && info.kind != PJDownloadSourceKindUnknown) {
            if (info.isMirror) sawMirror = YES;
            else sawOfficial = YES;
            if (info.didFallback) sawFallback = YES;
        }
        if (fileProgress.finished) {
            completedFiles++;
            continue;
        }
        if (!currentFile && index < files.count && (fileProgress.fractionCompleted > 0 || info != nil)) {
            currentFile = files[index];
            currentSourceInfo = info;
        }
    }

    NSString *batchSourceBadge = @"";
    if (currentSourceInfo && currentSourceInfo.kind != PJDownloadSourceKindUnknown) {
        batchSourceBadge = [DownloadProgressViewController sourceBadgeTextForInfo:currentSourceInfo];
    } else if (sawOfficial && sawMirror) {
        NSString *mixed = [NSString stringWithFormat:@"%@/%@", localize(@"官方", nil), localize(@"镜像", nil)];
        batchSourceBadge = sawFallback
            ? [NSString stringWithFormat:@"%@（%@）", mixed, localize(@"已回退", nil)]
            : mixed;
    } else if (sawMirror) {
        batchSourceBadge = sawFallback
            ? [NSString stringWithFormat:@"%@（%@）", localize(@"镜像", nil), localize(@"已回退", nil)]
            : localize(@"镜像", nil);
    } else if (sawOfficial) {
        batchSourceBadge = sawFallback
            ? [NSString stringWithFormat:@"%@（%@）", localize(@"官方", nil), localize(@"已回退", nil)]
            : localize(@"官方", nil);
    }

    NSInteger remaining = (NSInteger)files.count - completedFiles;
    NSProgress *batch = self.task.progress;
    NSInteger percentage = PJBatchPercentage(completedFiles, files.count,
        batch.fractionCompleted, batch.finished);
    NSMutableString *summary = [NSMutableString stringWithFormat:
        localize(@"已完成 %ld / %ld · %ld%%", nil),
        (long)completedFiles, (long)files.count,
        (long)percentage];
    int64_t speed = self.task.textProgress.throughput.longLongValue;
    if (remaining > 0 && !batch.paused && !batch.cancelled && speed > 0) {
        [summary appendFormat:@" · %@/s", [NSByteCountFormatter stringFromByteCount:speed
            countStyle:NSByteCountFormatterCountStyleFile]];
    }
    if (batchSourceBadge.length) {
        [summary appendFormat:@" · %@", batchSourceBadge];
    }
    if (remaining > 0) {
        [summary appendFormat:@" · %@", [NSString stringWithFormat:
            localize(@"剩余 %ld 个", nil), (long)remaining]];
    }
    if (currentFile.length) {
        [summary appendFormat:@" · %@", currentFile];
    }
    return summary;
}

- (void)applyDetailToCell:(UITableViewCell *)cell
                 progress:(NSProgress *)progress
               sourceInfo:(nullable PJDownloadSourceInfo *)sourceInfo {
    NSString *badge = [DownloadProgressViewController sourceBadgeTextForInfo:sourceInfo];
    NSString *progressText = progress.localizedAdditionalDescription ?: @"";
    UIFont *detailFont = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    UIFont *badgeFont = [UIFont systemFontOfSize:detailFont.pointSize weight:UIFontWeightSemibold];

    if (badge.length) {
        UIColor *badgeColor = sourceInfo.didFallback
            ? UIColor.systemOrangeColor
            : (sourceInfo.isMirror ? UIColor.systemGreenColor : ModernUITheme.accentColor);
        NSMutableAttributedString *attributed = [[NSMutableAttributedString alloc]
            initWithString:badge
                attributes:@{
                    NSFontAttributeName: badgeFont,
                    NSForegroundColorAttributeName: badgeColor,
                }];
        NSString *tail = progressText.length
            ? progressText
            : (progress.finished ? localize(@"已完成", nil) : @"");
        if (tail.length) {
            [attributed appendAttributedString:[[NSAttributedString alloc]
                initWithString:[NSString stringWithFormat:@" · %@", tail]
                    attributes:@{
                        NSFontAttributeName: detailFont,
                        NSForegroundColorAttributeName: UIColor.secondaryLabelColor,
                    }]];
        }
        cell.detailTextLabel.attributedText = attributed;
        cell.accessibilityValue = [NSString stringWithFormat:@"%@ · %@ · %@",
            badge, sourceInfo.providerName ?: @"", sourceInfo.host ?: @""];
    } else {
        cell.detailTextLabel.attributedText = nil;
        cell.detailTextLabel.font = detailFont;
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        cell.detailTextLabel.text = progressText.length
            ? progressText
            : (progress.finished ? localize(@"已完成", nil) : localize(@"等待下载…", nil));
        cell.accessibilityValue = cell.detailTextLabel.text;
    }
    cell.accessibilityHint = localize(@"轻点查看真实域名和提供方", nil);
}

- (void)downloadSourceDidChange:(NSNotification *)notification {
    // The timer already coalesces large batches. A candidate change must
    // not rescan thousands of rows on main for each individual file.
    if (self.presentedSourceAlert && self.inspectedFileName.length) {
        PJDownloadSourceInfo *info = [self sourceInfoForFileName:self.inspectedFileName];
        if (info && [info.requestIdentifier isEqual:notification.userInfo[@"identifier"]]) {
            self.presentedSourceAlert.message = [DownloadProgressViewController
                sourceDetailMessageForFileName:self.inspectedFileName sourceInfo:info];
        }
    }
}

- (void)refreshProgressUI {
    if (!NSThread.isMainThread) {
        dispatch_async(dispatch_get_main_queue(), ^{ [self refreshProgressUI]; });
        return;
    }
    NSArray *files, *progresses;
    [self.task snapshotFileList:&files progressList:&progresses];
    // Let visible rings complete before moving their rows. Partition the original
    // registration order, not the last display order or the order of callbacks.
    CFTimeInterval now = CACurrentMediaTime();
    if (self.displayFiles.count && !UIAccessibilityIsReduceMotionEnabled() && !self.deferReorderUntil) {
        for (NSIndexPath *index in self.tableView.indexPathsForVisibleRows) {
            if ((NSUInteger)index.row >= self.displayProgresses.count) continue;
            PJDownloadRing *ring = (id)[self.tableView cellForRowAtIndexPath:index].accessoryView;
            if (self.displayProgresses[index.row].finished && ring.fillRing.strokeEnd < 1) {
                self.deferReorderUntil = now + 0.44;
                break;
            }
        }
    }
    if (now < self.deferReorderUntil) {
        files = self.displayFiles;
        progresses = self.displayProgresses;
    } else {
        self.deferReorderUntil = 0;
        NSMutableArray *names = [NSMutableArray arrayWithCapacity:files.count];
        NSMutableArray *rows = [NSMutableArray arrayWithCapacity:files.count];
        NSMutableIndexSet *completed = [NSMutableIndexSet indexSet];
        for (NSUInteger i = 0; i < progresses.count; i++) {
            if ([progresses[i] isFinished]) { [completed addIndex:i]; continue; }
            [names addObject:files[i]];
            [rows addObject:progresses[i]];
        }
        [names addObjectsFromArray:[files objectsAtIndexes:completed]];
        [rows addObjectsFromArray:[progresses objectsAtIndexes:completed]];
        files = names; progresses = rows;
    }
    BOOL filesChanged = ![self.displayFiles isEqualToArray:files];
    self.displayFiles = files;
    self.displayProgresses = progresses;
    self.displaySourceInfos = [self snapshotSourceInfosForFiles:files];

    self.progressSummary = [self buildProgressSummaryWithFiles:files
                                                    progresses:progresses
                                                   sourceInfos:self.displaySourceInfos];

    if (filesChanged) {
        [self.tableView reloadData];
    } else {
        for (NSIndexPath *indexPath in self.tableView.indexPathsForVisibleRows) {
            UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
            if (!cell || indexPath.row >= (NSInteger)progresses.count) continue;
            NSProgress *progress = progresses[(NSUInteger)indexPath.row];
            PJDownloadSourceInfo *info = [self cachedSourceInfoAtRow:indexPath.row];
            [self applyDetailToCell:cell progress:progress sourceInfo:info];
            [(PJDownloadRing *)cell.accessoryView showProgress:progress animated:YES];
        }
    }
    if (self.presentedSourceAlert && self.inspectedFileName.length) {
        PJDownloadSourceInfo *liveInfo = [self sourceInfoForFileName:self.inspectedFileName];
        self.presentedSourceAlert.message =
            [DownloadProgressViewController sourceDetailMessageForFileName:self.inspectedFileName
                                                                sourceInfo:liveInfo];
    }
    [self.tableView headerViewForSection:0].textLabel.text = self.progressSummary;
    // The sheet says how many files the batch holds.
    self.title = [NSString stringWithFormat:localize(@"下载 (%lu)", nil),
        (unsigned long)files.count];
}

- (NSString *)tableView:(UITableView *)tableView
titleForHeaderInSection:(NSInteger)section {
    return self.progressSummary ?: localize(@"已完成 0 / 0 · 0%", nil);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section
{
    return self.displayFiles.count;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:@"cell"];

    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:@"cell"];
        cell.accessoryView = [[PJDownloadRing alloc] initWithFrame:CGRectMake(0, 0, 30, 30)];
    }

    if (indexPath.row >= (NSInteger)self.displayProgresses.count) return cell;
    NSProgress *progress = self.displayProgresses[(NSUInteger)indexPath.row];
    NSString *fileName = self.displayFiles[(NSUInteger)indexPath.row];
    PJDownloadSourceInfo *sourceInfo = [self cachedSourceInfoAtRow:indexPath.row]
        ?: [self sourceInfoForFileName:fileName];

    [(PJDownloadRing *)cell.accessoryView showProgress:progress animated:NO];
    cell.textLabel.text = fileName;
    cell.textLabel.numberOfLines = 0;
    cell.detailTextLabel.numberOfLines = 0;
    cell.accessibilityIdentifier = fileName;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    [ModernUITheme styleCell:cell destructive:NO];
    [self applyDetailToCell:cell progress:progress sourceInfo:sourceInfo];
    UIColor *cellBackground = ModernUITheme.usesNativeLiquidGlass
        ? UIColor.clearColor : UIColor.secondarySystemGroupedBackgroundColor;
    cell.backgroundColor = cellBackground;
    cell.contentView.backgroundColor = cellBackground;
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.row < 0 || indexPath.row >= (NSInteger)self.displayFiles.count) return;
    if (self.presentedViewController != nil) return;

    NSString *fileName = self.displayFiles[(NSUInteger)indexPath.row];
    PJDownloadSourceInfo *info = [self sourceInfoForFileName:fileName]
        ?: [self cachedSourceInfoAtRow:indexPath.row];
    NSString *message = [DownloadProgressViewController sourceDetailMessageForFileName:fileName
                                                                            sourceInfo:info];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:fileName
                                                                   message:message
                                                            preferredStyle:UIAlertControllerStyleAlert];
    __weak typeof(self) weakSelf = self;
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"确定", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        weakSelf.inspectedFileName = nil;
    }]];
    self.inspectedFileName = fileName;
    self.presentedSourceAlert = alert;
    [self presentViewController:alert animated:YES completion:nil];
}

/// Every file can be paused, cancelled and fetched again on its own.
- (UIContextMenuConfiguration *)tableView:(UITableView *)tableView
    contextMenuConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath
                        point:(CGPoint)point {
    if (indexPath.row >= (NSInteger)self.displayFiles.count) return nil;
    NSString *name = self.displayFiles[(NSUInteger)indexPath.row];
    return [UIContextMenuConfiguration configurationWithIdentifier:nil
        previewProvider:nil
        actionProvider:^UIMenu *(NSArray<UIMenuElement *> *suggested) {
            UIAction *retry = [UIAction actionWithTitle:localize(@"重新下载", nil)
                image:[UIImage systemImageNamed:@"arrow.clockwise"]
                identifier:nil handler:^(__unused UIAction *action) {
                    [self.task retryFileNamed:name];
                }];
            UIAction *cancel = [UIAction actionWithTitle:localize(@"取消", nil)
                image:[UIImage systemImageNamed:@"xmark.circle"]
                identifier:nil handler:^(__unused UIAction *action) {
                    [self.task cancelFileNamed:name];
                }];
            return [UIMenu menuWithTitle:name children:@[retry, cancel]];
        }];
}

@end
