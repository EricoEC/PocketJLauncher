#import <UIKit/UIKit.h>

@interface ModernLaunchViewController : UIViewController

/// Show the transfer of the running download. Called while a task is
/// downloading, so the home screen never looks idle.
- (void)updateDownloadProgress:(double)fraction text:(NSString *)text;

@end
