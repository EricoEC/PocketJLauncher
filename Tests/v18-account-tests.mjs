import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-account-'));

/* ------------------------------------------------------------------ */
/* Loader detection and token helpers                                  */
/* ------------------------------------------------------------------ */

const harness = `
#include <assert.h>
#include <stdio.h>
#import <Foundation/Foundation.h>
#import "PocketJInstanceVerifier.h"
#import "authenticator/PocketJTokenStore.h"

/* The preference access the identity helper needs. */
id getPrefObject(NSString *key) { return nil; }
void setPrefObject(NSString *key, id value) { }
BOOL getPrefBool(NSString *key) { return NO; }

static void check(NSString *identifier, NSString *minecraft, NSString *loader, NSString *loaderVersion) {
    NSDictionary *result = [PocketJInstanceVerifier componentsFromVersionIdentifier:identifier];
    if (!result) {
        NSLog(@"FAIL: %@ was not recognised", identifier);
        abort();
    }
    if (![result[@"minecraftVersion"] isEqualToString:minecraft] ||
        ![result[@"loader"] isEqualToString:loader] ||
        ![result[@"loaderVersion"] isEqualToString:loaderVersion]) {
        NSLog(@"FAIL: %@ -> %@ %@ %@, expected %@ %@ %@", identifier,
            result[@"minecraftVersion"], result[@"loader"], result[@"loaderVersion"],
            minecraft, loader, loaderVersion);
        abort();
    }
}

int main(void) {
    @autoreleasepool {
        /* The folder names the loaders actually write. */
        check(@"1.20.1-forge-47.4.20", @"1.20.1", @"forge", @"47.4.20");
        check(@"1.20.1-neoforge-47.1.106", @"1.20.1", @"neoforge", @"47.1.106");
        check(@"1.20.1-fabric-loader-0.16.9", @"1.20.1", @"fabric", @"0.16.9");
        check(@"1.20.1-quilt-loader-0.23.0", @"1.20.1", @"quilt", @"0.23.0");
        check(@"fabric-loader-1.20.1-0.16.9", @"1.20.1", @"fabric", @"0.16.9");
        check(@"1.20.1-OptiFine_1.20.1_HD_U_I6", @"1.20.1", @"optifine", @"OptiFine_1.20.1_HD_U_I6");
        check(@"1.20.1", @"1.20.1", @"vanilla", @"");
        assert([PocketJInstanceVerifier componentsFromVersionIdentifier:@"latest-release"] == nil);

        /* The version folders of an instance, with the loader folder winning
           over the plain version folder. */
        NSString *versions = [@"@@ROOT@@" stringByAppendingPathComponent:@"versions"];
        NSFileManager *manager = [NSFileManager defaultManager];
        for (NSString *folder in @[@"1.20.1", @"1.20.1-forge-47.4.20"]) {
            [manager createDirectoryAtPath:[versions stringByAppendingPathComponent:folder]
                  withIntermediateDirectories:YES attributes:nil error:NULL];
        }
        NSDictionary *detected = [PocketJInstanceVerifier detectComponentsFromVersionsRoot:versions];
        assert([detected[@"loader"] isEqualToString:@"forge"]);
        assert([detected[@"loaderVersion"] isEqualToString:@"47.4.20"]);
        assert([detected[@"minecraftVersion"] isEqualToString:@"1.20.1"]);

        /* An instance can hold several Minecraft versions. The requested one
           wins, so an old pack does not repair itself to the wrong version. */
        [manager createDirectoryAtPath:[versions stringByAppendingPathComponent:@"1.19.2-forge-43.3.0"]
              withIntermediateDirectories:YES attributes:nil error:NULL];
        NSDictionary *preferred = [PocketJInstanceVerifier
            detectComponentsFromVersionsRoot:versions
                     preferredMinecraftVersion:@"1.19.2"];
        assert([preferred[@"minecraftVersion"] isEqualToString:@"1.19.2"]);
        assert([preferred[@"loaderVersion"] isEqualToString:@"43.3.0"]);
        NSDictionary *fallback = [PocketJInstanceVerifier
            detectComponentsFromVersionsRoot:versions
                     preferredMinecraftVersion:@"1.21"];
        assert([fallback[@"loaderVersion"] length] > 0);

        /* The repair of an imported instance: a profile that says vanilla
           while the version folders name a loader gets the loader, and the
           version folder that actually loads it. */
        NSDictionary *vanillaProfile = @{
            @"name": @"Zombie Invade 100 Days",
            @"lastVersionId": @"1.20.1",
            @"pocketjMinecraftVersion": @"1.20.1",
            @"pocketjLoader": @"vanilla",
        };
        NSDictionary *repaired = [PocketJInstanceVerifier
            repairedProfileValuesForProfile:vanillaProfile instancePath:versions.stringByDeletingLastPathComponent];
        assert([repaired[@"pocketjLoader"] isEqualToString:@"forge"]);
        assert([repaired[@"lastVersionId"] isEqualToString:@"1.20.1-forge-47.4.20"]);
        assert([repaired[@"pocketjLoaderVersion"] isEqualToString:@"47.4.20"]);
        assert([repaired[@"pocketjLoaderInstallPending"] isEqual:@NO]);

        /* A loader the user picked by hand is never replaced. */
        NSDictionary *manual = @{
            @"lastVersionId": @"1.20.1",
            @"pocketjLoader": @"vanilla",
            @"pocketjLoaderManual": @YES,
        };
        assert([PocketJInstanceVerifier repairedProfileValuesForProfile:manual
            instancePath:versions.stringByDeletingLastPathComponent] == nil);

        /* A profile that already names a loader is left alone. */
        NSDictionary *alreadyForge = @{
            @"lastVersionId": @"1.20.1-forge-47.4.20",
            @"pocketjLoader": @"forge",
            @"pocketjLoaderVersion": @"47.4.20",
        };
        assert([PocketJInstanceVerifier repairedProfileValuesForProfile:alreadyForge
            instancePath:versions.stringByDeletingLastPathComponent] == nil);

        /* A plain vanilla instance is not touched. */
        NSString *plainInstance = [@"@@ROOT@@" stringByAppendingPathComponent:@"plain"];
        [manager createDirectoryAtPath:[plainInstance stringByAppendingPathComponent:@"versions/1.20.1"]
              withIntermediateDirectories:YES attributes:nil error:NULL];
        NSDictionary *plain = @{@"lastVersionId": @"1.20.1", @"pocketjLoader": @"vanilla"};
        assert([PocketJInstanceVerifier repairedProfileValuesForProfile:plain
            instancePath:plainInstance] == nil);

        /* An instance with no versions folder at all is not touched. */
        assert([PocketJInstanceVerifier repairedProfileValuesForProfile:vanillaProfile
            instancePath:[@"@@ROOT@@" stringByAppendingPathComponent:@"missing"]] == nil);

        /* The expiry of an access token comes from the JWT payload. */
        NSString *header = @"eyJhbGciOiJIUzI1NiJ9";
        NSString *payload = @"eyJleHAiOjE5MDAwMDAwMDAsIm5hbWUiOiJQb2NrZXRKIn0";
        NSString *token = [NSString stringWithFormat:@"%@.%@.c2ln", header, payload];
        assert([PocketJTokenStore expiryForAccessToken:token fallback:123] == 1900000000LL);
        assert([PocketJTokenStore expiryForAccessToken:@"not-a-jwt" fallback:123] == 123);
        assert([PocketJTokenStore expiryForAccessToken:nil fallback:456] == 456);
        assert([PocketJTokenStore expiryForAccessToken:@"a.!!!.c" fallback:789] == 789);

        puts("PASS: loader detection, version folders and the access token expiry.");
    }
    return 0;
}
`;

