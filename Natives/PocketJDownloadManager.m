#include "PocketJEnvironment.h"
#import "PocketJDownloadManager.h"
#import "PocketJSourceRegistry.h"

#import <CommonCrypto/CommonDigest.h>

static NSString *const PJDownloadStateKey = @"pocketj.download.state";
static const NSUInteger PJDownloadAttemptsPerSource = 3;
static const NSUInteger PJDownloadFailuresBeforeFallback = 2;

@interface PJDownloadRequest ()
- (instancetype)initWithIdentifier:(NSString *)identifier
                          remoteURL:(NSString *)remoteURL
                          localPath:(NSString *)localPath
                    sourceIdentifier:(NSString *)sourceIdentifier;
@end

@implementation PJDownloadRequest

- (instancetype)initWithIdentifier:(NSString *)identifier
                          remoteURL:(NSString *)remoteURL
                          localPath:(NSString *)localPath
                    sourceIdentifier:(NSString *)sourceIdentifier {
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _remoteURL = [remoteURL copy];
        _localPath = [localPath copy];
        _sourceIdentifier = [sourceIdentifier copy] ?: @"";
        _expectedSize = @0;
    }
    return self;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJDownloadRequest %@ -> %@>", self.identifier, self.localPath.lastPathComponent];
}

@end

#pragma mark -

/// One transfer in flight. NSURLSession reports through delegate callbacks, so
/// the file is written as it arrives instead of being held in memory until the
/// response finishes. A 200 MB game file used to sit in RAM and report a single
/// progress jump at the end.
@interface PJTransfer : NSObject
@property(nonatomic, strong) PJDownloadRequest *request;
@property(nonatomic, strong) NSFileHandle *handle;
@property(nonatomic, copy) NSArray<NSURL *> *candidates;
@property(nonatomic) NSUInteger index;
@property(nonatomic) NSUInteger attempt;
@property(nonatomic, strong) NSURL *url;
@property(nonatomic) long long written;
@property(nonatomic) long long total;
@property(nonatomic) unsigned long long existing;
/// The server ignored the range request, so the file starts over.
@property(nonatomic) BOOL restart;
@property(nonatomic, strong) NSError *error;
@end

@implementation PJTransfer
@end

@interface PocketJDownloadManager () <NSURLSessionDataDelegate>
@property(nonatomic, strong) NSMutableArray<PJDownloadRequest *> *registered;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *progressByIdentifier;
@property(nonatomic, strong) NSMutableSet<NSString *> *finishedIdentifiers;
@property(nonatomic, strong) NSMutableSet<NSString *> *failedIdentifiers;
/// Requests that already reported a result. Guarded, because the result is
/// delivered from the session queue while the queue runs on the work queue.
@property(nonatomic, strong) NSMutableSet<NSString *> *handledIdentifiers;
/// Requests that are being fetched right now.
@property(nonatomic, strong) NSMutableSet<NSString *> *activeIdentifiers;
@property(nonatomic, strong) dispatch_queue_t workQueue;
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic) NSInteger activeCount;
@property(nonatomic) BOOL cancelled;
/// The transfers that are running right now, so they can be paused.
@property(nonatomic, strong) NSMutableSet<NSURLSessionDataTask *> *tasks;
/// Running transfers, keyed by task identifier.
@property(nonatomic, strong) NSMutableDictionary<NSNumber *, PJTransfer *> *transfers;
@property(nonatomic, strong) NSOperationQueue *delegateQueue;
/// Guards the batch state.
///
/// The producer of the files (the download task registers every file of a
/// modpack one by one) runs on its own thread while the scheduler walks the
/// same array on the work queue. Without a lock the fast enumeration raised
/// "collection was mutated while being enumerated" and killed the process.
@property(nonatomic, strong) NSRecursiveLock *stateLock;
@end

@implementation PocketJDownloadManager

+ (instancetype)shared {
    static PocketJDownloadManager *manager;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ manager = [PocketJDownloadManager new]; });
    return manager;
}

