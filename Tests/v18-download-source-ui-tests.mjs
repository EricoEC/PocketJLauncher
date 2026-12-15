import assert from 'node:assert/strict';
import http from 'node:http';
import { createHash } from 'node:crypto';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync, spawn } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-download-source-ui-'));

const payload = Buffer.from('PocketJ-Download-Source-UI-Test-Payload-'.repeat(64));
const sha256 = createHash('sha256').update(payload).digest('hex');

function startServer(handler) {
    return new Promise((resolve) => {
        const server = http.createServer(handler);
        server.listen(0, '127.0.0.1', () => {
            resolve({ server, port: server.address().port });
        });
    });
}

let serverAHits = 0;
let serverBHits = 0;

// Server B serves valid files (used as fallback target and redirect destination).
const serverB = await startServer((req, res) => {
    serverBHits++;
    if (req.url === '/ok-file' || req.url === '/redirect-final') {
        res.writeHead(200, {
            'Content-Type': 'application/octet-stream',
            'Content-Length': String(payload.length),
        });
        res.end(payload);
        return;
    }
    if (req.url === '/slow-ok') {
        res.writeHead(200, {
            'Content-Type': 'application/octet-stream',
            'Content-Length': String(payload.length),
        });
        res.write(payload.subarray(0, 128));
        setTimeout(() => {
            if (!res.writableEnded && !res.destroyed) {
                res.end(payload.subarray(128));
            }
        }, 120);
        return;
    }
    res.writeHead(404);
    res.end();
});

// Server A fails with 503 on /fail-503 (triggering fallback to Server B)
// and 302-redirects /redirect-start to localhost:<serverB.port>/redirect-final.
const serverA = await startServer((req, res) => {
    serverAHits++;
    if (req.url === '/fail-503') {
        res.writeHead(503, { 'Content-Type': 'text/plain' });
        res.end('service unavailable');
        return;
    }
    if (req.url === '/redirect-start') {
        res.writeHead(302, {
            Location: `http://localhost:${serverB.port}/redirect-final`,
        });
        res.end();
        return;
    }
    res.writeHead(404);
    res.end();
});

