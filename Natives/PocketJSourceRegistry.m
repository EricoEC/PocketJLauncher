#include "PocketJEnvironment.h"
#import "PocketJPreferenceAccess.h"
#import "PocketJSourceRegistry.h"

#include <arpa/inet.h>
#include <ifaddrs.h>
#include <net/if.h>
#include <netinet/in.h>

#if __has_include("CurseForgeSecrets.local.h")
#import "CurseForgeSecrets.local.h"
#else
#import "CurseForgeSecrets.sample.h"
#endif

/// The upstream CurseForge API rejects anonymous requests, so official probes
/// carry the launcher key. It is NEVER forwarded to third-party mirrors or
/// cross-origin redirects.
static NSDictionary<NSString *, NSString *> *PocketJCurseForgeProbeHeaders(void) {
    if (!POCKETJ_CURSEFORGE_API_KEY.length) return @{};
    return @{@"x-api-key": POCKETJ_CURSEFORGE_API_KEY};
}

static NSString *const PocketJSourceModeKey = @"network.source";
static NSString *const PocketJSourceRankKey = @"pocketj.source.rank";
static NSString *const PocketJSourceRankDateKey = @"pocketj.source.rankDate";
static NSString *const PocketJSourceHealthKey = @"pocketj.source.health.v2";
static NSString *const PocketJSourceDisabledProvidersKey = @"pocketj.source.disabledProviders";

static const NSTimeInterval PocketJSourceRankLifetime = 6 * 60 * 60;
static const NSTimeInterval PocketJSourceProbeTimeout = 6.0;
static const NSTimeInterval PocketJSourceProbeResourceTimeout = 10.0;
static const NSTimeInterval PocketJSourceBaseCooldown = 30.0;
static const NSTimeInterval PocketJSourceMaxCooldown = 300.0;
static const NSTimeInterval PocketJSourceRateLimitCooldown = 60.0;
static const NSUInteger PocketJSourceProbeMaxConcurrency = 3;
static const NSUInteger PocketJSourceFileProbeByteLimit = 65536;
static const NSUInteger PocketJSourceAPIProbeByteLimit = 4096;

#pragma mark - URL & Security Helpers

static NSString *PJTrimTrailingSlashes(NSString *path) {
    if (!path.length) return @"";
    NSString *result = path;
    while (result.length > 1 && [result hasSuffix:@"/"]) {
        result = [result substringToIndex:result.length - 1];
    }
    if ([result isEqualToString:@"/"]) return @"";
    return result;
}

static NSInteger PJEffectivePort(NSURLComponents *components) {
    if (components.port) return components.port.integerValue;
    NSString *scheme = components.scheme.lowercaseString;
    if ([scheme isEqualToString:@"https"]) return 443;
    if ([scheme isEqualToString:@"http"]) return 80;
    return -1;
}

static BOOL PJOriginsEqual(NSURL * _Nullable a, NSURL * _Nullable b) {
    if (!a || !b) return NO;
    NSURLComponents *ca = [NSURLComponents componentsWithURL:a resolvingAgainstBaseURL:NO];
    NSURLComponents *cb = [NSURLComponents componentsWithURL:b resolvingAgainstBaseURL:NO];
    if (!ca.scheme.length || !cb.scheme.length) return NO;
    if (!ca.host.length || !cb.host.length) return NO;
    if (![ca.scheme.lowercaseString isEqualToString:cb.scheme.lowercaseString]) return NO;
    if (![ca.host.lowercaseString isEqualToString:cb.host.lowercaseString]) return NO;
    return PJEffectivePort(ca) == PJEffectivePort(cb);
}

static BOOL PJEncodedPathHasPrefix(NSString *encodedPath, NSString *baseEncodedPath) {
    NSString *normalizedBase = PJTrimTrailingSlashes(baseEncodedPath);
    if (!normalizedBase.length) return YES;
    NSString *normalizedPath = PJTrimTrailingSlashes(encodedPath);
    if ([normalizedPath isEqualToString:normalizedBase]) return YES;
    NSString *prefixWithSlash = [normalizedBase stringByAppendingString:@"/"];
    return [encodedPath hasPrefix:prefixWithSlash];
}

static BOOL PJURLMatchesBase(NSURL *url, NSString *baseString, NSString * _Nullable * _Nullable outRelativeEncodedPath) {
    if (!url || !baseString.length) return NO;
    NSURLComponents *urlComp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSURLComponents *baseComp = [NSURLComponents componentsWithString:baseString];
    if (!urlComp || !baseComp) return NO;
    NSString *urlScheme = urlComp.scheme.lowercaseString ?: @"";
    NSString *baseScheme = baseComp.scheme.lowercaseString ?: @"";
    if (![urlScheme isEqualToString:@"https"] && ![urlScheme isEqualToString:@"http"]) return NO;
    if (![urlScheme isEqualToString:baseScheme]) return NO;
    if (!urlComp.host.length || !baseComp.host.length) return NO;
    if (![urlComp.host.lowercaseString isEqualToString:baseComp.host.lowercaseString]) return NO;
    if (PJEffectivePort(urlComp) != PJEffectivePort(baseComp)) return NO;

    NSString *urlEncodedPath = urlComp.percentEncodedPath ?: @"";
    NSString *baseEncodedPath = PJTrimTrailingSlashes(baseComp.percentEncodedPath ?: @"");
    if (!PJEncodedPathHasPrefix(urlEncodedPath, baseEncodedPath)) return NO;

    if (outRelativeEncodedPath) {
        NSString *relative = urlEncodedPath;
        if (baseEncodedPath.length && [relative hasPrefix:baseEncodedPath]) {
            relative = [relative substringFromIndex:baseEncodedPath.length];
        }
        while ([relative hasPrefix:@"/"]) {
            relative = [relative substringFromIndex:1];
        }
        *outRelativeEncodedPath = relative;
    }
    return YES;
}

static NSURL * _Nullable PJBuildCandidateURL(NSString *targetBase,
                                             NSString *relativeEncodedPath,
                                             NSURLComponents *sourceComponents) {
    NSURLComponents *dst = [NSURLComponents componentsWithString:targetBase];
    if (!dst || !dst.scheme.length || !dst.host.length) return nil;
    NSString *baseEncodedPath = PJTrimTrailingSlashes(dst.percentEncodedPath ?: @"");
    if (relativeEncodedPath.length) {
        dst.percentEncodedPath = baseEncodedPath.length
            ? [NSString stringWithFormat:@"%@/%@", baseEncodedPath, relativeEncodedPath]
            : [@"/" stringByAppendingString:relativeEncodedPath];
    } else if (baseEncodedPath.length) {
        dst.percentEncodedPath = baseEncodedPath;
    } else if (sourceComponents.percentEncodedPath.length) {
        dst.percentEncodedPath = @"/";
    }
    // Preserve raw percent-encoded query and fragment without decoding/re-encoding.
    dst.percentEncodedQuery = sourceComponents.percentEncodedQuery;
    dst.percentEncodedFragment = sourceComponents.percentEncodedFragment;
    return dst.URL;
}

static BOOL PJIsSensitiveHeaderName(NSString *headerName) {
    static NSSet<NSString *> *sensitive;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        sensitive = [NSSet setWithArray:@[
            @"x-api-key",
            @"authorization",
            @"proxy-authorization",
            @"cookie",
            @"set-cookie",
            @"x-auth-token",
            @"x-csrf-token",
            @"x-xbox-token",
            @"x-ms-token",
            @"api-key",
        ]];
    });
    return [sensitive containsObject:headerName.lowercaseString];
}

static BOOL PJIsIdempotentHTTPMethod(NSString * _Nullable method) {
    if (!method.length) return YES;
    NSString *upper = method.uppercaseString;
    return [upper isEqualToString:@"GET"] ||
           [upper isEqualToString:@"HEAD"] ||
           [upper isEqualToString:@"OPTIONS"];
}

static NSString *PJProviderKeyForBaseURL(NSString *baseString, NSString *defaultProviderKey) {
    NSURL *url = [NSURL URLWithString:baseString];
    NSString *host = url.host.lowercaseString ?: @"";
    if ([host isEqualToString:@"bmclapi2.bangbang93.com"] ||
        [host hasSuffix:@".bangbang93.com"]) {
        return @"bmclapi";
    }
    if ([host isEqualToString:@"mod.mcimirror.top"] ||
        [host hasSuffix:@".mcimirror.top"]) {
        return @"mcim";
    }
    return defaultProviderKey ?: @"other";
}

#pragma mark - Network Environment Detection (POSIX, zero extra frameworks)

static void PJDetectNetworkEnvironment(NSString * _Nonnull * _Nonnull outKey, BOOL * _Nonnull outCellular) {
    struct ifaddrs *interfaces = NULL;
    BOOL sawWifi = NO;
    BOOL sawCellular = NO;
    NSString *wifiSubnet = nil;
    NSString *cellularName = nil;

    if (getifaddrs(&interfaces) == 0 && interfaces != NULL) {
        for (struct ifaddrs *cursor = interfaces; cursor != NULL; cursor = cursor->ifa_next) {
            if (!cursor->ifa_addr || !cursor->ifa_name) continue;
            unsigned int flags = cursor->ifa_flags;
            if ((flags & IFF_UP) == 0 || (flags & IFF_RUNNING) == 0 || (flags & IFF_LOOPBACK) != 0) {
                continue;
            }
            sa_family_t family = cursor->ifa_addr->sa_family;
            if (family != AF_INET && family != AF_INET6) continue;
            NSString *name = [NSString stringWithUTF8String:cursor->ifa_name];
            if ([name hasPrefix:@"pdp_ip"]) {
                sawCellular = YES;
                if (!cellularName) cellularName = name;
            } else if ([name hasPrefix:@"en"]) {
                sawWifi = YES;
                if (family == AF_INET && !wifiSubnet) {
                    char addrBuf[INET_ADDRSTRLEN] = {0};
                    struct sockaddr_in *sin = (struct sockaddr_in *)cursor->ifa_addr;
                    if (inet_ntop(AF_INET, &(sin->sin_addr), addrBuf, sizeof(addrBuf))) {
                        NSArray<NSString *> *parts = [[NSString stringWithUTF8String:addrBuf] componentsSeparatedByString:@"."];
                        if (parts.count >= 3) {
                            wifiSubnet = [NSString stringWithFormat:@"%@.%@.%@", parts[0], parts[1], parts[2]];
                        }
                    }
                }
            }
        }
        freeifaddrs(interfaces);
    }

    if (sawWifi) {
        *outCellular = NO;
        *outKey = wifiSubnet.length ? [NSString stringWithFormat:@"wifi:%@", wifiSubnet] : @"wifi:default";
    } else if (sawCellular) {
        *outCellular = YES;
        *outKey = cellularName.length ? [NSString stringWithFormat:@"cellular:%@", cellularName] : @"cellular:default";
    } else {
        *outCellular = NO;
        *outKey = @"other";
    }
}

#pragma mark - Mutable Health Record

@interface PJMutableSourceHealth : NSObject
@property(nonatomic, copy) NSString *identifier;
@property(nonatomic, copy) NSString *baseURL;
@property(nonatomic, copy) NSString *networkEnvironmentKey;
@property(nonatomic, strong, nullable) NSDate *lastSuccessDate;
@property(nonatomic, strong, nullable) NSDate *lastFailureDate;
@property(nonatomic) NSTimeInterval firstByteLatency;
@property(nonatomic) double effectiveThroughput;
@property(nonatomic) NSInteger lastHTTPStatus;
@property(nonatomic, copy) NSString *lastErrorMessage;
@property(nonatomic) NSUInteger successCount;
@property(nonatomic) NSUInteger failureCount;
@property(nonatomic) NSUInteger hashPassCount;
@property(nonatomic) NSUInteger hashFailCount;
@property(nonatomic) NSUInteger consecutiveFailures;
@property(nonatomic, strong, nullable) NSDate *cooldownUntil;
@property(nonatomic) BOOL fromRealTransfer;
@property(nonatomic) BOOL hasMeasuredData;
- (NSDictionary *)toDictionary;
+ (nullable instancetype)fromDictionary:(NSDictionary *)dict;
- (PJSourceHealthSnapshot *)snapshot;
@end

