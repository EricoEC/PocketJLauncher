#include "PocketJEnvironment.h"
#import "LauncherMenuViewController.h"
#import "PocketJSymbols.h"
#import "LauncherNavigationController.h"
#import "LauncherPreferences.h"
#import "LauncherPrefGameDirViewController.h"
#import "LauncherPrefManageJREViewController.h"
#import "LauncherProfileEditorViewController.h"
#import "LauncherProfilesViewController.h"
#import "ModernUITheme.h"
#import "ModManagerViewController.h"
#import "PocketJResourceLibraryViewController.h"
//#import "NSFileManager+NRFileManager.h"
#import "PLProfiles.h"
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
#import "UIKit+AFNetworking.h"
#pragma clang diagnostic pop
#import "UIKit+hook.h"
#import "installer/FabricInstallViewController.h"
#import "installer/ForgeInstallViewController.h"
#import "installer/ModpackInstallViewController.h"
#import "Core/PJComponentResolver.h"
#import "Core/PJInstanceManager.h"
#import "PJInstanceCopyViewController.h"
#import "PJInstanceVariantsViewController.h"
#import "PocketJArchiveService.h"
#import "PocketJDownloadManager.h"
#import "PocketJInstanceLayout.h"
#import "PocketJInstanceVerifier.h"
#import "PocketJModpackImporter.h"
#import "SurfaceViewController.h"
#import "ios_uikit_bridge.h"
#import "utils.h"
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import "UnzipKit.h"

NSNotificationName const LauncherOpenModManagerNotification =
    @"LauncherOpenModManagerNotification";

@interface LauncherProfilesViewController () <UIDocumentPickerDelegate>

@property(nonatomic) UIBarButtonItem *createButtonItem;
@property(nonatomic) NSArray<NSString *> *instanceNames;
@property(nonatomic, copy) NSString *pendingNewInstanceName;
@property(nonatomic, copy) NSString *previousInstanceName;
@end

@implementation LauncherProfilesViewController

- (id)init {
    self = [super init];
    self.title = localize(@"游戏", nil);
    return self;
}

- (NSString *)imageName {
    return @"MenuProfiles";
}

