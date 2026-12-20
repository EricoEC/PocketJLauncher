import {execFileSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
const bridge = readFileSync(new URL('../Natives/input_bridge_v3.m', import.meta.url), 'utf8');
function body(name) {
    const start = bridge.indexOf('void CallbackBridge_native' + name + '(');
    if (start < 0) throw Error(name);
    return bridge.slice(start, bridge.indexOf('\n}', start) + 2);
}
const dir = mkdtempSync(join(tmpdir(),'pj-glfw-size-'));
try {
    writeFileSync(join(dir,'test.c'), `
#include <assert.h>
#include <stdint.h>
typedef int BOOL;
typedef void GLFW_invoke_FramebufferSize_func(void*, int, int);
typedef void GLFW_invoke_WindowSize_func(void*, int, int);
static GLFW_invoke_FramebufferSize_func *GLFW_invoke_FramebufferSize;
static GLFW_invoke_WindowSize_func *GLFW_invoke_WindowSize;
static int isInputReady, isUseStackQueueCall, windowWidth=640, windowHeight=480;
static void *showingWindow=(void*)42;
static int frames, windows, sdl, fixes;
static void check(void *win,int w,int h){assert(win==showingWindow && w==640 && h==480);}
static void fb(void *win,int w,int h){check(win,w,h);frames++;}
static void resizeWindow(void *win,int w,int h){check(win,w,h);windows++;}
static void hackFix18LWJGL(GLFW_invoke_FramebufferSize_func *fn){assert(fn==fb); fixes++;}
typedef struct { int type,windowID,width,height; } PJSDLWindowEvent, PJSDLEvent;
static uint32_t pjSDLWindowID(void){return 7;}
static void pjSDLPushEvent(PJSDLEvent *e){assert(e->windowID==7 && e->type==0x207);sdl++;}
enum { EVENT_TYPE_FRAMEBUFFER_SIZE, EVENT_TYPE_WINDOW_SIZE };
static void sendData(int type,int w,int h,int a,int b){assert(w==640&&h==480); if(type==EVENT_TYPE_WINDOW_SIZE) windows++; else frames++;}
${body('SetInputReady')}
${body('SendScreenSize')}
int main(void){
    for(int mask=0;mask<4;mask++) {
        frames=windows=sdl=fixes=0;
        GLFW_invoke_FramebufferSize=(mask&1)?fb:0;
        GLFW_invoke_WindowSize=(mask&2)?resizeWindow:0;
        CallbackBridge_nativeSetInputReady(0);
        assert(!frames && !windows);
        CallbackBridge_nativeSetInputReady(1);
        assert(frames==(mask&1) && windows==(mask>>1) && fixes==(mask&1));
        for(int queued=0; queued<=1;queued++) {
            isUseStackQueueCall=queued;
            CallbackBridge_nativeSendScreenSize(640,480);
            assert(frames==(queued+2)*(mask&1) && windows==(queued+2)*(mask>>1));
            assert(sdl==(mask==0 ? queued+1 : 0));
        }
    }
}`);
    execFileSync('clang',['test.c','-o','test'],{cwd:dir});
    execFileSync(join(dir,'test'),[],{cwd:dir});
    console.log('PASS: independent early GLFW size callbacks, direct/queued resize, SDL fallback');
} finally { rmSync(dir,{recursive:true, force:true}); }
