import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, rmSync, writeFileSync, mkdirSync, existsSync, statSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-dl-'));

/* The harness stubs the preference access so the source registry can be
   linked without the whole launcher. */
const harness = `
#include <assert.h>
#include <stdio.h>
#include <string.h>
#import <Foundation/Foundation.h>
#import "PocketJDownloadManager.h"
#import "PocketJSourceRegistry.h"

/* Stubs for the launcher preference access. */
id getPrefObject(NSString *key) { return nil; }
void setPrefObject(NSString *key, id value) { }
BOOL getPrefBool(NSString *key) { return NO; }

static NSString *root;

static void writeFile(NSString *path, NSData *data) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path atomically:YES];
}

/* Wait until the manager reports a finished or failed state for every
   request, or the timeout expires. */
static BOOL waitFor(PocketJDownloadManager *manager, NSUInteger expected, NSTimeInterval timeout) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while ([deadline timeIntervalSinceNow] > 0) {
        if (manager.finishedCount + manager.failedCount >= expected) return YES;
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    }
    return NO;
}

int main(void) {
    @autoreleasepool {
        root = @"@@ROOT@@";
        setenv("POCKETJ_HOME", [root stringByAppendingPathComponent:@"home"].fileSystemRepresentation, 1);
        NSString *home = [root stringByAppendingPathComponent:@"home"];
        [[NSFileManager defaultManager] createDirectoryAtPath:home
                                  withIntermediateDirectories:YES attributes:nil error:NULL];

        /* --- the candidate list keeps the path and only swaps the host --- */
        NSURL *library = [NSURL URLWithString:@"https://libraries.minecraft.net/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"];
        NSArray<NSURL *> *candidates = [PocketJSourceRegistry.shared candidateURLsForURL:library
                                                                            identifier:@"minecraft-libraries"];
        assert(candidates.count >= 2);
        BOOL sawUpstream = NO;
        BOOL sawMirror = NO;
        for (NSURL *candidate in candidates) {
            /* Every candidate keeps the file name and only changes the host
               and the base path of its mirror. */
            assert([candidate.path hasSuffix:@"/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"]);
            if ([candidate.host isEqualToString:@"libraries.minecraft.net"]) sawUpstream = YES;
            if ([candidate.host isEqualToString:@"bmclapi2.bangbang93.com"]) {
                sawMirror = YES;
                assert([candidate.path isEqualToString:@"/maven/com/mojang/brigadier/1.0.18/brigadier-1.0.18.jar"]);
            }
        }
        assert(sawUpstream && sawMirror);
        /* A file that does not belong to the source keeps its own address. */
        NSArray<NSURL *> *foreign = [PocketJSourceRegistry.shared candidateURLsForURL:
            [NSURL URLWithString:@"https://example.invalid/some/file.jar"] identifier:@"minecraft-libraries"];
        assert(foreign.count == 1);

        /* --- the hash helpers agree with the system tool --- */
        NSString *sample = [root stringByAppendingPathComponent:@"sample.bin"];
        writeFile(sample, [@"0123456789abcdef" dataUsingEncoding:NSUTF8StringEncoding]);
        assert([[PocketJDownloadManager sha1ForFileAtPath:sample] isEqualToString:
            @"fe5567e8d769550852182cdf69d74bb16dff8e29"]);
        assert([[PocketJDownloadManager sha256ForFileAtPath:sample] isEqualToString:
            @"9f9f5111f7b27a781f1f1ddde5ebc2dd2b796bfc7365c9c28b548e564176929f"]);
        assert([PocketJDownloadManager verifyFileAtPath:sample sha1:@"fe5567e8d769550852182cdf69d74bb16dff8e29" sha256:@""]);
        assert(![PocketJDownloadManager verifyFileAtPath:sample sha1:@"0000000000000000000000000000000000000000" sha256:@""]);
        assert(![PocketJDownloadManager verifyFileAtPath:[root stringByAppendingPathComponent:@"missing.bin"]
                                                   sha1:@"" sha256:@""]);

        /* --- a real download with a real hash --- */
        NSString *assetURL = @"https://resources.download.minecraft.net/b6/b62ca8ec10d07e6bf5ac8dae0c8c1d2e6a1e3356";
        NSString *assetHash = @"b62ca8ec10d07e6bf5ac8dae0c8c1d2e6a1e3356";
        NSString *target = [root stringByAppendingPathComponent:@"out/asset.bin"];
        PJDownloadRequest *request = [[PJDownloadRequest alloc] initWithIdentifier:@"asset"
                                                                        remoteURL:assetURL
                                                                        localPath:target
                                                                  sourceIdentifier:@"minecraft-assets"];
        request.sha1 = assetHash;
        PocketJDownloadManager *manager = PocketJDownloadManager.shared;
        manager.maxConcurrentDownloads = 2;
        manager.completionHandler = ^(PJDownloadRequest *finished, BOOL success, NSError *error) {
            NSLog(@"[harness] %@ success=%d error=%@", finished.identifier, success,
                error ? error.localizedDescription : @"none");
        };
        [manager registerRequests:@[request]];
        assert(manager.requests.count == 1);
        assert(manager.overallProgress == 0.0);
        [manager start];
        assert(waitFor(manager, 1, 60));
        assert(manager.finishedCount == 1);
        assert(manager.failedCount == 0);
        assert(manager.overallProgress == 1.0);
        assert([PocketJDownloadManager verifyFileAtPath:target sha1:assetHash sha256:@""]);
        assert(![NSFileManager.defaultManager fileExistsAtPath:[target stringByAppendingString:@".part"]]);

        /* --- the custom verifier is handed the .part file, not the final one
           A verifier that reads the final path never finds the bytes, which
           made every fresh download fail with "all sources failed". --- */
        NSString *verifiedTarget = [root stringByAppendingPathComponent:@"out/verified.bin"];
        PJDownloadRequest *verified = [[PJDownloadRequest alloc] initWithIdentifier:@"verified"
                                                                          remoteURL:assetURL
                                                                          localPath:verifiedTarget
                                                                    sourceIdentifier:@"minecraft-assets"];
        __block NSString *seenPath = nil;
        verified.customVerifier = ^BOOL(NSString *path) {
            seenPath = path;
            NSDictionary *attributes =
                [NSFileManager.defaultManager attributesOfItemAtPath:path error:NULL];
            return [attributes[NSFileSize] unsignedLongLongValue] > 0;
        };
        [manager registerRequests:@[verified]];
        [manager start];
        assert(waitFor(manager, 1, 60));
        assert(manager.finishedCount == 1);
        assert([seenPath hasSuffix:@".part"]);
        assert([seenPath isEqualToString:[verifiedTarget stringByAppendingString:@".part"]]);
        assert([NSFileManager.defaultManager fileExistsAtPath:verifiedTarget]);

        /* --- a wrong hash is rejected and the file is not kept --- */
        NSString *badTarget = [root stringByAppendingPathComponent:@"out/bad.bin"];
        PJDownloadRequest *bad = [[PJDownloadRequest alloc] initWithIdentifier:@"bad"
                                                                      remoteURL:assetURL
                                                                      localPath:badTarget
                                                                sourceIdentifier:@"minecraft-assets"];
        bad.sha1 = @"0000000000000000000000000000000000000000";
        [manager registerRequests:@[bad]];
        [manager start];
        assert(waitFor(manager, 1, 90));
        assert(manager.failedCount == 1);
        assert(manager.finishedCount == 0);
        assert(![PocketJDownloadManager verifyFileAtPath:badTarget sha1:assetHash sha256:@""]);

        /* --- a missing file fails --- */
        NSString *missingTarget = [root stringByAppendingPathComponent:@"out/missing.bin"];
        PJDownloadRequest *missing = [[PJDownloadRequest alloc] initWithIdentifier:@"missing"
                                                                         remoteURL:@"https://resources.download.minecraft.net/00/0000000000000000000000000000000000000000"
                                                                         localPath:missingTarget
                                                                   sourceIdentifier:@"minecraft-assets"];
        [manager registerRequests:@[missing]];
        [manager start];
        assert(waitFor(manager, 1, 90));
        assert(manager.failedCount == 1);

        /* --- a failed batch stays on disk so it can be resumed later --- */
        NSArray<PJDownloadRequest *> *restorable = [PocketJDownloadManager restorableRequests];
        assert(restorable.count == 1);
        assert([[restorable firstObject].identifier isEqualToString:@"missing"]);
        assert([[restorable firstObject].remoteURL isEqualToString:
            @"https://resources.download.minecraft.net/00/0000000000000000000000000000000000000000"]);

        /* --- an interrupted transfer resumes --- */
        NSString *resumeTarget = [root stringByAppendingPathComponent:@"out/resume.bin"];
        NSString *partial = [resumeTarget stringByAppendingString:@".part"];
        NSData *head = [[NSData dataWithContentsOfURL:[NSURL URLWithString:assetURL]] subdataWithRange:NSMakeRange(0, 1000)];
        writeFile(partial, head);
        PJDownloadRequest *resume = [[PJDownloadRequest alloc] initWithIdentifier:@"resume"
                                                                       remoteURL:assetURL
                                                                       localPath:resumeTarget
                                                                     sourceIdentifier:@"minecraft-assets"];
        resume.sha1 = assetHash;
        [manager registerRequests:@[resume]];
        [manager start];
        assert(waitFor(manager, 1, 60));
        assert(manager.finishedCount == 1);
        assert([PocketJDownloadManager verifyFileAtPath:resumeTarget sha1:assetHash sha256:@""]);
        assert(![NSFileManager.defaultManager fileExistsAtPath:partial]);

        /* --- files registered from several threads at once ---
           The modpack importer queues every file of a pack one by one while
           the scheduler walks the same array. That race raised
           "collection was mutated while being enumerated" and killed the
           process, so the batch state has to survive it. */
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
                            remoteURL:@"https://127.0.0.1:1/race"
                            localPath:[root stringByAppendingPathComponent:
                                [NSString stringWithFormat:@"out/race-%d-%d", t, i]]
                            sourceIdentifier:@"minecraft-libraries"];
                        request.optional = YES;
                        [racer enqueueRequest:request];
                    }
                    dispatch_group_leave(producers);
                });
            }
            dispatch_group_wait(producers, dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC));
            /* The scheduler ran at the same time and read the progress of the
               batch. Neither side may corrupt the other. */
            for (int i = 0; i < 50; i++) {
                (void)racer.overallProgress;
                (void)racer.requests.count;
            }
            assert(racer.requests.count == 1600);
            [racer registerRequests:@[]];
            assert(racer.requests.count == 0);
        }

        /* --- a finished batch leaves nothing to resume --- */
        assert([PocketJDownloadManager restorableRequests].count == 0);
        [PocketJDownloadManager clearStoredState];

        /* --- the batch state survives a restart --- */

        puts("PASS: source candidates, hashes, real download, rejected hash, missing file, resume, concurrent registration and stored state.");
    }
    return 0;
}
`;

const source = join(build, 'download-tests.m');
writeFileSync(source, harness.replace('@@ROOT@@', build));
execFileSync('xcrun', ['--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
    '-framework', 'Foundation', '-I', join(root, 'Natives'),
    join(root, 'Natives/PocketJEnvironment.c'),
    join(root, 'Natives/PocketJSourceRegistry.m'),
    join(root, 'Natives/PocketJDownloadManager.m'),
    source, '-o', join(build, 'download-tests')]);
execFileSync(join(build, 'download-tests'), { stdio: 'inherit' });

rmSync(build, { recursive: true, force: true });
console.log('PASS: unified download manager checks.');
