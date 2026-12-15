#import "PJInstanceVariantsViewController.h"
#import "Core/PJComponentResolver.h"
#import "Core/PJInstanceManager.h"
#import "ModManagerViewController.h"
#import "ModernUITheme.h"
#import "PLProfiles.h"
#import "PocketJSymbols.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

@interface PJInstanceVariantsViewController ()
@property(nonatomic, copy) NSString *instanceName;
@property(nonatomic, copy) NSString *instancePath;
@property(nonatomic, strong) PJInstanceManager *instanceManager;
@property(nonatomic, strong) PJInstanceSnapshot *snapshot;
@property(nonatomic, copy) NSArray<PJRuntimeVariant *> *variants;
@property(nonatomic, copy) NSString *activeVariantID;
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
    self.title = localize(@"加载器与运行配置", nil);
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
    [self.tableView reloadData];
}

- (void)notifyVariantChanged {
    [PLProfiles updateCurrent];
    [NSNotificationCenter.defaultCenter
        postNotificationName:@"LauncherProfilesDidChangeNotification"
                      object:nil];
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
                [self promptLoaderVersionForLoader:loader existingVariant:nil];
            }
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)promptLoaderVersionForLoader:(NSString *)loader existingVariant:(nullable PJRuntimeVariant *)existingVariant {
    NSString *display = [PJComponentResolver displayNameForLoader:loader];
    NSString *title = existingVariant
        ? [NSString stringWithFormat:localize(@"更改 %@ 版本", nil), display]
        : [NSString stringWithFormat:localize(@"输入 %@ 版本", nil), display];
    UIAlertController *prompt = [UIAlertController
        alertControllerWithTitle:title
        message:localize(@"输入精确加载器版本号（例如 Fabric 0.16.10 或 Forge 47.4.20）。", nil)
        preferredStyle:UIAlertControllerStyleAlert];
    [prompt addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.placeholder = localize(@"加载器版本号", nil);
        field.text = existingVariant.loaderVersion ?: @"";
        field.autocapitalizationType = UITextAutocapitalizationTypeNone;
        field.autocorrectionType = UITextAutocorrectionTypeNo;
    }];
    [prompt addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [prompt addAction:[UIAlertAction actionWithTitle:localize(@"确认", nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
        NSString *version = [prompt.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!version.length) {
            showDialog(localize(@"版本号无效", nil), localize(@"请输入有效的加载器版本号。", nil));
            return;
        }
        if (existingVariant) {
            NSError *error = nil;
            if (![self.instanceManager updateVariantID:existingVariant.variantID
                                       toLoaderVersion:version
                                      inInstanceAtPath:self.instancePath
                                                 error:&error]) {
                showDialog(localize(@"更新失败", nil), error.localizedDescription);
                return;
            }
            [self notifyVariantChanged];
        } else {
            [self createVariantWithLoader:loader loaderVersion:version];
        }
    }]];
    [self presentViewController:prompt animated:YES completion:nil];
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

- (void)toggleSharedSavesForVariant:(PJRuntimeVariant *)variant {
    if (variant.sharedSaves) {
        showDialog(localize(@"已启用共享存档", nil),
                   localize(@"此变体当前已与实例共享存档目录；自动备份保留在 .pocketj/backups 中。", nil));
        return;
    }
    UIAlertController *warning = [UIAlertController
        alertControllerWithTitle:localize(@"跨加载器共享存档风险提示", nil)
        message:localize(@"不同加载器直接共用同一存档可能导致方块/模组数据损坏。开启前 PocketJ 会自动备份现有存档到 .pocketj/backups，确认继续？", nil)
        preferredStyle:UIAlertControllerStyleAlert];
    [warning addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [warning addAction:[UIAlertAction actionWithTitle:localize(@"备份并共享", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *action) {
        PJRuntimeVariant *updated = [variant copy];
        updated.sharedSaves = YES;
        NSError *error = nil;
        if (![self.instanceManager addOrUpdateVariant:updated
                                     inInstanceAtPath:self.instancePath
                           allowSharedSavesWithBackup:YES
                                                error:&error]) {
            showDialog(localize(@"操作失败", nil), error.localizedDescription);
            return;
        }
        [self notifyVariantChanged];
    }]];
    [self presentViewController:warning animated:YES completion:nil];
}

#pragma mark - Table Data Source

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 3;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    if (section == 0) return localize(@"实例信息", nil);
    if (section == 1) return localize(@"运行配置", nil);
    return localize(@"快捷操作", nil);
}

- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) {
        return localize(@"每个运行配置拥有独立的模组、配置和存档目录，共享同一个 Minecraft 核心与运行库，切换不会互相污染。", nil);
    }
    return nil;
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    if (section == 0) return 2;
    if (section == 1) return self.variants.count;
    return 2;
}

- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section == 0) {
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleValue1 reuseIdentifier:nil];
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
        if (indexPath.row == 0) {
            cell.textLabel.text = localize(@"实例名称", nil);
            cell.detailTextLabel.text = self.instanceName;
        } else {
            cell.textLabel.text = @"Minecraft";
            cell.detailTextLabel.text = self.snapshot.minecraftVersion.length ? self.snapshot.minecraftVersion : localize(@"未配置", nil);
        }
        [ModernUITheme styleCell:cell destructive:NO];
        return cell;
    }

    if (indexPath.section == 1) {
        PJRuntimeVariant *variant = self.variants[indexPath.row];
        BOOL active = [variant.variantID isEqualToString:self.activeVariantID];
        NSArray<NSString *> *mods = [self.instanceManager installedModFilesForVariantID:variant.variantID
                                                                       inInstanceAtPath:self.instancePath];
        NSArray<NSString *> *missing = [PJComponentResolver missingComponentsForVariant:variant
                                                                         inInstancePath:self.instancePath
                                                                             sharedRoot:self.instanceManager.resourceStore.sharedRoot];
        UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
        cell.imageView.image = [UIImage pj_symbolNamed:active ? @"checkmark.circle.fill" : @"circle"];
        cell.imageView.tintColor = active ? UIColor.systemBlueColor : UIColor.secondaryLabelColor;
        cell.textLabel.text = variant.displayName;
        NSString *status = missing.count == 0 ? localize(@"已就绪", nil) : localize(@"需安装加载器", nil);
        cell.detailTextLabel.text = [NSString stringWithFormat:localize(@"%lu 个模组 · %@ · %@", nil),
            (unsigned long)mods.count,
            variant.sharedSaves ? localize(@"共享存档", nil) : localize(@"独立存档", nil),
            status];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        [ModernUITheme styleCell:cell destructive:NO];
        return cell;
    }

    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleDefault reuseIdentifier:nil];
    if (indexPath.row == 0) {
        cell.textLabel.text = localize(@"添加加载器运行配置", nil);
        cell.imageView.image = [UIImage pj_symbolNamed:@"plus.circle"];
    } else {
        cell.textLabel.text = localize(@"恢复原版配置", nil);
        cell.imageView.image = [UIImage pj_symbolNamed:@"arrow.uturn.backward.circle"];
    }
    [ModernUITheme styleCell:cell destructive:NO];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    if (indexPath.section == 2) {
        if (indexPath.row == 0) [self actionAddVariant];
        else [self actionRestoreVanilla];
        return;
    }
    if (indexPath.section != 1 || indexPath.row >= (NSInteger)self.variants.count) return;

    PJRuntimeVariant *variant = self.variants[indexPath.row];
    BOOL active = [variant.variantID isEqualToString:self.activeVariantID];
    NSArray<NSString *> *mods = [self.instanceManager installedModFilesForVariantID:variant.variantID
                                                                   inInstanceAtPath:self.instancePath];

    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:variant.displayName
        message:[NSString stringWithFormat:localize(@"目录：%@（%lu 个模组）", nil), variant.relativeGameDir, (unsigned long)mods.count]
        preferredStyle:UIAlertControllerStyleActionSheet];
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    sheet.popoverPresentationController.sourceView = cell;
    sheet.popoverPresentationController.sourceRect = cell.bounds;

    if (!active) {
        [sheet addAction:[UIAlertAction actionWithTitle:localize(@"切换为此运行配置", nil)
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            NSArray<NSString *> *missing = nil;
            NSError *error = nil;
            if (![self.instanceManager switchInstanceAtPath:self.instancePath
                                                toVariantID:variant.variantID
                                          missingComponents:&missing
                                                      error:&error]) {
                showDialog(localize(@"切换失败", nil), error.localizedDescription);
                return;
            }
            [self notifyVariantChanged];
            if (missing.count > 0) {
                showDialog(localize(@"已切换运行配置", nil),
                           localize(@"目标加载器组件尚未下载，返回首页即可仅下载缺失组件，无需重下游戏核心。", nil));
            }
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:localize(@"查看模组 (%lu)", nil), (unsigned long)mods.count]
                                              style:UIAlertActionStyleDefault
                                            handler:^(UIAlertAction *action) {
        NSString *variantDir = [variant resolvedGameDirectoryInInstancePath:self.instancePath];
        NSString *title = [NSString stringWithFormat:@"%@ · %@", self.instanceName, variant.displayName];
        ModManagerViewController *modVC = [[ModManagerViewController alloc] initWithInstanceName:title
                                                                                    instancePath:variantDir];
        [self.navigationController pushViewController:modVC animated:YES];
    }]];

    if (![variant.loader isEqualToString:@"vanilla"]) {
        [sheet addAction:[UIAlertAction actionWithTitle:localize(@"升级 / 降级加载器版本", nil)
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            [self promptLoaderVersionForLoader:variant.loader existingVariant:variant];
        }]];
    }

    if (![variant.relativeGameDir isEqualToString:@"."]) {
        [sheet addAction:[UIAlertAction actionWithTitle:variant.sharedSaves
                                                      ? localize(@"存档共享状态（已开启）", nil)
                                                      : localize(@"与实例共享存档（自动备份）", nil)
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            [self toggleSharedSavesForVariant:variant];
        }]];
    }

    if (self.variants.count > 1) {
        [sheet addAction:[UIAlertAction actionWithTitle:localize(@"删除此运行配置", nil)
                                                  style:UIAlertActionStyleDestructive
                                                handler:^(UIAlertAction *action) {
            UIAlertController *confirm = [UIAlertController
                alertControllerWithTitle:localize(@"删除运行配置？", nil)
                message:localize(@"将移除该运行配置记录（不会删除共享核心；原版及其他配置不受影响）。", nil)
                preferredStyle:UIAlertControllerStyleAlert];
            [confirm addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
            [confirm addAction:[UIAlertAction actionWithTitle:localize(@"仅移除配置（保留存档）", nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *a) {
                NSError *error = nil;
                if (![self.instanceManager removeVariantID:variant.variantID
                                        fromInstanceAtPath:self.instancePath
                                         deleteVariantData:NO
                                                     error:&error]) {
                    showDialog(localize(@"删除失败", nil), error.localizedDescription);
                    return;
                }
                [self notifyVariantChanged];
            }]];
            [self presentViewController:confirm animated:YES completion:nil];
        }]];
    }

    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil) style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

@end
