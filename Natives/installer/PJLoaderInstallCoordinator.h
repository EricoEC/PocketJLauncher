#import <Foundation/Foundation.h>

/// Foundation-only so QA can run the same checkpoint and acceptance code as iOS.
@interface PJLoaderInstallCoordinator : NSObject
@property(nonatomic, readonly) NSDictionary *job;
@property(nonatomic, readonly) NSString *root;
@property(nonatomic, readonly) NSString *versionID;
+ (BOOL)handles:(NSString *)kind;
+ (instancetype)resumeAt:(NSString *)root identity:(NSString *)identity;
- (instancetype)initAt:(NSString *)root identity:(NSString *)identity profile:(NSDictionary *)profile repair:(BOOL)repair;
- (BOOL)checkpoint:(NSString *)stage error:(NSError **)error;
- (void)clear;
- (BOOL)matchesManifest:(NSDictionary *)manifest;
- (BOOL)recordInstaller:(NSDictionary *)installer version:(NSDictionary *)version error:(NSError **)error;
- (NSString *)invalidFile;
- (NSString *)stagingDirectory:(NSError **)error;
@end
