#import <UIKit/UIKit.h>

@interface PJLoaderProgressViewController : UIViewController
- (instancetype)initWithName:(NSString *)name workspace:(NSString *)workspace;
- (void)finishMonitoring;
@end
