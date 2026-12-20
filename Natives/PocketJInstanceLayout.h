#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// The on-disk layout of an instance.
///
/// An instance is a Prism and MultiMC compatible container: the shared
/// resources live in `versions/`, `libraries/` and `assets/`, the game itself
/// runs in `minecraft/`, and `instance.cfg` plus `mmc-pack.json` describe the
/// components. See PLAN_v1.8.md P1-02.
@interface PocketJInstanceLayout : NSObject

/// The root folder of an instance inside the launcher home.
+ (NSString *)instanceRootForName:(NSString *)name;
/// The folder the game runs in, `minecraft/` by default.
+ (NSString *)gameDirectoryInInstance:(NSString *)instancePath
                              profile:(nullable NSDictionary *)profile;
/// The component identifier a loader uses in an mmc-pack.json.
+ (NSString *)componentIdentifierForLoader:(NSString *)loader;
/// Write `instance.cfg` and `mmc-pack.json` for an instance. Existing files
/// are replaced, the rest of the instance is not touched.
+ (BOOL)writeMetadataInInstance:(NSString *)instancePath
                            name:(NSString *)name
                minecraftVersion:(NSString *)minecraftVersion
                         loader:(NSString *)loader
                  loaderVersion:(NSString *)loaderVersion
                          error:(NSError **)error;
/// The Minecraft version and the loader declared in an mmc-pack.json.
/// The result has the keys `minecraftVersion`, `loader` and `loaderVersion`.
+ (NSDictionary<NSString *, NSString *> *)dependenciesForPrismManifest:(NSDictionary *)manifest;
+ (NSDictionary *)componentsInInstance:(NSString *)instancePath;

@end

NS_ASSUME_NONNULL_END
