//
// Created by Swung0x48 on 2024/10/10.
//

#include "loader.h"
#include "../gl/envvars.h"
#include "../gl/log.h"
#include "../gl/mg.h"
#include "../gles/loader.h"
#include "../includes.h"
#include <EGL/egl.h>
#include <string.h>

#define DEBUG 0

static EGLDisplay eglDisplay = EGL_NO_DISPLAY;
static EGLSurface eglSurface = EGL_NO_SURFACE;
static EGLContext eglContext = EGL_NO_CONTEXT;

bool init_target_egl() {
  LOAD_EGL(eglGetProcAddress);
  LOAD_EGL(eglBindAPI);
  LOAD_EGL(eglInitialize);
  LOAD_EGL(eglGetDisplay);
  LOAD_EGL(eglCreatePbufferSurface);
  LOAD_EGL(eglDestroySurface);
  LOAD_EGL(eglDestroyContext);
  LOAD_EGL(eglMakeCurrent);
  LOAD_EGL(eglChooseConfig);
  LOAD_EGL(eglCreateContext);
  LOAD_EGL(eglQueryString);
  LOAD_EGL(eglTerminate);
  LOAD_EGL(eglGetError);

  if (!egl_eglGetDisplay || !egl_eglInitialize || !egl_eglBindAPI ||
      !egl_eglChooseConfig || !egl_eglCreateContext || !egl_eglCreatePbufferSurface ||
      !egl_eglMakeCurrent || !egl_eglGetError || !egl_eglDestroySurface ||
      !egl_eglDestroyContext || !egl_eglTerminate) {
    LOG_V("[MobileGlues] Required EGL entry points unavailable");
    return false;
  }

  EGLint configAttribs[] = {EGL_RED_SIZE,
                            8,
                            EGL_GREEN_SIZE,
                            8,
                            EGL_BLUE_SIZE,
                            8,
                            EGL_ALPHA_SIZE,
                            8,
                            EGL_SURFACE_TYPE,
                            EGL_PBUFFER_BIT,
                            EGL_RENDERABLE_TYPE,
                            EGL_OPENGL_ES3_BIT,
                            EGL_NONE};

  EGLint ctxAttribs[] = {EGL_CONTEXT_CLIENT_VERSION, 3, EGL_NONE};

  EGLint pbAttribs[] = {EGL_WIDTH, 32, EGL_HEIGHT, 32, EGL_NONE};

  EGLConfig pbufConfig;
  EGLint configsFound = 0;

  eglDisplay = egl_eglGetDisplay(EGL_DEFAULT_DISPLAY);
  if (eglDisplay == EGL_NO_DISPLAY) {
    LOG_E("eglGetDisplay failed (0x%x)", egl_eglGetError());
    goto cleanup;
  }

  if (egl_eglInitialize(eglDisplay, NULL, NULL) != EGL_TRUE) {
    LOG_E("eglInitialize failed (0x%x)", egl_eglGetError());
    goto cleanup;
  }

  if (egl_eglBindAPI(EGL_OPENGL_ES_API) != EGL_TRUE) {
    LOG_E("eglBindAPI failed (0x%x)", egl_eglGetError());
    goto cleanup;
  }

  if (egl_eglChooseConfig(eglDisplay, configAttribs, &pbufConfig, 1,
                          &configsFound) != EGL_TRUE) {
    LOG_E("eglChooseConfig failed (0x%x)", egl_eglGetError());
    goto cleanup;
  }

  if (configsFound == 0) {
    configAttribs[6] = 0;
    if (egl_eglChooseConfig(eglDisplay, configAttribs, &pbufConfig, 1,
                            &configsFound) != EGL_TRUE) {
      LOG_E("Retry eglChooseConfig failed (0x%x)", egl_eglGetError());
      goto cleanup;
    }
    if (configsFound) {
      LOG_D("Using config without alpha channel");
    } else {
      LOG_E("No valid EGL config found");
      goto cleanup;
    }
  }

  eglContext =
      egl_eglCreateContext(eglDisplay, pbufConfig, EGL_NO_CONTEXT, ctxAttribs);
  if (eglContext == EGL_NO_CONTEXT) {
    LOG_E("eglCreateContext failed (0x%x)", egl_eglGetError());
    goto cleanup;
  }

  eglSurface = egl_eglCreatePbufferSurface(eglDisplay, pbufConfig, pbAttribs);
  if (eglSurface == EGL_NO_SURFACE) {
    LOG_E("eglCreatePbufferSurface failed (0x%x)", egl_eglGetError());
    goto cleanup;
  }

  if (egl_eglMakeCurrent(eglDisplay, eglSurface, eglSurface, eglContext) !=
      EGL_TRUE) {
    LOG_E("eglMakeCurrent failed (0x%x)", egl_eglGetError());
    goto cleanup;
  }

  LOG_V("EGL initialized successfully");
  return true;

cleanup:
  if (eglSurface != EGL_NO_SURFACE) {
    egl_eglDestroySurface(eglDisplay, eglSurface);
  }
  if (eglContext != EGL_NO_CONTEXT) {
    egl_eglDestroyContext(eglDisplay, eglContext);
  }
  if (eglDisplay != EGL_NO_DISPLAY) {
    egl_eglTerminate(eglDisplay);
  }
  eglDisplay = EGL_NO_DISPLAY;
  eglSurface = EGL_NO_SURFACE;
  eglContext = EGL_NO_CONTEXT;
  LOG_V("[MobileGlues] EGL initialization failed");
  return false;
}

void destroy_temp_egl_ctx() {
  LOAD_EGL(eglDestroySurface);
  LOAD_EGL(eglDestroyContext);
  LOAD_EGL(eglMakeCurrent);
  LOAD_EGL(eglTerminate);

  if (eglDisplay == EGL_NO_DISPLAY) return;
  egl_eglMakeCurrent(eglDisplay, EGL_NO_SURFACE, EGL_NO_SURFACE, EGL_NO_CONTEXT);
  egl_eglDestroySurface(eglDisplay, eglSurface);
  egl_eglDestroyContext(eglDisplay, eglContext);

  egl_eglTerminate(eglDisplay);
  eglDisplay = EGL_NO_DISPLAY;
  eglSurface = EGL_NO_SURFACE;
  eglContext = EGL_NO_CONTEXT;
}