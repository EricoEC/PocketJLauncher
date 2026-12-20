import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
const read = path => readFileSync(new URL('../'+path, import.meta.url),'utf8');
const nav = read('Natives/LauncherNavigationController.m');
const play = nav.slice(nav.indexOf('- (void)launchPreparedProfile:'),nav.indexOf('- (void)presentMaintenanceFrom:'));
const beforeJIT = play.split('[self invokeAfterJITEnabledForGame:')[0];
assert.match(beforeJIT,/if \(self.selectedProfileHasInterruptedDownload \|\| self.selectedProfileNeedsDownload\) \{\s*\[self installVersion:versionId maintenance:YES coreOnly:NO\];\s*return;\s*\}/);
assert.match(beforeJIT,/general.audit_on_launch"\)\) \{\s*\[self installVersion:versionId\];\s*return;/);
assert.doesNotMatch(play,/auditForPresenter:|isVersionInstalled:/);
const complete = nav.slice(nav.indexOf('- (void)completeInstallStage:')).split('[self invokeAfterJITEnabledForGame:')[0];
assert.match(complete,/if \(finished.maintenance\)[^]*return;\s*\}\s*$/);
assert.match(read('Natives/JavaLauncher.m'),/net.java.dev.jna:jna:5\.13\.0[^]{0,120}-Dpocketj.jna.bundled=true/);
for (const ns of ['com/erico/pocketj','net/kdt/pojavlaunch']) {
  assert.match(read(`JavaApp/src/launcher/${ns}/Tools.java`),/if \(!Boolean.getBoolean\("pocketj.jna.bundled"\) && [^\n]+continue;[^]{0,350}jna-5\.13\.0.jar/);
}
console.log('PASS: resume, preflight and JNA routing source guards');
