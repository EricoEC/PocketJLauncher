#include "PocketJEnvironment.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "authenticator/BaseAuthenticator.h"
#import "AFNetworking.h"
#import "ALTServerConnection.h"
#import "CustomControlsViewController.h"
#import "DownloadProgressViewController.h"
#import "JavaGUIViewController.h"
#import "JavaLauncher.h"
#import "LauncherMenuViewController.h"
#import "LauncherNavigationController.h"
#import "PocketJInstanceLayout.h"
#import "ModernLaunchViewController.h"
#import "PocketJInstanceVerifier.h"
#import "PocketJSharedResources.h"
#import "PocketJDownloadManager.h"
#import "PocketJSourceRegistry.h"
#import "installer/modpack/ModpackUtils.h"
#import "UnzipKit.h"
#import "LauncherPreferences.h"
#import "installer/FabricUtils.h"
#import "installer/PJLoaderDependencies.h"
#import "installer/PJLoaderInstallCoordinator.h"
#import "installer/PJLoaderProgressViewController.h"
#import "installer/modpack/ModpackAPI.h"
#import "installer/modpack/ModrinthAPI.h"
#import "installer/modpack/CurseForgeAPI.h"
#import "MinecraftResourceDownloadTask.h"
#import "MinecraftResourceUtils.h"
#import "Core/PJLaunchCoordinator.h"
#import "Core/PJDownloadActivity.h"
#import "Core/PJInstanceManager.h"
#import "Core/PJResourceAudit.h"
#import "PickTextField.h"
#import "PLPickerView.h"
#import "PLProfiles.h"
#import "stikdebug/StikDebugEngine.h"
#import "stikdebug/StikDebugViewController.h"
#import "ModernRootTabBarController.h"
#import "UIKit+AFNetworking.h"
#import "UIKit+hook.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

#import <objc/runtime.h>
#include <sys/time.h>

#define AUTORESIZE_MASKS UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleLeftMargin | UIViewAutoresizingFlexibleRightMargin

static void *ProgressObserverContext = &ProgressObserverContext;

NSNotificationName const LauncherTaskStateDidChangeNotification =
    @"LauncherTaskStateDidChangeNotification";
static NSString *const LauncherInterruptedDownloadKey =
    @"LauncherInterruptedDownloadIdentifier";
static NSString *const LauncherVerifiedCompleteKey =
    @"LauncherVerifiedCompleteIdentifier";
static NSString *const LauncherDownloadStateMigrationKey =
    @"LauncherDownloadStateMigrationV3";
static NSString *const LauncherInterruptedDownloadsKey =
    @"LauncherInterruptedDownloadIdentifiers";
static NSString *const LauncherVerifiedCompletesKey =
    @"LauncherVerifiedCompleteIdentifiers";

@interface LauncherNavigationController () <UIDocumentPickerDelegate, UIPickerViewDataSource, PLPickerViewDelegate, UIPopoverPresentationControllerDelegate> {
}

@property(nonatomic) MinecraftResourceDownloadTask* task;
@property(nonatomic) UINavigationController* progressVC;
@property(nonatomic) NSArray* globalToolbarItems;
@property(nonatomic) PLPickerView* versionPickerView;
@property(nonatomic) PickTextField* versionTextField;
@property(nonatomic) UIButton* buttonInstall;
@property(nonatomic) UIBarButtonItem* buttonInstallItem;
@property(nonatomic) int profileSelectedAt;
@property(nonatomic) BOOL currentTaskPaused;
@property(nonatomic) BOOL auditBusy;
@property(nonatomic,copy) dispatch_block_t foregroundContinuation;
@property(nonatomic) PJDownloadActivity *downloadActivity;
@property(nonatomic) BOOL activeTaskRequiresDownload;
@property(nonatomic, copy) NSString *activeDownloadIdentifier;
@property(nonatomic, strong) PJLoaderInstallCoordinator *loaderJob;
@property(nonatomic) double dependencyProgress;
@property(nonatomic) BOOL preparedMappings;
@property(nonatomic, strong) PJDownloadRequest *loaderInstallTask;
@property(nonatomic, strong) NSMutableSet<PJDownloadRequest *> *loaderDependencyRequests;
@property(nonatomic, weak) UIDocumentPickerViewController *manualPicker;
@property(nonatomic, copy) NSString *manualIdentity;
@property(nonatomic) BOOL jitEnabling;
@property(nonatomic) BOOL jitReadyFeedback;
@property(nonatomic) BOOL deferGameLaunchAfterJITEnable;
@property(nonatomic, copy) NSString *launchTaskPhase;
@property(nonatomic) BOOL downloadPlanResolved;
@property(nonatomic) NSTimeInterval sampleTime;
@property(nonatomic) NSTimeInterval lastProgressPaint;
@property(nonatomic) NSInteger sampleBytes;

@end

@implementation LauncherNavigationController

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    if (!self.presentedViewController) [self resumeLoaderInstallation];
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    UIInterfaceOrientationMask childMask =
        self.topViewController.supportedInterfaceOrientations;
    return childMask ?: (UIInterfaceOrientationMaskPortrait |
        UIInterfaceOrientationMaskLandscapeLeft |
        UIInterfaceOrientationMaskLandscapeRight);
}

- (void)postTaskActive:(BOOL)active {
    double fraction = self.task ? self.task.progress.fractionCompleted : (self.loaderInstallTask ? self.dependencyProgress : 0.0);
    if (self.jitReadyFeedback) fraction = 1.0;
    if (!active || self.currentTaskPaused) {
        [self.downloadActivity finish:NO];
        self.downloadActivity = nil;
    } else if (self.task || self.loaderInstallTask) {
        if (!self.downloadActivity) {
            self.downloadActivity = [PJDownloadActivity new];
            __weak typeof(self) owner = self;
            __weak PJDownloadActivity *session = self.downloadActivity;
            NSString *title = self.loaderInstallTask ? localize(@"下载加载器组件",nil) :
                (self.task.installingPackage ? localize(@"下载整合包",nil) : localize(@"准备游戏资源",nil));
            [self.downloadActivity beginWithTitle:title expired:^{
                if (session && owner.downloadActivity == session) [owner cancelCurrentLaunchTask];
            }];
        }
        fraction = MAX(0, MIN(.99, fraction));
        [self.downloadActivity updateFraction:fraction];
    }
    [NSNotificationCenter.defaultCenter
        postNotificationName:LauncherTaskStateDidChangeNotification
                      object:self
                    userInfo:@{
                        @"active": @(active),
                        @"paused": @(self.currentTaskPaused),
                        @"downloading": @(self.activeTaskRequiresDownload),
                        @"loaderTransfer": @(self.loaderInstallTask != nil),
                        @"loaderInstalling": @(self.loaderInstallTask != nil || (self.loaderJob && !self.task)),
                        @"jitEnabling": @(self.jitEnabling),
                        @"jitReady": @(self.jitReadyFeedback),
                        @"fraction": @(MAX(0.0, MIN(fraction, 1.0))),
                        @"phase": self.launchTaskPhase ?: @""
                    }];
}

- (NSString *)phaseForDownloadTask:(MinecraftResourceDownloadTask *)task percent:(NSInteger)percent {
    NSArray *files = nil, *progresses = nil;
    [task snapshotFileList:&files progressList:&progresses];
    NSString *activeFile = nil;
    PJDownloadSourceInfo *source = nil;
    for (NSUInteger index = 0; index < MIN(files.count, progresses.count); index++) {
        NSProgress *fileProgress = progresses[index];
        if (fileProgress.finished) continue;
        activeFile = files[index];
        source = [task sourceForFileName:activeFile];
        break;
    }
    NSString *phase = localize(@"正在下载 Minecraft", nil);
    NSString *lower = activeFile.lowercaseString ?: @"";
    if (task.installingPackage) {
        phase = [lower hasSuffix:@".zip"] ? localize(@"正在下载整合包", nil) : localize(@"正在处理整合包依赖", nil);
    } else if ([lower containsString:@"/assets/"] || [lower containsString:@"\\assets\\"]) {
        phase = localize(@"正在下载资源文件", nil);
    } else if ([lower containsString:@"/libraries/"] || [lower containsString:@"\\libraries\\"]) {
        phase = localize(@"正在下载依赖库", nil);
    } else if ([lower hasSuffix:@".json"]) {
        phase = localize(@"正在下载版本信息", nil);
    } else if ([lower hasSuffix:@".jar"]) {
        phase = localize(@"正在下载游戏客户端", nil);
    }
    NSString *badge = [DownloadProgressViewController sourceBadgeTextForInfo:source];
    if (badge.length) phase = [NSString stringWithFormat:@"%@ · %@", phase, badge];
    return [NSString stringWithFormat:localize(@"%@ · %ld%%", nil), phase, (long)percent];
}

- (void)showJITReadyFeedbackThen:(dispatch_block_t)completion {
    self.deferGameLaunchAfterJITEnable = NO;
    self.jitReadyFeedback = YES;
    self.jitEnabling = YES;
    self.launchTaskPhase = localize(@"JIT 已开启，可继续游戏", nil);
    [self postTaskActive:YES];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
        (int64_t)(1.0 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        self.jitReadyFeedback = NO;
        self.jitEnabling = NO;
        self.launchTaskPhase = nil;
        self.activeDownloadIdentifier = nil;
        [self postTaskActive:NO];
        if (completion) completion();
    });
}

- (BOOL)hasActiveLaunchTask {
    BOOL hasTask = self.loaderJob || self.task != nil || self.loaderInstallTask != nil || self.jitEnabling;
    return hasTask &&
        [self.activeDownloadIdentifier
            isEqualToString:self.selectedDownloadIdentifier];
}

- (NSString *)selectedDownloadIdentifier {
    NSString *gameDirectory =
        getPrefObject(@"general.game_directory") ?: @"";
    NSString *instancePath = @(PocketJGetEnv("POCKETJ_GAME_DIR")) ?: @"";
    NSString *identityPath =
        [instancePath stringByAppendingPathComponent:@".pocketj-instance-id"];
    NSString *instanceIdentity = [NSString
        stringWithContentsOfFile:identityPath
                       encoding:NSUTF8StringEncoding
                          error:nil];
    instanceIdentity = [instanceIdentity
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (instanceIdentity.length == 0 && instancePath.length > 0) {
        BOOL isDirectory = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:instancePath
                                               isDirectory:&isDirectory] &&
            isDirectory) {
            instanceIdentity = NSUUID.UUID.UUIDString;
            [instanceIdentity writeToFile:identityPath
                               atomically:YES
                                 encoding:NSUTF8StringEncoding
                                    error:nil];
        }
    }
    NSString *profileName = PLProfiles.current.selectedProfileName ?: @"";
    NSString *versionId =
        PLProfiles.current.selectedProfile[@"lastVersionId"] ?: @"";
    // The UUID survives renames but disappears with the instance directory.
    // Recreating a directory with the same visible name therefore starts with
    // a clean UI state instead of inheriting "Resume download" from its namesake.
    return [NSString stringWithFormat:@"%@|%@|%@",
        instanceIdentity.length ? instanceIdentity : gameDirectory,
        profileName, versionId];
}

- (NSMutableDictionary *)downloadStatesForKey:(NSString *)key {
    NSDictionary *stored =
        [NSUserDefaults.standardUserDefaults dictionaryForKey:key];
    return stored ? [stored mutableCopy] : [NSMutableDictionary dictionary];
}

- (void)setDownloadState:(BOOL)enabled
              identifier:(NSString *)identifier
                     key:(NSString *)key {
    if (identifier.length == 0) return;
    NSMutableDictionary *states = [self downloadStatesForKey:key];
    if (enabled) {
        states[identifier] = @YES;
    } else {
        [states removeObjectForKey:identifier];
    }
    [NSUserDefaults.standardUserDefaults setObject:states forKey:key];
}

- (void)migrateLegacyDownloadStatesIfNeeded {
    if ([NSUserDefaults.standardUserDefaults
            boolForKey:LauncherDownloadStateMigrationKey]) {
        return;
    }
    // V2 used one global string and could not distinguish instances whose
    // selected profile shared the name "default". Drop only that ambiguous
    // state; the kernel will verify the selected instance on the next launch.
    [NSUserDefaults.standardUserDefaults
        removeObjectForKey:LauncherInterruptedDownloadKey];
    [NSUserDefaults.standardUserDefaults
        removeObjectForKey:LauncherVerifiedCompleteKey];
    [NSUserDefaults.standardUserDefaults
        setBool:YES forKey:LauncherDownloadStateMigrationKey];
}

- (void)markSelectedDownloadInterrupted {
    NSString *identifier =
        self.activeDownloadIdentifier ?: self.selectedDownloadIdentifier;
    [self setDownloadState:YES
               identifier:identifier
                      key:LauncherInterruptedDownloadsKey];
    [self setDownloadState:NO
               identifier:identifier
                      key:LauncherVerifiedCompletesKey];
}

- (void)clearSelectedDownloadInterrupted {
    NSString *completedIdentifier =
        self.activeDownloadIdentifier ?: self.selectedDownloadIdentifier;
    [self setDownloadState:NO
               identifier:completedIdentifier
                      key:LauncherInterruptedDownloadsKey];
}

