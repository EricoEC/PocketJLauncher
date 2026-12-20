import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, rmSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-s4s8-'));

// Provide minimal macOS stubs so PLProfiles.m (which includes utils.h / UIKit.h)
// can also be compiled and executed directly in the macOS test harness.
const stubDir = join(build, 'stubs');
mkdirSync(join(stubDir, 'UIKit'), { recursive: true });
writeFileSync(join(stubDir, 'UIKit/UIKit.h'), `
#import <Foundation/Foundation.h>
typedef double CGFloat;
typedef NSEdgeInsets UIEdgeInsets;
@interface UIViewController : NSObject @end
@interface UIButton : NSObject @end
`);
writeFileSync(join(stubDir, 'utils.h'), `
#pragma once
#import <Foundation/Foundation.h>
NSMutableDictionary *parseJSONFromFile(NSString *path);
NSError *saveJSONToFile(NSDictionary *dict, NSString *path);
`);
writeFileSync(join(stubDir, 'LauncherPreferences.h'), `
#pragma once
#import <Foundation/Foundation.h>
id getPrefObject(NSString *key);
`);

const harness = `
#include <assert.h>
#include <stdio.h>
#import <Foundation/Foundation.h>
#include "PocketJEnvironment.h"
#import "PocketJSharedResources.h"
#import "PLProfiles.h"
#import "Core/PJResourceStore.h"
#import "Core/PJInstanceSnapshot.h"
#import "Core/PJComponentResolver.h"
#import "Core/PJInstanceManager.h"

id getPrefObject(NSString *key) {
    if ([key isEqualToString:@"video.renderer"]) return @"libmobileglues.dylib";
    if ([key isEqualToString:@"java.java_args"]) return @"-Xmx2G";
    return @"";
}

NSMutableDictionary *parseJSONFromFile(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    if (!data.length) return [@{@"NSErrorObject": @"missing"} mutableCopy];
    NSError *err = nil;
    id obj = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&err];
    if (![obj isKindOfClass:NSDictionary.class]) return [@{@"NSErrorObject": err ?: @"invalid"} mutableCopy];
    return obj;
}

NSError *saveJSONToFile(NSDictionary *dict, NSString *path) {
    NSError *err = nil;
    NSData *data = [NSJSONSerialization dataWithJSONObject:dict options:NSJSONWritingPrettyPrinted error:&err];
    if (!data) return err;
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    [data writeToFile:path options:NSDataWritingAtomic error:&err];
    return err;
}

static void writeFile(NSString *path, NSString *content) {
    NSFileManager *fm = NSFileManager.defaultManager;
    [fm createDirectoryAtPath:[path stringByDeletingLastPathComponent]
  withIntermediateDirectories:YES attributes:nil error:NULL];
    assert([content writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL]);
}

static NSString *readFile(NSString *path) {
    return [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
}

int main(void) {
    @autoreleasepool {
        NSString *root = @"@@ROOT@@";
        NSString *home = [root stringByAppendingPathComponent:@"home"];
        PocketJSetEnv("POCKETJ_HOME", home.fileSystemRepresentation, 1);

        NSFileManager *fm = NSFileManager.defaultManager;
        PJInstanceManager *mgr = [[PJInstanceManager alloc] initWithHomeRoot:home];
        PJResourceStore *store = mgr.resourceStore;
        assert(mgr != nil && store != nil);
        NSError *error = nil;
        assert([store ensureDirectoryStructure:&error]);

        /* ------------------------------------------------------------------ */
        /* 1. Shared Core Registration + 5 Instances Without Re-Downloading   */
        /* ------------------------------------------------------------------ */
        NSString *seedInst = [mgr.instancesRoot stringByAppendingPathComponent:@"seed-1.21.11"];
        writeFile([seedInst stringByAppendingPathComponent:@"versions/1.21.11/1.21.11.json"],
                  @"{\\"id\\":\\"1.21.11\\",\\"mainClass\\":\\"net.minecraft.client.main.Main\\",\\"libraries\\":[]}");
        writeFile([seedInst stringByAppendingPathComponent:@"versions/1.21.11/1.21.11.jar"],
                  @"FAKE_MINECRAFT_1_21_11_CLIENT_JAR_BYTES");
        writeFile([seedInst stringByAppendingPathComponent:@"launcher_profiles.json"],
                  @"{\\"selectedProfile\\":\\"seed\\",\\"profiles\\":{\\"seed\\":{\\"name\\":\\"seed\\",\\"lastVersionId\\":\\"1.21.11\\",\\"pocketjMinecraftVersion\\":\\"1.21.11\\",\\"pocketjLoader\\":\\"vanilla\\"}}}");

        assert([store registerCoreVersion:@"1.21.11" fromInstancePath:seedInst error:&error]);
        assert([store hasInstalledCoreVersion:@"1.21.11"]);

        NSMutableSet<NSString *> *uuids = [NSMutableSet set];
        for (int i = 1; i <= 5; i++) {
            BOOL reused = NO;
            NSString *instName = [NSString stringWithFormat:@"mc21-%d", i];
            PJInstanceSnapshot *snap = [mgr createInstanceNamed:instName
                                              fromInstalledCore:@"1.21.11"
                                                         loader:@"vanilla"
                                                  loaderVersion:nil
                                                     reusedCore:&reused
                                                          error:&error];
            assert(snap != nil && error == nil);
            assert(reused == YES);
            assert(snap.instanceUUID.length > 0);
            assert(![uuids containsObject:snap.instanceUUID]);
            [uuids addObject:snap.instanceUUID];

            // Verify regular client jar (required by PJLaunchCoordinator) and shared symlinks.
            NSString *jarPath = [snap.instancePath stringByAppendingPathComponent:@"versions/1.21.11/1.21.11.jar"];
            NSDictionary *jarAttrs = [fm attributesOfItemAtPath:jarPath error:NULL];
            assert([jarAttrs.fileType isEqualToString:NSFileTypeRegular]);
            assert(jarAttrs.fileSize > 0);
            assert([PocketJSharedResources instanceUsesSharedResources:snap.instancePath]);
        }
        assert(uuids.count == 5);
        puts("PASS [1]: 5 instances created from shared 1.21.11 core with zero re-download.");

        /* ------------------------------------------------------------------ */
        /* 2. Reference Counting & Safe Deletion                              */
        /* ------------------------------------------------------------------ */
        assert([store referenceCountForCoreVersion:@"1.21.11" instancesRoot:mgr.instancesRoot] == 6);
        NSString *victimPath = [mgr instancePathForName:@"mc21-3"];
        PJInstanceDeletionScope *scope = [mgr deletionScopeForInstanceAtPath:victimPath];
        assert(scope != nil && scope.sharedCoresPreserved == YES);
        assert([scope.humanReadableSummary containsString:@"共享游戏核心"]);
        assert([mgr deleteInstanceAtPath:victimPath error:&error]);
        assert(![fm fileExistsAtPath:victimPath]);
        assert([store hasInstalledCoreVersion:@"1.21.11"]);
        assert([store referenceCountForCoreVersion:@"1.21.11" instancesRoot:mgr.instancesRoot] == 5);

        // Pruning while still referenced must NOT remove 1.21.11.
        NSArray<NSString *> *pruned = nil;
        assert([store pruneUnreferencedCoresForInstancesRoot:mgr.instancesRoot dryRun:NO removedVersions:&pruned error:&error]);
        assert(pruned.count == 0);
        assert([store hasInstalledCoreVersion:@"1.21.11"]);

        // Remaining 4 instances still have intact cores.
        for (int i = 1; i <= 5; i++) {
            if (i == 3) continue;
            NSString *p = [mgr instancePathForName:[NSString stringWithFormat:@"mc21-%d", i]];
            assert([fm fileExistsAtPath:[p stringByAppendingPathComponent:@"versions/1.21.11/1.21.11.jar"]]);
        }

        // Delete all 1.21.11 instances and verify prune cleans up unreferenced core.
        assert([mgr deleteInstanceAtPath:seedInst error:&error]);
        for (int i = 1; i <= 5; i++) {
            if (i == 3) continue;
            NSString *delName = [NSString stringWithFormat:@"mc21-%d", i];
            assert([mgr deleteInstanceAtPath:[mgr instancePathForName:delName] error:&error]);
        }
        assert([store referenceCountForCoreVersion:@"1.21.11" instancesRoot:mgr.instancesRoot] == 0);
        assert([store pruneUnreferencedCoresForInstancesRoot:mgr.instancesRoot dryRun:NO removedVersions:&pruned error:&error]);
        assert([pruned containsObject:@"1.21.11"]);
        assert(![store hasInstalledCoreVersion:@"1.21.11"]);
        puts("PASS [2]: Reference counting and safe deletion preserve shared cores until unreferenced.");

        /* ------------------------------------------------------------------ */
        /* 3. Maven Coordinate Hash Collision Protection                      */
        /* ------------------------------------------------------------------ */
        NSString *libA = [root stringByAppendingPathComponent:@"tmp-lib-a.jar"];
        NSString *libB = [root stringByAppendingPathComponent:@"tmp-lib-b.jar"];
        writeFile(libA, @"CONTENT_ALPHA_V1");
        writeFile(libB, @"CONTENT_BETA_CONFLICT");

        NSString *resolved = nil, *conflict = nil;
        assert([store storeLibraryFromFileAtPath:libA
                                    relativePath:@"org/test/foo/1.0/foo-1.0.jar"
                                  expectedSHA256:nil
                                    resolvedPath:&resolved
                              conflictObjectPath:&conflict
                                           error:&error]);
        assert(conflict == nil && resolved.length > 0);
        assert([readFile(resolved) isEqualToString:@"CONTENT_ALPHA_V1"]);

        // Identical content deduplicates without conflict.
        assert([store storeLibraryFromFileAtPath:libA
                                    relativePath:@"org/test/foo/1.0/foo-1.0.jar"
                                  expectedSHA256:nil
                                    resolvedPath:&resolved
                              conflictObjectPath:&conflict
                                           error:&error]);
        assert(conflict == nil);

        // Different content at the exact same Maven path MUST NOT overwrite shared library!
        assert([store storeLibraryFromFileAtPath:libB
                                    relativePath:@"org/test/foo/1.0/foo-1.0.jar"
                                  expectedSHA256:nil
                                    resolvedPath:&resolved
                              conflictObjectPath:&conflict
                                           error:&error]);
        assert(conflict.length > 0);
        assert([readFile([store.librariesRoot stringByAppendingPathComponent:@"org/test/foo/1.0/foo-1.0.jar"])
                isEqualToString:@"CONTENT_ALPHA_V1"]);
        assert([readFile(conflict) isEqualToString:@"CONTENT_BETA_CONFLICT"]);

        // Wrong expected SHA-256 is rejected.
        assert(![store storeObjectFromFileAtPath:libA expectedSHA256:@"0000000000000000" error:&error]);
        error = nil;
        puts("PASS [3]: Maven coordinate conflict protection preserves original shared library.");

        /* ------------------------------------------------------------------ */
        /* 4. Multiple Instances Sharing the Same Loader Version              */
        /* ------------------------------------------------------------------ */
        NSString *donor20 = [mgr.instancesRoot stringByAppendingPathComponent:@"donor-1.20.1"];
        writeFile([donor20 stringByAppendingPathComponent:@"versions/1.20.1/1.20.1.json"],
                  @"{\\"id\\":\\"1.20.1\\",\\"mainClass\\":\\"net.minecraft.client.main.Main\\",\\"libraries\\":[]}");
        writeFile([donor20 stringByAppendingPathComponent:@"versions/1.20.1/1.20.1.jar"], @"MC_1_20_1_JAR");
        writeFile([donor20 stringByAppendingPathComponent:@"versions/fabric-loader-0.16.10-1.20.1/fabric-loader-0.16.10-1.20.1.json"],
                  @"{\\"id\\":\\"fabric-loader-0.16.10-1.20.1\\",\\"inheritsFrom\\":\\"1.20.1\\",\\"mainClass\\":\\"net.fabricmc.loader.impl.launch.knot.KnotClient\\",\\"libraries\\":[]}");
        assert([store registerCoreVersion:@"1.20.1" fromInstancePath:donor20 error:&error]);
        assert([store registerSharedLoaderVersionID:@"fabric-loader-0.16.10-1.20.1"
                                             loader:@"fabric"
                                      loaderVersion:@"0.16.10"
                                   minecraftVersion:@"1.20.1"
                                   fromInstancePath:donor20
                                              error:&error]);

        BOOL reusedA = NO, reusedB = NO;
        PJInstanceSnapshot *fabA = [mgr createInstanceNamed:@"fabric-survival"
                                          fromInstalledCore:@"1.20.1"
                                                     loader:@"fabric"
                                              loaderVersion:@"0.16.10"
                                                 reusedCore:&reusedA
                                                      error:&error];
        PJInstanceSnapshot *fabB = [mgr createInstanceNamed:@"fabric-builder"
                                          fromInstalledCore:@"1.20.1"
                                                     loader:@"fabric"
                                              loaderVersion:@"0.16.10"
                                                 reusedCore:&reusedB
                                                      error:&error];
        assert(fabA && fabB && reusedA && reusedB);
        assert([fabA.versionID isEqualToString:@"fabric-loader-0.16.10-1.20.1"]);
        assert([fabB.versionID isEqualToString:@"fabric-loader-0.16.10-1.20.1"]);
        assert([fabA.profileSnapshot[@"pocketjLoaderInstallPending"] boolValue] == NO);
        assert([fabB.profileSnapshot[@"pocketjLoaderInstallPending"] boolValue] == NO);
        puts("PASS [4]: Multiple instances share the same Minecraft core and Fabric loader.");

        /* ------------------------------------------------------------------ */
        /* 5. Isolated Runtime Variants: Forge -> Fabric -> Vanilla -> Forge  */
        /* ------------------------------------------------------------------ */
        NSString *multiInst = fabA.instancePath;
        // Also install a Forge version json inside multiInst so switching detects it cleanly.
        writeFile([multiInst stringByAppendingPathComponent:@"versions/1.20.1-forge-47.4.20/1.20.1-forge-47.4.20.json"],
                  @"{\\"id\\":\\"1.20.1-forge-47.4.20\\",\\"inheritsFrom\\":\\"1.20.1\\",\\"mainClass\\":\\"cpw.mods.bootstraplauncher.BootstrapLauncher\\",\\"libraries\\":[]}");

        // Place Fabric-only mod & config in the Fabric variant.
        PJRuntimeVariant *fabricVariant = [mgr activeVariantForInstanceAtPath:multiInst];
        assert([fabricVariant.loader isEqualToString:@"fabric"]);
        NSString *fabricDir = [fabricVariant resolvedGameDirectoryInInstancePath:multiInst];
        writeFile([fabricDir stringByAppendingPathComponent:@"mods/sodium-fabric.jar"], @"FABRIC_MOD");
        writeFile([fabricDir stringByAppendingPathComponent:@"config/sodium.json"], @"{\\"fps\\":true}");

        // Add Forge variant with its own launch override and isolated mod/config/save.
        PJRuntimeVariant *forgeVariant = [PJRuntimeVariant variantWithMinecraftVersion:@"1.20.1"
                                                                                loader:@"forge"
                                                                         loaderVersion:@"47.4.20"
                                                                       relativeGameDir:nil];
        forgeVariant.launchOverrides = @{@"javaArgs": @"-Xmx4G"};
        PJRuntimeVariant *savedForge = [mgr addOrUpdateVariant:forgeVariant
                                              inInstanceAtPath:multiInst
                                    allowSharedSavesWithBackup:NO
                                                         error:&error];
        assert(savedForge != nil && error == nil);
        NSString *forgeDir = [savedForge resolvedGameDirectoryInInstancePath:multiInst];
        writeFile([forgeDir stringByAppendingPathComponent:@"mods/create-forge.jar"], @"FORGE_MOD");
        writeFile([forgeDir stringByAppendingPathComponent:@"config/create.toml"], @"rpm=64");
        writeFile([forgeDir stringByAppendingPathComponent:@"saves/forge-world/level.dat"], @"FORGE_SAVE");

        // Switch to Forge.
        NSArray<NSString *> *missing = nil;
        assert([mgr switchInstanceAtPath:multiInst toVariantID:savedForge.variantID missingComponents:&missing error:&error]);
        assert(missing.count == 0);
        PJInstanceSnapshot *snapForge = [mgr captureSnapshotForInstanceAtPath:multiInst];
        assert([snapForge.loader isEqualToString:@"forge"]);
        assert([snapForge.versionID isEqualToString:@"1.20.1-forge-47.4.20"]);
        assert([snapForge.profileSnapshot[@"javaArgs"] isEqualToString:@"-Xmx4G"]);
        assert([[mgr installedModFilesForVariantID:savedForge.variantID inInstanceAtPath:multiInst]
                isEqualToArray:@[@"create-forge.jar"]]);

        // Switch Forge -> Fabric.
        assert([mgr switchInstanceAtPath:multiInst toVariantID:fabricVariant.variantID missingComponents:&missing error:&error]);
        assert(missing.count == 0);
        PJInstanceSnapshot *snapFab = [mgr captureSnapshotForInstanceAtPath:multiInst];
        assert([snapFab.loader isEqualToString:@"fabric"]);
        assert([[mgr installedModFilesForVariantID:fabricVariant.variantID inInstanceAtPath:multiInst]
                isEqualToArray:@[@"sodium-fabric.jar"]]);

        // Switch Fabric -> Vanilla.
        assert([mgr restoreVanillaVariantInInstanceAtPath:multiInst error:&error]);
        PJInstanceSnapshot *snapVanilla = [mgr captureSnapshotForInstanceAtPath:multiInst];
        assert([snapVanilla.loader isEqualToString:@"vanilla"]);
        assert([snapVanilla.versionID isEqualToString:@"1.20.1"]);
        assert([[mgr installedModFilesForVariantID:snapVanilla.activeVariantID inInstanceAtPath:multiInst] count] == 0);

        // Switch Vanilla -> Forge (full round-trip!).
        assert([mgr switchInstanceAtPath:multiInst toVariantID:savedForge.variantID missingComponents:&missing error:&error]);
        assert(missing.count == 0);
        assert([[mgr installedModFilesForVariantID:savedForge.variantID inInstanceAtPath:multiInst]
                isEqualToArray:@[@"create-forge.jar"]]);
        assert([readFile([forgeDir stringByAppendingPathComponent:@"config/create.toml"]) isEqualToString:@"rpm=64"]);
        assert([readFile([fabricDir stringByAppendingPathComponent:@"mods/sodium-fabric.jar"]) isEqualToString:@"FABRIC_MOD"]);

        // Single primary loader guardrail: Forge + Fabric simultaneously MUST be rejected.
        PJRuntimeVariant *badDual = [PJRuntimeVariant variantWithMinecraftVersion:@"1.20.1" loader:@"forge" loaderVersion:@"47.4.20" relativeGameDir:nil];
        badDual.variantID = @"dual-bad";
        badDual.lockedComponents = @[
            @{@"uid": @"net.minecraft", @"kind": @"minecraft", @"version": @"1.20.1"},
            @{@"uid": @"net.minecraftforge", @"kind": @"forge", @"version": @"47.4.20"},
            @{@"uid": @"net.fabricmc.fabric-loader", @"kind": @"fabric", @"version": @"0.16.10"},
        ];
        assert([mgr addOrUpdateVariant:badDual inInstanceAtPath:multiInst allowSharedSavesWithBackup:NO error:&error] == nil);

        // Unsupported loader guardrail: NeoForge on 1.12.2 MUST be rejected.
        assert(![PJComponentResolver isLoader:@"neoforge" supportedForMinecraftVersion:@"1.12.2"]);
        assert([PJComponentResolver isLoader:@"forge" supportedForMinecraftVersion:@"1.12.2"]);
        assert([PJComponentResolver isLoader:@"neoforge" supportedForMinecraftVersion:@"1.21.1"]);

        // Failed switch must leave previous active variant intact.
        assert(![mgr switchInstanceAtPath:multiInst toVariantID:@"does-not-exist" missingComponents:NULL error:&error]);
        assert([[mgr activeVariantForInstanceAtPath:multiInst].variantID isEqualToString:savedForge.variantID]);

        // All configurations share instance resources, while legacy conflicts keep a backup.
        assert([readFile([fabricDir stringByAppendingPathComponent:@"saves/forge-world/level.dat"]) isEqualToString:@"FORGE_SAVE"]);
        writeFile([forgeDir stringByAppendingPathComponent:@"shaderpacks/test.zip"], @"SHADER");
        assert([readFile([fabricDir stringByAppendingPathComponent:@"shaderpacks/test.zip"]) isEqualToString:@"SHADER"]);
        writeFile([fabricDir stringByAppendingPathComponent:@"resourcepacks/test.zip"], @"PACK");
        assert([readFile([forgeDir stringByAppendingPathComponent:@"resourcepacks/test.zip"]) isEqualToString:@"PACK"]);
        NSString *legacySaves = [forgeDir stringByAppendingPathComponent:@"saves"];
        assert([fm removeItemAtPath:legacySaves error:&error]);
        writeFile([legacySaves stringByAppendingPathComponent:@"forge-world/level.dat"], @"LEGACY_CONFLICT");
        writeFile([legacySaves stringByAppendingPathComponent:@"another-world/level.dat"], @"LEGACY_WORLD");
        assert([mgr prepareSharedResourcesAtInstance:multiInst variantDir:forgeDir error:&error]);
        assert([readFile([legacySaves stringByAppendingPathComponent:@"forge-world/level.dat"]) isEqualToString:@"FORGE_SAVE"]);
        assert([readFile([legacySaves stringByAppendingPathComponent:@"another-world/level.dat"]) isEqualToString:@"LEGACY_WORLD"]);
        NSString *backupRoot = [multiInst stringByAppendingPathComponent:@".pocketj/backups"];
        BOOL backedUp = NO;
        for (NSString *backup in [fm contentsOfDirectoryAtPath:backupRoot error:NULL]) {
            NSString *path = [[backupRoot stringByAppendingPathComponent:backup] stringByAppendingPathComponent:@"forge-world/level.dat"];
            if ([readFile(path) isEqualToString:@"LEGACY_CONFLICT"]) backedUp = YES;
        }
        assert(backedUp);
        error = nil;

        puts("PASS [5]: Isolated mods, shared resources and lossless legacy save migration.");

        /* ------------------------------------------------------------------ */
        /* 6. Instance Copying (Quick & Full) + Zero Source Pollution         */
        /* ------------------------------------------------------------------ */
        writeFile([forgeDir stringByAppendingPathComponent:@"options.txt"], @"fov:90");
        writeFile([forgeDir stringByAppendingPathComponent:@"screenshots/shot1.png"], @"PNG_BYTES_123456");
        writeFile([forgeDir stringByAppendingPathComponent:@"logs/latest.log"], @"OLD_LOG");

        PJInstanceCopyOptions *quickOpt = [PJInstanceCopyOptions quickCopyOptions];
        PJInstanceSnapshot *quickCopy = [mgr copyInstanceAtPath:multiInst toNewName:@"quick-clone" options:quickOpt error:&error];
        assert(quickCopy != nil && error == nil);
        assert(![quickCopy.instanceUUID isEqualToString:snapForge.instanceUUID]);
        assert([fm fileExistsAtPath:[quickCopy.gameDirectory stringByAppendingPathComponent:@"options.txt"]]);
        assert(![fm fileExistsAtPath:[quickCopy.gameDirectory stringByAppendingPathComponent:@"screenshots/shot1.png"]]);
        assert(![fm fileExistsAtPath:[quickCopy.gameDirectory stringByAppendingPathComponent:@"logs/latest.log"]]);
        assert(![fm fileExistsAtPath:[quickCopy.gameDirectory stringByAppendingPathComponent:@"mods/create-forge.jar"]]);

        PJInstanceCopyOptions *fullOpt = [PJInstanceCopyOptions fullCopyOptions];
        fullOpt.includeScreenshots = NO;
        unsigned long long estBytes = [mgr estimateAdditionalDiskBytesForCopyingInstanceAtPath:multiInst options:fullOpt];
        assert(estBytes > 0);
        PJInstanceSnapshot *fullCopy = [mgr copyInstanceAtPath:multiInst toNewName:@"full-clone" options:fullOpt error:&error];
        assert(fullCopy != nil && error == nil);
        assert([readFile([fullCopy.gameDirectory stringByAppendingPathComponent:@"mods/create-forge.jar"]) isEqualToString:@"FORGE_MOD"]);
        assert(![fm fileExistsAtPath:[fullCopy.gameDirectory stringByAppendingPathComponent:@"screenshots/shot1.png"]]);

        // Mutating files in fullCopy MUST NOT pollute source multiInst!
        writeFile([fullCopy.gameDirectory stringByAppendingPathComponent:@"mods/create-forge.jar"], @"MUTATED_IN_CLONE");
        writeFile([fullCopy.gameDirectory stringByAppendingPathComponent:@"options.txt"], @"fov:110");
        assert([readFile([forgeDir stringByAppendingPathComponent:@"mods/create-forge.jar"]) isEqualToString:@"FORGE_MOD"]);
        assert([readFile([forgeDir stringByAppendingPathComponent:@"options.txt"]) isEqualToString:@"fov:90"]);
        puts("PASS [6]: Quick/Full copy, disk estimation, and zero source pollution.");

        /* ------------------------------------------------------------------ */
        /* 7. Snapshot Isolation & PLProfiles Decoupling During Switch        */
        /* ------------------------------------------------------------------ */
        PJInstanceSnapshot *snapA = [mgr captureSnapshotForInstanceNamed:@"fabric-builder"];
        assert(snapA != nil);
        // Simulate global POCKETJ_GAME_DIR switching to quick-clone while holding snapA.
        PocketJSetEnv("POCKETJ_GAME_DIR", quickCopy.instancePath.fileSystemRepresentation, 1);
        [PLProfiles updateCurrent];
        assert([PLProfiles.current.selectedProfileName isEqualToString:@"quick-clone"]);

        // Snapshot A still points strictly to fabric-builder and rejects traversal.
        assert([snapA.instancePath isEqualToString:fabB.instancePath]);
        assert([snapA resolvedPathInsideInstanceForRelativePath:@"../quick-clone/evil" error:&error] == nil);
        NSString *safeTarget = [snapA resolvedPathInsideGameDirectoryForRelativePath:@"mods/new-mod.jar" error:&error];
        assert(safeTarget != nil && [safeTarget hasPrefix:snapA.instancePath]);

        // Instance-bound PLProfiles edits fabric-builder WITHOUT touching quick-clone or PLProfiles.current!
        PLProfiles *boundA = [[PLProfiles alloc] initWithInstancePath:snapA.instancePath];
        NSDictionary *variantPatch = @{
            @"pocketjActiveVariant": @"custom-variant",
            @"pocketjLoader": @"fabric",
            @"pocketjLoaderVersion": @"0.16.10",
            @"launchOverrides": @{@"javaArgs": @"-Xmx6G"},
        };
        assert([boundA applyVariantDescriptor:variantPatch save:YES]);
        assert([fm fileExistsAtPath:[snapA.instancePath stringByAppendingPathComponent:@".pocketj/backups/launcher_profiles.original.json"]]);
        assert(![PLProfiles.current.selectedProfile[@"javaArgs"] isEqualToString:@"-Xmx6G"]);
        PLProfiles *reloadedA = [[PLProfiles alloc] initWithInstancePath:snapA.instancePath];
        assert([reloadedA.activeVariantID isEqualToString:@"custom-variant"]);
        assert([reloadedA.selectedProfile[@"javaArgs"] isEqualToString:@"-Xmx6G"]);
        puts("PASS [7]: Snapshot isolation and instance-bound PLProfiles decoupling.");

        /* ------------------------------------------------------------------ */
        /* 8. Legacy Instance Non-Destructive Adoption                        */
        /* ------------------------------------------------------------------ */
        NSString *legacyInst = [mgr.instancesRoot stringByAppendingPathComponent:@"legacy-pack"];
        writeFile([legacyInst stringByAppendingPathComponent:@"saves/old-world/level.dat"], @"PRECIOUS_SAVE");
        writeFile([legacyInst stringByAppendingPathComponent:@"mods/old-mod.jar"], @"OLD_MOD");
        writeFile([legacyInst stringByAppendingPathComponent:@"versions/1.20.1/1.20.1.json"], @"{\\"id\\":\\"1.20.1\\"}");
        writeFile([legacyInst stringByAppendingPathComponent:@"launcher_profiles.json"],
                  @"{\\"selectedProfile\\":\\"Legacy\\",\\"profiles\\":{\\"Legacy\\":{\\"name\\":\\"Legacy\\",\\"lastVersionId\\":\\"1.20.1\\",\\"pocketjResourcesVerified\\":false}}}");

        PJInstanceSnapshot *legacySnap = [mgr captureSnapshotForInstanceAtPath:legacyInst];
        NSArray<PJRuntimeVariant *> *legacyVariants = [mgr variantsForInstanceAtPath:legacyInst];
        assert(legacySnap != nil && legacyVariants.count == 1);
        assert([legacySnap.relativeGameDirectory isEqualToString:@"."]);
        // Must not mutate disk on first read!
        assert(![fm fileExistsAtPath:[legacyInst stringByAppendingPathComponent:@"instance.json"]]);
        assert([readFile([legacyInst stringByAppendingPathComponent:@"saves/old-world/level.dat"]) isEqualToString:@"PRECIOUS_SAVE"]);
        assert([readFile([legacyInst stringByAppendingPathComponent:@"mods/old-mod.jar"]) isEqualToString:@"OLD_MOD"]);
        puts("PASS [8]: Legacy instance read-only adoption leaves saves/mods/files untouched.");

        /* ------------------------------------------------------------------ */
        /* 9. Interrupted Shared Resource Migration Recovery                  */
        /* ------------------------------------------------------------------ */
        NSString *crashInst = [mgr.instancesRoot stringByAppendingPathComponent:@"crashed-mig"];
        NSString *backupLibs = [crashInst stringByAppendingPathComponent:@"libraries.migrating-crash123"];
        NSString *leftoverStage = [store.librariesRoot stringByAppendingPathExtension:@"staging-crash123"];
        writeFile([backupLibs stringByAppendingPathComponent:@"com/mojang/authlib.jar"], @"AUTHLIB_DATA");
        writeFile([crashInst stringByAppendingPathComponent:@"assets/indexes/1.20.json"], @"{\\"objects\\":{}}");
        writeFile([leftoverStage stringByAppendingPathComponent:@"partial.tmp"], @"HALF");
        NSDictionary *interruptedJournal = @{
            @"schemaVersion": @1,
            @"instancePath": crashInst,
            @"sharedRoot": store.sharedRoot,
            @"state": @"linking_libraries",
            @"backups": @{@"libraries": backupLibs},
            @"staging": @{@"libraries": leftoverStage},
            @"conflicts": @[],
        };
        NSData *jData = [NSJSONSerialization dataWithJSONObject:interruptedJournal options:0 error:NULL];
        [jData writeToFile:[crashInst stringByAppendingPathComponent:@".pocketj-migration-journal.json"] atomically:YES];

        assert([store resumeInterruptedMigrationAtPath:crashInst error:&error]);
        NSDictionary *afterJournal = [PocketJSharedResources migrationJournalForInstance:crashInst];
        assert([afterJournal[@"state"] isEqualToString:@"committed"]);
        assert([PocketJSharedResources instanceUsesSharedResources:crashInst]);
        assert(![fm fileExistsAtPath:backupLibs]);
        assert(![fm fileExistsAtPath:leftoverStage]);
        assert([readFile([store.librariesRoot stringByAppendingPathComponent:@"com/mojang/authlib.jar"]) isEqualToString:@"AUTHLIB_DATA"]);
        assert([readFile([store.assetsRoot stringByAppendingPathComponent:@"indexes/1.20.json"]) isEqualToString:@"{\\"objects\\":{}}"]);
        puts("PASS [9]: Interrupted shared resource migration recovered cleanly.");

        puts("ALL S4/S8 EXECUTABLE TESTS PASSED.");
    }
    return 0;
}
`;

const source = join(build, 'instance-core-tests.m');
writeFileSync(source, harness.replaceAll('@@ROOT@@', build));

execFileSync('xcrun', [
    '--sdk', 'macosx', 'clang', '-Wall', '-Wno-unused-function', '-fobjc-arc', '-fblocks',
    '-framework', 'Foundation',
    '-I', stubDir,
    '-I', join(root, 'Natives'),
    join(root, 'Natives/PocketJEnvironment.c'),
    join(root, 'Natives/PocketJSharedResources.m'),
    join(root, 'Natives/PLProfiles.m'),
    join(root, 'Natives/Core/PJResourceStore.m'),
    join(root, 'Natives/Core/PJInstanceSnapshot.m'),
    join(root, 'Natives/Core/PJComponentResolver.m'),
    join(root, 'Natives/Core/PJInstanceManager.m'),
    source,
    '-o', join(build, 'instance-core-tests'),
], { stdio: 'inherit' });

execFileSync(join(build, 'instance-core-tests'), { stdio: 'inherit' });

rmSync(build, { recursive: true, force: true });
console.log('PASS: v18-instance-core-tests completed with exit 0.');
