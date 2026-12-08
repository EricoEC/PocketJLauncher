#include "PocketJEnvironment.h"
#import "PocketJInstanceVerifier.h"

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

    // 2. The loader jar itself.
    NSString *loaderPath = nil;
    if ([loader isEqualToString:@"forge"]) {
        loaderPath = [NSString stringWithFormat:@"libraries/net/minecraftforge/forge/%@-%@/forge-%@-%@.jar",
                      minecraftVersion, loaderVersion, minecraftVersion, loaderVersion];
    } else if ([loader isEqualToString:@"neoforge"]) {
        loaderPath = [NSString stringWithFormat:@"libraries/net/neoforged/neoforge/%@/neoforge-%@.jar",
                      loaderVersion, loaderVersion];
    }
    if (loaderPath.length) {
        NSString *absolute = [gameDirectory stringByAppendingPathComponent:loaderPath];
        if (![manager fileExistsAtPath:absolute]) [absent addObject:absolute];
    }

    // 3. The processor outputs. The installer produces them under the
    //    decompiled client folder; without them the game aborts in
    //    MinecraftLocator.scanMods.
    NSDictionary *manifest = [self manifestForVersion:versionID
                                          versionsRoot:versionsRoot];
    NSArray *libraries = [manifest[@"libraries"] isKindOfClass:NSArray.class]
        ? manifest[@"libraries"] : @[];
    for (NSDictionary *library in libraries) {
        if (![library isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *artifact = library[@"artifact"];
        NSString *path = [artifact[@"path"] isKindOfClass:NSString.class] ? artifact[@"path"] : nil;
        if (!path.length) continue;
        NSString *absolute = [gameDirectory stringByAppendingPathComponent:
            [@"libraries" stringByAppendingPathComponent:path]];
        NSDictionary *attributes = [manager attributesOfItemAtPath:absolute error:NULL];
        if (!attributes || [attributes[NSFileSize] longLongValue] <= 0) {
            [absent addObject:absolute];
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
        }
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

@end