const source = join(build, 'account-tests.m');
writeFileSync(source, harness.replace('@@ROOT@@', build));
execFileSync('xcrun', ['--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
    '-framework', 'Foundation', '-framework', 'Security',
    '-I', join(root, 'Natives'), '-I', join(root, 'Natives/authenticator'),
    join(root, 'Natives/PocketJEnvironment.c'),
    join(root, 'Natives/PocketJInstanceVerifier.m'),
    join(root, 'Natives/authenticator/PocketJTokenStore.m'),
    source, '-o', join(build, 'account-tests')]);
execFileSync(join(build, 'account-tests'), { stdio: 'inherit' });

/* ------------------------------------------------------------------ */
/* The fixes that have to stay in place                                */
/* ------------------------------------------------------------------ */

const profiles = readFileSync(join(root, 'Natives/PLProfiles.m'), 'utf8');
assert.ok(profiles.includes('updateSelectedProfileWithValues:'),
    'the profile needs the single write entry point');
assert.ok(/profile = \[profile mutableCopy\];\s*\n\s*self\.profiles\[name\] = profile;/.test(profiles),
    'the selected profile has to be stored back as a mutable copy');

const jni = readFileSync(join(root, 'Natives/authenticator/MinecraftAccountJNI.m'), 'utf8');
assert.ok(!jni.includes('abort()'),
    'reading an account token twice must not abort the process');
