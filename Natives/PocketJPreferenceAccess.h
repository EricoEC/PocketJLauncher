#import <Foundation/Foundation.h>

/*
 * The preference access without the UIKit dependency.
 *
 * The source registry and the download manager run in tests and helpers that
 * do not link UIKit, so they use this header instead of LauncherPreferences.h.
 */

NS_ASSUME_NONNULL_BEGIN

id getPrefObject(NSString *key);
BOOL getPrefBool(NSString *key);
float getPrefFloat(NSString *key);
NSInteger getPrefInt(NSString *key);

void setPrefObject(NSString *key, id value);
void setPrefBool(NSString *key, BOOL value);
void setPrefFloat(NSString *key, float value);
void setPrefInt(NSString *key, NSInteger value);

NS_ASSUME_NONNULL_END
