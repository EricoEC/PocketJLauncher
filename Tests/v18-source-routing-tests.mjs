import assert from 'node:assert/strict';
import http from 'node:http';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync, spawn } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-source-routing-'));

// Track headers observed by the cross-origin server during multi-hop 302 redirect tests.
const serverBObservedHeaders = [];

function startServer(handler) {
    return new Promise((resolve) => {
        const server = http.createServer(handler);
        server.listen(0, '127.0.0.1', () => {
            const addr = server.address();
            resolve({ server, port: addr.port });
        });
    });
}

// Local Server B: cross-origin redirect target (different port = different origin).
const serverB = await startServer((req, res) => {
    serverBObservedHeaders.push({ url: req.url, headers: { ...req.headers } });
    if (req.url === '/final-ok') {
        res.writeHead(200, { 'Content-Type': 'application/octet-stream' });
        res.end(Buffer.alloc(2048, 0x42));
        return;
    }
    res.writeHead(404, { 'Content-Type': 'text/plain' });
    res.end('not found');
});

// Local Server A: fault injection server (multi-hop 302, 200 HTML trap, 404, slow trickle).
const serverA = await startServer((req, res) => {
    if (req.url === '/hop1') {
        res.writeHead(302, { Location: `http://127.0.0.1:${serverA.port}/hop2` });
        res.end();
        return;
    }
    if (req.url === '/hop2') {
        res.writeHead(302, { Location: `http://127.0.0.1:${serverB.port}/final-ok` });
        res.end();
        return;
    }
    if (req.url === '/html-trap') {
        res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8' });
        res.end('<html><body>502 Bad Gateway</body></html>');
        return;
    }
    if (req.url === '/trickle') {
        res.writeHead(200, { 'Content-Type': 'application/octet-stream' });
        res.write(Buffer.from('A'));
        const timer = setInterval(() => {
            if (res.writableEnded || res.destroyed) {
                clearInterval(timer);
                return;
            }
            res.write(Buffer.from('B'));
        }, 500);
        req.on('close', () => clearInterval(timer));
        return;
    }
    res.writeHead(404);
    res.end();
});

