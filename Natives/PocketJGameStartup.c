#include "PocketJGameStartup.h"
#include <pthread.h>
#include <stdio.h>
#include <time.h>

static pthread_mutex_t stateLock = PTHREAD_MUTEX_INITIALIZER;
static PJStartupSnapshot state;
static struct timespec startedAt;

// Called under stateLock, once per newly observed startup phase.
static void logStage(const char *stage) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    double elapsed = (double)(now.tv_sec - startedAt.tv_sec) +
        (double)(now.tv_nsec - startedAt.tv_nsec) / 1000000000.0;
    fprintf(stderr, "[Startup] session=%llu stage=%s elapsed=%.3fs\n",
        (unsigned long long)state.session, stage, elapsed);
}

uint64_t PocketJGameStartupBegin(void) {
    pthread_mutex_lock(&stateLock);
    uint64_t next = state.session + 1;
    state = (PJStartupSnapshot){.session = next, .active = true, .stage = PJStartupWindow};
    clock_gettime(CLOCK_MONOTONIC, &startedAt);
    logStage("window");
    pthread_mutex_unlock(&stateLock);
    return next;
}

PJStartupSnapshot PocketJGameStartupSnapshot(void) {
    pthread_mutex_lock(&stateLock);
    PJStartupSnapshot snapshot = state;
    pthread_mutex_unlock(&stateLock);
    return snapshot;
}

void PocketJGameStartupAdvance(PJStartupStage stage) {
    pthread_mutex_lock(&stateLock);
    if (state.active && state.stage >= PJStartupWindow && state.stage < PJStartupFrame &&
        stage > state.stage && stage <= PJStartupRenderer) {
        state.stage = stage;
        switch (stage) {
            case PJStartupRuntime: logStage("runtime"); break;
            case PJStartupJVM: logStage("jvm"); break;
            case PJStartupJNI: logStage("jni"); break;
            case PJStartupRenderer: logStage("renderer"); break;
            default: break;
        }
    }
    pthread_mutex_unlock(&stateLock);
}

void PocketJGameStartupRendering(bool metal) {
    pthread_mutex_lock(&stateLock);
    if (state.active && state.stage >= PJStartupWindow && state.stage < PJStartupFrame) {
        bool newRenderer = state.stage != PJStartupRenderer || state.metal != metal;
        state.stage = PJStartupRenderer;
        state.metal = metal;
        if (newRenderer) logStage(metal ? "renderer-metal" : "renderer-generic");
    }
    pthread_mutex_unlock(&stateLock);
}

void PocketJGameStartupPresented(uint64_t session) {
    pthread_mutex_lock(&stateLock);
    if (state.active && state.session == session && state.stage >= PJStartupWindow &&
        state.stage < PJStartupExited) {
        if (!state.hasFrame) logStage("first-frame");
        state.hasFrame = true;
        state.stage = PJStartupFrame;
    }
    pthread_mutex_unlock(&stateLock);
}

void PocketJGameStartupFinish(uint64_t session, int code) {
    pthread_mutex_lock(&stateLock);
    if (state.active && state.session == session) {
        state.exitCode = code;
        state.stage = code ? PJStartupFailed : PJStartupExited;
        state.active = false;
        logStage(code ? "failed" : "exited");
    }
    pthread_mutex_unlock(&stateLock);
}

