#import <Foundation/Foundation.h>
#import <TargetConditionals.h>
#import "CurseForgeAPI.h"
#import "ModrinthAPI.h"
#import "PocketJAddonService.h"
#import "PocketJArchiveService.h"
#import "PocketJInstanceVerifier.h"
#import "PocketJSourceRegistry.h"
#import "PLProfiles.h"
#if TARGET_OS_IPHONE
#import "MinecraftResourceDownloadTask.h"
#import "utils.h"
#import "ios_uikit_bridge.h"
#else
static inline NSString *PJCurseForgeLocalize(NSString *key, NSString *comment) {
    (void)comment;
    return key;
}
static inline void PJCurseForgeShowDialog(NSString *title, NSString *message) {
    NSLog(@"[CurseForge] %@: %@", title, message);
}
#define localize(key, comment) PJCurseForgeLocalize((key), (comment))
#define showDialog(title, message) PJCurseForgeShowDialog((title), (message))
#endif

#if __has_include("CurseForgeSecrets.local.h")
#import "CurseForgeSecrets.local.h"
#else
#import "CurseForgeSecrets.sample.h"
#endif

static NSString *PJCurseForgeSafeString(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static long long PJCurseForgePositiveID(id value) {
    if ([value isKindOfClass:NSNumber.class]) {
        long long n = [(NSNumber *)value longLongValue];
        return n > 0 ? n : 0;
    }
    if ([value isKindOfClass:NSString.class]) {
        NSString *trimmed = [(NSString *)value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (!trimmed.length) return 0;
        NSScanner *scanner = [NSScanner scannerWithString:trimmed];
        long long n = 0;
        if ([scanner scanLongLong:&n] && scanner.isAtEnd && n > 0) {
            return n;
        }
    }
    return 0;
}

static NSString *PJCurseForgeReasonText(NSString *reason) {
    if ([reason isEqualToString:@"distribution_restricted"]) {
        return localize(@"作者限制了第三方直接下载，请从 CurseForge 官方页面手动获取后导入。", nil);
    }
    if ([reason isEqualToString:@"file_unavailable"]) {
        return localize(@"该文件在 CurseForge 上已下架或不可用，请检查项目页面或手动导入。", nil);
    }
    if ([reason isEqualToString:@"missing_metadata"]) {
        return localize(@"CurseForge 未返回该文件的元数据，请从项目页面手动核对并导入。", nil);
    }
    if ([reason isEqualToString:@"project_mismatch"]) {
        return localize(@"CurseForge 返回的项目与清单不一致，为安全起见已跳过自动下载。", nil);
    }
    if ([reason isEqualToString:@"invalid_filename"]) {
        return localize(@"该文件名称不安全或缺失，请核对后手动导入。", nil);
    }
    return localize(@"无法自动获取此文件，请手动下载后导入。", nil);
}

@implementation CurseForgeAPI

- (instancetype)init {
    self = [super initWithURL:@"https://api.curseforge.com/v1"];
    if (self) {
        self.sourceIdentifier = @"curseforge";
        self.includeOptionalFiles = NO;
        _allowCrossPlatformHashLookup = YES;
    }
    return self;
}

- (NSString *)effectiveAPIKey {
    if ([self.apiKeyOverride isKindOfClass:NSString.class]) {
        return self.apiKeyOverride;
    }
    return POCKETJ_CURSEFORGE_API_KEY ?: @"";
}

- (id)requestEndpoint:(NSString *)endpoint method:(NSString *)method body:(NSDictionary *)body params:(NSDictionary *)params {
    if (NSThread.isMainThread) {
        self.lastError = [NSError errorWithDomain:@"PocketJ.CurseForge"
                                             code:1
                                         userInfo:@{NSLocalizedDescriptionKey: @"CurseForge API requests must run off the main thread."}];
        return nil;
    }
    NSString *apiKey = [self effectiveAPIKey];
    NSString *officialHost = [NSURL URLWithString:self.baseURL ?: @""].host.lowercaseString ?: @"";
    BOOL officialOnly = (PocketJSourceRegistry.shared.mode == PJSourceModeOfficial) ||
                        ![officialHost isEqualToString:@"api.curseforge.com"];
    if (!apiKey.length && officialOnly && [officialHost isEqualToString:@"api.curseforge.com"]) {
        self.lastError = [NSError errorWithDomain:@"PocketJ.CurseForge"
                                             code:401
                                         userInfo:@{NSLocalizedDescriptionKey: @"CurseForge API key required."}];
        return nil;
    }
    NSDictionary<NSString *, NSString *> *headers = apiKey.length ? @{@"x-api-key": apiKey} : @{};
    id result = [super requestEndpoint:endpoint
                                method:method
                                  body:body
                                params:params
                               headers:headers
                      sourceIdentifier:[endpoint hasSuffix:@"/download-url"] ? nil : self.sourceIdentifier];
    if (!result && !apiKey.length && [officialHost isEqualToString:@"api.curseforge.com"]) {
        self.lastError = [NSError errorWithDomain:@"PocketJ.CurseForge"
                                             code:401
                                         userInfo:@{NSLocalizedDescriptionKey: @"CurseForge API key required; mirror fallback also failed."}];
    }
    return result;
}

- (id)getEndpoint:(NSString *)endpoint params:(NSDictionary *)params {
    return [self requestEndpoint:endpoint method:@"GET" body:nil params:params];
}

+ (NSString *)targetSubdirectoryForClassID:(NSInteger)classID fileName:(NSString *)fileName {
    (void)fileName;
    switch (classID) {
        case 6:    return @"mods";
        case 12:   return @"resourcepacks";
        case 6552: return @"shaderpacks";
        case 6945: return @"datapacks";
        case 17:   return @"saves";
        default:   return @"mods";
    }
}

+ (NSString *)downloadPageURLForProjectID:(id)projectID
                                   fileID:(id)fileID
                               websiteURL:(NSString *)websiteURL {
    NSString *pid = projectID ? [projectID description] : @"";
    NSString *fid = fileID ? [fileID description] : @"";
    if ([ModpackUtils isValidDownloadURLString:websiteURL]) {
        NSString *trimmed = [websiteURL stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        while ([trimmed hasSuffix:@"/"]) {
            trimmed = [trimmed substringToIndex:trimmed.length - 1];
        }
        if (fid.length) {
            return [NSString stringWithFormat:@"%@/files/%@", trimmed, fid];
        }
        return trimmed;
    }
    if (pid.length && fid.length) {
        return [NSString stringWithFormat:@"https://www.curseforge.com/projects/%@/files/%@", pid, fid];
    }
    if (pid.length) {
        return [NSString stringWithFormat:@"https://www.curseforge.com/projects/%@", pid];
    }
    return @"https://www.curseforge.com/minecraft";
}

- (NSMutableArray *)searchModWithFilters:(NSDictionary *)filters previousPageResult:(NSMutableArray *)previous {
    NSString *query = PJCurseForgeSafeString(filters[@"name"]);
    NSMutableDictionary *params = [@{
        @"gameId": @432,
        @"classId": @4471,
        @"pageSize": @50,
        @"index": @(previous.count),
        @"searchFilter": query,
        @"sortField": @2,
        @"sortOrder": @"desc"
    } mutableCopy];
    NSString *mcVersion = PJCurseForgeSafeString(filters[@"mcVersion"]);
    if (mcVersion.length) {
        params[@"gameVersion"] = mcVersion;
    }
    id root = [self getEndpoint:@"mods/search" params:params];
    if (![root isKindOfClass:NSDictionary.class]) return nil;

    NSArray *data = [root[@"data"] isKindOfClass:NSArray.class] ? root[@"data"] : @[];
    NSMutableArray *results = previous ? [previous mutableCopy] : [NSMutableArray array];
    for (id rawItem in data) {
        if (![rawItem isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *item = rawItem;
        NSString *itemID = item[@"id"] ? [item[@"id"] description] : @"";
        if (!itemID.length) continue;
        NSDictionary *logo = [item[@"logo"] isKindOfClass:NSDictionary.class] ? item[@"logo"] : nil;
        [results addObject:[@{
            @"apiSource": @2,
            @"isModpack": @YES,
            @"id": itemID,
            @"title": PJCurseForgeSafeString(item[@"name"]),
            @"description": PJCurseForgeSafeString(item[@"summary"]),
            @"imageUrl": PJCurseForgeSafeString(logo[@"thumbnailUrl"])
        } mutableCopy]];
    }
    NSDictionary *pagination = [root[@"pagination"] isKindOfClass:NSDictionary.class] ? root[@"pagination"] : nil;
    NSUInteger totalCount = [pagination[@"totalCount"] respondsToSelector:@selector(unsignedIntegerValue)]
        ? [pagination[@"totalCount"] unsignedIntegerValue] : results.count;
    self.reachedLastPage = results.count >= totalCount;
    return results;
}

- (void)loadDetailsOfMod:(NSMutableDictionary *)item {
    PocketJAddonService *service = [[PocketJAddonService alloc] initWithCurseForgeKey:[self effectiveAPIKey]];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [service versionsForProvider:@"CurseForge" project:PJCurseForgeSafeString(item[@"id"]) minecraft:@"" loader:@"" compatibleOnly:NO completion:^(NSArray *versions, NSError *error) {
        self.lastError = error;
        NSMutableArray *names = [NSMutableArray array];
        NSMutableArray *games = [NSMutableArray array];
        NSMutableArray *urls = [NSMutableArray array];
        NSMutableArray *hashes = [NSMutableArray array];
        NSMutableArray *sizes = [NSMutableArray array];
        NSMutableArray *fileIDs = [NSMutableArray array];
        for (NSDictionary *version in versions) {
            if (![version isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *file = [version[@"payload"] isKindOfClass:NSDictionary.class] ? version[@"payload"] : @{};
            NSString *url = PJCurseForgeSafeString(file[@"url"]);
            NSString *cfFileID = file[@"cfFileID"] ? [file[@"cfFileID"] description] : @"";
            if (!url.length) {
                url = [NSString stringWithFormat:@"curseforge://%@/%@", PJCurseForgeSafeString(item[@"id"]), cfFileID];
            }
            NSString *mc = @"";
            NSArray *gameVersions = [version[@"gameVersions"] isKindOfClass:NSArray.class] ? version[@"gameVersions"] : @[];
            for (id candidateObj in gameVersions) {
                if (![candidateObj isKindOfClass:NSString.class]) continue;
                NSString *candidate = candidateObj;
                if ([candidate rangeOfString:@"^[0-9]+\\.[0-9]" options:NSRegularExpressionSearch].location != NSNotFound) {
                    mc = candidate;
                    break;
                }
            }
            NSDictionary *hashesMap = [file[@"hashes"] isKindOfClass:NSDictionary.class] ? file[@"hashes"] : @{};
            [names addObject:PJCurseForgeSafeString(version[@"title"])];
            [games addObject:mc];
            [urls addObject:url];
            [hashes addObject:PJCurseForgeSafeString(hashesMap[@"sha1"])];
            [sizes addObject:[file[@"size"] isKindOfClass:NSNumber.class] ? file[@"size"] : @0];
            [fileIDs addObject:cfFileID];
        }
        item[@"versionNames"] = names;
        item[@"mcVersionNames"] = games;
        item[@"versionUrls"] = urls;
        item[@"versionHashes"] = hashes;
        item[@"versionSizes"] = sizes;
        item[@"versionFileIDs"] = fileIDs;
        item[@"versionDetailsLoaded"] = @(!error);
        dispatch_semaphore_signal(done);
    }];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 120 * NSEC_PER_SEC))) {
        self.lastError = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil];
    }
}

- (void)installModpackFromDetail:(NSDictionary *)detail atIndex:(NSUInteger)index {
    NSArray *versionUrls = [detail[@"versionUrls"] isKindOfClass:NSArray.class] ? detail[@"versionUrls"] : @[];
    if (index >= versionUrls.count) {
        showDialog(localize(@"下载失败", nil), localize(@"所选版本信息无效。", nil));
        return;
    }
    NSString *url = PJCurseForgeSafeString(versionUrls[index]);
    if (![url hasPrefix:@"curseforge://"]) {
        [super installModpackFromDetail:detail atIndex:index];
        return;
    }
    NSArray *versionFileIDs = [detail[@"versionFileIDs"] isKindOfClass:NSArray.class] ? detail[@"versionFileIDs"] : @[];
    NSString *projectID = PJCurseForgeSafeString(detail[@"id"]);
    NSString *fileID = index < versionFileIDs.count ? [versionFileIDs[index] description] : @"";
    if (!fileID.length) {
        NSArray<NSString *> *parts = [[url substringFromIndex:@"curseforge://".length] componentsSeparatedByString:@"/"];
        if (parts.count >= 2) {
            if (!projectID.length) projectID = parts[0];
            fileID = parts[1];
        }
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSDictionary *root = (projectID.length && fileID.length)
            ? [self getEndpoint:[NSString stringWithFormat:@"mods/%@/files/%@/download-url", projectID, fileID] params:nil]
            : nil;
        NSString *download = ([root isKindOfClass:NSDictionary.class] && [ModpackUtils isValidDownloadURLString:root[@"data"]])
            ? root[@"data"] : nil;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!download.length) {
                NSString *pageURL = [CurseForgeAPI downloadPageURLForProjectID:projectID fileID:fileID websiteURL:nil];
                NSString *message = [NSString stringWithFormat:
                    localize(@"该整合包本体不允许第三方直接下载，请从官方页面手动下载 ZIP 后导入：\n%@", nil), pageURL];
                showDialog(localize(@"需要手动下载整合包", nil), message);
                return;
            }
            NSMutableDictionary *resolved = [detail mutableCopy];
            NSMutableArray *urls = [versionUrls mutableCopy];
            urls[index] = download;
            resolved[@"versionUrls"] = urls;
            [super installModpackFromDetail:resolved atIndex:index];
        });
    });
}