@interface PJSourceHealthSnapshot ()
- (instancetype)initWithMutable:(PJMutableSourceHealth *)record;
@end

@implementation PJSourceHealthSnapshot

- (instancetype)initWithMutable:(PJMutableSourceHealth *)record {
    if ((self = [super init])) {
        _identifier = [record.identifier copy] ?: @"";
        _baseURL = [record.baseURL copy] ?: @"";
        _networkEnvironmentKey = [record.networkEnvironmentKey copy] ?: @"other";
        _lastSuccessDate = record.lastSuccessDate;
        _lastFailureDate = record.lastFailureDate;
        _firstByteLatency = record.firstByteLatency;
        _effectiveThroughput = record.effectiveThroughput;
        _lastHTTPStatus = record.lastHTTPStatus;
        _lastErrorMessage = [record.lastErrorMessage copy] ?: @"";
        _successCount = record.successCount;
        _failureCount = record.failureCount;
        _hashPassCount = record.hashPassCount;
        _hashFailCount = record.hashFailCount;
        _consecutiveFailures = record.consecutiveFailures;
        _cooldownUntil = record.cooldownUntil;
        _fromRealTransfer = record.fromRealTransfer;
        _hasMeasuredData = record.hasMeasuredData;
    }
    return self;
}

- (double)availabilityRate {
    NSUInteger total = self.successCount + self.failureCount;
    if (total == 0) return -1.0;
    return (double)self.successCount / (double)total;
}

- (double)hashPassRate {
    NSUInteger total = self.hashPassCount + self.hashFailCount;
    if (total == 0) return -1.0;
    return (double)self.hashPassCount / (double)total;
}

- (BOOL)isCoolingDown {
    return self.cooldownUntil != nil && [self.cooldownUntil timeIntervalSinceNow] > 0;
}

@end

@implementation PJMutableSourceHealth

- (instancetype)init {
    if ((self = [super init])) {
        _identifier = @"";
        _baseURL = @"";
        _networkEnvironmentKey = @"other";
        _lastErrorMessage = @"";
    }
    return self;
}

- (NSDictionary *)toDictionary {
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[@"identifier"] = self.identifier ?: @"";
    d[@"baseURL"] = self.baseURL ?: @"";
    d[@"networkKey"] = self.networkEnvironmentKey ?: @"other";
    if (self.lastSuccessDate) d[@"lastSuccess"] = @(self.lastSuccessDate.timeIntervalSince1970);
    if (self.lastFailureDate) d[@"lastFailure"] = @(self.lastFailureDate.timeIntervalSince1970);
    d[@"latency"] = @(self.firstByteLatency);
    d[@"throughput"] = @(self.effectiveThroughput);
    d[@"status"] = @(self.lastHTTPStatus);
    d[@"error"] = self.lastErrorMessage ?: @"";
    d[@"successCount"] = @(self.successCount);
    d[@"failureCount"] = @(self.failureCount);
    d[@"hashPassCount"] = @(self.hashPassCount);
    d[@"hashFailCount"] = @(self.hashFailCount);
    d[@"consecutiveFailures"] = @(self.consecutiveFailures);
    if (self.cooldownUntil) d[@"cooldownUntil"] = @(self.cooldownUntil.timeIntervalSince1970);
    d[@"fromRealTransfer"] = @(self.fromRealTransfer);
    d[@"hasMeasuredData"] = @(self.hasMeasuredData);
    return d;
}

+ (nullable instancetype)fromDictionary:(NSDictionary *)dict {
    if (![dict isKindOfClass:NSDictionary.class]) return nil;
    NSString *identifier = [dict[@"identifier"] isKindOfClass:NSString.class] ? dict[@"identifier"] : nil;
    NSString *baseURL = [dict[@"baseURL"] isKindOfClass:NSString.class] ? dict[@"baseURL"] : nil;
    if (!identifier.length || !baseURL.length) return nil;
    PJMutableSourceHealth *r = [PJMutableSourceHealth new];
    r.identifier = identifier;
    r.baseURL = baseURL;
    r.networkEnvironmentKey = [dict[@"networkKey"] isKindOfClass:NSString.class] ? dict[@"networkKey"] : @"other";
    if ([dict[@"lastSuccess"] isKindOfClass:NSNumber.class]) {
        NSTimeInterval ts = [dict[@"lastSuccess"] doubleValue];
        if (ts > 0) r.lastSuccessDate = [NSDate dateWithTimeIntervalSince1970:ts];
    }
    if ([dict[@"lastFailure"] isKindOfClass:NSNumber.class]) {
        NSTimeInterval ts = [dict[@"lastFailure"] doubleValue];
        if (ts > 0) r.lastFailureDate = [NSDate dateWithTimeIntervalSince1970:ts];
    }
    r.firstByteLatency = [dict[@"latency"] doubleValue];
    r.effectiveThroughput = [dict[@"throughput"] doubleValue];
    r.lastHTTPStatus = [dict[@"status"] integerValue];
    r.lastErrorMessage = [dict[@"error"] isKindOfClass:NSString.class] ? dict[@"error"] : @"";
    r.successCount = [dict[@"successCount"] unsignedIntegerValue];
    r.failureCount = [dict[@"failureCount"] unsignedIntegerValue];
    r.hashPassCount = [dict[@"hashPassCount"] unsignedIntegerValue];
    r.hashFailCount = [dict[@"hashFailCount"] unsignedIntegerValue];
    r.consecutiveFailures = [dict[@"consecutiveFailures"] unsignedIntegerValue];
    if ([dict[@"cooldownUntil"] isKindOfClass:NSNumber.class]) {
        NSTimeInterval ts = [dict[@"cooldownUntil"] doubleValue];
        if (ts > 0) r.cooldownUntil = [NSDate dateWithTimeIntervalSince1970:ts];
    }
    r.fromRealTransfer = [dict[@"fromRealTransfer"] boolValue];
    r.hasMeasuredData = [dict[@"hasMeasuredData"] boolValue];
    return r;
}

- (PJSourceHealthSnapshot *)snapshot {
    return [[PJSourceHealthSnapshot alloc] initWithMutable:self];
}

@end

#pragma mark - Provider Overview

@interface PJSourceProviderOverview ()
@property(nonatomic, readwrite, copy) NSString *providerKey;
@property(nonatomic, readwrite, copy) NSString *displayName;
@property(nonatomic, readwrite, copy) NSString *symbolName;
@property(nonatomic, readwrite) BOOL isMirrorProvider;
@property(nonatomic, readwrite) BOOL disabled;
@property(nonatomic, readwrite) BOOL probing;
@property(nonatomic, readwrite) BOOL hasMeasuredData;
@property(nonatomic, readwrite) BOOL isAvailable;
@property(nonatomic, readwrite) BOOL isCoolingDown;
@property(nonatomic, readwrite) BOOL apiOnly;
@property(nonatomic, readwrite, nullable) NSDate *lastSuccessDate;
@property(nonatomic, readwrite, nullable) NSDate *cooldownUntil;
@property(nonatomic, readwrite) NSTimeInterval latency;
@property(nonatomic, readwrite) double throughputBytesPerSecond;
@property(nonatomic, readwrite) double availabilityRate;
@property(nonatomic, readwrite) double hashPassRate;
@property(nonatomic, readwrite, copy) NSString *lastErrorMessage;
@property(nonatomic, readwrite, copy) NSArray<NSString *> *supportedResourceNames;
@property(nonatomic, readwrite, copy) NSArray<PJSourceHealthSnapshot *> *endpointSnapshots;
@end

@implementation PJSourceProviderOverview
@end

#pragma mark - Controlled Ranged Probe

@interface PJProbe : NSObject <NSURLSessionDataDelegate>
@property(nonatomic, weak) PocketJSourceRegistry *registry;
@property(nonatomic, strong) NSURLRequest *originalRequest;
@property(nonatomic) BOOL isAPIEndpoint;
@property(nonatomic) NSUInteger maxBytes;
@property(nonatomic) BOOL reachedByteCap;
@property(nonatomic) BOOL cancelledExternally;
@property(nonatomic) BOOL rejectedHTML;
@property(nonatomic, copy, nullable) void (^completion)(double latency, double bytesPerSecond, NSInteger statusCode, NSError * _Nullable error, BOOL cancelled);
@property(nonatomic, strong) NSMutableData *data;
@property(nonatomic) NSTimeInterval start;
@property(nonatomic) NSTimeInterval firstByte;
@property(nonatomic) NSInteger statusCode;
@property(nonatomic, strong) NSURLSession *session;
@property(nonatomic, strong, nullable) NSURLSessionDataTask *task;
@property(nonatomic, strong) NSObject *finishLock;
@property(nonatomic) BOOL finished;
- (void)cancel;
@end

@implementation PJProbe

- (instancetype)init {
    if ((self = [super init])) {
        _finishLock = [NSObject new];
        _data = [NSMutableData data];
    }
    return self;
}

- (void)completeWithLatency:(double)latency
             bytesPerSecond:(double)bytesPerSecond
                 statusCode:(NSInteger)statusCode
                      error:(nullable NSError *)error
                  cancelled:(BOOL)cancelled {
    void (^done)(double, double, NSInteger, NSError *, BOOL) = nil;
    @synchronized (self.finishLock) {
        if (self.finished) return;
        self.finished = YES;
        done = self.completion;
        self.completion = nil;
    }
    [self.session invalidateAndCancel];
    if (done) done(latency, bytesPerSecond, statusCode, error, cancelled);
}

- (void)cancel {
    self.cancelledExternally = YES;
    [self.task cancel];
    [self completeWithLatency:0 bytesPerSecond:0 statusCode:0 error:nil cancelled:YES];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    PocketJSourceRegistry *registry = self.registry;
    NSURLRequest *safeRequest = registry
        ? [registry sanitizedRedirectRequest:request fromOriginalRequest:self.originalRequest]
        : request;
    completionHandler(safeRequest);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    if ([response isKindOfClass:NSHTTPURLResponse.class]) {
        NSHTTPURLResponse *http = (NSHTTPURLResponse *)response;
        self.statusCode = http.statusCode;
        NSString *contentType = http.allHeaderFields[@"Content-Type"] ?: http.allHeaderFields[@"content-type"] ?: @"";
        if ([contentType.lowercaseString containsString:@"text/html"]) {
            self.rejectedHTML = YES;
            completionHandler(NSURLSessionResponseCancel);
            return;
        }
    }
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    if (self.firstByte <= 0) {
        self.firstByte = MAX(0.001, [NSDate date].timeIntervalSince1970 - self.start);
    }
    [self.data appendData:data];
    if (self.maxBytes > 0 && self.data.length >= self.maxBytes) {
        // Server ignored Range or delivered enough controlled sample bytes.
        self.reachedByteCap = YES;
        [dataTask cancel];
    }
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    if (self.cancelledExternally) {
        [self completeWithLatency:0 bytesPerSecond:0 statusCode:0 error:nil cancelled:YES];
        return;
    }
    NSTimeInterval elapsed = MAX(0.005, [NSDate date].timeIntervalSince1970 - self.start);
    NSInteger status = self.statusCode;
    if (status == 0 && [task.response isKindOfClass:NSHTTPURLResponse.class]) {
        status = [(NSHTTPURLResponse *)task.response statusCode];
    }

    if (self.rejectedHTML) {
        NSError *htmlErr = [NSError errorWithDomain:@"PocketJ.Source"
                                               code:422
                                           userInfo:@{NSLocalizedDescriptionKey: @"返回了异常的 HTML 页面"}];
        [self completeWithLatency:0 bytesPerSecond:0 statusCode:status error:htmlErr cancelled:NO];
        return;
    }

    BOOL ignoreCapCancel = self.reachedByteCap && error &&
        [error.domain isEqualToString:NSURLErrorDomain] && error.code == NSURLErrorCancelled;
    if ((error && !ignoreCapCancel) || self.data.length == 0 || (status != 200 && status != 206)) {
        NSError *reportedError = error;
        if (!reportedError) {
            NSString *msg = status > 0
                ? [NSString stringWithFormat:@"HTTP %ld", (long)status]
                : @"未收到有效响应";
            reportedError = [NSError errorWithDomain:@"PocketJ.Source"
                                                code:status ?: -1
                                            userInfo:@{NSLocalizedDescriptionKey: msg}];
        }
        [self completeWithLatency:0 bytesPerSecond:0 statusCode:status error:reportedError cancelled:NO];
        return;
    }

    // API probes report latency only — never fabricate bulk throughput from a few KB of JSON.
    double throughput = self.isAPIEndpoint ? 0.0 : ((double)self.data.length / elapsed);
    [self completeWithLatency:self.firstByte bytesPerSecond:throughput statusCode:status error:nil cancelled:NO];
}

