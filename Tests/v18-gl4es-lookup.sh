#!/bin/bash
# macOS host only: reproduce a caller-sensitive lookup during dlopen.
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/angle.c" <<'C'
int eglGetDisplay(void) { return 42; }
C
cat > "$tmp/renderer.c" <<'C'
#include <dlfcn.h>
static int (*display)(void);
__attribute__((constructor)) static void init(void) {
    display = dlsym(RTLD_NEXT, "eglGetDisplay");
}
int result(void) { return display ? display() : -1; }
C
cat > "$tmp/test.c" <<'C'
#include <assert.h>
#define RENDERER_NAME_GL4ES "libgl4es_114.dylib"
#include "external/gl4es/PocketJGL4ESLookup.h"
static void *guard(void *handle, const char *name) {
    // Force a real forwarding frame like the SDL lookup guard.
    void *volatile address = dlsym(handle, name);
    return address;
}
static void intercept(const struct mach_header *header, intptr_t slide) {
    Dl_info info;
    if (!dladdr(header, &info) || !strstr(info.dli_fname, "libgl4es_114")) return;
    struct rebinding binding = {"dlsym", guard, NULL};
    assert(!rebind_symbols_image((void *)header, slide, &binding, 1));
}
static int load(const char *path) {
    void *image = dlopen(path, RTLD_NOW | RTLD_LOCAL);
    if (!image) fprintf(stderr, "%s\n", dlerror());
    assert(image);
    int (*result)(void) = dlsym(image, "result");
    assert(result);
    return result();
}
int main(void) {
    pocketjGL4ESNativeDlsym = dlsym(RTLD_NEXT, "dlsym");
    assert(pocketjGL4ESNativeDlsym);
    _dyld_register_func_for_add_image(intercept);
    _dyld_register_func_for_add_image(PocketJRestoreGL4ESLookup);
    assert(load("./libgl4es_114-other.dylib") == -1);
    assert(load("./" RENDERER_NAME_GL4ES) == 42);
}
C
clang -I Natives "$tmp/test.c" Natives/external/fishhook/fishhook.c -o "$tmp/test"
cd "$tmp"
clang -dynamiclib angle.c -install_name @loader_path/angle.dylib -o angle.dylib
for name in libgl4es_114-other libgl4es_114; do
    clang -dynamiclib renderer.c angle.dylib -o "$name.dylib"
done
./test
echo 'gl4es constructor lookup passed'
