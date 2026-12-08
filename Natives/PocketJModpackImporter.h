#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PJModpackFormat) {
    PJModpackFormatUnknown = 0,
    /// CurseForge `manifest.json`.
    PJModpackFormatCurseForge,
    /// Modrinth `modrinth.index.json`.
    PJModpackFormatModrinth,
    /// Prism and MultiMC `mmc-pack.json` plus `instance.cfg`.
    PJModpackFormatPrism,
    /// HMCL export: a `.minecraft` layout or a `versions/` root.
    PJModpackFormatHMCL,
    /// PCL export: a `.minecraft` layout or a single directory.
    PJModpackFormatPCL,
    /// A full game directory with `libraries/` and `assets/`.
    PJModpackFormatFull,
    /// MCBBS `mcbbs.packmeta`.
    PJModpackFormatMCBBS,
    /// Only `mods/` and `config/`, no manifest.
    PJModpackFormatBare,
};

/// Everything the launcher could learn about an archive before installing it.
@interface PJModpackDescriptor : NSObject
@property(nonatomic, readonly) PJModpackFormat format;
/// Suggested instance name.
@property(nonatomic, readonly, copy) NSString *name;
/// Minecraft version, empty when it could not be determined.
@property(nonatomic, readonly, copy) NSString *minecraftVersion;
/// forge, neoforge, fabric, quilt or vanilla.
@property(nonatomic, readonly, copy) NSString *loader;
/// Exact loader version. Never a "latest" placeholder.
@property(nonatomic, readonly, copy) NSString *loaderVersion;
/// Common directory prefix inside the archive, empty when there is none.
@property(nonatomic, readonly, copy) NSString *rootPrefix;
/// The raw manifest, when the archive has one.
@property(nonatomic, readonly, copy) NSDictionary *manifest;
/// Normalised file list. CurseForge and Modrinth entries carry the platform
/// identifiers so the downloader can resolve them.
@property(nonatomic, readonly, copy) NSArray<NSDictionary *> *files;
/// Directory inside the archive that holds the overrides, empty when absent.
@property(nonatomic, readonly, copy) NSString *overridesPath;
/// Loader dependencies, keyed by loader name.
@property(nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *dependencies;
/// YES when the version and the loader could be determined.
@property(nonatomic, readonly) BOOL isResolved;
/// Human readable name of the detected format.
@property(nonatomic, readonly, copy) NSString *formatName;
@end

/// Recognises an imported archive and prepares its content.
///
/// The launcher used to extract an archive without looking at it, so a modpack
/// arrived without a Minecraft version and without a loader, and the instance
/// could not start. See PLAN_v1.8.md P3-01 to P3-05.
@interface PocketJModpackImporter : NSObject

/// Inspect an archive without extracting it.
+ (nullable PJModpackDescriptor *)inspectArchiveAtPath:(NSString *)path
                                                   error:(NSError **)error;

/// Extract an archive into an instance directory, applying the path rules:
/// the common root prefix is stripped, `./` and `__MACOSX` are ignored, and
/// path traversal, symlinks, encrypted entries and oversized archives are
/// rejected with a precise reason.
+ (BOOL)extractArchiveAtPath:(NSString *)path
                  toDirectory:(NSString *)directory
                   descriptor:(nullable PJModpackDescriptor *)descriptor
                        error:(NSError **)error;

/// Detect the format of an already extracted directory.
+ (PJModpackFormat)formatOfDirectory:(NSString *)directory;

/// Read the Minecraft version and the loader from a `versions/` tree.
+ (nullable NSDictionary *)inferVersionFromVersionsRoot:(NSString *)versionsRoot;

/// Fill the missing Minecraft version and loader of a descriptor from the
/// extracted instance. Safe to call more than once.
+ (void)resolveDescriptor:(PJModpackDescriptor *)descriptor
               inDirectory:(NSString *)directory;

/// The display name for a detected format.
+ (NSString *)nameForFormat:(PJModpackFormat)format;

@end

NS_ASSUME_NONNULL_END
