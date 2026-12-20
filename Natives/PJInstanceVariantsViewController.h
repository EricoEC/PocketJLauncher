#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Manages isolated runtime variants and loader switching inside a single instance (v1.8 S8).
@interface PJInstanceVariantsViewController : UITableViewController

@property(nonatomic, copy, nullable) NSString *activeStatus;
@property(nonatomic, copy, nullable) void (^didChangeActiveVariant)(void);

- (instancetype)initWithInstanceName:(NSString *)instanceName
                        instancePath:(NSString *)instancePath NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithStyle:(UITableViewStyle)style NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;
- (instancetype)initWithNibName:(nullable NSString *)nibNameOrNil bundle:(nullable NSBundle *)nibBundleOrNil NS_UNAVAILABLE;

@end

NS_ASSUME_NONNULL_END