- (BOOL)selectedProfileHasInterruptedDownload {
    [self migrateLegacyDownloadStatesIfNeeded];
    return [[self downloadStatesForKey:LauncherInterruptedDownloadsKey]
        [self.selectedDownloadIdentifier] boolValue];
}

- (BOOL)selectedProfileNeedsDownload {
    [self migrateLegacyDownloadStatesIfNeeded];
    if ([PLProfiles.current.selectedProfile[@"pocketjPendingModpack"]
            isKindOfClass:NSDictionary.class]) {
        return YES;
    }
    if ([PLProfiles.current.selectedProfile[@"pocketjLoaderInstallPending"] boolValue]) return YES;
    id verified = PLProfiles.current.selectedProfile[@"pocketjResourcesVerified"];
    if ([verified isKindOfClass:NSNumber.class]) return ![verified boolValue];
    if ([[self downloadStatesForKey:LauncherVerifiedCompletesKey]
            [self.selectedDownloadIdentifier] boolValue]) {
        return NO;
    }
    NSString *versionId =
        PLProfiles.current.selectedProfile[@"lastVersionId"];
    if ([versionId isEqualToString:@"latest-release"]) {
        versionId = getPrefObject(@"internal.latest_version.release");
    } else if ([versionId isEqualToString:@"latest-snapshot"]) {
        versionId = getPrefObject(@"internal.latest_version.snapshot");
    }
    return versionId.length == 0 || ![self isVersionInstalled:versionId];
}

- (BOOL)isCurrentLaunchTaskPaused {
    return self.hasActiveLaunchTask && self.currentTaskPaused;
}

- (void)pauseCurrentLaunchTask {
    if (self.loaderInstallTask && !self.currentTaskPaused) {
        self.currentTaskPaused = YES;
        [PocketJDownloadManager.shared pause];
        [self postTaskActive:YES];
        return;
    }
    if (!self.task || self.currentTaskPaused) {
        return;
    }
    self.currentTaskPaused = YES;
    self.launchTaskPhase = localize(@"下载已暂停", nil);
    [self.task pause];
    [self postTaskActive:YES];
}

- (void)resumeCurrentLaunchTask {
    if (self.loaderInstallTask && self.currentTaskPaused) {
        self.currentTaskPaused = NO;
        [PocketJDownloadManager.shared resume];
        [self postTaskActive:YES];
        return;
    }
    if (!self.task || !self.currentTaskPaused) {
        return;
    }
    self.currentTaskPaused = NO;
    self.launchTaskPhase = localize(@"正在继续下载…", nil);
    [self.task resume];
    [self postTaskActive:YES];
}

- (void)cancelCurrentLaunchTask {
    MinecraftResourceDownloadTask *task = self.task;
    PJDownloadRequest *loaderTask = self.loaderInstallTask;
    if (loaderTask && self.currentTaskPaused) [PocketJDownloadManager.shared resume];
    if (!task && !loaderTask && !self.jitEnabling) {
        return;
    }

    if (self.jitEnabling) return;

    [self.loaderJob clear];
    self.loaderJob = nil;
    if (loaderTask) {
        self.loaderInstallTask = nil;
        NSSet *dependencies = self.loaderDependencyRequests;
        self.loaderDependencyRequests = nil;
        [PocketJDownloadManager.shared cancelRequest:loaderTask];
        for (PJDownloadRequest *dependency in dependencies) [PocketJDownloadManager.shared cancelRequest:dependency];
        self.currentTaskPaused = NO;
        self.activeTaskRequiresDownload = NO;
        self.activeDownloadIdentifier = nil;
        [self setInteractionEnabled:YES forDownloading:YES];
        [self postTaskActive:NO];
        return;
    }

    @try {
        [task.progress removeObserver:self
                           forKeyPath:@"fractionCompleted"
                              context:ProgressObserverContext];
    } @catch (__unused NSException *exception) {
    }
    self.progressViewMain.observedProgress = nil;
    [task cancel];
    if (self.activeTaskRequiresDownload) {
        [self markSelectedDownloadInterrupted];
    } else {
        [self clearSelectedDownloadInterrupted];
    }
    self.task = nil;
    self.currentTaskPaused = NO;
    self.activeTaskRequiresDownload = NO;
    self.activeDownloadIdentifier = nil;
    [self.progressVC dismissViewControllerAnimated:YES completion:nil];
    self.progressVC = nil;
    [self setInteractionEnabled:YES forDownloading:YES];
    [self postTaskActive:NO];
}

- (void)resumeForegroundAction:(NSNotification *)note {
    dispatch_block_t action = self.foregroundContinuation;
    self.foregroundContinuation = nil;
    if (action) action();
}

- (void)viewDidLoad
{
    [super viewDidLoad];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(resumeForegroundAction:)
        name:UIApplicationDidBecomeActiveNotification object:nil];

    if ([self respondsToSelector:@selector(setNeedsUpdateOfScreenEdgesDeferringSystemGestures)]) {
        [self setNeedsUpdateOfScreenEdgesDeferringSystemGestures];
    }
    UIToolbar *targetToolbar = self.toolbar;
    BOOL hasLiquidGlass = _UISolariumEnabled && _UISolariumEnabled();
    
    if(hasLiquidGlass) {
        self.versionTextField = [[PickTextField alloc] initWithFrame:CGRectMake(0, 0, MIN(self.view.frame.size.width,self.view.frame.size.height)*0.8 - 40, 36)];
        self.progressViewMain = [[UIProgressView alloc] initWithFrame:CGRectMake(20, -5, self.versionTextField.frame.size.width-40, 0)];
    } else {
        self.versionTextField = [[PickTextField alloc] initWithFrame:CGRectMake(4, 4, self.toolbar.frame.size.width * 0.8 - 8, self.toolbar.frame.size.height - 8)];
        self.progressViewMain = [[UIProgressView alloc] initWithFrame:CGRectMake(0, 0, targetToolbar.frame.size.width, 0)];
    }
    [self.versionTextField addTarget:self.versionTextField action:@selector(resignFirstResponder) forControlEvents:UIControlEventEditingDidEndOnExit];
    self.versionTextField.autoresizingMask = AUTORESIZE_MASKS;
    self.versionTextField.placeholder = localize(@"localization.field.specify_version", nil);
    self.versionTextField.leftView = [[UIImageView alloc] initWithFrame:CGRectMake(0, 0, 40, 40)];
    self.versionTextField.rightView = [[UIImageView alloc] initWithImage:[[UIImage imageNamed:@"SpinnerArrow"] _imageWithSize:CGSizeMake(30, 30)]];
    self.versionTextField.rightView.frame = CGRectMake(0, 0, self.versionTextField.frame.size.height * 0.9, self.versionTextField.frame.size.height * 0.9);
    self.versionTextField.leftViewMode = UITextFieldViewModeAlways;
    self.versionTextField.rightViewMode = UITextFieldViewModeAlways;
    self.versionTextField.textAlignment = NSTextAlignmentCenter;

    self.versionPickerView = [[PLPickerView alloc] init];
    self.versionPickerView.delegate = self;
    self.versionPickerView.dataSource = self;

    [self reloadProfileList];

    self.versionTextField.inputView = self.versionPickerView;
    [self.versionTextField setupDoneButtonWithTarget:self action:@selector(versionClosePicker)];

    UIView *textFieldContainer = nil;
    if(hasLiquidGlass) {
        textFieldContainer = [[UIView alloc] initWithFrame:self.versionTextField.frame];
        [textFieldContainer addSubview:self.progressViewMain];
        self.buttonInstallItem = [[UIBarButtonItem alloc] initWithTitle:localize(@"Play", nil)
                                                                  style:UIBarButtonItemStylePlain
                                                                 target:self
                                                                 action:@selector(performInstallOrShowDetails:)];
        self.buttonInstallItem.enabled = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            self.buttonInstallItem.buttonGlassView.backgroundColor = [UIColor colorWithRed:121/255.0 green:56/255.0 blue:162/255.0 alpha:0.5];
        });
        [textFieldContainer addSubview:self.versionTextField];
        UIBarButtonItem *textFieldItem = [[UIBarButtonItem alloc] initWithCustomView:textFieldContainer];
        self.globalToolbarItems = @[
            textFieldItem,
            self.buttonInstallItem,
        ];
    } else {
        self.buttonInstall = [UIButton buttonWithType:UIButtonTypeSystem];
        setButtonPointerInteraction(self.buttonInstall);
        [self.buttonInstall setTitle:localize(@"Play", nil) forState:UIControlStateNormal];
        self.buttonInstall.autoresizingMask = AUTORESIZE_MASKS;
        self.buttonInstall.backgroundColor = [UIColor colorWithRed:121/255.0 green:56/255.0 blue:162/255.0 alpha:1.0];
        self.buttonInstall.layer.cornerRadius = 5;
        self.buttonInstall.frame = CGRectMake(self.toolbar.frame.size.width * 0.8, 4, self.toolbar.frame.size.width * 0.2, self.toolbar.frame.size.height - 8);
        self.buttonInstall.tintColor = UIColor.whiteColor;
        self.buttonInstall.enabled = NO;
        [self.buttonInstall addTarget:self action:@selector(performInstallOrShowDetails:) forControlEvents:UIControlEventPrimaryActionTriggered];
        [targetToolbar addSubview:self.progressViewMain];
        [targetToolbar addSubview:self.versionTextField];
        [targetToolbar addSubview:self.buttonInstall];
    }
    
    self.progressViewMain.autoresizingMask = AUTORESIZE_MASKS;
    self.progressViewMain.hidden = YES;
    self.progressText = [[UILabel alloc] initWithFrame:self.versionTextField.frame];
    self.progressText.adjustsFontSizeToFitWidth = YES;
    self.progressText.autoresizingMask = AUTORESIZE_MASKS;
    self.progressText.font = [self.progressText.font fontWithSize:16];
    self.progressText.textAlignment = NSTextAlignmentCenter;
    self.progressText.userInteractionEnabled = NO;
    
    if(hasLiquidGlass) {
        [textFieldContainer addSubview:self.progressText];
    } else {
        [targetToolbar addSubview:self.progressText];
    }

    [self fetchRemoteVersionList];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(receiveNotification:) 
        name:@"InstallModpack"
        object:nil];

    if ([BaseAuthenticator.current isKindOfClass:MicrosoftAuthenticator.class]) {
        // Refresh the token in the background. It used to lock the whole
        // launch page and pop an error dialog, which also happened when the
        // keychain was simply locked. A failure now only marks the account,
        // the account page shows the state.
        id callback = ^(id status, BOOL success) {
            if (success && [status isKindOfClass:NSString.class]) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    self.progressText.text = status;
                });
                return;
            }
            if (!success) {
                NSError *error = [status isKindOfClass:NSError.class] ? status : nil;
                NSLog(@"[Account] Startup refresh deferred (%@:%ld)", error.domain, (long)error.code);
            }
        };
        [BaseAuthenticator.current refreshTokenWithCallback:callback];
    }
}

- (void)setViewControllers:(NSArray<UIViewController *> *)viewControllers animated:(BOOL)animated {
    [super setViewControllers:viewControllers animated:animated];
    if (![self.splitViewController isKindOfClass:NSClassFromString(@"ModernLauncherViewController")] &&
        !viewControllers.firstObject.toolbarItems && self.globalToolbarItems) {
        viewControllers.firstObject.toolbarItems = self.globalToolbarItems;
    }
}

- (BOOL)isVersionInstalled:(NSString *)versionId {
    NSString *localPath = [NSString stringWithFormat:@"%s/versions/%@", PocketJGetEnv("POCKETJ_GAME_DIR"), versionId];
    BOOL isDirectory = NO;
    return [NSFileManager.defaultManager fileExistsAtPath:localPath isDirectory:&isDirectory] && isDirectory;
}

- (void)fetchLocalVersionList {
    if (!localVersionList) {
        localVersionList = [NSMutableArray new];
    }
    [localVersionList removeAllObjects];

    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *versionPath = [NSString stringWithFormat:@"%s/versions/", PocketJGetEnv("POCKETJ_GAME_DIR")];
    NSArray *list = [fileManager contentsOfDirectoryAtPath:versionPath error:Nil];
    for (NSString *versionId in list) {
        if (![self isVersionInstalled:versionId]) continue;
        [localVersionList addObject:@{
            @"id": versionId,
            @"type": @"custom"
        }];
    }
}

- (void)fetchRemoteVersionList {
    remoteVersionList = @[
        @{@"id": @"latest-release", @"type": @"release"},
        @{@"id": @"latest-snapshot", @"type": @"snapshot"}
    ].mutableCopy;

    NSMutableArray *destination = remoteVersionList;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        NSDictionary *manifest = [MinecraftResourceDownloadTask versionManifest];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (destination != remoteVersionList || !manifest) return;
            [destination addObjectsFromArray:manifest[@"versions"]];
            if ([manifest[@"latest"] isKindOfClass:NSDictionary.class]) setPrefObject(@"internal.latest_version", manifest[@"latest"]);
        });
    });
}

