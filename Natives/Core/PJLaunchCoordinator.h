#import <Foundation/Foundation.h>

/// Local-only. No repository, session, preferences or installer dependencies.
@interface PJLaunchCoordinator : NSObject
+ (NSMutableDictionary *)resolveVersion:(NSString *)version root:(NSString *)root error:(NSError **)error;
+ (BOOL)validIdentifier:(NSString *)identifier;
/// Constant-size filesystem checks for the runtime directory and entry JAR.
/// No hashes, network requests or asset traversal.
+ (NSString *)runtimeIssueForMetadata:(NSDictionary *)metadata root:(NSString *)root;
+ (NSString *)loaderJarForLibrary:(NSDictionary *)library;
@end
