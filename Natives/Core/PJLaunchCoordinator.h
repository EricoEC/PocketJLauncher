#import <Foundation/Foundation.h>

/// Local-only. No repository, session, preferences or installer dependencies.
@interface PJLaunchCoordinator : NSObject
+ (NSMutableDictionary *)resolveVersion:(NSString *)version root:(NSString *)root error:(NSError **)error;
+ (BOOL)validIdentifier:(NSString *)identifier;
@end
