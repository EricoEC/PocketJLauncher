#include "PocketJEnvironment.h"
#import <TargetConditionals.h>
#if TARGET_OS_IPHONE
#import "MinecraftResourceDownloadTask.h"
#endif
#import "ModpackAPI.h"
#import "PocketJSourceRegistry.h"

@protocol PJModpackDownloadTaskBridge <NSObject>
@optional
@property(nonatomic, readonly, strong) NSProgress *progress;
@property(nonatomic, copy) void (^batchCompletion)(void);
@property(nonatomic, readonly, strong) NSMutableDictionary *targetProfile;
@property(nonatomic, readonly, copy) NSString *gameRoot;
- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url
                                            size:(NSUInteger)size
                                             sha:(NSString *)sha
                                         altName:(NSString *)altName
                                          toPath:(NSString *)path;
- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url
                                            size:(NSUInteger)size
                                             sha:(NSString *)sha
                                         altName:(NSString *)name
                                          toPath:(NSString *)path
                                      candidates:(NSArray<NSString *> *)urls
                                          sha512:(NSString *)sha512
                                         success:(void (^)(void))success;
- (void)finishPackageRegistration;
- (void)finishDownloadWithErrorString:(NSString *)error;
@end

@interface PJModpackSessionDelegate : NSObject <NSURLSessionTaskDelegate>
@end

@implementation PJModpackSessionDelegate

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    (void)session;
    (void)response;
    NSString *oldHost = task.originalRequest.URL.host.lowercaseString ?: @"";
    NSString *newHost = request.URL.host.lowercaseString ?: @"";
    if (![oldHost isEqualToString:newHost]) {
        NSMutableURLRequest *sanitized = [request mutableCopy];
        [sanitized setValue:nil forHTTPHeaderField:@"x-api-key"];
        [sanitized setValue:nil forHTTPHeaderField:@"Authorization"];
        [sanitized setValue:nil forHTTPHeaderField:@"Cookie"];
        completionHandler(sanitized);
        return;
    }
    completionHandler(request);
}

@end

static BOOL PJIsSensitiveHeaderName(NSString *name) {
    NSString *lower = name.lowercaseString;
    return [lower isEqualToString:@"x-api-key"] ||
           [lower isEqualToString:@"authorization"] ||
           [lower isEqualToString:@"cookie"];
}

static NSTimeInterval PJParseRetryAfterSeconds(NSHTTPURLResponse *response, NSTimeInterval maxDelay) {
    if (![response isKindOfClass:NSHTTPURLResponse.class]) return MIN(1.0, maxDelay);
    NSString *header = nil;
    for (NSString *key in response.allHeaderFields) {
        if ([key caseInsensitiveCompare:@"Retry-After"] == NSOrderedSame) {
            header = [response.allHeaderFields[key] description];
            break;
        }
    }
    if (!header.length) return MIN(1.0, maxDelay);
    NSString *trimmed = [header stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    double seconds = trimmed.doubleValue;
    if (seconds > 0) {
        return MIN(MAX(0.05, seconds), maxDelay);
    }
    return MIN(1.0, maxDelay);
}

static NSURL *PJBuildEndpointURL(NSString *baseURL, NSString *endpoint, NSDictionary *params) {
    NSString *base = baseURL ?: @"";
    while ([base hasSuffix:@"/"]) {
        base = [base substringToIndex:base.length - 1];
    }
    NSString *cleanEndpoint = endpoint ?: @"";
    while ([cleanEndpoint hasPrefix:@"/"]) {
        cleanEndpoint = [cleanEndpoint substringFromIndex:1];
    }
    NSString *joined = cleanEndpoint.length
        ? [NSString stringWithFormat:@"%@/%@", base, cleanEndpoint]
        : base;
    NSURLComponents *components = [NSURLComponents componentsWithString:joined];
    if (!components) return nil;
    if ([params isKindOfClass:NSDictionary.class] && params.count > 0) {
        NSMutableArray<NSURLQueryItem *> *items = [components.queryItems mutableCopy] ?: [NSMutableArray array];
        NSArray *sortedKeys = [params.allKeys sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
            return [[a description] compare:[b description]];
        }];
        for (id key in sortedKeys) {
            id value = params[key];
            if (!value || value == NSNull.null) continue;
            [items addObject:[NSURLQueryItem queryItemWithName:[key description]
                                                         value:[value description]]];
        }
        components.queryItems = items;
    }
    return components.URL;
}