const harness = `
#include <assert.h>
#include <stdio.h>
#import <Foundation/Foundation.h>
#import "PocketJSourceRegistry.h"

static NSMutableDictionary *gPrefs;
id getPrefObject(NSString *key) { return gPrefs[key]; }
void setPrefObject(NSString *key, id value) {
    if (!gPrefs) gPrefs = [NSMutableDictionary dictionary];
    if (value) gPrefs[key] = value; else [gPrefs removeObjectForKey:key];
}
BOOL getPrefBool(NSString *key) { return [gPrefs[key] boolValue]; }

@interface PJRedirectCheckDelegate : NSObject <NSURLSessionTaskDelegate, NSURLSessionDataDelegate>
@property(nonatomic, strong) PocketJSourceRegistry *registry;
@property(nonatomic, strong) NSURLRequest *originalRequest;
@property(nonatomic) NSInteger finalStatus;
@property(nonatomic, strong) NSMutableData *received;
@property(nonatomic) BOOL done;
@end

@implementation PJRedirectCheckDelegate
- (void)URLSession:(NSURLSession *)session
              task:(NSURLSessionTask *)task
willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request
 completionHandler:(void (^)(NSURLRequest * _Nullable))completionHandler {
    NSURLRequest *safe = [self.registry sanitizedRedirectRequest:request fromOriginalRequest:self.originalRequest];
    completionHandler(safe);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)dataTask didReceiveData:(NSData *)data {
    [self.received appendData:data];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error {
    if ([task.response isKindOfClass:NSHTTPURLResponse.class]) {
        self.finalStatus = [(NSHTTPURLResponse *)task.response statusCode];
    }
    self.done = YES;
}
@end

static void waitUntil(BOOL (^predicate)(void), NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0) {
        if (predicate()) return;
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
}

int main(void) {
    @autoreleasepool {
        gPrefs = [NSMutableDictionary dictionary];
        PocketJSourceRegistry *reg = PocketJSourceRegistry.shared;
        [reg resetHealthStateForTesting];
        [reg setNetworkEnvironmentOverrideForTesting:@"wifi:10.0.0"];

        /* 1. Startup warmUpIfNeeded must NOT auto-run a full speed test (13.2). */
        [reg warmUpIfNeeded];
        assert(!reg.probing);

        /* 2. Legacy "official" preference stays strict official-only after migration (7.5). */
        setPrefObject(@"network.source", @"official");
        assert(reg.mode == PJSourceModeOfficial);
        assert(reg.strictOfficialOnly == YES);
        NSArray<NSString *> *strictBases = [reg candidateBasesFor:@"minecraft-libraries"];
        assert(strictBases.count == 1);
        assert([strictBases.firstObject isEqualToString:@"https://libraries.minecraft.net"]);

        /* 3. OfficialPreferred puts official first, mirror as fallback; switches on official cooldown. */
        reg.mode = PJSourceModeOfficialPreferred;
        assert(reg.strictOfficialOnly == NO);
        NSArray<NSString *> *offPref = [reg candidateBasesFor:@"minecraft-libraries"];
        assert(offPref.count >= 2);
        assert([offPref.firstObject isEqualToString:@"https://libraries.minecraft.net"]);
        assert([offPref[1] containsString:@"bmclapi2.bangbang93.com"]);

        /* 4. Mirror preferred puts verified mirrors first and keeps official fallback;
              unsupported mirror resources still use official. */
        reg.mode = PJSourceModeMirror;
        NSArray<NSString *> *mirrorFirst = [reg candidateBasesFor:@"minecraft-libraries"];
        assert(mirrorFirst.count >= 2);
        assert([mirrorFirst.firstObject containsString:@"bmclapi2.bangbang93.com"]);
        assert([mirrorFirst.lastObject isEqualToString:@"https://libraries.minecraft.net"]);
        NSArray<NSString *> *cdnOnly = [reg candidateBasesFor:@"modrinth-cdn"];
        assert(cdnOnly.count == 2);
        assert([cdnOnly.firstObject isEqualToString:@"https://mod.mcimirror.top"]);
        NSURL *jar = [NSURL URLWithString:@"https://cdn.modrinth.com/data/a/versions/b/sodium%2Bmc.jar"];
        NSArray *files = [reg candidateURLsForURL:jar identifier:nil];
        assert([[[files firstObject] absoluteString] isEqual:@"https://mod.mcimirror.top/data/a/versions/b/sodium%2Bmc.jar"]);
        assert([[files lastObject] isEqual:jar]);
        NSURL *cf = [NSURL URLWithString:@"https://mediafilez.forgecdn.net/files/123/456/a.jar"];
        assert([reg candidateURLsForURL:cf identifier:nil].count == 2);
        NSURL *versionJSON = [NSURL URLWithString:@"https://piston-meta.mojang.com/v1/packages/abc/29.json"];
        assert([reg candidateURLsForURL:versionJSON identifier:nil].count == 2);

        /* 5. Automatic cold-start uses reliable baseline (official first, not blind mirror-first)
              while keeping mirrors in pool for fallback (7.1). */
        reg.mode = PJSourceModeAutomatic;
        NSArray<NSString *> *autoCold = [reg candidateBasesFor:@"minecraft-libraries"];
        assert(autoCold.count >= 2);
        assert([autoCold.firstObject isEqualToString:@"https://libraries.minecraft.net"]);

        /* 6. Shared mirror host disambiguation by host + path + Maven namespace (A12 / 7.2). */
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://bmclapi2.bangbang93.com/maven/net/minecraftforge/forge/1.20.1/forge.jar"]]
            isEqualToString:@"minecraft-forge"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://bmclapi2.bangbang93.com/maven/net/neoforged/neoforge/21.1/nf.jar"]]
            isEqualToString:@"minecraft-neoforge"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://bmclapi2.bangbang93.com/maven/net/fabricmc/fabric-loader/0.16.9/fl.jar"]]
            isEqualToString:@"minecraft-fabric-maven"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://bmclapi2.bangbang93.com/maven/com/mojang/brigadier/1.0.18/b.jar"]]
            isEqualToString:@"minecraft-libraries"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://bmclapi2.bangbang93.com/assets/b6/b62ca8"]]
            isEqualToString:@"minecraft-assets"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://bmclapi2.bangbang93.com/v1/objects/0c3ec/client.jar"]]
            isEqualToString:@"minecraft-client"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://piston-meta.mojang.com/mc/game/version_manifest_v2.json"]]
            isEqualToString:@"minecraft-meta"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://piston-meta.mojang.com/v1/packages/abc/1.20.1.json"]]
            isEqualToString:@"minecraft-version-json"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://api.modrinth.com/v2/project/sodium"]]
            isEqualToString:@"modrinth"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://cdn.modrinth.com/data/AANobbMI/versions/1/sodium.jar"]]
            isEqualToString:@"modrinth-cdn"]);
        assert([[reg identifierForURL:[NSURL URLWithString:@"https://mediafilez.forgecdn.net/files/1/2/mod.jar"]]
            isEqualToString:@"curseforge-cdn"]);

        /* 7. Foreign domain with matching path prefix must NEVER be rewritten (7.3). */
        NSURL *foreignMaven = [NSURL URLWithString:@"https://evil.example/maven/com/foo/bar.jar"];
        NSArray<NSURL *> *foreignOut = [reg candidateURLsForURL:foreignMaven identifier:@"minecraft-libraries"];
        assert(foreignOut.count == 1);
        assert([foreignOut.firstObject.absoluteString isEqualToString:foreignMaven.absoluteString]);

        /* 8. Query parameters, special percent-encoding and fragment preserved verbatim (A11 / 7.3 / 16.2). */
        NSString *encodedURLStr = @"https://api.modrinth.com/v2/search?query=%E6%9C%BA%E6%A2%B0%2B%E5%8A%A8%E5%8A%9B&facets=%5B%5B%22versions%3A1.20.1%22%5D%5D&offset=20#page2";
        NSURL *encodedURL = [NSURL URLWithString:encodedURLStr];
        NSArray<NSURL *> *modrinthCands = [reg candidateURLsForURL:encodedURL identifier:@"modrinth"];
        assert(modrinthCands.count == 2);
        BOOL sawEncodedMirror = NO;
        for (NSURL *u in modrinthCands) {
            if ([u.host isEqualToString:@"mod.mcimirror.top"]) {
                sawEncodedMirror = YES;
                NSString *expected = @"https://mod.mcimirror.top/modrinth/v2/search?query=%E6%9C%BA%E6%A2%B0%2B%E5%8A%A8%E5%8A%9B&facets=%5B%5B%22versions%3A1.20.1%22%5D%5D&offset=20#page2";
                assert([u.absoluteString isEqualToString:expected]);
            }
        }
        assert(sawEncodedMirror);

        /* 9. Signed temporary URLs are never rewritten (7.3). */
        NSURL *s3Signed = [NSURL URLWithString:@"https://libraries.minecraft.net/com/foo/a.jar?X-Amz-Signature=deadbeef&X-Amz-Credential=abc"];
        assert([PocketJSourceRegistry isSignedTemporaryURL:s3Signed]);
        assert([reg candidateURLsForURL:s3Signed identifier:@"minecraft-libraries"].count == 1);
        NSURL *openBmclSigned = [NSURL URLWithString:@"https://bmclapi2.bangbang93.com/v1/objects/abc/client.jar?name=client.jar&s=abc123&e=mxo739mm"];
        assert([PocketJSourceRegistry isSignedTemporaryURL:openBmclSigned]);
        assert([reg candidateURLsForURL:openBmclSigned identifier:@"minecraft-client"].count == 1);

        /* 10. POST method + body preserved, sensitive headers stripped on mirrors & cross-origin (7.3). */
        NSMutableURLRequest *cfPost = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.curseforge.com/v1/mods/files?limit=50"]];
        cfPost.HTTPMethod = @"POST";
        cfPost.HTTPBody = [@"{\\"fileIds\\":[12345]}" dataUsingEncoding:NSUTF8StringEncoding];
        [cfPost setValue:@"secret-cf-key" forHTTPHeaderField:@"x-api-key"];
        [cfPost setValue:@"application/json" forHTTPHeaderField:@"Content-Type"];
        NSArray<NSURLRequest *> *cfReqs = [reg candidateRequestsForRequest:cfPost identifier:@"curseforge"];
        assert(cfReqs.count == 2);
        for (NSURLRequest *r in cfReqs) {
            assert([r.HTTPMethod isEqualToString:@"POST"]);
            assert([r.HTTPBody isEqualToData:cfPost.HTTPBody]);
            assert([r.URL.query isEqualToString:@"limit=50"]);
            assert([[r valueForHTTPHeaderField:@"Content-Type"] isEqualToString:@"application/json"]);
            if ([r.URL.host isEqualToString:@"api.curseforge.com"]) {
                assert([[r valueForHTTPHeaderField:@"x-api-key"] isEqualToString:@"secret-cf-key"]);
            } else {
                assert([r valueForHTTPHeaderField:@"x-api-key"] == nil);
            }
        }

        /* 11. Authenticated write request is NOT replayed to another origin. */
        NSMutableURLRequest *authWrite = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"https://api.modrinth.com/v2/project/test"]];
        authWrite.HTTPMethod = @"POST";
        [authWrite setValue:@"Bearer ms-token-secret" forHTTPHeaderField:@"Authorization"];
        NSArray<NSURLRequest *> *authReqs = [reg candidateRequestsForRequest:authWrite identifier:@"modrinth"];
        assert(authReqs.count == 1);
        assert([authReqs.firstObject.URL.host isEqualToString:@"api.modrinth.com"]);

        /* 12. Real health fallback scenarios (7.4 & 16.2):
               a) Mirror healthy & fast, official failing -> mirror moves first, official stays fallback. */
        NSURL *libOfficial = [NSURL URLWithString:@"https://libraries.minecraft.net/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"];
        NSURL *libMirror = [NSURL URLWithString:@"https://bmclapi2.bangbang93.com/maven/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"];
        [reg recordTransferSuccessForURL:libMirror identifier:@"minecraft-libraries"
                        firstByteLatency:0.08 throughputBytesPerSecond:8.0 * 1048576.0
                              httpStatus:200 hashVerified:YES];
        [reg recordTransferFailureForURL:libOfficial identifier:@"minecraft-libraries"
                              httpStatus:503 error:nil hashMismatch:NO];
        [reg recordTransferFailureForURL:libOfficial identifier:@"minecraft-libraries"
                              httpStatus:503 error:nil hashMismatch:NO];
        PJSourceHealthSnapshot *offSnap = [reg healthSnapshotForBase:@"https://libraries.minecraft.net" identifier:@"minecraft-libraries"];
        assert(offSnap.isCoolingDown == YES);
        NSArray<NSString *> *afterOffFail = [reg candidateBasesFor:@"minecraft-libraries"];
        assert([afterOffFail.firstObject containsString:@"bmclapi2.bangbang93.com"]);
        assert([afterOffFail.lastObject isEqualToString:@"https://libraries.minecraft.net"]);

        /*     b) OfficialPreferred also falls back to healthy mirror when official is cooling down. */
        reg.mode = PJSourceModeOfficialPreferred;
        assert([[reg candidateBasesFor:@"minecraft-libraries"].firstObject containsString:@"bmclapi2.bangbang93.com"]);
        reg.mode = PJSourceModeAutomatic;

        /*     c) Mirror returns 200 with bad hash -> penalized & cooled down, official recovers on success. */
        [reg recordTransferSuccessForURL:libOfficial identifier:@"minecraft-libraries"
                        firstByteLatency:0.15 throughputBytesPerSecond:4.0 * 1048576.0
                              httpStatus:200 hashVerified:YES];
        [reg recordTransferFailureForURL:libMirror identifier:@"minecraft-libraries"
                              httpStatus:200 error:nil hashMismatch:YES];
        PJSourceHealthSnapshot *badHashSnap = [reg healthSnapshotForBase:@"https://bmclapi2.bangbang93.com/maven" identifier:@"minecraft-libraries"];
        assert(badHashSnap.hashFailCount == 1);
        assert(badHashSnap.isCoolingDown == YES);
        assert([[reg candidateBasesFor:@"minecraft-libraries"].firstObject isEqualToString:@"https://libraries.minecraft.net"]);

        /*     d) Single-file HTTP 404 on mirror does NOT trip whole-source cooldown (6.5 / 16.2). */
        NSURL *forgeMirror = [NSURL URLWithString:@"https://bmclapi2.bangbang93.com/maven/net/minecraftforge/forge/missing.jar"];
        [reg recordTransferFailureForURL:forgeMirror identifier:@"minecraft-forge"
                              httpStatus:404 error:nil hashMismatch:NO];
        [reg recordTransferFailureForURL:forgeMirror identifier:@"minecraft-forge"
                              httpStatus:404 error:nil hashMismatch:NO];
        PJSourceHealthSnapshot *snap404 = [reg healthSnapshotForBase:@"https://bmclapi2.bangbang93.com/maven" identifier:@"minecraft-forge"];
        assert(snap404.isCoolingDown == NO);
        assert(snap404.lastHTTPStatus == 404);

        /*     e) Stale cached ranking pointing at a dead mirror is overridden by real failure. */
        [NSUserDefaults.standardUserDefaults setObject:@{@"minecraft-assets": @[@"https://bmclapi2.bangbang93.com/assets", @"https://resources.download.minecraft.net"]}
                                                forKey:@"pocketj.source.rank"];
        [NSUserDefaults.standardUserDefaults setDouble:[NSDate date].timeIntervalSince1970
                                                forKey:@"pocketj.source.rankDate"];
        NSURL *assetMirror = [NSURL URLWithString:@"https://bmclapi2.bangbang93.com/assets/b6/b62ca8"];
        [reg recordTransferFailureForURL:assetMirror identifier:@"minecraft-assets" httpStatus:502 error:nil hashMismatch:NO];
        [reg recordTransferFailureForURL:assetMirror identifier:@"minecraft-assets" httpStatus:502 error:nil hashMismatch:NO];
        assert([[reg candidateBasesFor:@"minecraft-assets"].firstObject isEqualToString:@"https://resources.download.minecraft.net"]);

        /* 13. API vs CDN health isolation (16.2): Modrinth API failure does NOT poison Modrinth CDN. */
        [reg recordTransferFailureForURL:[NSURL URLWithString:@"https://api.modrinth.com/v2/project/sodium"]
                              identifier:@"modrinth" httpStatus:503 error:nil hashMismatch:NO];
        [reg recordTransferFailureForURL:[NSURL URLWithString:@"https://api.modrinth.com/v2/project/sodium"]
                              identifier:@"modrinth" httpStatus:503 error:nil hashMismatch:NO];
        PJSourceHealthSnapshot *modApiSnap = [reg healthSnapshotForBase:@"https://api.modrinth.com" identifier:@"modrinth"];
        PJSourceHealthSnapshot *modCdnSnap = [reg healthSnapshotForBase:@"https://cdn.modrinth.com" identifier:@"modrinth-cdn"];
        assert(modApiSnap.isCoolingDown == YES);
        assert(modCdnSnap == nil || modCdnSnap.isCoolingDown == NO);

        /* 14. Wi-Fi to cellular transition isolates health buckets & flags cellular state (7.4 / 16.2). */
        assert(reg.isOnCellularNetwork == NO);
        [reg setNetworkEnvironmentOverrideForTesting:@"cellular:pdp_ip0"];
        assert(reg.isOnCellularNetwork == YES);
        PJSourceHealthSnapshot *cellSnap = [reg healthSnapshotForBase:@"https://bmclapi2.bangbang93.com/maven" identifier:@"minecraft-libraries"];
        assert(cellSnap == nil); // Wi-Fi hash failure cooldown does NOT pollute cellular bucket.

        /* 15. Provider temporary disable & overview aggregation (13.1). */
        NSArray<PJSourceProviderOverview *> *overviews = [reg providerOverviews];
        assert(overviews.count == 8);
        [reg setProviderKey:@"bmclapi" disabled:YES];
        assert([reg isProviderDisabled:@"bmclapi"]);
        NSArray<NSString *> *afterDisable = [reg candidateBasesFor:@"minecraft-libraries"];
        for (NSString *b in afterDisable) {
            assert(![b containsString:@"bmclapi2.bangbang93.com"]);
        }
        [reg setProviderKey:@"bmclapi" disabled:NO];

        /* 16. Multi-hop 302 cross-origin redirect strips sensitive headers via real local HTTP servers (16.2). */
        {
            NSURL *hopURL = [NSURL URLWithString:@"http://127.0.0.1:@@PORT_A@@/hop1"];
            NSMutableURLRequest *req = [NSMutableURLRequest requestWithURL:hopURL];
            [req setValue:@"super-secret-key" forHTTPHeaderField:@"x-api-key"];
            [req setValue:@"Bearer secret-token" forHTTPHeaderField:@"Authorization"];
            [req setValue:@"PocketJTest/1.8" forHTTPHeaderField:@"User-Agent"];

            PJRedirectCheckDelegate *del = [PJRedirectCheckDelegate new];
            del.registry = reg;
            del.originalRequest = req;
            del.received = [NSMutableData data];
            NSURLSession *session = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration
                                                                  delegate:del
                                                             delegateQueue:nil];
            [[session dataTaskWithRequest:req] resume];
            waitUntil(^BOOL{ return del.done; }, 10.0);
            [session invalidateAndCancel];
            assert(del.done);
            assert(del.finalStatus == 200);
            assert(del.received.length == 2048);
        }

        /* 17. Live on-demand single-provider probe (Modrinth API) reports latency, NOT fake bulk throughput (13.2). */
        [reg setNetworkEnvironmentOverrideForTesting:@"wifi:live-test"];
        __block BOOL liveProbeDone = NO;
        __block NSUInteger progressUpdates = 0;
        [reg probeProviderWithKey:@"modrinth" progress:^(NSString *providerKey) {
            if ([providerKey isEqualToString:@"modrinth"]) progressUpdates += 1;
        } completion:^{
            liveProbeDone = YES;
        }];
        waitUntil(^BOOL{ return liveProbeDone; }, 20.0);
        assert(liveProbeDone);
        assert(progressUpdates >= 1);
        PJSourceProviderOverview *modrinthOv = [reg providerOverviewForKey:@"modrinth"];
        assert(modrinthOv.hasMeasuredData == YES);
        assert(modrinthOv.apiOnly == YES);
        assert(modrinthOv.throughputBytesPerSecond == 0.0);
        if (modrinthOv.isAvailable) {
            assert(modrinthOv.latency > 0.0);
        }

        /* 18. On-demand full probe can be cancelled cleanly without hanging or crashing (13.2). */
        __block BOOL cancelDone = NO;
        [reg probeAllWithProgress:nil completion:^{ cancelDone = YES; }];
        [reg cancelProbing];
        waitUntil(^BOOL{ return cancelDone; }, 5.0);
        assert(!reg.probing);

        [reg resetHealthStateForTesting];
        puts("PASS: S3 source routing, security, health fallback, network buckets, redirect isolation and on-demand probes.");
    }
    return 0;
}
`;

