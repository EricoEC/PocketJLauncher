import assert from 'node:assert/strict';
import { createHash } from 'node:crypto';
import http from 'node:http';
import { mkdtempSync, rmSync, writeFileSync, readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync, spawn } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-dl-'));

function makePayload(size, seed) {
    const buf = Buffer.alloc(size);
    let x = seed >>> 0;
    for (let i = 0; i < size; i++) {
        x = (Math.imul(x, 1664525) + 1013904223) >>> 0;
        buf[i] = (x >>> 24) & 0xff;
    }
    return buf;
}

function digestHex(alg, buf) {
    return createHash(alg).update(buf).digest('hex');
}

const payloadA = makePayload(16384, 0x12345678);
const payloadB = makePayload(8192, 0x87654321);
const payloadBad = makePayload(16384, 0xdeadbeef);

const hashesA = {
    sha1: digestHex('sha1', payloadA),
    sha256: digestHex('sha256', payloadA),
    sha512: digestHex('sha512', payloadA),
};
const hashesB = {
    sha1: digestHex('sha1', payloadB),
    sha256: digestHex('sha256', payloadB),
    sha512: digestHex('sha512', payloadB),
};

const stats = {
    hits: Object.create(null),
    ranges: Object.create(null),
    activeLimitCount: 0,
    peakLimitCount: 0,
    peakSerialCount: 0,
    activeSerialCount: 0,
};

function recordHit(path, req) {
    stats.hits[path] = (stats.hits[path] || 0) + 1;
    if (req.headers.range) {
        if (!stats.ranges[path]) stats.ranges[path] = [];
        stats.ranges[path].push(req.headers.range);
    }
    return stats.hits[path];
}

function serveRangedPayload(req, res, payload, etag) {
    const range = req.headers.range;
    if (range) {
        const match = /^bytes=(\d+)-(\d*)$/.exec(range);
        if (!match) {
            res.writeHead(416, { 'Content-Range': `bytes */${payload.length}` });
            res.end();
            return;
        }
        const start = Number(match[1]);
        const end = match[2] ? Math.min(Number(match[2]), payload.length - 1) : payload.length - 1;
        if (start >= payload.length || end < start) {
            res.writeHead(416, { 'Content-Range': `bytes */${payload.length}` });
            res.end();
            return;
        }
        const slice = payload.subarray(start, end + 1);
        res.writeHead(206, {
            'Content-Type': 'application/octet-stream',
            'Content-Length': String(slice.length),
            'Content-Range': `bytes ${start}-${end}/${payload.length}`,
            'Accept-Ranges': 'bytes',
            'ETag': etag,
        });
        res.end(slice);
        return;
    }
    res.writeHead(200, {
        'Content-Type': 'application/octet-stream',
        'Content-Length': String(payload.length),
        'Accept-Ranges': 'bytes',
        'ETag': etag,
    });
    res.end(payload);
}

function serveSlowPayload(req, res, payload, totalDelayMs, chunks, onDone) {
    res.writeHead(200, {
        'Content-Type': 'application/octet-stream',
        'Content-Length': String(payload.length),
        'Accept-Ranges': 'bytes',
    });
    let offset = 0;
    const chunkSize = Math.max(1, Math.ceil(payload.length / chunks));
    const stepMs = Math.max(10, Math.floor(totalDelayMs / chunks));
    let finished = false;
    const finish = () => {
        if (finished) return;
        finished = true;
        if (onDone) onDone();
    };
    res.on('finish', finish);
    res.on('close', finish);
    const sendNext = () => {
        if (finished || res.writableEnded || res.destroyed) {
            finish();
            return;
        }
        const end = Math.min(payload.length, offset + chunkSize);
        const chunk = payload.subarray(offset, end);
        offset = end;
        if (offset >= payload.length) {
            finish();
            res.end(chunk);
        } else {
            res.write(chunk);
            setTimeout(sendNext, stepMs);
        }
    };
    sendNext();
}