static NSArray<NSURL *> *PJResolveCandidateURLs(NSURL *rawURL, NSString *sourceIdentifier) {
    if (!rawURL) return @[];
    NSArray<NSURL *> *candidates = sourceIdentifier.length
        ? [PocketJSourceRegistry.shared candidateURLsForURL:rawURL identifier:sourceIdentifier]
        : @[rawURL];
    if (!candidates.count) candidates = @[rawURL];

    NSURLComponents *origComps = [NSURLComponents componentsWithURL:rawURL resolvingAgainstBaseURL:NO];
    NSString *origQuery = origComps.percentEncodedQuery;

    NSMutableArray<NSURL *> *resolved = [NSMutableArray arrayWithCapacity:candidates.count];
    NSMutableSet<NSString *> *seen = [NSMutableSet setWithCapacity:candidates.count];
    for (NSURL *candidate in candidates) {
        NSURL *finalURL = candidate;
        if (origQuery.length > 0 && !candidate.query.length) {
            NSURLComponents *c = [NSURLComponents componentsWithURL:candidate resolvingAgainstBaseURL:NO];
            if (c) {
                c.percentEncodedQuery = origQuery;
                if (c.URL) finalURL = c.URL;
            }
        }
        if (finalURL.absoluteString.length && ![seen containsObject:finalURL.absoluteString]) {
            [seen addObject:finalURL.absoluteString];
            [resolved addObject:finalURL];
        }
    }
    return resolved;
}

@implementation ModpackAPI

+ (NSURLSession *)defaultSharedSession {
    static NSURLSession *session = nil;
    static PJModpackSessionDelegate *delegate = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        config.timeoutIntervalForRequest = 20;
        config.timeoutIntervalForResource = 30;
        config.HTTPShouldSetCookies = NO;
        delegate = [PJModpackSessionDelegate new];
        session = [NSURLSession sessionWithConfiguration:config delegate:delegate delegateQueue:nil];
    });
    return session;
}

#pragma mark - Interface methods

- (instancetype)initWithURL:(NSString *)url {
    self = [super init];
    if (self) {
        _baseURL = [url copy];
        _maxRetryAfterDelay = 5.0;
        _includeOptionalFiles = YES;
    }
    return self;
}

- (void)loadDetailsOfMod:(NSMutableDictionary *)item {
    [self doesNotRecognizeSelector:_cmd];
}

- (NSMutableArray *)searchModWithFilters:(NSDictionary<NSString *, NSString *> *)searchFilters previousPageResult:(NSMutableArray *)prevResult {
    [self doesNotRecognizeSelector:_cmd];
    return nil;
}

- (void)downloader:(MinecraftResourceDownloadTask *)downloader submitDownloadTasksFromPackage:(NSString *)packagePath toPath:(NSString *)destPath {
    [self doesNotRecognizeSelector:_cmd];
}

- (id)getEndpoint:(NSString *)endpoint params:(NSDictionary *)params {
    return [self requestEndpoint:endpoint
                          method:@"GET"
                            body:nil
                          params:params
                         headers:nil
                sourceIdentifier:self.sourceIdentifier];
}

