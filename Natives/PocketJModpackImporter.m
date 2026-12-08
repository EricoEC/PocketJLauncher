#import "PocketJModpackImporter.h"
#import "UnzipKit.h"
#include <sys/stat.h>

static const unsigned long long PJModpackMaximumSize = 4ULL * 1024ULL * 1024ULL * 1024ULL;

@interface PJModpackDescriptor ()
@property(nonatomic) PJModpackFormat format;
@property(nonatomic, copy) NSString *name;
@property(nonatomic, copy) NSString *minecraftVersion;
@property(nonatomic, copy) NSString *loader;
@property(nonatomic, copy) NSString *loaderVersion;
@property(nonatomic, copy) NSString *rootPrefix;
@property(nonatomic, copy) NSDictionary *manifest;
@property(nonatomic, copy) NSArray<NSDictionary *> *files;
@property(nonatomic, copy) NSString *overridesPath;
@property(nonatomic, copy) NSDictionary<NSString *, NSString *> *dependencies;
@end

@implementation PJModpackDescriptor

- (instancetype)init {
    if ((self = [super init])) {
        _format = PJModpackFormatUnknown;
        _name = @"";
        _minecraftVersion = @"";
        _loader = @"vanilla";
        _loaderVersion = @"";
        _rootPrefix = @"";
        _manifest = @{};
        _files = @[];
        _overridesPath = @"";
        _dependencies = @{};
    }
    return self;
}

- (BOOL)isResolved {
    return self.minecraftVersion.length > 0;
}

- (NSString *)formatName {
    return [PocketJModpackImporter nameForFormat:self.format];
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJModpackDescriptor %@ mc=%@ loader=%@-%@>",
        self.formatName, self.minecraftVersion, self.loader, self.loaderVersion];
}

@end

@implementation PocketJModpackImporter

+ (NSString *)nameForFormat:(PJModpackFormat)format {
    switch (format) {
        case PJModpackFormatCurseForge: return @"CurseForge";
        case PJModpackFormatModrinth: return @"Modrinth";
        case PJModpackFormatPrism: return @"Prism / MultiMC";
        case PJModpackFormatHMCL: return @"HMCL 导出";
        case PJModpackFormatPCL: return @"PCL 导出";
        case PJModpackFormatFull: return @"完整游戏目录";
        case PJModpackFormatMCBBS: return @"MCBBS";
        case PJModpackFormatBare: return @"裸目录";
        case PJModpackFormatUnknown:
        default: break;
    }
    return @"未知格式";
}

#pragma mark - Inspection