assert.ok(jni.includes('tokensForStorageKey:'),
    'the token is read through the shared store');

const microsoft = readFileSync(join(root, 'Natives/authenticator/MicrosoftAuthenticator.m'), 'utf8');
const refresh = microsoft.slice(microsoft.indexOf('- (void)refreshTokenWithCallback:'), microsoft.indexOf('- (void)validateAccessToken:'));
assert.doesNotMatch(refresh, /showDialog|\[super saveChanges\]/);
assert.match(refresh, /PocketJ.Keychain[\s\S]*?NO\);/);
assert.match(microsoft, /isEqual:@"invalid_grant"/);
assert.match(microsoft, /status == 401 \? PJTokenValidationRejected/);
const base = readFileSync(join(root, 'Natives/authenticator/BaseAuthenticator.m'), 'utf8');
assert.doesNotMatch(base.slice(base.indexOf('+ (id)loadSavedName:'), base.indexOf('- (id)initWithData:')), /initWithData:|current =/);
assert.ok(microsoft.includes('validateAccessToken:'),
    'the access token is validated before the refresh token is spent');
assert.ok(microsoft.includes('PocketJAuthCredentialExpiredKey'),
    'a dead refresh token has to be reported as a credential problem');
assert.ok(!microsoft.includes('+ 86400'),
    'the expiry must come from the token, not a fixed 24 hours');

const store = readFileSync(join(root, 'Natives/authenticator/PocketJTokenStore.m'), 'utf8');
assert.ok(store.includes('kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly'),
    'the tokens have to be readable while the device is locked');
assert.ok(store.includes('SecItemUpdate'),
    'writing must update the item instead of deleting it first');

const accounts = readFileSync(join(root, 'Natives/AccountListViewController.m'), 'utf8');
assert.doesNotMatch(accounts, /actionLoginMicrosoft:self.tableView/);
assert.match(accounts, /PJAccountTokenStateUnavailable/);
assert.ok(accounts.includes('trailingSwipeActionsConfigurationForRowAtIndexPath'),
    'the account row needs the native trailing swipe');
assert.ok(accounts.includes('contextMenuConfigurationForRowAtIndexPath'),
    'the account row needs the long press menu');
assert.ok(accounts.includes('refreshAccount:'),
    'an account can be refreshed on its own');
assert.ok(!/didSelectRowAtIndexPath[\s\S]{0,600}userInteractionEnabled = NO/.test(accounts),
    'selecting an account must not block the table');
