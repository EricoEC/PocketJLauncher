#import "PJLogHistoryController.h"
#import "PocketJCrashDiagnostics.h"
#import "Core/PJGameLogs.h"
#include "PocketJEnvironment.h"
#import "ModernSettingsViewController.h"
#import "PocketJSymbols.h"

#import <QuartzCore/QuartzCore.h>
#import <MessageUI/MessageUI.h>

#import "LauncherPreferences.h"
#import "LauncherNavigationController.h"
#import "LauncherPrefContCfgViewController.h"
#import "LauncherPrefManageJREViewController.h"
#import "ModernUITheme.h"
#import "PocketJCommunity.h"
#import "PocketJSourceRegistry.h"
#import "PocketJDownloadManager.h"
#import "PocketJSourceListViewController.h"
#import "PocketJUpdateChecker.h"
#import "PocketJUpdatePrompt.h"
#import "PocketJBackgroundSettingsViewController.h"
#import "stikdebug/StikDebugViewController.h"
#import "UIKit+hook.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

static NSString *const ModernSettingTypeCapability = @"capability";
static NSString *const ModernSettingTypeSwitch = @"switch";
static NSString *const ModernSettingTypeSlider = @"slider";
static NSString *const ModernSettingTypePicker = @"picker";
static NSString *const ModernSettingTypeText = @"text";
static NSString *const ModernSettingTypeNavigation = @"navigation";
static NSString *const ModernSettingTypeAction = @"action";
static NSString *const ModernSettingTypeInformation = @"information";
static NSString *const ModernSettingTypeLink = @"link";
// A link row with two accessories: a QR button and the open arrow.
static NSString *const ModernSettingTypeGroupLink = @"groupLink";
static NSString *const PocketJGitHubURLString = @"https://github.com/EricoEC/PocketJLauncher";
static NSCache<NSString *, UIImage *> *PocketJCreditsImageCache;

@interface ModernSettingsViewController () <MFMailComposeViewControllerDelegate>
@property(nonatomic) NSArray<NSDictionary *> *sections;
@property(nonatomic, copy) NSString *displayedLogPath;
@end

@implementation ModernSettingsViewController

- (instancetype)init {
    return [super initWithStyle:UITableViewStyleInsetGrouped];
}

- (NSDictionary *)item:(NSString *)key
               section:(NSString *)section
                  type:(NSString *)type
                  icon:(NSString *)icon {
    return @{
        @"key": key ?: @"",
        @"section": section ?: @"",
        @"type": type,
        @"icon": icon ?: @"gearshape",
    };
}

- (NSDictionary *)slider:(NSString *)key
                 section:(NSString *)section
                    icon:(NSString *)icon
                     min:(NSInteger)minimum
                     max:(NSInteger)maximum
                  suffix:(NSString *)suffix {
    NSMutableDictionary *item =
        [[self item:key section:section type:ModernSettingTypeSlider icon:icon]
            mutableCopy];
    item[@"min"] = @(minimum);
    item[@"max"] = @(maximum);
    item[@"suffix"] = suffix ?: @"";
    return item;
}

- (NSDictionary *)fixedItemWithTitle:(NSString *)title
                                value:(NSString *)value
                                 type:(NSString *)type
                                 icon:(NSString *)icon
                                  key:(NSString *)key {
    return @{
        @"title": title,
        @"value": value ?: @"",
        @"type": type,
        @"icon": icon ?: @"info.circle",
        @"key": key ?: @"",
        @"section": @"",
    };
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = localize(@"设置", nil);
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeAutomatic;
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];
    static dispatch_once_t cacheOnceToken;
    dispatch_once(&cacheOnceToken, ^{
        PocketJCreditsImageCache = [NSCache new];
        PocketJCreditsImageCache.countLimit = 8;
    });
    self.tableView.rowHeight = UITableViewAutomaticDimension;
    self.tableView.estimatedRowHeight = 72.0;
    self.tableView.sectionHeaderHeight = UITableViewAutomaticDimension;
    self.tableView.sectionFooterHeight = UITableViewAutomaticDimension;
    [self buildSections];
    [NSNotificationCenter.defaultCenter addObserver:self
        selector:@selector(jitStateDidChange:)
        name:@"PocketJJITStateDidChangeNotification" object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(updateAvailabilityDidChange:)
        name:PocketJUpdateAvailabilityDidChangeNotification object:nil];
}

- (void)updateAvailabilityDidChange:(NSNotification *)notification {
    [self buildSections];
    [self.tableView reloadData];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)jitStateDidChange:(NSNotification *)notification {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.tableView reloadData];
    });
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self.navigationController setNavigationBarHidden:NO animated:animated];
    [self.tableView reloadData];
}

