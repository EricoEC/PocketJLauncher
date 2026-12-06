#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// Progress payload: fraction 0…1 (or -1 when the server sent no length),
/// downloaded bytes, expected bytes, and a short human readable detail.
typedef void (^PocketJDDIProgressHandler)(double fraction, long long written,
                                         long long expected, NSString *detail);
typedef void (^PocketJDDICompletionHandler)(BOOL success, NSError *_Nullable error);

/// Manages the Developer Disk Image as an independent resource so it can be
/// prepared before LocalDevVPN is connected. Files land in the same
/// Application Support directory the built-in JIT coordinator reads from, so a
/// completed download is reused instead of being fetched mid-JIT.
@interface PocketJDiskImageManager : NSObject

+ (instancetype)sharedManager;

/// YES when the required files for this iOS version are present and usable.
@property(nonatomic, readonly) BOOL isReady;
@property(nonatomic, readonly, copy) NSString *cacheDirectory;
/// One line summary for a settings row.
@property(nonatomic, readonly) NSString *statusSummary;
/// Sources in current preference order (fastest first once probed).
@property(nonatomic, readonly, copy) NSArray<NSURL *> *sources;
/// Human readable name of the source that will be tried first.
@property(nonatomic, readonly) NSString *preferredSourceDescription;

- (void)refresh;
/// Probes every candidate with a small ranged request and reorders by measured
/// throughput. Safe to call repeatedly; results are cached for six hours.
- (void)probeSourcesWithCompletion:(nullable void (^)(NSArray<NSURL *> *ranked))completion;
/// Fire-and-forget warm-up used at launch so the choice is ready before the JIT
/// screen is opened. No-op when a recent result is still valid.
- (void)warmUpSourcesIfNeeded;
/// Every built-in candidate: direct GitHub plus China-accessible mirrors.
+ (NSArray<NSURL *> *)candidateSources;

- (void)downloadReplacingCache:(BOOL)replaceCache
                      progress:(nullable PocketJDDIProgressHandler)progress
                  completion:(PocketJDDICompletionHandler)completion;
- (void)prepareForJITWithProgress:(nullable PocketJDDIProgressHandler)progress
                       completion:(PocketJDDICompletionHandler)completion;
- (void)cancel;
/// Copies the required Developer Disk Image files from a user-selected folder.
- (BOOL)importFromDirectory:(NSURL *)directory error:(NSError **)error;
- (void)clearCache;

/// Base URLs, newline separated, from `pocketj.ddi.sources`. Empty restores the
/// built-in defaults.
+ (NSArray<NSURL *> *)configuredSources;
+ (void)setConfiguredSourcesText:(nullable NSString *)text;

@end

NS_ASSUME_NONNULL_END
