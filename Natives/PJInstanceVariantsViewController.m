#import "PJInstanceVariantsViewController.h"
#import "Core/PJComponentResolver.h"
#import "installer/FabricUtils.h"
#import "Core/PJInstanceManager.h"
#import "ModManagerViewController.h"
#import "ModernUITheme.h"
#import "PLProfiles.h"
#import "PocketJSymbols.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

@interface PJVariantLoaderPicker : UITableViewController
@property(nonatomic, copy) NSString *loader;
@property(nonatomic, copy) NSString *minecraftVersion;
@property(nonatomic, copy) NSString *currentVersion;
@property(nonatomic, copy) NSArray<NSString *> *versions;
@property(nonatomic, copy) void (^didSelectVersion)(NSString *version);
@property(nonatomic, strong) NSError *loadError;
@property(nonatomic) BOOL loading;
@end

@implementation PJVariantLoaderPicker

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = [NSString stringWithFormat:localize(@"选择 %@ 版本", nil),
        [PJComponentResolver displayNameForLoader:self.loader]];
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];
    self.navigationItem.leftBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemCancel target:self action:@selector(cancel)];
    [self loadVersions];
}

- (void)cancel {
    [self dismissViewControllerAnimated:YES completion:nil];
}

- (void)loadVersions {
    self.loading = YES;
    self.loadError = nil;
    [self.tableView reloadData];
    __weak typeof(self) weakSelf = self;
    [FabricUtils fetchLoaderVersionsFor:self.loader minecraftVersion:self.minecraftVersion
                            completion:^(NSArray<NSString *> *versions, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            PJVariantLoaderPicker *picker = weakSelf;
            picker.loading = NO;
            picker.loadError = error;
            picker.versions = versions;
            [picker.tableView reloadData];
        });
    }];
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return [NSString stringWithFormat:@"Minecraft %@", self.minecraftVersion];
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return MAX(1, self.versions.count);
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    if (self.versions.count) {
        NSString *version = self.versions[indexPath.row];
        cell.textLabel.text = version;
        if ([version isEqualToString:self.currentVersion]) cell.accessoryType = UITableViewCellAccessoryCheckmark;
    } else if (self.loading) {
        cell.textLabel.text = localize(@"正在获取加载器版本…", nil);
        UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc] initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
        [spinner startAnimating];
        cell.accessoryView = spinner;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (self.loadError) {
        cell.textLabel.text = localize(@"获取版本失败，点此重试", nil);
        cell.detailTextLabel.text = self.loadError.localizedDescription;
        cell.detailTextLabel.numberOfLines = 0;
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    } else {
        cell.textLabel.text = localize(@"没有适用于此 Minecraft 版本的加载器", nil);
        cell.textLabel.numberOfLines = 0;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    }
    [ModernUITheme styleCell:cell destructive:NO];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (self.loading) return;
    if (self.loadError) { [self loadVersions]; return; }
    if (!self.versions.count) return;
    NSString *version = self.versions[indexPath.row];
    void (^selection)(NSString *) = self.didSelectVersion;
    self.tableView.allowsSelection = NO;
    [self dismissViewControllerAnimated:YES completion:^{ if (selection) selection(version); }];
}

@end

@interface PJInstanceVariantsViewController ()
@property(nonatomic, copy) NSString *instanceName;
@property(nonatomic, copy) NSString *instancePath;
@property(nonatomic, strong) PJInstanceManager *instanceManager;
@property(nonatomic, strong) PJInstanceSnapshot *snapshot;
@property(nonatomic, copy) NSArray<PJRuntimeVariant *> *variants;
@property(nonatomic, copy) NSString *activeVariantID;
@property(nonatomic, copy) NSString *focusedID;
@property(nonatomic, copy) NSArray<UIAction *> *actions;
@end

@implementation PJInstanceVariantsViewController

- (instancetype)initWithInstanceName:(NSString *)instanceName
                        instancePath:(NSString *)instancePath {
    self = [super initWithStyle:UITableViewStyleInsetGrouped];
    if (self) {
        _instanceName = instanceName.copy;
        _instancePath = instancePath.copy;
        _instanceManager = [PJInstanceManager defaultManager];
    }
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    self.title = localize(@"加载器", nil);
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];
    self.navigationItem.rightBarButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
        target:self action:@selector(actionAddVariant)];
    [self reloadVariants];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    [self reloadVariants];
}

- (void)reloadVariants {
    self.snapshot = [self.instanceManager captureSnapshotForInstanceAtPath:self.instancePath];
    self.variants = [self.instanceManager variantsForInstanceAtPath:self.instancePath];
    self.activeVariantID = [self.instanceManager activeVariantForInstanceAtPath:self.instancePath].variantID ?: @"";
    if (![self focusedVariant]) self.focusedID = self.activeVariantID;
    [self rebuildActions];
    [self.tableView reloadData];
}

- (void)notifyVariantChanged {
    [PLProfiles updateCurrent];
    [NSNotificationCenter.defaultCenter
        postNotificationName:@"LauncherProfilesDidChangeNotification"
                      object:nil];
    self.focusedID = nil;
    [self reloadVariants];
    if (self.didChangeActiveVariant) self.didChangeActiveVariant();
}