// Invoked by: startup, instance change event
- (void)reloadProfileList {
    // Reload local version list
    [self fetchLocalVersionList];
    // Reload launcher_profiles.json
    [PLProfiles updateCurrent];
    [self.versionPickerView reloadAllComponents];
    // Reload selected profile info
    NSArray *profileNames = [PLProfiles.current sortedProfileNames];
    NSString *selectedName = PLProfiles.current.selectedProfileName;
    if (selectedName.length == 0 || profileNames.count == 0) {
        self.profileSelectedAt = -1;
        return;
    }
    NSUInteger selectedIndex = [profileNames indexOfObject:selectedName];
    if (selectedIndex == NSNotFound) {
        self.profileSelectedAt = -1;
        // This instance has no profiles?
        return;
    }
    self.profileSelectedAt = (int)selectedIndex;
    [self.versionPickerView selectRow:self.profileSelectedAt inComponent:0 animated:NO];
    [self pickerView:self.versionPickerView didSelectRow:self.profileSelectedAt inComponent:0];
}

#pragma mark - Options
- (void)enterCustomControls {
    CustomControlsViewController *vc = [[CustomControlsViewController alloc] init];
    vc.modalPresentationStyle = UIModalPresentationOverFullScreen;
    vc.setDefaultCtrl = ^(NSString *name){
        setPrefObject(@"control.default_ctrl", name);
    };
    vc.getDefaultCtrl = ^{
        return getPrefObject(@"control.default_ctrl");
    };
    [self presentViewController:vc animated:YES completion:nil];
}

- (void)enterModInstaller {
    UIDocumentPickerViewController *documentPicker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[[UTType typeWithMIMEType:@"application/java-archive"]]
        asCopy:YES];
    documentPicker.delegate = self;
    documentPicker.modalPresentationStyle = UIModalPresentationFormSheet;
    [self presentViewController:documentPicker animated:YES completion:nil];
}

- (void)enterModInstallerWithPath:(NSString *)path hitEnterAfterWindowShown:(BOOL)hitEnter {
    [self enterModInstallerWithPath:path hitEnterAfterWindowShown:hitEnter requiredJavaVersion:0];
}

- (void)enterModInstallerWithPath:(NSString *)path
        hitEnterAfterWindowShown:(BOOL)hitEnter
        requiredJavaVersion:(int)requiredJavaVersion {
    JavaGUIViewController *vc = [[JavaGUIViewController alloc] init];
    vc.filepath = path;
    vc.hitEnterAfterWindowShown = hitEnter;
    vc.requiredJavaVersionOverride = requiredJavaVersion;
    if (!vc.requiredJavaVersion) {
        return;
    }
    [self invokeAfterJITEnabled:^{
        vc.modalPresentationStyle = UIModalPresentationFullScreen;
        NSLog(@"[ModInstaller] launching %@", vc.filepath);
        [self presentViewController:vc animated:YES completion:nil];
    }];
}

- (void)showManualImports:(NSArray<NSDictionary *> *)entries {
    NSString *identity = self.selectedDownloadIdentifier;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"需要手动补齐文件", nil)
        message:[NSString stringWithFormat:localize(@"还缺 %lu 个文件。点文件名查看校验值和官方页面，下载后可一次选择多个文件。", nil), (unsigned long)entries.count]
        preferredStyle:UIAlertControllerStyleAlert];
    for (NSDictionary *entry in entries) {
        NSString *name = [entry[@"fileName"] length] ? entry[@"fileName"] : [NSString stringWithFormat:@"CurseForge #%@", entry[@"fileID"]];
        [alert addAction:[UIAlertAction actionWithTitle:name style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            if (![identity isEqual:self.selectedDownloadIdentifier]) return;
            NSString *hash = [entry[@"sha1"] length] ? [@"SHA-1: " stringByAppendingString:entry[@"sha1"]] :
                ([entry[@"md5"] length] ? [@"MD5: " stringByAppendingString:entry[@"md5"]] : localize(@"暂无可用哈希", nil));
            NSString *message = [NSString stringWithFormat:@"%@\n%@/\n%@", entry[@"reasonText"] ?: @"", entry[@"targetSubdir"] ?: @"mods", hash];
            UIAlertController *detail = [UIAlertController alertControllerWithTitle:name message:message preferredStyle:UIAlertControllerStyleAlert];
            NSURL *page = [NSURL URLWithString:entry[@"downloadPageUrl"] ?: @""];
            if ([page.scheme isEqual:@"https"] && ([page.host isEqual:@"curseforge.com"] || [page.host hasSuffix:@".curseforge.com"])) {
                [detail addAction:[UIAlertAction actionWithTitle:localize(@"打开官方页面", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *open) {
                    [UIApplication.sharedApplication openURL:page options:@{} completionHandler:nil];
                }]];
            }
            [detail addAction:[UIAlertAction actionWithTitle:localize(@"返回列表", nil) style:UIAlertActionStyleCancel handler:^(UIAlertAction *back) {
                if ([identity isEqual:self.selectedDownloadIdentifier]) [self showManualImports:entries];
            }]];
            [self presentViewController:detail animated:YES completion:nil];
        }]];
    }
    if (PLProfiles.current.selectedProfile[@"pocketjPendingModpack"]) {
        [alert addAction:[UIAlertAction actionWithTitle:localize(@"重新获取文件信息", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            if ([identity isEqual:self.selectedDownloadIdentifier]) [self downloadPendingModpack:(id)PLProfiles.current.selectedProfile[@"pocketjPendingModpack"]];
        }]];
    }
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"选择文件并校验", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        if (![identity isEqual:self.selectedDownloadIdentifier]) return;
        UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc] initForOpeningContentTypes:@[UTTypeData] asCopy:YES];
        picker.allowsMultipleSelection = YES;
        picker.delegate = self;
        self.manualPicker = picker;
        self.manualIdentity = identity;
        [self presentViewController:picker animated:YES completion:nil];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"稍后补齐", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentAtURL:(NSURL *)url {
    [self documentPicker:controller didPickDocumentsAtURLs:@[url]];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    if (controller == self.manualPicker) {
        NSString *identity = self.manualIdentity;
        if (![identity isEqual:self.selectedDownloadIdentifier]) return;
        NSString *root = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
        NSArray *entries = [PLProfiles.current.selectedProfile[@"pocketjManualImports"] copy];
        NSArray *paths = [urls valueForKey:@"path"];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *result = [CurseForgeAPI matchAndImportLocalFiles:paths againstManualImports:entries
                toGameDirectory:root cacheRoot:[ModpackUtils defaultContentCacheRootForGameRoot:root]];
            dispatch_async(dispatch_get_main_queue(), ^{
                if (![identity isEqual:self.selectedDownloadIdentifier] || ![root isEqual:@(PocketJGetEnv("POCKETJ_GAME_DIR"))]) return;
                NSArray *remaining = result[@"remaining"] ?: entries;
                NSMutableDictionary *profile = PLProfiles.current.selectedProfile;
                profile[@"pocketjManualImports"] = remaining;
                profile[@"pocketjManualImportsCount"] = @(remaining.count);
                if (!remaining.count) [profile removeObjectForKey:@"pocketjPendingModpack"];
                NSError *error = saveJSONToFile(PLProfiles.current.profileDict, PLProfiles.current.profilePath);
                if (error) { [PLProfiles updateCurrent]; showDialog(localize(@"保存失败", nil), error.localizedDescription); return; }
                if (remaining.count) [self showManualImports:remaining];
                else [self launchMinecraft:nil];
            });
        });
        return;
    }
    NSURL *url = urls.firstObject;
    if (url) [self enterModInstallerWithPath:url.path hitEnterAfterWindowShown:NO];
}

- (void)setInteractionEnabled:(BOOL)enabled forDownloading:(BOOL)downloading {
    self.versionTextField.alpha = enabled ? 1 : 0.2;
    self.versionTextField.enabled = enabled;
    self.progressViewMain.hidden = enabled;
    self.progressText.text = nil;
    if (downloading) {
        if(self.buttonInstall) {
            [self.buttonInstall setTitle:localize(enabled ? @"Play" : @"Details", nil) forState:UIControlStateNormal];
            self.buttonInstall.enabled = YES;
        } else {
            self.buttonInstallItem.title = localize(enabled ? @"Play" : @"Details", nil);
            self.buttonInstallItem.enabled = YES;
        }
    } else {
        self.buttonInstall.enabled = enabled;
        self.buttonInstallItem.enabled = enabled;
    }
    UIApplication.sharedApplication.idleTimerDisabled = !enabled;
}

- (BOOL)isCurrentLoaderJob:(PJLoaderInstallCoordinator *)job {
    const char *current = PocketJGetEnv("POCKETJ_GAME_DIR");
    return job && current && [job.root isEqual:@(current)] &&
        [job.job[@"identity"] isEqual:self.selectedDownloadIdentifier] &&
        [job.job[@"variant"] isEqual:PLProfiles.current.selectedProfile[@"pocketjActiveVariant"] ?: @""];
}

- (void)loaderFailed:(NSString *)reason job:(PJLoaderInstallCoordinator *)job {
    [job clear];
    self.loaderJob = nil;
    if (![self isCurrentLoaderJob:job]) return;
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"加载器安装未完成", nil)
        message:[NSString stringWithFormat:localize(@"%@\n已保留校验通过的文件。", nil), reason] preferredStyle:UIAlertControllerStyleAlert];
    if (PocketJLoaderJVMUsed()) alert.message = [alert.message stringByAppendingString:localize(@"\n请重新打开 PocketJ 后再试。",nil)];
    else [alert addAction:[UIAlertAction actionWithTitle:localize(@"重试", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        if ([self isCurrentLoaderJob:job]) [self installPendingLoaderForProfile:job.job.mutableCopy sender:nil forceInstaller:YES];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)acceptVerifiedLoader:(PJLoaderInstallCoordinator *)job {
    if (![self isCurrentLoaderJob:job]) return;
    PLProfiles *profiles = PLProfiles.current;
    NSMutableDictionary *profile = profiles.selectedProfile;
    NSDictionary *old = profile.copy;
    for (NSString *key in @[@"pocketjLoader", @"pocketjLoaderVersion", @"pocketjMinecraftVersion"]) profile[key] = job.job[key];
    profile[@"lastVersionId"] = job.versionID;
    profile[@"pocketjLoaderInstallPending"] = @NO;
    profile[@"pocketjResourcesVerified"] = @NO;
    NSError *error = saveJSONToFile(profiles.profileDict, profiles.profilePath);
    if (error) {
        [profile setDictionary:old];
        [self loaderFailed:error.localizedDescription job:job];
        return;
    }
    [job clear];
    self.loaderJob = nil;
    [self clearSelectedDownloadInterrupted];
    [self reloadProfileList];
    [NSNotificationCenter.defaultCenter postNotificationName:@"LauncherProfilesDidChangeNotification" object:nil];
    // Validate inherited libraries and assets too. Never enter a second JVM here.
    [self installVersion:job.versionID maintenance:YES coreOnly:NO];
}

- (void)resumeLoaderInstallation {
    if (self.loaderJob || self.task || self.loaderInstallTask || self.jitEnabling || self.auditBusy || PocketJLoaderJVMUsed()) return;
    const char *current = PocketJGetEnv("POCKETJ_GAME_DIR");
    if (!current || !*current || !PLProfiles.current.selectedProfileName.length) return;
    NSString *root = @(current);
    PJLoaderInstallCoordinator *job = [PJLoaderInstallCoordinator resumeAt:root identity:self.selectedDownloadIdentifier];
    if (![self isCurrentLoaderJob:job]) return;
    [self verifyOrPrepareLoader:job];
}

- (void)verifyOrPrepareLoader:(PJLoaderInstallCoordinator *)initial {
    __block PJLoaderInstallCoordinator *job = initial;
    self.loaderJob = job;
    self.activeDownloadIdentifier = self.selectedDownloadIdentifier;
    self.launchTaskPhase = localize(@"正在验证加载器文件…", nil);
    [self postTaskActive:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSString *issue = job.invalidFile;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.loaderJob != job) return;
            self.activeDownloadIdentifier = nil;
            [self postTaskActive:NO];
            if (![self isCurrentLoaderJob:job]) { self.loaderJob = nil; return; }
            if (!issue) { [self acceptVerifiedLoader:job]; return; }
            // A restart is a verification boundary, never permission to rerun Java.
            if ([job.job[@"stage"] hasPrefix:@"patch"]) {
                [self loaderFailed:[NSString stringWithFormat:localize(@"%@ 校验失败：%@",nil),job.versionID,issue] job:job];
                return;
            }
            NSError *error = nil;
            if (![job checkpoint:@"prepare" error:&error]) {
                [self loaderFailed:error.localizedDescription job:job]; return;
            }
            // The ordinary resource task verifies and reuses the vanilla client,
            // shared libraries and assets, but must not launch vanilla afterwards.
            [self installVersion:job.job[@"pocketjMinecraftVersion"] maintenance:NO coreOnly:NO];
        });
    });
}

