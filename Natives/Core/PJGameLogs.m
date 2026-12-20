#import "PJGameLogs.h"
#import "../PocketJCrashDiagnostics.h"

@implementation PJGameLogs
static NSString *folder, *latest, *session;
static NSString *const lastKey = @"pj.gameLog.latest";
static NSFileManager *files(void) { return NSFileManager.defaultManager; }
static NSString *path(NSString *key, NSString *ext) {
    return [folder stringByAppendingPathComponent:[key stringByAppendingPathExtension:ext]];
}
+ (NSInteger)days {
    NSInteger value = [NSUserDefaults.standardUserDefaults integerForKey:@"pj.gameLog.days"];
    return value > 0 ? value : 7;
}
+ (BOOL)automatic { return ![NSUserDefaults.standardUserDefaults boolForKey:@"pj.gameLog.keepAll"]; }
+ (void)configureDays:(NSInteger)days automatic:(BOOL)enabled {
    [NSUserDefaults.standardUserDefaults setInteger:MAX(1,days) forKey:@"pj.gameLog.days"];
    [NSUserDefaults.standardUserDefaults setBool:!enabled forKey:@"pj.gameLog.keepAll"];
    [self prune];
}
+ (NSDictionary *)entry:(NSString *)key {
    if (!folder || ![[NSUUID alloc] initWithUUIDString:key ?: @""]) return nil;
    NSString *log = path(key,@"txt");
    NSDictionary *attrs = [files() attributesOfItemAtPath:log error:nil];
    if (![attrs.fileType isEqual:NSFileTypeRegular]) return nil;
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:path(key,@"plist")];
    if (![info[@"date"] isKindOfClass:NSDate.class]) return nil;
    info[@"path"] = log; info[@"id"] = key; info[@"size"] = @(attrs.fileSize);
    return info;
}
+ (NSArray *)entries {
    NSMutableArray *result = [NSMutableArray array];
    for (NSString *file in [files() contentsOfDirectoryAtPath:folder error:nil]) {
        if (![file.pathExtension isEqual:@"plist"]) continue;
        NSDictionary *item = [self entry:file.stringByDeletingPathExtension];
        if (item) [result addObject:item];
    }
    return [result sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"date" ascending:NO]]];
}
+ (NSDictionary *)lastProblem {
    NSDictionary *item = [self entry:[NSUserDefaults.standardUserDefaults stringForKey:lastKey]];
    if (!item || [item[@"status"] isEqual:@"ok"] || [item[@"id"] isEqual:session]) return nil;
    return item;
}
+ (BOOL)removeEntry:(NSDictionary *)entry error:(NSError **)error {
    NSString *key = entry[@"id"];
    if ([key isEqual:session] || ![self entry:key]) return NO;
    if (![files() removeItemAtPath:path(key,@"txt") error:error]) return NO;
    [files() removeItemAtPath:path(key,@"plist") error:nil];
    return YES;
}
+ (void)prune {
    if (!self.automatic) return;
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-86400.0*self.days];
    for (NSDictionary *entry in self.entries)
        if ([entry[@"status"] isEqual:@"ok"] && [entry[@"date"] compare:cutoff] == NSOrderedAscending)
            [self removeEntry:entry error:nil];
}
+ (void)classify:(NSString *)key {
    NSString *record = path(key,@"plist");
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:record];
    if (!info) return;
    NSString *tail = [PocketJCrashDiagnostics tailAtPath:path(key,@"txt") limit:1024*1024];
    BOOL crash = [tail containsString:@"---- Minecraft Crash Report ----"] || [tail containsString:@"A fatal error has been detected"] ||
        [tail containsString:@" stage=failed "] || [tail containsString:@"abort() called"] ||
        [tail rangeOfString:@"exit[(]-?[1-9][0-9]*[)] called" options:NSRegularExpressionSearch].location != NSNotFound;
    BOOL normal = [tail containsString:@"exit(0) called"] || [tail containsString:@" stage=exited "];
    if (crash || [info[@"status"] isEqual:@"failed"]) {
        info[@"status"] = @"failed";
        NSDictionary *hint = [PocketJCrashDiagnostics analyze:tail];
        info[@"reason"] = [hint[@"kind"] isEqual:@"unknown"] ? @"游戏异常退出" : hint[@"title"];
    } else if (normal || [info[@"status"] isEqual:@"ok"]) {
        info[@"status"] = @"ok";
        [info removeObjectForKey:@"reason"];
    } else {
        info[@"status"] = @"interrupted";
        info[@"reason"] = @"游戏中断，未记录退出原因";
    }
    [info writeToFile:record atomically:YES];
}
+ (void)prepareInHome:(NSString *)home {
    folder = [home stringByAppendingPathComponent:@"GameLogs"];
    latest = [home stringByAppendingPathComponent:@"latestlog.txt"];
    session = nil;
    if ([files() destinationOfSymbolicLinkAtPath:folder error:nil] || ![files() createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:@{NSFileProtectionKey:NSFileProtectionCompleteUntilFirstUserAuthentication} error:nil]) { folder = nil; return; }
    [[NSURL fileURLWithPath:folder] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    // Import both rotating files once, before the launcher rotates them again.
    if (![defaults boolForKey:@"pj.gameLog.imported"]) {
        for (NSString *name in @[@"latestlog.old.txt", @"latestlog.txt"]) {
            NSString *src = [home stringByAppendingPathComponent:name];
            NSDictionary *attrs = [files() attributesOfItemAtPath:src error:nil];
            if (![attrs.fileType isEqual:NSFileTypeRegular]) continue;
            NSString *text = [PocketJCrashDiagnostics tailAtPath:src limit:1024*1024];
            if (![text containsString:@"[Startup] session="] && ![text containsString:@"Minecraft Crash Report"] && ![text containsString:@"Launching Minecraft "]) continue;
            NSString *key = NSUUID.UUID.UUIDString;
            if (![files() linkItemAtPath:src toPath:path(key,@"txt") error:nil]) continue;
            [@{@"date":attrs.fileModificationDate,@"name":@"Minecraft",@"status":@"running"} writeToFile:path(key,@"plist") atomically:YES];
            [self classify:key];
            [defaults setObject:key forKey:lastKey];
        }
        [defaults setBool:YES forKey:@"pj.gameLog.imported"];
    }
    for (NSDictionary *item in self.entries) if ([item[@"status"] isEqual:@"running"]) [self classify:item[@"id"]];
    [self prune];
}
+ (void)beginVersion:(NSString *)version instance:(NSString *)instance {
    if (!folder || session || ![[files() attributesOfItemAtPath:latest error:nil].fileType isEqual:NSFileTypeRegular]) return;
    NSString *key = NSUUID.UUID.UUIDString;
    // Same volume: preserve the already-written prelude and all future writes,
    // even when iOS kills the JVM without running an exit handler.
    if (![files() linkItemAtPath:latest toPath:path(key,@"txt") error:nil]) return;
    NSDictionary *info = @{@"date":NSDate.date,@"name":[NSString stringWithFormat:@"%@ · %@",instance ?: @"Minecraft",version ?: @""],@"status":@"running"};
    if (![info writeToFile:path(key,@"plist") atomically:YES]) { [files() removeItemAtPath:path(key,@"txt") error:nil]; return; }
    session = key;
    [NSUserDefaults.standardUserDefaults setObject:key forKey:lastKey];
}
+ (void)finishWithCode:(int)code {
    if (!session) return;
    NSString *record = path(session,@"plist");
    NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:record];
    info[@"status"] = code ? @"failed" : @"ok";
    [info writeToFile:record atomically:YES];
    // Detach completed records so later launcher output or another attempt in
    // this process cannot modify history. Keep the crash-safe link on failure.
    NSString *log = path(session,@"txt");
    NSString *snapshot = path(session,@"snapshot");
    if ([files() copyItemAtPath:log toPath:snapshot error:nil]) {
        rename(snapshot.fileSystemRepresentation, log.fileSystemRepresentation);
        [files() removeItemAtPath:snapshot error:nil];
    }
    [self classify:session];
    session = nil;
}
@end