#pragma mark - Actions

- (void)actionAddVariant {
    NSString *mcVersion = self.snapshot.minecraftVersion ?: @"";
    if (!mcVersion.length) {
        showDialog(localize(@"缺少 Minecraft 版本", nil),
                   localize(@"请先在实例设置中配置 Minecraft 版本，再添加加载器变体。", nil));
        return;
    }

    NSArray<NSString *> *supported = [PJComponentResolver supportedLoadersForMinecraftVersion:mcVersion];
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:localize(@"添加运行配置", nil)
        message:[NSString stringWithFormat:localize(@"为 Minecraft %@ 新增独立加载器变体，模组与配置自动隔离。", nil), mcVersion]
        preferredStyle:UIAlertControllerStyleActionSheet];
    sheet.popoverPresentationController.barButtonItem = self.navigationItem.rightBarButtonItem;

    for (NSString *loader in supported) {
        NSString *title = [PJComponentResolver displayNameForLoader:loader];
        [sheet addAction:[UIAlertAction actionWithTitle:title
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            if ([loader isEqualToString:@"vanilla"]) {
                [self createVariantWithLoader:@"vanilla" loaderVersion:@""];
            } else {
                [self pickLoaderVersionForLoader:loader existingVariant:nil];
            }
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)pickLoaderVersionForLoader:(NSString *)loader existingVariant:(nullable PJRuntimeVariant *)existingVariant {
    PJVariantLoaderPicker *picker = [[PJVariantLoaderPicker alloc] initWithStyle:UITableViewStyleInsetGrouped];
    picker.loader = loader;
    picker.minecraftVersion = existingVariant.minecraftVersion ?: self.snapshot.minecraftVersion;
    picker.currentVersion = existingVariant.loaderVersion;
    __weak typeof(self) weakSelf = self;
    picker.didSelectVersion = ^(NSString *version) {
        typeof(self) owner = weakSelf;
        if (!owner) return;
        if (!existingVariant) {
            [owner createVariantWithLoader:loader loaderVersion:version];
        } else if (![version isEqualToString:existingVariant.loaderVersion]) {
            NSError *error = nil;
            if (![owner.instanceManager updateVariantID:existingVariant.variantID
                                        toLoaderVersion:version
                                       inInstanceAtPath:owner.instancePath
                                                  error:&error]) {
                showDialog(localize(@"更新失败", nil), error.localizedDescription);
                return;
            }
            [owner notifyVariantChanged];
        }
    };
    UINavigationController *navigation = [[UINavigationController alloc] initWithRootViewController:picker];
    [self presentViewController:navigation animated:YES completion:nil];
}

- (void)createVariantWithLoader:(NSString *)loader loaderVersion:(NSString *)loaderVersion {
    PJRuntimeVariant *variant = [PJRuntimeVariant variantWithMinecraftVersion:self.snapshot.minecraftVersion
                                                                       loader:loader
                                                                loaderVersion:loaderVersion
                                                              relativeGameDir:nil];
    NSError *error = nil;
    PJRuntimeVariant *created = [self.instanceManager addOrUpdateVariant:variant
                                                        inInstanceAtPath:self.instancePath
                                              allowSharedSavesWithBackup:NO
                                                                   error:&error];
    if (!created || error) {
        showDialog(localize(@"无法添加运行配置", nil), error.localizedDescription);
        return;
    }
    NSArray<NSString *> *missing = nil;
    if (![self.instanceManager switchInstanceAtPath:self.instancePath
                                        toVariantID:created.variantID
                                  missingComponents:&missing
                                              error:&error]) {
        showDialog(localize(@"切换失败", nil), error.localizedDescription);
        [self reloadVariants];
        return;
    }
    [self notifyVariantChanged];
    if (missing.count > 0) {
        showDialog(localize(@"已切换到新运行配置", nil),
                   localize(@"已创建隔离的模组与配置目录。返回首页点击下载/安装即可补齐缺失的加载器组件。", nil));
    }
}

- (void)actionRestoreVanilla {
    NSError *error = nil;
    if (![self.instanceManager restoreVanillaVariantInInstanceAtPath:self.instancePath error:&error]) {
        showDialog(localize(@"无法恢复原版配置", nil), error.localizedDescription);
        return;
    }
    [self notifyVariantChanged];
}

- (PJRuntimeVariant *)focusedVariant {
    for (PJRuntimeVariant *item in self.variants) if ([item.variantID isEqual:self.focusedID]) return item;
    return nil;
}

- (void)rebuildActions {
    PJRuntimeVariant *variant = self.focusedVariant;
    if (!variant) { self.actions = @[]; return; }
    __weak typeof(self) weakSelf = self;
    NSMutableArray *items = [NSMutableArray array];
    if (![variant.variantID isEqual:self.activeVariantID]) {
        [items addObject:[UIAction actionWithTitle:localize(@"切换为此配置", nil) image:[UIImage pj_symbolNamed:@"checkmark.circle"]
            identifier:nil handler:^(UIAction *action) {
                NSError *error = nil;
                NSArray *missing = nil;
                if (![weakSelf.instanceManager switchInstanceAtPath:weakSelf.instancePath toVariantID:variant.variantID
                    missingComponents:&missing error:&error]) {
                    showDialog(localize(@"切换失败", nil), error.localizedDescription);
                    return;
                }
                [weakSelf notifyVariantChanged];
                if (missing.count) showDialog(localize(@"已切换运行配置", nil), localize(@"请在启动页安装缺失的组件。", nil));
            }]];
    }
    [items addObject:[UIAction actionWithTitle:localize(@"管理此配置的模组", nil) image:[UIImage pj_symbolNamed:@"puzzlepiece.extension"]
        identifier:nil handler:^(UIAction *action) {
            NSString *dir = [variant resolvedGameDirectoryInInstancePath:weakSelf.instancePath];
            ModManagerViewController *mods = [[ModManagerViewController alloc] initWithInstanceName:weakSelf.instanceName instancePath:dir];
            [weakSelf.navigationController pushViewController:mods animated:YES];
        }]];
    if (![variant.loader isEqual:@"vanilla"]) {
        [items addObject:[UIAction actionWithTitle:localize(@"更改加载器版本", nil) image:[UIImage pj_symbolNamed:@"arrow.up.arrow.down"]
            identifier:nil handler:^(UIAction *action) { [weakSelf pickLoaderVersionForLoader:variant.loader existingVariant:variant]; }]];
    }
    if (self.variants.count > 1) {
        UIAction *remove = [UIAction actionWithTitle:localize(@"移除配置", nil) image:[UIImage pj_symbolNamed:@"trash"]
            identifier:nil handler:^(UIAction *action) { [weakSelf confirmRemoval:variant]; }];
        remove.attributes = UIMenuElementAttributesDestructive;
        [items addObject:remove];
    }
    self.actions = items;
}

- (void)confirmRemoval:(PJRuntimeVariant *)variant {
    UIAlertController *confirm = [UIAlertController alertControllerWithTitle:variant.displayName
        message:localize(@"只移除运行配置，保留存档、模组和共享核心。", nil) preferredStyle:UIAlertControllerStyleAlert];
    [confirm addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [confirm addAction:[UIAlertAction actionWithTitle:localize(@"移除配置", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        NSError *error = nil;
        if (![self.instanceManager removeVariantID:variant.variantID fromInstanceAtPath:self.instancePath deleteVariantData:NO error:&error]) {
            showDialog(localize(@"删除失败", nil), error.localizedDescription);
            return;
        }
        [self notifyVariantChanged];
    }]];
    [self presentViewController:confirm animated:YES completion:nil];
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return localize(@"运行配置", nil);
    return section == 1 ? self.focusedVariant.displayName : nil;
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section != 0) return nil;
    return localize(@"勾选的是当前配置。点选其他配置可查看操作，不会立即切换。", nil);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? self.variants.count : section == 1 ? self.actions.count : 1;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    BOOL destructive = NO;
    if (indexPath.section == 0) {
        PJRuntimeVariant *variant = self.variants[indexPath.row];
        BOOL active = [variant.variantID isEqual:self.activeVariantID];
        NSUInteger mods = [self.instanceManager installedModFilesForVariantID:variant.variantID inInstanceAtPath:self.instancePath].count;
        NSArray *missing = [PJComponentResolver missingComponentsForVariant:variant inInstancePath:self.instancePath sharedRoot:nil];
        NSString *status = missing.count ? localize(@"缺少组件", nil) : localize(@"已配置", nil);
        if (active) status = self.activeStatus ?: status;
        cell.imageView.image = [UIImage pj_symbolNamed:active ? @"checkmark.circle.fill" : @"circle"];
        cell.textLabel.text = variant.displayName;
        cell.detailTextLabel.text = [NSString stringWithFormat:localize(@"%lu 个模组 · %@ · %@", nil), (unsigned long)mods,
            localize(@"共享存档", nil), status];
        cell.detailTextLabel.numberOfLines = 0;
        if ([variant.variantID isEqual:self.focusedID]) cell.accessoryView = [[UIImageView alloc] initWithImage:[UIImage pj_symbolNamed:@"chevron.down"]];
    } else if (indexPath.section == 1) {
        UIAction *action = self.actions[indexPath.row];
        cell.textLabel.text = action.title;
        cell.imageView.image = action.image;
        destructive = (action.attributes & UIMenuElementAttributesDestructive) != 0;
    } else {
        cell.textLabel.text = localize(@"恢复原版配置", nil);
        cell.imageView.image = [UIImage pj_symbolNamed:@"arrow.uturn.backward.circle"];
    }
    [ModernUITheme styleCell:cell destructive:destructive];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 0) {
        self.focusedID = self.variants[indexPath.row].variantID;
        [self rebuildActions];
        [tableView reloadData];
    } else if (indexPath.section == 1) {
        [[UIButton buttonWithType:UIButtonTypeSystem] sendAction:self.actions[indexPath.row]];
    } else [self actionRestoreVanilla];
}

@end
