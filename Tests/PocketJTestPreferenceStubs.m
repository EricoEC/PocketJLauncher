#import <Foundation/Foundation.h>

/*
 * Preference stubs for the command line tests.
 *
 * The real preference access lives in LauncherPreferences, which pulls UIKit
 * and cannot be linked into a Foundation only test binary. The tests only need
 * the accessor to exist.
 */

id getPrefObject(NSString *key) { return nil; }
BOOL getPrefBool(NSString *key) { return NO; }
float getPrefFloat(NSString *key) { return 0; }
NSInteger getPrefInt(NSString *key) { return 0; }

void setPrefObject(NSString *key, id value) { }
void setPrefBool(NSString *key, BOOL value) { }
void setPrefFloat(NSString *key, float value) { }
void setPrefInt(NSString *key, NSInteger value) { }