- (id)requestEndpoint:(NSString *)endpoint
               method:(NSString *)method
                 body:(NSDictionary *)body
               params:(NSDictionary *)params
              headers:(NSDictionary<NSString *, NSString *> *)headers
     sourceIdentifier:(NSString *)sourceIdentifier {
    self.lastError = nil;
    NSURL *rawURL = PJBuildEndpointURL(self.baseURL, endpoint, params);
    if (!rawURL) {
        self.lastError = [NSError errorWithDomain:PJModpackErrorDomain
                                             code:400
                                         userInfo:@{NSLocalizedDescriptionKey: @"Invalid modpack API URL."}];
        return nil;
    }

    NSString *officialHost = [NSURL URLWithString:self.baseURL ?: @""].host.lowercaseString ?: @"";
    NSString *httpMethod = method.length ? method : @"GET";
    NSData *bodyData = nil;
    if (body) {
        NSError *encodeError = nil;
        bodyData = [NSJSONSerialization dataWithJSONObject:body options:0 error:&encodeError];
        if (!bodyData) {
            self.lastError = encodeError;
            return nil;
        }
    }

    NSArray<NSURL *> *candidates = PJResolveCandidateURLs(rawURL, sourceIdentifier);
    NSURLSession *session = self.urlSession ?: [ModpackAPI defaultSharedSession];
    NSError *lastFailure = nil;
    NSMutableArray<NSDictionary *> *deferredRateLimited = [NSMutableArray array];

    id (^executeAttempt)(NSURL *, BOOL, BOOL, NSHTTPURLResponse **, NSError **) =
        ^id(NSURL *candidateURL, BOOL isOfficialHost, BOOL hasAlternate, NSHTTPURLResponse **outResponse, NSError **outError) {
        NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:candidateURL];
        request.HTTPMethod = httpMethod;
        request.timeoutInterval = hasAlternate ? 6 : 20;
        [request setValue:@"PocketJLauncher/1.8 (modpacks)" forHTTPHeaderField:@"User-Agent"];
        [request setValue:@"application/json" forHTTPHeaderField:@"Accept"];

        for (NSString *headerName in headers) {
            NSString *headerValue = headers[headerName];
            if (![headerValue isKindOfClass:NSString.class] || !headerValue.length) continue;
            // Never forward API keys or auth credentials to third-party mirrors.
            if (PJIsSensitiveHeaderName(headerName) && !isOfficialHost) continue;
            [request setValue:headerValue forHTTPHeaderField:headerName];
        }
        if (bodyData) {
            request.HTTPBody = bodyData;
            [request setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        }

        __block NSData *responseData = nil;
        __block NSHTTPURLResponse *httpResponse = nil;
        __block NSError *transportError = nil;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        NSURLSessionDataTask *task = [session dataTaskWithRequest:request
                                                completionHandler:^(NSData *data, NSURLResponse *response, NSError *error) {
            responseData = data;
            if ([response isKindOfClass:NSHTTPURLResponse.class]) {
                httpResponse = (NSHTTPURLResponse *)response;
            }
            transportError = error;
            dispatch_semaphore_signal(done);
        }];
        NSTimeInterval start = NSProcessInfo.processInfo.systemUptime;
        [task resume];
        if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, (hasAlternate ? 8 : 25) * NSEC_PER_SEC))) {
            [task cancel];
            NSError *timeout = [NSError errorWithDomain:NSURLErrorDomain
                                                 code:NSURLErrorTimedOut
                                             userInfo:@{NSLocalizedDescriptionKey: @"Modpack API request timed out."}];
            // The cancelled completion may still run. Do not read its captures.
            if (outError) *outError = timeout;
            [PocketJSourceRegistry.shared recordTransferFailureForURL:candidateURL identifier:sourceIdentifier httpStatus:0 error:timeout hashMismatch:NO];
            return nil;
        }
        NSTimeInterval elapsed = NSProcessInfo.processInfo.systemUptime - start;
        if (transportError || httpResponse.statusCode < 200 || httpResponse.statusCode >= 300 || !responseData.length) {
            [PocketJSourceRegistry.shared recordTransferFailureForURL:candidateURL identifier:sourceIdentifier
                httpStatus:httpResponse.statusCode error:transportError hashMismatch:NO];
        }
        if (outResponse) *outResponse = httpResponse;
        if (outError) *outError = transportError;
        if (!transportError && httpResponse.statusCode >= 200 && httpResponse.statusCode < 300) {
            if (!responseData.length) {
                if (outError) {
                    *outError = [NSError errorWithDomain:PJModpackErrorDomain
                                                    code:422
                                                userInfo:@{NSLocalizedDescriptionKey: @"Empty API response body."}];
                }
                return nil;
            }
            NSError *jsonError = nil;
            id parsed = [NSJSONSerialization JSONObjectWithData:responseData options:0 error:&jsonError];
            if (parsed && !jsonError) {
                [PocketJSourceRegistry.shared recordTransferSuccessForURL:candidateURL identifier:sourceIdentifier
                    firstByteLatency:elapsed throughputBytesPerSecond:0 httpStatus:httpResponse.statusCode hashVerified:NO];
                return parsed;
            }
            [PocketJSourceRegistry.shared recordTransferFailureForURL:candidateURL identifier:sourceIdentifier
                httpStatus:httpResponse.statusCode error:jsonError hashMismatch:NO];
            if (outError) {
                *outError = jsonError ?: [NSError errorWithDomain:PJModpackErrorDomain
                                                             code:422
                                                         userInfo:@{NSLocalizedDescriptionKey: @"Invalid JSON API response."}];
            }
            return nil;
        }
        return nil;
    };

    for (NSUInteger idx = 0; idx < candidates.count; idx++) {
        NSURL *candidateURL = candidates[idx];
        NSString *candidateHost = candidateURL.host.lowercaseString ?: @"";
        BOOL isOfficialHost = officialHost.length > 0 && [candidateHost isEqualToString:officialHost];
        BOOL hasMoreCandidates = (idx + 1) < candidates.count;

        NSHTTPURLResponse *httpResponse = nil;
        NSError *attemptError = nil;
        id parsed = executeAttempt(candidateURL, isOfficialHost, hasMoreCandidates, &httpResponse, &attemptError);
        if (parsed) {
            self.lastError = nil;
            return parsed;
        }

        NSInteger status = httpResponse.statusCode;
        if (attemptError) {
            lastFailure = attemptError;
            continue;
        }

        lastFailure = [NSError errorWithDomain:PJModpackErrorDomain
                                          code:status
                                      userInfo:@{NSLocalizedDescriptionKey:
                                          [NSString stringWithFormat:@"HTTP %ld (%@)", (long)status, candidateHost]}];

        if (status == 429) {
            NSTimeInterval delay = PJParseRetryAfterSeconds(httpResponse, self.maxRetryAfterDelay);
            [deferredRateLimited addObject:@{
                @"url": candidateURL,
                @"official": @(isOfficialHost),
                @"delay": @(delay)
            }];
            continue;
        }

        if (status >= 500 && status < 600) {
            continue;
        }

        // A mirror can lack a newly uploaded file (403/404); still allow fallback to official.
        if (!isOfficialHost && hasMoreCandidates) {
            continue;
        }

        // Definitive 4xx from the official host: stop immediately.
        self.lastError = lastFailure;
        return nil;
    }

    // Retry any rate-limited candidate once after honoring Retry-After if alternates failed.
    for (NSDictionary *entry in deferredRateLimited) {
        NSTimeInterval delay = [entry[@"delay"] doubleValue];
        if (delay > 0 && self.maxRetryAfterDelay > 0) {
            [NSThread sleepForTimeInterval:MIN(delay, self.maxRetryAfterDelay)];
        }
        NSURL *candidateURL = entry[@"url"];
        BOOL isOfficialHost = [entry[@"official"] boolValue];
        NSHTTPURLResponse *httpResponse = nil;
        NSError *attemptError = nil;
        id parsed = executeAttempt(candidateURL, isOfficialHost, NO, &httpResponse, &attemptError);
        if (parsed) {
            self.lastError = nil;
            return parsed;
        }
        if (attemptError) {
            lastFailure = attemptError;
        } else if (httpResponse) {
            lastFailure = [NSError errorWithDomain:PJModpackErrorDomain
                                              code:httpResponse.statusCode
                                          userInfo:@{NSLocalizedDescriptionKey:
                                              [NSString stringWithFormat:@"HTTP %ld (%@)", (long)httpResponse.statusCode, candidateURL.host ?: @""]}];
        }
    }

    self.lastError = lastFailure;
    return nil;
}

