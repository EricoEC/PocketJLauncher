#import "PocketJDiskImageManager.h"
#import <UIKit/UIKit.h>
#import <CommonCrypto/CommonDigest.h>

static NSString *const PocketJDDISourcesDefaultsKey = @"pocketj.ddi.sources";
static NSString *const PocketJDDIFileManifest = @"BuildManifest.plist";
static NSString *const PocketJDDIFileImage = @"Image.dmg";
static NSString *const PocketJDDIFileTrustCache = @"Image.dmg.trustcache";
static NSString *const PocketJDDIFileCryptexInfo = @"Image.dmg.cryptex_info";
static NSString *const PocketJDDIFileRootHash = @"Image.dmg.root_hash";

static BOOL PocketJDDIUsesCryptex(void) {
    if (@available(iOS 26.4, *)) return YES;
    return NO;
}

static NSArray<NSString *> *PocketJDDIRequiredFiles(void) {
    NSArray *files = @[PocketJDDIFileManifest, PocketJDDIFileImage, PocketJDDIFileTrustCache];
    return PocketJDDIUsesCryptex() ? [files arrayByAddingObjectsFromArray:@[PocketJDDIFileCryptexInfo, PocketJDDIFileRootHash]] : files;
}

static NSString *PocketJDDIOrderKey(NSString *key) {
    return PocketJDDIUsesCryptex() ? [key stringByAppendingString:@".cryptex"] : key;
}

static NSError *PocketJDDIError(NSString *text) {
    return [NSError errorWithDomain:@"PocketJ.DDI" code:1
                           userInfo:@{NSLocalizedDescriptionKey: text}];
}

static NSString *const PocketJDDISourceOrderKey = @"pocketj.ddi.sourceOrder";
static NSString *const PocketJDDISourceOrderDateKey = @"pocketj.ddi.sourceOrderDate";
static const NSTimeInterval PocketJDDISourceOrderLifetime = 6 * 60 * 60;

// Pinned to a commit so the content is immutable: the hashes below would stop
// matching if the upstream `main` branch moved.
static NSString *const PocketJDDICommit = @"dcec53989fa57695c2b3d3e11c2585f4735b2fef";
static NSString *const PocketJDDIRepository = @"doronz88/DeveloperDiskImage";
static NSString *const PocketJDDISubpath = @"PersonalizedImages/Xcode_iOS_DDI_Personalized";

// Verified against raw.githubusercontent.com at the pinned commit, then against
// every mirror below (all served byte-identical files).
static NSString *const PocketJDDISHA256Manifest =
    @"3c4eee2be4a0a853044dc32dbbd62699302b1dfd317aaf4f1cf36368b7639bb0";
static NSString *const PocketJDDISHA256Image =
    @"0de55b0ccde9d5790c9c9f4e1a413225443fce7ea75acb503aca11e7d8156646";
static NSString *const PocketJDDISHA256TrustCache =
    @"f0fb56da2829f69b8aae113584349635738e68d77c82a726ed72040890f16bf4";

static NSDictionary<NSString *, NSString *> *PocketJDDIExpectedHashes(void) {
    if (PocketJDDIUsesCryptex()) {
        return @{
            PocketJDDIFileManifest: @"537391eb2f37e604fc693f422c1568af97220067853e663391ba3e8258569d6e",
            PocketJDDIFileImage: @"500d4139f7963650e6c796d950267ed38909e7d183ad26bba073257529bfe173",
            PocketJDDIFileTrustCache: @"2719aa3f1c99245432512116fb8a56d55ec224c706e545772d4c17c1233ac475",
            PocketJDDIFileCryptexInfo: @"0180ee20ce5daa7978fe38f24c742361726789ea6af82c3c1d2afc480734a531",
            PocketJDDIFileRootHash: @"5f3281961396be5fe008e11641ffc25c7db24c11d3789ff0c4ff0fa6d47b94ca",
        };
    }
    return @{
        @"BuildManifest.plist": PocketJDDISHA256Manifest,
        @"Image.dmg": PocketJDDISHA256Image,
        @"Image.dmg.trustcache": PocketJDDISHA256TrustCache,
    };
}

static NSString *PocketJDDIDigestAtPath(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:NULL];
    if (!data.length) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *hex = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (int index = 0; index < CC_SHA256_DIGEST_LENGTH; index++) {
        [hex appendFormat:@"%02x", digest[index]];
    }
    return hex;
}

