// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/surface_pool.h"

#include <utility>

#include "flutter/fml/logging.h"

namespace flutter {

OverlayLayer::OverlayLayer(int id,
                           std::unique_ptr<AndroidSurface> android_surface,
                           std::unique_ptr<Surface> surface)
    : id(id),
      android_surface(std::move(android_surface)),
      surface(std::move(surface)) {}

OverlayLayer::~OverlayLayer() = default;

std::shared_ptr<OverlayLayer> SurfacePool::GetLayer(
    GrDirectContext* gr_context,
    const AndroidContext& android_context,
    const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
    const std::shared_ptr<AndroidSurfaceFactory>& surface_factory) {
  std::lock_guard lock(mutex_);
  if (requested_frame_size_ != current_frame_size_) {
    // Persistent HCPP overlay surface: resize swapchain in place.
    for (const std::shared_ptr<OverlayLayer>& layer : layers_) {
      layer->android_surface->OnScreenSurfaceResize(requested_frame_size_);
    }
  }
  intptr_t gr_context_key = reinterpret_cast<intptr_t>(gr_context);
  if (available_layer_index_ >= layers_.size()) {
    std::unique_ptr<AndroidSurface> android_surface =
        surface_factory->CreateSurface();
    FML_CHECK(android_surface && android_surface->IsValid())
        << "Could not create an OpenGL, Vulkan or Software surface to set up "
           "rendering.";

    std::unique_ptr<PlatformViewAndroidJNI::OverlayMetadata> java_metadata =
        jni_facade->createOverlaySurface2(requested_frame_size_.width,
                                          requested_frame_size_.height);

    if (!java_metadata) {
      FML_LOG(WARNING)
          << "Could not create overlay surface: JNI returned null metadata.";
      return nullptr;
    }
    if (java_metadata->window) {
      has_java_overlay_ = true;
    }
    if (!java_metadata->window || (!java_metadata->window->IsValid() &&
                                   !java_metadata->window->IsFakeWindow())) {
      FML_LOG(WARNING)
          << "Could not create overlay surface: invalid native window.";
      return nullptr;
    }
    if (!android_surface->SetNativeWindow(java_metadata->window, jni_facade)) {
      FML_LOG(WARNING) << "Could not set native window on overlay surface.";
      return nullptr;
    }
    android_surface->SetupImpellerSurface();

    std::unique_ptr<Surface> surface =
        android_surface->CreateGPUSurface(gr_context);
    if (!surface) {
      FML_LOG(WARNING) << "Could not create GPU surface for overlay.";
      return nullptr;
    }
    // Run any fallback resize only after CreateGPUSurface() returns non-null
    // so AndroidSurfaceDynamicImpeller has initialized its inner surface and
    // swapchain.
    if (!requested_frame_size_.IsEmpty() &&
        java_metadata->window->GetSize() != requested_frame_size_) {
      android_surface->OnScreenSurfaceResize(requested_frame_size_);
    }

    auto layer = std::make_shared<OverlayLayer>(
        java_metadata->id, std::move(android_surface), std::move(surface));
    layer->gr_context_key = gr_context_key;
    layers_.push_back(layer);
  }

  std::shared_ptr<OverlayLayer> layer = layers_[available_layer_index_];
  if (gr_context_key != layer->gr_context_key) {
    layer->gr_context_key = gr_context_key;
    layer->surface = layer->android_surface->CreateGPUSurface(gr_context);
  }
  available_layer_index_++;
  current_frame_size_ = requested_frame_size_;
  return layer;
}

void SurfacePool::RecycleLayers() {
  std::lock_guard lock(mutex_);
  available_layer_index_ = 0;
}

bool SurfacePool::HasLayers() {
  std::lock_guard lock(mutex_);
  return !layers_.empty();
}

bool SurfacePool::HasJavaOverlay() {
  std::lock_guard lock(mutex_);
  return has_java_overlay_;
}

void SurfacePool::DestroyLayers(
    const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade) {
  std::lock_guard lock(mutex_);
  if (layers_.empty() && !has_java_overlay_) {
    return;
  }
  has_java_overlay_ = false;
  jni_facade->destroyOverlaySurface2();
  layers_.clear();
  available_layer_index_ = 0;
}
std::vector<std::shared_ptr<OverlayLayer>> SurfacePool::GetUnusedLayers() {
  std::lock_guard lock(mutex_);
  std::vector<std::shared_ptr<OverlayLayer>> results;
  for (size_t i = available_layer_index_; i < layers_.size(); i++) {
    results.push_back(layers_[i]);
  }
  return results;
}

void SurfacePool::SetFrameSize(DlISize frame_size) {
  std::lock_guard lock(mutex_);
  requested_frame_size_ = frame_size;
}

void SurfacePool::ResetLayers() {
  std::lock_guard lock(mutex_);
  available_layer_index_ = 0;
}

void SurfacePool::TrimLayers() {
  std::lock_guard lock(mutex_);
  layers_.erase(layers_.begin() + available_layer_index_, layers_.end());
  available_layer_index_ = 0;
}

}  // namespace flutter
