#import "PJLoaderInstallCoordinator.h"
#import "PJLoaderDependencies.h"
#include <assert.h>

// Run against disposable real installer outputs, never the user's game directory.
int main(int argc, char **argv) { @autoreleasepool {
    assert(argc == 2);
    NSString *root = @(argv[1]);
    NSDictionary *(^readJSON)(NSString *) = ^NSDictionary *(NSString *rel) {
        return PJLoaderJSONDictionary([NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:rel]]);
    };
    NSDictionary *installer = readJSON(@"install_profile.json"), *manifest = readJSON(@"version.json");
    NSString *mc = installer[@"minecraft"], *vid = manifest[@"id"];
    BOOL neo = [vid hasPrefix:@"neoforge-"];
    NSString *build = [vid substringFromIndex:neo ? @"neoforge-".length : mc.length + @"-forge-".length];
    NSDictionary *target = @{@"pocketjLoader":neo ? @"neoforge" : @"forge",@"pocketjLoaderVersion":build,@"pocketjMinecraftVersion":mc};
    PJLoaderInstallCoordinator *job = [[PJLoaderInstallCoordinator alloc] initAt:root identity:@"test" profile:target repair:NO];
    assert([job recordInstaller:installer version:manifest error:NULL]);
    NSDictionary *mapping = PJLoaderMapping(installer, readJSON([NSString stringWithFormat:@"versions/%1$@/%1$@.json",mc]));
    if (neo) {
        assert(mapping && [NSFileManager.defaultManager fileExistsAtPath:[[root stringByAppendingPathComponent:@"libraries"] stringByAppendingPathComponent:mapping[@"path"]]]);
    } else assert(!mapping);
    assert([job checkpoint:@"patch" error:NULL]);
    job = [PJLoaderInstallCoordinator resumeAt:root identity:@"test"];
    assert(job);
    NSString *issue = job.invalidFile;
    if (issue) { NSLog(@"FAIL: %@: %@",vid,issue); return 1; }
    [job clear];
    assert(!job.invalidFile);
    NSLog(@"PASS: %@ exact output accepted on resume and reuse",vid);
} }
