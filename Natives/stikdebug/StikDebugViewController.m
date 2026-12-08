#import "StikDebugViewController.h"
#import "../PocketJSymbols.h"
#import "../PocketJDiskImageManager.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <dlfcn.h>
#import <unistd.h>
#import <sys/mount.h>
#import <string.h>
#import <stdlib.h>
#import <limits.h>
#import "StikDebugEngine.h"
#import "PocketJPairingFileViewController.h"
#import "PocketJPairingHost.h"
#import "../ModernUITheme.h"
#import "../UIKit+hook.h"
#import "../ios_uikit_bridge.h"
#import "../utils.h"
#import "../LauncherPreferences.h"

typedef NS_ENUM(NSInteger, PocketJJITSection) {
    PocketJJITSectionStatus,
    PocketJJITSectionMethod,
    PocketJJITSectionConnection,
    PocketJJITSectionDDI,
    PocketJJITSectionAction,
};

typedef NS_ENUM(NSInteger, PocketJDDIMountState) {
    PocketJDDIMountUnknown,
    PocketJDDIMountNotMounted,
    PocketJDDIMountMounted,
};

static NSString *PocketJJITLocalized(NSString *key, __unused NSString *comment) {
    NSBundle *bundle = NSBundle.mainBundle;
    NSString *translation = [bundle localizedStringForKey:key value:@"" table:nil];
    if (![translation isEqualToString:key] || [bundle.preferredLocalizations.firstObject hasPrefix:@"zh"]) {
        return translation;
    }
    static NSBundle *english;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *path = [bundle pathForResource:@"en" ofType:@"lproj"];
        if (path.length) english = [NSBundle bundleWithPath:path];
    });
    return [english localizedStringForKey:key value:key table:nil] ?: key;
}

static const NSInteger PocketJDDIProgressTag = 7973;

// A device DDI can be mounted by Xcode or another debugger independently of
// the app cache and the VPN. Only treat known OS mount points as positive.
static BOOL PocketJHasSystemMountedDDI(void) {
    int count = getfsstat(NULL, 0, MNT_NOWAIT);
    if (count <= 0) return NO;
    size_t capacity = (size_t)count + 4;
    if (capacity > INT_MAX / sizeof(struct statfs)) return NO;
    struct statfs *mounts = calloc(capacity, sizeof(*mounts));
    if (!mounts) return NO;
    int listed = getfsstat(mounts, (int)(capacity * sizeof(*mounts)), MNT_NOWAIT);
    BOOL found = NO;
    for (int index = 0; index < listed && (size_t)index < capacity; index++) {
        const char *path = mounts[index].f_mntonname;
        static const char cryptexSuffix[] = "/var/run/com.apple.security.cryptexd/mnt/com.apple.MobileAsset.DDI";
        if (strcmp(path, "/System/Developer") == 0 || strcmp(path, "/Developer") == 0 ||
            strncmp(path, cryptexSuffix, sizeof(cryptexSuffix) - 1) == 0 ||
            (strncmp(path, "/private", 8) == 0 && strncmp(path + 8, cryptexSuffix, sizeof(cryptexSuffix) - 1) == 0)) {
            found = YES;
            break;
        }
    }
    free(mounts);
    return found;
}

// The profile is diagnostic only. SecTask reports the entitlement actually
// granted to the running executable, even when the profile cannot be read.
static NSNumber *PocketJProfileAllowsDebugging(void) {
    static NSNumber *allowed;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"embedded" withExtension:@"mobileprovision"];
        NSData *profile = url ? [NSData dataWithContentsOfURL:url] : nil;
        if (!profile.length) return;
        typedef int32_t (*PocketJCMSDecoder)(CFDataRef, CFDataRef *, CFDictionaryRef *);
        PocketJCMSDecoder decode = (PocketJCMSDecoder)dlsym(RTLD_DEFAULT, "SecCMSDecodeSignedData");
        if (!decode) return;
        CFDataRef contents = NULL;
        CFDictionaryRef attributes = NULL;
        int32_t result = decode((__bridge CFDataRef)profile, &contents, &attributes);
        if (attributes) CFRelease(attributes);
        NSData *payload = CFBridgingRelease(contents);
        if (result != 0 || !payload.length) return;
        id plist = [NSPropertyListSerialization propertyListWithData:payload options:NSPropertyListImmutable
            format:NULL error:NULL];
        if (![plist isKindOfClass:NSDictionary.class]) return;
        id entitlements = ((NSDictionary *)plist)[@"Entitlements"];
        if (![entitlements isKindOfClass:NSDictionary.class]) return;
        id value = ((NSDictionary *)entitlements)[@"get-task-allow"];
        allowed = @(value && CFGetTypeID((__bridge CFTypeRef)value) == CFBooleanGetTypeID() &&
            CFBooleanGetValue((__bridge CFBooleanRef)value));
    });
    return allowed;
}

@interface StikDebugViewController () <UIDocumentPickerDelegate>
@property(nonatomic) BOOL enabling;
@property(nonatomic) BOOL jitEnabled;
@property(nonatomic) BOOL vpnChecking;
@property(nonatomic) BOOL vpnConnected;
@property(nonatomic) BOOL vpnHasResult;
@property(nonatomic) BOOL visible;
@property(nonatomic) NSUInteger probeGeneration;
@property(nonatomic, strong) NSTimer *statusTimer;
@property(nonatomic, copy) NSString *lastStatus;
@property(nonatomic) BOOL ddiDownloading;
@property(nonatomic) double ddiFraction;
@property(nonatomic, copy) NSString *ddiDetail;
@property(nonatomic) BOOL ddiCancelled;
@property(nonatomic) PocketJDDIMountState ddiMountState;
@property(nonatomic) BOOL ddiSystemMounted;
@property(nonatomic) NSTimeInterval nextDDIProbe;
@property(nonatomic) BOOL ddiProbing;
@property(nonatomic) BOOL ddiMounting;
@property(nonatomic, copy) NSString *ddiMountDetail;
@property(nonatomic, copy) NSString *ddiMountError;
@property(nonatomic) PocketJJITMethod displayedMethod;
+ (NSString *)userFacingErrorMessage:(NSString *)message;

@end
@protocol PocketJJITCoordinatorAPI <NSObject>
+ (void)probeDDIWithPairingData:(NSData *)pairingData
    completion:(void (^)(NSInteger state, NSString *detail))completion;
+ (void)mountDDIWithPairingData:(NSData *)pairingData directory:(NSString *)directory
    completion:(void (^)(BOOL success, NSString *message))completion;
+ (void)enableJITWithTargetPID:(int32_t)targetPID pairingData:(NSData *)pairingData
    prepareDDI:(void (^)(void (^)(NSString *, NSString *)))prepareDDI
    completion:(void (^)(BOOL success, NSString *message))completion;
@end
@implementation StikDebugViewController
+ (PocketJJITMethod)selectedJITMethod {
    NSString *method = [NSUserDefaults.standardUserDefaults stringForKey:@"pocketj.jit.method"];
    if ([method isEqualToString:@"builtin"]) return PocketJJITMethodBuiltIn;
    if ([method isEqualToString:@"external"]) return PocketJJITMethodExternal;
    if ([method isEqualToString:@"jailbreak"]) return PocketJJITMethodJailbreak;
    return PocketJJITMethodAutomatic;
}

