// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_GPU_DEVICE_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_GPU_DEVICE_H_

#include <EGL/egl.h>
#include <EGL/eglext.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <gbm.h>
#include <sys/types.h>

#include <memory>
#include <optional>
#include <string>

#include "flutter/fml/macros.h"
#include "flutter/fml/unique_fd.h"

namespace flutter {

// The GPU that Flutter renders with, shared by all engines.
//
// This may be used from any thread.
class GpuDevice {
 public:
  // Opens the render node for |device|, or any render node if |device| isn't
  // set. Returns nullptr on failure.
  static std::unique_ptr<GpuDevice> Create(std::optional<dev_t> device);

  ~GpuDevice();

  // The path of the render node, e.g. "/dev/dri/renderD128".
  const std::string& path() const { return path_; }

  gbm_device* gbm() const { return gbm_; }
  EGLDisplay display() const { return display_; }

  // True if the EGL implementation can import dmabufs.
  bool supports_dmabuf_import() const { return supports_dmabuf_import_; }

  // True if the EGL implementation can import dmabufs with explicit
  // modifiers.
  bool supports_dmabuf_modifiers() const { return supports_dmabuf_modifiers_; }

  // A plane of a dmabuf.
  struct DmabufPlane {
    int fd;
    uint32_t offset;
    uint32_t stride;
  };

  // The maximum number of planes a dmabuf can have.
  static constexpr size_t kMaxDmabufPlanes = 4;

  // Imports a dmabuf as an EGLImage, which must be destroyed with
  // DestroyImage. |modifier| is DRM_FORMAT_MOD_INVALID if the layout is
  // implied by the driver. Returns EGL_NO_IMAGE_KHR on failure. Must only be
  // called if supports_dmabuf_import() is true.
  EGLImageKHR ImportDmabuf(int width,
                           int height,
                           uint32_t format,
                           uint64_t modifier,
                           const DmabufPlane* planes,
                           size_t n_planes);

  // Destroys an image returned by ImportDmabuf.
  void DestroyImage(EGLImageKHR image);

  // Uses |image| as the storage of the texture bound to GL_TEXTURE_2D.
  void SetTextureImage(EGLImageKHR image);

 private:
  GpuDevice() = default;

  bool Initialize(std::optional<dev_t> device);

  void InitializeDmabufImport(const char* extensions);

  std::string path_;
  fml::UniqueFD drm_fd_;
  gbm_device* gbm_ = nullptr;
  EGLDisplay display_ = EGL_NO_DISPLAY;
  bool supports_dmabuf_import_ = false;
  bool supports_dmabuf_modifiers_ = false;
  PFNEGLCREATEIMAGEKHRPROC create_image_ = nullptr;
  PFNEGLDESTROYIMAGEKHRPROC destroy_image_ = nullptr;
  PFNGLEGLIMAGETARGETTEXTURE2DOESPROC image_target_texture_2d_ = nullptr;

  FML_DISALLOW_COPY_AND_ASSIGN(GpuDevice);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_GPU_DEVICE_H_
