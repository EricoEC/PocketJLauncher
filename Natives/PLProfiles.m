#include "PocketJEnvironment.h"
#import "LauncherPreferences.h"
#import "PLProfiles.h"
#import "PocketJSharedResources.h"
#import "utils.h"

static PLProfiles* current;

@interface PLProfiles()
@property(nonatomic, copy) NSString *instanceRootPath;
@end

@implementation PLProfiles

+ (id)defaultProfiles {
    return @{
        @"profiles": @{
            @"(Default)": @{
                @"name": @"(Default)",
                @"lastVersionId": @"latest-release"
            }
        },
        @"selectedProfile": @"(Default)"
    }.mutableCopy;
}

+ (PLProfiles *)current {
    if (!current) {
        [self updateCurrent];
    }
    return current;
}

+ (void)updateCurrent {
    current = [[PLProfiles alloc] initWithCurrentInstance];
}

+ (id)profile:(NSDictionary *)profile resolveKey:(id)key {
    NSString *value = [profile isKindOfClass:NSDictionary.class] ? profile[key] : nil;
    if ([value isKindOfClass:NSString.class] && value.length > 0) {
        //NSDebugLog(@"[PLProfiles] Applying %@: \"%@\"", key, value);
        return value;
    }

    NSDictionary *valueDefaults = @{
        @"javaVersion": @"0",
        @"gameDir": @"."
    };
    if (valueDefaults[key]) {
        return valueDefaults[key];
    }

    NSDictionary *prefDefaults = @{
        @"defaultTouchCtrl": @"control.default_ctrl",
        @"defaultGamepadCtrl": @"control.default_gamepad_ctrl",
        @"javaArgs": @"java.java_args",
        @"renderer": @"video.renderer"
    };
    return getPrefObject(prefDefaults[key]);
}

+ (id)resolveKeyForCurrentProfile:(id)key {
    return [self profile:self.current.selectedProfile resolveKey:key];
}

- (instancetype)initWithInstancePath:(NSString *)instancePath {
    self = [super init];
    if (self) {
        self.instanceRootPath = instancePath.stringByStandardizingPath ?: @"";
        self.profilePath = [self.instanceRootPath stringByAppendingPathComponent:@"launcher_profiles.json"];
        self.profileDict = parseJSONFromFile(self.profilePath);
        if (![self.profileDict isKindOfClass:NSDictionary.class] ||
            self.profileDict[@"NSErrorObject"]) {
            self.profileDict = PLProfiles.defaultProfiles;
        } else if (![self.profileDict isKindOfClass:NSMutableDictionary.class]) {
            self.profileDict = [self.profileDict mutableCopy];
        }
    }
    return self;
}

- (id)initWithCurrentInstance {
    self = [super init];
    const char *gameDirEnv = PocketJGetEnv("POCKETJ_GAME_DIR");
    self.instanceRootPath = gameDirEnv ? @(gameDirEnv) : @"";
    if (self.instanceRootPath.length) {
        [PocketJSharedResources reconnectSharedLinksForInstance:self.instanceRootPath inHome:nil];
    }
    self.profilePath = [self.instanceRootPath stringByAppendingPathComponent:@"launcher_profiles.json"];
    self.profileDict = parseJSONFromFile(self.profilePath);
    if (![self.profileDict isKindOfClass:NSDictionary.class] ||
        self.profileDict[@"NSErrorObject"]) {
        self.profileDict = PLProfiles.defaultProfiles;
        // Save bootstrap profiles only inside a real instance. When every
        // instance has been deleted, POCKETJ_GAME_DIR intentionally points to
        // no directory and must not recreate a placeholder.
        BOOL isDirectory = NO;
        NSString *parent = self.profilePath.stringByDeletingLastPathComponent;
        if ([NSFileManager.defaultManager fileExistsAtPath:parent
                                               isDirectory:&isDirectory] &&
            isDirectory) {
            [self save];
        }
    } else if (![self.profileDict isKindOfClass:NSMutableDictionary.class]) {
        self.profileDict = [self.profileDict mutableCopy];
    }

    return self;
}

- (id)profiles {
    id profiles = self.profileDict[@"profiles"];
    if (![profiles isKindOfClass:NSDictionary.class]) {
        profiles = @{};
    }
    if (![profiles isKindOfClass:NSMutableDictionary.class]) {
        // The bootstrap profiles are literal dictionaries. Replace them with a
        // mutable copy so a caller can add or change an entry.
        profiles = [profiles mutableCopy];
        self.profileDict[@"profiles"] = profiles;
    }
    return profiles;
}

- (NSArray<NSString *> *)sortedProfileNames {
    NSArray<NSString *> *names = [self.profiles.allKeys
        sortedArrayUsingSelector:@selector(compare:)];
    return names ?: @[];
}

- (id)selectedProfile {
    NSString *name = self.selectedProfileName;
    if (name.length == 0) return nil;
    id profile = self.profiles[name];
    if (![profile isKindOfClass:NSDictionary.class]) return nil;
    if (![profile isKindOfClass:NSMutableDictionary.class]) {
        // Keep the mutable copy, so an in-place write is not thrown away.
        profile = [profile mutableCopy];
        self.profiles[name] = profile;
    }
    return profile;
}

