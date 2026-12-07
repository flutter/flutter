// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_EGL_MANAGER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_EGL_MANAGER_H_

#include <EGL/egl.h>

#include <memory>
#include <string>

#include "flutter/fml/macros.h"

namespace flutter {

// Manages the EGL contexts an engine renders with.
//
// Each engine has its own contexts as each engine renders on its own raster
// thread.
class EGLManager {
 public:
  // Creates the contexts on |display|, which must remain initialized for the
  // lifetime of this object. Returns nullptr on failure.
  static std::unique_ptr<EGLManager> Create(EGLDisplay display);

  ~EGLManager();

  // The GPU renderer, from glGetString.
  const std::string& gl_renderer() const { return gl_renderer_; }

  // True if pixels can be read in BGRA order (GL_EXT_read_format_bgra).
  bool supports_read_bgra() const { return supports_read_bgra_; }

  // Makes the render context current on the calling thread.
  bool MakeRenderContextCurrent();

  // Makes the resource upload context current on the calling thread.
  bool MakeResourceContextCurrent();

  // Releases any context on the calling thread.
  bool ClearCurrent();

  // Returns true if the render context is current on the calling thread.
  bool IsRenderContextCurrent() const;

 private:
  explicit EGLManager(EGLDisplay display);

  bool Initialize();

  // Reads the OpenGL renderer and extensions using the render context.
  void QueryGLStrings();

  EGLDisplay display_;
  EGLContext render_context_ = EGL_NO_CONTEXT;
  EGLContext resource_context_ = EGL_NO_CONTEXT;
  std::string gl_renderer_;
  bool supports_read_bgra_ = false;

  FML_DISALLOW_COPY_AND_ASSIGN(EGLManager);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_EGL_MANAGER_H_