// China-accessible mirrors first: mainland networks often cannot reach
// raw.githubusercontent.com at all. jsDelivr serves this repository file by
// file (Image.dmg is 17 MB, under its 20 MB per-file limit) from CDN edges that
// are reachable there, and the proxies forward raw.githubusercontent.com.
static NSArray<NSString *> *PocketJDiskImageDefaultSourceStrings(void) {
    NSMutableArray<NSString *> *strings = [NSMutableArray array];
    NSString *subpath = PocketJDDIUsesCryptex()
        ? @"PersonalizedImages/Xcode_iOS_DDI_Cryptex" : PocketJDDISubpath;
    // jsDelivr serves GitHub repos per file from CDN edges reachable in
    // mainland China; Image.dmg is 17 MB, under its per-file limit.
    for (NSString *edge in @[@"cdn.jsdelivr.net", @"fastly.jsdelivr.net", @"gcore.jsdelivr.net"]) {
        [strings addObject:[NSString stringWithFormat:@"https://%@/gh/%@@%@/%@",
                            edge, PocketJDDIRepository, PocketJDDICommit, subpath]];
    }
    for (NSString *proxy in @[@"https://ghfast.top/", @"https://gh-proxy.com/",
                              @"https://ghproxy.net/"]) {
        [strings addObject:[NSString stringWithFormat:@"%@https://raw.githubusercontent.com/%@/%@/%@",
                            proxy, PocketJDDIRepository, PocketJDDICommit, subpath]];
    }
    [strings addObject:[NSString stringWithFormat:@"https://raw.gitmirror.com/%@/%@/%@",
                        PocketJDDIRepository, PocketJDDICommit, subpath]];
    [strings addObject:[NSString stringWithFormat:@"https://raw.githubusercontent.com/%@/%@/%@",
                        PocketJDDIRepository, PocketJDDICommit, subpath]];
    [strings addObject:[NSString stringWithFormat:@"https://github.com/%@/raw/%@/%@",
                        PocketJDDIRepository, PocketJDDICommit, subpath]];
    return strings;
}

@interface PocketJDiskImageManager () <NSURLSessionDownloadDelegate>
@property(nonatomic) NSString *directory;
@property(nonatomic, readwrite, copy) NSArray<NSURL *> *sources;
@property(nonatomic) NSURLSession *session;
@property(nonatomic, copy, nullable) PocketJDDIProgressHandler progress;
@property(nonatomic, copy, nullable) PocketJDDICompletionHandler completion;
@property(nonatomic) NSMutableArray<NSDictionary *> *queue;
@property(nonatomic) NSUInteger queueIndex;
@property(nonatomic) NSUInteger attempt;
@property(nonatomic) long long completedBytes;
@property(nonatomic) long long totalBytes;
@property(nonatomic) long long currentExpected;
@property(nonatomic) NSString *stagingDirectory;
@property(nonatomic) BOOL cancelled;
@property(nonatomic, strong) NSURLSessionDownloadTask *activeTask;
@end

@implementation PocketJDiskImageManager

+ (instancetype)sharedManager {
    static PocketJDiskImageManager *manager;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ manager = [PocketJDiskImageManager new]; });
    return manager;
}

- (instancetype)init {
    if ((self = [super init])) {
        NSURL *support = [[[NSFileManager defaultManager]
            URLsForDirectory:NSApplicationSupportDirectory
                   inDomains:NSUserDomainMask] firstObject];
        _directory = [[[support URLByAppendingPathComponent:@"PocketJJIT" isDirectory:YES]
            URLByAppendingPathComponent:(PocketJDDIUsesCryptex() ? @"CryptexDDI" : @"DDI") isDirectory:YES] path];
        _sources = [PocketJDiskImageManager configuredSources];
        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        configuration.timeoutIntervalForRequest = 45;
        configuration.timeoutIntervalForResource = 900;
        _session = [NSURLSession sessionWithConfiguration:configuration delegate:self delegateQueue:NSOperationQueue.mainQueue];
        _queue = [NSMutableArray array];
    }
    return self;
}

#pragma mark - Sources