- (void)buildSections {
    NSArray *rendererKeys = getRendererKeys(NO);
    NSArray *rendererNames = getRendererNames(NO);
    NSInteger physicalMemory =
        (NSInteger)(NSProcessInfo.processInfo.physicalMemory / 1048576);

    NSMutableDictionary *appIcon =
        [[self item:@"appicon"
             section:@"general"
                type:ModernSettingTypePicker
                icon:@"paintbrush"] mutableCopy];
    appIcon[@"values"] = @[@"automatic", @"AppIcon-White", @"AppIcon-Dark"];
    appIcon[@"labels"] = @[
        localize(@"preference.title.appicon-automatic", nil),
        localize(@"preference.title.appicon-default", nil),
        localize(@"preference.title.appicon-dark", nil)
    ];

    NSMutableDictionary *renderer =
        [[self item:@"renderer"
             section:@"video"
                type:ModernSettingTypePicker
                icon:@"cpu"] mutableCopy];
    renderer[@"values"] = rendererKeys;
    renderer[@"labels"] = rendererNames;

    NSMutableDictionary *resetWarnings =
        [[self item:@"reset_warnings"
             section:@"general"
                type:ModernSettingTypeAction
                icon:@"exclamationmark.triangle"] mutableCopy];
    resetWarnings[@"action"] = @"resetWarnings";

    NSMutableDictionary *resetSettings =
        [[self item:@"reset_settings"
             section:@"general"
                type:ModernSettingTypeAction
                icon:@"arrow.counterclockwise"] mutableCopy];
    resetSettings[@"action"] = @"resetSettings";
    resetSettings[@"destructive"] = @YES;

    NSMutableDictionary *eraseDemo =
        [[self item:@"erase_demo_data"
             section:@"general"
                type:ModernSettingTypeAction
                icon:@"trash"] mutableCopy];
    eraseDemo[@"action"] = @"eraseDemo";
    eraseDemo[@"destructive"] = @YES;

    NSDictionary *controlPane =
        [self fixedItemWithTitle:localize(@"preference.title.default_gamepad_ctrl", nil)
                          value:@""
                           type:ModernSettingTypeNavigation
                           icon:@"gamecontroller"
                            key:@"controls"];
    NSDictionary *runtimePane =
        [self fixedItemWithTitle:localize(@"preference.title.manage_runtime", nil)
                          value:@"Java 8 / 17 / 21 / 25"
                           type:ModernSettingTypeNavigation
                           icon:@"cup.and.saucer.fill"
                            key:@"runtime"];
    NSDictionary *backgroundPane =
        [self fixedItemWithTitle:localize(@"启动器背景", nil)
                          value:localize(@"选择图片、裁剪并调整透明度", nil)
                           type:ModernSettingTypeNavigation
                           icon:@"photo.on.rectangle.angled"
                            key:@"launcherBackground"];
    NSMutableDictionary *fluidButtonSlide =
        [[self item:@"fluid_button_slide"
             section:@"control"
                type:ModernSettingTypeSwitch
                icon:@"hand.draw.fill"] mutableCopy];
    fluidButtonSlide[@"title"] = localize(@"丝滑滑入按键", nil);
    fluidButtonSlide[@"detail"] =
        localize(@"滑入即触发，跨缝不中断，并支持四向对角移动。", nil);

    NSMutableDictionary *legacyCompatibility =
        [[self item:@"legacy_compatibility"
             section:@"general"
                type:ModernSettingTypeSwitch
                icon:@"clock.arrow.trianglehead.counterclockwise.rotate.90"] mutableCopy];
    legacyCompatibility[@"title"] =
        localize(@"preference.title.legacy_compatibility", nil);
    legacyCompatibility[@"detail"] =
        localize(@"preference.detail.legacy_compatibility", nil);

    NSMutableDictionary *logViewer =
        [[self fixedItemWithTitle:localize(@"启动与错误日志", nil)
                           value:@""
                            type:ModernSettingTypeAction
                            icon:@"doc.text.magnifyingglass"
                             key:@"viewLog"] mutableCopy];
    logViewer[@"action"] = @"viewLog";
    NSMutableDictionary *logShare =
        [[self fixedItemWithTitle:localize(@"导出诊断日志", nil)
                           value:@""
                            type:ModernSettingTypeAction
                            icon:@"square.and.arrow.up"
                             key:@"shareLog"] mutableCopy];
    logShare[@"action"] = @"shareLog";

    NSMutableDictionary *creator =
        [[self fixedItemWithTitle:@"Erico"
                           value:localize(@"PocketJ Launcher 制作者", nil)
                            type:ModernSettingTypeLink
                            icon:@"person.crop.circle.fill"
                             key:@"credits_erico"] mutableCopy];
    creator[@"url"] = @"https://github.com/EricoEC";
    creator[@"avatarURL"] = @"https://github.com/EricoEC.png?size=128";

    // Mirrors the home row's default: shown until the user dismisses it.
    BOOL communityRowHidden = PocketJCommunity.isHomeRowHidden;
    NSMutableDictionary *showCommunity =
        [[self fixedItemWithTitle:localize(@"在首页显示交流群入口", nil)
                           value:communityRowHidden ? localize(@"已隐藏", nil) : localize(@"显示中", nil)
                            type:ModernSettingTypeSwitch
                            icon:@"house"
                             key:@"community_row"] mutableCopy];
    showCommunity[@"section"] = @"community";

    NSMutableDictionary *qqGroup =
        [[self fixedItemWithTitle:@"QQ"
                           value:PocketJQQGroupNumber
                            type:ModernSettingTypeGroupLink
                            icon:@"bubble.left.and.bubble.right.fill"
                             key:@"community_qq"] mutableCopy];
    qqGroup[@"group"] = @"qq";
    NSMutableDictionary *telegramGroup =
        [[self fixedItemWithTitle:@"Telegram"
                           value:PocketJTelegramGroupURLString
                            type:ModernSettingTypeGroupLink
                            icon:@"paperplane.fill"
                             key:@"community_telegram"] mutableCopy];
    telegramGroup[@"group"] = @"telegram";

    NSMutableDictionary *downloadSource =
        [[self item:@"source"
             section:@"network"
                type:ModernSettingTypePicker
                icon:@"arrow.up.arrow.down.circle"] mutableCopy];
    downloadSource[@"title"] = localize(@"下载源", nil);
    downloadSource[@"detail"] = localize(@"根据实际下载表现选择可用来源。", nil);
    downloadSource[@"values"] = @[@"automatic", @"official_preferred", @"mirror", @"official"];
    downloadSource[@"labels"] = @[
        localize(@"自动选择", nil),
        localize(@"官方优先", nil),
        localize(@"镜像优先", nil),
        localize(@"仅官方源", nil),
    ];

    NSMutableDictionary *retestSource =
        [[self item:@"retest_source"
             section:@"network"
                type:ModernSettingTypeAction
                icon:@"speedometer"] mutableCopy];
    retestSource[@"title"] = localize(@"全部源与测速", nil);
    retestSource[@"action"] = @"openSourceList";

    self.sections = @[
        @{
            @"title": localize(@"运行环境", nil),
            @"footer": localize(@"JIT 取决于当前启动方式；内存权限取决于安装包的签名与描述文件。", nil),
            @"items": @[
                [self fixedItemWithTitle:@"JIT" value:@"" type:ModernSettingTypeCapability icon:@"bolt.fill" key:@"jit"],
                [self fixedItemWithTitle:localize(@"扩展虚拟地址空间", nil) value:@"" type:ModernSettingTypeCapability icon:@"memorychip" key:@"extendedVA"],
                [self fixedItemWithTitle:localize(@"更高内存上限", nil) value:@"" type:ModernSettingTypeCapability icon:@"gauge.with.dots.needle.67percent" key:@"memoryLimit"],
            ],
        },
        @{
            @"title": localize(@"网络", nil),
            @"footer": localize(@"内置源，不接受任意外链地址。", nil),
            @"items": @[
                downloadSource,
                retestSource,
                @{@"key":@"serial_downloads", @"section":@"network", @"type":ModernSettingTypeSwitch, @"icon":@"arrow.down.circle",
                  @"title":localize(@"单线程下载",nil), @"detail":localize(@"关闭时自动并发。开启后每个下载队列一次只传输一个文件。",nil)},
            ],
        },
        @{
            @"title": localize(@"preference.section.general", nil),
            @"items": @[
                @{@"title":localize(@"检查与修复实例", nil), @"type":ModernSettingTypeAction,
                  @"action":@"maintainInstance", @"key":@"maintainInstance", @"icon":@"wrench.and.screwdriver"},
                legacyCompatibility,
                @{@"key":@"audit_on_launch", @"section":@"general", @"type":ModernSettingTypeSwitch, @"icon":@"checkmark.shield",
                  @"title":localize(@"启动前检查游戏文件", nil), @"detail":localize(@"校验游戏核心、依赖和资源，自动补齐或替换异常文件后启动。不会检查存档和模组。", nil)},
                [self item:@"cosmetica" section:@"general" type:ModernSettingTypeSwitch icon:@"eyeglasses"],
                [self item:@"debug_logging" section:@"general" type:ModernSettingTypeSwitch icon:@"doc.badge.gearshape"],
                appIcon,
                backgroundPane,
                resetWarnings,
                resetSettings,
                eraseDemo,
            ],
        },
        @{
            @"title": localize(@"preference.section.video", nil),
            @"items": @[
                renderer,
                [self slider:@"resolution" section:@"video" icon:@"viewfinder" min:25 max:150 suffix:@"%"],
                [self item:@"max_framerate" section:@"video" type:ModernSettingTypeSwitch icon:@"timelapse"],
                [self item:@"performance_hud" section:@"video" type:ModernSettingTypeSwitch icon:@"waveform.path.ecg"],
                [self item:@"fullscreen_airplay" section:@"video" type:ModernSettingTypeSwitch icon:@"airplayvideo"],
                [self item:@"silence_other_audio" section:@"video" type:ModernSettingTypeSwitch icon:@"speaker.slash"],
                [self item:@"silence_with_switch" section:@"video" type:ModernSettingTypeSwitch icon:@"speaker.zzz"],
                [self item:@"allow_microphone" section:@"video" type:ModernSettingTypeSwitch icon:@"mic"],
            ],
        },
        @{
            @"title": localize(@"preference.section.control", nil),
            @"items": @[
                controlPane,
                fluidButtonSlide,
                [self item:@"hardware_hide" section:@"control" type:ModernSettingTypeSwitch icon:@"eye.slash"],
                [self item:@"recording_hide" section:@"control" type:ModernSettingTypeSwitch icon:@"record.circle"],
                [self item:@"gesture_mouse" section:@"control" type:ModernSettingTypeSwitch icon:@"cursorarrow.click"],
                [self item:@"gesture_hotbar" section:@"control" type:ModernSettingTypeSwitch icon:@"hand.tap"],
                [self item:@"disable_haptics" section:@"control" type:ModernSettingTypeSwitch icon:@"wave.3.left"],
                [self item:@"slideable_hotbar" section:@"control" type:ModernSettingTypeSwitch icon:@"slider.horizontal.below.rectangle"],
                [self slider:@"press_duration" section:@"control" icon:@"cursorarrow.click.badge.clock" min:100 max:1000 suffix:@" ms"],
                [self slider:@"button_scale" section:@"control" icon:@"aspectratio" min:50 max:500 suffix:@"%"],
                [self slider:@"mouse_scale" section:@"control" icon:@"arrow.up.left.and.arrow.down.right.circle" min:25 max:300 suffix:@"%"],
                [self slider:@"mouse_speed" section:@"control" icon:@"cursorarrow.motionlines" min:25 max:300 suffix:@"%"],
                [self item:@"virtmouse_enable" section:@"control" type:ModernSettingTypeSwitch icon:@"cursorarrow.rays"],
                [self item:@"gyroscope_enable" section:@"control" type:ModernSettingTypeSwitch icon:@"gyroscope"],
                [self item:@"gyroscope_invert_x_axis" section:@"control" type:ModernSettingTypeSwitch icon:@"arrow.left.and.right"],
                [self slider:@"gyroscope_sensitivity" section:@"control" icon:@"move.3d" min:50 max:300 suffix:@"%"],
            ],
        },
        @{
            @"title": localize(@"preference.section.java", nil),
            @"items": @[
                runtimePane,
                [self item:@"java_args" section:@"java" type:ModernSettingTypeText icon:@"text.badge.plus"],
                [self item:@"env_variables" section:@"java" type:ModernSettingTypeText icon:@"terminal"],
                [self item:@"auto_ram" section:@"java" type:ModernSettingTypeSwitch icon:@"wand.and.stars"],
                [self slider:@"allocated_memory" section:@"java" icon:@"memorychip" min:250 max:(NSInteger)(physicalMemory * 0.85) suffix:@" MB"],
            ],
        },
        @{
            @"title": localize(@"preference.section.debug", nil),
            @"footer": localize(@"仅在排查启动或兼容问题时修改。", nil),
            @"items": @[
                [self item:@"debug_always_attached_jit" section:@"debug" type:ModernSettingTypeSwitch icon:@"app.connected.to.app.below.fill"],
                [self item:@"debug_hide_home_indicator" section:@"debug" type:ModernSettingTypeSwitch icon:@"iphone.and.arrow.forward"],
                [self item:@"debug_ipad_ui" section:@"debug" type:ModernSettingTypeSwitch icon:@"ipad"],
                [self item:@"debug_wide_ui" section:@"debug" type:ModernSettingTypeSwitch icon:@"rectangle.expand.vertical"],
                [self item:@"debug_auto_correction" section:@"debug" type:ModernSettingTypeSwitch icon:@"textformat.abc.dottedunderline"],
            ],
        },
        @{
            @"title": localize(@"诊断", nil),
            @"footer": localize(@"启动失败不会静默处理；可直接查看或导出原版内核日志。", nil),
            @"items": @[logViewer, logShare],
        },
        @{
            @"title": localize(@"关于", nil),
            @"items": @[
                [self fixedItemWithTitle:localize(@"版本", nil) value:[@"v" stringByAppendingString:NSBundle.mainBundle.infoDictionary[@"CFBundleShortVersionString"] ?: @"?"] type:ModernSettingTypeInformation icon:@"number" key:@""],
                [self fixedItemWithTitle:@"GitHub" value:PocketJGitHubURLString type:ModernSettingTypeLink icon:@"chevron.left.forwardslash.chevron.right" key:@"github"],
                [self fixedItemWithTitle:localize(@"兼容系统", nil) value:@"iOS 14–27" type:ModernSettingTypeInformation icon:@"iphone" key:@""],
                creator,
                qqGroup,
                telegramGroup,
                showCommunity,
                @{
                    @"title": localize(@"软件更新", nil),
                    @"type": ModernSettingTypeAction,
                    @"icon": @"arrow.clockwise.circle.fill",
                    @"key": @"checkUpdates",
                    @"section": @"",
                    @"action": @"checkUpdates",
                    @"glassButton": @YES,
                },
            ],
        },
    ];
    NSDictionary *release = PocketJUpdateChecker.shared.availableRelease;
    if (release) {
        NSString *tag = release[@"tag_name"] ?: localize(@"新版本", nil);
        NSMutableDictionary *update = [[self fixedItemWithTitle:localize(@"PocketJ 有新版本", nil)
            value:tag type:ModernSettingTypeLink icon:@"arrow.down.circle.fill" key:@"availableUpdate"] mutableCopy];
        update[@"url"] = release[@"html_url"] ?: PocketJGitHubURLString;
        NSMutableArray *all = [self.sections mutableCopy];
        [all insertObject:@{@"title": localize(@"软件更新", nil), @"items": @[update]} atIndex:0];
        self.sections = all;
    }
}

