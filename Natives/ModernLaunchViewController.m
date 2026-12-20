#import "Core/PJGameLogs.h"
#include "PocketJEnvironment.h"
#import "ModernLaunchViewController.h"
#import "ModernSettingsViewController.h"
#import "PocketJSymbols.h"

#import "AccountListViewController.h"
#import "authenticator/BaseAuthenticator.h"
#import "LauncherNavigationController.h"
#import "LauncherPreferences.h"
#import "ModernUITheme.h"
#import "PocketJSourceRegistry.h"
#import "PocketJCommunity.h"
#import "PocketJMotion.h"
#import "PocketJUpdateChecker.h"
#import "PocketJUpdatePrompt.h"
#import "PocketJBackgroundManager.h"
#import "PLProfiles.h"
#import "PocketJInstanceVerifier.h"
#import "utils.h"

@interface ModernLaunchViewController ()
@property(nonatomic) UILabel *selectedProfileLabel;
@property(nonatomic) UILabel *selectedVersionLabel;
@property(nonatomic) UILabel *selectedAccountLabel;
@property(nonatomic) UILabel *statusLabel;
@property(nonatomic) UIButton *previousFailure;
@property(nonatomic) UIButton *playButton;
@property(nonatomic) UIButton *runJarButton;
@property(nonatomic) UIButton *pauseButton;
@property(nonatomic) UIButton *detailsButton;
@property(nonatomic) UIStackView *taskActions;
@property(nonatomic) UIProgressView *progressView;
@property(nonatomic) BOOL launchRunning;
@property(nonatomic) BOOL launchPaused;
@property(nonatomic) BOOL hasSelectedInstance;
@property(nonatomic) BOOL hasConfiguredVersion;
@property(nonatomic) BOOL directLaunchWithoutDownload;
@property(nonatomic) UIButton *updateBanner;
@property(nonatomic) UIButton *updateCloseButton;
@property(nonatomic) UIStackView *updateBannerRow;
@property(nonatomic) UIImageView *statusIcon;
@property(nonatomic) UIImageView *cubeView;
@property(nonatomic) UIStackView *contentStack;
@property(nonatomic) UIView *communityRow;
@property(nonatomic) UIButton *communityButton;
@property(nonatomic) UIButton *communityCloseButton;
@property(nonatomic, strong) NSTimer *communityCountdown;
@property(nonatomic) BOOL didPlayIntro;
@property(nonatomic, copy) NSString *statusIconName;
@end

@implementation ModernLaunchViewController

- (void)viewDidLoad {
    [super viewDidLoad];
    // Read cached routing state only; probes are initiated by the user.
    [PocketJSourceRegistry.shared warmUpIfNeeded];
    self.title = localize(@"启动", nil);
    [ModernUITheme styleController:self];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    [self buildV03Interface];
    [NSNotificationCenter.defaultCenter
        addObserver:self
           selector:@selector(launchTaskStateDidChange:)
               name:LauncherTaskStateDidChangeNotification
             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateAppearanceOrRelease:)
        name:PocketJUpdateAvailabilityDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateAppearanceOrRelease:)
        name:PocketJBackgroundDidChangeNotification object:nil];
    [NSNotificationCenter.defaultCenter
        addObserver:self
           selector:@selector(savedProfileDidChange:)
               name:@"LauncherProfilesDidChangeNotification"
             object:nil];
    [NSNotificationCenter.defaultCenter
        addObserver:self
           selector:@selector(communityVisibilityDidChange:)
               name:PocketJCommunityRowVisibilityDidChangeNotification
             object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:YES animated:animated];
    LauncherNavigationController *navigation = (id)self.navigationController;
    if ([navigation respondsToSelector:@selector(reloadProfileList)]) {
        [navigation performSelector:@selector(reloadProfileList)];
    }
    [self setLaunchRunning:navigation.hasActiveLaunchTask];
    [self setLaunchPaused:navigation.isCurrentLaunchTaskPaused];
    [PocketJBackgroundManager.shared applyToView:self.view];
    [self refreshUpdateBanner];
    [self applyCommunityVisibility];
    [self reloadContent];
    NSDictionary *failure = PJGameLogs.lastProblem;
    self.previousFailure.hidden = !failure;
    if (failure) [self.previousFailure setTitle:[NSString stringWithFormat:localize(@"上次启动：%@ · 查看日志 ›",nil),failure[@"reason"] ?: localize(@"异常中断",nil)] forState:UIControlStateNormal];
    if (!self.didPlayIntro) {
        self.didPlayIntro = YES;
        [PocketJMotion revealViews:self.contentStack.arrangedSubviews];
    }
}

