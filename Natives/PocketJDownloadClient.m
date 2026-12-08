#import "PocketJDownloadClient.h"
#import "PocketJDownloadManager.h"
#import "PocketJSourceRegistry.h"
#include <CommonCrypto/CommonDigest.h>

static NSError *PJDownloadError(NSInteger code, NSString *text) {
    return [NSError errorWithDomain:@"PocketJ.Download" code:code userInfo:@{NSLocalizedDescriptionKey:NSLocalizedString(text,nil)}];
}

@interface PJDownloadJob : NSObject
@property(nonatomic, copy) NSDictionary *descriptor;
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *directory;
@property(nonatomic, copy) PJDownloadCompletion completion;
@property(nonatomic, copy) void (^progress)(double);
@property(nonatomic, copy) void (^cleanup)(void);
@property(nonatomic, strong) PJDownloadRequest *request;
@property(nonatomic) BOOL stopped;
@property(nonatomic) BOOL finished;
- (void)finish:(NSURL *)file error:(NSError *)error;
@end

@interface PocketJDownloadClient ()
@property(nonatomic, strong) NSMutableDictionary<NSString *, PJDownloadJob *> *jobs;
@property(nonatomic, strong) PocketJDownloadManager *manager;
@end

@implementation PocketJDownloadClient

+ (instancetype)shared { static id shared; static dispatch_once_t once; dispatch_once(&once, ^{ shared = [self new]; }); return shared; }

- (instancetype)init {
    if ((self = [super init])) {
        _jobs = [NSMutableDictionary dictionary];
        // The add-on downloads share one manager, so the concurrency limit and
        // the source list are the same as for every other download.
        _manager = [PocketJDownloadManager new];
        _manager.maxConcurrentDownloads = 4;
    }
    return self;
}

- (NSString *)download:(NSDictionary *)descriptor instanceID:(NSString *)identity progress:(void (^)(double))progress completion:(PJDownloadCompletion)completion {
    // Content identity, not the instance's editable name, owns restart/resume data.
    NSString *input = [NSString stringWithFormat:@"%@|%@|%@|%@|%@|%@", identity, descriptor[@"url"], descriptor[@"filename"], descriptor[@"hashes"][@"sha512"] ?: @"", descriptor[@"hashes"][@"sha256"] ?: @"", descriptor[@"hashes"][@"sha1"] ?: @""];
    NSData *data = [input dataUsingEncoding:NSUTF8StringEncoding]; unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *taskID = [NSMutableString string]; for (NSUInteger i=0;i<sizeof(digest);i++) [taskID appendFormat:@"%02x",digest[i]];
    @synchronized (self) {
        if (self.jobs[taskID]) {
            dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, PJDownloadError(409, @"This download is already running.")); }); return taskID;
        }
        PJDownloadJob *job = [PJDownloadJob new]; job.identifier = taskID; job.descriptor = descriptor;
        NSString *root = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
        job.directory = [[root stringByAppendingPathComponent:@"PocketJDownloads"] stringByAppendingPathComponent:taskID];
        job.progress = progress; job.completion = completion;
        __weak typeof(self) weakSelf = self;
        job.cleanup = ^{ @synchronized (weakSelf) { [weakSelf.jobs removeObjectForKey:taskID]; } };
        self.jobs[taskID] = job;
        [NSFileManager.defaultManager createDirectoryAtPath:job.directory withIntermediateDirectories:YES attributes:nil error:nil];
        // A descriptor can rebuild a request after process termination; opaque
        // NSURLSession resume data is an optional optimization, not the identity.
        [descriptor writeToFile:[job.directory stringByAppendingPathComponent:@"request.plist"] atomically:YES];
        [self startJob:job];
    }
    return taskID;
}