- (NSDictionary *)itemAtIndexPath:(NSIndexPath *)indexPath {
    return self.sections[indexPath.section][@"items"][indexPath.row];
}

- (NSString *)preferenceKeyForItem:(NSDictionary *)item {
    NSString *section = item[@"section"];
    NSString *key = item[@"key"];
    if (!section.length || !key.length) return @"";
    return [NSString stringWithFormat:@"%@.%@", section, key];
}

- (NSString *)titleForItem:(NSDictionary *)item {
    NSString *title = item[@"title"];
    if (title.length) return title;
    return localize([NSString stringWithFormat:@"preference.title.%@", item[@"key"]], nil);
}

- (BOOL)isDownloadSourceItem:(NSDictionary *)item {
    return [item[@"key"] isEqualToString:@"source"] &&
           [item[@"section"] isEqualToString:@"network"];
}

- (NSString *)detailForItem:(NSDictionary *)item {
    NSString *key = item[@"key"];
    // The source row reports the measured result, so it must not use the
    // static description.
    if ([self isDownloadSourceItem:item]) {
        return PocketJSourceRegistry.shared.summary;
    }
    NSString *explicitDetail = item[@"detail"];
    if (explicitDetail.length) return explicitDetail;
    if (!key.length) return nil;
    NSString *localizationKey =
        [NSString stringWithFormat:@"preference.detail.%@", key];
    NSString *detail = localize(localizationKey, nil);
    return [detail isEqualToString:localizationKey] ? nil : detail;
}

- (NSString *)detailForItem:(NSDictionary *)item value:(NSString *)value {
    if ([self isDownloadSourceItem:item]) {
        // PocketJSourceRegistry.summary already carries the active mode
        // (e.g. "自动选择", "自动 · host · speed", "官方优先", "镜像优先",
        // "仅官方（严格）"); never prepend the picker label a second time.
        NSString *summary = PocketJSourceRegistry.shared.summary;
        return summary.length ? summary : value;
    }
    NSString *detail = [self detailForItem:item];
    if (!detail.length) return value;
    if (!value.length) return detail;
    if ([detail isEqualToString:value]) return value;
    return [NSString stringWithFormat:@"%@\n%@", value, detail];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return self.sections.count;
}

- (NSInteger)tableView:(UITableView *)tableView
 numberOfRowsInSection:(NSInteger)section {
    return [self.sections[section][@"items"] count];
}

- (NSString *)tableView:(UITableView *)tableView
 titleForHeaderInSection:(NSInteger)section {
    return self.sections[section][@"title"];
}

- (NSString *)tableView:(UITableView *)tableView
 titleForFooterInSection:(NSInteger)section {
    return self.sections[section][@"footer"];
}

- (BOOL)capabilityForKey:(NSString *)key {
    if ([key isEqualToString:@"jit"]) return isJITEnabled(YES);
    if ([key isEqualToString:@"extendedVA"]) {
        return getEntitlementValue(
            @"com.apple.developer.kernel.extended-virtual-addressing");
    }
    return getEntitlementValue(
        @"com.apple.developer.kernel.increased-memory-limit");
}

- (NSString *)displayValueForPicker:(NSDictionary *)item {
    NSString *current = getPrefObject([self preferenceKeyForItem:item]);
    NSArray *values = item[@"values"];
    NSArray *labels = item[@"labels"];
    NSUInteger index = [values indexOfObject:current ?: @""];
    if (index != NSNotFound && index < labels.count) return labels[index];
    return current.length ? current : localize(@"自动", nil);
}

- (BOOL)itemIsEnabled:(NSDictionary *)item {
    NSString *key = item[@"key"];
    if ([key isEqualToString:@"appicon"]) {
        return UIApplication.sharedApplication.supportsAlternateIcons;
    }
    if ([key isEqualToString:@"max_framerate"]) {
        return UIScreen.mainScreen.maximumFramesPerSecond > 60;
    }
    if ([key isEqualToString:@"performance_hud"]) {
        return [CAMetalLayer instancesRespondToSelector:@selector(developerHUDProperties)];
    }
    if ([key isEqualToString:@"allocated_memory"]) {
        return !getPrefBool(@"java.auto_ram");
    }
    return YES;
}

