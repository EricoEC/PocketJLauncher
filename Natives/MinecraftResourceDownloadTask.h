#import <UIKit/UIKit.h>

@class ModpackAPI;

@interface MinecraftResourceDownloadTask : NSObject
@property NSProgress *progress, *textProgress;
@property NSMutableArray *fileList, *progressList;
@property NSMutableDictionary* metadata;
@property(nonatomic, copy) void(^handleError)(void);
/// A newly-created instance must resolve and verify its version files once,
/// even when the user's normal launch-time integrity check is disabled.
@property(nonatomic) BOOL forceIntegrityCheck;
/// Called after the original downloader has checked local metadata, client,
/// libraries and assets and knows whether any file must be downloaded.
@property(nonatomic, copy) void(^downloadPlanReady)(BOOL needsDownload);
/// Called when every registered file of the batch finished. The overrides of
/// a modpack have to be written after this, never before.
@property(nonatomic, copy, nullable) void(^batchCompletion)(void);

- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUInteger)size sha:(NSString *)sha altName:(NSString *)altName toPath:(NSString *)path;
- (void)finishDownloadWithErrorString:(NSString *)error;
- (void)cancel;
- (void)pause;
- (void)resume;

/// Returns matching immutable snapshots for progress UI consumption.
- (void)snapshotFileList:(NSArray **)files progressList:(NSArray **)progresses;

/// Fetch one file of the batch again.
- (void)retryFileNamed:(NSString *)name;
/// Stop one file of the batch. Its partial data stays on disk.
- (void)cancelFileNamed:(NSString *)name;

- (void)downloadVersion:(NSDictionary *)version;
- (void)downloadModpackFromAPI:(ModpackAPI *)api detail:(NSDictionary *)modDetail atIndex:(NSUInteger)selectedVersion;
- (void)installLocalModpackFromAPI:(ModpackAPI *)api package:(NSString *)package;

@end
