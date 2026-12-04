#import "PocketJSymbols.h"
#import "PocketJMotion.h"

static NSDictionary<NSString *, NSArray<NSString *> *> *PocketJSymbolReplacements(void) {
    static NSDictionary *table;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        table = @{
            @"hand.draw.fill": @[@"hand.tap.fill", @"hand.point.up.left.fill"],
            @"cursorarrow.click.badge.clock": @[@"cursorarrow.click", @"cursorarrow"],
            @"cursorarrow.motionlines": @[@"cursorarrow.rays", @"cursorarrow"],
            @"rectangle.expand.vertical": @[@"arrow.up.and.down.square", @"rectangle"],
            @"textformat.abc.dottedunderline": @[@"textformat.abc", @"textformat"],
            @"photo.on.rectangle.angled": @[@"photo.on.rectangle", @"photo"],
            @"doc.badge.gearshape": @[@"doc.text", @"doc"],
            @"network.badge.shield.half.filled": @[@"network", @"lock.shield"],
            @"keyboard.badge.ellipsis": @[@"keyboard"],
            @"checklist": @[@"list.bullet", @"list.bullet.rectangle"],
            @"app.connected.to.app.below.fill": @[@"app.badge", @"app.fill"],
            @"exclamationmark.bubble.fill": @[@"exclamationmark.bubble", @"bubble.left.fill"],
            @"cup.and.saucer.fill": @[@"cup.and.saucer", @"heart.fill"],
            @"speaker.zzz": @[@"speaker.slash", @"speaker"],
            @"wave.3.left": @[@"dot.radiowaves.left.and.right"],
            @"iphone.and.arrow.forward": @[@"iphone", @"arrow.right.circle"],
            @"record.circle": @[@"circle.circle", @"circle.fill"],
            @"wand.and.stars": @[@"sparkles", @"star"],
        };
    });
    return table;
}

// Newer glyphs preferred when the running system has them. An older system
// returns nil for these, and the chain continues with the original name.
static NSDictionary<NSString *, NSArray<NSString *> *> *PocketJSymbolUpgrades(void) {
    static NSDictionary *table;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        table = @{
            @"arrow.clockwise": @[@"arrow.trianglehead.clockwise"],
            @"arrow.counterclockwise": @[@"arrow.trianglehead.counterclockwise"],
            @"arrow.triangle.2.circlepath": @[@"arrow.trianglehead.2.clockwise.rotate.90"],
            @"wand.and.stars": @[@"wand.and.sparkles"],
        };
    });
    return table;
}

@implementation UIImage (PocketJSymbol)

+ (UIImage *)pj_symbolNamed:(NSString *)name {
    return [self pj_symbolNamed:name withConfiguration:nil];
}

+ (UIImage *)pj_symbolNamed:(NSString *)name withConfiguration:(UIImageConfiguration *)configuration {
    if (name.length == 0) return nil;
    NSMutableArray<NSString *> *candidates =
        [NSMutableArray arrayWithArray:PocketJSymbolUpgrades()[name] ?: @[]];
    [candidates addObject:name];
    [candidates addObjectsFromArray:PocketJSymbolReplacements()[name] ?: @[]];
    if ([name containsString:@"."]) {
        NSMutableArray<NSString *> *parts =
            [[name componentsSeparatedByString:@"."] mutableCopy];
        while (parts.count > 1) {
            [parts removeLastObject];
            [candidates addObject:[parts componentsJoinedByString:@"."]];
        }
        [candidates addObject:@"circle.fill"];
    }
    for (NSString *candidate in candidates) {
        UIImage *image = configuration
            ? [UIImage systemImageNamed:candidate withConfiguration:configuration]
            : [UIImage systemImageNamed:candidate];
        if (image) {
            return image;
        }
    }
    return nil;
}

@end

@implementation PocketJSymbols

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Warc-performSelector-leaks"

