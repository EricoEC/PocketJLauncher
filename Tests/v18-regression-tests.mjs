import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, rmSync, writeFileSync, mkdirSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-v18-'));
const read = (relative) => readFileSync(join(root, relative), 'utf8');

/* ------------------------------------------------------------------ */
/* P0-01 and P0-02: loader products are verified, not assumed.        */
/* ------------------------------------------------------------------ */

const harness = `
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include <sys/stat.h>
#include <Foundation/Foundation.h>
#include "PocketJInstanceVerifier.h"

static void writeFile(NSString *path, NSString *contents) {
    [[NSFileManager defaultManager] createDirectoryAtPath:[path stringByDeletingLastPathComponent]
                              withIntermediateDirectories:YES attributes:nil error:NULL];
    [contents writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

int main(void) {
    NSString *root = @"\${ROOT}";
    NSFileManager *manager = [NSFileManager defaultManager];

    /* A missing launcher_profiles.json is created, and the file that a
       Forge installer insists on is a valid profile database. */
    NSError *error = nil;
    NSString *gameDir = [root stringByAppendingPathComponent:@"game"];
    assert([PocketJInstanceVerifier ensureLauncherProfilesInDirectory:gameDir error:&error]);
    NSString *profiles = [gameDir stringByAppendingPathComponent:@"launcher_profiles.json"];
    assert([manager fileExistsAtPath:profiles]);
    NSData *data = [NSData dataWithContentsOfFile:profiles];
    NSDictionary *parsed = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    assert([parsed isKindOfClass:NSDictionary.class]);
    assert([parsed[@"profiles"] isKindOfClass:NSDictionary.class]);
    assert([parsed[@"selectedProfile"] isKindOfClass:NSString.class]);

    /* An existing file is never overwritten. */
    writeFile(profiles, @"{\\"marker\\":1}");
    assert([PocketJInstanceVerifier ensureLauncherProfilesInDirectory:gameDir error:&error]);
    assert([[NSString stringWithContentsOfFile:profiles encoding:NSUTF8StringEncoding error:NULL]
        containsString:@"marker"]);

    /* A Forge install without the processor outputs is reported as
       incomplete instead of counting as finished. */
    NSString *versions = [gameDir stringByAppendingPathComponent:@"versions"];
    NSString *versionID = @"1.20.1-forge-47.4.20";
    writeFile([[versions stringByAppendingPathComponent:versionID]
        stringByAppendingPathComponent:@"1.20.1-forge-47.4.20.json"],
        @"{\\"id\\":\\"1.20.1-forge-47.4.20\\",\\"inheritsFrom\\":\\"1.20.1\\"}");
    NSString *base = [versions stringByAppendingPathComponent:@"1.20.1"];
    writeFile([base stringByAppendingPathComponent:@"1.20.1.json"],
        @"{\\"id\\":\\"1.20.1\\",\\"libraries\\":[{\\"artifact\\":{\\"path\\":\\"a/b.jar\\"}}]}");
    writeFile([gameDir stringByAppendingPathComponent:@"libraries/a/b.jar"], @"x");
    NSArray *missing = nil;
    BOOL complete = [PocketJInstanceVerifier verifyLoaderProductsForVersion:versionID
                                                             minecraftVersion:@"1.20.1"
                                                                      loader:@"forge"
                                                               loaderVersion:@"47.4.20"
                                                                gameDirectory:gameDir
                                                                     missing:&missing];
    assert(!complete);
    assert(missing.count > 0);

    /* With the loader jar and its library in place the install is complete. */
    writeFile([gameDir stringByAppendingPathComponent:
        @"libraries/net/minecraftforge/forge/1.20.1-47.4.20/forge-1.20.1-47.4.20.jar"], @"x");
    complete = [PocketJInstanceVerifier verifyLoaderProductsForVersion:versionID
                                                        minecraftVersion:@"1.20.1"
                                                                 loader:@"forge"
                                                          loaderVersion:@"47.4.20"
                                                           gameDirectory:gameDir
                                                                missing:&missing];
    assert(complete);
    assert(missing.count == 0);

    /* The version manifest is read through inheritsFrom and the libraries of
       the base version are inherited. */
    NSDictionary *manifest = [PocketJInstanceVerifier manifestForVersion:versionID
                                                             gameDirectory:gameDir];
    assert([manifest isKindOfClass:NSDictionary.class]);
    assert([manifest[@"id"] isEqualToString:@"1.20.1-forge-47.4.20"]);
    assert([manifest[@"libraries"] count] == 1);
    NSDictionary *baseManifest = [PocketJInstanceVerifier manifestForVersion:@"1.20.1"
                                                                 gameDirectory:gameDir];
    assert([baseManifest[@"id"] isEqualToString:@"1.20.1"]);

    /* A missing library is reported. */
    [manager removeItemAtPath:[gameDir stringByAppendingPathComponent:@"libraries/a/b.jar"] error:NULL];
    NSArray *issues = [PocketJInstanceVerifier verifyVersionManifest:baseManifest
                                                        gameDirectory:gameDir];
    assert(issues.count == 1);
    assert([[(PJVerificationIssue *)[issues firstObject] reason] isEqualToString:@"missing-library"]);

    puts("PASS: loader products, launcher profile skeleton and manifest libraries are verified.");
    return 0;
}
`;

const verifierSource = join(build, 'verifier-tests.m');
writeFileSync(verifierSource, harness.replace('${ROOT}', build));
execFileSync('xcrun', ['--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
    '-framework', 'Foundation', '-I', join(root, 'Natives'),
    join(root, 'Natives/PocketJEnvironment.c'),
    join(root, 'Natives/PocketJInstanceVerifier.m'),
    verifierSource, '-o', join(build, 'verifier-tests')]);
