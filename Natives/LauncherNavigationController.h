#import <UIKit/UIKit.h>

NSMutableArray<NSDictionary *> *localVersionList, *remoteVersionList;

FOUNDATION_EXPORT NSNotificationName const
    LauncherTaskStateDidChangeNotification;

@interface LauncherNavigationController : UINavigationController

@property(nonatomic) UIProgressView *progressViewMain, *progressViewSub;
@property(nonatomic) UILabel* progressText;

- (void)enterModInstallerWithPath:(NSString *)path hitEnterAfterWindowShown:(BOOL)hitEnter;
- (void)enterModInstaller;
- (void)enterModInstallerWithPath:(NSString *)path hitEnterAfterWindowShown:(BOOL)hitEnter requiredJavaVersion:(int)requiredJavaVersion;
- (void)resumeLoaderInstallation;
- (void)installPendingLoaderForProfile:(NSMutableDictionary *)profile sender:(UIButton *)sender;
- (void)fetchLocalVersionList;
- (void)reloadProfileList;
- (void)presentMaintenanceFrom:(UIViewController *)presenter;
- (void)setInteractionEnabled:(BOOL)enable forDownloading:(BOOL)downloading;
- (BOOL)hasActiveLaunchTask;
- (BOOL)isCurrentLaunchTaskPaused;
- (BOOL)selectedProfileNeedsDownload;
- (BOOL)selectedProfileHasInterruptedDownload;
- (void)pauseCurrentLaunchTask;
- (void)resumeCurrentLaunchTask;
- (void)cancelCurrentLaunchTask;
- (void)performInstallOrShowDetails:(id)sender;

@end
