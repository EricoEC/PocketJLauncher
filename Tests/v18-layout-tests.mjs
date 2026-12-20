import assert from 'node:assert/strict';
import { readFileSync, mkdtempSync, rmSync, writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { execFileSync } from 'node:child_process';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pocketj-layout-'));

const harness = `
#include <assert.h>
#include <stdio.h>
#import <Foundation/Foundation.h>
#import "PocketJInstanceLayout.h"

id getPrefObject(NSString *key) { return nil; }
void setPrefObject(NSString *key, id value) { }
BOOL getPrefBool(NSString *key) { return NO; }

int main(void) {
    @autoreleasepool {
        NSString *root = @"@@ROOT@@";
        NSString *instance = [root stringByAppendingPathComponent:@"instance"];
        NSFileManager *manager = [NSFileManager defaultManager];
        [manager createDirectoryAtPath:[instance stringByAppendingPathComponent:@"minecraft/mods"]
              withIntermediateDirectories:YES attributes:nil error:NULL];

        /* The metadata describes the instance the way Prism and MultiMC do. */
        assert([PocketJInstanceLayout writeMetadataInInstance:instance
                                                         name:@"My Pack"
                                             minecraftVersion:@"1.20.1"
                                                      loader:@"forge"
                                               loaderVersion:@"47.4.20"
                                                       error:NULL]);
        NSString *cfg = [NSString stringWithContentsOfFile:
            [instance stringByAppendingPathComponent:@"instance.cfg"]
                                                  encoding:NSUTF8StringEncoding error:NULL];
        assert([cfg containsString:@"name=My Pack"]);
        assert([cfg containsString:@"InstanceType=OneSix"]);

        NSData *packData = [NSData dataWithContentsOfFile:
            [instance stringByAppendingPathComponent:@"mmc-pack.json"]];
        NSDictionary *pack = [NSJSONSerialization JSONObjectWithData:packData options:0 error:NULL];
        assert([pack[@"formatVersion"] integerValue] == 1);
        NSArray *components = pack[@"components"];
        assert(components.count == 2);
        assert([components[0][@"uid"] isEqualToString:@"net.minecraft"]);
        assert([components[0][@"version"] isEqualToString:@"1.20.1"]);
        assert([components[1][@"uid"] isEqualToString:@"net.minecraftforge"]);
        assert([components[1][@"version"] isEqualToString:@"47.4.20"]);

        /* The components can be read back. */
        NSDictionary *read = [PocketJInstanceLayout componentsInInstance:instance];
        assert([read[@"minecraftVersion"] isEqualToString:@"1.20.1"]);
        assert([read[@"loader"] isEqualToString:@"forge"]);
        assert([read[@"loaderVersion"] isEqualToString:@"47.4.20"]);

        NSDictionary *deps = [PocketJInstanceLayout dependenciesForPrismManifest:@{@"components": @[
            @{@"uid":@"net.minecraft",@"version":@"1.7.10"},
            @{@"uid":@"net.minecraftforge",@"version":@"10.13.4.1614"},
            @{@"uid":@"net.fabricmc.fabric-loader",@"version":@"wrong",@"disabled":@YES},
            @{@"uid":@"custom.bootstrap",@"version":@"test"}]}];
        assert([deps[@"minecraft"] isEqual:@"1.7.10"] && [deps[@"forge"] isEqual:@"10.13.4.1614"]);
        assert(!deps[@"fabric"] && [deps[@"custom.bootstrap"] isEqual:@"test"]);

        /* The game folder of an instance is the minecraft folder. */
        NSString *game = [PocketJInstanceLayout gameDirectoryInInstance:instance
                                                                profile:@{@"gameDir": @"minecraft"}];
        assert([game hasSuffix:@"/instance/minecraft"]);
        NSString *fallback = [PocketJInstanceLayout gameDirectoryInInstance:instance profile:nil];
        assert([fallback hasSuffix:@"/instance/minecraft"]);
        NSString *escape = [PocketJInstanceLayout gameDirectoryInInstance:instance
                                                                  profile:@{@"gameDir": @"../../etc"}];
        assert([escape hasSuffix:@"/instance/minecraft"]);

        /* Every loader has its own component identifier. */
        assert([[PocketJInstanceLayout componentIdentifierForLoader:@"fabric"] isEqualToString:@"net.fabricmc.fabric-loader"]);
        assert([[PocketJInstanceLayout componentIdentifierForLoader:@"quilt"] isEqualToString:@"org.quiltmc.quilt-loader"]);
        assert([[PocketJInstanceLayout componentIdentifierForLoader:@"forge"] isEqualToString:@"net.minecraftforge"]);
        assert([[PocketJInstanceLayout componentIdentifierForLoader:@"neoforge"] isEqualToString:@"net.neoforged"]);
        assert([[PocketJInstanceLayout componentIdentifierForLoader:@"vanilla"] length] == 0);

        puts("PASS: instance metadata, component identifiers and the game folder.");
    }
    return 0;
}
`;

const source = join(build, 'layout-tests.m');
writeFileSync(source, harness.replace('@@ROOT@@', build));
execFileSync('xcrun', ['--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks',
    '-framework', 'Foundation', '-I', join(root, 'Natives'),
    join(root, 'Natives/PocketJEnvironment.c'),
    join(root, 'Natives/PocketJInstanceLayout.m'),
    source, '-o', join(build, 'layout-tests')]);
execFileSync(join(build, 'layout-tests'), { stdio: 'inherit' });

/* The Prism export has to keep the game files in the minecraft folder. */
const archive = readFileSync(join(root, 'Natives/PocketJArchiveService.m'), 'utf8');
assert.ok(/prefix=\[format isEqual:@"multimc"\]\s*\?\s*@"minecraft"/.test(archive),
    'the Prism export must use the minecraft folder');

rmSync(build, { recursive: true, force: true });
console.log('PASS: instance layout checks.');