const harness = `
#include <assert.h>
#include <stdio.h>
#import <Foundation/Foundation.h>
#import "PocketJDownloadManager.h"
#import "PocketJSourceRegistry.h"

static NSMutableDictionary *gPrefs;
id getPrefObject(NSString *key) { return gPrefs[key]; }
void setPrefObject(NSString *key, id value) {
    if (!gPrefs) gPrefs = [NSMutableDictionary dictionary];
    if (value) gPrefs[key] = value; else [gPrefs removeObjectForKey:key];
}
BOOL getPrefBool(NSString *key) { return [gPrefs[key] boolValue]; }

static BOOL waitForCondition(BOOL (^predicate)(void), NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0) {
        if (predicate()) return YES;
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode
                                 beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return predicate();
}

int main(void) {
    @autoreleasepool {
        setenv("POCKETJ_HOME", "@@ROOT@@", 1);
        gPrefs = [NSMutableDictionary dictionary];
        [PocketJSourceRegistry.shared resetHealthStateForTesting];

        /* 1. Curated official/mirror classification & real host/provider metadata. */
        {
            PJDownloadSourceInfo *direct = [PocketJDownloadManager sourceInfoForURL:[NSURL URLWithString:@"https://custom.example/file.jar"] effectiveURL:nil sourceIdentifier:nil];
            assert(direct.kind == PJDownloadSourceKindUnknown);
            assert([direct.host isEqual:@"custom.example"]);
            PJDownloadSourceInfo *bmcl = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://bmclapi2.bangbang93.com/maven/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"]
                    effectiveURL:nil
                sourceIdentifier:@"minecraft-libraries"];
            assert(bmcl.kind == PJDownloadSourceKindMirror);
            assert(bmcl.isMirror == YES);
            assert([bmcl.kindLabel isEqualToString:@"镜像"]);
            assert([bmcl.host isEqualToString:@"bmclapi2.bangbang93.com"]);
            assert([bmcl.providerName isEqualToString:@"BMCLAPI"]);

            PJDownloadSourceInfo *mcim = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://mod.mcimirror.top/modrinth/v2/project/sodium"]
                    effectiveURL:nil
                sourceIdentifier:@"modrinth"];
            assert(mcim.kind == PJDownloadSourceKindMirror);
            assert(mcim.isMirror == YES);
            assert([mcim.kindLabel isEqualToString:@"镜像"]);
            assert([mcim.host isEqualToString:@"mod.mcimirror.top"]);
            assert([mcim.providerName isEqualToString:@"MCIM"]);

            PJDownloadSourceInfo *mojang = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://libraries.minecraft.net/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"]
                    effectiveURL:nil
                sourceIdentifier:@"minecraft-libraries"];
            assert(mojang.kind == PJDownloadSourceKindOfficial);
            assert(mojang.isMirror == NO);
            assert([mojang.kindLabel isEqualToString:@"官方"]);
            assert([mojang.host isEqualToString:@"libraries.minecraft.net"]);
            assert([mojang.providerName isEqualToString:@"Minecraft"]);

            PJDownloadSourceInfo *modrinth = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://cdn.modrinth.com/data/AANobbMI/versions/1/sodium.jar"]
                    effectiveURL:nil
                sourceIdentifier:@"modrinth-cdn"];
            assert(modrinth.kind == PJDownloadSourceKindOfficial);
            assert([modrinth.providerName isEqualToString:@"Modrinth"]);
            assert([modrinth.host isEqualToString:@"cdn.modrinth.com"]);

            PJDownloadSourceInfo *curseforge = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://mediafilez.forgecdn.net/files/1/2/mod.jar"]
                    effectiveURL:nil
                sourceIdentifier:@"curseforge-cdn"];
            assert(curseforge.kind == PJDownloadSourceKindOfficial);
            assert([curseforge.providerName isEqualToString:@"CurseForge"]);
            assert([curseforge.host isEqualToString:@"mediafilez.forgecdn.net"]);

            PJDownloadSourceInfo *forge = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://maven.minecraftforge.net/net/minecraftforge/forge/1.20.1/forge.jar"]
                    effectiveURL:nil
                sourceIdentifier:@"minecraft-forge"];
            assert(forge.kind == PJDownloadSourceKindOfficial);
            assert([forge.providerName isEqualToString:@"Forge"]);

            PJDownloadSourceInfo *neoforge = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://maven.neoforged.net/releases/net/neoforged/neoforge/21.1/nf.jar"]
                    effectiveURL:nil
                sourceIdentifier:@"minecraft-neoforge"];
            assert(neoforge.kind == PJDownloadSourceKindOfficial);
            assert([neoforge.providerName isEqualToString:@"NeoForge"]);

            PJDownloadSourceInfo *fabric = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://maven.fabricmc.net/net/fabricmc/fabric-loader/0.16.9/fabric-loader-0.16.9.jar"]
                    effectiveURL:nil
                sourceIdentifier:@"minecraft-fabric-maven"];
            assert(fabric.kind == PJDownloadSourceKindOfficial);
            assert([fabric.providerName isEqualToString:@"Fabric"]);

            PJDownloadSourceInfo *quilt = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://maven.quiltmc.org/repository/release/org/quiltmc/quilt-loader/0.26.4/quilt-loader-0.26.4.jar"]
                    effectiveURL:nil
                sourceIdentifier:@"minecraft-quilt-maven"];
            assert(quilt.kind == PJDownloadSourceKindOfficial);
            assert([quilt.providerName isEqualToString:@"Quilt"]);

            /* Mirror 302 redirect keeps mirror kind & BMCLAPI provider while exposing real edge host. */
            PJDownloadSourceInfo *bmclRedirect = [PocketJDownloadManager
                sourceInfoForURL:[NSURL URLWithString:@"https://bmclapi2.bangbang93.com/v1/objects/abc/client.jar"]
                    effectiveURL:[NSURL URLWithString:@"https://node01.openbmclapi.example/files/client.jar"]
                sourceIdentifier:@"minecraft-client"];
            assert(bmclRedirect.kind == PJDownloadSourceKindMirror);
            assert([bmclRedirect.providerName isEqualToString:@"BMCLAPI"]);
            assert([bmclRedirect.host isEqualToString:@"node01.openbmclapi.example"]);
            assert([bmclRedirect.candidateURL.host isEqualToString:@"bmclapi2.bangbang93.com"]);
        }

        PocketJDownloadManager *manager = [PocketJDownloadManager new];
        NSString *rootDir = @"@@ROOT@@";

        /* 2. Real-time fallback notification & display-name lookup (127.0.0.1 -> localhost). */
        {
            NSString *path = [rootDir stringByAppendingPathComponent:@"out/fallback-lib.jar"];
            NSString *stdPath = [path stringByStandardizingPath];
            NSString *altName = @"com.mojang:brigadier:1.0.18";
            NSString *identifier = [NSString stringWithFormat:@"mcdl:%@:%@", stdPath, altName];

            PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:identifier
                                                                         remoteURL:@"http://127.0.0.1:@@PORT_A@@/fail-503"
                                                                         localPath:path
                                                                  sourceIdentifier:nil];
            req.candidateURLs = @[
                [NSURL URLWithString:@"http://127.0.0.1:@@PORT_A@@/fail-503"],
                [NSURL URLWithString:@"http://localhost:@@PORT_B@@/ok-file"],
            ];
            req.sha256 = @"@@SHA256@@";

            NSMutableArray<PJDownloadSourceInfo *> *requestEvents = [NSMutableArray array];
            NSMutableArray<PJDownloadSourceInfo *> *notifEvents = [NSMutableArray array];
            __block BOOL done = NO;
            __block BOOL ok = NO;
            __block BOOL allEventsOnMain = YES;

            id observer = [NSNotificationCenter.defaultCenter
                addObserverForName:PocketJDownloadSourceDidChangeNotification
                            object:manager
                             queue:nil
                        usingBlock:^(NSNotification *note) {
                if (!NSThread.isMainThread) allEventsOnMain = NO;
                PJDownloadSourceInfo *info = note.userInfo[@"sourceInfo"];
                if ([info.requestIdentifier isEqualToString:identifier]) {
                    [notifEvents addObject:info];
                }
            }];

            req.sourceDidChange = ^(PJDownloadSourceInfo *info) {
                if (!NSThread.isMainThread) allEventsOnMain = NO;
                [requestEvents addObject:info];
            };
            req.completion = ^(BOOL success, NSError *error) {
                (void)error;
                ok = success;
                done = YES;
            };

            [manager registerRequests:@[req]];
            [manager start];
            assert(waitForCondition(^BOOL{ return done; }, 10.0));
            [NSNotificationCenter.defaultCenter removeObserver:observer];

            assert(ok);
            assert(allEventsOnMain);
            /* Must emit exactly 2 source transitions: initial candidate 0, then fallback candidate 1. */
            assert(requestEvents.count == 2);
            assert(notifEvents.count == 2);

            PJDownloadSourceInfo *first = requestEvents[0];
            assert(first.candidateIndex == 0);
            assert(first.candidateCount == 2);
            assert(first.didFallback == NO);
            assert(first.fallbackCount == 0);
            assert([first.host isEqualToString:@"127.0.0.1"]);

            PJDownloadSourceInfo *second = requestEvents[1];
            assert(second.candidateIndex == 1);
            assert(second.candidateCount == 2);
            assert(second.didFallback == YES);
            assert(second.fallbackCount == 1);
            assert([second.host isEqualToString:@"localhost"]);
            assert([second.previousHost isEqualToString:@"127.0.0.1"]);

            /* Lookup by identifier, altName, localPath and lastPathComponent all resolve cleanly. */
            PJDownloadSourceInfo *byID = [manager sourceInfoForIdentifier:identifier];
            PJDownloadSourceInfo *byAlt = [manager sourceInfoForDisplayName:altName];
            PJDownloadSourceInfo *byPath = [manager sourceInfoForDisplayName:path];
            PJDownloadSourceInfo *byBatch = [manager currentBatchSourceInfo];
            assert(byID != nil && byID.didFallback == YES && [byID.host isEqualToString:@"localhost"]);
            assert(byAlt != nil && [byAlt.requestIdentifier isEqualToString:identifier]);
            assert(byPath != nil && [byPath.requestIdentifier isEqualToString:identifier]);
            assert(byBatch != nil && [byBatch.host isEqualToString:@"localhost"]);
            assert(req.activeSourceInfo != nil && req.activeSourceInfo.didFallback == YES);
        }

        /* 3. HTTP 302 redirect updates real serving host in real time without flagging fallback. */
        {
            NSString *path = [rootDir stringByAppendingPathComponent:@"out/redirected.bin"];
            PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:@"redirect-1"
                                                                         remoteURL:@"http://127.0.0.1:@@PORT_A@@/redirect-start"
                                                                         localPath:path
                                                                  sourceIdentifier:nil];
            req.sha256 = @"@@SHA256@@";
            NSMutableArray<PJDownloadSourceInfo *> *events = [NSMutableArray array];
            __block BOOL done = NO;
            __block BOOL ok = NO;
            req.sourceDidChange = ^(PJDownloadSourceInfo *info) {
                [events addObject:info];
            };
            req.completion = ^(BOOL success, NSError *error) {
                (void)error;
                ok = success;
                done = YES;
            };
            [manager registerRequests:@[req]];
            [manager start];
            assert(waitForCondition(^BOOL{ return done; }, 10.0));
            assert(ok);
            assert(events.count >= 2);
            assert([events.firstObject.host isEqualToString:@"127.0.0.1"]);
            assert([events.lastObject.host isEqualToString:@"localhost"]);
            assert([events.lastObject.candidateURL.host isEqualToString:@"127.0.0.1"]);
            assert(events.lastObject.didFallback == NO);
        }

        /* 4. Coalesced request inherits active source info immediately. */
        {
            NSString *path = [rootDir stringByAppendingPathComponent:@"out/coalesced.bin"];
            PJDownloadRequest *r1 = [[PJDownloadRequest alloc] initWithIdentifier:@"coal-1"
                                                                        remoteURL:@"http://localhost:@@PORT_B@@/slow-ok"
                                                                        localPath:path
                                                                 sourceIdentifier:nil];
            r1.sha256 = @"@@SHA256@@";
            PJDownloadRequest *r2 = [[PJDownloadRequest alloc] initWithIdentifier:@"coal-2"
                                                                        remoteURL:@"http://localhost:@@PORT_B@@/slow-ok"
                                                                        localPath:path
                                                                 sourceIdentifier:nil];
            r2.sha256 = @"@@SHA256@@";
            __block BOOL d1 = NO, d2 = NO;
            __block BOOL r2GotSource = NO;
            r1.completion = ^(BOOL success, NSError *error) { (void)error; assert(success); d1 = YES; };
            r2.sourceDidChange = ^(PJDownloadSourceInfo *info) {
                if ([info.host isEqualToString:@"localhost"]) r2GotSource = YES;
            };
            r2.completion = ^(BOOL success, NSError *error) { (void)error; assert(success); d2 = YES; };
            [manager enqueueRequest:r1];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
            [manager enqueueRequest:r2];
            assert(waitForCondition(^BOOL{ return d1 && d2; }, 10.0));
            assert(r2GotSource);
            assert([r2.activeSourceInfo.host isEqualToString:@"localhost"]);
        }

        [PocketJDownloadManager clearStoredState];
        puts("PASS: PocketJDownloadManager source classification, live fallback updates, redirect host updates and coalesced inheritance.");
    }
    return 0;
}
`;