- (instancetype)init {
    if ((self = [super init])) {
        _registered = [NSMutableArray array];
        _progressByIdentifier = [NSMutableDictionary dictionary];
        _finishedIdentifiers = [NSMutableSet set];
        _failedIdentifiers = [NSMutableSet set];
        _handledIdentifiers = [NSMutableSet set];
        _activeIdentifiers = [NSMutableSet set];
        _tasks = [NSMutableSet set];
        _transfers = [NSMutableDictionary dictionary];
        _stateLock = [NSRecursiveLock new];
        _maxConcurrentDownloads = 5;
        _workQueue = dispatch_queue_create("net.pocketj.download", DISPATCH_QUEUE_SERIAL);
        _delegateQueue = [NSOperationQueue new];
        _delegateQueue.maxConcurrentOperationCount = 1;
        _delegateQueue.name = @"net.pocketj.download.delegate";
        NSURLSessionConfiguration *configuration =
            [NSURLSessionConfiguration defaultSessionConfiguration];
        configuration.HTTPMaximumConnectionsPerHost = 6;
        configuration.timeoutIntervalForRequest = 30;
        configuration.timeoutIntervalForResource = 60 * 30;
        _session = [NSURLSession sessionWithConfiguration:configuration
                                                 delegate:self
                                            delegateQueue:_delegateQueue];
    }
    return self;
}

- (NSArray<PJDownloadRequest *> *)requests {
    [self.stateLock lock];
    NSArray<PJDownloadRequest *> *snapshot = [self.registered copy];
    [self.stateLock unlock];
    return snapshot;
}

/// A snapshot of the batch. The live array is never enumerated: the producer
/// thread may add or replace entries at any moment.
- (NSArray<PJDownloadRequest *> *)registeredSnapshot {
    [self.stateLock lock];
    NSArray<PJDownloadRequest *> *snapshot = [self.registered copy];
    [self.stateLock unlock];
    return snapshot;
}

- (BOOL)running {
    return self.activeCount > 0;
}

#pragma mark - Hashing

+ (nullable NSString *)sha1ForFileAtPath:(NSString *)path {
    return [self digestForFileAtPath:path useSHA1:YES];
}

+ (nullable NSString *)sha256ForFileAtPath:(NSString *)path {
    return [self digestForFileAtPath:path useSHA1:NO];
}

+ (nullable NSString *)sha512ForFileAtPath:(NSString *)path {
    if (!path.length) return nil;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return nil;
    unsigned char digest[CC_SHA512_DIGEST_LENGTH];
    memset(digest, 0, sizeof(digest));
    CC_SHA512_CTX context;
    CC_SHA512_Init(&context);
    @try {
        while (YES) {
            NSData *chunk = [handle readDataOfLength:1024 * 1024];
            if (!chunk.length) break;
            CC_SHA512_Update(&context, chunk.bytes, (CC_LONG)chunk.length);
        }
    } @catch (NSException *exception) {
        [handle closeFile];
        return nil;
    }
    [handle closeFile];
    CC_SHA512_Final(digest, &context);
    NSMutableString *result = [NSMutableString stringWithCapacity:CC_SHA512_DIGEST_LENGTH * 2];
    for (NSUInteger index = 0; index < CC_SHA512_DIGEST_LENGTH; index++) {
        [result appendFormat:@"%02x", digest[index]];
    }
    return result;
}

+ (nullable NSString *)digestForFileAtPath:(NSString *)path useSHA1:(BOOL)useSHA1 {
    if (!path.length) return nil;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    memset(digest, 0, sizeof(digest));
    BOOL isSHA1 = useSHA1;
    CC_SHA1_CTX sha1Context;
    CC_SHA256_CTX sha256Context;
    if (isSHA1) CC_SHA1_Init(&sha1Context);
    else CC_SHA256_Init(&sha256Context);
    @try {
        while (YES) {
            NSData *chunk = [handle readDataOfLength:1024 * 1024];
            if (!chunk.length) break;
            if (isSHA1) CC_SHA1_Update(&sha1Context, chunk.bytes, (CC_LONG)chunk.length);
            else CC_SHA256_Update(&sha256Context, chunk.bytes, (CC_LONG)chunk.length);
        }
    } @catch (NSException *exception) {
        [handle closeFile];
        return nil;
    }
    [handle closeFile];
    if (isSHA1) CC_SHA1_Final(digest, &sha1Context);
    else CC_SHA256_Final(digest, &sha256Context);
    CC_LONG digestLength = isSHA1 ? CC_SHA1_DIGEST_LENGTH : CC_SHA256_DIGEST_LENGTH;
    NSMutableString *result = [NSMutableString stringWithCapacity:digestLength * 2];
    for (CC_LONG index = 0; index < digestLength; index++) {
        [result appendFormat:@"%02x", digest[index]];
    }
    return result;
}

