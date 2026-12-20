#import <Foundation/Foundation.h>
#import "PJComponentResolver.h"
#import "PJInstanceSnapshot.h"
#import "PJResourceStore.h"

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PJInstanceCopyMode) {
    PJInstanceCopyModeQuick = 0,
    PJInstanceCopyModeFull = 1,
};

/// Describes an already-installed Minecraft core that can be reused without re-downloading.
@interface PJInstalledCoreInfo : NSObject <NSCopying>
@property(nonatomic, copy, readonly) NSString *minecraftVersion;
@property(nonatomic, copy, readonly) NSString *sourcePath;
@property(nonatomic, readonly) BOOL isShared;
@property(nonatomic, copy, readonly) NSArray<NSString *> *supportedLoaders;
@property(nonatomic, copy, readonly) NSArray<NSString *> *installedLoaders;
@property(nonatomic, readonly) unsigned long long coreSizeBytes;
@end

/// Options controlling quick copy vs full selective copy of an instance.
@interface PJInstanceCopyOptions : NSObject <NSCopying>
@property(nonatomic) PJInstanceCopyMode mode;
@property(nonatomic) BOOL includeMods;
@property(nonatomic) BOOL includeConfig;
@property(nonatomic) BOOL includeResourcePacks;
@property(nonatomic) BOOL includeShaderPacks;
@property(nonatomic) BOOL includeSaves;
@property(nonatomic) BOOL includeServers;
@property(nonatomic) BOOL includeScreenshots;
@property(nonatomic) BOOL includeControls;
@property(nonatomic) BOOL includeVariants;

/// Quick copy: version, loader, launch args, instance config. Excludes saves, screenshots, logs.
+ (instancetype)quickCopyOptions;
/// Full copy: enables all user-selectable content toggles by default.
+ (instancetype)fullCopyOptions;
@end

/// Explains the exact deletion scope before deleting an instance.
@interface PJInstanceDeletionScope : NSObject <NSCopying>
@property(nonatomic, copy, readonly) NSString *instanceName;
@property(nonatomic, copy, readonly) NSString *instancePath;
@property(nonatomic, readonly) unsigned long long instanceSizeBytes;
@property(nonatomic, readonly) NSUInteger savesCount;
@property(nonatomic, readonly) NSUInteger modsCount;
@property(nonatomic, readonly) NSUInteger variantsCount;
@property(nonatomic, readonly) BOOL sharedCoresPreserved;
@property(nonatomic, copy, readonly) NSArray<NSString *> *preservedSharedVersions;
@property(nonatomic, copy, readonly) NSString *humanReadableSummary;
@end

/// Manages instances, shared core reuse, quick/full cloning, isolated runtime
/// variants, loader switching, and non-destructive legacy instance adoption (S4/S8).
@interface PJInstanceManager : NSObject

@property(nonatomic, copy, readonly) NSString *homeRoot;
@property(nonatomic, copy, readonly) NSString *instancesRoot;
@property(nonatomic, strong, readonly) PJResourceStore *resourceStore;

+ (nullable instancetype)defaultManager;
- (nullable instancetype)initWithHomeRoot:(NSString *)homeRoot NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

#pragma mark - Instance Discovery & Snapshots

- (NSArray<NSString *> *)instanceNames;
- (nullable NSString *)instancePathForName:(NSString *)name;
- (NSString *)availableInstanceNameFromPreferredName:(NSString *)preferredName;

/// Read-only snapshot bound to a specific instance (never mutates disk or reads global state).
- (nullable PJInstanceSnapshot *)captureSnapshotForInstanceNamed:(NSString *)name;
- (nullable PJInstanceSnapshot *)captureSnapshotForInstanceAtPath:(NSString *)instancePath;

/// Establishes stable UUID and preserves an original `launcher_profiles.json`
/// backup before any v1.8 metadata write. Never triggers downloads or moves user data.
- (nullable NSString *)ensureInstanceIdentityAtPath:(NSString *)instancePath error:(NSError **)error;

#pragma mark - S4: Create Instance from Existing Installed Core

/// Discovers installed Minecraft cores across `shared/versions` and existing instances.
- (NSArray<PJInstalledCoreInfo *> *)availableInstalledCores;