- (UITableViewCell *)tableView:(UITableView *)tableView
         cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    NSDictionary *item = [self itemAtIndexPath:indexPath];
    NSString *type = item[@"type"];
    NSString *reuseIdentifier = [NSString stringWithFormat:@"NativeSettingCell.%@",
        type ?: @"default"];
    UITableViewCell *cell =
        [tableView dequeueReusableCellWithIdentifier:reuseIdentifier];
    if (!cell) {
        cell = [[UITableViewCell alloc]
            initWithStyle:UITableViewCellStyleSubtitle
          reuseIdentifier:reuseIdentifier];
    }

    if (@available(iOS 14.0, *)) {
        cell.contentConfiguration = nil;
    }
    cell.accessoryType = UITableViewCellAccessoryNone;
    cell.accessoryView = nil;
    cell.selectionStyle = UITableViewCellSelectionStyleDefault;
    cell.accessibilityHint = nil;
    cell.accessibilityIdentifier = nil;
    cell.textLabel.text = [self titleForItem:item];
    cell.detailTextLabel.text = [self detailForItem:item];
    cell.textLabel.numberOfLines = 0;
    cell.textLabel.lineBreakMode = NSLineBreakByWordWrapping;
    cell.detailTextLabel.numberOfLines = 0;
    cell.detailTextLabel.lineBreakMode = NSLineBreakByWordWrapping;
    [cell.textLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                   forAxis:UILayoutConstraintAxisHorizontal];
    [cell.detailTextLabel setContentCompressionResistancePriority:UILayoutPriorityDefaultLow
                                                         forAxis:UILayoutConstraintAxisHorizontal];
    cell.imageView.image = [UIImage pj_symbolNamed:item[@"icon"]];
    NSString *avatarURL = item[@"avatarURL"];
    if (avatarURL.length) {
        UIImage *cachedAvatar = [PocketJCreditsImageCache objectForKey:avatarURL]
            ?: [self cachedAvatarForURL:avatarURL];
        // Always a 44 pt circle; never let the source image size drive the row.
        cell.imageView.contentMode = UIViewContentModeScaleAspectFit;
        if (cachedAvatar) {
            if (PocketJCreditsImageCache) {
                [PocketJCreditsImageCache setObject:cachedAvatar forKey:avatarURL];
            }
            cell.imageView.image = cachedAvatar;
        }
        // Always revalidate: a saved copy paints immediately, and the request
        // only replaces it when GitHub serves a newer one.
        [self loadCreditsAvatar:avatarURL atIndexPath:indexPath];
    }
    BOOL destructive = [item[@"destructive"] boolValue];
    [ModernUITheme styleCell:cell destructive:destructive];

    NSInteger tag = indexPath.section * 1000 + indexPath.row;
    NSString *preferenceKey = [self preferenceKeyForItem:item];
    if ([type isEqualToString:ModernSettingTypeSwitch]) {
        UISwitch *control = [UISwitch new];
        control.tag = tag;
        if ([item[@"key"] isEqualToString:@"community_row"]) {
            control.on = !PocketJCommunity.isHomeRowHidden;
        } else {
            control.on = getPrefBool(preferenceKey);
        }
        [control addTarget:self
                    action:@selector(switchChanged:)
          forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = control;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        cell.accessibilityHint = [self detailForItem:item];
    } else if ([type isEqualToString:ModernSettingTypeSlider]) {
        UISlider *control = [UISlider new];
        control.tag = tag;
        control.minimumValue = [item[@"min"] floatValue];
        control.maximumValue = [item[@"max"] floatValue];
        control.value = getPrefFloat(preferenceKey);
        control.continuous = YES;
        // An accessory view is laid out from its frame. Constraint-sized sliders made
        // the cell measure its labels at one width and draw them at another, so the
        // title and detail text overlapped neighbouring rows.
        control.frame = CGRectMake(0.0, 0.0, 120.0, 44.0);
        [control addTarget:self
                    action:@selector(sliderChanged:)
          forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = control;
        NSString *value = [NSString stringWithFormat:@"%ld%@",
            (long)lroundf(control.value), item[@"suffix"]];
        cell.detailTextLabel.text = [self detailForItem:item value:value];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:ModernSettingTypeAction] && [item[@"glassButton"] boolValue]) {
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        button.tag = tag;
        UIImage *image = [UIImage pj_symbolNamed:@"arrow.clockwise"];
        NSString *title = localize(@"检查更新", nil);
        if (@available(iOS 26.0, *)) {
            UIButtonConfiguration *configuration = [UIButtonConfiguration glassButtonConfiguration];
            configuration.title = title;
            configuration.image = image;
            configuration.imagePadding = 7.0;
            configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
            configuration.baseForegroundColor = ModernUITheme.accentColor;
            button.configuration = configuration;
        } else if (@available(iOS 15.0, *)) {
            UIButtonConfiguration *configuration = [UIButtonConfiguration tintedButtonConfiguration];
            configuration.title = title;
            configuration.image = image;
            configuration.imagePadding = 7.0;
            configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
            configuration.baseForegroundColor = ModernUITheme.accentColor;
            button.configuration = configuration;
        } else {
            [button setTitle:title forState:UIControlStateNormal];
            [button setImage:image forState:UIControlStateNormal];
            button.tintColor = ModernUITheme.accentColor;
            button.backgroundColor = UIColor.secondarySystemBackgroundColor;
            button.titleEdgeInsets = UIEdgeInsetsMake(0, 7, 0, -7);
            [ModernUITheme styleContinuousButton:button cornerRadius:20.0];
        }
        button.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        button.titleLabel.adjustsFontForContentSizeCategory = YES;
        button.frame = CGRectMake(0.0, 0.0, 148.0, 44.0);
        button.accessibilityLabel = title;
        [button addTarget:self action:@selector(glassActionPressed:)
          forControlEvents:UIControlEventTouchUpInside];
        cell.accessoryView = button;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:ModernSettingTypeCapability]) {
        BOOL available = [self capabilityForKey:item[@"key"]];
        UILabel *state = [UILabel new];
        state.font = [UIFont preferredFontForTextStyle:UIFontTextStyleSubheadline];
        state.adjustsFontForContentSizeCategory = YES;
        state.text = available ? localize(@"可用", nil) : localize(@"不可用", nil);
        state.textColor =
            available ? UIColor.systemGreenColor : UIColor.systemRedColor;
        [state sizeToFit];
        if ([item[@"key"] isEqualToString:@"jit"]) {
            UIImageView *chevron = [[UIImageView alloc] initWithImage:
                [UIImage pj_symbolNamed:@"chevron.right"]];
            chevron.tintColor = UIColor.tertiaryLabelColor;
            chevron.contentMode = UIViewContentModeScaleAspectFit;
            [chevron.widthAnchor constraintEqualToConstant:8.0].active = YES;
            [chevron.heightAnchor constraintEqualToConstant:14.0].active = YES;
            UIStackView *accessory = [[UIStackView alloc]
                initWithArrangedSubviews:@[state, chevron]];
            accessory.axis = UILayoutConstraintAxisHorizontal;
            accessory.alignment = UIStackViewAlignmentCenter;
            accessory.spacing = 8.0;
            [accessory sizeToFit];
            CGSize fittingSize = [accessory
                systemLayoutSizeFittingSize:UILayoutFittingCompressedSize];
            accessory.frame = CGRectMake(0, 0,
                MAX(52.0, fittingSize.width), MAX(24.0, fittingSize.height));
            cell.accessoryView = accessory;
            cell.selectionStyle = UITableViewCellSelectionStyleDefault;
            cell.accessibilityHint = localize(@"打开 JIT 设置", nil);
        } else {
            cell.accessoryView = state;
            cell.selectionStyle = UITableViewCellSelectionStyleNone;
        }
    } else if ([type isEqualToString:ModernSettingTypePicker]) {
        cell.detailTextLabel.text = [self detailForItem:item
            value:[self displayValueForPicker:item]];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if ([type isEqualToString:ModernSettingTypeText]) {
        NSString *value = getPrefObject(preferenceKey);
        cell.detailTextLabel.text = [self detailForItem:item
            value:(value.length ? value : localize(@"未设置", nil))];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if ([type isEqualToString:ModernSettingTypeNavigation]) {
        cell.detailTextLabel.text = [self detailForItem:item value:item[@"value"]];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else if ([type isEqualToString:ModernSettingTypeInformation]) {
        cell.detailTextLabel.text = item[@"value"];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:ModernSettingTypeLink]) {
        cell.detailTextLabel.text = item[@"value"];
        UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
        UIImage *image = [UIImage pj_symbolNamed:@"arrow.up.right"];
        if (@available(iOS 26.0, *)) {
            UIButtonConfiguration *configuration =
                [UIButtonConfiguration glassButtonConfiguration];
            configuration.image = image;
            configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
            configuration.baseForegroundColor = ModernUITheme.accentColor;
            button.configuration = configuration;
        } else if (@available(iOS 15.0, *)) {
            UIButtonConfiguration *configuration =
                [UIButtonConfiguration tintedButtonConfiguration];
            configuration.image = image;
            configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
            configuration.baseForegroundColor = ModernUITheme.accentColor;
            configuration.baseBackgroundColor = ModernUITheme.accentColor;
            button.configuration = configuration;
        } else {
            [button setImage:image forState:UIControlStateNormal];
            button.tintColor = ModernUITheme.accentColor;
            button.backgroundColor = UIColor.secondarySystemBackgroundColor;
            [ModernUITheme styleContinuousButton:button cornerRadius:22.0];
        }
        button.accessibilityLabel = [NSString stringWithFormat:localize(@"打开 %@ 的 GitHub", nil),
            [self titleForItem:item]];
        button.accessibilityIdentifier = item[@"url"] ?: item[@"value"];
        [button addTarget:self
                   action:@selector(openLink:)
         forControlEvents:UIControlEventTouchUpInside];
        // UITableViewCell does not lay out an accessory view from Auto Layout
        // constraints. Give it a concrete size so it stays at the trailing edge.
        button.frame = CGRectMake(0.0, 0.0, 44.0, 44.0);
        cell.accessoryView = button;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if ([type isEqualToString:ModernSettingTypeGroupLink]) {
        cell.detailTextLabel.text = item[@"value"];
        // Two accessories: a QR button, then the open arrow. Tapping the row
        // itself opens the group, so both affordances agree.
        UIStackView *accessories = [[UIStackView alloc] initWithArrangedSubviews:@[
            [self qrAccessoryButtonForItem:item],
            [self openAccessoryButtonForItem:item],
        ]];
        accessories.axis = UILayoutConstraintAxisHorizontal;
        accessories.spacing = 8;
        accessories.alignment = UIStackViewAlignmentCenter;
        accessories.frame = CGRectMake(0.0, 0.0, 96.0, 44.0);
        cell.accessoryView = accessories;
        cell.accessibilityHint = localize(@"点按打开群，或出示二维码", nil);
    }

    BOOL enabled = [self itemIsEnabled:item];
    cell.userInteractionEnabled = enabled;
    cell.textLabel.enabled = enabled;
    cell.detailTextLabel.enabled = enabled;
    if ([cell.accessoryView isKindOfClass:UIControl.class]) {
        [(UIControl *)cell.accessoryView setEnabled:enabled];
    }
    // Renderer descriptions and resolution guidance are intentionally verbose.
    // Use UIKit's self-sizing list content instead of the legacy subtitle label
    // frames so Dynamic Type, narrow iPhones and translated text wrap cleanly.
    NSString *key = item[@"key"];
    if ([key isEqualToString:@"renderer"] || [key isEqualToString:@"resolution"]) {
        UIListContentConfiguration *content = [UIListContentConfiguration subtitleCellConfiguration];
        content.text = cell.textLabel.text;
        content.secondaryText = cell.detailTextLabel.text;
        content.image = cell.imageView.image;
        content.textProperties.numberOfLines = 0;
        content.secondaryTextProperties.numberOfLines = 0;
        content.textProperties.adjustsFontForContentSizeCategory = YES;
        content.secondaryTextProperties.adjustsFontForContentSizeCategory = YES;
        content.imageProperties.tintColor = ModernUITheme.accentColor;
        cell.contentConfiguration = content;
    }
    return cell;
}

#pragma mark Credits avatar

// Avatars persist across launches: the cell paints the last saved copy at once,
// then a conditional request refreshes it only when GitHub reports a change.
// Without the cache a slow or blocked network leaves an empty icon slot.
static NSString *PocketJAvatarCacheDirectory(void) {
    static NSString *directory;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURL *base = [[NSFileManager defaultManager]
            URLForDirectory:NSCachesDirectory
                   inDomain:NSUserDomainMask
          appropriateForURL:nil
                     create:YES
                      error:NULL];
        directory = [[base URLByAppendingPathComponent:@"CreditsAvatars"
                                           isDirectory:YES] path];
        [[NSFileManager defaultManager] createDirectoryAtPath:directory
                                  withIntermediateDirectories:YES
                                                   attributes:nil
                                                        error:NULL];
    });
    return directory;
}