+ (BOOL)verifyFileAtPath:(NSString *)path sha1:(NSString *)sha1 sha256:(NSString *)sha256 {
    return [self verifyFileAtPath:path sha1:sha1 sha256:sha256 sha512:nil verifier:nil];
}

+ (BOOL)verifyFileAtPath:(NSString *)path
                     sha1:(NSString *)sha1
                   sha256:(NSString *)sha256
                   sha512:(NSString *)sha512
                verifier:(BOOL (^)(NSString *))verifier {
    NSFileManager *manager = NSFileManager.defaultManager;
    NSDictionary *attributes = [manager attributesOfItemAtPath:path error:NULL];
    if (!attributes) return NO;
    if ([attributes[NSFileSize] longLongValue] <= 0) return NO;
    if (sha256.length) {
        NSString *actual = [self sha256ForFileAtPath:path];
        if (!actual || [actual caseInsensitiveCompare:sha256] != NSOrderedSame) {
            return NO;
        }
    }
    if (sha1.length) {
        NSString *actual = [self sha1ForFileAtPath:path];
        if (!actual || [actual caseInsensitiveCompare:sha1] != NSOrderedSame) {
            return NO;
        }
    }
    if (sha512.length) {
        NSString *actual = [self sha512ForFileAtPath:path];
        if (!actual || [actual caseInsensitiveCompare:sha512] != NSOrderedSame) {
            return NO;
        }
    }
    if (verifier && !verifier(path)) {
        return NO;
    }
    return YES;
}

#pragma mark - Batch

- (void)registerRequests:(NSArray<PJDownloadRequest *> *)requests {
    [self.stateLock lock];
    [self.registered removeAllObjects];
    [self.progressByIdentifier removeAllObjects];
    [self.finishedIdentifiers removeAllObjects];
    [self.failedIdentifiers removeAllObjects];
    [self.handledIdentifiers removeAllObjects];
    [self.activeIdentifiers removeAllObjects];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (PJDownloadRequest *request in requests) {
        if (!request.identifier.length) continue;
        if ([seen containsObject:request.identifier]) continue;
        [seen addObject:request.identifier];
        [self.registered addObject:request];
        self.progressByIdentifier[request.identifier] = @0;
    }
    [self.stateLock unlock];
    [self storeState];
}

- (double)overallProgress {
    NSArray<PJDownloadRequest *> *snapshot = [self registeredSnapshot];
    if (!snapshot.count) return 1.0;
    [self.stateLock lock];
    double total = 0;
    for (PJDownloadRequest *request in snapshot) {
        total += self.progressByIdentifier[request.identifier].doubleValue;
    }
    [self.stateLock unlock];
    return total / (double)snapshot.count;
}

- (NSInteger)finishedCount {
    [self.stateLock lock];
    NSInteger count = (NSInteger)self.finishedIdentifiers.count;
    [self.stateLock unlock];
    return count;
}

- (NSInteger)failedCount {
    [self.stateLock lock];
    NSInteger count = (NSInteger)self.failedIdentifiers.count;
    [self.stateLock unlock];
    return count;
}

- (void)start {
    if (self.running) return;
    self.cancelled = NO;
    [self pumpQueue];
}

- (void)enqueueRequest:(PJDownloadRequest *)request {
    if (!request.identifier.length) return;
    [self.stateLock lock];
    // Two objects for the same file are one file. Appending both downloaded
    // it twice and reported the batch finished only after the second copy.
    PJDownloadRequest *existing = nil;
    for (PJDownloadRequest *candidate in self.registered) {
        if ([candidate.identifier isEqualToString:request.identifier]) {
            existing = candidate;
            break;
        }
    }
    BOOL known = existing != nil;
    if (existing && existing != request) {
        NSUInteger index = [self.registered indexOfObject:existing];
        [self.registered replaceObjectAtIndex:index withObject:request];
    } else if (!known) {
        [self.registered addObject:request];
    }
    self.progressByIdentifier[request.identifier] = @0;
    [self.stateLock unlock];
    @synchronized (self) {
        // A file that is queued again has to run again.
        [self.handledIdentifiers removeObject:request.identifier];
        [self.activeIdentifiers removeObject:request.identifier];
    }
    [self storeState];
    [self pumpQueue];
}

