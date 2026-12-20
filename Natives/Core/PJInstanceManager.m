#include "../PocketJEnvironment.h"
#import "../PocketJSharedResources.h"
#import "PJInstanceManager.h"

static NSString *const PJInstanceManagerErrorDomain = @"PocketJ.InstanceManager";

static NSError *PJInstError(NSInteger code, NSString *message) {
    return [NSError errorWithDomain:PJInstanceManagerErrorDomain
                               code:code
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"实例操作失败。"}];
}

static BOOL PJInstValidName(NSString *name) {
    if (![name isKindOfClass:NSString.class]) return NO;
    NSString *trimmed = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length || [trimmed hasPrefix:@"."] || [trimmed isEqualToString:@".."]) return NO;
    if ([trimmed containsString:@"/"] || [trimmed containsString:@"\\"]) return NO;
    return [trimmed rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

static NSDictionary *PJInstReadJSON(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

static BOOL PJInstWriteJSON(id object, NSString *path, NSError **error) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:object
                                                   options:NSJSONWritingPrettyPrinted
                                                     error:error];
    if (!data) return NO;
    NSString *parent = [path stringByDeletingLastPathComponent];
    if (parent.length &&
        ![NSFileManager.defaultManager createDirectoryAtPath:parent
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:error]) {
        return NO;
    }
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

static unsigned long long PJInstRegularBytesUnderPath(NSString *path, BOOL skipSymlinks) {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSDictionary *rootAttrs = [manager attributesOfItemAtPath:path error:NULL];
    if (!rootAttrs) return 0;
    if (skipSymlinks && [rootAttrs.fileType isEqualToString:NSFileTypeSymbolicLink]) return 0;
    if ([rootAttrs.fileType isEqualToString:NSFileTypeRegular]) return rootAttrs.fileSize;
    if (![rootAttrs.fileType isEqualToString:NSFileTypeDirectory]) return 0;

    unsigned long long total = 0;
    NSDirectoryEnumerator *enumerator = [manager enumeratorAtPath:path];
    for (NSString *rel in enumerator) {
        NSString *full = [path stringByAppendingPathComponent:rel];
        NSDictionary *attrs = [manager attributesOfItemAtPath:full error:NULL];
        if (!attrs) continue;
        if ([attrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
            if (skipSymlinks) [enumerator skipDescendants];
            continue;
        }
        if ([attrs.fileType isEqualToString:NSFileTypeRegular]) {
            total += attrs.fileSize;
        }
    }
    return total;
}

#pragma mark - Models

@interface PJInstalledCoreInfo ()
@property(nonatomic, copy, readwrite) NSString *minecraftVersion;
@property(nonatomic, copy, readwrite) NSString *sourcePath;
@property(nonatomic, readwrite) BOOL isShared;
@property(nonatomic, copy, readwrite) NSArray<NSString *> *supportedLoaders;
@property(nonatomic, copy, readwrite) NSArray<NSString *> *installedLoaders;
@property(nonatomic, readwrite) unsigned long long coreSizeBytes;
@end

@implementation PJInstalledCoreInfo
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

@implementation PJInstanceCopyOptions

+ (instancetype)quickCopyOptions {
    PJInstanceCopyOptions *opt = [PJInstanceCopyOptions new];
    opt.mode = PJInstanceCopyModeQuick;
    opt.includeMods = NO;
    opt.includeConfig = YES;
    opt.includeResourcePacks = NO;
    opt.includeShaderPacks = NO;
    opt.includeSaves = NO;
    opt.includeServers = NO;
    opt.includeScreenshots = NO;
    opt.includeControls = YES;
    opt.includeVariants = NO;
    return opt;
}

+ (instancetype)fullCopyOptions {
    PJInstanceCopyOptions *opt = [PJInstanceCopyOptions new];
    opt.mode = PJInstanceCopyModeFull;
    opt.includeMods = YES;
    opt.includeConfig = YES;
    opt.includeResourcePacks = YES;
    opt.includeShaderPacks = YES;
    opt.includeSaves = YES;
    opt.includeServers = YES;
    opt.includeScreenshots = YES;
    opt.includeControls = YES;
    opt.includeVariants = YES;
    return opt;
}

- (id)copyWithZone:(NSZone *)zone {
    PJInstanceCopyOptions *copy = [PJInstanceCopyOptions new];
    copy.mode = self.mode;
    copy.includeMods = self.includeMods;
    copy.includeConfig = self.includeConfig;
    copy.includeResourcePacks = self.includeResourcePacks;
    copy.includeShaderPacks = self.includeShaderPacks;
    copy.includeSaves = self.includeSaves;
    copy.includeServers = self.includeServers;
    copy.includeScreenshots = self.includeScreenshots;
    copy.includeControls = self.includeControls;
    copy.includeVariants = self.includeVariants;
    return copy;
}

@end

@interface PJInstanceDeletionScope ()
@property(nonatomic, copy, readwrite) NSString *instanceName;
@property(nonatomic, copy, readwrite) NSString *instancePath;
@property(nonatomic, readwrite) unsigned long long instanceSizeBytes;
@property(nonatomic, readwrite) NSUInteger savesCount;
@property(nonatomic, readwrite) NSUInteger modsCount;
@property(nonatomic, readwrite) NSUInteger variantsCount;
@property(nonatomic, readwrite) BOOL sharedCoresPreserved;
@property(nonatomic, copy, readwrite) NSArray<NSString *> *preservedSharedVersions;
@property(nonatomic, copy, readwrite) NSString *humanReadableSummary;
@end

@implementation PJInstanceDeletionScope
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

#pragma mark - PJInstanceManager

@implementation PJInstanceManager

+ (nullable instancetype)defaultManager {
    const char *home = PocketJGetEnv("POCKETJ_HOME");
    if (!home || !home[0]) return nil;
    return [[self alloc] initWithHomeRoot:@(home)];
}

- (nullable instancetype)initWithHomeRoot:(NSString *)homeRoot {
    if (!homeRoot.length) return nil;
    self = [super init];
    if (self) {
        _homeRoot = homeRoot.stringByStandardizingPath.copy;
        _instancesRoot = [_homeRoot stringByAppendingPathComponent:@"instances"];
        _resourceStore = [[PJResourceStore alloc] initWithHomeRoot:_homeRoot];
    }
    return self;
}

#pragma mark - Discovery & Identity

- (NSArray<NSString *> *)instanceNames {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:self.instancesRoot error:NULL] ?: @[];
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSString *entry in entries) {
        if ([entry hasPrefix:@"."]) continue;
        BOOL isDir = NO;
        NSString *path = [self.instancesRoot stringByAppendingPathComponent:entry];
        if ([manager fileExistsAtPath:path isDirectory:&isDir] && isDir) {
            [names addObject:entry];
        }
    }
    [names sortUsingSelector:@selector(localizedStandardCompare:)];
    if ([names containsObject:@"default"]) {
        [names removeObject:@"default"];
        [names insertObject:@"default" atIndex:0];
    }
    return names.copy;
}

- (nullable NSString *)instancePathForName:(NSString *)name {
    if (!PJInstValidName(name)) return nil;
    return [self.instancesRoot stringByAppendingPathComponent:name];
}

- (NSString *)availableInstanceNameFromPreferredName:(NSString *)preferredName {
    NSString *base = [preferredName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!base.length || [base hasPrefix:@"."] || [base isEqualToString:@".."]) {
        base = @"新实例";
    }
    base = [[base stringByReplacingOccurrencesOfString:@"/" withString:@"-"]
        stringByReplacingOccurrencesOfString:@"\\" withString:@"-"];
    NSString *candidate = base;
    NSInteger suffix = 2;
    while ([NSFileManager.defaultManager fileExistsAtPath:[self.instancesRoot stringByAppendingPathComponent:candidate]]) {
        candidate = [NSString stringWithFormat:@"%@ %ld", base, (long)suffix++];
    }
    return candidate;
}

- (nullable PJInstanceSnapshot *)captureSnapshotForInstanceNamed:(NSString *)name {
    return [PJInstanceSnapshot snapshotForInstanceNamed:name instancesRoot:self.instancesRoot];
}

- (nullable PJInstanceSnapshot *)captureSnapshotForInstanceAtPath:(NSString *)instancePath {
    return [PJInstanceSnapshot snapshotForInstanceAtPath:instancePath name:instancePath.lastPathComponent];
}

- (void)backupOriginalLauncherProfilesIfNeededAtPath:(NSString *)instancePath {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *profilesPath = [instancePath stringByAppendingPathComponent:@"launcher_profiles.json"];
    if (![manager fileExistsAtPath:profilesPath]) return;
    NSString *backupPath = [[instancePath stringByAppendingPathComponent:@".pocketj/backups"]
        stringByAppendingPathComponent:@"launcher_profiles.original.json"];
    if ([manager fileExistsAtPath:backupPath]) return;
    [PocketJSharedResources cloneOrCopyItemAtPath:profilesPath toPath:backupPath error:NULL];
}

