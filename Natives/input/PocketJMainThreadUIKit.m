#import <UIKit/UIKit.h>
#import <objc/runtime.h>

/*
 * Keeps UIKit responder changes on the main thread.
 *
 * SDL3's UIKit backend calls -[UITextField becomeFirstResponder] directly
 * from whatever thread called SDL_StartTextInput. Minecraft 26.x drives SDL3
 * from a Java thread, so UIKit trips its main-thread checker
 * (FrontBoardServices assertBarrierOnQueue) and the process dies with
 * EXC_BREAKPOINT. See PLAN_v1.8.md P0-07.
 *
 * The swizzle only changes behaviour for calls made off the main thread,
 * which are always a bug, and it never waits for the main thread.
 */

@interface UITextField (PocketJMainThread)
- (BOOL)pocketj_becomeFirstResponder;
- (BOOL)pocketj_resignFirstResponder;
@end

@implementation UITextField (PocketJMainThread)

+ (void)load {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Class cls = UITextField.class;
        Method become = class_getInstanceMethod(cls, @selector(becomeFirstResponder));
        Method becomeReplacement = class_getInstanceMethod(cls, @selector(pocketj_becomeFirstResponder));
        if (become && becomeReplacement) {
            method_exchangeImplementations(become, becomeReplacement);
        }
        Method resign = class_getInstanceMethod(cls, @selector(resignFirstResponder));
        Method resignReplacement = class_getInstanceMethod(cls, @selector(pocketj_resignFirstResponder));
        if (resign && resignReplacement) {
            method_exchangeImplementations(resign, resignReplacement);
        }
    });
}

- (BOOL)pocketj_becomeFirstResponder {
    if (NSThread.isMainThread) {
        // The exchange made this selector point at the original implementation.
        return [self pocketj_becomeFirstResponder];
    }
    __weak UITextField *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf pocketj_becomeFirstResponder];
    });
    // Report success so the caller does not treat the deferred handover as an
    // error; the actual responder change happens on the main thread.
    return YES;
}

- (BOOL)pocketj_resignFirstResponder {
    if (NSThread.isMainThread) {
        return [self pocketj_resignFirstResponder];
    }
    __weak UITextField *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        [weakSelf pocketj_resignFirstResponder];
    });
    return YES;
}

@end
