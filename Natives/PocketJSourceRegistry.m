#include "PocketJEnvironment.h"
#import "PocketJPreferenceAccess.h"
#import "PocketJSourceRegistry.h"

#if __has_include("CurseForgeSecrets.local.h")
#import "CurseForgeSecrets.local.h"
#else
#import "CurseForgeSecrets.sample.h"
#endif

/// The upstream CurseForge API rejects anonymous requests, so the probe has to
/// carry the same key the rest of the launcher uses.
static NSDictionary<NSString *, NSString *> *PocketJCurseForgeProbeHeaders(void) {
    if (!POCKETJ_CURSEFORGE_API_KEY.length) return @{};
    return @{@"x-api-key": POCKETJ_CURSEFORGE_API_KEY};
}

static NSString *const PocketJSourceModeKey = @"network.source";
static NSString *const PocketJSourceRankKey = @"pocketj.source.rank";
static NSString *const PocketJSourceRankDateKey = @"pocketj.source.rankDate";
static const NSTimeInterval PocketJSourceRankLifetime = 6 * 60 * 60;
static const NSTimeInterval PocketJSourceProbeTimeout = 6.0;

/// One ranged probe.
///
/// A delegate is used instead of a completion handler because the time to the
/// first byte is the latency, and the completion handler only reports the end
/// of the transfer.
@interface PJProbe : NSObject <NSURLSessionDataDelegate>
@property(nonatomic, copy) void (^completion)(double latency, double bytesPerSecond);
@property(nonatomic, strong) NSMutableData *data;
@property(nonatomic) NSTimeInterval start;
@property(nonatomic) NSTimeInterval firstByte;
@property(nonatomic, strong) NSURLSession *session;
@end

@implementation PJProbe

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
didReceiveResponse:(NSURLResponse *)response
 completionHandler:(void (^)(NSURLSessionResponseDisposition))completionHandler {
    completionHandler(NSURLSessionResponseAllow);
}

- (void)URLSession:(NSURLSession *)session
          dataTask:(NSURLSessionDataTask *)dataTask
    didReceiveData:(NSData *)data {
    if (self.firstByte <= 0) {
        self.firstByte = [NSDate date].timeIntervalSince1970 - self.start;
    }
    [self.data appendData:data];
}

- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
didCompleteWithError:(NSError *)error {
    NSTimeInterval elapsed = MAX(0.01, [NSDate date].timeIntervalSince1970 - self.start);
    NSInteger status = [task.response isKindOfClass:NSHTTPURLResponse.class]
        ? [(NSHTTPURLResponse *)task.response statusCode] : 0;
    void (^done)(double, double) = self.completion;
    self.completion = nil;
    [session finishTasksAndInvalidate];
    if (error || self.data.length == 0 || (status != 200 && status != 206)) {
        if (done) done(0, 0);
        return;
    }
    if (done) done(self.firstByte, self.data.length / elapsed);
}

@end

@interface PJSourceEndpoint ()
- (instancetype)initWithIdentifier:(NSString *)identifier
                        displayName:(NSString *)displayName
                       officialBase:(NSString *)officialBase
                        mirrorBases:(NSArray<NSString *> *)mirrorBases
                          probePath:(NSString *)probePath
                       probeHeaders:(nullable NSDictionary<NSString *, NSString *> *)probeHeaders;
@end

@implementation PJSourceEndpoint

- (instancetype)initWithIdentifier:(NSString *)identifier
                        displayName:(NSString *)displayName
                       officialBase:(NSString *)officialBase
                        mirrorBases:(NSArray<NSString *> *)mirrorBases
                          probePath:(NSString *)probePath
                       probeHeaders:(NSDictionary<NSString *, NSString *> *)probeHeaders {
    if ((self = [super init])) {
        _identifier = [identifier copy];
        _displayName = [displayName copy];
        _officialBase = [officialBase copy];
        _mirrorBases = [mirrorBases copy];
        _probePath = [probePath copy];
        _probeHeaders = [probeHeaders copy] ?: @{};
    }
    return self;
}