- (void)cancelRequest:(PJDownloadRequest *)request {
    request.cancelled = YES;
}

- (void)pause {
    @synchronized (self) {
        for (NSURLSessionDataTask *task in self.tasks) {
            [task suspend];
        }
    }
}

- (void)resume {
    @synchronized (self) {
        for (NSURLSessionDataTask *task in self.tasks) {
            [task resume];
        }
    }
}

- (void)cancel {
    self.cancelled = YES;
    for (PJDownloadRequest *request in [self registeredSnapshot]) {
        request.cancelled = YES;
    }
    @synchronized (self) {
        for (NSURLSessionDataTask *task in self.tasks) {
            [task cancel];
        }
        [self.tasks removeAllObjects];
    }
    [self.session invalidateAndCancel];
    NSURLSessionConfiguration *configuration =
        [NSURLSessionConfiguration defaultSessionConfiguration];
    configuration.HTTPMaximumConnectionsPerHost = 6;
    configuration.timeoutIntervalForRequest = 30;
    configuration.timeoutIntervalForResource = 60 * 30;
    @synchronized (self) { [self.transfers removeAllObjects]; }
    self.session = [NSURLSession sessionWithConfiguration:configuration
                                                  delegate:self
                                             delegateQueue:self.delegateQueue];
}

#pragma mark - Scheduling

/// Start as many queued requests as the concurrency limit allows. A request
/// that is already on disk and verified is not fetched again.
- (void)pumpQueue {
    dispatch_async(self.workQueue, ^{
        while (!self.cancelled && self.activeCount < self.maxConcurrentDownloads) {
            PJDownloadRequest *next = nil;
            // The snapshot is taken under the lock, so the producer thread
            // can register new files while this loop runs.
            for (PJDownloadRequest *request in [self registeredSnapshot]) {
                @synchronized (self) {
                    if ([self.handledIdentifiers containsObject:request.identifier]) continue;
                    if ([self.activeIdentifiers containsObject:request.identifier]) continue;
                }
                if ([self isRequestSatisfied:request]) {
                    [self finishRequest:request success:YES error:nil];
                    continue;
                }
                next = request;
                break;
            }
            if (!next) break;
            @synchronized (self) {
                [self.activeIdentifiers addObject:next.identifier];
            }
            self.activeCount++;
            [self runRequest:next];
        }
    });
}

- (BOOL)isRequestSatisfied:(PJDownloadRequest *)request {
    NSFileManager *manager = NSFileManager.defaultManager;
    if (![manager fileExistsAtPath:request.localPath]) return NO;
    if (!request.sha1.length && !request.sha256.length) {
        NSDictionary *attributes = [manager attributesOfItemAtPath:request.localPath error:NULL];
        return [attributes[NSFileSize] longLongValue] > 0;
    }
    return [PocketJDownloadManager verifyFileAtPath:request.localPath
                                              sha1:request.sha1
                                            sha256:request.sha256];
}

#pragma mark - Transfer

- (void)runRequest:(PJDownloadRequest *)request {
    NSArray<NSURL *> *candidates =
        [PocketJSourceRegistry.shared candidateURLsForURL:[NSURL URLWithString:request.remoteURL]
                                             identifier:request.sourceIdentifier];
    if (!candidates.count) {
        [self finishRequest:request
                     success:NO
                       error:[NSError errorWithDomain:@"PocketJ.Download" code:404
                            userInfo:@{NSLocalizedDescriptionKey: @"没有可用的下载地址。"}]];
        return;
    }
    [self attemptSource:candidates index:0 request:request];
}

