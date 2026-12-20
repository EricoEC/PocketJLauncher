import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-shared-'));

const harness = `
#include <assert.h>
#include <stdio.h>
#import <Foundation/Foundation.h>
#import "PocketJSharedResources.h"

int main(void) {
    @autoreleasepool {
        NSString *root = @"@@ROOT@@";
        setenv("POCKETJ_HOME", [root stringByAppendingPathComponent:@"home"].fileSystemRepresentation, 1);
        NSFileManager *manager = [NSFileManager defaultManager];
        NSString *instance = [root stringByAppendingPathComponent:@"home/instances/pack"];
        NSString *libraryFile = [instance stringByAppendingPathComponent:@"libraries/net/minecraft/brigadier.jar"];
        NSString *assetFile = [instance stringByAppendingPathComponent:@"assets/aa/bb"];
        [manager createDirectoryAtPath:[libraryFile stringByDeletingLastPathComponent]
              withIntermediateDirectories:YES attributes:nil error:NULL];
        [manager createDirectoryAtPath:[assetFile stringByDeletingLastPathComponent]
              withIntermediateDirectories:YES attributes:nil error:NULL];
        [@"library" writeToFile:libraryFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        [@"asset" writeToFile:assetFile atomically:YES encoding:NSUTF8StringEncoding error:NULL];

        assert(![PocketJSharedResources instanceUsesSharedResources:instance]);
        assert([PocketJSharedResources instanceNeedsSharedMigration:instance]);
        NSError *error = nil;
        assert([PocketJSharedResources migrateInstanceAtPath:instance error:&error]);
        assert(error == nil);

        /* The instance links to the shared copy and the files live there. */
        assert([PocketJSharedResources instanceUsesSharedResources:instance]);
        NSString *sharedLibrary = [PocketJSharedResources sharedLibraryRoot];
        NSString *sharedAsset = [PocketJSharedResources sharedAssetRoot];
        assert(sharedLibrary.length && sharedAsset.length);
        assert([manager fileExistsAtPath:
            [sharedLibrary stringByAppendingPathComponent:@"net/minecraft/brigadier.jar"]]);
        assert([manager fileExistsAtPath:
            [sharedAsset stringByAppendingPathComponent:@"aa/bb"]]);
        NSString *link = [instance stringByAppendingPathComponent:@"libraries"];
        NSString *destination = [manager destinationOfSymbolicLinkAtPath:link error:NULL];
        assert([destination isEqualToString:@"../../shared/libraries"]);
        /* The instance folder itself is gone, the link took its place. */
        assert([[manager attributesOfItemAtPath:link error:NULL][NSFileType] isEqualToString:NSFileTypeSymbolicLink]);

        /* The log of the migration is kept. */
        NSString *log = [PocketJSharedResources migrationLogForInstance:instance];
        assert(log.length);
        assert([log containsString:@"[Migration]"]);

        /* A second run does not change anything. */
        assert([PocketJSharedResources migrateInstanceAtPath:instance error:&error]);
        assert([manager fileExistsAtPath:
            [sharedLibrary stringByAppendingPathComponent:@"net/minecraft/brigadier.jar"]]);

        /* An instance that already uses the shared copy is not migrated
           again, so a permanent problem is not retried on every launch. */
        assert(![PocketJSharedResources instanceNeedsSharedMigration:instance]);

        // Model an over-install: the data container UUID changes, not the files.
        NSString *home = [root stringByAppendingPathComponent:@"home"];
        NSString *alias = [home stringByAppendingPathComponent:@"minecraft"];
        assert([manager createSymbolicLinkAtPath:alias withDestinationPath:instance error:NULL]);
        for (NSString *name in @[@"assets", @"libraries"]) {
            NSString *path = [instance stringByAppendingPathComponent:name];
            assert([manager removeItemAtPath:path error:NULL]);
            NSString *old = [@"/private/var/mobile/Containers/Data/Application/01234567-89AB-CDEF-0123-456789ABCDEF/Documents/shared" stringByAppendingPathComponent:name];
            assert([manager createSymbolicLinkAtPath:path withDestinationPath:old error:NULL]);
        }
        assert(![manager fileExistsAtPath:libraryFile]);
        assert(![PocketJSharedResources instanceUsesSharedResources:instance]);
        [PocketJSharedResources reconnectSharedLinksForInstance:alias inHome:home];
        assert([manager fileExistsAtPath:libraryFile] && [manager fileExistsAtPath:assetFile]);
        assert([PocketJSharedResources instanceUsesSharedResources:instance]);
        NSString *moved = [root stringByAppendingPathComponent:@"new-container"];
        assert([manager moveItemAtPath:home toPath:moved error:NULL]);
        NSString *pack = [moved stringByAppendingPathComponent:@"instances/pack"];
        assert([manager fileExistsAtPath:[pack stringByAppendingPathComponent:@"libraries/net/minecraft/brigadier.jar"]]);
        NSString *custom = [pack stringByAppendingPathComponent:@"libraries"];
        assert([manager removeItemAtPath:custom error:NULL]);
        assert([manager createSymbolicLinkAtPath:custom withDestinationPath:@"/custom/shared/libraries" error:NULL]);
        [PocketJSharedResources reconnectSharedLinksForInstance:pack inHome:moved];
        assert([[manager destinationOfSymbolicLinkAtPath:custom error:NULL] isEqual:@"/custom/shared/libraries"]);
        puts("PASS: old sandbox links recovered, second move transparent, custom link preserved.");
        puts("PASS: shared libraries and assets with links and a migration log.");
    }
    return 0;
}
`;

const source = join(build, 'shared-tests.m');
writeFileSync(source, harness.replace('@@ROOT@@', build));
execFileSync('xcrun', ['--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
    '-framework', 'Foundation', '-I', join(root, 'Natives'),
    join(root, 'Natives/PocketJEnvironment.c'),
    join(root, 'Natives/PocketJSharedResources.m'),
    source, '-o', join(build, 'shared-tests')]);
execFileSync(join(build, 'shared-tests'), { stdio: 'inherit' });

rmSync(build, { recursive: true, force: true });
console.log('PASS: shared resource checks.');