- (NSString *)instanceUUID {
    id stored = self.profileDict[@"pocketjInstanceUUID"];
    if ([stored isKindOfClass:NSString.class] && [stored length] > 0) {
        return stored;
    }
    if (self.instanceRootPath.length > 0) {
        NSString *legacyIDPath = [self.instanceRootPath stringByAppendingPathComponent:@".pocketj-instance-id"];
        NSString *legacy = [NSString stringWithContentsOfFile:legacyIDPath encoding:NSUTF8StringEncoding error:NULL];
        legacy = [legacy stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (legacy.length > 0) return legacy;
    }
    return nil;
}

- (NSString *)ensureInstanceUUID {
    NSString *existing = [self instanceUUID];
    if (!existing.length) {
        existing = NSUUID.UUID.UUIDString;
    }
    self.profileDict[@"pocketjInstanceUUID"] = (id)existing;
    return existing;
}

- (NSString *)activeVariantID {
    NSDictionary *profile = self.selectedProfile;
    id active = profile[@"pocketjActiveVariant"];
    if ([active isKindOfClass:NSString.class] && [active length] > 0) {
        return active;
    }
    NSString *loader = [profile[@"pocketjLoader"] isKindOfClass:NSString.class]
        ? [profile[@"pocketjLoader"] lowercaseString] : @"vanilla";
    NSString *loaderVersion = [profile[@"pocketjLoaderVersion"] isKindOfClass:NSString.class]
        ? profile[@"pocketjLoaderVersion"] : @"";
    if ([loader isEqualToString:@"vanilla"] || !loaderVersion.length) {
        return loader.length ? loader : @"vanilla";
    }
    return [NSString stringWithFormat:@"%@-%@", loader, loaderVersion];
}

- (BOOL)applyVariantDescriptor:(NSDictionary *)descriptor save:(BOOL)save {
    if (![descriptor isKindOfClass:NSDictionary.class]) return NO;
    NSString *name = self.selectedProfileName;
    if (!name.length) {
        name = self.sortedProfileNames.firstObject ?: @"(Default)";
        self.profileDict[@"selectedProfile"] = (id)name;
    }
    NSMutableDictionary *profile = [self.profiles[name] isKindOfClass:NSDictionary.class]
        ? [self.profiles[name] mutableCopy] : [NSMutableDictionary dictionary];
    if (![profile[@"name"] length]) {
        profile[@"name"] = name;
    }

    [self ensureInstanceUUID];
    NSArray<NSString *> *directKeys = @[
        @"pocketjMinecraftVersion",
        @"pocketjLoader",
        @"pocketjLoaderVersion",
        @"pocketjActiveVariant",
        @"lastVersionId",
        @"gameDir",
        @"pocketjLoaderInstallPending",
    ];
    for (NSString *key in directKeys) {
        if (descriptor[key] != nil) {
            profile[key] = descriptor[key];
        }
    }
    if ([descriptor[@"launchOverrides"] isKindOfClass:NSDictionary.class]) {
        [profile addEntriesFromDictionary:descriptor[@"launchOverrides"]];
    }

    self.profiles[name] = profile;
    if (save) {
        [self save];
    }
    return YES;
}

- (BOOL)updateSelectedProfileWithValues:(NSDictionary *)values {
    return [self updateProfileNamed:self.selectedProfileName values:values];
}

- (BOOL)updateProfileNamed:(NSString *)name values:(NSDictionary *)values {
    if (!name.length || ![values isKindOfClass:NSDictionary.class] || !values.count) {
        return NO;
    }
    NSMutableDictionary *profile = [self.profiles[name] isKindOfClass:NSDictionary.class]
        ? [self.profiles[name] mutableCopy] : [NSMutableDictionary dictionary];
    [profile addEntriesFromDictionary:values];
    self.profiles[name] = profile;
    [self save];
    return YES;
}

- (NSString *)selectedProfileName {
    id name = self.profileDict[@"selectedProfile"];
    return [name isKindOfClass:NSString.class] ? name : nil;
}

- (void)setSelectedProfileName:(NSString *)name {
    self.profileDict[@"selectedProfile"] = (id)name;
    [self save];
}

- (void)backupOriginalProfilesIfNeeded {
    if (!self.profilePath.length) return;
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager fileExistsAtPath:self.profilePath]) return;
    NSString *parent = self.profilePath.stringByDeletingLastPathComponent;
    NSString *backupDir = [parent stringByAppendingPathComponent:@".pocketj/backups"];
    NSString *backupPath = [backupDir stringByAppendingPathComponent:@"launcher_profiles.original.json"];
    if ([manager fileExistsAtPath:backupPath]) return;
    if ([manager createDirectoryAtPath:backupDir withIntermediateDirectories:YES attributes:nil error:NULL]) {
        [manager copyItemAtPath:self.profilePath toPath:backupPath error:NULL];
    }
}

- (void)save {
    [self backupOriginalProfilesIfNeeded];
    saveJSONToFile(self.profileDict, self.profilePath);
}

@end