+ (NSArray<NSURL *> *)configuredSources {
    NSString *stored = [[NSUserDefaults standardUserDefaults] stringForKey:PocketJDDISourcesDefaultsKey];
    NSMutableArray<NSString *> *strings = [NSMutableArray array];
    for (NSString *line in [stored componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        NSString *trimmed = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (trimmed.length) [strings addObject:trimmed];
    }
    if (!strings.count) strings = [PocketJDiskImageDefaultSourceStrings() mutableCopy];
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *string in strings) {
        NSURL *url = [NSURL URLWithString:string];
        if (url.scheme.length && url.host.length) [urls addObject:url];
    }
    return urls;
}

+ (void)setConfiguredSourcesText:(NSString *)text {
    if (text.length) {
        [[NSUserDefaults standardUserDefaults] setObject:text forKey:PocketJDDISourcesDefaultsKey];
    } else {
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:PocketJDDISourcesDefaultsKey];
    }
}

+ (NSArray<NSURL *> *)candidateSources {
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSString *string in PocketJDiskImageDefaultSourceStrings()) {
        NSURL *url = [NSURL URLWithString:string];
        if (url.scheme.length && url.host.length) [urls addObject:url];
    }
    return urls;
}

- (void)warmUpSourcesIfNeeded {
    NSTimeInterval stamp = [[NSUserDefaults standardUserDefaults] doubleForKey:PocketJDDIOrderKey(PocketJDDISourceOrderDateKey)];
    if (stamp > 0 && [[NSDate date] timeIntervalSince1970] - stamp < PocketJDDISourceOrderLifetime) return;
    if (self.completion) return;
    [self probeSourcesWithCompletion:nil];
}

- (void)probeSourcesWithCompletion:(void (^)(NSArray<NSURL *> *))completion {
    NSArray<NSURL *> *candidates = [PocketJDiskImageManager candidateSources];
    if (!candidates.count) {
        if (completion) completion(@[]);
        return;
    }
    dispatch_group_t group = dispatch_group_create();
    NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
    NSLock *lock = [NSLock new];
    for (NSURL *base in candidates) {
        dispatch_group_enter(group);
        NSURL *probe = [base URLByAppendingPathComponent:PocketJDDIFileManifest];
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:probe
            cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:5];
        // Ask for a slice so the measurement reflects real throughput, not just
        // a TLS handshake.
        [request setValue:@"bytes=0-65535" forHTTPHeaderField:@"Range"];
        NSTimeInterval start = [NSDate date].timeIntervalSince1970;
        [[NSURLSession.sharedSession dataTaskWithRequest:request
            completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
                ? [(NSHTTPURLResponse *)response statusCode] : 0;
            BOOL usable = !error && data.length > 0 && (status == 200 || status == 206);
            if (usable) {
                double elapsed = MAX(0.01, [NSDate date].timeIntervalSince1970 - start);
                double score = data.length / elapsed;
                [lock lock];
                [results addObject:@{@"url": base, @"score": @(score)}];
                [lock unlock];
            }
            dispatch_group_leave(group);
        }] resume];
    }
    dispatch_group_notify(group, dispatch_get_main_queue(), ^{
        [results sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
            return [b[@"score"] compare:a[@"score"]];
        }];
        NSArray<NSURL *> *ranked = [results valueForKey:@"url"];
        if (ranked.count && !self.completion) {
            self.sources = ranked;
            NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
            [defaults setObject:[ranked valueForKey:@"absoluteString"]
                        forKey:PocketJDDIOrderKey(PocketJDDISourceOrderKey)];
            [defaults setDouble:[NSDate date].timeIntervalSince1970
                         forKey:PocketJDDIOrderKey(PocketJDDISourceOrderDateKey)];
        }
        if (completion) completion(ranked);
    });
}

- (NSString *)preferredSourceDescription {
    NSURL *first = self.sources.firstObject;
    if (!first) return @"无可用下载源";
    NSString *host = first.host ?: first.absoluteString;
    return [NSString stringWithFormat:@"%@（自动选择）", host];
}

#pragma mark - State

- (NSString *)cacheDirectory { return self.directory; }

- (NSString *)pathFor:(NSString *)name {
    return [self.directory stringByAppendingPathComponent:name];
}