@end

#pragma mark - Endpoint Model

@interface PJSourceEndpoint ()
@property(nonatomic, copy) NSArray<NSString *> *requiredPathPrefixes;
- (instancetype)initWithIdentifier:(NSString *)identifier
                        displayName:(NSString *)displayName
                       officialBase:(NSString *)officialBase
             additionalOfficialBases:(nullable NSArray<NSString *> *)additionalOfficialBases
                        mirrorBases:(NSArray<NSString *> *)mirrorBases
                          probePath:(NSString *)probePath
                       probeHeaders:(nullable NSDictionary<NSString *, NSString *> *)probeHeaders
                      isAPIEndpoint:(BOOL)isAPIEndpoint
                        providerKey:(NSString *)providerKey
               requiredPathPrefixes:(nullable NSArray<NSString *> *)requiredPathPrefixes;
@end

@implementation PJSourceEndpoint

- (instancetype)initWithIdentifier:(NSString *)identifier
                        displayName:(NSString *)displayName
                       officialBase:(NSString *)officialBase
             additionalOfficialBases:(NSArray<NSString *> *)additionalOfficialBases
                        mirrorBases:(NSArray<NSString *> *)mirrorBases
                          probePath:(NSString *)probePath
                       probeHeaders:(NSDictionary<NSString *, NSString *> *)probeHeaders
                      isAPIEndpoint:(BOOL)isAPIEndpoint
                        providerKey:(NSString *)providerKey
               requiredPathPrefixes:(NSArray<NSString *> *)requiredPathPrefixes {
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _displayName = [displayName copy];
        _officialBase = [officialBase copy];
        _additionalOfficialBases = [additionalOfficialBases copy] ?: @[];
        _mirrorBases = [mirrorBases copy] ?: @[];
        _probePath = [probePath copy] ?: @"";
        _probeHeaders = [probeHeaders copy] ?: @{};
        _isAPIEndpoint = isAPIEndpoint;
        _providerKey = [providerKey copy] ?: @"other";
        _requiredPathPrefixes = [requiredPathPrefixes copy] ?: @[];
    }
    return self;
}

- (NSArray<NSString *> *)allBases {
    NSMutableArray<NSString *> *bases = [NSMutableArray arrayWithObject:self.officialBase];
    [bases addObjectsFromArray:self.mirrorBases];
    return bases;
}

- (NSArray<NSString *> *)allMatchableBases {
    NSMutableArray<NSString *> *bases = [NSMutableArray arrayWithObject:self.officialBase];
    [bases addObjectsFromArray:self.additionalOfficialBases];
    [bases addObjectsFromArray:self.mirrorBases];
    return bases;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJSourceEndpoint %@ %@>", self.identifier, self.displayName];
}

@end

#pragma mark - Registry

@interface PocketJSourceRegistry ()
/// Legacy ranking cache kept as secondary reference only (never overrides real health failures).
@property(nonatomic, copy) NSDictionary<NSString *, NSArray<NSString *> *> *legacyRanking;
/// networkKey -> identifier -> baseURL -> PJMutableSourceHealth
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, PJMutableSourceHealth *> *> *> *healthStore;
@property(nonatomic, strong) NSMutableSet<NSString *> *disabledProviders;
@property(nonatomic, strong) NSMutableSet<NSString *> *probingProviders;
@property(nonatomic, strong) NSMutableSet<PJProbe *> *activeProbes;
@property(nonatomic, strong) NSRecursiveLock *stateLock;
@property(nonatomic) NSTimeInterval nextNetworkRefresh;
@property(nonatomic) BOOL healthSavePending;
@property(nonatomic, copy) NSString *activeNetworkKey;
@property(nonatomic) BOOL activeNetworkCellular;
@property(nonatomic, copy, nullable) NSString *networkOverrideKey;
@property(nonatomic) NSUInteger probeGeneration;
@property(nonatomic) BOOL probing;
@end

@implementation PocketJSourceRegistry

+ (instancetype)shared {
    static PocketJSourceRegistry *registry;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ registry = [PocketJSourceRegistry new]; });
    return registry;
}

- (instancetype)init {
    if ((self = [super init])) {
        _legacyRanking = @{};
        _healthStore = [NSMutableDictionary dictionary];
        _disabledProviders = [NSMutableSet set];
        _probingProviders = [NSMutableSet set];
        _activeProbes = [NSMutableSet set];
        _stateLock = [NSRecursiveLock new];
        [self refreshNetworkContextIfNeeded];
        [self loadPersistedState];
    }
    return self;
}

#pragma mark - Built-in Matrix

+ (NSArray<PJSourceEndpoint *> *)builtInEndpoints {
    static NSArray<PJSourceEndpoint *> *endpoints;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *bmcl = @"https://bmclapi2.bangbang93.com";
        NSString *mcim = @"https://mod.mcimirror.top";
        // Only verified mirror paths are included in the candidate pool.
        // API/metadata endpoints are explicitly marked isAPIEndpoint=YES so probes
        // report response latency without fabricating bulk file throughput.
        endpoints = @[
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-meta"
                                             displayName:@"Minecraft 版本清单"
                                            officialBase:@"https://piston-meta.mojang.com"
                                 additionalOfficialBases:@[@"https://launchermeta.mojang.com"]
                                             mirrorBases:@[bmcl]
                                               probePath:@"mc/game/version_manifest_v2.json"
                                            probeHeaders:nil
                                           isAPIEndpoint:YES
                                             providerKey:@"minecraft"
                                    requiredPathPrefixes:@[@"/mc/game"]],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-version-json"
                                             displayName:@"Minecraft 版本元数据"
                                            officialBase:@"https://piston-meta.mojang.com/v1/packages"
                                 additionalOfficialBases:@[@"https://launchermeta.mojang.com/v1/packages"]
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/v1/packages"]]
                                               probePath:@""
                                            probeHeaders:nil
                                           isAPIEndpoint:YES
                                             providerKey:@"minecraft"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-client"
                                             displayName:@"Minecraft 游戏核心"
                                            officialBase:@"https://piston-data.mojang.com/v1/objects"
                                 additionalOfficialBases:@[@"https://launcher.mojang.com/v1/objects"]
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/v1/objects"]]
                                               probePath:@"ba2df812c2d12e0219c489c4cd9a5e1f0760f5bd/client.jar"
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"minecraft"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-libraries"
                                             displayName:@"Minecraft 运行库"
                                            officialBase:@"https://libraries.minecraft.net"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/libraries"], [bmcl stringByAppendingString:@"/maven"]]
                                               probePath:@"com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"minecraft"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-assets"
                                             displayName:@"Minecraft 资源文件"
                                            officialBase:@"https://resources.download.minecraft.net"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/assets"]]
                                               probePath:@"b6/b62ca8ec10d07e6bf5ac8dae0c8c1d2e6a1e3356"
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"minecraft"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-forge-meta"
                                             displayName:@"Forge 版本索引"
                                            officialBase:@"https://files.minecraftforge.net/net/minecraftforge/forge"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[]
                                               probePath:@"promotions_slim.json"
                                            probeHeaders:nil
                                           isAPIEndpoint:YES
                                             providerKey:@"forge"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-forge"
                                             displayName:@"Forge 仓库"
                                            officialBase:@"https://maven.minecraftforge.net"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/maven"]]
                                               probePath:@"net/minecraftforge/forge/1.20.1-47.4.20/forge-1.20.1-47.4.20-universal.jar"
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"forge"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-neoforge"
                                             displayName:@"NeoForge 仓库"
                                            officialBase:@"https://maven.neoforged.net/releases"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/maven"]]
                                               probePath:@"net/neoforged/neoforge/maven-metadata.xml"
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"forge"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-fabric-meta"
                                             displayName:@"Fabric 元数据"
                                            officialBase:@"https://meta.fabricmc.net"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/fabric-meta"]]
                                               probePath:@"v2/versions/loader"
                                            probeHeaders:nil
                                           isAPIEndpoint:YES
                                             providerKey:@"fabric"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-fabric-maven"
                                             displayName:@"Fabric 运行库"
                                            officialBase:@"https://maven.fabricmc.net"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/maven"]]
                                               probePath:@"net/fabricmc/fabric-loader/0.16.9/fabric-loader-0.16.9.jar"
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"fabric"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-quilt-meta"
                                             displayName:@"Quilt 元数据"
                                            officialBase:@"https://meta.quiltmc.org"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/quilt-meta"]]
                                               probePath:@"v3/versions/loader"
                                            probeHeaders:nil
                                           isAPIEndpoint:YES
                                             providerKey:@"quilt"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-quilt-maven"
                                             displayName:@"Quilt 运行库"
                                            officialBase:@"https://maven.quiltmc.org/repository/release"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[]
                                               probePath:@"org/quiltmc/quilt-loader/0.26.4/quilt-loader-0.26.4.jar"
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"quilt"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"curseforge"
                                             displayName:@"CurseForge API"
                                            officialBase:@"https://api.curseforge.com"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[mcim stringByAppendingString:@"/curseforge"]]
                                               probePath:@"v1/mods/306612"
                                            probeHeaders:PocketJCurseForgeProbeHeaders()
                                           isAPIEndpoint:YES
                                             providerKey:@"curseforge"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"curseforge-cdn"
                                             displayName:@"CurseForge 文件下载"
                                            officialBase:@"https://edge.forgecdn.net"
                                 additionalOfficialBases:@[@"https://mediafilez.forgecdn.net"]
                                             mirrorBases:@[]
                                               probePath:@""
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"curseforge"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"modrinth"
                                             displayName:@"Modrinth API"
                                            officialBase:@"https://api.modrinth.com"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[[mcim stringByAppendingString:@"/modrinth"]]
                                               probePath:@"v2/project/sodium"
                                            probeHeaders:nil
                                           isAPIEndpoint:YES
                                             providerKey:@"modrinth"
                                    requiredPathPrefixes:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"modrinth-cdn"
                                             displayName:@"Modrinth 文件 CDN"
                                            officialBase:@"https://cdn.modrinth.com"
                                 additionalOfficialBases:nil
                                             mirrorBases:@[mcim]
                                               probePath:@""
                                            probeHeaders:nil
                                           isAPIEndpoint:NO
                                             providerKey:@"modrinth"
                                    requiredPathPrefixes:@[@"/data"]],
        ];
    });
    return endpoints;
}