+ (BOOL)canUseBuiltInJIT {
    if (@available(iOS 26.0, *)) return getenv("LC_HOME_PATH") == NULL;
    return NO;
}

+ (BOOL)hasExternalStikDebug {
    UIApplication *app = UIApplication.sharedApplication;
    return [app canOpenURL:[NSURL URLWithString:@"stikdebug://enable-jit"]] ||
        [app canOpenURL:[NSURL URLWithString:@"stikjit://enable-jit"]];
}

+ (PocketJJITMethod)resolvedJITMethod {
    PocketJJITMethod method = self.selectedJITMethod;
    if (method != PocketJJITMethodAutomatic) return method;
    if (self.canUseBuiltInJIT) {
        if ([StikDebugEngine.sharedEngine synchronizePairingFileFromDocuments:nil] ||
            StikDebugEngine.sharedEngine.hasPairingFile) return PocketJJITMethodBuiltIn;
        if (!self.hasExternalStikDebug) return PocketJJITMethodBuiltIn;
    }
    if (self.hasExternalStikDebug) return PocketJJITMethodExternal;
    return PocketJJITMethodAutomatic; // Older supported systems retain their existing JIT route.
}

+ (BOOL)isJailbreakLaunchForced {
    return self.selectedJITMethod == PocketJJITMethodJailbreak &&
        getPrefBool(@"debug.debug_skip_wait_jit");
}

+ (NSString *)signingPreflightIssue {
#if TARGET_OS_SIMULATOR
    return nil;
#else
    if (NSProcessInfo.processInfo.macCatalystApp || getEntitlementValue(@"get-task-allow")) return nil;
    NSString *message = PocketJJITLocalized(@"签名缺少 get-task-allow。请使用开发证书和允许调试的描述文件重新签名。", nil);
    NSNumber *profile = PocketJProfileAllowsDebugging();
    if (!profile) return message;
    NSString *detail = profile.boolValue
        ? PocketJJITLocalized(@"描述文件允许调试，应用签名未授予此权限。", nil)
        : PocketJJITLocalized(@"描述文件也未授予此权限。", nil);
    return [message stringByAppendingFormat:@"\n\n%@", detail];
#endif
}

+ (PocketJJITSetupState)setupState {
    if (isJITEnabled(YES)) return PocketJJITSetupStateEnabled;
    if (self.selectedJITMethod == PocketJJITMethodJailbreak) return PocketJJITSetupStateReady;
    if (@available(iOS 17.4, *)) {
        if (self.resolvedJITMethod != PocketJJITMethodBuiltIn) return PocketJJITSetupStateReady;
        return StikDebugEngine.sharedEngine.hasPairingFile
            ? PocketJJITSetupStateReady : PocketJJITSetupStateWaitingConfiguration;
    }
    return PocketJJITSetupStateUnavailable;
}

+ (Class<PocketJJITCoordinatorAPI>)embeddedCoordinator {
    static Class<PocketJJITCoordinatorAPI> coordinator;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *framework = [NSBundle.mainBundle.privateFrameworksPath
            stringByAppendingPathComponent:@"PocketJJITCoordinator.framework/PocketJJITCoordinator"];
        void *handle = framework.length ? dlopen(framework.fileSystemRepresentation, RTLD_NOW | RTLD_LOCAL) : NULL;
        if (handle) coordinator = (Class<PocketJJITCoordinatorAPI>)NSClassFromString(@"PocketJJITCoordinator");
    });
    return coordinator;
}

