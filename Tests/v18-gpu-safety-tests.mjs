// macOS host only: exercise production Metal hooks and swap gate without a GPU.
import assert from 'node:assert/strict';
import {execFileSync} from 'node:child_process';
import {mkdtempSync, readFileSync, rmSync, writeFileSync} from 'node:fs';
import {tmpdir} from 'node:os';
import {join} from 'node:path';
import {fileURLToPath} from 'node:url';

const root = fileURLToPath(new URL('../', import.meta.url));
const read = name => readFileSync(join(root, name), 'utf8');
const controller = read('Natives/SurfaceViewController.m');
assert.match(controller, /gameWillResignActive:\)\s*name:UIApplicationWillResignActiveNotification/);
assert.match(controller, /gameWillEnterForeground:\)\s*name:UIApplicationDidBecomeActiveNotification/);
assert.doesNotMatch(controller, /name:UIApplicationWillEnterForegroundNotification/);
const layer = read('Natives/GameSurfaceView.m');
const hooks = layer.slice(layer.indexOf('static void PocketJObserveStartupDrawable'), layer.indexOf('@interface GameSurfaceView()'));
const egl = read('Natives/egl_bridge.m');
const swap = egl.slice(egl.indexOf('void pocketjSwapBuffers()'), egl.indexOf('void pocketjMakeCurrent('));
const mocks = read('Tests/StartupMetalObservationTests.m').split('// POCKETJ_OBSERVATION_IMPLEMENTATION')[0];
const source = `${mocks}
${hooks}
static int swaps;
static void br_swap_buffers(void) { swaps++; }
${swap}
#import "PocketJCompatPreflight.h"
static BOOL warns(NSString *root, NSString *renderer) {
    NSArray *issues = [PocketJCompatPreflight checkGameDirectory:root minecraftVersion:@"1.20.1"
        loader:@"forge" loaderVersion:@"47" renderer:renderer];
    for (PJCompatIssue *issue in [PocketJCompatPreflight userVisibleIssues:issues]) {
        if ([issue.identifier isEqualToString:@"metal-embeddium-oculus"]) {
            assert(issue.severity == PJCompatSeverityWarning);
            return YES;
        }
    }
    return NO;
}
int main(int argc, char **argv) {
    @autoreleasepool {
        PocketJInstallSDLStartupObservation();
        CAMetalLayer *sdl = [CAMetalLayer new], *other = [CAMetalLayer new];
        sdl.delegate = [SDL_uikitmetalview new];
        PocketJStartupMetalLayer *glfw = [PocketJStartupMetalLayer new];
        PocketJBeginFrames(7, NO);
        PocketJSetFramesPaused(7, YES);
        PocketJSetFramesPaused(6, NO);
        [sdl nextDrawable]; [glfw nextDrawable]; [other nextDrawable]; pocketjSwapBuffers();
        assert(!sdl.requests && !glfw.requests && other.requests == 1 && !swaps);
        dispatch_semaphore_t started = dispatch_semaphore_create(0), done = dispatch_semaphore_create(0);
        for (int i = 0; i < 3; i++) {
            dispatch_async(dispatch_get_global_queue(0, 0), ^{
                dispatch_semaphore_signal(started);
                if (!i) [sdl nextDrawable]; else if (i == 1) [glfw nextDrawable]; else pocketjSwapBuffers();
                dispatch_semaphore_signal(done);
            });
        }
        for (int i = 0; i < 3; i++) assert(!dispatch_semaphore_wait(started, dispatch_time(0, 2*NSEC_PER_SEC)));
        assert(dispatch_semaphore_wait(done, dispatch_time(0, 50*NSEC_PER_MSEC)) != 0);
        PocketJSetFramesPaused(7, NO);
        for (int i = 0; i < 3; i++) assert(!dispatch_semaphore_wait(done, dispatch_time(0, 2*NSEC_PER_SEC)));
        assert(sdl.requests == 1 && glfw.requests == 1 && swaps == 1);
        NSString *root = [@(argv[1]) stringByAppendingPathComponent:@"game"];
        NSString *mods = [root stringByAppendingPathComponent:@"mods"];
        NSFileManager *fm = NSFileManager.defaultManager;
        assert([fm createDirectoryAtPath:mods withIntermediateDirectories:YES attributes:nil error:NULL]);
        for (NSString *jar in @[@"embeddium-0.3.31+mc1.20.1.jar", @"oculus-mc1.20.1-1.8.0.jar.disabled", @"oculus-extra.jar"])
            assert([fm createFileAtPath:[mods stringByAppendingPathComponent:jar] contents:nil attributes:nil]);
        assert(!warns(root, @"auto"));
        NSString *physics = [mods stringByAppendingPathComponent:@"physics-mod-3.0.14-mc-1.20.1-forge.jar"];
        BOOL (^physicsWarning)(void) = ^BOOL {
            NSArray *issues = [PocketJCompatPreflight checkGameDirectory:root minecraftVersion:@"1.20.1"
                loader:@"forge" loaderVersion:@"47.4.10" renderer:@"auto"];
            return [[[PocketJCompatPreflight userVisibleIssues:issues] valueForKey:@"identifier"] containsObject:@"physx-desktop-3.0.14"];
        };
        assert(!physicsWarning());
        assert([fm createFileAtPath:physics contents:nil attributes:nil]);
        assert(physicsWarning());
        assert([fm moveItemAtPath:physics toPath:[physics stringByAppendingPathExtension:@"disabled"] error:NULL]);
        assert(!physicsWarning());
        assert([fm createFileAtPath:[mods stringByAppendingPathComponent:@"Oculus-mc1.20.1-1.8.0.JAR"] contents:nil attributes:nil]);
        assert(warns(root, @"auto") && warns(root, @"libmobileglues.dylib") && warns(root, @"libtinygl4angle.dylib"));
        assert(!warns(root, @"libOSMesa.8.dylib") && !warns(root, @"libMoltenVK.dylib"));
        puts("PASS: frame pause/resume, session isolation, SDL/GLFW/swap, Embeddium + Oculus preflight");
    }
}`;
const temp = mkdtempSync(join(tmpdir(), 'pj-gpu-'));
try {
    const file = join(temp, 'test.m'), output = join(temp, 'test');
    writeFileSync(file, source);
    execFileSync('xcrun', ['--sdk', 'macosx', 'clang', '-fobjc-arc', '-fblocks', '-framework', 'Foundation',
        '-I', 'Natives', file, 'Natives/PocketJGameStartup.c', 'Natives/PocketJCompatPreflight.m', '-o', output], {cwd:root, stdio:'inherit'});
    execFileSync(output, [temp], {stdio:'inherit', timeout:10000});
} finally { rmSync(temp, {recursive:true, force:true}); }