// Keep the cards a readable 640 pt column on iPad and in landscape, and clear
// the side safe areas, instead of stretching them edge to edge.
- (void)viewDidLayoutSubviews {
    [super viewDidLayoutSubviews];
    CGFloat width = self.view.bounds.size.width;
    UIEdgeInsets safe = self.view.safeAreaInsets;
    CGFloat column = MAX(0.0, (width - 640.0) / 2.0);
    UIEdgeInsets margins = self.contentStack.layoutMargins;
    CGFloat left = MAX(18.0 + safe.left, column);
    CGFloat right = MAX(18.0 + safe.right, column);
    if (margins.left != left || margins.right != right) {
        margins.left = left;
        margins.right = right;
        self.contentStack.layoutMargins = margins;
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    static BOOL cubeDrawn = NO;
    if (!cubeDrawn) {
        cubeDrawn = YES;
        [PocketJSymbols playEntranceOnImageView:self.cubeView];
    }
}

- (void)viewWillDisappear:(BOOL)animated {
    [super viewWillDisappear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
}

- (void)savedProfileDidChange:(NSNotification *)notification {
    LauncherNavigationController *navigation =
        (LauncherNavigationController *)self.navigationController;
    if ([navigation respondsToSelector:@selector(reloadProfileList)]) {
        [navigation performSelector:@selector(reloadProfileList)];
    }
    [self reloadContent];
}

- (UILabel *)label:(NSString *)text style:(UIFontTextStyle)style {
    UILabel *label = [PocketJFadeLabel new];
    label.text = text;
    label.font = [UIFont preferredFontForTextStyle:style];
    label.adjustsFontForContentSizeCategory = YES;
    label.numberOfLines = 0;
    return label;
}

- (void)buildV03Interface {
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    UIView *glow = [UIView new];
    glow.translatesAutoresizingMaskIntoConstraints = NO;
    glow.userInteractionEnabled = NO;
    glow.backgroundColor = [UIColor.systemGreenColor colorWithAlphaComponent:0.14];
    glow.layer.cornerRadius = 190;
    glow.layer.shadowColor = UIColor.systemGreenColor.CGColor;
    glow.layer.shadowOpacity = 0.24;
    glow.layer.shadowRadius = 85;
    glow.layer.shadowOffset = CGSizeZero;
    [self.view addSubview:glow];

    UIScrollView *scrollView = [UIScrollView new];
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    scrollView.alwaysBounceVertical = YES;
    [self.view addSubview:scrollView];

    UIStackView *content = [UIStackView new];
    content.translatesAutoresizingMaskIntoConstraints = NO;
    content.axis = UILayoutConstraintAxisVertical;
    content.spacing = 18;
    content.layoutMargins = UIEdgeInsetsMake(14, 18, 44, 18);
    content.layoutMarginsRelativeArrangement = YES;
    [scrollView addSubview:content];
    self.contentStack = content;

    self.updateBannerRow = [UIStackView new];
    self.updateBannerRow.axis = UILayoutConstraintAxisHorizontal;
    self.updateBannerRow.alignment = UIStackViewAlignmentCenter;
    self.updateBannerRow.spacing = 8;
    self.updateBannerRow.hidden = YES;
    self.updateBannerRow.alpha = 0.0;
    self.updateBanner = [UIButton buttonWithType:UIButtonTypeSystem];
    self.updateBanner.contentHorizontalAlignment = UIControlContentHorizontalAlignmentLeading;
    self.updateBanner.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    self.updateBanner.titleLabel.numberOfLines = 2;
    [self.updateBanner setImage:[UIImage pj_symbolNamed:@"arrow.down.circle.fill"] forState:UIControlStateNormal];
    self.updateBanner.tintColor = UIColor.systemBlueColor;
    if (@available(iOS 15.0, *)) {
        // A configuration sizes a two-line title correctly; a plain UIButton does not.
        UIButtonConfiguration *banner = [UIButtonConfiguration plainButtonConfiguration];
        banner.image = [UIImage pj_symbolNamed:@"arrow.down.circle.fill"];
        banner.imagePadding = 12;
        banner.contentInsets = NSDirectionalEdgeInsetsMake(14, 16, 14, 16);
        banner.baseForegroundColor = UIColor.systemBlueColor;
        self.updateBanner.configuration = banner;
    } else {
        self.updateBanner.titleLabel.lineBreakMode = NSLineBreakByWordWrapping;
        self.updateBanner.contentEdgeInsets = UIEdgeInsetsMake(14, 16, 14, 16);
        self.updateBanner.titleEdgeInsets = UIEdgeInsetsMake(0, 10, 0, -10);
    }
    self.updateBanner.backgroundColor = ModernUITheme.contentSurfaceBackgroundColor;
    [ModernUITheme styleContinuousButton:self.updateBanner cornerRadius:18];
    [self.updateBanner addTarget:self action:@selector(openAvailableUpdate) forControlEvents:UIControlEventPrimaryActionTriggered];
    [self.updateBannerRow addArrangedSubview:self.updateBanner];
    self.updateCloseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.updateCloseButton setImage:[UIImage pj_symbolNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    self.updateCloseButton.tintColor = UIColor.secondaryLabelColor;
    self.updateCloseButton.accessibilityLabel = localize(@"关闭更新提醒", nil);
    [self.updateCloseButton addTarget:self action:@selector(dismissAvailableUpdate) forControlEvents:UIControlEventPrimaryActionTriggered];
    [self.updateCloseButton.widthAnchor constraintEqualToConstant:44].active = YES;
    [self.updateCloseButton.heightAnchor constraintEqualToConstant:44].active = YES;
    [self.updateBannerRow addArrangedSubview:self.updateCloseButton];
    [content addArrangedSubview:self.updateBannerRow];

    UIVisualEffectView *hero = [ModernUITheme glassViewWithCornerRadius:28 interactive:YES];
    hero.contentView.layoutMargins = UIEdgeInsetsMake(22, 22, 22, 22);
    [content addArrangedSubview:hero];

    UIStackView *heroStack = [UIStackView new];
    heroStack.translatesAutoresizingMaskIntoConstraints = NO;
    heroStack.axis = UILayoutConstraintAxisVertical;
    heroStack.spacing = 14;
    [hero.contentView addSubview:heroStack];

    UIStackView *heroHeader = [UIStackView new];
    heroHeader.axis = UILayoutConstraintAxisHorizontal;
    heroHeader.alignment = UIStackViewAlignmentTop;
    heroHeader.spacing = 12;
    [heroStack addArrangedSubview:heroHeader];

    UIStackView *heading = [UIStackView new];
    heading.axis = UILayoutConstraintAxisVertical;
    heading.spacing = 5;
    [heroHeader addArrangedSubview:heading];

    UILabel *minecraft = [self label:@"MINECRAFT" style:UIFontTextStyleCaption1];
    minecraft.font = [UIFont preferredFontForTextStyle:UIFontTextStyleCaption1];
    minecraft.textColor = UIColor.systemGreenColor;
    [heading addArrangedSubview:minecraft];

    UILabel *javaEdition = [self label:@"Java Edition" style:UIFontTextStyleLargeTitle];
    javaEdition.font = [UIFont systemFontOfSize:34 weight:UIFontWeightBold];
    [heading addArrangedSubview:javaEdition];

    UIView *spacer = [UIView new];
    // Strictly lower than the heading's hugging, so the spacer (not the title
    // stack) absorbs the free width and the cube stays pinned to the trailing edge.
    [spacer setContentHuggingPriority:UILayoutPriorityDefaultLow - 1 forAxis:UILayoutConstraintAxisHorizontal];
    [heading setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    [heroHeader addArrangedSubview:spacer];

    UIVisualEffectView *cubeGlass = [ModernUITheme glassViewWithCornerRadius:18 interactive:NO];
    [heroHeader addArrangedSubview:cubeGlass];
    UIImageView *cube = [[UIImageView alloc] initWithImage:[UIImage pj_symbolNamed:@"cube.fill"]];
    self.cubeView = cube;
    cube.translatesAutoresizingMaskIntoConstraints = NO;
    cube.tintColor = UIColor.systemGreenColor;
    cube.preferredSymbolConfiguration = [UIImageSymbolConfiguration configurationWithPointSize:34 weight:UIImageSymbolWeightSemibold];
    [cubeGlass.contentView addSubview:cube];

    self.selectedProfileLabel = [self label:localize(@"请选择一个游戏版本", nil) style:UIFontTextStyleSubheadline];
    self.selectedProfileLabel.textColor = UIColor.secondaryLabelColor;
    [heroStack addArrangedSubview:self.selectedProfileLabel];

    self.playButton = [UIButton buttonWithType:UIButtonTypeSystem];
    self.playButton.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    [self.playButton addTarget:self action:@selector(togglePlay) forControlEvents:UIControlEventPrimaryActionTriggered];
    if (@available(iOS 15.0, *)) {
        self.playButton.configuration =
            [ModernUITheme primaryButtonConfigurationWithTitle:localize(@"开始游戏", nil)
                                                         image:[UIImage pj_symbolNamed:@"play.fill"]];
    } else {
        [self.playButton setTitle:localize(@"开始游戏", nil) forState:UIControlStateNormal];
        [self.playButton setImage:[UIImage pj_symbolNamed:@"play.fill"] forState:UIControlStateNormal];
        self.playButton.tintColor = UIColor.whiteColor;
        self.playButton.backgroundColor = UIColor.systemGreenColor;
        self.playButton.layer.cornerRadius = 17;
    }
    [ModernUITheme styleContinuousButton:self.playButton cornerRadius:20];
    [self.playButton.heightAnchor constraintEqualToConstant:54].active = YES;
    [heroStack addArrangedSubview:self.playButton];

    // The classic launcher already implements document picking and Java JAR
    // execution. Expose that same kernel action from the modern home screen.
    self.runJarButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.runJarButton addTarget:self action:@selector(runJar)
        forControlEvents:UIControlEventPrimaryActionTriggered];
    if (@available(iOS 15.0, *)) {
        self.runJarButton.configuration =
            [ModernUITheme actionButtonConfigurationWithTitle:localize(@"运行 .jar 文件", nil)
                image:[UIImage pj_symbolNamed:@"doc"]
                tint:UIColor.systemGreenColor
                prominent:NO];
    } else {
        [self.runJarButton setTitle:localize(@"运行 .jar 文件", nil)
            forState:UIControlStateNormal];
        [self.runJarButton setImage:[UIImage pj_symbolNamed:@"doc"]
            forState:UIControlStateNormal];
        self.runJarButton.tintColor = UIColor.systemGreenColor;
        self.runJarButton.backgroundColor = ModernUITheme.contentSurfaceBackgroundColor;
        self.runJarButton.layer.cornerRadius = 14;
    }
    [ModernUITheme styleContinuousButton:self.runJarButton cornerRadius:16];
    [self.runJarButton.heightAnchor constraintGreaterThanOrEqualToConstant:48].active = YES;
    [heroStack addArrangedSubview:self.runJarButton];

    self.taskActions = [UIStackView new];
    self.taskActions.axis = UILayoutConstraintAxisHorizontal;
    self.taskActions.distribution = UIStackViewDistributionFillEqually;
    self.taskActions.spacing = 10;
    self.taskActions.hidden = YES;
    self.taskActions.alpha = 0.0;
    [heroStack addArrangedSubview:self.taskActions];
    if (![ModernUITheme usesNativeLiquidGlass]) {
        [PocketJMotion attachPressFeedbackTo:self.playButton scale:0.97];
        [PocketJMotion attachPressFeedbackTo:self.runJarButton scale:0.97];
    }

    self.pauseButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.pauseButton addTarget:self
                         action:@selector(togglePause)
               forControlEvents:UIControlEventPrimaryActionTriggered];
    self.detailsButton = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.detailsButton addTarget:self
                           action:@selector(showDownloadDetails)
                 forControlEvents:UIControlEventPrimaryActionTriggered];
    if (@available(iOS 15.0, *)) {
        self.pauseButton.configuration =
            [ModernUITheme actionButtonConfigurationWithTitle:localize(@"暂停", nil)
                image:[UIImage pj_symbolNamed:@"pause.fill"]
                tint:UIColor.systemOrangeColor
                prominent:NO];
        self.detailsButton.configuration =
            [ModernUITheme actionButtonConfigurationWithTitle:localize(@"下载进度", nil)
                image:[UIImage pj_symbolNamed:@"list.bullet.rectangle"]
                tint:UIColor.systemBlueColor
                prominent:NO];
    } else {
        [self.pauseButton setTitle:localize(@"暂停", nil)
                          forState:UIControlStateNormal];
        [self.pauseButton setImage:[UIImage pj_symbolNamed:@"pause.fill"]
                         forState:UIControlStateNormal];
        [self.detailsButton setTitle:localize(@"下载进度", nil)
                            forState:UIControlStateNormal];
        [self.detailsButton
            setImage:[UIImage pj_symbolNamed:@"list.bullet.rectangle"]
            forState:UIControlStateNormal];
        self.pauseButton.backgroundColor = UIColor.secondarySystemFillColor;
        self.detailsButton.backgroundColor = UIColor.secondarySystemFillColor;
    }
    [ModernUITheme styleContinuousButton:self.pauseButton cornerRadius:17];
    [ModernUITheme styleContinuousButton:self.detailsButton cornerRadius:17];
    [self.pauseButton.heightAnchor constraintEqualToConstant:44].active = YES;
    [self.detailsButton.heightAnchor constraintEqualToConstant:44].active = YES;
    [self.taskActions addArrangedSubview:self.pauseButton];
    [self.taskActions addArrangedSubview:self.detailsButton];

    UIVisualEffectView *selectionCard =
        [ModernUITheme glassViewWithCornerRadius:22 interactive:YES];
    [content addArrangedSubview:selectionCard];

    UIStackView *selectionStack = [UIStackView new];
    selectionStack.translatesAutoresizingMaskIntoConstraints = NO;
    selectionStack.axis = UILayoutConstraintAxisVertical;
    selectionStack.spacing = 0;
    [selectionCard.contentView addSubview:selectionStack];

    UIButton *profileRow = [self selectionRowWithIcon:@"square.stack.3d.up.fill"
                                                title:localize(@"游戏实例", nil)
                                               action:@selector(openProfilePicker:)];
    self.selectedVersionLabel = [profileRow viewWithTag:7202];
    [selectionStack addArrangedSubview:profileRow];

    UIView *divider = [UIView new];
    divider.backgroundColor = UIColor.separatorColor;
    [divider.heightAnchor constraintEqualToConstant:1.0 / UIScreen.mainScreen.scale].active = YES;
    [selectionStack addArrangedSubview:divider];

    UIButton *accountRow = [self selectionRowWithIcon:@"person.crop.circle.fill"
                                                title:localize(@"当前账户", nil)
                                               action:@selector(openAccountsTab)];
    self.selectedAccountLabel = [accountRow viewWithTag:7202];
    [selectionStack addArrangedSubview:accountRow];

    UIStackView *status = [UIStackView new];
    status.axis = UILayoutConstraintAxisVertical;
    status.spacing = 8;
    [content addArrangedSubview:status];

    UIStackView *statusRow = [UIStackView new];
    statusRow.axis = UILayoutConstraintAxisHorizontal;
    statusRow.alignment = UIStackViewAlignmentCenter;
    statusRow.spacing = 8;
    [status addArrangedSubview:statusRow];
    UIImageView *check = [[UIImageView alloc] initWithImage:[UIImage pj_symbolNamed:@"checkmark.circle.fill"]];
    check.tintColor = UIColor.secondaryLabelColor;
    check.contentMode = UIViewContentModeScaleAspectFit;
    [check.widthAnchor constraintEqualToConstant:20].active = YES;
    [check.heightAnchor constraintEqualToConstant:20].active = YES;
    [check setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [statusRow addArrangedSubview:check];
    self.statusIcon = check;
    self.statusLabel = [self label:localize(@"已选择实例", nil) style:UIFontTextStyleSubheadline];
    self.statusLabel.textColor = UIColor.secondaryLabelColor;
    [self.statusLabel addGestureRecognizer:[[UITapGestureRecognizer alloc] initWithTarget:self action:@selector(showDownloadDetails)]];
    [statusRow addArrangedSubview:self.statusLabel];

    self.progressView = [UIProgressView new];
    self.progressView.progressTintColor = UIColor.systemGreenColor;
    self.progressView.hidden = YES;
    [status addArrangedSubview:self.progressView];

    self.previousFailure = [UIButton buttonWithType:UIButtonTypeSystem];
    self.previousFailure.titleLabel.numberOfLines = 0;
    self.previousFailure.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleFootnote];
    self.previousFailure.titleLabel.adjustsFontForContentSizeCategory = YES;
    self.previousFailure.hidden = YES;
    [self.previousFailure addTarget:self action:@selector(openPreviousFailure) forControlEvents:UIControlEventTouchUpInside];
    [content addArrangedSubview:self.previousFailure];
    [content addArrangedSubview:[self makeCommunityRow]];

    UIImage *homeBrandImage = [UIImage imageNamed:@"PocketJHomeBrand"];
    if (homeBrandImage) {
        UIImageView *homeBrandView = [[UIImageView alloc] initWithImage:homeBrandImage];
        homeBrandView.translatesAutoresizingMaskIntoConstraints = NO;
        homeBrandView.contentMode = UIViewContentModeScaleAspectFit;
        homeBrandView.clipsToBounds = YES;
        homeBrandView.isAccessibilityElement = YES;
        homeBrandView.accessibilityLabel = @"PocketJ Launcher";
        [content addArrangedSubview:homeBrandView];

        CGFloat aspectRatio = homeBrandImage.size.height / MAX(homeBrandImage.size.width, 1.0);
        NSLayoutConstraint *aspectConstraint =
            [homeBrandView.heightAnchor constraintEqualToAnchor:homeBrandView.widthAnchor
                                                     multiplier:aspectRatio];
        aspectConstraint.priority = UILayoutPriorityDefaultHigh;
        aspectConstraint.active = YES;
        [homeBrandView.heightAnchor constraintLessThanOrEqualToConstant:180.0].active = YES;
    }

    [NSLayoutConstraint activateConstraints:@[
        [glow.widthAnchor constraintEqualToConstant:380],
        [glow.heightAnchor constraintEqualToConstant:380],
        [glow.centerXAnchor constraintEqualToAnchor:self.view.trailingAnchor constant:-40],
        [glow.centerYAnchor constraintEqualToAnchor:self.view.topAnchor constant:-40],
        [scrollView.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [scrollView.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [scrollView.topAnchor constraintEqualToAnchor:self.view.topAnchor],
        [scrollView.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor],
        [content.leadingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.leadingAnchor],
        [content.trailingAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.trailingAnchor],
        [content.topAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.topAnchor],
        [content.bottomAnchor constraintEqualToAnchor:scrollView.contentLayoutGuide.bottomAnchor],
        [content.widthAnchor constraintEqualToAnchor:scrollView.frameLayoutGuide.widthAnchor],
        [heroStack.leadingAnchor constraintEqualToAnchor:hero.contentView.layoutMarginsGuide.leadingAnchor],
        [heroStack.trailingAnchor constraintEqualToAnchor:hero.contentView.layoutMarginsGuide.trailingAnchor],
        [heroStack.topAnchor constraintEqualToAnchor:hero.contentView.layoutMarginsGuide.topAnchor],
        [heroStack.bottomAnchor constraintEqualToAnchor:hero.contentView.layoutMarginsGuide.bottomAnchor],
        [cubeGlass.widthAnchor constraintEqualToConstant:60],
        [cubeGlass.heightAnchor constraintEqualToConstant:60],
        [cube.centerXAnchor constraintEqualToAnchor:cubeGlass.contentView.centerXAnchor],
        [cube.centerYAnchor constraintEqualToAnchor:cubeGlass.contentView.centerYAnchor],
        [selectionStack.leadingAnchor constraintEqualToAnchor:selectionCard.contentView.leadingAnchor],
        [selectionStack.trailingAnchor constraintEqualToAnchor:selectionCard.contentView.trailingAnchor],
        [selectionStack.topAnchor constraintEqualToAnchor:selectionCard.contentView.topAnchor constant:4],
        [selectionStack.bottomAnchor constraintEqualToAnchor:selectionCard.contentView.bottomAnchor constant:-4],
    ]];
}

- (void)updateAppearanceOrRelease:(NSNotification *)notification {
    [PocketJBackgroundManager.shared applyToView:self.view];
    [self refreshUpdateBanner];
}

- (void)refreshUpdateBanner {
    NSDictionary *release = PocketJUpdateChecker.shared.availableRelease;
    BOOL visible = release && [PocketJUpdateChecker.shared shouldPromptForRelease:release manual:NO];
    if (self.updateBannerRow.hidden == visible) {
        [UIView animateWithDuration:PocketJMotion.reduceMotion ? 0 : 0.35 delay:0
             usingSpringWithDamping:0.9 initialSpringVelocity:0 options:0
                         animations:^{
            self.updateBannerRow.hidden = !visible;
            self.updateBannerRow.alpha = visible ? 1.0 : 0.0;
            [self.contentStack layoutIfNeeded];
        } completion:nil];
    }
    if (visible) {
        NSString *tag = release[@"tag_name"] ?: @"";
        NSString *bannerText = [NSString stringWithFormat:localize(@"发现新版本 %@\n点按查看更新内容", nil), tag];
        if (@available(iOS 15.0, *)) {
            NSArray<NSString *> *lines = [bannerText componentsSeparatedByString:@"\n"];
            UIButtonConfiguration *banner = self.updateBanner.configuration;
            banner.title = lines.firstObject;
            banner.subtitle = lines.count > 1 ? lines[1] : nil;
            self.updateBanner.configuration = banner;
        } else {
            [self.updateBanner setTitle:bannerText forState:UIControlStateNormal];
        }
    }
}

- (void)dismissAvailableUpdate {
    [PocketJUpdateChecker.shared dismissAvailableRelease];
}

- (void)openAvailableUpdate {
    [PocketJUpdatePrompt showRelease:PocketJUpdateChecker.shared.availableRelease from:self manual:NO];
}

// Sits between the status line and the brand artwork: one tap opens the QR
// sheet for both groups. The trailing close button hides it for good, after a
// short countdown so a mistap can still be seen to take effect.
- (UIView *)makeCommunityRow {
    UIButton *button = [self makeCommunityButton];
    // A long translated title must never squeeze the close button out of the
    // row: explicit constraints keep it at a fixed 44 pt at the trailing edge.
    [button setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                            forAxis:UILayoutConstraintAxisHorizontal];
    [button setContentHuggingPriority:UILayoutPriorityDefaultLow
                              forAxis:UILayoutConstraintAxisHorizontal];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    [close setImage:[UIImage pj_symbolNamed:@"xmark.circle.fill"] forState:UIControlStateNormal];
    close.tintColor = UIColor.tertiaryLabelColor;
    close.accessibilityLabel = localize(@"不再显示交流群入口", nil);
    close.accessibilityHint = localize(@"三秒后隐藏，可在设置最底部重新找到", nil);
    [close addTarget:self action:@selector(dismissCommunityRow)
     forControlEvents:UIControlEventTouchUpInside];

    UIView *row = [UIView new];
    NSLayoutConstraint *minimumHeight = [row.heightAnchor constraintGreaterThanOrEqualToConstant:44];
    minimumHeight.priority = UILayoutPriorityRequired - 1;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    close.translatesAutoresizingMaskIntoConstraints = NO;
    [row addSubview:button];
    [row addSubview:close];
    [NSLayoutConstraint activateConstraints:@[
        [button.leadingAnchor constraintEqualToAnchor:row.leadingAnchor],
        [button.topAnchor constraintEqualToAnchor:row.topAnchor],
        [button.bottomAnchor constraintEqualToAnchor:row.bottomAnchor],
        [button.trailingAnchor constraintEqualToAnchor:close.leadingAnchor constant:-8],

        [close.trailingAnchor constraintEqualToAnchor:row.trailingAnchor],
        [close.centerYAnchor constraintEqualToAnchor:row.centerYAnchor],
        [close.widthAnchor constraintEqualToConstant:44],
        [close.heightAnchor constraintEqualToConstant:44],
        minimumHeight,
    ]];
    self.communityRow = row;
    self.communityButton = button;
    self.communityCloseButton = close;
    return row;
}

- (UIButton *)makeCommunityButton {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentCenter;
    button.titleLabel.numberOfLines = 0;
    button.accessibilityLabel = PocketJCommunity.groupButtonTitle;
    button.accessibilityHint = localize(@"显示 QQ 与 Telegram 群二维码", nil);
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration tintedButtonConfiguration];
        configuration.title = PocketJCommunity.groupButtonTitle;
        configuration.image = [UIImage pj_symbolNamed:@"person.2.fill"];
        configuration.imagePadding = 8;
        configuration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
        configuration.baseForegroundColor = UIColor.labelColor;
        configuration.baseBackgroundColor = ModernUITheme.contentSurfaceBackgroundColor;
        configuration.contentInsets = NSDirectionalEdgeInsetsMake(13, 16, 13, 16);
        button.configuration = configuration;
        button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    } else {
        [button setTitle:PocketJCommunity.groupButtonTitle forState:UIControlStateNormal];
        [button setImage:[UIImage pj_symbolNamed:@"person.2.fill"] forState:UIControlStateNormal];
        button.tintColor = UIColor.systemGreenColor;
        button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        button.titleLabel.numberOfLines = 0;
        button.titleLabel.textAlignment = NSTextAlignmentCenter;
        button.backgroundColor = ModernUITheme.contentSurfaceBackgroundColor;
        button.contentEdgeInsets = UIEdgeInsetsMake(13, 16, 13, 16);
    }
    [ModernUITheme styleContinuousButton:button cornerRadius:18];
    [button addTarget:self action:@selector(showCommunitySheet)
     forControlEvents:UIControlEventPrimaryActionTriggered];
    if (![ModernUITheme usesNativeLiquidGlass]) {
        [PocketJMotion attachPressFeedbackTo:button scale:0.98];
    }
    return button;
}

- (void)showCommunitySheet {
    [PocketJCommunity presentQRCodeSheetFrom:self source:nil];
}

- (void)dismissCommunityRow {
    if (self.communityCountdown) return;
    [self setCommunityDismissalHintVisible:YES];
    __weak typeof(self) weakSelf = self;
    self.communityCountdown = [NSTimer timerWithTimeInterval:3.0
                                                    repeats:NO
                                                      block:^(NSTimer *timer) {
        [weakSelf hideCommunityRow];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.communityCountdown forMode:NSRunLoopCommonModes];
    // The setter notifies observers synchronously, so install the timer first.
    [PocketJCommunity setHomeRowHidden:YES];
}

- (void)communityVisibilityDidChange:(NSNotification *)notification {
    [self applyCommunityVisibility];
}

- (void)applyCommunityVisibility {
    UIView *row = self.communityRow;
    if (!row) return;
    if (!PocketJCommunity.isHomeRowHidden) {
        [self.communityCountdown invalidate];
        self.communityCountdown = nil;
        [self setCommunityDismissalHintVisible:NO];
        row.hidden = NO;
        row.alpha = 1.0;
        return;
    }
    // Let the dismiss countdown finish so its "find it in Settings" hint shows.
    if (self.communityCountdown) return;
    if (row.hidden && row.alpha == 0.0) return;
    row.hidden = YES;
    row.alpha = 0.0;
}

- (void)hideCommunityRow {
    [self.communityCountdown invalidate];
    self.communityCountdown = nil;
    UIView *row = self.communityRow;
    if (!row || row.hidden || !PocketJCommunity.isHomeRowHidden) return;
    if (PocketJMotion.reduceMotion) {
        row.hidden = YES;
        row.alpha = 0.0;
        return;
    }
    [UIView animateWithDuration:0.28 animations:^{
        row.alpha = 0.0;
    } completion:^(BOOL finished) {
        if (PocketJCommunity.isHomeRowHidden && !self.communityCountdown) {
            row.hidden = YES;
        }
    }];
}

- (void)setCommunityDismissalHintVisible:(BOOL)visible {
    NSString *title = visible ? localize(@"稍后可在设置中的最底部查看", nil)
                              : PocketJCommunity.groupButtonTitle;
    UIImage *image = visible ? nil : [UIImage pj_symbolNamed:@"person.2.fill"];
    self.communityCloseButton.hidden = visible;
    self.communityButton.userInteractionEnabled = !visible;
    self.communityButton.accessibilityLabel = title;
    self.communityButton.accessibilityHint = visible ? nil : localize(@"显示 QQ 与 Telegram 群二维码", nil);
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration = self.communityButton.configuration;
        configuration.title = title;
        configuration.image = image;
        self.communityButton.configuration = configuration;
    } else {
        [self.communityButton setTitle:title forState:UIControlStateNormal];
        [self.communityButton setImage:image forState:UIControlStateNormal];
    }
}

- (UIButton *)selectionRowWithIcon:(NSString *)icon
                             title:(NSString *)title
                            action:(SEL)action {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    [button addTarget:self action:action forControlEvents:UIControlEventPrimaryActionTriggered];
    button.contentHorizontalAlignment = UIControlContentHorizontalAlignmentFill;

    UIStackView *row = [UIStackView new];
    row.translatesAutoresizingMaskIntoConstraints = NO;
    row.userInteractionEnabled = NO;
    row.axis = UILayoutConstraintAxisHorizontal;
    row.alignment = UIStackViewAlignmentCenter;
    row.spacing = 13;
    [button addSubview:row];

    UIImageView *image = [[UIImageView alloc] initWithImage:[UIImage pj_symbolNamed:icon]];
    image.tintColor = UIColor.systemGreenColor;
    [image.widthAnchor constraintEqualToConstant:32].active = YES;
    [image.heightAnchor constraintEqualToConstant:32].active = YES;
    [row addArrangedSubview:image];

    UIStackView *labels = [UIStackView new];
    labels.axis = UILayoutConstraintAxisVertical;
    labels.spacing = 2;
    [row addArrangedSubview:labels];
    UILabel *titleLabel = [self label:title style:UIFontTextStyleSubheadline];
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    [labels addArrangedSubview:titleLabel];
    UILabel *valueLabel = [self label:@"—" style:UIFontTextStyleCaption1];
    valueLabel.tag = 7202;
    valueLabel.textColor = UIColor.secondaryLabelColor;
    [labels addArrangedSubview:valueLabel];

    UIView *spacer = [UIView new];
    [spacer setContentHuggingPriority:1 forAxis:UILayoutConstraintAxisHorizontal];
    [labels setContentHuggingPriority:UILayoutPriorityDefaultHigh forAxis:UILayoutConstraintAxisHorizontal];
    [row addArrangedSubview:spacer];
    UIImageView *chevron = [[UIImageView alloc] initWithImage:[UIImage pj_symbolNamed:@"chevron.right"]];
    chevron.tintColor = UIColor.secondaryLabelColor;
    [row addArrangedSubview:chevron];

    [PocketJMotion attachPressFeedbackTo:button scale:0.985];
    [chevron setContentHuggingPriority:UILayoutPriorityRequired forAxis:UILayoutConstraintAxisHorizontal];
    [NSLayoutConstraint activateConstraints:@[
        [button.heightAnchor constraintGreaterThanOrEqualToConstant:62],
        [row.leadingAnchor constraintEqualToAnchor:button.leadingAnchor constant:16],
        [row.trailingAnchor constraintEqualToAnchor:button.trailingAnchor constant:-16],
        [row.topAnchor constraintEqualToAnchor:button.topAnchor],
        [row.bottomAnchor constraintEqualToAnchor:button.bottomAnchor],
    ]];
    return button;
}

- (NSString *)loaderForVersion:(NSString *)version {
    NSString *lower = version.lowercaseString ?: @"";
    if ([lower containsString:@"neoforge"]) return @"NeoForge";
    if ([lower containsString:@"fabric"]) return @"Fabric";
    if ([lower containsString:@"quilt"]) return @"Quilt";
    if ([lower containsString:@"forge"]) return @"Forge";
    return @"Vanilla";
}

- (NSString *)loaderForProfile:(NSDictionary *)profile instancePath:(NSString *)instancePath {
    NSString *explicit = [profile[@"pocketjLoader"] lowercaseString];
    NSDictionary *names = @{@"vanilla": @"Vanilla", @"fabric": @"Fabric",
        @"forge": @"Forge", @"neoforge": @"NeoForge", @"quilt": @"Quilt",
        @"liteloader": @"LiteLoader", @"optifine": @"OptiFine"};
    // A profile that names a loader is authoritative. Only when it says
    // vanilla is the disk asked, because an imported pack writes its loader
    // into the version folder first and into the profile later.
    if (explicit.length) {
        return names[explicit] ?: explicit.capitalizedString;
    }
    NSDictionary *detected = [self detectedComponentsForProfile:profile
                                                  instancePath:instancePath];
    if ([detected[@"loader"] length] &&
        ![detected[@"loader"] isEqualToString:@"vanilla"]) {
        return names[detected[@"loader"]] ?: [detected[@"loader"] capitalizedString];
    }
    return [self loaderForVersion:profile[@"lastVersionId"]];
}

/// The components the version folders of an instance describe, or nil.
- (NSDictionary *)detectedComponentsForProfile:(NSDictionary *)profile
                                  instancePath:(NSString *)instancePath {
    if (!instancePath.length) return nil;
    NSString *versionsRoot = [instancePath stringByAppendingPathComponent:@"versions"];
    NSString *preferred = profile[@"pocketjMinecraftVersion"];
    if (!preferred.length) preferred = profile[@"lastVersionId"];
    return [PocketJInstanceVerifier detectComponentsFromVersionsRoot:versionsRoot
                                            preferredMinecraftVersion:preferred];
}

- (void)updateStatusIcon {
    NSString *name;
    UIColor *color;
    if (self.launchRunning) {
        name = @"arrow.triangle.2.circlepath";
        color = UIColor.systemBlueColor;
    } else if (!self.hasSelectedInstance || !self.hasConfiguredVersion) {
        name = @"exclamationmark.triangle.fill";
        color = UIColor.systemOrangeColor;
    } else {
        name = @"checkmark.circle.fill";
        color = UIColor.systemGreenColor;
    }
    if ([self.statusIconName isEqualToString:name]) return;
    BOOL animate = self.statusIconName != nil;
    self.statusIconName = name;
    [PocketJMotion crossfadeView:self.statusIcon changes:^{
        self.statusIcon.tintColor = color;
    }];
    [PocketJSymbols setImage:[UIImage pj_symbolNamed:name]
                 onImageView:self.statusIcon
                    animated:animate];
}

- (void)reloadContent {
    NSString *instanceName = getPrefObject(@"general.game_directory");
    NSString *instancePath = instanceName.length > 0
        ? [NSString stringWithFormat:@"%s/instances/%@",
            PocketJGetEnv("POCKETJ_HOME"), instanceName] : nil;
    BOOL isDirectory = NO;
    self.hasSelectedInstance = instancePath.length > 0 &&
        [NSFileManager.defaultManager fileExistsAtPath:instancePath
                                            isDirectory:&isDirectory] &&
        isDirectory;
    if (!self.hasSelectedInstance) {
        self.hasConfiguredVersion = NO;
        self.selectedProfileLabel.text = localize(@"未选择游戏实例", nil);
        self.selectedVersionLabel.text = localize(@"未选择", nil);
        NSString *account = BaseAuthenticator.current.authData[@"username"];
        if (!account.length) {
            account = getPrefObject(@"internal.selected_account");
        }
        self.selectedAccountLabel.text =
            account.length ? account : localize(@"添加离线账户", nil);
        self.statusLabel.text = localize(@"请先创建或导入实例", nil);
        self.playButton.enabled = NO;
        // Without an instance there is nothing to download, so running a loose
        // jar is still offered.
        self.runJarButton.hidden = NO;
        [self updateIdlePlayButton];
        [self updateStatusIcon];
        return;
    }

    [PLProfiles updateCurrent];
    NSDictionary *profile = PLProfiles.current.selectedProfile;
    NSString *name = profile[@"name"];
    NSString *version = profile[@"pocketjMinecraftVersion"] ?: profile[@"lastVersionId"];
    self.hasConfiguredVersion = version.length > 0;
    NSString *loader = [self loaderForProfile:profile instancePath:instancePath];
    self.selectedProfileLabel.text =
        name.length
            ? [NSString stringWithFormat:@"%@ · %@ · %@",
                instanceName, name, loader]
            : localize(@"请选择一个游戏实例", nil);
    self.selectedVersionLabel.text =
        version.length ? [NSString stringWithFormat:@"%@ · %@", version, loader] : localize(@"未选择", nil);
    NSString *account = BaseAuthenticator.current.authData[@"username"];
    if (!account.length) account = getPrefObject(@"internal.selected_account");
    self.selectedAccountLabel.text = account.length ? account : localize(@"添加离线账户", nil);
    self.playButton.enabled =
        self.launchRunning || (name.length > 0 && self.hasConfiguredVersion);
    if (!self.hasConfiguredVersion) {
        self.statusLabel.text =
            localize(@"尚未配置 Minecraft 版本，请在“游戏→实例”中编辑", nil);
    }
    [self updateIdlePlayButton];
    [self updateStatusIcon];
}

- (void)openProfilePicker:(UIButton *)sender {
    NSString *instancesRoot =
        [NSString stringWithFormat:@"%s/instances", PocketJGetEnv("POCKETJ_HOME")];
    NSMutableArray<NSString *> *instanceNames = [NSMutableArray array];
    for (NSString *file in
            [NSFileManager.defaultManager contentsOfDirectoryAtPath:instancesRoot
                                                               error:nil]) {
        BOOL isDirectory = NO;
        NSString *path = [instancesRoot stringByAppendingPathComponent:file];
        if ([NSFileManager.defaultManager fileExistsAtPath:path
                                               isDirectory:&isDirectory] &&
            isDirectory) {
            [instanceNames addObject:file];
        }
    }
    [instanceNames sortUsingSelector:@selector(localizedStandardCompare:)];
    if ([instanceNames containsObject:@"default"]) {
        [instanceNames removeObject:@"default"];
        [instanceNames insertObject:@"default" atIndex:0];
    }

    if (instanceNames.count == 0) {
        UIAlertController *empty =
            [UIAlertController alertControllerWithTitle:localize(@"没有可用的游戏实例", nil)
                                                message:localize(@"请先在“游戏”页面创建一个实例。", nil)
                                         preferredStyle:UIAlertControllerStyleAlert];
        [empty addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                                                 style:UIAlertActionStyleCancel
                                               handler:nil]];
        __weak typeof(self) weakSelf = self;
        [empty addAction:[UIAlertAction actionWithTitle:localize(@"前往游戏", nil)
                                                 style:UIAlertActionStyleDefault
                                               handler:^(UIAlertAction *action) {
            weakSelf.tabBarController.selectedIndex = 1;
        }]];
        [self presentViewController:empty animated:YES completion:nil];
        return;
    }

    UIAlertController *picker =
        [UIAlertController alertControllerWithTitle:localize(@"选择游戏实例", nil)
                                            message:localize(@"选择本次要启动的独立游戏目录", nil)
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    NSString *selectedInstance =
        getPrefObject(@"general.game_directory") ?: @"default";
    __weak typeof(self) weakSelf = self;
    for (NSString *instanceName in instanceNames) {
        NSString *profilesPath = [[instancesRoot
            stringByAppendingPathComponent:instanceName]
            stringByAppendingPathComponent:@"launcher_profiles.json"];
        NSDictionary *profiles = parseJSONFromFile(profilesPath);
        NSString *profileName = profiles[@"selectedProfile"];
        NSDictionary *profile = profiles[@"profiles"][profileName];
        NSString *version = profile[@"lastVersionId"];
        NSString *title = version.length
            ? [NSString stringWithFormat:@"%@ · %@", instanceName, version]
            : instanceName;
        if ([instanceName isEqualToString:selectedInstance]) {
            title = [@"✓ " stringByAppendingString:title];
        }
        [picker addAction:[UIAlertAction actionWithTitle:title
                                                   style:UIAlertActionStyleDefault
                                                 handler:^(UIAlertAction *action) {
            LauncherNavigationController *navigation =
                (LauncherNavigationController *)weakSelf.navigationController;
            // A resource task belongs to the instance that created it. Stop it
            // before moving the game-directory symlink so its paused/download
            // state cannot leak into the newly selected instance.
            if (navigation.hasActiveLaunchTask) {
                [navigation cancelCurrentLaunchTask];
            }
            setPrefObject(@"general.game_directory", instanceName);
            NSString *instancePath =
                [instancesRoot stringByAppendingPathComponent:instanceName];
            NSString *gamePath = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
            [NSFileManager.defaultManager removeItemAtPath:gamePath error:nil];
            [NSFileManager.defaultManager createSymbolicLinkAtPath:gamePath
                withDestinationPath:instancePath error:nil];
            [NSFileManager.defaultManager
                changeCurrentDirectoryPath:gamePath];
            toggleIsolatedPref(NO);
            [PLProfiles updateCurrent];
            if ([navigation respondsToSelector:@selector(reloadProfileList)]) {
                [navigation performSelector:@selector(reloadProfileList)];
            }
            [weakSelf reloadContent];
        }]];
    }
    [picker addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                                               style:UIAlertActionStyleCancel
                                             handler:nil]];
    picker.popoverPresentationController.sourceView = sender;
    picker.popoverPresentationController.sourceRect = sender.bounds;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)openPreviousFailure {
    NSString *path = PJGameLogs.lastProblem[@"path"];
    if (!path.length) { self.previousFailure.hidden = YES; return; }
    for (UIViewController *tab in self.tabBarController.viewControllers) {
        if (![tab isKindOfClass:UINavigationController.class]) continue;
        UINavigationController *nav = (id)tab;
        ModernSettingsViewController *settings = (id)nav.viewControllers.firstObject;
        if (![settings isKindOfClass:ModernSettingsViewController.class]) continue;
        [nav popToRootViewControllerAnimated:NO];
        self.tabBarController.selectedViewController = nav;
        [settings openGameLogAtPath:path];
        return;
    }
}

