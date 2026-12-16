#import "PJComponentResolver.h"

static NSString *const PJComponentResolverErrorDomain = @"PocketJ.ComponentResolver";

static NSDictionary *PJCompReadJSON(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

static BOOL PJCompSafeName(NSString *name) {
    if (![name isKindOfClass:NSString.class] || !name.length) return NO;
    if ([name isEqualToString:@"."] || [name isEqualToString:@".."]) return NO;
    if ([name containsString:@"/"] || [name containsString:@"\\"]) return NO;
    return [name rangeOfCharacterFromSet:NSCharacterSet.controlCharacterSet].location == NSNotFound;
}

static BOOL PJCompParseMCVersion(NSString *version, NSInteger *outMajor, NSInteger *outMinor, NSInteger *outPatch) {
    if (!version.length) return NO;
    NSRegularExpression *regex = [NSRegularExpression
        regularExpressionWithPattern:@"^([0-9]+)\\.([0-9]+)(?:\\.([0-9]+))?"
                             options:0
                               error:nil];
    NSTextCheckingResult *match = [regex firstMatchInString:version options:0 range:NSMakeRange(0, version.length)];
    if (!match) return NO;
    if (outMajor) *outMajor = [[version substringWithRange:[match rangeAtIndex:1]] integerValue];
    if (outMinor) *outMinor = [[version substringWithRange:[match rangeAtIndex:2]] integerValue];
    NSRange patchRange = [match rangeAtIndex:3];
    if (outPatch) *outPatch = patchRange.location != NSNotFound
        ? [[version substringWithRange:patchRange] integerValue] : 0;
    return YES;
}

#pragma mark - PJComponentSpec

@interface PJComponentSpec ()
@property(nonatomic, copy, readwrite) NSString *uid;
@property(nonatomic, copy, readwrite) NSString *kind;
@property(nonatomic, copy, readwrite) NSString *version;
@property(nonatomic, copy, readwrite, nullable) NSString *installedVersionID;
@property(nonatomic, readwrite) BOOL locked;
@end

@implementation PJComponentSpec

- (instancetype)initWithUID:(NSString *)uid
                       kind:(NSString *)kind
                    version:(NSString *)version
         installedVersionID:(nullable NSString *)installedVersionID
                     locked:(BOOL)locked {
    self = [super init];
    if (self) {
        _uid = uid.copy ?: @"";
        _kind = kind.lowercaseString.copy ?: @"";
        _version = version.copy ?: @"";
        _installedVersionID = installedVersionID.copy;
        _locked = locked;
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return self; }

- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
    NSMutableDictionary *dict = [@{
        @"uid": self.uid,
        @"kind": self.kind,
        @"version": self.version,
        @"locked": @(self.locked),
    } mutableCopy];
    if (self.installedVersionID.length) {
        dict[@"installedVersionID"] = self.installedVersionID;
    }
    return dict.copy;
}

@end

#pragma mark - PJRuntimeVariant

@implementation PJRuntimeVariant

+ (instancetype)variantWithMinecraftVersion:(NSString *)minecraftVersion
                                     loader:(NSString *)loader
                              loaderVersion:(nullable NSString *)loaderVersion
                            relativeGameDir:(nullable NSString *)relativeGameDir {
    NSString *normalizedLoader = loader.lowercaseString.length ? loader.lowercaseString : @"vanilla";
    if (![@[@"vanilla", @"fabric", @"forge", @"neoforge", @"quilt"] containsObject:normalizedLoader]) {
        normalizedLoader = @"vanilla";
    }
    NSString *cleanLoaderVersion = [normalizedLoader isEqualToString:@"vanilla"] ? @"" : (loaderVersion ?: @"");
    NSString *variantID = [PJComponentResolver canonicalVariantIDForLoader:normalizedLoader
                                                             loaderVersion:cleanLoaderVersion];
    NSString *display = [normalizedLoader isEqualToString:@"vanilla"]
        ? @"原版"
        : (cleanLoaderVersion.length
           ? [NSString stringWithFormat:@"%@ %@", [PJComponentResolver displayNameForLoader:normalizedLoader], cleanLoaderVersion]
           : [PJComponentResolver displayNameForLoader:normalizedLoader]);

    PJRuntimeVariant *variant = [PJRuntimeVariant new];
    variant.variantID = variantID;
    variant.displayName = display;
    variant.minecraftVersion = minecraftVersion ?: @"";
    variant.loader = normalizedLoader;
    variant.loaderVersion = cleanLoaderVersion;
    variant.versionID = [normalizedLoader isEqualToString:@"vanilla"] ? (minecraftVersion ?: @"") : @"";
    variant.relativeGameDir = relativeGameDir.length
        ? relativeGameDir
        : [NSString stringWithFormat:@"variants/%@", variantID];
    variant.sharedResourcePacks = NO;
    variant.sharedShaderPacks = NO;
    variant.sharedSaves = NO;
    variant.launchOverrides = @{};

    NSMutableArray *components = [NSMutableArray array];
    if (minecraftVersion.length) {
        [components addObject:@{@"uid": @"net.minecraft", @"kind": @"minecraft", @"version": minecraftVersion, @"locked": @YES}];
    }
    NSString *loaderUID = [PJComponentResolver componentUIDForLoader:normalizedLoader];
    if (loaderUID.length && cleanLoaderVersion.length) {
        [components addObject:@{@"uid": loaderUID, @"kind": normalizedLoader, @"version": cleanLoaderVersion, @"locked": @YES}];
    }
    variant.lockedComponents = components.copy;
    NSTimeInterval now = [[NSDate date] timeIntervalSince1970];
    variant.createdAt = now;
    variant.updatedAt = now;
    return variant;
}

- (nullable instancetype)initWithDictionary:(NSDictionary *)dictionary {
    if (![dictionary isKindOfClass:NSDictionary.class]) return nil;
    NSString *variantID = [dictionary[@"variantID"] isKindOfClass:NSString.class] ? dictionary[@"variantID"] : nil;
    if (!PJCompSafeName(variantID)) return nil;
    self = [super init];
    if (self) {
        _variantID = variantID.copy;
        _displayName = [dictionary[@"displayName"] isKindOfClass:NSString.class]
            ? [dictionary[@"displayName"] copy] : variantID.copy;
        _minecraftVersion = [dictionary[@"minecraftVersion"] isKindOfClass:NSString.class]
            ? [dictionary[@"minecraftVersion"] copy] : @"";
        NSString *loader = [dictionary[@"loader"] isKindOfClass:NSString.class]
            ? [dictionary[@"loader"] lowercaseString] : @"vanilla";
        _loader = [@[@"vanilla", @"fabric", @"forge", @"neoforge", @"quilt"] containsObject:loader]
            ? loader : @"vanilla";
        _loaderVersion = [dictionary[@"loaderVersion"] isKindOfClass:NSString.class]
            ? [dictionary[@"loaderVersion"] copy] : @"";
        _versionID = [dictionary[@"versionID"] isKindOfClass:NSString.class]
            ? [dictionary[@"versionID"] copy] : @"";
        NSString *rel = [dictionary[@"relativeGameDir"] isKindOfClass:NSString.class]
            ? dictionary[@"relativeGameDir"] : @"";
        if (!rel.length || [rel hasPrefix:@"/"] || [rel containsString:@".."]) {
            rel = [NSString stringWithFormat:@"variants/%@", variantID];
        }
        _relativeGameDir = rel.copy;
        _sharedResourcePacks = [dictionary[@"sharedResourcePacks"] boolValue];
        _sharedShaderPacks = [dictionary[@"sharedShaderPacks"] boolValue];
        _sharedSaves = [dictionary[@"sharedSaves"] boolValue];
        _launchOverrides = [dictionary[@"launchOverrides"] isKindOfClass:NSDictionary.class]
            ? [dictionary[@"launchOverrides"] copy] : @{};
        _lockedComponents = [dictionary[@"lockedComponents"] isKindOfClass:NSArray.class]
            ? [dictionary[@"lockedComponents"] copy] : @[];
        _createdAt = [dictionary[@"createdAt"] doubleValue];
        _updatedAt = [dictionary[@"updatedAt"] doubleValue];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone {
    return [[PJRuntimeVariant alloc] initWithDictionary:[self dictionaryRepresentation]];
}

- (NSDictionary<NSString *, id> *)dictionaryRepresentation {
    return @{
        @"variantID": self.variantID ?: @"vanilla",
        @"displayName": self.displayName ?: @"原版",
        @"minecraftVersion": self.minecraftVersion ?: @"",
        @"loader": self.loader ?: @"vanilla",
        @"loaderVersion": self.loaderVersion ?: @"",
        @"versionID": self.versionID ?: @"",
        @"relativeGameDir": self.relativeGameDir ?: @".",
        @"sharedResourcePacks": @(self.sharedResourcePacks),
        @"sharedShaderPacks": @(self.sharedShaderPacks),
        @"sharedSaves": @(self.sharedSaves),
        @"launchOverrides": self.launchOverrides ?: @{},
        @"lockedComponents": self.lockedComponents ?: @[],
        @"createdAt": @(self.createdAt),
        @"updatedAt": @(self.updatedAt),
    };
}

- (NSString *)resolvedGameDirectoryInInstancePath:(NSString *)instancePath {
    if (!self.relativeGameDir.length || [self.relativeGameDir isEqualToString:@"."]) {
        return instancePath.stringByStandardizingPath;
    }
    return [[instancePath stringByAppendingPathComponent:self.relativeGameDir] stringByStandardizingPath];
}

@end

#pragma mark - PJComponentResolver

@implementation PJComponentResolver

+ (NSArray<NSString *> *)primaryLoaderKinds {
    return @[@"fabric", @"forge", @"neoforge", @"quilt"];
}

+ (NSString *)componentUIDForLoader:(NSString *)loader {
    NSDictionary *map = @{
        @"fabric": @"net.fabricmc.fabric-loader",
        @"quilt": @"org.quiltmc.quilt-loader",
        @"forge": @"net.minecraftforge",
        @"neoforge": @"net.neoforged",
    };
    return map[loader.lowercaseString ?: @""] ?: @"";
}

+ (nullable NSString *)loaderForComponentUID:(NSString *)uid {
    NSDictionary *map = @{
        @"net.fabricmc.fabric-loader": @"fabric",
        @"org.quiltmc.quilt-loader": @"quilt",
        @"net.minecraftforge": @"forge",
        @"net.neoforged": @"neoforge",
    };
    return map[uid ?: @""];
}

+ (NSString *)displayNameForLoader:(NSString *)loader {
    NSDictionary *names = @{
        @"vanilla": @"原版",
        @"fabric": @"Fabric",
        @"forge": @"Forge",
        @"neoforge": @"NeoForge",
        @"quilt": @"Quilt",
    };
    return names[loader.lowercaseString ?: @""] ?: @"原版";
}

+ (NSString *)canonicalVariantIDForLoader:(NSString *)loader
                            loaderVersion:(nullable NSString *)loaderVersion {
    NSString *kind = loader.lowercaseString.length ? loader.lowercaseString : @"vanilla";
    if ([kind isEqualToString:@"vanilla"] || !loaderVersion.length) {
        return kind;
    }
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:
        @"abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789._-"];
    NSMutableString *sanitized = [NSMutableString stringWithCapacity:loaderVersion.length];
    for (NSUInteger i = 0; i < loaderVersion.length; i++) {
        unichar ch = [loaderVersion characterAtIndex:i];
        if ([allowed characterIsMember:ch]) {
            [sanitized appendFormat:@"%C", ch];
        } else {
            [sanitized appendString:@"-"];
        }
    }
    while ([sanitized hasPrefix:@"."]) {
        [sanitized deleteCharactersInRange:NSMakeRange(0, 1)];
    }
    return sanitized.length ? [NSString stringWithFormat:@"%@-%@", kind, sanitized] : kind;
}

+ (NSArray<NSString *> *)supportedLoadersForMinecraftVersion:(NSString *)minecraftVersion {
    NSMutableArray<NSString *> *supported = [NSMutableArray arrayWithObject:@"vanilla"];
    NSInteger major = 0, minor = 0, patch = 0;
    if (!PJCompParseMCVersion(minecraftVersion ?: @"", &major, &minor, &patch)) {
        // Snapshots (e.g. 25w14a) or unknown custom IDs: allow all modern loaders.
        [supported addObjectsFromArray:@[@"fabric", @"forge", @"neoforge", @"quilt"]];
        return supported.copy;
    }

    // Modern post-1.x year-based versioning (e.g. 26.x)
    if (major >= 26) {
        [supported addObjectsFromArray:@[@"fabric", @"neoforge", @"quilt", @"forge"]];
        return supported.copy;
    }

    if (major == 1) {
        if (minor >= 14) {
            [supported addObject:@"fabric"];
        }
        if (minor >= 1) {
            [supported addObject:@"forge"];
        }
        if (minor > 20 || (minor == 20 && patch >= 1)) {
            [supported addObject:@"neoforge"];
        }
        if (minor > 14 || (minor == 14 && patch >= 4)) {
            [supported addObject:@"quilt"];
        }
    }
    return supported.copy;
}

+ (BOOL)isLoader:(NSString *)loader supportedForMinecraftVersion:(NSString *)minecraftVersion {
    NSString *kind = loader.lowercaseString.length ? loader.lowercaseString : @"vanilla";
    return [[self supportedLoadersForMinecraftVersion:minecraftVersion] containsObject:kind];
}

+ (BOOL)validateSinglePrimaryLoaderInComponents:(NSArray<NSDictionary *> *)components
                                          error:(NSError **)error {
    NSMutableSet<NSString *> *foundPrimaryLoaders = [NSMutableSet set];
    for (NSDictionary *entry in components) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *kind = [entry[@"kind"] isKindOfClass:NSString.class] ? [entry[@"kind"] lowercaseString] : nil;
        if (!kind.length && [entry[@"uid"] isKindOfClass:NSString.class]) {
            kind = [self loaderForComponentUID:entry[@"uid"]];
        }
        if (kind.length && [[self primaryLoaderKinds] containsObject:kind]) {
            [foundPrimaryLoaders addObject:kind];
        }
    }
    if (foundPrimaryLoaders.count > 1) {
        if (error) {
            NSArray *sorted = [foundPrimaryLoaders.allObjects sortedArrayUsingSelector:@selector(compare:)];
            *error = [NSError errorWithDomain:PJComponentResolverErrorDomain
                                         code:10
                                     userInfo:@{NSLocalizedDescriptionKey: [NSString stringWithFormat:
                                         @"同一运行变体只能激活一种主加载器，不能同时启用 %@。",
                                         [sorted componentsJoinedByString:@" + "]]}];
        }
        return NO;
    }
    return YES;
}

+ (NSArray<PJComponentSpec *> *)resolveComponentsForInstanceAtPath:(NSString *)instancePath {
    if (!instancePath.length) return @[];
    NSMutableArray<PJComponentSpec *> *specs = [NSMutableArray array];

    // Prefer structured v1.8 components.json, then mmc-pack.json, then launcher_profiles.json.
    for (NSString *filename in @[@"components.json", @"mmc-pack.json"]) {
        NSDictionary *pack = PJCompReadJSON([instancePath stringByAppendingPathComponent:filename]);
        NSArray *entries = [pack[@"components"] isKindOfClass:NSArray.class] ? pack[@"components"] : nil;
        if (!entries.count) continue;
        for (NSDictionary *entry in entries) {
            if (![entry isKindOfClass:NSDictionary.class]) continue;
            NSString *uid = [entry[@"uid"] isKindOfClass:NSString.class] ? entry[@"uid"] : @"";
            NSString *version = [entry[@"version"] isKindOfClass:NSString.class] ? entry[@"version"] : @"";
            if (!uid.length || !version.length) continue;
            NSString *kind = ([uid isEqualToString:@"net.minecraft"] || [uid isEqualToString:@"minecraft"])
                ? @"minecraft" : ([self loaderForComponentUID:uid] ?: (entry[@"kind"] ?: @"custom"));
            NSString *installedID = [entry[@"installedVersionID"] isKindOfClass:NSString.class]
                ? entry[@"installedVersionID"] : nil;
            [specs addObject:[[PJComponentSpec alloc] initWithUID:uid
                                                             kind:kind
                                                          version:version
                                               installedVersionID:installedID
                                                           locked:[entry[@"locked"] boolValue]]];
        }
        if (specs.count > 0) return specs.copy;
    }

    NSDictionary *profilesDB = PJCompReadJSON([instancePath stringByAppendingPathComponent:@"launcher_profiles.json"]);
    NSString *selected = [profilesDB[@"selectedProfile"] isKindOfClass:NSString.class] ? profilesDB[@"selectedProfile"] : @"";
    NSDictionary *profile = [profilesDB[@"profiles"] isKindOfClass:NSDictionary.class]
        ? profilesDB[@"profiles"][selected] : nil;
    if ([profile isKindOfClass:NSDictionary.class]) {
        NSString *mc = [profile[@"pocketjMinecraftVersion"] isKindOfClass:NSString.class]
            ? profile[@"pocketjMinecraftVersion"] : profile[@"lastVersionId"];
        if ([mc isKindOfClass:NSString.class] && mc.length) {
            [specs addObject:[[PJComponentSpec alloc] initWithUID:@"net.minecraft"
                                                             kind:@"minecraft"
                                                          version:mc
                                               installedVersionID:mc
                                                           locked:YES]];
        }
        NSString *loader = [profile[@"pocketjLoader"] isKindOfClass:NSString.class]
            ? [profile[@"pocketjLoader"] lowercaseString] : @"vanilla";
        NSString *loaderVersion = [profile[@"pocketjLoaderVersion"] isKindOfClass:NSString.class]
            ? profile[@"pocketjLoaderVersion"] : @"";
        NSString *uid = [self componentUIDForLoader:loader];
        if (uid.length && loaderVersion.length) {
            [specs addObject:[[PJComponentSpec alloc] initWithUID:uid
                                                             kind:loader
                                                          version:loaderVersion
                                               installedVersionID:profile[@"lastVersionId"]
                                                           locked:YES]];
        }
    }
    return specs.copy;
}

+ (nullable NSString *)installedVersionIDInVersionsDirectory:(NSString *)versionsDir
                                            minecraftVersion:(NSString *)minecraftVersion
                                                      loader:(NSString *)loader
                                               loaderVersion:(nullable NSString *)loaderVersion {
    if (!versionsDir.length || !minecraftVersion.length) return nil;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *kind = loader.lowercaseString.length ? loader.lowercaseString : @"vanilla";

    if ([kind isEqualToString:@"vanilla"]) {
        if (!PJCompSafeName(minecraftVersion)) return nil;
        NSString *dir = [versionsDir stringByAppendingPathComponent:minecraftVersion];
        NSString *jsonPath = [dir stringByAppendingPathComponent:[minecraftVersion stringByAppendingPathExtension:@"json"]];
        NSString *jarPath = [dir stringByAppendingPathComponent:[minecraftVersion stringByAppendingPathExtension:@"jar"]];
        NSDictionary *jarAttrs = [manager attributesOfItemAtPath:jarPath error:NULL];
        if ([manager fileExistsAtPath:jsonPath] &&
            [jarAttrs.fileType isEqualToString:NSFileTypeRegular] && jarAttrs.fileSize > 0) {
            return minecraftVersion;
        }
        return nil;
    }

    NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:versionsDir error:NULL] ?: @[];
    for (NSString *candidate in entries) {
        if (!PJCompSafeName(candidate)) continue;
        NSString *lower = candidate.lowercaseString;
        if (![lower containsString:kind]) continue;
        if ([kind isEqualToString:@"forge"] && [lower containsString:@"neoforge"]) continue;
        BOOL forge = [kind isEqual:@"forge"] || [kind isEqual:@"neoforge"];
        if (forge && loaderVersion.length) {
            NSString *prefix = [minecraftVersion stringByAppendingString:@"-"];
            NSString *build = [loaderVersion hasPrefix:prefix] ? [loaderVersion substringFromIndex:prefix.length] : loaderVersion;
            NSString *expected = [kind isEqual:@"forge"] ? [NSString stringWithFormat:@"%@-forge-%@",minecraftVersion,build] : [@"neoforge-" stringByAppendingString:loaderVersion];
            if (![candidate isEqual:expected]) continue;
        } else if (loaderVersion.length && ![lower containsString:loaderVersion.lowercaseString]) continue;
        NSString *jsonPath = [[versionsDir stringByAppendingPathComponent:candidate]
            stringByAppendingPathComponent:[candidate stringByAppendingPathExtension:@"json"]];
        NSDictionary *json = PJCompReadJSON(jsonPath);
        if (!json) continue;
        NSString *inherits = [json[@"inheritsFrom"] isKindOfClass:NSString.class] ? json[@"inheritsFrom"] : @"";
        if (forge && (![json[@"id"] isEqual:candidate] || ![inherits isEqual:minecraftVersion] || ![json[@"mainClass"] isKindOfClass:NSString.class] || ![json[@"mainClass"] length])) continue;
        if (inherits.length && ![inherits isEqualToString:minecraftVersion]) continue;
        if (!inherits.length && ![candidate containsString:minecraftVersion]) continue;
        return candidate;
    }
    return nil;
}