- (void)viewDidLoad
{
    [super viewDidLoad];

    self.createButtonItem = [[UIBarButtonItem alloc]
        initWithBarButtonSystemItem:UIBarButtonSystemItemAdd
        target:nil action:nil];
    UIMenu *createMenu = [UIMenu menuWithTitle:@""
        children:@[
            [UIAction actionWithTitle:localize(@"新建实例", nil)
                image:[UIImage pj_symbolNamed:@"plus.rectangle.on.folder"]
                identifier:nil handler:^(UIAction *action) {
                    [self actionCreateUnifiedInstance];
                }],
            [UIAction actionWithTitle:localize(@"使用已安装核心", nil)
                image:[UIImage pj_symbolNamed:@"cpu"]
                identifier:nil handler:^(UIAction *action) {
                    [self actionCreateFromInstalledCore];
                }],
            [UIAction actionWithTitle:localize(@"复制现有实例", nil)
                image:[UIImage pj_symbolNamed:@"doc.on.doc"]
                identifier:nil handler:^(UIAction *action) {
                    [self actionCopyExistingInstance];
                }],
            [UIAction actionWithTitle:localize(@"导入压缩包", nil)
                image:[UIImage pj_symbolNamed:@"square.and.arrow.down"]
                identifier:nil handler:^(UIAction *action) {
                    [self actionImportInstanceArchive];
                }],
            [UIAction actionWithTitle:localize(@"在线整合包", nil)
                image:[UIImage pj_symbolNamed:@"shippingbox"]
                identifier:nil handler:^(UIAction *action) {
                    [self actionCreateModpackProfile];
                }]
        ]];
    self.createButtonItem.menu = createMenu;
    if(@available(iOS 19.0, *)) {
        self.createButtonItem.sharesBackground = NO;
    }

    self.tableView = [[UITableView alloc] initWithFrame:CGRectZero style:UITableViewStyleInsetGrouped];
    [ModernUITheme styleController:self];
    [ModernUITheme styleTableView:self.tableView];
    [NSNotificationCenter.defaultCenter
        addObserver:self
           selector:@selector(savedProfileDidChange:)
               name:@"LauncherProfilesDidChangeNotification"
             object:nil];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (LauncherNavigationController *)launcherNavigationController {
    if ([self.navigationController
            isKindOfClass:LauncherNavigationController.class]) {
        return (LauncherNavigationController *)self.navigationController;
    }
    for (UIViewController *controller in
            self.tabBarController.viewControllers) {
        if ([controller
                isKindOfClass:LauncherNavigationController.class]) {
            return (LauncherNavigationController *)controller;
        }
    }
    return nil;
}

- (void)savedProfileDidChange:(NSNotification *)notification {
    [self reloadInstanceNames];
    [PLProfiles updateCurrent];
    [self.tableView reloadData];
    [[self launcherNavigationController] reloadProfileList];
}

- (NSString *)availableInstanceNameFromPreferredName:(NSString *)preferredName {
    NSString *base = [preferredName
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (base.length == 0 || [base hasPrefix:@"."] ||
        [base isEqualToString:@".."]) {
        base = localize(@"导入的实例", nil);
    }
    base = [base stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
    NSString *candidate = base;
    NSInteger suffix = 2;
    while ([NSFileManager.defaultManager
        fileExistsAtPath:[self.instancesRoot
            stringByAppendingPathComponent:candidate]]) {
        candidate = [NSString stringWithFormat:@"%@ %ld", base, (long)suffix++];
    }
    return candidate;
}

- (NSString *)installedVersionForImportedInstanceAtPath:(NSString *)path {
    NSMutableArray<NSString *> *versionRoots = [NSMutableArray array];
    NSDirectoryEnumerator *rootEnumerator =
        [NSFileManager.defaultManager enumeratorAtPath:path];
    for (NSString *relative in rootEnumerator) {
        if ([relative.lastPathComponent isEqualToString:@"versions"]) {
            BOOL isDirectory = NO;
            NSString *candidate = [path stringByAppendingPathComponent:relative];
            if ([NSFileManager.defaultManager fileExistsAtPath:candidate
                                                   isDirectory:&isDirectory] &&
                isDirectory) {
                [versionRoots addObject:candidate];
                [rootEnumerator skipDescendants];
            }
        }
    }
    NSString *bestVersion = nil;
    NSInteger bestScore = NSIntegerMin;
    for (NSString *versionsPath in versionRoots) {
        NSArray<NSString *> *entries =
            [NSFileManager.defaultManager
                contentsOfDirectoryAtPath:versionsPath error:nil];
        for (NSString *versionId in entries) {
            NSString *directory =
                [versionsPath stringByAppendingPathComponent:versionId];
            BOOL isDirectory = NO;
            if (![NSFileManager.defaultManager fileExistsAtPath:directory
                                                    isDirectory:&isDirectory] ||
                !isDirectory) continue;
            NSString *jsonPath = [directory stringByAppendingPathComponent:
                [versionId stringByAppendingPathExtension:@"json"]];
            NSDictionary *metadata = parseJSONFromFile(jsonPath);
            NSInteger score = 1; // A real versions/<id> directory is useful.
            if ([metadata isKindOfClass:NSDictionary.class] &&
                !metadata[@"NSErrorObject"]) {
                if ([metadata[@"id"] isEqualToString:versionId]) score += 10;
                if ([metadata[@"inheritsFrom"] length] > 0) score += 100;
            }
            NSString *lower = versionId.lowercaseString;
            if ([lower containsString:@"fabric"] ||
                [lower containsString:@"quilt"] ||
                [lower containsString:@"forge"]) score += 50;
            NSString *jarPath = [directory stringByAppendingPathComponent:
                [versionId stringByAppendingPathExtension:@"jar"]];
            if ([NSFileManager.defaultManager fileExistsAtPath:jarPath])
                score += 20;
            if (!bestVersion || score > bestScore) {
                bestVersion = versionId;
                bestScore = score;
            }
        }
    }
    if (bestVersion.length > 0) return bestVersion;

    NSDictionary *multiMC=parseJSONFromFile([path stringByAppendingPathComponent:@"mmc-pack.json"]);
    for (NSDictionary *component in multiMC[@"components"]) if ([component[@"uid"] isEqual:@"net.minecraft"] && [component[@"version"] isKindOfClass:NSString.class]) return component[@"version"];

    // Modpack formats often omit a versions directory and declare Minecraft
    // in their manifest instead.
    NSDirectoryEnumerator *manifestEnumerator =
        [NSFileManager.defaultManager enumeratorAtPath:path];
    for (NSString *relative in manifestEnumerator) {
        NSString *file = relative.lastPathComponent.lowercaseString;
        if (![file isEqualToString:@"modrinth.index.json"] &&
            ![file isEqualToString:@"manifest.json"]) continue;
        NSDictionary *json =
            parseJSONFromFile([path stringByAppendingPathComponent:relative]);
        NSString *declared = [file isEqualToString:@"modrinth.index.json"]
            ? json[@"dependencies"][@"minecraft"]
            : json[@"minecraft"][@"version"];
        if (declared.length > 0) return declared;
    }

    // Last safe fallback: infer a semantic Minecraft version from the
    // imported instance/zip name (for example "MyPack 1.21.1").
    NSRegularExpression *regex = [NSRegularExpression
        regularExpressionWithPattern:@"(?<![0-9])1\\.[0-9]+(?:\\.[0-9]+)?(?![0-9])"
        options:0 error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:path.lastPathComponent
        options:0 range:NSMakeRange(0, path.lastPathComponent.length)];
    if (match) return [path.lastPathComponent substringWithRange:match.range];
    return bestVersion;
}

- (void)repairImportedProfileAtPath:(NSString *)path
                       instanceName:(NSString *)instanceName {
    NSString *profilesPath =
        [path stringByAppendingPathComponent:@"launcher_profiles.json"];
    NSDictionary *existing = parseJSONFromFile(profilesPath);
    if (![existing isKindOfClass:NSDictionary.class] ||
        existing[@"NSErrorObject"]) {
        existing = @{};
    }
    NSString *selected =
        [existing[@"selectedProfile"] isKindOfClass:NSString.class]
            ? existing[@"selectedProfile"] : nil;
    NSDictionary *existingProfiles =
        [existing[@"profiles"] isKindOfClass:NSDictionary.class]
            ? existing[@"profiles"] : nil;
    NSDictionary *selectedProfile =
        [existingProfiles[selected] isKindOfClass:NSDictionary.class]
            ? existingProfiles[selected] : nil;
    NSString *selectedVersion =
        [selectedProfile[@"lastVersionId"] isKindOfClass:NSString.class]
            ? selectedProfile[@"lastVersionId"] : nil;
    NSString *selectedVersionPath = selectedVersion.length
        ? [[path stringByAppendingPathComponent:@"versions"]
            stringByAppendingPathComponent:selectedVersion]
        : nil;
    BOOL selectedIsInstalled = selectedVersionPath.length > 0 &&
        [NSFileManager.defaultManager
            fileExistsAtPath:selectedVersionPath];
    if (selectedIsInstalled) return;

    NSString *detectedVersion =
        [self installedVersionForImportedInstanceAtPath:path];
    // Keep a valid version declared by the imported launcher profile even if
    // its files still need downloading. Only synthesize a version when one
    // can actually be detected.
    if (detectedVersion.length == 0 && selectedVersion.length > 0) return;

    NSString *profileKey = selected.length ? selected : instanceName;
    NSMutableDictionary *profiles =
        existingProfiles.mutableCopy ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *profile =
        [profiles[profileKey] mutableCopy] ?: [NSMutableDictionary dictionary];
    profile[@"name"] = [profile[@"name"] length]
        ? profile[@"name"] : instanceName;
    NSDictionary *multiMC=parseJSONFromFile([path stringByAppendingPathComponent:@"mmc-pack.json"]);
    NSDictionary *loaderIDs=@{@"net.fabricmc.fabric-loader":@"fabric",@"org.quiltmc.quilt-loader":@"quilt",@"net.minecraftforge":@"forge",@"net.neoforged":@"neoforge"};
    for (NSDictionary *component in multiMC[@"components"]) {
        NSString *kind=loaderIDs[component[@"uid"]];
        if (kind && [component[@"version"] isKindOfClass:NSString.class]) { profile[@"pocketjLoader"]=kind; profile[@"pocketjLoaderVersion"]=component[@"version"]; profile[@"pocketjLoaderInstallPending"]=@YES; }
    }
    if (detectedVersion.length > 0) {
        profile[@"lastVersionId"] = detectedVersion;
    } else {
        [profile removeObjectForKey:@"lastVersionId"];
    }
    profiles[profileKey] = profile;
    NSMutableDictionary *repaired =
        [existing isKindOfClass:NSDictionary.class] &&
        !existing[@"NSErrorObject"]
            ? existing.mutableCopy
            : [NSMutableDictionary dictionary];
    repaired[@"profiles"] = profiles;
    repaired[@"selectedProfile"] = profileKey;
    saveJSONToFile(repaired, profilesPath);
}

/// Store the Minecraft version and the loader that the archive declared in the
/// instance profile. A pack without a manifest used to arrive with neither,
/// so the instance could not be started.
- (void)applyImportedDescriptor:(PJModpackDescriptor *)descriptor
                    instancePath:(NSString *)path
                    instanceName:(NSString *)instanceName {
    if (!descriptor) return;
    BOOL hasVersion = descriptor.minecraftVersion.length > 0;
    BOOL hasLoader = ![descriptor.loader isEqualToString:@"vanilla"] &&
        descriptor.loaderVersion.length > 0;
    if (!hasVersion && !hasLoader) return;

    NSString *profilesPath =
        [path stringByAppendingPathComponent:@"launcher_profiles.json"];
    NSDictionary *existing = parseJSONFromFile(profilesPath);
    if (![existing isKindOfClass:NSDictionary.class] || existing[@"NSErrorObject"]) {
        existing = @{};
    }
    NSString *selected =
        [existing[@"selectedProfile"] isKindOfClass:NSString.class]
            ? existing[@"selectedProfile"] : nil;
    NSString *profileKey = selected.length ? selected : instanceName;
    NSDictionary *existingProfiles =
        [existing[@"profiles"] isKindOfClass:NSDictionary.class]
            ? existing[@"profiles"] : nil;
    NSMutableDictionary *profiles =
        existingProfiles.mutableCopy ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *profile =
        [profiles[profileKey] mutableCopy] ?: [NSMutableDictionary dictionary];

    if (hasVersion) {
        profile[@"pocketjMinecraftVersion"] = descriptor.minecraftVersion;
    }
    if (hasLoader) {
        profile[@"pocketjLoader"] = descriptor.loader;
        profile[@"pocketjLoaderVersion"] = descriptor.loaderVersion;
        // When the pack already carries the loader, point at it instead of
        // asking the user to install it again.
        NSString *candidate = [NSString stringWithFormat:@"%@-%@-%@",
            descriptor.minecraftVersion, descriptor.loader, descriptor.loaderVersion];
        NSString *versionsRoot = [path stringByAppendingPathComponent:@"versions"];
        NSArray<NSString *> *installed =
            [NSFileManager.defaultManager contentsOfDirectoryAtPath:versionsRoot error:nil] ?: @[];
        NSString *match = nil;
        for (NSString *entry in installed) {
            NSString *lower = entry.lowercaseString;
            if (![lower containsString:descriptor.loader.lowercaseString]) continue;
            if (![lower containsString:descriptor.loaderVersion.lowercaseString]) continue;
            match = entry;
            break;
        }
        if (match) {
            profile[@"lastVersionId"] = match;
            profile[@"pocketjLoaderInstallPending"] = @NO;
        } else {
            profile[@"pocketjLoaderInstallPending"] = @YES;
        }
    }
    profiles[profileKey] = profile;
    NSMutableDictionary *repaired = existing.mutableCopy ?: [NSMutableDictionary dictionary];
    repaired[@"profiles"] = profiles;
    repaired[@"selectedProfile"] = profileKey;
    saveJSONToFile(repaired, profilesPath);
    // The instance keeps the Prism metadata, so it can be opened by another
    // launcher and exported again without losing its components.
    [PocketJInstanceLayout writeMetadataInInstance:path
                                              name:instanceName ?: profileKey
                                  minecraftVersion:profile[@"pocketjMinecraftVersion"] ?: @""
                                           loader:profile[@"pocketjLoader"] ?: @"vanilla"
                                    loaderVersion:profile[@"pocketjLoaderVersion"] ?: @""
                                            error:nil];
}

/// Remember where an imported instance came from. The record keeps the
/// format, the hash of the archive and the time of the import.
- (void)writeImportRecordForDescriptor:(PJModpackDescriptor *)descriptor
                           instancePath:(NSString *)path
                               archive:(NSURL *)archive {
    NSString *folder = [path stringByAppendingPathComponent:@".pocketj"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    NSData *data = [NSData dataWithContentsOfURL:archive];
    NSString *hash = @"";
    if (data.length) {
        NSString *digest = [PocketJDownloadManager sha256ForFileAtPath:archive.path];
        hash = digest ?: @"";
    }
    NSDictionary *record = @{
        @"source": descriptor.formatName ?: @"",
        @"format": @(descriptor.format),
        @"minecraftVersion": descriptor.minecraftVersion ?: @"",
        @"loader": descriptor.loader ?: @"vanilla",
        @"loaderVersion": descriptor.loaderVersion ?: @"",
        @"archive": archive.lastPathComponent ?: @"",
        @"sha256": hash,
        @"importedAt": @([[NSDate date] timeIntervalSince1970]),
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:record
                                                  options:NSJSONWritingPrettyPrinted error:NULL];
    if (!json.length) return;
    [json writeToFile:[folder stringByAppendingPathComponent:@"install.json"]
              options:NSDataWritingAtomic error:NULL];
}

- (BOOL)mergeImportedDirectory:(NSString *)source
                 intoDirectory:(NSString *)destination
                          error:(NSError **)error {
    NSArray<NSString *> *items =
        [NSFileManager.defaultManager contentsOfDirectoryAtPath:source
                                                           error:error];
    if (!items) return NO;
    for (NSString *item in items) {
        NSString *from = [source stringByAppendingPathComponent:item];
        NSString *to = [destination stringByAppendingPathComponent:item];
        BOOL fromIsDirectory = NO;
        [NSFileManager.defaultManager fileExistsAtPath:from
                                           isDirectory:&fromIsDirectory];
        BOOL toIsDirectory = NO;
        BOOL toExists = [NSFileManager.defaultManager fileExistsAtPath:to
                                                           isDirectory:&toIsDirectory];
        if (fromIsDirectory && toExists && toIsDirectory) {
            if (![self mergeImportedDirectory:from
                                intoDirectory:to error:error]) return NO;
            [NSFileManager.defaultManager removeItemAtPath:from error:nil];
        } else {
            if (toExists) {
                [NSFileManager.defaultManager removeItemAtPath:to error:nil];
            }
            if (![NSFileManager.defaultManager moveItemAtPath:from
                                                       toPath:to
                                                        error:error]) {
                return NO;
            }
        }
    }
    return YES;
}

- (BOOL)normalizeImportedInstanceAtPath:(NSString *)destination
                                  error:(NSError **)error {
    NSString *rootVersions =
        [destination stringByAppendingPathComponent:@"versions"];
    BOOL isDirectory = NO;
    if ([NSFileManager.defaultManager fileExistsAtPath:rootVersions
                                           isDirectory:&isDirectory] &&
        isDirectory) {
        return YES;
    }

    // Archives copied from another launcher commonly contain
    // default/.minecraft/... or Library/Application Support/minecraft/....
    // Find the actual game root by its versions directory and merge that
    // root into this instance, so the original kernel sees its normal layout.
    NSDirectoryEnumerator *enumerator =
        [NSFileManager.defaultManager enumeratorAtPath:destination];
    NSString *actualRoot = nil;
    for (NSString *relative in enumerator) {
        if (![relative.lastPathComponent isEqualToString:@"versions"]) continue;
        NSString *candidate =
            [destination stringByAppendingPathComponent:relative];
        BOOL candidateIsDirectory = NO;
        if ([NSFileManager.defaultManager fileExistsAtPath:candidate
                                               isDirectory:&candidateIsDirectory] &&
            candidateIsDirectory) {
            actualRoot = candidate.stringByDeletingLastPathComponent;
            break;
        }
    }
    if (!actualRoot ||
        [actualRoot isEqualToString:destination]) return YES;
    BOOL merged = [self mergeImportedDirectory:actualRoot
                                  intoDirectory:destination error:error];
    if (merged) {
        [NSFileManager.defaultManager removeItemAtPath:actualRoot error:nil];
    }
    return merged;
}

- (void)actionImportInstanceArchive {
    UIDocumentPickerViewController *picker =
        [[UIDocumentPickerViewController alloc]
            initForOpeningContentTypes:@[UTTypeZIP]
            asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller
didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    NSURL *url = urls.firstObject;
    if (!url) return;

    UIAlertController *loading = [UIAlertController
        alertControllerWithTitle:localize(@"正在导入实例", nil)
        message:localize(@"正在读取并解压 ZIP，请稍候…\n\n", nil)
        preferredStyle:UIAlertControllerStyleAlert];
    UIActivityIndicatorView *spinner = [[UIActivityIndicatorView alloc]
        initWithActivityIndicatorStyle:UIActivityIndicatorViewStyleMedium];
    spinner.translatesAutoresizingMaskIntoConstraints = NO;
    [loading.view addSubview:spinner];
    [NSLayoutConstraint activateConstraints:@[
        [spinner.centerXAnchor
            constraintEqualToAnchor:loading.view.centerXAnchor],
        [spinner.bottomAnchor
            constraintEqualToAnchor:loading.view.bottomAnchor constant:-20]
    ]];
    [spinner startAnimating];

    [self presentViewController:loading animated:YES completion:^{
        dispatch_async(dispatch_get_global_queue(
            QOS_CLASS_USER_INITIATED, 0), ^{
            BOOL securityScoped =
                [url startAccessingSecurityScopedResource];
            __block NSError *error = nil;
            __block NSString *instanceName = nil;
            __block NSString *destination = nil;
            // The archive is inspected before it is unpacked, so the instance
            // receives the Minecraft version and the loader instead of only
            // the files. See PLAN_v1.8.md P3-01 and P3-05.
            PJModpackDescriptor *descriptor =
                [PocketJModpackImporter inspectArchiveAtPath:url.path error:&error];
            NSString *preferredName = descriptor.name.length
                ? descriptor.name
                : url.lastPathComponent.stringByDeletingPathExtension;
            instanceName = [self availableInstanceNameFromPreferredName:preferredName];
            destination = [self.instancesRoot stringByAppendingPathComponent:instanceName];
            if (!descriptor && !error) {
                error = [NSError errorWithDomain:@"InstanceImport"
                    code:1 userInfo:@{NSLocalizedDescriptionKey:
                        localize(@"压缩包为空或格式无效。", nil)}];
            }
            if (!error) {
                [NSFileManager.defaultManager
                    createDirectoryAtPath:destination
              withIntermediateDirectories:YES attributes:nil error:&error];
                if (!error) {
                    // The importer applies the path rules: the common root is
                    // stripped, resource forks are dropped and traversal,
                    // symlinks, encryption and oversized archives are refused.
                    [PocketJModpackImporter extractArchiveAtPath:url.path
                                                      toDirectory:destination
                                                       descriptor:descriptor
                                                            error:&error];
                }
            }
            if (error && destination.length > 0) {
                [NSFileManager.defaultManager
                    removeItemAtPath:destination error:nil];
            } else if (!error) {
                if ([self normalizeImportedInstanceAtPath:destination
                                                    error:&error]) {
                    [PocketJModpackImporter resolveDescriptor:descriptor
                                                   inDirectory:destination];
                    [self repairImportedProfileAtPath:destination
                                         instanceName:instanceName];
                    [self applyImportedDescriptor:descriptor
                                     instancePath:destination
                                     instanceName:instanceName];
                    [self writeImportRecordForDescriptor:descriptor
                                            instancePath:destination
                                                archive:url];
                    NSString *manifestName=[NSFileManager.defaultManager fileExistsAtPath:[destination stringByAppendingPathComponent:@"modrinth.index.json"]] ? @"modrinth.index.json":([NSFileManager.defaultManager fileExistsAtPath:[destination stringByAppendingPathComponent:@"manifest.json"]] ? @"manifest.json":nil);
                    if (manifestName) {
                        NSString *cache=[destination stringByAppendingPathComponent:@".pocketj-cache"];
                        [NSFileManager.defaultManager createDirectoryAtPath:cache withIntermediateDirectories:YES attributes:nil error:&error];
                        if (!error) [NSFileManager.defaultManager copyItemAtURL:url toURL:[NSURL fileURLWithPath:[cache stringByAppendingPathComponent:@"imported.zip"]] error:&error];
                        if (!error) {
                            NSString *profilePath=[destination stringByAppendingPathComponent:@"launcher_profiles.json"];
                            NSMutableDictionary *database=parseJSONFromFile(profilePath);
                            NSMutableDictionary *profile=database[@"profiles"][database[@"selectedProfile"]];
                            profile[@"gameDir"]=@"."; profile[@"pocketjPendingModpack"]=@{@"source":[manifestName isEqual:@"modrinth.index.json"] ? @"local-modrinth":@"local-curseforge",@"package":@".pocketj-cache/imported.zip",@"rootPrefix":descriptor.rootPrefix ?: @""};
                            saveJSONToFile(database,profilePath);
                        }
                    }
                } else {
                    [NSFileManager.defaultManager
                        removeItemAtPath:destination error:nil];
                }
            }

            if (securityScoped) [url stopAccessingSecurityScopedResource];
            if (error && destination.length) [NSFileManager.defaultManager removeItemAtPath:destination error:nil];
            dispatch_async(dispatch_get_main_queue(), ^{
                [loading dismissViewControllerAnimated:YES completion:^{
                    if (error) {
                        showDialog(localize(@"无法导入实例", nil),
                            error.localizedDescription);
                        return;
                    }
                    [self activateInstanceNamed:instanceName];
                    [self reloadInstanceNames];
                    [self.tableView reloadData];
                    showDialog(localize(@"实例已导入", nil), [NSString stringWithFormat:
                        localize(@"已添加实例“%@”。", nil), instanceName]);
                }];
            });
        });
    }];
}

- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];

    // The modern shell has a dedicated Accounts tab. Never reach back into
    // the removed split-view sidebar from here.
    self.navigationItem.rightBarButtonItem = self.createButtonItem;

    [self reloadInstanceNames];
    [PLProfiles updateCurrent];
    [self reconcilePendingLoaderInstallation];
    [self.tableView reloadData];
    [[self launcherNavigationController] reloadProfileList];
}

- (void)reconcilePendingLoaderInstallation {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSString *instance = [defaults stringForKey:@"PocketJPendingLoaderInstance"];
    NSString *profileName = [defaults stringForKey:@"PocketJPendingLoaderProfile"];
    NSString *loader = [defaults stringForKey:@"PocketJPendingLoaderKind"];
    NSString *minecraftVersion =
        [defaults stringForKey:@"PocketJPendingLoaderMinecraftVersion"];
    NSString *loaderVersion =
        [defaults stringForKey:@"PocketJPendingLoaderVersion"];
    if (!instance.length || !profileName.length || !loader.length) return;

    NSString *versionsPath = [[self.instancesRoot
        stringByAppendingPathComponent:instance]
        stringByAppendingPathComponent:@"versions"];
    NSArray<NSString *> *before = [defaults arrayForKey:
        @"PocketJPendingLoaderBeforeVersions"] ?: @[];
    NSSet *beforeSet = [NSSet setWithArray:before];
    NSArray<NSString *> *versions = [NSFileManager.defaultManager
        contentsOfDirectoryAtPath:versionsPath error:nil] ?: @[];
    NSString *installedVersion = nil;
    NSDate *latestDate = NSDate.distantPast;
    for (NSString *candidate in versions) {
        NSString *lower = candidate.lowercaseString;
        if (![lower containsString:loader]) continue;
        NSString *jsonPath = [[versionsPath stringByAppendingPathComponent:candidate]
            stringByAppendingPathComponent:[candidate stringByAppendingPathExtension:@"json"]];
        NSDictionary *metadata = parseJSONFromFile(jsonPath);
        NSString *base = metadata[@"inheritsFrom"];
        BOOL versionMatches = !minecraftVersion.length ||
            [base isEqualToString:minecraftVersion] ||
            [candidate containsString:minecraftVersion];
        if (!versionMatches) continue;
        NSDictionary *attributes = [NSFileManager.defaultManager
            attributesOfItemAtPath:jsonPath error:nil];
        NSDate *date = attributes[NSFileModificationDate] ?: NSDate.distantPast;
        if (![beforeSet containsObject:candidate] ||
            [date compare:latestDate] == NSOrderedDescending) {
            installedVersion = candidate;
            latestDate = date;
        }
    }
    if (!installedVersion.length) return;

    // The version folder appearing is not proof that the installation
    // finished. A Forge install whose processors never ran leaves the game
    // crashing later inside MinecraftLocator.scanMods, so the produced files
    // are checked before the install counts as complete.
    NSString *instanceRoot = [self.instancesRoot stringByAppendingPathComponent:instance];
    NSArray<NSString *> *missing = nil;
    BOOL complete = [PocketJInstanceVerifier verifyLoaderProductsForVersion:installedVersion
                                                             minecraftVersion:minecraftVersion ?: @""
                                                                      loader:loader
                                                               loaderVersion:loaderVersion ?: @""
                                                                gameDirectory:instanceRoot
                                                                     missing:&missing];
    if (!complete) {
        NSLog(@"[Loader Installer] Installation of %@ is incomplete, %lu files are missing.",
            installedVersion, (unsigned long)missing.count);
        for (NSString *path in missing) {
            NSLog(@"[Loader Installer] Missing: %@", path);
        }
        [self activateInstanceNamed:instance];
        [PLProfiles updateCurrent];
        NSMutableDictionary *failedProfile = PLProfiles.current.profiles[profileName];
        if ([failedProfile isKindOfClass:NSMutableDictionary.class]) {
            failedProfile[@"pocketjLoaderInstallPending"] = @YES;
            [PLProfiles.current save];
        }
        for (NSString *key in @[@"PocketJPendingLoaderInstance",
                                @"PocketJPendingLoaderProfile",
                                @"PocketJPendingLoaderKind",
                                @"PocketJPendingLoaderMinecraftVersion",
                                @"PocketJPendingLoaderVersion",
                                @"PocketJPendingLoaderBeforeVersions"]) {
            [defaults removeObjectForKey:key];
        }
        NSUInteger shown = MIN((NSUInteger)8, missing.count);
        NSString *detail = shown
            ? [[missing subarrayWithRange:NSMakeRange(0, shown)] componentsJoinedByString:@"\n"]
            : @"";
        showDialog(localize(@"加载器安装未完成", nil),
            [NSString stringWithFormat:localize(@"安装缺少以下文件，请重新安装：\n%@", nil), detail]);
        return;
    }

    [self activateInstanceNamed:instance];
    [PLProfiles updateCurrent];
    NSMutableDictionary *profile = PLProfiles.current.profiles[profileName];
    if ([profile isKindOfClass:NSMutableDictionary.class]) {
        profile[@"lastVersionId"] = installedVersion;
        profile[@"pocketjLoader"] = loader;
        profile[@"pocketjMinecraftVersion"] = minecraftVersion ?: @"";
        profile[@"pocketjLoaderVersion"] = loaderVersion ?: @"";
        profile[@"pocketjLoaderInstallPending"] = @NO;
        profile[@"pocketjResourcesVerified"] = @NO;
        PLProfiles.current.profileDict[@"selectedProfile"] = profileName;
        [PLProfiles.current save];
    }
    for (NSString *key in @[@"PocketJPendingLoaderInstance",
                            @"PocketJPendingLoaderProfile",
                            @"PocketJPendingLoaderKind",
                            @"PocketJPendingLoaderMinecraftVersion",
                            @"PocketJPendingLoaderVersion",
                            @"PocketJPendingLoaderBeforeVersions"]) {
        [defaults removeObjectForKey:key];
    }
    // The components of the instance changed, so its Prism metadata has to
    // follow.
    [PocketJInstanceLayout writeMetadataInInstance:[self.instancesRoot stringByAppendingPathComponent:instance]
                                              name:instance
                                  minecraftVersion:minecraftVersion ?: @""
                                           loader:loader
                                    loaderVersion:loaderVersion ?: @""
                                            error:nil];
    showDialog(localize(@"加载器安装完成", nil),
        [NSString stringWithFormat:localize(@"已为实例写入 %@。", nil),
            installedVersion]);
}

- (NSString *)instancesRoot {
    return [NSString stringWithFormat:@"%s/instances", PocketJGetEnv("POCKETJ_HOME")];
}

- (void)reloadInstanceNames {
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    NSArray<NSString *> *files =
        [NSFileManager.defaultManager contentsOfDirectoryAtPath:self.instancesRoot
                                                           error:nil];
    for (NSString *file in files) {
        BOOL isDirectory = NO;
        NSString *path = [self.instancesRoot stringByAppendingPathComponent:file];
        if ([NSFileManager.defaultManager fileExistsAtPath:path
                                               isDirectory:&isDirectory] &&
            isDirectory) {
            [names addObject:file];
        }
    }
    [names sortUsingSelector:@selector(localizedStandardCompare:)];
    if ([names containsObject:@"default"]) {
        [names removeObject:@"default"];
        [names insertObject:@"default" atIndex:0];
    }
    self.instanceNames = names;
}

- (void)activateInstanceNamed:(NSString *)name {
    LauncherNavigationController *launcher =
        [self launcherNavigationController];
    if (launcher.hasActiveLaunchTask) {
        [launcher cancelCurrentLaunchTask];
    }
    setPrefObject(@"general.game_directory", name);
    NSString *instancePath =
        [self.instancesRoot stringByAppendingPathComponent:name];
    NSError *normalizationError = nil;
    if ([self normalizeImportedInstanceAtPath:instancePath
                                        error:&normalizationError]) {
        [self repairImportedProfileAtPath:instancePath
                             instanceName:name];
    } else {
        NSLog(@"[InstanceImport] Unable to normalize %@: %@",
              name, normalizationError.localizedDescription);
    }
    NSString *gamePath = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
    [NSFileManager.defaultManager removeItemAtPath:gamePath error:nil];
    [NSFileManager.defaultManager createSymbolicLinkAtPath:gamePath
                                      withDestinationPath:instancePath
                                                    error:nil];
    [NSFileManager.defaultManager changeCurrentDirectoryPath:gamePath];
    toggleIsolatedPref(NO);
    [PLProfiles updateCurrent];
    [launcher reloadProfileList];
}

- (void)chooseDirectoryForNewInstance:(NSString *)suggestedName
                           completion:(dispatch_block_t)completion {
    UIAlertController *choice = [UIAlertController
        alertControllerWithTitle:localize(@"选择游戏目录", nil)
        message:localize(@"新建独立目录可以避免存档、模组、资源包和配置互相混用。", nil)
        preferredStyle:UIAlertControllerStyleActionSheet];
    choice.popoverPresentationController.barButtonItem = self.createButtonItem;

    [choice addAction:[UIAlertAction actionWithTitle:localize(@"创建新的独立目录", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            UIAlertController *prompt = [UIAlertController
                alertControllerWithTitle:localize(@"新建实例", nil)
                message:localize(@"请输入实例文件夹名称", nil)
                preferredStyle:UIAlertControllerStyleAlert];
            [prompt addTextFieldWithConfigurationHandler:^(UITextField *field) {
                field.text = suggestedName;
                field.placeholder = localize(@"实例名称", nil);
                field.clearButtonMode = UITextFieldViewModeWhileEditing;
            }];
            [prompt addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                style:UIAlertActionStyleCancel handler:nil]];
            [prompt addAction:[UIAlertAction actionWithTitle:localize(@"创建", nil)
                style:UIAlertActionStyleDefault handler:^(UIAlertAction *create) {
                    NSString *name =
                        [prompt.textFields.firstObject.text
                            stringByTrimmingCharactersInSet:
                                NSCharacterSet.whitespaceAndNewlineCharacterSet];
                    if (name.length == 0 ||
                        [name isEqualToString:@"."] ||
                        [name isEqualToString:@".."] ||
                        [name containsString:@"/"]) {
                        showDialog(localize(@"实例名称无效", nil),
                            localize(@"实例名称不能为空，也不能包含斜杠。", nil));
                        return;
                    }
                    NSString *path =
                        [self.instancesRoot stringByAppendingPathComponent:name];
                    if ([NSFileManager.defaultManager fileExistsAtPath:path]) {
                        showDialog(localize(@"实例已存在", nil),
                            localize(@"请选择“使用已有目录”，或者输入其他名称。", nil));
                        return;
                    }
                    NSError *error = nil;
                    [NSFileManager.defaultManager createDirectoryAtPath:path
                                            withIntermediateDirectories:YES
                                                             attributes:nil
                                                                  error:&error];
                    if (error) {
                        showDialog(localize(@"无法创建实例", nil), error.localizedDescription);
                        return;
                    }
                    [self activateInstanceNamed:name];
                    [self reloadInstanceNames];
                    [self.tableView reloadData];
                    completion();
                }]];
            [self presentViewController:prompt animated:YES completion:nil];
        }]];

    [choice addAction:[UIAlertAction actionWithTitle:localize(@"使用已有目录", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self reloadInstanceNames];
            UIAlertController *existing = [UIAlertController
                alertControllerWithTitle:localize(@"选择已有游戏目录", nil)
                message:nil
                preferredStyle:UIAlertControllerStyleActionSheet];
            existing.popoverPresentationController.barButtonItem =
                self.createButtonItem;
            for (NSString *name in self.instanceNames) {
                [existing addAction:[UIAlertAction actionWithTitle:name
                    style:UIAlertActionStyleDefault
                    handler:^(UIAlertAction *select) {
                        [self activateInstanceNamed:name];
                        completion();
                    }]];
            }
            [existing addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                style:UIAlertActionStyleCancel handler:nil]];
            [self presentViewController:existing animated:YES completion:nil];
        }]];
    [choice addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
        style:UIAlertActionStyleCancel handler:nil]];
    [self presentViewController:choice animated:YES completion:nil];
}