static NSString *PocketJAvatarCacheKey(NSString *URLString) {
    NSData *digest = [URLString dataUsingEncoding:NSUTF8StringEncoding];
    uint64_t hash = 1469598103934665603ULL;
    for (NSUInteger index = 0; index < digest.length; index++) {
        hash ^= ((const uint8_t *)digest.bytes)[index];
        hash *= 1099511628211ULL;
    }
    return [NSString stringWithFormat:@"%016llx", (unsigned long long)hash];
}

- (NSString *)cachedAvatarPathForURL:(NSString *)URLString {
    return [PocketJAvatarCacheDirectory()
        stringByAppendingPathComponent:[PocketJAvatarCacheKey(URLString)
            stringByAppendingString:@".png"]];
}

- (NSString *)avatarMetadataPathForURL:(NSString *)URLString {
    return [[self cachedAvatarPathForURL:URLString] stringByAppendingPathExtension:@"json"];
}

- (nullable UIImage *)cachedAvatarForURL:(NSString *)URLString {
    NSData *data = [NSData dataWithContentsOfFile:[self cachedAvatarPathForURL:URLString]];
    if (!data.length) return nil;
    UIImage *image = [UIImage imageWithData:data];
    if (!image) return nil;
    // Older builds stored the raw download here. Normalise whatever is on disk
    // so a legacy entry cannot blow the row up to the source image's size.
    return [self renderedAvatarFrom:image];
}

- (void)loadCreditsAvatar:(NSString *)URLString
              atIndexPath:(NSIndexPath *)indexPath {
    NSURL *URL = [NSURL URLWithString:URLString];
    if (!URL) return;

    if (PocketJCreditsImageCache) {
        UIImage *memory = [PocketJCreditsImageCache objectForKey:URLString];
        if (memory) {
            [self applyAvatar:memory atIndexPath:indexPath URL:URLString];
            return;
        }
    }
    UIImage *onDisk = [self cachedAvatarForURL:URLString];
    if (onDisk) {
        if (PocketJCreditsImageCache) [PocketJCreditsImageCache setObject:onDisk forKey:URLString];
        [self applyAvatar:onDisk atIndexPath:indexPath URL:URLString];
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:URL
        cachePolicy:NSURLRequestReloadIgnoringCacheData timeoutInterval:15.0];
    // The metadata file does not exist on the first launch. Passing nil data to
    // NSJSONSerialization raises an exception, which crashed the app as soon as
    // the creator row scrolled into view.
    NSData *metadataData = [NSData dataWithContentsOfFile:[self avatarMetadataPathForURL:URLString]];
    NSDictionary *metadata = metadataData.length
        ? [NSJSONSerialization JSONObjectWithData:metadataData options:0 error:NULL] : nil;
    if ([metadata isKindOfClass:NSDictionary.class]) {
        if (metadata[@"etag"]) [request setValue:metadata[@"etag"] forHTTPHeaderField:@"If-None-Match"];
        if (metadata[@"lastModified"]) {
            [request setValue:metadata[@"lastModified"] forHTTPHeaderField:@"If-Modified-Since"];
        }
    }
    [[NSURLSession.sharedSession dataTaskWithRequest:request
        completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
        if ([response isKindOfClass:NSHTTPURLResponse.class] &&
            ((NSHTTPURLResponse *)response).statusCode == 304) return;
        if (error || data.length == 0) return;
        UIImage *source = [UIImage imageWithData:data scale:UIScreen.mainScreen.scale];
        if (!source) return;
        UIImage *avatar = [self renderedAvatarFrom:source];
        [self storeAvatar:avatar data:data response:response forURL:URLString];
        if (PocketJCreditsImageCache) [PocketJCreditsImageCache setObject:avatar forKey:URLString];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self applyAvatar:avatar atIndexPath:indexPath URL:URLString];
        });
    }] resume];
}

- (UIImage *)renderedAvatarFrom:(UIImage *)source {
    CGSize size = CGSizeMake(44.0, 44.0);
    UIGraphicsImageRendererFormat *format = [UIGraphicsImageRendererFormat defaultFormat];
    format.scale = UIScreen.mainScreen.scale;
    format.opaque = NO;
    UIGraphicsImageRenderer *renderer = [[UIGraphicsImageRenderer alloc]
        initWithSize:size format:format];
    UIImage *rendered = [renderer imageWithActions:^(UIGraphicsImageRendererContext *context) {
        CGRect bounds = (CGRect){CGPointZero, size};
        [[UIBezierPath bezierPathWithOvalInRect:bounds] addClip];
        CGFloat scale = MAX(size.width / source.size.width,
            size.height / source.size.height);
        CGSize drawSize = CGSizeMake(source.size.width * scale,
            source.size.height * scale);
        CGRect drawRect = CGRectMake((size.width - drawSize.width) / 2.0,
            (size.height - drawSize.height) / 2.0, drawSize.width, drawSize.height);
        [source drawInRect:drawRect];
    }];
    return [rendered imageWithRenderingMode:UIImageRenderingModeAlwaysOriginal];
}

