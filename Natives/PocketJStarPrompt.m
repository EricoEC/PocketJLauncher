#import "PocketJStarPrompt.h"
#import "LauncherPreferences.h"
#import "ModernUITheme.h"
#import "PocketJSymbols.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

static NSString *const PocketJStarRepositoryURL = @"https://github.com/EricoEC/PocketJLauncher";
static NSString *const PocketJStarIssuesURL = @"https://github.com/EricoEC/PocketJLauncher/issues/new";
/// A session has to last this long before the prompt is earned.
static const NSTimeInterval PocketJStarMinimumSession = 5 * 60;
/// The prompt is offered at most this many times.
static const NSInteger PocketJStarMaximumPrompts = 3;

static NSString *const PocketJStarPendingKey = @"star.pending";
static NSString *const PocketJStarDismissedKey = @"star.dismissed";
static NSString *const PocketJStarShownKey = @"star.shown";
static NSString *const PocketJStarSessionStartKey = @"star.sessionStart";

@implementation PocketJStarPrompt

+ (BOOL)isEligible {
    return getPrefBool(PocketJStarPendingKey) && !getPrefBool(PocketJStarDismissedKey);
}

+ (void)recordSessionStart {
    setPrefObject(PocketJStarSessionStartKey,
                  @([[NSDate date] timeIntervalSince1970]));
}

+ (void)recordSessionWithDuration:(NSTimeInterval)duration {
    setPrefObject(PocketJStarSessionStartKey, @0);
    if (duration < PocketJStarMinimumSession) return;
    if (getPrefBool(PocketJStarPendingKey) || getPrefBool(PocketJStarDismissedKey)) return;
    NSLog(@"[Star] Session of %.0f seconds recorded.", duration);
    setPrefBool(PocketJStarPendingKey, YES);
}

/// A session that was interrupted (the app was killed while the game ran) is
/// counted on the next start when it obviously lasted long enough.
+ (void)promoteInterruptedSession {
    double start = [getPrefObject(PocketJStarSessionStartKey) doubleValue];
    if (start <= 0) return;
    setPrefObject(PocketJStarSessionStartKey, @0);
    NSTimeInterval elapsed = [[NSDate date] timeIntervalSince1970] - start;
    if (elapsed < PocketJStarMinimumSession) return;
    if (getPrefBool(PocketJStarPendingKey) || getPrefBool(PocketJStarDismissedKey)) return;
    NSLog(@"[Star] Interrupted session of %.0f seconds recorded.", elapsed);
    setPrefBool(PocketJStarPendingKey, YES);
}

+ (void)reset {
    setPrefObject(PocketJStarPendingKey, @NO);
    setPrefObject(PocketJStarDismissedKey, @NO);
    setPrefObject(PocketJStarShownKey, @0);
    setPrefObject(PocketJStarSessionStartKey, @0);
}

+ (void)presentIfNeededFrom:(UIViewController *)controller {
    if (!controller) return;
    [self promoteInterruptedSession];
    if (![self isEligible]) return;
    NSInteger shown = [getPrefObject(PocketJStarShownKey) integerValue];
    if (shown >= PocketJStarMaximumPrompts) return;
    if (controller.presentedViewController) return;
    setPrefObject(PocketJStarShownKey, @(shown + 1));

    UIAlertController *alert = [UIAlertController
        alertControllerWithTitle:localize(@"用着还顺手吗？", nil)
                         message:localize(@"如果 PocketJ 帮你顺利进了游戏，去仓库点个 Star 就是最好的鼓励。", nil)
                  preferredStyle:UIAlertControllerStyleAlert];

    [alert addAction:[UIAlertAction actionWithTitle:localize(@"现在就去", nil)
        style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            setPrefBool(PocketJStarPendingKey, NO);
            setPrefBool(PocketJStarDismissedKey, YES);
            NSURL *url = [NSURL URLWithString:PocketJStarRepositoryURL];
            if (url) openLink(controller, url);
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"下次一定", nil)
        style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            // Stays pending, so the next start may ask again.
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"我要吐槽", nil)
        style:UIAlertActionStyleDefault
        handler:^(__unused UIAlertAction *action) {
            setPrefBool(PocketJStarPendingKey, NO);
            setPrefBool(PocketJStarDismissedKey, YES);
            NSURL *url = [NSURL URLWithString:PocketJStarIssuesURL];
            if (url) openLink(controller, url);
        }]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"残忍拒绝且不再显示", nil)
        style:UIAlertActionStyleCancel
        handler:^(__unused UIAlertAction *action) {
            setPrefBool(PocketJStarPendingKey, NO);
            setPrefBool(PocketJStarDismissedKey, YES);
        }]];
    [controller presentViewController:alert animated:YES completion:nil];
}

@end
