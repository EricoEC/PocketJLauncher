#import "PocketJMainThreadGuard.h"

#import <UIKit/UIKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>
#import <stdint.h>

#include "external/fishhook/fishhook.h"

#pragma mark - SDL text input interception

// SDL3 signatures (SDL 3.4.0):
//   bool SDL_StartTextInput(SDL_Window *window);
//   bool SDL_StartTextInputWithProperties(SDL_Window *window, SDL_PropertiesID props);
//   bool SDL_StopTextInput(SDL_Window *window);
//   void *SDL_GetProcAddress(const char *name);
typedef bool (*PJSDLStartTextInputFunc)(void *window);
typedef bool (*PJSDLStartTextInputWithPropertiesFunc)(void *window, uint32_t props);
typedef bool (*PJSDLStopTextInputFunc)(void *window);
typedef void *(*PJSDLGetProcAddressFunc)(const char *name);
typedef void *(*PJDlsymFunc)(void *handle, const char *symbol);

static PJSDLStartTextInputFunc pjRealStartTextInput;
static PJSDLStartTextInputWithPropertiesFunc pjRealStartTextInputWithProperties;
static PJSDLStopTextInputFunc pjRealStopTextInput;
static PJSDLGetProcAddressFunc pjRealGetProcAddress;
static PJDlsymFunc pjRealDlsym;

static void *PocketJHookedSDLGetProcAddress(const char *name);
static void *PocketJGuardedSDLAddress(const char *name, void *resolved);

@interface PocketJMainThreadGuard ()
@end

@implementation PocketJMainThreadGuard

+ (BOOL)isMainThread {
    return NSThread.isMainThread;
}

+ (void)runOnMainThread:(dispatch_block_t)block {
    if (!block) return;
    if (NSThread.isMainThread) {
        block();
        return;
    }
    // Never wait for the main thread: the game thread may be the one the main
    // thread is waiting on, and a synchronous hop would deadlock the process.
    dispatch_async(dispatch_get_main_queue(), block);
}

#pragma mark - SDL wrappers

static bool PocketJSDLStartTextInput(void *window) {
    if (!pjRealStartTextInput) return false;
    if (NSThread.isMainThread) return pjRealStartTextInput(window);
    NSLog(@"[PocketJ SDL3] Deferring SDL_StartTextInput to the main thread.");
    [PocketJMainThreadGuard runOnMainThread:^{
        pjRealStartTextInput(window);
    }];
    // Report success: the call is queued, not rejected.
    return true;
}

static bool PocketJSDLStartTextInputWithProperties(void *window, uint32_t props) {
    if (!pjRealStartTextInputWithProperties) return false;
    if (NSThread.isMainThread) return pjRealStartTextInputWithProperties(window, props);
    NSLog(@"[PocketJ SDL3] Deferring SDL_StartTextInputWithProperties to the main thread.");
    [PocketJMainThreadGuard runOnMainThread:^{
        pjRealStartTextInputWithProperties(window, props);
    }];
    return true;
}

static bool PocketJSDLStopTextInput(void *window) {
    if (!pjRealStopTextInput) return false;
    if (NSThread.isMainThread) return pjRealStopTextInput(window);
    [PocketJMainThreadGuard runOnMainThread:^{
        pjRealStopTextInput(window);
    }];
    return true;
}

/// Resolve one of the guarded SDL entry points to our wrapper.
/// Returns the untouched address when the name is not guarded.
static void *PocketJGuardedSDLAddress(const char *name, void *resolved) {
    if (!name || !resolved || name[0] != 'S') return resolved;
    if (!strcmp(name, "SDL_StartTextInput")) {
        if (!pjRealStartTextInput) pjRealStartTextInput = (PJSDLStartTextInputFunc)resolved;
        return (void *)PocketJSDLStartTextInput;
    }
    if (!strcmp(name, "SDL_StartTextInputWithProperties")) {
        if (!pjRealStartTextInputWithProperties) {
            pjRealStartTextInputWithProperties = (PJSDLStartTextInputWithPropertiesFunc)resolved;
        }
        return (void *)PocketJSDLStartTextInputWithProperties;
    }
    if (!strcmp(name, "SDL_StopTextInput")) {
        if (!pjRealStopTextInput) pjRealStopTextInput = (PJSDLStopTextInputFunc)resolved;
        return (void *)PocketJSDLStopTextInput;
    }
    if (!strcmp(name, "SDL_GetProcAddress")) {
        // Games may look up SDL entry points through SDL_GetProcAddress. Route
        // that lookup through the same guard so it cannot bypass the wrapper.
        if (!pjRealGetProcAddress) pjRealGetProcAddress = (PJSDLGetProcAddressFunc)resolved;
        return (void *)PocketJHookedSDLGetProcAddress;
    }
    return resolved;
}

#pragma mark - dlsym / SDL_GetProcAddress interception

static void *PocketJHookedDlsym(void *handle, const char *symbol) {
    void *resolved = pjRealDlsym ? pjRealDlsym(handle, symbol) : NULL;
    return PocketJGuardedSDLAddress(symbol, resolved);
}

static void *PocketJHookedSDLGetProcAddress(const char *name) {
    void *resolved = pjRealGetProcAddress ? pjRealGetProcAddress(name) : NULL;
    return PocketJGuardedSDLAddress(name, resolved);
}

#pragma mark - Installation

+ (void)install {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        // Resolve the genuine dlsym before rebinding it, so the hook always
        // has a working passthrough even when no image imported it yet.
        if (!pjRealDlsym) pjRealDlsym = (PJDlsymFunc)dlsym(RTLD_NEXT, "dlsym");

        // 1. Rebind the SDL entry points in every image, including images that
        //    are loaded later. fishhook registers an add-image callback, so the
        //    game's own dylib is covered as soon as it is mapped.
        struct rebinding guarded[] = {
            {"SDL_StartTextInput", (void *)PocketJSDLStartTextInput, (void *)&pjRealStartTextInput},
            {"SDL_StartTextInputWithProperties", (void *)PocketJSDLStartTextInputWithProperties,
                (void *)&pjRealStartTextInputWithProperties},
            {"SDL_StopTextInput", (void *)PocketJSDLStopTextInput, (void *)&pjRealStopTextInput},
            {"SDL_GetProcAddress", (void *)PocketJHookedSDLGetProcAddress, (void *)&pjRealGetProcAddress},
        };
        rebind_symbols(guarded, sizeof(guarded) / sizeof(struct rebinding));

        // 2. Games may resolve SDL through dlsym instead of a direct import.
        //    Without a working dlsym the hook would break every lookup, so the
        //    interception is only installed when the original was found.
        if (pjRealDlsym) {
            struct rebinding lookups[] = {
                {"dlsym", (void *)PocketJHookedDlsym, (void *)&pjRealDlsym},
            };
            rebind_symbols(lookups, sizeof(lookups) / sizeof(struct rebinding));
        } else {
            NSLog(@"[PocketJ SDL3] dlsym could not be resolved. The SDL text input "
                @"guard is limited to the responder swizzle.");
        }

        NSLog(@"[PocketJ SDL3] Main-thread guard installed (dlsym=%@, GetProcAddress=%@).",
            pjRealDlsym ? @"hooked" : @"native",
            pjRealGetProcAddress ? @"hooked" : @"native");
    });
}

@end
