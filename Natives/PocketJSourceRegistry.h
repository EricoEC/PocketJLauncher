#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// How the launcher chooses and falls back between official and mirror sources.
///
/// Legacy values 0/1/2 keep their exact numeric and persisted string meanings:
/// - "automatic" (0): Automatic selection based on resource health and fallback.
/// - "official"  (1): Strict official-only policy (never falls back to mirrors;
///                    preserves existing user strict-official preference).
/// - "mirror"    (2): Mirror preferred with automatic fallback to official.
/// - "official_preferred" (3): Official preferred with safe fallback to mirrors.
typedef NS_ENUM(NSInteger, PJSourceMode) {
    /// Automatic selection per resource type with live health fallback.
    PJSourceModeAutomatic = 0,
    /// Strict official-only mode. Never routes to third-party mirrors.
    PJSourceModeOfficial = 1,
    /// Prefer verified mirrors, falling back to official when unavailable.
    PJSourceModeMirror = 2,
    /// Prefer official hosts, falling back to verified mirrors when needed.
    PJSourceModeOfficialPreferred = 3,
};

/// One logical download or API source, for example "Minecraft libraries".
@interface PJSourceEndpoint : NSObject
/// Stable identifier used in preference, health and cache keys.
@property(nonatomic, readonly, copy) NSString *identifier;
/// Human readable name for the settings and detail views.
@property(nonatomic, readonly, copy) NSString *displayName;
/// Upstream base URL. Always tried when the policy allows it.
@property(nonatomic, readonly, copy) NSString *officialBase;
/// Additional upstream base URLs that belong to the same logical resource.
@property(nonatomic, readonly, copy) NSArray<NSString *> *additionalOfficialBases;
/// Verified mirror base URLs, in default preference order.
@property(nonatomic, readonly, copy) NSArray<NSString *> *mirrorBases;
/// Small path used to measure response latency or controlled sample throughput.
@property(nonatomic, readonly, copy) NSString *probePath;
/// Extra request headers required ONLY when probing the official host
/// (never forwarded to third-party mirrors or cross-origin redirects).
@property(nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *probeHeaders;
/// YES for metadata/API endpoints where only response status and latency
/// are meaningful (not bulk file throughput).
@property(nonatomic, readonly) BOOL isAPIEndpoint;
/// Provider group key for the overview UI (e.g. "minecraft", "bmclapi", "mcim").
@property(nonatomic, readonly, copy) NSString *providerKey;

/// All candidates: primary official first, then mirrors.
@property(nonatomic, readonly, copy) NSArray<NSString *> *allBases;

@end

/// Immutable health snapshot for one (network, endpoint, base) tuple.
@interface PJSourceHealthSnapshot : NSObject
@property(nonatomic, readonly, copy) NSString *identifier;
@property(nonatomic, readonly, copy) NSString *baseURL;
@property(nonatomic, readonly, copy) NSString *networkEnvironmentKey;
@property(nonatomic, readonly, nullable) NSDate *lastSuccessDate;
@property(nonatomic, readonly, nullable) NSDate *lastFailureDate;
/// Time to first byte in seconds (0 when unmeasured).
@property(nonatomic, readonly) NSTimeInterval firstByteLatency;
/// Effective file throughput in bytes/sec (0 for API endpoints or unmeasured).
@property(nonatomic, readonly) double effectiveThroughput;
@property(nonatomic, readonly) NSInteger lastHTTPStatus;
@property(nonatomic, readonly, copy) NSString *lastErrorMessage;
@property(nonatomic, readonly) NSUInteger successCount;
@property(nonatomic, readonly) NSUInteger failureCount;
@property(nonatomic, readonly) NSUInteger hashPassCount;
@property(nonatomic, readonly) NSUInteger hashFailCount;
/// 0.0..1.0 availability rate; -1 when no attempts have been recorded yet.
@property(nonatomic, readonly) double availabilityRate;
/// 0.0..1.0 hash pass rate; -1 when no hashed files have been checked yet.
@property(nonatomic, readonly) double hashPassRate;
@property(nonatomic, readonly) NSUInteger consecutiveFailures;
@property(nonatomic, readonly, nullable) NSDate *cooldownUntil;
@property(nonatomic, readonly) BOOL isCoolingDown;
/// YES when this snapshot reflects real download/API transfer performance.
@property(nonatomic, readonly) BOOL fromRealTransfer;
@property(nonatomic, readonly) BOOL hasMeasuredData;
@end

/// Aggregated overview row for one provider shown in the source list UI.
@interface PJSourceProviderOverview : NSObject
@property(nonatomic, readonly, copy) NSString *providerKey;
@property(nonatomic, readonly, copy) NSString *displayName;
@property(nonatomic, readonly, copy) NSString *symbolName;
@property(nonatomic, readonly) BOOL isMirrorProvider;
@property(nonatomic, readonly) BOOL disabled;
@property(nonatomic, readonly) BOOL probing;
@property(nonatomic, readonly) BOOL hasMeasuredData;
@property(nonatomic, readonly) BOOL isAvailable;
@property(nonatomic, readonly) BOOL isCoolingDown;
@property(nonatomic, readonly) BOOL apiOnly;
@property(nonatomic, readonly, nullable) NSDate *lastSuccessDate;
@property(nonatomic, readonly, nullable) NSDate *cooldownUntil;
@property(nonatomic, readonly) NSTimeInterval latency;
@property(nonatomic, readonly) double throughputBytesPerSecond;
@property(nonatomic, readonly) double availabilityRate;
@property(nonatomic, readonly) double hashPassRate;
@property(nonatomic, readonly, copy) NSString *lastErrorMessage;
@property(nonatomic, readonly, copy) NSArray<NSString *> *supportedResourceNames;
@property(nonatomic, readonly, copy) NSArray<PJSourceHealthSnapshot *> *endpointSnapshots;
@end

/// Curated download source router, health store, URL safety guard and on-demand prober.
@interface PocketJSourceRegistry : NSObject

+ (instancetype)shared;

/// Persisted selection. Defaults to PJSourceModeAutomatic.
/// Existing users with "official" stay in strict official-only mode.
@property(nonatomic) PJSourceMode mode;

/// Convenience flag for strict official-only enforcement (mode == PJSourceModeOfficial).
@property(nonatomic) BOOL strictOfficialOnly;

/// Every logical source the launcher knows about.
@property(nonatomic, readonly, copy) NSArray<PJSourceEndpoint *> *endpoints;

/// Candidate base URLs for an endpoint, honouring the current policy,
/// disabled providers, live health and cooldown state.
- (NSArray<NSString *> *)candidateBasesFor:(NSString *)identifier;

/// Build a URL for a path inside a logical source, preferring the healthiest
/// candidate for the current policy.
- (nullable NSURL *)urlFor:(NSString *)identifier path:(NSString *)path;

/// The logical source a URL belongs to, matching both host and path prefix
/// (and Maven namespace when a mirror shares one base across multiple sources).
/// Empty string when the URL is not part of the curated set.
- (NSString *)identifierForURL:(nullable NSURL *)url;

/// Every safe candidate address for a full URL, ordered by policy and health.
/// Preserves percent-encoding, query items and fragment. Leaves signed
/// temporary URLs and foreign/unmatched URLs untouched.
- (NSArray<NSURL *> *)candidateURLsForURL:(nullable NSURL *)url
                                identifier:(nullable NSString *)identifier;

/// Build candidate NSURLRequests preserving HTTPMethod, HTTPBody, query and
/// safe headers while stripping sensitive credentials for mirrors or foreign hosts.
- (NSArray<NSURLRequest *> *)candidateRequestsForRequest:(NSURLRequest *)request
                                              identifier:(nullable NSString *)identifier;

/// YES when the URL carries signed/expiring download query parameters that
/// must not be rewritten to another host.
+ (BOOL)isSignedTemporaryURL:(nullable NSURL *)url;

/// Filter headers before sending a request to targetURL, stripping API keys,
/// Authorization, Cookie and similar secrets whenever targetURL is a mirror
/// or differs in origin from originalURL/official hosts.
- (NSDictionary<NSString *, NSString *> *)sanitizedHeaders:(nullable NSDictionary<NSString *, NSString *> *)headers
                                                    forURL:(NSURL *)targetURL
                                               originalURL:(nullable NSURL *)originalURL;

/// Re-evaluate sensitive headers on HTTP redirects (including cross-origin 302).
- (NSURLRequest *)sanitizedRedirectRequest:(NSURLRequest *)redirectRequest
                       fromOriginalRequest:(NSURLRequest *)originalRequest;

#pragma mark - Health & Network Environment

/// Record a real transfer/API success. Real transfer observations take priority
/// over cached probe measurements.
- (void)recordTransferSuccessForURL:(NSURL *)url
                         identifier:(nullable NSString *)identifier
                   firstByteLatency:(NSTimeInterval)latency
           throughputBytesPerSecond:(double)bytesPerSecond
                         httpStatus:(NSInteger)statusCode
                       hashVerified:(BOOL)hashVerified;

/// Record a real transfer/API failure. HTTP 404 is tracked per-resource without
/// tripping whole-source cooldown; hash mismatch and repeated 5xx/network errors
/// penalize reliability and enter bounded cooldown.
- (void)recordTransferFailureForURL:(NSURL *)url
                         identifier:(nullable NSString *)identifier
                         httpStatus:(NSInteger)statusCode
                              error:(nullable NSError *)error
                       hashMismatch:(BOOL)hashMismatch;

/// Current health snapshot for a base URL under a logical source in the active
/// network environment.
- (nullable PJSourceHealthSnapshot *)healthSnapshotForBase:(NSString *)base
                                                identifier:(NSString *)identifier;

/// Current network environment bucket key (e.g. "wifi:...", "cellular:...", "other").
- (NSString *)currentNetworkEnvironmentKey;

/// YES when the active route uses a cellular interface (pdp_ip*).
- (BOOL)isOnCellularNetwork;

/// Re-check active network environment and switch health bucket if changed.
- (void)refreshNetworkContextIfNeeded;

/// Test hook to simulate network environment transitions deterministically.
- (void)setNetworkEnvironmentOverrideForTesting:(nullable NSString *)overrideKey;

/// Clear in-memory and persisted health/probe data (mainly for diagnostics/tests).
- (void)resetHealthStateForTesting;

#pragma mark - Provider Controls & Overview

/// Temporarily disable or re-enable a provider group (e.g. "bmclapi", "mcim").
- (void)setProviderKey:(NSString *)providerKey disabled:(BOOL)disabled;
- (BOOL)isProviderDisabled:(NSString *)providerKey;

/// Aggregated overview rows for the native source list screen.
- (NSArray<PJSourceProviderOverview *> *)providerOverviews;

/// Single provider overview by providerKey.
- (nullable PJSourceProviderOverview *)providerOverviewForKey:(NSString *)providerKey;

#pragma mark - On-Demand Probing

/// On-demand probe of all curated candidates with optional completion callback.
/// Preserves existing history while updating incrementally.
- (void)probeWithCompletion:(nullable void (^)(void))completion;

/// On-demand probe with per-provider incremental updates for row-level UI refresh.
- (void)probeAllWithProgress:(nullable void (^)(NSString *providerKey))progress
                  completion:(nullable void (^)(void))completion;

/// Probe only the endpoints belonging to a single provider group.
- (void)probeProviderWithKey:(NSString *)providerKey
                    progress:(nullable void (^)(NSString *providerKey))progress
                  completion:(nullable void (^)(void))completion;

/// Cancel any in-flight probes immediately.
- (void)cancelProbing;

/// Refreshes local cached health and network environment without launching an
/// automatic full-scale network speed test on app launch.
- (void)warmUpIfNeeded;

/// Measured speed of one candidate, in bytes per second. 0 when unknown or API-only.
- (double)measuredThroughputForBase:(NSString *)base identifier:(NSString *)identifier;

/// Time to the first byte of the last measurement, in seconds. 0 when unknown.
- (double)measuredLatencyForBase:(NSString *)base identifier:(NSString *)identifier;

/// YES when the last measurement got a valid answer from this candidate.
- (BOOL)didRespondForBase:(NSString *)base identifier:(NSString *)identifier;

/// YES while any probe is running.
@property(nonatomic, readonly) BOOL probing;

/// Estimated data usage in bytes for an on-demand full probe (for cellular prompt).
- (NSUInteger)estimatedProbeBytesForProviderKey:(nullable NSString *)providerKey;

/// One-line summary for the settings row.
- (NSString *)summary;

/// The built-in source matrix. Only verified mirror paths are included.
+ (NSArray<PJSourceEndpoint *> *)builtInEndpoints;

@end

NS_ASSUME_NONNULL_END
