#import <Foundation/Foundation.h>

@interface PJResourceAudit : NSObject
/// Only failed checks. Values are verified manifest descriptors, or empty for diagnostic-only entries.
+ (NSDictionary<NSString *, NSDictionary *> *)auditMetadata:(NSDictionary *)metadata root:(NSString *)root;
@end
