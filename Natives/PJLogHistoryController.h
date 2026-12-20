#import <UIKit/UIKit.h>
@interface PJLogHistoryController : UITableViewController
@property(nonatomic,copy) void (^openLog)(NSString *path);
@end
