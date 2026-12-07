// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/testing/mock_egl.h"

#include "flutter/fml/logging.h"

using ::testing::_;
using ::testing::Return;

namespace flutter::testing {

namespace {
MockEGL* mock = nullptr;
}  // namespace

MockEGL::MockEGL() {
  FML_CHECK(mock == nullptr);
  mock = this;

  ON_CALL(*this, eglBindAPI).WillByDefault(Return(EGL_TRUE));
  ON_CALL(*this, eglCreateContext).WillByDefault([this] {
    return reinterpret_cast<EGLContext>(next_context_++);
  });
  ON_CALL(*this, eglDestroyContext).WillByDefault(Return(EGL_TRUE));
  ON_CALL(*this, eglGetCurrentContext).WillByDefault([this] {
    return current_context_;
  });
  ON_CALL(*this, eglGetError).WillByDefault(Return(EGL_SUCCESS));
  ON_CALL(*this, eglMakeCurrent)
      .WillByDefault([this](EGLDisplay display, EGLSurface draw,
                            EGLSurface read, EGLContext context) {
        current_context_ = context;
        return EGL_TRUE;
      });
  ON_CALL(*this, glGetString).WillByDefault(Return(nullptr));
}

MockEGL::~MockEGL() {
  mock = nullptr;
}

}  // namespace flutter::testing

using flutter::testing::mock;

EGLBoolean eglBindAPI(EGLenum api) {
  return mock->eglBindAPI(api);
}

EGLContext eglCreateContext(EGLDisplay display,
                            EGLConfig config,
                            EGLContext share_context,
                            const EGLint* attrib_list) {
  return mock->eglCreateContext(display, config, share_context, attrib_list);
}

EGLBoolean eglDestroyContext(EGLDisplay display, EGLContext context) {
  return mock->eglDestroyContext(display, context);
}

EGLContext eglGetCurrentContext() {
  return mock->eglGetCurrentContext();
}

EGLint eglGetError() {
  return mock->eglGetError();
}

EGLBoolean eglMakeCurrent(EGLDisplay display,
                          EGLSurface draw,
                          EGLSurface read,
                          EGLContext context) {
  return mock->eglMakeCurrent(display, draw, read, context);
}

const GLubyte* glGetString(GLenum name) {
  return mock->glGetString(name);
}
