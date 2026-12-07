// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_GPU_DEVICE_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_GPU_DEVICE_H_

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <gbm.h>

#include <memory>
#include <string>

#include "flutter/fml/macros.h"
#include "flutter/fml/unique_fd.h"

namespace flutter {

// The GPU that Flutter renders with, shared by all engines.
//
// Rendering is done without EGL surfaces: Flutter draws into framebuffers
// that are then shown by the display server.
//
// This may be used from any thread.
class GpuDevice {
 public:
  // Opens the first available render node and initializes EGL on it. Returns
  // nullptr on failure.
  static std::unique_ptr<GpuDevice> Create();

  ~GpuDevice();

  // The path of the render node, e.g. "/dev/dri/renderD128".
  const std::string& path() const { return path_; }

  EGLDisplay display() const { return display_; }

 private:
  GpuDevice() = default;

  bool Initialize();

  std::string path_;
  fml::UniqueFD drm_fd_;
  gbm_device* gbm_ = nullptr;
  EGLDisplay display_ = EGL_NO_DISPLAY;

  FML_DISALLOW_COPY_AND_ASSIGN(GpuDevice);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_GPU_DEVICE_H_
