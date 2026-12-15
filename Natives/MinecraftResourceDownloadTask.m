#include "PocketJEnvironment.h"
#include <CommonCrypto/CommonDigest.h>

#import "authenticator/BaseAuthenticator.h"
#import "installer/modpack/ModpackAPI.h"
#import "MinecraftResourceDownloadTask.h"
#import "MinecraftResourceUtils.h"
#import "Core/PJLaunchCoordinator.h"
#import "PocketJSharedResources.h"
#import "PocketJDownloadManager.h"
#import "PocketJSourceRegistry.h"
#import "PLProfiles.h"
#import "UnzipKit.h"
#import "ios_uikit_bridge.h"
#import "utils.h"

@interface MinecraftResourceDownloadTask ()
@property(atomic) BOOL stopped;
@property(atomic) BOOL terminalFailureDelivered;
@property BOOL registrationClosed, stageScheduled;
/// How many files of the batch were registered and how many finished.
@property(atomic) NSUInteger registeredFileCount;
@property(atomic) NSUInteger finishedFileCount;
/// The request of every file, so a single file can be retried or stopped.
@property(atomic) NSMutableDictionary<NSString *, PJDownloadRequest *> *requestsByName;
@end

@implementation MinecraftResourceDownloadTask

- (instancetype)init {
    self = [super init];
    _gameRoot = [@(PocketJGetEnv("POCKETJ_GAME_DIR")) copy];
    _profileName = [PLProfiles.current.selectedProfileName copy];
    _targetProfile = [PLProfiles.current.selectedProfile mutableCopy];
    _installingPackage = _targetProfile[@"pocketjPendingModpack"] != nil;
    self.fileList = [NSMutableArray new];
    self.progressList = [NSMutableArray new];
    self.requestsByName = [NSMutableDictionary new];
    return self;
}

// Add file to the queue
/// Fetch one file.
///
/// The transfer itself is done by PocketJDownloadManager, the single download
/// implementation of the launcher: it registers the whole batch before it
/// starts, verifies the file, resumes an interrupted transfer and falls back
/// to the next candidate source. The progress of every file is still reported
/// through the progress tree of this task.
/// See PLAN_v1.8.md P2-01 and P2-02.
- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUInteger)size sha:(NSString *)sha altName:(NSString *)altName toPath:(NSString *)path success:(void (^)())success {
    return [self createDownloadTask:url size:size sha:sha altName:altName toPath:path candidates:nil sha512:nil success:success];
}

- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUInteger)size sha:(NSString *)sha altName:(NSString *)altName toPath:(NSString *)path candidates:(NSArray<NSString *> *)urls sha512:(NSString *)sha512 success:(dispatch_block_t)success {
    if (self.stopped || self.progress.cancelled || self.terminalFailureDelivered) return nil;
    BOOL fileExists = !self.coreOnly && [NSFileManager.defaultManager fileExistsAtPath:path];
    NSString *entryClass = self.metadata[@"mainClass"];
    BOOL checksFabricEntry = [altName hasPrefix:@"net.fabricmc:fabric-loader:"] &&
        [entryClass hasPrefix:@"net.fabricmc.loader."] && [entryClass hasSuffix:@".KnotClient"];
    // The download manager verifies the finished `.part` file before it is
    // moved into place, so the verifier has to check the path it is given.
    // Reading the final path here made every fresh download fail the check.
    BOOL (^verifyFile)(NSString *) = ^BOOL(NSString *candidatePath){
        NSString *extension = path.pathExtension.lowercaseString;
        if ([@[@"jar", @"zip", @"mrpack"] containsObject:extension]) {
            NSFileHandle *file = [NSFileHandle fileHandleForReadingAtPath:candidatePath];
            NSData *header = [file readDataOfLength:4];
            [file closeFile];
            if (header.length != 4 || memcmp(header.bytes, "PK\003\004", 4)) return NO;
        }
        if ([extension isEqual:@"json"] && !sha.length && !sha512.length) {
            NSData *data = [NSData dataWithContentsOfFile:candidatePath];
            if (!data || ![[NSJSONSerialization JSONObjectWithData:data options:0 error:nil] isKindOfClass:NSDictionary.class]) return NO;
        }
        if (!checksFabricEntry) return YES;
        NSString *entry = [[entryClass stringByReplacingOccurrencesOfString:@"." withString:@"/"] stringByAppendingString:@".class"];
        UZKArchive *archive = [[UZKArchive alloc] initWithPath:candidatePath error:nil];
        return [[archive extractDataFromFile:entry error:nil] length] > 0;
    };
    if (fileExists && [PocketJDownloadManager verifyFileAtPath:path sha1:sha sha256:nil sha512:sha512 expectedSize:size verifier:verifyFile]) {
        NSLog(@"[MCDL] Reusing verified local file %@", altName ?: path.lastPathComponent);
        if (success) success();
        return nil;
    } else if (![self checkAccessWithDialog:YES]) {
        return nil;
    }

    NSString *name = altName ?: path.lastPathComponent;
    NSString *identifier = [NSString stringWithFormat:@"mcdl:%@:%@", path.stringByStandardizingPath, altName ?: @""];
    @synchronized (self) {
        PJDownloadRequest *existing = self.requestsByName[name];
        if (existing && [existing.identifier isEqual:identifier] && !success &&
            [existing.sha1 isEqual:(sha ?: @"")] && [(existing.sha512 ?: @"") isEqual:(sha512 ?: @"")]) return nil;
        if (existing) name = path;
    }
    NSURL *downloadURL = url.length ? [NSURL URLWithString:url] : nil;
    if (!downloadURL.host.length ||
        ![@[@"https", @"http"] containsObject:downloadURL.scheme.lowercaseString ?: @""]) {
        [self finishDownloadWithErrorString:[NSString stringWithFormat:
            localize(@"缺少必要文件 %@，且没有可用的下载地址。", nil), name]];
        return nil;
    }

    // Register the file before it is fetched, so the progress never reaches
    // 100 percent while a file is still missing.
    NSProgress *progress = [NSProgress progressWithTotalUnitCount:size > 0 ? size : 1];
    progress.kind = NSProgressKindFile;
    NSProgress *verified = [NSProgress discreteProgressWithTotalUnitCount:1];
    @synchronized (self) {
        [self.progressList addObject:progress];
        [self.fileList addObject:name];
        self.progress.totalUnitCount += size + 1;
        self.textProgress.totalUnitCount = self.progress.totalUnitCount;
        [self.progress addChild:verified withPendingUnitCount:1];
        if (size > 0) {
            progress.totalUnitCount = size;
            [self.progress addChild:progress withPendingUnitCount:size];
        }
    }

    NSString *sourceIdentifier = [PocketJSourceRegistry.shared identifierForURL:downloadURL];
    PJDownloadRequest *request = [[PJDownloadRequest alloc] initWithIdentifier:
        identifier
                                                                      remoteURL:downloadURL.absoluteString
                                                                      localPath:path
                                                                sourceIdentifier:sourceIdentifier];
    NSMutableArray *candidates = [NSMutableArray array];
    for (NSString *raw in urls) {
        NSURL *candidate = [raw isKindOfClass:NSString.class] ? [NSURL URLWithString:raw] : nil;
        if (candidate.host.length && [candidate.scheme.lowercaseString isEqual:@"https"] && !candidate.user && !candidate.password && ![candidates containsObject:candidate])
            [candidates addObject:candidate];
    }
    request.candidateURLs = candidates;
    request.forceRefresh = self.coreOnly;
    request.sha512 = sha512;
    request.sha1 = sha ?: @"";
    request.expectedSize = @(size);
    request.customVerifier = ^BOOL(NSString *verifiedPath) {
        return verifyFile(verifiedPath);
    };
    __weak typeof(self) weakSelf = self;
    request.progress = ^(double fraction) {
        progress.completedUnitCount = (long long)(fraction * (double)progress.totalUnitCount);
    };
    request.completion = ^(BOOL succeeded, NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf || strongSelf.progress.cancelled) return;
        if (succeeded) {
            progress.completedUnitCount = progress.totalUnitCount;
            verified.completedUnitCount = 1;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                if (strongSelf.stopped || strongSelf.progress.cancelled) return;
                if (success) success();
                [strongSelf fileDidFinish];
            });
            return;
        }
        if (strongSelf.progress.cancelled) return;
        [strongSelf finishDownloadWithError:error file:name];
    };
    NSLog(@"[MCDL] Downloading %@", name);
    @synchronized (self) {
        if (self.stopped || self.terminalFailureDelivered) return nil;
        self.requestsByName[name] = request;
        self.registeredFileCount++;
        [PocketJDownloadManager.shared enqueueRequest:request];
    }
    // The manager owns the transfer, so there is no session task to resume.
    return nil;
}

- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUInteger)size sha:(NSString *)sha altName:(NSString *)altName toPath:(NSString *)path {
    return [self createDownloadTask:url size:size sha:sha altName:altName toPath:path success:nil];
}

/// Fetch one file of the batch again.
- (void)retryFileNamed:(NSString *)name {
    PJDownloadRequest *request;
    @synchronized (self) { request = self.requestsByName[name]; }
    if (!request || request.finished || self.stopped || self.terminalFailureDelivered) return;
    request.cancelled = NO;
    request.finished = NO;
    [PocketJDownloadManager.shared enqueueRequest:request];
}

/// Stop one file of the batch.
- (void)cancelFileNamed:(NSString *)name {
    PJDownloadRequest *request;
    @synchronized (self) { request = self.requestsByName[name]; }
    if (!request) return;
    [PocketJDownloadManager.shared cancelRequest:request];
}

// Registration can finish before or after the last transfer (including zero transfers).
- (void)advanceIfReady {
    @synchronized (self) {
        if (!self.registrationClosed || self.stageScheduled || self.progress.cancelled ||
            self.finishedFileCount != self.registeredFileCount) return;
        self.stageScheduled = YES;
    }
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        if (self.stopped || self.progress.cancelled || self.terminalFailureDelivered) return;
        dispatch_block_t apply = self.batchCompletion;
        self.batchCompletion = nil;
        if (apply) apply();
        if (self.progress.cancelled || self.terminalFailureDelivered) return;
        self.progress.completedUnitCount += 1;
        dispatch_async(dispatch_get_main_queue(), ^{
            dispatch_block_t done = self.stageCompletion;
            self.stageCompletion = nil;
            if (done && !self.stopped && !self.progress.cancelled) done();
            [self clearCallbacks];
        });
    });
}

- (void)fileDidFinish {
    @synchronized (self) { self.finishedFileCount++; }
    [self advanceIfReady];
}

- (void)finishPackageRegistration {
    @synchronized (self) { self.registrationClosed = YES; }
    [self advanceIfReady];
}

// This synchronous adapter runs only on the installation/catalog worker.
+ (NSDictionary *)versionManifest {
    ModpackAPI *api = [[ModpackAPI alloc] initWithURL:@"https://piston-meta.mojang.com"];
    api.sourceIdentifier = @"minecraft-meta";
    NSDictionary *manifest = [api getEndpoint:@"mc/game/version_manifest_v2.json" params:nil];
    if (![manifest isKindOfClass:NSDictionary.class] || ![manifest[@"versions"] isKindOfClass:NSArray.class]) return nil;
    for (id entry in manifest[@"versions"]) {
        if (![entry isKindOfClass:NSDictionary.class] || ![entry[@"id"] isKindOfClass:NSString.class] ||
            ![entry[@"url"] isKindOfClass:NSString.class]) return nil;
    }
    return manifest;
}