try {
    const sourcePath = join(build, 'download-source-ui-tests.m');
    const binaryPath = join(build, 'download-source-ui-tests');
    writeFileSync(
        sourcePath,
        harness
            .replaceAll('@@ROOT@@', build)
            .replaceAll('@@PORT_A@@', String(serverA.port))
            .replaceAll('@@PORT_B@@', String(serverB.port))
            .replaceAll('@@SHA256@@', sha256)
    );

    execFileSync('xcrun', [
        '--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
        '-Wall', '-Wextra', '-Wno-unused-parameter', '-Wno-deprecated-declarations',
        '-framework', 'Foundation', '-I', join(root, 'Natives'),
        join(root, 'Natives/PocketJEnvironment.c'),
        join(root, 'Natives/PocketJSourceRegistry.m'),
        join(root, 'Natives/PocketJDownloadManager.m'),
        sourcePath, '-o', binaryPath,
    ], { stdio: 'inherit' });

    await new Promise((resolve, reject) => {
        const child = spawn(binaryPath, [], { stdio: 'inherit' });
        child.on('error', reject);
        child.on('exit', (code, signal) => {
            if (code === 0) resolve();
            else reject(new Error(`download-source-ui-tests exited with code=${code} signal=${signal}`));
        });
    });

    assert.equal(serverAHits, 2, `expected serverA to receive 1 fast-failover 503 + 1 redirect (got ${serverAHits})`);
    assert.equal(serverBHits, 3, `expected serverB to serve fallback + redirect + coalesced file (got ${serverBHits})`);

    // UI contract assertions: DownloadProgressViewController
    const progressUI = readFileSync(join(root, 'Natives/DownloadProgressViewController.m'), 'utf8');
    assert.ok(progressUI.includes('self.tableView.allowsSelection = YES;'),
        'DownloadProgressViewController must allow tapping download rows');
    assert.ok(progressUI.includes('didSelectRowAtIndexPath:'),
        'DownloadProgressViewController must handle row taps to inspect real host and provider');
    assert.ok(progressUI.includes('PocketJDownloadSourceDidChangeNotification'),
        'DownloadProgressViewController must subscribe to real-time source/fallback notifications');
    assert.ok(progressUI.includes('来源类型') && progressUI.includes('提供方') && progressUI.includes('真实域名'),
        'tapping a download row must display source type, provider and real domain');
    assert.ok(progressUI.includes('localize(@"官方", nil)') && progressUI.includes('localize(@"镜像", nil)'),
        'download rows must display 官方 / 镜像');
    assert.ok(progressUI.includes('已回退') && progressUI.includes('self.presentedSourceAlert.message'),
        'fallback must update both the row badge and any open source detail alert in real time');

    // UI contract assertions: ModernSettingsViewController outer source row must not duplicate 自动选择
    const settingsUI = readFileSync(join(root, 'Natives/ModernSettingsViewController.m'), 'utf8');
    assert.ok(settingsUI.includes('isDownloadSourceItem:'),
        'ModernSettingsViewController must handle network.source summary without duplicating picker value');
    assert.ok(
        /detailForItem:\(NSDictionary \*\)item value:\(NSString \*\)value[\s\S]{0,420}isDownloadSourceItem:item[\s\S]{0,300}return summary\.length \? summary : value;/.test(settingsUI),
        'outer settings download source row must return PocketJSourceRegistry.shared.summary directly without prepending picker label'
    );
    assert.ok(settingsUI.includes('@"automatic", @"official_preferred", @"mirror", @"official"'),
        'settings must keep all four source modes');

    console.log('PASS: v1.8 download source UI, live fallback and outer settings deduplication checks.');
} finally {
    await new Promise((resolve) => serverA.server.close(resolve));
    await new Promise((resolve) => serverB.server.close(resolve));
    rmSync(build, { recursive: true, force: true });
}