+ (void)enableEmbeddedJITWithCompletion:
        (void (^)(BOOL success, NSString *message))completion {
    if (@available(iOS 26.0, *)) {
        NSError *pairingError = nil;
        NSData *pairingData = [StikDebugEngine.sharedEngine validatedPairingData:&pairingError];
        if (!pairingData.length) {
            if (completion) completion(NO, pairingError.localizedDescription ?:
                PocketJJITLocalized(@"请先导入本机配对文件。", nil));
            return;
        }
        Class<PocketJJITCoordinatorAPI> coordinator = self.embeddedCoordinator;
        if (coordinator) {
            __block BOOL delivered = NO;
            __block dispatch_source_t stateTimer = dispatch_source_create(
                DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
            void (^deliver)(BOOL, NSString *) = ^(BOOL success, NSString *message) {
                if (delivered) return;
                delivered = YES;
                if (stateTimer) {
                    dispatch_source_cancel(stateTimer);
                    stateTimer = nil;
                }
                [NSNotificationCenter.defaultCenter
                    postNotificationName:@"PocketJJITStateDidChangeNotification"
                                  object:nil
                                userInfo:@{@"enabled": @(success || isJITEnabled(YES))}];
                if (completion) completion(success, message ?: @"");
            };
            // StikJIT may continue post-enable housekeeping after the target is
            // already executable. Reflect the real process state immediately
            // instead of waiting for the entire helper request to return.
            dispatch_source_set_timer(stateTimer, DISPATCH_TIME_NOW,
                100 * NSEC_PER_MSEC, 20 * NSEC_PER_MSEC);
            dispatch_source_set_event_handler(stateTimer, ^{
                if (isJITEnabled(YES)) {
                    deliver(YES, PocketJJITLocalized(@"JIT 已启动", nil));
                }
            });
            dispatch_resume(stateTimer);
            [coordinator enableJITWithTargetPID:getpid() pairingData:pairingData
                prepareDDI:^(void (^ready)(NSString *, NSString *)) {
                    PocketJDiskImageManager *manager = PocketJDiskImageManager.sharedManager;
                    [manager prepareForJITWithProgress:^(double fraction, long long written, long long expected, NSString *detail) {
                        [NSNotificationCenter.defaultCenter postNotificationName:@"PocketJJITPreparationProgress"
                            object:nil userInfo:@{@"message": detail ?: @""}];
                    } completion:^(BOOL success, NSError *error) {
                        NSString *detail = error ? [NSString stringWithFormat:@"%@ [%@:%ld]",
                            error.localizedDescription, error.domain, (long)error.code] : nil;
                        ready(success ? manager.cacheDirectory : nil, detail);
                    }];
                }
                completion:^(BOOL success, NSString *message) {
                    dispatch_async(dispatch_get_main_queue(), ^{
                        deliver(success, message ?: @"");
                    });
                }];
            return;
        }
        if (completion) completion(NO, PocketJJITLocalized(@"内置 JIT Helper 未就绪。", nil));
        return;
    }
    if (completion) completion(NO, PocketJJITLocalized(@"当前系统需要使用外部 JIT 方式。", nil));
}

- (instancetype)init { return [super initWithStyle:UITableViewStyleInsetGrouped]; }
- (void)viewDidLoad {
    [super viewDidLoad]; self.title = @"JIT";
    [ModernUITheme styleController:self]; [ModernUITheme styleTableView:self.tableView];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    UIBarButtonItem *help = [[UIBarButtonItem alloc] initWithTitle:PocketJJITLocalized(@"帮助", nil)
        style:UIBarButtonItemStylePlain target:self action:@selector(showHelp)];
    if (@available(iOS 14.0, *)) {
        __weak typeof(self) weakSelf = self;
        UIAction *instructions = [UIAction actionWithTitle:PocketJJITLocalized(@"使用说明", nil)
            image:nil identifier:nil handler:^(__unused UIAction *action) { [weakSelf showHelp]; }];
        UIAction *signing = [UIAction actionWithTitle:PocketJJITLocalized(@"签名诊断", nil)
            image:nil identifier:nil handler:^(__unused UIAction *action) { [weakSelf showSigningDiagnostics]; }];
        help.primaryAction = nil;
        help.action = nil;
        help.menu = [UIMenu menuWithTitle:@"" children:@[instructions, signing]];
    }
    self.navigationItem.rightBarButtonItem = help;
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 60;
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applicationDidBecomeActive:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(applicationWillResignActive:)
        name:UIApplicationWillResignActiveNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(pairingDidChange:)
        name:PocketJPairingHostDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(jitPreparationProgress:)
        name:@"PocketJJITPreparationProgress" object:nil];
}
- (void)dealloc { [self.statusTimer invalidate]; [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [StikDebugEngine.sharedEngine synchronizePairingFileFromDocuments:nil];
    self.jitEnabled = isJITEnabled(YES);
    self.displayedMethod = StikDebugViewController.resolvedJITMethod;
    self.nextDDIProbe = 0;
    if (self.showsBuiltInSetup) {
        [PocketJDiskImageManager.sharedManager refresh];
        [PocketJDiskImageManager.sharedManager warmUpSourcesIfNeeded];
    }
    [self.tableView reloadData];
}
- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated]; self.visible = YES; [self startStatusPolling];
}
- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated]; self.visible = NO; [self stopStatusPolling];
}
- (void)applicationDidBecomeActive:(NSNotification *)note {
    [StikDebugEngine.sharedEngine synchronizePairingFileFromDocuments:nil];
    if (!self.visible) return;
    self.jitEnabled = isJITEnabled(YES);
    self.displayedMethod = StikDebugViewController.resolvedJITMethod;
    self.nextDDIProbe = 0;
    [self.tableView reloadData]; [self startStatusPolling];
}
- (void)applicationWillResignActive:(NSNotification *)note { [self stopStatusPolling]; }
- (void)pairingDidChange:(NSNotification *)note {
    if (!self.visible) return;
    self.ddiMountState = PocketJDDIMountUnknown;
    self.ddiMountDetail = nil;
    self.ddiMountError = nil;
    self.displayedMethod = StikDebugViewController.resolvedJITMethod;
    self.nextDDIProbe = 0;
    [self.tableView reloadData];
    [self startStatusPolling];
}
- (void)jitPreparationProgress:(NSNotification *)note {
    if (!self.visible || !self.enabling) return;
    self.lastStatus = note.userInfo[@"message"];
    [self.tableView reloadData];
}
- (void)stopStatusPolling {
    [self.statusTimer invalidate]; self.statusTimer = nil;
    self.probeGeneration++; self.vpnChecking = NO;
}
- (void)startStatusPolling {
    [self stopStatusPolling];
    if (!self.visible || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    [self refreshLocalDevVPNStatus];
    __weak typeof(self) weakSelf = self;
    self.statusTimer = [NSTimer timerWithTimeInterval:1.0 repeats:YES block:^(NSTimer *timer) {
        [weakSelf refreshLocalDevVPNStatus];
    }];
    self.statusTimer.tolerance = 0.1;
    [NSRunLoop.mainRunLoop addTimer:self.statusTimer forMode:NSRunLoopCommonModes];
}
- (BOOL)showsBuiltInSetup {
    return self.displayedMethod == PocketJJITMethodBuiltIn &&
        StikDebugViewController.canUseBuiltInJIT;
}

- (BOOL)hasMountedDDI {
    return self.ddiSystemMounted || self.ddiMountState == PocketJDDIMountMounted;
}

- (void)refreshLocalDevVPNStatus {
    if (!self.visible || UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    BOOL jit = isJITEnabled(YES);
    if (jit != self.jitEnabled) {
        self.jitEnabled = jit;
        [self.tableView reloadData];
    }
    if (!self.showsBuiltInSetup || self.vpnChecking) return;
    BOOL systemMounted = PocketJHasSystemMountedDDI();
    if (systemMounted != self.ddiSystemMounted) {
        self.ddiSystemMounted = systemMounted;
        self.nextDDIProbe = 0;
        [self.tableView reloadData];
    }
    self.vpnChecking = YES;
    NSUInteger generation = self.probeGeneration;
    __weak typeof(self) weakSelf = self;
    [StikDebugEngine.sharedEngine checkLocalDevVPNWithCompletion:^(BOOL connected) {
        typeof(self) self = weakSelf;
        if (!self || !self.visible || self.probeGeneration != generation) return;
        self.vpnChecking = NO;
        BOOL changed = !self.vpnHasResult || connected != self.vpnConnected;
        self.vpnHasResult = YES;
        self.vpnConnected = connected;
        if (changed) {
            self.nextDDIProbe = 0;
            if (!connected) {
                self.ddiMountState = PocketJDDIMountUnknown;
                self.ddiMountDetail = PocketJJITLocalized(@"挂载查询失败：LocalDevVPN 未连接", nil);
                self.ddiMountError = nil;
            }
            [self.tableView reloadData];
        }
        if (connected) [self refreshDDIMountState];
    }];
}
- (void)openLocalDevVPN {
    [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"localdevvpn://"] options:@{} completionHandler:^(BOOL opened) {
        if (!opened) dispatch_async(dispatch_get_main_queue(), ^{
            [UIApplication.sharedApplication openURL:[NSURL URLWithString:@"https://apps.apple.com/us/app/localdevvpn/id6755608044"] options:@{} completionHandler:nil];
        });
    }];
}
- (void)showHelp {
    NSString *message = self.showsBuiltInSetup
        ? PocketJJITLocalized(@"导入配对文件，连接 LocalDevVPN，再开启 JIT。iOS 27 起支持本机配对。", nil)
        : PocketJJITLocalized(@"从首页启动游戏时应用所选方式。", nil);
    showDialog(PocketJJITLocalized(@"JIT 帮助", nil), message);
}

- (void)showSigningDiagnostics {
    BOOL executableAllowsDebugging = getEntitlementValue(@"get-task-allow");
    NSNumber *profile = PocketJProfileAllowsDebugging();
    NSString *permission = PocketJJITLocalized(executableAllowsDebugging ? @"允许调试" : @"缺少 get-task-allow", nil);
    NSString *profilePermission;
    if (profile) {
        profilePermission = PocketJJITLocalized(profile.boolValue ? @"允许调试" : @"缺少 get-task-allow", nil);
    } else {
        profilePermission = PocketJJITLocalized([NSBundle.mainBundle URLForResource:@"embedded" withExtension:@"mobileprovision"]
            ? @"无法读取" : @"未内嵌", nil);
    }
    NSString *details = [NSString stringWithFormat:PocketJJITLocalized(@"应用签名：%@\n描述文件：%@", nil),
        permission, profilePermission];
    if (!executableAllowsDebugging) {
        details = [details stringByAppendingFormat:@"\n\n%@",
            PocketJJITLocalized(@"请使用开发证书和允许调试的描述文件重新签名。", nil)];
    }
    UIAlertController *diagnostics = [UIAlertController alertControllerWithTitle:PocketJJITLocalized(@"签名诊断", nil)
        message:details preferredStyle:UIAlertControllerStyleAlert];
    [diagnostics addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"关闭", nil)
        style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:diagnostics animated:YES completion:nil];
}