- (void)storeAvatar:(UIImage *)avatar
               data:(NSData *)data
           response:(NSURLResponse *)response
             forURL:(NSString *)URLString {
    // Persist the rendered circle, not the raw download: the raw image is the
    // source's own size and would resize the whole row on the next launch.
    NSData *PNG = UIImagePNGRepresentation(avatar);
    [(PNG.length ? PNG : data) writeToFile:[self cachedAvatarPathForURL:URLString]
                                atomically:YES];
    if (![response isKindOfClass:NSHTTPURLResponse.class]) return;
    NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
    NSMutableDictionary *metadata = [NSMutableDictionary new];
    NSString *etag = http.allHeaderFields[@"ETag"];
    NSString *lastModified = http.allHeaderFields[@"Last-Modified"];
    if (etag) metadata[@"etag"] = etag;
    if (lastModified) metadata[@"lastModified"] = lastModified;
    NSData *JSON = [NSJSONSerialization dataWithJSONObject:metadata options:0 error:NULL];
    [JSON writeToFile:[self avatarMetadataPathForURL:URLString] atomically:YES];
}

- (void)applyAvatar:(UIImage *)avatar
        atIndexPath:(NSIndexPath *)indexPath
                URL:(NSString *)URLString {
    void (^apply)(void) = ^{
        if (indexPath.section >= self.sections.count ||
            indexPath.row >= [self.sections[indexPath.section][@"items"] count]) return;
        NSDictionary *currentItem = [self itemAtIndexPath:indexPath];
        if (![currentItem[@"avatarURL"] isEqualToString:URLString]) return;
        UITableViewCell *visibleCell = [self.tableView cellForRowAtIndexPath:indexPath];
        visibleCell.imageView.image = avatar;
        [visibleCell setNeedsLayout];
    };
    if (NSThread.isMainThread) apply();
    else dispatch_async(dispatch_get_main_queue(), apply);
}

- (void)openLink:(UIButton *)sender {
    NSURL *URL = [NSURL URLWithString:sender.accessibilityIdentifier ?: @""];
    if (!URL) return;
    [UIApplication.sharedApplication openURL:URL
                                     options:@{}
                           completionHandler:nil];
}

#pragma mark Community accessories

// Shared capsule styling for the two small buttons at a group row's trailing
// edge. UITableViewCell lays an accessoryView out from its frame, so the
// buttons are given concrete sizes instead of Auto Layout constraints.
- (UIButton *)accessoryButtonWithImage:(NSString *)name
                             tintColor:(UIColor *)tintColor
                          accessibility:(NSString *)accessibility {
    UIButton *button = [UIButton buttonWithType:UIButtonTypeSystem];
    UIImage *image = [UIImage pj_symbolNamed:name];
    if (@available(iOS 26.0, *)) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration glassButtonConfiguration];
        configuration.image = image;
        configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        configuration.baseForegroundColor = tintColor;
        button.configuration = configuration;
    } else if (@available(iOS 15.0, *)) {
        UIButtonConfiguration *configuration = [UIButtonConfiguration tintedButtonConfiguration];
        configuration.image = image;
        configuration.cornerStyle = UIButtonConfigurationCornerStyleCapsule;
        configuration.baseForegroundColor = tintColor;
        configuration.baseBackgroundColor = tintColor;
        button.configuration = configuration;
    } else {
        [button setImage:image forState:UIControlStateNormal];
        button.tintColor = ModernUITheme.accentColor;
        button.backgroundColor = UIColor.secondarySystemBackgroundColor;
        [ModernUITheme styleContinuousButton:button cornerRadius:22.0];
    }
    button.accessibilityLabel = accessibility;
    button.frame = CGRectMake(0.0, 0.0, 44.0, 44.0);
    return button;
}

- (NSString *)groupKeyForItem:(NSDictionary *)item {
    return [NSString stringWithFormat:@"community.%@", item[@"group"] ?: item[@"key"]];
}

- (UIButton *)qrAccessoryButtonForItem:(NSDictionary *)item {
    UIButton *button = [self accessoryButtonWithImage:@"qrcode"
                                            tintColor:UIColor.secondaryLabelColor
                                         accessibility:[NSString stringWithFormat:
                                             localize(@"显示 %@ 群二维码", nil),
                                             [self titleForItem:item]]];
    button.accessibilityIdentifier = [self groupKeyForItem:item];
    [button addTarget:self action:@selector(showGroupQRCode:)
     forControlEvents:UIControlEventPrimaryActionTriggered];
    return button;
}

- (UIButton *)openAccessoryButtonForItem:(NSDictionary *)item {
    UIButton *button = [self accessoryButtonWithImage:@"arrow.up.right"
                                            tintColor:ModernUITheme.accentColor
                                         accessibility:[NSString stringWithFormat:
                                             localize(@"打开 %@", nil),
                                             [self titleForItem:item]]];
    button.accessibilityIdentifier = [self groupKeyForItem:item];
    [button addTarget:self action:@selector(openGroup:)
     forControlEvents:UIControlEventPrimaryActionTriggered];
    return button;
}

- (void)showGroupQRCode:(UIButton *)sender {
    NSString *source = [sender.accessibilityIdentifier hasSuffix:@"telegram"]
        ? @"telegram" : @"qq";
    [PocketJCommunity presentQRCodeSheetFrom:self source:source];
}

- (void)openGroup:(UIButton *)sender {
    if ([sender.accessibilityIdentifier hasSuffix:@"telegram"]) {
        [PocketJCommunity openTelegramGroup];
    } else {
        [PocketJCommunity openQQGroupFrom:self];
    }
}

- (void)openGroupFromItem:(NSDictionary *)item {
    if ([item[@"group"] isEqualToString:@"telegram"]) {
        [PocketJCommunity openTelegramGroup];
    } else {
        [PocketJCommunity openQQGroupFrom:self];
    }
}

- (CGFloat)tableView:(UITableView *)tableView
    heightForRowAtIndexPath:(NSIndexPath *)indexPath {
    return UITableViewAutomaticDimension;
}

- (NSIndexPath *)indexPathForControl:(UIControl *)control {
    return [NSIndexPath indexPathForRow:control.tag % 1000
                             inSection:control.tag / 1000];
}

- (void)switchChanged:(UISwitch *)control {
    NSIndexPath *indexPath = [self indexPathForControl:control];
    NSDictionary *item = [self itemAtIndexPath:indexPath];
    if ([item[@"key"] isEqualToString:@"community_row"]) {
        // The switch means "show on home", the stored flag means "dismissed".
        // The setter posts a notification so the live home screen updates.
        [PocketJCommunity setHomeRowHidden:!control.isOn];
        [self.tableView reloadRowsAtIndexPaths:@[indexPath]
                              withRowAnimation:UITableViewRowAnimationNone];
        return;
    }
    setPrefBool([self preferenceKeyForItem:item], control.isOn);
    if ([item[@"key"] isEqualToString:@"serial_downloads"]) {
        [NSNotificationCenter.defaultCenter postNotificationName:PocketJDownloadConcurrencyDidChange object:nil];
    }
    if ([item[@"key"] isEqualToString:@"debug_logging"]) {
        debugLogEnabled = control.isOn;
    }
    if ([item[@"key"] isEqualToString:@"auto_ram"]) {
        [UIView performWithoutAnimation:^{
            [self.tableView reloadSections:[NSIndexSet indexSetWithIndex:indexPath.section]
                          withRowAnimation:UITableViewRowAnimationNone];
        }];
    }
}

- (void)sliderChanged:(UISlider *)control {
    NSIndexPath *indexPath = [self indexPathForControl:control];
    NSDictionary *item = [self itemAtIndexPath:indexPath];
    NSInteger value = lroundf(control.value);
    if ([item[@"key"] isEqualToString:@"allocated_memory"]) {
        value = lround(value / 256.0) * 256;
    }
    setPrefInt([self preferenceKeyForItem:item], value);
    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
    NSString *displayValue =
        [NSString stringWithFormat:@"%ld%@", (long)value, item[@"suffix"]];
    NSString *detail = [self detailForItem:item value:displayValue];
    cell.detailTextLabel.text = detail;
    if (@available(iOS 14.0, *)) {
        if ([cell.contentConfiguration isKindOfClass:UIListContentConfiguration.class]) {
            UIListContentConfiguration *content =
                (UIListContentConfiguration *)cell.contentConfiguration;
            content.secondaryText = detail;
            cell.contentConfiguration = content;
        }
    }
    control.accessibilityValue = detail;
}