- (NSArray<NSString *> *)allBases {
    NSMutableArray<NSString *> *bases = [NSMutableArray arrayWithObject:self.officialBase];
    [bases addObjectsFromArray:self.mirrorBases];
    return bases;
}

- (NSString *)description {
    return [NSString stringWithFormat:@"<PJSourceEndpoint %@ %@>", self.identifier, self.displayName];
}

@end

@interface PocketJSourceRegistry ()
/// identifier -> ordered base URLs measured fastest first.
@property(nonatomic, copy) NSDictionary<NSString *, NSArray<NSString *> *> *ranking;
/// identifier -> base -> bytes per second.
@property(nonatomic, copy) NSDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *throughput;
/// identifier -> base -> time to the first byte, in seconds.
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *latency;
/// Probes that are running, so their session is not deallocated.
@property(nonatomic, strong) NSMutableSet<PJProbe *> *probes;
@property(nonatomic) BOOL probing;
/// Guards the latency table, which the probe writes from its own threads.
@property(nonatomic, strong) NSRecursiveLock *stateLock;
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
        _ranking = @{};
        _throughput = @{};
        _latency = [NSMutableDictionary dictionary];
        _probes = [NSMutableSet set];
        _stateLock = [NSRecursiveLock new];
        [self loadCachedRanking];
    }
    return self;
}

#pragma mark - Built-in matrix

+ (NSArray<PJSourceEndpoint *> *)builtInEndpoints {
    static NSArray<PJSourceEndpoint *> *endpoints;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSString *bmcl = @"https://bmclapi2.bangbang93.com";
        NSString *mcim = @"https://mod.mcimirror.top";
        // Every base below was probed against the live service. BMCLAPI
        // answers with a redirect to its own CDN, which NSURLSession follows.
        endpoints = @[
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-meta"
                                             displayName:@"Minecraft 版本元数据"
                                            officialBase:@"https://piston-meta.mojang.com"
                                             mirrorBases:@[bmcl]
                                               probePath:@"mc/game/version_manifest_v2.json"
                                            probeHeaders:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-libraries"
                                             displayName:@"Minecraft 运行库"
                                            officialBase:@"https://libraries.minecraft.net"
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/maven"]]
                                               probePath:@"com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"
                                            probeHeaders:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-assets"
                                             displayName:@"Minecraft 资源文件"
                                            officialBase:@"https://resources.download.minecraft.net"
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/assets"]]
                                               probePath:@"b6/b62ca8ec10d07e6bf5ac8dae0c8c1d2e6a1e3356"
                                            probeHeaders:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-forge"
                                             displayName:@"Forge"
                                            officialBase:@"https://maven.minecraftforge.net"
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/maven"]]
                                               probePath:@"net/minecraftforge/forge/1.20.1-47.4.20/forge-1.20.1-47.4.20-universal.jar"
                                            probeHeaders:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-neoforge"
                                             displayName:@"NeoForge"
                                            officialBase:@"https://maven.neoforged.net/releases"
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/maven"]]
                                               probePath:@"net/neoforged/neoforge/maven-metadata.xml"
                                            probeHeaders:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-fabric-meta"
                                             displayName:@"Fabric 元数据"
                                            officialBase:@"https://meta.fabricmc.net"
                                             mirrorBases:@[]
                                               probePath:@"v2/versions"
                                            probeHeaders:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-fabric-maven"
                                             displayName:@"Fabric 运行库"
                                            officialBase:@"https://maven.fabricmc.net"
                                             mirrorBases:@[[bmcl stringByAppendingString:@"/maven"]]
                                               probePath:@"net/fabricmc/fabric-loader/0.16.9/fabric-loader-0.16.9.jar"
                                            probeHeaders:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"minecraft-quilt-meta"
                                             displayName:@"Quilt 元数据"
                                            officialBase:@"https://meta.quiltmc.org"
                                             mirrorBases:@[]
                                               probePath:@"v3/versions"
                                            probeHeaders:nil],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"curseforge"
                                             displayName:@"CurseForge"
                                            officialBase:@"https://api.curseforge.com"
                                             mirrorBases:@[[mcim stringByAppendingString:@"/curseforge"]]
                                               probePath:@"v1/mods/306612"
                                            probeHeaders:PocketJCurseForgeProbeHeaders()],
            [[PJSourceEndpoint alloc] initWithIdentifier:@"modrinth"
                                             displayName:@"Modrinth"
                                            officialBase:@"https://api.modrinth.com"
                                             mirrorBases:@[[mcim stringByAppendingString:@"/modrinth"]]
                                               probePath:@"v2/project/sodium"
                                            probeHeaders:nil],
        ];
    });
    return endpoints;
}

