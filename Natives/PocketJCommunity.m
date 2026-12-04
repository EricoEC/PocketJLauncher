#import "PocketJCommunity.h"
#import "PocketJSymbols.h"
#import "ModernUITheme.h"

#import "utils.h"

NSString *const PocketJQQGroupNumber = @"1062592009";
NSString *const PocketJTelegramGroupURLString = @"https://t.me/+wqBdm5YDqR8yYTNl";
NSString *const PocketJCommunityRowHiddenDefaultsKey = @"community.rowDismissed";
NSNotificationName const PocketJCommunityRowVisibilityDidChangeNotification =
    @"PocketJCommunityRowVisibilityDidChangeNotification";

// QQ's group-card scheme. It opens the group profile, from which the user can
// join; the older joinGroup scheme is no longer accepted by current clients.
static NSString *const PocketJQQGroupSchemeTemplate =
    @"mqqapi://card/show_pslcard?src_type=internal&version=1&uin=%@&card_type=group&source=qrcode";

@interface PocketJCommunityQRSheet : UIViewController
@property(nonatomic, copy, nullable) NSString *focusSource;
@end

@implementation PocketJCommunity

+ (BOOL)isHomeRowHidden {
    return [[NSUserDefaults standardUserDefaults]
        boolForKey:PocketJCommunityRowHiddenDefaultsKey];
}

+ (void)setHomeRowHidden:(BOOL)hidden {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults boolForKey:PocketJCommunityRowHiddenDefaultsKey] == hidden) return;
    [defaults setBool:hidden forKey:PocketJCommunityRowHiddenDefaultsKey];
    void (^post)(void) = ^{
        [NSNotificationCenter.defaultCenter
            postNotificationName:PocketJCommunityRowVisibilityDidChangeNotification
                          object:nil];
    };
    if (NSThread.isMainThread) post();
    else dispatch_async(dispatch_get_main_queue(), post);
}

+ (NSString *)groupButtonTitle {
    return [NSString stringWithFormat:localize(@"欢迎加入交流群：QQ %@ 或 Telegram", nil),
            PocketJQQGroupNumber];
}

+ (void)openQQGroupFrom:(UIViewController *)presenter {
    UIApplication *application = UIApplication.sharedApplication;
    NSURL *schemeURL = [NSURL URLWithString:[NSString stringWithFormat:PocketJQQGroupSchemeTemplate,
                                             PocketJQQGroupNumber]];
    // canOpenURL only answers for schemes declared in LSApplicationQueriesSchemes.
    if (schemeURL && [application canOpenURL:schemeURL]) {
        [application openURL:schemeURL options:@{} completionHandler:nil];
        return;
    }
    // Without the client, the sheet is the only thing that always works: the
    // QR code can be scanned from another device and the number is shown.
    [self presentQRCodeSheetFrom:presenter source:@"qq"];
}

+ (void)openTelegramGroup {
    NSURL *URL = [NSURL URLWithString:PocketJTelegramGroupURLString];
    if (URL) [UIApplication.sharedApplication openURL:URL options:@{} completionHandler:nil];
}

+ (void)presentQRCodeSheetFrom:(UIViewController *)presenter source:(NSString *)source {
    if (!presenter) return;
    PocketJCommunityQRSheet *sheet = [PocketJCommunityQRSheet new];
    sheet.focusSource = source;
    [presenter presentViewController:sheet animated:YES completion:nil];
}

@end

#pragma mark - Sheet

@interface PocketJCommunityQRSheet ()
@property(nonatomic) UIStackView *stack;
@end

@implementation PocketJCommunityQRSheet