- (NSArray<PJSourceEndpoint *> *)endpoints {
    return [PocketJSourceRegistry builtInEndpoints];
}

- (nullable PJSourceEndpoint *)endpointForIdentifier:(NSString *)identifier {
    if (!identifier.length) return nil;
    for (PJSourceEndpoint *endpoint in self.endpoints) {
        if ([endpoint.identifier isEqualToString:identifier]) return endpoint;
    }
    return nil;
}

- (NSSet<NSString *> *)knownMirrorHosts {
    static NSSet<NSString *> *hosts;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSMutableSet<NSString *> *set = [NSMutableSet set];
        for (PJSourceEndpoint *endpoint in [PocketJSourceRegistry builtInEndpoints]) {
            for (NSString *mirror in endpoint.mirrorBases) {
                NSString *host = [NSURL URLWithString:mirror].host.lowercaseString;
                if (host.length) [set addObject:host];
            }
        }
        hosts = [set copy];
    });
    return hosts;
}

#pragma mark - Mode & Policy

- (PJSourceMode)mode {
    id raw = getPrefObject(PocketJSourceModeKey);
    NSString *value = [raw isKindOfClass:NSString.class] ? raw : nil;
    if ([value isEqualToString:@"official"]) return PJSourceModeOfficial;
    if ([value isEqualToString:@"official_preferred"]) return PJSourceModeOfficialPreferred;
    if ([value isEqualToString:@"mirror"]) return PJSourceModeMirror;
    return PJSourceModeAutomatic;
}

- (void)setMode:(PJSourceMode)mode {
    NSString *value = @"automatic";
    switch (mode) {
        case PJSourceModeOfficial:
            value = @"official";
            break;
        case PJSourceModeOfficialPreferred:
            value = @"official_preferred";
            break;
        case PJSourceModeMirror:
            value = @"mirror";
            break;
        case PJSourceModeAutomatic:
        default:
            value = @"automatic";
            break;
    }
    setPrefObject(PocketJSourceModeKey, value);
}

- (BOOL)strictOfficialOnly {
    return self.mode == PJSourceModeOfficial;
}

- (void)setStrictOfficialOnly:(BOOL)strictOfficialOnly {
    if (strictOfficialOnly) {
        self.mode = PJSourceModeOfficial;
    } else if (self.mode == PJSourceModeOfficial) {
        self.mode = PJSourceModeOfficialPreferred;
    }
}

#pragma mark - Network Environment

- (NSString *)currentNetworkEnvironmentKey {
    [self.stateLock lock];
    NSString *key = self.networkOverrideKey.length ? self.networkOverrideKey : self.activeNetworkKey;
    [self.stateLock unlock];
    return key.length ? key : @"other";
}

- (BOOL)isOnCellularNetwork {
    [self.stateLock lock];
    BOOL cellular = NO;
    if (self.networkOverrideKey.length) {
        cellular = [self.networkOverrideKey hasPrefix:@"cellular:"];
    } else {
        cellular = self.activeNetworkCellular;
    }
    [self.stateLock unlock];
    return cellular;
}

- (void)refreshNetworkContextIfNeeded {
    // A resource batch can contain thousands of small objects. Avoid walking
    // every network interface for each enqueue, candidate and completion.
    NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
    [self.stateLock lock];
    if (now < self.nextNetworkRefresh) { [self.stateLock unlock]; return; }
    self.nextNetworkRefresh = now + 1;
    [self.stateLock unlock];
    NSString *detectedKey = @"other";
    BOOL detectedCellular = NO;
    PJDetectNetworkEnvironment(&detectedKey, &detectedCellular);
    [self.stateLock lock];
    self.activeNetworkKey = detectedKey;
    self.activeNetworkCellular = detectedCellular;
    [self.stateLock unlock];
}

- (void)setNetworkEnvironmentOverrideForTesting:(nullable NSString *)overrideKey {
    [self.stateLock lock];
    self.networkOverrideKey = [overrideKey copy];
    [self.stateLock unlock];
}

#pragma mark - Persistence

- (void)loadPersistedState {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [self.stateLock lock];

    // Load disabled providers
    NSArray *disabled = [defaults arrayForKey:PocketJSourceDisabledProvidersKey];
    [self.disabledProviders removeAllObjects];
    for (id item in disabled) {
        if ([item isKindOfClass:NSString.class] && [item length]) {
            [self.disabledProviders addObject:item];
        }
    }

    // Load v2 health records bucketed by network environment
    [self.healthStore removeAllObjects];
    NSDictionary *storedHealth = [defaults dictionaryForKey:PocketJSourceHealthKey];
    if ([storedHealth isKindOfClass:NSDictionary.class]) {
        for (NSString *netKey in storedHealth) {
            NSDictionary *byEndpoint = storedHealth[netKey];
            if (![byEndpoint isKindOfClass:NSDictionary.class]) continue;
            NSMutableDictionary *netBucket = [NSMutableDictionary dictionary];
            for (NSString *identifier in byEndpoint) {
                NSDictionary *byBase = byEndpoint[identifier];
                if (![byBase isKindOfClass:NSDictionary.class]) continue;
                NSMutableDictionary *epBucket = [NSMutableDictionary dictionary];
                for (NSString *base in byBase) {
                    PJMutableSourceHealth *rec = [PJMutableSourceHealth fromDictionary:byBase[base]];
                    if (rec) epBucket[base] = rec;
                }
                if (epBucket.count) netBucket[identifier] = epBucket;
            }
            if (netBucket.count) self.healthStore[netKey] = netBucket;
        }
    }

    // Load legacy ranking only as a non-blocking hint if still fresh.
    NSDictionary *storedRank = [defaults dictionaryForKey:PocketJSourceRankKey];
    NSTimeInterval stamp = [defaults doubleForKey:PocketJSourceRankDateKey];
    BOOL fresh = stamp > 0 && [[NSDate date] timeIntervalSince1970] - stamp < PocketJSourceRankLifetime;
    self.legacyRanking = (fresh && [storedRank isKindOfClass:NSDictionary.class]) ? storedRank : @{};

    [self.stateLock unlock];
}

- (void)scheduleHealthSave {
    [self.stateLock lock];
    BOOL pending = self.healthSavePending;
    self.healthSavePending = YES;
    [self.stateLock unlock];
    if (pending) return;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        [self.stateLock lock];
        self.healthSavePending = NO;
        [self.stateLock unlock];
        [self savePersistedHealth];
    });
}

- (void)savePersistedHealth {
    [self.stateLock lock];
    NSMutableDictionary *serialized = [NSMutableDictionary dictionary];
    for (NSString *netKey in self.healthStore) {
        NSMutableDictionary *epOut = [NSMutableDictionary dictionary];
        NSDictionary *byEndpoint = self.healthStore[netKey];
        for (NSString *identifier in byEndpoint) {
            NSMutableDictionary *baseOut = [NSMutableDictionary dictionary];
            NSDictionary *byBase = byEndpoint[identifier];
            for (NSString *base in byBase) {
                PJMutableSourceHealth *rec = byBase[base];
                baseOut[base] = [rec toDictionary];
            }
            if (baseOut.count) epOut[identifier] = baseOut;
        }
        if (epOut.count) serialized[netKey] = epOut;
    }
    NSArray<NSString *> *disabled = self.disabledProviders.allObjects;

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:serialized forKey:PocketJSourceHealthKey];
    [defaults setObject:disabled forKey:PocketJSourceDisabledProvidersKey];
    [self.stateLock unlock];
}

- (void)resetHealthStateForTesting {
    [self.stateLock lock];
    [self.healthStore removeAllObjects];
    [self.disabledProviders removeAllObjects];
    self.legacyRanking = @{};
    self.networkOverrideKey = nil;
    [self.stateLock unlock];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults removeObjectForKey:PocketJSourceHealthKey];
    [defaults removeObjectForKey:PocketJSourceRankKey];
    [defaults removeObjectForKey:PocketJSourceRankDateKey];
    [defaults removeObjectForKey:PocketJSourceDisabledProvidersKey];
}

- (PJMutableSourceHealth *)mutableHealthForBase:(NSString *)base
                                     identifier:(NSString *)identifier
                                     networkKey:(NSString *)networkKey
                                         create:(BOOL)create {
    NSMutableDictionary *netBucket = self.healthStore[networkKey];
    if (!netBucket) {
        if (!create) return nil;
        netBucket = [NSMutableDictionary dictionary];
        self.healthStore[networkKey] = netBucket;
    }
    NSMutableDictionary *epBucket = netBucket[identifier];
    if (!epBucket) {
        if (!create) return nil;
        epBucket = [NSMutableDictionary dictionary];
        netBucket[identifier] = epBucket;
    }
    PJMutableSourceHealth *record = epBucket[base];
    if (!record && create) {
        record = [PJMutableSourceHealth new];
        record.identifier = identifier;
        record.baseURL = base;
        record.networkEnvironmentKey = networkKey;
        epBucket[base] = record;
    }
    return record;
}

#pragma mark - URL Security & Identification

+ (BOOL)isSignedTemporaryURL:(nullable NSURL *)url {
    if (!url) return NO;
    NSURLComponents *comp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSString *rawQuery = comp.percentEncodedQuery;
    if (!rawQuery.length) return NO;

    static NSSet<NSString *> *directSignatureKeys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        directSignatureKeys = [NSSet setWithArray:@[
            @"x-amz-signature",
            @"x-amz-credential",
            @"x-amz-security-token",
            @"x-amz-algorithm",
            @"x-oss-signature",
            @"x-goog-signature",
            @"q-signature",
            @"signature",
            @"sig",
            @"sign",
            @"key-pair-id",
            @"policy",
            @"auth_key",
            @"token",
            @"access_token",
        ]];
    });

    BOOL sawShortSig = NO;
    BOOL sawShortExpiry = NO;
    BOOL sawExpires = NO;
    NSArray<NSString *> *pairs = [rawQuery componentsSeparatedByString:@"&"];
    for (NSString *pair in pairs) {
        if (!pair.length) continue;
        NSRange eq = [pair rangeOfString:@"="];
        NSString *key = eq.location == NSNotFound ? pair : [pair substringToIndex:eq.location];
        NSString *lower = key.lowercaseString;
        if ([directSignatureKeys containsObject:lower]) return YES;
        if ([lower isEqualToString:@"s"]) sawShortSig = YES;
        if ([lower isEqualToString:@"e"]) sawShortExpiry = YES;
        if ([lower isEqualToString:@"expires"] || [lower isEqualToString:@"exp"] || [lower isEqualToString:@"se"]) {
            sawExpires = YES;
        }
    }
    // OpenBMCLAPI and similar signed redirects use ?s=<sig>&e=<exp>
    if (sawShortSig && sawShortExpiry) return YES;
    if (sawExpires && sawShortSig) return YES;
    return NO;
}

