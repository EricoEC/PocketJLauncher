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
  const snapshot = () => readdirSync(root,{recursive:true}).sort().map(f=>{
    const p=join(root,f), stat=statSync(p);
    return [f,stat.mtimeMs,stat.isFile()?readFileSync(p):null];
  });
  const source = join(dir,'test.m');
  writeFileSync(source, String.raw`
#import "Core/PJLaunchCoordinator.h"
NSMutableArray *remoteVersionList;
NSMutableDictionary *parseJSONFromFile(NSString *path) { abort(); }
const char *PocketJGetEnv(const char *key) { abort(); }
int main(int argc, char **argv) { @autoreleasepool {
    NSString *root = @(argv[1]);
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
  execFileSync('clang',['-fobjc-arc','-INatives','-framework','Foundation',source,'Natives/Core/PJLaunchCoordinator.m','Natives/MinecraftResourceUtils.m','-o',bin],{cwd});
  const before = snapshot();
  execFileSync(bin,[root]);
  assert.deepEqual(snapshot(),before);
  const nav = readFileSync(join(cwd,'Natives/LauncherNavigationController.m'),'utf8');
  const local = nav.slice(nav.indexOf('- (void)launchMinecraft:'),nav.indexOf('- (void)installVersion:'));
  assert.match(local,/PJLaunchCoordinator resolveVersion/);
  assert.doesNotMatch(local,/downloadVersion:|MinecraftResourceDownloadTask new|migrateInstanceToSharedResources/);
  assert.doesNotMatch(nav,/if \(!progress.finished\)/);
  console.log('PASS: 10 local resolutions, unchanged fixture, inherited client, invalid and cyclic versions.');
} finally { rmSync(dir,{recursive:true,force:true}); }
