import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';

const root = fileURLToPath(new URL('../', import.meta.url));
const bridge = readFileSync(join(root, 'Natives/input_bridge_v3.m'), 'utf8');
const keys = readFileSync(join(root, 'Natives/input/KeyboardInput.m'), 'utf8');
const slice = (text, start, end) => text.slice(text.indexOf(start), text.indexOf(end, text.indexOf(start)));
const surface = readFileSync(join(root, 'Natives/SurfaceViewController.m'), 'utf8');
const scene = readFileSync(join(root, 'Natives/SceneDelegate.m'), 'utf8');
const dir = mkdtempSync(join(tmpdir(), 'pj-keyboard-'));
try {
    const file = join(dir, 'test.m');
    writeFileSync(file, `
#import <Foundation/Foundation.h>
#include <assert.h>
#include "glfw_keycodes.h"
${slice(bridge, 'typedef struct {', 'typedef struct {\n    uint32_t type, reserved;\n    uint64_t timestamp;\n    uint32_t windowID, which, state;')}
typedef union { uint64_t align; char bytes[128]; } PJSDLEvent;
static PJSDLKeyEvent last;
static unsigned count, textCount;
static bool state[512];
static uint32_t pjSDLWindowID(void) { return 42; }
static bool pjSDLPushEvent(void *event) { last = *(PJSDLKeyEvent *)event; count++; return true; }
static const bool *getState(int *n) { *n = 512; return state; }
static const bool *(*pjSDLGetKeyboardState)(int *) = getState;
static uint16_t (*pjSDLGetModState)(void);
static void (*pjSDLSetModState)(uint16_t);
${slice(bridge, 'static int pjSDLScancode', 'static BOOL pjSDLSendCharacter')}
#define UIKeyModifierAlphaShift 1
#define UIKeyModifierShift 2
#define UIKeyModifierAlternate 4
#define UIKeyModifierControl 8
#define UIKeyModifierCommand 16
@interface UIKey : NSObject
@property NSUInteger keyCode, modifierFlags;
@property NSString *characters;
@end
@implementation UIKey
@end
@interface KeyboardInput : NSObject
@end
static int keycodeTable[232] = { [41] = GLFW_KEY_ESCAPE, [82] = GLFW_KEY_DPAD_UP, [4] = GLFW_KEY_A };
static unsigned glfwCount;
static int glfwLastKey, glfwLastAction;
static BOOL isInputReady = YES, isUseStackQueueCall;
static int showingWindow;
#define EVENT_TYPE_KEY 1
typedef char jbyte;
static jbyte keyDownBuffer[512];
static void glfwKey(void *window, int key, int scan, int action, int mods) { glfwCount++; glfwLastKey = key; glfwLastAction = action; }
static void (*GLFW_invoke_Key)(void *, int, int, int, int);
static void sendData(int type, int key, int scan, int action, int mods) { assert(0); }
static int getKeyModifiers(int key, int action) { return 0; }
${slice(bridge, 'void CallbackBridge_nativeSendKey(', 'void CallbackBridge_nativeSendMouseButton(').replace('(void*) showingWindow', '(void*)(intptr_t)showingWindow')}
static void CallbackBridge_nativeSendCharMods(unichar key, int mod) { textCount++; }
@implementation KeyboardInput
${slice(keys, '+ (BOOL)handlesKey:', '@end')}
@end
typedef NS_ENUM(NSInteger, UIPressPhase) { UIPressPhaseBegan, UIPressPhaseChanged, UIPressPhaseEnded, UIPressPhaseCancelled };
#define UIEventTypePresses 1
@interface UIPress : NSObject
@property UIKey *key;
@property UIPressPhase phase;
@end
@implementation UIPress @end
@interface UIEvent : NSObject
@property NSInteger type;
@end
@implementation UIEvent @end
@interface UIPressesEvent : UIEvent
@property NSSet<UIPress *> *allPresses;
@end
@implementation UIPressesEvent @end
@interface Widget : NSObject
@property BOOL hidden, isFirstResponder;
@property NSObject *superview;
@end
@implementation Widget @end
@interface SurfaceViewController : NSObject
@property NSObject *presentedViewController;
@property Widget *inputTextField, *menuView, *startupOverlay;
@property NSMutableDictionary *heldHardwareKeys;
- (BOOL)routeGameWindowEvent:(UIEvent *)event;
- (void)releaseMirroredInput:(NSNotification *)notification;
- (void)updateIndirectButtons:(int)buttons;
@end
static BOOL PocketJHasSDLWindow(void) { return !GLFW_invoke_Key; }
@implementation SurfaceViewController
${slice(surface, '- (BOOL)routeGLFWPresses:', '- (void)pressesBegan:')}
${slice(surface, '- (BOOL)routeGameWindowEvent:', '    if (event.type != UIEventTypeTouches')}
    return NO;
}
${slice(surface, '- (void)releaseMirroredInput:(NSNotification *)notification {', '    [self updateIndirectButtons:0];')}
}
- (void)updateIndirectButtons:(int)buttons {}
@end
#define UIViewController NSObject
@interface UIWindow : NSObject
@property NSObject *rootViewController;
@property unsigned UIKitCount;
- (void)sendEvent:(UIEvent *)event;
@end
@implementation UIWindow
- (void)sendEvent:(UIEvent *)event {
    NSSet *presses = ((UIPressesEvent *)event).allPresses;
    if ([(SurfaceViewController *)self.rootViewController routeGLFWPresses:presses down:((UIPress *)presses.anyObject).phase == UIPressPhaseBegan]) return;
    self.UIKitCount++;
}
@end
${slice(scene, '@interface PocketJGameRoutingWindow', '\n@interface SceneDelegate')}
static void press(UIWindow *window, NSUInteger hid, UIPressPhase phase, NSString *chars) {
    UIPress *p = [UIPress new]; p.key = [UIKey new]; p.key.keyCode = hid; p.key.characters = chars; p.phase = phase;
    UIPressesEvent *e = [UIPressesEvent new]; e.type = UIEventTypePresses; e.allPresses = [NSSet setWithObject:p];
    [window sendEvent:e];
}
int main(void) { @autoreleasepool {
    SurfaceViewController *surface = [SurfaceViewController new];
    surface.menuView = [Widget new]; surface.menuView.hidden = YES;
    surface.inputTextField = [Widget new];
    UIWindow *window = [PocketJGameRoutingWindow new]; window.rootViewController = surface;
    // SDL never receives the original UIKit event: the window must deliver both edges.
    for (int tap = 0; tap < 2; tap++) {
        press(window, 41, UIPressPhaseBegan, @"x");
        press(window, 41, UIPressPhaseBegan, @"x");
        assert(count == tap * 2 + 1 && last.type == 0x300 && last.key == 27 && state[41]);
        press(window, 41, UIPressPhaseEnded, @"");
        assert(count == tap * 2 + 2 && last.type == 0x301 && !state[41]);
    }
    press(window, 82, UIPressPhaseBegan, @"x");
    assert(last.scancode == 82 && last.key == 0x40000052 && textCount == 0);
    [surface releaseMirroredInput:nil];
    assert(count == 6 && !state[82] && window.UIKitCount == 0);
    GLFW_invoke_Key = glfwKey;
    press(window, 82, UIPressPhaseBegan, @"x");
    assert(glfwCount == 1 && glfwLastKey == GLFW_KEY_DPAD_UP && glfwLastAction == 1);
    press(window, 82, UIPressPhaseCancelled, @"");
    assert(glfwCount == 2 && glfwLastAction == 0 && count == 6);
    press(window, 4, UIPressPhaseBegan, @"a"); press(window, 4, UIPressPhaseEnded, @"a");
    assert(glfwCount == 4 && textCount == 1);
    surface.inputTextField.isFirstResponder = YES;
    press(window, 4, UIPressPhaseBegan, @"a"); press(window, 4, UIPressPhaseEnded, @"a");
    assert(glfwCount == 4 && textCount == 1 && window.UIKitCount == 2);
    surface.inputTextField.isFirstResponder = NO;
    press(window, 999, UIPressPhaseBegan, @"");
    assert(window.UIKitCount == 3);
    puts("PASS: game window to SDL/GLFW, paired presses, cancellation, focus loss, and UIKit text passthrough.");
}}

`);
    const exe = join(dir, 'test');
    execFileSync('xcrun', ['clang', '-fobjc-arc', '-I', join(root, 'Natives'), '-framework', 'Foundation', file, '-o', exe], { stdio: 'inherit' });
    execFileSync(exe, [], { stdio: 'inherit' });
} finally { rmSync(dir, { recursive: true, force: true }); }
