import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const build = mkdtempSync(join(tmpdir(), 'pj-loader-deps-'));
const gsonPath = 'com/google/code/gson/gson/2.10.1/gson-2.10.1.jar';
const gsonHash = 'b3add478d4382b78ea20b1671390a858002feb6c';
const lib = (name, path, url = 'https://libraries.minecraft.net/' + path, sha1 = gsonHash) =>
    ({name, downloads: {artifact: {path, url, sha1, size: 283367}}});
const gson = lib('com.google.code.gson:gson:2.10.1', gsonPath);
const zipPath = 'de/oceanlabs/mcp/mcp_config/1.21.11-20251223.124241/mcp_config-1.21.11-20251223.124241.zip';
const zip = lib('de.oceanlabs.mcp:mcp_config:1.21.11-20251223.124241@zip', zipPath, 'https://maven.minecraftforge.net/' + zipPath);
const embeddedPath = 'net/minecraftforge/forge/61.2.5/forge-61.2.5-universal.jar';
const generatedPath = 'net/minecraftforge/forge/61.2.5/forge-61.2.5-client.jar';
const generated = lib('net.minecraftforge:forge:61.2.5:client', generatedPath, '');
const bad = lib('com.google.code.gson:gson:2.10.1', '../gson-2.10.1.jar');
const files = ['maven/' + embeddedPath];
const manifests = [{libraries:[gson, zip, bad, lib('net.minecraftforge:forge:61.2.5:universal', embeddedPath)]},
    {libraries:[generated, gson, {downloads:[]}, lib('bad:thing:1', 'bad/thing/1/thing-1.jar', 'http://example.org/a', gsonHash)]}];
try {
    const src = join(build, 'test.m');
    const bin = join(build, 'test');
    writeFileSync(src, `#import "installer/PJLoaderDependencies.h"
    int main(int argc, const char *argv[]) { @autoreleasepool {
        NSDictionary *fixture = PJLoaderJSONDictionary([NSData dataWithContentsOfFile:@(argv[1])]);
        NSArray *plan = PJLoaderDependencyPlan(fixture[@"manifests"], [NSSet setWithArray:fixture[@"files"]]);
        NSMutableArray *output = [NSMutableArray array];
        for (NSDictionary *entry in plan) {
            NSMutableDictionary *value = [entry mutableCopy];
            value[@"url"] = [entry[@"url"] absoluteString];
            value[@"alternate"] = [entry[@"alternate"] absoluteString];
            [output addObject:value];
        }
        if (!plan) return 2;
        NSData *bytes = [NSJSONSerialization dataWithJSONObject:output options:0 error:nil];
        fwrite(bytes.bytes, 1, bytes.length, stdout);
        return 0;
    } }`);
    execFileSync('xcrun', ['clang','-fobjc-arc','-framework','Foundation','-I',join(root,'Natives'),src,'-o',bin]);
    const fixture = join(build, 'fixture.json');
    const plan = (m, f) => {
        writeFileSync(fixture, JSON.stringify({manifests:m, files:f}));
        return JSON.parse(execFileSync(bin,[fixture],{encoding:'utf8'}));
    };
    const planned = plan(manifests, files);
    assert.deepEqual(planned.map(entry => entry.path), [gsonPath, zipPath]);
    assert.equal(planned[0].sha1, gsonHash);
    assert.equal(planned[0].alternate, 'https://repo.maven.apache.org/maven2/' + gsonPath);
    assert.equal(planned[1].alternate, undefined);
    assert.throws(() => plan([manifests[0], {libraries:[lib(gson.name, gsonPath, undefined, 'f'.repeat(40))]}], files),
        error => error.status === 2);
    const installer = process.argv[2];
    if (installer) {
        const zipText = (...args) => execFileSync('unzip', [...args], {encoding:'utf8'});
        const profile = JSON.parse(zipText('-p',installer,'install_profile.json'));
        const version = JSON.parse(zipText('-p',installer,profile.json.replace(/^\//,'')));
        const real = plan([profile,version], zipText('-Z1',installer).split('\n'));
        assert.equal(real.find(x => x.path === gsonPath)?.sha1, gsonHash);
        assert.equal(real.length, 58);
        assert(!real.some(x => /forge-1\.21\.11-61\.2\.5-(client|universal)\.jar$/.test(x.path)));
    }
    const launcher = readFileSync(join(root,'Natives','LauncherNavigationController.m'),'utf8');
    assert.match(launcher, /prepareLoaderDependenciesForInstaller:target[\s\S]*?if \(failure\)[\s\S]*?return;[\s\S]*?presentPendingLoaderInstallerAtPath:target/);
    console.log('PASS: Forge dependencies use expected Maven paths and SHA-1; embedded/generated files are not downloaded.');
} finally { rmSync(build,{recursive:true,force:true}); }