+ (NSArray<NSString *> *)auditMetadata:(NSDictionary *)metadata root:(NSString *)root {
    NSMutableArray *issues = [NSMutableArray array];
    BOOL (^check)(NSString *, NSDictionary *) = ^BOOL(NSString *relative, NSDictionary *item) {
        NSString *path = [root stringByAppendingPathComponent:relative];
        if (![PocketJDownloadManager verifyFileAtPath:path sha1:item[@"sha1"] sha256:item[@"sha256"]
            sha512:nil expectedSize:[item[@"size"] longLongValue] verifier:nil]) {
            [issues addObject:relative];
            return NO;
        }
        if (![item[@"sha1"] length] && ![item[@"sha256"] length])
            [issues addObject:[@"无哈希：" stringByAppendingString:relative]];
        return YES;
    };
    for (NSDictionary *lib in metadata[@"libraries"]) {
        if ([lib[@"skip"] boolValue]) continue;
        NSDictionary *item = lib[@"downloads"][@"artifact"];
        NSString *path = item[@"path"];
        if (![path isKindOfClass:NSString.class] || !path.length) { [issues addObject:lib[@"name"]]; continue; }
        if ([path hasPrefix:@"../versions/"]) path = [path substringFromIndex:3];
        else path = [@"libraries" stringByAppendingPathComponent:path];
        if ([path.pathComponents containsObject:@".."]) { [issues addObject:path]; continue; }
        check(path, item);
    }
    NSDictionary *index = metadata[@"assetIndex"];
    if (![index isKindOfClass:NSDictionary.class] || ![PJLaunchCoordinator validIdentifier:index[@"id"]]) return issues;
    NSString *relative = [NSString stringWithFormat:@"assets/indexes/%@.json", index[@"id"]];
    if (!check(relative, index)) return issues;
    NSDictionary *assets = parseJSONFromFile([root stringByAppendingPathComponent:relative]);
    if (![assets[@"objects"] isKindOfClass:NSDictionary.class]) { [issues addObject:relative]; return issues; }
    for (NSString *name in assets[@"objects"]) @autoreleasepool {
        if ([name hasSuffix:@"/minecraft.icns"]) continue;
        NSDictionary *object = assets[@"objects"][name];
        NSString *hash = [object isKindOfClass:NSDictionary.class] ? object[@"hash"] : nil;
        if (![ModpackUtils isValidHexHash:hash expectedLength:40] || [name.pathComponents containsObject:@".."] || name.isAbsolutePath) {
            [issues addObject:name]; continue;
        }
        NSString *path = [assets[@"map_to_resources"] boolValue] ? [@"resources" stringByAppendingPathComponent:name] :
            [NSString stringWithFormat:@"assets/objects/%@/%@", [hash substringToIndex:2], hash];
        check(path, @{@"sha1":hash, @"size":object[@"size"] ?: @0});
    }
    return issues;
}

- (void)downloadVersionMetadata:(NSDictionary *)version success:(dispatch_block_t)success {
    NSString *requested = version[@"id"];
    if (![PJLaunchCoordinator validIdentifier:requested]) {
        [self finishDownloadWithErrorString:localize(@"游戏版本无效。", nil)];
        return;
    }
    NSString *versions = [self.gameRoot stringByAppendingPathComponent:@"versions"];
    NSString *(^jsonPath)(NSString *) = ^NSString *(NSString *identifier) {
        return [versions stringByAppendingPathComponent:[NSString stringWithFormat:@"%1$@/%1$@.json", identifier]];
    };
    NSString *selectedPath = jsonPath(requested);
    NSDictionary *local = parseJSONFromFile(selectedPath);
    NSString *base = local[@"inheritsFrom"] ?: requested;
    if (![PJLaunchCoordinator validIdentifier:base]) {
        [self finishDownloadWithErrorString:localize(@"父版本无效。", nil)];
        return;
    }
    NSString *path = jsonPath(base);
    if (!self.maintenance && ![NSFileManager.defaultManager fileExistsAtPath:path.stringByDeletingLastPathComponent] &&
        [PocketJSharedResources hasInstalledCoreVersion:base]) {
        [PocketJSharedResources deployCoreVersion:base toInstancePath:self.gameRoot inHome:nil reusedSharedCore:NULL error:nil];
    }
    dispatch_block_t assemble = ^{
        if (self.progress.cancelled) return;
        NSMutableDictionary *parent = parseJSONFromFile(path);
        if (![parent[@"id"] isEqual:base] || ![parent[@"libraries"] isKindOfClass:NSArray.class] ||
            ![parent[@"downloads"] isKindOfClass:NSDictionary.class] || ![parent[@"downloads"][@"client"] isKindOfClass:NSDictionary.class]) {
            [self finishDownloadWithErrorString:[NSString stringWithFormat:localize(@"无法读取客户端清单：%@", nil), path]];
            return;
        }
        if (![requested isEqual:base]) {
            NSMutableDictionary *child = parseJSONFromFile(selectedPath);
            if (![child[@"id"] isEqual:requested] || ![child[@"inheritsFrom"] isEqual:base]) {
                [self finishDownloadWithErrorString:localize(@"加载器版本配置无效。", nil)];
                return;
            }
            [MinecraftResourceUtils processVersion:child inheritsFrom:parent];
        }
        parent[@"pocketjClientID"] = base;
        self.metadata = parent;
        [MinecraftResourceUtils tweakVersionJson:parent];
        success();
    };
    NSDictionary *remote = [requested isEqual:base] && version[@"url"] ? version : nil;
    if (!remote && ![NSFileManager.defaultManager fileExistsAtPath:path] && !self.coreOnly) {
        remote = (id)[MinecraftResourceUtils findVersion:base inList:[MinecraftResourceDownloadTask versionManifest][@"versions"]];
    }
    if (self.coreOnly || !remote[@"url"]) { assemble(); return; }
    NSString *url = remote[@"url"];
    [self createDownloadTask:url size:[remote[@"size"] unsignedLongLongValue]
        sha:remote[@"sha1"] ?: url.stringByDeletingLastPathComponent.lastPathComponent altName:nil toPath:path success:assemble];
}