- (NSDictionary<NSString *, NSString *> *)sanitizedHeaders:(nullable NSDictionary<NSString *, NSString *> *)headers
                                                    forURL:(NSURL *)targetURL
                                               originalURL:(nullable NSURL *)originalURL {
    if (!headers.count || !targetURL) return headers ?: @{};
    NSString *targetHost = targetURL.host.lowercaseString ?: @"";
    BOOL targetIsMirror = [[self knownMirrorHosts] containsObject:targetHost];
    BOOL crossOrigin = (originalURL != nil) && !PJOriginsEqual(targetURL, originalURL);
    BOOL stripSensitive = targetIsMirror || crossOrigin;
    if (!stripSensitive) {
        // Also ensure unknown non-official hosts never receive sensitive credentials
        // when originalURL was not provided.
        if (!originalURL && ![self isOfficialHost:targetHost]) {
            stripSensitive = YES;
        }
    }
    if (!stripSensitive) return [headers copy];

    NSMutableDictionary<NSString *, NSString *> *filtered = [NSMutableDictionary dictionaryWithCapacity:headers.count];
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        if (!PJIsSensitiveHeaderName(key)) {
            filtered[key] = value;
        }
    }];
    return filtered;
}

- (BOOL)isOfficialHost:(NSString *)lowercaseHost {
    if (!lowercaseHost.length) return NO;
    for (PJSourceEndpoint *endpoint in self.endpoints) {
        NSString *primary = [NSURL URLWithString:endpoint.officialBase].host.lowercaseString;
        if ([primary isEqualToString:lowercaseHost]) return YES;
        for (NSString *extra in endpoint.additionalOfficialBases) {
            NSString *extraHost = [NSURL URLWithString:extra].host.lowercaseString;
            if ([extraHost isEqualToString:lowercaseHost]) return YES;
        }
    }
    return NO;
}

- (NSURLRequest *)sanitizedRedirectRequest:(NSURLRequest *)redirectRequest
                       fromOriginalRequest:(NSURLRequest *)originalRequest {
    if (!redirectRequest) return originalRequest;
    NSURL *targetURL = redirectRequest.URL;
    NSURL *originalURL = originalRequest.URL;
    if (!targetURL) return redirectRequest;

    BOOL sameOrigin = PJOriginsEqual(targetURL, originalURL);
    BOOL targetIsMirror = [[self knownMirrorHosts] containsObject:(targetURL.host.lowercaseString ?: @"")];
    if (sameOrigin && !targetIsMirror) return redirectRequest;

    NSMutableURLRequest *clean = [NSMutableURLRequest requestWithURL:targetURL
                                                         cachePolicy:redirectRequest.cachePolicy
                                                     timeoutInterval:redirectRequest.timeoutInterval];
    clean.HTTPMethod = redirectRequest.HTTPMethod ?: @"GET";
    if (redirectRequest.HTTPBody) {
        clean.HTTPBody = redirectRequest.HTTPBody;
    }
    NSDictionary<NSString *, NSString *> *safeHeaders =
        [self sanitizedHeaders:redirectRequest.allHTTPHeaderFields forURL:targetURL originalURL:originalURL];
    [safeHeaders enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        [clean setValue:value forHTTPHeaderField:key];
    }];
    return clean;
}

- (NSString *)identifierForURL:(nullable NSURL *)url {
    if (!url) return @"";
    NSURLComponents *comp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    NSString *scheme = comp.scheme.lowercaseString ?: @"";
    if (![scheme isEqualToString:@"https"] && ![scheme isEqualToString:@"http"]) return @"";
    NSString *host = comp.host.lowercaseString ?: @"";
    if (!host.length) return @"";
    NSString *encodedPath = comp.percentEncodedPath ?: @"";

    // Disambiguate shared Maven mirror host by exact namespace prefix so
    // Forge / NeoForge / Fabric / Libraries on BMCLAPI never collide (A12).
    if ([host isEqualToString:@"bmclapi2.bangbang93.com"] &&
        PJEncodedPathHasPrefix(encodedPath, @"/maven")) {
        if (PJEncodedPathHasPrefix(encodedPath, @"/maven/net/minecraftforge")) {
            return @"minecraft-forge";
        }
        if (PJEncodedPathHasPrefix(encodedPath, @"/maven/net/neoforged")) {
            return @"minecraft-neoforge";
        }
        if (PJEncodedPathHasPrefix(encodedPath, @"/maven/net/fabricmc")) {
            return @"minecraft-fabric-maven";
        }
        return @"minecraft-libraries";
    }

    // Specific longest-base-path match across both official and mirror bases.
    NSString *bestIdentifier = @"";
    NSInteger bestScore = -1;
    for (PJSourceEndpoint *endpoint in self.endpoints) {
        for (NSString *base in endpoint.allMatchableBases) {
            if (!PJURLMatchesBase(url, base, nil)) continue;
            if (endpoint.requiredPathPrefixes.count) {
                BOOL prefixMatched = NO;
                for (NSString *reqPrefix in endpoint.requiredPathPrefixes) {
                    if (PJEncodedPathHasPrefix(encodedPath, reqPrefix)) {
                        prefixMatched = YES;
                        break;
                    }
                }
                if (!prefixMatched) continue;
            }
            NSURLComponents *baseComp = [NSURLComponents componentsWithString:base];
            NSString *basePath = PJTrimTrailingSlashes(baseComp.percentEncodedPath ?: @"");
            NSInteger score = (NSInteger)basePath.length + (endpoint.requiredPathPrefixes.count ? 10 : 0);
            if (score > bestScore) {
                bestScore = score;
                bestIdentifier = endpoint.identifier;
            }
        }
    }
    return bestIdentifier;
}

#pragma mark - Health Recording & Scoring

- (nullable NSString *)matchedCanonicalBaseForURL:(NSURL *)url endpoint:(PJSourceEndpoint *)endpoint {
    for (NSString *base in endpoint.allBases) {
        if (PJURLMatchesBase(url, base, nil)) return base;
    }
    for (NSString *extra in endpoint.additionalOfficialBases) {
        if (PJURLMatchesBase(url, extra, nil)) return endpoint.officialBase;
    }
    return nil;
}

- (void)recordProbeOrTransferSuccessForBase:(NSString *)base
                                 identifier:(NSString *)identifier
                           firstByteLatency:(NSTimeInterval)latency
                   throughputBytesPerSecond:(double)bytesPerSecond
                                 httpStatus:(NSInteger)statusCode
                               hashVerified:(BOOL)hashVerified
                           fromRealTransfer:(BOOL)fromRealTransfer {
    if (!base.length || !identifier.length) return;
    [self refreshNetworkContextIfNeeded];
    PJSourceEndpoint *endpoint = [self endpointForIdentifier:identifier];

    [self.stateLock lock];
    NSString *netKey = self.networkOverrideKey.length ? self.networkOverrideKey : (self.activeNetworkKey ?: @"other");
    PJMutableSourceHealth *rec = [self mutableHealthForBase:base identifier:identifier networkKey:netKey create:YES];
    rec.hasMeasuredData = YES;
    rec.lastSuccessDate = [NSDate date];
    rec.lastHTTPStatus = statusCode;
    rec.lastErrorMessage = @"";
    rec.consecutiveFailures = 0;
    rec.cooldownUntil = nil;
    if (fromRealTransfer) {
        rec.fromRealTransfer = YES;
        rec.successCount += 1;
        if (hashVerified) rec.hashPassCount += 1;
    } else if (!rec.fromRealTransfer) {
        // Probe success populates initial availability if no real transfers yet.
        rec.successCount += 1;
    }

    if (latency > 0) {
        rec.firstByteLatency = rec.firstByteLatency > 0
            ? (rec.firstByteLatency * 0.4 + latency * 0.6)
            : latency;
    }
    // Never store fake file throughput for API/metadata endpoints.
    if (!endpoint.isAPIEndpoint && bytesPerSecond > 0) {
        if (fromRealTransfer || !rec.fromRealTransfer) {
            rec.effectiveThroughput = rec.effectiveThroughput > 0
                ? (rec.effectiveThroughput * 0.35 + bytesPerSecond * 0.65)
                : bytesPerSecond;
        }
    }
    [self.stateLock unlock];
    [self scheduleHealthSave];
}

- (void)recordProbeOrTransferFailureForBase:(NSString *)base
                                 identifier:(NSString *)identifier
                                 httpStatus:(NSInteger)statusCode
                                      error:(nullable NSError *)error
                               hashMismatch:(BOOL)hashMismatch
                           fromRealTransfer:(BOOL)fromRealTransfer {
    if (!base.length || !identifier.length) return;
    [self refreshNetworkContextIfNeeded];

    [self.stateLock lock];
    NSString *netKey = self.networkOverrideKey.length ? self.networkOverrideKey : (self.activeNetworkKey ?: @"other");
    PJMutableSourceHealth *rec = [self mutableHealthForBase:base identifier:identifier networkKey:netKey create:YES];
    rec.hasMeasuredData = YES;
    rec.lastFailureDate = [NSDate date];
    rec.lastHTTPStatus = statusCode;
    if (hashMismatch) {
        rec.lastErrorMessage = @"校验值不匹配";
    } else if (error.localizedDescription.length) {
        rec.lastErrorMessage = error.localizedDescription;
    } else if (statusCode > 0) {
        rec.lastErrorMessage = [NSString stringWithFormat:@"HTTP %ld", (long)statusCode];
    } else {
        rec.lastErrorMessage = @"请求失败";
    }

    if (fromRealTransfer) {
        rec.fromRealTransfer = YES;
    }

    // Per 6.5 & 7.4: HTTP 404 means this specific file is missing on that host;
    // do not trip whole-source cooldown over a single 404.
    if (statusCode == 404 && !hashMismatch) {
        [self.stateLock unlock];
        [self scheduleHealthSave];
        return;
    }

    rec.failureCount += 1;
    if (hashMismatch) {
        rec.hashFailCount += 1;
    }
    rec.consecutiveFailures += 1;

    if (statusCode == 429) {
        rec.cooldownUntil = [NSDate dateWithTimeIntervalSinceNow:PocketJSourceRateLimitCooldown];
    } else if (hashMismatch || rec.consecutiveFailures >= 2) {
        NSUInteger exp = rec.consecutiveFailures > 1 ? MIN(rec.consecutiveFailures - 2, (NSUInteger)4) : 0;
        NSTimeInterval cooldown = MIN(PocketJSourceMaxCooldown, PocketJSourceBaseCooldown * (double)(1U << exp));
        rec.cooldownUntil = [NSDate dateWithTimeIntervalSinceNow:cooldown];
    }
    [self.stateLock unlock];
    [self scheduleHealthSave];
}

- (void)recordTransferSuccessForURL:(NSURL *)url
                         identifier:(nullable NSString *)identifier
                   firstByteLatency:(NSTimeInterval)latency
           throughputBytesPerSecond:(double)bytesPerSecond
                         httpStatus:(NSInteger)statusCode
                       hashVerified:(BOOL)hashVerified {
    NSString *resolvedId = identifier.length ? identifier : [self identifierForURL:url];
    PJSourceEndpoint *endpoint = [self endpointForIdentifier:resolvedId];
    if (!endpoint) return;
    NSString *base = [self matchedCanonicalBaseForURL:url endpoint:endpoint];
    if (!base.length) return;
    [self recordProbeOrTransferSuccessForBase:base
                                   identifier:endpoint.identifier
                             firstByteLatency:latency
                     throughputBytesPerSecond:bytesPerSecond
                                   httpStatus:statusCode
                                 hashVerified:hashVerified
                             fromRealTransfer:YES];
}

- (void)recordTransferFailureForURL:(NSURL *)url
                         identifier:(nullable NSString *)identifier
                         httpStatus:(NSInteger)statusCode
                              error:(nullable NSError *)error
                       hashMismatch:(BOOL)hashMismatch {
    NSString *resolvedId = identifier.length ? identifier : [self identifierForURL:url];
    PJSourceEndpoint *endpoint = [self endpointForIdentifier:resolvedId];
    if (!endpoint) return;
    NSString *base = [self matchedCanonicalBaseForURL:url endpoint:endpoint];
    if (!base.length) return;
    [self recordProbeOrTransferFailureForBase:base
                                   identifier:endpoint.identifier
                                   httpStatus:statusCode
                                        error:error
                                 hashMismatch:hashMismatch
                             fromRealTransfer:YES];
}

