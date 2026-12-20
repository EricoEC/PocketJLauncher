#import <Foundation/Foundation.h>

@interface FabricUtils : NSObject

+ (NSDictionary *)endpoints;

/// Returns compatible loader versions, newest first, without installing anything.
/// Completion runs on the URL session callback queue (or immediately for invalid input).
+ (void)fetchLoaderVersionsFor:(NSString *)loader
              minecraftVersion:(NSString *)minecraftVersion
                    completion:(void (^)(NSArray<NSString *> *versions, NSError *error))completion;

@end
