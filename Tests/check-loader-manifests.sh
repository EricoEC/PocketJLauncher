#!/bin/bash
# Validate modern Forge/NeoForge installer formats without executing downloaded code.
set -euo pipefail
cd "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cat >"$work/check.m" <<'OBJC'
#import "PJLoaderInstallCoordinator.h"
#import "PJLoaderDependencies.h"
#include <assert.h>
int main(int argc, char **argv) { @autoreleasepool {
    NSDictionary *profile = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:@(argv[1])]);
    NSDictionary *version = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:@(argv[2])]);
    NSString *kind = [version[@"id"] hasPrefix:@"neoforge-"] ? @"neoforge" : @"forge";
    NSString *mc = profile[@"minecraft"];
    NSString *prefix = [kind isEqual:@"forge"] ? [mc stringByAppendingString:@"-forge-"] : @"neoforge-";
    assert([version[@"id"] hasPrefix:prefix]);
    NSString *build = [version[@"id"] substringFromIndex:prefix.length];
    NSDictionary *target = @{@"pocketjLoader":kind, @"pocketjMinecraftVersion":mc, @"pocketjLoaderVersion":build};
    PJLoaderInstallCoordinator *job = [[PJLoaderInstallCoordinator alloc] initAt:@(argv[3]) identity:@"fixture" profile:target repair:NO];
    assert([job recordInstaller:profile version:version error:NULL]);
    assert(job.invalidFile); // a receipt is not an installation
    NSArray *plan = PJLoaderDependencyPlan(@[profile,version], [NSSet setWithArray:[[NSString stringWithContentsOfFile:@(argv[4]) encoding:NSUTF8StringEncoding error:NULL] componentsSeparatedByString:@"\n"]]);
    assert(plan.count);
    for (NSDictionary *request in plan) assert(![request[@"path"] hasSuffix:@"-client.jar"]);
    NSLog(@"PASS: %@, %lu external dependencies (metadata only)",job.versionID,(unsigned long)plan.count);
} }
OBJC
clang -fobjc-arc -framework Foundation -INatives/installer "$work/check.m" Natives/installer/PJLoaderInstallCoordinator.m -o "$work/check"
[[ $# -gt 0 ]] || { echo 'Provide modern installer JAR paths'; exit 2; }
for jar in "$@"; do
  unzip -p "$jar" install_profile.json >"$work/profile"
  unzip -p "$jar" version.json >"$work/version"
  unzip -Z1 "$jar" >"$work/entries"
  "$work/check" "$work/profile" "$work/version" "$work" "$work/entries"
done