- (NSArray<PJSourceEndpoint *> *)endpoints {
    return [PocketJSourceRegistry builtInEndpoints];
}

#pragma mark - Mode

- (PJSourceMode)mode {
    NSString *value = [getPrefObject(PocketJSourceModeKey) isKindOfClass:NSString.class]
        ? getPrefObject(PocketJSourceModeKey) : nil;
    if ([value isEqualToString:@"official"]) return PJSourceModeOfficial;
    if ([value isEqualToString:@"mirror"]) return PJSourceModeMirror;
    return PJSourceModeAutomatic;
}

- (void)setMode:(PJSourceMode)mode {
    NSString *value = mode == PJSourceModeOfficial ? @"official"
        : mode == PJSourceModeMirror ? @"mirror" : @"automatic";
    setPrefObject(PocketJSourceModeKey, value);
    [self loadCachedRanking];
}

#pragma mark - Ranking cache

- (void)loadCachedRanking {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *stored = [defaults dictionaryForKey:PocketJSourceRankKey];
    NSTimeInterval stamp = [defaults doubleForKey:PocketJSourceRankDateKey];
    BOOL fresh = stamp > 0 && [[NSDate date] timeIntervalSince1970] - stamp < PocketJSourceRankLifetime;
    if (fresh && stored.count) {
        self.ranking = stored;
        return;
    }
    // A stale or missing ranking keeps the built-in order: upstream first,
    // then the mirrors in the order they are declared.
    NSMutableDictionary *fallback = [NSMutableDictionary dictionary];
    NSMutableDictionary *speed = [NSMutableDictionary dictionary];
    for (PJSourceEndpoint *endpoint in self.endpoints) {
        // Without a measurement the mirrors come first and the upstream host
        // is the last candidate. The upstream address is the slowest one
        // almost everywhere outside North America, and the probe replaces
        // this order as soon as it has an answer.
        NSMutableArray<NSString *> *order = [endpoint.mirrorBases mutableCopy];
        [order addObject:endpoint.officialBase];
        fallback[endpoint.identifier] = order;
        speed[endpoint.identifier] = @{};
    }
    self.ranking = fallback;
    self.throughput = speed;
}

/// Merge one measured source into the live result and cache it.
- (void)publishRankingForIdentifier:(NSString *)identifier
                            ordered:(NSArray<NSString *> *)ordered
                             speed:(NSDictionary<NSString *, NSNumber *> *)speed
                           latency:(NSDictionary<NSString *, NSNumber *> *)latency {
    NSMutableDictionary *liveRanking = [self.ranking mutableCopy];
    liveRanking[identifier] = ordered;
    self.ranking = liveRanking;
    NSMutableDictionary *liveSpeed = [self.throughput mutableCopy];
    liveSpeed[identifier] = speed;
    self.throughput = liveSpeed;
    [self.stateLock lock];
    NSMutableDictionary *liveLatency = [self.latency mutableCopy];
    liveLatency[identifier] = latency;
    [self.latency removeAllObjects];
    [self.latency addEntriesFromDictionary:liveLatency];
    [self.stateLock unlock];
    [self saveRanking];
}

- (void)saveRanking {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:self.ranking forKey:PocketJSourceRankKey];
    [defaults setDouble:[NSDate date].timeIntervalSince1970 forKey:PocketJSourceRankDateKey];
}

