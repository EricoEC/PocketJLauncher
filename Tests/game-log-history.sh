#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
build=$(mktemp -d); trap 'rm -rf "$build"' EXIT
cat > "$build/history.m" <<'M'
#import "Core/PJGameLogs.h"
#include <assert.h>
int main(int argc,char **argv) { @autoreleasepool {
    NSString *dir = @(argv[1]);
    NSString *latest = [dir stringByAppendingPathComponent:@"latestlog.txt"];
    NSString *prior = @"[Startup] session=1 stage=failed elapsed=20\nFailed to create mod instance. ModID: physicsmod\nexit(-1) called";
    assert([prior writeToFile:latest atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    [PJGameLogs prepareInHome:dir];
    assert(PJGameLogs.days == 7 && PJGameLogs.automatic);
    NSDictionary *old = PJGameLogs.lastProblem;
    assert([old[@"reason"] containsString:@"Physics Mod"]);
    assert([@"preamble\n" writeToFile:latest atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    [PJGameLogs beginVersion:@"1.20.1" instance:@"Test"];
    NSFileHandle *h = [NSFileHandle fileHandleForWritingAtPath:latest];
    [h seekToEndOfFile]; [h writeData:[@"exit(0) called" dataUsingEncoding:NSUTF8StringEncoding]]; [h closeFile];
    [PJGameLogs prepareInHome:dir];
    assert(!PJGameLogs.lastProblem && PJGameLogs.entries.count == 2);
    NSDictionary *ok = nil;
    for (NSDictionary *item in PJGameLogs.entries) if ([item[@"status"] isEqual:@"ok"]) ok = item;
    assert(ok);
    assert([[NSString stringWithContentsOfFile:ok[@"path"] encoding:NSUTF8StringEncoding error:nil] isEqual:@"preamble\nexit(0) called"]);
    assert([[NSString stringWithContentsOfFile:old[@"path"] encoding:NSUTF8StringEncoding error:nil] isEqual:prior]);
    for (NSDictionary *e in PJGameLogs.entries) {
        NSString *p = [[e[@"path"] stringByDeletingPathExtension] stringByAppendingPathExtension:@"plist"];
        NSMutableDictionary *info = [NSMutableDictionary dictionaryWithContentsOfFile:p];
        info[@"date"] = [NSDate dateWithTimeIntervalSinceNow:-8*86400]; assert([info writeToFile:p atomically:YES]);
    }
    [PJGameLogs configureDays:1 automatic:NO]; assert(PJGameLogs.entries.count == 2);
    [PJGameLogs configureDays:30 automatic:YES]; assert(PJGameLogs.entries.count == 2);
    [PJGameLogs configureDays:7 automatic:YES]; assert(PJGameLogs.entries.count == 1);
    assert([@"killed" writeToFile:latest atomically:YES encoding:NSUTF8StringEncoding error:nil]);
    [PJGameLogs beginVersion:@"26.3" instance:@"Test"];
    [PJGameLogs prepareInHome:dir];
    assert([PJGameLogs.lastProblem[@"status"] isEqual:@"interrupted"]);
    assert([PJGameLogs removeEntry:PJGameLogs.lastProblem error:nil]);
    assert(!PJGameLogs.lastProblem);
    assert([PJGameLogs removeEntry:old error:nil] && !PJGameLogs.entries.count);
    puts("PASS: import, full capture, clean exit, retention, interrupted launch and manual deletion");
} }
M
clang -fobjc-arc -framework Foundation -INatives "$build/history.m" Natives/Core/PJGameLogs.m Natives/PocketJCrashDiagnostics.m -o "$build/history-$RANDOM"
"$build"/history-* "$build"