- (void)showPickerForItem:(NSDictionary *)item
                     cell:(UITableViewCell *)cell {
    UIAlertController *picker =
        [UIAlertController alertControllerWithTitle:[self titleForItem:item]
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *values = item[@"values"];
    NSArray *labels = item[@"labels"];
    for (NSUInteger index = 0; index < values.count; index++) {
        NSString *label = index < labels.count ? labels[index] : values[index];
        [picker addAction:[UIAlertAction actionWithTitle:label
                                                  style:UIAlertActionStyleDefault
                                                handler:^(__unused UIAlertAction *action) {
            NSString *value = values[index];
            setPrefObject([self preferenceKeyForItem:item], value);
            if ([item[@"key"] isEqualToString:@"appicon"]) {
                NSString *iconName =
                    ([value isEqualToString:@"automatic"] ||
                     [value isEqualToString:@"AppIcon-Light"]) ? nil : value;
                [UIApplication.sharedApplication
                    setAlternateIconName:iconName
                       completionHandler:^(NSError *error) {
                    if (error) showDialog(localize(@"Error", nil), error.localizedDescription);
                }];
            }
            [self.tableView reloadData];
        }]];
    }
    [picker addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    picker.popoverPresentationController.sourceView = cell;
    picker.popoverPresentationController.sourceRect = cell.bounds;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)showTextEditorForItem:(NSDictionary *)item {
    NSString *preferenceKey = [self preferenceKeyForItem:item];
    UIAlertController *editor =
        [UIAlertController alertControllerWithTitle:[self titleForItem:item]
                                            message:nil
                                     preferredStyle:UIAlertControllerStyleAlert];
    [editor addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = getPrefObject(preferenceKey);
        field.autocorrectionType = UITextAutocorrectionTypeNo;
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    [editor addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [editor addAction:[UIAlertAction actionWithTitle:localize(@"OK", nil)
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        setPrefObject(preferenceKey, editor.textFields.firstObject.text ?: @"");
        [self.tableView reloadData];
    }]];
    [self presentViewController:editor animated:YES completion:nil];
}

- (void)confirmDestructiveAction:(NSString *)action {
    UIAlertController *alert =
        [UIAlertController alertControllerWithTitle:localize(@"确认操作", nil)
                                            message:localize(@"此操作会修改或移除当前设置。", nil)
                                     preferredStyle:UIAlertControllerStyleAlert];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"Cancel", nil)
                                             style:UIAlertActionStyleCancel
                                           handler:nil]];
    [alert addAction:[UIAlertAction actionWithTitle:localize(@"继续", nil)
                                             style:UIAlertActionStyleDestructive
                                           handler:^(__unused UIAlertAction *selected) {
        if ([action isEqualToString:@"resetSettings"]) {
            loadPreferences(YES);
        } else if ([action isEqualToString:@"eraseDemo"]) {
            NSString *path =
                [NSString stringWithFormat:@"%s/.demo", PocketJGetEnv("POCKETJ_HOME")];
            [NSFileManager.defaultManager removeItemAtPath:path error:nil];
            [NSFileManager.defaultManager
                createDirectoryAtPath:path
          withIntermediateDirectories:YES
                           attributes:nil
                                error:nil];
        }
        [self.tableView reloadData];
    }]];
    [self presentViewController:alert animated:YES completion:nil];
}

- (void)performAction:(NSString *)action fromCell:(UITableViewCell *)cell {
    if ([action isEqualToString:@"resetWarnings"]) {
        resetWarnings();
        return;
    }
    if ([action isEqualToString:@"resetSettings"] ||
        [action isEqualToString:@"eraseDemo"]) {
        [self confirmDestructiveAction:action];
        return;
    }
    if ([action isEqualToString:@"checkUpdates"]) {
        cell.userInteractionEnabled = NO;
        UIView *previousAccessoryView = cell.accessoryView;
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
            initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
        [PocketJUpdateChecker.shared checkForUpdatesWithCompletion:^(NSDictionary *release, NSError *error) {
            cell.userInteractionEnabled = YES;
            cell.accessoryView = previousAccessoryView;
            if (error) {
                showDialog(localize(@"检查更新失败", nil),
                    localize([error.domain isEqual:NSURLErrorDomain] ? @"互联网连接失败，请检查网络连接后重试。" : @"无法获取更新信息，请稍后重试。", nil));
            } else if (release) {
                [PocketJUpdatePrompt showRelease:release from:self manual:YES];
            } else {
                showDialog(localize(@"检查更新", nil), localize(@"已是最新版本", nil));
            }
        }];
        return;
    }

    if ([action isEqualToString:@"openSourceList"]) {
        PocketJSourceListViewController *vc = [PocketJSourceListViewController new];
        UINavigationController *navigation = self.navigationController;
        if (navigation) {
            [navigation pushViewController:vc animated:YES];
        } else {
            UINavigationController *wrapper =
                [[UINavigationController alloc] initWithRootViewController:vc];
            wrapper.modalPresentationStyle = UIModalPresentationPageSheet;
            [self presentViewController:wrapper animated:YES completion:nil];
        }
        return;
    }

    if ([action isEqual:@"maintainInstance"]) {
        LauncherNavigationController *play = (id)self.tabBarController.viewControllers.firstObject;
        if ([play isKindOfClass:LauncherNavigationController.class]) {
            [play presentMaintenanceFrom:self];
        }
        return;
    }

    NSString *path =
        [NSString stringWithFormat:@"%s/latestlog.txt", PocketJGetEnv("POCKETJ_HOME")];
    if ([action isEqualToString:@"viewLog"]) {
        PJLogHistoryController *history = [[PJLogHistoryController alloc] initWithStyle:UITableViewStyleInsetGrouped];
        __weak typeof(self) owner = self;
        history.openLog = ^(NSString *file) { [owner openGameLogAtPath:file]; };
        [self.navigationController pushViewController:history animated:YES];
    } else if ([action isEqualToString:@"shareLog"]) {
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) {
            showDialog(localize(@"Error", nil), localize(@"暂无可导出的日志", nil));
            return;
        }
        UIActivityViewController *share =
            [[UIActivityViewController alloc]
                initWithActivityItems:@[[NSURL fileURLWithPath:path]]
                applicationActivities:nil];
        share.popoverPresentationController.sourceView = cell;
        share.popoverPresentationController.sourceRect = cell.bounds;
        [self presentViewController:share animated:YES completion:nil];
    }
}

