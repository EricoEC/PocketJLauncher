#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// A label that cross dissolves when its text changes while it is on screen.
@interface PocketJFadeLabel : UILabel
@end

/// Shared motion for the launcher UI. Every entry point returns immediately,
/// leaving views in their final state, when Reduce Motion is on.
@interface PocketJMotion : NSObject
@property(class, nonatomic, readonly) BOOL reduceMotion;

/// Fades and lifts the views in one after another with a light spring.
+ (void)revealViews:(NSArray<UIView *> *)views;

/// Springs a control down slightly while it is held.
+ (void)attachPressFeedbackTo:(UIControl *)control scale:(CGFloat)scale;

/// Cross dissolves any view while `changes` mutates it.
+ (void)crossfadeView:(UIView *)view changes:(void (^)(void))changes;

+ (void)selectionHaptic;
+ (void)impactHaptic;
@end

NS_ASSUME_NONNULL_END
