import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

const source = readFileSync(new URL('../Natives/DownloadProgressViewController.m', import.meta.url), 'utf8');
// Execute the actual calculation without linking UIKit or launching a simulator.
const calculation = source.match(/static long PJBatchPercentage\([^]*?\n\}/)?.[0];
assert.ok(calculation);
const dir = mkdtempSync(join(tmpdir(), 'pj-download-detail-'));
try {
    const bin = join(dir, 'percentage');
    execFileSync('clang', ['-x', 'c', '-', '-lm', '-o', bin], { input: `
        #include <assert.h>
        #include <math.h>
        ${calculation}
        int main(void) {
            assert(PJBatchPercentage(0, 0, 1, 1) == 0);
            assert(PJBatchPercentage(1, 2, 0.509, 0) == 50);
            assert(PJBatchPercentage(5455, 5457, 5455.0/5457, 0) == 99);
            assert(PJBatchPercentage(5455, 5457, 1, 1) == 99);
            assert(PJBatchPercentage(5457, 5457, 1, 0) == 99);
            assert(PJBatchPercentage(5457, 5457, 1, 1) == 100);
            assert(PJBatchPercentage(0, 1, NAN, 0) == 0);
            assert(PJBatchPercentage(0, 1, -1, 0) == 0);
        }
    ` });
    execFileSync(bin);
} finally {
    rmSync(dir, { recursive: true, force: true });
}
assert.match(source, /PJBatchPercentage\(completedFiles, files.count,\s*batch.fractionCompleted, batch.finished\)/);
assert.match(source, /UIAccessibilityIsReduceMotionEnabled\(\)/);
assert.match(source, /showProgress:progress animated:NO/); // reused cells must not inherit animation
assert.match(source, /showProgress:progress animated:YES/);
assert.match(source, /showProgress:progress animated:YES[^]*?presentedSourceAlert.message/);
assert.match(source, /contextMenuConfigurationForRowAtIndexPath:[^]*?retryFileNamed:name[^]*?cancelFileNamed:name/);
console.log('PASS: download detail percentage, animation and row action contracts');

// Execute the display partition with registration and completion orders opposed.
const partition = source.slice(source.indexOf('NSMutableArray *names = [NSMutableArray arrayWithCapacity:files.count]'),source.indexOf('files = names; progresses = rows;'));
const temp = mkdtempSync(join(tmpdir(), 'pj-order-'));
try {
    const executable = join(temp, 'order');
    execFileSync('clang',['-x','objective-c','-fobjc-arc','-framework','Foundation','-','-o',executable],{input:`
#import <Foundation/Foundation.h>
int main(void){ @autoreleasepool {
    NSArray *files = @[@"a",@"b",@"c",@"d"];
    NSMutableArray<NSProgress *> *progresses = [NSMutableArray array];
    for (int i=0;i<4;i++) [progresses addObject:[NSProgress progressWithTotalUnitCount:1]];
    progresses[2].completedUnitCount = 1; progresses[0].completedUnitCount = 1;
    ${partition}
    NSCAssert(([names isEqual:@[@"b",@"d",@"a",@"c"]]),@"unstable order");
    for (int i=0;i<4;i++) NSCAssert(rows[i] == progresses[[files indexOfObject:names[i]]],@"mismatched progress");
} }
`});
    execFileSync(executable);
} finally { rmSync(temp,{recursive:true,force:true}); }
