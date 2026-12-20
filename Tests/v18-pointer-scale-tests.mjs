import {readFileSync, writeFileSync, mkdtempSync, rmSync} from 'node:fs';
import {execFileSync} from 'node:child_process';
import {join} from 'node:path';
import {tmpdir} from 'node:os';
const s = readFileSync(new URL('../Natives/SurfaceViewController.m',import.meta.url),'utf8');
const body = s.slice(s.indexOf('- (CGPoint)menuPosition:'), s.indexOf('- (void)sendTouchPoint:'));
const tmp = mkdtempSync(join(tmpdir(),'pj-pointer-'));
try {
  writeFileSync(join(tmp,'test.m'), `#import <Foundation/Foundation.h>
#include <assert.h>
static BOOL registered = YES;
static CGFloat resolutionScale = .5;
static BOOL PocketJSDLLogicalSize(int *w,int *h){ *w=800; *h=360; return registered; }
@interface Screen : NSObject
@property CGFloat screenScale;
@property CGRect bounds;
@property Screen *touchView;
@end
@implementation Screen
${body}
@end
int main(void) { @autoreleasepool {
    Screen *s = [Screen new]; s.touchView = [Screen new]; s.screenScale=3;
    s.touchView.bounds = CGRectMake(0,0,960,440);
    CGPoint p=[s menuPosition:CGPointMake(720,110)]; assert(p.x==600 && p.y==90);
    registered=NO; p=[s menuPosition:CGPointMake(720,110)]; assert(p.x==1080 && p.y==165);
}}
`);
  execFileSync('xcrun',['--sdk','macosx','clang','-framework','Foundation','-fobjc-arc',join(tmp,'test.m'),'-o',join(tmp,'check')],{stdio:'inherit'});
  execFileSync(join(tmp,'check'));
  console.log('PASS: SDL window-point and legacy drawable-pixel transforms');
} finally {rmSync(tmp,{recursive:true,force:true});}