- (nullable NSString *)ensureInstanceIdentityAtPath:(NSString *)instancePath error:(NSError **)error {
    if (!instancePath.length) {
        if (error) *error = PJInstError(1, @"实例路径无效。");
        return nil;
    }
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtPath:instancePath withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    NSString *instanceMetaPath = [instancePath stringByAppendingPathComponent:@"instance.json"];
    NSMutableDictionary *meta = [PJInstReadJSON(instanceMetaPath) mutableCopy] ?: [NSMutableDictionary dictionary];
    NSString *uuid = [meta[@"instanceUUID"] isKindOfClass:NSString.class] ? meta[@"instanceUUID"] : nil;
    NSString *legacyIDPath = [instancePath stringByAppendingPathComponent:@".pocketj-instance-id"];
    if (!uuid.length) {
        NSString *legacy = [NSString stringWithContentsOfFile:legacyIDPath encoding:NSUTF8StringEncoding error:NULL];
        uuid = [legacy stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    if (!uuid.length) {
        uuid = NSUUID.UUID.UUIDString;
    }

    [self backupOriginalLauncherProfilesIfNeededAtPath:instancePath];
    [uuid writeToFile:legacyIDPath atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    if (![meta[@"instanceUUID"] isEqualToString:uuid]) {
        meta[@"schemaVersion"] = @1;
        meta[@"instanceUUID"] = uuid;
        if (![meta[@"name"] length]) meta[@"name"] = instancePath.lastPathComponent;
        if (!meta[@"createdAt"]) meta[@"createdAt"] = @([[NSDate date] timeIntervalSince1970]);
        meta[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
        if (!PJInstWriteJSON(meta, instanceMetaPath, error)) {
            return nil;
        }
    }
    return uuid;
}

#pragma mark - Metadata Helpers

- (BOOL)writePrismAndComponentMetadataAtPath:(NSString *)instancePath
                                        name:(NSString *)name
                            minecraftVersion:(NSString *)minecraftVersion
                                      loader:(NSString *)loader
                               loaderVersion:(NSString *)loaderVersion
                          installedVersionID:(nullable NSString *)installedVersionID
                                       error:(NSError **)error {
    NSMutableArray<NSDictionary *> *components = [NSMutableArray array];
    if (minecraftVersion.length) {
        [components addObject:@{
            @"uid": @"net.minecraft",
            @"kind": @"minecraft",
            @"version": minecraftVersion,
            @"locked": @YES,
        }];
    }
    NSString *loaderUID = [PJComponentResolver componentUIDForLoader:loader];
    if (loaderUID.length && loaderVersion.length) {
        NSMutableDictionary *loaderComp = [@{
            @"uid": loaderUID,
            @"kind": loader.lowercaseString,
            @"version": loaderVersion,
            @"locked": @YES,
        } mutableCopy];
        if (installedVersionID.length) loaderComp[@"installedVersionID"] = installedVersionID;
        [components addObject:loaderComp];
    }

    if (![PJComponentResolver validateSinglePrimaryLoaderInComponents:components error:error]) {
        return NO;
    }

    NSDictionary *componentsDoc = @{
        @"formatVersion": @1,
        @"components": components,
        @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
    };
    if (!PJInstWriteJSON(componentsDoc, [instancePath stringByAppendingPathComponent:@"components.json"], error)) {
        return NO;
    }

    // Keep Prism/MultiMC compatible mmc-pack.json and instance.cfg synchronized.
    NSMutableArray *mmcComponents = [NSMutableArray array];
    for (NSDictionary *comp in components) {
        [mmcComponents addObject:@{@"uid": comp[@"uid"], @"version": comp[@"version"]}];
    }
    NSDictionary *mmcPack = @{@"formatVersion": @1, @"components": mmcComponents};
    if (!PJInstWriteJSON(mmcPack, [instancePath stringByAppendingPathComponent:@"mmc-pack.json"], error)) {
        return NO;
    }

    NSString *safeName = [(name ?: instancePath.lastPathComponent)
        stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSString *cfg = [NSString stringWithFormat:@"[General]\nname=%@\nInstanceType=OneSix\n", safeName];
    return [cfg writeToFile:[instancePath stringByAppendingPathComponent:@"instance.cfg"]
                 atomically:YES
                   encoding:NSUTF8StringEncoding
                      error:error];
}

- (void)syncVariantProfileShadowForVariant:(PJRuntimeVariant *)variant
                            inInstancePath:(NSString *)instancePath {
    if ([variant.relativeGameDir isEqualToString:@"."]) return;
    NSString *variantDir = [variant resolvedGameDirectoryInInstancePath:instancePath];
    NSString *profileKey = variant.displayName.length ? variant.displayName : variant.variantID;
    NSMutableDictionary *profile = [@{
        @"name": profileKey,
        @"lastVersionId": variant.versionID.length ? variant.versionID : (variant.minecraftVersion ?: @""),
        @"pocketjMinecraftVersion": variant.minecraftVersion ?: @"",
        @"pocketjLoader": variant.loader ?: @"vanilla",
        @"pocketjLoaderVersion": variant.loaderVersion ?: @"",
        @"pocketjActiveVariant": variant.variantID ?: @"vanilla",
        @"gameDir": @".",
    } mutableCopy];
    if (variant.launchOverrides.count) {
        [profile addEntriesFromDictionary:variant.launchOverrides];
    }
    NSDictionary *db = @{
        @"profiles": @{profileKey: profile},
        @"selectedProfile": profileKey,
    };
    PJInstWriteJSON(db, [variantDir stringByAppendingPathComponent:@"launcher_profiles.json"], NULL);
}

#pragma mark - S4: Create Instance from Existing Installed Core

- (NSArray<PJInstalledCoreInfo *> *)availableInstalledCores {
    NSMutableDictionary<NSString *, PJInstalledCoreInfo *> *byVersion = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableSet<NSString *> *> *loadersByVersion = [NSMutableDictionary dictionary];
    NSFileManager *manager = NSFileManager.defaultManager;

    // 1. Scan shared/versions first.
    for (PJSharedCoreDescriptor *desc in [self.resourceStore installedCores]) {
        PJInstalledCoreInfo *info = [PJInstalledCoreInfo new];
        info.minecraftVersion = desc.minecraftVersion;
        info.sourcePath = desc.versionDirectory;
        info.isShared = YES;
        info.supportedLoaders = [PJComponentResolver supportedLoadersForMinecraftVersion:desc.minecraftVersion];
        info.coreSizeBytes = desc.jarSizeBytes;
        byVersion[desc.minecraftVersion] = info;
        loadersByVersion[desc.minecraftVersion] = [NSMutableSet setWithObject:@"vanilla"];
    }

    // 2. Scan existing instances' versions/ to discover already-installed local cores & loaders.
    for (NSString *instName in [self instanceNames]) {
        NSString *instPath = [self.instancesRoot stringByAppendingPathComponent:instName];
        NSString *versionsDir = [instPath stringByAppendingPathComponent:@"versions"];
        NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:versionsDir error:NULL] ?: @[];
        for (NSString *entry in entries) {
            if ([entry hasPrefix:@"."]) continue;
            NSString *dir = [versionsDir stringByAppendingPathComponent:entry];
            NSString *jsonPath = [dir stringByAppendingPathComponent:[entry stringByAppendingPathExtension:@"json"]];
            NSDictionary *vJson = PJInstReadJSON(jsonPath);
            if (!vJson) continue;
            NSString *inherits = [vJson[@"inheritsFrom"] isKindOfClass:NSString.class] ? vJson[@"inheritsFrom"] : @"";
            if (inherits.length) {
                NSString *lower = entry.lowercaseString;
                NSString *loaderKind = [lower containsString:@"neoforge"] ? @"neoforge"
                    : ([lower containsString:@"fabric"] ? @"fabric"
                       : ([lower containsString:@"quilt"] ? @"quilt"
                          : ([lower containsString:@"forge"] ? @"forge" : nil)));
                if (loaderKind) {
                    if (!loadersByVersion[inherits]) loadersByVersion[inherits] = [NSMutableSet setWithObject:@"vanilla"];
                    [loadersByVersion[inherits] addObject:loaderKind];
                }
                continue;
            }
            NSString *jarPath = [dir stringByAppendingPathComponent:[entry stringByAppendingPathExtension:@"jar"]];
            NSDictionary *jarAttrs = [manager attributesOfItemAtPath:jarPath error:NULL];
            if (![jarAttrs.fileType isEqualToString:NSFileTypeRegular] || jarAttrs.fileSize == 0) continue;

            if (!byVersion[entry]) {
                PJInstalledCoreInfo *info = [PJInstalledCoreInfo new];
                info.minecraftVersion = entry;
                info.sourcePath = instPath;
                info.isShared = NO;
                info.supportedLoaders = [PJComponentResolver supportedLoadersForMinecraftVersion:entry];
                info.coreSizeBytes = jarAttrs.fileSize;
                byVersion[entry] = info;
                if (!loadersByVersion[entry]) loadersByVersion[entry] = [NSMutableSet setWithObject:@"vanilla"];
            }
        }
    }

    NSMutableArray<PJInstalledCoreInfo *> *result = [NSMutableArray arrayWithCapacity:byVersion.count];
    NSArray<NSString *> *sortedKeys = [byVersion.allKeys sortedArrayUsingSelector:@selector(localizedStandardCompare:)];
    for (NSString *version in sortedKeys.reverseObjectEnumerator) {
        PJInstalledCoreInfo *info = byVersion[version];
        info.installedLoaders = [[loadersByVersion[version] allObjects] sortedArrayUsingSelector:@selector(compare:)] ?: @[@"vanilla"];
        [result addObject:info];
    }
    return result.copy;
}

- (nullable PJInstanceSnapshot *)createInstanceNamed:(NSString *)name
                                   fromInstalledCore:(NSString *)minecraftVersion
                                              loader:(NSString *)loader
                                       loaderVersion:(nullable NSString *)loaderVersion
                                          reusedCore:(nullable BOOL *)reusedCore
                                               error:(NSError **)error {
    if (reusedCore) *reusedCore = NO;
    NSString *trimmedName = [name stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!PJInstValidName(trimmedName)) {
        if (error) *error = PJInstError(10, @"实例名称无效，不能为空或包含非法路径字符。");
        return nil;
    }
    if (!minecraftVersion.length) {
        if (error) *error = PJInstError(11, @"未指定 Minecraft 核心版本。");
        return nil;
    }
    NSString *normalizedLoader = loader.lowercaseString.length ? loader.lowercaseString : @"vanilla";
    if (![PJComponentResolver isLoader:normalizedLoader supportedForMinecraftVersion:minecraftVersion]) {
        if (error) {
            *error = PJInstError(12, [NSString stringWithFormat:@"Minecraft %@ 不支持 %@ 加载器。",
                                      minecraftVersion, [PJComponentResolver displayNameForLoader:normalizedLoader]]);
        }
        return nil;
    }

    NSString *finalPath = [self.instancesRoot stringByAppendingPathComponent:trimmedName];
    NSFileManager *manager = NSFileManager.defaultManager;
    if ([manager fileExistsAtPath:finalPath]) {
        if (error) *error = PJInstError(13, @"已存在同名实例，请更换名称。");
        return nil;
    }

    // Ensure the core exists in shared/versions (promoting from an existing instance if needed).
    if (![self.resourceStore hasInstalledCoreVersion:minecraftVersion]) {
        NSString *donorInstance = nil;
        for (PJInstalledCoreInfo *info in [self availableInstalledCores]) {
            if ([info.minecraftVersion isEqualToString:minecraftVersion] && !info.isShared) {
                donorInstance = info.sourcePath;
                break;
            }
        }
        if (!donorInstance.length) {
            if (error) {
                *error = PJInstError(14, [NSString stringWithFormat:@"未找到已安装的 Minecraft %@ 核心。", minecraftVersion]);
            }
            return nil;
        }
        if (![self.resourceStore registerCoreVersion:minecraftVersion fromInstancePath:donorInstance error:error]) {
            return nil;
        }
    }

    if (![manager createDirectoryAtPath:self.instancesRoot withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    NSString *stagingPath = [self.instancesRoot stringByAppendingPathComponent:
        [NSString stringWithFormat:@".pj-create-%@", NSUUID.UUID.UUIDString]];
    if (![manager createDirectoryAtPath:stagingPath withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    BOOL coreReused = NO;
    if (![self.resourceStore deployCoreVersion:minecraftVersion
                                toInstancePath:stagingPath
                              reusedSharedCore:&coreReused
                                         error:error]) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }

    // Optionally reuse a cached shared loader descriptor if available.
    NSString *resolvedVersionID = minecraftVersion;
    BOOL loaderPending = NO;
    if (![normalizedLoader isEqualToString:@"vanilla"]) {
        NSString *sharedLoaderVersionID = nil;
        BOOL reusedLoader = NO;
        if (loaderVersion.length &&
            [self.resourceStore deploySharedLoader:normalizedLoader
                                     loaderVersion:loaderVersion
                                  minecraftVersion:minecraftVersion
                                    toInstancePath:stagingPath
                                installedVersionID:&sharedLoaderVersionID
                                reusedSharedLoader:&reusedLoader
                                             error:NULL] &&
            sharedLoaderVersionID.length) {
            resolvedVersionID = sharedLoaderVersionID;
            loaderPending = NO;
        } else {
            loaderPending = YES;
        }
    }

    NSString *instanceUUID = NSUUID.UUID.UUIDString;
    PJRuntimeVariant *initialVariant = [PJRuntimeVariant variantWithMinecraftVersion:minecraftVersion
                                                                              loader:normalizedLoader
                                                                       loaderVersion:loaderVersion
                                                                     relativeGameDir:nil];
    initialVariant.versionID = resolvedVersionID;

    // Create isolated variant folders (mods, config, saves).
    NSString *variantDir = [initialVariant resolvedGameDirectoryInInstancePath:stagingPath];
    for (NSString *sub in @[@"mods", @"config", @"saves"]) {
        if (![manager createDirectoryAtPath:[variantDir stringByAppendingPathComponent:sub]
                withIntermediateDirectories:YES
                                 attributes:nil
                                      error:error]) {
            [manager removeItemAtPath:stagingPath error:NULL];
            return nil;
        }
    }
    if (![self prepareSharedResourcesAtInstance:stagingPath variantDir:variantDir error:error]) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }
    initialVariant.sharedSaves = initialVariant.sharedResourcePacks = initialVariant.sharedShaderPacks = YES;
    if (!PJInstWriteJSON([initialVariant dictionaryRepresentation],
                         [variantDir stringByAppendingPathComponent:@"variant.json"], error)) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }
    [self syncVariantProfileShadowForVariant:initialVariant inInstancePath:stagingPath];

    NSDictionary *profile = @{
        @"name": trimmedName,
        @"lastVersionId": resolvedVersionID,
        @"pocketjMinecraftVersion": minecraftVersion,
        @"pocketjLoader": normalizedLoader,
        @"pocketjLoaderVersion": loaderVersion ?: @"",
        @"pocketjLoaderInstallPending": @(loaderPending),
        @"pocketjActiveVariant": initialVariant.variantID,
        @"gameDir": initialVariant.relativeGameDir,
    };
    NSDictionary *profilesDB = @{
        @"pocketjInstanceUUID": instanceUUID,
        @"profiles": @{trimmedName: profile},
        @"selectedProfile": trimmedName,
    };
    if (!PJInstWriteJSON(profilesDB, [stagingPath stringByAppendingPathComponent:@"launcher_profiles.json"], error)) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }

    NSDictionary *instanceMeta = @{
        @"schemaVersion": @1,
        @"instanceUUID": instanceUUID,
        @"name": trimmedName,
        @"minecraftVersion": minecraftVersion,
        @"activeVariantID": initialVariant.variantID,
        @"relativeGameDir": initialVariant.relativeGameDir,
        @"variants": @[[initialVariant dictionaryRepresentation]],
        @"createdAt": @([[NSDate date] timeIntervalSince1970]),
        @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
    };
    if (!PJInstWriteJSON(instanceMeta, [stagingPath stringByAppendingPathComponent:@"instance.json"], error)) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }
    [instanceUUID writeToFile:[stagingPath stringByAppendingPathComponent:@".pocketj-instance-id"]
                   atomically:YES
                     encoding:NSUTF8StringEncoding
                        error:NULL];

    if (![self writePrismAndComponentMetadataAtPath:stagingPath
                                               name:trimmedName
                                   minecraftVersion:minecraftVersion
                                             loader:normalizedLoader
                                      loaderVersion:loaderVersion ?: @""
                                 installedVersionID:resolvedVersionID
                                              error:error]) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }

    // Atomic commit into instancesRoot/<name>.
    if (![manager moveItemAtPath:stagingPath toPath:finalPath error:error]) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }

    if (reusedCore) *reusedCore = coreReused;
    return [self captureSnapshotForInstanceAtPath:finalPath];
}

#pragma mark - S8: Instance Copying (Quick & Full)

- (NSArray<NSString *> *)selectedSubpathsInGameDirectoryForOptions:(PJInstanceCopyOptions *)options {
    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    if (options.mode == PJInstanceCopyModeQuick) {
        // Quick copy: instance/launch config only (never saves, screenshots, logs).
        [paths addObjectsFromArray:@[@"options.txt", @"optionsof.txt", @"optionsshaders.txt"]];
        return paths;
    }
    [paths addObjectsFromArray:@[@"options.txt", @"optionsof.txt", @"optionsshaders.txt"]];
    if (options.includeMods) [paths addObject:@"mods"];
    if (options.includeConfig) {
        [paths addObjectsFromArray:@[@"config", @"defaultconfigs", @"scripts"]];
    }
    if (options.includeResourcePacks) [paths addObject:@"resourcepacks"];
    if (options.includeShaderPacks) [paths addObject:@"shaderpacks"];
    if (options.includeSaves) [paths addObject:@"saves"];
    if (options.includeServers) [paths addObject:@"servers.dat"];
    if (options.includeScreenshots) [paths addObject:@"screenshots"];
    if (options.includeControls) [paths addObject:@"controlmap"];
    return paths;
}

- (unsigned long long)estimateAdditionalDiskBytesForCopyingInstanceAtPath:(NSString *)instancePath
                                                                  options:(PJInstanceCopyOptions *)options {
    if (!instancePath.length || !options) return 0;
    PJInstanceSnapshot *snapshot = [self captureSnapshotForInstanceAtPath:instancePath];
    if (!snapshot) return 0;

    __block unsigned long long bytes = 0;
    // Small metadata files always copied.
    for (NSString *metaFile in @[@"launcher_profiles.json", @"instance.json", @"components.json", @"mmc-pack.json", @"instance.cfg"]) {
        bytes += PJInstRegularBytesUnderPath([snapshot.instancePath stringByAppendingPathComponent:metaFile], YES);
    }

    NSArray<NSString *> *selectedSubpaths = [self selectedSubpathsInGameDirectoryForOptions:options];
    NSMutableSet<NSString *> *countedPaths = [NSMutableSet set];

    void (^countUnderDir)(NSString *) = ^(NSString *dir) {
        for (NSString *sub in selectedSubpaths) {
            NSString *candidate = [[dir stringByAppendingPathComponent:sub] stringByStandardizingPath];
            if ([countedPaths containsObject:candidate]) continue;
            [countedPaths addObject:candidate];
            bytes += PJInstRegularBytesUnderPath(candidate, YES);
        }
    };

    countUnderDir(snapshot.gameDirectory);
    if (![snapshot.gameDirectory isEqualToString:snapshot.instancePath]) {
        countUnderDir(snapshot.instancePath);
    }

    if (options.mode == PJInstanceCopyModeFull && options.includeVariants) {
        NSString *variantsDir = [snapshot.instancePath stringByAppendingPathComponent:@"variants"];
        NSArray<NSString *> *variantFolders = [NSFileManager.defaultManager contentsOfDirectoryAtPath:variantsDir error:NULL] ?: @[];
        for (NSString *vFolder in variantFolders) {
            NSString *vPath = [variantsDir stringByAppendingPathComponent:vFolder];
            bytes += PJInstRegularBytesUnderPath([vPath stringByAppendingPathComponent:@"variant.json"], YES);
            countUnderDir(vPath);
        }
    }
    return bytes;
}

- (BOOL)copyRegularTreeAtPath:(NSString *)src
                       toPath:(NSString *)dst
                        error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSDictionary *attrs = [manager attributesOfItemAtPath:src error:NULL];
    if (!attrs) return YES;
    if ([attrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
        NSString *target = [manager destinationOfSymbolicLinkAtPath:src error:NULL];
        if (!target.length) return YES;
        // Preserve symlinks that point to shared store, skip external mutable links.
        if ([target hasPrefix:self.resourceStore.sharedRoot]) {
            [manager createDirectoryAtPath:[dst stringByDeletingLastPathComponent]
               withIntermediateDirectories:YES attributes:nil error:NULL];
            [manager removeItemAtPath:dst error:NULL];
            return [manager createSymbolicLinkAtPath:dst withDestinationPath:target error:error];
        }
        return YES;
    }
    if ([attrs.fileType isEqualToString:NSFileTypeRegular]) {
        return [PocketJSharedResources cloneOrCopyItemAtPath:src toPath:dst error:error];
    }
    if (![attrs.fileType isEqualToString:NSFileTypeDirectory]) return YES;

    if (![manager createDirectoryAtPath:dst withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    NSArray<NSString *> *items = [manager contentsOfDirectoryAtPath:src error:error];
    if (!items) return NO;
    for (NSString *item in items) {
        NSString *childSrc = [src stringByAppendingPathComponent:item];
        NSString *childDst = [dst stringByAppendingPathComponent:item];
        if (![self copyRegularTreeAtPath:childSrc toPath:childDst error:error]) {
            return NO;
        }
    }
    return YES;
}

- (nullable PJInstanceSnapshot *)copyInstanceAtPath:(NSString *)sourcePath
                                          toNewName:(NSString *)newName
                                            options:(PJInstanceCopyOptions *)options
                                              error:(NSError **)error {
    PJInstanceSnapshot *snapshot = [self captureSnapshotForInstanceAtPath:sourcePath];
    if (!snapshot) {
        if (error) *error = PJInstError(20, @"源实例不存在或无法读取。");
        return nil;
    }
    return [self copyInstanceFromSnapshot:snapshot toNewName:newName options:options error:error];
}

- (nullable PJInstanceSnapshot *)copyInstanceFromSnapshot:(PJInstanceSnapshot *)sourceSnapshot
                                                toNewName:(NSString *)newName
                                                  options:(PJInstanceCopyOptions *)options
                                                    error:(NSError **)error {
    if (!sourceSnapshot) {
        if (error) *error = PJInstError(20, @"源实例快照无效。");
        return nil;
    }
    NSString *trimmedName = [newName stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!PJInstValidName(trimmedName)) {
        if (error) *error = PJInstError(21, @"目标实例名称无效。");
        return nil;
    }
    PJInstanceCopyOptions *effectiveOptions = options ?: [PJInstanceCopyOptions quickCopyOptions];
    NSString *finalPath = [self.instancesRoot stringByAppendingPathComponent:trimmedName];
    NSFileManager *manager = NSFileManager.defaultManager;
    if ([manager fileExistsAtPath:finalPath]) {
        if (error) *error = PJInstError(22, @"已存在同名实例，请更换名称。");
        return nil;
    }

    if (![manager createDirectoryAtPath:self.instancesRoot withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }
    NSString *stagingPath = [self.instancesRoot stringByAppendingPathComponent:
        [NSString stringWithFormat:@".pj-copy-%@", NSUUID.UUID.UUIDString]];
    if (![manager createDirectoryAtPath:stagingPath withIntermediateDirectories:YES attributes:nil error:error]) {
        return nil;
    }

    // 1. Reuse shared libraries/assets/core without re-downloading.
    for (NSString *sharedFolder in @[@"libraries", @"assets"]) {
        NSString *srcLink = [sourceSnapshot.instancePath stringByAppendingPathComponent:sharedFolder];
        NSString *dstLink = [stagingPath stringByAppendingPathComponent:sharedFolder];
        NSString *sharedTarget = [self.resourceStore.sharedRoot stringByAppendingPathComponent:sharedFolder];
        NSString *source = [manager fileExistsAtPath:srcLink] ? srcLink : sharedTarget;
        if (![manager fileExistsAtPath:source]) continue;
        BOOL shared = [source.stringByResolvingSymlinksInPath isEqual:sharedTarget.stringByResolvingSymlinksInPath];
        // Legacy private libraries must not be replaced with an unrelated (possibly empty) store.
        BOOL ok = shared ? [manager createSymbolicLinkAtPath:dstLink
            withDestinationPath:[@"../../shared" stringByAppendingPathComponent:sharedFolder] error:error]
            : [self copyRegularTreeAtPath:srcLink toPath:dstLink error:error];
        if (!ok) {
            [manager removeItemAtPath:stagingPath error:NULL];
            return nil;
        }
    }

    // Copy version JSONs/JARs via APFS clonefile (zero extra blocks, never re-downloads, never mutates source).
    NSString *srcVersions = sourceSnapshot.versionsDirectory;
    if ([manager fileExistsAtPath:srcVersions]) {
        if (![self copyRegularTreeAtPath:srcVersions
                                  toPath:[stagingPath stringByAppendingPathComponent:@"versions"]
                                   error:error]) {
            [manager removeItemAtPath:stagingPath error:NULL];
            return nil;
        }
    }

    // 2. Copy selected user data using isolated clone/copy (never hard-linked to source).
    NSArray<NSString *> *selectedSubpaths = [self selectedSubpathsInGameDirectoryForOptions:effectiveOptions];
    __block NSError *copyBlockError = nil;
    BOOL (^copySelectedFromTo)(NSString *, NSString *) = ^BOOL(NSString *fromRoot, NSString *toRoot) {
        for (NSString *sub in selectedSubpaths) {
            NSString *srcItem = [fromRoot stringByAppendingPathComponent:sub];
            if (![manager fileExistsAtPath:srcItem]) continue;
            NSString *dstItem = [toRoot stringByAppendingPathComponent:sub];
            NSError *localError = nil;
            if (![self copyRegularTreeAtPath:srcItem toPath:dstItem error:&localError]) {
                copyBlockError = localError;
                return NO;
            }
        }
        return YES;
    };

    if (!copySelectedFromTo(sourceSnapshot.instancePath, stagingPath)) {
        if (error && copyBlockError) *error = copyBlockError;
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }

    // Handle active variant / all variants.
    NSString *srcVariantsDir = sourceSnapshot.variantsRootDirectory;
    NSArray<PJRuntimeVariant *> *sourceVariants = [self variantsForInstanceAtPath:sourceSnapshot.instancePath];
    PJRuntimeVariant *activeSourceVariant = [self activeVariantForInstanceAtPath:sourceSnapshot.instancePath];
    NSMutableArray<NSDictionary *> *copiedVariantDicts = [NSMutableArray array];

    if (effectiveOptions.mode == PJInstanceCopyModeFull && effectiveOptions.includeVariants &&
        [manager fileExistsAtPath:srcVariantsDir]) {
        for (PJRuntimeVariant *variant in sourceVariants) {
            [copiedVariantDicts addObject:[variant dictionaryRepresentation]];
            if ([variant.relativeGameDir isEqualToString:@"."]) continue;
            NSString *srcVarDir = [variant resolvedGameDirectoryInInstancePath:sourceSnapshot.instancePath];
            NSString *dstVarDir = [variant resolvedGameDirectoryInInstancePath:stagingPath];
            [manager createDirectoryAtPath:dstVarDir withIntermediateDirectories:YES attributes:nil error:NULL];
            for (NSString *sub in @[@"mods", @"config", @"saves"]) {
                [manager createDirectoryAtPath:[dstVarDir stringByAppendingPathComponent:sub]
                   withIntermediateDirectories:YES attributes:nil error:NULL];
            }
            if (!copySelectedFromTo(srcVarDir, dstVarDir)) {
                if (error && copyBlockError) *error = copyBlockError;
                [manager removeItemAtPath:stagingPath error:NULL];
                return nil;
            }
            PJInstWriteJSON([variant dictionaryRepresentation],
                            [dstVarDir stringByAppendingPathComponent:@"variant.json"], NULL);
            [self syncVariantProfileShadowForVariant:variant inInstancePath:stagingPath];
        }
    } else if (activeSourceVariant) {
        [copiedVariantDicts addObject:[activeSourceVariant dictionaryRepresentation]];
        if (![activeSourceVariant.relativeGameDir isEqualToString:@"."]) {
            NSString *srcVarDir = [activeSourceVariant resolvedGameDirectoryInInstancePath:sourceSnapshot.instancePath];
            NSString *dstVarDir = [activeSourceVariant resolvedGameDirectoryInInstancePath:stagingPath];
            [manager createDirectoryAtPath:dstVarDir withIntermediateDirectories:YES attributes:nil error:NULL];
            for (NSString *sub in @[@"mods", @"config", @"saves"]) {
                [manager createDirectoryAtPath:[dstVarDir stringByAppendingPathComponent:sub]
                   withIntermediateDirectories:YES attributes:nil error:NULL];
            }
            if (!copySelectedFromTo(srcVarDir, dstVarDir)) {
                if (error && copyBlockError) *error = copyBlockError;
                [manager removeItemAtPath:stagingPath error:NULL];
                return nil;
            }
            PJInstWriteJSON([activeSourceVariant dictionaryRepresentation],
                            [dstVarDir stringByAppendingPathComponent:@"variant.json"], NULL);
            [self syncVariantProfileShadowForVariant:activeSourceVariant inInstancePath:stagingPath];
        }
    }

    // 3. Write fresh independent identity & profile metadata (brand-new UUID).
    NSString *newUUID = NSUUID.UUID.UUIDString;
    NSMutableDictionary *clonedProfile = [sourceSnapshot.profileSnapshot mutableCopy] ?: [NSMutableDictionary dictionary];
    clonedProfile[@"name"] = trimmedName;
    if (![clonedProfile[@"lastVersionId"] length] && sourceSnapshot.versionID.length) {
        clonedProfile[@"lastVersionId"] = sourceSnapshot.versionID;
    }
    if (sourceSnapshot.minecraftVersion.length) {
        clonedProfile[@"pocketjMinecraftVersion"] = sourceSnapshot.minecraftVersion;
    }
    clonedProfile[@"pocketjLoader"] = sourceSnapshot.loader ?: @"vanilla";
    clonedProfile[@"pocketjLoaderVersion"] = sourceSnapshot.loaderVersion ?: @"";
    clonedProfile[@"pocketjActiveVariant"] = sourceSnapshot.activeVariantID ?: @"vanilla";
    clonedProfile[@"gameDir"] = sourceSnapshot.relativeGameDirectory ?: @".";

    NSDictionary *profilesDB = @{
        @"pocketjInstanceUUID": newUUID,
        @"profiles": @{trimmedName: clonedProfile},
        @"selectedProfile": trimmedName,
    };
    if (!PJInstWriteJSON(profilesDB, [stagingPath stringByAppendingPathComponent:@"launcher_profiles.json"], error)) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }

    NSDictionary *instanceMeta = @{
        @"schemaVersion": @1,
        @"instanceUUID": newUUID,
        @"name": trimmedName,
        @"copiedFromUUID": sourceSnapshot.instanceUUID ?: @"",
        @"minecraftVersion": sourceSnapshot.minecraftVersion ?: @"",
        @"activeVariantID": sourceSnapshot.activeVariantID ?: @"vanilla",
        @"relativeGameDir": sourceSnapshot.relativeGameDirectory ?: @".",
        @"variants": copiedVariantDicts,
        @"createdAt": @([[NSDate date] timeIntervalSince1970]),
        @"updatedAt": @([[NSDate date] timeIntervalSince1970]),
    };
    if (!PJInstWriteJSON(instanceMeta, [stagingPath stringByAppendingPathComponent:@"instance.json"], error)) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }
    [newUUID writeToFile:[stagingPath stringByAppendingPathComponent:@".pocketj-instance-id"]
              atomically:YES encoding:NSUTF8StringEncoding error:NULL];

    if (![self writePrismAndComponentMetadataAtPath:stagingPath
                                               name:trimmedName
                                   minecraftVersion:sourceSnapshot.minecraftVersion
                                             loader:sourceSnapshot.loader
                                      loaderVersion:sourceSnapshot.loaderVersion
                                 installedVersionID:sourceSnapshot.versionID
                                              error:error]) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }

    // 4. Atomic commit.
    if (![manager moveItemAtPath:stagingPath toPath:finalPath error:error]) {
        [manager removeItemAtPath:stagingPath error:NULL];
        return nil;
    }
    return [self captureSnapshotForInstanceAtPath:finalPath];
}

#pragma mark - S8: Isolated Runtime Variants & Loader Switching

- (PJRuntimeVariant *)synthesizedDefaultVariantForSnapshot:(PJInstanceSnapshot *)snapshot {
    PJRuntimeVariant *variant = [PJRuntimeVariant variantWithMinecraftVersion:snapshot.minecraftVersion
                                                                       loader:snapshot.loader
                                                                loaderVersion:snapshot.loaderVersion
                                                              relativeGameDir:snapshot.relativeGameDirectory];
    if (snapshot.activeVariantID.length) {
        variant.variantID = snapshot.activeVariantID;
    }
    variant.versionID = snapshot.versionID.length ? snapshot.versionID : snapshot.minecraftVersion;
    NSMutableDictionary *overrides = [NSMutableDictionary dictionary];
    for (NSString *key in @[@"javaArgs", @"javaVersion", @"renderer",
                            @"defaultTouchCtrl", @"defaultGamepadCtrl",
                            @"pocketjTouchController", @"pocketjLwjglVersion"]) {
        if (snapshot.profileSnapshot[key]) {
            overrides[key] = snapshot.profileSnapshot[key];
        }
    }
    variant.launchOverrides = overrides.copy;
    return variant;
}

- (NSArray<PJRuntimeVariant *> *)variantsForInstanceAtPath:(NSString *)instancePath {
    if (!instancePath.length) return @[];
    NSMutableDictionary<NSString *, PJRuntimeVariant *> *byID = [NSMutableDictionary dictionary];
    NSMutableArray<NSString *> *order = [NSMutableArray array];

    NSDictionary *instanceJSON = PJInstReadJSON([instancePath stringByAppendingPathComponent:@"instance.json"]);
    NSArray *rawVariants = [instanceJSON[@"variants"] isKindOfClass:NSArray.class] ? instanceJSON[@"variants"] : nil;
    for (NSDictionary *dict in rawVariants) {
        PJRuntimeVariant *variant = [[PJRuntimeVariant alloc] initWithDictionary:dict];
        if (variant && !byID[variant.variantID]) {
            byID[variant.variantID] = variant;
            [order addObject:variant.variantID];
        }
    }

    // Also pick up any variant.json files directly under variants/*/.
    NSString *variantsDir = [instancePath stringByAppendingPathComponent:@"variants"];
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:variantsDir error:NULL] ?: @[];
    for (NSString *entry in entries) {
        NSString *vPath = [[variantsDir stringByAppendingPathComponent:entry]
            stringByAppendingPathComponent:@"variant.json"];
        NSDictionary *vDict = PJInstReadJSON(vPath);
        PJRuntimeVariant *variant = [[PJRuntimeVariant alloc] initWithDictionary:vDict];
        if (variant && !byID[variant.variantID]) {
            byID[variant.variantID] = variant;
            [order addObject:variant.variantID];
        }
    }

    if (order.count == 0) {
        PJInstanceSnapshot *snapshot = [self captureSnapshotForInstanceAtPath:instancePath];
        if (snapshot) {
            return @[[self synthesizedDefaultVariantForSnapshot:snapshot]];
        }
        return @[];
    }

    NSMutableArray<PJRuntimeVariant *> *result = [NSMutableArray arrayWithCapacity:order.count];
    for (NSString *vid in order) {
        [result addObject:byID[vid]];
    }
    return result.copy;
}