- (void)attemptSource:(NSArray<NSURL *> *)candidates
                index:(NSUInteger)index
              request:(PJDownloadRequest *)request {
    if (self.cancelled) return;
    if (index >= candidates.count) {
        NSString *reason = @"所有下载源都失败。";
        if (request.lastError.localizedDescription.length) {
            reason = [NSString stringWithFormat:@"所有下载源都失败：%@",
                request.lastError.localizedDescription];
        }
        [self finishRequest:request
                     success:NO
                       error:[NSError errorWithDomain:@"PocketJ.Download" code:500
                            userInfo:@{NSLocalizedDescriptionKey: reason}]];
        return;
    }
    NSURL *url = candidates[index];
    [self attemptWithURL:url
               candidate:candidates
                   index:index
                 request:request
                 attempt:0];
}

- (void)attemptWithURL:(NSURL *)url
             candidate:(NSArray<NSURL *> *)candidates
                 index:(NSUInteger)index
               request:(PJDownloadRequest *)request
               attempt:(NSUInteger)attempt {
    if (self.cancelled) return;
    NSString *partialPath = [request.localPath stringByAppendingString:@".part"];
    NSFileManager *manager = NSFileManager.defaultManager;
    [manager createDirectoryAtPath:[request.localPath stringByDeletingLastPathComponent]
        withIntermediateDirectories:YES attributes:nil error:NULL];

    unsigned long long existing = 0;
    NSDictionary *attributes = [manager attributesOfItemAtPath:partialPath error:NULL];
    if (attributes) existing = [attributes[NSFileSize] unsignedLongLongValue];

    NSMutableURLRequest *urlRequest = [NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:60];
    if (existing > 0) {
        // Resume: ask the server for the rest of the file.
        [urlRequest setValue:[NSString stringWithFormat:@"bytes=%llu-", existing]
            forHTTPHeaderField:@"Range"];
    }

    NSFileHandle *handle = nil;
    if (existing > 0) {
        handle = [NSFileHandle fileHandleForWritingAtPath:partialPath];
        [handle seekToEndOfFile];
    } else {
        [manager removeItemAtPath:partialPath error:NULL];
        if (![manager createFileAtPath:partialPath contents:[NSData data] attributes:nil]) {
            [self finishRequest:request
                         success:NO
                           error:[NSError errorWithDomain:@"PocketJ.Download" code:500
                                userInfo:@{NSLocalizedDescriptionKey: @"无法写入临时文件。"}]];
            return;
        }
        handle = [NSFileHandle fileHandleForWritingAtPath:partialPath];
    }
    if (!handle) {
        [self finishRequest:request
                     success:NO
                       error:[NSError errorWithDomain:@"PocketJ.Download" code:500
                            userInfo:@{NSLocalizedDescriptionKey: @"无法写入临时文件。"}]];
        return;
    }

    PJTransfer *transfer = [PJTransfer new];
    transfer.request = request;
    transfer.handle = handle;
    transfer.candidates = candidates;
    transfer.index = index;
    transfer.attempt = attempt;
    transfer.url = url;
    transfer.written = (long long)existing;
    transfer.total = request.expectedSize.longLongValue;

    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:urlRequest];
    @synchronized (self) {
        self.transfers[@(task.taskIdentifier)] = transfer;
        [self.tasks addObject:task];
    }
    [task resume];
}