- (void)presentPendingLoaderInstallerAtPath:(NSString *)path
                                     loader:(NSString *)loader
                           minecraftVersion:(NSString *)minecraftVersion
                              loaderVersion:(NSString *)loaderVersion {
    PJLoaderInstallCoordinator *job = self.loaderJob;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        __weak typeof(self) owner = self;
        self.foregroundContinuation = ^{
            if (owner.loaderJob != job) return;
            if (![owner isCurrentLoaderJob:job]) { owner.loaderJob = nil; return; }
            [owner presentPendingLoaderInstallerAtPath:path loader:loader minecraftVersion:minecraftVersion loaderVersion:loaderVersion];
        };
        return;
    }
    self.loaderJob = nil;
    [self invokeAfterJITEnabled:^{
        if (![self isCurrentLoaderJob:job] || self.loaderJob || self.task) return;
        NSError *error = nil;
        NSString *stage = @"patch";
        NSString *workspace = [job stagingDirectory:&error];
        if (!workspace || (self.preparedMappings && ![[NSData data] writeToFile:[workspace stringByAppendingPathComponent:@"mapped"] options:NSDataWritingAtomic error:&error]) ||
            ![job checkpoint:stage error:&error]) {
            [self loaderFailed:error.localizedDescription job:job]; return;
        }
        self.loaderJob = job;
        self.activeDownloadIdentifier = self.selectedDownloadIdentifier;
        self.launchTaskPhase = [NSString stringWithFormat:localize(@"正在生成 %@ %@ 客户端…",nil),loader.capitalizedString,loaderVersion];
        [self postTaskActive:YES];
        NSString *name = [NSString stringWithFormat:@"%@ %@", [loader isEqual:@"neoforge"] ? @"NeoForge" : @"Forge", loaderVersion];
        PJLoaderProgressViewController *progress = [[PJLoaderProgressViewController alloc] initWithName:name workspace:workspace];
        [self presentViewController:progress animated:YES completion:^{
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
                PocketJSetLoaderExitNotice(^{ [progress finishMonitoring]; });
                int result = PocketJLaunchLoader(path, workspace, PocketJRequiredJavaVersionForMinecraft(minecraftVersion));
                PocketJSetLoaderExitNotice(nil);
                NSString *invalid = result ? nil : job.invalidFile;
                BOOL cancelled = [NSFileManager.defaultManager fileExistsAtPath:[workspace stringByAppendingPathComponent:@"cancel"]];
                dispatch_async(dispatch_get_main_queue(), ^{
                    [progress dismissViewControllerAnimated:YES completion:^{
                        self.loaderJob = nil;
                        self.activeDownloadIdentifier = nil;
                        [self postTaskActive:NO];
                        if (cancelled) {
                            [job clear];
                            showDialog(localize(@"已取消安装",nil),PocketJLoaderJVMUsed() ? localize(@"已保留下载文件。请重新打开 PocketJ 后继续。",nil) : @"");
                        } else if (result != 0) [self loaderFailed:[NSString stringWithFormat:localize(@"生成客户端失败（%d）",nil),result] job:job];
                        else {
                            if (invalid) [self loaderFailed:invalid job:job];
                            else [self acceptVerifiedLoader:job];
                        }
                    }];
                });
            });
        }];
    }];
}

- (void)prepareLoaderDependenciesForInstaller:(NSString *)installer root:(NSString *)root
                                       identity:(NSString *)identity task:(PJDownloadRequest *)task
                                     completion:(void (^)(NSString *failure))completion {
    PJLoaderInstallCoordinator *job = self.loaderJob;
    self.dependencyProgress = 0;
    self.launchTaskPhase = localize(@"正在准备加载器依赖…", nil);
    self.progressText.text = self.launchTaskPhase;
    [self postTaskActive:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        UZKArchive *archive = [[UZKArchive alloc] initWithPath:installer error:nil];
        NSDictionary *profile = PJLoaderJSONDictionary([archive extractDataFromFile:@"install_profile.json" error:nil]);
        NSString *versionEntry = [profile[@"json"] isKindOfClass:NSString.class] ? profile[@"json"] : @"version.json";
        if ([versionEntry hasPrefix:@"/"]) versionEntry = [versionEntry substringFromIndex:1];
        NSDictionary *version = PJLoaderJSONDictionary([archive extractDataFromFile:versionEntry error:nil]);
        NSArray<NSString *> *files = [archive listFilenames:nil];
        NSArray *plan = profile && files ? PJLoaderDependencyPlan(@[profile, version ?: @{}], [NSSet setWithArray:files]) : nil;
        NSString *mc = job.job[@"pocketjMinecraftVersion"];
        NSString *base = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"versions/%1$@/%1$@.json",mc]];
        NSDictionary *mapping = PJLoaderMapping(profile, PJLoaderJSONDictionary([NSData dataWithContentsOfFile:base]));
        if (mapping) plan = [plan arrayByAddingObject:mapping];
        NSString *instance = root.stringByResolvingSymlinksInPath;
        NSString *local = [instance stringByAppendingPathComponent:@"libraries"];
        NSString *shared = [PocketJSharedResources sharedLibraryRoot].stringByResolvingSymlinksInPath;
        NSString *libraries = local.stringByResolvingSymlinksInPath;
        NSFileManager *fm = NSFileManager.defaultManager;
        BOOL managedRoot = [libraries isEqual:shared] || ([libraries isEqual:local] &&
            ![fm destinationOfSymbolicLinkAtPath:local error:nil]);
        NSMutableArray<PJDownloadRequest *> *requests = [NSMutableArray array];
        NSString *failure = nil;
        if (!plan) failure = localize(@"加载器清单不可读或同一组件的校验信息冲突。", nil);
        else if (profile[@"json"] && ![job matchesManifest:version]) failure = localize(@"安装包与所选游戏或加载器版本不匹配。",nil);
        else if (plan.count && !managedRoot) failure = localize(@"加载器的依赖目录不是实例目录或 PocketJ 共享目录。", nil);
        if (!failure && version) {
            NSError *receiptError = nil;
            if (![job recordInstaller:profile version:version error:&receiptError]) failure = receiptError.localizedDescription ?: localize(@"无法保存加载器校验清单。",nil);
        }
        for (NSDictionary *entry in plan) {
            if (failure) break;
            NSString *target = libraries;
            for (NSString *component in [entry[@"path"] pathComponents]) {
                target = [target stringByAppendingPathComponent:component];
                if ([fm destinationOfSymbolicLinkAtPath:target error:nil]) {
                    failure = [NSString stringWithFormat:localize(@"加载器依赖路径包含符号链接：%@", nil), entry[@"name"]];
                    break;
                }
            }
            if (failure) break;
            NSURL *url = entry[@"url"];
            PJDownloadRequest *request = [[PJDownloadRequest alloc] initWithIdentifier:[@"loader-dependency:" stringByAppendingString:target]
                remoteURL:url.absoluteString localPath:target sourceIdentifier:[PocketJSourceRegistry.shared identifierForURL:url]];
            request.sha1 = entry[@"sha1"];
            request.expectedSize = entry[@"size"];
            if (entry[@"alternate"]) request.candidateURLs = @[url, entry[@"alternate"]];
            [requests addObject:request];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.loaderInstallTask != task) return;
            if (failure || !requests.count || ![identity isEqual:self.selectedDownloadIdentifier] ||
                ![root isEqual:@(PocketJGetEnv("POCKETJ_GAME_DIR"))]) { completion(failure); return; }
            self.preparedMappings = mapping != nil;
            NSUInteger total = requests.count;
            self.loaderDependencyRequests = [NSMutableSet setWithArray:requests];
            __weak typeof(self) weakSelf = self;
            for (PJDownloadRequest *request in requests) {
                __weak PJDownloadRequest *weakRequest = request;
                request.completion = ^(BOOL ok, NSError *error) {
                    typeof(self) owner = weakSelf;
                    PJDownloadRequest *finished = weakRequest;
                    if (!finished || owner.loaderInstallTask != task || ![owner.loaderDependencyRequests containsObject:finished]) return;
                    [owner.loaderDependencyRequests removeObject:finished];
                    NSUInteger done = total - owner.loaderDependencyRequests.count;
                    owner.dependencyProgress = (double)done / total;
                    owner.launchTaskPhase = [NSString stringWithFormat:localize(@"正在准备必要组件 %lu/%lu",nil),(unsigned long)done,(unsigned long)total];
                    [owner postTaskActive:YES];
                    if (!ok) {
                        NSSet *remaining = owner.loaderDependencyRequests;
                        owner.loaderDependencyRequests = nil;
                        completion([NSString stringWithFormat:@"%@\n%@", finished.localPath.lastPathComponent,
                            error.localizedDescription ?: localize(@"依赖文件下载或校验失败。", nil)]);
                        for (PJDownloadRequest *other in remaining) [PocketJDownloadManager.shared cancelRequest:other];
                    } else if (!owner.loaderDependencyRequests.count) {
                        owner.loaderDependencyRequests = nil;
                        completion(nil);
                    }
                };
            }
            for (PJDownloadRequest *request in requests) [PocketJDownloadManager.shared enqueueRequest:request];
        });
    });
}

- (void)installPendingLoaderForProfile:(NSMutableDictionary *)profile sender:(UIButton *)sender {
    if (self.loaderInstallTask || self.task) return;
    [self installPendingLoaderForProfile:profile sender:sender forceInstaller:NO];
}

- (void)installPendingLoaderForProfile:(NSMutableDictionary *)profile sender:(UIButton *)sender forceInstaller:(BOOL)forceInstaller {
    if (self.loaderInstallTask || self.loaderJob || self.jitEnabling || self.task) return;
    if (PocketJLoaderJVMUsed()) { showDialog(localize(@"需要重新打开 PocketJ",nil),localize(@"重新打开后可继续安装。",nil)); return; }
    NSString *loader = profile[@"pocketjLoader"] ?: @"vanilla";
    NSString *minecraftVersion = profile[@"pocketjMinecraftVersion"] ?: profile[@"lastVersionId"];
    if ([minecraftVersion isEqualToString:@"latest-release"]) {
        minecraftVersion = getPrefObject(@"internal.latest_version.release") ?: minecraftVersion;
    } else if ([minecraftVersion isEqualToString:@"latest-snapshot"]) {
        minecraftVersion = getPrefObject(@"internal.latest_version.snapshot") ?: minecraftVersion;
    }
    NSString *loaderVersion = profile[@"pocketjLoaderVersion"] ?: @"";
    if (![PJLaunchCoordinator validIdentifier:minecraftVersion] || ![PJLaunchCoordinator validIdentifier:loaderVersion] ||
        ![@[@"forge", @"neoforge", @"fabric", @"quilt"] containsObject:loader]) {
        showDialog(localize(@"加载器配置不完整", nil),
            localize(@"请在编辑实例中选择 Minecraft 版本和加载器版本。", nil));
        return;
    }
    if ([PJLoaderInstallCoordinator handles:loader]) {
        if (self.loaderJob || self.jitEnabling || self.auditBusy) return;
        NSMutableDictionary *target = profile.mutableCopy;
        target[@"pocketjMinecraftVersion"] = minecraftVersion;
        target[@"pocketjActiveVariant"] = PLProfiles.current.selectedProfile[@"pocketjActiveVariant"] ?: @"";
        PJLoaderInstallCoordinator *job = [[PJLoaderInstallCoordinator alloc] initAt:@(PocketJGetEnv("POCKETJ_GAME_DIR"))
            identity:self.selectedDownloadIdentifier profile:target repair:forceInstaller];
        if (!job) { showDialog(localize(@"加载器配置不完整",nil), minecraftVersion); return; }
        [self verifyOrPrepareLoader:job];
        return;
    }
    [self downloadLoader:loader minecraft:minecraftVersion build:loaderVersion profile:profile sender:sender];
}

