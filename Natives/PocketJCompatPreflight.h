#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef NS_ENUM(NSInteger, PJCompatSeverity) {
    PJCompatSeverityInfo = 0,
    PJCompatSeverityWarning = 1,
    PJCompatSeverityCritical = 2,
};

/// One compatibility finding for an instance.
@interface PJCompatIssue : NSObject
@property(nonatomic, readonly) PJCompatSeverity severity;
/// Stable identifier, for example "sodium-lwjgl".
@property(nonatomic, readonly, copy) NSString *identifier;
/// Short title for the dialog.
@property(nonatomic, readonly, copy) NSString *title;
/// What is wrong.
@property(nonatomic, readonly, copy) NSString *detail;
/// What the user can do about it.
@property(nonatomic, readonly, copy) NSString *suggestion;

- (instancetype)initWithSeverity:(PJCompatSeverity)severity
                        identifier:(NSString *)identifier
                             title:(NSString *)title
                            detail:(NSString *)detail
                        suggestion:(NSString *)suggestion;
@end

/// Checks a Minecraft instance before it is launched.
///
/// The rules cover the combinations that are known to break on iOS: the
/// renderer and the mod list, the LWJGL version the game expects, and the
/// Java version the Minecraft release needs. See PLAN_v1.8.md P0-05, P0-10
/// and P0-14.
@interface PocketJCompatPreflight : NSObject

+ (instancetype)shared;

/// The LWJGL version the given Minecraft release expects.
/// 1.20.1 and older use 3.3.1, 1.20.5 up to 1.21.x use 3.3.3 and the 26.x
/// line uses the SDL3 based 3.4.1 bindings.
+ (NSString *)requiredLWJGLVersionForMinecraftVersion:(NSString *)minecraftVersion;

/// The LWJGL the launcher actually loads for that release.
+ (NSString *)activeLWJGLVersionForMinecraftVersion:(NSString *)minecraftVersion;
/// The LWJGL version an instance uses. A pinned version of the instance wins
/// over the manifest, and the manifest wins over the mapping table.
+ (NSString *)resolvedLWJGLVersionForMinecraftVersion:(NSString *)minecraftVersion
                                    declaredInManifest:(nullable NSDictionary *)manifest
                                        pinnedVersion:(nullable NSString *)pinnedVersion;

/// The Java version the given Minecraft release needs.
+ (NSInteger)requiredJavaVersionForMinecraftVersion:(NSString *)minecraftVersion;

/// File names of the mod jars inside a game directory.
+ (NSArray<NSString *> *)installedModNamesInGameDirectory:(NSString *)gameDirectory;

/// YES when Sodium is installed and the active LWJGL does not match the one
/// Sodium requires. The launcher then disables Sodium's own version check.
+ (BOOL)needsSodiumLWJGLBypassInGameDirectory:(NSString *)gameDirectory
                              minecraftVersion:(NSString *)minecraftVersion
                                pinnedVersion:(nullable NSString *)pinnedVersion;

/// Every finding for an instance. An empty result means nothing is known to
/// be wrong.
+ (NSArray<PJCompatIssue *> *)checkGameDirectory:(NSString *)gameDirectory
                                 minecraftVersion:(NSString *)minecraftVersion
                                          loader:(NSString *)loader
                                   loaderVersion:(NSString *)loaderVersion
                                        renderer:(NSString *)renderer;

/// The findings that must be shown to the user, most severe first.
+ (NSArray<PJCompatIssue *> *)userVisibleIssues:(NSArray<PJCompatIssue *> *)issues;

@end

NS_ASSUME_NONNULL_END