/// Creates a new instance reusing an already-installed Minecraft core without
/// re-downloading the client JAR, libraries or assets.
- (nullable PJInstanceSnapshot *)createInstanceNamed:(NSString *)name
                                   fromInstalledCore:(NSString *)minecraftVersion
                                              loader:(NSString *)loader
                                       loaderVersion:(nullable NSString *)loaderVersion
                                          reusedCore:(nullable BOOL *)reusedCore
                                               error:(NSError **)error;

#pragma mark - S8: Instance Copying (Quick & Full)

/// Estimates additional disk bytes required to copy `instancePath` with `options`
/// (excluding shared libraries, shared assets and shared core files).
- (unsigned long long)estimateAdditionalDiskBytesForCopyingInstanceAtPath:(NSString *)instancePath
                                                                  options:(PJInstanceCopyOptions *)options;

/// Copies an instance using a pre-captured immutable snapshot so concurrent
/// instance switching cannot corrupt the copy target or source.
- (nullable PJInstanceSnapshot *)copyInstanceFromSnapshot:(PJInstanceSnapshot *)sourceSnapshot
                                                toNewName:(NSString *)newName
                                                  options:(PJInstanceCopyOptions *)options
                                                    error:(NSError **)error;

- (nullable PJInstanceSnapshot *)copyInstanceAtPath:(NSString *)sourcePath
                                          toNewName:(NSString *)newName
                                            options:(PJInstanceCopyOptions *)options
                                              error:(NSError **)error;

#pragma mark - S8: Isolated Runtime Variants & Loader Switching

/// Returns all runtime variants in `instancePath` without mutating legacy instances on disk.
- (NSArray<PJRuntimeVariant *> *)variantsForInstanceAtPath:(NSString *)instancePath;
- (BOOL)prepareSharedResourcesAtInstance:(NSString *)instancePath variantDir:(NSString *)variantDir error:(NSError **)error;
- (nullable PJRuntimeVariant *)activeVariantForInstanceAtPath:(NSString *)instancePath;

/// Adds a new isolated runtime variant or updates an existing one.
/// Enforces single primary loader per variant and requires explicit backup opt-in
/// before sharing saves across variants.
- (nullable PJRuntimeVariant *)addOrUpdateVariant:(PJRuntimeVariant *)variant
                                 inInstanceAtPath:(NSString *)instancePath
                       allowSharedSavesWithBackup:(BOOL)allowSharedSavesWithBackup
                                            error:(NSError **)error;

/// Transactionally switches the active runtime variant of `instancePath`.
/// Preserves the previous active variant on any failure and reuses shared cores
/// and shared loaders without re-downloading.
- (BOOL)switchInstanceAtPath:(NSString *)instancePath
                 toVariantID:(NSString *)variantID
           missingComponents:(NSArray<NSString *> * _Nullable * _Nullable)missingComponents
                       error:(NSError **)error;

/// Restores (creating if needed) the isolated Vanilla variant without deleting other variants.
- (BOOL)restoreVanillaVariantInInstanceAtPath:(NSString *)instancePath
                                        error:(NSError **)error;

/// Upgrades or downgrades a loader variant's version while keeping its isolated
/// `mods/`, `config/` and `saves/` intact.
- (nullable PJRuntimeVariant *)updateVariantID:(NSString *)variantID
                               toLoaderVersion:(NSString *)newLoaderVersion
                              inInstanceAtPath:(NSString *)instancePath
                                         error:(NSError **)error;

/// Removes an unneeded variant. Refuses to remove the last remaining variant.
/// Never deletes shared cores; preserves saves unless `deleteVariantData` is YES.
- (BOOL)removeVariantID:(NSString *)variantID
       fromInstanceAtPath:(NSString *)instancePath
      deleteVariantData:(BOOL)deleteVariantData
                  error:(NSError **)error;

/// Lists mod filenames (`.jar`, `.jar.disabled`) in the specified variant's isolated `mods/` folder.
- (NSArray<NSString *> *)installedModFilesForVariantID:(NSString *)variantID
                                      inInstanceAtPath:(NSString *)instancePath;

#pragma mark - Safe Deletion

- (nullable PJInstanceDeletionScope *)deletionScopeForInstanceAtPath:(NSString *)instancePath;
- (BOOL)deleteInstanceAtPath:(NSString *)instancePath error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
