#import "PJDownloadActivity.h"
#import <BackgroundTasks/BackgroundTasks.h>

@interface PJDownloadActivity ()
@property(nonatomic,copy) NSString *title;
@property(nonatomic,copy) NSString *identifier;
@property(nonatomic,copy) dispatch_block_t expiration;
@property(nonatomic) UIBackgroundTaskIdentifier grace;
@property(nonatomic) BGTask *systemTask;
@property(nonatomic) NSInteger units;
@end

@implementation PJDownloadActivity
- (instancetype)init {
    if ((self = [super init])) _grace = UIBackgroundTaskInvalid;
    return self;
}

- (void)expire {
    dispatch_block_t stop = self.expiration;
    [self finish:NO];
    if (stop) stop();
}

- (void)beginWithTitle:(NSString *)title expired:(dispatch_block_t)expired {
    if (self.expiration || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    self.title = title;
    self.expiration = expired;
    __weak typeof(self) weakSelf = self;
    // A short lease covers the handoff, or a bounded grace period on older iOS.
    self.grace = [UIApplication.sharedApplication beginBackgroundTaskWithName:title expirationHandler:^{
        if (weakSelf && weakSelf.grace != UIBackgroundTaskInvalid) [weakSelf expire];
    }];
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000 && !TARGET_OS_MACCATALYST
    if (@available(iOS 26.0, *)) {
        NSString *prefix = [NSBundle.mainBundle.bundleIdentifier stringByAppendingString:@".download."];
        NSArray *permitted = [NSBundle.mainBundle objectForInfoDictionaryKey:@"BGTaskSchedulerPermittedIdentifiers"];
        if (![permitted containsObject:[prefix stringByAppendingString:@"*"]]) return;
        NSString *identifier = [prefix stringByAppendingString:NSUUID.UUID.UUIDString];
        BGTaskScheduler *scheduler = BGTaskScheduler.sharedScheduler;
        BOOL registered = [scheduler registerForTaskWithIdentifier:identifier usingQueue:dispatch_get_main_queue() launchHandler:^(BGTask *task) {
            typeof(self) owner = weakSelf;
            if (!owner.expiration || ![owner.identifier isEqual:task.identifier] || owner.systemTask ||
                ![task isKindOfClass:BGContinuedProcessingTask.class]) {
                [task setTaskCompletedWithSuccess:NO];
                return;
            }
            owner.systemTask = task;
            task.expirationHandler = ^{
                dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf expire]; });
            };
            BGContinuedProcessingTask *continued = (id)task;
            continued.progress.totalUnitCount = 1000;
            continued.progress.completedUnitCount = owner.units;
            [owner endGrace];
        }];
        if (!registered) return;
        self.identifier = identifier;
        BGContinuedProcessingTaskRequest *request = [[BGContinuedProcessingTaskRequest alloc]
            initWithIdentifier:identifier title:title subtitle:NSLocalizedString(@"正在准备下载…",nil)];
        // Work already started in the foreground. Never enqueue a second installation.
        request.strategy = BGContinuedProcessingTaskRequestSubmissionStrategyFail;
        NSError *error = nil;
        if (![scheduler submitTaskRequest:request error:&error]) {
            self.identifier = nil;
            NSLog(@"[Download] Continued processing unavailable: %@ %ld", error.domain, (long)error.code);
        }
    }
#endif
}

- (void)updateFraction:(double)fraction {
    if (!self.expiration || !isfinite(fraction)) return;
    NSInteger units = (NSInteger)(MAX(0,MIN(0.99,fraction))*1000);
    if (units == self.units) return;
    NSInteger old = self.units;
    self.units = units;
#if __IPHONE_OS_VERSION_MAX_ALLOWED >= 260000 && !TARGET_OS_MACCATALYST
    if (@available(iOS 26.0, *)) {
        BGContinuedProcessingTask *task = (id)self.systemTask;
        task.progress.completedUnitCount = units;
        if (old/10 != units/10) [task updateTitle:self.title subtitle:[NSString stringWithFormat:@"%ld%%",(long)(units/10)]];
    }
#endif
}

- (void)endGrace {
    if (self.grace == UIBackgroundTaskInvalid) return;
    UIBackgroundTaskIdentifier lease = self.grace;
    self.grace = UIBackgroundTaskInvalid;
    [UIApplication.sharedApplication endBackgroundTask:lease];
}

- (void)finish:(BOOL)success {
    self.expiration = nil;
    if (self.systemTask) {
        self.systemTask.expirationHandler = nil;
        if (success) ((id<NSProgressReporting>)self.systemTask).progress.completedUnitCount = 1000;
        [self.systemTask setTaskCompletedWithSuccess:success];
        self.systemTask = nil;
    } else if (self.identifier) {
        [BGTaskScheduler.sharedScheduler cancelTaskRequestWithIdentifier:self.identifier];
    }
    self.identifier = nil;
    [self endGrace];
}
@end