assert.ok(accounts.includes('refreshSteps'),
    'the account row has to show which authentication step is running');
assert.ok(microsoft.includes('login.msa.progress.acquireXSTS'),
    'the authenticator reports the XSTS step');
assert.ok(microsoft.includes('login.msa.progress.acquireMCToken'),
    'the authenticator reports the Minecraft token step');

const home = readFileSync(join(root, 'Natives/ModernLaunchViewController.m'), 'utf8');
assert.ok(!home.includes('repairedProfileValuesForProfile:'),
    'opening the home page must not rewrite the selected loader');
assert.ok(/runJarButton.hidden/.test(home),
    'running a loose jar is not offered while the instance still has to be downloaded');

const verifier = readFileSync(join(root, 'Natives/PocketJInstanceVerifier.m'), 'utf8');
assert.ok(verifier.includes('pocketjLoaderManual'),
    'a loader the user picked by hand must not be replaced');
assert.ok(verifier.includes('values[@"lastVersionId"] = detected[@"versionID"]'),
    'the repaired profile has to name the version folder that actually loads the loader');
assert.ok(verifier.includes('preferredMinecraftVersion'),
    'the repair prefers the Minecraft version of the profile');

/* The download manager has to verify the file it was given. Reading the final
   path while the bytes are still in `.part` failed every fresh download. */
const task = readFileSync(join(root, 'Natives/MinecraftResourceDownloadTask.m'), 'utf8');
assert.ok(/customVerifier = \^BOOL\(NSString \*verifiedPath\) \{\s*return verifyFile\(verifiedPath\);/.test(task),
    'the custom verifier has to check the path it is given, not the final path');
assert.ok(/BOOL \(\^verifyFile\)\(NSString \*\)/.test(task),
    'the verifier takes the path as an argument');

/* Saving another instance must not make it the current one. */
const editor = readFileSync(join(root, 'Natives/LauncherProfileEditorViewController.m'), 'utf8');
assert.ok(editor.includes('wasSelectedProfile'),
    'the profile editor has to remember whether the instance was current');
assert.ok(/savedProfileName\.length > 0 && wasSelectedProfile/.test(editor),
    'only a new or current instance may become selected on save');

/* The picker computed a row from allKeys and read the name from allValues,
   which do not share an order: a reload jumped to another instance. */
const launcher = readFileSync(join(root, 'Natives/LauncherNavigationController.m'), 'utf8');
assert.ok(!launcher.includes('profiles.allValues['),
    'the picker must not read allValues');
assert.ok(!launcher.includes('profiles.allKeys'),
    'the picker must not read allKeys');
assert.ok(launcher.includes('sortedProfileNames'),
    'the picker uses the stable name order');

const registry = readFileSync(join(root, 'Natives/PocketJSourceRegistry.m'), 'utf8');
assert.ok(registry.includes('measuredLatencyForBase:'),
    'the source list shows the measured latency');
assert.ok(registry.includes('didRespondForBase:'),
    'the source list shows a source that timed out');

const manager = readFileSync(join(root, 'Natives/PocketJDownloadManager.m'), 'utf8');
assert.ok(manager.includes('didReceiveData:'),
    'the download is written as it arrives, so the progress moves');
assert.ok(!manager.includes('dataTaskWithRequest:urlRequest\n        completionHandler:'),
    'the whole file must not be buffered in memory');
assert.ok(manager.includes('replaceObjectAtIndex:index withObject:request'),
    'a file registered twice is downloaded once');
assert.ok(/detents = @\[\s*\n\s*UISheetPresentationControllerDetent\.mediumDetent,\s*\n\s*UISheetPresentationControllerDetent\.largeDetent/.test(
    readFileSync(join(root, 'Natives/LauncherNavigationController.m'), 'utf8')),
    'the download sheet can be pulled up to the full screen');

rmSync(build, { recursive: true, force: true });
console.log('PASS: account and loader checks.');