- (NSArray<NSNumber *> *)displayedSections {
    NSMutableArray *result = [@[@(PocketJJITSectionStatus), @(PocketJJITSectionMethod)] mutableCopy];
    if (self.showsBuiltInSetup) {
        [result addObjectsFromArray:@[@(PocketJJITSectionConnection), @(PocketJJITSectionDDI), @(PocketJJITSectionAction)]];
    }
    return result;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return self.displayedSections.count; }

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    switch (self.displayedSections[section].integerValue) {
        case PocketJJITSectionMethod: return StikDebugViewController.selectedJITMethod == PocketJJITMethodJailbreak ? 2 : 1;
        case PocketJJITSectionConnection: return 2;
        default: return 1;
    }
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return self.displayedSections[section].integerValue == PocketJJITSectionConnection
        ? PocketJJITLocalized(@"连接准备", nil) : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (self.displayedSections[section].integerValue != PocketJJITSectionAction) return nil;
    return self.lastStatus ?: PocketJJITLocalized(@"重启应用后需重新开启 JIT。", nil);
}

- (UITableViewCell *)diskImageCell {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    [ModernUITheme styleCell:cell destructive:NO];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.accessibilityIdentifier = @"pocketj.jit.ddi.row";

    UILabel *title = [UILabel new];
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleBody];
    title.adjustsFontForContentSizeCategory = YES;
    title.numberOfLines = 0;
    title.text = PocketJJITLocalized(@"开发者磁盘映像", nil);

    UILabel *status = [UILabel new];
    status.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    status.adjustsFontForContentSizeCategory = YES;
    status.numberOfLines = 0;
    status.textColor = UIColor.secondaryLabelColor;
    status.accessibilityIdentifier = @"pocketj.jit.ddi.status";

    UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[title, status]];
    labels.axis = UILayoutConstraintAxisVertical;
    labels.spacing = 4;
    if (self.ddiDownloading) {
        status.text = PocketJJITLocalized(@"正在下载…", nil);
        UIProgressView *bar = [[UIProgressView alloc] initWithProgressViewStyle:UIProgressViewStyleDefault];
        bar.tag = PocketJDDIProgressTag;
        bar.progress = (float)MAX(0.0, MIN(1.0, self.ddiFraction));
        bar.progressTintColor = ModernUITheme.accentColor;
        [labels addArrangedSubview:bar];
    } else if (self.ddiMounting) {
        status.text = PocketJJITLocalized(@"正在挂载开发者磁盘映像…", nil);
    } else if (self.hasMountedDDI) {
        status.text = PocketJJITLocalized(@"已挂载", nil);
        status.textColor = ModernUITheme.accentColor;
    } else {
        NSString *mountText;
        if (self.ddiMountState == PocketJDDIMountNotMounted) mountText = PocketJJITLocalized(@"未挂载", nil);
        else if (self.ddiProbing) mountText = PocketJJITLocalized(@"正在查询挂载…", nil);
        else mountText = PocketJJITLocalized(@"挂载状态未知", nil);
        NSString *cacheText = PocketJJITLocalized(PocketJDiskImageManager.sharedManager.isReady ? @"已缓存" : @"未缓存", nil);
        status.text = [NSString stringWithFormat:@"%@ · %@", mountText, cacheText];
    }

    UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage pj_symbolNamed:@"externaldrive.badge.checkmark"]];
    icon.contentMode = UIViewContentModeScaleAspectFit;
    icon.tintColor = self.hasMountedDDI ? ModernUITheme.accentColor : UIColor.secondaryLabelColor;
    UIStackView *row = [[UIStackView alloc] initWithArrangedSubviews:@[icon, labels]];
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [cell.contentView addSubview:row];
    UILayoutGuide *margins = cell.contentView.layoutMarginsGuide;
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:24],
        [icon.heightAnchor constraintEqualToConstant:24],
        [row.leadingAnchor constraintEqualToAnchor:margins.leadingAnchor],
        [row.trailingAnchor constraintEqualToAnchor:margins.trailingAnchor],
        [row.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:12],
        [row.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-12]
    ]];
    return cell;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)path {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
    [ModernUITheme styleCell:cell destructive:NO];
    cell.textLabel.numberOfLines = 1; cell.detailTextLabel.numberOfLines = 1;
    PocketJJITSection section = self.displayedSections[path.section].integerValue;
    if (section == PocketJJITSectionStatus) {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UILabel *title = [UILabel new];
        title.font = [[UIFontMetrics metricsForTextStyle:UIFontTextStyleTitle2]
            scaledFontForFont:[UIFont systemFontOfSize:23 weight:UIFontWeightSemibold]];
        title.adjustsFontForContentSizeCategory = YES; title.numberOfLines = 0;
        title.text = self.jitEnabled ? PocketJJITLocalized(@"JIT 已开启", nil) : PocketJJITLocalized(@"JIT 未开启", nil);
        UILabel *detail = [UILabel new]; detail.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        detail.adjustsFontForContentSizeCategory = YES; detail.textColor = UIColor.secondaryLabelColor; detail.numberOfLines = 0;
        NSString *signingIssue = StikDebugViewController.selectedJITMethod == PocketJJITMethodJailbreak
            ? nil : StikDebugViewController.signingPreflightIssue;
        if (self.jitEnabled) detail.text = PocketJJITLocalized(@"可以启动游戏", nil);
        else if (signingIssue.length) detail.text = PocketJJITLocalized(@"签名缺少 get-task-allow", nil);
        else if (!self.showsBuiltInSetup) detail.hidden = YES;
        else if (!StikDebugEngine.sharedEngine.hasPairingFile) detail.text = PocketJJITLocalized(@"缺少配对文件", nil);
        else if (!self.vpnHasResult) detail.text = PocketJJITLocalized(@"正在检查连接…", nil);
        else detail.text = PocketJJITLocalized(self.vpnConnected ? @"连接就绪" : @"LocalDevVPN 未连接", nil);
        UIStackView *labels = [[UIStackView alloc] initWithArrangedSubviews:@[title, detail]];
        labels.axis = UILayoutConstraintAxisVertical; labels.spacing = 5;
        UIImageView *icon = [[UIImageView alloc] initWithImage:[UIImage pj_symbolNamed:self.jitEnabled ? @"checkmark.circle.fill" : @"bolt.fill"]];
        icon.tintColor = ModernUITheme.accentColor; icon.contentMode = UIViewContentModeScaleAspectFit;
        UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[icon, labels]];
        stack.alignment = UIStackViewAlignmentCenter; stack.spacing = 16; stack.translatesAutoresizingMaskIntoConstraints = NO;
        [cell.contentView addSubview:stack];
        [NSLayoutConstraint activateConstraints:@[
            [icon.widthAnchor constraintEqualToConstant:34], [icon.heightAnchor constraintEqualToConstant:38],
            [stack.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor constant:20],
            [stack.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor constant:-20],
            [stack.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:24],
            [stack.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-24]]];
    } else if (section == PocketJJITSectionConnection) {
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        if (path.row == 0) {
            BOOL paired = StikDebugEngine.sharedEngine.hasPairingFile;
            cell.textLabel.text = PocketJJITLocalized(@"配对文件", nil);
            BOOL stored = StikDebugEngine.sharedEngine.hasStoredPairingFile;
            cell.detailTextLabel.text = PocketJJITLocalized(paired ? @"已就绪" : (stored ? @"无效" : @"未配置"), nil);
            cell.detailTextLabel.textColor = paired ? ModernUITheme.accentColor : UIColor.secondaryLabelColor;
            cell.imageView.image = [UIImage pj_symbolNamed:@"doc.badge.gearshape"];
        } else {
            cell.textLabel.text = @"LocalDevVPN";
            cell.detailTextLabel.text = !self.vpnHasResult ? PocketJJITLocalized(@"正在检测…", nil)
                : PocketJJITLocalized(self.vpnConnected ? @"已连接" : @"未连接", nil);
            cell.detailTextLabel.textColor = self.vpnHasResult && self.vpnConnected ? ModernUITheme.accentColor : UIColor.secondaryLabelColor;
            cell.imageView.image = [UIImage pj_symbolNamed:@"network.badge.shield.half.filled"];
        }
    } else if (section == PocketJJITSectionMethod && path.row == 0) {
        cell.textLabel.text = PocketJJITLocalized(@"JIT 启动方式", nil);
        cell.detailTextLabel.text = [self jitMethodTitle];
        cell.detailTextLabel.textColor = ModernUITheme.accentColor;
        cell.imageView.image = [UIImage pj_symbolNamed:@"bolt.badge.clock"];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if (section == PocketJJITSectionMethod) {
        cell.textLabel.text = PocketJJITLocalized(@"跳过 JIT 检查", nil);
        cell.detailTextLabel.text = getPrefBool(@"debug.debug_skip_wait_jit")
            ? PocketJJITLocalized(@"已开启", nil) : PocketJJITLocalized(@"关闭", nil);
        cell.detailTextLabel.textColor = UIColor.secondaryLabelColor;
        cell.imageView.image = [UIImage pj_symbolNamed:@"ant"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        UISwitch *toggle = [UISwitch new];
        toggle.on = getPrefBool(@"debug.debug_skip_wait_jit");
        [toggle addTarget:self action:@selector(jailbreakModeChanged:)
         forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
    } else if (section == PocketJJITSectionDDI) {
        return [self diskImageCell];
    } else {
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.backgroundColor = UIColor.clearColor;
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        PocketJJITSetupState state = StikDebugViewController.setupState;
        NSString *title = self.enabling ? PocketJJITLocalized(@"正在开启 JIT…", nil)
            : PocketJJITLocalized(state == PocketJJITSetupStateEnabled ? @"JIT 已开启" : @"开启 JIT", nil);
        if (@available(iOS 15.0, *)) {
            UIButtonConfiguration *config = [ModernUITheme primaryButtonConfigurationWithTitle:title image:nil];
            config.baseBackgroundColor = ModernUITheme.accentColor;
            config.showsActivityIndicator = self.enabling; button.configuration = config;
        } else {
            [button setTitle:title forState:UIControlStateNormal]; button.backgroundColor = ModernUITheme.accentColor;
            [button setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
            [ModernUITheme styleContinuousButton:button cornerRadius:18];
        }
        button.enabled = !self.enabling && !self.ddiProbing && !self.ddiMounting && state == PocketJJITSetupStateReady;
        [button addTarget:self action:@selector(enableJIT) forControlEvents:UIControlEventTouchUpInside];
        button.translatesAutoresizingMaskIntoConstraints = NO; [cell.contentView addSubview:button];
        [NSLayoutConstraint activateConstraints:@[
            [button.leadingAnchor constraintEqualToAnchor:cell.contentView.leadingAnchor],
            [button.trailingAnchor constraintEqualToAnchor:cell.contentView.trailingAnchor],
            [button.topAnchor constraintEqualToAnchor:cell.contentView.topAnchor constant:8],
            [button.bottomAnchor constraintEqualToAnchor:cell.contentView.bottomAnchor constant:-8],
            [button.heightAnchor constraintGreaterThanOrEqualToConstant:56]]];
    }
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)path {
    [tableView deselectRowAtIndexPath:path animated:YES];
    PocketJJITSection section = self.displayedSections[path.section].integerValue;
    if (section == PocketJJITSectionDDI) { [self showDDIMenu]; return; }
    if (section == PocketJJITSectionMethod && path.row == 0) { [self showJITMethodMenu]; return; }
    if (section != PocketJJITSectionConnection) return;
    if (path.row == 0) [self.navigationController pushViewController:[PocketJPairingFileViewController new] animated:YES];
    else [self openLocalDevVPN];
}

#pragma mark - Developer Disk Image

- (void)refreshDDIMountState {
    if (!self.visible || !self.showsBuiltInSetup || !self.vpnConnected || self.ddiSystemMounted ||
        self.enabling || self.ddiProbing || self.ddiDownloading || self.ddiMounting ||
        NSProcessInfo.processInfo.systemUptime < self.nextDDIProbe) return;

    NSData *pairingData = [StikDebugEngine.sharedEngine validatedPairingData:NULL];
    if (!pairingData.length) {
        self.ddiMountState = PocketJDDIMountUnknown;
        self.ddiMountDetail = PocketJJITLocalized(@"挂载查询失败：缺少配对文件", nil);
        self.nextDDIProbe = NSProcessInfo.processInfo.systemUptime + 10;
        [self.tableView reloadData];
        return;
    }

    Class<PocketJJITCoordinatorAPI> coordinator = [StikDebugViewController embeddedCoordinator];
    if (![coordinator respondsToSelector:@selector(probeDDIWithPairingData:completion:)]) {
        self.ddiMountState = PocketJDDIMountUnknown;
        self.ddiMountDetail = PocketJJITLocalized(@"挂载查询失败", nil);
        self.nextDDIProbe = NSProcessInfo.processInfo.systemUptime + 10;
        [self.tableView reloadData];
        return;
    }
    self.ddiProbing = YES;
    [self.tableView reloadData];
    NSUInteger generation = self.probeGeneration;
    __weak typeof(self) weakSelf = self;
    [coordinator probeDDIWithPairingData:pairingData completion:^(NSInteger state, NSString *detail) {
        typeof(self) self = weakSelf;
        if (!self) return;
        self.ddiProbing = NO;
        if (!self.visible || generation != self.probeGeneration || !self.showsBuiltInSetup) return;
        self.ddiMountState = state;
        self.ddiMountDetail = detail.length ? PocketJJITLocalized(@"挂载查询失败", nil) : nil;
        self.ddiMountError = detail.length ? detail : nil;
        if (detail.length) NSLog(@"[PocketJJIT] DDI probe: %@", detail);
        self.nextDDIProbe = NSProcessInfo.processInfo.systemUptime + (state == PocketJDDIMountMounted ? 30 : 10);
        [self.tableView reloadData];
    }];
}

- (void)showDDIMenu {
    PocketJDiskImageManager *manager = PocketJDiskImageManager.sharedManager;
    if (self.ddiMounting || self.enabling) {
        showDialog(PocketJJITLocalized(@"开发者磁盘映像", nil), PocketJJITLocalized(@"正在准备 JIT，请稍候。", nil));
        return;
    }
    if (self.ddiDownloading) {
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:PocketJJITLocalized(@"开发者磁盘映像", nil)
            message:self.ddiDetail preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"取消下载", nil)
            style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            self.ddiCancelled = YES;
            [manager cancel];
        }]];
        [alert addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"关闭", nil) style:UIAlertActionStyleCancel handler:nil]];
        [self presentViewController:alert animated:YES completion:nil];
        return;
    }
    NSString *title = PocketJJITLocalized(@"开发者磁盘映像", nil);
    NSString *cache = PocketJJITLocalized(manager.isReady ? @"已缓存" : @"未缓存", nil);
    NSString *stateText = [NSString stringWithFormat:@"%@\n%@",
        [NSString stringWithFormat:PocketJJITLocalized(@"本地缓存：%@", nil), cache],
        manager.preferredSourceDescription];
    if (self.hasMountedDDI) {
        stateText = [NSString stringWithFormat:@"%@\n%@", PocketJJITLocalized(@"系统已挂载映像。", nil), stateText];
    }
    if (!self.hasMountedDDI && self.ddiMountDetail.length) {
        stateText = [stateText stringByAppendingFormat:@"\n%@", self.ddiMountDetail];
    }
    if (!self.hasMountedDDI && self.ddiMountError.length) {
        stateText = [stateText stringByAppendingFormat:@"\n\n%@", self.ddiMountError];
    }
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:title
        message:stateText preferredStyle:UIAlertControllerStyleActionSheet];
    if (manager.isReady && !self.hasMountedDDI) {
        UIAlertAction *mount = [UIAlertAction actionWithTitle:PocketJJITLocalized(@"挂载映像", nil)
            style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) { [self mountCachedDDI]; }];
        mount.enabled = !self.ddiProbing && !self.ddiMounting && !self.enabling;
        [sheet addAction:mount];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:manager.isReady
            ? PocketJJITLocalized(@"重新下载", nil) : PocketJJITLocalized(@"下载", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [self startDDIDownloadReplacingCache:manager.isReady]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"重新测速下载源", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [self reprobeDDISources]; }]];
    [sheet addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"从文件夹导入", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [self pickDDIDirectory]; }]];
    if (manager.isReady) {
        [sheet addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"清除缓存", nil)
            style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
            [manager clearCache];
            [self.tableView reloadData];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.tableView;
    sheet.popoverPresentationController.sourceRect = self.tableView.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)mountCachedDDI {
    if (self.ddiProbing || self.ddiMounting || self.enabling) return;
    if (!self.vpnConnected) {
        showDialog(PocketJJITLocalized(@"无法挂载映像", nil), PocketJJITLocalized(@"请先连接 LocalDevVPN。", nil));
        return;
    }
    NSError *error = nil;
    NSData *pairing = [StikDebugEngine.sharedEngine validatedPairingData:&error];
    if (!pairing.length) {
        showDialog(PocketJJITLocalized(@"无法挂载映像", nil), error.localizedDescription ?: PocketJJITLocalized(@"请先导入本机配对文件。", nil));
        return;
    }
    Class<PocketJJITCoordinatorAPI> coordinator = [StikDebugViewController embeddedCoordinator];
    if (![coordinator respondsToSelector:@selector(mountDDIWithPairingData:directory:completion:)]) {
        showDialog(PocketJJITLocalized(@"无法挂载映像", nil), PocketJJITLocalized(@"内置 JIT Helper 未就绪。", nil));
        return;
    }
    self.ddiMounting = YES;
    self.ddiMountDetail = PocketJJITLocalized(@"正在挂载开发者磁盘映像…", nil);
    self.ddiMountError = nil;
    [self.tableView reloadData];
    [coordinator mountDDIWithPairingData:pairing directory:PocketJDiskImageManager.sharedManager.cacheDirectory
        completion:^(BOOL success, NSString *message) {
        dispatch_async(dispatch_get_main_queue(), ^{
            self.ddiMounting = NO;
            self.ddiMountState = success ? PocketJDDIMountMounted : PocketJDDIMountUnknown;
            self.ddiMountDetail = nil;
            self.ddiMountError = success ? nil : message;
            self.nextDDIProbe = 0;
            [self.tableView reloadData];
            if (!success) showDialog(PocketJJITLocalized(@"无法挂载映像", nil), message);
        });
    }];
}

