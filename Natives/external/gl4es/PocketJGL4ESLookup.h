#pragma once

#include <dlfcn.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <string.h>
#include "../fishhook/fishhook.h"

// libgl4es_114's constructor calls dlsym(RTLD_NEXT, "eglGetDisplay")
// before dlopen returns. dyld uses the return address to identify the
// requesting image. Going through the SDL lookup guard instead makes it
// search from the launcher, not from gl4es and its ANGLE dependencies.
static void *pocketjGL4ESNativeDlsym;

static void PocketJRestoreGL4ESLookup(const struct mach_header *header, intptr_t slide) {
    Dl_info info;
    if (!dladdr(header, &info) || !info.dli_fname) return;
    const char *slash = strrchr(info.dli_fname, '/');
    if (strcmp(slash ? slash + 1 : info.dli_fname, RENDERER_NAME_GL4ES)) return;

    // Bind directly, without a forwarding frame. This also covers the
    // renderer's later GLES lookups without changing other images' imports.
    struct rebinding lookup = {"dlsym", pocketjGL4ESNativeDlsym, NULL};
    if (rebind_symbols_image((void *)header, slide, &lookup, 1) != 0) {
        fprintf(stderr, "[PocketJ GL4ES] Could not restore native dlsym\n");
    }
}