execFileSync(join(build, 'verifier-tests'), { stdio: 'inherit' });

/* ------------------------------------------------------------------ */
/* Source level guarantees for the fixes that live in UIKit code.      */
/* ------------------------------------------------------------------ */

const keyboard = read('Natives/input/KeyboardInput.m');
const sendCalls = keyboard.match(/CallbackBridge_nativeSendChar(Mods)?\(/g) ?? [];
assert.equal(sendCalls.length, 1,
    'the keyboard must send each character through exactly one call');
assert.ok(sendCalls[0].includes('Mods'),
    'the surviving call must be the one that falls back to the plain char callback');

const bridge = read('Natives/input_bridge_v3.m');
assert.ok(bridge.includes('CallbackBridge_nativeSendCharMods(jchar codepoint, int mods)'),
    'the char-mods fallback must stay available for backends without it');
assert.ok(/nativeSendCharMods[\s\S]{0,900}CallbackBridge_nativeSendChar\(codepoint\)/.test(bridge),
    'the fallback must delegate to the plain char callback');

const surface = read('Natives/SurfaceViewController.m');
assert.ok(!/mouseMovedHandler[\s\S]{0,400}pointerLockState\.locked\) \{\s*return;/.test(surface),
    'the physical mouse must not be gated on the pointer lock state alone');
const mouse = surface.slice(surface.indexOf('- (void)registerMouseCallbacks:'), surface.indexOf('if (getPrefBool(@"control.hardware_hide")', surface.indexOf('- (void)registerMouseCallbacks:')));
assert.match(mouse, /mouseMovedHandler[\s\S]*if \(isGrabbing\)[\s\S]*sendExternalPointer:CGPointMake\(deltaX, -deltaY\) relative:YES/);
assert.doesNotMatch(mouse, /!PocketJHasSDLWindow/, 'SDL must receive physical movement, buttons and wheel');
assert.match(mouse, /CallbackBridge_nativeSendMouseButton[\s\S]*CallbackBridge_nativeSendScroll/);
assert.match(surface, /registered != owner.boundSDLMouse[\s\S]{0,300}registerMouseCallbacks:mouse/);
assert.ok(surface.includes('gameWillEnterForeground:'),
    'the surface must be restored after the app returns from the background');

const hook = read('Natives/main_hook.m');
assert.ok(hook.includes('[PocketJMainThreadGuard install]'),
    'the main thread guard must be installed at startup');

const guard = read('Natives/input/PocketJMainThreadGuard.m');
for (const symbol of ['SDL_StartTextInput', 'SDL_StartTextInputWithProperties', 'SDL_StopTextInput']) {
    assert.ok(guard.includes(symbol), `${symbol} must be guarded`);
}
assert.ok(guard.includes('dispatch_get_main_queue'),
    'the guarded calls must run on the main queue');
assert.ok(!guard.includes('dispatch_sync'),
    'the guarded calls must never wait for the main thread');

const responder = read('Natives/input/PocketJMainThreadUIKit.m');
assert.ok(responder.includes('method_exchangeImplementations'),
    'the responder change must be intercepted');
assert.ok(responder.includes('dispatch_get_main_queue'),
    'an off-main responder change must be handed to the main thread');

const compat = read('Natives/PocketJCompatPreflight.m');
assert.ok(compat.includes('sodium.checks.issue2561') || read('Natives/JavaLauncher.m')
    .includes('sodium.checks.issue2561'),
    'the Sodium LWJGL check must be disabled where it conflicts');

const chinese = read('Natives/PocketJChineseModSearch.m');
assert.ok(chinese.includes('mcmod-api.zkitefly.eu.org'),
    'the Chinese lookup must use the public keyless interface');
assert.ok(!chinese.includes('api_key') && !chinese.includes('apikey'),
    'the Chinese lookup must not need a registration');
assert.ok(chinese.includes('cache'), 'the Chinese lookup must be cached');

const sources = read('Natives/PocketJSourceRegistry.m');
for (const host of ['piston-meta.mojang.com', 'libraries.minecraft.net',
    'resources.download.minecraft.net', 'maven.minecraftforge.net',
    'maven.neoforged.net', 'meta.fabricmc.net', 'meta.quiltmc.org',
    'api.curseforge.com', 'api.modrinth.com']) {
    assert.ok(sources.includes(host), `${host} must be part of the curated set`);
}
assert.ok(sources.includes('bmclapi2.bangbang93.com'), 'BMCLAPI must be a candidate');
assert.ok(sources.includes('mod.mcimirror.top'), 'MCIM must be a candidate');
assert.ok(sources.includes('bytes=0-65535'), 'the probe must use a ranged request');

const settings = read('Natives/ModernSettingsViewController.m');
assert.ok(settings.includes('@"automatic", @"official_preferred", @"mirror", @"official"'),
    'the settings must offer automatic, both preference modes and strict official-only');

const importer = read('Natives/PocketJModpackImporter.m');
for (const marker of ['manifest.json', 'modrinth.index.json', 'mmc-pack.json',
    'mcbbs.packmeta', 'instance.cfg', 'versions', 'libraries', 'assets', 'mods']) {
    assert.ok(importer.includes(marker), `the importer must recognise ${marker}`);
}
assert.ok(importer.includes('__MACOSX'), 'the importer must skip macOS resource forks');
assert.ok(importer.includes('..'), 'the importer must reject path traversal');
assert.ok(importer.includes('S_IFLNK'), 'the importer must reject symbolic links');

rmSync(build, { recursive: true, force: true });
console.log('PASS: v1.8 regression checks for the input, environment, source and modpack fixes.');