#pragma mark - Candidates

- (NSArray<NSString *> *)candidateBasesFor:(NSString *)identifier {
    PJSourceEndpoint *endpoint = nil;
    for (PJSourceEndpoint *candidate in self.endpoints) {
        if ([candidate.identifier isEqualToString:identifier]) {
            endpoint = candidate;
            break;
        }
    }
    if (!endpoint) return @[];

    NSArray<NSString *> *measured = self.ranking[identifier];
    NSMutableArray<NSString *> *ordered = [NSMutableArray array];
    if (self.mode == PJSourceModeOfficial) {
        [ordered addObject:endpoint.officialBase];
        return ordered;
    }

    if (self.mode == PJSourceModeMirror) {
        for (NSString *base in endpoint.mirrorBases) {
            if (measured.count && ![measured containsObject:base]) continue;
            [ordered addObject:base];
        }
        if (!ordered.count) [ordered addObject:endpoint.officialBase];
        return ordered;
    }

    // Automatic: keep the measured order, upstream included.
    if (measured.count) {
        for (NSString *base in measured) {
            if ([ordered containsObject:base]) continue;
            [ordered addObject:base];
        }
    }
    for (NSString *base in endpoint.allBases) {
        if (![ordered containsObject:base]) [ordered addObject:base];
    }
    return ordered;
}

