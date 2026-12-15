#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// One file the launcher has to fetch.
@interface PJDownloadRequest : NSObject
/// Stable identity of the file. Used to resume it across launches.
@property(nonatomic, readonly, copy) NSString *identifier;
/// Address of the file.
@property(nonatomic, readonly, copy) NSString *remoteURL;
/// Where the finished file has to end up.
@property(nonatomic, readonly, copy) NSString *localPath;
/// Logical source this file belongs to, for example "minecraft-libraries".
@property(nonatomic, readonly, copy) NSString *sourceIdentifier;
/// Optional explicit candidate URLs tried in order. When non-empty, these URLs
/// are used instead of expanding remoteURL through PocketJSourceRegistry.
@property(nonatomic, copy, nullable) NSArray<NSURL *> *candidateURLs;
/// SHA-1 of the finished file, empty or nil when the source does not publish one.
@property(nonatomic, copy, nullable) NSString *sha1;
/// SHA-256 of the finished file, empty or nil when the source does not publish one.
@property(nonatomic, copy, nullable) NSString *sha256;
/// SHA-512 of the finished file, empty or nil when the source does not publish one.
@property(nonatomic, copy, nullable) NSString *sha512;
/// Expected size in bytes, zero when unknown.
@property(nonatomic, strong) NSNumber *expectedSize;
/// Optional files do not fail the batch when they cannot be fetched.
@property(nonatomic) BOOL optional;
@property(nonatomic) BOOL forceRefresh;
/// Extra check the caller needs, for example the archive header of a mod.
/// The file is only accepted when the block returns YES.
@property(nonatomic, copy, nullable) BOOL (^customVerifier)(NSString *path);
/// Result of this file, delivered on the main thread.
@property(atomic, copy, nullable) void (^completion)(BOOL success, NSError *_Nullable error);
/// Transfer progress of this file, delivered on the main thread.
@property(atomic, copy, nullable) void (^progress)(double fraction);
/// Set when the file must not be fetched any more.
@property(nonatomic) BOOL cancelled;
/// Set when the file was fetched successfully.
@property(nonatomic) BOOL finished;
/// Reason the last attempt failed. Reported when every source is exhausted,
/// so the user sees why instead of a generic message.
@property(nonatomic, strong, nullable) NSError *lastError;

- (instancetype)initWithIdentifier:(NSString *)identifier
                          remoteURL:(NSString *)remoteURL
                          localPath:(NSString *)localPath
                    sourceIdentifier:(nullable NSString *)sourceIdentifier;
@end

/// The single download implementation of the launcher.
///
/// Game files, libraries, assets, mods, modpack files and installers all go
/// through this class. It registers the whole batch before it starts, so the
/// progress never reaches 100 percent while files are still missing. It
/// verifies every file, resumes interrupted transfers and falls back to the
/// next candidate source when one keeps failing.
/// See PLAN_v1.8.md P2-01 and P2-02.
@interface PocketJDownloadManager : NSObject

+ (instancetype)shared;

/// How many files are fetched at the same time. Defaults to 5.
@property(nonatomic) NSInteger maxConcurrentDownloads;
/// Every registered request, in registration order.
@property(nonatomic, readonly, copy) NSArray<PJDownloadRequest *> *requests;
/// Files that finished successfully.
@property(nonatomic, readonly) NSInteger finishedCount;
/// Files that failed and were not optional.
@property(nonatomic, readonly) NSInteger failedCount;
/// Overall progress between 0 and 1.
@property(nonatomic, readonly) double overallProgress;
/// YES while a batch is running.
@property(nonatomic, readonly) BOOL running;

/// Called for every file after it finished.
@property(nonatomic, copy, nullable) void (^completionHandler)(PJDownloadRequest *request,
                                                                BOOL success,
                                                                NSError *_Nullable error);
/// Called while a file is being fetched.
@property(nonatomic, copy, nullable) void (^progressHandler)(PJDownloadRequest *request,
                                                              double fraction);

/// Register the whole batch. Nothing is fetched before -start is called.
- (void)registerRequests:(NSArray<PJDownloadRequest *> *)requests;
/// Start the batch. Tasks that are already complete are skipped.
- (void)start;
/// Stop the batch. Partial files stay on disk so the next run resumes them.
- (void)cancel;
/// Register one file and fetch it as soon as a slot is free.
- (void)enqueueRequest:(PJDownloadRequest *)request;
/// Stop one file. Its partial file stays on disk.
- (void)cancelRequest:(PJDownloadRequest *)request;
/// Suspend the running transfers. They continue when -resume is called.
- (void)pause;
/// Continue the suspended transfers.
- (void)resume;

/// Requests of an interrupted batch, so the launcher can offer a resume.
+ (NSArray<PJDownloadRequest *> *)restorableRequests;
/// Forget the stored batch state.
+ (void)clearStoredState;

/// SHA-1 of a file, nil when it cannot be read.
+ (nullable NSString *)sha1ForFileAtPath:(NSString *)path;
/// SHA-256 of a file, nil when it cannot be read.
+ (nullable NSString *)sha256ForFileAtPath:(NSString *)path;
/// Check a finished file against the hashes the source published. A file
/// without a published hash is accepted, a file with one must match.
+ (BOOL)verifyFileAtPath:(NSString *)path sha1:(nullable NSString *)sha1 sha256:(nullable NSString *)sha256;
/// Full verification including optional SHA-1, SHA-256, SHA-512, expected size
/// (> 0 enforces exact byte length) and custom verifier block.
+ (BOOL)verifyFileAtPath:(NSString *)path
                    sha1:(nullable NSString *)sha1
                  sha256:(nullable NSString *)sha256
                  sha512:(nullable NSString *)sha512
            expectedSize:(long long)expectedSize
                verifier:(nullable BOOL (^)(NSString *path))verifier;
/// SHA-512 of a file, nil when it cannot be read.
+ (nullable NSString *)sha512ForFileAtPath:(NSString *)path;

@end

NS_ASSUME_NONNULL_END
