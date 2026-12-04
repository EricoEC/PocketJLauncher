#import "PocketJMotion.h"

@implementation PocketJFadeLabel

- (void)setText:(NSString *)text {
    BOOL changed = text && ![text isEqualToString:self.text ?: @""];
    if (!changed || !self.window || PocketJMotion.reduceMotion) {
        [super setText:text];
        return;
    }
    [UIView transitionWithView:self duration:0.22
                       options:UIViewAnimationOptionTransitionCrossDissolve |
                               UIViewAnimationOptionAllowUserInteraction
                    animations:^{ [super setText:text]; }
                    completion:nil];
}

@end

@implementation PocketJMotion

+ (BOOL)reduceMotion {
    return UIAccessibilityIsReduceMotionEnabled();
}

+ (void)revealViews:(NSArray<UIView *> *)views {
    if (self.reduceMotion) return;
    NSMutableArray<UIView *> *targets = [NSMutableArray array];
    for (UIView *view in views) {
        if (view.hidden) continue;
        view.alpha = 0.0;
        view.transform = CGAffineTransformMakeTranslation(0, 18);
        [targets addObject:view];
    }
    [targets enumerateObjectsUsingBlock:^(UIView *view, NSUInteger index, BOOL *stop) {
        [UIView animateWithDuration:0.6
                              delay:0.06 * index
             usingSpringWithDamping:0.86
              initialSpringVelocity:0.2
                            options:UIViewAnimationOptionAllowUserInteraction |
                                    UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            view.alpha = 1.0;
            view.transform = CGAffineTransformIdentity;
        } completion:nil];
    }];
}

+ (void)attachPressFeedbackTo:(UIControl *)control scale:(CGFloat)scale {
    __weak UIControl *weakControl = control;
    void (^setPressed)(BOOL) = ^(BOOL pressed) {
        UIControl *strong = weakControl;
        if (!strong || PocketJMotion.reduceMotion) return;
        [UIView animateWithDuration:pressed ? 0.18 : 0.45
                              delay:0
             usingSpringWithDamping:pressed ? 0.9 : 0.55
              initialSpringVelocity:0
                            options:UIViewAnimationOptionAllowUserInteraction |
                                    UIViewAnimationOptionBeginFromCurrentState
                         animations:^{
            strong.transform = pressed
                ? CGAffineTransformMakeScale(scale, scale)
                : CGAffineTransformIdentity;
        } completion:nil];
    };
    [control addAction:[UIAction actionWithHandler:^(UIAction *action) { setPressed(YES); }]
      forControlEvents:UIControlEventTouchDown | UIControlEventTouchDragEnter];
    [control addAction:[UIAction actionWithHandler:^(UIAction *action) { setPressed(NO); }]
      forControlEvents:UIControlEventTouchUpInside | UIControlEventTouchUpOutside |
                       UIControlEventTouchCancel | UIControlEventTouchDragExit];
}

+ (void)crossfadeView:(UIView *)view changes:(void (^)(void))changes {
    if (!view.window || self.reduceMotion) {
        changes();
        return;
    }
    [UIView transitionWithView:view duration:0.22
                       options:UIViewAnimationOptionTransitionCrossDissolve |
                               UIViewAnimationOptionAllowAnimatedContent |
                               UIViewAnimationOptionAllowUserInteraction
                    animations:changes
                    completion:nil];
}

+ (void)selectionHaptic {
    UISelectionFeedbackGenerator *generator = [UISelectionFeedbackGenerator new];
    [generator selectionChanged];
}

+ (void)impactHaptic {
    UIImpactFeedbackGenerator *generator =
        [[UIImpactFeedbackGenerator alloc] initWithStyle:UIImpactFeedbackStyleMedium];
    [generator impactOccurred];
}

@end