- (void)actionCreateUnifiedInstance {
    NSString *name = [self availableInstanceNameFromPreferredName:
        localize(@"新实例", nil)];
    NSString *path = [self.instancesRoot stringByAppendingPathComponent:name];
    NSError *error = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:path
        withIntermediateDirectories:YES attributes:nil error:&error]) {
        showDialog(localize(@"无法创建实例", nil), error.localizedDescription);
        return;
    }
    self.previousInstanceName = getPrefObject(@"general.game_directory");
    self.pendingNewInstanceName = name;
    [self activateInstanceNamed:name];
    [self reloadInstanceNames];
    [self.tableView reloadData];
    [self actionEditProfile:@{
        @"name": name,
        @"lastVersionId": @"latest-release",
        @"pocketjLoader": @"vanilla",
    }];
}

- (void)actionCreateFabricProfile {
    FabricInstallViewController *vc = [FabricInstallViewController new];
    [self presentNavigatedViewController:vc];
}

- (void)actionCreateForgeProfile {
    ForgeInstallViewController *vc = [ForgeInstallViewController new];
    [self presentNavigatedViewController:vc];
}

- (void)actionCreateModpackProfile {
    ModpackInstallViewController *vc = [ModpackInstallViewController new];
    [self presentNavigatedViewController:vc];
}

