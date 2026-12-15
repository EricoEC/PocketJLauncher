#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Immutable snapshot of a single instance's identity, paths and active profile
/// captured at the start of an operation (install, copy, repair, launch).
///
/// Switching the globally selected instance in UI or `PLProfiles.current` never
/// alters a captured `PJInstanceSnapshot`.
@interface PJInstanceSnapshot : NSObject <NSCopying>

@property(nonatomic, copy, readonly) NSString *instanceUUID;
@property(nonatomic, copy, readonly) NSString *instanceName;
@property(nonatomic, copy, readonly) NSString *instancePath;
@property(nonatomic, copy, readonly) NSString *relativeGameDirectory;
@property(nonatomic, copy, readonly) NSString *gameDirectory;
@property(nonatomic, copy, readonly) NSString *profileName;
@property(nonatomic, copy, readonly) NSString *minecraftVersion;
@property(nonatomic, copy, readonly) NSString *loader;
@property(nonatomic, copy, readonly) NSString *loaderVersion;
@property(nonatomic, copy, readonly) NSString *versionID;
@property(nonatomic, copy, readonly) NSString *activeVariantID;
@property(nonatomic, copy, readonly) NSDictionary<NSString *, id> *profileSnapshot;
@property(nonatomic, strong, readonly) NSDate *capturedAt;

/// Captures a read-only snapshot from `instancePath` without mutating any files
/// on disk and without consulting `PLProfiles.current` or global preferences.
+ (nullable instancetype)snapshotForInstanceAtPath:(NSString *)instancePath
                                              name:(nullable NSString *)name;

/// Captures a read-only snapshot for `instanceName` under `instancesRoot`.
+ (nullable instancetype)snapshotForInstanceNamed:(NSString *)instanceName
                                    instancesRoot:(NSString *)instancesRoot;

#pragma mark - Bound Paths

- (NSString *)versionsDirectory;
- (NSString *)modsDirectory;
- (NSString *)configDirectory;
- (NSString *)savesDirectory;
- (NSString *)profilesFilePath;
- (NSString *)instanceMetadataPath;
- (NSString *)componentsMetadataPath;
- (NSString *)variantsRootDirectory;

/// Resolves a relative path strictly inside `instancePath`, rejecting traversal.
- (nullable NSString *)resolvedPathInsideInstanceForRelativePath:(NSString *)relativePath
                                                           error:(NSError **)error;

/// Resolves a relative path strictly inside `gameDirectory`, rejecting traversal.
- (nullable NSString *)resolvedPathInsideGameDirectoryForRelativePath:(NSString *)relativePath
                                                                error:(NSError **)error;

@end

NS_ASSUME_NONNULL_END
