import {execFileSync} from 'node:child_process';
import assert from 'node:assert/strict';
import {readFileSync, mkdtempSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const root = fileURLToPath(new URL('..', import.meta.url));
const dir = mkdtempSync(join(tmpdir(), 'pj-loader-picker-'));
try {
    const fixture = join(dir, 'test.m');
    const binary = join(dir, 'test');
    writeFileSync(fixture, String.raw`
#import "installer/FabricUtils.h"
#import "PocketJSourceRegistry.h"
static NSMutableDictionary *prefs;
id getPrefObject(NSString *key) { return prefs[key]; }
void setPrefObject(NSString *key, id value) { prefs[key] = value; }
BOOL getPrefBool(NSString *key) { return [prefs[key] boolValue]; }
static NSMutableArray *requests;
@interface MetadataProtocol : NSURLProtocol
@end
@implementation MetadataProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)stopLoading {}
- (void)startLoading {
    NSURL *url = self.request.URL;
    [requests addObject:url.absoluteString];
    NSString *version = [url.host isEqual:@"maven.neoforged.net"] ? @"26.1.2.3-beta" : @"21.1.21";
    NSString *xml = [NSString stringWithFormat:@"<metadata><versioning><versions><version>%@</version></versions></versioning></metadata>", version];
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:200 HTTPVersion:nil headerFields:nil];
    [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
    [self.client URLProtocol:self didLoadData:[xml dataUsingEncoding:NSUTF8StringEncoding]];
    [self.client URLProtocolDidFinishLoading:self];
}
@end
static void checkFetch(PJSourceMode mode, NSArray *expected) {
    PocketJSourceRegistry.shared.mode = mode;
    requests = [NSMutableArray array];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [FabricUtils fetchLoaderVersionsFor:@"neoforge" minecraftVersion:@"latest-release" completion:^(NSArray *versions, NSError *error) {
        NSCAssert(!error && [versions isEqual:@[@"26.1.2.3-beta"]], @"fetch failed: %@", error);
        dispatch_semaphore_signal(done);
    }];
    NSCAssert(!dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 5*NSEC_PER_SEC)), @"timeout");
    NSCAssert([requests isEqual:expected], @"wrong route: %@", requests);
}
@interface FabricUtils (Testing)
+ (NSArray *)versionsFromLoaderJSON:(id)json;
+ (NSArray *)versionsFromMavenMetadata:(NSData *)data loader:(NSString *)loader minecraftVersion:(NSString *)minecraftVersion;
@end
static NSArray *maven(NSString *xml, NSString *loader, NSString *mc) {
    return [FabricUtils versionsFromMavenMetadata:[xml dataUsingEncoding:NSUTF8StringEncoding] loader:loader minecraftVersion:mc];
}
int main(void) {
    @autoreleasepool {
        NSArray *json = @[@{@"loader":@{@"version":@"0.20.1",@"stable":@YES}},
            @{@"loader":@{@"version":@"0.19.0-beta.2"}}, @{@"loader":@{@"version":@"0.20.1"}},
            @{@"loader":@{@"version":@"../wrong"}}, @{@"loader":@{@"version":NSNull.null}}, NSNull.null];
        NSCAssert(([ [FabricUtils versionsFromLoaderJSON:json] isEqual:@[@"0.20.1", @"0.19.0-beta.2"] ]), @"Fabric/Quilt versions");
        NSCAssert([FabricUtils versionsFromLoaderJSON:@{}] == nil, @"invalid payload");
        NSString *forge = @"<version>1.20.1-47.1.0</version><version>1.20.10-99.0.0</version><version>1.20.1-47.4.20</version>";
        NSCAssert(([maven(forge,@"forge",@"1.20.1") isEqual:@[@"47.4.20",@"47.1.0"]]), @"Forge exact MC, newest first");
        NSString *neo = @"<version>21.11.1-beta</version><version>21.1.1</version><version>26.3.0.2</version><version>26.3.1.5</version><version>21.0.3</version><version>26.3.0.0-alpha.1+snapshot-1</version>";
        NSCAssert(([maven(neo,@"neoforge",@"1.21.11") isEqual:@[@"21.11.1-beta"]]), @"NeoForge 1.x");
        NSCAssert(([maven(neo,@"neoforge",@"26.3") isEqual:@[@"26.3.0.2"]]), @"NeoForge 26.x");
        NSCAssert(([maven(neo,@"neoforge",@"1.21") isEqual:@[@"21.0.3"]]), @"zero patch");
        NSCAssert(([maven(neo,@"neoforge",@"26.3.1") isEqual:@[@"26.3.1.5"]]), @"explicit patch");
        NSCAssert(([maven(neo,@"neoforge",@"26.3-snapshot-1") isEqual:@[@"26.3.0.0-alpha.1+snapshot-1"]]), @"snapshot");
        prefs = [@{@"internal.latest_version.release": @"26.1.2"} mutableCopy];
        [NSURLProtocol registerClass:MetadataProtocol.class];
        NSString *official = @"https://maven.neoforged.net/releases/net/neoforged/neoforge/maven-metadata.xml";
        NSString *mirror = @"https://bmclapi2.bangbang93.com/maven/net/neoforged/neoforge/maven-metadata.xml";
        checkFetch(PJSourceModeMirror, @[mirror, official]);
        checkFetch(PJSourceModeOfficial, @[official]);
        checkFetch(PJSourceModeOfficial, @[]); // warm cache: zero requests
        NSCAssert(!maven(neo,@"neoforge",@"1.20.1").count, @"no compatible builds");
    }
}
`);
    execFileSync('xcrun', ['--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks', '-framework', 'Foundation', '-I', join(root, 'Natives'), fixture, join(root, 'Natives/PocketJEnvironment.c'), join(root, 'Natives/PocketJSourceRegistry.m'), join(root, 'Natives/installer/FabricUtils.m'), '-o', binary], {stdio: 'inherit'});
    execFileSync(binary, {stdio: 'inherit'});
    const ui = readFileSync(join(root, 'Natives/LauncherProfilesViewController.m'), 'utf8');
    const swipe = ui.slice(ui.indexOf('trailingSwipeActionsConfigurationForRowAtIndexPath:'), ui.indexOf('    deleteAction.image'));
    assert.match(swipe, /instanceName = self\.instanceNames\[indexPath.row\][\s\S]*completionHandler\(NO\)[\s\S]*confirmDeletionOfInstanceNamed:instanceName/);
    assert.doesNotMatch(swipe.slice(swipe.indexOf('handler:')), /indexPath|deleteInstanceAtPath:/);
    const confirm = ui.slice(ui.indexOf('- (void)confirmDeletionOfInstanceNamed:'), ui.indexOf('- (UITableViewCellEditingStyle)tableView:'));
    assert.match(confirm, /UIAlertControllerStyleAlert[\s\S]*UIAlertActionStyleDestructive[\s\S]*handler:[\s\S]*current\[NSFileSystemFileNumber\][\s\S]*deleteInstanceAtPath:deletePath/);
    assert.match(confirm, /UIAlertActionStyleCancel handler:nil/);
    assert.equal(ui.match(/deleteInstanceAtPath:/g)?.length, 1);
    console.log('Loader picker metadata, source fallback and instance deletion UI contract tests passed');
} finally {
    rmSync(dir, {recursive: true, force: true});
}
