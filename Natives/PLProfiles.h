#import <Foundation/Foundation.h>

@interface PLProfiles : NSObject

@property(nonatomic) NSString *profilePath;
@property(nonatomic) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSString *> *> *> *profileDict;

+ (PLProfiles *)current;
+ (void)updateCurrent;

//+ (id)profile:(NSMutableDictionary *)profile resolveKey:(id)key;
+ (NSString *)resolveKeyForCurrentProfile:(id)key;

- (id)initWithCurrentInstance;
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