#pragma mark - Minecraft installation

- (void)downloadAssetMetadataWithSuccess:(void (^)())success {
    NSDictionary *assetIndex = self.metadata[@"assetIndex"];
    if (!assetIndex) {
        success();
        return;
    }
    if (![assetIndex isKindOfClass:NSDictionary.class] || ![PJLaunchCoordinator validIdentifier:assetIndex[@"id"]]) {
        [self finishDownloadWithErrorString:localize(@"资源索引标识无效。", nil)];
        return;
    }
    NSString *name = [NSString stringWithFormat:@"assets/indexes/%@.json", assetIndex[@"id"]];
    NSString *path = [self.gameRoot stringByAppendingPathComponent:name];
    NSString *url = assetIndex[@"url"];
    NSString *sha = assetIndex[@"sha1"] ?: url.stringByDeletingLastPathComponent.lastPathComponent;
    NSUInteger size = [assetIndex[@"size"] unsignedLongLongValue];
    NSURLSessionDownloadTask *task = [self createDownloadTask:url size:size sha:sha altName:name toPath:path success:^{
        NSDictionary *index = parseJSONFromFile(path);
        if (!index || index[@"NSErrorObject"] || ![index[@"objects"] isKindOfClass:NSDictionary.class]) {
            [self finishDownloadWithErrorString:[NSString stringWithFormat:
                localize(@"资源索引 %@ 无法读取。请修复实例后重试。", nil), name]];
            return;
        }
        self.metadata[@"assetIndexObj"] = index;
        success();
    }];
    [task resume];
}

