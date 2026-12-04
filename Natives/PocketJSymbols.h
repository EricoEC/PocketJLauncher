#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// SF Symbols that degrade instead of disappearing.
///
/// A symbol that is newer than the running system makes -systemImageNamed:
/// return nil, which leaves an empty icon slot and shifts the row text. This
/// category walks an ordered chain: the requested name, a curated replacement,
/// then the same name with trailing components removed ("a.b.c.fill" ->
/// "a.b.c" -> "a.b" -> "a"), so every system shows the closest available glyph.
@interface UIImage (PocketJSymbol)
+ (nullable UIImage *)pj_symbolNamed:(nullable NSString *)name;
+ (nullable UIImage *)pj_symbolNamed:(nullable NSString *)name
                   withConfiguration:(nullable UIImageConfiguration *)configuration;
@end

@interface PocketJSymbols : NSObject

/// Plays the best available entrance animation for a symbol image view:
/// Draw On (iOS 26+), then Bounce (iOS 17+), then a spring scale and fade.
+ (void)playEntranceOnImageView:(UIImageView *)imageView;

/// Swaps the image with a cross dissolve, then plays the entrance animation.
+ (void)setImage:(nullable UIImage *)image
     onImageView:(UIImageView *)imageView
        animated:(BOOL)animated;

@end

NS_ASSUME_NONNULL_END