- (NSURL *)urlFor:(NSString *)identifier path:(NSString *)path {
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

- (double)measuredThroughputForBase:(NSString *)base identifier:(NSString *)identifier {
    return [self.throughput[identifier][base] doubleValue];
}

- (double)measuredLatencyForBase:(NSString *)base identifier:(NSString *)identifier {
    [self.stateLock lock];
    double value = [self.latency[identifier][base] doubleValue];
    [self.stateLock unlock];
    return value;
}

- (BOOL)didRespondForBase:(NSString *)base identifier:(NSString *)identifier {
    [self.stateLock lock];
    BOOL answered = self.latency[identifier][base] != nil;
    [self.stateLock unlock];
    return answered;
}

- (NSString *)identifierForURL:(NSURL *)url {
    if (!url) return @"";
    NSString *host = url.host.lowercaseString ?: @"";
    if (!host.length) return @"";
    for (PJSourceEndpoint *endpoint in self.endpoints) {
        for (NSString *base in endpoint.allBases) {
            NSURL *baseURL = [NSURL URLWithString:base];
            if (!baseURL.host) continue;
            if ([baseURL.host.lowercaseString isEqualToString:host]) {
                return endpoint.identifier;
            }
        }
    }
    return @"";
}

- (NSArray<NSURL *> *)candidateURLsForURL:(NSURL *)url identifier:(NSString *)identifier {
    if (!url) return @[];
    if (!identifier.length) return @[url];
    PJSourceEndpoint *endpoint = nil;
    for (PJSourceEndpoint *candidate in self.endpoints) {
        if ([candidate.identifier isEqualToString:identifier]) {
            endpoint = candidate;
            break;
        }
    }
    if (!endpoint) return @[url];

    // The request has to belong to the logical source, otherwise a mirror
    // would be used for a file it does not host.
    NSString *path = url.path ?: @"";
    NSString *matchedBase = nil;
    for (NSString *base in endpoint.allBases) {
        NSString *basePath = [NSURL URLWithString:base].path ?: @"";
        if (basePath.length && [path hasPrefix:basePath]) {
            matchedBase = base;
            break;
        }
    }
    if (!matchedBase) {
        NSString *host = url.host ?: @"";
        for (NSString *base in endpoint.allBases) {
            if ([[NSURL URLWithString:base].host ?: @"" isEqualToString:host]) {
                matchedBase = base;
                break;
            }
        }
    }
    if (!matchedBase) return @[url];

    NSString *basePath = [NSURL URLWithString:matchedBase].path ?: @"";
    NSString *relative = path;
    if (basePath.length && [relative hasPrefix:basePath]) {
        relative = [relative substringFromIndex:basePath.length];
    }
    while ([relative hasPrefix:@"/"]) relative = [relative substringFromIndex:1];

    NSMutableArray<NSURL *> *candidates = [NSMutableArray array];
    for (NSString *base in [self candidateBasesFor:identifier]) {
        NSString *candidatePath = [NSURL URLWithString:base].path ?: @"";
        NSString *joined = relative.length
            ? [NSString stringWithFormat:@"%@/%@", base, relative]
            : base;
        NSURL *candidate = [NSURL URLWithString:joined];
        if (!candidate) continue;
        if ([candidates containsObject:candidate]) continue;
        [candidates addObject:candidate];
    }
    if (!candidates.count) return @[url];
    return candidates;
}

#pragma mark - Probing

- (void)warmUpIfNeeded {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSTimeInterval stamp = [defaults doubleForKey:PocketJSourceRankDateKey];
    if (stamp > 0 && [[NSDate date] timeIntervalSince1970] - stamp < PocketJSourceRankLifetime) return;
    if (self.probing) return;
    [self probeWithCompletion:nil];
}

- (void)probeWithCompletion:(void (^)(void))completion {
    if (self.probing) {
        if (completion) dispatch_async(dispatch_get_main_queue(), completion);
        return;
    }
    self.probing = YES;
    // One group per endpoint, one outer group for the whole run. A single
    // shared group would let the outer notification race the per-endpoint
    // ones and publish an empty ranking.
    dispatch_group_t outer = dispatch_group_create();
    NSMutableDictionary<NSString *, NSArray<NSString *> *> *ranking = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSDictionary<NSString *, NSNumber *> *> *speed = [NSMutableDictionary dictionary];
    NSMutableDictionary<NSString *, NSMutableDictionary<NSString *, NSNumber *> *> *latency =
        [NSMutableDictionary dictionary];

    for (PJSourceEndpoint *endpoint in self.endpoints) {
        dispatch_group_enter(outer);
        dispatch_group_t group = dispatch_group_create();
        NSMutableDictionary<NSString *, NSNumber *> *endpointSpeed = [NSMutableDictionary dictionary];
        NSMutableDictionary<NSString *, NSNumber *> *endpointLatency = [NSMutableDictionary dictionary];
        NSMutableArray<NSDictionary *> *results = [NSMutableArray array];
        NSLock *lock = [NSLock new];
        for (NSString *base in endpoint.allBases) {
            dispatch_group_enter(group);
            [self probeBase:base
                        path:endpoint.probePath
                     headers:endpoint.probeHeaders
                  completion:^(double firstByte, double bytesPerSecond) {
                [lock lock];
                [endpointLatency setObject:@(firstByte) forKey:base];
                if (bytesPerSecond > 0) {
                    [endpointSpeed setObject:@(bytesPerSecond) forKey:base];
                    [results addObject:@{@"base": base, @"score": @(bytesPerSecond)}];
                }
                [lock unlock];
                dispatch_group_leave(group);
            }];
        }
        dispatch_group_notify(group, dispatch_get_main_queue(), ^{
            [results sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
                return [b[@"score"] compare:a[@"score"]];
            }];
            NSMutableArray<NSString *> *ordered = [NSMutableArray array];
            for (NSDictionary *result in results) [ordered addObject:result[@"base"]];
            // Candidates that did not answer stay available as a fallback.
            for (NSString *base in endpoint.allBases) {
                if (![ordered containsObject:base]) [ordered addObject:base];
            }
            ranking[endpoint.identifier] = ordered;
            speed[endpoint.identifier] = endpointSpeed;
            latency[endpoint.identifier] = endpointLatency;
            // Publish this source right away. One mirror that never answers
            // must not keep the other nine from being cached, otherwise the
            // launcher measures again on every start.
            [self publishRankingForIdentifier:endpoint.identifier
                                     ordered:ordered
                                     speed:endpointSpeed
                                   latency:endpointLatency];
            dispatch_group_leave(outer);
        });
    }

    dispatch_group_notify(outer, dispatch_get_main_queue(), ^{
        self.ranking = ranking;
        self.throughput = speed;
        [self.latency removeAllObjects];
        [self.latency addEntriesFromDictionary:latency];
        self.probing = NO;
        [self saveRanking];
        NSLog(@"[PocketJ Source] Probe finished for %lu endpoints.", (unsigned long)ranking.count);
        if (completion) completion();
    });
}