+ (nullable PJModpackDescriptor *)inspectArchiveAtPath:(NSString *)path error:(NSError **)error {
    if (!path.length || ![NSFileManager.defaultManager fileExistsAtPath:path]) {
        if (error) *error = [NSError errorWithDomain:@"PocketJ.Modpack" code:404
            userInfo:@{NSLocalizedDescriptionKey: @"整合包文件不存在。"}];
        return nil;
    }
    NSError *archiveError = nil;
    UZKArchive *archive = [[UZKArchive alloc] initWithPath:path error:&archiveError];
    if (!archive) {
        if (error) *error = archiveError ?: [NSError errorWithDomain:@"PocketJ.Modpack" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"无法打开整合包。"}];
        return nil;
    }
    if (archive.isPasswordProtected) {
        if (error) *error = [NSError errorWithDomain:@"PocketJ.Modpack" code:2
            userInfo:@{NSLocalizedDescriptionKey: @"整合包已加密，无法导入。"}];
        return nil;
    }
    NSArray<UZKFileInfo *> *entries = [archive listFileInfo:&archiveError];
    if (!entries.count) {
        if (error) *error = archiveError ?: [NSError errorWithDomain:@"PocketJ.Modpack" code:3
            userInfo:@{NSLocalizedDescriptionKey: @"整合包内容为空。"}];
        return nil;
    }

    PJModpackDescriptor *descriptor = [PJModpackDescriptor new];
    descriptor.name = [archive.filename stringByDeletingPathExtension];

    NSMutableArray<NSString *> *paths = [NSMutableArray array];
    unsigned long long totalSize = 0;
    for (UZKFileInfo *entry in entries) {
        if (entry.isDirectory) continue;
        if (entry.isEncryptedWithPassword) {
            if (error) *error = [NSError errorWithDomain:@"PocketJ.Modpack" code:4
                userInfo:@{NSLocalizedDescriptionKey: @"整合包包含加密文件，无法导入。"}];
            return nil;
        }
        totalSize += entry.uncompressedSize;
        if (totalSize > PJModpackMaximumSize) {
            if (error) *error = [NSError errorWithDomain:@"PocketJ.Modpack" code:5
                userInfo:@{NSLocalizedDescriptionKey: @"整合包超过 4 GB，已拒绝导入。"}];
            return nil;
        }
        [paths addObject:[self normalizeEntryPath:entry.filename]];
    }
    if (!paths.count) {
        if (error) *error = [NSError errorWithDomain:@"PocketJ.Modpack" code:6
            userInfo:@{NSLocalizedDescriptionKey: @"整合包内没有可导入的文件。"}];
        return nil;
    }

    // A single top level directory is a wrapper, not part of the instance.
    NSString *prefix = [self commonPrefixForPaths:paths];
    descriptor.rootPrefix = prefix;

    NSMutableDictionary<NSString *, NSString *> *rootFiles = [NSMutableDictionary dictionary];
    NSMutableSet<NSString *> *directories = [NSMutableSet set];
    for (NSString *path in paths) {
        NSString *relative = prefix.length ? [path substringFromIndex:prefix.length] : path;
        if (!relative.length) continue;
        NSArray<NSString *> *parts = [relative componentsSeparatedByString:@"/"];
        if (parts.count > 1) {
            NSArray *directoryParts = [parts subarrayWithRange:NSMakeRange(0, parts.count - 1)];
            [directories addObject:[directoryParts componentsJoinedByString:@"/"]];
            continue;
        }
        rootFiles[relative] = path;
    }

    // 1. CurseForge.
    if (rootFiles[@"manifest.json"]) {
        NSDictionary *manifest = [self readJSONInArchive:archive
            path:[prefix stringByAppendingString:@"manifest.json"]];
        if ([manifest isKindOfClass:NSDictionary.class]) {
            descriptor.format = PJModpackFormatCurseForge;
            descriptor.manifest = manifest;
            [self applyCurseForgeManifest:manifest to:descriptor];
            return descriptor;
        }
    }
    // 2. Modrinth.
    if (rootFiles[@"modrinth.index.json"]) {
        NSDictionary *manifest = [self readJSONInArchive:archive
            path:[prefix stringByAppendingString:@"modrinth.index.json"]];
        if ([manifest isKindOfClass:NSDictionary.class]) {
            descriptor.format = PJModpackFormatModrinth;
            descriptor.manifest = manifest;
            [self applyModrinthManifest:manifest to:descriptor];
            return descriptor;
        }
    }
    // 3. Prism and MultiMC.
    if (rootFiles[@"mmc-pack.json"]) {
        NSDictionary *manifest = [self readJSONInArchive:archive
            path:[prefix stringByAppendingString:@"mmc-pack.json"]];
        if ([manifest isKindOfClass:NSDictionary.class]) {
            descriptor.format = PJModpackFormatPrism;
            descriptor.manifest = manifest;
            [self applyPrismManifest:manifest to:descriptor];
            return descriptor;
        }
    }
    // 4. MCBBS.
    if (rootFiles[@"mcbbs.packmeta"]) {
        NSDictionary *manifest = [self readJSONInArchive:archive
            path:[prefix stringByAppendingString:@"mcbbs.packmeta"]];
        if ([manifest isKindOfClass:NSDictionary.class]) {
            descriptor.format = PJModpackFormatMCBBS;
            descriptor.manifest = manifest;
            [self applyMCBBSManifest:manifest to:descriptor];
            return descriptor;
        }
    }

    // 5. No manifest: infer the layout from the directory structure.
    [self applyInferredLayoutTo:descriptor directories:directories rootFiles:rootFiles];
    return descriptor;
}