#pragma mark - NSURLSessionDataDelegate

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    PJTransfer *transfer = nil;
    @synchronized (self) { transfer = self.transfers[@(dataTask.taskIdentifier)]; }
    if (!transfer) {
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    NSInteger status = [response isKindOfClass:NSHTTPURLResponse.class]
        ? [(NSHTTPURLResponse *)response statusCode] : 0;
    if (status != 200 && status != 206) {
        transfer.error = [NSError errorWithDomain:@"PocketJ.Download"
                                              code:status ?: 0
                                          userInfo:@{NSLocalizedDescriptionKey:
            [NSString stringWithFormat:@"下载失败（HTTP %ld）", (long)status]}];
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    if (status == 200 && transfer.written > 0) {
        // The server ignored the range request and sent the whole file, so the
        // partial file has to start over.
        transfer.restart = YES;
        completionHandler(NSURLSessionResponseCancel);
        return;
    }
    long long remaining = response.expectedContentLength;
    if (transfer.total <= 0 && remaining > 0) {
        transfer.total = transfer.written + remaining;
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    PJTransfer *transfer = nil;
    @synchronized (self) { transfer = self.transfers[@(dataTask.taskIdentifier)]; }
    if (!transfer || !data.length || transfer.request.cancelled) return;
    @try {
        [transfer.handle writeData:data];
    } @catch (NSException *exception) {
        transfer.error = [NSError errorWithDomain:@"PocketJ.Download" code:500
            userInfo:@{NSLocalizedDescriptionKey:
                exception.reason ?: @"写入下载文件失败。"}];
        [dataTask cancel];
        return;
    }
    transfer.written += (long long)data.length;
    if (transfer.total <= 0) transfer.total = transfer.written;
    double fraction = transfer.total > 0
        ? MIN(1.0, (double)transfer.written / (double)transfer.total) : 0.0;
    PJDownloadRequest *request = transfer.request;
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.stateLock lock];
        self.progressByIdentifier[request.identifier] = @(fraction);
        [self.stateLock unlock];
        if (request.progress) request.progress(fraction);
        if (self.progressHandler) self.progressHandler(request, fraction);
    });
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    PJTransfer *transfer = nil;
    @synchronized (self) {
        transfer = self.transfers[@(task.taskIdentifier)];
        [self.transfers removeObjectForKey:@(task.taskIdentifier)];
        [self.tasks removeObject:(NSURLSessionDataTask *)task];
    }
    if (!transfer) return;
    [transfer.handle closeFile];

    if (transfer.restart) {
        [[NSFileManager defaultManager]
            removeItemAtPath:[transfer.request.localPath stringByAppendingString:@".part"]
                     error:NULL];
        [self attemptWithURL:transfer.url
                   candidate:transfer.candidates
                       index:transfer.index
                     request:transfer.request
                     attempt:transfer.attempt + 1];
        return;
    }
    // A cancel requested by the batch is not a failure of the source.
    NSError *failure = transfer.error;
    if (!failure && error && error.code != NSURLErrorCancelled) {
        failure = error;
    }
    [self finishAttemptWithURL:transfer.url
                     candidate:transfer.candidates
                         index:transfer.index
                       request:transfer.request
                       attempt:transfer.attempt
                         error:failure];
}

- (void)finishAttemptWithURL:(NSURL *)url
                   candidate:(NSArray<NSURL *> *)candidates
                       index:(NSUInteger)index
                     request:(PJDownloadRequest *)request
                     attempt:(NSUInteger)attempt
                       error:(NSError *)error {
    if (!error && request.cancelled) {
        [self finishRequest:request
                     success:NO
                       error:[NSError errorWithDomain:@"PocketJ.Download" code:NSUserCancelledError
                            userInfo:@{NSLocalizedDescriptionKey: @"下载已取消。"}]];
        return;
    }
    if (!error) {
        NSString *partialPath = [request.localPath stringByAppendingString:@".part"];
        BOOL verified = [PocketJDownloadManager verifyFileAtPath:partialPath
                                                            sha1:request.sha1
                                                          sha256:request.sha256
                                                          sha512:request.sha512
                                                       verifier:request.customVerifier];
        if (verified) {
            NSFileManager *manager = NSFileManager.defaultManager;
            [manager removeItemAtPath:request.localPath error:NULL];
            NSError *moveError = nil;
            if ([manager moveItemAtPath:partialPath toPath:request.localPath error:&moveError]) {
                [self finishRequest:request success:YES error:nil];
                return;
            }
            error = moveError;
        } else {
            error = [NSError errorWithDomain:@"PocketJ.Download" code:422
                        userInfo:@{NSLocalizedDescriptionKey: @"文件校验失败，已丢弃。"}];
            [NSFileManager.defaultManager removeItemAtPath:partialPath error:NULL];
        }
    }
    request.lastError = error;
    // A source that keeps failing is dropped, so the next one is tried.
    if (attempt + 1 >= PJDownloadAttemptsPerSource ||
        error.code != 0) {
        NSUInteger failures = attempt + 1;
        if (failures >= PJDownloadFailuresBeforeFallback) {
            NSLog(@"[Download] %@ failed %lu times on %@, switching to the next source.",
                request.identifier, (unsigned long)failures, url.host);
        }
        [self attemptSource:candidates index:index + 1 request:request];
        return;
    }
    [self attemptWithURL:url
               candidate:candidates
                   index:index
                 request:request
                 attempt:attempt + 1];
}