- (void)openAccountsTab {
    self.tabBarController.selectedIndex = 3;
}

- (void)launchTaskStateDidChange:(NSNotification *)notification {
    if (notification.object != self.navigationController) {
        return;
    }
    LauncherNavigationController *navigation =
        (LauncherNavigationController *)self.navigationController;
    // Notifications from a task attached to another instance must not repaint
    // the currently selected instance as downloading or paused.
    if (!navigation.hasActiveLaunchTask &&
        [notification.userInfo[@"active"] boolValue]) {
        [self setLaunchRunning:NO];
        [self setLaunchPaused:NO];
        [self reloadContent];
        return;
    }
    BOOL active = [notification.userInfo[@"active"] boolValue];
    BOOL paused = [notification.userInfo[@"paused"] boolValue];
    BOOL loaderInstalling = [notification.userInfo[@"loaderInstalling"] boolValue];
    BOOL jitEnabling = [notification.userInfo[@"jitEnabling"] boolValue];
    BOOL jitReady = [notification.userInfo[@"jitReady"] boolValue];
    double fraction = [notification.userInfo[@"fraction"] doubleValue];
    NSString *phase = notification.userInfo[@"phase"];
    if (active) {
        self.directLaunchWithoutDownload =
            ![notification.userInfo[@"downloading"] boolValue];
    }
    self.statusLabel.userInteractionEnabled = active && [notification.userInfo[@"downloading"] boolValue] && !loaderInstalling && !jitEnabling;
    [self setLaunchRunning:active];
    [self setLaunchPaused:paused];
    if (active) {
        self.statusLabel.text = phase.length ? phase :
            jitReady ? localize(@"JIT 已开启，可继续游戏", nil) :
            (jitEnabling ? localize(@"正在开启 JIT…", nil) :
            (loaderInstalling ? localize(@"正在安装模组加载器…", nil) :
            (paused ? localize(@"下载已暂停", nil) : localize(@"正在准备 Minecraft…", nil))));
        self.progressView.hidden = NO;
        [self.progressView setProgress:(jitReady ? 1.0 : MAX(0.02, MIN(fraction, 1.0))) animated:YES];
        BOOL loaderTransfer = [notification.userInfo[@"loaderTransfer"] boolValue];
        self.playButton.enabled = (!loaderInstalling || loaderTransfer) && !jitEnabling;
        self.detailsButton.hidden = loaderTransfer;
        if (loaderTransfer && paused) self.statusLabel.text = localize(@"下载已暂停", nil);
    } else {
        self.detailsButton.hidden = NO;
        BOOL wasStopping =
            [self.statusLabel.text hasPrefix:localize(@"正在停止", nil)];
        self.statusLabel.text = wasStopping ? localize(@"已停止", nil) : localize(@"已选择实例", nil);
        self.progressView.hidden = YES;
        self.progressView.progress = 0;
        [self reloadContent];
    }
}

