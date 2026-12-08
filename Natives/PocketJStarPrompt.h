#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Asks for a star once the launcher has actually been used.
///
/// The prompt is only offered after a session that reached the game and lasted
/// at least five minutes, and it is shown on the next start of the app. Once
/// it is accepted, written off or dismissed for good, it never comes back.
@interface PocketJStarPrompt : NSObject

/// Remember that a game session started. Cleared when the session is recorded.
+ (void)recordSessionStart;

/// Record a finished session. Only a session of at least five minutes counts.
+ (void)recordSessionWithDuration:(NSTimeInterval)duration;

/// Show the prompt when it is due. Safe to call more than once per launch.
+ (void)presentIfNeededFrom:(UIViewController *)controller;

/// Forget every piece of state. Used by the debug reset.
+ (void)reset;

@end

NS_ASSUME_NONNULL_END