// Optional integration mode: serve the real, cached Forge dependency locally.
const forgeRoot = process.env.PJ_FORGE_FIXTURE;
const gson = forgeRoot && readFileSync(join(forgeRoot, 'libraries/com/google/code/gson/gson/2.10.1/gson-2.10.1.jar'));
const server = http.createServer((req, res) => {
    const urlPath = (req.url || '/').split('?')[0];

    if (urlPath === '/stats') {
        const body = JSON.stringify(stats);
        res.writeHead(200, { 'Content-Type': 'application/json', 'Content-Length': String(Buffer.byteLength(body)) });
        res.end(body);
        return;
    }

    const hit = recordHit(urlPath, req);
    if (urlPath === '/forge-reset') { req.socket.destroy(); return; }
    if (urlPath === '/forge-gson' && gson) { serveRangedPayload(req, res, gson, '"gson"'); return; }

    if (urlPath === '/good' || urlPath === '/good-alt') {
        serveRangedPayload(req, res, payloadA, '"v1-a"');
        return;
    }
    if (urlPath === '/good-b') {
        serveRangedPayload(req, res, payloadB, '"v1-b"');
        return;
    }
    if (urlPath === '/bad-payload') {
        serveRangedPayload(req, res, payloadBad, '"v1-bad"');
        return;
    }
    if (urlPath === '/not-found') {
        res.writeHead(404, { 'Content-Type': 'text/plain' });
        res.end('not found');
        return;
    }
    if (urlPath === '/always-503') {
        res.writeHead(503, { 'Content-Type': 'text/plain' });
        res.end('service unavailable');
        return;
    }
    if (urlPath === '/flaky-503') {
        if (hit <= 2) {
            res.writeHead(503, { 'Content-Type': 'text/plain' });
            res.end('temporary overload');
            return;
        }
        serveRangedPayload(req, res, payloadA, '"v1-flaky"');
        return;
    }
    if (urlPath === '/ignore-range') {
        // Deliberately ignore Range header and send full 200 OK body.
        res.writeHead(200, {
            'Content-Type': 'application/octet-stream',
            'Content-Length': String(payloadA.length),
        });
        res.end(payloadA);
        return;
    }
    if (urlPath === '/range-416-once') {
        if (req.headers.range) {
            res.writeHead(416, { 'Content-Range': `bytes */${payloadA.length}` });
            res.end();
            return;
        }
        serveRangedPayload(req, res, payloadA, '"v1-416"');
        return;
    }
    if (urlPath === '/bad-content-range') {
        if (req.headers.range) {
            // Bogus start offset 17 instead of requested offset.
            const bogus = payloadA.subarray(17, 100);
            res.writeHead(206, {
                'Content-Type': 'application/octet-stream',
                'Content-Length': String(bogus.length),
                'Content-Range': `bytes 17-99/${payloadA.length}`,
            });
            res.end(bogus);
            return;
        }
        serveRangedPayload(req, res, payloadA, '"v1-badrange"');
        return;
    }
    if (urlPath === '/truncate-once') {
        if (hit === 1) {
            const firstPart = payloadA.subarray(0, 4096);
            res.writeHead(200, {
                'Content-Type': 'application/octet-stream',
                'Content-Length': String(payloadA.length),
                'Connection': 'close',
            });
            res.write(firstPart, () => {
                setTimeout(() => req.socket.destroy(), 20);
            });
            return;
        }
        serveRangedPayload(req, res, payloadA, '"v1-trunc"');
        return;
    }
    if (urlPath === '/flaky-429') {
        if (hit === 1) {
            res.writeHead(429, { 'Content-Type': 'text/plain', 'Retry-After': '0' });
            res.end('rate limited');
            return;
        }
        serveRangedPayload(req, res, payloadA, '"v1-429"');
        return;
    }
    if (urlPath === '/truncate-if-range') {
        if (hit === 1) {
            const firstPart = payloadA.subarray(0, 4096);
            res.writeHead(200, {
                'Content-Type': 'application/octet-stream',
                'Content-Length': String(payloadA.length),
                'ETag': '"etag-v1"',
                'Connection': 'close',
            });
            res.write(firstPart, () => {
                setTimeout(() => req.socket.destroy(), 20);
            });
            return;
        }
        // On retry, check If-Range: if client presented old ETag, return full updated payloadB with 200 OK.
        if (req.headers['if-range'] === '"etag-v1"') {
            res.writeHead(200, {
                'Content-Type': 'application/octet-stream',
                'Content-Length': String(payloadB.length),
                'ETag': '"etag-v2"',
            });
            res.end(payloadB);
            return;
        }
        res.writeHead(400, { 'Content-Type': 'text/plain' });
        res.end('missing If-Range');
        return;
    }
    if (urlPath === '/slow-dedup' || urlPath === '/slow-dedup-sameid' || urlPath === '/slow-dedup-cancel') {
        serveSlowPayload(req, res, payloadA, 320, 8);
        return;
    }
    if (urlPath === '/slow-cancel') {
        serveSlowPayload(req, res, payloadA, 2400, 16);
        return;
    }
    if (urlPath === '/slow-pause') {
        serveSlowPayload(req, res, payloadA, 300, 6);
        return;
    }
    if (urlPath.startsWith('/slow-serial-')) {
        stats.peakSerialCount = Math.max(++stats.activeSerialCount, stats.peakSerialCount);
        serveSlowPayload(req, res, payloadB, 220, 4, () => --stats.activeSerialCount);
        return;
    }
    if (urlPath.startsWith('/slow-limit-')) {
        stats.activeLimitCount++;
        if (stats.activeLimitCount > stats.peakLimitCount) {
            stats.peakLimitCount = stats.activeLimitCount;
        }
        serveSlowPayload(req, res, payloadB, 220, 4, () => {
            stats.activeLimitCount = Math.max(0, stats.activeLimitCount - 1);
        });
        return;
    }

    res.writeHead(404);
    res.end();
});

await new Promise((resolve) => server.listen(0, '127.0.0.1', resolve));
const { port } = server.address();
const baseURL = `http://127.0.0.1:${port}`;

// Save reference payloads into the temp workspace so the ObjC harness can compare byte-for-byte.
writeFileSync(join(build, 'refA.bin'), payloadA);
writeFileSync(join(build, 'refB.bin'), payloadB);