- (void)installModpackFromDetail:(NSDictionary *)modDetail atIndex:(NSUInteger)selectedVersion {
    NSDictionary *userInfo = @{
        @"detail": modDetail ?: @{},
        @"index": @(selectedVersion)
    };
    [NSNotificationCenter.defaultCenter
        postNotificationName:@"InstallModpack"
                      object:self
                    userInfo:userInfo];
}

#pragma mark - Downloader Contract Bridge

- (NSMutableDictionary *)targetProfileForDownloader:(MinecraftResourceDownloadTask *)downloader {
    id<PJModpackDownloadTaskBridge> bridge = (id<PJModpackDownloadTaskBridge>)downloader;
    if ([bridge respondsToSelector:@selector(targetProfile)]) {
        NSMutableDictionary *profile = [bridge targetProfile];
        if ([profile isKindOfClass:NSMutableDictionary.class]) {
            return profile;
        }
    }
    return nil;
}

- (NSString *)gameRootForDownloader:(MinecraftResourceDownloadTask *)downloader fallbackPath:(NSString *)fallbackPath {
    id<PJModpackDownloadTaskBridge> bridge = (id<PJModpackDownloadTaskBridge>)downloader;
    if ([bridge respondsToSelector:@selector(gameRoot)]) {
        NSString *root = [bridge gameRoot];
        if ([root isKindOfClass:NSString.class] && root.length > 0) {
            return root;
        }
    }
    const char *envRoot = PocketJGetEnv("POCKETJ_GAME_DIR");
    if (envRoot && envRoot[0] != '\0') {
        return @(envRoot);
    }
    return fallbackPath ?: @"";
}