+ (void)applyInferredLayoutTo:(PJModpackDescriptor *)descriptor
                   directories:(NSSet<NSString *> *)directories
                     rootFiles:(NSDictionary<NSString *, NSString *> *)rootFiles {
    BOOL hasVersions = [directories containsObject:@"versions"];
    BOOL hasLibraries = [directories containsObject:@"libraries"];
    BOOL hasAssets = [directories containsObject:@"assets"];
    BOOL hasMods = [directories containsObject:@"mods"];
    BOOL hasConfig = [directories containsObject:@"config"];
    BOOL hasInstanceCfg = rootFiles[@"instance.cfg"] != nil;

    if (hasVersions && hasInstanceCfg) {
        descriptor.format = PJModpackFormatPrism;
    } else if (hasVersions) {
        descriptor.format = PJModpackFormatHMCL;
    } else if (hasLibraries && hasAssets) {
        descriptor.format = PJModpackFormatFull;
    } else if (hasMods || hasConfig) {
        descriptor.format = PJModpackFormatBare;
    } else {
        descriptor.format = PJModpackFormatUnknown;
    }
    // A directory that only holds mods and config is what a PCL export of a
    // single mod looks like. Keep the bare format but name it.
    if (descriptor.format == PJModpackFormatBare && hasMods && !hasConfig) {
        descriptor.format = PJModpackFormatPCL;
    }
    // The Minecraft version still has to come from the version tree.
    if (descriptor.minecraftVersion.length) return;
    // The caller fills this in after extraction.
}

#pragma mark - Manifest parsing

+ (void)applyCurseForgeManifest:(NSDictionary *)manifest to:(PJModpackDescriptor *)descriptor {
    NSDictionary *minecraft = [manifest[@"minecraft"] isKindOfClass:NSDictionary.class]
        ? manifest[@"minecraft"] : @{};
    descriptor.minecraftVersion = [minecraft[@"version"] isKindOfClass:NSString.class]
        ? minecraft[@"version"] : @"";
    NSArray *modLoaders = [minecraft[@"modLoaders"] isKindOfClass:NSArray.class]
        ? minecraft[@"modLoaders"] : @[];
    for (NSDictionary *loader in modLoaders) {
        if (![loader isKindOfClass:NSDictionary.class]) continue;
        if (![loader[@"primary"] boolValue]) continue;
        NSString *identifier = [loader[@"id"] isKindOfClass:NSString.class] ? loader[@"id"] : @"";
        for (NSString *kind in @[@"neoforge", @"forge", @"fabric", @"quilt"]) {
            NSString *prefix = [kind stringByAppendingString:@"-"];
            if ([identifier hasPrefix:prefix]) {
                descriptor.loader = kind;
                descriptor.loaderVersion = [identifier substringFromIndex:prefix.length];
                break;
            }
        }
        if (![descriptor.loader isEqualToString:@"vanilla"]) break;
    }
    NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
    NSArray *entries = [manifest[@"files"] isKindOfClass:NSArray.class] ? manifest[@"files"] : @[];
    for (NSDictionary *entry in entries) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        [files addObject:@{
            @"platform": @"curseforge",
            @"projectID": entry[@"projectID"] ?: @"",
            @"fileID": entry[@"fileID"] ?: @"",
            @"required": @([entry[@"required"] boolValue]),
            @"path": [NSString stringWithFormat:@"mods/%@", entry[@"fileID"] ?: @""],
        }];
    }
    descriptor.files = files;
    NSString *overrides = [manifest[@"overrides"] isKindOfClass:NSString.class]
        ? manifest[@"overrides"] : @"overrides";
    descriptor.overridesPath = overrides;
    id manifestName = manifest[@"name"];
    if ([manifestName isKindOfClass:NSString.class] && [manifestName length]) {
        descriptor.name = manifestName;
    }
}

+ (void)applyModrinthManifest:(NSDictionary *)manifest to:(PJModpackDescriptor *)descriptor {
    NSDictionary *dependencies = [manifest[@"dependencies"] isKindOfClass:NSDictionary.class]
        ? manifest[@"dependencies"] : @{};
    descriptor.minecraftVersion = [dependencies[@"minecraft"] isKindOfClass:NSString.class]
        ? dependencies[@"minecraft"] : @"";
    for (NSString *kind in @[@"neoforge", @"forge", @"fabric-loader", @"quilt-loader"]) {
        NSString *value = [dependencies[kind] isKindOfClass:NSString.class] ? dependencies[kind] : @"";
        if (!value.length) continue;
        if ([kind isEqualToString:@"fabric-loader"]) {
            descriptor.loader = @"fabric";
            descriptor.loaderVersion = value;
        } else if ([kind isEqualToString:@"quilt-loader"]) {
            descriptor.loader = @"quilt";
            descriptor.loaderVersion = value;
        } else {
            descriptor.loader = kind;
            descriptor.loaderVersion = value;
        }
        break;
    }
    NSMutableArray<NSDictionary *> *files = [NSMutableArray array];
    NSArray *entries = [manifest[@"files"] isKindOfClass:NSArray.class] ? manifest[@"files"] : @[];
    for (NSDictionary *entry in entries) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *hashes = [entry[@"hashes"] isKindOfClass:NSDictionary.class]
            ? entry[@"hashes"] : @{};
        NSDictionary *downloads = [entry[@"downloads"] isKindOfClass:NSDictionary.class]
            ? entry[@"downloads"] : @{};
        [files addObject:@{
            @"platform": @"modrinth",
            @"path": entry[@"path"] ?: @"",
            @"url": downloads[@"url"] ?: @"",
            @"sha1": hashes[@"sha1"] ?: @"",
            @"sha512": hashes[@"sha512"] ?: @"",
            @"required": @YES,
        }];
    }
    descriptor.files = files;
    NSString *overrides = [manifest[@"overrides"] isKindOfClass:NSString.class]
        ? manifest[@"overrides"] : @"overrides";
    descriptor.overridesPath = overrides;
    id manifestName = manifest[@"name"];
    if ([manifestName isKindOfClass:NSString.class] && [manifestName length]) {
        descriptor.name = manifestName;
    }
}

