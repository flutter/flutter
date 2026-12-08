// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/gpu_device.h"

#include <drm_fourcc.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <xf86drm.h>

#include <algorithm>
#include <cerrno>
#include <cstring>
#include <string>
#include <vector>

#include "flutter/fml/logging.h"

namespace flutter {

namespace {

constexpr int kMaxDevices = 64;

bool HasExtension(const char* extensions, const char* name) {
  if (extensions == nullptr) {
    return false;
  }
  size_t name_length = strlen(name);
  const char* start = extensions;
  while (true) {
    const char* match = strstr(start, name);
    if (match == nullptr) {
      return false;
    }
    char end = match[name_length];
    if ((match == extensions || match[-1] == ' ') &&
        (end == ' ' || end == '\0')) {
      return true;
    }
    start = match + name_length;
  }
}

bool NodeMatchesDevice(const char* path, dev_t device) {
  struct stat info;
  return stat(path, &info) == 0 && info.st_rdev == device;
}

// Returns the path to the render node for |device|, or the first render node
// if |device| isn't set or can't be found. Returns an empty string if there is
// no render node.
std::string FindRenderNode(std::optional<dev_t> device) {
  drmDevicePtr devices[kMaxDevices];
  int n_devices = drmGetDevices2(0, devices, kMaxDevices);
  if (n_devices < 0) {
    return "";
  }
  // libdrm before 2.4.105 returns the total number of devices, which may be
  // more than were stored.
  n_devices = std::min(n_devices, kMaxDevices);

  std::string first_render_node;
  std::string matching_render_node;
  for (int i = 0; i < n_devices; i++) {
    drmDevicePtr d = devices[i];
    if ((d->available_nodes & (1 << DRM_NODE_RENDER)) == 0) {
      continue;
    }
    const char* render_node = d->nodes[DRM_NODE_RENDER];
    if (first_render_node.empty()) {
      first_render_node = render_node;
    }
    if (!device.has_value() || !matching_render_node.empty()) {
      continue;
    }
    // The display server may report either the primary or render node.
    for (int type : {DRM_NODE_PRIMARY, DRM_NODE_RENDER}) {
      if ((d->available_nodes & (1 << type)) != 0 &&
          NodeMatchesDevice(d->nodes[type], *device)) {
        matching_render_node = render_node;
        break;
      }
    }
  }
  drmFreeDevices(devices, n_devices);

  if (!matching_render_node.empty()) {
    return matching_render_node;
  }
  if (device.has_value()) {
    FML_LOG(WARNING) << "Unable to find render node for the display server's "
                        "device, using "
                     << first_render_node;
  }
  return first_render_node;
}

struct PlaneAttributes {
  EGLint fd;
  EGLint offset;
  EGLint pitch;
  EGLint modifier_lo;
  EGLint modifier_hi;
};

constexpr PlaneAttributes kPlaneAttributes[GpuDevice::kMaxDmabufPlanes] = {
    {EGL_DMA_BUF_PLANE0_FD_EXT, EGL_DMA_BUF_PLANE0_OFFSET_EXT,
     EGL_DMA_BUF_PLANE0_PITCH_EXT, EGL_DMA_BUF_PLANE0_MODIFIER_LO_EXT,
     EGL_DMA_BUF_PLANE0_MODIFIER_HI_EXT},
    {EGL_DMA_BUF_PLANE1_FD_EXT, EGL_DMA_BUF_PLANE1_OFFSET_EXT,
     EGL_DMA_BUF_PLANE1_PITCH_EXT, EGL_DMA_BUF_PLANE1_MODIFIER_LO_EXT,
     EGL_DMA_BUF_PLANE1_MODIFIER_HI_EXT},
    {EGL_DMA_BUF_PLANE2_FD_EXT, EGL_DMA_BUF_PLANE2_OFFSET_EXT,
     EGL_DMA_BUF_PLANE2_PITCH_EXT, EGL_DMA_BUF_PLANE2_MODIFIER_LO_EXT,
     EGL_DMA_BUF_PLANE2_MODIFIER_HI_EXT},
    {EGL_DMA_BUF_PLANE3_FD_EXT, EGL_DMA_BUF_PLANE3_OFFSET_EXT,
     EGL_DMA_BUF_PLANE3_PITCH_EXT, EGL_DMA_BUF_PLANE3_MODIFIER_LO_EXT,
     EGL_DMA_BUF_PLANE3_MODIFIER_HI_EXT},
};

}  // namespace

std::unique_ptr<GpuDevice> GpuDevice::Create(std::optional<dev_t> device) {
  std::unique_ptr<GpuDevice> gpu(new GpuDevice());
  if (!gpu->Initialize(device)) {
    return nullptr;
  }
  return gpu;
}

GpuDevice::~GpuDevice() {
  if (display_ != EGL_NO_DISPLAY) {
    eglTerminate(display_);
  }
  if (gbm_ != nullptr) {
    gbm_device_destroy(gbm_);
  }
}

bool GpuDevice::Initialize(std::optional<dev_t> device) {
  std::string path = FindRenderNode(device);
  if (path.empty()) {
    FML_LOG(ERROR) << "No GPU render node available";
    return false;
  }
  drm_fd_.reset(open(path.c_str(), O_RDWR | O_CLOEXEC));
  if (!drm_fd_.is_valid()) {
    FML_LOG(ERROR) << "Failed to open " << path << ": " << strerror(errno);
    return false;
  }

  gbm_ = gbm_create_device(drm_fd_.get());
  if (gbm_ == nullptr) {
    FML_LOG(ERROR) << "Failed to create GBM device for " << path;
    return false;
  }

  display_ = eglGetPlatformDisplay(EGL_PLATFORM_GBM_KHR, gbm_, nullptr);
  if (display_ == EGL_NO_DISPLAY) {
    FML_LOG(ERROR) << "Failed to get EGL display for " << path;
    return false;
  }
  if (!eglInitialize(display_, nullptr, nullptr)) {
    FML_LOG(ERROR) << "Failed to initialize EGL";
    display_ = EGL_NO_DISPLAY;
    return false;
  }

  // Contexts are made current without surfaces or configs, as Flutter
  // renders into framebuffers.
  const char* extensions = eglQueryString(display_, EGL_EXTENSIONS);
  for (const char* required :
       {"EGL_KHR_surfaceless_context", "EGL_KHR_no_config_context"}) {
    if (!HasExtension(extensions, required)) {
      FML_LOG(ERROR) << "EGL implementation does not support " << required;
      return false;
    }
  }

  InitializeDmabufImport(extensions);

  FML_DLOG(INFO) << "Rendering with " << path;
  return true;
}

void GpuDevice::InitializeDmabufImport(const char* extensions) {
  if (!HasExtension(extensions, "EGL_EXT_image_dma_buf_import")) {
    return;
  }
  create_image_ = reinterpret_cast<PFNEGLCREATEIMAGEKHRPROC>(
      eglGetProcAddress("eglCreateImageKHR"));
  destroy_image_ = reinterpret_cast<PFNEGLDESTROYIMAGEKHRPROC>(
      eglGetProcAddress("eglDestroyImageKHR"));
  image_target_texture_2d_ =
      reinterpret_cast<PFNGLEGLIMAGETARGETTEXTURE2DOESPROC>(
          eglGetProcAddress("glEGLImageTargetTexture2DOES"));
  supports_dmabuf_import_ = create_image_ != nullptr &&
                            destroy_image_ != nullptr &&
                            image_target_texture_2d_ != nullptr;
  supports_dmabuf_modifiers_ =
      supports_dmabuf_import_ &&
      HasExtension(extensions, "EGL_EXT_image_dma_buf_import_modifiers");
}

EGLImageKHR GpuDevice::ImportDmabuf(int width,
                                    int height,
                                    uint32_t format,
                                    uint64_t modifier,
                                    const DmabufPlane* planes,
                                    size_t n_planes) {
  if (n_planes < 1 || n_planes > kMaxDmabufPlanes) {
    return EGL_NO_IMAGE_KHR;
  }
  // Without the modifiers extension only the implied layout can be used, of
  // which linear is the only one that is known.
  bool has_modifier = modifier != DRM_FORMAT_MOD_INVALID;
  if (has_modifier && !supports_dmabuf_modifiers_) {
    if (modifier != DRM_FORMAT_MOD_LINEAR) {
      return EGL_NO_IMAGE_KHR;
    }
    has_modifier = false;
  }

  std::vector<EGLint> attributes = {EGL_WIDTH,
                                    width,
                                    EGL_HEIGHT,
                                    height,
                                    EGL_LINUX_DRM_FOURCC_EXT,
                                    static_cast<EGLint>(format)};
  for (size_t i = 0; i < n_planes; i++) {
    const PlaneAttributes& plane = kPlaneAttributes[i];
    attributes.insert(attributes.end(),
                      {plane.fd, planes[i].fd, plane.offset,
                       static_cast<EGLint>(planes[i].offset), plane.pitch,
                       static_cast<EGLint>(planes[i].stride)});
    if (has_modifier) {
      attributes.insert(
          attributes.end(),
          {plane.modifier_lo, static_cast<EGLint>(modifier & 0xffffffff),
           plane.modifier_hi, static_cast<EGLint>(modifier >> 32)});
    }
  }
  attributes.push_back(EGL_NONE);

  return create_image_(display_, EGL_NO_CONTEXT, EGL_LINUX_DMA_BUF_EXT, nullptr,
                       attributes.data());
}

void GpuDevice::DestroyImage(EGLImageKHR image) {
  destroy_image_(display_, image);
}

void GpuDevice::SetTextureImage(EGLImageKHR image) {
  image_target_texture_2d_(GL_TEXTURE_2D, image);
}

}  // namespace flutter