- (void)actionCreateFromInstalledCore {
    PJInstanceManager *manager = [PJInstanceManager defaultManager];
    NSArray<PJInstalledCoreInfo *> *cores = [manager availableInstalledCores];
    if (!cores.count) {
        showDialog(localize(@"暂无已安装核心", nil),
                   localize(@"当前还没有可复用的已安装 Minecraft 核心，请先新建实例下载一个游戏版本。", nil));
        return;
    }

    UIAlertController *coreSheet = [UIAlertController
        alertControllerWithTitle:localize(@"使用已安装核心", nil)
        message:localize(@"选择已安装的游戏核心，无需重新下载客户端与共享资源。", nil)
        preferredStyle:UIAlertControllerStyleActionSheet];
    coreSheet.popoverPresentationController.barButtonItem = self.createButtonItem;

    for (PJInstalledCoreInfo *core in cores) {
        NSString *title = [NSString stringWithFormat:localize(@"Minecraft %@ · 已安装 · 无需重新下载", nil),
                           core.minecraftVersion];
        [coreSheet addAction:[UIAlertAction actionWithTitle:title
                                                      style:UIAlertActionStyleDefault
                                                    handler:^(UIAlertAction *action) {
            [self chooseLoaderForInstalledCore:core];
        }]];
    }
    [coreSheet addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                                                  style:UIAlertActionStyleCancel
                                                handler:nil]];
    [self presentViewController:coreSheet animated:YES completion:nil];
}

