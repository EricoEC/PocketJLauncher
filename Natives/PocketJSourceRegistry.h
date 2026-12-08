#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// How the launcher picks a base URL for a logical source.
typedef NS_ENUM(NSInteger, PJSourceMode) {
    /// Probe every candidate and use the fastest one that answers.
    PJSourceModeAutomatic = 0,
    /// Always use the upstream host.
    PJSourceModeOfficial = 1,
    /// Use the mirrors only, fastest first, and fall back to upstream.
    PJSourceModeMirror = 2,
};

/// One logical download source, for example "Minecraft libraries".
@interface PJSourceEndpoint : NSObject
/// Stable identifier used in the preference and cache keys.
@property(nonatomic, readonly, copy) NSString *identifier;
/// Human readable name for the settings list.
@property(nonatomic, readonly, copy) NSString *displayName;
/// Upstream base URL. Always tried when the mode allows it.
@property(nonatomic, readonly, copy) NSString *officialBase;
/// Mirror base URLs, in the order they should be probed.
@property(nonatomic, readonly, copy) NSArray<NSString *> *mirrorBases;
/// Small file used to measure latency and throughput for this endpoint.
@property(nonatomic, readonly, copy) NSString *probePath;
/// Extra request headers the probe needs, for example an API key.
@property(nonatomic, readonly, copy) NSDictionary<NSString *, NSString *> *probeHeaders;

/// All candidates: upstream first, then the mirrors.
@property(nonatomic, readonly, copy) NSArray<NSString *> *allBases;

@end

/// Curated download sources with automatic latency/throughput detection.
///
/// The user never types a URL: the candidate set is fixed and every mirror is
/// probed with a small ranged request, exactly like the Developer Disk Image
/// source picker. See PLAN_v1.8.md P2-02 and P2-03.
@interface PocketJSourceRegistry : NSObject

+ (instancetype)shared;

/// Persisted selection. Defaults to PJSourceModeAutomatic.
@property(nonatomic) PJSourceMode mode;
/// Every logical source the launcher knows about.
@property(nonatomic, readonly, copy) NSArray<PJSourceEndpoint *> *endpoints;

/// Candidate base URLs for an endpoint, honouring the current mode and the
/// cached probe result. The upstream host is always the last candidate unless
/// the mode pins it.
- (NSArray<NSString *> *)candidateBasesFor:(NSString *)identifier;

/// Build a URL for a path inside a logical source, preferring the fastest
/// candidate that answered the last probe.
- (nullable NSURL *)urlFor:(NSString *)identifier path:(NSString *)path;

/// The logical source a URL belongs to, for example "minecraft-libraries".
/// Empty when the address is not part of the curated set.
- (NSString *)identifierForURL:(nullable NSURL *)url;

/// Every candidate address for a full URL, fastest first. The upstream
/// address is replaced by the mirrors of the same logical source, so the
/// path stays identical on every host.
- (NSArray<NSURL *> *)candidateURLsForURL:(nullable NSURL *)url
                                identifier:(nullable NSString *)identifier;

/// Probe every candidate and rank it by measured throughput. Results are
/// cached for six hours.
- (void)probeWithCompletion:(nullable void (^)(void))completion;

/// Fire-and-forget warm-up so the first download does not wait for a probe.
- (void)warmUpIfNeeded;

/// Measured speed of one candidate, in bytes per second. 0 when unknown.
- (double)measuredThroughputForBase:(NSString *)base identifier:(NSString *)identifier;

/// Time to the first byte of the last probe, in seconds. 0 when unknown.
- (double)measuredLatencyForBase:(NSString *)base identifier:(NSString *)identifier;

/// YES when the last probe got an answer from this candidate.
- (BOOL)didRespondForBase:(NSString *)base identifier:(NSString *)identifier;

/// YES while a probe is running.
@property(nonatomic, readonly) BOOL probing;

/// One-line summary for the settings row.
- (NSString *)summary;

/// The built-in source matrix. Every entry was verified against the live
/// service before it was added.
+ (NSArray<PJSourceEndpoint *> *)builtInEndpoints;

@end

NS_ASSUME_NONNULL_END
