// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_DMABUF_BUFFER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_DMABUF_BUFFER_H_

#include <gbm.h>

#include <cstdint>
#include <memory>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/fml/unique_fd.h"
#include "flutter/shell/platform/linux_next/gpu_device.h"
#include "flutter/shell/platform/linux_next/render_buffer.h"

#include "flutter/shell/platform/linux_next/third_party/wayland_protocols/wayland-client-protocol.h"

// Uses the core protocol, so is included after it.
#include "flutter/shell/platform/linux_next/third_party/wayland_protocols/linux-dmabuf-v1-client-protocol.h"

namespace flutter {

// A buffer shared with the compositor as a dmabuf.
class DmabufBuffer : public RenderBuffer {
 public:
  // Allocates a buffer of the given size in pixels.
  //
  // |modifiers| are the layouts the compositor supports for kFormat.
  //
  // The wl_buffer is created using |dmabuf|, which must be on |queue|. Blocks
  // until the compositor has imported the buffer, returning nullptr if it
  // can't.
  //
  // If |depth_stencil| is true a depth/stencil attachment is added to the
  // framebuffer.
  //
  // |gpu| must be the device |egl| renders on, and outlive the buffer.
  //
  // Must be called with the render context current.
  static std::unique_ptr<DmabufBuffer> Create(
      GpuDevice* gpu,
      EGLManager* egl,
      wl_display* display,
      wl_event_queue* queue,
      zwp_linux_dmabuf_v1* dmabuf,
      const std::vector<uint64_t>& modifiers,
      int width,
      int height,
      bool depth_stencil);

  ~DmabufBuffer() override;

  // |RenderBuffer|
  bool PrepareToPresent() override { return true; }

  // The DRM format all buffers use.
  static const uint32_t kFormat;

 private:
  DmabufBuffer(GpuDevice* gpu, EGLManager* egl, int width, int height);

  bool Initialize(wl_display* display,
                  wl_event_queue* queue,
                  zwp_linux_dmabuf_v1* dmabuf,
                  const std::vector<uint64_t>& modifiers,
                  bool depth_stencil);

  // Allocates |bo_| with one of |modifiers|.
  bool Allocate(const std::vector<uint64_t>& modifiers);

  GpuDevice* gpu_;
  gbm_bo* bo_ = nullptr;
  fml::UniqueFD fd_;

  // DRM_FORMAT_MOD_INVALID if the driver chose the layout implicitly.
  uint64_t modifier_ = 0;

  EGLImageKHR image_ = EGL_NO_IMAGE_KHR;
  GLuint texture_ = 0;

  FML_DISALLOW_COPY_AND_ASSIGN(DmabufBuffer);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_WAYLAND_DMABUF_BUFFER_H_
