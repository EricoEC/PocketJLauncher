#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Describes a shared Minecraft core stored under `<home>/shared/versions/<id>`.
@interface PJSharedCoreDescriptor : NSObject <NSCopying>
@property(nonatomic, copy, readonly) NSString *minecraftVersion;
@property(nonatomic, copy, readonly) NSString *versionDirectory;
@property(nonatomic, copy, readonly) NSString *jsonPath;
@property(nonatomic, copy, readonly) NSString *jarPath;
@property(nonatomic, copy, readonly, nullable) NSString *jarSHA256;
@property(nonatomic, readonly) unsigned long long jarSizeBytes;
@end

/// Describes a shared loader version profile stored under `<home>/shared/loaders/`.
@interface PJSharedLoaderDescriptor : NSObject <NSCopying>
@property(nonatomic, copy, readonly) NSString *loader;
@property(nonatomic, copy, readonly) NSString *loaderVersion;
@property(nonatomic, copy, readonly) NSString *minecraftVersion;
@property(nonatomic, copy, readonly) NSString *installedVersionID;
@property(nonatomic, copy, readonly) NSString *descriptorDirectory;
@end

/// Global shared resource and content-addressed core store (v1.8 S4).
///
/// All operations support explicit `homeRoot` injection (defaulting to
/// `POCKETJ_HOME`) and enforce:
/// - SHA-256 content addressing under `shared/objects/`
/// - APFS copy-on-write (`clonefile`) with atomic temp-file fallback
/// - Zero silent overwrite on Maven coordinate hash collisions
/// - Reference-counted shared core pruning
/// - Crash-recoverable transactional migration
@interface PJResourceStore : NSObject

@property(nonatomic, copy, readonly) NSString *homeRoot;
@property(nonatomic, copy, readonly) NSString *sharedRoot;
@property(nonatomic, copy, readonly) NSString *assetsRoot;
@property(nonatomic, copy, readonly) NSString *librariesRoot;
@property(nonatomic, copy, readonly) NSString *versionsRoot;
@property(nonatomic, copy, readonly) NSString *loadersRoot;
@property(nonatomic, copy, readonly) NSString *objectsRoot;
@property(nonatomic, copy, readonly) NSString *manifestsRoot;

+ (nullable instancetype)defaultStore;
- (nullable instancetype)initWithHomeRoot:(NSString *)homeRoot NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

/// Ensures all standard `shared/*` subdirectories exist.
- (BOOL)ensureDirectoryStructure:(NSError **)error;

#pragma mark - Content-Addressed & Maven Library Store

- (nullable NSString *)storeObjectFromFileAtPath:(NSString *)sourcePath
                                  expectedSHA256:(nullable NSString *)expectedSHA256
                                           error:(NSError **)error;

- (BOOL)storeLibraryFromFileAtPath:(NSString *)sourcePath
                      relativePath:(NSString *)relativePath
                    expectedSHA256:(nullable NSString *)expectedSHA256
                      resolvedPath:(NSString * _Nullable * _Nullable)resolvedPath
                conflictObjectPath:(NSString * _Nullable * _Nullable)conflictObjectPath
                             error:(NSError **)error;

#pragma mark - Shared Minecraft Cores

- (NSArray<PJSharedCoreDescriptor *> *)installedCores;
- (BOOL)hasInstalledCoreVersion:(NSString *)minecraftVersion;
- (BOOL)registerCoreVersion:(NSString *)minecraftVersion
           fromInstancePath:(NSString *)instancePath
                      error:(NSError **)error;
- (BOOL)deployCoreVersion:(NSString *)minecraftVersion
           toInstancePath:(NSString *)instancePath
         reusedSharedCore:(nullable BOOL *)reusedSharedCore
                    error:(NSError **)error;

#pragma mark - Shared Loader Descriptors

- (nullable PJSharedLoaderDescriptor *)sharedLoaderForKind:(NSString *)loader
                                             loaderVersion:(NSString *)loaderVersion
                                          minecraftVersion:(NSString *)minecraftVersion;

- (BOOL)registerSharedLoaderVersionID:(NSString *)installedVersionID
                               loader:(NSString *)loader
                        loaderVersion:(NSString *)loaderVersion
                     minecraftVersion:(NSString *)minecraftVersion
                     fromInstancePath:(NSString *)instancePath
                                error:(NSError **)error;

- (BOOL)deploySharedLoader:(NSString *)loader
             loaderVersion:(NSString *)loaderVersion
          minecraftVersion:(NSString *)minecraftVersion
            toInstancePath:(NSString *)instancePath
         installedVersionID:(NSString * _Nullable * _Nullable)installedVersionID
         reusedSharedLoader:(nullable BOOL *)reusedSharedLoader
                     error:(NSError **)error;

#pragma mark - Manifests

- (BOOL)storeManifestData:(NSData *)data named:(NSString *)name error:(NSError **)error;
- (nullable NSData *)manifestDataNamed:(NSString *)name;

#pragma mark - Reference Counting & Pruning

- (NSDictionary<NSString *, NSArray<NSString *> *> *)coreReferencesAcrossInstancesRoot:(NSString *)instancesRoot;
- (NSUInteger)referenceCountForCoreVersion:(NSString *)minecraftVersion
                             instancesRoot:(NSString *)instancesRoot;
- (BOOL)pruneUnreferencedCoresForInstancesRoot:(NSString *)instancesRoot
                                        dryRun:(BOOL)dryRun
                               removedVersions:(NSArray<NSString *> * _Nullable * _Nullable)removedVersions
                                         error:(NSError **)error;

#pragma mark - Transactional Migration

- (BOOL)migrateInstanceAtPath:(NSString *)instancePath error:(NSError **)error;
- (BOOL)resumeInterruptedMigrationAtPath:(NSString *)instancePath error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
