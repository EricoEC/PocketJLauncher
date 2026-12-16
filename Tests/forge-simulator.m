#import <UIKit/UIKit.h>
#import "PJLoaderInstallCoordinator.h"
#import "PJLoaderDependencies.h"
@interface ForgeQA : UIResponder<UIApplicationDelegate>
@property(nonatomic,strong) UIWindow *window;
@property(nonatomic,strong) UILabel *status;
@property(nonatomic,strong) UIButton *button;
@property(nonatomic,copy) NSString *root;
@end
@implementation ForgeQA
- (BOOL)application:(UIApplication *)application didFinishLaunchingWithOptions:(NSDictionary *)options {
    self.window = [[UIWindow alloc] initWithFrame:UIScreen.mainScreen.bounds];
    UIViewController *vc = [UIViewController new];
    vc.view.backgroundColor = UIColor.systemBackgroundColor;
    UILabel *title = [UILabel new]; title.text = @"PocketJ · Forge QA"; title.font = [UIFont preferredFontForTextStyle:UIFontTextStyleTitle1];
    UILabel *subtitle = [UILabel new]; subtitle.text = @"1.21.11 / 61.2.5 · 本地文件验证";
    self.status = [UILabel new]; self.status.numberOfLines = 0;
    self.button = [UIButton buttonWithType:UIButtonTypeSystem];
    [self.button addTarget:self action:@selector(run) forControlEvents:UIControlEventTouchUpInside];
    UIStackView *stack = [[UIStackView alloc] initWithArrangedSubviews:@[title,subtitle,self.status,self.button]];
    stack.axis = UILayoutConstraintAxisVertical; stack.spacing = 20;
    stack.translatesAutoresizingMaskIntoConstraints = NO; [vc.view addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[[stack.leadingAnchor constraintEqualToAnchor:vc.view.leadingAnchor constant:24], [stack.trailingAnchor constraintEqualToAnchor:vc.view.trailingAnchor constant:-24], [stack.centerYAnchor constraintEqualToAnchor:vc.view.centerYAnchor]]];
    self.window.rootViewController = vc; [self.window makeKeyAndVisible];
    self.root = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Forge QA 实例"];
    if ([PJLoaderInstallCoordinator resumeAt:self.root identity:@"qa"]) [self run];
    else { self.status.text = @"模拟器不运行 Java。使用 Mac 的真实补丁产物。"; [self.button setTitle:@"测试中断恢复" forState:UIControlStateNormal]; }
    return YES;
}
- (void)run {
    self.button.enabled = NO; self.status.text = @"正在验证加载器文件…";
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        NSString *result = [self exercise];
        dispatch_async(dispatch_get_main_queue(), ^{
            self.status.text = result;
            self.button.enabled = YES; [self.button setTitle:@"再次测试" forState:UIControlStateNormal];
        });
    });
}
- (NSString *)exercise {
    NSFileManager *fm = NSFileManager.defaultManager;
    PJLoaderInstallCoordinator *job = [PJLoaderInstallCoordinator resumeAt:self.root identity:@"qa"];
    NSError *error = nil;
    if (!job) {
        NSString *seed = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"fixture"];
        [fm removeItemAtPath:self.root error:NULL];
        if (![fm copyItemAtPath:seed toPath:self.root error:&error]) return error.localizedDescription;
        NSDictionary *profile = @{@"pocketjLoader":@"forge",@"pocketjLoaderVersion":@"61.2.5",@"pocketjMinecraftVersion":@"1.21.11"};
        job = [[PJLoaderInstallCoordinator alloc] initAt:self.root identity:@"qa" profile:profile repair:NO];
        if (job.invalidFile) return job.invalidFile;
        if (![job checkpoint:@"patch" error:&error]) return error.localizedDescription;
        return @"已写入检查点。重新启动测试宿主将自动验证。";
    }
    if ([PJLoaderInstallCoordinator resumeAt:self.root identity:@"different"]) return @"FAIL: 跨实例恢复";
    NSString *path = [self.root stringByAppendingPathComponent:@"libraries/net/minecraftforge/forge/1.21.11-61.2.5/forge-1.21.11-61.2.5-client.jar"];
    if (job.invalidFile) return job.invalidFile;
    NSString *saved = [path stringByAppendingString:@".saved"];
    if (![fm moveItemAtPath:path toPath:saved error:&error]) return error.localizedDescription;
    BOOL missing = job.invalidFile != nil;
    if (![@"damaged" writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:&error]) return error.localizedDescription;
    BOOL corrupt = job.invalidFile != nil;
    if (![fm removeItemAtPath:path error:&error] || ![fm moveItemAtPath:saved toPath:path error:&error]) return error.localizedDescription;
    if (!missing || !corrupt || job.invalidFile) return @"FAIL: 文件校验";
    [job clear];
    return @"PASS · 自动恢复检查点\n✓ 拒绝其他实例\n✓ 识别缺失与损坏文件\n✓ 恢复后通过 SHA-1 校验";
}
@end
int main(int argc, char **argv) { @autoreleasepool { return UIApplicationMain(argc,argv,nil,@"ForgeQA"); } }