- (void)reprobeDDISources {
    PocketJDiskImageManager *manager = PocketJDiskImageManager.sharedManager;
    self.lastStatus = PocketJJITLocalized(@"正在测试下载源…", nil);
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [manager probeSourcesWithCompletion:^(NSArray<NSURL *> *ranked) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            self.lastStatus = ranked.count
                ? [NSString stringWithFormat:PocketJJITLocalized(@"下载源已更新：%@", nil),
                   ranked.firstObject.host ?: @""]
                : PocketJJITLocalized(@"下载源不可用。请检查网络或离线导入。", nil);
            [self.tableView reloadData];
        });
    }];
}

- (void)startDDIDownloadReplacingCache:(BOOL)replaceCache {
    if (self.ddiDownloading) return;
    PocketJDiskImageManager *manager = PocketJDiskImageManager.sharedManager;
    self.ddiDownloading = YES;
    self.ddiCancelled = NO;
    self.ddiFraction = 0;
    self.ddiDetail = PocketJJITLocalized(@"正在准备映像…", nil);
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [manager downloadReplacingCache:replaceCache progress:^(double fraction, long long written, long long expected, NSString *detail) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || self.ddiCancelled) return;
            if (fraction >= 0) self.ddiFraction = fraction;
            self.ddiDetail = detail;
            [self updateDDIProgressRow];
        });
    } completion:^(BOOL success, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self) return;
            BOOL cancelled = self.ddiCancelled;
            self.ddiDownloading = NO;
            self.ddiCancelled = NO;
            self.ddiDetail = nil;
            self.ddiFraction = 0;
            [self.tableView reloadData];
            if (!success && !cancelled) {
                showDialog(PocketJJITLocalized(@"无法准备开发者磁盘映像", nil),
                    error.localizedDescription ?: PocketJJITLocalized(@"映像下载失败。请重试或离线导入。", nil));
            } else if (success && self.visible && self.showsBuiltInSetup && self.vpnConnected &&
                       !self.hasMountedDDI && !self.ddiProbing && !self.enabling) {
                [self mountCachedDDI];
            }
        });
    }];
}

