#include "../PocketJEnvironment.h"
#import "../PocketJSharedResources.h"
#import "PJResourceStore.h"

static NSString *const PJResourceStoreErrorDomain = @"PocketJ.ResourceStore";

@interface PJSharedCoreDescriptor ()
@property(nonatomic, copy, readwrite) NSString *minecraftVersion;
@property(nonatomic, copy, readwrite) NSString *versionDirectory;
@property(nonatomic, copy, readwrite) NSString *jsonPath;
@property(nonatomic, copy, readwrite) NSString *jarPath;
@property(nonatomic, copy, readwrite, nullable) NSString *jarSHA256;
@property(nonatomic, readwrite) unsigned long long jarSizeBytes;
@end

@implementation PJSharedCoreDescriptor
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

@interface PJSharedLoaderDescriptor ()
@property(nonatomic, copy, readwrite) NSString *loader;
@property(nonatomic, copy, readwrite) NSString *loaderVersion;
@property(nonatomic, copy, readwrite) NSString *minecraftVersion;
@property(nonatomic, copy, readwrite) NSString *installedVersionID;
@property(nonatomic, copy, readwrite) NSString *descriptorDirectory;
@end

@implementation PJSharedLoaderDescriptor
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

@implementation PJResourceStore

+ (BOOL)isSafeSegment:(NSString *)segment {
    if (![segment isKindOfClass:NSString.class] || segment.length == 0) return NO;
    if ([segment isEqualToString:@"."] || [segment isEqualToString:@".."]) return NO;
    if ([segment containsString:@"/"] || [segment containsString:@"\\"]) return NO;
    if ([segment rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location != NSNotFound) return NO;
    return YES;
}

+ (nullable instancetype)defaultStore {
    const char *home = PocketJGetEnv("POCKETJ_HOME");
    if (!home || !home[0]) return nil;
    return [[self alloc] initWithHomeRoot:@(home)];
}

- (nullable instancetype)initWithHomeRoot:(NSString *)homeRoot {
    if (!homeRoot.length) return nil;
    self = [super init];
    if (self) {
        _homeRoot = homeRoot.stringByStandardizingPath.copy;
        _sharedRoot = [PocketJSharedResources sharedRootForHome:_homeRoot];
        _assetsRoot = [PocketJSharedResources sharedAssetRootForHome:_homeRoot];
        _librariesRoot = [PocketJSharedResources sharedLibraryRootForHome:_homeRoot];
        _versionsRoot = [PocketJSharedResources sharedVersionsRootForHome:_homeRoot];
        _loadersRoot = [PocketJSharedResources sharedLoadersRootForHome:_homeRoot];
        _objectsRoot = [PocketJSharedResources sharedObjectsRootForHome:_homeRoot];
        _manifestsRoot = [PocketJSharedResources sharedManifestsRootForHome:_homeRoot];
    }
    return self;
}

- (BOOL)ensureDirectoryStructure:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    for (NSString *dir in @[self.sharedRoot, self.assetsRoot, self.librariesRoot,
                            self.versionsRoot, self.loadersRoot, self.objectsRoot, self.manifestsRoot]) {
        if (![manager createDirectoryAtPath:dir
                withIntermediateDirectories:YES
                                 attributes:nil
                                      error:error]) {
            return NO;
        }
    }
    return YES;
}

#pragma mark - Content-Addressed & Maven Library Store

- (nullable NSString *)storeObjectFromFileAtPath:(NSString *)sourcePath
                                  expectedSHA256:(nullable NSString *)expectedSHA256
                                           error:(NSError **)error {
    return [PocketJSharedResources storeContentAddressedFileAtPath:sourcePath
                                                    expectedSHA256:expectedSHA256
                                                            inHome:self.homeRoot
                                                             error:error];
}

- (BOOL)storeLibraryFromFileAtPath:(NSString *)sourcePath
                      relativePath:(NSString *)relativePath
                    expectedSHA256:(nullable NSString *)expectedSHA256
                      resolvedPath:(NSString * _Nullable * _Nullable)resolvedPath
                conflictObjectPath:(NSString * _Nullable * _Nullable)conflictObjectPath
                             error:(NSError **)error {
    return [PocketJSharedResources storeLibraryAtPath:sourcePath
                                         relativePath:relativePath
                                       expectedSHA256:expectedSHA256
                                               inHome:self.homeRoot
                                         resolvedPath:resolvedPath
                                   conflictObjectPath:conflictObjectPath
                                                error:error];
}