const harness = `
#include <assert.h>
#include <stdio.h>
#include <string.h>
#import <Foundation/Foundation.h>
#import "PocketJDownloadManager.h"
#import "PocketJSourceRegistry.h"
#import "installer/PJLoaderDependencies.h"

/* Stubs for the launcher preference access. */
id getPrefObject(NSString *key) { return nil; }
void setPrefObject(NSString *key, id value) { }
static BOOL serialDownloads;
BOOL getPrefBool(NSString *key) { return [key isEqual:@"network.serial_downloads"] && serialDownloads; }

static NSString *root;
static NSString *baseURL;

static void writeFile(NSString *path, NSData *data) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path atomically:YES];
}

static NSString *endpoint(NSString *path) {
    return [baseURL stringByAppendingString:path];
}

static NSURL *endpointURL(NSString *path) {
    return [NSURL URLWithString:endpoint(path)];
}

static BOOL waitForCondition(BOOL (^condition)(void), NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0) {
        if (condition()) return YES;
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    }
    return condition();
}

static BOOL waitFor(PocketJDownloadManager *manager, NSUInteger expected, NSTimeInterval timeout) {
    return waitForCondition(^BOOL{
        return (NSUInteger)(manager.finishedCount + manager.failedCount) >= expected;
    }, timeout);
}

static NSDictionary *fetchStats(void) {
    NSData *data = [NSData dataWithContentsOfURL:endpointURL([@"/stats?nonce=" stringByAppendingString:NSUUID.UUID.UUIDString])];
    assert(data.length > 0);
    NSDictionary *json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    assert([json isKindOfClass:NSDictionary.class]);
    return json;
}

static NSInteger hitsForPath(NSString *path) {
    NSDictionary *stats = fetchStats();
    return [stats[@"hits"][path] integerValue];
}

int main(void) {
    @autoreleasepool {
        root = @"@@ROOT@@";
        baseURL = @"@@BASE_URL@@";
        NSString *sha1A = @"@@SHA1_A@@";
        NSString *sha256A = @"@@SHA256_A@@";
        NSString *sha512A = @"@@SHA512_A@@";
        NSString *sha512B = @"@@SHA512_B@@";
        NSData *refA = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"refA.bin"]];
        NSData *refB = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"refB.bin"]];
        assert(refA.length == 16384 && refB.length == 8192);

        setenv("POCKETJ_HOME", [root stringByAppendingPathComponent:@"home"].fileSystemRepresentation, 1);
        NSString *home = [root stringByAppendingPathComponent:@"home"];
        [[NSFileManager defaultManager] createDirectoryAtPath:home
                                  withIntermediateDirectories:YES attributes:nil error:NULL];

        /* 1. Source registry candidate URLs (existing offline behavior preserved). */
        NSURL *library = [NSURL URLWithString:@"https://libraries.minecraft.net/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"];
        NSArray<NSURL *> *candidates = [PocketJSourceRegistry.shared candidateURLsForURL:library
                                                                              identifier:@"minecraft-libraries"];
        assert(candidates.count >= 2);
        BOOL sawUpstream = NO;
        BOOL sawMirror = NO;
        for (NSURL *candidate in candidates) {
            assert([candidate.path hasSuffix:@"/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"]);
            if ([candidate.host isEqualToString:@"libraries.minecraft.net"]) sawUpstream = YES;
            if ([candidate.host isEqualToString:@"bmclapi2.bangbang93.com"]) {
                sawMirror = YES;
                assert([candidate.path hasPrefix:@"/maven/"] || [candidate.path hasPrefix:@"/libraries/"]);
            }
        }
        assert(sawUpstream && sawMirror);
        NSArray<NSURL *> *foreign = [PocketJSourceRegistry.shared candidateURLsForURL:
            [NSURL URLWithString:@"https://example.invalid/some/file.jar"] identifier:@"minecraft-libraries"];
        assert(foreign.count == 1);

        /* 2. Hash & full verification helpers (SHA-1, SHA-256, SHA-512, expectedSize, directory). */
        NSString *samplePath = [root stringByAppendingPathComponent:@"refA.bin"];
        assert([[PocketJDownloadManager sha1ForFileAtPath:samplePath] isEqualToString:sha1A]);
        assert([[PocketJDownloadManager sha256ForFileAtPath:samplePath] isEqualToString:sha256A]);
        assert([[PocketJDownloadManager sha512ForFileAtPath:samplePath] isEqualToString:sha512A]);
        assert([PocketJDownloadManager verifyFileAtPath:samplePath sha1:sha1A sha256:sha256A]);
        assert([PocketJDownloadManager verifyFileAtPath:samplePath
                                                   sha1:sha1A.uppercaseString
                                                 sha256:sha256A.uppercaseString
                                                 sha512:sha512A.uppercaseString
                                           expectedSize:(long long)refA.length
                                               verifier:^BOOL(NSString *p) { return [p isEqualToString:samplePath]; }]);
        assert(![PocketJDownloadManager verifyFileAtPath:samplePath sha1:sha1A sha256:sha256A sha512:@"0000" expectedSize:0 verifier:nil]);
        assert(![PocketJDownloadManager verifyFileAtPath:samplePath sha1:sha1A sha256:sha256A sha512:sha512A expectedSize:123 verifier:nil]);
        assert(![PocketJDownloadManager verifyFileAtPath:home sha1:@"" sha256:@"" sha512:@"" expectedSize:0 verifier:nil]);
        assert(![PocketJDownloadManager verifyFileAtPath:[root stringByAppendingPathComponent:@"missing.bin"] sha1:@"" sha256:@""]);

        PocketJDownloadManager *manager = PocketJDownloadManager.shared;
        manager.maxConcurrentDownloads = 2;

        NSString *fixture = NSProcessInfo.processInfo.environment[@"PJ_FORGE_FIXTURE"];
        if (fixture.length) {
            NSDictionary *version = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:[fixture stringByAppendingPathComponent:@"version.json"]]);
            NSDictionary *install = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:[fixture stringByAppendingPathComponent:@"install_profile.json"]]);
            NSArray *plan = PJLoaderDependencyPlan(@[install,version], [NSSet set]);
            NSDictionary *entry = nil;
            for (NSDictionary *item in plan) {
                assert(![item[@"path"] hasSuffix:@"-client.jar"]);
                if ([item[@"name"] isEqual:@"com.google.code.gson:gson:2.10.1"]) entry = item;
            }
            assert(entry && entry[@"alternate"]);
            NSString *dest = [root stringByAppendingPathComponent:entry[@"path"]];
            NSString *other = [dest stringByReplacingOccurrencesOfString:@"2.10.1" withString:@"2.13.2"];
            writeFile(other,refB);
            PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:@"forge-gson" remoteURL:endpoint(@"/forge-reset") localPath:dest sourceIdentifier:nil];
            req.candidateURLs = @[endpointURL(@"/forge-reset"),endpointURL(@"/not-found"),endpointURL(@"/bad-payload"),endpointURL(@"/forge-gson")];
            req.sha1 = entry[@"sha1"]; req.expectedSize = entry[@"size"];
            [manager registerRequests:@[req]]; [manager start];
            assert(waitFor(manager,1,20) && manager.finishedCount == 1);
            assert([[PocketJDownloadManager sha1ForFileAtPath:dest] isEqual:entry[@"sha1"]]);
            assert([[NSData dataWithContentsOfFile:other] isEqual:refB]);
            assert(hitsForPath(@"/forge-reset") > 0 && hitsForPath(@"/not-found") > 0 && hitsForPath(@"/bad-payload") > 0 && hitsForPath(@"/forge-gson") == 1);
            puts("PASS: Forge Gson 2.10.1 reset -> 404 -> bad bytes -> verified fallback; sibling version untouched.");
        }
        /* 3. Basic download with SHA-1 + SHA-256 + SHA-512 + expectedSize. */
        {
            NSString *target = [root stringByAppendingPathComponent:@"out/full.bin"];
            PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:@"full"
                                                                         remoteURL:endpoint(@"/good")
                                                                         localPath:target
                                                                  sourceIdentifier:nil];
            req.sha1 = sha1A;
            req.sha256 = sha256A;
            req.sha512 = sha512A;
            req.expectedSize = @(refA.length);
            [manager registerRequests:@[req]];
            assert(manager.requests.count == 1);
            assert(manager.overallProgress == 0.0);
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1 && manager.failedCount == 0);
            assert(manager.overallProgress == 1.0);
            assert([[NSData dataWithContentsOfFile:target] isEqualToData:refA]);
            assert(![NSFileManager.defaultManager fileExistsAtPath:[target stringByAppendingString:@".part"]]);
        }

        /* 4. customVerifier receives the .part file before atomic commit (D-20 regression). */
        {
            NSString *target = [root stringByAppendingPathComponent:@"out/verified.bin"];
            PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:@"verified"
                                                                         remoteURL:endpoint(@"/good")
                                                                         localPath:target
                                                                  sourceIdentifier:nil];
            __block NSString *seenPath = nil;
            req.customVerifier = ^BOOL(NSString *path) {
                seenPath = path;
                return [[NSData dataWithContentsOfFile:path] isEqualToData:refA];
            };
            [manager registerRequests:@[req]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert([seenPath isEqualToString:[target stringByAppendingString:@".part"]]);
            assert([[NSData dataWithContentsOfFile:target] isEqualToData:refA]);
        }

        /* 5. Safe atomic commit: failed downloads NEVER clobber an existing valid file. */
        {
            NSString *target = [root stringByAppendingPathComponent:@"out/atomic-preserve.bin"];
            writeFile(target, refB);

            /* 5a. Wrong SHA-512 must fail and leave original refB intact. */
            PJDownloadRequest *badHash = [[PJDownloadRequest alloc] initWithIdentifier:@"bad-sha512"
                                                                             remoteURL:endpoint(@"/good")
                                                                             localPath:target
                                                                      sourceIdentifier:nil];
            badHash.sha512 = [@"" stringByPaddingToLength:128 withString:@"0" startingAtIndex:0];
            [manager registerRequests:@[badHash]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.failedCount == 1 && manager.finishedCount == 0);
            assert([[NSData dataWithContentsOfFile:target] isEqualToData:refB]);
            assert(![NSFileManager.defaultManager fileExistsAtPath:[target stringByAppendingString:@".part"]]);

            /* 5b. Wrong expectedSize must fail and leave original refB intact. */
            PJDownloadRequest *badSize = [[PJDownloadRequest alloc] initWithIdentifier:@"bad-size"
                                                                             remoteURL:endpoint(@"/good")
                                                                             localPath:target
                                                                      sourceIdentifier:nil];
            badSize.expectedSize = @(9999);
            [manager registerRequests:@[badSize]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.failedCount == 1);
            assert([[NSData dataWithContentsOfFile:target] isEqualToData:refB]);

            /* 5c. customVerifier returning NO must fail and leave original refB intact. */
            PJDownloadRequest *badCustom = [[PJDownloadRequest alloc] initWithIdentifier:@"bad-custom"
                                                                               remoteURL:endpoint(@"/good")
                                                                               localPath:target
                                                                        sourceIdentifier:nil];
            badCustom.customVerifier = ^BOOL(NSString *path) { return NO; };
            [manager registerRequests:@[badCustom]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.failedCount == 1);
            assert([[NSData dataWithContentsOfFile:target] isEqualToData:refB]);

            /* 5d. Valid new download atomically replaces refB with refA. */
            PJDownloadRequest *replaceOK = [[PJDownloadRequest alloc] initWithIdentifier:@"replace-ok"
                                                                               remoteURL:endpoint(@"/good")
                                                                               localPath:target
                                                                        sourceIdentifier:nil];
            replaceOK.sha512 = sha512A;
            replaceOK.expectedSize = @(refA.length);
            [manager registerRequests:@[replaceOK]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert([[NSData dataWithContentsOfFile:target] isEqualToData:refA]);
            assert(![NSFileManager.defaultManager fileExistsAtPath:[target stringByAppendingString:@".part"]]);

            /* 5e. Re-requesting the already-satisfied file makes 0 HTTP requests. */
            NSInteger hitsBefore = hitsForPath(@"/good");
            PJDownloadRequest *alreadyOK = [[PJDownloadRequest alloc] initWithIdentifier:@"already-ok"
                                                                               remoteURL:endpoint(@"/good")
                                                                               localPath:target
                                                                        sourceIdentifier:nil];
            alreadyOK.sha512 = sha512A;
            alreadyOK.expectedSize = @(refA.length);
            [manager registerRequests:@[alreadyOK]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/good") == hitsBefore);
        }

        /* 6. Retry on transient HTTP 503 (2 failures then 200 on 3rd attempt). */
        {
            NSString *target = [root stringByAppendingPathComponent:@"out/flaky.bin"];
            PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:@"flaky-503"
                                                                         remoteURL:endpoint(@"/flaky-503")
                                                                         localPath:target
                                                                  sourceIdentifier:nil];
            req.sha512 = sha512A;
            [manager registerRequests:@[req]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/flaky-503") == 3);
            assert([[NSData dataWithContentsOfFile:target] isEqualToData:refA]);
        }

        /* 7. candidateURLs failover: 503 and 404 immediately switch to the available alternate. */
        {
            NSInteger before503 = hitsForPath(@"/always-503");
            NSString *target1 = [root stringByAppendingPathComponent:@"out/failover-503.bin"];
            PJDownloadRequest *req1 = [[PJDownloadRequest alloc] initWithIdentifier:@"failover-503"
                                                                          remoteURL:endpoint(@"/always-503")
                                                                          localPath:target1
                                                                   sourceIdentifier:nil];
            req1.candidateURLs = @[endpointURL(@"/always-503"), endpointURL(@"/good-alt")];
            req1.sha512 = sha512A;
            [manager registerRequests:@[req1]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/always-503") - before503 == 1);
            assert([[NSData dataWithContentsOfFile:target1] isEqualToData:refA]);

            NSInteger before404 = hitsForPath(@"/not-found");
            NSString *target2 = [root stringByAppendingPathComponent:@"out/failover-404.bin"];
            PJDownloadRequest *req2 = [[PJDownloadRequest alloc] initWithIdentifier:@"failover-404"
                                                                          remoteURL:endpoint(@"/not-found")
                                                                          localPath:target2
                                                                   sourceIdentifier:nil];
            req2.candidateURLs = @[endpointURL(@"/not-found"), endpointURL(@"/good-b")];
            req2.sha512 = sha512B;
            [manager registerRequests:@[req2]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            /* 404 is non-retryable on the same source: only 1 hit before failover. */
            assert(hitsForPath(@"/not-found") - before404 == 1);
            assert([[NSData dataWithContentsOfFile:target2] isEqualToData:refB]);
        }

        /* 8. Persisted state retains candidateURLs and sha512 across restart. */
        {
            NSString *target = [root stringByAppendingPathComponent:@"out/missing.bin"];
            PJDownloadRequest *missing = [[PJDownloadRequest alloc] initWithIdentifier:@"missing-persist"
                                                                             remoteURL:endpoint(@"/not-found")
                                                                             localPath:target
                                                                      sourceIdentifier:nil];
            missing.candidateURLs = @[endpointURL(@"/not-found"), endpointURL(@"/not-found?b=2")];
            missing.sha512 = sha512A;
            missing.expectedSize = @(refA.length);
            [manager registerRequests:@[missing]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.failedCount == 1);

            NSArray<PJDownloadRequest *> *restorable = [PocketJDownloadManager restorableRequests];
            assert(restorable.count == 1);
            PJDownloadRequest *restored = restorable.firstObject;
            assert([restored.identifier isEqualToString:@"missing-persist"]);
            assert([restored.sha512 isEqualToString:sha512A]);
            assert(restored.expectedSize.unsignedIntegerValue == refA.length);
            assert(restored.candidateURLs.count == 2);
            assert([restored.candidateURLs[1].absoluteString isEqualToString:endpoint(@"/not-found?b=2")]);
        }

        /* 9. Range suite: 206 resume, 200-on-Range truncate, 416 restart, bad Content-Range,
              corrupted .part recovery, truncated TCP resume, pre-complete .part commit. */
        {
            /* 9a. Valid 206 partial resume. */
            NSString *t1 = [root stringByAppendingPathComponent:@"out/range-206.bin"];
            writeFile([t1 stringByAppendingString:@".part"], [refA subdataWithRange:NSMakeRange(0, 2048)]);
            PJDownloadRequest *r1 = [[PJDownloadRequest alloc] initWithIdentifier:@"range-206"
                                                                        remoteURL:endpoint(@"/good")
                                                                        localPath:t1
                                                                 sourceIdentifier:nil];
            r1.sha512 = sha512A;
            [manager registerRequests:@[r1]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert([[NSData dataWithContentsOfFile:t1] isEqualToData:refA]);
            NSArray *goodRanges = fetchStats()[@"ranges"][@"/good"];
            assert([goodRanges containsObject:@"bytes=2048-"]);

            /* 9b. Server ignores Range and replies 200 OK -> truncates .part in place in 1 request. */
            NSString *t2 = [root stringByAppendingPathComponent:@"out/range-200.bin"];
            writeFile([t2 stringByAppendingString:@".part"], [refA subdataWithRange:NSMakeRange(0, 2048)]);
            PJDownloadRequest *r2 = [[PJDownloadRequest alloc] initWithIdentifier:@"range-200"
                                                                        remoteURL:endpoint(@"/ignore-range")
                                                                        localPath:t2
                                                                 sourceIdentifier:nil];
            r2.sha512 = sha512A;
            [manager registerRequests:@[r2]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/ignore-range") == 1);
            assert([[NSData dataWithContentsOfFile:t2] isEqualToData:refA]);

            /* 9c. 416 Range Not Satisfiable -> discards oversized .part and restarts from 0. */
            NSString *t3 = [root stringByAppendingPathComponent:@"out/range-416.bin"];
            NSMutableData *oversized = [NSMutableData dataWithLength:20000];
            writeFile([t3 stringByAppendingString:@".part"], oversized);
            PJDownloadRequest *r3 = [[PJDownloadRequest alloc] initWithIdentifier:@"range-416"
                                                                        remoteURL:endpoint(@"/range-416-once")
                                                                        localPath:t3
                                                                 sourceIdentifier:nil];
            r3.sha512 = sha512A;
            [manager registerRequests:@[r3]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/range-416-once") == 2);
            assert([[NSData dataWithContentsOfFile:t3] isEqualToData:refA]);

            /* 9d. Mismatched Content-Range on 206 -> rejects, clears .part, restarts from 0. */
            NSString *t4 = [root stringByAppendingPathComponent:@"out/range-bad-cr.bin"];
            writeFile([t4 stringByAppendingString:@".part"], [refA subdataWithRange:NSMakeRange(0, 2048)]);
            PJDownloadRequest *r4 = [[PJDownloadRequest alloc] initWithIdentifier:@"range-bad-cr"
                                                                        remoteURL:endpoint(@"/bad-content-range")
                                                                        localPath:t4
                                                                 sourceIdentifier:nil];
            r4.sha512 = sha512A;
            [manager registerRequests:@[r4]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/bad-content-range") == 2);
            assert([[NSData dataWithContentsOfFile:t4] isEqualToData:refA]);

            /* 9e. Corrupted .part -> Range finishes -> SHA-512 fails (422) -> discards .part -> retries fresh -> succeeds. */
            NSString *t5 = [root stringByAppendingPathComponent:@"out/range-corrupt-part.bin"];
            NSMutableData *corruptPrefix = [NSMutableData dataWithLength:2048];
            memset(corruptPrefix.mutableBytes, 0xAB, 2048);
            writeFile([t5 stringByAppendingString:@".part"], corruptPrefix);
            PJDownloadRequest *r5 = [[PJDownloadRequest alloc] initWithIdentifier:@"range-corrupt"
                                                                        remoteURL:endpoint(@"/good")
                                                                        localPath:t5
                                                                 sourceIdentifier:nil];
            r5.sha512 = sha512A;
            [manager registerRequests:@[r5]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert([[NSData dataWithContentsOfFile:t5] isEqualToData:refA]);

            /* 9f. Truncated TCP stream -> retains .part -> retries with Range: bytes=4096- -> completes. */
            NSString *t6 = [root stringByAppendingPathComponent:@"out/range-truncate.bin"];
            PJDownloadRequest *r6 = [[PJDownloadRequest alloc] initWithIdentifier:@"range-truncate"
                                                                        remoteURL:endpoint(@"/truncate-once")
                                                                        localPath:t6
                                                                 sourceIdentifier:nil];
            r6.sha512 = sha512A;
            [manager registerRequests:@[r6]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/truncate-once") == 2);
            NSArray *truncRanges = fetchStats()[@"ranges"][@"/truncate-once"];
            assert([truncRanges containsObject:@"bytes=4096-"]);
            assert([[NSData dataWithContentsOfFile:t6] isEqualToData:refA]);

            /* 9g. Complete verified .part already on disk commits atomically with 0 HTTP hits. */
            NSInteger hitsBefore = hitsForPath(@"/good");
            NSString *t7 = [root stringByAppendingPathComponent:@"out/part-ready.bin"];
            writeFile([t7 stringByAppendingString:@".part"], refA);
            PJDownloadRequest *r7 = [[PJDownloadRequest alloc] initWithIdentifier:@"part-ready"
                                                                        remoteURL:endpoint(@"/good")
                                                                        localPath:t7
                                                                 sourceIdentifier:nil];
            r7.sha512 = sha512A;
            [manager registerRequests:@[r7]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/good") == hitsBefore);
            assert([[NSData dataWithContentsOfFile:t7] isEqualToData:refA]);
            assert(![NSFileManager.defaultManager fileExistsAtPath:[t7 stringByAppendingString:@".part"]]);
        }

        /* 10. Concurrent deduplication (different IDs + same path/URL -> 1 HTTP request). */
        {
            [manager registerRequests:@[]];
            manager.maxConcurrentDownloads = 4;
            NSString *sharedPath = [root stringByAppendingPathComponent:@"out/dedup-shared.bin"];
            __block NSInteger callbacks = 0;
            for (int i = 0; i < 4; i++) {
                PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:[NSString stringWithFormat:@"dedup-%d", i]
                                                                             remoteURL:endpoint(@"/slow-dedup")
                                                                             localPath:sharedPath
                                                                      sourceIdentifier:nil];
                req.sha512 = sha512A;
                req.completion = ^(BOOL success, NSError *error) {
                    assert(success && error == nil);
                    callbacks++;
                };
                [manager enqueueRequest:req];
            }
            assert(waitForCondition(^BOOL{ return callbacks == 4; }, 10));
            assert(manager.finishedCount == 4);
            assert(hitsForPath(@"/slow-dedup") == 1);
            assert([[NSData dataWithContentsOfFile:sharedPath] isEqualToData:refA]);
        }

        /* 11. Concurrent deduplication (SAME identifier enqueued twice while active -> 1 HTTP request, both notified). */
        {
            [manager registerRequests:@[]];
            NSString *samePath = [root stringByAppendingPathComponent:@"out/dedup-sameid.bin"];
            __block NSInteger callbacks = 0;
            PJDownloadRequest *first = [[PJDownloadRequest alloc] initWithIdentifier:@"same-id"
                                                                           remoteURL:endpoint(@"/slow-dedup-sameid")
                                                                           localPath:samePath
                                                                    sourceIdentifier:nil];
            first.sha512 = sha512A;
            first.completion = ^(BOOL success, NSError *error) {
                assert(success && error == nil);
                callbacks++;
            };
            PJDownloadRequest *second = [[PJDownloadRequest alloc] initWithIdentifier:@"same-id"
                                                                            remoteURL:endpoint(@"/slow-dedup-sameid")
                                                                            localPath:samePath
                                                                     sourceIdentifier:nil];
            second.sha512 = sha512A;
            second.completion = ^(BOOL success, NSError *error) {
                assert(success && error == nil);
                callbacks++;
            };
            [manager enqueueRequest:first];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            [manager enqueueRequest:second];
            assert(waitForCondition(^BOOL{ return callbacks == 2; }, 10));
            assert(hitsForPath(@"/slow-dedup-sameid") == 1);
            assert([[NSData dataWithContentsOfFile:samePath] isEqualToData:refA]);
        }

        /* 12. Same localPath with DIFFERENT URLs/hashes is serialized (no .part corruption). */
        {
            NSString *contestedPath = [root stringByAppendingPathComponent:@"out/contested.bin"];
            PJDownloadRequest *reqA = [[PJDownloadRequest alloc] initWithIdentifier:@"contest-a"
                                                                          remoteURL:endpoint(@"/good")
                                                                          localPath:contestedPath
                                                                   sourceIdentifier:nil];
            reqA.sha512 = sha512A;
            PJDownloadRequest *reqB = [[PJDownloadRequest alloc] initWithIdentifier:@"contest-b"
                                                                          remoteURL:endpoint(@"/good-b")
                                                                          localPath:contestedPath
                                                                   sourceIdentifier:nil];
            reqB.sha512 = sha512B;
            [manager registerRequests:@[reqA, reqB]];
            [manager start];
            assert(waitFor(manager, 2, 10));
            assert(manager.finishedCount == 2 && manager.failedCount == 0);
            assert([[NSData dataWithContentsOfFile:contestedPath] isEqualToData:refB]);
        }

        /* 13. Explicit concurrency cap on an independent manager. */
        {
            PocketJDownloadManager *manager = [PocketJDownloadManager new];
            manager.maxConcurrentDownloads = 2;
            NSMutableArray<PJDownloadRequest *> *batch = [NSMutableArray array];
            for (int i = 1; i <= 4; i++) {
                NSString *p = [root stringByAppendingPathComponent:[NSString stringWithFormat:@"out/limit-%d.bin", i]];
                PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:[NSString stringWithFormat:@"limit-%d", i]
                                                                             remoteURL:endpoint([NSString stringWithFormat:@"/slow-limit-%d", i])
                                                                             localPath:p
                                                                      sourceIdentifier:nil];
                req.sha512 = sha512B;
                [batch addObject:req];
            }
            [manager registerRequests:batch];
            [manager start];
            assert(waitFor(manager, 4, 15));
            assert(manager.finishedCount == 4);
            NSInteger peak = [fetchStats()[@"peakLimitCount"] integerValue];
            assert(peak >= 1 && peak <= 2);
        }

        /* The preference applies to a manager already created before the switch. */
        {
            PocketJDownloadManager *userManager = [PocketJDownloadManager new];
            [userManager enableUserConcurrencyPolicy];
            serialDownloads = YES;
            NSMutableArray *batch = [NSMutableArray array];
            for (int i = 1; i <= 4; i++) {
                NSString *name = [NSString stringWithFormat:@"serial-%d", i];
                PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:name
                    remoteURL:endpoint([@"/slow-" stringByAppendingString:name])
                    localPath:[root stringByAppendingPathComponent:name] sourceIdentifier:nil];
                req.sha512 = sha512B;
                [batch addObject:req];
            }
            [userManager registerRequests:batch];
            [userManager start];
            assert(waitFor(userManager, 4, 15));
            assert(userManager.finishedCount == 4);
            assert([fetchStats()[@"peakSerialCount"] integerValue] == 1);
            serialDownloads = NO;
        }

        /* 14. cancelRequest: aborts an in-flight download promptly and keeps .part on disk. */
        {
            NSString *cancelTarget = [root stringByAppendingPathComponent:@"out/cancel-single.bin"];
            PJDownloadRequest *req = [[PJDownloadRequest alloc] initWithIdentifier:@"cancel-single"
                                                                         remoteURL:endpoint(@"/slow-cancel")
                                                                         localPath:cancelTarget
                                                                  sourceIdentifier:nil];
            __block BOOL done = NO;
            __block BOOL gotSuccess = YES;
            __block NSError *gotError = nil;
            req.completion = ^(BOOL success, NSError *error) {
                gotSuccess = success;
                gotError = error;
                done = YES;
            };
            [manager registerRequests:@[req]];
            [manager start];
            /* Wait until at least one chunk has landed in .part. */
            NSString *part = [cancelTarget stringByAppendingString:@".part"];
            assert(waitForCondition(^BOOL{
                NSDictionary *attrs = [NSFileManager.defaultManager attributesOfItemAtPath:part error:NULL];
                return [attrs[NSFileSize] longLongValue] > 0;
            }, 5));
            NSDate *cancelStart = [NSDate date];
            [manager cancelRequest:req];
            assert(waitForCondition(^BOOL{ return done; }, 1.5));
            assert([[NSDate date] timeIntervalSinceDate:cancelStart] < 1.5);
            assert(!gotSuccess);
            assert(gotError.code == NSURLErrorCancelled);
            assert([NSFileManager.defaultManager fileExistsAtPath:part]);
            assert(![NSFileManager.defaultManager fileExistsAtPath:cancelTarget]);
        }

        /* 15. Batch cancel resets running state and allows a new batch immediately; pause/resume works. */
        {
            NSString *slowTarget = [root stringByAppendingPathComponent:@"out/cancel-batch.bin"];
            PJDownloadRequest *slow = [[PJDownloadRequest alloc] initWithIdentifier:@"cancel-batch"
                                                                          remoteURL:endpoint(@"/slow-cancel")
                                                                          localPath:slowTarget
                                                                   sourceIdentifier:nil];
            [manager registerRequests:@[slow]];
            [manager start];
            assert(waitForCondition(^BOOL{ return manager.running; }, 5));
            [manager cancel];
            assert(!manager.running);

            /* New batch with pause + resume succeeds cleanly without interference from old batch. */
            NSString *afterTarget = [root stringByAppendingPathComponent:@"out/after-cancel.bin"];
            PJDownloadRequest *after = [[PJDownloadRequest alloc] initWithIdentifier:@"after-cancel"
                                                                           remoteURL:endpoint(@"/slow-pause")
                                                                           localPath:afterTarget
                                                                    sourceIdentifier:nil];
            after.sha512 = sha512A;
            [manager registerRequests:@[after]];
            [manager start];
            assert(waitForCondition(^BOOL{ return manager.running; }, 5));
            [manager pause];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.15]];
            [manager resume];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1 && manager.failedCount == 0);
            assert([[NSData dataWithContentsOfFile:afterTarget] isEqualToData:refA]);
        }

        /* 16. Multi-threaded concurrent registration stress test (X-01/X-02 regression). */
        {
            PocketJDownloadManager *racer = PocketJDownloadManager.shared;
            [racer registerRequests:@[]];
            dispatch_group_t producers = dispatch_group_create();
            for (int t = 0; t < 4; t++) {
                dispatch_group_enter(producers);
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
                    for (int i = 0; i < 400; i++) {
                        NSString *name = [NSString stringWithFormat:@"race-%d-%d", t, i];
                        PJDownloadRequest *request = [[PJDownloadRequest alloc]
                            initWithIdentifier:name
                            remoteURL:@"http://127.0.0.1:1/race"
                            localPath:[root stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"out/race-%d-%d", t, i]]
                            sourceIdentifier:nil];
                        request.optional = YES;
                        [racer enqueueRequest:request];
                    }
                    dispatch_group_leave(producers);
                });
            }
            dispatch_group_wait(producers, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
            for (int i = 0; i < 50; i++) {
                (void)racer.overallProgress;
                (void)racer.requests.count;
            }
            assert(racer.requests.count == 1600);
            [racer registerRequests:@[]];
            assert(racer.requests.count == 0);
            assert(!racer.running);
        }

        /* 17. Additional hardening cases: symlink .part protection, directory target EISDIR,
               partial-waiter cancel on coalesced group, HTTP 429 retry, If-Range refresh. */
        {
            /* 17a. Symlink at .part must never overwrite the symlink target. */
            NSString *victim = [root stringByAppendingPathComponent:@"out/symlink-victim.bin"];
            writeFile(victim, refB);
            NSString *symTarget = [root stringByAppendingPathComponent:@"out/symlink-dl.bin"];
            NSString *symPart = [symTarget stringByAppendingString:@".part"];
            [NSFileManager.defaultManager createDirectoryAtPath:[symTarget stringByDeletingLastPathComponent]
                                    withIntermediateDirectories:YES attributes:nil error:NULL];
            assert([NSFileManager.defaultManager createSymbolicLinkAtPath:symPart withDestinationPath:victim error:NULL]);
            PJDownloadRequest *symReq = [[PJDownloadRequest alloc] initWithIdentifier:@"symlink-part"
                                                                            remoteURL:endpoint(@"/good")
                                                                            localPath:symTarget
                                                                     sourceIdentifier:nil];
            symReq.sha512 = sha512A;
            [manager registerRequests:@[symReq]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert([[NSData dataWithContentsOfFile:symTarget] isEqualToData:refA]);
            assert([[NSData dataWithContentsOfFile:victim] isEqualToData:refB]);

            /* 17b. Existing directory at localPath fails cleanly with EISDIR and is preserved. */
            NSString *dirTarget = [root stringByAppendingPathComponent:@"out/existing-dir"];
            NSString *sentinelInDir = [dirTarget stringByAppendingPathComponent:@"keep.txt"];
            writeFile(sentinelInDir, refB);
            PJDownloadRequest *dirReq = [[PJDownloadRequest alloc] initWithIdentifier:@"dir-target"
                                                                            remoteURL:endpoint(@"/good")
                                                                            localPath:dirTarget
                                                                     sourceIdentifier:nil];
            [manager registerRequests:@[dirReq]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.failedCount == 1);
            assert([[NSData dataWithContentsOfFile:sentinelInDir] isEqualToData:refB]);

            /* 17c. Cancelling the primary waiter in a coalesced group lets surviving waiters finish. */
            [manager registerRequests:@[]];
            NSString *partialCancelPath = [root stringByAppendingPathComponent:@"out/dedup-partial-cancel.bin"];
            __block BOOL req1Done = NO, req1OK = YES;
            __block BOOL req2Done = NO, req2OK = NO;
            PJDownloadRequest *c1 = [[PJDownloadRequest alloc] initWithIdentifier:@"pc-1"
                                                                        remoteURL:endpoint(@"/slow-dedup-cancel")
                                                                        localPath:partialCancelPath
                                                                 sourceIdentifier:nil];
            c1.sha512 = sha512A;
            c1.completion = ^(BOOL success, NSError *error) {
                req1OK = success;
                req1Done = YES;
            };
            PJDownloadRequest *c2 = [[PJDownloadRequest alloc] initWithIdentifier:@"pc-2"
                                                                        remoteURL:endpoint(@"/slow-dedup-cancel")
                                                                        localPath:partialCancelPath
                                                                 sourceIdentifier:nil];
            c2.sha512 = sha512A;
            c2.completion = ^(BOOL success, NSError *error) {
                req2OK = success;
                req2Done = YES;
            };
            [manager enqueueRequest:c1];
            [manager enqueueRequest:c2];
            [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
            [manager cancelRequest:c1];
            assert(waitForCondition(^BOOL{ return req1Done && req2Done; }, 10));
            assert(!req1OK && req2OK);
            assert(hitsForPath(@"/slow-dedup-cancel") == 1);
            assert([[NSData dataWithContentsOfFile:partialCancelPath] isEqualToData:refA]);

            /* 17d. HTTP 429 retries and succeeds. */
            NSString *t429 = [root stringByAppendingPathComponent:@"out/retry-429.bin"];
            PJDownloadRequest *r429 = [[PJDownloadRequest alloc] initWithIdentifier:@"retry-429"
                                                                          remoteURL:endpoint(@"/flaky-429")
                                                                          localPath:t429
                                                                   sourceIdentifier:nil];
            r429.sha512 = sha512A;
            [manager registerRequests:@[r429]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/flaky-429") == 2);

            /* 17e. Truncation with ETag sends If-Range on retry and handles 200 OK updated file. */
            NSString *tIfRange = [root stringByAppendingPathComponent:@"out/if-range.bin"];
            PJDownloadRequest *rIfRange = [[PJDownloadRequest alloc] initWithIdentifier:@"if-range"
                                                                              remoteURL:endpoint(@"/truncate-if-range")
                                                                              localPath:tIfRange
                                                                       sourceIdentifier:nil];
            rIfRange.sha512 = sha512B;
            [manager registerRequests:@[rIfRange]];
            [manager start];
            assert(waitFor(manager, 1, 10));
            assert(manager.finishedCount == 1);
            assert(hitsForPath(@"/truncate-if-range") == 2);
            assert([[NSData dataWithContentsOfFile:tIfRange] isEqualToData:refB]);
        }

        /* 18. A finished/cleared batch leaves nothing to resume. */
        assert([PocketJDownloadManager restorableRequests].count == 0);
        [PocketJDownloadManager clearStoredState];

        puts("PASS: atomic commit, hashes(sha1/256/512), expectedSize, retry, candidateURLs failover, Range(206/200/416/bad-CR/corrupt/truncate), dedup, concurrency cap, cancel/pause/resume and stress tests.");
    }
    return 0;
}
`;