- (void)updateDDIProgressRow {
    NSUInteger section = [self.displayedSections indexOfObject:@(PocketJJITSectionDDI)];
    if (section == NSNotFound) return;
    NSIndexPath *path = [NSIndexPath indexPathForRow:0 inSection:section];
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:path];
    if (!cell) return;
    UIProgressView *progress = (UIProgressView *)[cell.contentView viewWithTag:PocketJDDIProgressTag];
    [progress setProgress:(float)MAX(0.0, MIN(1.0, self.ddiFraction)) animated:YES];
}

- (void)pickDDIDirectory {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeFolder] asCopy:NO];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
    didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *directory = urls.firstObject;
    if (!directory) return;
    BOOL scoped = [directory startAccessingSecurityScopedResource];
    NSError *error = nil;
    BOOL imported = [PocketJDiskImageManager.sharedManager importFromDirectory:directory error:&error];
    if (scoped) [directory stopAccessingSecurityScopedResource];
    [self.tableView reloadData];
    if (!imported) {
        showDialog(PocketJJITLocalized(@"无法导入开发者磁盘映像", nil),
            error.localizedDescription ?: PocketJJITLocalized(@"请选择完整的映像文件夹。", nil));
    }
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {}
#pragma mark - JIT method

- (NSString *)jitMethodTitle {
    switch (StikDebugViewController.selectedJITMethod) {
        case PocketJJITMethodBuiltIn: return PocketJJITLocalized(@"内置 Helper", nil);
        case PocketJJITMethodExternal: return PocketJJITLocalized(@"外部 StikDebug", nil);
        case PocketJJITMethodJailbreak: return PocketJJITLocalized(@"越狱模式", nil);
        case PocketJJITMethodAutomatic: return PocketJJITLocalized(@"自动", nil);
    }
    return PocketJJITLocalized(@"自动", nil);
}

