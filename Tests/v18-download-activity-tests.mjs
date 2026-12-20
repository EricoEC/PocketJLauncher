import {readFileSync,writeFileSync,mkdtempSync,rmSync} from 'node:fs';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
import {execFileSync} from 'node:child_process';
import assert from 'node:assert/strict';
const read = path => readFileSync(new URL('../'+path,import.meta.url),'utf8');
const source=read('Natives/Core/PJDownloadActivity.m').replace(/^#import .*$/gm,'').replaceAll('@available(iOS 26.0, *)','modern');
const header=read('Natives/Core/PJDownloadActivity.h').replace(/^#import .*$/gm,'');
for(const path of ['Natives/Info.plist','XcodeRunner/Info.plist']) {
 const xml=read(path); assert.match(xml,/BGTaskSchedulerPermittedIdentifiers[^]*?\.download\.\*/);assert.match(xml,/UIBackgroundModes[^]*?<string>processing/);
}
const tmp=mkdtempSync(join(tmpdir(),'pj-bg-'));
try {
writeFileSync(join(tmp,'test.m'),`#import <Foundation/Foundation.h>
#define __IPHONE_OS_VERSION_MAX_ALLOWED 260000
#define UIBackgroundTaskIdentifier NSUInteger
#define UIBackgroundTaskInvalid 0
#define UIApplicationStateActive 0
#define BGContinuedProcessingTaskRequestSubmissionStrategyFail 1
static BOOL modern, accept;
static int leases,ends,expirations;
@interface UIApplication : NSObject
@property NSInteger applicationState;
@property(copy) dispatch_block_t expire;
@end
@implementation UIApplication
+ (instancetype)sharedApplication {static id app; if (!app) app=[self new];return app;}
- (NSUInteger)beginBackgroundTaskWithName:(NSString*)name expirationHandler:(dispatch_block_t)b {self.expire=b;leases++;return 1;}
- (void)endBackgroundTask:(NSUInteger)i {assert(i==1);ends++;}
@end
@interface BGTask : NSObject<NSProgressReporting>
@property(copy) dispatch_block_t expirationHandler;
@property NSString *identifier;
@property NSProgress *progress;
@property NSInteger completed;
@end
@implementation BGTask
- (void)setTaskCompletedWithSuccess:(BOOL)b {assert(!_completed);_completed=b?1:-1;}
- (void)updateTitle:(NSString*)t subtitle:(NSString*)s {}
@end
#define BGContinuedProcessingTask BGTask
@interface BGContinuedProcessingTaskRequest : NSObject
@property NSInteger strategy;
@end
@implementation BGContinuedProcessingTaskRequest
- (instancetype)initWithIdentifier:(NSString*)i title:(NSString*)t subtitle:(NSString*)s {return [super init];}
@end
static void (^launch)(BGTask *);
@interface BGTaskScheduler:NSObject @end
@implementation BGTaskScheduler
+ (instancetype)sharedScheduler {return [self new];}
- (BOOL)registerForTaskWithIdentifier:(NSString*)i usingQueue:(dispatch_queue_t)q launchHandler:(void(^)(BGTask*))h {launch=[h copy];return YES;}
- (BOOL)submitTaskRequest:(BGContinuedProcessingTaskRequest*)r error:(NSError**)e {assert(r.strategy==1);return accept;}
- (void)cancelTaskRequestWithIdentifier:(NSString*)s {}
@end
@interface Bundle:NSObject @end
@implementation Bundle
- (NSString*)localizedStringForKey:(NSString*)k value:(NSString*)v table:(NSString*)t {return k;}
+ (instancetype)mainBundle {return [self new];}
- (NSString*)bundleIdentifier {return @"test";}
- (NSArray*)objectForInfoDictionaryKey:(NSString*)k {return @[@"test.download.*"];}
@end
#define NSBundle Bundle
${header}
${source}
int main(){ @autoreleasepool {
 dispatch_block_t expired=^{expirations++;};
 PJDownloadActivity *a=[PJDownloadActivity new];[a beginWithTitle:@"test" expired:expired];
 assert(!launch);UIApplication.sharedApplication.expire();assert(expirations==1 && ends==1);
 modern=YES;[a beginWithTitle:@"test" expired:expired];[a finish:NO];assert(ends==2);
 accept=YES;[a beginWithTitle:@"test" expired:expired];BGTask *task=[BGTask new];task.identifier=a.identifier;task.progress=[NSProgress discreteProgressWithTotalUnitCount:1];launch(task);
 [a updateFraction:1];assert(task.progress.completedUnitCount==990 && ends==3);[a finish:YES];[a finish:NO];assert(task.completed==1 && task.progress.finished);
 [a beginWithTitle:@"test" expired:expired];BGTask *late=[BGTask new];late.identifier=a.identifier;[a finish:NO];launch(late);assert(late.completed==-1 && leases==ends);
 puts("PASS: iOS fallback, rejection, handoff, 99% ceiling, completion and late delivery");
}}
`);
execFileSync('xcrun',['--sdk','macosx','clang','-fobjc-arc','-framework','Foundation',join(tmp,'test.m'),'-o',join(tmp,'run')],{stdio:'inherit'});
execFileSync(join(tmp,'run'),{stdio:'inherit'});
}finally{rmSync(tmp,{recursive:true,force:true});}
