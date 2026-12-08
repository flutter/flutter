// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/wayland/dmabuf_buffer.h"

#include <drm_fourcc.h>

#include <algorithm>

#include "flutter/fml/logging.h"

namespace flutter {

namespace {

struct CreateResult {
  bool done = false;
  wl_buffer* buffer = nullptr;
};

void ParamsCreated(void* data,
                   zwp_linux_buffer_params_v1* params,
                   wl_buffer* buffer) {
  auto* result = static_cast<CreateResult*>(data);
  result->done = true;
  result->buffer = buffer;
}

void ParamsFailed(void* data, zwp_linux_buffer_params_v1* params) {
  static_cast<CreateResult*>(data)->done = true;
}

const zwp_linux_buffer_params_v1_listener kParamsListener = {
    .created = ParamsCreated,
    .failed = ParamsFailed,
};

}  // namespace

const uint32_t DmabufBuffer::kFormat = DRM_FORMAT_ARGB8888;

std::unique_ptr<DmabufBuffer> DmabufBuffer::Create(
    GpuDevice* gpu,
    EGLManager* egl,
    wl_display* display,
    wl_event_queue* queue,
    zwp_linux_dmabuf_v1* dmabuf,
    const std::vector<uint64_t>& modifiers,
    int width,
    int height,
    bool depth_stencil) {
  std::unique_ptr<DmabufBuffer> buffer(
      new DmabufBuffer(gpu, egl, width, height));
  if (!buffer->Initialize(display, queue, dmabuf, modifiers, depth_stencil)) {
    return nullptr;
  }
  return buffer;
}

DmabufBuffer::DmabufBuffer(GpuDevice* gpu,
                           EGLManager* egl,
                           int width,
                           int height)
    : RenderBuffer(egl, width, height), gpu_(gpu) {}

DmabufBuffer::~DmabufBuffer() {
  if (texture_ != 0 && egl()->IsRenderContextCurrent()) {
    glDeleteTextures(1, &texture_);
  }
  if (image_ != EGL_NO_IMAGE_KHR) {
    gpu_->DestroyImage(image_);
  }
  if (bo_ != nullptr) {
    gbm_bo_destroy(bo_);
  }
}

bool DmabufBuffer::Allocate(const std::vector<uint64_t>& modifiers) {
  // Use explicit modifiers if EGL can import them, as this allows the driver
  // to pick an optimal (e.g. compressed or tiled) layout that the compositor
  // can still read.
  std::vector<uint64_t> explicit_modifiers;
  bool allow_implicit = false;
  for (uint64_t modifier : modifiers) {
    if (modifier == DRM_FORMAT_MOD_INVALID) {
      allow_implicit = true;
    } else if (gpu_->supports_dmabuf_modifiers()) {
      explicit_modifiers.push_back(modifier);
    }
  }

  modifier_ = DRM_FORMAT_MOD_INVALID;
  if (!explicit_modifiers.empty()) {
    bo_ = gbm_bo_create_with_modifiers(gpu_->gbm(), width(), height(), kFormat,
                                       explicit_modifiers.data(),
                                       explicit_modifiers.size());
    if (bo_ != nullptr) {
      modifier_ = gbm_bo_get_modifier(bo_);
    }
  }

  // Otherwise the driver chooses the layout implicitly, which is only done if
  // the compositor accepts DRM_FORMAT_MOD_INVALID, as using an unsupported
  // modifier is a protocol error.
  if (bo_ == nullptr && allow_implicit) {
    bo_ = gbm_bo_create(gpu_->gbm(), width(), height(), kFormat,
                        GBM_BO_USE_RENDERING);
  }

  if (bo_ == nullptr) {
    FML_LOG(ERROR) << "Failed to allocate " << width() << "x" << height()
                   << " buffer";
    return false;
  }
  return true;
}

bool DmabufBuffer::Initialize(wl_display* display,
                              wl_event_queue* queue,
                              zwp_linux_dmabuf_v1* dmabuf,
                              const std::vector<uint64_t>& modifiers,
                              bool depth_stencil) {
  if (!Allocate(modifiers)) {
    return false;
  }

  int n_planes = gbm_bo_get_plane_count(bo_);
  if (n_planes < 1 ||
      n_planes > static_cast<int>(GpuDevice::kMaxDmabufPlanes)) {
    FML_LOG(ERROR) << "Unsupported buffer plane count " << n_planes;
    return false;
  }

  // All planes of a GBM buffer are in the same dmabuf.
  fd_.reset(gbm_bo_get_fd(bo_));
  if (!fd_.is_valid()) {
    FML_LOG(ERROR) << "Failed to export buffer";
    return false;
  }

  GpuDevice::DmabufPlane planes[GpuDevice::kMaxDmabufPlanes];
  for (int i = 0; i < n_planes; i++) {
    planes[i] = {fd_.get(), gbm_bo_get_offset(bo_, i),
                 gbm_bo_get_stride_for_plane(bo_, i)};
  }

  image_ = gpu_->ImportDmabuf(width(), height(), kFormat, modifier_, planes,
                              n_planes);
  if (image_ == EGL_NO_IMAGE_KHR) {
    FML_LOG(ERROR) << "Failed to import buffer into EGL: 0x" << std::hex
                   << eglGetError();
    return false;
  }

  glGenTextures(1, &texture_);
  glBindTexture(GL_TEXTURE_2D, texture_);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MIN_FILTER, GL_NEAREST);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_MAG_FILTER, GL_NEAREST);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_S, GL_CLAMP_TO_EDGE);
  glTexParameteri(GL_TEXTURE_2D, GL_TEXTURE_WRAP_T, GL_CLAMP_TO_EDGE);
  gpu_->SetTextureImage(image_);
  glBindTexture(GL_TEXTURE_2D, 0);

  if (!CreateFramebuffer(GL_TEXTURE_2D, texture_, depth_stencil)) {
    return false;
  }

  ZwpLinuxBufferParamsV1 params(zwp_linux_dmabuf_v1_create_params(dmabuf));
  for (int i = 0; i < n_planes; i++) {
    zwp_linux_buffer_params_v1_add(params.get(), planes[i].fd, i,
                                   planes[i].offset, planes[i].stride,
                                   modifier_ >> 32, modifier_ & 0xffffffff);
  }
  CreateResult result;
  zwp_linux_buffer_params_v1_add_listener(params.get(), &kParamsListener,
                                          &result);
  zwp_linux_buffer_params_v1_create(params.get(), width(), height(), kFormat,
                                    0);
  while (!result.done) {
    if (wl_display_roundtrip_queue(display, queue) < 0) {
      FML_LOG(ERROR) << "Failed to share buffer with the compositor";
      return false;
    }
  }
  if (result.buffer == nullptr) {
    FML_LOG(ERROR) << "Wayland compositor could not import buffer";
    return false;
  }
  SetBuffer(WlBuffer(result.buffer));

  return true;
}

}  // namespace flutter
