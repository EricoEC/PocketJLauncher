#import "ios_uikit_bridge.h"

#import "PJInstanceDetailViewController.h"
#import "Core/PJInstanceManager.h"
#import "Core/PJLaunchCoordinator.h"
#import "ModManagerViewController.h"
#import "ModernUITheme.h"
#import "LauncherPreferences.h"
#import "PJInstanceVariantsViewController.h"
#import "PocketJResourceLibraryViewController.h"
#import "PocketJSymbols.h"
#import "utils.h"

typedef NS_ENUM(NSInteger, PJInstancePage) {
    PJComponents, PJMods, PJLoaders, PJResources
};

@interface PJInstanceDetailViewController () <UITableViewDataSource, UITableViewDelegate>
@property(nonatomic, copy) NSString *path;
@property(nonatomic) PJInstanceSnapshot *snapshot;
@property(nonatomic) UISegmentedControl *tabs;
@property(nonatomic) UITableViewController *page;
@property(nonatomic) UITableViewController *overview;
@property(nonatomic) PJInstanceVariantsViewController *loaders;
@property(nonatomic) ModManagerViewController *mods;
@property(nonatomic) UISearchController *modSearch;
@property(nonatomic) PocketJResourceLibraryViewController *resources;
@property(nonatomic, copy) NSString *issue;
@end

@implementation PJInstanceDetailViewController

- (instancetype)initWithInstancePath:(NSString *)path {
    self = [super initWithNibName:nil bundle:nil];
    if (self) _path = path.copy;
    return self;
}

- (void)viewDidLoad {
    [super viewDidLoad];
    [ModernUITheme styleController:self];
    self.navigationItem.largeTitleDisplayMode = UINavigationItemLargeTitleDisplayModeNever;
    self.view.backgroundColor = UIColor.systemGroupedBackgroundColor;
    self.tabs = [[UISegmentedControl alloc] initWithItems:@[localize(@"组件", nil), localize(@"模组", nil),
        localize(@"加载器", nil), localize(@"资源", nil)]];
    self.tabs.selectedSegmentIndex = PJComponents;
    self.tabs.translatesAutoresizingMaskIntoConstraints = NO;
    [self.tabs addTarget:self action:@selector(showPage) forControlEvents:UIControlEventValueChanged];
    [self.view addSubview:self.tabs];
    [NSLayoutConstraint activateConstraints:@[
        [self.tabs.topAnchor constraintEqualToAnchor:self.view.safeAreaLayoutGuide.topAnchor constant:8],
        [self.tabs.leadingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.leadingAnchor],
        [self.tabs.trailingAnchor constraintEqualToAnchor:self.view.layoutMarginsGuide.trailingAnchor],
        [self.tabs.heightAnchor constraintGreaterThanOrEqualToConstant:36]
    ]];
    self.overview = [[UITableViewController alloc] initWithStyle:UITableViewStyleInsetGrouped];
    self.overview.tableView.delegate = self;
    self.overview.tableView.dataSource = self;
    [ModernUITheme styleTableView:self.overview.tableView];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    // The home picker can select another instance while this tab is hidden.
    // Never send the old detail page's edit or maintenance to that selection.
    if (![self.path.lastPathComponent isEqual:getPrefObject(@"general.game_directory")]) {
        [self.navigationController popViewControllerAnimated:NO];
        return;
    }
    [self refreshInstance];
}

- (void)renamedToPath:(NSString *)path {
    self.path = path;
    self.loaders = nil;
    self.mods = nil;
    self.resources = nil;
    [self refreshInstance];
}

- (void)refreshInstance {
    PJInstanceSnapshot *snapshot = [PJInstanceManager.defaultManager captureSnapshotForInstanceAtPath:self.path];
    if (!snapshot) {
        [self.navigationController popViewControllerAnimated:NO];
        return;
    }
    if (![self.snapshot.gameDirectory isEqual:snapshot.gameDirectory] ||
        ![self.snapshot.versionID isEqual:snapshot.versionID] || ![self.snapshot.activeVariantID isEqual:snapshot.activeVariantID]) {
        self.mods = nil;
        self.resources = nil;
    }
    self.snapshot = snapshot;
    self.title = self.path.lastPathComponent;
    NSDictionary *profile = snapshot.profileSnapshot;
    NSString *version = [snapshot.versionID hasPrefix:@"latest-"] ? profile[@"pocketjPinnedVersion"] : snapshot.versionID;
    if (profile[@"pocketjPendingModpack"] || [profile[@"pocketjLoaderInstallPending"] boolValue] ||
        [profile[@"pocketjResourcesVerified"] isEqual:@NO]) {
        self.issue = localize(@"请在启动页完成安装", nil);
    } else {
        NSDictionary *metadata = [PJLaunchCoordinator resolveVersion:version root:self.path error:NULL];
        self.issue = metadata ? [PJLaunchCoordinator runtimeIssueForMetadata:metadata root:self.path]
                              : localize(@"缺少客户端或版本配置无效", nil);
    }
    self.loaders.activeStatus = self.issue ? localize(@"待处理", nil) : localize(@"已配置", nil);
    [self.overview.tableView reloadData];
    [self showPage];
}

