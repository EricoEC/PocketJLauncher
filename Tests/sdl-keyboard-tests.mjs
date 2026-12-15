import { readFileSync, writeFileSync, mkdtempSync, rmSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';

const root = fileURLToPath(new URL('../', import.meta.url));
const bridge = readFileSync(join(root, 'Natives/input_bridge_v3.m'), 'utf8');
const keys = readFileSync(join(root, 'Natives/input/KeyboardInput.m'), 'utf8');
const slice = (text, start, end) => text.slice(text.indexOf(start), text.indexOf(end, text.indexOf(start)));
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
static void CallbackBridge_nativeSendKey(int key, int scan, int down, int mod) { pjSDLSendKey(key, down); }
static void CallbackBridge_nativeSendCharMods(unichar key, int mod) { textCount++; }
@implementation KeyboardInput
${slice(keys, '+ (BOOL)sendKeyEvent:', '@end')}
@end
int main(void) { @autoreleasepool {
    UIKey *key = [UIKey new];
    key.keyCode = 41; key.characters = @"\\033";
    [KeyboardInput sendKeyEvent:key down:YES];
    assert(count == 1 && last.type == 0x300 && last.key == 27 && last.scancode == 41 && state[41] && textCount == 0);
    [KeyboardInput sendKeyEvent:key down:NO];
    assert(count == 2 && last.type == 0x301 && !state[41]);
    key.keyCode = 82; key.characters = @"\\uf700";
    [KeyboardInput sendKeyEvent:key down:YES];
    assert(count == 3 && last.scancode == 82 && last.key == 0x40000052 && textCount == 0);
    key.keyCode = 4; key.characters = @"a";
    [KeyboardInput sendKeyEvent:key down:YES textOnly:YES];
    assert(count == 3 && textCount == 1);
    key.keyCode = 999; key.characters = @"";
    assert(![KeyboardInput sendKeyEvent:key down:YES]);
    assert(count == 3 && textCount == 1);
    puts("PASS: Escape and arrows are key-only; SDL-native keyboard route sends text without a duplicate key; unknown HID codes stay in bounds.");
}}
`);
    const exe = join(dir, 'test');
    execFileSync('xcrun', ['clang', '-fobjc-arc', '-I', join(root, 'Natives'), '-framework', 'Foundation', file, '-o', exe], { stdio: 'inherit' });
    execFileSync(exe, [], { stdio: 'inherit' });
} finally { rmSync(dir, { recursive: true, force: true }); }
