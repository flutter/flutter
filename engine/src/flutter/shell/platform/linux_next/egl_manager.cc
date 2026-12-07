// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/egl_manager.h"

#include <EGL/eglext.h>
#include <GLES2/gl2.h>

#include "flutter/fml/logging.h"

namespace flutter {

namespace {

// OpenGL ES major versions to try, in order of preference.
constexpr EGLint kGlesMajorVersions[] = {3, 2};

EGLContext CreateContext(EGLDisplay display, EGLContext share_context) {
  for (EGLint major_version : kGlesMajorVersions) {
    const EGLint attributes[] = {EGL_CONTEXT_MAJOR_VERSION, major_version,
                                 EGL_NONE};
    EGLContext context =
        eglCreateContext(display, EGL_NO_CONFIG_KHR, share_context, attributes);
    if (context != EGL_NO_CONTEXT) {
      return context;
    }
  }
  return EGL_NO_CONTEXT;
}

}  // namespace

std::unique_ptr<EGLManager> EGLManager::Create(EGLDisplay display) {
  std::unique_ptr<EGLManager> manager(new EGLManager(display));
  if (!manager->Initialize()) {
    return nullptr;
  }
  return manager;
}

EGLManager::EGLManager(EGLDisplay display) : display_(display) {}

EGLManager::~EGLManager() {
  EGLContext current = eglGetCurrentContext();
  if (current == render_context_ || current == resource_context_) {
    ClearCurrent();
  }
  if (resource_context_ != EGL_NO_CONTEXT) {
    eglDestroyContext(display_, resource_context_);
  }
  if (render_context_ != EGL_NO_CONTEXT) {
    eglDestroyContext(display_, render_context_);
  }
}

bool EGLManager::Initialize() {
  if (!eglBindAPI(EGL_OPENGL_ES_API)) {
    FML_LOG(ERROR) << "Failed to bind OpenGL ES API";
    return false;
  }

  render_context_ = CreateContext(display_, EGL_NO_CONTEXT);
  if (render_context_ == EGL_NO_CONTEXT) {
    FML_LOG(ERROR) << "Failed to create EGL context: 0x" << std::hex
                   << eglGetError();
    return false;
  }
  resource_context_ = CreateContext(display_, render_context_);
  if (resource_context_ == EGL_NO_CONTEXT) {
    FML_LOG(ERROR) << "Failed to create EGL resource context: 0x" << std::hex
                   << eglGetError();
    return false;
  }
  QueryGLStrings();
  return true;
}

void EGLManager::QueryGLStrings() {
  if (!MakeRenderContextCurrent()) {
    return;
  }
  auto get_string = [](GLenum name) {
    const GLubyte* value = glGetString(name);
    return value != nullptr ? std::string(reinterpret_cast<const char*>(value))
                            : std::string();
  };
  gl_renderer_ = get_string(GL_RENDERER);
  std::string extensions = " " + get_string(GL_EXTENSIONS) + " ";
  supports_read_bgra_ =
      extensions.find(" GL_EXT_read_format_bgra ") != std::string::npos;
  ClearCurrent();
}

bool EGLManager::MakeRenderContextCurrent() {
  return eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE,
                        render_context_) == EGL_TRUE;
}

bool EGLManager::MakeResourceContextCurrent() {
  return eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE,
                        resource_context_) == EGL_TRUE;
}

bool EGLManager::ClearCurrent() {
  return eglMakeCurrent(display_, EGL_NO_SURFACE, EGL_NO_SURFACE,
                        EGL_NO_CONTEXT) == EGL_TRUE;
}

bool EGLManager::IsRenderContextCurrent() const {
  return eglGetCurrentContext() == render_context_;
}

}  // namespace flutter