- (void)finishRequest:(PJDownloadRequest *)request success:(BOOL)success error:(NSError *)error {
    // The result is recorded before anything else, so the same file is never
    // scheduled twice while the queue is still catching up.
    @synchronized (self) {
        if ([self.handledIdentifiers containsObject:request.identifier]) return;
        [self.handledIdentifiers addObject:request.identifier];
        [self.activeIdentifiers removeObject:request.identifier];
    }
    dispatch_async(self.workQueue, ^{
        [self.stateLock lock];
        if (success) {
            request.finished = YES;
            [self.finishedIdentifiers addObject:request.identifier];
            self.progressByIdentifier[request.identifier] = @1;
        } else if (!request.optional) {
            [self.failedIdentifiers addObject:request.identifier];
        }
        self.activeCount = MAX(0, self.activeCount - 1);
        [self.stateLock unlock];
        // The state is written before the caller is notified, so a crash
        // right after the notification cannot lose the batch.
        [self storeState];
        [self pumpQueue];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (request.completion) request.completion(success, error);
            if (self.completionHandler) self.completionHandler(request, success, error);
        });
    });
}

#pragma mark - Persisted state

- (NSString *)statePath {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    return [home stringByAppendingPathComponent:@"download-state.json"];
}

- (void)storeState {
    NSMutableArray *entries = [NSMutableArray array];
    for (PJDownloadRequest *request in [self registeredSnapshot]) {
        if ([self.finishedIdentifiers containsObject:request.identifier]) continue;
        [entries addObject:@{
            @"identifier": request.identifier,
            @"remoteURL": request.remoteURL,
            @"localPath": request.localPath,
            @"source": request.sourceIdentifier,
            @"sha1": request.sha1 ?: @"",
            @"sha256": request.sha256 ?: @"",
            @"size": request.expectedSize ?: @0,
            @"optional": @(request.optional),
        }];
    }
    NSDictionary *state = @{@"requests": entries, @"date": @([[NSDate date] timeIntervalSince1970])};
    NSData *data = [NSJSONSerialization dataWithJSONObject:state options:0 error:NULL];
    if (!data.length) return;
    [NSFileManager.defaultManager createDirectoryAtPath:[self.statePath stringByDeletingLastPathComponent]
                             withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:self.statePath options:NSDataWritingAtomic error:NULL];
}

+ (NSArray<PJDownloadRequest *> *)restorableRequests {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    NSString *path = [home stringByAppendingPathComponent:@"download-state.json"];
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return @[];
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    if (![parsed isKindOfClass:NSDictionary.class]) return @[];
    NSArray *entries = [parsed[@"requests"] isKindOfClass:NSArray.class] ? parsed[@"requests"] : @[];
    NSMutableArray<PJDownloadRequest *> *requests = [NSMutableArray array];
    for (NSDictionary *entry in entries) {
        if (![entry isKindOfClass:NSDictionary.class]) continue;
        NSString *identifier = [entry[@"identifier"] isKindOfClass:NSString.class] ? entry[@"identifier"] : @"";
        NSString *remoteURL = [entry[@"remoteURL"] isKindOfClass:NSString.class] ? entry[@"remoteURL"] : @"";
        NSString *localPath = [entry[@"localPath"] isKindOfClass:NSString.class] ? entry[@"localPath"] : @"";
        if (!identifier.length || !remoteURL.length || !localPath.length) continue;
        PJDownloadRequest *request = [[PJDownloadRequest alloc] initWithIdentifier:identifier
                                                                       remoteURL:remoteURL
                                                                       localPath:localPath
                                                                 sourceIdentifier:entry[@"source"] ?: @""];
        request.sha1 = [entry[@"sha1"] isKindOfClass:NSString.class] ? entry[@"sha1"] : @"";
        request.sha256 = [entry[@"sha256"] isKindOfClass:NSString.class] ? entry[@"sha256"] : @"";
        request.expectedSize = [entry[@"size"] isKindOfClass:NSNumber.class] ? entry[@"size"] : @0;
        request.optional = [entry[@"optional"] boolValue];
        [requests addObject:request];
    }
    return requests;
}

+ (void)clearStoredState {
    NSString *home = @(PocketJGetEnv("POCKETJ_HOME"));
    NSString *path = [home stringByAppendingPathComponent:@"download-state.json"];
    [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
}

@end
