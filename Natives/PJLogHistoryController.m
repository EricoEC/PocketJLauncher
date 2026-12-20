#import "PJLogHistoryController.h"
#import "Core/PJGameLogs.h"
#import "PocketJEnvironment.h"
#import "PocketJSymbols.h"
#import "utils.h"

@interface PJLogHistoryController ()
@property(nonatomic,copy) NSArray<NSDictionary *> *records;
@end
@implementation PJLogHistoryController
- (void)viewWillAppear:(BOOL)animated {
    [super viewWillAppear:animated];
    self.title = localize(@"游戏日志历史",nil);
    [self refreshRecords];
}
- (void)refreshRecords {
    [PJGameLogs prune];
    self.records = PJGameLogs.entries;
    [self.tableView reloadData];
}
- (NSInteger)numberOfSectionsInTableView:(UITableView *)tableView { return 3; }
- (NSInteger)tableView:(UITableView *)tableView numberOfRowsInSection:(NSInteger)section {
    return section == 0 ? 1 : section == 1 ? 2 : self.records.count;
}
- (NSString *)tableView:(UITableView *)tableView titleForHeaderInSection:(NSInteger)section {
    return section == 2 ? localize(@"游戏启动记录（可左滑删除）",nil) : nil;
}
- (NSString *)tableView:(UITableView *)tableView titleForFooterInSection:(NSInteger)section {
    if (section == 1) return localize(@"仅自动清理正常结束的记录。异常和中断日志保留到手动删除。分享前请检查个人信息。",nil);
    if (section == 2 && !self.records.count) return localize(@"暂无游戏启动记录",nil);
    return nil;
}
- (UITableViewCell *)tableView:(UITableView *)tableView cellForRowAtIndexPath:(NSIndexPath *)index {
    UITableViewCell *cell = [[UITableViewCell alloc] initWithStyle:index.section==2 ? UITableViewCellStyleSubtitle : UITableViewCellStyleValue1 reuseIdentifier:nil];
    cell.accessoryType = UITableViewCellAccessoryDisclosureIndicator;
    cell.textLabel.numberOfLines = cell.detailTextLabel.numberOfLines = 0;
    if (!index.section) {
        cell.textLabel.text = localize(@"当前启动器日志",nil);
        cell.imageView.image = [UIImage pj_symbolNamed:@"doc.text"];
    } else if (index.section==1 && !index.row) {
        cell.textLabel.text = localize(@"自动删除正常日志",nil);
        UISwitch *toggle = [UISwitch new]; toggle.on = PJGameLogs.automatic;
        [toggle addTarget:self action:@selector(toggle:) forControlEvents:UIControlEventValueChanged];
        cell.accessoryView = toggle;
        cell.selectionStyle = UITableViewCellSelectionStyleNone;
    } else if (index.section==1) {
        cell.textLabel.text = localize(@"保留时间",nil);
        cell.detailTextLabel.text = [NSString stringWithFormat:localize(@"%ld 天",nil),(long)PJGameLogs.days];
    } else {
        NSDictionary *item = self.records[index.row];
        BOOL ok = [item[@"status"] isEqual:@"ok"];
        cell.imageView.image = [UIImage pj_symbolNamed:ok ? @"checkmark.circle" : @"exclamationmark.triangle"];
        cell.imageView.tintColor = ok ? UIColor.systemGreenColor : UIColor.systemOrangeColor;
        cell.textLabel.text = item[@"name"];
        NSString *date = [NSDateFormatter localizedStringFromDate:item[@"date"] dateStyle:NSDateFormatterMediumStyle timeStyle:NSDateFormatterMediumStyle];
        NSString *size = [NSByteCountFormatter stringFromByteCount:[item[@"size"] longLongValue] countStyle:NSByteCountFormatterCountStyleFile];
        cell.detailTextLabel.text = [NSString stringWithFormat:@"%@ · %@\n%@",date,size,item[@"reason"] ?: localize(ok ? @"正常结束" : @"运行中",nil)];
    }
    return cell;
}
- (void)toggle:(UISwitch *)sender {
    [PJGameLogs configureDays:PJGameLogs.days automatic:sender.on];
    [self refreshRecords];
}
- (void)tableView:(UITableView *)tableView didSelectRowAtIndexPath:(NSIndexPath *)index {
    [tableView deselectRowAtIndexPath:index animated:YES];
    if (index.section != 1) {
        self.openLog(index.section ? self.records[index.row][@"path"] : [@(PocketJGetEnv("POCKETJ_HOME")) stringByAppendingPathComponent:@"latestlog.txt"]);
        return;
    }
    if (!index.row) return;
    UIAlertController *picker = [UIAlertController alertControllerWithTitle:localize(@"保留时间",nil) message:localize(@"开启自动删除时，超过所选天数的正常日志将立即清理。",nil) preferredStyle:UIAlertControllerStyleActionSheet];
    for (NSNumber *days in @[@1,@3,@7,@14,@30,@90]) {
        [picker addAction:[UIAlertAction actionWithTitle:[NSString stringWithFormat:localize(@"%ld 天",nil),days.longValue] style:UIAlertActionStyleDefault handler:^(UIAlertAction *action) {
            [PJGameLogs configureDays:days.integerValue automatic:PJGameLogs.automatic];
            [self refreshRecords];
        }]];
    }
    [picker addAction:[UIAlertAction actionWithTitle:localize(@"取消",nil) style:UIAlertActionStyleCancel handler:nil]];
    picker.popoverPresentationController.sourceView = tableView;
    picker.popoverPresentationController.sourceRect = [tableView rectForRowAtIndexPath:index];
    [self presentViewController:picker animated:YES completion:nil];
}
- (UISwipeActionsConfiguration *)tableView:(UITableView *)tableView trailingSwipeActionsConfigurationForRowAtIndexPath:(NSIndexPath *)index {
    if (index.section != 2) return nil;
    NSDictionary *entry = self.records[index.row];
    if ([entry[@"status"] isEqual:@"running"]) return nil;
    UIContextualAction *remove = [UIContextualAction contextualActionWithStyle:UIContextualActionStyleDestructive title:localize(@"删除",nil) handler:^(UIContextualAction *action,UIView *view,void (^done)(BOOL)) {
        done(NO);
        UIAlertController *alert = [UIAlertController alertControllerWithTitle:localize(@"删除这条日志？",nil) message:entry[@"name"] preferredStyle:UIAlertControllerStyleAlert];
        [alert addAction:[UIAlertAction actionWithTitle:localize(@"取消",nil) style:UIAlertActionStyleCancel handler:nil]];
        [alert addAction:[UIAlertAction actionWithTitle:localize(@"删除",nil) style:UIAlertActionStyleDestructive handler:^(UIAlertAction *choice) {
            NSError *error = nil;
            if (![PJGameLogs removeEntry:entry error:&error]) self.navigationItem.prompt = error.localizedDescription ?: localize(@"无法删除日志",nil);
            [self refreshRecords];
        }]];
        [self presentViewController:alert animated:YES completion:nil];
    }];
    UISwipeActionsConfiguration *actions = [UISwipeActionsConfiguration configurationWithActions:@[remove]];
    actions.performsFirstActionWithFullSwipe = NO;
    return actions;
}
@end
