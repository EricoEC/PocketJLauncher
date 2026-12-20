#import <UIKit/UIKit.h>

/// One user-initiated installation stage. Main queue only. Never owns game/JIT work.
@interface PJDownloadActivity : NSObject
- (void)beginWithTitle:(NSString *)title expired:(dispatch_block_t)expired;
- (void)updateFraction:(double)fraction;
- (void)finish:(BOOL)success;
@end