- (void)chooseLoaderForInstalledCore:(PJInstalledCoreInfo *)core {
    UIAlertController *loaderSheet = [UIAlertController
        alertControllerWithTitle:[NSString stringWithFormat:@"Minecraft %@", core.minecraftVersion]
        message:localize(@"仅显示此 Minecraft 版本支持的加载器。", nil)
        preferredStyle:UIAlertControllerStyleActionSheet];
    loaderSheet.popoverPresentationController.barButtonItem = self.createButtonItem;

    for (NSString *loader in core.supportedLoaders) {
        NSString *display = [PJComponentResolver displayNameForLoader:loader];
        [loaderSheet addAction:[UIAlertAction actionWithTitle:display
                                                        style:UIAlertActionStyleDefault
                                                      handler:^(UIAlertAction *action) {
            [self promptNewInstanceForCore:core.minecraftVersion loader:loader];
        }]];
    }
    [loaderSheet addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                                                    style:UIAlertActionStyleCancel
                                                  handler:nil]];
    [self presentViewController:loaderSheet animated:YES completion:nil];
}

- (void)promptNewInstanceForCore:(NSString *)minecraftVersion loader:(NSString *)loader {
    PJInstanceManager *manager = [PJInstanceManager defaultManager];
    NSString *loaderDisplay = [PJComponentResolver displayNameForLoader:loader];
    NSString *preferred = [NSString stringWithFormat:@"%@ %@", minecraftVersion, loaderDisplay];
    NSString *suggested = [manager availableInstanceNameFromPreferredName:preferred];

    UIAlertController *prompt = [UIAlertController
        alertControllerWithTitle:localize(@"从现有核心创建实例", nil)
        message:[NSString stringWithFormat:localize(@"Minecraft %@（%@）· 复用共享核心，无需重复下载。", nil),
                 minecraftVersion, loaderDisplay]
        preferredStyle:UIAlertControllerStyleAlert];
    [prompt addTextFieldWithConfigurationHandler:^(UITextField *field) {
        field.text = suggested;
        field.placeholder = localize(@"实例名称", nil);
        field.clearButtonMode = UITextFieldViewModeWhileEditing;
    }];
    if (![loader isEqualToString:@"vanilla"]) {
        [prompt addTextFieldWithConfigurationHandler:^(UITextField *field) {
            field.placeholder = localize(@"可选：指定加载器版本号（留空稍后选择）", nil);
            field.autocapitalizationType = UITextAutocapitalizationTypeNone;
            field.autocorrectionType = UITextAutocorrectionTypeNo;
        }];
    }
    [prompt addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                                               style:UIAlertActionStyleCancel
                                             handler:nil]];
    [prompt addAction:[UIAlertAction actionWithTitle:localize(@"创建", nil)
                                               style:UIAlertActionStyleDefault
                                             handler:^(UIAlertAction *action) {
        NSString *name = [prompt.textFields.firstObject.text
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        NSString *loaderVersion = prompt.textFields.count > 1
            ? [prompt.textFields[1].text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            : @"";
        NSError *error = nil;
        BOOL reused = NO;
        PJInstanceSnapshot *created = [manager createInstanceNamed:name
                                                 fromInstalledCore:minecraftVersion
                                                            loader:loader
                                                     loaderVersion:loaderVersion
                                                        reusedCore:&reused
                                                             error:&error];
        if (!created || error) {
            showDialog(localize(@"无法创建实例", nil), error.localizedDescription);
            return;
        }
        [self activateInstanceNamed:created.instanceName];
        [self reloadInstanceNames];
        [self.tableView reloadData];
        [NSNotificationCenter.defaultCenter
            postNotificationName:@"LauncherProfilesDidChangeNotification"
                          object:nil];
    }]];
    [self presentViewController:prompt animated:YES completion:nil];
}

- (void)actionCopyExistingInstance {
    [self reloadInstanceNames];
    if (!self.instanceNames.count) {
        showDialog(localize(@"暂无可复制的实例", nil),
                   localize(@"请先创建或导入至少一个实例。", nil));
        return;
    }
    if (self.instanceNames.count == 1) {
        [self presentCopySheetForInstanceNamed:self.instanceNames.firstObject];
        return;
    }
    UIAlertController *sheet = [UIAlertController
        alertControllerWithTitle:localize(@"选择要复制的实例", nil)
        message:nil
        preferredStyle:UIAlertControllerStyleActionSheet];
    sheet.popoverPresentationController.barButtonItem = self.createButtonItem;
    for (NSString *name in self.instanceNames) {
        [sheet addAction:[UIAlertAction actionWithTitle:name
                                                  style:UIAlertActionStyleDefault
                                                handler:^(UIAlertAction *action) {
            [self presentCopySheetForInstanceNamed:name];
        }]];
    }
    [sheet addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
                                              style:UIAlertActionStyleCancel
                                            handler:nil]];
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentCopySheetForInstanceNamed:(NSString *)name {
    PJInstanceManager *manager = [PJInstanceManager defaultManager];
    PJInstanceSnapshot *snapshot = [manager captureSnapshotForInstanceNamed:name];
    if (!snapshot) {
        showDialog(localize(@"无法读取实例", nil), localize(@"未找到源实例目录。", nil));
        return;
    }
    PJInstanceCopyViewController *vc = [[PJInstanceCopyViewController alloc]
        initWithSourceSnapshot:snapshot instanceManager:manager];
    __weak typeof(self) weakSelf = self;
    vc.didFinishCopying = ^(NSString *createdName) {
        [weakSelf reloadInstanceNames];
        [weakSelf.tableView reloadData];
        [NSNotificationCenter.defaultCenter
            postNotificationName:@"LauncherProfilesDidChangeNotification"
                          object:nil];
        showDialog(localize(@"实例已复制", nil),
                   [NSString stringWithFormat:localize(@"已创建副本“%@”，共享核心未重复下载。", nil), createdName]);
    };
    [self presentNavigatedViewController:vc];
}

- (void)presentVariantsForInstanceNamed:(NSString *)name {
    NSString *path = [self.instancesRoot stringByAppendingPathComponent:name];
    PJInstanceVariantsViewController *vc = [[PJInstanceVariantsViewController alloc]
        initWithInstanceName:name instancePath:path];
    __weak typeof(self) weakSelf = self;
    vc.didChangeActiveVariant = ^{
        [weakSelf reloadInstanceNames];
        [weakSelf.tableView reloadData];
    };
    [self.navigationController pushViewController:vc animated:YES];
}

- (void)actionEditProfile:(NSDictionary *)profile {
    LauncherProfileEditorViewController *vc = [LauncherProfileEditorViewController new];
    vc.instanceName = getPrefObject(@"general.game_directory") ?: @"default";
    NSMutableDictionary *editableProfile =
        [profile isKindOfClass:NSDictionary.class]
            ? profile.mutableCopy : [NSMutableDictionary dictionary];
    if (![editableProfile[@"name"] isKindOfClass:NSString.class] ||
        [editableProfile[@"name"] length] == 0) {
        editableProfile[@"name"] = vc.instanceName;
    }
    vc.profile = editableProfile;
    BOOL creating = [vc.instanceName isEqualToString:self.pendingNewInstanceName];
    vc.creatingNewInstance = creating;
    __weak typeof(self) weakSelf = self;
    if (creating) {
        vc.cancelCreation = ^{
            NSString *temporaryName = weakSelf.pendingNewInstanceName;
            if (temporaryName.length) {
                [NSFileManager.defaultManager removeItemAtPath:
                    [weakSelf.instancesRoot stringByAppendingPathComponent:temporaryName]
                    error:nil];
            }
            NSString *previous = weakSelf.previousInstanceName;
            weakSelf.pendingNewInstanceName = nil;
            weakSelf.previousInstanceName = nil;
            [weakSelf reloadInstanceNames];
            if (previous.length &&
                [NSFileManager.defaultManager fileExistsAtPath:
                    [weakSelf.instancesRoot stringByAppendingPathComponent:previous]]) {
                [weakSelf activateInstanceNamed:previous];
            } else {
                // Cancelling the very first instance must not leave the
                // launcher pointing at the temporary directory we removed.
                setPrefObject(@"general.game_directory", @"");
                NSString *gamePath = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
                [NSFileManager.defaultManager removeItemAtPath:gamePath error:nil];
            }
            [weakSelf.tableView reloadData];
        };
        vc.creationDidFinish = ^{
            weakSelf.pendingNewInstanceName = nil;
            weakSelf.previousInstanceName = nil;
            [weakSelf reloadInstanceNames];
            [weakSelf.tableView reloadData];
        };
    }
    vc.renameInstance = ^BOOL(NSString *oldName, NSString *newName,
                              NSString **errorMessage) {
        NSString *oldPath =
            [weakSelf.instancesRoot stringByAppendingPathComponent:oldName];
        NSString *newPath =
            [weakSelf.instancesRoot stringByAppendingPathComponent:newName];
        if ([NSFileManager.defaultManager fileExistsAtPath:newPath]) {
            if (errorMessage) *errorMessage = localize(@"已重名，请换个名字。", nil);
            return NO;
        }
        NSError *error = nil;
        if (![NSFileManager.defaultManager moveItemAtPath:oldPath
                                                   toPath:newPath
                                                    error:&error]) {
            if (errorMessage) *errorMessage = error.localizedDescription;
            return NO;
        }
        [weakSelf activateInstanceNamed:newName];
        [weakSelf reloadInstanceNames];
        [weakSelf.tableView reloadData];
        return YES;
    };
    [self presentNavigatedViewController:vc];
}

- (void)presentNavigatedViewController:(UIViewController *)vc {
    UINavigationController *nav = [[UINavigationController alloc] initWithRootViewController:vc];
    //nav.navigationBar.prefersLargeTitles = YES;
    [self presentViewController:nav animated:YES completion:nil];
}

#pragma mark Table view

- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView {
    return 1;
}

- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return localize(@"实例", nil);
}

- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return self.instanceNames.count;
}

- (NSString *)loaderNameForVersion:(NSString *)version {
    NSString *lower = version.lowercaseString ?: @"";
    if ([lower containsString:@"neoforge"]) return @"NeoForge";
    if ([lower containsString:@"fabric"]) return @"Fabric";
    if ([lower containsString:@"quilt"]) return @"Quilt";
    if ([lower containsString:@"forge"]) return @"Forge";
    return @"Vanilla";
}

- (NSString *)loaderNameForProfile:(NSDictionary *)profile {
    NSString *loader = [profile[@"pocketjLoader"] lowercaseString];
    NSDictionary *names = @{@"vanilla": @"Vanilla", @"fabric": @"Fabric",
        @"forge": @"Forge", @"neoforge": @"NeoForge", @"quilt": @"Quilt"};
    return names[loader] ?: [self loaderNameForVersion:profile[@"lastVersionId"]];
}

- (void)setupInstanceCell:(UITableViewCell *) cell atRow:(NSInteger)row {
    cell.userInteractionEnabled = !getenv("DEMO_LOCK");
    NSString *name = self.instanceNames[row];
    NSString *profilesPath = [[self.instancesRoot
        stringByAppendingPathComponent:name]
        stringByAppendingPathComponent:@"launcher_profiles.json"];
    NSDictionary *profiles = parseJSONFromFile(profilesPath);
    if (![profiles isKindOfClass:NSDictionary.class]) profiles = nil;
    NSString *selectedName =
        [profiles[@"selectedProfile"] isKindOfClass:NSString.class]
            ? profiles[@"selectedProfile"] : nil;
    NSDictionary *profile =
        [profiles[@"profiles"] isKindOfClass:NSDictionary.class]
            ? profiles[@"profiles"][selectedName] : nil;
    if (![profile isKindOfClass:NSDictionary.class]) profile = nil;
    NSString *version = profile[@"pocketjMinecraftVersion"] ?: profile[@"lastVersionId"];
    BOOL current =
        [name isEqualToString:getPrefObject(@"general.game_directory")];

    NSString *instancePath = [self.instancesRoot stringByAppendingPathComponent:name];
    NSArray<PJRuntimeVariant *> *variants = [[PJInstanceManager defaultManager] variantsForInstanceAtPath:instancePath];
    cell.imageView.image = [UIImage pj_symbolNamed:
        current ? @"folder.fill" : @"folder"];
    cell.textLabel.text = name;
    if (version.length) {
        NSString *baseDetail = [NSString stringWithFormat:@"%@ · %@",
            [self loaderNameForProfile:profile], version];
        cell.detailTextLabel.text = variants.count > 1
            ? [NSString stringWithFormat:localize(@"%@ · %lu 个运行配置", nil), baseDetail, (unsigned long)variants.count]
            : baseDetail;
    } else {
        cell.detailTextLabel.text = localize(@"尚未配置 Minecraft 版本", nil);
    }
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
}