- (void)updateDownloadProgress:(double)fraction text:(NSString *)text {
    if (!self.progressView.hidden && self.progressView.progress + 0.001 >= fraction) {
        // Nothing new, keep the bar where it is.
    }
    self.progressView.hidden = NO;
    [self.progressView setProgress:MAX(0.01, MIN(1.0, fraction)) animated:YES];
    if (text.length) self.statusLabel.text = text;
    [self updateStatusIcon];
}

- (void)setLaunchRunning:(BOOL)running {
    BOOL changed = _launchRunning != running;
    _launchRunning = running;
    UIImage *image =
        [UIImage pj_symbolNamed:running ? @"stop.fill" : @"play.fill"];
    NSString *title = running ? localize(@"停止运行", nil) : localize(@"开始游戏", nil);
    UIColor *color =
        running ? UIColor.systemRedColor : UIColor.systemGreenColor;

    void (^applyPlayStyle)(void) = ^{
        if (@available(iOS 15.0, *)) {
            self.playButton.configuration =
                [ModernUITheme actionButtonConfigurationWithTitle:title
                    image:image
                    tint:color
                    prominent:YES];
        } else {
            [self.playButton setTitle:title forState:UIControlStateNormal];
            [self.playButton setImage:image forState:UIControlStateNormal];
            self.playButton.tintColor = UIColor.whiteColor;
            self.playButton.backgroundColor = color;
        }
    };
    if (changed) {
        [PocketJMotion crossfadeView:self.playButton changes:applyPlayStyle];
    } else {
        applyPlayStyle();
    }
    if (running) {
        self.playButton.enabled = YES;
    }
    [self updateStatusIcon];
    BOOL hideTaskActions = !running || self.directLaunchWithoutDownload;
    if (self.taskActions.hidden != hideTaskActions) {
        [UIView animateWithDuration:(changed && self.view.window && !PocketJMotion.reduceMotion) ? 0.35 : 0
                              delay:0 usingSpringWithDamping:0.88 initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction
                         animations:^{
            self.taskActions.hidden = hideTaskActions;
            self.taskActions.alpha = hideTaskActions ? 0.0 : 1.0;
            [self.contentStack layoutIfNeeded];
        } completion:nil];
    }
    if (!running) {
        [self setLaunchPaused:NO];
        [self updateIdlePlayButton];
        self.directLaunchWithoutDownload = NO;
    }
}