- (NSArray *)downloadClientLibraries {
    NSMutableArray *tasks = [NSMutableArray new];
    for (NSDictionary *library in self.metadata[@"libraries"]) {
        NSString *name = library[@"name"];

        NSMutableDictionary *artifact = [library[@"downloads"][@"artifact"] mutableCopy];
        if ((artifact == nil || ![artifact[@"url"] length]) && [name containsString:@":"]) {
            NSLog(@"[MCDL] Unknown artifact object for %@, attempting to generate one", name);
            artifact = artifact ?: [[NSMutableDictionary alloc] init];
            NSString *prefix = library[@"url"] == nil ? @"https://libraries.minecraft.net/" : [library[@"url"] stringByReplacingOccurrencesOfString:@"http://" withString:@"https://"];
            NSArray *libParts = [name componentsSeparatedByString:@":"];
            if (libParts.count < 3) {
                [self finishDownloadWithErrorString:[NSString stringWithFormat:
                    localize(@"无法解析依赖 %@。", nil), name]];
                return nil;
            }
            NSString *version = [libParts[2] componentsSeparatedByString:@"@"][0];
            NSString *extension = [libParts[2] containsString:@"@"]
                ? [libParts[2] componentsSeparatedByString:@"@"].lastObject : @"jar";
            NSString *classifier = libParts.count > 3 ? libParts[3] : nil;
            NSString *filename = [NSString stringWithFormat:@"%@-%@%@.%@",
                libParts[1], version, classifier.length ? [@"-" stringByAppendingString:classifier] : @"", extension];
            artifact[@"path"] = [NSString stringWithFormat:@"%@/%@/%@/%@",
                [libParts[0] stringByReplacingOccurrencesOfString:@"." withString:@"/"],
                libParts[1], version, filename];
            artifact[@"url"] = [NSString stringWithFormat:@"%@%@", prefix, artifact[@"path"]];
            if (!artifact[@"sha1"] && [library[@"checksums"] count]) {
                artifact[@"sha1"] = library[@"checksums"][0];
            }
        }

        if ([library[@"skip"] boolValue]) continue;
        NSString *relative = artifact[@"path"];
        NSString *clientID = self.metadata[@"pocketjClientID"];
        BOOL client = library == [self.metadata[@"libraries"] lastObject];
        if (!client && (![relative isKindOfClass:NSString.class] || !relative.length || relative.isAbsolutePath ||
            [relative.pathComponents containsObject:@".."] || [relative containsString:@"\\"])) {
            [self finishDownloadWithErrorString:localize(@"运行库路径无效。", nil)];
            return nil;
        }
        NSString *path = [self.gameRoot stringByAppendingPathComponent:client
            ? [NSString stringWithFormat:@"versions/%1$@/%1$@.jar", clientID]
            : [@"libraries" stringByAppendingPathComponent:relative]];
        NSString *sha = artifact[@"sha1"];
        NSUInteger size = [artifact[@"size"] unsignedLongLongValue];
        NSString *url = artifact[@"url"];

        NSURLSessionDownloadTask *task = [self createDownloadTask:url size:size sha:sha altName:name toPath:path success:nil];
        if (task) {
            [tasks addObject:task];
        } else if (self.progress.cancelled) {
            return nil;
        }
    }
    return tasks;
}

