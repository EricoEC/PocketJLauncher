#include "PocketJEnvironment.h"
#import "PocketJInstanceVerifier.h"
#import "Core/PJInstallerProduct.h"

@interface PJVerificationIssue ()
- (instancetype)initWithReason:(NSString *)reason path:(NSString *)path message:(NSString *)message;
@end

@implementation PJVerificationIssue

- (instancetype)initWithReason:(NSString *)reason path:(NSString *)path message:(NSString *)message {
    if ((self = [super init])) {
        _reason = [reason copy];
        _path = [path copy];
        _message = [message copy];
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJVerificationIssue %@ %@>", self.reason, self.path];
}

@end

@implementation PocketJInstanceVerifier

#pragma mark - launcher_profiles.json

+ (BOOL)ensureLauncherProfilesInDirectory:(NSString *)directory error:(NSError **)error {
    if (!directory.length) {
        if (error) *error = [NSError errorWithDomain:@"PocketJ.Verifier" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"安装目录无效。"}];
        return NO;
    }
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *path = [directory stringByAppendingPathComponent:@"launcher_profiles.json"];
    if ([manager fileExistsAtPath:path]) return YES;

    if (![manager createDirectoryAtPath:directory
            withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    // The Forge and NeoForge installers refuse to start without this file and
    // report "you need to run the launcher first".
    NSDictionary *skeleton = @{
        @"profiles": @{},
        @"selectedProfile": @"",
        @"clientToken": NSUUID.UUID.UUIDString,
        @"authenticationDatabase": @{},
        @"launcherVersion": @{@"name": @"PocketJ", @"format": @21},
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:skeleton
                                                   options:NSJSONWritingPrettyPrinted error:error];
    if (!data.length) return NO;
    return [data writeToFile:path options:NSDataWritingAtomic error:error];
}

#pragma mark - Loader products

+ (BOOL)verifyLoaderProductsForVersion:(NSString *)versionID
                       minecraftVersion:(NSString *)minecraftVersion
                                loader:(NSString *)loader
                         loaderVersion:(NSString *)loaderVersion
                          gameDirectory:(NSString *)gameDirectory
                               missing:(NSArray<NSString *> *_Nullable *_Nullable)missing {
    NSMutableArray<NSString *> *absent = [NSMutableArray array];
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *versionsRoot = [gameDirectory stringByAppendingPathComponent:@"versions"];

    // 1. The version manifest itself.
    NSString *manifestPath = [[versionsRoot stringByAppendingPathComponent:versionID]
        stringByAppendingPathComponent:[versionID stringByAppendingPathExtension:@"json"]];
    if (![manager fileExistsAtPath:manifestPath]) {
        [absent addObject:manifestPath];
    }

    // Modern installers may produce a classified client JAR instead of a
    // plain Maven loader JAR. The installed manifest is authoritative.
    NSDictionary *manifest = [self manifestForVersion:versionID versionsRoot:versionsRoot];
    BOOL declaresProducts = NO;
    for (NSDictionary *library in manifest[@"libraries"] ?: @[]) {
        if (![library isKindOfClass:NSDictionary.class]) continue;
        BOOL product = PJIsInstallerProduct(library);
        NSDictionary *artifact = product ? library[@"downloads"][@"artifact"] : library[@"artifact"];
        NSString *path = artifact[@"path"];
        if (!path.length || path.isAbsolutePath || [path.pathComponents containsObject:@".."]) continue;
        declaresProducts |= product;
        NSString *absolute = [gameDirectory stringByAppendingPathComponent:[@"libraries" stringByAppendingPathComponent:path]];
        NSDictionary *attributes = [manager attributesOfItemAtPath:absolute.stringByResolvingSymlinksInPath error:NULL];
        unsigned long long size = [artifact[@"size"] unsignedLongLongValue];
        if (![attributes.fileType isEqual:NSFileTypeRegular] || !attributes.fileSize ||
            (product && size && attributes.fileSize != size)) [absent addObject:absolute];
    }
    if (!declaresProducts) {
        NSString *loaderPath = nil;
        if ([loader isEqualToString:@"forge"]) {
            NSString *coordinate = [minecraftVersion stringByAppendingString:@"-"];
            coordinate = [loaderVersion hasPrefix:coordinate] ? loaderVersion : [coordinate stringByAppendingString:loaderVersion];
            loaderPath = [NSString stringWithFormat:@"libraries/net/minecraftforge/forge/%1$@/forge-%1$@.jar", coordinate];
        } else if ([loader isEqualToString:@"neoforge"]) {
            loaderPath = [NSString stringWithFormat:@"libraries/net/neoforged/neoforge/%1$@/neoforge-%1$@.jar", loaderVersion];
        }
        if (loaderPath.length) {
            NSString *absolute = [gameDirectory stringByAppendingPathComponent:loaderPath];
            if (![manager fileExistsAtPath:absolute]) [absent addObject:absolute];
        }
    }

    if (missing) *missing = absent;
    return absent.count == 0;
}

#pragma mark - Version manifest

+ (nullable NSDictionary *)manifestForVersion:(NSString *)versionID
                                 gameDirectory:(NSString *)gameDirectory {
    return [self manifestForVersion:versionID
                         versionsRoot:[gameDirectory stringByAppendingPathComponent:@"versions"]];
}

+ (nullable NSDictionary *)manifestForVersion:(NSString *)versionID
                                  versionsRoot:(NSString *)versionsRoot {
    if (!versionID.length) return nil;
    NSMutableSet<NSString *> *visited = [NSMutableSet set];
    NSMutableArray<NSDictionary *> *chain = [NSMutableArray array];
    NSString *current = versionID;
    while (current.length && ![visited containsObject:current]) {
        [visited addObject:current];
        NSString *path = [[versionsRoot stringByAppendingPathComponent:current]
            stringByAppendingPathComponent:[current stringByAppendingPathExtension:@"json"]];
        NSDictionary *parsed = [self parseJSONAtPath:path];
        if (![parsed isKindOfClass:NSDictionary.class]) break;
        // The chain is collected from the base version upwards, so the
        // requested version is merged last and wins.
        [chain insertObject:parsed atIndex:0];
        NSString *parent = parsed[@"inheritsFrom"];
        if (![parent isKindOfClass:NSString.class] || !parent.length) break;
        current = parent;
    }
    if (!chain.count) return nil;

    NSMutableDictionary *merged = [NSMutableDictionary dictionary];
    NSMutableArray *libraries = [NSMutableArray array];
    NSMutableSet<NSString *> *seenPaths = [NSMutableSet set];
    for (NSDictionary *manifest in chain) {
        for (NSDictionary *library in manifest[@"libraries"] ?: @[]) {
            if (![library isKindOfClass:NSDictionary.class]) continue;
            NSString *path = [library[@"artifact"][@"path"] isKindOfClass:NSString.class]
                ? library[@"artifact"][@"path"] : nil;
            if (path.length) {
                if ([seenPaths containsObject:path]) continue;
                [seenPaths addObject:path];
            }
            [libraries addObject:library];
        }
        [merged addEntriesFromDictionary:manifest];
    }
    merged[@"libraries"] = libraries;
    return merged;
}

+ (nullable NSDictionary *)parseJSONAtPath:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

+ (NSArray<PJVerificationIssue *> *)verifyVersionManifest:(NSDictionary *)manifest
                                           gameDirectory:(NSString *)gameDirectory {
    NSMutableArray<PJVerificationIssue *> *issues = [NSMutableArray array];
    if (![manifest isKindOfClass:NSDictionary.class]) return issues;
    NSFileManager *manager = NSFileManager.defaultManager;

    NSArray *libraries = [manifest[@"libraries"] isKindOfClass:NSArray.class]
        ? manifest[@"libraries"] : @[];
    for (NSDictionary *library in libraries) {
        if (![library isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *artifact = library[@"artifact"];
        if (![artifact isKindOfClass:NSDictionary.class]) continue;
        NSString *path = [artifact[@"path"] isKindOfClass:NSString.class] ? artifact[@"path"] : nil;
        if (!path.length) continue;
        NSString *absolute = [gameDirectory stringByAppendingPathComponent:
            [@"libraries" stringByAppendingPathComponent:path]];
        NSDictionary *attributes = [manager attributesOfItemAtPath:absolute error:NULL];
        if (!attributes) {
            [issues addObject:[[PJVerificationIssue alloc]
                initWithReason:@"missing-library" path:absolute
                        message:[NSString stringWithFormat:@"缺少运行库：%@", path]]];
            continue;
        }
        long long size = [attributes[NSFileSize] longLongValue];
        if (size <= 0) {
            [issues addObject:[[PJVerificationIssue alloc]
                initWithReason:@"empty-library" path:absolute
                        message:[NSString stringWithFormat:@"运行库为空：%@", path]]];
            continue;
        }
        // A library the source does not publish a hash for can only be
        // checked for its presence. That is reported as unverified and never
        // as passed.
        NSDictionary *hashes = [artifact[@"sha1"] isKindOfClass:NSString.class]
            ? artifact[@"sha1"] : nil;
        if (![artifact[@"sha1"] length] && ![artifact[@"sha256"] length]) {
            [issues addObject:[[PJVerificationIssue alloc]
                initWithReason:@"unverified-library" path:absolute
                        message:[NSString stringWithFormat:@"运行库没有校验值，只检查了是否存在：%@", path]]];
        }
        (void)hashes;
    }

    // The client jar.
    NSString *clientPath = [manifest[@"downloads"][@"client"][@"path"] isKindOfClass:NSString.class]
        ? manifest[@"downloads"][@"client"][@"path"] : nil;
    if (clientPath.length) {
        NSString *absolute = [gameDirectory stringByAppendingPathComponent:
            [@"versions" stringByAppendingPathComponent:clientPath]];
        if (![manager fileExistsAtPath:absolute]) {
            [issues addObject:[[PJVerificationIssue alloc]
                initWithReason:@"missing-client" path:absolute
                        message:[NSString stringWithFormat:@"缺少客户端文件：%@", clientPath]]];
        }
    }

    // The asset index.
    NSDictionary *assetIndex = [manifest[@"assetIndex"] isKindOfClass:NSDictionary.class]
        ? manifest[@"assetIndex"] : nil;
    if (assetIndex) {
        NSString *identifier = [assetIndex[@"id"] isKindOfClass:NSString.class] ? assetIndex[@"id"] : nil;
        if (identifier.length) {
            NSString *absolute = [gameDirectory stringByAppendingPathComponent:
                [@"assets/indexes" stringByAppendingPathComponent:
                    [identifier stringByAppendingPathExtension:@"json"]]];
            if (![manager fileExistsAtPath:absolute]) {
                [issues addObject:[[PJVerificationIssue alloc]
                    initWithReason:@"missing-asset-index" path:absolute
                            message:[NSString stringWithFormat:@"缺少资源索引：%@", identifier]]];
            }
        }
    }

    return issues;
}


#pragma mark - Loader detection

+ (nullable NSDictionary *)detectComponentsFromVersionsRoot:(NSString *)versionsRoot {
    return [self detectComponentsFromVersionsRoot:versionsRoot
                          preferredMinecraftVersion:nil];
}

+ (nullable NSDictionary *)detectComponentsFromVersionsRoot:(NSString *)versionsRoot
                                    preferredMinecraftVersion:(NSString *)preferred {
    if (!versionsRoot.length) return nil;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:versionsRoot error:NULL];
    // Sorted, so the choice does not depend on the order of the file system.
    entries = [entries sortedArrayUsingSelector:@selector(compare:)];
    NSDictionary *best = nil;
    for (NSString *entry in entries) {
        NSDictionary *components = [self componentsFromVersionIdentifier:entry];
        if (!components) continue;
        BOOL hasLoader = [components[@"loaderVersion"] length] > 0;
        BOOL bestHasLoader = [best[@"loaderVersion"] length] > 0;
        if (!best) {
            best = components;
            continue;
        }
        // A folder with a loader is more specific than a plain version.
        if (hasLoader && !bestHasLoader) {
            best = components;
            continue;
        }
        // Among the loaders, the one of the requested Minecraft version wins.
        if (hasLoader && bestHasLoader && preferred.length) {
            BOOL matches = [components[@"minecraftVersion"] isEqualToString:preferred];
            BOOL bestMatches = [best[@"minecraftVersion"] isEqualToString:preferred];
            if (matches && !bestMatches) best = components;
        }
    }
    return best;
}

+ (nullable NSDictionary *)repairedProfileValuesForProfile:(NSDictionary *)profile
                                             instancePath:(NSString *)instancePath {
    if (![profile isKindOfClass:NSDictionary.class] || !instancePath.length) return nil;
    // A loader the user picked by hand is never replaced by a guess.
    if ([profile[@"pocketjLoaderManual"] boolValue]) return nil;
    NSString *declared = [profile[@"pocketjLoader"] lowercaseString];
    if (declared.length && ![declared isEqualToString:@"vanilla"]) return nil;

    NSString *versionsRoot = [instancePath stringByAppendingPathComponent:@"versions"];
    NSFileManager *manager = NSFileManager.defaultManager;
    BOOL isDirectory = NO;
    if (![manager fileExistsAtPath:versionsRoot isDirectory:&isDirectory] || !isDirectory) {
        return nil;
    }
    NSString *preferred = profile[@"pocketjMinecraftVersion"];
    if (![preferred isKindOfClass:NSString.class] || !preferred.length) {
        preferred = profile[@"lastVersionId"];
    }
    NSDictionary *detected = [self detectComponentsFromVersionsRoot:versionsRoot
                                            preferredMinecraftVersion:preferred];
    NSString *loader = detected[@"loader"];
    if (![loader isKindOfClass:NSString.class] ||
        ![loader length] || [loader isEqualToString:@"vanilla"]) {
        return nil;
    }

    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    values[@"pocketjLoader"] = loader;
    if ([detected[@"loaderVersion"] length]) {
        values[@"pocketjLoaderVersion"] = detected[@"loaderVersion"];
    }
    // The launcher starts the game from the folder named here.
    if ([detected[@"versionID"] length] &&
        ![profile[@"lastVersionId"] isEqualToString:detected[@"versionID"]]) {
        values[@"lastVersionId"] = detected[@"versionID"];
    }
    if (![profile[@"pocketjMinecraftVersion"] length] &&
        [detected[@"minecraftVersion"] length]) {
        values[@"pocketjMinecraftVersion"] = detected[@"minecraftVersion"];
    }
    // The folder is on disk, so the loader is installed.
    values[@"pocketjLoaderInstallPending"] = @NO;
    return values;
}

/// Split a version folder name into the Minecraft version and the loader.
///
/// The names follow the loader itself: `1.20.1-forge-47.4.20`,
/// `1.20.1-fabric-loader-0.16.9`, `fabric-loader-1.20.1-0.16.9` or a plain
/// `1.20.1` for vanilla.
+ (nullable NSDictionary *)componentsFromVersionIdentifier:(NSString *)identifier {
    if (!identifier.length) return nil;
    NSString *lower = identifier.lowercaseString;
    // The loader names these markers in its own folder name.
    NSDictionary *loaders = @{
        @"neoforge": @"neoforge",
        @"forge": @"forge",
        @"fabric-loader": @"fabric",
        @"fabric": @"fabric",
        @"quilt-loader": @"quilt",
        @"quilt": @"quilt",
        @"optifine": @"optifine",
    };
    // "fabric" has to be checked after "fabric-loader" so the longer marker
    // wins.
    NSArray<NSString *> *markers = @[@"neoforge", @"fabric-loader", @"quilt-loader",
                                     @"forge", @"fabric", @"quilt", @"optifine"];
    NSString *marker = nil;
    for (NSString *candidate in markers) {
        if ([lower rangeOfString:candidate].location != NSNotFound) {
            marker = candidate;
            break;
        }
    }
    if (!marker) {
        // A plain Minecraft version folder.
        if ([identifier hasPrefix:@"1."] || [identifier hasPrefix:@"2."]) {
            return @{
                @"minecraftVersion": identifier,
                @"loader": @"vanilla",
                @"loaderVersion": @"",
                @"versionID": identifier,
            };
        }
        return nil;
    }

    NSArray<NSString *> *parts = [identifier componentsSeparatedByString:@"-"];
    // The loader version is the last component; the Minecraft version is the
    // first component that looks like one. The two loaders write their folders
    // in opposite orders, so neither position can be assumed.
    NSString *loaderVersion = parts.lastObject ?: @"";
    NSString *minecraftVersion = @"";
    for (NSString *part in parts) {
        if (part == parts.lastObject) continue;
        if (!part.length) continue;
        unichar first = [part characterAtIndex:0];
        if (first < '0' || first > '9') continue;
        if (![part containsString:@"."]) continue;
        minecraftVersion = part;
        break;
    }
    if (!minecraftVersion.length) {
        // "fabric-loader-0.16.9" without a Minecraft version.
        minecraftVersion = @"";
    }
    return @{
        @"minecraftVersion": minecraftVersion,
        @"loader": loaders[marker] ?: @"vanilla",
        @"loaderVersion": loaderVersion,
        @"versionID": identifier,
    };
}

#pragma mark - Instance verification

static NSString *const PocketJVerificationCacheKey = @"pocketj.verification.cache";

+ (NSString *)verificationCachePath {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    return [home stringByAppendingPathComponent:@"cache/verification.json"];
}

/// The state of the files an instance is made of. A change of this value
/// invalidates the cached result.
+ (NSString *)fingerprintForInstance:(NSString *)instancePath
                       gameDirectory:(NSString *)gameDirectory {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSMutableString *fingerprint = [NSMutableString string];
    NSArray<NSString *> *roots = @[instancePath ?: @"", gameDirectory ?: @""];
    for (NSString *root in roots) {
        if (!root.length) continue;
        for (NSString *name in @[@"versions", @"libraries", @"assets", @"manifest.json",
                                 @"modrinth.index.json", @"mmc-pack.json", @"mods"]) {
            NSString *path = [root stringByAppendingPathComponent:name];
            NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
            if (!attributes) continue;
            [fingerprint appendFormat:@"%@:%@:%lld;", root.lastPathComponent, name,
                (long long)[attributes[NSFileModificationDate] timeIntervalSince1970]];
        }
    }
    return fingerprint;
}

+ (NSDictionary *)verificationCache {
    NSData *data = [NSData dataWithContentsOfFile:[self verificationCachePath]];
    if (!data.length) return @{};
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : @{};
}

+ (void)writeVerificationCache:(NSDictionary *)cache {
    NSData *data = [NSJSONSerialization dataWithJSONObject:cache options:0 error:NULL];
    if (!data.length) return;
    NSString *path = [self verificationCachePath];
    [NSFileManager.defaultManager createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path options:NSDataWritingAtomic error:NULL];
}

+ (void)clearVerificationCache {
    [NSFileManager.defaultManager removeItemAtPath:[self verificationCachePath] error:NULL];
}

+ (NSArray<PJVerificationIssue *> *)verifyInstanceAtPath:(NSString *)instancePath
                                           gameDirectory:(NSString *)gameDirectory {
    if (!instancePath.length) return @[];
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *fingerprint = [self fingerprintForInstance:instancePath gameDirectory:gameDirectory];
    NSDictionary *cache = [self verificationCache];
    NSDictionary *entry = [cache[instancePath] isKindOfClass:NSDictionary.class]
        ? cache[instancePath] : nil;
    if (entry && [entry[@"fingerprint"] isEqualToString:fingerprint]) {
        NSMutableArray<PJVerificationIssue *> *issues = [NSMutableArray array];
        for (NSDictionary *row in entry[@"issues"] ?: @[]) {
            if (![row isKindOfClass:NSDictionary.class]) continue;
            [issues addObject:[[PJVerificationIssue alloc]
                initWithReason:row[@"reason"] ?: @"unknown"
                        path:row[@"path"] ?: @""
                     message:row[@"message"] ?: @""]];
        }
        return issues;
    }

    NSMutableArray<PJVerificationIssue *> *issues = [NSMutableArray array];
    NSString *versionsRoot = [gameDirectory stringByAppendingPathComponent:@"versions"];
    NSDictionary *manifest = nil;
    for (NSString *entry in [manager contentsOfDirectoryAtPath:versionsRoot error:NULL] ?: @[]) {
        NSString *path = [[versionsRoot stringByAppendingPathComponent:entry]
            stringByAppendingPathComponent:[entry stringByAppendingPathExtension:@"json"]];
        NSDictionary *parsed = [self parseJSONAtPath:path];
        if (!parsed) continue;
        manifest = parsed;
        break;
    }
    if (manifest) {
        [issues addObjectsFromArray:[self verifyVersionManifest:manifest gameDirectory:gameDirectory]];
    }

    // A pack with a manifest declares the files it expects.
    for (NSString *name in @[@"manifest.json", @"modrinth.index.json"]) {
        NSString *path = [instancePath stringByAppendingPathComponent:name];
        NSDictionary *pack = [self parseJSONAtPath:path];
        if (!pack) continue;
        NSArray *files = [pack[@"files"] isKindOfClass:NSArray.class] ? pack[@"files"] : @[];
        for (NSDictionary *file in files) {
            if (![file isKindOfClass:NSDictionary.class]) continue;
            NSString *relative = [file[@"path"] isKindOfClass:NSString.class] ? file[@"path"] : @"";
            if (!relative.length) continue;
            NSString *absolute = [instancePath stringByAppendingPathComponent:relative];
            if (![manager fileExistsAtPath:absolute]) {
                [issues addObject:[[PJVerificationIssue alloc]
                    initWithReason:@"missing-pack-file" path:absolute
                            message:[NSString stringWithFormat:@"整合包缺少文件：%@", relative]]];
            }
        }
    }

    // The components of the instance have to describe the same instance as the
    // profile that starts it.
    NSDictionary *pack = [self parseJSONAtPath:
        [instancePath stringByAppendingPathComponent:@"mmc-pack.json"]];
    NSDictionary *components = [pack[@"components"] isKindOfClass:NSArray.class]
        ? pack[@"components"] : @[];
    NSString *packVersion = @"";
    NSString *packLoader = @"";
    NSString *packLoaderVersion = @"";
    NSDictionary *uids = @{
        @"net.fabricmc.fabric-loader": @"fabric",
        @"org.quiltmc.quilt-loader": @"quilt",
        @"net.minecraftforge": @"forge",
        @"net.neoforged": @"neoforge",
    };
    for (NSDictionary *component in components) {
        if (![component isKindOfClass:NSDictionary.class]) continue;
        NSString *uid = [component[@"uid"] isKindOfClass:NSString.class] ? component[@"uid"] : @"";
        NSString *version = [component[@"version"] isKindOfClass:NSString.class] ? component[@"version"] : @"";
        if ([uid isEqualToString:@"net.minecraft"]) packVersion = version;
        else if (uids[uid]) {
            packLoader = uids[uid];
            packLoaderVersion = version;
        }
    }
    NSDictionary *database = [self parseJSONAtPath:
        [instancePath stringByAppendingPathComponent:@"launcher_profiles.json"]];
    NSString *selected = [database[@"selectedProfile"] isKindOfClass:NSString.class]
        ? database[@"selectedProfile"] : @"";
    NSDictionary *profile = [database[@"profiles"][selected] isKindOfClass:NSDictionary.class]
        ? database[@"profiles"][selected] : nil;
    NSString *profileVersion = [profile[@"pocketjMinecraftVersion"] isKindOfClass:NSString.class]
        ? profile[@"pocketjMinecraftVersion"] : @"";
    NSString *profileLoader = [profile[@"pocketjLoader"] isKindOfClass:NSString.class]
        ? profile[@"pocketjLoader"] : @"";
    NSString *profileLoaderVersion = [profile[@"pocketjLoaderVersion"] isKindOfClass:NSString.class]
        ? profile[@"pocketjLoaderVersion"] : @"";
    if (profileVersion.length && packVersion.length && ![profileVersion isEqualToString:packVersion]) {
        [issues addObject:[[PJVerificationIssue alloc]
            initWithReason:@"component-mismatch" path:instancePath
                    message:[NSString stringWithFormat:
                        @"实例组件写的是 %@，启动配置写的是 %@。", packVersion, profileVersion]]];
    }
    if (profileLoaderVersion.length && packLoaderVersion.length &&
        ![profileLoaderVersion isEqualToString:packLoaderVersion]) {
        [issues addObject:[[PJVerificationIssue alloc]
            initWithReason:@"component-mismatch" path:instancePath
                    message:[NSString stringWithFormat:
                        @"实例组件写的是 %@ %@，启动配置写的是 %@ %@。",
                        packLoader, packLoaderVersion, profileLoader, profileLoaderVersion]]];
    }

    // A bare directory still needs the folders the game writes into.
    if (!manifest) {
        for (NSString *name in @[@"mods", @"config", @"saves"]) {
            NSString *path = [instancePath stringByAppendingPathComponent:name];
            BOOL isDirectory = NO;
            BOOL exists = [manager fileExistsAtPath:path isDirectory:&isDirectory];
            if (exists && !isDirectory) {
                [issues addObject:[[PJVerificationIssue alloc]
                    initWithReason:@"invalid-folder" path:path
                            message:[NSString stringWithFormat:@"%@ 不是一个文件夹。", name]]];
            }
        }
    }

    NSMutableArray *rows = [NSMutableArray array];
    for (PJVerificationIssue *issue in issues) {
        [rows addObject:@{@"reason": issue.reason, @"path": issue.path, @"message": issue.message}];
    }
    NSMutableDictionary *updated = cache.mutableCopy ?: [NSMutableDictionary dictionary];
    updated[instancePath] = @{@"fingerprint": fingerprint, @"issues": rows};
    [self writeVerificationCache:updated];
    return issues;
}

@end