- (void)updateIdlePlayButton {
    if (self.launchRunning || !self.playButton) {
        return;
    }
    LauncherNavigationController *navigation =
        (LauncherNavigationController *)self.navigationController;
    if (!self.hasSelectedInstance) {
        NSString *title = localize(@"请先添加实例", nil);
        UIImage *image =
            [UIImage pj_symbolNamed:@"plus.circle.fill"];
        if (@available(iOS 15.0, *)) {
            self.playButton.configuration =
                [ModernUITheme
                    actionButtonConfigurationWithTitle:title
                    image:image tint:UIColor.systemGrayColor
                    prominent:YES];
        } else {
            [self.playButton setTitle:title
                            forState:UIControlStateNormal];
            [self.playButton setImage:image
                            forState:UIControlStateNormal];
            self.playButton.backgroundColor = UIColor.systemGrayColor;
        }
        self.playButton.enabled = NO;
        return;
    }
    if (!self.hasConfiguredVersion) {
        NSString *title = localize(@"请先配置版本", nil);
        UIImage *image =
            [UIImage pj_symbolNamed:@"exclamationmark.triangle.fill"];
        if (@available(iOS 15.0, *)) {
            self.playButton.configuration =
                [ModernUITheme actionButtonConfigurationWithTitle:title
                    image:image tint:UIColor.systemGrayColor
                    prominent:YES];
        } else {
            [self.playButton setTitle:title forState:UIControlStateNormal];
            [self.playButton setImage:image forState:UIControlStateNormal];
            self.playButton.backgroundColor = UIColor.systemGrayColor;
        }
        self.playButton.enabled = NO;
        // No version means no game, and the instance still has to be
        // downloaded, so a loose jar is not offered either.
        self.runJarButton.hidden = YES;
        return;
    }
    BOOL interrupted = navigation.selectedProfileHasInterruptedDownload;
    BOOL needsDownload = navigation.selectedProfileNeedsDownload;
    // Running a loose .jar has nothing to do with the instance, so it is not
    // offered while the instance itself still has to be downloaded.
    self.runJarButton.hidden = interrupted || needsDownload;
    NSString *title;
    UIColor *color;
    UIImage *image;
    NSDictionary *selected = PLProfiles.current.selectedProfile;
    if ([selected[@"pocketjManualImports"] count]) {
        title = localize(@"补齐文件", nil);
        color = UIColor.systemOrangeColor;
        image = [UIImage pj_symbolNamed:@"folder.badge.plus"];
        self.statusLabel.text = localize(@"整合包需要手动补齐文件", nil);
    } else if (interrupted) {
        title = localize(@"继续下载", nil);
        color = UIColor.systemOrangeColor;
        image = [UIImage pj_symbolNamed:@"arrow.clockwise"];
        self.statusLabel.text = localize(@"下载已中断，可继续", nil);
    } else if (needsDownload) {
        title = localize(@"下载实例", nil);
        color = UIColor.systemBlueColor;
        image = [UIImage pj_symbolNamed:@"arrow.down.circle.fill"];
    } else {
        title = localize(@"开始游戏", nil);
        color = UIColor.systemGreenColor;
        image = [UIImage pj_symbolNamed:@"play.fill"];
    }

    if (@available(iOS 15.0, *)) {
        self.playButton.configuration =
            [ModernUITheme actionButtonConfigurationWithTitle:title
                image:image
                tint:color
                prominent:YES];
    } else {
        [self.playButton setTitle:title forState:UIControlStateNormal];
        [self.playButton setImage:image forState:UIControlStateNormal];
        self.playButton.backgroundColor = color;
        self.playButton.tintColor = UIColor.whiteColor;
    }
}