+ (void)applyPrismManifest:(NSDictionary *)manifest to:(PJModpackDescriptor *)descriptor {
    NSArray *components = [manifest[@"components"] isKindOfClass:NSArray.class]
        ? manifest[@"components"] : @[];
    NSMutableDictionary<NSString *, NSString *> *dependencies = [NSMutableDictionary dictionary];
    for (NSDictionary *component in components) {
        if (![component isKindOfClass:NSDictionary.class]) continue;
        NSString *uid = [component[@"uid"] isKindOfClass:NSString.class] ? component[@"uid"] : @"";
        NSString *version = [component[@"version"] isKindOfClass:NSString.class]
            ? component[@"version"] : @"";
        if (!uid.length || !version.length) continue;
        dependencies[uid] = version;
    }
    descriptor.dependencies = dependencies;
    descriptor.minecraftVersion = dependencies[@"minecraft"] ?: @"";
    for (NSString *kind in @[@"neoforge", @"forge", @"fabric", @"quilt"]) {
        NSString *value = dependencies[kind];
        if (!value.length) continue;
        descriptor.loader = kind;
        descriptor.loaderVersion = value;
        break;
    }
    id manifestName = manifest[@"name"];
    if ([manifestName isKindOfClass:NSString.class] && [manifestName length]) {
        descriptor.name = manifestName;
    }
    if (!descriptor.overridesPath.length) descriptor.overridesPath = @"minecraft";
}

+ (void)applyMCBBSManifest:(NSDictionary *)manifest to:(PJModpackDescriptor *)descriptor {
    NSDictionary *manifestInfo = [manifest[@"manifest"] isKindOfClass:NSDictionary.class]
        ? manifest[@"manifest"] : @{};
    NSDictionary *mc = [manifestInfo[@"minecraft"] isKindOfClass:NSDictionary.class]
        ? manifestInfo[@"minecraft"] : @{};
    descriptor.minecraftVersion = [mc[@"version"] isKindOfClass:NSString.class]
        ? mc[@"version"] : @"";
    NSString *loaderVersion = [mc[@"forgeVersion"] isKindOfClass:NSString.class]
        ? mc[@"forgeVersion"] : @"";
    if (loaderVersion.length) {
        descriptor.loader = @"forge";
        descriptor.loaderVersion = loaderVersion;
    }
    id manifestName = manifest[@"name"];
    if ([manifestName isKindOfClass:NSString.class] && [manifestName length]) {
        descriptor.name = manifestName;
    }
}

#pragma mark - Helpers

+ (nullable NSDictionary *)readJSONInArchive:(UZKArchive *)archive path:(NSString *)path {
    NSData *data = [archive extractDataFromFile:path error:NULL];
    if (!data.length) return nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    return [parsed isKindOfClass:NSDictionary.class] ? parsed : nil;
}

+ (NSString *)normalizeEntryPath:(NSString *)path {
    NSString *clean = [path stringByReplacingOccurrencesOfString:@"\\" withString:@"/"];
    while ([clean hasPrefix:@"./"]) clean = [clean substringFromIndex:2];
    while ([clean hasPrefix:@"/"]) clean = [clean substringFromIndex:1];
    return clean;
}