- (void)downloadLoader:(NSString *)loader minecraft:(NSString *)minecraftVersion build:(NSString *)loaderVersion
               profile:(NSMutableDictionary *)profile sender:(UIButton *)sender {
    PJLoaderInstallCoordinator *job = self.loaderJob;
    // Migrated instances may already contain the requested loader while the
    // old profile still points at Vanilla. Reuse that installation first.
    NSString *versionsRoot = [NSString stringWithFormat:@"%s/versions", PocketJGetEnv("POCKETJ_GAME_DIR")];
    if (!job) for (NSString *candidate in [NSFileManager.defaultManager contentsOfDirectoryAtPath:versionsRoot error:nil] ?: @[]) {
        NSString *lower = candidate.lowercaseString;
        if (![lower containsString:loader.lowercaseString] ||
            ![lower containsString:loaderVersion.lowercaseString]) continue;
        if ([loader isEqualToString:@"forge"] && [lower containsString:@"neoforge"]) continue;
        NSString *jsonPath = [[versionsRoot stringByAppendingPathComponent:candidate]
            stringByAppendingPathComponent:[candidate stringByAppendingPathExtension:@"json"]];
        NSDictionary *metadata = parseJSONFromFile(jsonPath);
        NSString *base = metadata[@"inheritsFrom"];
        if (![metadata[@"id"] isEqual:candidate] || ![base isEqual:minecraftVersion] || ![metadata[@"mainClass"] length]) continue;
        profile[@"lastVersionId"] = candidate;
        profile[@"pocketjLoaderInstallPending"] = @NO;
        [PLProfiles.current save];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LauncherProfilesDidChangeNotification" object:nil];
        [self launchMinecraft:sender];
        return;
    }
    [self setInteractionEnabled:NO forDownloading:YES];
    self.activeDownloadIdentifier = self.selectedDownloadIdentifier;
    self.activeTaskRequiresDownload = YES;
    self.progressText.text = [NSString stringWithFormat:localize(@"正在安装 %@…", nil), loader.capitalizedString];
    NSString *root = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
    NSString *identity = self.selectedDownloadIdentifier;
    BOOL json = [loader isEqual:@"fabric"] || [loader isEqual:@"quilt"];
    NSString *artifact = loaderVersion;
    NSString *urlString;
    if (json) {
        NSString *vendor = [loader isEqual:@"quilt"] ? @"Quilt" : @"Fabric";
        urlString = [NSString stringWithFormat:[FabricUtils endpoints][vendor][@"json"], minecraftVersion, loaderVersion];
        artifact = [NSString stringWithFormat:@"%@-%@", minecraftVersion, loaderVersion];
    } else if ([loader isEqual:@"forge"]) {
        NSString *prefix = [minecraftVersion stringByAppendingString:@"-"];
        if (![artifact hasPrefix:prefix]) artifact = [prefix stringByAppendingString:artifact];
        urlString = [NSString stringWithFormat:@"https://maven.minecraftforge.net/net/minecraftforge/forge/%1$@/forge-%1$@-installer.jar", artifact];
    } else {
        urlString = [NSString stringWithFormat:@"https://maven.neoforged.net/releases/net/neoforged/neoforge/%1$@/neoforge-%1$@-installer.jar", artifact];
    }
    NSString *target = [root stringByAppendingPathComponent:[NSString stringWithFormat:
        @".pocketj-cache/loaders/%@-%@-installer.%@", loader, artifact, json ? @"json" : @"jar"]];
    PJDownloadRequest *request = [[PJDownloadRequest alloc] initWithIdentifier:[@"loader:" stringByAppendingString:target]
        remoteURL:urlString localPath:target sourceIdentifier:[PocketJSourceRegistry.shared identifierForURL:[NSURL URLWithString:urlString]]];
    if ([job.versionID isEqual:@"1.21.11-forge-61.2.4"]) request.sha1 = @"d110e0020d37995f8d7bf92fb6b90b0aa34ec4c2";
    if ([job.versionID isEqual:@"1.21.11-forge-61.2.5"]) request.sha1 = @"74513382a8b92ca003530a4300318d355132b0e1";
    request.customVerifier = ^BOOL(NSString *path) {
        if (!json) {
            UZKArchive *archive = [[UZKArchive alloc] initWithPath:path error:nil];
            NSData *data = [archive extractDataFromFile:@"install_profile.json" error:nil];
            NSDictionary *info = PJLoaderJSONDictionary(data);
            if (!info) return NO;
            if (!info[@"json"]) return info[@"versionInfo"] != nil;
            NSString *entry = info[@"json"];
            if (![entry isKindOfClass:NSString.class]) return NO;
            if ([entry hasPrefix:@"/"]) entry = [entry substringFromIndex:1];
            return [job matchesManifest:PJLoaderJSONDictionary([archive extractDataFromFile:entry error:nil])];
        }
        NSDictionary *metadata = parseJSONFromFile(path);
        return [PJLaunchCoordinator validIdentifier:metadata[@"id"]] && [metadata[@"inheritsFrom"] isEqual:minecraftVersion] &&
            [metadata[@"mainClass"] isKindOfClass:NSString.class] && [metadata[@"mainClass"] length] &&
            [metadata[@"libraries"] isKindOfClass:NSArray.class] && [metadata[@"libraries"] count];
    };
    __weak typeof(self) weakSelf = self;
    __weak PJDownloadRequest *weakRequest = request;
    request.completion = ^(BOOL success, NSError *error) {
        typeof(self) owner = weakSelf;
        if (!owner || !weakRequest || owner.loaderInstallTask != weakRequest) return;
        if (success && !json && [identity isEqual:owner.selectedDownloadIdentifier] &&
            [root isEqual:@(PocketJGetEnv("POCKETJ_GAME_DIR"))]) {
            [owner prepareLoaderDependenciesForInstaller:target root:root identity:identity task:weakRequest completion:^(NSString *failure) {
                typeof(self) current = weakSelf;
                if (!current || current.loaderInstallTask != weakRequest) return;
                [current.downloadActivity finish:failure == nil];
                current.loaderInstallTask = nil;
                current.activeDownloadIdentifier = nil;
                current.activeTaskRequiresDownload = NO;
                [current setInteractionEnabled:YES forDownloading:YES];
                [current postTaskActive:NO];
                if (![current isCurrentLoaderJob:job]) { current.loaderJob = nil; return; }
                if (failure) {
                    [current loaderFailed:failure job:job];
                    return;
                }
                // Reusing a valid patched client after repairing a Maven file needs no JVM.
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
                    NSString *issue = job.invalidFile;
                    dispatch_async(dispatch_get_main_queue(), ^{
                        if (current.loaderJob != job) return;
                        if (![current isCurrentLoaderJob:job]) { current.loaderJob = nil; return; }
                        if (!issue) [current acceptVerifiedLoader:job];
                        else [current presentPendingLoaderInstallerAtPath:target loader:loader minecraftVersion:minecraftVersion loaderVersion:loaderVersion];
                    });
                });
            }];
            return;
        }
        [owner.downloadActivity finish:success];
        owner.loaderInstallTask = nil;
        owner.activeDownloadIdentifier = nil;
        owner.activeTaskRequiresDownload = NO;
        [owner setInteractionEnabled:YES forDownloading:YES];
        [owner postTaskActive:NO];
        if (![identity isEqual:owner.selectedDownloadIdentifier] || ![root isEqual:@(PocketJGetEnv("POCKETJ_GAME_DIR"))]) { owner.loaderJob = nil; return; }
        if (!success) {
            if (job) {
                NSString *reason = error.localizedDescription ?: localize(@"加载器下载或校验失败。",nil);
                if ([loader isEqual:@"forge"] && [error.domain isEqual:@"PocketJ.Download"] && (error.code == 404 || error.code == 410)) {
                    reason = [NSString stringWithFormat:localize(@"Forge %@ 的安装器在所选下载源不可用。旧版本可能仍列在索引中，但没有可下载的安装器。请选择同一 Minecraft 版本下的其他 Forge 构建。",nil), artifact];
                }
                [owner loaderFailed:reason job:job];
                return;
            }
            showDialog(localize(@"加载器安装失败", nil), error.localizedDescription ?: localize(@"加载器文件校验失败。", nil));
            return;
        }
        NSDictionary *metadata = parseJSONFromFile(target);
        NSString *versionID = metadata[@"id"];
        if (![PJLaunchCoordinator validIdentifier:versionID]) {
            showDialog(localize(@"加载器安装失败", nil), localize(@"加载器版本无效。", nil));
            return;
        }
        NSString *path = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"versions/%1$@/%1$@.json", versionID]];
        NSError *saveError = nil;
        [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:&saveError];
        if (!saveError) saveError = saveJSONToFile(metadata, path);
        if (saveError) { showDialog(localize(@"加载器安装失败", nil), saveError.localizedDescription); return; }
        [PLProfiles.current updateSelectedProfileWithValues:@{@"lastVersionId":versionID, @"pocketjLoaderInstallPending":@NO, @"pocketjResourcesVerified":@NO}];
        [NSNotificationCenter.defaultCenter postNotificationName:@"LauncherProfilesDidChangeNotification" object:nil];
        [owner launchMinecraft:nil];
    };
    self.preparedMappings = NO;
    self.dependencyProgress = 0;
    request.progress = ^(double fraction) {
        typeof(self) owner = weakSelf;
        if (owner.loaderInstallTask != weakRequest || owner.loaderDependencyRequests.count) return;
        owner.dependencyProgress = fraction;
        [owner postTaskActive:YES];
    };
    self.loaderInstallTask = request;
    self.launchTaskPhase = localize(@"正在下载模组加载器…", nil);
    [self postTaskActive:YES];
    [PocketJDownloadManager.shared enqueueRequest:request];
}

// Manual inspection only. Play uses the verified download pipeline instead.
- (void)auditForPresenter:(UIViewController *)presenter metadata:(NSDictionary *)metadata
                     root:(NSString *)root identity:(NSString *)identity {
    if (self.auditBusy) return;
    self.auditBusy = YES;
    UIAlertController *progress = [UIAlertController alertControllerWithTitle:localize(@"正在校验游戏文件…", nil)
        message:localize(@"仅检查清单中的核心、依赖和资源，不会改动文件。", nil) preferredStyle:UIAlertControllerStyleAlert];
    [presenter presentViewController:progress animated:YES completion:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            NSDictionary *issues = [PJResourceAudit auditMetadata:metadata root:root];
            NSArray *paths = [issues.allKeys sortedArrayUsingSelector:@selector(compare:)];
            dispatch_async(dispatch_get_main_queue(), ^{
                [progress dismissViewControllerAnimated:YES completion:^{
                    self.auditBusy = NO;
                    if (![identity isEqual:self.selectedDownloadIdentifier] || !presenter.view.window) return;
                    if (paths.count) [self presentIssues:issues paths:paths offset:0 root:root identity:identity presenter:presenter];
                    else showDialog(localize(@"完整校验", nil), localize(@"可校验的文件未发现异常。", nil));
                }];
            });
        });
    }];
}

- (void)presentIssues:(NSDictionary *)issues paths:(NSArray<NSString *> *)paths offset:(NSUInteger)offset
                 root:(NSString *)root identity:(NSString *)identity presenter:(UIViewController *)presenter {
    UIAlertController *list = [UIAlertController alertControllerWithTitle:[NSString stringWithFormat:localize(@"%lu 个文件需要检查", nil), (unsigned long)paths.count]
        message:localize(@"点文件查看路径并单独修复。自定义文件可以保留。", nil) preferredStyle:UIAlertControllerStyleAlert];
    NSUInteger end = MIN(paths.count, offset + 8);
    for (NSUInteger i = offset; i < end; i++) {
        NSString *relative = paths[i];
        NSDictionary *item = issues[relative];
        [list addAction:[UIAlertAction actionWithTitle:relative.lastPathComponent style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSURL *url = [item[@"url"] isKindOfClass:NSString.class] ? [NSURL URLWithString:item[@"url"]] : nil;
            NSString *source = [PocketJSourceRegistry.shared identifierForURL:url];
            BOOL allowed = source.length && [url.scheme isEqual:@"https"] && !url.user && !url.password &&
                (item[@"sha1"] || item[@"sha256"]) && ![relative.pathComponents containsObject:@".."];
            NSMutableDictionary *profile = PLProfiles.current.selectedProfile;
            BOOL regenerate = [item[@"installerProduct"] boolValue] &&
                [@[@"forge", @"neoforge"] containsObject:profile[@"pocketjLoader"] ?: @""];
            NSString *note = regenerate ? localize(@"将自动补齐依赖并重新生成此文件。", nil) : allowed ? localize(@"只替换这个文件，可能影响共用它的实例。校验通过后才会覆盖。", nil) : localize(@"没有可信下载地址或校验值，请手动检查。", nil);
            UIAlertController *confirm = [UIAlertController alertControllerWithTitle:localize(@"文件缺失或校验失败", nil)
                message:[NSString stringWithFormat:@"%@\n\n%@", relative, note] preferredStyle:UIAlertControllerStyleAlert];
            if (regenerate) [confirm addAction:[UIAlertAction actionWithTitle:localize(@"自动修复", nil)
                style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                    if (![identity isEqual:self.selectedDownloadIdentifier] || self.jitEnabling || self.auditBusy) return;
                    [self installPendingLoaderForProfile:profile sender:nil forceInstaller:YES];
                }]];
            if (allowed && !regenerate) [confirm addAction:[UIAlertAction actionWithTitle:localize(@"只重新下载此文件", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                if (self.task || self.loaderInstallTask || self.jitEnabling || self.auditBusy || ![identity isEqual:self.selectedDownloadIdentifier]) return;
                NSString *path = [root stringByAppendingPathComponent:relative];
                NSString *parent = path.stringByDeletingLastPathComponent.stringByResolvingSymlinksInPath;
                NSString *directory = relative.pathComponents.firstObject;
                NSString *shared = [directory isEqual:@"libraries"] ? [PocketJSharedResources sharedLibraryRootForHome:nil] :
                    [directory isEqual:@"assets"] ? [PocketJSharedResources sharedAssetRootForHome:nil] : nil;
                NSString *expected = [root.stringByResolvingSymlinksInPath stringByAppendingPathComponent:directory];
                BOOL inside = [parent isEqual:expected] || [parent hasPrefix:[expected stringByAppendingString:@"/"]] ||
                    (shared.length && ([parent isEqual:shared.stringByResolvingSymlinksInPath] ||
                    [parent hasPrefix:[shared.stringByResolvingSymlinksInPath stringByAppendingString:@"/"]]));
                if (!inside) { showDialog(relative, localize(@"目标路径不在游戏目录内。", nil)); return; }
                PJDownloadRequest *request = [[PJDownloadRequest alloc] initWithIdentifier:[@"repair:" stringByAppendingString:path]
                    remoteURL:url.absoluteString localPath:path sourceIdentifier:source];
                request.sha1 = item[@"sha1"];
                request.sha256 = item[@"sha256"];
                request.expectedSize = @([item[@"size"] longLongValue]);
                self.auditBusy = YES;
                UIAlertController *status = [UIAlertController alertControllerWithTitle:localize(@"正在修复", nil) message:relative.lastPathComponent preferredStyle:UIAlertControllerStyleAlert];
                __weak PJDownloadRequest *weakRequest = request;
                [status addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
                    PJDownloadRequest *active = weakRequest;
                    if (active) [PocketJDownloadManager.shared cancelRequest:active];
                    self.auditBusy = NO;
                }]];
                request.completion = ^(BOOL ok, NSError *error) {
                    if (weakRequest.cancelled) return;
                    self.auditBusy = NO;
                    [status dismissViewControllerAnimated:YES completion:^{
                        showDialog(relative.lastPathComponent, ok ? localize(@"已修复并通过校验。", nil) : error.localizedDescription);
                    }];
                };
                [presenter presentViewController:status animated:YES completion:^{ [PocketJDownloadManager.shared enqueueRequest:request]; }];
            }]];
            [confirm addAction:[UIAlertAction actionWithTitle:localize(@"返回", nil) style:UIAlertActionStyleCancel handler:^(UIAlertAction *action) {
                [self presentIssues:issues paths:paths offset:offset root:root identity:identity presenter:presenter];
            }]];
            [presenter presentViewController:confirm animated:YES completion:nil];
        }]];
    }
    if (paths.count > 8) [list addAction:[UIAlertAction actionWithTitle:localize(@"下一页", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        [self presentIssues:issues paths:paths offset:end % paths.count root:root identity:identity presenter:presenter];
    }]];
    [list addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:list animated:YES completion:nil];
}

