#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// The launcher's public community groups. Both are static, so callers can
/// present the sheet or jump straight into the group from anywhere.
FOUNDATION_EXPORT NSString *const PocketJQQGroupNumber;
FOUNDATION_EXPORT NSString *const PocketJTelegramGroupURLString;

/// UserDefaults key backing the home row's visibility (YES = dismissed).
FOUNDATION_EXPORT NSString *const PocketJCommunityRowHiddenDefaultsKey;
/// Posted whenever the home row visibility changes, on the main thread.
FOUNDATION_EXPORT NSNotificationName const PocketJCommunityRowVisibilityDidChangeNotification;

@interface PocketJCommunity : NSObject

/// YES once the user dismissed the home entry.
+ (BOOL)isHomeRowHidden;
/// Writes the flag and posts the notification. Idempotent.
+ (void)setHomeRowHidden:(BOOL)hidden;

/// Title used by the home screen button and the settings rows.
+ (NSString *)groupButtonTitle;

/// Joins the QQ group through its app scheme when the client is installed,
/// otherwise falls back to the QQ group landing page in Safari.
+ (void)openQQGroupFrom:(UIViewController *)presenter;

/// Opens the Telegram invite in the app or in Safari.
+ (void)openTelegramGroup;

/// Presents a detent sheet listing both QR codes, the group numbers, and the
/// tappable Telegram invite link. `source` marks which code the caller cares
/// about ("qq", "telegram", or nil for both).
+ (void)presentQRCodeSheetFrom:(UIViewController *)presenter source:(nullable NSString *)source;

@end

NS_ASSUME_NONNULL_END