- (nullable PJSourceHealthSnapshot *)healthSnapshotForBase:(NSString *)base
                                                identifier:(NSString *)identifier {
    if (!base.length || !identifier.length) return nil;
    [self.stateLock lock];
    NSString *netKey = self.networkOverrideKey.length ? self.networkOverrideKey : (self.activeNetworkKey ?: @"other");
    PJMutableSourceHealth *rec = [self mutableHealthForBase:base identifier:identifier networkKey:netKey create:NO];
    PJSourceHealthSnapshot *snap = rec ? [rec snapshot] : nil;
    [self.stateLock unlock];
    return snap;
}

/// Higher score = healthier / faster candidate.
/// Real transfer health strictly outweighs stale cached rankings.
- (double)healthScoreForBase:(NSString *)base
                    endpoint:(PJSourceEndpoint *)endpoint
                    snapshot:(nullable PJSourceHealthSnapshot *)snap
                  isOfficial:(BOOL)isOfficial {
    if (!snap || !snap.hasMeasuredData || (!snap.successCount && !snap.failureCount)) {
        // Without real or measured data, prefer the reliable official baseline
        // instead of blindly pushing mirrors ahead on cold start (7.1 / 7.4).
        NSArray<NSString *> *legacyOrder = self.legacyRanking[endpoint.identifier];
        if (legacyOrder.count) {
            NSUInteger idx = [legacyOrder indexOfObject:base];
            if (idx != NSNotFound) {
                return 10.0 - (double)idx * 0.5 + (isOfficial ? 0.1 : 0.0);
            }
        }
        return isOfficial ? 12.0 : 8.0;
    }

    double score = 50.0;
    if (snap.fromRealTransfer) score += 20.0;

    if (snap.isCoolingDown) {
        score -= 1000.0;
    }
    if (snap.consecutiveFailures > 0) {
        score -= (double)snap.consecutiveFailures * 120.0;
    }
    if (snap.hashFailCount > 0) {
        double passRate = snap.hashPassRate >= 0 ? snap.hashPassRate : 0.0;
        score -= (1.0 - passRate) * 400.0 + (double)snap.hashFailCount * 60.0;
    }
    if (snap.availabilityRate >= 0) {
        score += (snap.availabilityRate - 0.5) * 80.0;
    }

    if (endpoint.isAPIEndpoint) {
        if (snap.firstByteLatency > 0) {
            score += MAX(0.0, 40.0 - snap.firstByteLatency * 10.0);
        }
    } else {
        if (snap.effectiveThroughput > 0) {
            double mbps = snap.effectiveThroughput / 1048576.0;
            score += MIN(50.0, mbps * 6.0);
        }
        if (snap.firstByteLatency > 0) {
            score += MAX(0.0, 20.0 - snap.firstByteLatency * 5.0);
        }
    }
    return score;
}

#pragma mark - Candidate Selection & URL Rewriting

- (NSArray<NSString *> *)candidateBasesFor:(NSString *)identifier {
    PJSourceEndpoint *endpoint = [self endpointForIdentifier:identifier];
    if (!endpoint) return @[];
    [self refreshNetworkContextIfNeeded];

    PJSourceMode currentMode = self.mode;

    // Strict official-only mode (legacy "official"): NEVER route to mirrors.
    if (currentMode == PJSourceModeOfficial) {
        return @[endpoint.officialBase];
    }

    [self.stateLock lock];
    NSSet<NSString *> *disabled = [self.disabledProviders copy];
    NSString *netKey = self.networkOverrideKey.length ? self.networkOverrideKey : (self.activeNetworkKey ?: @"other");
    NSMutableDictionary<NSString *, PJSourceHealthSnapshot *> *snapshots = [NSMutableDictionary dictionary];
    for (NSString *base in endpoint.allBases) {
        PJMutableSourceHealth *rec = [self mutableHealthForBase:base identifier:identifier networkKey:netKey create:NO];
        if (rec) snapshots[base] = [rec snapshot];
    }
    [self.stateLock unlock];

    BOOL officialDisabled = [disabled containsObject:endpoint.providerKey];
    NSMutableArray<NSString *> *enabledMirrors = [NSMutableArray array];
    for (NSString *mirror in endpoint.mirrorBases) {
        NSString *pKey = PJProviderKeyForBaseURL(mirror, endpoint.providerKey);
        if (![disabled containsObject:pKey]) {
            [enabledMirrors addObject:mirror];
        }
    }

    // Sort mirrors by health score descending.
    [enabledMirrors sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        double sa = [self healthScoreForBase:a endpoint:endpoint snapshot:snapshots[a] isOfficial:NO];
        double sb = [self healthScoreForBase:b endpoint:endpoint snapshot:snapshots[b] isOfficial:NO];
        if (sa > sb) return NSOrderedAscending;
        if (sa < sb) return NSOrderedDescending;
        return NSOrderedSame;
    }];

    PJSourceHealthSnapshot *officialSnap = snapshots[endpoint.officialBase];
    BOOL officialCooling = officialSnap.isCoolingDown;

    if (currentMode == PJSourceModeOfficialPreferred) {
        NSMutableArray<NSString *> *result = [NSMutableArray array];
        if (!officialDisabled && !officialCooling) {
            [result addObject:endpoint.officialBase];
            [result addObjectsFromArray:enabledMirrors];
        } else {
            // Official is cooling down or temporarily disabled: try healthy mirrors first,
            // keeping official as final fallback if not disabled.
            NSMutableArray<NSString *> *healthyMirrors = [NSMutableArray array];
            NSMutableArray<NSString *> *coolingMirrors = [NSMutableArray array];
            for (NSString *m in enabledMirrors) {
                if (snapshots[m].isCoolingDown) {
                    [coolingMirrors addObject:m];
                } else {
                    [healthyMirrors addObject:m];
                }
            }
            [result addObjectsFromArray:healthyMirrors];
            if (!officialDisabled) [result addObject:endpoint.officialBase];
            [result addObjectsFromArray:coolingMirrors];
        }
        if (!result.count) [result addObject:endpoint.officialBase];
        return result;
    }

    if (currentMode == PJSourceModeMirror) {
        NSMutableArray<NSString *> *healthyMirrors = [NSMutableArray array];
        NSMutableArray<NSString *> *coolingMirrors = [NSMutableArray array];
        for (NSString *m in enabledMirrors) {
            if (snapshots[m].isCoolingDown) {
                [coolingMirrors addObject:m];
            } else {
                [healthyMirrors addObject:m];
            }
        }
        NSMutableArray<NSString *> *result = [NSMutableArray array];
        [result addObjectsFromArray:healthyMirrors];
        if (!officialDisabled) [result addObject:endpoint.officialBase];
        [result addObjectsFromArray:coolingMirrors];
        if (!result.count) [result addObject:endpoint.officialBase];
        return result;
    }

    // PJSourceModeAutomatic: rank all enabled candidates by live health score,
    // never discarding fallback hosts even when cooled down (they move to the end).
    NSMutableArray<NSString *> *pool = [NSMutableArray array];
    if (!officialDisabled) [pool addObject:endpoint.officialBase];
    [pool addObjectsFromArray:enabledMirrors];
    if (!pool.count) [pool addObject:endpoint.officialBase];

    [pool sortUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        BOOL aOff = [a isEqualToString:endpoint.officialBase];
        BOOL bOff = [b isEqualToString:endpoint.officialBase];
        double sa = [self healthScoreForBase:a endpoint:endpoint snapshot:snapshots[a] isOfficial:aOff];
        double sb = [self healthScoreForBase:b endpoint:endpoint snapshot:snapshots[b] isOfficial:bOff];
        if (sa > sb) return NSOrderedAscending;
        if (sa < sb) return NSOrderedDescending;
        if (aOff != bOff) return aOff ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    return pool;
}

- (nullable NSURL *)urlFor:(NSString *)identifier path:(NSString *)path {
    if (!path.length) return nil;
    NSString *clean = path;
    while ([clean hasPrefix:@"/"]) clean = [clean substringFromIndex:1];
    for (NSString *base in [self candidateBasesFor:identifier]) {
        NSString *joined = [NSString stringWithFormat:@"%@/%@", base, clean];
        NSURL *url = [NSURL URLWithString:joined];
        if (url) return url;
    }
    return nil;
}

- (NSArray<NSURL *> *)candidateURLsForURL:(nullable NSURL *)url identifier:(nullable NSString *)identifier {
    if (!url) return @[];
    // Signed temporary URLs (S3/OSS/OpenBMCLAPI/CloudFront) must never be rewritten.
    if ([PocketJSourceRegistry isSignedTemporaryURL:url]) return @[url];

    NSString *resolvedId = identifier.length ? identifier : [self identifierForURL:url];
    if (!resolvedId.length) return @[url];
    PJSourceEndpoint *endpoint = [self endpointForIdentifier:resolvedId];
    if (!endpoint) return @[url];

    NSURLComponents *srcComp = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    if (!srcComp) return @[url];

    // Match BOTH host and path prefix against the endpoint's declared bases
    // (never match path prefix alone against a foreign domain).
    NSString *matchedBase = nil;
    NSString *relativeEncodedPath = nil;
    NSInteger bestMatchLen = -1;
    for (NSString *base in endpoint.allMatchableBases) {
        NSString *candidateRelative = nil;
        if (!PJURLMatchesBase(url, base, &candidateRelative)) continue;
        NSURLComponents *baseComp = [NSURLComponents componentsWithString:base];
        NSInteger basePathLen = (NSInteger)PJTrimTrailingSlashes(baseComp.percentEncodedPath ?: @"").length;
        if (basePathLen > bestMatchLen) {
            bestMatchLen = basePathLen;
            matchedBase = base;
            relativeEncodedPath = candidateRelative;
        }
    }
    if (!matchedBase) return @[url];

    if (endpoint.requiredPathPrefixes.count) {
        NSString *srcEncodedPath = srcComp.percentEncodedPath ?: @"";
        BOOL ok = NO;
        for (NSString *reqPrefix in endpoint.requiredPathPrefixes) {
            if (PJEncodedPathHasPrefix(srcEncodedPath, reqPrefix)) {
                ok = YES;
                break;
            }
        }
        if (!ok) return @[url];
    }

    NSMutableArray<NSURL *> *candidates = [NSMutableArray array];
    for (NSString *base in [self candidateBasesFor:resolvedId]) {
        // When the caller originally passed an additional official base (e.g.
        // mediafilez.forgecdn.net or launcher.mojang.com) and this slot is the
        // primary official base, keep the caller's exact official URL first.
        if ([base isEqualToString:endpoint.officialBase] &&
            [endpoint.additionalOfficialBases containsObject:matchedBase]) {
            if (![candidates containsObject:url]) [candidates addObject:url];
            continue;
        }
        NSURL *rewritten = PJBuildCandidateURL(base, relativeEncodedPath ?: @"", srcComp);
        if (rewritten && ![candidates containsObject:rewritten]) {
            [candidates addObject:rewritten];
        }
    }
    // Public file URLs supplied by the API only. Keep signed links intact,
    // and never manufacture links from a restricted project's file ID.
    if ([resolvedId isEqual:@"curseforge-cdn"] && [relativeEncodedPath hasPrefix:@"files/"] &&
        !srcComp.query.length && !srcComp.user && !srcComp.password && [srcComp.scheme isEqual:@"https"]) {
        for (NSString *base in [@[endpoint.officialBase] arrayByAddingObjectsFromArray:endpoint.additionalOfficialBases]) {
            NSURL *alternate = PJBuildCandidateURL(base, relativeEncodedPath, srcComp);
            if (alternate && ![candidates containsObject:alternate]) [candidates addObject:alternate];
        }
    }
    if (!candidates.count) return @[url];
    return candidates;
}