#pragma mark - Shared Minecraft Cores

- (NSArray<PJSharedCoreDescriptor *> *)installedCores {
    NSArray<NSString *> *versions = [PocketJSharedResources installedSharedCoreVersionsInHome:self.homeRoot];
    NSMutableArray<PJSharedCoreDescriptor *> *result = [NSMutableArray arrayWithCapacity:versions.count];
    NSFileManager *manager = NSFileManager.defaultManager;
    for (NSString *version in versions) {
        NSString *dir = [self.versionsRoot stringByAppendingPathComponent:version];
        NSString *jsonPath = [dir stringByAppendingPathComponent:[version stringByAppendingPathExtension:@"json"]];
        NSString *jarPath = [dir stringByAppendingPathComponent:[version stringByAppendingPathExtension:@"jar"]];
        NSDictionary *attrs = [manager attributesOfItemAtPath:jarPath error:NULL];
        PJSharedCoreDescriptor *descriptor = [PJSharedCoreDescriptor new];
        descriptor.minecraftVersion = version;
        descriptor.versionDirectory = dir;
        descriptor.jsonPath = jsonPath;
        descriptor.jarPath = jarPath;
        descriptor.jarSizeBytes = attrs.fileSize;
        descriptor.jarSHA256 = [PocketJSharedResources sha256ForFileAtPath:jarPath error:NULL];
        [result addObject:descriptor];
    }
    return result.copy;
}

- (BOOL)hasInstalledCoreVersion:(NSString *)minecraftVersion {
    return [PocketJSharedResources hasInstalledCoreVersion:minecraftVersion inHome:self.homeRoot];
}

- (BOOL)registerCoreVersion:(NSString *)minecraftVersion
           fromInstancePath:(NSString *)instancePath
                      error:(NSError **)error {
    return [PocketJSharedResources registerCoreVersion:minecraftVersion
                                      fromInstancePath:instancePath
                                                inHome:self.homeRoot
                                                 error:error];
}

- (BOOL)deployCoreVersion:(NSString *)minecraftVersion
           toInstancePath:(NSString *)instancePath
         reusedSharedCore:(nullable BOOL *)reusedSharedCore
                    error:(NSError **)error {
    return [PocketJSharedResources deployCoreVersion:minecraftVersion
                                      toInstancePath:instancePath
                                              inHome:self.homeRoot
                                    reusedSharedCore:reusedSharedCore
                                               error:error];
}

#pragma mark - Shared Loader Descriptors

- (nullable NSString *)loaderStorageDirectoryForKind:(NSString *)loader
                                       loaderVersion:(NSString *)loaderVersion
                                    minecraftVersion:(NSString *)minecraftVersion {
    NSString *kind = loader.lowercaseString;
    if (![PJResourceStore isSafeSegment:kind] ||
        ![PJResourceStore isSafeSegment:loaderVersion] ||
        ![PJResourceStore isSafeSegment:minecraftVersion]) {
        return nil;
    }
    NSString *key = [NSString stringWithFormat:@"%@-%@", minecraftVersion, loaderVersion];
    return [[self.loadersRoot stringByAppendingPathComponent:kind]
        stringByAppendingPathComponent:key];
}

- (nullable PJSharedLoaderDescriptor *)sharedLoaderForKind:(NSString *)loader
                                             loaderVersion:(NSString *)loaderVersion
                                          minecraftVersion:(NSString *)minecraftVersion {
    NSString *dir = [self loaderStorageDirectoryForKind:loader
                                          loaderVersion:loaderVersion
                                       minecraftVersion:minecraftVersion];
    if (!dir.length) return nil;
    NSString *metaPath = [dir stringByAppendingPathComponent:@"loader.json"];
    NSData *data = [NSData dataWithContentsOfFile:metaPath];
    if (!data.length) return nil;
    NSDictionary *meta = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![meta isKindOfClass:NSDictionary.class]) return nil;
    NSString *versionID = [meta[@"installedVersionID"] isKindOfClass:NSString.class] ? meta[@"installedVersionID"] : nil;
    if (![PJResourceStore isSafeSegment:versionID]) return nil;

    NSString *profileJSON = [dir stringByAppendingPathComponent:[versionID stringByAppendingPathExtension:@"json"]];
    if (![NSFileManager.defaultManager fileExistsAtPath:profileJSON]) return nil;

    PJSharedLoaderDescriptor *desc = [PJSharedLoaderDescriptor new];
    desc.loader = loader.lowercaseString;
    desc.loaderVersion = loaderVersion;
    desc.minecraftVersion = minecraftVersion;
    desc.installedVersionID = versionID;
    desc.descriptorDirectory = dir;
    return desc;
}

