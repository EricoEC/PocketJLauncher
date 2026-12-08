#include "PocketJEnvironment.h"
#import "MinecraftResourceDownloadTask.h"
#import "ModrinthAPI.h"
#import "PLProfiles.h"
#import "PocketJArchiveService.h"
#import "PocketJInstanceVerifier.h"

@implementation ModrinthAPI

- (instancetype)init {
    return [super initWithURL:@"https://api.modrinth.com/v2"];
}

- (NSMutableArray *)searchModWithFilters:(NSDictionary<NSString *, NSString *> *)searchFilters previousPageResult:(NSMutableArray *)modrinthSearchResult {
    int limit = 50;

    NSMutableString *facetString = [NSMutableString new];
    [facetString appendString:@"["];
    [facetString appendFormat:@"[\"project_type:%@\"]", searchFilters[@"isModpack"].boolValue ? @"modpack" : @"mod"];
    if (searchFilters[@"mcVersion"].length > 0) {
        [facetString appendFormat:@",[\"versions:%@\"]", searchFilters[@"mcVersion"]];
    }
    [facetString appendString:@"]"];

    NSDictionary *params = @{
        @"facets": facetString,
        @"query": [searchFilters[@"name"] stringByReplacingOccurrencesOfString:@" " withString:@"+"],
        @"limit": @(limit),
        @"index": @"relevance",
        @"offset": @(modrinthSearchResult.count)
    };
    NSDictionary *response = [self getEndpoint:@"search" params:params];
    if (!response) {
        return nil;
    }

    NSMutableArray *result = modrinthSearchResult ?: [NSMutableArray new];
    for (NSDictionary *hit in response[@"hits"]) {
        BOOL isModpack = [hit[@"project_type"] isEqualToString:@"modpack"];
        [result addObject:@{
            @"apiSource": @(1), // Constant MODRINTH
            @"isModpack": @(isModpack),
            @"id": hit[@"project_id"],
            @"title": hit[@"title"],
            @"description": hit[@"description"],
            @"imageUrl": hit[@"icon_url"]
        }.mutableCopy];
    }
    self.reachedLastPage = result.count >= [response[@"total_hits"] unsignedLongValue];
    return result;
}

- (void)loadDetailsOfMod:(NSMutableDictionary *)item {
    NSArray *response = [self getEndpoint:[NSString stringWithFormat:@"project/%@/version", item[@"id"]] params:nil];
    if (!response) {
        return;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray new];
    NSMutableArray<NSString *> *mcNames = [NSMutableArray new];
    NSMutableArray<NSString *> *urls = [NSMutableArray new];
    NSMutableArray<NSString *> *hashes = [NSMutableArray new];
    NSMutableArray<NSString *> *sizes = [NSMutableArray new];
    [response enumerateObjectsUsingBlock:
  ^(NSDictionary *version, NSUInteger i, BOOL *stop) {
        NSDictionary *file = [version[@"files"] firstObject];
        NSString *mcVersion = [version[@"game_versions"] firstObject];
        if (!file[@"url"] || !mcVersion.length) return;
        [names addObject:version[@"name"] ?: version[@"version_number"] ?: @""];
        [mcNames addObject:mcVersion];
        [sizes addObject:file[@"size"] ?: @0];
        [urls addObject:file[@"url"]];
        NSDictionary *hashesMap = file[@"hashes"];
        [hashes addObject:hashesMap[@"sha1"] ?: @""];
    }];
    item[@"versionNames"] = names;
    item[@"mcVersionNames"] = mcNames;
    item[@"versionSizes"] = sizes;
    item[@"versionUrls"] = urls;
    item[@"versionHashes"] = hashes;
    item[@"versionDetailsLoaded"] = @(YES);
}