- (void)setLaunchPaused:(BOOL)paused {
    _launchPaused = paused;
    NSString *title = paused ? localize(@"继续", nil) : localize(@"暂停", nil);
    UIImage *image = [UIImage
        pj_symbolNamed:paused ? @"play.fill" : @"pause.fill"];
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration =
            self.pauseButton.configuration;
        configuration.title = title;
        configuration.image = image;
        self.pauseButton.configuration = configuration;
    } else {
        [self.pauseButton setTitle:title forState:UIControlStateNormal];
        [self.pauseButton setImage:image forState:UIControlStateNormal];
    }
}

- (void)togglePause {
    LauncherNavigationController *navigation =
        (LauncherNavigationController *)self.navigationController;
    if (navigation.isCurrentLaunchTaskPaused) {
        [navigation resumeCurrentLaunchTask];
    } else {
        [navigation pauseCurrentLaunchTask];
    }
}

- (void)showDownloadDetails {
    LauncherNavigationController *navigation =
        (LauncherNavigationController *)self.navigationController;
    if (navigation.hasActiveLaunchTask && !self.directLaunchWithoutDownload) [navigation performInstallOrShowDetails:self.detailsButton];
}

- (void)runJar {
    LauncherNavigationController *navigation =
        (LauncherNavigationController *)self.navigationController;
    [navigation enterModInstaller];
}

- (void)togglePlay {
    LauncherNavigationController *navigation =
        (LauncherNavigationController *)self.navigationController;
    [PocketJMotion impactHaptic];
    if (navigation.hasActiveLaunchTask) {
        self.statusLabel.text = localize(@"正在停止…", nil);
        [navigation cancelCurrentLaunchTask];
        return;
    }
    [self play];
}

- (void)play {
    if (!self.hasSelectedInstance || !self.hasConfiguredVersion) {
        return;
    }
    if (!BaseAuthenticator.current) {
        [self openAccountsTab];
        return;
    }
    self.statusLabel.text = localize(@"正在准备 Minecraft…", nil);
    self.progressView.hidden = NO;
    self.progressView.progress = 0.05;
    LauncherNavigationController *navigation =
        (LauncherNavigationController *)self.navigationController;
    self.directLaunchWithoutDownload =
        !navigation.selectedProfileNeedsDownload &&
        !navigation.selectedProfileHasInterruptedDownload;
    self.taskActions.hidden = self.directLaunchWithoutDownload;
    self.taskActions.alpha = self.directLaunchWithoutDownload ? 0.0 : 1.0;
    [navigation
        performSelector:@selector(performInstallOrShowDetails:)
             withObject:self.playButton];
}

@end