- (void)selectPage:(PJInstancePage)page {
    self.tabs.selectedSegmentIndex = page;
    [self showPage];
}

- (void)showPage {
    UITableViewController *next = self.overview;
    NSString *name = self.path.lastPathComponent;
    switch (self.tabs.selectedSegmentIndex) {
        case PJMods:
            if (!self.mods) self.mods = [[ModManagerViewController alloc] initWithInstanceName:name instancePath:self.snapshot.gameDirectory];
            next = self.mods;
            break;
        case PJResources:
            if (!self.resources) {
                NSError *error = nil;
                if (![PJInstanceManager.defaultManager prepareSharedResourcesAtInstance:self.path variantDir:self.snapshot.gameDirectory error:&error]) {
                    showDialog(localize(@"无法共享实例资源", nil), error.localizedDescription);
                    self.tabs.selectedSegmentIndex = PJComponents;
                    next = self.overview;
                    break;
                }
            }
            if (!self.resources) self.resources = [[PocketJResourceLibraryViewController alloc] initWithInstanceName:name instancePath:self.path];
            next = self.resources;
            break;
        case PJLoaders:
            if (!self.loaders) {
                self.loaders = [[PJInstanceVariantsViewController alloc] initWithInstanceName:name instancePath:self.path];
                __weak typeof(self) weakSelf = self;
                self.loaders.didChangeActiveVariant = ^{ [weakSelf refreshInstance]; };
            }
            self.loaders.activeStatus = self.issue ? localize(@"待处理", nil) : localize(@"已配置", nil);
            next = self.loaders;
            break;
        default: break;
    }
    if (next == self.page) {
        [next.tableView reloadData];
        return;
    }
    self.navigationItem.searchController.active = NO;
    self.navigationItem.searchController = nil;
    [self.page willMoveToParentViewController:nil];
    [self.page.view removeFromSuperview];
    [self.page removeFromParentViewController];
    self.page = next;
    [self addChildViewController:next];
    UIView *view = next.view;
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [self.view addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.topAnchor constraintEqualToAnchor:self.tabs.bottomAnchor constant:4],
        [view.leadingAnchor constraintEqualToAnchor:self.view.leadingAnchor],
        [view.trailingAnchor constraintEqualToAnchor:self.view.trailingAnchor],
        [view.bottomAnchor constraintEqualToAnchor:self.view.bottomAnchor]
    ]];
    [next didMoveToParentViewController:self];
    // Preserve the mod manager's search, installed/catalog picker and actions.
    self.definesPresentationContext = YES;
    self.navigationItem.titleView = next.navigationItem.titleView;
    self.navigationItem.rightBarButtonItems = next.navigationItem.rightBarButtonItems;
    if (next == self.mods) {
        if (next.navigationItem.searchController) {
            self.modSearch = next.navigationItem.searchController;
            next.navigationItem.searchController = nil;
        }
        self.navigationItem.searchController = self.modSearch;
    }
    self.navigationItem.hidesSearchBarWhenScrolling = NO;
}

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 2; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section { return 3; }
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section ? localize(@"实例管理", nil) : localize(@"当前运行配置", nil);
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    return section ? nil : localize(@"这里只检查启动所需的路径，不扫描模组和存档。点“检查与修复”可手动校验。", nil);
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:nil];
    NSString *loader = [PJComponentResolver displayNameForLoader:self.snapshot.loader];
    NSUInteger index = indexPath.section * 3 + indexPath.row;
    NSArray *titles = @[@"Minecraft", localize(@"加载器", nil), localize(@"检查与修复", nil),
        localize(@"编辑实例", nil), localize(@"复制实例", nil), localize(@"导出整合包", nil)];
    NSArray *icons = @[@"cube.fill", @"square.stack.3d.up.fill", self.issue ? @"exclamationmark.triangle.fill" : @"stethoscope",
        @"slider.horizontal.3", @"doc.on.doc", @"square.and.arrow.up"];
    cell.textLabel.text = titles[index];
    cell.imageView.image = [UIImage pj_symbolNamed:icons[index]];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    if (index == 0) cell.detailTextLabel.text = self.snapshot.minecraftVersion.length ? self.snapshot.minecraftVersion : localize(@"未配置", nil);
    if (index == 1) cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ %@", loader, self.snapshot.loaderVersion ?: @""];
    if (index == 2) cell.detailTextLabel.text = self.issue ?: localize(@"启动路径可用 · 未做完整校验", nil);
    cell.detailTextLabel.numberOfLines = 0;
    [ModernUITheme styleCell:cell destructive:NO];
    if (index == 2 && self.issue) cell.detailTextLabel.textColor = cell.imageView.tintColor = UIColor.systemOrangeColor;
    return cell;
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:YES];
    switch (indexPath.section * 3 + indexPath.row) {
        case 0: case 3: if (self.editInstance) self.editInstance(); break;
        case 1: [self selectPage:PJLoaders]; break;
        case 2: if (self.maintenance) self.maintenance(); break;
        case 4: if (self.duplicateInstance) self.duplicateInstance(); break;
        case 5: if (self.exportInstance) self.exportInstance(); break;
    }
}
@end