- (void)startJob:(PJDownloadJob *)job {
    NSDictionary *descriptor = job.descriptor;
    NSArray<NSString *> *explicit = [descriptor[@"urls"] isKindOfClass:NSArray.class] ? descriptor[@"urls"] : @[];
    if (!explicit.count) {
        NSString *single = [descriptor[@"url"] isKindOfClass:NSString.class] ? descriptor[@"url"] : @"";
        explicit = single.length ? @[single] : @[];
    }
    NSURL *first = explicit.firstObject ? [NSURL URLWithString:explicit.firstObject] : nil;
    if (!first || ![first.scheme.lowercaseString isEqual:@"https"] || !first.host.length) {
        [self finishJob:job file:nil error:PJDownloadError(400, @"A valid HTTPS download URL is required.")];
        return;
    }
    // The mirrors of the same logical source join the addresses the caller
    // already knows, so a slow host does not fail the download.
    NSString *source = [PocketJSourceRegistry.shared identifierForURL:first];
    NSMutableArray<NSURL *> *candidates = [NSMutableArray array];
    for (NSURL *candidate in [PocketJSourceRegistry.shared candidateURLsForURL:first identifier:source]) {
        [candidates addObject:candidate];
    }
    for (NSString *string in explicit) {
        NSURL *candidate = [NSURL URLWithString:string];
        if (candidate && ![candidates containsObject:candidate]) [candidates addObject:candidate];
    }
    if (!candidates.count) {
        [self finishJob:job file:nil error:PJDownloadError(400, @"A valid HTTPS download URL is required.")];
        return;
    }

    NSString *target = [job.directory stringByAppendingPathComponent:@"verified.part"];
    PJDownloadRequest *request = [[PJDownloadRequest alloc] initWithIdentifier:job.identifier
                                                                      remoteURL:candidates.firstObject.absoluteString
                                                                      localPath:target
                                                                sourceIdentifier:source];
    request.expectedSize = descriptor[@"size"] ?: @0;
    NSDictionary *hashes = [descriptor[@"hashes"] isKindOfClass:NSDictionary.class] ? descriptor[@"hashes"] : @{};
    request.sha512 = [hashes[@"sha512"] isKindOfClass:NSString.class] ? hashes[@"sha512"] : @"";
    request.sha256 = [hashes[@"sha256"] isKindOfClass:NSString.class] ? hashes[@"sha256"] : @"";
    request.sha1 = [hashes[@"sha1"] isKindOfClass:NSString.class] ? hashes[@"sha1"] : @"";
    request.customVerifier = ^BOOL(NSString *path) {
        NSError *error = nil;
        return [PocketJDownloadClient verifyFile:[NSURL fileURLWithPath:path]
                                       descriptor:descriptor
                                            error:&error];
    };
    __weak PJDownloadJob *weakJob = job;
    request.progress = ^(double fraction) {
        PJDownloadJob *strongJob = weakJob;
        if (!strongJob || strongJob.finished || !strongJob.progress) return;
        strongJob.progress(fraction);
    };
    request.completion = ^(BOOL success, NSError *error) {
        PJDownloadJob *strongJob = weakJob;
        if (!strongJob) return;
        if (success) {
            [NSFileManager.defaultManager removeItemAtPath:[strongJob.directory stringByAppendingPathComponent:@"resume.data"] error:nil];
            [strongJob finish:[NSURL fileURLWithPath:target] error:nil];
        } else {
            [strongJob finish:nil error:error ?: PJDownloadError(500, @"The download failed.")];
        }
    };
    job.request = request;
    [self.manager enqueueRequest:request];
}

- (void)pause:(NSString *)taskID {
    @synchronized (self) {
        PJDownloadJob *job = self.jobs[taskID]; if (!job) return; job.stopped = YES;
        [self.manager cancelRequest:job.request];
        [job finish:nil error:PJDownloadError(NSURLErrorCancelled, @"Download paused. Retry to resume.")];
    }
}

