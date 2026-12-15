#import <UIKit/UIKit.h>
#import "MinecraftResourceDownloadTask.h"

@class PJDownloadSourceInfo;

@interface DownloadProgressViewController : UITableViewController
@property MinecraftResourceDownloadTask* task;

- (instancetype)initWithTask:(MinecraftResourceDownloadTask *)task;

/// Short source label ("官方", "镜像", "官方（已回退）", "镜像（已回退）") for task rows.
+ (NSString *)sourceBadgeTextForInfo:(PJDownloadSourceInfo *)info;
/// Multi-line detail text shown when tapping a download task (type, provider, real host, fallback).
+ (NSString *)sourceDetailMessageForFileName:(NSString *)fileName
                                  sourceInfo:(PJDownloadSourceInfo *)info;

@end