- (void)launchMinecraft:(UIButton *)sender {
    if (self.auditBusy || self.loaderJob || self.loaderInstallTask || self.jitEnabling) return;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        NSString *identity = self.selectedDownloadIdentifier;
        __weak typeof(self) owner = self;
        self.foregroundContinuation = ^{
            if ([identity isEqual:owner.selectedDownloadIdentifier] && !owner.task) [owner launchMinecraft:nil];
        };
        return;
    }
    if (PocketJLoaderJVMUsed()) { showDialog(localize(@"需要重新打开 PocketJ",nil),localize(@"本次安装使用的 Java 已结束，请重新打开应用后启动游戏。",nil)); return; }
    if (!self.versionTextField.hasText) {
        [self.versionTextField becomeFirstResponder];
        return;
    }

    if (BaseAuthenticator.current == nil) {
        // Present the account selector if none selected
        UIViewController *view = [(UINavigationController *)self.splitViewController.viewControllers[0]
        viewControllers][0];
        [view performSelector:@selector(selectAccount:) withObject:sender];
        return;
    }

    NSMutableDictionary *selectedProfile = PLProfiles.current.selectedProfile;
    NSDictionary *pendingModpack = [selectedProfile[@"pocketjPendingModpack"]
        isKindOfClass:NSDictionary.class]
        ? (NSDictionary *)selectedProfile[@"pocketjPendingModpack"] : nil;
    if ([selectedProfile[@"pocketjManualImports"] count]) {
        [self showManualImports:selectedProfile[@"pocketjManualImports"]];
        return;
    }
    if (pendingModpack) {
        [self downloadPendingModpack:pendingModpack];
        return;
    }
    if ([selectedProfile[@"pocketjLoaderInstallPending"] boolValue]) {
        [self installPendingLoaderForProfile:selectedProfile sender:sender];
        return;
    }

    PJLoaderInstallCoordinator *check = [[PJLoaderInstallCoordinator alloc] initAt:@(PocketJGetEnv("POCKETJ_GAME_DIR"))
        identity:self.selectedDownloadIdentifier profile:selectedProfile repair:YES];
    if (!check) { [self launchPreparedProfile:sender]; return; }
    self.loaderJob = check;
    self.activeDownloadIdentifier = self.selectedDownloadIdentifier;
    self.launchTaskPhase = localize(@"正在检查加载器…",nil);
    [self postTaskActive:YES];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSString *issue = check.invalidFile;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.loaderJob != check) return;
            self.loaderJob = nil;
            self.activeDownloadIdentifier = nil;
            [self postTaskActive:NO];
            if (![self isCurrentLoaderJob:check]) return;
            if (issue || ![check.versionID isEqual:PLProfiles.current.selectedProfile[@"lastVersionId"]]) {
                [self verifyOrPrepareLoader:check];
            } else [self launchPreparedProfile:sender];
        });
    });
}

- (void)launchPreparedProfile:(UIButton *)sender {
    NSMutableDictionary *selectedProfile = PLProfiles.current.selectedProfile;
    NSString *versionId = selectedProfile[@"lastVersionId"];
    if ([versionId isEqual:@"latest-release"] || [versionId isEqual:@"latest-snapshot"]) {
        versionId = selectedProfile[@"pocketjPinnedVersion"] ?: getPrefObject(
            [versionId isEqual:@"latest-release"] ? @"internal.latest_version.release" : @"internal.latest_version.snapshot");
    }
    if (![PJLaunchCoordinator validIdentifier:versionId]) {
        showDialog(localize(@"无法启动此实例", nil), localize(@"请先选择有效的游戏版本。", nil));
        return;
    }
    NSString *instanceRoot = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
    PJInstanceSnapshot *snapshot = [PJInstanceManager.defaultManager captureSnapshotForInstanceAtPath:instanceRoot];
    NSError *resourceError = nil;
    if (snapshot && ![PJInstanceManager.defaultManager prepareSharedResourcesAtInstance:instanceRoot variantDir:snapshot.gameDirectory error:&resourceError]) {
        showDialog(localize(@"无法共享实例资源", nil), resourceError.localizedDescription);
        return;
    }
    self.deferGameLaunchAfterJITEnable = !isJITEnabled(NO);
    NSString *identity = self.selectedDownloadIdentifier;
    // A local client jar does not mean the batch finished. Resume is an
    // installation action, never permission to start a game JVM.
    if (self.selectedProfileHasInterruptedDownload || self.selectedProfileNeedsDownload) {
        [self installVersion:versionId maintenance:YES coreOnly:NO];
        return;
    }
    // The downloader verifies the index, dependencies and each asset before
    // reuse. Only its successful, identity-bound completion may request JIT.
    if (getPrefBool(@"general.audit_on_launch")) {
        [self installVersion:versionId];
        return;
    }
    NSError *error = nil;
    NSDictionary *metadata = [PJLaunchCoordinator resolveVersion:versionId
        root:@(PocketJGetEnv("POCKETJ_GAME_DIR")) error:&error];
    NSString *issue = metadata ? [PJLaunchCoordinator runtimeIssueForMetadata:metadata
        root:@(PocketJGetEnv("POCKETJ_GAME_DIR"))] : nil;
    if (metadata && !issue) {
        [self invokeAfterJITEnabledForGame:YES handler:^{
            if ([identity isEqual:self.selectedDownloadIdentifier])
                UIKit_launchMinecraftSurfaceVC(self.view.window, metadata);
        }];
        return;
    }
    [self postTaskActive:NO];
    UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"无法启动此实例", nil)
        message:issue ?: localize(@"缺少必要的游戏文件，或本地版本配置无效。", nil) preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"查看详情", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        showDialog(versionId, issue ?: error.localizedDescription);
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"修复实例", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        if ([identity isEqual:self.selectedDownloadIdentifier] && !self.task) [self installVersion:versionId maintenance:YES coreOnly:NO];
    }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:alert animated:YES completion:nil];
    return;
}

- (void)presentMaintenanceFrom:(UIViewController *)presenter {
    NSDictionary *profile = PLProfiles.current.selectedProfile;
    NSString *version = profile[@"lastVersionId"];
    if ([version hasPrefix:@"latest-"]) version = profile[@"pocketjPinnedVersion"];
    if (![PJLaunchCoordinator validIdentifier:version] || self.task || self.loaderJob || self.loaderInstallTask || self.jitEnabling || profile[@"pocketjPendingModpack"]) {
        showDialog(localize(@"暂时无法检查", nil), localize(@"请先选择已安装的实例，完成或取消当前任务。", nil));
        return;
    }
    NSString *identity = self.selectedDownloadIdentifier;
    NSString *root = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
    UIAlertController *menu = [UIAlertController alertControllerWithTitle:version
        message:localize(@"检查只读取本地文件。修复会下载缺失或损坏的文件，完成后不会自动启动。", nil) preferredStyle:UIAlertControllerStyleAlert];
    for (NSString *title in @[localize(@"快速检查", nil), localize(@"完整校验", nil)]) {
        BOOL full = [title isEqual:localize(@"完整校验", nil)];
        [menu addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                NSError *error = nil;
                NSDictionary *metadata = [PJLaunchCoordinator resolveVersion:version root:root error:&error];
                NSString *issue = metadata ? [PJLaunchCoordinator runtimeIssueForMetadata:metadata root:root] : nil;
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (![identity isEqual:self.selectedDownloadIdentifier]) return;
                    if (metadata && full) [self auditForPresenter:presenter metadata:metadata root:root identity:identity];
                    else showDialog(title, issue ?: error.localizedDescription ?: localize(@"版本配置、客户端和运行目录可用。未进行完整校验。", nil));
                });
            });
        }]];
    }
    for (NSString *title in @[localize(@"修复实例", nil), localize(@"重新下载游戏核心", nil)]) {
        BOOL core = [title isEqual:localize(@"重新下载游戏核心", nil)];
        [menu addAction:[UIAlertAction actionWithTitle:title style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            if (![identity isEqual:self.selectedDownloadIdentifier] || self.task || self.loaderInstallTask || self.jitEnabling) return;
            presenter.tabBarController.selectedIndex = 0;
            if (!core && [PJLoaderInstallCoordinator handles:profile[@"pocketjLoader"]] && [profile[@"pocketjLoaderVersion"] length]) {
                [self installPendingLoaderForProfile:profile.mutableCopy sender:nil forceInstaller:YES];
            } else [self installVersion:version maintenance:YES coreOnly:core];
        }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [presenter presentViewController:menu animated:YES completion:nil];
}

- (void)installVersion:(NSString *)versionId {
    [self installVersion:versionId maintenance:NO coreOnly:NO];
}

- (void)installVersion:(NSString *)versionId maintenance:(BOOL)maintenance coreOnly:(BOOL)coreOnly {

    [self setInteractionEnabled:NO forDownloading:YES];
    NSDictionary *object = [remoteVersionList filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"(id == %@)", versionId]].firstObject;
    if (!object) {
        object = @{
            @"id": versionId,
            @"type": @"custom"
        };
    }

    self.task = [MinecraftResourceDownloadTask new];
    self.task.maintenance = maintenance;
    self.task.coreOnly = coreOnly;
    self.downloadPlanResolved = NO;
    self.launchTaskPhase = localize(@"正在检查完整性…", nil);
    self.currentTaskPaused = NO;
    self.activeDownloadIdentifier = self.selectedDownloadIdentifier;
    self.activeTaskRequiresDownload = YES;
    MinecraftResourceDownloadTask *downloadTask = self.task;
    [self bindStageCompletion:downloadTask];
    [self markSelectedDownloadInterrupted];
    __weak typeof(self) weakSelf = self;
    NSString *repairIdentity = self.selectedDownloadIdentifier;
    if (!coreOnly) downloadTask.installerProductFailure = ^(NSString *coordinate) {
        typeof(self) owner = weakSelf;
        if (!owner || ![repairIdentity isEqual:owner.selectedDownloadIdentifier] || owner.task || owner.loaderInstallTask) return;
        NSMutableDictionary *profile = PLProfiles.current.selectedProfile;
        NSMutableDictionary *installerProfile = [profile mutableCopy];
        NSArray<NSString *> *parts = [coordinate componentsSeparatedByString:@":"];
        // Use the exact Forge artifact from the failed manifest; migrated profiles
        // may still carry an old or missing loader version.
        if (parts.count >= 3 && [parts[0] isEqual:@"net.minecraftforge"] && [parts[1] isEqual:@"forge"]) {
            NSRange separator = [parts[2] rangeOfString:@"-"];
            if (separator.location != NSNotFound) {
                installerProfile[@"pocketjLoader"] = @"forge";
                installerProfile[@"pocketjMinecraftVersion"] = [parts[2] substringToIndex:separator.location];
                installerProfile[@"pocketjLoaderVersion"] = parts[2];
            }
        } else if (parts.count >= 3 && [parts[0] isEqual:@"net.neoforged"] && [parts[1] isEqual:@"neoforge"]) {
            installerProfile[@"pocketjLoader"] = @"neoforge";
            installerProfile[@"pocketjLoaderVersion"] = parts[2];
        }
        NSString *loader = installerProfile[@"pocketjLoader"];
        if ([PJLoaderInstallCoordinator handles:loader] && !owner.jitEnabling && !owner.auditBusy) {
            [owner installPendingLoaderForProfile:installerProfile sender:nil forceInstaller:YES];
        } else showDialog(localize(@"无法识别加载器版本",nil),coordinate);
    };
    downloadTask.downloadPlanReady = ^(BOOL needsDownload) {
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf.task != downloadTask) return;
            weakSelf.activeTaskRequiresDownload = needsDownload;
            weakSelf.downloadPlanResolved = YES;
            weakSelf.launchTaskPhase = needsDownload
                ? localize(@"正在下载 Minecraft…", nil)
                : localize(@"完整性检查完成", nil);
            // Refresh pause/details visibility from the kernel's actual plan.
            [weakSelf postTaskActive:YES];
        });
    };
    [self postTaskActive:YES];
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        downloadTask.handleError = ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                if (weakSelf.task != downloadTask) {
                    return;
                }
                [weakSelf setInteractionEnabled:YES forDownloading:YES];
                weakSelf.task = nil;
                weakSelf.loaderJob = nil;
                weakSelf.currentTaskPaused = NO;
                if (!weakSelf.activeTaskRequiresDownload) {
                    [weakSelf clearSelectedDownloadInterrupted];
                }
                weakSelf.activeTaskRequiresDownload = NO;
                weakSelf.activeDownloadIdentifier = nil;
                weakSelf.progressVC = nil;
                [weakSelf postTaskActive:NO];
            });
        };
        // The libraries and the assets are shared by every instance. An
        // instance that still keeps its own copy is migrated once, before the
        // files are used. A failed migration leaves the instance as it was.
        if (!maintenance) [self migrateInstanceToSharedResources:downloadTask.gameRoot];
        [downloadTask downloadVersion:object];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.task != downloadTask || downloadTask.progress.cancelled) {
                return;
            }
            self.progressViewMain.observedProgress = downloadTask.progress;
            [downloadTask.progress addObserver:self
                forKeyPath:@"fractionCompleted"
                options:NSKeyValueObservingOptionInitial
                context:ProgressObserverContext];
        });
    });
}