+ (NSString *)commonPrefixForPaths:(NSArray<NSString *> *)paths {
    if (paths.count < 2) return @"";
    NSString *first = paths.firstObject;
    NSString *prefix = @"";
    if ([first containsString:@"/"]) {
        NSArray *firstParts = [first componentsSeparatedByString:@"/"];
        NSArray *directoryParts = [firstParts subarrayWithRange:NSMakeRange(0, firstParts.count - 1)];
        prefix = [[directoryParts componentsJoinedByString:@"/"] stringByAppendingString:@"/"];
    }
    if (!prefix.length) return @"";
    for (NSString *path in paths) {
        if (![path hasPrefix:prefix]) return @"";
    }
    return prefix;
}

#pragma mark - Extraction

+ (BOOL)extractArchiveAtPath:(NSString *)path
                  toDirectory:(NSString *)directory
                   descriptor:(PJModpackDescriptor *)descriptor
                        error:(NSError **)error {
    NSError *archiveError = nil;
    UZKArchive *archive = [[UZKArchive alloc] initWithPath:path error:&archiveError];
    if (!archive) {
        if (error) *error = archiveError;
        return NO;
    }
    NSArray<UZKFileInfo *> *entries = [archive listFileInfo:&archiveError];
    if (!entries.count) {
        if (error) *error = archiveError ?: [NSError errorWithDomain:@"PocketJ.Modpack" code:3
            userInfo:@{NSLocalizedDescriptionKey: @"整合包内容为空。"}];
        return NO;
    }
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager createDirectoryAtPath:directory
            withIntermediateDirectories:YES attributes:nil error:error]) {
        return NO;
    }
    NSString *prefix = descriptor.rootPrefix ?: @"";

    for (UZKFileInfo *entry in entries) {
        NSString *normalized = [self normalizeEntryPath:entry.filename];
        if (!normalized.length) continue;
        // macOS resource forks and metadata are never part of an instance.
        if ([normalized hasPrefix:@"__MACOSX/"] ||
            [normalized.lastPathComponent isEqualToString:@".DS_Store"]) {
            continue;
        }
        NSString *relative = prefix.length && [normalized hasPrefix:prefix]
            ? [normalized substringFromIndex:prefix.length] : normalized;
        if (!relative.length) continue;
        NSArray *relativeParts = [relative componentsSeparatedByString:@"/"];
        if ([relative hasPrefix:@"/"] || [relativeParts containsObject:@".."]) {
            if (error) *error = [NSError errorWithDomain:@"PocketJ.Modpack" code:7
                userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"整合包包含越界路径：%@", relative]}];
            return NO;
        }
        NSString *target = [directory stringByAppendingPathComponent:relative];
        // A symbolic link inside the archive would escape the instance.
        if ((entry.posixPermissions & S_IFMT) == S_IFLNK) {
            if (error) *error = [NSError errorWithDomain:@"PocketJ.Modpack" code:8
                userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"整合包包含符号链接：%@", relative]}];
            return NO;
        }
        if (entry.isDirectory) {
            [manager createDirectoryAtPath:target
                withIntermediateDirectories:YES attributes:nil error:NULL];
            continue;
        }
        [manager createDirectoryAtPath:[target stringByDeletingLastPathComponent]
            withIntermediateDirectories:YES attributes:nil error:NULL];
        NSData *data = [archive extractDataFromFile:entry.filename error:&archiveError];
        if (!data) {
            if (error) *error = archiveError ?: [NSError errorWithDomain:@"PocketJ.Modpack" code:9
                userInfo:@{NSLocalizedDescriptionKey:
                    [NSString stringWithFormat:@"无法解压文件：%@", relative]}];
            return NO;
        }
        if (![data writeToFile:target options:NSDataWritingAtomic error:error]) {
            return NO;
        }
    }
    return YES;
}

#pragma mark - Directory inspection

+ (PJModpackFormat)formatOfDirectory:(NSString *)directory {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (!directory.length) return PJModpackFormatUnknown;
    BOOL hasVersions = [manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"versions"]];
    BOOL hasLibraries = [manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"libraries"]];
    BOOL hasAssets = [manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"assets"]];
    BOOL hasMods = [manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"mods"]];
    BOOL hasConfig = [manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"config"]];
    BOOL hasInstanceCfg = [manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"instance.cfg"]];
    if ([manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"manifest.json"]]) {
        return PJModpackFormatCurseForge;
    }
    if ([manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"modrinth.index.json"]]) {
        return PJModpackFormatModrinth;
    }
    if ([manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"mmc-pack.json"]]) {
        return PJModpackFormatPrism;
    }
    if ([manager fileExistsAtPath:[directory stringByAppendingPathComponent:@"mcbbs.packmeta"]]) {
        return PJModpackFormatMCBBS;
    }
    if (hasVersions && hasInstanceCfg) return PJModpackFormatPrism;
    if (hasVersions) return PJModpackFormatHMCL;
    if (hasLibraries && hasAssets) return PJModpackFormatFull;
    if (hasMods && !hasConfig) return PJModpackFormatPCL;
    if (hasMods || hasConfig) return PJModpackFormatBare;
    return PJModpackFormatUnknown;
}