- (void)showJITMethodMenu {
    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:PocketJJITLocalized(@"JIT 启动方式", nil)
        message:PocketJJITLocalized(@"自动模式优先使用内置 Helper。缺少本机配对时尝试 StikDebug。", nil)
        preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray<NSString *> *values = @[@"auto", @"builtin", @"external", @"jailbreak"];
    NSArray<NSString *> *titles = @[PocketJJITLocalized(@"自动", nil), PocketJJITLocalized(@"内置 Helper", nil),
        PocketJJITLocalized(@"外部 StikDebug", nil), PocketJJITLocalized(@"越狱模式", nil)];
    for (NSUInteger index = 0; index < values.count; index++) {
        UIAlertAction *action = [UIAlertAction actionWithTitle:titles[index]
            style:UIAlertActionStyleDefault handler:^(__unused UIAlertAction *action) {
                [NSUserDefaults.standardUserDefaults setObject:values[index] forKey:@"pocketj.jit.method"];
                self.lastStatus = nil;
                self.displayedMethod = StikDebugViewController.resolvedJITMethod;
                [self.tableView reloadData];
                [self startStatusPolling];
            }];
        if (index == PocketJJITMethodBuiltIn) action.enabled = StikDebugViewController.canUseBuiltInJIT;
        if (index == PocketJJITMethodExternal &&
            ![NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){17, 4, 0}]) {
            action.enabled = NO;
        }
        [sheet addAction:action];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"取消", nil)
        style:UIAlertActionStyleCancel handler:nil]];
    sheet.popoverPresentationController.sourceView = self.tableView;
    sheet.popoverPresentationController.sourceRect = self.tableView.bounds;
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)jailbreakModeChanged:(UISwitch *)toggle {
    if (!toggle.isOn) {
        setPrefBool(@"debug.debug_skip_wait_jit", NO);
        [self.tableView reloadData];
        return;
    }
    // Turning it on always goes through the explanation: on jailbroken devices
    // the debugger check fails, and users must not read this as "launch without
    // JIT".
    toggle.on = NO;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:PocketJJITLocalized(@"越狱模式", nil)
        message:PocketJJITLocalized(@"跳过检查会直接启动游戏。JIT 不可用时，游戏可能退出。", nil)
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"取消", nil)
        style:UIAlertActionStyleCancel handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"确定", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        setPrefBool(@"debug.debug_skip_wait_jit", YES);
        [self.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

+ (void)waitForExternalJITFrom:(UIViewController *)presenter
                          url:(NSURL *)url
                   missingApp:(NSString *)missingApp
                   completion:(void (^)(BOOL, NSString *))completion {
    UIApplication *app = UIApplication.sharedApplication;
    [app openURL:url options:@{} completionHandler:^(BOOL opened) {
        if (!opened) {
            completion(NO, missingApp);
            return;
        }
        UIAlertController *alert = [UIAlertController
            alertControllerWithTitle:PocketJJITLocalized(@"正在等待 JIT…", nil)
            message:PocketJJITLocalized(@"启用 JIT 后返回 PocketJ。", nil)
            preferredStyle:UIAlertControllerStyleAlert];
        __block NSTimer *timer = nil;
        __block BOOL finished = NO;
        __weak UIAlertController *weakAlert = alert;
        void (^finish)(BOOL, NSString *) = ^(BOOL success, NSString *message) {
            if (finished) return;
            finished = YES;
            [timer invalidate];
            timer = nil;
            UIAlertController *currentAlert = weakAlert;
            if (currentAlert.presentingViewController && message != nil) {
                [currentAlert dismissViewControllerAnimated:YES completion:^{ completion(success, message); }];
            } else {
                completion(success, message);
            }
        };
        [alert addAction:[UIAlertAction actionWithTitle:PocketJJITLocalized(@"取消", nil) style:UIAlertActionStyleCancel
            handler:^(__unused UIAlertAction *action) { finish(NO, nil); }]];
        NSTimeInterval deadline = NSProcessInfo.processInfo.systemUptime + 90;
        timer = [NSTimer timerWithTimeInterval:0.2 repeats:YES block:^(__unused NSTimer *tick) {
            if (app.applicationState != UIApplicationStateActive) return;
            if (isJITEnabled(YES)) {
                finish(YES, @"");
            } else if (NSProcessInfo.processInfo.systemUptime >= deadline) {
                finish(NO, PocketJJITLocalized(@"等待 JIT 超时。请检查调试工具的配对和连接。", nil));
            } else if (!alert.presentingViewController && !presenter.presentedViewController && presenter.viewIfLoaded.window) {
                [presenter presentViewController:alert animated:YES completion:nil];
            }
        }];
        [NSRunLoop.mainRunLoop addTimer:timer forMode:NSRunLoopCommonModes];
    }];
}

+ (void)requestJITFrom:(UIViewController *)presenter
           completion:(void (^)(BOOL, NSString *))completion {
    PocketJJITMethod method = self.resolvedJITMethod;
    if (isJITEnabled(method == PocketJJITMethodJailbreak)) {
        completion(YES, @"");
        return;
    }
    if (method == PocketJJITMethodJailbreak) {
        completion(NO, PocketJJITLocalized(@"JIT 不可用。请在越狱环境中启用 JIT。", nil));
        return;
    }
    NSString *signingIssue = self.signingPreflightIssue;
    if (signingIssue) {
        completion(NO, signingIssue);
        return;
    }
    if (method == PocketJJITMethodBuiltIn) {
        if (!self.canUseBuiltInJIT) {
            completion(NO, PocketJJITLocalized(@"内置 Helper 不可用。请选择其他启动方式。", nil));
            return;
        }
        [self enableEmbeddedJITWithCompletion:^(BOOL success, NSString *message) {
            completion(success, success ? message : [self userFacingErrorMessage:message]);
        }];
        return;
    }

    NSURLComponents *components = [NSURLComponents new];
    components.host = @"enable-jit";
    NSString *bundleID = NSBundle.mainBundle.bundleIdentifier;
    NSString *pid = [NSString stringWithFormat:@"%d", getpid()];
    NSString *missingApp = PocketJJITLocalized(@"无法打开 StikDebug。请确认已安装。", nil);
    if (method == PocketJJITMethodAutomatic && getEntitlementValue(@"jb.pmap_cs.custom_trust")) {
        components.scheme = @"apple-magnifier";
        components.queryItems = @[[NSURLQueryItem queryItemWithName:@"bundle-id" value:bundleID]];
        missingApp = PocketJJITLocalized(@"无法打开 TrollStore 的 JIT 服务。", nil);
    } else if (method == PocketJJITMethodAutomatic &&
        ![NSProcessInfo.processInfo isOperatingSystemAtLeastVersion:(NSOperatingSystemVersion){17, 4, 0}]) {
        components.scheme = @"sidestore";
        components.host = @"sidejit-enable";
        components.queryItems = @[[NSURLQueryItem queryItemWithName:@"pid" value:pid]];
        missingApp = PocketJJITLocalized(@"无法打开 SideStore 的 JIT 服务。", nil);
    } else {
        if (!bundleID.length) {
            completion(NO, PocketJJITLocalized(@"无法识别应用的 Bundle ID。", nil));
            return;
        }
        UIApplication *app = UIApplication.sharedApplication;
        components.scheme = [app canOpenURL:[NSURL URLWithString:@"stikjit://enable-jit"]] &&
            ![app canOpenURL:[NSURL URLWithString:@"stikdebug://enable-jit"]] ? @"stikjit" : @"stikdebug";
        NSMutableArray *items = [@[[NSURLQueryItem queryItemWithName:@"bundle-id" value:bundleID],
            [NSURLQueryItem queryItemWithName:@"pid" value:pid]] mutableCopy];
        if (DeviceHasJITFlags(JIT_FLAG_FORCE_MIRRORED | JIT_FLAG_HAS_TXM)) {
            if ([components.scheme isEqualToString:@"stikdebug"]) {
                [items addObject:[NSURLQueryItem queryItemWithName:@"script-name" value:@"universal.js"]];
            } else {
                NSURL *scriptURL = [NSBundle.mainBundle URLForResource:@"UniversalJIT26" withExtension:@"js"];
                NSData *script = scriptURL ? [NSData dataWithContentsOfURL:scriptURL] : nil;
                if (!script.length) {
                    completion(NO, PocketJJITLocalized(@"缺少 JIT 脚本。", nil));
                    return;
                }
                [items addObject:[NSURLQueryItem queryItemWithName:@"script-name" value:@"UniversalJIT26.js"]];
                [items addObject:[NSURLQueryItem queryItemWithName:@"script-data" value:[script base64EncodedStringWithOptions:0]]];
            }
        }
        components.queryItems = items;
    }
    NSURL *url = components.URL;
    if (!url) {
        completion(NO, missingApp);
        return;
    }
    [self waitForExternalJITFrom:presenter url:url missingApp:missingApp completion:^(BOOL success, NSString *message) {
        if (success && ([url.scheme isEqualToString:@"stikdebug"] || [url.scheme isEqualToString:@"stikjit"])) {
            [NSUserDefaults.standardUserDefaults setObject:NSDate.date forKey:@"pocketj.jit.externalLastSuccess"];
        }
        completion(success, message);
    }];
}

- (void)enableJIT {
    if (self.enabling || self.ddiProbing || self.ddiMounting || self.jitEnabled) return;
    self.enabling = YES;
    self.lastStatus = nil;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [StikDebugViewController requestJITFrom:self completion:^(BOOL success, NSString *message) {
        typeof(self) self = weakSelf;
        if (!self) return;
        self.enabling = NO;
        self.jitEnabled = isJITEnabled(YES);
        [self.tableView reloadData];
        if (!success && message.length) showDialog(PocketJJITLocalized(@"无法开启 JIT", nil), message);
        [self refreshDDIMountState];
    }];
}

+ (NSString *)userFacingErrorMessage:(NSString *)message {
    NSString *result = message.length ? message : PocketJJITLocalized(@"未知错误", nil);
    NSString *lowercase = result.lowercaseString;
    if ([lowercase containsString:@"xpcricherror"] || [lowercase containsString:@"xpc session"]) {
        NSString *hint = self.signingPreflightIssue ?: PocketJJITLocalized(@"Helper 通信中断。签名允许调试，请根据错误阶段检查 Helper 或映像传输。", nil);
        return [result stringByAppendingFormat:@"\n\n%@", hint];
    }
    BOOL pairingError =
        [lowercase containsString:@"pairing file"] ||
        [lowercase containsString:@"pairingfile"] ||
        [lowercase containsString:@"public key"] ||
        [lowercase containsString:@"public_key"] ||
        [lowercase containsString:@"private key"] ||
        [lowercase containsString:@"invalid plist"] ||
        [lowercase containsString:@"failed to read pairing"];
    if (pairingError) {
        return [result stringByAppendingFormat:@"\n\n%@",
            PocketJJITLocalized(@"配对文件无效。请重新生成并导入。", nil)];
    }

    if ([lowercase containsString:@"extension registration"] ||
        [lowercase containsString:@"failed to add observer"] ||
        [lowercase containsString:@"did not register"]) {
        return [result stringByAppendingFormat:@"\n\n%@",
            PocketJJITLocalized(@"Helper 扩展未注册。请检查侧载配置，或改用 StikDebug。", nil)];
    }

    if ([lowercase containsString:@"ddi download"] &&
        ([lowercase containsString:@"timed out"] || [lowercase containsString:@"-1001"])) {
        return [result stringByAppendingFormat:@"\n\n%@",
            PocketJJITLocalized(@"映像下载超时。请重试或离线导入。", nil)];
    }

    if ([lowercase containsString:@"connection reset by peer"] &&
        ![lowercase containsString:@"ddi download"]) {
        return [result stringByAppendingFormat:@"\n\n%@",
            PocketJJITLocalized(@"调试连接已重置。请检查 LocalDevVPN 和其他 VPN。", nil)];
    }

    BOOL connectionError =
        [lowercase containsString:@"timed out connecting"] ||
        [lowercase containsString:@"connection refused"] ||
        [lowercase containsString:@"network is unreachable"] ||
        [lowercase containsString:@"no route to host"] ||
        [lowercase containsString:@"could not connect to 10.7.0.1"];
    if (connectionError) {
        return [result stringByAppendingFormat:@"\n\n%@",
            PocketJJITLocalized(@"请连接 LocalDevVPN 后重试。", nil)];
    }
    return result;
}

@end