+ (nullable NSString *)installedVersionIDForMinecraftVersion:(NSString *)minecraftVersion
                                                      loader:(NSString *)loader
                                               loaderVersion:(nullable NSString *)loaderVersion
                                              inInstancePath:(NSString *)instancePath
                                          sharedVersionsRoot:(nullable NSString *)sharedVersionsRoot {
    NSString *local = [self installedVersionIDInVersionsDirectory:[instancePath stringByAppendingPathComponent:@"versions"]
                                                 minecraftVersion:minecraftVersion
                                                           loader:loader
                                                    loaderVersion:loaderVersion];
    if (local.length) return local;
    if (sharedVersionsRoot.length) {
        return [self installedVersionIDInVersionsDirectory:sharedVersionsRoot
                                          minecraftVersion:minecraftVersion
                                                    loader:loader
                                             loaderVersion:loaderVersion];
    }
    return nil;
}

+ (NSArray<NSString *> *)missingComponentsForVariant:(PJRuntimeVariant *)variant
                                      inInstancePath:(NSString *)instancePath
                                          sharedRoot:(nullable NSString *)sharedRoot {
    if (!variant || !instancePath.length) return @[];
    NSMutableArray<NSString *> *missing = [NSMutableArray array];
    NSString *sharedVersions = sharedRoot.length ? [sharedRoot stringByAppendingPathComponent:@"versions"] : nil;
    NSString *sharedLoaders = sharedRoot.length ? [sharedRoot stringByAppendingPathComponent:@"loaders"] : nil;

    if (variant.minecraftVersion.length) {
        NSString *mcInstalled = [self installedVersionIDForMinecraftVersion:variant.minecraftVersion
                                                                     loader:@"vanilla"
                                                              loaderVersion:nil
                                                             inInstancePath:instancePath
                                                         sharedVersionsRoot:sharedVersions];
        if (!mcInstalled.length) {
            [missing addObject:[NSString stringWithFormat:@"minecraft:%@", variant.minecraftVersion]];
        }
    }

    if (![variant.loader isEqualToString:@"vanilla"]) {
        NSString *loaderInstalled = [self installedVersionIDForMinecraftVersion:variant.minecraftVersion
                                                                         loader:variant.loader
                                                                  loaderVersion:variant.loaderVersion
                                                                 inInstancePath:instancePath
                                                             sharedVersionsRoot:sharedVersions];
        if (!loaderInstalled.length && sharedLoaders.length && variant.loaderVersion.length) {
            NSString *loaderMeta = [[[sharedLoaders stringByAppendingPathComponent:variant.loader]
                stringByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", variant.minecraftVersion, variant.loaderVersion]]
                stringByAppendingPathComponent:@"loader.json"];
            if ([NSFileManager.defaultManager fileExistsAtPath:loaderMeta]) {
                loaderInstalled = @"shared";
            }
        }
        if (!loaderInstalled.length) {
            [missing addObject:[NSString stringWithFormat:@"loader:%@:%@",
                                variant.loader, variant.loaderVersion ?: @""]];
        }
    }
    return missing.copy;
}

@end