- (BOOL)registerSharedLoaderVersionID:(NSString *)installedVersionID
                               loader:(NSString *)loader
                        loaderVersion:(NSString *)loaderVersion
                     minecraftVersion:(NSString *)minecraftVersion
                     fromInstancePath:(NSString *)instancePath
                                error:(NSError **)error {
    NSString *dir = [self loaderStorageDirectoryForKind:loader
                                          loaderVersion:loaderVersion
                                       minecraftVersion:minecraftVersion];
    if (!dir.length || ![PJResourceStore isSafeSegment:installedVersionID] || !instancePath.length) {
        if (error) {
            *error = [NSError errorWithDomain:PJResourceStoreErrorDomain
                                         code:100
                                     userInfo:@{NSLocalizedDescriptionKey: @"加载器版本参数无效。"}];
        }
        return NO;
    }

    NSString *sourceVersionDir = [[instancePath stringByAppendingPathComponent:@"versions"]
        stringByAppendingPathComponent:installedVersionID];
    NSString *sourceJSON = [sourceVersionDir stringByAppendingPathComponent:
        [installedVersionID stringByAppendingPathExtension:@"json"]];
    if (![NSFileManager.defaultManager fileExistsAtPath:sourceJSON]) {
        if (error) {
            *error = [NSError errorWithDomain:PJResourceStoreErrorDomain
                                         code:101
                                     userInfo:@{NSLocalizedDescriptionKey: @"未找到可共享的加载器版本 JSON。"}];
        }
        return NO;
    }

    if (![NSFileManager.defaultManager createDirectoryAtPath:dir
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:error]) {
        return NO;
    }

    NSString *destJSON = [dir stringByAppendingPathComponent:[installedVersionID stringByAppendingPathExtension:@"json"]];
    if (![PocketJSharedResources cloneOrCopyItemAtPath:sourceJSON toPath:destJSON error:error]) {
        return NO;
    }

    // Copy optional loader jar if present inside the version directory.
    NSString *sourceJar = [sourceVersionDir stringByAppendingPathComponent:
        [installedVersionID stringByAppendingPathExtension:@"jar"]];
    if ([NSFileManager.defaultManager fileExistsAtPath:sourceJar]) {
        NSString *destJar = [dir stringByAppendingPathComponent:[installedVersionID stringByAppendingPathExtension:@"jar"]];
        if (![PocketJSharedResources cloneOrCopyItemAtPath:sourceJar toPath:destJar error:error]) {
            return NO;
        }
    }

    NSDictionary *meta = @{
        @"schemaVersion": @1,
        @"loader": loader.lowercaseString,
        @"loaderVersion": loaderVersion,
        @"minecraftVersion": minecraftVersion,
        @"installedVersionID": installedVersionID,
        @"registeredAt": @([[NSDate date] timeIntervalSince1970]),
    };
    NSData *metaData = [NSJSONSerialization dataWithJSONObject:meta options:NSJSONWritingPrettyPrinted error:error];
    if (!metaData) return NO;
    return [metaData writeToFile:[dir stringByAppendingPathComponent:@"loader.json"]
                         options:NSDataWritingAtomic
                           error:error];
}

