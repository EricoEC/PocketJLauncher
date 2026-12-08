#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Keeps UIKit responder changes and SDL text-input calls on the main thread.
///
/// Minecraft 26.x drives SDL3 from a Java thread. SDL's UIKit backend calls
/// -[UITextField becomeFirstResponder] straight from that thread, which trips
/// the UIKit main-thread checker (FrontBoardServices assertBarrierOnQueue) and
/// kills the process with EXC_BREAKPOINT. See PLAN_v1.8.md P0-07.
@interface PocketJMainThreadGuard : NSObject

/// Installs the responder swizzle and the SDL text-input interception.
/// Safe to call more than once.
+ (void)install;

/// Runs `block` on the main thread. Executes inline when already on it.
/// Never waits for the main thread, so it cannot deadlock the game thread.
+ (void)runOnMainThread:(dispatch_block_t)block;

/// YES when the block was executed inline instead of being enqueued.
+ (BOOL)isMainThread;

@end

NS_ASSUME_NONNULL_END
