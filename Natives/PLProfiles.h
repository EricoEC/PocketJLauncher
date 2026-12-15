#import <Foundation/Foundation.h>

@interface PLProfiles : NSObject

@property(nonatomic) NSString *profilePath;
@property(nonatomic) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSString *> *> *> *profileDict;

+ (PLProfiles *)current;
+ (void)updateCurrent;

+ (id)profile:(NSDictionary *)profile resolveKey:(id)key;
+ (NSString *)resolveKeyForCurrentProfile:(id)key;

- (id)initWithCurrentInstance;
/// Loads profiles bound strictly to `instancePath` without reading or mutating
/// global `POCKETJ_GAME_DIR` or `PLProfiles.current`. Non-destructive on init.
- (instancetype)initWithInstancePath:(NSString *)instancePath;

- (NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSString *> *> *)profiles;

/// The selected profile.
///
/// The returned dictionary is always mutable and is stored back, so a caller
/// may write into it and save the file. The bootstrap profiles are literal
/// dictionaries and were immutable, which silently dropped every write that
/// happened before the instance was saved once.
- (NSMutableDictionary<NSString *, NSString *> *)selectedProfile;
/// Profile names in a stable order.
///
/// `NSDictionary.allKeys` has no defined order and can change between two
/// calls, so a picker that computes a row from `allKeys` and reads the name
/// from `allValues` jumps to another profile. That switched the selected
/// instance on its own.
- (NSArray<NSString *> *)sortedProfileNames;
- (NSString *)selectedProfileName;
- (void)setSelectedProfileName:(NSString *)name;

/// Stable UUID decoupled from the mutable instance folder or display name.
- (NSString *)instanceUUID;
/// Ensures a stable UUID exists on `profileDict` (reusing `.pocketj-instance-id`
/// if present) without saving until requested.
- (NSString *)ensureInstanceUUID;
/// Currently active runtime variant identifier declared on the selected profile.
- (NSString *)activeVariantID;

/// Atomically applies component/variant fields (`pocketjMinecraftVersion`,
/// `pocketjLoader`, `pocketjLoaderVersion`, `pocketjActiveVariant`,
/// `lastVersionId`, `gameDir`, `pocketjLoaderInstallPending`, plus optional
/// `launchOverrides`) to the selected profile while preserving unrelated keys.
- (BOOL)applyVariantDescriptor:(NSDictionary *)descriptor save:(BOOL)save;

/// Write values into the selected profile and save the file.
///
/// This is the only supported way to change the profile. It replaces the
/// nested profile with a mutable copy first, so it also works for a profile
/// that still comes from the bootstrap defaults.
/// Returns NO when there is no selected profile.
- (BOOL)updateSelectedProfileWithValues:(NSDictionary *)values;

/// Write values into the named profile and save the file.
- (BOOL)updateProfileNamed:(NSString *)name values:(NSDictionary *)values;

- (void)save;

@end