- (NSArray *)downloadClientAssets {
    NSMutableArray *tasks = [NSMutableArray new];
    NSDictionary *assets = self.metadata[@"assetIndexObj"];
    if (!assets) {
        return @[];
    }
    for (NSString *name in assets[@"objects"]) {
        NSDictionary *object = assets[@"objects"][name];
        NSString *hash = [object isKindOfClass:NSDictionary.class] ? object[@"hash"] : nil;
        if (![hash isKindOfClass:NSString.class] || hash.length != 40 || [hash rangeOfCharacterFromSet:
            [NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdefABCDEF"].invertedSet].location != NSNotFound ||
            [name.pathComponents containsObject:@".."] || name.isAbsolutePath) {
            [self finishDownloadWithErrorString:localize(@"资源索引包含无效的路径或哈希。", nil)];
            return nil;
        }
        NSString *pathname = [NSString stringWithFormat:@"%@/%@", [hash substringToIndex:2], hash];
        NSUInteger size = [object[@"size"] unsignedLongLongValue];

        NSString *path;
        if ([assets[@"map_to_resources"] boolValue]) {
            path = [NSString stringWithFormat:@"%s/resources/%@", self.gameRoot.UTF8String, name];
        } else {
            path = [NSString stringWithFormat:@"%s/assets/objects/%@", self.gameRoot.UTF8String, pathname];
        }

        /* Special case for 1.19+
         * Since 1.19-pre1, setting the window icon on macOS invokes ObjC.
         * However, if an IOException occurs, it won't try to set.
         * We skip downloading the icon file to workaround this. */
        if ([name hasSuffix:@"/minecraft.icns"]) {
            continue;
        }

        NSString *url = [NSString stringWithFormat:@"https://resources.download.minecraft.net/%@", pathname];
        NSURLSessionDownloadTask *task = [self createDownloadTask:url size:size sha:hash altName:name toPath:path success:nil];
        if (task) {
            [tasks addObject:task];
        } else if (self.progress.cancelled) {
            return nil;
        }
    }
    return tasks;
}

- (void)queueVersionResources {
    [self downloadAssetMetadataWithSuccess:^{
        NSArray *libTasks = [self downloadClientLibraries];
        if (!libTasks || self.progress.cancelled) return;
        NSArray *assetTasks = [self downloadClientAssets];
        if (!assetTasks || self.progress.cancelled) return;

        void (^plan)(BOOL) = self.downloadPlanReady;
        if (plan) plan(self.fileList.count > 0);

        [self.metadata removeObjectForKey:@"assetIndexObj"];
        [self finishPackageRegistration];
    }];
}

- (void)downloadVersion:(NSDictionary *)version {
    [self prepareForDownload];
    if (self.stopped) return;
    [self downloadVersionMetadata:version success:^{
        if (self.coreOnly) {
            NSDictionary *client = self.metadata[@"downloads"][@"client"];
            NSString *base = self.metadata[@"pocketjClientID"];
            NSString *path = [self.gameRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"versions/%1$@/%1$@.jar", base]];
            if (![ModpackUtils isValidHexHash:client[@"sha1"] expectedLength:40]) {
                [self finishDownloadWithErrorString:localize(@"缺少客户端校验值，已保留原文件。", nil)];
                return;
            }
            [self createDownloadTask:client[@"url"] size:[client[@"size"] unsignedLongLongValue] sha:client[@"sha1"] altName:nil toPath:path];
            [self finishPackageRegistration];
        } else {
            [self queueVersionResources];
        }
    }];
}

#pragma mark - Modpack installation

- (void)downloadModpackFromAPI:(ModpackAPI *)api detail:(NSDictionary *)modDetail atIndex:(NSUInteger)selectedVersion {
    [self prepareForDownload];
    if (self.stopped) return;

    id (^field)(NSString *) = ^id(NSString *key) {
        NSArray *list = modDetail[key];
        return [list isKindOfClass:NSArray.class] && selectedVersion < list.count ? list[selectedVersion] : nil;
    };
    NSString *url = field(@"versionUrls");
    if (![url isKindOfClass:NSString.class] || !url.length) {
        [self finishDownloadWithErrorString:localize(@"整合包缺少下载地址。", nil)];
        return;
    }
    NSUInteger size = [field(@"versionSizes") respondsToSelector:@selector(unsignedLongLongValue)] ? [field(@"versionSizes") unsignedLongLongValue] : 0;
    NSString *sha = [field(@"versionHashes") isKindOfClass:NSString.class] ? field(@"versionHashes") : nil;
    NSString *sha512 = [field(@"versionSha512s") isKindOfClass:NSString.class] ? field(@"versionSha512s") : nil;
    NSString *cacheRoot = [self.gameRoot
        stringByAppendingPathComponent:@".pocketj-cache/modpacks"];
    NSData *identity=[url dataUsingEncoding:NSUTF8StringEncoding]; unsigned char digest[CC_SHA256_DIGEST_LENGTH]; CC_SHA256(identity.bytes,(CC_LONG)identity.length,digest);
    NSMutableString *packageID=[NSMutableString string]; for (NSUInteger i=0;i<sizeof(digest);i++) [packageID appendFormat:@"%02x",digest[i]];
    NSString *packagePath = [cacheRoot stringByAppendingPathComponent:[packageID stringByAppendingPathExtension:@"zip"]];

    NSURLSessionDownloadTask *task = [self createDownloadTask:url size:size sha:sha altName:nil toPath:packagePath candidates:nil sha512:sha512 success:^{
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED,0), ^{
            if (!self.progress.cancelled) [api downloader:self submitDownloadTasksFromPackage:packagePath toPath:self.gameRoot];
        });
    }];
    [task resume];
}

#pragma mark - Utilities