- (void)downloader:(MinecraftResourceDownloadTask *)downloader submitDownloadTasksFromPackage:(NSString *)packagePath toPath:(NSString *)destPath {
    NSError *error;
    if (![PocketJArchiveService validateArchive:packagePath error:&error]) { [downloader finishDownloadWithErrorString:error.localizedDescription]; return; }
    UZKArchive *archive = [[UZKArchive alloc] initWithPath:packagePath error:&error];
    if (error) {
        [downloader finishDownloadWithErrorString:[NSString stringWithFormat:@"Failed to open modpack package: %@", error.localizedDescription]];
        return;
    }

    NSString *indexPath=self.archiveRootPrefix.length ? [self.archiveRootPrefix stringByAppendingPathComponent:@"modrinth.index.json"]:@"modrinth.index.json";
    NSData *indexData = [archive extractDataFromFile:indexPath error:&error];
    NSDictionary* indexDict = [NSJSONSerialization JSONObjectWithData:indexData options:kNilOptions error:&error];
    if (error) {
        [downloader finishDownloadWithErrorString:[NSString stringWithFormat:@"Failed to parse modrinth.index.json: %@", error.localizedDescription]];
        return;
    }

    for (NSDictionary *indexFile in indexDict[@"files"]) {
        NSString *relative=indexFile[@"path"];
        if (![relative isKindOfClass:NSString.class] || [relative hasPrefix:@"/"] || [relative containsString:@"\\"] || [relative.pathComponents containsObject:@".."] || [relative containsString:@":"]) { [downloader finishDownloadWithErrorString:@"Unsafe modpack file path."]; return; }
        if ([indexFile[@"env"][@"client"] isEqual:@"unsupported"]) continue;
/*
        if ([indexFile[@"downloads"] count] > 1) {
            [downloader finishDownloadWithErrorString:[NSString stringWithFormat:@"Unhandled multiple files download %@", indexFile[@"downloads"]]];
            return;
        }
*/
        NSString *url = [indexFile[@"downloads"] firstObject];
        NSString *sha = indexFile[@"hashes"][@"sha1"];
        NSString *path = [destPath stringByAppendingPathComponent:indexFile[@"path"]];
        NSUInteger size = [indexFile[@"fileSize"] unsignedLongLongValue];
        NSURLSessionDownloadTask *task = [downloader createDownloadTask:url size:size sha:sha altName:nil toPath:path];
        if (task) {
            [task resume];
        } else if (downloader.progress.cancelled) {
            return; // cancelled
        }
    }

    // The overrides have to be written after the files, otherwise a file that
    // is still downloading would overwrite them.
    NSString *overrides=self.archiveRootPrefix.length ? [self.archiveRootPrefix stringByAppendingPathComponent:@"overrides"]:@"overrides";
    NSString *clientOverrides=self.archiveRootPrefix.length ? [self.archiveRootPrefix stringByAppendingPathComponent:@"client-overrides"]:@"client-overrides";
    downloader.batchCompletion = ^{
        NSError *overrideError = nil;
        [ModpackUtils archive:archive extractDirectory:overrides toPath:destPath error:&overrideError];
        if (overrideError) {
            [downloader finishDownloadWithErrorString:[NSString stringWithFormat:
                @"Failed to extract overrides from modpack package: %@", overrideError.localizedDescription]];
            return;
        }
        [ModpackUtils archive:archive extractDirectory:clientOverrides toPath:destPath error:&overrideError];
        if (overrideError) {
            [downloader finishDownloadWithErrorString:[NSString stringWithFormat:
                @"Failed to extract client-overrides from modpack package: %@", overrideError.localizedDescription]];
        }
    };

    // Preserve the verified package cache so retries can rebuild the task list
    // and skip every dependency that is already valid on disk.

    // Download dependency client json (if available)
    NSDictionary<NSString *, NSString *> *depInfo = [ModpackUtils infoForDependencies:indexDict[@"dependencies"]];
    if (depInfo[@"json"]) {
        NSString *jsonPath = [NSString stringWithFormat:@"%1$s/versions/%2$@/%2$@.json", PocketJGetEnv("POCKETJ_GAME_DIR"), depInfo[@"id"]];
        // Reserve a progress unit immediately. With an unknown size the task
        // would otherwise be attached only after its response arrives, leaving
        // a small window where the whole modpack appears complete too early.
        NSURLSessionDownloadTask *task = [downloader createDownloadTask:depInfo[@"json"] size:1 sha:nil altName:nil toPath:jsonPath];
        [task resume];
    }
    // TODO: automation for Forge

    // Finish the profile that was registered before the homepage download.
    NSString *tmpIconPath = [NSTemporaryDirectory() stringByAppendingPathComponent:@"icon.png"];
    NSDictionary *dependencies = [indexDict[@"dependencies"] isKindOfClass:NSDictionary.class]
        ? indexDict[@"dependencies"] : @{};
    NSString *minecraftVersion = [dependencies[@"minecraft"] isKindOfClass:NSString.class]
        ? dependencies[@"minecraft"] : @"";
    NSString *loader = @"vanilla";
    NSString *loaderVersion = @"";
    BOOL loaderPending = NO;
    if ([dependencies[@"forge"] length]) {
        loader = @"forge";
        loaderVersion = dependencies[@"forge"];
        loaderPending = YES;
    } else if ([dependencies[@"neoforge"] length]) {
        loader = @"neoforge";
        loaderVersion = dependencies[@"neoforge"];
        loaderPending = YES;
    } else if ([dependencies[@"fabric-loader"] length]) {
        loader = @"fabric";
        loaderVersion = dependencies[@"fabric-loader"];
    } else if ([dependencies[@"quilt-loader"] length]) {
        loader = @"quilt";
        loaderVersion = dependencies[@"quilt-loader"];
    }
    if (!loaderPending && !loaderVersion.length) {
        // The pack does not name its loader. The version folders of the
        // instance do, for example 1.20.1-forge-47.4.20.
        NSString *versionsRoot = [destPath stringByAppendingPathComponent:@"versions"];
        NSDictionary *detected = [PocketJInstanceVerifier
            detectComponentsFromVersionsRoot:versionsRoot];
        NSString *detectedLoader = detected[@"loader"];
        if ([detectedLoader length] &&
            ![detectedLoader isEqualToString:@"vanilla"] &&
            [detected[@"loaderVersion"] length]) {
            loader = detectedLoader;
            loaderVersion = detected[@"loaderVersion"];
            loaderPending = YES;
            if (!minecraftVersion.length) {
                minecraftVersion = detected[@"minecraftVersion"] ?: @"";
            }
            NSLog(@"[Modpack] Loader detected from the instance folders: %@ %@",
                loader, loaderVersion);
        }
    }
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    values[@"lastVersionId"] = loaderPending
        ? minecraftVersion : (depInfo[@"id"] ?: minecraftVersion);
    values[@"pocketjMinecraftVersion"] = minecraftVersion;
    values[@"pocketjLoader"] = loader;
    values[@"pocketjLoaderVersion"] = loaderVersion;
    values[@"pocketjLoaderInstallPending"] = @(loaderPending);
    NSData *iconData = [NSData dataWithContentsOfFile:tmpIconPath];
    if (iconData.length) {
        values[@"icon"] = [NSString stringWithFormat:@"data:image/png;base64,%@",
            [iconData base64EncodedStringWithOptions:0]];
    }
    // The profile of a fresh instance comes from the bootstrap defaults and was
    // immutable, so this write was dropped and the instance stayed vanilla.
    if (![PLProfiles.current updateSelectedProfileWithValues:values]) {
        NSLog(@"[Modpack] Could not store the modpack components in the profile.");
    }
}

@end
