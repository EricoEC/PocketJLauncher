#import <UIKit/UIKit.h>

/// A single navigation destination, scoped to one physical instance.
@interface PJInstanceDetailViewController : UIViewController
- (instancetype)initWithInstancePath:(NSString *)path;
@property(nonatomic, copy) void (^editInstance)(void);
@property(nonatomic, copy) void (^duplicateInstance)(void);
@property(nonatomic, copy) void (^exportInstance)(void);
@property(nonatomic, copy) void (^maintenance)(void);
- (void)renamedToPath:(NSString *)path;
@end