- (UITableViewCell *)tableView:(nonnull UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)indexPath
{
    NSString *cellID = @"InstanceCell";
    UITableViewCell *cell = [tableView dequeueReusableCellWithIdentifier:cellID];
    if (cell == nil) {
        cell = [[UITableViewCell alloc] initWithStyle:UITableViewCellStyleSubtitle reuseIdentifier:cellID];
        cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
        cell.detailTextLabel.numberOfLines = 0;
        cell.detailTextLabel.lineBreakMode = NSLineBreakByWordWrapping;
    } else {
        cell.imageView.image = nil;
        cell.userInteractionEnabled = YES;
        cell.accessoryView = nil;
    }

    [self setupInstanceCell:cell atRow:indexPath.row];

    cell.textLabel.enabled = cell.detailTextLabel.enabled = cell.userInteractionEnabled;
    [ModernUITheme styleCell:cell destructive:NO];
    return cell;
}

- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)indexPath {
    [tableView deselectRowAtIndexPath:indexPath animated:NO];

    if (indexPath.section != 0 ||
        indexPath.row < 0 ||
        indexPath.row >= self.instanceNames.count) {
        return;
    }
    NSString *name = self.instanceNames[indexPath.row];
    [self activateInstanceNamed:name];
    NSDictionary *profile = PLProfiles.current.selectedProfile;
    UIAlertController *actions = [UIAlertController
        alertControllerWithTitle:name message:nil
        preferredStyle:UIAlertControllerStyleActionSheet];
    [actions addAction:[UIAlertAction actionWithTitle:localize(@"管理模组", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self presentModManagerForInstanceNamed:name];
        }]];
    [actions addAction:[UIAlertAction actionWithTitle:localize(@"切换加载器 / 管理组件", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self presentVariantsForInstanceNamed:name];
        }]];
    [actions addAction:[UIAlertAction actionWithTitle:localize(@"复制实例", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self presentCopySheetForInstanceNamed:name];
        }]];
    [actions addAction:[UIAlertAction actionWithTitle:localize(@"资源与世界存档", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSString *path = [self.instancesRoot stringByAppendingPathComponent:name];
            PJRuntimeVariant *activeVariant = [[PJInstanceManager defaultManager] activeVariantForInstanceAtPath:path];
            NSString *gameDir = activeVariant ? [activeVariant resolvedGameDirectoryInInstancePath:path] : path;
            PocketJResourceLibraryViewController *resources =
                [[PocketJResourceLibraryViewController alloc] initWithInstanceName:name instancePath:gameDir];
            [self.navigationController pushViewController:resources animated:YES];
        }]];
    [actions addAction:[UIAlertAction actionWithTitle:localize(@"编辑实例", nil)
        style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [self actionEditProfile:profile ?: @{@"name": name}];
        }]];
    [actions addAction:[UIAlertAction actionWithTitle:localize(@"导出整合包",nil) style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) { [self exportInstanceNamed:name]; }]];
    [actions addAction:[UIAlertAction actionWithTitle:localize(@"取消", nil)
        style:UIAlertActionStyleCancel handler:nil]];
    UITableViewCell *cell = [tableView cellForRowAtIndexPath:indexPath];
    actions.popoverPresentationController.sourceView = cell;
    actions.popoverPresentationController.sourceRect = cell.bounds;
    [self presentViewController:actions animated:YES completion:nil];
}