+ (id)effectNamed:(NSString *)className selector:(NSString *)selectorName {
    Class effectClass = NSClassFromString(className);
    SEL effectSelector = NSSelectorFromString(selectorName);
    if (effectClass && [effectClass respondsToSelector:effectSelector]) {
        return [effectClass performSelector:effectSelector];
    }
    return nil;
}

// -addSymbolEffect:options:animated: takes a BOOL, which performSelector cannot pass.
+ (BOOL)addSymbolEffect:(id)effect toImageView:(UIImageView *)imageView animated:(BOOL)animated {
    SEL add = NSSelectorFromString(@"addSymbolEffect:options:animated:");
    if (!effect || ![imageView respondsToSelector:add]) return NO;
    id options = [self effectNamed:@"NSSymbolEffectOptions" selector:@"options"];
    NSMethodSignature *signature = [imageView methodSignatureForSelector:add];
    NSInvocation *invocation = [NSInvocation invocationWithMethodSignature:signature];
    invocation.target = imageView;
    invocation.selector = add;
    [invocation setArgument:&effect atIndex:2];
    [invocation setArgument:&options atIndex:3];
    [invocation setArgument:&animated atIndex:4];
    [invocation invoke];
    return YES;
}

+ (void)removeAllEffectsFromImageView:(UIImageView *)imageView {
    SEL removeAll = NSSelectorFromString(@"removeAllSymbolEffects");
    if ([imageView respondsToSelector:removeAll]) [imageView performSelector:removeAll];
    imageView.alpha = 1.0;
}

+ (void)playEntranceOnImageView:(UIImageView *)imageView {
    if (!imageView || PocketJMotion.reduceMotion) return;
    __weak UIImageView *weakView = imageView;
    BOOL played = NO;
    if (@available(iOS 26.0, *)) {
        // SF Symbols 7 Draw On only shows a symbol that is currently hidden, so
        // hide it without animation first, then draw it back. Looked up by name
        // so older SDKs still build.
        id off = [self effectNamed:@"NSSymbolDrawOffEffect" selector:@"effectWithByLayer"];
        id on = [self effectNamed:@"NSSymbolDrawOnEffect" selector:@"effectWithByLayer"];
        if (off && on && [self addSymbolEffect:off toImageView:imageView animated:NO]) {
            dispatch_async(dispatch_get_main_queue(), ^{
                UIImageView *view = weakView;
                if (view) [self addSymbolEffect:on toImageView:view animated:YES];
            });
            played = YES;
        }
    }
    if (!played) {
        if (@available(iOS 17.0, *)) {
            id bounce = [self effectNamed:@"NSSymbolBounceEffect" selector:@"effect"];
            played = [self addSymbolEffect:bounce toImageView:imageView animated:YES];
        }
    }
    if (played) {
        // Whatever the effect did, leave the glyph fully visible afterwards.
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(1.6 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            UIImageView *view = weakView;
            if (view) [self removeAllEffectsFromImageView:view];
        });
        return;
    }
    // iOS 14-16: no symbol effects, so approximate with a spring.
    imageView.alpha = 0.0;
    imageView.transform = CGAffineTransformMakeScale(0.6, 0.6);
    [UIView animateWithDuration:0.5 delay:0 usingSpringWithDamping:0.62
          initialSpringVelocity:0.4
                        options:UIViewAnimationOptionAllowUserInteraction
                     animations:^{
        imageView.alpha = 1.0;
        imageView.transform = CGAffineTransformIdentity;
    } completion:nil];
}

#pragma clang diagnostic pop

+ (void)setImage:(UIImage *)image onImageView:(UIImageView *)imageView animated:(BOOL)animated {
    if (!imageView || imageView.image == image) return;
    if (!animated || !imageView.window || PocketJMotion.reduceMotion) {
        imageView.image = image;
        return;
    }
    [UIView transitionWithView:imageView duration:0.22
                       options:UIViewAnimationOptionTransitionCrossDissolve |
                               UIViewAnimationOptionAllowUserInteraction
                    animations:^{ imageView.image = image; }
                    completion:nil];
    [self playEntranceOnImageView:imageView];
}

@end