- (void)openGameLogAtPath:(NSString *)path {
    UIViewController *viewer = [UIViewController new];
    viewer.title = localize(@"诊断日志", nil);
    UITextView *textView = [UITextView new];
    textView.translatesAutoresizingMaskIntoConstraints = NO;
    textView.editable = NO;
    textView.font =
        [UIFont monospacedSystemFontOfSize:12 weight:UIFontWeightRegular];
    textView.text = localize(@"正在读取日志…",nil);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
        // Keep the full file for export, but bound TextKit memory for huge crash dumps.
        unsigned long long bytes = [NSFileManager.defaultManager attributesOfItemAtPath:path error:nil].fileSize;
        NSUInteger limit = 4 * 1024 * 1024;
        NSString *text = [PocketJCrashDiagnostics tailAtPath:path limit:limit];
        if (bytes > limit) text = [localize(@"仅显示最后 4 MB，分享可导出完整日志。\n",nil) stringByAppendingString:text];
        dispatch_async(dispatch_get_main_queue(), ^{ textView.text = text.length ? text : localize(@"暂无日志",nil); });
    });
    textView.adjustsFontForContentSizeCategory = YES;
    viewer.view.backgroundColor = UIColor.systemBackgroundColor;
    [viewer.view addSubview:textView];

    UIButton *issueButton = [UIButton buttonWithType:UIButtonTypeSystem];
    UIButton *mailButton = [UIButton buttonWithType:UIButtonTypeSystem];
    issueButton.translatesAutoresizingMaskIntoConstraints = NO;
    mailButton.translatesAutoresizingMaskIntoConstraints = NO;
    [issueButton setTitle:localize(@"提交 Issue", nil) forState:UIControlStateNormal];
    [mailButton setTitle:localize(@"发送反馈邮件", nil) forState:UIControlStateNormal];
    [issueButton setImage:[UIImage pj_symbolNamed:@"exclamationmark.bubble.fill"]
                 forState:UIControlStateNormal];
    [mailButton setImage:[UIImage pj_symbolNamed:@"envelope.fill"]
                forState:UIControlStateNormal];
    issueButton.tintColor = ModernUITheme.accentColor;
    mailButton.tintColor = ModernUITheme.accentColor;
    issueButton.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    mailButton.titleLabel.font = [UIFont preferredFontForTextStyle:UIFontTextStyleHeadline];
    issueButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    mailButton.titleLabel.adjustsFontForContentSizeCategory = YES;
    issueButton.imageEdgeInsets = UIEdgeInsetsMake(0, -6, 0, 0);
    mailButton.imageEdgeInsets = UIEdgeInsetsMake(0, -6, 0, 0);
    [issueButton addTarget:self action:@selector(openIssueReporter)
          forControlEvents:UIControlEventTouchUpInside];
    [mailButton addTarget:self action:@selector(openFeedbackMail)
         forControlEvents:UIControlEventTouchUpInside];
    if (@available(iOS 15.0, *)) {
        issueButton.configuration = [ModernUITheme
            actionButtonConfigurationWithTitle:localize(@"提交 Issue", nil)
            image:[UIImage pj_symbolNamed:@"exclamationmark.bubble.fill"]
            tint:ModernUITheme.accentColor prominent:YES];
        mailButton.configuration = [ModernUITheme
            actionButtonConfigurationWithTitle:localize(@"发送反馈邮件", nil)
            image:[UIImage pj_symbolNamed:@"envelope.fill"]
            tint:ModernUITheme.accentColor prominent:NO];
    } else {
        issueButton.backgroundColor = ModernUITheme.accentColor;
        [issueButton setTitleColor:UIColor.whiteColor forState:UIControlStateNormal];
        mailButton.backgroundColor = UIColor.secondarySystemBackgroundColor;
        [ModernUITheme styleContinuousButton:issueButton cornerRadius:14];
        [ModernUITheme styleContinuousButton:mailButton cornerRadius:14];
    }
    UIStackView *buttons = [[UIStackView alloc]
        initWithArrangedSubviews:@[issueButton, mailButton]];
    buttons.translatesAutoresizingMaskIntoConstraints = NO;
    buttons.axis = UILayoutConstraintAxisVertical;
    buttons.spacing = 10;
    buttons.distribution = UIStackViewDistributionFillEqually;
    [viewer.view addSubview:buttons];
    UILayoutGuide *safe = viewer.view.safeAreaLayoutGuide;
    [NSLayoutConstraint activateConstraints:@[
        [textView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [textView.leadingAnchor constraintEqualToAnchor:viewer.view.leadingAnchor constant:12],
        [textView.trailingAnchor constraintEqualToAnchor:viewer.view.trailingAnchor constant:-12],
        [textView.bottomAnchor constraintEqualToAnchor:buttons.topAnchor constant:-12],
        [buttons.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor constant:16],
        [buttons.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor constant:-16],
        [buttons.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor constant:-12],
        [issueButton.heightAnchor constraintGreaterThanOrEqualToConstant:50],
        [mailButton.heightAnchor constraintGreaterThanOrEqualToConstant:50],
    ]];
    self.displayedLogPath = path;
    viewer.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc] initWithBarButtonSystemItem:UIBarButtonSystemItemAction target:self action:@selector(shareDisplayedLog:)];
    [self.navigationController pushViewController:viewer animated:YES];
}

- (void)shareDisplayedLog:(UIBarButtonItem *)sender {
    NSURL *url = [NSURL fileURLWithPath:self.displayedLogPath];
    UIActivityViewController *share = [[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
    share.popoverPresentationController.barButtonItem = sender;
    [self.navigationController.topViewController presentViewController:share animated:YES completion:nil];
}

- (void)glassActionPressed:(UIButton *)sender {
    NSIndexPath *indexPath = [NSIndexPath indexPathForRow:sender.tag % 1000
                                                inSection:sender.tag / 1000];
    if (indexPath.section >= self.sections.count ||
        indexPath.row >= [self.sections[indexPath.section][@"items"] count]) return;
    [self performAction:[self itemAtIndexPath:indexPath][@"action"]
               fromCell:[self.tableView cellForRowAtIndexPath:indexPath]];
}

- (void)openIssueReporter {
    NSURLComponents *components = [NSURLComponents
        componentsWithString:[PocketJGitHubURLString stringByAppendingString:@"/issues/new"]];
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"title"
                                   value:localize(@"[Bug] 请简要描述问题", nil)],
        [NSURLQueryItem queryItemWithName:@"body"
                                   value:localize(@"请描述复现步骤、Minecraft 版本、加载器与渲染器，并附上 latestlog.txt。", nil)],
    ];
    [UIApplication.sharedApplication openURL:components.URL
                                     options:@{}
                           completionHandler:nil];
}

- (void)openFeedbackMail {
    NSString *subject = localize(@"PocketJ Launcher 错误反馈", nil);
    NSString *body = localize(@"请在这里描述当时执行了什么操作、使用的 Minecraft 版本，以及遇到的错误：\n\n", nil);
    if ([MFMailComposeViewController canSendMail]) {
        MFMailComposeViewController *composer = [MFMailComposeViewController new];
        composer.mailComposeDelegate = self;
        [composer setToRecipients:@[@"report@epoxn.com"]];
        [composer setSubject:subject];
        [composer setMessageBody:body isHTML:NO];
        NSData *logData = [NSData dataWithContentsOfFile:self.displayedLogPath];
        if (logData.length > 0) {
            [composer addAttachmentData:logData
                               mimeType:@"text/plain"
                               fileName:self.displayedLogPath.lastPathComponent];
        }
        [self.navigationController.topViewController presentViewController:composer animated:YES completion:nil];
        return;
    }
    NSURLComponents *components = [NSURLComponents componentsWithString:@"mailto:report@epoxn.com"];
    components.queryItems = @[
        [NSURLQueryItem queryItemWithName:@"subject" value:subject],
        [NSURLQueryItem queryItemWithName:@"body" value:body],
    ];
    [UIApplication.sharedApplication openURL:components.URL options:@{} completionHandler:nil];
}

- (void)mailComposeController:(MFMailComposeViewController *)controller
          didFinishWithResult:(MFMailComposeResult)result
                        error:(NSError *)error {
    [controller dismissViewControllerAnimated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView
 didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    NSDictionary *item = [self itemAtIndexPath:indexPath];
    if ([item[@"key"] isEqualToString:@"availableUpdate"]) {
        [PocketJUpdatePrompt showRelease:PocketJUpdateChecker.shared.availableRelease from:self manual:YES];
        return;
    }
    NSString *type = item[@"type"];
    if ([type isEqualToString:ModernSettingTypePicker]) {
        [self showPickerForItem:item cell:cell];
    } else if ([type isEqualToString:ModernSettingTypeText]) {
        [self showTextEditorForItem:item];
    } else if ([type isEqualToString:ModernSettingTypeCapability] &&
               [item[@"key"] isEqualToString:@"jit"]) {
        [self.navigationController
            pushViewController:[StikDebugViewController new]
                      animated:YES];
    } else if ([type isEqualToString:ModernSettingTypeNavigation]) {
        if ([item[@"key"] isEqualToString:@"stikdebug"]) {
            [self.navigationController
                pushViewController:[StikDebugViewController new]
                          animated:YES];
        } else if ([item[@"key"] isEqualToString:@"runtime"]) {
            [self.navigationController
                pushViewController:[LauncherPrefManageJREViewController new]
                      animated:YES];
        } else if ([item[@"key"] isEqualToString:@"launcherBackground"]) {
            [self.navigationController pushViewController:[PocketJBackgroundSettingsViewController new] animated:YES];
        } else {
            [self.navigationController
                pushViewController:[LauncherPrefContCfgViewController new]
                          animated:YES];
        }
    } else if ([type isEqualToString:ModernSettingTypeAction]) {
        [self performAction:item[@"action"] fromCell:cell];
    } else if ([type isEqualToString:ModernSettingTypeGroupLink]) {
        [self openGroupFromItem:item];
    }
}

- (BOOL)tableView:(UITableView *)tableView canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return [[[self itemAtIndexPath:indexPath] objectForKey:@"key"] isEqualToString:@"availableUpdate"];
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle
 forRowAtIndexPath:(NSIndexPath *)indexPath {
    if (editingStyle == UITableViewCellEditingStyleDelete) {
        [PocketJUpdateChecker.shared dismissAvailableRelease];
    }
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [ModernUITheme playIconEntranceInTableView:self.tableView];
}

@end
