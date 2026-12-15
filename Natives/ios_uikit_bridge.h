#pragma once
#import <UIKit/UIKit.h>
#include "jni.h"

#define CLIPBOARD_COPY 2000
#define CLIPBOARD_PASTE 2001

UIViewController* tmpRootVC;

void showDialog(NSString* title, NSString* message);
jstring UIKit_accessClipboard(JNIEnv* env, jint action, jstring copySrc);
void UIKit_launchMinecraftSurfaceVC(UIWindow *window, NSDictionary *metadata);
void UIKit_returnToSplitView();
void launchInitialViewController(UIWindow *window);

void AWTInputBridge_sendKey(int keycode);
void PocketJRegisterSDLWindow(void *window);
void PocketJRefreshSDLGrabState(void);
BOOL PocketJHasSDLWindow(void);
BOOL PocketJSDLHandlesHardwareKeys(void);
BOOL PocketJSDLLogicalSize(int *width, int *height);