#pragma mark - Stage 5: Cross-Platform Exact-SHA1 Lookup

- (NSDictionary<NSString *, NSDictionary *> *)lookupModrinthFilesBySHA1:(NSArray<NSString *> *)sha1List {
    if (!self.allowCrossPlatformHashLookup || !sha1List.count) return @{};
    ModrinthAPI *modrinth = self.modrinthFallbackAPI;
    if (!modrinth) {
        modrinth = [ModrinthAPI new];
        modrinth.urlSession = self.urlSession;
        modrinth.maxRetryAfterDelay = self.maxRetryAfterDelay;
    }
    return [modrinth lookupFilesBySHA1:sha1List] ?: @{};
}

#pragma mark - Package Resolution & Submission

- (NSDictionary *)buildManualImportEntryWithProjectID:(id)projectID
                                               fileID:(id)fileID
                                             fileName:(NSString *)fileName
                                             required:(BOOL)required
                                                 file:(NSDictionary *)file
                                              project:(NSDictionary *)project
                                         targetSubdir:(NSString *)targetSubdir
                                                 sha1:(NSString *)sha1
                                                  md5:(NSString *)md5
                                               reason:(NSString *)reason {
    NSString *safeName = [fileName isKindOfClass:NSString.class] ? fileName : @"";
    NSString *subdir = targetSubdir.length ? targetSubdir : @"mods";
    NSString *targetPath = [ModpackUtils isSafeSingleFileName:safeName]
        ? [subdir stringByAppendingPathComponent:safeName]
        : subdir;

    NSDictionary *links = [project[@"links"] isKindOfClass:NSDictionary.class] ? project[@"links"] : nil;
    NSDictionary *logo = [project[@"logo"] isKindOfClass:NSDictionary.class] ? project[@"logo"] : nil;
    NSString *displayName = PJCurseForgeSafeString(project[@"name"]);
    if (!displayName.length) displayName = PJCurseForgeSafeString(file[@"displayName"]);
    if (!displayName.length) displayName = safeName;

    NSString *versionName = PJCurseForgeSafeString(file[@"displayName"]);
    if (!versionName.length) versionName = safeName;

    NSString *pageURL = [CurseForgeAPI downloadPageURLForProjectID:projectID
                                                            fileID:fileID
                                                        websiteURL:PJCurseForgeSafeString(links[@"websiteUrl"])];

    return @{
        @"projectID": projectID ?: @"",
        @"fileID": fileID ?: @"",
        @"fileName": safeName,
        @"required": @(required),
        @"displayName": displayName,
        @"iconUrl": PJCurseForgeSafeString(logo[@"thumbnailUrl"]),
        @"versionName": versionName,
        @"fileLength": [file[@"fileLength"] isKindOfClass:NSNumber.class] ? file[@"fileLength"] : @0,
        @"sha1": sha1 ?: @"",
        @"md5": md5 ?: @"",
        @"targetSubdir": subdir,
        @"targetPath": targetPath,
        @"source": @"curseforge",
        @"reason": reason ?: @"distribution_restricted",
        @"reasonText": PJCurseForgeReasonText(reason),
        @"downloadPageUrl": pageURL,
        @"status": @"pending"
    };
}