- (BOOL)manifestIsValidAtPath:(NSString *)path {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return NO;
    id plist = [NSPropertyListSerialization propertyListWithData:data
                                                        options:NSPropertyListImmutable
                                                         format:NULL
                                                          error:NULL];
    if (![plist isKindOfClass:NSDictionary.class]) return NO;
    NSArray *identities = ((NSDictionary *)plist)[@"BuildIdentities"];
    return [identities isKindOfClass:NSArray.class] && identities.count > 0;
}

- (BOOL)isReady {
    NSFileManager *manager = NSFileManager.defaultManager;
    for (NSString *name in PocketJDDIRequiredFiles()) {
        NSString *path = [self pathFor:name];
        NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
        if (!attributes || ![attributes[NSFileType] isEqual:NSFileTypeRegular]) return NO;
        if ([attributes[NSFileSize] longLongValue] <= 0) return NO;
    }
    return [self manifestIsValidAtPath:[self pathFor:PocketJDDIFileManifest]];
}

- (NSString *)statusSummary {
    if (self.isReady) {
        NSDictionary *attributes = [NSFileManager.defaultManager
            attributesOfItemAtPath:[self pathFor:PocketJDDIFileImage] error:NULL];
        double megabytes = [attributes[NSFileSize] longLongValue] / 1048576.0;
        return [NSString stringWithFormat:@"已缓存 · %.1f MB", megabytes];
    }
    return @"未下载";
}

- (void)refresh {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSArray<NSString *> *stored = [defaults arrayForKey:PocketJDDIOrderKey(PocketJDDISourceOrderKey)];
    NSTimeInterval stamp = [defaults doubleForKey:PocketJDDIOrderKey(PocketJDDISourceOrderDateKey)];
    BOOL fresh = stamp > 0 &&
        [[NSDate date] timeIntervalSince1970] - stamp < PocketJDDISourceOrderLifetime;
    if (fresh && stored.count) {
        NSMutableArray<NSURL *> *urls = [NSMutableArray array];
        for (NSString *string in stored) {
            NSURL *url = [NSURL URLWithString:string];
            if (url) [urls addObject:url];
        }
        if (urls.count) {
            self.sources = urls;
            return;
        }
    }
    self.sources = [PocketJDiskImageManager configuredSources];
}

#pragma mark - Download

- (void)downloadReplacingCache:(BOOL)replaceCache
                      progress:(PocketJDDIProgressHandler)progress
                  completion:(PocketJDDICompletionHandler)completion {
    if (self.completion) {
        completion(NO, PocketJDDIError(@"已有下载任务在进行中。"));
        return;
    }
    [self refresh];
    if (!replaceCache && self.isReady) {
        if (progress) progress(1.0, 0, 0, @"已缓存");
        completion(YES, nil);
        return;
    }
    if (!self.sources.count) {
        completion(NO, PocketJDDIError(@"没有可用的下载源。"));
        return;
    }
    self.progress = progress;
    self.completion = completion;
    self.cancelled = NO;
    self.attempt = 0;
    self.queueIndex = 0;
    self.completedBytes = 0;
    self.totalBytes = 0;
    self.stagingDirectory = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    NSError *directoryError = nil;
    if (![NSFileManager.defaultManager createDirectoryAtPath:self.stagingDirectory
        withIntermediateDirectories:YES attributes:nil error:&directoryError]) {
        [self finishWithError:directoryError ?: PocketJDDIError(@"无法创建映像下载目录。")];
        return;
    }
    NSDictionary *sizes = @{PocketJDDIFileManifest: @(804097), PocketJDDIFileImage: @(17 * 1024 * 1024),
        PocketJDDIFileTrustCache: @(2048), PocketJDDIFileCryptexInfo: @(428), PocketJDDIFileRootHash: @(229)};
    self.queue = [NSMutableArray new];
    for (NSString *name in PocketJDDIRequiredFiles()) {
        [self.queue addObject:@{@"name": name, @"size": sizes[name]}];
        self.totalBytes += [sizes[name] longLongValue];
    }
    [self startCurrentItem];
}

- (void)prepareForJITWithProgress:(PocketJDDIProgressHandler)progress
                       completion:(PocketJDDICompletionHandler)completion {
    if (self.completion) {
        PocketJDDICompletionHandler previous = self.completion;
        self.completion = ^(BOOL success, NSError *error) {
            previous(success, error);
            completion(success, error);
        };
        return;
    }
    [self downloadReplacingCache:NO progress:progress completion:completion];
}