- (void)probeBase:(NSString *)base
              path:(NSString *)path
           headers:(NSDictionary<NSString *, NSString *> *)headers
        completion:(void (^)(double latency, double bytesPerSecond))completion {
    NSString *joined = [NSString stringWithFormat:@"%@/%@", base, path];
    NSURL *url = [NSURL URLWithString:joined];
    if (!url) {
        completion(0, 0);
        return;
    }
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:url
        cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:PocketJSourceProbeTimeout];
    // A ranged request keeps the measurement cheap while still exercising the
    // transfer path instead of only the TLS handshake.
    [request setValue:@"bytes=0-65535" forHTTPHeaderField:@"Range"];
    [headers enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSString *value, BOOL *stop) {
        [request setValue:value forHTTPHeaderField:key];
    }];

    PJProbe *probe = [PJProbe new];
    probe.data = [NSMutableData data];
    probe.start = [NSDate date].timeIntervalSince1970;
    // The watchdog is the last line of defence. A mirror that trickles bytes
    // keeps the session alive longer than any timeout, and one slow mirror
    // must not keep the whole measurement from finishing.
    __block BOOL finished = NO;
    NSObject *lock = [NSObject new];
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 (int64_t)(PocketJSourceProbeTimeout * 3 * NSEC_PER_SEC)),
                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @synchronized (lock) {
            if (finished) return;
            finished = YES;
        }
        NSLog(@"[PocketJ Source] The probe of %@ did not answer in time.", base);
        if (probe.completion) {
            void (^done)(double, double) = probe.completion;
            probe.completion = nil;
            done(0, 0);
        }
    });
    NSURLSessionConfiguration *configuration =
        [NSURLSessionConfiguration ephemeralSessionConfiguration];
    configuration.timeoutIntervalForRequest = PocketJSourceProbeTimeout;
    configuration.timeoutIntervalForResource = PocketJSourceProbeTimeout * 2;
    probe.session = [NSURLSession sessionWithConfiguration:configuration
                                                  delegate:probe
                                             delegateQueue:nil];
    [self.probes addObject:probe];
    __weak typeof(self) weakSelf = self;
    __weak typeof(probe) weakProbe = probe;
    probe.completion = ^(double latency, double bytesPerSecond) {
        @synchronized (lock) {
            finished = YES;
        }
        typeof(self) strongSelf = weakSelf;
        typeof(probe) strongProbe = weakProbe;
        if (strongSelf && strongProbe) [strongSelf.probes removeObject:strongProbe];
        completion(latency, bytesPerSecond);
    };
    [[probe.session dataTaskWithRequest:request] resume];
}

#pragma mark - Summary#pragma mark - Summary

- (NSString *)summary {
    switch (self.mode) {
        case PJSourceModeOfficial:
            return @"官方源";
        case PJSourceModeMirror:
            return @"镜像源（自动测速）";
        case PJSourceModeAutomatic:
        default:
            break;
    }
    PJSourceEndpoint *endpoint = self.endpoints.firstObject;
    NSArray<NSString *> *ordered = [self candidateBasesFor:endpoint.identifier];
    NSString *best = ordered.firstObject;
    if (!best.length) return @"自动（未测速）";
    NSURL *url = [NSURL URLWithString:best];
    NSString *host = url.host ?: best;
    double speed = [self measuredThroughputForBase:best identifier:endpoint.identifier];
    if (speed > 0) {
        return [NSString stringWithFormat:@"自动 · %@ · %.1f MB/s", host, speed / 1048576.0];
    }
    return [NSString stringWithFormat:@"自动 · %@", host];
}

@end