/// Move the libraries and the assets of the selected instance into the shared
/// root. The instance keeps working when the migration is not possible.
- (void)migrateInstanceToSharedResources:(NSString *)path {
    if (!path.length) return;
    if (![PocketJSharedResources instanceNeedsSharedMigration:path]) return;
    NSError *error = nil;
    if (![PocketJSharedResources migrateInstanceAtPath:path error:&error]) {
        NSLog(@"[Shared Resources] Migration skipped: %@", error.localizedDescription);
    }
}

- (void)downloadPendingModpack:(NSDictionary *)pending {
    if (self.task) return;
    NSString *source = pending[@"source"];
    BOOL local=[source hasPrefix:@"local-"];
    ModpackAPI *api = ([source isEqualToString:@"modrinth"] || [source isEqual:@"local-modrinth"])
        ? [ModrinthAPI new] : (([source isEqual:@"curseforge"] || [source isEqual:@"local-curseforge"]) ? [CurseForgeAPI new]:nil);
    api.archiveRootPrefix=pending[@"rootPrefix"];
    NSDictionary *detail = [pending[@"detail"] isKindOfClass:NSDictionary.class]
        ? pending[@"detail"] : nil;
    if (!api || (!local && !detail)) {
        showDialog(localize(@"整合包配置无效", nil),
            localize(@"请删除该待下载项后重新从在线整合包添加。", nil));
        return;
    }
    [self setInteractionEnabled:NO forDownloading:YES];
    self.task = [MinecraftResourceDownloadTask new];
    self.downloadPlanResolved = YES;
    self.launchTaskPhase = localize(@"正在下载并解析整合包…", nil);
    self.currentTaskPaused = NO;
    self.activeDownloadIdentifier = self.selectedDownloadIdentifier;
    self.activeTaskRequiresDownload = YES;
    [self markSelectedDownloadInterrupted];
    [self postTaskActive:YES];
    MinecraftResourceDownloadTask *downloadTask = self.task;
    [self bindStageCompletion:downloadTask];
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(DISPATCH_QUEUE_PRIORITY_DEFAULT, 0), ^{
        downloadTask.handleError = ^{
            dispatch_async(dispatch_get_main_queue(), ^{
                if (weakSelf.task != downloadTask) return;
                [weakSelf setInteractionEnabled:YES forDownloading:YES];
                weakSelf.task = nil;
                weakSelf.currentTaskPaused = NO;
                weakSelf.activeTaskRequiresDownload = NO;
                weakSelf.activeDownloadIdentifier = nil;
                weakSelf.progressVC = nil;
                [weakSelf postTaskActive:NO];
            });
        };
        if (local) {
            NSString *package=pending[@"package"];
            if (![package isEqual:@".pocketj-cache/imported.zip"]) { [downloadTask finishDownloadWithErrorString:@"Invalid local modpack package path."]; return; }
            [downloadTask installLocalModpackFromAPI:api package:[downloadTask.gameRoot stringByAppendingPathComponent:package]];
        } else [downloadTask downloadModpackFromAPI:api detail:detail atIndex:0];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (weakSelf.task != downloadTask || downloadTask.progress.cancelled) return;
            weakSelf.progressViewMain.observedProgress = downloadTask.progress;
            [downloadTask.progress addObserver:weakSelf
                forKeyPath:@"fractionCompleted"
                options:NSKeyValueObservingOptionInitial
                context:ProgressObserverContext];
        });
    });
}

- (void)performInstallOrShowDetails:(id)sender {
    BOOL usesBarButtonItem = [sender isKindOfClass:UIBarButtonItem.class];
    if (self.task && !self.hasActiveLaunchTask) {
        // The selected instance changed outside the launch page. A task may
        // never be reused for another instance, even when both profiles happen
        // to have the same name.
        [self cancelCurrentLaunchTask];
    }
    if (self.task) {
        if (!self.progressVC) {
            UIViewController *vc = [[DownloadProgressViewController alloc] initWithTask:self.task];
            self.progressVC = [[UINavigationController alloc] initWithRootViewController:vc];
        } else if (self.progressVC.popoverPresentationController._isDismissing) {
            // FIXME: stock bug? it crashes when users dismisses and presents this vc too fast
            // "UIPopoverPresentationController () should have a non-nil sourceView or barButtonItem set before the presentation occurs."
            return;
        }

        if (self.traitCollection.horizontalSizeClass ==
                UIUserInterfaceSizeClassRegular) {
            // Preserve the compact anchored popover on genuinely wide layouts.
            self.progressVC.modalPresentationStyle =
                UIModalPresentationPopover;
            if (usesBarButtonItem) {
                self.progressVC.popoverPresentationController.barButtonItem =
                    sender;
            } else {
                self.progressVC.popoverPresentationController.sourceView =
                    sender;
                self.progressVC.popoverPresentationController.sourceRect =
                    ((UIView *)sender).bounds;
            }
        } else {
            // Compact-width iPhones use the stock half-height sheet. iOS 14
            // falls back to its native page sheet because detents start at 15.
            self.progressVC.modalPresentationStyle =
                UIModalPresentationPageSheet;
            self.progressVC.preferredContentSize =
                CGSizeMake(self.view.bounds.size.width, 440);
            if (@available(iOS 15.0, *)) {
                UISheetPresentationController *sheet =
                    self.progressVC.sheetPresentationController;
                // A half-height card the user can pull up to the full screen.
                // The details of a long download, the file list and the
                // remaining time do not fit in the medium detent.
                sheet.detents = @[
                    UISheetPresentationControllerDetent.mediumDetent,
                    UISheetPresentationControllerDetent.largeDetent
                ];
                sheet.selectedDetentIdentifier =
                    UISheetPresentationControllerDetentIdentifierMedium;
                sheet.prefersGrabberVisible = YES;
                sheet.prefersScrollingExpandsWhenScrolledToEdge = YES;
                sheet.prefersEdgeAttachedInCompactHeight = YES;
                if (@available(iOS 16.0, *)) {
                    sheet.largestUndimmedDetentIdentifier =
                        UISheetPresentationControllerDetentIdentifierMedium;
                }
            }
        }
        [self presentViewController:self.progressVC animated:YES completion:nil];
    } else {
        if (usesBarButtonItem) {
            sender = ((UIBarButtonItem *)sender).buttonGlassView;
        }
        [self launchMinecraft:sender];
    }
}

- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    if (context != ProgressObserverContext) {
        [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
        return;
    }

    dispatch_async(dispatch_get_main_queue(), ^{
        if (object != self.task.progress) return;
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        if (now - self.lastProgressPaint < 0.15 && self.task.progress.fractionCompleted < 1) return;
        self.lastProgressPaint = now;
        NSProgress *progress = self.task.textProgress;
        NSInteger completed = self.task.progress.totalUnitCount * self.task.progress.fractionCompleted;
        progress.completedUnitCount = completed;
        if (!self.sampleTime || completed < self.sampleBytes) {
            self.sampleTime = now;
            self.sampleBytes = completed;
        } else if (now - self.sampleTime >= 1) {
            NSInteger throughput = (completed - self.sampleBytes) / (now - self.sampleTime);
            progress.throughput = throughput > 0 ? @(throughput) : nil;
            progress.estimatedTimeRemaining = throughput > 0 ? @((progress.totalUnitCount - completed) / throughput) : nil;
            self.sampleBytes = completed;
            self.sampleTime = now;
        }
        self.progressText.text = progress.localizedAdditionalDescription;
        // Keep the home tab in step, otherwise the download looks like it runs
        // somewhere in the background.
        for (UIViewController *child in self.viewControllers) {
            if (![child isKindOfClass:ModernLaunchViewController.class]) continue;
            [(ModernLaunchViewController *)child
                updateDownloadProgress:progress.fractionCompleted
                                 text:progress.localizedAdditionalDescription];
            break;
        }

        if (self.currentTaskPaused) {
            self.launchTaskPhase = localize(@"下载已暂停", nil);
        } else if (self.activeTaskRequiresDownload) {
            NSInteger percent = (NSInteger)llround(progress.fractionCompleted * 100.0);
            self.launchTaskPhase = [self phaseForDownloadTask:self.task
                percent:MAX(0, MIN(percent, 99))];
        }
        [self postTaskActive:YES];

    });
}

// KVO only paints the progress view. Only the sealed batch can advance installation.
- (void)bindStageCompletion:(MinecraftResourceDownloadTask *)task {
    __weak typeof(self) weakSelf = self;
    self.sampleTime = 0;
    self.lastProgressPaint = 0;
    __weak MinecraftResourceDownloadTask *weakTask = task;
    NSString *identity = self.activeDownloadIdentifier;
    task.stageCompletion = ^{
        MinecraftResourceDownloadTask *finished = weakTask;
        typeof(self) owner = weakSelf;
        if (!finished || owner.task != finished || finished.progress.cancelled) return;
        if (![identity isEqual:owner.selectedDownloadIdentifier] ||
            ![finished.gameRoot isEqual:@(PocketJGetEnv("POCKETJ_GAME_DIR"))] ||
            ![finished.profileName isEqual:PLProfiles.current.selectedProfileName]) {
            [owner cancelCurrentLaunchTask];
            return;
        }
        [owner completeInstallStage:finished];
    };
}

- (void)completeInstallStage:(MinecraftResourceDownloadTask *)finished {
    NSMutableDictionary *profile = PLProfiles.current.selectedProfile;
    BOOL package = finished.metadata == nil;
    NSError *error = nil;
    NSDictionary *metadata = nil;
    NSMutableDictionary *next = [profile mutableCopy];
    if (package) {
        if (!next[@"pocketjPendingModpack"]) {
            [finished finishDownloadWithErrorString:localize(@"整合包配置已改变，请重新选择实例。", nil)];
            return;
        }
        for (NSString *key in @[@"lastVersionId", @"pocketjLoader", @"pocketjLoaderVersion", @"pocketjLoaderInstallPending",
            @"pocketjMinecraftVersion", @"pocketjManualImports", @"pocketjManualImportsCount", @"icon"]) {
            next[key] = finished.targetProfile[key];
        }
        next[@"pocketjResourcesVerified"] = @NO;
        if (![next[@"pocketjManualImports"] count]) [next removeObjectForKey:@"pocketjPendingModpack"];
    } else {
        metadata = [PJLaunchCoordinator resolveVersion:finished.metadata[@"id"] root:finished.gameRoot error:&error];
        NSString *issue = metadata && !finished.coreOnly ? [PJLaunchCoordinator runtimeIssueForMetadata:metadata root:finished.gameRoot] : nil;
        if (!metadata || issue) {
            [finished finishDownloadWithErrorString:issue ?: error.localizedDescription];
            return;
        }
        if ([next[@"lastVersionId"] hasPrefix:@"latest-"]) next[@"pocketjPinnedVersion"] = metadata[@"id"];
        if (!finished.coreOnly) next[@"pocketjResourcesVerified"] = @(!self.loaderJob);
    }
    PLProfiles *profiles = PLProfiles.current;
    profiles.profiles[finished.profileName] = next;
    error = saveJSONToFile(profiles.profileDict, profiles.profilePath);
    if (error) {
        profiles.profiles[finished.profileName] = profile;
        [finished finishDownloadWithErrorString:error.localizedDescription];
        return;
    }
    [self.downloadActivity finish:YES];
    if (self.progressViewMain.observedProgress == finished.progress)
        [finished.progress removeObserver:self forKeyPath:@"fractionCompleted" context:ProgressObserverContext];
    self.progressViewMain.observedProgress = nil;
    [self.progressVC dismissViewControllerAnimated:NO completion:nil];
    self.progressVC = nil;
    self.task = nil;
    self.currentTaskPaused = NO;
    self.activeTaskRequiresDownload = NO;
    [self clearSelectedDownloadInterrupted];
    self.activeDownloadIdentifier = nil;
    [self setInteractionEnabled:YES forDownloading:YES];
    [self postTaskActive:NO];
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
        NSString *identity = self.selectedDownloadIdentifier;
        __weak typeof(self) owner = self;
        self.foregroundContinuation = ^{
            if (![identity isEqual:owner.selectedDownloadIdentifier] || owner.task || owner.loaderInstallTask) {
                if (!owner.task && !owner.loaderInstallTask) owner.loaderJob = nil;
                return;
            }
            [owner continueCompletedStage:finished metadata:metadata profile:next package:package];
        };
        return;
    }
    [self continueCompletedStage:finished metadata:metadata profile:next package:package];
}

