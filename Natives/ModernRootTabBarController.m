#import "ModernRootTabBarController.h"
#import "PocketJSymbols.h"

#import "AccountListViewController.h"
#import "PocketJStarPrompt.h"
#import "LauncherNavigationController.h"
#import "LauncherPrefContCfgViewController.h"
#import "LauncherProfilesViewController.h"
#import "ModernLaunchViewController.h"
#import "ModernSettingsViewController.h"
#import "ModernUITheme.h"
#import "PocketJMotion.h"
#import "PocketJUpdateChecker.h"
#import "PocketJUpdatePrompt.h"
#import "stikdebug/StikDebugViewController.h"
#import "utils.h"

// Cross dissolve between tabs; skipped entirely when Reduce Motion is on.
@interface PocketJTabFadeTransition : NSObject <UIViewControllerAnimatedTransitioning>
@end

@implementation PocketJTabFadeTransition
- (NSTimeInterval)transitionDuration:(id<UIViewControllerContextTransitioning>)transitionContext {
    return 0.24;
}
- (void)animateTransition:(id<UIViewControllerContextTransitioning>)transitionContext {
    UIView *container = transitionContext.containerView;
    UIView *from = [transitionContext viewForKey:UITransitionContextFromViewKey];
    UIView *to = [transitionContext viewForKey:UITransitionContextToViewKey];
    UIViewController *toController =
        [transitionContext viewControllerForKey:UITransitionContextToViewControllerKey];
    to.frame = [transitionContext finalFrameForViewController:toController];
    to.alpha = 0.0;
    to.transform = CGAffineTransformMakeScale(0.985, 0.985);
    [container addSubview:to];
    [UIView animateWithDuration:[self transitionDuration:transitionContext]
                          delay:0
                        options:UIViewAnimationOptionCurveEaseOut
                     animations:^{
        to.alpha = 1.0;
        to.transform = CGAffineTransformIdentity;
        from.alpha = 0.0;
    } completion:^(BOOL finished) {
        from.alpha = 1.0;
        to.transform = CGAffineTransformIdentity;
        [transitionContext completeTransition:!transitionContext.transitionWasCancelled];
    }];
}
@end

@interface ModernRootTabBarController () <UITabBarControllerDelegate>
@property(nonatomic) BOOL pendingAutomaticUpdatePrompt;
@property(nonatomic) NSString *automaticallyPromptedTag;
@end

@implementation ModernRootTabBarController

- (void)updateCheckFinished:(NSNotification *)notification {
    if (![notification.userInfo[@"checkFinished"] boolValue] || [notification.userInfo[@"manual"] boolValue]) return;
    self.pendingAutomaticUpdatePrompt = YES;
    [self presentPendingAutomaticUpdate];
}

- (void)presentPendingAutomaticUpdate {
    if (!self.pendingAutomaticUpdatePrompt || !self.viewIfLoaded.window ||
        UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return;
    self.pendingAutomaticUpdatePrompt = NO;
    NSDictionary *release = PocketJUpdateChecker.shared.availableRelease;
    NSString *tag = release[@"tag_name"];
    if (!tag || [tag isEqual:self.automaticallyPromptedTag]) return;
    if ([PocketJUpdateChecker.shared shouldPromptForRelease:release manual:NO]) {
        self.automaticallyPromptedTag = tag;
        [PocketJUpdatePrompt showRelease:release from:self manual:NO];
    }
}

- (void)launcherDidBecomeActive:(NSNotification *)notification {
    if (!self.viewIfLoaded.window) return; // Do not start launcher network checks over a running game.
    self.automaticallyPromptedTag = nil;
    [PocketJUpdateChecker.shared checkForUpdates];
    [self presentPendingAutomaticUpdate];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [self presentPendingAutomaticUpdate];
    // Offered once the shell is on screen, after a session that reached the
    // game and lasted long enough.
    [PocketJStarPrompt presentIfNeededFrom:self];
}

- (void)dealloc { [NSNotificationCenter.defaultCenter removeObserver:self]; }

- (void)openJITSettingsWithConfigurationPrompt:(BOOL)showPrompt {
    if (self.viewControllers.count < 5) return;
    self.selectedIndex = 4;
    UINavigationController *settings =
        (UINavigationController *)self.viewControllers[4];
    if (![settings isKindOfClass:UINavigationController.class]) return;

    void (^openPage)(void) = ^{
        UIViewController *top = settings.topViewController;
        if (![top isKindOfClass:StikDebugViewController.class]) {
            [settings pushViewController:[StikDebugViewController new]
                                animated:YES];
        }
    };
    if (!showPrompt) {
        openPage();
        return;
    }

    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:localize(@"JIT 等待配置", nil)
        message:localize(@"开始游戏前，请先导入本机配对文件并开启 LocalDevVPN。", nil)
        preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"去配置", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            openPage();
        }]];
    [settings.topViewController presentViewController:alert
                                             animated:YES
                                           completion:nil];
}