try {
    const rendered = harness
        .replaceAll('@@ROOT@@', build)
        .replaceAll('@@BASE_URL@@', baseURL)
        .replaceAll('@@SHA1_A@@', hashesA.sha1)
        .replaceAll('@@SHA256_A@@', hashesA.sha256)
        .replaceAll('@@SHA512_A@@', hashesA.sha512)
        .replaceAll('@@SHA512_B@@', hashesB.sha512);

    const source = join(build, 'download-tests.m');
    writeFileSync(source, rendered);
    execFileSync('xcrun', ['--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
        '-Wall', '-Wextra', '-Wno-unused-parameter', '-Wno-deprecated-declarations',
        '-framework', 'Foundation', '-I', join(root, 'Natives'),
        join(root, 'Natives/PocketJEnvironment.c'),
        join(root, 'Natives/PocketJSourceRegistry.m'),
        join(root, 'Natives/PocketJDownloadManager.m'),
        source, '-o', join(build, 'download-tests')], { stdio: 'inherit' });
    await new Promise((resolve, reject) => {
        const child = spawn(join(build, 'download-tests'), [], { stdio: 'inherit' });
        child.on('error', reject);
        child.on('exit', (code, signal) => {
            if (code === 0) resolve();
            else reject(new Error(`download-tests exited with code=${code} signal=${signal}`));
        });
    });

    assert.equal(stats.hits['/flaky-503'], 3, 'flaky-503 must retry twice then succeed on 3rd attempt');
    assert.equal(stats.hits['/ignore-range'], 1, '200-on-Range must truncate in place in 1 request');
    assert.equal(stats.hits['/range-416-once'], 2, '416 must clear .part and restart once without Range');
    assert.equal(stats.hits['/bad-content-range'], 2, 'invalid Content-Range must clear .part and restart once');
    assert.equal(stats.hits['/truncate-once'], 2, 'truncated stream must resume via Range on retry');
    assert.equal(stats.hits['/slow-dedup'], 1, 'concurrent same-path requests must coalesce to 1 HTTP request');
    assert.equal(stats.hits['/slow-dedup-sameid'], 1, 'concurrent same-id requests must coalesce to 1 HTTP request');
    assert.equal(stats.hits['/slow-dedup-cancel'], 1, 'partial waiter cancel must not re-fetch for surviving waiters');
    assert.equal(stats.hits['/flaky-429'], 2, 'HTTP 429 must retry and succeed');
    assert.equal(stats.hits['/truncate-if-range'], 2, 'truncated ETag retry must send If-Range and accept 200 OK refresh');
    assert.ok(stats.peakLimitCount >= 1 && stats.peakLimitCount <= 2, `peak concurrency must stay <= 2 (got ${stats.peakLimitCount})`);

    console.log('PASS: unified download manager checks.');
} finally {
    await new Promise((resolve) => server.close(resolve));
    rmSync(build, { recursive: true, force: true });
}