- (BOOL)deploySharedLoader:(NSString *)loader
             loaderVersion:(NSString *)loaderVersion
          minecraftVersion:(NSString *)minecraftVersion
            toInstancePath:(NSString *)instancePath
        installedVersionID:(NSString * _Nullable * _Nullable)installedVersionID
        reusedSharedLoader:(nullable BOOL *)reusedSharedLoader
                     error:(NSError **)error {
    if (installedVersionID) *installedVersionID = nil;
    if (reusedSharedLoader) *reusedSharedLoader = NO;

    PJSharedLoaderDescriptor *desc = [self sharedLoaderForKind:loader
                                                 loaderVersion:loaderVersion
                                              minecraftVersion:minecraftVersion];
    if (!desc) {
        if (error) {
            *error = [NSError errorWithDomain:PJResourceStoreErrorDomain
                                         code:102
                                     userInfo:@{NSLocalizedDescriptionKey: @"共享仓库中尚未缓存该加载器版本。"}];
        }
        return NO;
    }

    NSString *targetDir = [[instancePath stringByAppendingPathComponent:@"versions"]
        stringByAppendingPathComponent:desc.installedVersionID];
    if (![NSFileManager.defaultManager createDirectoryAtPath:targetDir
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:error]) {
        return NO;
    }

    NSString *srcJSON = [desc.descriptorDirectory stringByAppendingPathComponent:
        [desc.installedVersionID stringByAppendingPathExtension:@"json"]];
    NSString *dstJSON = [targetDir stringByAppendingPathComponent:
        [desc.installedVersionID stringByAppendingPathExtension:@"json"]];
    if (![PocketJSharedResources cloneOrCopyItemAtPath:srcJSON toPath:dstJSON error:error]) {
        return NO;
    }

    NSString *srcJar = [desc.descriptorDirectory stringByAppendingPathComponent:
        [desc.installedVersionID stringByAppendingPathExtension:@"jar"]];
    if ([NSFileManager.defaultManager fileExistsAtPath:srcJar]) {
        NSString *dstJar = [targetDir stringByAppendingPathComponent:
            [desc.installedVersionID stringByAppendingPathExtension:@"jar"]];
        if (![PocketJSharedResources cloneOrCopyItemAtPath:srcJar toPath:dstJar error:error]) {
            return NO;
        }
    }

    if (installedVersionID) *installedVersionID = desc.installedVersionID;
    if (reusedSharedLoader) *reusedSharedLoader = YES;
    return YES;
}

#pragma mark - Manifests

- (BOOL)storeManifestData:(NSData *)data named:(NSString *)name error:(NSError **)error {
    if (!data.length || ![PJResourceStore isSafeSegment:name]) {
        if (error) {
            *error = [NSError errorWithDomain:PJResourceStoreErrorDomain
                                         code:110
                                     userInfo:@{NSLocalizedDescriptionKey: @"清单名称或内容无效。"}];
        }
        return NO;
    }
    if (![NSFileManager.defaultManager createDirectoryAtPath:self.manifestsRoot
                                 withIntermediateDirectories:YES
                                                  attributes:nil
                                                       error:error]) {
        return NO;
    }
    NSString *path = [self.manifestsRoot stringByAppendingPathComponent:name];
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

- (nullable NSData *)manifestDataNamed:(NSString *)name {
    if (![PJResourceStore isSafeSegment:name]) return nil;
    NSString *path = [self.manifestsRoot stringByAppendingPathComponent:name];
    return [NSData dataWithContentsOfFile:path];
}

#pragma mark - Reference Counting & Pruning

- (NSDictionary<NSString *, NSArray<NSString *> *> *)coreReferencesAcrossInstancesRoot:(NSString *)instancesRoot {
    return [PocketJSharedResources referencedCoreVersionsAcrossInstancesRoot:instancesRoot];
}

- (NSUInteger)referenceCountForCoreVersion:(NSString *)minecraftVersion
                             instancesRoot:(NSString *)instancesRoot {
    return [PocketJSharedResources referenceCountForCoreVersion:minecraftVersion instancesRoot:instancesRoot];
}

- (BOOL)pruneUnreferencedCoresForInstancesRoot:(NSString *)instancesRoot
                                        dryRun:(BOOL)dryRun
                               removedVersions:(NSArray<NSString *> * _Nullable * _Nullable)removedVersions
                                         error:(NSError **)error {
    return [PocketJSharedResources pruneUnreferencedSharedCoresForInstancesRoot:instancesRoot
                                                                         inHome:self.homeRoot
                                                                         dryRun:dryRun
                                                                removedVersions:removedVersions
                                                                          error:error];
}

#pragma mark - Transactional Migration

- (BOOL)migrateInstanceAtPath:(NSString *)instancePath error:(NSError **)error {
    return [PocketJSharedResources migrateInstanceAtPath:instancePath inHome:self.homeRoot error:error];
}

- (BOOL)resumeInterruptedMigrationAtPath:(NSString *)instancePath error:(NSError **)error {
    return [PocketJSharedResources resumeInterruptedMigrationAtPath:instancePath inHome:self.homeRoot error:error];
}

@end
