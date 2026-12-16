#import "PJLoaderInstallCoordinator.h"
#import "PJLoaderDependencies.h"
#include <assert.h>
int main(int argc, char **argv) { @autoreleasepool {
    assert(argc == 3);
    NSString *root = @(argv[1]);
    NSDictionary *version = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:@"version.json"]);
    NSString *build = [version[@"id"] componentsSeparatedByString:@"-"].lastObject;
    NSDictionary *profile = @{@"pocketjLoader":@"forge", @"pocketjLoaderVersion":build, @"pocketjMinecraftVersion":@"1.21.11"};
    PJLoaderInstallCoordinator *job = [[PJLoaderInstallCoordinator alloc] initAt:root identity:@"qa" profile:profile repair:NO];
    assert([job matchesManifest:version]);
    NSMutableDictionary *wrong = version.mutableCopy;
    wrong[@"id"] = [job.versionID stringByAppendingString:@"0"];
    assert(![job matchesManifest:wrong]);
    wrong[@"id"] = job.versionID;
    wrong[@"inheritsFrom"] = @"1.21.1";
    assert(![job matchesManifest:wrong]);
    assert([version[@"arguments"][@"game"] containsObject:@"forge_client"]);
    NSArray *plan = PJLoaderDependencyPlan(@[PJLoaderJSONDictionary([NSData dataWithContentsOfFile:@"install_profile.json"]),PJLoaderJSONDictionary([NSData dataWithContentsOfFile:@"version.json"])], [NSSet setWithArray:[[NSString stringWithContentsOfFile:@"entries" encoding:NSUTF8StringEncoding error:nil] componentsSeparatedByString:@"\n"]]);
    assert(plan.count==58);
    for (NSDictionary *entry in plan) {
        assert(![entry[@"path"] hasSuffix:@"-client.jar"]);
        assert([NSFileManager.defaultManager fileExistsAtPath:[@"libraries" stringByAppendingPathComponent:entry[@"path"]]]);
    }
    if (!strcmp(argv[2],"start")) {
        assert([job recordInstaller:PJLoaderJSONDictionary([NSData dataWithContentsOfFile:@"install_profile.json"]) version:version error:nil]);
        assert(job.invalidFile && [job checkpoint:@"patch" error:nil]);
        assert(![PJLoaderInstallCoordinator resumeAt:root identity:@"another instance"]);
        NSString *dir = [job stagingDirectory:nil]; assert(dir);
        puts(dir.fileSystemRepresentation);
    } else if (!strcmp(argv[2],"verify")) {
        job = [PJLoaderInstallCoordinator resumeAt:root identity:@"qa"];
        assert([job.job[@"stage"] isEqual:@"patch"]);
        NSString *issue = job.invalidFile;
        if (issue) { NSLog(@"Invalid: %@",issue); return 1; }
        [job clear]; assert(![PJLoaderInstallCoordinator resumeAt:root identity:@"qa"]);
    } else if (!strcmp(argv[2],"reuse")) {
        assert(!job.invalidFile);
    } else { assert(job.invalidFile); }
    return 0;
} }