- (NSArray<NSURLRequest *> *)candidateRequestsForRequest:(NSURLRequest *)request
                                              identifier:(nullable NSString *)identifier {
    if (!request || !request.URL) return @[];
    NSURL *originalURL = request.URL;
    NSArray<NSURL *> *candidateURLs = [self candidateURLsForURL:originalURL identifier:identifier];
    if (!candidateURLs.count) return @[request];

    BOOL idempotent = PJIsIdempotentHTTPMethod(request.HTTPMethod);
    NSDictionary<NSString *, NSString *> *origHeaders = request.allHTTPHeaderFields ?: @{};
    BOOL hasAuthCredentials = NO;
    for (NSString *key in origHeaders) {
        NSString *lower = key.lowercaseString;
        if ([lower isEqualToString:@"authorization"] || [lower isEqualToString:@"cookie"]) {
            hasAuthCredentials = YES;
            break;
        }
    }

    NSMutableArray<NSURLRequest *> *result = [NSMutableArray array];
    for (NSURL *candidateURL in candidateURLs) {
        BOOL sameOrigin = PJOriginsEqual(candidateURL, originalURL);
        // Never replay authenticated non-idempotent requests to another origin.
        if (!idempotent && hasAuthCredentials && !sameOrigin) continue;

        NSMutableURLRequest *clean = [NSMutableURLRequest requestWithURL:candidateURL
                                                             cachePolicy:request.cachePolicy
                                                         timeoutInterval:request.timeoutInterval];
        // Preserve HTTPMethod and HTTPBody / HTTPBodyStream verbatim (never turn POST into GET).
        clean.HTTPMethod = request.HTTPMethod ?: @"GET";
        if (request.HTTPBody) {
            clean.HTTPBody = request.HTTPBody;
        } else if (request.HTTPBodyStream && sameOrigin) {
            clean.HTTPBodyStream = request.HTTPBodyStream;
        }
        NSDictionary<NSString *, NSString *> *safeHeaders =
            [self sanitizedHeaders:origHeaders forURL:candidateURL originalURL:originalURL];
        [safeHeaders enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
            [clean setValue:value forHTTPHeaderField:key];
        }];
        [result addObject:clean];
    }
    if (!result.count) return @[request];
    return result;
}

#pragma mark - Provider Controls & Overviews

- (void)setProviderKey:(NSString *)providerKey disabled:(BOOL)disabled {
    if (!providerKey.length) return;
    [self.stateLock lock];
    if (disabled) {
        [self.disabledProviders addObject:providerKey];
    } else {
        [self.disabledProviders removeObject:providerKey];
    }
    [self.stateLock unlock];
    [self savePersistedHealth];
}

- (BOOL)isProviderDisabled:(NSString *)providerKey {
    if (!providerKey.length) return NO;
    [self.stateLock lock];
    BOOL flag = [self.disabledProviders containsObject:providerKey];
    [self.stateLock unlock];
    return flag;
}

+ (NSArray<NSDictionary<NSString *, id> *> *)providerDefinitions {
    static NSArray<NSDictionary<NSString *, id> *> *defs;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        defs = @[
            @{@"key": @"minecraft",  @"name": @"Minecraft",        @"symbol": @"cube.box",                 @"mirror": @NO},
            @{@"key": @"bmclapi",    @"name": @"BMCLAPI",          @"symbol": @"bolt.horizontal.circle",   @"mirror": @YES},
            @{@"key": @"curseforge", @"name": @"CurseForge",       @"symbol": @"flame",                    @"mirror": @NO},
            @{@"key": @"modrinth",   @"name": @"Modrinth",         @"symbol": @"puzzlepiece.extension",    @"mirror": @NO},
            @{@"key": @"mcim",       @"name": @"MCIM",             @"symbol": @"arrow.triangle.2.circlepath.circle", @"mirror": @YES},
            @{@"key": @"fabric",     @"name": @"Fabric",           @"symbol": @"square.stack.3d.up",       @"mirror": @NO},
            @{@"key": @"forge",      @"name": @"Forge / NeoForge", @"symbol": @"hammer",                   @"mirror": @NO},
            @{@"key": @"quilt",      @"name": @"Quilt",            @"symbol": @"square.grid.2x2",          @"mirror": @NO},
        ];
    });
    return defs;
}

/// Collect (endpoint, base) pairs belonging to a providerKey.
- (NSArray<NSDictionary *> *)targetsForProviderKey:(NSString *)providerKey {
    NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
    for (PJSourceEndpoint *endpoint in self.endpoints) {
        for (NSString *base in endpoint.allBases) {
            NSString *owner = PJProviderKeyForBaseURL(base, endpoint.providerKey);
            if ([owner isEqualToString:providerKey]) {
                [targets addObject:@{@"endpoint": endpoint, @"base": base}];
            }
        }
    }
    return targets;
}

- (NSArray<PJSourceProviderOverview *> *)providerOverviews {
    NSMutableArray<PJSourceProviderOverview *> *list = [NSMutableArray array];
    for (NSDictionary *def in [PocketJSourceRegistry providerDefinitions]) {
        PJSourceProviderOverview *overview = [self providerOverviewForKey:def[@"key"]];
        if (overview) [list addObject:overview];
    }
    return list;
}

- (nullable PJSourceProviderOverview *)providerOverviewForKey:(NSString *)providerKey {
    NSDictionary *def = nil;
    for (NSDictionary *item in [PocketJSourceRegistry providerDefinitions]) {
        if ([item[@"key"] isEqualToString:providerKey]) {
            def = item;
            break;
        }
    }
    if (!def) return nil;

    NSArray<NSDictionary *> *targets = [self targetsForProviderKey:providerKey];
    [self.stateLock lock];
    BOOL disabled = [self.disabledProviders containsObject:providerKey];
    BOOL isProbingProvider = [self.probingProviders containsObject:providerKey];
    NSString *netKey = self.networkOverrideKey.length ? self.networkOverrideKey : (self.activeNetworkKey ?: @"other");

    NSMutableArray<NSString *> *resourceNames = [NSMutableArray array];
    NSMutableArray<PJSourceHealthSnapshot *> *snapshots = [NSMutableArray array];
    BOOL anyMeasured = NO;
    BOOL anyAvailable = NO;
    BOOL allCooling = targets.count > 0;
    BOOL anyCooling = NO;
    BOOL allAPIOnly = YES;
    NSDate *latestSuccess = nil;
    NSDate *latestCooldown = nil;
    NSTimeInterval latencySum = 0;
    NSUInteger latencyCount = 0;
    double bestThroughput = 0;
    NSUInteger totalSuccess = 0;
    NSUInteger totalFailure = 0;
    NSUInteger totalHashPass = 0;
    NSUInteger totalHashFail = 0;
    NSString *latestError = @"";
    NSDate *latestErrorDate = nil;

    for (NSDictionary *target in targets) {
        PJSourceEndpoint *endpoint = target[@"endpoint"];
        NSString *base = target[@"base"];
        if (![resourceNames containsObject:endpoint.displayName]) {
            [resourceNames addObject:endpoint.displayName];
        }
        if (!endpoint.isAPIEndpoint && endpoint.probePath.length > 0) {
            allAPIOnly = NO;
        }
        PJMutableSourceHealth *rec = [self mutableHealthForBase:base identifier:endpoint.identifier networkKey:netKey create:NO];
        PJSourceHealthSnapshot *snap = rec ? [rec snapshot] : nil;
        if (!snap) {
            PJMutableSourceHealth *empty = [PJMutableSourceHealth new];
            empty.identifier = endpoint.identifier;
            empty.baseURL = base;
            empty.networkEnvironmentKey = netKey;
            snap = [empty snapshot];
        }
        [snapshots addObject:snap];

        if (snap.hasMeasuredData) {
            anyMeasured = YES;
            if (snap.lastSuccessDate && (!latestSuccess || [snap.lastSuccessDate compare:latestSuccess] == NSOrderedDescending)) {
                latestSuccess = snap.lastSuccessDate;
            }
            if (snap.firstByteLatency > 0 && snap.consecutiveFailures == 0) {
                latencySum += snap.firstByteLatency;
                latencyCount += 1;
                anyAvailable = YES;
            }
            if (!endpoint.isAPIEndpoint && snap.effectiveThroughput > bestThroughput && snap.consecutiveFailures == 0) {
                bestThroughput = snap.effectiveThroughput;
            }
            totalSuccess += snap.successCount;
            totalFailure += snap.failureCount;
            totalHashPass += snap.hashPassCount;
            totalHashFail += snap.hashFailCount;
            if (snap.isCoolingDown) {
                anyCooling = YES;
                if (!latestCooldown || [snap.cooldownUntil compare:latestCooldown] == NSOrderedDescending) {
                    latestCooldown = snap.cooldownUntil;
                }
            } else {
                allCooling = NO;
            }
            if (snap.lastErrorMessage.length) {
                if (!latestErrorDate || (snap.lastFailureDate && [snap.lastFailureDate compare:latestErrorDate] == NSOrderedDescending)) {
                    latestErrorDate = snap.lastFailureDate;
                    latestError = snap.lastErrorMessage;
                }
            }
        } else {
            allCooling = NO;
        }
    }
    [self.stateLock unlock];

    PJSourceProviderOverview *overview = [PJSourceProviderOverview new];
    overview.providerKey = providerKey;
    overview.displayName = def[@"name"];
    overview.symbolName = def[@"symbol"];
    overview.isMirrorProvider = [def[@"mirror"] boolValue];
    overview.disabled = disabled;
    overview.probing = isProbingProvider;
    overview.hasMeasuredData = anyMeasured;
    overview.isAvailable = anyAvailable;
    overview.isCoolingDown = anyCooling && (allCooling || !anyAvailable);
    overview.apiOnly = allAPIOnly;
    overview.lastSuccessDate = latestSuccess;
    overview.cooldownUntil = latestCooldown;
    overview.latency = latencyCount > 0 ? (latencySum / (double)latencyCount) : 0;
    overview.throughputBytesPerSecond = allAPIOnly ? 0 : bestThroughput;
    overview.availabilityRate = (totalSuccess + totalFailure) > 0
        ? ((double)totalSuccess / (double)(totalSuccess + totalFailure)) : -1.0;
    overview.hashPassRate = (totalHashPass + totalHashFail) > 0
        ? ((double)totalHashPass / (double)(totalHashPass + totalHashFail)) : -1.0;
    overview.lastErrorMessage = latestError;
    overview.supportedResourceNames = resourceNames;
    overview.endpointSnapshots = snapshots;
    return overview;
}

#pragma mark - On-Demand Probing & Cancellation

- (void)warmUpIfNeeded {
    // 13.2: Never launch an automatic full-scale speed test on app launch.
    // init loaded the cache. Do not overwrite newer, not-yet-flushed results.
    [self refreshNetworkContextIfNeeded];
}

- (NSUInteger)estimatedProbeBytesForProviderKey:(nullable NSString *)providerKey {
    NSArray<NSDictionary *> *targets = nil;
    if (providerKey.length) {
        targets = [self targetsForProviderKey:providerKey];
    } else {
        NSMutableArray *all = [NSMutableArray array];
        for (PJSourceEndpoint *ep in self.endpoints) {
            for (NSString *base in ep.allBases) {
                [all addObject:@{@"endpoint": ep, @"base": base}];
            }
        }
        targets = all;
    }
    NSUInteger bytes = 0;
    for (NSDictionary *t in targets) {
        PJSourceEndpoint *ep = t[@"endpoint"];
        if (!ep.probePath.length) continue;
        bytes += ep.isAPIEndpoint ? PocketJSourceAPIProbeByteLimit : PocketJSourceFileProbeByteLimit;
    }
    return bytes;
}