- (void)continueCompletedStage:(MinecraftResourceDownloadTask *)finished metadata:(NSDictionary *)metadata
                        profile:(NSMutableDictionary *)next package:(BOOL)package {
    if (package) {
        [self reloadProfileList];
        if ([next[@"pocketjManualImports"] count]) {
            [self showManualImports:next[@"pocketjManualImports"]];
            return;
        }
        [self launchMinecraft:nil];
        return;
    }
    NSString *identity = self.selectedDownloadIdentifier;
    if (self.loaderJob) {
        PJLoaderInstallCoordinator *job = self.loaderJob;
        if (![self isCurrentLoaderJob:job]) { self.loaderJob = nil; return; }
        [self downloadLoader:job.job[@"pocketjLoader"] minecraft:job.job[@"pocketjMinecraftVersion"]
            build:job.job[@"pocketjLoaderVersion"] profile:next sender:nil];
        return;
    }
    if (!finished.coreOnly) [self setDownloadState:YES identifier:identity key:LauncherVerifiedCompletesKey];
    NSString *baseID = metadata[@"pocketjClientID"];
    if ([PJLaunchCoordinator validIdentifier:baseID] && ![PocketJSharedResources hasInstalledCoreVersion:baseID]) {
        NSString *root = finished.gameRoot;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
            [PocketJSharedResources registerCoreVersion:baseID fromInstancePath:root inHome:nil error:nil];
        });
    }
    if (finished.maintenance) {
        if (!finished.coreOnly && [PJLoaderInstallCoordinator handles:next[@"pocketjLoader"]]) {
            UIAlertController *ready = [UIAlertController alertControllerWithTitle:localize(@"安装验证完成",nil) message:metadata[@"id"] preferredStyle:UIAlertControllerStyleAlert];
            if (PocketJLoaderJVMUsed()) ready.message = localize(@"请重新打开 PocketJ 后启动游戏。",nil);
            else [ready addAction:[UIAlertAction actionWithTitle:localize(@"开始游戏",nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
                if ([identity isEqual:self.selectedDownloadIdentifier]) [self launchMinecraft:nil];
            }]];
            [ready addAction:[UIAlertAction actionWithTitle:localize(@"完成",nil) style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:ready animated:YES completion:nil];
            return;
        }
        showDialog(localize(@"操作完成", nil), finished.coreOnly ? localize(@"已重新下载客户端文件。", nil) : localize(@"游戏文件已就绪，可以开始游戏。", nil));
        return;
    }
    [self invokeAfterJITEnabledForGame:YES handler:^{
        if ([identity isEqual:self.selectedDownloadIdentifier]) UIKit_launchMinecraftSurfaceVC(self.view.window, metadata);
    }];
}

- (void)receiveNotification:(NSNotification *)notification {
    if (![notification.name isEqualToString:@"InstallModpack"]) {
        return;
    }
    NSDictionary *userInfo = notification.userInfo;
    NSDictionary *detail = userInfo[@"detail"];
    NSUInteger index = [userInfo[@"index"] unsignedLongValue];
    NSArray *urls = detail[@"versionUrls"];
    if (![detail isKindOfClass:NSDictionary.class] || index >= urls.count) {
        showDialog(localize(@"整合包配置无效", nil),
            localize(@"所选版本没有可用的下载文件。", nil));
        return;
    }

    NSString *baseName = [detail[@"title"] isKindOfClass:NSString.class]
        ? detail[@"title"] : localize(@"在线整合包", nil);
    baseName = [baseName stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!baseName.length) baseName = localize(@"在线整合包", nil);

    // A modpack is a standalone instance. Never register it in the currently
    // selected instance's launcher_profiles.json.
    NSString *instancesRoot = [NSString stringWithFormat:@"%s/instances", PocketJGetEnv("POCKETJ_HOME")];
    NSString *safeBaseName = [[baseName stringByReplacingOccurrencesOfString:@"/" withString:@"-"]
        stringByReplacingOccurrencesOfString:@":" withString:@"-"];
    NSString *directoryName = safeBaseName;
    NSUInteger suffix = 2;
    while ([NSFileManager.defaultManager fileExistsAtPath:
        [instancesRoot stringByAppendingPathComponent:directoryName]]) {
        directoryName = [NSString stringWithFormat:@"%@ %lu", safeBaseName,
            (unsigned long)suffix++];
    }
    NSString *instancePath = [instancesRoot stringByAppendingPathComponent:directoryName];
    NSError *directoryError = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:instancePath
        withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
        showDialog(localize(@"无法创建实例", nil), directoryError.localizedDescription);
        return;
    }
    NSString *profileName = baseName;

    id (^valueAt)(NSString *) = ^id(NSString *key) {
        NSArray *values = [detail[key] isKindOfClass:NSArray.class] ? detail[key] : @[];
        return index < values.count ? values[index] : @"";
    };
    NSDictionary *selectedDetail = @{
        @"apiSource": detail[@"apiSource"] ?: @1,
        @"id": detail[@"id"] ?: @"",
        @"title": baseName,
        @"versionNames": @[valueAt(@"versionNames") ?: @""],
        @"mcVersionNames": @[valueAt(@"mcVersionNames") ?: @""],
        @"versionSizes": @[valueAt(@"versionSizes") ?: @0],
        @"versionUrls": @[valueAt(@"versionUrls") ?: @""],
        @"versionSha512s": @[valueAt(@"versionSha512s") ?: @""],
        @"versionHashes": @[valueAt(@"versionHashes") ?: @""]
    };
    NSString *minecraftVersion = valueAt(@"mcVersionNames");
    NSMutableDictionary *profile = [@{
        @"name": profileName,
        @"lastVersionId": minecraftVersion.length ? minecraftVersion : @"latest-release",
        @"gameDir": @".",
        @"pocketjMinecraftVersion": minecraftVersion ?: @"",
        @"pocketjPendingModpack": @{
            @"source": [detail[@"apiSource"] integerValue]==2 ? @"curseforge":@"modrinth",
            @"detail": selectedDetail
        }
    } mutableCopy];
    NSDictionary *profileDatabase = @{
        @"profiles": @{profileName: profile},
        @"selectedProfile": profileName
    };
    NSError *saveError = saveJSONToFile(profileDatabase,
        [instancePath stringByAppendingPathComponent:@"launcher_profiles.json"]);
    if (saveError) {
        showDialog(localize(@"无法创建实例", nil), saveError.localizedDescription);
        return;
    }
    [self reloadProfileList];
    [NSNotificationCenter.defaultCenter
        postNotificationName:@"LauncherProfilesDidChangeNotification" object:nil];
    showDialog(localize(@"已添加整合包", nil),
        localize(@"已登记为待下载实例，请回到启动页统一下载。", nil));
}

- (void)invokeAfterJITEnabled:(dispatch_block_t)handler {
    [self invokeAfterJITEnabledForGame:NO handler:handler];
}

- (void)invokeAfterJITEnabledForGame:(BOOL)launchingGame handler:(dispatch_block_t)handler {
    localVersionList = remoteVersionList = nil;
    PocketJJITMethod method = StikDebugViewController.resolvedJITMethod;
    if (isJITEnabled(method == PocketJJITMethodJailbreak) ||
        (launchingGame && StikDebugViewController.isJailbreakLaunchForced)) {
        self.deferGameLaunchAfterJITEnable = NO;
        [ALTServerManager.sharedManager stopDiscovering];
        handler();
        return;
    }

    if (self.jitEnabling) return;
    self.jitEnabling = YES;
    self.activeDownloadIdentifier = self.selectedDownloadIdentifier;
    self.launchTaskPhase = localize(@"正在开启 JIT…", nil);
    self.progressText.text = self.launchTaskPhase;
    [self postTaskActive:YES];
    [StikDebugViewController requestJITFrom:self completion:^(BOOL success, NSString *message) {
        if (success && launchingGame && self.deferGameLaunchAfterJITEnable) {
            [self showJITReadyFeedbackThen:handler];
            return;
        }
        self.jitEnabling = NO;
        self.launchTaskPhase = nil;
        self.activeDownloadIdentifier = nil;
        self.deferGameLaunchAfterJITEnable = NO;
        [self postTaskActive:NO];
        if (success) {
            [ALTServerManager.sharedManager stopDiscovering];
            handler();
        } else if (message.length) {
            showDialog(localize(@"无法开启 JIT", nil), message);
        }
    }];
}

#pragma mark - UIPopoverPresentationControllerDelegate
- (UIModalPresentationStyle)adaptivePresentationStyleForPresentationController:(UIPresentationController *)controller traitCollection:(UITraitCollection *)traitCollection {
    return UIModalPresentationNone;
}

#pragma mark - UIPickerView stuff
- (void)pickerView:(PLPickerView *)pickerView didSelectRow:(NSInteger)row inComponent:(NSInteger)component {
    NSArray<NSString *> *names = [PLProfiles.current sortedProfileNames];
    if (row < 0 || row >= (NSInteger)names.count) return;
    self.profileSelectedAt = row;
    NSString *name = names[row];
    ((UIImageView *)self.versionTextField.leftView).image = [pickerView imageAtRow:row column:component];
    self.versionTextField.text = name;
    // A reload must never move the user to another instance: only a real
    // change is written.
    if (![PLProfiles.current.selectedProfileName isEqualToString:name]) {
        PLProfiles.current.selectedProfileName = name;
    }
}

- (NSInteger)numberOfComponentsInPickerView:(UIPickerView *)pickerView {
    return 1;
}

- (NSInteger)pickerView:(UIPickerView *)pickerView numberOfRowsInComponent:(NSInteger)component {
    return PLProfiles.current.profiles.count;
}

- (NSString *)pickerView:(UIPickerView *)pickerView titleForRow:(NSInteger)row forComponent:(NSInteger)component {
    NSArray<NSString *> *names = [PLProfiles.current sortedProfileNames];
    if (row < 0 || row >= (NSInteger)names.count) return @"";
    return PLProfiles.current.profiles[names[row]][@"name"] ?: names[row];
}

- (void)pickerView:(UIPickerView *)pickerView enumerateImageView:(UIImageView *)imageView forRow:(NSInteger)row forComponent:(NSInteger)component {
    UIImage *fallbackImage = [[UIImage imageNamed:@"DefaultProfile"] _imageWithSize:CGSizeMake(40, 40)];
    NSArray<NSString *> *names = [PLProfiles.current sortedProfileNames];
    if (row < 0 || row >= (NSInteger)names.count) {
        [imageView setImage:fallbackImage];
        return;
    }
    NSString *urlString = PLProfiles.current.profiles[names[row]][@"icon"];
    [imageView setImageWithURL:[NSURL URLWithString:urlString] placeholderImage:fallbackImage];
}

- (void)versionClosePicker {
    [self.versionTextField endEditing:YES];
    [self pickerView:self.versionPickerView didSelectRow:[self.versionPickerView selectedRowInComponent:0] inComponent:0];
}

#pragma mark - View controller UI mode

- (BOOL)prefersHomeIndicatorAutoHidden {
    return YES;
}

- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    [sidebarViewController updateAccountInfo];
    if (self.globalToolbarItems &&
        ![self.splitViewController isKindOfClass:NSClassFromString(@"ModernLauncherViewController")]) {
        if (!self.viewControllers.firstObject.toolbarItems) {
            self.viewControllers.firstObject.toolbarItems = self.globalToolbarItems;
        }
        // resize textFieldContainer to fit, need dispatch queue or it freezes for some reason...
        dispatch_async(dispatch_get_main_queue(), ^{
            self.versionTextField.superview.frame = CGRectMake(0, 0, MIN(self.view.frame.size.width,self.view.frame.size.height)*0.8 - 40, 36);
        });
    }
}

@end
