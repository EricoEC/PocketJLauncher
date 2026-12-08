#include "PocketJEnvironment.h"
#include <assert.h>
#include <stdlib.h>
#include <string.h>
#include <stdio.h>

static void equal(const char *name, const char *value) {
    assert(getenv(name) && !strcmp(getenv(name), value));
}

static void absent(const char *name) {
    assert(getenv(name) == NULL);
}

int main(void) {
    /* The renderer alias is different from the others: the legacy name is a
       read-only fallback and is never written. Sodium treats the presence of
       POJAV_RENDERER as proof that the game runs on an unsupported launcher
       and refuses to start. See PLAN_v1.8.md P0-04. */
    const char *mirrored[] = {"HOME", "GAME_DIR", "DETECTEDINST", "SKIP_JNI_GLFW", "NATIVEDIR"};
    for (size_t i = 0; i < 5; i++) {
        char modern[64], legacy[64];
        snprintf(modern, sizeof(modern), "POCKETJ_%s", mirrored[i]);
        snprintf(legacy, sizeof(legacy), "POJAV_%s", mirrored[i]);
        unsetenv(modern); unsetenv(legacy);
        assert(PocketJGetEnv(modern) == NULL);
        PocketJInitializeEnvironment();
        absent(modern); absent(legacy);
        setenv(legacy, "old-only", 1);
        assert(!strcmp(PocketJGetEnv(modern), "old-only"));
        PocketJInitializeEnvironment();
        equal(modern, "old-only"); equal(legacy, "old-only");
        setenv(modern, "canonical", 1); setenv(legacy, "conflict", 1);
        PocketJInitializeEnvironment();
        equal(modern, "canonical"); equal(legacy, "canonical");
        assert(PocketJSetEnv(legacy, "replacement", 0) == 0);
        equal(modern, "canonical"); equal(legacy, "canonical");
        assert(PocketJSetEnv(modern, "", 1) == 0);
        equal(modern, ""); equal(legacy, "");
        assert(PocketJUnsetEnv(legacy) == 0);
        absent(modern); absent(legacy);
        const char *names[] = {legacy, modern}, *values[] = {"old", "new"};
        assert(PocketJApplyEnvironment(names, values, 2) == 0);
        equal(modern, "new"); equal(legacy, "new");
        const char *reverse[] = {modern, legacy}, *reverseValues[] = {"winner", "loser"};
        assert(PocketJApplyEnvironment(reverse, reverseValues, 2) == 0);
        equal(modern, "winner"); equal(legacy, "winner");
        assert(PocketJUnsetEnv(modern) == 0);
    }

    unsetenv("POCKETJ_RENDERER"); unsetenv("POJAV_RENDERER");
    assert(PocketJGetEnv("POCKETJ_RENDERER") == NULL);
    PocketJInitializeEnvironment();
    absent("POCKETJ_RENDERER"); absent("POJAV_RENDERER");
    /* A legacy value that was set outside the launcher is still read. */
    setenv("POJAV_RENDERER", "old-only", 1);
    assert(!strcmp(PocketJGetEnv("POCKETJ_RENDERER"), "old-only"));
    PocketJInitializeEnvironment();
    equal("POCKETJ_RENDERER", "old-only");
    equal("POJAV_RENDERER", "old-only");
    /* Writing the canonical name must never publish the legacy one. */
    unsetenv("POJAV_RENDERER");
    assert(PocketJSetEnv("POCKETJ_RENDERER", "libOSMesa.8.dylib", 1) == 0);
    equal("POCKETJ_RENDERER", "libOSMesa.8.dylib");
    absent("POJAV_RENDERER");
    PocketJInitializeEnvironment();
    equal("POCKETJ_RENDERER", "libOSMesa.8.dylib");
    absent("POJAV_RENDERER");
    /* Reading the legacy name still resolves to the canonical value, but the
       legacy environment variable itself stays absent. */
    assert(!strcmp(PocketJGetEnv("POJAV_RENDERER"), "libOSMesa.8.dylib"));
    absent("POJAV_RENDERER");
    assert(PocketJUnsetEnv("POCKETJ_RENDERER") == 0);
    absent("POCKETJ_RENDERER");

    assert(PocketJSetEnv("POCKETJ_TEST_UNMAPPED", "unchanged", 1) == 0);
    equal("POCKETJ_TEST_UNMAPPED", "unchanged");
    PocketJUnsetEnv("POCKETJ_TEST_UNMAPPED");
    assert(PocketJGetEnv(NULL) == NULL);
    assert(PocketJSetEnv(NULL, "bad", 1) == -1);
    puts("PASS: five mirrored aliases keep the legacy name, the renderer alias only reads it.");
    return 0;
}
