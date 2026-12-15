import {createHash} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {mkdtempSync, rmSync, writeFileSync, readFileSync, mkdirSync, readdirSync, statSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';
import assert from 'node:assert/strict';
const cwd = fileURLToPath(new URL('..', import.meta.url));
const dir = mkdtempSync(join(tmpdir(), 'pj-local-'));
try {
  const root = join(dir,'instance');
  const version = (id, values) => {
    const path = join(root,'versions',id);
    mkdirSync(path,{recursive:true});
    writeFileSync(join(path,id+'.json'), JSON.stringify({id,...values}));
  };
  version('1.21.11',{libraries:[],mainClass:'net.minecraft.client.main.Main',downloads:{client:{url:'https://invalid.invalid/client.jar'}}});
  const jar = join(root,'versions/1.21.11/1.21.11.jar');
  writeFileSync(jar,'PK\x03\x04fixture');
  version('fabric',{inheritsFrom:'1.21.11',mainClass:'KnotClient'});
  version('child',{inheritsFrom:'fabric'});
  version('cycle',{inheritsFrom:'cycle'});
  version('bad',{inheritsFrom:'../outside'});
  version('invalid',{libraries:[null]});
  const sha = text => createHash('sha1').update(text).digest('hex');
  mkdirSync(join(root,'libraries'));
  writeFileSync(join(root,'libraries/bad.jar'),'tampered');
  writeFileSync(join(root,'libraries/good.jar'),'correct');
  mkdirSync(join(root,'mods'));
  writeFileSync(join(root,'mods/custom.jar'),'player-owned');
  mkdirSync(join(root,'assets/indexes'),{recursive:true});
  writeFileSync(join(root,'assets/indexes/29.json'), JSON.stringify({objects:{sound:{hash:sha('sound'),size:5}}}));
  const artifact = path => ({downloads:{artifact:{path,sha1:sha('correct'),url:'https://libraries.minecraft.net/'+path}}});
  writeFileSync(join(root,'audit.json'), JSON.stringify({libraries:[artifact('bad.jar'),artifact('good.jar'),{name:'custom:local:1'},
    {skip:true,...artifact('ignored.jar')}],assetIndex:{id:'29'}}));
  const snapshot = () => readdirSync(root,{recursive:true}).sort().map(f=>{
    const p=join(root,f), stat=statSync(p);
    return [f,stat.mtimeMs,stat.isFile()?readFileSync(p):null];
  });
  const source = join(dir,'test.m');
  writeFileSync(source, String.raw`
#import "Core/PJLaunchCoordinator.h"
#import "Core/PJResourceAudit.h"
id getPrefObject(NSString *key) { return nil; }
void setPrefObject(NSString *key,id value) {}
BOOL getPrefBool(NSString *key) { return NO; }
NSMutableArray *remoteVersionList;
NSMutableDictionary *parseJSONFromFile(NSString *path) { abort(); }
const char *PocketJGetEnv(const char *key) { abort(); }
int main(int argc, char **argv) { @autoreleasepool {
    NSString *root = @(argv[1]);
    NSData *data = [NSData dataWithContentsOfFile:[root stringByAppendingPathComponent:@"audit.json"]];
    NSDictionary *metadata = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
    NSDictionary *broken = [PJResourceAudit auditMetadata:metadata root:root];
    assert(broken.count == 2);
    assert([broken[@"libraries/bad.jar"][@"url"] isEqual:@"https://libraries.minecraft.net/bad.jar"]);
    NSString *asset = [broken.allKeys[0] hasPrefix:@"assets/"] ? broken.allKeys[0] : broken.allKeys[1];
    assert([broken[asset][@"url"] hasPrefix:@"https://resources.download.minecraft.net/"]);
    assert([broken[asset][@"sha1"] isEqual:asset.lastPathComponent]);
    for (int i=0; i<10; i++) {
        NSDictionary *local = [PJLaunchCoordinator resolveVersion:@"1.21.11" root:root error:NULL];
        assert([local[@"id"] isEqual:@"1.21.11"]);
        assert([local[@"libraries"] count]==1);
    }
    NSDictionary *child = [PJLaunchCoordinator resolveVersion:@"child" root:root error:NULL];
    assert([child[@"mainClass"] isEqual:@"KnotClient"]);
    assert([child[@"id"] isEqual:@"child"]);
    assert([child[@"libraries"][0][@"downloads"][@"artifact"][@"path"] isEqual:@"../versions/1.21.11/1.21.11.jar"]);
    for (NSString *bad in @[@"cycle",@"bad",@"invalid",@"missing",@"../outside"]) {
        NSError *error = nil;
        assert(![PJLaunchCoordinator resolveVersion:bad root:root error:&error]);
        assert(error);
    }
} }
`);
  const bin = join(dir,'test');
  execFileSync('clang',['-fobjc-arc','-INatives','-framework','Foundation',source,'Natives/Core/PJLaunchCoordinator.m','Natives/MinecraftResourceUtils.m','Natives/Core/PJResourceAudit.m','Natives/PocketJDownloadManager.m','Natives/PocketJSourceRegistry.m','-Wno-deprecated-declarations','-o',bin],{cwd});
  const before = snapshot();
  execFileSync(bin,[root]);
  assert.deepEqual(snapshot(),before);
  const nav = readFileSync(join(cwd,'Natives/LauncherNavigationController.m'),'utf8');
  const local = nav.slice(nav.indexOf('- (void)launchMinecraft:'),nav.indexOf('- (void)installVersion:'));
  assert.match(local,/PJLaunchCoordinator resolveVersion/);
  assert.doesNotMatch(local,/downloadVersion:|MinecraftResourceDownloadTask new|migrateInstanceToSharedResources/);
  assert.doesNotMatch(nav,/if \(!progress.finished\)/);
  assert.match(local,/getPrefBool\(@"general.audit_on_launch"\)/);
  const surface = readFileSync(join(cwd,'Natives/SurfaceViewController.m'),'utf8');
  assert.doesNotMatch(surface,/verifyVersionManifest:|auditMetadata:/);
  assert.match(surface,/viewDidAppear:[\s\S]*?if \(!self.didStartPreflight\)[\s\S]*?\[self launchMinecraft\]/);
  assert.match(readFileSync(join(cwd,'Natives/PLPreferences.m'),'utf8'),/@"audit_on_launch": @NO/);
  console.log('PASS: read-only audit identifies only bad library and missing asset; custom mod unchanged.');
  console.log('PASS: 10 local resolutions, unchanged fixture, inherited client, invalid and cyclic versions.');
} finally { rmSync(dir,{recursive:true,force:true}); }