try {
    const sourcePath = join(build, 'source-routing-tests.m');
    const binaryPath = join(build, 'source-routing-tests');
    writeFileSync(
        sourcePath,
        harness
            .replaceAll('@@PORT_A@@', String(serverA.port))
            .replaceAll('@@PORT_B@@', String(serverB.port))
    );

    execFileSync('xcrun', [
        '--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
        '-framework', 'Foundation', '-I', join(root, 'Natives'),
        join(root, 'Natives/PocketJEnvironment.c'),
        join(root, 'Natives/PocketJSourceRegistry.m'),
        sourcePath, '-o', binaryPath,
    ], { stdio: 'inherit' });

    await new Promise((resolve, reject) => {
        const child = spawn(binaryPath, [], { stdio: 'inherit' });
        child.on('error', reject);
        child.on('exit', (code, signal) => {
            if (code === 0) resolve();
            else reject(new Error(`source-routing-tests exited with code=${code} signal=${signal}`));
        });
    });

    // Assert on the Node side that cross-origin Server B NEVER received sensitive headers.
    assert.equal(serverBObservedHeaders.length, 1, 'cross-origin redirect target must be hit once');
    const observed = serverBObservedHeaders[0].headers;
    assert.equal(observed['x-api-key'], undefined, 'x-api-key must be stripped on cross-origin 302 redirect');
    assert.equal(observed['authorization'], undefined, 'Authorization must be stripped on cross-origin 302 redirect');
    assert.equal(observed['user-agent'], 'PocketJTest/1.8', 'non-sensitive User-Agent must be preserved');

    // UI contract assertions on PocketJSourceListViewController.m (13.1 & 13.2).
    const uiSrc = readFileSync(join(root, 'Natives/PocketJSourceListViewController.m'), 'utf8');
    assert.ok(uiSrc.includes('UISegmentedControl'), 'policy selector uses native UISegmentedControl');
    assert.ok(uiSrc.includes('providerOverviews'), 'overview renders aggregated provider rows');
    assert.ok(uiSrc.includes('PocketJSourceDetailViewController'), 'provider detail screen exists');
    assert.ok(uiSrc.includes('reloadRowsAtIndexPaths:'), 'probe updates refresh rows individually without full flicker');
    assert.ok(uiSrc.includes('cancelProbing'), 'UI supports stopping an active probe');
    assert.ok(uiSrc.includes('isOnCellularNetwork'), 'UI warns before probing on cellular');
    assert.ok(uiSrc.includes('尚未测试'), 'unmeasured sources show 尚未测试 rather than red timeout');
    assert.ok(!/viewDidLoad[\s\S]*?\[self probe\]/.test(uiSrc), 'opening the screen must not auto-start a full probe');

    console.log('PASS: v1.8 S3 source routing, security, local fault injection and UI contract checks.');
} finally {
    serverA.server.close();
    serverB.server.close();
    rmSync(build, { recursive: true, force: true });
}
