#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The shared resource and game core repository.
///
/// Holds deduplicated libraries, assets, Minecraft cores, loader metadata,
/// content-addressed objects and manifests under `<POCKETJ_HOME>/shared`.
/// Existing instances keep working without forced bulk relocation; new and
/// migrated instances reuse the shared core without re-downloading.
@interface PocketJSharedResources : NSObject

#pragma mark - Shared Directories

/// The shared root (`<POCKETJ_HOME>/shared`), or nil when POCKETJ_HOME is unset.
+ (nullable NSString *)sharedRoot;
+ (nullable NSString *)sharedRootForHome:(nullable NSString *)homePath;
/// The folder that holds the libraries of every instance.
+ (nullable NSString *)sharedLibraryRoot;
+ (nullable NSString *)sharedLibraryRootForHome:(nullable NSString *)homePath;
/// The folder that holds the assets of every instance.
+ (nullable NSString *)sharedAssetRoot;
+ (nullable NSString *)sharedAssetRootForHome:(nullable NSString *)homePath;
/// The folder that holds shared Minecraft version cores (`versions/<id>`).
+ (nullable NSString *)sharedVersionsRoot;
+ (nullable NSString *)sharedVersionsRootForHome:(nullable NSString *)homePath;
/// The folder that holds shared loader metadata and descriptors (`loaders/<loader>`).
+ (nullable NSString *)sharedLoadersRoot;
+ (nullable NSString *)sharedLoadersRootForHome:(nullable NSString *)homePath;
/// Content-addressed object store (`objects/<2-hex>/<sha256>`).
+ (nullable NSString *)sharedObjectsRoot;
+ (nullable NSString *)sharedObjectsRootForHome:(nullable NSString *)homePath;
/// Shared manifests cache (`manifests/`).
+ (nullable NSString *)sharedManifestsRoot;
+ (nullable NSString *)sharedManifestsRootForHome:(nullable NSString *)homePath;

/// Convert only launcher-owned links in a direct child of instances/. Never
/// moves files, creates a missing shared store, or follows a custom link.
+ (void)reconnectSharedLinksForInstance:(NSString *)instancePath inHome:(nullable NSString *)homePath;

#pragma mark - Safe File & Content-Addressed Primitives

/// Computes the lowercase hex SHA-256 digest of a regular file via streaming IO.
+ (nullable NSString *)sha256ForFileAtPath:(NSString *)path error:(NSError **)error;

/// Materializes `sourcePath` at `destinationPath` using APFS copy-on-write
/// (`clonefile`) when available, falling back to an atomic temp-file copy.
/// Never deletes an existing valid destination before the replacement is ready.
+ (BOOL)cloneOrCopyItemAtPath:(NSString *)sourcePath
                       toPath:(NSString *)destinationPath
                        error:(NSError **)error;

/// Stores a file into `shared/objects/<2-hex>/<sha256>` after verifying
/// `expectedSHA256` (when provided). Returns the object path on success.
+ (nullable NSString *)storeContentAddressedFileAtPath:(NSString *)sourcePath
                                        expectedSHA256:(nullable NSString *)expectedSHA256
                                                inHome:(nullable NSString *)homePath
                                                 error:(NSError **)error;

/// Stores a Maven library into `shared/libraries/<relativePath>` with conflict
/// protection. If the target path already holds a file with a DIFFERENT SHA-256,
/// the existing shared file is NOT overwritten; the conflicting content is stored
/// in `shared/objects/` and returned via `conflictObjectPath`.
+ (BOOL)storeLibraryAtPath:(NSString *)sourcePath
              relativePath:(NSString *)relativePath
            expectedSHA256:(nullable NSString *)expectedSHA256
                    inHome:(nullable NSString *)homePath
              resolvedPath:(NSString * _Nullable * _Nullable)resolvedPath
        conflictObjectPath:(NSString * _Nullable * _Nullable)conflictObjectPath
                     error:(NSError **)error;

#pragma mark - Shared Core Operations

