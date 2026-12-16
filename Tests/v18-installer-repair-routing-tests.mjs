import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = name => readFileSync(new URL(`../Natives/${name}`, import.meta.url), 'utf8');
const downloader = read('MinecraftResourceDownloadTask.m');
const launcher = read('LauncherNavigationController.m');
const generated = downloader.slice(downloader.indexOf('if (installerProduct) {'), downloader.indexOf('NSURLSessionDownloadTask *task = [self createDownloadTask:url size:size', downloader.indexOf('if (installerProduct) {')));
assert.match(generated, /verifyFileAtPath:path[\s\S]*installerProduct:name[\s\S]*return nil;[\s\S]*continue;/);
const failure = downloader.slice(downloader.indexOf('void (^repair)(NSString *)'), downloader.indexOf('- (void)finishDownloadWithError:(NSError *)'));
assert.match(failure, /if \(failure\) failure\(\);[\s\S]*if \(repair\) repair\(coordinate\);\s*else showDialog/);
const action = launcher.slice(launcher.indexOf('downloadTask.installerProductFailure ='), launcher.indexOf('downloadTask.downloadPlanReady ='));
assert.match(action, /repairIdentity isEqual:owner.selectedDownloadIdentifier/);
assert.match(action, /net\.minecraftforge[\s\S]*pocketjLoaderVersion.*parts\[2\]/);
assert.match(action, /installPendingLoaderForProfile:installerProfile sender:nil forceInstaller:YES/);
assert.doesNotMatch(action, /installVersion:|UIAlertController|运行安装器/);
assert.doesNotMatch(read('installer/ForgeInstallViewController.m'), /enterModInstallerWithPath|hitEnterAfterWindowShown/);
assert.doesNotMatch(read('LauncherProfilesViewController.m'), /PocketJPendingLoaderBeforeVersions/);
console.log('PASS: missing generated dependency bypasses network download and automatically starts matching loader repair after cleanup.');