- (void)startCurrentItem {
    if (self.cancelled) return;
    if (self.queueIndex >= self.queue.count) {
        [self finishSuccessfully];
        return;
    }
    NSDictionary *item = self.queue[self.queueIndex];
    NSString *name = item[@"name"];
    self.currentExpected = [item[@"size"] longLongValue];
    NSURL *base = self.sources.firstObject;
    NSURL *url = [base URLByAppendingPathComponent:name];
    NSURLRequest *request = [NSURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:45];
    NSURLSessionDownloadTask *task = [self.session downloadTaskWithRequest:request];
    task.taskDescription = name;
    self.activeTask = task;
    if (self.progress) {
        self.progress([self fraction], self.completedBytes, self.totalBytes,
                      [NSString stringWithFormat:@"正在下载 %@…", name]);
    }
    [task resume];
}

- (double)fraction {
    if (self.totalBytes <= 0) return 0;
    return MIN(1.0, MAX(0.0, (double)self.completedBytes / (double)self.totalBytes));
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)task
      didWriteData:(int64_t)bytesWritten
 totalBytesWritten:(int64_t)totalBytesWritten
totalBytesExpectedToWrite:(int64_t)totalBytesExpectedToWrite {
    if (task != self.activeTask || self.cancelled || !self.progress) return;
    double expected = totalBytesExpectedToWrite > 0 ? totalBytesExpectedToWrite : self.currentExpected;
    double within = expected > 0 ? MIN(1.0, (double)totalBytesWritten / expected) : 0;
    double global = 0;
    if (self.totalBytes > 0) {
        global = ((double)self.completedBytes + within * self.currentExpected) / (double)self.totalBytes;
    }
    double written = self.completedBytes + totalBytesWritten;
    double total = MAX(self.totalBytes, written);
    self.progress(MIN(1.0, MAX(0.0, global)), (long long)written, (long long)total,
                  [NSString stringWithFormat:@"%@ %.1f / %.1f MB", task.taskDescription,
                   written / 1048576.0, total / 1048576.0]);
}

- (void)URLSession:(NSURLSession *)session
      downloadTask:(NSURLSessionDownloadTask *)task
didFinishDownloadingToURL:(NSURL *)location {
    if (task != self.activeTask || self.cancelled) return;
    NSString *name = task.taskDescription;
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)task.response;
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:location.path error:NULL];
    long long size = [attributes[NSFileSize] longLongValue];
    BOOL validStatus = ![response isKindOfClass:NSHTTPURLResponse.class] ||
        (response.statusCode >= 200 && response.statusCode < 300);
    if (!validStatus || size <= 0) {
        [self retryOrFail:[NSString stringWithFormat:@"%@ 下载失败（HTTP %ld）", name,
                           (long)response.statusCode]];
        return;
    }
    NSString *destination = [self.stagingDirectory stringByAppendingPathComponent:name];
    [NSFileManager.defaultManager removeItemAtPath:destination error:NULL];
    NSError *moveError = nil;
    if (![NSFileManager.defaultManager moveItemAtPath:location.path toPath:destination error:&moveError]) {
        [self retryOrFail:moveError.localizedDescription ?: name];
        return;
    }
    NSString *expected = PocketJDDIExpectedHashes()[name];
    if (expected.length) {
        NSString *actual = PocketJDDIDigestAtPath(destination);
        if (![actual isEqualToString:expected]) {
            [NSFileManager.defaultManager removeItemAtPath:destination error:NULL];
            [self retryOrFail:[NSString stringWithFormat:
                @"%@ 校验失败（下载内容与固定版本不符）", name]];
            return;
        }
    }
    NSDictionary *item = self.queue[self.queueIndex];
    self.completedBytes += [item[@"size"] longLongValue];
    self.queueIndex++;
    self.attempt = 0;
    [self startCurrentItem];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (task != self.activeTask || !error || self.cancelled) return;
    [self retryOrFail:[NSString stringWithFormat:@"%@ [%@:%ld]",
        error.localizedDescription ?: @"网络错误", error.domain, (long)error.code]];
}