- (void)installLocalModpackFromAPI:(ModpackAPI *)api package:(NSString *)package {
    [self prepareForDownload];
    if (self.stopped) return;
    [api downloader:self submitDownloadTasksFromPackage:package toPath:self.gameRoot];

}

- (void)prepareForDownload {
    // Create a fake progress which is used to update completedUnitCount properly
    // (completedUnitCount does not update unless subprogress completes)
    self.textProgress = [NSProgress new];
    self.textProgress.kind = NSProgressKindFile;
    self.textProgress.fileOperationKind = NSProgressFileOperationKindDownloading;
    self.textProgress.totalUnitCount = 1;
    self.textProgress.pausable = YES;

    self.progress = [NSProgress new];
    self.progress.pausable = YES;
    // Push 1 byte so it won't accidentally finish after downloading assets index
    self.progress.totalUnitCount = 1;
    @synchronized (self) {
        [self.fileList removeAllObjects];
        [self.progressList removeAllObjects];
    }
}

- (void)snapshotFileList:(NSArray **)files progressList:(NSArray **)progresses {
    @synchronized (self) {
        NSUInteger count = MIN(self.fileList.count, self.progressList.count);
        if (files) *files = [self.fileList subarrayWithRange:NSMakeRange(0, count)];
        if (progresses) *progresses = [self.progressList subarrayWithRange:NSMakeRange(0, count)];
    }
}

- (void)clearCallbacks {
    self.stageCompletion = nil;
    self.batchCompletion = nil;
    self.downloadPlanReady = nil;
    self.handleError = nil;
    @synchronized (self) {
        for (PJDownloadRequest *request in self.requestsByName.allValues) {
            request.completion = nil;
            request.progress = nil;
        }
        [self.requestsByName removeAllObjects];
    }
}

- (void)cancel {
    @synchronized (self) { self.stopped = YES; }
    [self.progress cancel];
    [self.textProgress cancel];
    [self clearCallbacks];
    [PocketJDownloadManager.shared cancel];
}

- (void)pause {
    [PocketJDownloadManager.shared pause];
    [self.progress pause];
    [self.textProgress pause];
}

- (void)resume {
    [PocketJDownloadManager.shared resume];
    [self.progress resume];
    [self.textProgress resume];
}

- (void)finishDownloadWithErrorString:(NSString *)error {
    @synchronized (self) {
        if (self.stopped || self.terminalFailureDelivered) return;
        self.terminalFailureDelivered = YES;
    }
    [self.progress cancel];
    // The batch is over, so the shared manager stops as well.
    [PocketJDownloadManager.shared cancel];
    dispatch_async(dispatch_get_main_queue(), ^{ showDialog(localize(@"安装失败", nil), error); });
    dispatch_block_t failure = self.handleError;
    if (failure) failure();
    [self clearCallbacks];
}

- (void)finishDownloadWithError:(NSError *)error file:(NSString *)file {
    NSString *errorStr = [NSString stringWithFormat:localize(@"launcher.mcl.error_download", NULL), file, error.localizedDescription];
    if ([error.domain isEqualToString:NSURLErrorDomain] &&
        (error.code == NSURLErrorNotConnectedToInternet || error.code == NSURLErrorNetworkConnectionLost)) {
        errorStr = [errorStr stringByAppendingFormat:@"\n%@", localize(@"请连接网络后重试，启动器会继续补齐缺失文件。", nil)];
    }
    NSLog(@"[MCDL] Error: %@ %@", errorStr, NSThread.callStackSymbols);
    [self finishDownloadWithErrorString:errorStr];
}

// Check if the account has permission to download
- (BOOL)checkAccessWithDialog:(BOOL)show {
    // A selected local/offline account is sufficient for the launcher download
    // and startup flow. Microsoft authentication remains optional.
    BOOL accessible =
        BaseAuthenticator.current != nil &&
        [BaseAuthenticator.current.authData[@"username"] length] > 0;
    if (!accessible) {
        if (show) {
            [self finishDownloadWithErrorString:localize(@"请先选择一个本地账户或 Microsoft 账户。", nil)];
        }
    }
    return accessible;
}

@end
