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
assert.ok(home.includes('repairComponentsIfNeededForInstancePath:'),
    'an imported instance has to be repaired from its version folders');
assert.ok(home.includes('pocketjLoaderManual'),
    'a loader the user picked by hand must not be replaced');
assert.ok(home.includes('detectComponentsFromVersionsRoot:'),
    'the loader is read from the version folders when the profile says vanilla');
assert.ok(home.includes('values[@"lastVersionId"] = detected[@"versionID"]'),
    'the repaired profile has to name the version folder that actually loads the loader');
assert.ok(/runJarButton.hidden/.test(home),
    'running a loose jar is not offered while the instance still has to be downloaded');

rmSync(build, { recursive: true, force: true });
console.log('PASS: account and loader checks.');
