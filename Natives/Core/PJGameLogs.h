#import <Foundation/Foundation.h>

@interface PJGameLogs : NSObject
+ (void)prepareInHome:(NSString *)home;
+ (void)beginVersion:(NSString *)version instance:(NSString *)instance;
+ (void)finishWithCode:(int)code;
+ (NSArray<NSDictionary *> *)entries;
+ (NSDictionary *)lastProblem;
+ (BOOL)removeEntry:(NSDictionary *)entry error:(NSError **)error;
+ (void)prune;
+ (NSInteger)days;
+ (BOOL)automatic;
+ (void)configureDays:(NSInteger)days automatic:(BOOL)enabled;
@end
