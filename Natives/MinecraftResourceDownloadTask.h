#import <UIKit/UIKit.h>

@class ModpackAPI, PJDownloadSourceInfo;

@interface MinecraftResourceDownloadTask : NSObject
+ (NSDictionary *)versionManifest;
@property(nonatomic) BOOL maintenance, coreOnly;
/// Claims the terminal failure UI for an installer-generated dependency.
@property(atomic, copy) void (^installerProductFailure)(NSString *coordinate);
@property NSProgress *progress, *textProgress;
@property NSMutableArray *fileList, *progressList;
@property NSMutableDictionary* metadata;
@property(atomic, copy) void(^handleError)(void);
@property(nonatomic, readonly, copy) NSString *gameRoot, *profileName;
@property(nonatomic, readonly) NSMutableDictionary *targetProfile;
@property(atomic, copy) dispatch_block_t stageCompletion;
@property(nonatomic, readonly) BOOL installingPackage;
- (void)finishPackageRegistration;
- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUInteger)size sha:(NSString *)sha altName:(NSString *)name toPath:(NSString *)path candidates:(NSArray<NSString *> *)urls sha512:(NSString *)sha512 success:(dispatch_block_t)success;
/// Called after the original downloader has checked local metadata, client,
/// libraries and assets and knows whether any file must be downloaded.
@property(atomic, copy) void(^downloadPlanReady)(BOOL needsDownload);
/// Called when every registered file of the batch finished. The overrides of
/// a modpack have to be written after this, never before.
@property(atomic, copy) void(^batchCompletion)(void);

- (NSURLSessionDownloadTask *)createDownloadTask:(NSString *)url size:(NSUInteger)size sha:(NSString *)sha altName:(NSString *)altName toPath:(NSString *)path;
- (void)finishDownloadWithErrorString:(NSString *)error;
- (void)cancel;
- (void)pause;
- (void)resume;

/// Match only this task's requests, not other instances with the same filenames.
- (PJDownloadSourceInfo *)sourceForFileName:(NSString *)name;
- (NSArray *)sourceSnapshotForNames:(NSArray<NSString *> *)names;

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