- (BOOL)isDownloaderCancelled:(MinecraftResourceDownloadTask *)downloader {
    id<PJModpackDownloadTaskBridge> bridge = (id<PJModpackDownloadTaskBridge>)downloader;
    if ([bridge respondsToSelector:@selector(progress)]) {
        return bridge.progress.cancelled;
    }
    return NO;
}

+ (void)failDownloader:(MinecraftResourceDownloadTask *)downloader withMessage:(NSString *)message {
    id<PJModpackDownloadTaskBridge> bridge = (id<PJModpackDownloadTaskBridge>)downloader;
    if ([bridge respondsToSelector:@selector(setBatchCompletion:)]) {
        bridge.batchCompletion = nil;
    }
    if ([bridge respondsToSelector:@selector(finishDownloadWithErrorString:)]) {
        [bridge finishDownloadWithErrorString:message ?: @"Modpack installation failed."];
    }
}

- (void)failDownloader:(MinecraftResourceDownloadTask *)downloader withMessage:(NSString *)message {
    [ModpackAPI failDownloader:downloader withMessage:message];
}

- (void)setBatchCompletion:(void (^)(void))completion onDownloader:(MinecraftResourceDownloadTask *)downloader {
    id<PJModpackDownloadTaskBridge> bridge = (id<PJModpackDownloadTaskBridge>)downloader;
    if ([bridge respondsToSelector:@selector(setBatchCompletion:)]) {
        bridge.batchCompletion = completion;
    }
}

- (NSURLSessionDownloadTask *)submitDownloadTaskOn:(MinecraftResourceDownloadTask *)downloader
                                               url:(NSString *)url
                                              size:(NSUInteger)size
                                              sha1:(NSString *)sha1
                                            sha512:(NSString *)sha512
                                           altName:(NSString *)altName
                                            toPath:(NSString *)path
                                        candidates:(NSArray<NSString *> *)candidates
                                           success:(void (^)(void))success {
    id<PJModpackDownloadTaskBridge> bridge = (id<PJModpackDownloadTaskBridge>)downloader;
    if ([bridge respondsToSelector:@selector(createDownloadTask:size:sha:altName:toPath:candidates:sha512:success:)]) {
        return [bridge createDownloadTask:url
                                     size:size
                                      sha:sha1
                                  altName:altName
                                   toPath:path
                               candidates:candidates
                                   sha512:sha512
                                  success:success];
    }
    if ([bridge respondsToSelector:@selector(createDownloadTask:size:sha:altName:toPath:)]) {
        return [bridge createDownloadTask:url
                                     size:size
                                      sha:sha1
                                  altName:altName
                                   toPath:path];
    }
    return nil;
}

- (void)finishPackageRegistrationOn:(MinecraftResourceDownloadTask *)downloader
                     submittedCount:(NSUInteger)submittedCount {
    id<PJModpackDownloadTaskBridge> bridge = (id<PJModpackDownloadTaskBridge>)downloader;
    if ([bridge respondsToSelector:@selector(finishPackageRegistration)]) {
        [bridge finishPackageRegistration];
        return;
    }
    // Legacy fallback when the downloader predates -finishPackageRegistration.
    if (submittedCount == 0 && [bridge respondsToSelector:@selector(batchCompletion)]) {
        void (^completion)(void) = bridge.batchCompletion;
        if (completion) {
            if ([bridge respondsToSelector:@selector(setBatchCompletion:)]) {
                bridge.batchCompletion = nil;
            }
            completion();
        }
    }
}

@end