+ (nullable NSDictionary *)inferVersionFromVersionsRoot:(NSString *)versionsRoot {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:versionsRoot error:NULL];
    NSString *bestIdentifier = nil;
    NSDictionary *best = nil;
    for (NSString *entry in entries) {
        NSString *path = [[versionsRoot stringByAppendingPathComponent:entry]
            stringByAppendingPathComponent:[entry stringByAppendingPathExtension:@"json"]];
        NSData *data = [NSData dataWithContentsOfFile:path];
        if (!data.length) continue;
        id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![parsed isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *manifest = parsed;
        NSString *identifier = [manifest[@"id"] isKindOfClass:NSString.class] ? manifest[@"id"] : entry;
        if ([identifier.lowercaseString containsString:@"latest"]) continue;
        if (!bestIdentifier || identifier.length > bestIdentifier.length) {
            bestIdentifier = identifier;
            best = manifest;
        }
    }
    if (!best) return nil;
    NSMutableDictionary *result = [best mutableCopy];
    NSString *inherits = [best[@"inheritsFrom"] isKindOfClass:NSString.class] ? best[@"inheritsFrom"] : @"";
    if (!inherits.length) {
        // A version id such as "1.20.1-forge-47.4.20" still carries the
        // Minecraft version in its first part.
        NSArray *parts = [bestIdentifier componentsSeparatedByString:@"-"];
        if (parts.count > 1 && [parts.firstObject hasPrefix:@"1."]) {
            result[@"inheritsFrom"] = parts.firstObject;
        }
    }
    return result;
}

+ (void)resolveDescriptor:(PJModpackDescriptor *)descriptor
               inDirectory:(NSString *)directory {
    if (!descriptor) return;
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *versionsRoot = [directory stringByAppendingPathComponent:@"versions"];
    NSDictionary *manifest = [self inferVersionFromVersionsRoot:versionsRoot];
    if (manifest) {
        if (!descriptor.minecraftVersion.length) {
            NSString *inherits = [manifest[@"inheritsFrom"] isKindOfClass:NSString.class]
                ? manifest[@"inheritsFrom"] : @"";
            NSString *identifier = [manifest[@"id"] isKindOfClass:NSString.class]
                ? manifest[@"id"] : @"";
            descriptor.minecraftVersion = inherits.length ? inherits : identifier;
        }
        if ([descriptor.loader isEqualToString:@"vanilla"] && !descriptor.loaderVersion.length) {
            NSString *identifier = [manifest[@"id"] isKindOfClass:NSString.class]
                ? manifest[@"id"] : @"";
            NSString *lower = identifier.lowercaseString;
            if ([lower containsString:@"neoforge"]) {
                descriptor.loader = @"neoforge";
            } else if ([lower containsString:@"forge"]) {
                descriptor.loader = @"forge";
            } else if ([lower containsString:@"quilt"]) {
                descriptor.loader = @"quilt";
            } else if ([lower containsString:@"fabric"]) {
                descriptor.loader = @"fabric";
            }
            // The loader version is the part after the Minecraft version.
            NSArray *parts = [identifier componentsSeparatedByString:@"-"];
            if (parts.count > 2) {
                NSMutableArray *tail = [NSMutableArray array];
                for (NSUInteger index = 2; index < parts.count; index++) [tail addObject:parts[index]];
                descriptor.loaderVersion = [tail componentsJoinedByString:@"-"];
            }
        }
    }
    // The Prism layout keeps its components in the manifest, which may sit
    // next to the Minecraft directory.
    if (!descriptor.minecraftVersion.length) {
        NSString *pack = [directory stringByAppendingPathComponent:@"mmc-pack.json"];
        NSData *data = [NSData dataWithContentsOfFile:pack];
        id parsed = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL] : nil;
        if ([parsed isKindOfClass:NSDictionary.class]) {
            [self applyPrismManifest:parsed to:descriptor];
        }
    }
    if (!descriptor.name.length) {
        descriptor.name = [directory.lastPathComponent stringByDeletingPathExtension] ?: @"";
    }
    (void)manager;
}

@end