#pragma mark - UITabBarControllerDelegate

- (id<UIViewControllerAnimatedTransitioning>)tabBarController:(UITabBarController *)tabBarController
    animationControllerForTransitionFromViewController:(UIViewController *)fromVC
                                      toViewController:(UIViewController *)toVC {
    if (PocketJMotion.reduceMotion || fromVC == toVC) return nil;
    return [PocketJTabFadeTransition new];
}

- (void)tabBarController:(UITabBarController *)tabBarController
    didSelectViewController:(UIViewController *)viewController {
    [PocketJMotion selectionHaptic];
}

- (BOOL)shouldAutorotate {
    return YES;
}

- (UIInterfaceOrientationMask)supportedInterfaceOrientations {
    return UIInterfaceOrientationMaskPortrait |
        UIInterfaceOrientationMaskLandscapeLeft |
        UIInterfaceOrientationMaskLandscapeRight;
}

- (UIViewController *)childViewControllerForStatusBarHidden {
    return self.selectedViewController;
}

- (UIViewController *)childViewControllerForStatusBarStyle {
    return self.selectedViewController;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.delegate = self;
    [ModernUITheme applyGlobalAppearance];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateCheckFinished:)
        name:PocketJUpdateAvailabilityDidChangeNotification object:PocketJUpdateChecker.shared];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(launcherDidBecomeActive:)
        name:UIApplicationDidBecomeActiveNotification object:nil];
    // Check once when the launcher UI is created, even if Settings is never opened.
    [PocketJUpdateChecker.shared checkForUpdates];

    LauncherNavigationController *play = [[LauncherNavigationController alloc]
        initWithRootViewController:[ModernLaunchViewController new]];
    play.toolbarHidden = YES;

    UINavigationController *library = [[UINavigationController alloc]
        initWithRootViewController:[LauncherProfilesViewController new]];
    UINavigationController *controls = [[UINavigationController alloc]
        initWithRootViewController:[LauncherPrefContCfgViewController new]];
    UINavigationController *accounts = [[UINavigationController alloc]
        initWithRootViewController:[AccountListViewController new]];
    UINavigationController *settings = [[UINavigationController alloc]
        initWithRootViewController:[ModernSettingsViewController new]];

    play.tabBarItem = [[UITabBarItem alloc] initWithTitle:localize(@"启动", nil)
        image:[UIImage pj_symbolNamed:@"play"]
        selectedImage:[UIImage pj_symbolNamed:@"play.fill"]];
    play.tabBarItem.tag = 0;
    library.tabBarItem = [[UITabBarItem alloc] initWithTitle:localize(@"游戏", nil)
        image:[UIImage pj_symbolNamed:@"square.stack.3d.up"]
        selectedImage:[UIImage pj_symbolNamed:@"square.stack.3d.up.fill"]];
    library.tabBarItem.tag = 1;
    controls.tabBarItem = [[UITabBarItem alloc] initWithTitle:localize(@"控制", nil)
        image:[UIImage pj_symbolNamed:@"gamecontroller"]
        selectedImage:[UIImage pj_symbolNamed:@"gamecontroller.fill"]];
    controls.tabBarItem.tag = 2;
    accounts.tabBarItem = [[UITabBarItem alloc] initWithTitle:localize(@"账户", nil)
        image:[UIImage pj_symbolNamed:@"person.crop.circle"]
        selectedImage:[UIImage pj_symbolNamed:@"person.crop.circle.fill"]];
    accounts.tabBarItem.tag = 3;
    settings.tabBarItem = [[UITabBarItem alloc] initWithTitle:localize(@"设置", nil)
        image:[UIImage pj_symbolNamed:@"gearshape"]
        selectedImage:[UIImage pj_symbolNamed:@"gearshape.fill"]];
    settings.tabBarItem.tag = 4;

    self.viewControllers = @[play, library, controls, accounts, settings];
    self.tabBar.itemPositioning = UITabBarItemPositioningFill;
    self.tabBar.tintColor = [ModernUITheme accentColor];
    self.tabBar.accessibilityIdentifier = @"ModernLauncher.TabBar";

    // Keep the classic pre-iOS-26 tab-bar background and behavior. There are no
    // iOS 18/26 adaptive tab APIs here; UIKit receives the old, plain setup.
    UITabBarAppearance *appearance = [UITabBarAppearance new];
    [appearance configureWithDefaultBackground];
    if (@available(iOS 26.0, *)) {
        // UIKit owns the native Liquid Glass tab bar.
    } else {
        appearance.backgroundEffect = nil;
        appearance.backgroundColor = UIColor.systemBackgroundColor;
    }
    self.tabBar.standardAppearance = appearance;
    if (@available(iOS 15.0, *)) {
        self.tabBar.scrollEdgeAppearance = appearance;
    }
}

@end
