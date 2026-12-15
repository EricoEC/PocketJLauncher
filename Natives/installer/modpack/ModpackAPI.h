#import <Foundation/Foundation.h>
#import "ModpackUtils.h"
#import "UnzipKit.h"

@class MinecraftResourceDownloadTask;

@interface ModpackAPI : NSObject
@property(nonatomic) NSString *baseURL;
@property(nonatomic) NSError *lastError;
@property(nonatomic) BOOL reachedLastPage;
@property(nonatomic) NSString *archiveRootPrefix;
@property(nonatomic, copy) NSString *sourceIdentifier;
@property(nonatomic, copy) NSString *cacheRootDirectory;
@property(nonatomic) BOOL includeOptionalFiles;
@property(nonatomic, strong) NSURLSession *urlSession;
@property(nonatomic) NSTimeInterval maxRetryAfterDelay;
@property(nonatomic, copy) NSArray<NSDictionary *> *lastManualImports;

- (instancetype)initWithURL:(NSString *)url;
- (NSMutableArray *)searchModWithFilters:(NSDictionary *)filters previousPageResult:(NSMutableArray *)prevResult;
- (void)loadDetailsOfMod:(NSMutableDictionary *)item;

- (void)installModpackFromDetail:(NSDictionary *)modDetail atIndex:(NSUInteger)selectedVersion;
- (void)downloader:(MinecraftResourceDownloadTask *)downloader submitDownloadTasksFromPackage:(NSString *)packagePath toPath:(NSString *)destPath;

- (id)getEndpoint:(NSString *)endpoint params:(NSDictionary *)params;
- (id)requestEndpoint:(NSString *)endpoint
               method:(NSString *)method
                 body:(NSDictionary *)body
               params:(NSDictionary *)params
              headers:(NSDictionary<NSString *, NSString *> *)headers
     sourceIdentifier:(NSString *)sourceIdentifier;

// Shared bridge helpers for the v1.8 MinecraftResourceDownloadTask contract.
- (NSMutableDictionary *)targetProfileForDownloader:(MinecraftResourceDownloadTask *)downloader;
- (NSString *)gameRootForDownloader:(MinecraftResourceDownloadTask *)downloader fallbackPath:(NSString *)fallbackPath;
- (BOOL)isDownloaderCancelled:(MinecraftResourceDownloadTask *)downloader;
+ (void)failDownloader:(MinecraftResourceDownloadTask *)downloader withMessage:(NSString *)message;
- (void)failDownloader:(MinecraftResourceDownloadTask *)downloader withMessage:(NSString *)message;
- (void)setBatchCompletion:(void (^)(void))completion onDownloader:(MinecraftResourceDownloadTask *)downloader;
- (NSURLSessionDownloadTask *)submitDownloadTaskOn:(MinecraftResourceDownloadTask *)downloader
                                               url:(NSString *)url
                                              size:(NSUInteger)size
                                              sha1:(NSString *)sha1
                                            sha512:(NSString *)sha512
                                           altName:(NSString *)altName
                                            toPath:(NSString *)path
                                        candidates:(NSArray<NSString *> *)candidates
                                           success:(void (^)(void))success;
- (void)finishPackageRegistrationOn:(MinecraftResourceDownloadTask *)downloader
                     submittedCount:(NSUInteger)submittedCount;

@end
