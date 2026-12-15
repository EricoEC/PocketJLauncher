#import <UIKit/UIKit.h>
#import "Core/PJInstanceManager.h"
#import "Core/PJInstanceSnapshot.h"

NS_ASSUME_NONNULL_BEGIN

/// Native iOS sheet for quick copy or selective full copy of an instance (v1.8 S8).
@interface PJInstanceCopyViewController : UITableViewController

@property(nonatomic, copy, nullable) void (^didFinishCopying)(NSString *createdInstanceName);

- (instancetype)initWithSourceSnapshot:(PJInstanceSnapshot *)snapshot
                       instanceManager:(PJInstanceManager *)manager NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
