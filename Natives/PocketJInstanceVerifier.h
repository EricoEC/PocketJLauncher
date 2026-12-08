#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One problem found while checking an instance.
@interface PJVerificationIssue : NSObject
/// Machine readable reason, for example "missing-library".
@property(nonatomic, readonly, copy) NSString *reason;
/// Path that is missing or wrong.
@property(nonatomic, readonly, copy) NSString *path;
/// Short explanation for the user.
@property(nonatomic, readonly, copy) NSString *message;
@end

/// Checks an instance before it is launched and after a loader was installed.
///
/// The launcher used to treat "a version folder appeared" as a finished
/// install, so a Forge installation whose processors never ran looked
/// complete and the game crashed later at MinecraftLocator.scanMods.
/// See PLAN_v1.8.md P0-01 to P0-03.
@interface PocketJInstanceVerifier : NSObject

/// Write a minimal launcher_profiles.json when the directory has none.
/// The Forge installer refuses to run without it.
/// Returns YES when the file exists afterwards.
+ (BOOL)ensureLauncherProfilesInDirectory:(NSString *)directory
                                    error:(NSError **)error;

/// Check the files a finished Forge or NeoForge installation must contain.
/// `missing` receives the paths that are absent or empty.
+ (BOOL)verifyLoaderProductsForVersion:(NSString *)versionID
                       minecraftVersion:(NSString *)minecraftVersion
                                loader:(NSString *)loader
                         loaderVersion:(NSString *)loaderVersion
                          gameDirectory:(NSString *)gameDirectory
                               missing:(NSArray<NSString *> *_Nullable *_Nullable)missing;

/// Check every library, the asset index and the client jar a version
/// manifest declares. Files without a hash are reported as unverified, not
/// as passed.
+ (NSArray<PJVerificationIssue *> *)verifyVersionManifest:(NSDictionary *)manifest
                                           gameDirectory:(NSString *)gameDirectory;

/// Look up the version manifest of an installed version, following
/// inheritsFrom when needed.
+ (nullable NSDictionary *)manifestForVersion:(NSString *)versionID
                                 gameDirectory:(NSString *)gameDirectory;

/// Look up the version manifest of an installed version, following
/// inheritsFrom when needed, starting from an explicit base directory.
+ (nullable NSDictionary *)manifestForVersion:(NSString *)versionID
                                       versionsRoot:(NSString *)versionsRoot;

/// Detect the Minecraft version and the loader from the version folders of an
/// instance.
///
/// A pack without a manifest still names its loader in the folder, for
/// example `1.20.1-forge-47.4.20`. The result has the keys
/// `minecraftVersion`, `loader`, `loaderVersion` and `versionID`.
+ (nullable NSDictionary *)detectComponentsFromVersionsRoot:(NSString *)versionsRoot;

/// The same detection, preferring the folder of one Minecraft version. An
/// instance can hold several versions, for example after a pack was updated.
+ (nullable NSDictionary *)detectComponentsFromVersionsRoot:(NSString *)versionsRoot
                                    preferredMinecraftVersion:(nullable NSString *)preferred;

/// The profile values that repair an instance whose profile says vanilla while
/// its version folders name a loader, or nil when nothing has to change.
///
/// The `lastVersionId` is part of the result: the launcher starts the game
/// from the version folder named there, so changing only the label would show
/// Forge and start vanilla. A loader the user picked by hand
/// (`pocketjLoaderManual`) is never replaced.
+ (nullable NSDictionary *)repairedProfileValuesForProfile:(NSDictionary *)profile
                                             instancePath:(nullable NSString *)instancePath;

/// Split one version folder name into the Minecraft version and the loader.
/// `1.20.1-forge-47.4.20`, `fabric-loader-1.20.1-0.16.9` and a plain `1.20.1`
/// are all understood. Returns nil when the name is not a version folder.
+ (nullable NSDictionary *)componentsFromVersionIdentifier:(NSString *)identifier;

/// Check an instance the way its own layout describes it.
///
/// A pack with a manifest is checked against the files the manifest declares,
/// a game directory is checked against its version manifest, and a bare
/// directory is checked for the folders a game needs. The result is cached and
/// reused until the files of the instance change.
+ (NSArray<PJVerificationIssue *> *)verifyInstanceAtPath:(NSString *)instancePath
                                           gameDirectory:(NSString *)gameDirectory;

/// Drop the cached verification results.
+ (void)clearVerificationCache;

@end

NS_ASSUME_NONNULL_END
