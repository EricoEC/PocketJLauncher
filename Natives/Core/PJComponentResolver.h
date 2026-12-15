#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// A single resolved Minecraft or loader component in an instance or variant.
@interface PJComponentSpec : NSObject <NSCopying>
@property(nonatomic, copy, readonly) NSString *uid;
@property(nonatomic, copy, readonly) NSString *kind; // @"minecraft", @"fabric", @"forge", @"neoforge", @"quilt"
@property(nonatomic, copy, readonly) NSString *version;
@property(nonatomic, copy, readonly, nullable) NSString *installedVersionID;
@property(nonatomic, readonly) BOOL locked;

- (instancetype)initWithUID:(NSString *)uid
                       kind:(NSString *)kind
                    version:(NSString *)version
         installedVersionID:(nullable NSString *)installedVersionID
                     locked:(BOOL)locked;
- (NSDictionary<NSString *, id> *)dictionaryRepresentation;
@end

/// Describes an isolated runtime variant inside a single instance (v1.8 S8).
///
/// Each variant owns isolated `mods/`, `config/`, `saves/` (default), component
/// version locks and launch overrides, while sharing the instance's base
/// Minecraft core, libraries and assets. At most one primary loader may be
/// active in a variant.
@interface PJRuntimeVariant : NSObject <NSCopying>
@property(nonatomic, copy) NSString *variantID;
@property(nonatomic, copy) NSString *displayName;
@property(nonatomic, copy) NSString *minecraftVersion;
@property(nonatomic, copy) NSString *loader; // @"vanilla", @"fabric", @"forge", @"neoforge", @"quilt"
@property(nonatomic, copy) NSString *loaderVersion;
@property(nonatomic, copy) NSString *versionID;
@property(nonatomic, copy) NSString *relativeGameDir; // e.g. @"." or @"variants/<variantID>"
@property(nonatomic) BOOL sharedResourcePacks;
@property(nonatomic) BOOL sharedShaderPacks;
@property(nonatomic) BOOL sharedSaves; // Default NO; cross-loader save sharing requires explicit opt-in + backup
@property(nonatomic, copy) NSDictionary<NSString *, id> *launchOverrides;
@property(nonatomic, copy) NSArray<NSDictionary<NSString *, id> *> *lockedComponents;
@property(nonatomic) NSTimeInterval createdAt;
@property(nonatomic) NSTimeInterval updatedAt;

+ (instancetype)variantWithMinecraftVersion:(NSString *)minecraftVersion
                                     loader:(NSString *)loader
                              loaderVersion:(nullable NSString *)loaderVersion
                            relativeGameDir:(nullable NSString *)relativeGameDir;

- (nullable instancetype)initWithDictionary:(NSDictionary *)dictionary;
- (NSDictionary<NSString *, id> *)dictionaryRepresentation;
- (NSString *)resolvedGameDirectoryInInstancePath:(NSString *)instancePath;
@end

/// Resolves Minecraft & loader components, checks single-primary-loader rules,
/// filters supported loaders per Minecraft version, and computes missing diffs.
@interface PJComponentResolver : NSObject

+ (NSArray<NSString *> *)primaryLoaderKinds;
+ (NSString *)componentUIDForLoader:(NSString *)loader;
+ (nullable NSString *)loaderForComponentUID:(NSString *)uid;
+ (NSString *)displayNameForLoader:(NSString *)loader;
+ (NSString *)canonicalVariantIDForLoader:(NSString *)loader
                            loaderVersion:(nullable NSString *)loaderVersion;

/// Returns the loader kinds actually supported by `minecraftVersion`
/// (always includes `@"vanilla"`).
+ (NSArray<NSString *> *)supportedLoadersForMinecraftVersion:(NSString *)minecraftVersion;
+ (BOOL)isLoader:(NSString *)loader supportedForMinecraftVersion:(NSString *)minecraftVersion;

/// Validates that `components` contains at most ONE primary loader
/// (never Forge + Fabric simultaneously in one runtime variant).
+ (BOOL)validateSinglePrimaryLoaderInComponents:(NSArray<NSDictionary *> *)components
                                          error:(NSError **)error;

/// Non-destructively reads the components declared in `instancePath`.
+ (NSArray<PJComponentSpec *> *)resolveComponentsForInstanceAtPath:(NSString *)instancePath;

/// Finds an installed concrete version ID in `instancePath/versions` or
/// `sharedVersionsRoot` matching `(minecraftVersion, loader, loaderVersion)`.
+ (nullable NSString *)installedVersionIDForMinecraftVersion:(NSString *)minecraftVersion
                                                      loader:(NSString *)loader
                                               loaderVersion:(nullable NSString *)loaderVersion
                                              inInstancePath:(NSString *)instancePath
                                          sharedVersionsRoot:(nullable NSString *)sharedVersionsRoot;

/// Returns missing component keys (e.g. `@"minecraft:1.20.1"`, `@"loader:fabric:0.16.10"`)
/// for `variant` relative to `instancePath` and `sharedRoot`. Empty array means
/// the variant can be activated with zero downloads.
+ (NSArray<NSString *> *)missingComponentsForVariant:(PJRuntimeVariant *)variant
                                      inInstancePath:(NSString *)instancePath
                                          sharedRoot:(nullable NSString *)sharedRoot;

@end

NS_ASSUME_NONNULL_END
