#import <Foundation/Foundation.h>
#import "ModpackAPI.h"

@class ModrinthAPI;

@interface CurseForgeAPI : ModpackAPI

/// Optional API key override (primarily for isolated tests; defaults to build-time secret).
@property(nonatomic, copy) NSString *apiKeyOverride;
/// Optional Modrinth provider used for Stage 5 exact-SHA1 cross-platform resolution.
@property(nonatomic, strong) ModrinthAPI *modrinthFallbackAPI;
/// Whether Stage 5 exact-SHA1 cross-platform lookup on Modrinth is enabled. Defaults to YES.
@property(nonatomic) BOOL allowCrossPlatformHashLookup;

/// Map CurseForge Minecraft classId (6=mods, 12=resourcepacks, 6552=shaderpacks,
/// 6945=datapacks, 17=saves) to its target subdirectory under the instance game directory.
+ (NSString *)targetSubdirectoryForClassID:(NSInteger)classID fileName:(NSString *)fileName;

/// Build the official CurseForge file page URL for a restricted file.
+ (NSString *)downloadPageURLForProjectID:(id)projectID
                                   fileID:(id)fileID
                               websiteURL:(NSString *)websiteURL;

/// Stage 6/7 helper: match user-selected files or folders against pending manual imports,
/// verify hashes (rejecting wrong versions), atomically install matched files into destPath,
/// and populate the verified content cache for future installs.
/// Returns @{ @"imported": [...], @"remaining": [...], @"mismatched": [...], @"unmatched": [...] }.
+ (NSDictionary *)matchAndImportLocalFiles:(NSArray<NSString *> *)localFilePaths
                      againstManualImports:(NSArray<NSDictionary *> *)manualImports
                           toGameDirectory:(NSString *)destPath
                                 cacheRoot:(NSString *)cacheRoot;

/// Stage 1/6 helper: resolve any pending manual imports already present in the verified
/// content cache or destination directory.
+ (NSArray<NSDictionary *> *)resolveCachedManualImports:(NSArray<NSDictionary *> *)manualImports
                                        toGameDirectory:(NSString *)destPath
                                              cacheRoot:(NSString *)cacheRoot
                                              remaining:(NSArray<NSDictionary *> **)remainingOut;

@end