- (void)downloader:(MinecraftResourceDownloadTask *)downloader submitDownloadTasksFromPackage:(NSString *)package toPath:(NSString *)path {
    self.lastManualImports = @[];

    if (![package isKindOfClass:NSString.class] || !package.length ||
        ![path isKindOfClass:NSString.class] || !path.length) {
        [self failDownloader:downloader withMessage:@"Invalid CurseForge package or destination path."];
        return;
    }

    NSError *error = nil;
    if (![PocketJArchiveService validateArchive:package error:&error]) {
        [self failDownloader:downloader withMessage:error.localizedDescription ?: @"Invalid CurseForge archive."];
        return;
    }
    UZKArchive *archive = [[UZKArchive alloc] initWithPath:package error:&error];
    if (!archive || error) {
        [self failDownloader:downloader withMessage:[NSString stringWithFormat:
            @"Failed to open CurseForge package: %@", error.localizedDescription ?: @"unknown error"]];
        return;
    }

    NSString *effectivePrefix = [ModpackUtils detectArchiveRootPrefix:archive
                                                     manifestFilename:@"manifest.json"
                                                       explicitPrefix:self.archiveRootPrefix
                                                                error:&error];
    if (!effectivePrefix) {
        [self failDownloader:downloader withMessage:error.localizedDescription ?: @"Missing manifest.json."];
        return;
    }

    NSString *manifestPath = effectivePrefix.length
        ? [effectivePrefix stringByAppendingPathComponent:@"manifest.json"]
        : @"manifest.json";
    NSData *data = [ModpackUtils extractFileDataFromArchive:archive normalizedPath:manifestPath error:&error];
    id parsedManifest = data ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&error] : nil;
    if (![parsedManifest isKindOfClass:NSDictionary.class] || error) {
        [self failDownloader:downloader withMessage:error.localizedDescription ?: @"Invalid CurseForge manifest.json"];
        return;
    }
    NSDictionary *manifest = parsedManifest;
    NSDictionary *minecraftBlock = [manifest[@"minecraft"] isKindOfClass:NSDictionary.class] ? manifest[@"minecraft"] : nil;
    NSString *mc = PJCurseForgeSafeString(minecraftBlock[@"version"]);
    if (!mc.length) {
        [self failDownloader:downloader withMessage:@"Invalid CurseForge manifest.json: missing Minecraft version."];
        return;
    }

    // Validate overrides directory before any network work or task registration.
    NSString *rawOverrides = manifest[@"overrides"];
    NSString *effectiveOverrides = nil;
    if (rawOverrides == nil) {
        effectiveOverrides = @"overrides";
    } else if ([rawOverrides isKindOfClass:NSString.class]) {
        NSString *trimmed = [(NSString *)rawOverrides stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length > 0) {
            NSError *ovErr = nil;
            NSString *cleanOv = [ModpackUtils sanitizedRelativePath:trimmed error:&ovErr];
            if (!cleanOv) {
                [self failDownloader:downloader withMessage:ovErr.localizedDescription ?: @"Invalid overrides path."];
                return;
            }
            effectiveOverrides = cleanOv;
        }
    } else {
        [self failDownloader:downloader withMessage:@"Invalid overrides path."];
        return;
    }
    if (effectiveOverrides.length && effectivePrefix.length) {
        effectiveOverrides = [effectivePrefix stringByAppendingPathComponent:effectiveOverrides];
    }

    id rawFilesObj = manifest[@"files"];
    if (rawFilesObj != nil && ![rawFilesObj isKindOfClass:NSArray.class]) {
        [self failDownloader:downloader withMessage:@"Invalid CurseForge manifest.json: files must be an array."];
        return;
    }
    NSArray *rawFiles = [rawFilesObj isKindOfClass:NSArray.class] ? rawFilesObj : @[];

    NSString *gameRoot = [self gameRootForDownloader:downloader fallbackPath:path];
    NSMutableDictionary *targetProfile = [self targetProfileForDownloader:downloader];
    NSString *cacheRoot = self.cacheRootDirectory.length
        ? self.cacheRootDirectory
        : [ModpackUtils defaultContentCacheRootForGameRoot:gameRoot];

    NSMutableArray<NSDictionary *> *selectedEntries = [NSMutableArray array];
    NSMutableArray<NSNumber *> *uniqueFileIDs = [NSMutableArray array];
    NSMutableSet<NSNumber *> *seenFileIDs = [NSMutableSet set];
    NSMutableArray<NSNumber *> *uniqueProjectIDs = [NSMutableArray array];
    NSMutableSet<NSNumber *> *seenProjectIDs = [NSMutableSet set];
    NSMutableArray<NSDictionary *> *manualImports = [NSMutableArray array];

    for (id rawEntry in rawFiles) {
        if (![rawEntry isKindOfClass:NSDictionary.class]) continue;
        NSDictionary *entry = rawEntry;
        // Per CurseForge manifest spec, omitted "required" defaults to true.
        BOOL required = (entry[@"required"] == nil || entry[@"required"] == NSNull.null)
            ? YES : [entry[@"required"] boolValue];
        if (!required && !self.includeOptionalFiles) continue;

        long long projectID = PJCurseForgePositiveID(entry[@"projectID"]);
        long long fileID = PJCurseForgePositiveID(entry[@"fileID"]);
        if (projectID <= 0 || fileID <= 0) {
            if (required) {
                [manualImports addObject:[self buildManualImportEntryWithProjectID:entry[@"projectID"]
                                                                            fileID:entry[@"fileID"]
                                                                          fileName:@""
                                                                          required:YES
                                                                              file:nil
                                                                           project:nil
                                                                      targetSubdir:@"mods"
                                                                              sha1:@""
                                                                               md5:@""
                                                                            reason:@"missing_metadata"]];
            }
            continue;
        }

        [selectedEntries addObject:@{
            @"projectID": @(projectID),
            @"fileID": @(fileID),
            @"required": @(required)
        }];
        if (![seenFileIDs containsObject:@(fileID)]) {
            [seenFileIDs addObject:@(fileID)];
            [uniqueFileIDs addObject:@(fileID)];
        }
        if (![seenProjectIDs containsObject:@(projectID)]) {
            [seenProjectIDs addObject:@(projectID)];
            [uniqueProjectIDs addObject:@(projectID)];
        }
    }

    // Batch fetch file metadata (POST /v1/mods/files).
    NSMutableDictionary<NSString *, NSDictionary *> *filesByID = [NSMutableDictionary dictionary];
    for (NSUInteger offset = 0; offset < uniqueFileIDs.count; offset += 50) {
        if ([self isDownloaderCancelled:downloader]) return;
        NSArray<NSNumber *> *batch = [uniqueFileIDs subarrayWithRange:
            NSMakeRange(offset, MIN((NSUInteger)50, uniqueFileIDs.count - offset))];
        id root = [self requestEndpoint:@"mods/files" method:@"POST" body:@{@"fileIds": batch} params:nil];
        if (![root isKindOfClass:NSDictionary.class]) {
            [self failDownloader:downloader withMessage:self.lastError.localizedDescription ?: @"Failed to fetch CurseForge file metadata."];
            return;
        }
        NSArray *returnedFiles = [root[@"data"] isKindOfClass:NSArray.class] ? root[@"data"] : @[];
        for (id rawFile in returnedFiles) {
            if (![rawFile isKindOfClass:NSDictionary.class]) continue;
            long long fid = PJCurseForgePositiveID(rawFile[@"id"]);
            if (fid > 0) {
                filesByID[@(fid).stringValue] = rawFile;
            }
        }
    }

    // Best-effort batch fetch project metadata (POST /v1/mods) for classId directory routing & rich UI info.
    NSMutableDictionary<NSString *, NSDictionary *> *projectsByID = [NSMutableDictionary dictionary];
    for (NSUInteger offset = 0; offset < uniqueProjectIDs.count; offset += 50) {
        if ([self isDownloaderCancelled:downloader]) return;
        NSArray<NSNumber *> *batch = [uniqueProjectIDs subarrayWithRange:
            NSMakeRange(offset, MIN((NSUInteger)50, uniqueProjectIDs.count - offset))];
        id root = [self requestEndpoint:@"mods" method:@"POST" body:@{@"modIds": batch} params:nil];
        if (![root isKindOfClass:NSDictionary.class]) {
            NSLog(@"[CurseForge] Batch project metadata lookup degraded: %@", self.lastError.localizedDescription);
            break;
        }
        NSArray *returnedProjects = [root[@"data"] isKindOfClass:NSArray.class] ? root[@"data"] : @[];
        for (id rawProject in returnedProjects) {
            if (![rawProject isKindOfClass:NSDictionary.class]) continue;
            long long pid = PJCurseForgePositiveID(rawProject[@"id"]);
            if (pid > 0) {
                projectsByID[@(pid).stringValue] = rawProject;
            }
        }
    }

    // Stages 1-4: Validate metadata, check local verified cache, resolve official download URLs.
    NSMutableArray<NSDictionary *> *plannedDownloads = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *unresolvedEntries = [NSMutableArray array];
    NSMutableArray<NSString *> *sha1sForCrossPlatform = [NSMutableArray array];

    for (NSDictionary *entry in selectedEntries) {
        if ([self isDownloaderCancelled:downloader]) return;
        NSNumber *projectIDNum = entry[@"projectID"];
        NSNumber *fileIDNum = entry[@"fileID"];
        long long projectID = projectIDNum.longLongValue;
        long long fileID = fileIDNum.longLongValue;
        BOOL required = [entry[@"required"] boolValue];

        NSDictionary *file = filesByID[fileIDNum.stringValue];
        NSDictionary *project = projectsByID[projectIDNum.stringValue];
        NSInteger classID = [project[@"classId"] respondsToSelector:@selector(integerValue)]
            ? [project[@"classId"] integerValue] : 0;

        if (!file) {
            if (required) {
                [manualImports addObject:[self buildManualImportEntryWithProjectID:projectIDNum
                                                                            fileID:fileIDNum
                                                                          fileName:@""
                                                                          required:YES
                                                                              file:nil
                                                                           project:project
                                                                      targetSubdir:[CurseForgeAPI targetSubdirectoryForClassID:classID fileName:nil]
                                                                              sha1:@""
                                                                               md5:@""
                                                                            reason:@"missing_metadata"]];
            }
            continue;
        }

        // Verify returned file's modId/id match the manifest entry.
        long long returnedFileID = PJCurseForgePositiveID(file[@"id"]);
        long long returnedModID = PJCurseForgePositiveID(file[@"modId"]);
        if ((returnedFileID > 0 && returnedFileID != fileID) ||
            (returnedModID > 0 && returnedModID != projectID)) {
            if (required) {
                [manualImports addObject:[self buildManualImportEntryWithProjectID:projectIDNum
                                                                            fileID:fileIDNum
                                                                          fileName:PJCurseForgeSafeString(file[@"fileName"])
                                                                          required:YES
                                                                              file:file
                                                                           project:project
                                                                      targetSubdir:[CurseForgeAPI targetSubdirectoryForClassID:classID fileName:nil]
                                                                              sha1:@""
                                                                               md5:@""
                                                                            reason:@"project_mismatch"]];
            }
            continue;
        }

        NSString *fileName = PJCurseForgeSafeString(file[@"fileName"]);
        NSString *targetSubdir = [CurseForgeAPI targetSubdirectoryForClassID:classID fileName:fileName];

        NSString *sha1 = @"";
        NSString *md5 = @"";
        NSArray *hashes = [file[@"hashes"] isKindOfClass:NSArray.class] ? file[@"hashes"] : @[];
        for (id rawHash in hashes) {
            if (![rawHash isKindOfClass:NSDictionary.class]) continue;
            NSInteger algo = [rawHash[@"algo"] integerValue];
            NSString *val = PJCurseForgeSafeString(rawHash[@"value"]);
            if (algo == 1 && [ModpackUtils isValidHexHash:val expectedLength:40]) {
                sha1 = val.lowercaseString;
            } else if (algo == 2 && [ModpackUtils isValidHexHash:val expectedLength:32]) {
                md5 = val.lowercaseString;
            }
        }
        unsigned long long fileLength = [file[@"fileLength"] respondsToSelector:@selector(unsignedLongLongValue)]
            ? [file[@"fileLength"] unsignedLongLongValue] : 0;
        BOOL isAvailable = (file[@"isAvailable"] == nil || file[@"isAvailable"] == NSNull.null)
            ? YES : [file[@"isAvailable"] boolValue];

        if (![ModpackUtils isSafeSingleFileName:fileName]) {
            if (required) {
                [manualImports addObject:[self buildManualImportEntryWithProjectID:projectIDNum
                                                                            fileID:fileIDNum
                                                                          fileName:fileName
                                                                          required:YES
                                                                              file:file
                                                                           project:project
                                                                      targetSubdir:targetSubdir
                                                                              sha1:sha1
                                                                               md5:md5
                                                                            reason:@"invalid_filename"]];
            }
            continue;
        }

        NSString *relativePath = [targetSubdir stringByAppendingPathComponent:fileName];
        NSError *pathError = nil;
        NSString *destFilePath = [ModpackUtils safeDestinationPathForRelativePath:relativePath underRoot:path error:&pathError];
        if (!destFilePath) {
            [self failDownloader:downloader withMessage:pathError.localizedDescription ?: @"Unsafe CurseForge file path."];
            return;
        }

        // Stage 1: Verified local content cache or already-verified file on disk.
        if ([ModpackUtils materializeCachedFileToPath:destFilePath
                                         expectedSize:fileLength
                                                 sha1:sha1.length ? sha1 : nil
                                               sha512:nil
                                                  md5:md5.length ? md5 : nil
                                            cacheRoot:cacheRoot
                                                error:nil]) {
            NSLog(@"[ModpackDL] Reused cached CurseForge file %@", relativePath);
            continue;
        }

        // Stage 2: Official file metadata downloadUrl.
        BOOL permitted = isAvailable && ![project[@"allowModDistribution"] isEqual:@NO];
        NSString *url = permitted && [ModpackUtils isValidDownloadURLString:file[@"downloadUrl"]]
            ? [(NSString *)file[@"downloadUrl"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
            : nil;

        // Stage 3: Official download-url API (when metadata omitted downloadUrl and file is available).
        if (!url.length && permitted) {
            id dlRoot = [self getEndpoint:[NSString stringWithFormat:@"mods/%lld/files/%lld/download-url", projectID, fileID] params:nil];
            if ([dlRoot isKindOfClass:NSDictionary.class] && [ModpackUtils isValidDownloadURLString:dlRoot[@"data"]]) {
                url = [(NSString *)dlRoot[@"data"] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
            }
        }

        if (url.length) {
            [plannedDownloads addObject:@{
                @"url": url,
                @"candidates": @[url],
                @"size": @(fileLength),
                @"sha1": sha1,
                @"sha512": @"",
                @"md5": md5,
                @"relativePath": relativePath,
                @"destFilePath": destFilePath
            }];
            continue;
        }

        NSString *reason = isAvailable ? @"distribution_restricted" : @"file_unavailable";
        if (sha1.length) {
            [sha1sForCrossPlatform addObject:sha1];
        }
        [unresolvedEntries addObject:@{
            @"projectID": projectIDNum,
            @"fileID": fileIDNum,
            @"fileName": fileName,
            @"required": @(required),
            @"file": file,
            @"project": project ?: @{},
            @"targetSubdir": targetSubdir,
            @"relativePath": relativePath,
            @"destFilePath": destFilePath,
            @"fileLength": @(fileLength),
            @"sha1": sha1,
            @"md5": md5,
            @"reason": reason
        }];
    }

    // Stage 5: Cross-platform exact-SHA1 lookup on Modrinth (author's identical published artifact).
    NSDictionary<NSString *, NSDictionary *> *modrinthMatches = sha1sForCrossPlatform.count
        ? [self lookupModrinthFilesBySHA1:sha1sForCrossPlatform] : @{};

    for (NSDictionary *unresolved in unresolvedEntries) {
        NSString *sha1 = unresolved[@"sha1"];
        unsigned long long expectedSize = [unresolved[@"fileLength"] unsignedLongLongValue];
        NSDictionary *mrMatch = sha1.length ? modrinthMatches[sha1] : nil;
        unsigned long long mrSize = [mrMatch[@"size"] respondsToSelector:@selector(unsignedLongLongValue)]
            ? [mrMatch[@"size"] unsignedLongLongValue] : 0;
        BOOL sizeMatches = (expectedSize == 0 || mrSize == 0 || expectedSize == mrSize);

        if (mrMatch && [ModpackUtils isValidDownloadURLString:mrMatch[@"url"]] && sizeMatches) {
            NSString *mrURL = mrMatch[@"url"];
            NSString *mrSha512 = PJCurseForgeSafeString(mrMatch[@"sha512"]);
            NSLog(@"[CurseForge] Resolved restricted file %@ via exact SHA-1 match on Modrinth", unresolved[@"fileName"]);
            [plannedDownloads addObject:@{
                @"url": mrURL,
                @"candidates": @[mrURL],
                @"size": @(expectedSize ?: mrSize),
                @"sha1": sha1,
                @"sha512": mrSha512,
                @"md5": unresolved[@"md5"] ?: @"",
                @"relativePath": unresolved[@"relativePath"],
                @"destFilePath": unresolved[@"destFilePath"]
            }];
            continue;
        }

        // Stage 6/7: Record as structured manual import without failing the rest of the modpack.
        if ([unresolved[@"required"] boolValue]) {
            NSDictionary *proj = [unresolved[@"project"] count] ? unresolved[@"project"] : nil;
            [manualImports addObject:[self buildManualImportEntryWithProjectID:unresolved[@"projectID"]
                                                                        fileID:unresolved[@"fileID"]
                                                                      fileName:unresolved[@"fileName"]
                                                                      required:YES
                                                                          file:unresolved[@"file"]
                                                                       project:proj
                                                                  targetSubdir:unresolved[@"targetSubdir"]
                                                                          sha1:sha1
                                                                           md5:unresolved[@"md5"]
                                                                        reason:unresolved[@"reason"]]];
        }
    }

    self.lastManualImports = [manualImports copy];

    // Phase 2: Register batchCompletion BEFORE submitting any download tasks.
    NSString *capturedPackage = [package copy];
    NSString *capturedDest = [path copy];
    NSString *capturedOverrides = [effectiveOverrides copy];
    [self setBatchCompletion:^{
        if (!capturedOverrides.length) return;
        NSError *overrideError = nil;
        UZKArchive *overrideArchive = [[UZKArchive alloc] initWithPath:capturedPackage error:&overrideError];
        if (!overrideArchive || overrideError) {
            [ModpackAPI failDownloader:downloader withMessage:[NSString stringWithFormat:
                @"Failed to reopen CurseForge package for overrides: %@", overrideError.localizedDescription ?: @"unknown error"]];
            return;
        }
        [ModpackUtils archive:overrideArchive extractDirectory:capturedOverrides toPath:capturedDest error:&overrideError];
        if (overrideError) {
            [ModpackAPI failDownloader:downloader withMessage:overrideError.localizedDescription];
        }
    } onDownloader:downloader];

    NSUInteger submittedCount = 0;
    for (NSDictionary *plan in plannedDownloads) {
        if ([self isDownloaderCancelled:downloader]) {
            [self setBatchCompletion:nil onDownloader:downloader];
            return;
        }
        NSString *url = plan[@"url"];
        NSArray<NSString *> *candidates = plan[@"candidates"];
        NSUInteger size = [plan[@"size"] unsignedIntegerValue];
        NSString *sha1 = [plan[@"sha1"] length] ? plan[@"sha1"] : nil;
        NSString *sha512 = [plan[@"sha512"] length] ? plan[@"sha512"] : nil;
        NSString *md5 = [plan[@"md5"] length] ? plan[@"md5"] : nil;
        NSString *relativePath = plan[@"relativePath"];
        NSString *destFilePath = plan[@"destFilePath"];

        NSString *capturedCacheRoot = [cacheRoot copy];
        NSString *capturedFilePath = [destFilePath copy];
        NSString *capturedSha1 = [sha1 copy];
        NSString *capturedSha512 = [sha512 copy];
        NSString *capturedMd5 = [md5 copy];
        void (^onSuccess)(void) = ^{
            if (capturedCacheRoot.length && (capturedSha1.length || capturedSha512.length || capturedMd5.length)) {
                [ModpackUtils storeVerifiedFileAtPath:capturedFilePath
                                                 sha1:capturedSha1
                                               sha512:capturedSha512
                                                  md5:capturedMd5
                                            cacheRoot:capturedCacheRoot];
            }
        };

        NSURLSessionDownloadTask *task = [self submitDownloadTaskOn:downloader
                                                                url:url
                                                               size:size
                                                               sha1:sha1
                                                             sha512:sha512
                                                            altName:relativePath
                                                             toPath:destFilePath
                                                         candidates:candidates
                                                            success:onSuccess];
        if (task) {
            [task resume];
        }
        submittedCount++;
        if ([self isDownloaderCancelled:downloader]) {
            [self setBatchCompletion:nil onDownloader:downloader];
            return;
        }
    }

    // Parse primary modLoader (falling back to first recognized loader if primary flag is omitted).
    NSString *loader = @"vanilla";
    NSString *loaderVersion = @"";
    NSArray *modLoaders = [minecraftBlock[@"modLoaders"] isKindOfClass:NSArray.class] ? minecraftBlock[@"modLoaders"] : @[];
    for (int pass = 0; pass < 2 && [loader isEqualToString:@"vanilla"]; pass++) {
        for (id rawLoaderEntry in modLoaders) {
            if (![rawLoaderEntry isKindOfClass:NSDictionary.class]) continue;
            NSDictionary *loaderEntry = rawLoaderEntry;
            if (pass == 0 && ![loaderEntry[@"primary"] boolValue]) continue;
            NSString *identifier = PJCurseForgeSafeString(loaderEntry[@"id"]);
            NSString *lowerIdentifier = identifier.lowercaseString;
            for (NSString *kind in @[@"neoforge", @"forge", @"fabric", @"quilt"]) {
                NSString *prefix = [kind stringByAppendingString:@"-"];
                if ([lowerIdentifier hasPrefix:prefix] && identifier.length > prefix.length) {
                    loader = kind;
                    loaderVersion = [identifier substringFromIndex:prefix.length];
                    break;
                }
            }
            if (![loader isEqualToString:@"vanilla"]) break;
        }
    }

    if ([loader isEqualToString:@"vanilla"]) {
        NSDictionary *detected = [PocketJInstanceVerifier detectComponentsFromVersionsRoot:
            [path stringByAppendingPathComponent:@"versions"]];
        NSString *detectedLoader = PJCurseForgeSafeString(detected[@"loader"]);
        if (detectedLoader.length && ![detectedLoader isEqualToString:@"vanilla"] &&
            [PJCurseForgeSafeString(detected[@"loaderVersion"]) length]) {
            loader = detectedLoader;
            loaderVersion = detected[@"loaderVersion"];
            if (!mc.length) mc = PJCurseForgeSafeString(detected[@"minecraftVersion"]);
            NSLog(@"[Modpack] Loader detected from the instance folders: %@ %@", loader, loaderVersion);
        }
    }

    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    values[@"lastVersionId"] = mc;
    values[@"pocketjMinecraftVersion"] = mc;
    values[@"pocketjLoader"] = loader;
    values[@"pocketjLoaderVersion"] = loaderVersion;
    values[@"pocketjLoaderInstallPending"] = @(!([loader isEqualToString:@"vanilla"] && loaderVersion.length == 0));
    values[@"pocketjResourcesVerified"] = @NO;

    NSArray<NSString *> *removeKeys = nil;
    if (manualImports.count > 0) {
        values[@"pocketjManualImports"] = manualImports;
        values[@"pocketjManualImportsCount"] = @(manualImports.count);
    } else {
        removeKeys = @[@"pocketjManualImports", @"pocketjManualImportsCount"];
    }

    if (![ModpackUtils applyProfileValues:values
                               removeKeys:removeKeys
                          toTargetProfile:targetProfile
                                 gameRoot:gameRoot]) {
        NSLog(@"[Modpack] Could not store the modpack components in the profile.");
    }

    [self finishPackageRegistrationOn:downloader submittedCount:submittedCount];
}

#pragma mark - Stage 6/7: Manual Import Verification & Cache Reuse

+ (NSArray<NSString *> *)expandLocalPaths:(NSArray<NSString *> *)paths {
    NSFileManager *fm = NSFileManager.defaultManager;
    NSMutableArray<NSString *> *files = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (id rawPath in paths) {
        if (![rawPath isKindOfClass:NSString.class] || ![(NSString *)rawPath length]) continue;
        NSString *candidate = rawPath;
        BOOL isDir = NO;
        if (![fm fileExistsAtPath:candidate isDirectory:&isDir]) continue;
        if (!isDir) {
            if (![seen containsObject:candidate]) {
                [seen addObject:candidate];
                [files addObject:candidate];
            }
            continue;
        }
        NSDirectoryEnumerator *enumerator = [fm enumeratorAtPath:candidate];
        for (NSString *rel in enumerator) {
            if ([ModpackUtils isIgnoredArchiveEntryPath:rel]) continue;
            NSString *full = [candidate stringByAppendingPathComponent:rel];
            BOOL childDir = NO;
            if ([fm fileExistsAtPath:full isDirectory:&childDir] && !childDir) {
                if (![seen containsObject:full]) {
                    [seen addObject:full];
                    [files addObject:full];
                }
            }
        }
    }
    return files;
}

+ (NSDictionary *)matchAndImportLocalFiles:(NSArray<NSString *> *)localFilePaths
                      againstManualImports:(NSArray<NSDictionary *> *)manualImports
                           toGameDirectory:(NSString *)destPath
                                 cacheRoot:(NSString *)cacheRoot {
    NSMutableArray<NSDictionary *> *imported = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *remaining = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *mismatched = [NSMutableArray array];
    NSMutableArray<NSString *> *unmatched = [NSMutableArray array];

    if (![manualImports isKindOfClass:NSArray.class] || !manualImports.count) {
        return @{@"imported": imported, @"remaining": remaining, @"mismatched": mismatched, @"unmatched": unmatched};
    }

    NSArray<NSString *> *candidateFiles = [self expandLocalPaths:localFilePaths];
    NSMutableDictionary<NSString *, NSString *> *sha1ByPath = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSString *> *md5ByPath = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSNumber *> *sizeByPath = [NSMutableDictionary dictionary];
    NSFileManager *fm = NSFileManager.defaultManager;

    for (NSString *filePath in candidateFiles) {
        NSDictionary *attrs = [fm attributesOfItemAtPath:filePath error:nil];
        if (![attrs[NSFileType] isEqualToString:NSFileTypeRegular]) continue;
        sizeByPath[filePath] = attrs[NSFileSize] ?: @0;
        NSString *s1 = [ModpackUtils sha1ForFileAtPath:filePath];
        if (s1.length) sha1ByPath[filePath] = s1.lowercaseString;
        NSString *m5 = [ModpackUtils md5ForFileAtPath:filePath];
        if (m5.length) md5ByPath[filePath] = m5.lowercaseString;
    }

    NSMutableSet<NSString *> *consumedPaths = [NSMutableSet set];
    NSMutableSet<NSString *> *reportedMismatchPaths = [NSMutableSet set];

    for (NSDictionary *entry in manualImports) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *expectedSha1 = PJCurseForgeSafeString(entry[@"sha1"]).lowercaseString;
        NSString *expectedMd5 = PJCurseForgeSafeString(entry[@"md5"]).lowercaseString;
        NSString *expectedName = PJCurseForgeSafeString(entry[@"fileName"]);
        unsigned long long expectedSize = [entry[@"fileLength"] respondsToSelector:@selector(unsignedLongLongValue)]
            ? [entry[@"fileLength"] unsignedLongLongValue] : 0;
        NSString *targetSubdir = PJCurseForgeSafeString(entry[@"targetSubdir"]);
        if (!targetSubdir.length) targetSubdir = @"mods";

        BOOL hasSha1 = [ModpackUtils isValidHexHash:expectedSha1 expectedLength:40];
        BOOL hasMd5 = [ModpackUtils isValidHexHash:expectedMd5 expectedLength:32];

        NSString *matchedPath = nil;
        for (NSString *filePath in candidateFiles) {
            if ([consumedPaths containsObject:filePath]) continue;
            unsigned long long candidateSize = [sizeByPath[filePath] unsignedLongLongValue];
            if (hasSha1) {
                if ([sha1ByPath[filePath] isEqualToString:expectedSha1] &&
                    (expectedSize == 0 || candidateSize == expectedSize)) {
                    matchedPath = filePath;
                    break;
                }
            } else if (hasMd5) {
                if ([md5ByPath[filePath] isEqualToString:expectedMd5] &&
                    (expectedSize == 0 || candidateSize == expectedSize)) {
                    matchedPath = filePath;
                    break;
                }
            } else if (expectedName.length && expectedSize > 0) {
                if ([filePath.lastPathComponent isEqualToString:expectedName] && candidateSize == expectedSize) {
                    matchedPath = filePath;
                    break;
                }
            }
        }

        if (matchedPath) {
            NSString *finalFileName = [ModpackUtils isSafeSingleFileName:expectedName]
                ? expectedName : matchedPath.lastPathComponent;
            NSString *relPath = [targetSubdir stringByAppendingPathComponent:finalFileName];
            NSError *copyErr = nil;
            NSString *destFilePath = [ModpackUtils safeDestinationPathForRelativePath:relPath underRoot:destPath error:&copyErr];
            if (destFilePath && [ModpackUtils atomicCopyFileAtPath:matchedPath toPath:destFilePath error:&copyErr]) {
                if (cacheRoot.length) {
                    [ModpackUtils storeVerifiedFileAtPath:destFilePath
                                                     sha1:sha1ByPath[matchedPath]
                                                   sha512:nil
                                                      md5:md5ByPath[matchedPath]
                                                cacheRoot:cacheRoot];
                }
                [consumedPaths addObject:matchedPath];
                NSMutableDictionary *doneEntry = [entry mutableCopy];
                doneEntry[@"status"] = @"imported";
                doneEntry[@"importedFrom"] = matchedPath;
                doneEntry[@"targetPath"] = relPath;
                [imported addObject:doneEntry];
                continue;
            }
        }

        // Detect same-filename wrong-version uploads and report them clearly without accepting them.
        if (expectedName.length && (hasSha1 || hasMd5 || expectedSize > 0)) {
            for (NSString *filePath in candidateFiles) {
                if ([consumedPaths containsObject:filePath]) continue;
                if ([filePath.lastPathComponent caseInsensitiveCompare:expectedName] == NSOrderedSame) {
                    [reportedMismatchPaths addObject:filePath];
                    [mismatched addObject:@{
                        @"projectID": entry[@"projectID"] ?: @"",
                        @"fileID": entry[@"fileID"] ?: @"",
                        @"expectedFileName": expectedName,
                        @"localPath": filePath,
                        @"expectedSha1": expectedSha1,
                        @"actualSha1": sha1ByPath[filePath] ?: @"",
                        @"reason": @"hash_mismatch",
                        @"message": localize(@"所选文件与清单校验值不匹配，可能是版本错误，已拒绝导入。", nil)
                    }];
                }
            }
        }

        [remaining addObject:entry];
    }

    for (NSString *filePath in candidateFiles) {
        if (![consumedPaths containsObject:filePath] && ![reportedMismatchPaths containsObject:filePath]) {
            [unmatched addObject:filePath];
        }
    }

    return @{
        @"imported": imported,
        @"remaining": remaining,
        @"mismatched": mismatched,
        @"unmatched": unmatched
    };
}

+ (NSArray<NSDictionary *> *)resolveCachedManualImports:(NSArray<NSDictionary *> *)manualImports
                                        toGameDirectory:(NSString *)destPath
                                              cacheRoot:(NSString *)cacheRoot
                                              remaining:(NSArray<NSDictionary *> **)remainingOut {
    NSMutableArray<NSDictionary *> *resolved = [NSMutableArray array];
    NSMutableArray<NSDictionary *> *stillPending = [NSMutableArray array];

    for (NSDictionary *entry in manualImports) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *fileName = PJCurseForgeSafeString(entry[@"fileName"]);
        NSString *targetSubdir = PJCurseForgeSafeString(entry[@"targetSubdir"]);
        if (!targetSubdir.length) targetSubdir = @"mods";
        NSString *sha1 = PJCurseForgeSafeString(entry[@"sha1"]);
        NSString *md5 = PJCurseForgeSafeString(entry[@"md5"]);
        unsigned long long fileLength = [entry[@"fileLength"] respondsToSelector:@selector(unsignedLongLongValue)]
            ? [entry[@"fileLength"] unsignedLongLongValue] : 0;

        if ([ModpackUtils isSafeSingleFileName:fileName]) {
            NSString *relPath = [targetSubdir stringByAppendingPathComponent:fileName];
            NSString *destFilePath = [ModpackUtils safeDestinationPathForRelativePath:relPath underRoot:destPath error:nil];
            if (destFilePath && [ModpackUtils materializeCachedFileToPath:destFilePath
                                                             expectedSize:fileLength
                                                                     sha1:sha1.length ? sha1 : nil
                                                                   sha512:nil
                                                                      md5:md5.length ? md5 : nil
                                                                cacheRoot:cacheRoot
                                                                    error:nil]) {
                NSMutableDictionary *doneEntry = [entry mutableCopy];
                doneEntry[@"status"] = @"cached";
                doneEntry[@"targetPath"] = relPath;
                [resolved addObject:doneEntry];
                continue;
            }
        }
        [stillPending addObject:entry];
    }

    if (remainingOut) *remainingOut = stillPending;
    return resolved;
}

@end