- (void)cancelProbing {
    [self.stateLock lock];
    self.probeGeneration += 1;
    NSArray<PJProbe *> *running = self.activeProbes.allObjects;
    [self.activeProbes removeAllObjects];
    [self.probingProviders removeAllObjects];
    self.probing = NO;
    [self.stateLock unlock];

    for (PJProbe *probe in running) {
        [probe cancel];
    }
}

- (void)probeWithCompletion:(nullable void (^)(void))completion {
    [self probeAllWithProgress:nil completion:completion];
}

- (void)probeAllWithProgress:(nullable void (^)(NSString *providerKey))progress
                  completion:(nullable void (^)(void))completion {
    NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
    for (PJSourceEndpoint *endpoint in self.endpoints) {
        if (!endpoint.probePath.length) continue;
        for (NSString *base in endpoint.allBases) {
            [targets addObject:@{@"endpoint": endpoint, @"base": base}];
        }
    }
    [self runProbeTargets:targets progress:progress completion:completion];
}

- (void)probeProviderWithKey:(NSString *)providerKey
                    progress:(nullable void (^)(NSString *providerKey))progress
                  completion:(nullable void (^)(void))completion {
    NSMutableArray<NSDictionary *> *targets = [NSMutableArray array];
    for (NSDictionary *item in [self targetsForProviderKey:providerKey]) {
        PJSourceEndpoint *ep = item[@"endpoint"];
        if (!ep.probePath.length) continue;
        [targets addObject:item];
    }
    [self runProbeTargets:targets progress:progress completion:completion];
}

- (void)runProbeTargets:(NSArray<NSDictionary *> *)targets
               progress:(nullable void (^)(NSString *providerKey))progress
             completion:(nullable void (^)(void))completion {
    [self refreshNetworkContextIfNeeded];

    [self.stateLock lock];
    if (self.probing) {
        [self.stateLock unlock];
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    if (!targets.count) {
        [self.stateLock unlock];
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    self.probing = YES;
    self.probeGeneration += 1;
    NSUInteger generation = self.probeGeneration;
    NSMutableDictionary<NSString *, NSNumber *> *remainingByProvider = [NSMutableDictionary dictionary];
    for (NSDictionary *t in targets) {
        PJSourceEndpoint *ep = t[@"endpoint"];
        NSString *pKey = PJProviderKeyForBaseURL(t[@"base"], ep.providerKey);
        [self.probingProviders addObject:pKey];
        remainingByProvider[pKey] = @([remainingByProvider[pKey] unsignedIntegerValue] + 1);
    }
    [self.stateLock unlock];

    // Notify initial probing state per provider without clearing history.
    if (progress) {
        NSArray<NSString *> *keys = remainingByProvider.allKeys;
        dispatch_async(dispatch_get_main_queue(), ^{
            for (NSString *k in keys) progress(k);
        });
    }

    dispatch_queue_t workerQueue = dispatch_get_global_queue(QOS_CLASS_UTILITY, 0);
    dispatch_semaphore_t limiter = dispatch_semaphore_create((long)PocketJSourceProbeMaxConcurrency);
    dispatch_group_t group = dispatch_group_create();
    NSLock *counterLock = [NSLock new];

    dispatch_async(workerQueue, ^{
        for (NSDictionary *target in targets) {
            [self.stateLock lock];
            BOOL stale = (self.probeGeneration != generation);
            [self.stateLock unlock];
            if (stale) break;

            dispatch_semaphore_wait(limiter, DISPATCH_TIME_FOREVER);

            [self.stateLock lock];
            stale = (self.probeGeneration != generation);
            [self.stateLock unlock];
            if (stale) {
                dispatch_semaphore_signal(limiter);
                break;
            }

            PJSourceEndpoint *endpoint = target[@"endpoint"];
            NSString *base = target[@"base"];
            NSString *providerKey = PJProviderKeyForBaseURL(base, endpoint.providerKey);

            dispatch_group_enter(group);
            [self probeEndpoint:endpoint
                           base:base
                     generation:generation
                     completion:^(double latency, double bytesPerSecond, NSInteger statusCode, NSError *error, BOOL cancelled) {
                dispatch_semaphore_signal(limiter);

                [self.stateLock lock];
                BOOL activeGen = (self.probeGeneration == generation);
                [self.stateLock unlock];

                if (activeGen && !cancelled) {
                    if (error == nil && latency > 0) {
                        [self recordProbeOrTransferSuccessForBase:base
                                                       identifier:endpoint.identifier
                                                 firstByteLatency:latency
                                         throughputBytesPerSecond:bytesPerSecond
                                                       httpStatus:statusCode
                                                     hashVerified:NO
                                                 fromRealTransfer:NO];
                    } else {
                        [self recordProbeOrTransferFailureForBase:base
                                                       identifier:endpoint.identifier
                                                       httpStatus:statusCode
                                                            error:error
                                                     hashMismatch:NO
                                                 fromRealTransfer:NO];
                    }

                    [counterLock lock];
                    NSUInteger rem = [remainingByProvider[providerKey] unsignedIntegerValue];
                    if (rem > 0) rem -= 1;
                    remainingByProvider[providerKey] = @(rem);
                    [counterLock unlock];

                    if (rem == 0) {
                        [self.stateLock lock];
                        [self.probingProviders removeObject:providerKey];
                        [self.stateLock unlock];
                    }

                    if (progress) {
                        dispatch_async(dispatch_get_main_queue(), ^{
                            progress(providerKey);
                        });
                    }
                }
                dispatch_group_leave(group);
            }];
        }

        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            [self.stateLock lock];
            BOOL activeGen = (self.probeGeneration == generation);
            if (activeGen) {
                [self.probingProviders removeAllObjects];
                self.probing = NO;
            }
            [self.stateLock unlock];
            if (completion) completion();
        });
    });
}

- (void)probeEndpoint:(PJSourceEndpoint *)endpoint
                 base:(NSString *)base
           generation:(NSUInteger)generation
           completion:(void (^)(double latency, double bytesPerSecond, NSInteger statusCode, NSError * _Nullable error, BOOL cancelled))completion {
    NSString *cleanPath = endpoint.probePath;
    while ([cleanPath hasPrefix:@"/"]) cleanPath = [cleanPath substringFromIndex:1];
    NSString *joined = [NSString stringWithFormat:@"%@/%@", base, cleanPath];
    NSURL *url = [NSURL URLWithString:joined];
    if (!url) {
        completion(0, 0, 0, [NSError errorWithDomain:@"PocketJ.Source" code:400 userInfo:@{NSLocalizedDescriptionKey: @"无效测速地址"}], NO);
        return;
    }

    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
                                                           cachePolicy:NSURLRequestReloadIgnoringLocalCacheData
                                                       timeoutInterval:PocketJSourceProbeTimeout];
    NSString *rangeHeader = endpoint.isAPIEndpoint ? @"bytes=0-4095" : @"bytes=0-65535";
    [request setValue:rangeHeader forHTTPHeaderField:@"Range"];
    [request setValue:@"PocketJLauncher/1.8" forHTTPHeaderField:@"User-Agent"];

    // Security rule (7.3): sanitize probe headers so API keys are ONLY sent to the official host.
    NSURL *officialURL = [NSURL URLWithString:endpoint.officialBase];
    NSDictionary<NSString *, NSString *> *safeHeaders =
        [self sanitizedHeaders:endpoint.probeHeaders forURL:url originalURL:officialURL];
    [safeHeaders enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:key];
    }];

    PJProbe *probe = [PJProbe new];
    probe.registry = self;
    probe.originalRequest = request;
    probe.isAPIEndpoint = endpoint.isAPIEndpoint;
    probe.maxBytes = endpoint.isAPIEndpoint ? PocketJSourceAPIProbeByteLimit : PocketJSourceFileProbeByteLimit;
    probe.start = [NSDate date].timeIntervalSince1970;

    NSURLSessionConfiguration *config = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    config.timeoutIntervalForRequest = PocketJSourceProbeTimeout;
    config.timeoutIntervalForResource = PocketJSourceProbeResourceTimeout;
    config.requestCachePolicy = NSURLRequestReloadIgnoringLocalCacheData;
    probe.session = [NSURLSession sessionWithConfiguration:config delegate:probe delegateQueue:nil];

    __weak typeof(self) weakSelf = self;
    __weak typeof(probe) weakProbe = probe;
    probe.completion = ^(double latency, double bytesPerSecond, NSInteger statusCode, NSError *error, BOOL cancelled) {
        typeof(self) strongSelf = weakSelf;
        typeof(probe) strongProbe = weakProbe;
        if (strongSelf && strongProbe) {
            [strongSelf.stateLock lock];
            [strongSelf.activeProbes removeObject:strongProbe];
            [strongSelf.stateLock unlock];
        }
        completion(latency, bytesPerSecond, statusCode, error, cancelled);
    };

    [self.stateLock lock];
    if (self.probeGeneration != generation) {
        [self.stateLock unlock];
        [probe.session invalidateAndCancel];
        completion(0, 0, 0, nil, YES);
        return;
    }
    [self.activeProbes addObject:probe];
    [self.stateLock unlock];

    // Watchdog guarantees trickling or stalled connections always terminate cleanly.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)((PocketJSourceProbeResourceTimeout + 1.5) * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        typeof(probe) strongProbe = weakProbe;
        if (!strongProbe) return;
        NSError *timeoutError = [NSError errorWithDomain:NSURLErrorDomain
                                                    code:NSURLErrorTimedOut
                                                userInfo:@{NSLocalizedDescriptionKey: @"测速超时"}];
        [strongProbe completeWithLatency:0 bytesPerSecond:0 statusCode:0 error:timeoutError cancelled:NO];
    });

    NSURLSessionDataTask *task = [probe.session dataTaskWithRequest:request];
    // Low priority so on-demand probes never starve active modpack downloads.
    task.priority = NSURLSessionTaskPriorityLow;
    probe.task = task;
    [task resume];
}

#pragma mark - Legacy Metric Accessors

- (double)measuredThroughputForBase:(NSString *)base identifier:(NSString *)identifier {
    PJSourceHealthSnapshot *snap = [self healthSnapshotForBase:base identifier:identifier];
    if (!snap || !snap.hasMeasuredData || snap.consecutiveFailures > 0) return 0;
    return snap.effectiveThroughput;
}

- (double)measuredLatencyForBase:(NSString *)base identifier:(NSString *)identifier {
    PJSourceHealthSnapshot *snap = [self healthSnapshotForBase:base identifier:identifier];
    if (!snap || !snap.hasMeasuredData || snap.consecutiveFailures > 0) return 0;
    return snap.firstByteLatency;
}

- (BOOL)didRespondForBase:(NSString *)base identifier:(NSString *)identifier {
    PJSourceHealthSnapshot *snap = [self healthSnapshotForBase:base identifier:identifier];
    if (!snap || !snap.hasMeasuredData) return NO;
    return snap.consecutiveFailures == 0 && snap.firstByteLatency > 0;
}

#pragma mark - Summary

- (NSString *)summary {
    switch (self.mode) {
        case PJSourceModeOfficial:
            return @"仅官方（严格）";
        case PJSourceModeOfficialPreferred:
            return @"官方优先";
        case PJSourceModeMirror:
            return @"镜像优先";
        case PJSourceModeAutomatic:
        default:
            break;
    }
    // Routing is per resource. A previous library host is not the current source.
    return @"自动选择";
}

@end