- (void)retryOrFail:(NSString *)reason {
    if (self.attempt + 1 < self.sources.count) {
        // Rotate to the next host before giving up on the item.
        self.attempt++;
        NSMutableArray *rotated = [self.sources mutableCopy];
        [rotated addObject:rotated.firstObject];
        [rotated removeObjectAtIndex:0];
        self.sources = rotated;
        if (self.progress) self.progress([self fraction], self.completedBytes, self.totalBytes,
            [NSString stringWithFormat:@"%@，正在切换下载源…", reason]);
        [self startCurrentItem];
        return;
    }
    [self finishWithError:PocketJDDIError(reason)];
}

- (BOOL)publishStagingDirectory:(NSString *)stagingDirectory error:(NSError **)error {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSString *parent = self.directory.stringByDeletingLastPathComponent;
    if (![manager createDirectoryAtPath:parent withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    NSURL *destination = [NSURL fileURLWithPath:self.directory isDirectory:YES];
    NSURL *incoming = [NSURL fileURLWithPath:stagingDirectory isDirectory:YES];
    if ([manager fileExistsAtPath:self.directory]) {
        return [manager replaceItemAtURL:destination withItemAtURL:incoming backupItemName:nil
            options:0 resultingItemURL:nil error:error];
    }
    return [manager moveItemAtURL:incoming toURL:destination error:error];
}

- (void)finishSuccessfully {
    if (![self manifestIsValidAtPath:[self.stagingDirectory stringByAppendingPathComponent:PocketJDDIFileManifest]]) {
        [self finishWithError:PocketJDDIError(@"BuildManifest.plist 格式不正确。")];
        return;
    }
    NSError *error = nil;
    if (![self publishStagingDirectory:self.stagingDirectory error:&error]) {
        [self finishWithError:error ?: PocketJDDIError(@"无法保存开发者磁盘映像。")];
        return;
    }
    [self finishWithError:nil];
}

- (void)finishWithError:(NSError *)error {
    PocketJDDICompletionHandler completion = self.completion;
    self.completion = nil;
    self.progress = nil;
    self.activeTask = nil;
    if (self.stagingDirectory) {
        [NSFileManager.defaultManager removeItemAtPath:self.stagingDirectory error:NULL];
        self.stagingDirectory = nil;
    }
    if (completion) completion(error == nil, error);
}

- (void)cancel {
    self.cancelled = YES;
    [self.activeTask cancel];
    [self finishWithError:PocketJDDIError(@"已取消下载。")];
}

#pragma mark - Import

- (BOOL)importFromDirectory:(NSURL *)directory error:(NSError **)error {
    if (self.completion) {
        if (error) *error = PocketJDDIError(@"请先结束正在进行的映像下载。");
        return NO;
    }
    NSFileManager *manager = NSFileManager.defaultManager;
    NSArray<NSString *> *required = PocketJDDIRequiredFiles();
    for (NSString *name in required) {
        NSString *source = [directory URLByAppendingPathComponent:name].path;
        NSDictionary *attributes = [manager attributesOfItemAtPath:source error:NULL];
        if (![attributes[NSFileType] isEqual:NSFileTypeRegular] || [attributes[NSFileSize] longLongValue] <= 0) {
            if (error) *error = PocketJDDIError([NSString stringWithFormat:@"所选文件夹缺少 %@。需要的文件：%@。",
                name, [required componentsJoinedByString:@", "]]);
            return NO;
        }
    }
    if (![self manifestIsValidAtPath:[directory URLByAppendingPathComponent:PocketJDDIFileManifest].path]) {
        if (error) *error = PocketJDDIError(@"BuildManifest.plist 格式不正确。");
        return NO;
    }
    NSString *staging = [NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (![manager createDirectoryAtPath:staging withIntermediateDirectories:YES attributes:nil error:error]) return NO;
    BOOL success = YES;
    for (NSString *name in required) {
        if (![manager copyItemAtPath:[directory URLByAppendingPathComponent:name].path
            toPath:[staging stringByAppendingPathComponent:name] error:error]) {
            success = NO;
            break;
        }
    }
    if (success) success = [self publishStagingDirectory:staging error:error];
    [manager removeItemAtPath:staging error:NULL];
    return success;
}

- (void)clearCache {
    for (NSString *name in PocketJDDIRequiredFiles()) {
        [NSFileManager.defaultManager removeItemAtPath:[self pathFor:name] error:NULL];
    }
}

@end
