#import <UIKit/UIKit.h>

typedef NS_ENUM(NSInteger, PocketJJITSetupState) {
    PocketJJITSetupStateUnavailable,
    PocketJJITSetupStateWaitingConfiguration,
    PocketJJITSetupStateReady,
    PocketJJITSetupStateEnabled,
};

typedef NS_ENUM(NSInteger, PocketJJITMethod) {
    PocketJJITMethodAutomatic,
    PocketJJITMethodBuiltIn,
    PocketJJITMethodExternal,
    PocketJJITMethodJailbreak,
};

@interface StikDebugViewController : UITableViewController
    <UIDocumentPickerDelegate>
+ (PocketJJITSetupState)setupState;
+ (PocketJJITMethod)selectedJITMethod;
+ (PocketJJITMethod)resolvedJITMethod;
+ (BOOL)isJailbreakLaunchForced;
+ (NSString *)signingPreflightIssue;
+ (void)requestJITFrom:(UIViewController *)presenter
           completion:(void (^)(BOOL success, NSString *message))completion;
@end