- (nullable PJRuntimeVariant *)activeVariantForInstanceAtPath:(NSString *)instancePath {
    NSArray<PJRuntimeVariant *> *variants = [self variantsForInstanceAtPath:instancePath];
    if (!variants.count) return nil;
    PJInstanceSnapshot *snapshot = [self captureSnapshotForInstanceAtPath:instancePath];
    NSString *activeID = snapshot.activeVariantID;
    for (PJRuntimeVariant *variant in variants) {
        if ([variant.variantID isEqualToString:activeID]) return variant;
    }
    return variants.firstObject;
}

- (BOOL)applyOptionalSharedFolderNamed:(NSString *)folderName
                               enabled:(BOOL)enabled
                        inInstancePath:(NSString *)instancePath
                            variantDir:(NSString *)variantDir
                                 error:(NSError **)error {
    if (!enabled) return YES;
    if (!variantDir.length || !instancePath.length) return NO;
    if ([variantDir.stringByStandardizingPath isEqualToString:instancePath.stringByStandardizingPath]) {
        return YES;
    }
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *sharedFolder = [instancePath stringByAppendingPathComponent:folderName];
    if (![manager createDirectoryAtPath:sharedFolder withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    NSString *variantFolder = [variantDir stringByAppendingPathComponent:folderName];
    NSString *prefix = [instancePath.stringByStandardizingPath stringByAppendingString:@"/"];
    NSString *variantPath = variantDir.stringByStandardizingPath;
    if (![variantPath hasPrefix:prefix]) {
        if (error) *error = PJInstError(33, @"运行配置目录不在实例内。");
        return NO;
    }
    NSMutableString *relative = [NSMutableString string];
    for (__unused NSString *part in [[variantPath substringFromIndex:prefix.length] pathComponents])
        [relative appendString:@"../"];
    [relative appendString:folderName];
    NSDictionary *attrs = [manager attributesOfItemAtPath:variantFolder error:NULL];
    NSString *backup = nil;
    if ([attrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
        NSString *dest = [manager destinationOfSymbolicLinkAtPath:variantFolder error:NULL];
        if ([dest isEqual:relative]) return YES;
        NSString *legacySuffix = [NSString stringWithFormat:@"/instances/%@/%@", instancePath.lastPathComponent, folderName];
        if (![dest isEqual:sharedFolder] && !([dest hasPrefix:@"/var/mobile/Containers/Data/Application/"] && [dest hasSuffix:legacySuffix])) {
            if (error) *error = PJInstError(33, @"发现自定义资源链接，未覆盖原链接。");
            return NO;
        }
        if (![manager removeItemAtPath:variantFolder error:error]) return NO;
        if ([manager createSymbolicLinkAtPath:variantFolder withDestinationPath:relative error:error]) return YES;
        [manager createSymbolicLinkAtPath:variantFolder withDestinationPath:dest error:NULL];
        return NO;
    } else if (attrs) {
        NSArray<NSString *> *items = [manager contentsOfDirectoryAtPath:variantFolder error:error];
        if (!items) return NO;
        if (items.count) {
            // Keep the entire original directory, including same-name worlds
            // and packs, so migration never overwrites or discards user data.
            NSString *backupRoot = [instancePath stringByAppendingPathComponent:@".pocketj/backups"];
            if (![manager createDirectoryAtPath:backupRoot withIntermediateDirectories:YES attributes:nil error:error]) return NO;
            backup = [backupRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", folderName, NSUUID.UUID.UUIDString]];
            for (NSString *item in items) {
                NSString *src = [variantFolder stringByAppendingPathComponent:item];
                NSString *dst = [sharedFolder stringByAppendingPathComponent:item];
                if (![manager attributesOfItemAtPath:dst error:NULL] && ![self copyRegularTreeAtPath:src toPath:dst error:error]) return NO;
            }
            if (![manager moveItemAtPath:variantFolder toPath:backup error:error]) return NO;
        } else if (![manager removeItemAtPath:variantFolder error:error]) return NO;
    }
    if ([manager createSymbolicLinkAtPath:variantFolder withDestinationPath:relative error:error]) return YES;
    if (backup) [manager moveItemAtPath:backup toPath:variantFolder error:NULL];
    return NO;
}

- (BOOL)prepareSharedResourcesAtInstance:(NSString *)instancePath variantDir:(NSString *)variantDir error:(NSError **)error {
    for (NSString *folder in @[@"resourcepacks", @"shaderpacks", @"saves"]) {
        if (![self applyOptionalSharedFolderNamed:folder enabled:YES inInstancePath:instancePath variantDir:variantDir error:error]) return NO;
    }
    return YES;
}

- (nullable PJRuntimeVariant *)addOrUpdateVariant:(PJRuntimeVariant *)variant
                                 inInstanceAtPath:(NSString *)instancePath
                       allowSharedSavesWithBackup:(BOOL)allowSharedSavesWithBackup
                                            error:(NSError **)error {
    if (!variant || !instancePath.length) {
        if (error) *error = PJInstError(30, @"运行变体或实例路径无效。");
        return nil;
    }
    if (![PJComponentResolver isLoader:variant.loader supportedForMinecraftVersion:variant.minecraftVersion]) {
        if (error) {
            *error = PJInstError(31, [NSString stringWithFormat:@"Minecraft %@ 不支持 %@。",
                                      variant.minecraftVersion ?: @"",
                                      [PJComponentResolver displayNameForLoader:variant.loader]]);
        }
        return nil;
    }

    NSMutableArray<NSDictionary *> *componentsToCheck = [NSMutableArray array];
    if (variant.lockedComponents.count) {
        [componentsToCheck addObjectsFromArray:variant.lockedComponents];
    } else {
        if (variant.minecraftVersion.length) {
            [componentsToCheck addObject:@{@"uid": @"net.minecraft", @"kind": @"minecraft", @"version": variant.minecraftVersion, @"locked": @YES}];
        }
        NSString *loaderUID = [PJComponentResolver componentUIDForLoader:variant.loader];
        if (loaderUID.length && variant.loaderVersion.length) {
            [componentsToCheck addObject:@{@"uid": loaderUID, @"kind": variant.loader, @"version": variant.loaderVersion, @"locked": @YES}];
        }
    }
    if (![PJComponentResolver validateSinglePrimaryLoaderInComponents:componentsToCheck error:error]) {
        return nil;
    }

    NSString *instanceUUID = [self ensureInstanceIdentityAtPath:instancePath error:error];
    if (!instanceUUID.length) return nil;

    // Preserve existing variants (including legacy root variant) before adding the new one.
    NSMutableArray<PJRuntimeVariant *> *variants = [[self variantsForInstanceAtPath:instancePath] mutableCopy];
    PJRuntimeVariant *copy = [variant copy];
    copy.lockedComponents = componentsToCheck.copy;
    copy.updatedAt = [[NSDate date] timeIntervalSince1970];
    if (copy.createdAt <= 0) copy.createdAt = copy.updatedAt;

    // Ensure non-legacy new variants always live inside isolated `variants/<id>`.
    NSUInteger existingIndex = NSNotFound;
    for (NSUInteger i = 0; i < variants.count; i++) {
        if ([variants[i].variantID isEqualToString:copy.variantID]) {
            existingIndex = i;
            break;
        }
    }
    if (existingIndex == NSNotFound) {
        if (!copy.relativeGameDir.length || [copy.relativeGameDir isEqualToString:@"."]) {
            copy.relativeGameDir = [NSString stringWithFormat:@"variants/%@", copy.variantID];
        }
    }

    NSString *variantDir = [copy resolvedGameDirectoryInInstancePath:instancePath];
    NSFileManager *manager = NSFileManager.defaultManager;
    for (NSString *sub in @[@"mods", @"config", @"saves"]) {
        if (![manager createDirectoryAtPath:[variantDir stringByAppendingPathComponent:sub]
                withIntermediateDirectories:YES
                                 attributes:nil
                                      error:error]) {
            return nil;
        }
    }

    if (![self prepareSharedResourcesAtInstance:instancePath variantDir:variantDir error:error]) return nil;
    copy.sharedSaves = copy.sharedResourcePacks = copy.sharedShaderPacks = YES;

    if (![copy.relativeGameDir isEqualToString:@"."]) {
        if (!PJInstWriteJSON([copy dictionaryRepresentation],
                             [variantDir stringByAppendingPathComponent:@"variant.json"], error)) {
            return nil;
        }
        [self syncVariantProfileShadowForVariant:copy inInstancePath:instancePath];
    }

    if (existingIndex != NSNotFound) {
        variants[existingIndex] = copy;
    } else {
        [variants addObject:copy];
    }

    NSMutableDictionary *meta = [PJInstReadJSON([instancePath stringByAppendingPathComponent:@"instance.json"]) mutableCopy]
        ?: [NSMutableDictionary dictionary];
    meta[@"schemaVersion"] = @1;
    meta[@"instanceUUID"] = instanceUUID;
    if (![meta[@"name"] length]) meta[@"name"] = instancePath.lastPathComponent;
    if (![meta[@"minecraftVersion"] length] && copy.minecraftVersion.length) {
        meta[@"minecraftVersion"] = copy.minecraftVersion;
    }
    if (![meta[@"activeVariantID"] length]) {
        meta[@"activeVariantID"] = variants.firstObject.variantID ?: copy.variantID;
    }
    NSMutableArray *serialized = [NSMutableArray arrayWithCapacity:variants.count];
    for (PJRuntimeVariant *item in variants) {
        [serialized addObject:[item dictionaryRepresentation]];
    }
    meta[@"variants"] = serialized;
    meta[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
    if (!PJInstWriteJSON(meta, [instancePath stringByAppendingPathComponent:@"instance.json"], error)) {
        return nil;
    }

    return copy;
}

- (BOOL)switchInstanceAtPath:(NSString *)instancePath
                 toVariantID:(NSString *)variantID
           missingComponents:(NSArray<NSString *> * _Nullable * _Nullable)missingComponents
                       error:(NSError **)error {
    if (missingComponents) *missingComponents = @[];
    if (!instancePath.length || !variantID.length) {
        if (error) *error = PJInstError(40, @"实例路径或目标运行变体无效。");
        return NO;
    }

    NSArray<PJRuntimeVariant *> *variants = [self variantsForInstanceAtPath:instancePath];
    PJRuntimeVariant *target = nil;
    for (PJRuntimeVariant *item in variants) {
        if ([item.variantID isEqualToString:variantID]) {
            target = item;
            break;
        }
    }
    if (!target) {
        if (error) {
            *error = PJInstError(41, [NSString stringWithFormat:@"未找到运行变体 “%@”，原运行配置保持不变。", variantID]);
        }
        return NO;
    }

    if (![PJComponentResolver validateSinglePrimaryLoaderInComponents:target.lockedComponents error:error]) {
        return NO;
    }

    NSString *instanceUUID = [self ensureInstanceIdentityAtPath:instancePath error:error];
    if (!instanceUUID.length) return NO;

    // Backup current files in memory for clean rollback if any write fails.
    NSString *instanceMetaPath = [instancePath stringByAppendingPathComponent:@"instance.json"];
    NSString *profilesPath = [instancePath stringByAppendingPathComponent:@"launcher_profiles.json"];
    NSData *previousInstanceData = [NSData dataWithContentsOfFile:instanceMetaPath];
    NSData *previousProfilesData = [NSData dataWithContentsOfFile:profilesPath];

    void (^rollback)(void) = ^{
        if (previousInstanceData) [previousInstanceData writeToFile:instanceMetaPath options:NSDataWritingAtomic error:NULL];
        if (previousProfilesData) [previousProfilesData writeToFile:profilesPath options:NSDataWritingAtomic error:NULL];
    };

    // Materialize core / loader from shared store if available (zero re-download).
    if (target.minecraftVersion.length &&
        ![PJComponentResolver installedVersionIDForMinecraftVersion:target.minecraftVersion
                                                             loader:@"vanilla"
                                                      loaderVersion:nil
                                                     inInstancePath:instancePath
                                                 sharedVersionsRoot:nil] &&
        [self.resourceStore hasInstalledCoreVersion:target.minecraftVersion]) {
        [self.resourceStore deployCoreVersion:target.minecraftVersion
                               toInstancePath:instancePath
                             reusedSharedCore:NULL
                                        error:NULL];
    }

    NSString *resolvedVersionID = target.versionID;
    if (![target.loader isEqualToString:@"vanilla"]) {
        NSString *found = [PJComponentResolver installedVersionIDForMinecraftVersion:target.minecraftVersion
                                                                              loader:target.loader
                                                                       loaderVersion:target.loaderVersion
                                                                      inInstancePath:instancePath
                                                                  sharedVersionsRoot:nil];
        if (!found.length && target.loaderVersion.length) {
            NSString *sharedID = nil;
            if ([self.resourceStore deploySharedLoader:target.loader
                                         loaderVersion:target.loaderVersion
                                      minecraftVersion:target.minecraftVersion
                                        toInstancePath:instancePath
                                    installedVersionID:&sharedID
                                    reusedSharedLoader:NULL
                                                 error:NULL] && sharedID.length) {
                found = sharedID;
            }
        }
        if (found.length) {
            resolvedVersionID = found;
        } else {
            resolvedVersionID = target.minecraftVersion ?: @"";
        }
    } else if (target.minecraftVersion.length) {
        resolvedVersionID = target.minecraftVersion;
    }

    NSArray<NSString *> *missing = [PJComponentResolver missingComponentsForVariant:target
                                                                     inInstancePath:instancePath
                                                                         sharedRoot:self.resourceStore.sharedRoot];
    if (missingComponents) *missingComponents = missing;

    // Ensure variant directories exist.
    NSString *variantDir = [target resolvedGameDirectoryInInstancePath:instancePath];
    NSFileManager *manager = NSFileManager.defaultManager;
    for (NSString *sub in @[@"mods", @"config", @"saves"]) {
        if (![manager createDirectoryAtPath:[variantDir stringByAppendingPathComponent:sub]
                withIntermediateDirectories:YES
                                 attributes:nil
                                      error:error]) {
            rollback();
            return NO;
        }
    }

    if (![self prepareSharedResourcesAtInstance:instancePath variantDir:variantDir error:error]) {
        rollback();
        return NO;
    }
    target.sharedSaves = target.sharedResourcePacks = target.sharedShaderPacks = YES;
    target.versionID = resolvedVersionID ?: @"";
    target.updatedAt = [[NSDate date] timeIntervalSince1970];
    if (![target.relativeGameDir isEqualToString:@"."]) {
        PJInstWriteJSON([target dictionaryRepresentation],
                        [variantDir stringByAppendingPathComponent:@"variant.json"], NULL);
        [self syncVariantProfileShadowForVariant:target inInstancePath:instancePath];
    }

    // Update launcher_profiles.json atomically.
    NSMutableDictionary *profilesDB = [PJInstReadJSON(profilesPath) mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *profiles = [profilesDB[@"profiles"] isKindOfClass:NSDictionary.class]
        ? [profilesDB[@"profiles"] mutableCopy] : [NSMutableDictionary dictionary];
    NSString *selectedName = [profilesDB[@"selectedProfile"] isKindOfClass:NSString.class] && [profilesDB[@"selectedProfile"] length]
        ? profilesDB[@"selectedProfile"] : instancePath.lastPathComponent;
    NSMutableDictionary *profile = [profiles[selectedName] isKindOfClass:NSDictionary.class]
        ? [profiles[selectedName] mutableCopy] : [NSMutableDictionary dictionary];

    profile[@"name"] = [profile[@"name"] length] ? profile[@"name"] : selectedName;
    profile[@"lastVersionId"] = resolvedVersionID ?: @"";
    profile[@"pocketjMinecraftVersion"] = target.minecraftVersion ?: @"";
    profile[@"pocketjLoader"] = target.loader ?: @"vanilla";
    profile[@"pocketjLoaderVersion"] = target.loaderVersion ?: @"";
    profile[@"pocketjActiveVariant"] = target.variantID;
    profile[@"gameDir"] = target.relativeGameDir ?: @".";
    BOOL loaderNeedsInstall = ![target.loader isEqualToString:@"vanilla"] &&
        (missing.count > 0 || [resolvedVersionID isEqualToString:target.minecraftVersion]);
    profile[@"pocketjLoaderInstallPending"] = @(loaderNeedsInstall);

    // Apply variant launch overrides without clobbering unrelated keys.
    for (NSString *overrideKey in target.launchOverrides) {
        profile[overrideKey] = target.launchOverrides[overrideKey];
    }

    profiles[selectedName] = profile;
    profilesDB[@"pocketjInstanceUUID"] = instanceUUID;
    profilesDB[@"profiles"] = profiles;
    profilesDB[@"selectedProfile"] = selectedName;

    if (!PJInstWriteJSON(profilesDB, profilesPath, error)) {
        rollback();
        return NO;
    }

    // Update instance.json.
    NSMutableDictionary *meta = [PJInstReadJSON(instanceMetaPath) mutableCopy] ?: [NSMutableDictionary dictionary];
    meta[@"schemaVersion"] = @1;
    meta[@"instanceUUID"] = instanceUUID;
    meta[@"name"] = [meta[@"name"] length] ? meta[@"name"] : instancePath.lastPathComponent;
    meta[@"minecraftVersion"] = target.minecraftVersion ?: @"";
    meta[@"activeVariantID"] = target.variantID;
    meta[@"relativeGameDir"] = target.relativeGameDir ?: @".";
    NSMutableArray *serialized = [NSMutableArray arrayWithCapacity:variants.count];
    for (PJRuntimeVariant *item in variants) {
        [serialized addObject:[item dictionaryRepresentation]];
    }
    meta[@"variants"] = serialized;
    meta[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
    if (!PJInstWriteJSON(meta, instanceMetaPath, error)) {
        rollback();
        return NO;
    }

    if (![self writePrismAndComponentMetadataAtPath:instancePath
                                               name:meta[@"name"]
                                   minecraftVersion:target.minecraftVersion
                                             loader:target.loader
                                      loaderVersion:target.loaderVersion
                                 installedVersionID:resolvedVersionID
                                              error:error]) {
        rollback();
        return NO;
    }
    return YES;
}

- (BOOL)restoreVanillaVariantInInstanceAtPath:(NSString *)instancePath error:(NSError **)error {
    PJInstanceSnapshot *snapshot = [self captureSnapshotForInstanceAtPath:instancePath];
    if (!snapshot) {
        if (error) *error = PJInstError(42, @"实例不存在。");
        return NO;
    }
    NSArray<PJRuntimeVariant *> *variants = [self variantsForInstanceAtPath:instancePath];
    PJRuntimeVariant *vanilla = nil;
    for (PJRuntimeVariant *item in variants) {
        if ([item.loader isEqualToString:@"vanilla"]) {
            vanilla = item;
            break;
        }
    }
    if (!vanilla) {
        vanilla = [PJRuntimeVariant variantWithMinecraftVersion:snapshot.minecraftVersion
                                                         loader:@"vanilla"
                                                  loaderVersion:nil
                                                relativeGameDir:@"variants/vanilla"];
        if (![self addOrUpdateVariant:vanilla
                     inInstanceAtPath:instancePath
           allowSharedSavesWithBackup:NO
                                error:error]) {
            return NO;
        }
    }
    return [self switchInstanceAtPath:instancePath toVariantID:vanilla.variantID missingComponents:NULL error:error];
}

- (nullable PJRuntimeVariant *)updateVariantID:(NSString *)variantID
                               toLoaderVersion:(NSString *)newLoaderVersion
                              inInstanceAtPath:(NSString *)instancePath
                                         error:(NSError **)error {
    if (!variantID.length || !newLoaderVersion.length || !instancePath.length) {
        if (error) *error = PJInstError(45, @"加载器版本参数无效。");
        return nil;
    }
    NSArray<PJRuntimeVariant *> *variants = [self variantsForInstanceAtPath:instancePath];
    PJRuntimeVariant *target = nil;
    for (PJRuntimeVariant *item in variants) {
        if ([item.variantID isEqualToString:variantID]) {
            target = [item copy];
            break;
        }
    }
    if (!target || [target.loader isEqualToString:@"vanilla"]) {
        if (error) *error = PJInstError(46, @"未找到可升级或降级的加载器变体。");
        return nil;
    }

    target.loaderVersion = newLoaderVersion;
    target.displayName = [NSString stringWithFormat:@"%@ %@",
        [PJComponentResolver displayNameForLoader:target.loader], newLoaderVersion];
    target.versionID = [PJComponentResolver installedVersionIDForMinecraftVersion:target.minecraftVersion
                                                                           loader:target.loader
                                                                    loaderVersion:newLoaderVersion
                                                                   inInstancePath:instancePath
                                                               sharedVersionsRoot:nil] ?: @"";
    target.lockedComponents = @[
        @{@"uid": @"net.minecraft", @"kind": @"minecraft", @"version": target.minecraftVersion ?: @"", @"locked": @YES},
        @{@"uid": [PJComponentResolver componentUIDForLoader:target.loader], @"kind": target.loader, @"version": newLoaderVersion, @"locked": @YES},
    ];

    PJRuntimeVariant *saved = [self addOrUpdateVariant:target
                                      inInstanceAtPath:instancePath
                            allowSharedSavesWithBackup:target.sharedSaves
                                                 error:error];
    if (!saved) return nil;

    PJRuntimeVariant *active = [self activeVariantForInstanceAtPath:instancePath];
    if ([active.variantID isEqualToString:saved.variantID]) {
        [self switchInstanceAtPath:instancePath toVariantID:saved.variantID missingComponents:NULL error:NULL];
    }
    return saved;
}

- (BOOL)removeVariantID:(NSString *)variantID
       fromInstanceAtPath:(NSString *)instancePath
      deleteVariantData:(BOOL)deleteVariantData
                  error:(NSError **)error {
    if (!variantID.length || !instancePath.length) {
        if (error) *error = PJInstError(50, @"变体标识无效。");
        return NO;
    }
    NSMutableArray<PJRuntimeVariant *> *variants = [[self variantsForInstanceAtPath:instancePath] mutableCopy];
    if (variants.count <= 1) {
        if (error) *error = PJInstError(51, @"无法删除实例中唯一的运行配置。");
        return NO;
    }

    NSUInteger removeIdx = NSNotFound;
    for (NSUInteger i = 0; i < variants.count; i++) {
        if ([variants[i].variantID isEqualToString:variantID]) {
            removeIdx = i;
            break;
        }
    }
    if (removeIdx == NSNotFound) {
        if (error) *error = PJInstError(52, @"未找到指定的运行配置。");
        return NO;
    }

    PJRuntimeVariant *victim = variants[removeIdx];
    PJRuntimeVariant *active = [self activeVariantForInstanceAtPath:instancePath];
    BOOL removingActive = [active.variantID isEqualToString:variantID];

    if (removingActive) {
        PJRuntimeVariant *fallback = nil;
        for (PJRuntimeVariant *item in variants) {
            if (![item.variantID isEqualToString:variantID]) {
                fallback = item;
                break;
            }
        }
        if (!fallback || ![self switchInstanceAtPath:instancePath toVariantID:fallback.variantID missingComponents:NULL error:error]) {
            return NO;
        }
    }

    [variants removeObjectAtIndex:removeIdx];

    // Persist updated variants list in instance.json.
    NSString *instanceMetaPath = [instancePath stringByAppendingPathComponent:@"instance.json"];
    NSMutableDictionary *meta = [PJInstReadJSON(instanceMetaPath) mutableCopy] ?: [NSMutableDictionary dictionary];
    NSMutableArray *serialized = [NSMutableArray arrayWithCapacity:variants.count];
    for (PJRuntimeVariant *item in variants) {
        [serialized addObject:[item dictionaryRepresentation]];
    }
    meta[@"variants"] = serialized;
    meta[@"updatedAt"] = @([[NSDate date] timeIntervalSince1970]);
    if (!PJInstWriteJSON(meta, instanceMetaPath, error)) {
        return NO;
    }

    if (![victim.relativeGameDir isEqualToString:@"."]) {
        NSString *variantDir = [victim resolvedGameDirectoryInInstancePath:instancePath];
        NSFileManager *manager = NSFileManager.defaultManager;
        if (deleteVariantData) {
            [manager removeItemAtPath:variantDir error:NULL];
        } else {
            // Preserve user saves/mods when deleteVariantData is NO; remove only variant descriptor.
            [manager removeItemAtPath:[variantDir stringByAppendingPathComponent:@"variant.json"] error:NULL];
        }
    }
    return YES;
}

- (NSArray<NSString *> *)installedModFilesForVariantID:(NSString *)variantID
                                      inInstanceAtPath:(NSString *)instancePath {
    if (!instancePath.length) return @[];
    NSArray<PJRuntimeVariant *> *variants = [self variantsForInstanceAtPath:instancePath];
    PJRuntimeVariant *target = nil;
    for (PJRuntimeVariant *item in variants) {
        if ([item.variantID isEqualToString:variantID]) {
            target = item;
            break;
        }
    }
    if (!target) return @[];
    NSString *modsDir = [[target resolvedGameDirectoryInInstancePath:instancePath]
        stringByAppendingPathComponent:@"mods"];
    NSArray<NSString *> *entries = [NSFileManager.defaultManager contentsOfDirectoryAtPath:modsDir error:NULL] ?: @[];
    NSMutableArray<NSString *> *mods = [NSMutableArray array];
    for (NSString *file in entries) {
        if ([file hasPrefix:@"."]) continue;
        NSString *lower = file.lowercaseString;
        if ([lower hasSuffix:@".jar"] || [lower hasSuffix:@".jar.disabled"]) {
            [mods addObject:file];
        }
    }
    [mods sortUsingSelector:@selector(localizedStandardCompare:)];
    return mods.copy;
}

#pragma mark - Safe Deletion

- (nullable PJInstanceDeletionScope *)deletionScopeForInstanceAtPath:(NSString *)instancePath {
    if (!instancePath.length) return nil;
    NSFileManager *manager = NSFileManager.defaultManager;
    BOOL isDir = NO;
    if (![manager fileExistsAtPath:instancePath isDirectory:&isDir] || !isDir) return nil;

    NSArray<PJRuntimeVariant *> *variants = [self variantsForInstanceAtPath:instancePath];
    NSUInteger modsCount = 0;
    NSUInteger savesCount = 0;
    NSMutableSet<NSString *> *countedDirs = [NSMutableSet set];

    for (PJRuntimeVariant *variant in variants) {
        NSString *dir = [variant resolvedGameDirectoryInInstancePath:instancePath];
        if ([countedDirs containsObject:dir]) continue;
        [countedDirs addObject:dir];
        modsCount += [self installedModFilesForVariantID:variant.variantID inInstanceAtPath:instancePath].count;
        NSString *savesDir = [dir stringByAppendingPathComponent:@"saves"];
        NSDictionary *sAttrs = [manager attributesOfItemAtPath:savesDir error:NULL];
        if (sAttrs && ![sAttrs.fileType isEqualToString:NSFileTypeSymbolicLink]) {
            NSArray *worlds = [manager contentsOfDirectoryAtPath:savesDir error:NULL] ?: @[];
            for (NSString *world in worlds) {
                if (![world hasPrefix:@"."]) savesCount++;
            }
        }
    }

    unsigned long long sizeBytes = PJInstRegularBytesUnderPath(instancePath, YES);
    NSArray<NSString *> *sharedVersions = [PocketJSharedResources installedSharedCoreVersionsInHome:self.homeRoot];
    NSString *formattedSize = [NSByteCountFormatter stringFromByteCount:(long long)sizeBytes
                                                             countStyle:NSByteCountFormatterCountStyleFile];

    PJInstanceDeletionScope *scope = [PJInstanceDeletionScope new];
    scope.instanceName = instancePath.lastPathComponent;
    scope.instancePath = instancePath.stringByStandardizingPath;
    scope.instanceSizeBytes = sizeBytes;
    scope.savesCount = savesCount;
    scope.modsCount = modsCount;
    scope.variantsCount = variants.count;
    scope.sharedCoresPreserved = YES;
    scope.preservedSharedVersions = sharedVersions;
    scope.humanReadableSummary = [NSString stringWithFormat:
        @"将永久删除实例“%@”目录内的全部数据（约 %@，含 %lu 个存档、%lu 个模组、%lu 个运行配置）。\n\n共享游戏核心、共享运行库与资源不会被删除，不影响其他实例。",
        scope.instanceName, formattedSize, (unsigned long)savesCount, (unsigned long)modsCount, (unsigned long)scope.variantsCount];
    return scope;
}

- (BOOL)deleteInstanceAtPath:(NSString *)instancePath error:(NSError **)error {
    if (!instancePath.length) {
        if (error) *error = PJInstError(60, @"实例路径无效。");
        return NO;
    }
    NSString *stdPath = instancePath.stringByStandardizingPath;
    NSString *stdShared = self.resourceStore.sharedRoot.stringByStandardizingPath;
    if ([stdPath isEqualToString:stdShared] || [stdPath hasPrefix:[stdShared stringByAppendingString:@"/"]]) {
        if (error) *error = PJInstError(61, @"禁止通过实例删除接口删除共享资源目录。");
        return NO;
    }
    // NSFileManager.removeItemAtPath: unlinks symlinks without touching shared targets.
    return [NSFileManager.defaultManager removeItemAtPath:stdPath error:error];
}

@end