/// Sorted list of concrete Minecraft version IDs installed in `shared/versions/`.
+ (NSArray<NSString *> *)installedSharedCoreVersions;
+ (NSArray<NSString *> *)installedSharedCoreVersionsInHome:(nullable NSString *)homePath;

/// YES when `shared/versions/<versionID>` contains a valid `<id>.json` and non-empty `<id>.jar`.
+ (BOOL)hasInstalledCoreVersion:(NSString *)versionID;
+ (BOOL)hasInstalledCoreVersion:(NSString *)versionID inHome:(nullable NSString *)homePath;

/// Registers a concrete Minecraft core from an instance's `versions/<versionID>`
/// into `shared/versions/<versionID>` without mutating the source instance.
+ (BOOL)registerCoreVersion:(NSString *)versionID
           fromInstancePath:(NSString *)instancePath
                     inHome:(nullable NSString *)homePath
                      error:(NSError **)error;

/// Materializes a shared core (`<id>.json` and `<id>.jar` as regular files via
/// APFS clone/atomic copy) into `instancePath` and links `libraries` and `assets`
/// to the shared roots when not already present.
+ (BOOL)deployCoreVersion:(NSString *)versionID
           toInstancePath:(NSString *)instancePath
                   inHome:(nullable NSString *)homePath
         reusedSharedCore:(nullable BOOL *)reusedSharedCore
                    error:(NSError **)error;

#pragma mark - Reference Counting & Pruning

/// Maps referenced version IDs -> array of instance folder names across `instancesRoot`.
+ (NSDictionary<NSString *, NSArray<NSString *> *> *)referencedCoreVersionsAcrossInstancesRoot:(NSString *)instancesRoot;

/// Number of instances under `instancesRoot` referencing `versionID`.
+ (NSUInteger)referenceCountForCoreVersion:(NSString *)versionID
                             instancesRoot:(NSString *)instancesRoot;

/// Removes shared cores in `shared/versions/` that have zero references across
/// `instancesRoot`. When `dryRun` is YES, only populates `removedVersions`.
+ (BOOL)pruneUnreferencedSharedCoresForInstancesRoot:(NSString *)instancesRoot
                                              inHome:(nullable NSString *)homePath
                                              dryRun:(BOOL)dryRun
                                     removedVersions:(NSArray<NSString *> * _Nullable * _Nullable)removedVersions
                                               error:(NSError **)error;

#pragma mark - Legacy Compatibility & Transactional Migration

/// YES when the instance already links to the shared root.
+ (BOOL)instanceUsesSharedResources:(NSString *)instancePath;

/// Move the libraries and the assets of an instance into the shared root and
/// replace them with links using a crash-recoverable transaction journal.
///
/// The files are copied first (never moved destructively out of the source)
/// and only replaced when the copy is complete, so an interrupted migration
/// leaves the instance untouched or cleanly resumable.
+ (BOOL)migrateInstanceAtPath:(NSString *)instancePath error:(NSError **)error;
+ (BOOL)migrateInstanceAtPath:(NSString *)instancePath
                       inHome:(nullable NSString *)homePath
                        error:(NSError **)error;

/// Resumes a previously interrupted migration recorded in the instance journal.
/// Returns YES if there was nothing to resume or recovery succeeded.
+ (BOOL)resumeInterruptedMigrationAtPath:(NSString *)instancePath
                                  inHome:(nullable NSString *)homePath
                                   error:(NSError **)error;

/// The human-readable log of the last migration of an instance.
+ (nullable NSString *)migrationLogForInstance:(NSString *)instancePath;

/// The structured JSON transaction journal of the last migration, if present.
+ (nullable NSDictionary *)migrationJournalForInstance:(NSString *)instancePath;

/// YES when the instance still keeps its own libraries and the migration was
/// not tried yet. A failed migration is not repeated on every launch.
+ (BOOL)instanceNeedsSharedMigration:(NSString *)instancePath;

@end

NS_ASSUME_NONNULL_END