#pragma mark Context Menu configuration

- (void)exportInstanceNamed:(NSString *)name {
    if ([SurfaceViewController isRunning]) { showDialog(localize(@"无法导出",nil),localize(@"请先退出游戏，避免导出正在写入的存档。",nil)); return; }
    UIAlertController *menu=[UIAlertController alertControllerWithTitle:localize(@"导出整合包",nil) message:localize(@"仅导出游戏文件与必要清单，不包含账户、配对文件或签名数据。",nil) preferredStyle:UIAlertControllerStyleActionSheet];
    NSArray *formats=@[@"mrpack",@"curseforge",@"multimc",@"zip",@"links"];
    NSArray *titles=@[@"Modrinth (.mrpack)",@"CurseForge (.zip)",@"Prism / MultiMC (.zip)",@"PocketJ (.zip)",localize(@"下载链接清单",nil)];
    for (NSUInteger index=0;index<formats.count;index++) {
        [menu addAction:[UIAlertAction actionWithTitle:titles[index] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            NSString *path=[self.instancesRoot stringByAppendingPathComponent:name];
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
                NSError *error=nil; NSURL *url=[PocketJArchiveService exportInstance:path name:name format:formats[index] error:&error];
                dispatch_async(dispatch_get_main_queue(), ^{
                    if (!url || error) { showDialog(localize(@"导出失败",nil),error.localizedDescription); return; }
                    UIActivityViewController *share=[[UIActivityViewController alloc] initWithActivityItems:@[url] applicationActivities:nil];
                    share.popoverPresentationController.sourceView=self.view; share.popoverPresentationController.sourceRect=CGRectMake(self.view.bounds.size.width/2,80,1,1);
                    share.completionWithItemsHandler=^(UIActivityType type,BOOL completed,NSArray *items,NSError *error) { [NSFileManager.defaultManager removeItemAtPath:url.path.stringByDeletingLastPathComponent error:nil]; };
                    [self presentViewController:share animated:YES completion:nil];
                });
            });
        }]];
    }
    [menu addAction:[UIAlertAction actionWithTitle:localize(@"取消",nil) style:UIAlertActionStyleCancel handler:nil]];
    menu.popoverPresentationController.sourceView=self.view; menu.popoverPresentationController.sourceRect=CGRectMake(self.view.bounds.size.width/2,80,1,1);
    [self presentViewController:menu animated:YES completion:nil];
}

- (void)tableView:(UITableView *)tableView commitEditingStyle:(UITableViewCellEditingStyle)editingStyle forRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (editingStyle != UITableViewCellEditingStyleDelete) return;
    if (indexPath.section != 0 ||
        indexPath.row < 0 ||
        indexPath.row >= self.instanceNames.count) {
        return;
    }

    UITableViewCell *cell = [self.tableView cellForRowAtIndexPath:indexPath];
    NSString *instanceName = self.instanceNames[indexPath.row];
    NSString *deletePath = [self.instancesRoot stringByAppendingPathComponent:instanceName];
    PJInstanceManager *instanceManager = [PJInstanceManager defaultManager];
    PJInstanceDeletionScope *scope = [instanceManager deletionScopeForInstanceAtPath:deletePath];
    NSString *message = scope.humanReadableSummary.length
        ? scope.humanReadableSummary
        : [NSString stringWithFormat:
            localize(@"将永久删除实例“%@”及其中的存档、模组、资源包和游戏配置。共享核心不会被删除。此操作无法撤销。", nil),
            instanceName];
    UIAlertController *confirmAlert = [UIAlertController
        alertControllerWithTitle:localize(@"确认删除实例？", nil)
        message:message
        preferredStyle:UIAlertControllerStyleActionSheet];
    confirmAlert.popoverPresentationController.sourceView = cell;
    confirmAlert.popoverPresentationController.sourceRect = cell.bounds;
    UIAlertAction *ok = [UIAlertAction actionWithTitle:localize(@"删除实例", nil)
        style:UIAlertActionStyleDestructive
        handler:^(UIAlertAction *action) {
        BOOL deletingCurrent = [instanceName isEqualToString:
            getPrefObject(@"general.game_directory")];
        NSString *fallback = nil;
        if (deletingCurrent) {
            for (NSString *candidate in self.instanceNames) {
                if (![candidate isEqualToString:instanceName]) {
                    fallback = candidate;
                    break;
                }
            }
            if (fallback) [self activateInstanceNamed:fallback];
        }
        NSError *error = nil;
        if (![instanceManager deleteInstanceAtPath:deletePath error:&error]) {
            showDialog(localize(@"无法删除实例", nil), error.localizedDescription);
            return;
        }
        if (deletingCurrent && fallback.length == 0) {
            // No placeholder instance: an empty list is a valid state.
            setPrefObject(@"general.game_directory", @"");
            NSString *gamePath = @(PocketJGetEnv("POCKETJ_GAME_DIR"));
            [NSFileManager.defaultManager removeItemAtPath:gamePath error:nil];
        }
        [self reloadInstanceNames];
        [tableView reloadData];
        [NSNotificationCenter.defaultCenter
            postNotificationName:@"LauncherProfilesDidChangeNotification"
                          object:nil];
    }];
    UIAlertAction *cancel = [UIAlertAction actionWithTitle:localize(@"取消", nil)
        style:UIAlertActionStyleCancel handler:nil];
    [confirmAlert addAction:cancel];
    [confirmAlert addAction:ok];
    [self presentViewController:confirmAlert animated:YES completion:nil];
}

- (UITableViewCellEditingStyle)tableView:(UITableView *)tableView editingStyleForRowAtIndexPath:(NSIndexPath *)indexPath
{
    if (indexPath.row >= self.instanceNames.count) {
        return UITableViewCellEditingStyleNone;
    }
    return UITableViewCellEditingStyleDelete;
}

- (BOOL)tableView:(UITableView *)tableView
canEditRowAtIndexPath:(NSIndexPath *)indexPath {
    return indexPath.section == 0 &&
        indexPath.row < self.instanceNames.count;
}

- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView
trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)indexPath {
    if (indexPath.section != 0 ||
        indexPath.row >= self.instanceNames.count) {
        return nil;
    }
    __weak typeof(self) weakSelf = self;
    UIContextualAction *deleteAction = [UIContextualAction
        contextualActionWithStyle:UIContextualActionStyleDestructive
        title:localize(@"删除", nil)
        handler:^(UIContextualAction *action, UIView *sourceView,
                  void (^completionHandler)(BOOL)) {
            [weakSelf tableView:tableView
                commitEditingStyle:UITableViewCellEditingStyleDelete
                 forRowAtIndexPath:indexPath];
            completionHandler(YES);
        }];
    deleteAction.image = [UIImage pj_symbolNamed:@"trash"];
    UISwipeActionsConfiguration *configuration =
        [UISwipeActionsConfiguration
            configurationWithActions:@[deleteAction]];
    // Short swipe keeps the red Delete button; swiping all the way invokes
    // the same action immediately and presents the confirmation sheet.
    configuration.performsFirstActionWithFullSwipe = YES;
    return configuration;
}

- (void)presentModManagerForInstanceNamed:(NSString *)instanceName {
    if (instanceName.length == 0) {
        return;
    }
    NSString *path = [self.instancesRoot
        stringByAppendingPathComponent:instanceName];
    PJRuntimeVariant *activeVariant = [[PJInstanceManager defaultManager] activeVariantForInstanceAtPath:path];
    NSString *targetPath = activeVariant ? [activeVariant resolvedGameDirectoryInInstancePath:path] : path;
    ModManagerViewController *controller = [[ModManagerViewController alloc]
        initWithInstanceName:instanceName instancePath:targetPath];
    [self.navigationController pushViewController:controller animated:YES];
}

- (void)viewDidAppear:(BOOL)animated {
    [super viewDidAppear:animated];
    [ModernUITheme playIconEntranceInTableView:self.tableView];
}

@end