- (void)cancel:(NSString *)taskID {
    @synchronized (self) {
        PJDownloadJob *job = self.jobs[taskID]; if (!job) return; job.stopped = YES;
        [self.manager cancelRequest:job.request];
        [NSFileManager.defaultManager removeItemAtPath:job.directory error:nil];
        [job finish:nil error:PJDownloadError(NSURLErrorCancelled, @"Download cancelled.")];
    }
}

- (void)finishJob:(PJDownloadJob *)job file:(NSURL *)file error:(NSError *)error {
    [job finish:file error:error];
}

+ (BOOL)verifyFile:(NSURL *)file descriptor:(NSDictionary *)descriptor error:(NSError **)error {
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:file.path error:error];
    if (!attributes) return NO;
    unsigned long long size = [attributes[NSFileSize] unsignedLongLongValue];
    if (!size || ([descriptor[@"size"] unsignedLongLongValue] && size != [descriptor[@"size"] unsignedLongLongValue])) {
        if (error) *error = PJDownloadError(422, @"Downloaded file size does not match."); return NO;
    }
    NSDictionary *hashes = descriptor[@"hashes"];
    NSString *algorithm = [hashes[@"sha512"] length] ? @"sha512" : ([hashes[@"sha256"] length] ? @"sha256" : ([hashes[@"sha1"] length] ? @"sha1" : nil));
    if (algorithm) {
        CC_SHA1_CTX sha1; CC_SHA256_CTX sha256; CC_SHA512_CTX sha512; CC_SHA1_Init(&sha1); CC_SHA256_Init(&sha256); CC_SHA512_Init(&sha512);
        NSInputStream *stream = [NSInputStream inputStreamWithURL:file]; [stream open];
        uint8_t buffer[65536]; NSInteger n;
        while ((n = [stream read:buffer maxLength:sizeof(buffer)]) > 0) { CC_SHA1_Update(&sha1, buffer, (CC_LONG)n); CC_SHA256_Update(&sha256, buffer, (CC_LONG)n); CC_SHA512_Update(&sha512, buffer, (CC_LONG)n); }
        [stream close];
        if (n < 0 || stream.streamError) { if (error) *error = stream.streamError; return NO; }
        unsigned char digest[CC_SHA512_DIGEST_LENGTH];
        NSUInteger digestLength;
        if ([algorithm isEqual:@"sha512"]) { CC_SHA512_Final(digest, &sha512); digestLength=CC_SHA512_DIGEST_LENGTH; }
        else if ([algorithm isEqual:@"sha256"]) { CC_SHA256_Final(digest,&sha256); digestLength=CC_SHA256_DIGEST_LENGTH; }
        else { CC_SHA1_Final(digest, &sha1); digestLength=CC_SHA1_DIGEST_LENGTH; }
        NSMutableString *hex = [NSMutableString string]; for (NSUInteger i=0;i<digestLength;i++) [hex appendFormat:@"%02x",digest[i]];
        if (![hex isEqualToString:[hashes[algorithm] lowercaseString]]) { if (error) *error = PJDownloadError(422, @"Downloaded file hash does not match."); return NO; }
    }
    // Reject HTML/error pages masquerading as jar/zip; callers validate archive structure too.
    if ([descriptor[@"archive"] boolValue]) {
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingFromURL:file error:error];
        NSData *prefix = [handle readDataOfLength:4]; [handle closeFile];
        const uint8_t *bytes = prefix.bytes;
        if (prefix.length != 4 || bytes[0] != 'P' || bytes[1] != 'K' ||
            !((bytes[2]==3 && bytes[3]==4) || (bytes[2]==5 && bytes[3]==6))) {
            if (error) *error = PJDownloadError(422, @"The server did not return a valid archive."); return NO;
        }
    }
    return YES;
}
@end

@implementation PJDownloadJob

- (void)finish:(NSURL *)file error:(NSError *)error {
    @synchronized (self) {
        if (self.finished) return; self.finished = YES;
        dispatch_async(dispatch_get_main_queue(), ^{
            if (self.completion) self.completion(file, error);
            if (self.cleanup) self.cleanup();
        });
    }
}
@end
