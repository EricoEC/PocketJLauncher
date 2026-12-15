#import "PJInstanceSnapshot.h"

static NSString *const PJInstanceSnapshotErrorDomain = @"PocketJ.InstanceSnapshot";

static NSDictionary *PJSnapshotReadJSON(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

static id PJSnapshotDeepImmutableCopy(id object) {
    if ([object isKindOfClass:NSDictionary.class]) {
        NSMutableDictionary *copy = [NSMutableDictionary dictionaryWithCapacity:[object count]];
        for (id key in object) {
            copy[[key copy]] = PJSnapshotDeepImmutableCopy(object[key]);
        }
        return [copy copy];
    }
    if ([object isKindOfClass:NSArray.class]) {
        NSMutableArray *copy = [NSMutableArray arrayWithCapacity:[object count]];
        for (id item in object) {
            [copy addObject:PJSnapshotDeepImmutableCopy(item)];
        }
        return [copy copy];
    }
    return [object respondsToSelector:@selector(copyWithZone:)] ? [object copy] : object;
}

static NSString *PJSnapshotSanitizeRelativeDir(NSString *raw) {
    if (![raw isKindOfClass:NSString.class] || raw.length == 0) return @".";
    NSString *trimmed = [raw stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (!trimmed.length || [trimmed isEqualToString:@"."]) return @".";
    if ([trimmed hasPrefix:@"/"] || [trimmed hasPrefix:@"\\"] || [trimmed containsString:@"\\"]) return @".";
    for (NSString *component in [trimmed pathComponents]) {
        if ([component isEqualToString:@".."]) return @".";
    }
    return trimmed;
}

@interface PJInstanceSnapshot ()
@property(nonatomic, copy, readwrite) NSString *instanceUUID;
@property(nonatomic, copy, readwrite) NSString *instanceName;
@property(nonatomic, copy, readwrite) NSString *instancePath;
@property(nonatomic, copy, readwrite) NSString *relativeGameDirectory;
@property(nonatomic, copy, readwrite) NSString *gameDirectory;
@property(nonatomic, copy, readwrite) NSString *profileName;
@property(nonatomic, copy, readwrite) NSString *minecraftVersion;
@property(nonatomic, copy, readwrite) NSString *loader;
@property(nonatomic, copy, readwrite) NSString *loaderVersion;
@property(nonatomic, copy, readwrite) NSString *versionID;
@property(nonatomic, copy, readwrite) NSString *activeVariantID;
@property(nonatomic, copy, readwrite) NSDictionary<NSString *, id> *profileSnapshot;
@property(nonatomic, strong, readwrite) NSDate *capturedAt;
@end

@implementation PJInstanceSnapshot

+ (nullable instancetype)snapshotForInstanceNamed:(NSString *)instanceName
                                    instancesRoot:(NSString *)instancesRoot {
    if (!instanceName.length || !instancesRoot.length) return nil;
    if ([instanceName isEqualToString:@"."] || [instanceName isEqualToString:@".."] ||
        [instanceName containsString:@"/"] || [instanceName containsString:@"\\"]) {
        return nil;
    }
    NSString *path = [instancesRoot stringByAppendingPathComponent:instanceName];
    return [self snapshotForInstanceAtPath:path name:instanceName];
}

+ (nullable instancetype)snapshotForInstanceAtPath:(NSString *)instancePath
                                              name:(nullable NSString *)name {
    if (!instancePath.length) return nil;
    NSString *stdPath = instancePath.stringByStandardizingPath;
    BOOL isDir = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:stdPath isDirectory:&isDir] || !isDir) {
        return nil;
    }

    NSDictionary *instanceJSON = PJSnapshotReadJSON([stdPath stringByAppendingPathComponent:@"instance.json"])
        ?: PJSnapshotReadJSON([stdPath stringByAppendingPathComponent:@".pocketj/instance.json"]);
    NSDictionary *profilesDB = PJSnapshotReadJSON([stdPath stringByAppendingPathComponent:@"launcher_profiles.json"]);
    NSString *selectedName = [profilesDB[@"selectedProfile"] isKindOfClass:NSString.class]
        ? profilesDB[@"selectedProfile"] : @"";
    NSDictionary *profiles = [profilesDB[@"profiles"] isKindOfClass:NSDictionary.class]
        ? profilesDB[@"profiles"] : nil;
    NSDictionary *profile = [profiles[selectedName] isKindOfClass:NSDictionary.class]
        ? profiles[selectedName] : nil;
    if (!profile && profiles.count > 0) {
        NSString *firstKey = [[profiles.allKeys sortedArrayUsingSelector:@selector(compare:)] firstObject];
        if ([profiles[firstKey] isKindOfClass:NSDictionary.class]) {
            selectedName = firstKey;
            profile = profiles[firstKey];
        }
    }

    // Resolve stable UUID read-only without mutating disk.
    NSString *uuid = [instanceJSON[@"instanceUUID"] isKindOfClass:NSString.class] ? instanceJSON[@"instanceUUID"] : nil;
    if (!uuid.length && [profilesDB[@"pocketjInstanceUUID"] isKindOfClass:NSString.class]) {
        uuid = profilesDB[@"pocketjInstanceUUID"];
    }
    if (!uuid.length) {
        NSString *legacyID = [NSString stringWithContentsOfFile:[stdPath stringByAppendingPathComponent:@".pocketj-instance-id"]
                                                       encoding:NSUTF8StringEncoding
                                                          error:NULL];
        uuid = [legacyID stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    }
    if (!uuid.length) {
        uuid = [NSString stringWithFormat:@"legacy-%@", stdPath.lastPathComponent];
    }

    NSString *resolvedName = name.length ? name :
        ([instanceJSON[@"name"] isKindOfClass:NSString.class] && [instanceJSON[@"name"] length]
         ? instanceJSON[@"name"] : stdPath.lastPathComponent);

    NSString *versionID = [profile[@"lastVersionId"] isKindOfClass:NSString.class] ? profile[@"lastVersionId"] : @"";
    NSString *lowerVersion = versionID.lowercaseString;
    NSString *explicitLoader = [profile[@"pocketjLoader"] isKindOfClass:NSString.class]
        ? [profile[@"pocketjLoader"] lowercaseString] : @"";
    NSArray *knownLoaders = @[@"vanilla", @"fabric", @"forge", @"neoforge", @"quilt"];
    NSString *loader = [knownLoaders containsObject:explicitLoader]
        ? explicitLoader
        : ([lowerVersion containsString:@"neoforge"] ? @"neoforge"
           : ([lowerVersion containsString:@"fabric"] ? @"fabric"
              : ([lowerVersion containsString:@"quilt"] ? @"quilt"
                 : ([lowerVersion containsString:@"forge"] ? @"forge" : @"vanilla"))));

    NSString *loaderVersion = [profile[@"pocketjLoaderVersion"] isKindOfClass:NSString.class]
        ? profile[@"pocketjLoaderVersion"] : @"";

    NSString *mcVersion = [profile[@"pocketjMinecraftVersion"] isKindOfClass:NSString.class]
        ? profile[@"pocketjMinecraftVersion"] : @"";
    if (!mcVersion.length && [instanceJSON[@"minecraftVersion"] isKindOfClass:NSString.class]) {
        mcVersion = instanceJSON[@"minecraftVersion"];
    }
    if (!mcVersion.length && versionID.length && ![versionID containsString:@"/"]) {
        NSString *vJsonPath = [[[stdPath stringByAppendingPathComponent:@"versions"]
            stringByAppendingPathComponent:versionID]
            stringByAppendingPathComponent:[versionID stringByAppendingPathExtension:@"json"]];
        NSDictionary *vJson = PJSnapshotReadJSON(vJsonPath);
        if ([vJson[@"inheritsFrom"] isKindOfClass:NSString.class]) {
            mcVersion = vJson[@"inheritsFrom"];
        } else if ([loader isEqualToString:@"vanilla"]) {
            mcVersion = versionID;
        }
    }

    NSString *activeVariant = [instanceJSON[@"activeVariantID"] isKindOfClass:NSString.class]
        ? instanceJSON[@"activeVariantID"] : @"";
    if (!activeVariant.length && [profile[@"pocketjActiveVariant"] isKindOfClass:NSString.class]) {
        activeVariant = profile[@"pocketjActiveVariant"];
    }
    if (!activeVariant.length) {
        activeVariant = [loader isEqualToString:@"vanilla"]
            ? @"vanilla"
            : (loaderVersion.length ? [NSString stringWithFormat:@"%@-%@", loader, loaderVersion] : loader);
    }

    NSString *rawGameDir = [profile[@"gameDir"] isKindOfClass:NSString.class] ? profile[@"gameDir"] : nil;
    if (!rawGameDir.length && [instanceJSON[@"relativeGameDir"] isKindOfClass:NSString.class]) {
        rawGameDir = instanceJSON[@"relativeGameDir"];
    }
    NSString *relativeGameDir = PJSnapshotSanitizeRelativeDir(rawGameDir);
    NSString *resolvedGameDir = [relativeGameDir isEqualToString:@"."]
        ? stdPath
        : [[stdPath stringByAppendingPathComponent:relativeGameDir] stringByStandardizingPath];

    PJInstanceSnapshot *snapshot = [PJInstanceSnapshot new];
    snapshot.instanceUUID = uuid;
    snapshot.instanceName = resolvedName;
    snapshot.instancePath = stdPath;
    snapshot.relativeGameDirectory = relativeGameDir;
    snapshot.gameDirectory = resolvedGameDir;
    snapshot.profileName = selectedName ?: @"";
    snapshot.minecraftVersion = mcVersion ?: @"";
    snapshot.loader = loader ?: @"vanilla";
    snapshot.loaderVersion = loaderVersion ?: @"";
    snapshot.versionID = versionID ?: @"";
    snapshot.activeVariantID = activeVariant ?: @"vanilla";
    snapshot.profileSnapshot = profile ? PJSnapshotDeepImmutableCopy(profile) : @{};
    snapshot.capturedAt = [NSDate date];
    return snapshot;
}

- (id)copyWithZone:(NSZone *)zone {
    return self;
}

#pragma mark - Bound Paths

- (NSString *)versionsDirectory {
    return [self.instancePath stringByAppendingPathComponent:@"versions"];
}

- (NSString *)modsDirectory {
    return [self.gameDirectory stringByAppendingPathComponent:@"mods"];
}

- (NSString *)configDirectory {
    return [self.gameDirectory stringByAppendingPathComponent:@"config"];
}

- (NSString *)savesDirectory {
    return [self.gameDirectory stringByAppendingPathComponent:@"saves"];
}

- (NSString *)profilesFilePath {
    return [self.instancePath stringByAppendingPathComponent:@"launcher_profiles.json"];
}

- (NSString *)instanceMetadataPath {
    return [self.instancePath stringByAppendingPathComponent:@"instance.json"];
}

- (NSString *)componentsMetadataPath {
    return [self.instancePath stringByAppendingPathComponent:@"components.json"];
}

- (NSString *)variantsRootDirectory {
    return [self.instancePath stringByAppendingPathComponent:@"variants"];
}

- (nullable NSString *)resolvedPathInsideRoot:(NSString *)root
                              forRelativePath:(NSString *)relativePath
                                        error:(NSError **)error {
    if (!relativePath.length || [relativePath hasPrefix:@"/"] || [relativePath hasPrefix:@"\\"] ||
        [relativePath containsString:@"\\"]) {
        if (error) {
            *error = [NSError errorWithDomain:PJInstanceSnapshotErrorDomain
                                         code:1
                                     userInfo:@{NSLocalizedDescriptionKey: @"目标相对路径不安全。"}];
        }
        return nil;
    }
    for (NSString *component in [relativePath pathComponents]) {
        if ([component isEqualToString:@".."]) {
            if (error) {
                *error = [NSError errorWithDomain:PJInstanceSnapshotErrorDomain
                                             code:2
                                         userInfo:@{NSLocalizedDescriptionKey: @"拒绝越界路径。"}];
            }
            return nil;
        }
    }
    NSString *stdRoot = root.stringByStandardizingPath;
    NSString *candidate = [[stdRoot stringByAppendingPathComponent:relativePath] stringByStandardizingPath];
    NSString *prefix = [stdRoot hasSuffix:@"/"] ? stdRoot : [stdRoot stringByAppendingString:@"/"];
    if (![candidate isEqualToString:stdRoot] && ![candidate hasPrefix:prefix]) {
        if (error) {
            *error = [NSError errorWithDomain:PJInstanceSnapshotErrorDomain
                                         code:3
                                     userInfo:@{NSLocalizedDescriptionKey: @"路径逃逸出实例目录。"}];
        }
        return nil;
    }
    return candidate;
}

- (nullable NSString *)resolvedPathInsideInstanceForRelativePath:(NSString *)relativePath
                                                           error:(NSError **)error {
    return [self resolvedPathInsideRoot:self.instancePath forRelativePath:relativePath error:error];
}

- (nullable NSString *)resolvedPathInsideGameDirectoryForRelativePath:(NSString *)relativePath
                                                                error:(NSError **)error {
    return [self resolvedPathInsideRoot:self.gameDirectory forRelativePath:relativePath error:error];
}

@end