- (void)viewDidLoad {
    [super viewDidLoad];
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;

    UIView *grabber = [UIView new];
    grabber.translatesAutoresizingMaskIntoConstraints = NO;
    grabber.backgroundColor = UIColor.tertiaryLabelColor;
    grabber.layer.cornerRadius = 2.5;
    grabber.userInteractionEnabled = NO;
    [self.view addSubview:grabber];

    UILabel *title = [UILabel new];
    title.text = localize(@"扫码加入交流群", nil);
    title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle2];
    title.adjustsFontForContentSizeCategory = YES;
    title.textAlignment = NSTextAlignmentCenter;
    title.accessibilityTraits = UIAccessibilityTraitHeader;

    UIStackView *stack = [UIStackView new];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 16;
    stack.alignment = UIStackViewAlignmentFill;
    self.stack = stack;

    UIScrollView *scroll = [UIScrollView new];
    scroll.translatesAutoresizingMaskIntoConstraints = NO;
    scroll.alwaysBounceVertical = YES;
    [self.view addSubview:scroll];
    [scroll addSubview:stack];

    [stack addArrangedSubview:title];
    [stack addArrangedSubview:[self cardForQQ]];
    [stack addArrangedSubview:[self cardForTelegram]];

    UIButton *close = [UIButton buttonWithType:UIButtonTypeSystem];
    close.translatesAutoresizingMaskIntoConstraints = NO;
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration filledButtonConfiguration];
        configuration.title = localize(@"完成", nil);
        configuration.cornerStyle = UIButtonConfigurationCornerStyleLarge;
        configuration.baseBackgroundColor = UIColor.systemGreenColor;
        configuration.baseForegroundColor = UIColor.whiteColor;
        configuration.contentInsets = NSDirectionalEdgeInsetsMake(13, 18, 13, 18);
        close.configuration = configuration;
    } else {
        [close setTitle:localize(@"完成", nil) forState:UIControlStateNormal];
        [close setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        close.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
        close.backgroundColor = UIColor.systemGreenColor;
        close.contentEdgeInsets = UIEdgeInsetsMake(13, 18, 13, 18);
    }
    [ModernUITheme styleContinuousButton:close cornerRadius:16];
    [close addTarget:self action:@selector(dismissSheet)
    forControlEvents:UIControlEventPrimaryActionTriggered];
    [self.view addSubview:close];

    UILayoutGuide *safe = self.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [grabber.topAnchor constraintEqualToAnchor:self.view.topAnchor constant:7],
        [grabber.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [grabber.widthAnchor constraintEqualToConstant:34],
        [grabber.heightAnchor constraintEqualToConstant:5],

        [close.centerXAnchor constraintEqualToAnchor:self.view.centerXAnchor],
        [close.leadingAnchor constraintGreaterThanOrEqualToAnchor:safe.leadingAnchor constant:20],
        [close.trailingAnchor constraintLessThanOrEqualToAnchor:safe.trailingAnchor constant:-20],
        [close.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-14],

        [scroll.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [scroll.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [scroll.topAnchor constraintEqualToAnchor:grabber.bottomAnchor constant:10],
        [scroll.bottomAnchor constraintEqualToAnchor:close.topAnchor constant:-12],

        [stack.leadingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:scroll.contentLayoutGuide.bottomAnchor constant:-8],
        [stack.widthAnchor constraintEqualToAnchor:scroll.frameLayoutGuide.widthAnchor constant:-40],
    ]];

    if (@available(iOS 15.0, *)) {
        self.sheetPresentationController.detents = @[
            [UISheetPresentationControllerDetent mediumDetent],
            [UISheetPresentationControllerDetent largeDetent],
        ];
        self.sheetPresentationController.prefersGrabberVisible = NO;
        self.sheetPresentationController.preferredCornerRadius = 28;
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    // Open tall: a medium detent clips the first QR code on most iPhones.
    if (@available(iOS 16.0, *)) {
        [self.sheetPresentationController animateChanges:^{
            self.sheetPresentationController.selectedDetentIdentifier =
                UISheetPresentationControllerDetentIdentifierLarge;
        }];
    }
}

- (void)dismissSheet {
    [self dismissViewControllerAnimated:YES completion:nil];
}

#pragma mark Cards

// A glass card holding the code image, the group title, and one caption line.
// `caption` is either plain text or, for Telegram, a tappable link button.
- (UIVisualEffectView *)cardWithImage:(UIImage *)image
                                title:(NSString *)title
                              caption:(UIView *)caption {
    UIVisualEffectView *card = [ModernUITheme glassViewWithCornerRadius:22 interactive:NO];

    UIStackView *stack = [UIStackView new];
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    stack.axis = UILayoutConstraintAxisVertical;
    stack.spacing = 10;
    stack.alignment = UIStackViewAlignmentFill;
    [card.contentView addSubview:stack];

    if (image) {
        UIImageView *code = [[UIImageView alloc] initWithImage:image];
        code.translatesAutoresizingMaskIntoConstraints = NO;
        code.contentMode = UIViewContentModeScaleAspectFit;
        code.clipsToBounds = YES;
        code.layer.cornerRadius = 14;
        code.layer.cornerCurve = kCACornerCurveContinuous;
        code.backgroundColor = UIColor.whiteColor;
        code.isAccessibilityElement = YES;
        code.accessibilityLabel = [NSString stringWithFormat:localize(@"%@ 群二维码", nil), title];
        // Square, capped: the taller QQ artwork is letterboxed rather than
        // pushing the Telegram card out of reach.
        NSLayoutConstraint *side = [code.heightAnchor constraintEqualToAnchor:code.widthAnchor];
        side.priority = UILayoutPriorityDefaultHigh;
        side.active = YES;
        [code.heightAnchor constraintLessThanOrEqualToConstant:290].active = YES;
        [stack addArrangedSubview:code];
    }

    UILabel *titleLabel = [UILabel new];
    titleLabel.text = title;
    titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    titleLabel.adjustsFontForContentSizeCategory = YES;
    titleLabel.textAlignment = NSTextAlignmentCenter;
    [stack addArrangedSubview:titleLabel];

    if (caption) [stack addArrangedSubview:caption];

    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:card.contentView.layoutMarginsGuide.leadingAnchor],
        [stack.trailingAnchor constraintEqualToAnchor:card.contentView.layoutMarginsGuide.trailingAnchor],
        [stack.topAnchor constraintEqualToAnchor:card.contentView.layoutMarginsGuide.topAnchor],
        [stack.bottomAnchor constraintEqualToAnchor:card.contentView.layoutMarginsGuide.bottomAnchor],
    ]];
    return card;
}

