#import <UIKit/UIKit.h>

NS_ASSUME_NONNULL_BEGIN

/// Every download source with its measured speed and latency.
///
/// The list is read-only on purpose: the launcher never accepts a URL from the
/// user, only the curated candidates. See PLAN_v1.8.md P2-02.
@interface PocketJSourceListViewController : UITableViewController

@end

NS_ASSUME_NONNULL_END