- (UILabel *)captionLabel:(NSString *)text monospaced:(BOOL)monospaced {
    UILabel *label = [UILabel new];
    label.text = text;
    UIFont *base = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
    label.font = monospaced
        ? [UIFont monospacedDigitSystemFontOfSize:base.pointSize weight:UIFontWeightRegular]
        : base;
    label.adjustsFontForContentSizeCategory = YES;
    label.textColor = UIColor.secondaryLabelColor;
    label.textAlignment = NSTextAlignmentCenter;
    label.numberOfLines = 0;
    return label;
}

- (UIVisualEffectView *)cardForQQ {
    NSString *caption = [NSString stringWithFormat:localize(@"群号 %@", nil), PocketJQQGroupNumber];
    UILabel *label = [self captionLabel:caption monospaced:YES];
    label.accessibilityLabel = caption;
    UIVisualEffectView *card = [self cardWithImage:[UIImage imageNamed:@"SocialQQ"]
                                             title:@"QQ"
                                           caption:label];
    card.accessibilityHint = localize(@"用 QQ 扫一扫加入群聊", nil);
    return card;
}

- (UIVisualEffectView *)cardForTelegram {
    NSMutableAttributedString *label = [[NSMutableAttributedString alloc]
        initWithString:PocketJTelegramGroupURLString
            attributes:@{
                NSFontAttributeName: [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline],
                NSForegroundColorAttributeName: UIColor.linkColor,
                NSUnderlineStyleAttributeName: @(NSUnderlineStyleSingle),
            }];
    UIButton *link = [UIButton buttonWithType:UIButtonTypeSystem];
    if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration plainButtonConfiguration];
        configuration.attributedTitle = label;
        configuration.baseForegroundColor = UIColor.linkColor;
        configuration.contentInsets = NSDirectionalEdgeInsetsMake(0, 0, 0, 0);
        link.configuration = configuration;
    } else {
        [link setAttributedTitle:label forState:UIControlStateNormal];
    }
    link.accessibilityLabel = localize(@"在 Telegram 中打开邀请链接", nil);
    [link addTarget:self action:@selector(openTelegramLink)
            forControlEvents:UIControlEventPrimaryActionTriggered];
    UIVisualEffectView *card = [self cardWithImage:[UIImage imageNamed:@"SocialTelegram"]
                                             title:@"Telegram"
                                           caption:link];
    card.accessibilityHint = localize(@"点按链接在 Telegram 中打开", nil);
    return card;
}

- (void)openTelegramLink {
    [PocketJCommunity openTelegramGroup];
}

@end
