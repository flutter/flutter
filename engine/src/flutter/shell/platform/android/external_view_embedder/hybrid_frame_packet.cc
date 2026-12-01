// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/hybrid_frame_packet.h"

#include "flutter/fml/logging.h"

namespace flutter {

void AcquiredHybridImage::Reset() noexcept {
  const int64_t id = std::exchange(image_id_, 0);
  if (id != 0 && jni_facade_) {
    jni_facade_->ReleaseHybridImage(id);
  }
  jni_facade_.reset();
}

FramePacketMailbox::~FramePacketMailbox() {
  std::unique_ptr<FramePacket> leftover = CloseAndTake();
  leftover.reset();
}

FramePacketMailbox::PublishResult FramePacketMailbox::Publish(
    std::unique_ptr<FramePacket> packet) {
  PublishResult result;
  if (!packet) {
    return result;
  }
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (closed_) {
      result.superseded_packet = std::move(packet);
      return result;
    }
    result.superseded_packet = std::exchange(pending_, std::move(packet));
    result.accepted = true;
    if (!drain_scheduled_) {
      drain_scheduled_ = true;
      result.schedule_drain = true;
    }
  }
  return result;
}

std::unique_ptr<FramePacket> FramePacketMailbox::Take() {
  std::lock_guard<std::mutex> lock(mutex_);
  drain_scheduled_ = false;
  return std::move(pending_);
}

std::unique_ptr<FramePacket> FramePacketMailbox::ResetAndTake() {
  std::lock_guard<std::mutex> lock(mutex_);
  drain_scheduled_ = false;
  return std::move(pending_);
}

std::unique_ptr<FramePacket> FramePacketMailbox::CloseAndTake() {
  std::lock_guard<std::mutex> lock(mutex_);
  closed_ = true;
  drain_scheduled_ = false;
  return std::move(pending_);
}

bool FramePacketMailbox::IsClosed() const {
  std::lock_guard<std::mutex> lock(mutex_);
  return closed_;
}

ImageLayer::ImageLayer(int id,
                       int reader_id,
                       DlISize size,
                       intptr_t gr_context_key,
                       std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
                       fml::RefPtr<AndroidNativeWindow> window,
                       std::unique_ptr<AndroidSurface> android_surface,
                       std::unique_ptr<Surface> surface)
    : id(id),
      reader_id(reader_id),
      size(size),
      gr_context_key(gr_context_key),
      jni_facade(std::move(jni_facade)),
      window(std::move(window)),
      android_surface(std::move(android_surface)),
      surface(std::move(surface)) {}

ImageLayer::~ImageLayer() {
  // Unbind any active EGLSurface on 1.raster before destroying the GPU surface
  // so EGL disconnects its BufferQueueProducer immediately (EGL 1.4 §3.5.5)
  // rather than deferring disconnect past ImageReader.close().
  if (surface) {
    surface->ClearRenderContext();
  }
  surface.reset();
  android_surface.reset();
  window = nullptr;
  if (jni_facade && reader_id > 0) {
    jni_facade->RetireHybridSurface(reader_id);
  }
}

ImageLayerPool::~ImageLayerPool() {
  DestroyAllLayers();
}

std::unique_ptr<ImageLayer> ImageLayerPool::CreateLayer(
    int id,
    const DlISize& size,
    GrDirectContext* gr_context,
    const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
    const std::shared_ptr<AndroidSurfaceFactory>& surface_factory) {
  if (size.width <= 0 || size.height <= 0 || !jni_facade || !surface_factory) {
    return nullptr;
  }

  std::unique_ptr<AndroidSurface> android_surface =
      surface_factory->CreateSurface();
  if (!android_surface || !android_surface->IsValid()) {
    FML_LOG(ERROR) << "ImageLayerPool could not create AndroidSurface for id "
                   << id << ".";
    return nullptr;
  }

  std::unique_ptr<PlatformViewAndroidJNI::OverlayMetadata> metadata =
      jni_facade->CreateHybridSurface(size.width, size.height);
  if (!metadata || metadata->id <= 0) {
    FML_LOG(ERROR) << "ImageLayerPool could not create HybridSurface for id "
                   << id << ".";
    return nullptr;
  }
  const int reader_id = metadata->id;
  if (!metadata->window) {
    jni_facade->RetireHybridSurface(reader_id);
    return nullptr;
  }

  android_surface->SetupImpellerSurface();
  if (!android_surface->SetNativeWindow(metadata->window, jni_facade)) {
    android_surface.reset();
    jni_facade->RetireHybridSurface(reader_id);
    return nullptr;
  }

  std::unique_ptr<Surface> gpu_surface =
      android_surface->CreateGPUSurface(gr_context);
  if (!gpu_surface || !gpu_surface->IsValid()) {
    gpu_surface.reset();
    android_surface.reset();
    jni_facade->RetireHybridSurface(reader_id);
    return nullptr;
  }

  return std::make_unique<ImageLayer>(
      id, reader_id, size, reinterpret_cast<intptr_t>(gr_context), jni_facade,
      std::move(metadata->window), std::move(android_surface),
      std::move(gpu_surface));
}

bool ImageLayerPool::EnsureLayerMatches(
    std::unique_ptr<ImageLayer>& slot,
    int id,
    const DlISize& size,
    GrDirectContext* gr_context,
    const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
    const std::shared_ptr<AndroidSurfaceFactory>& surface_factory,
    bool* out_destroyed_existing) {
  bool destroyed = false;
  if (size.width <= 0 || size.height <= 0) {
    if (slot) {
      slot.reset();
      destroyed = true;
    }
    if (out_destroyed_existing != nullptr) {
      *out_destroyed_existing = destroyed;
    }
    return false;
  }

  if (slot && slot->size != size) {
    slot.reset();
    destroyed = true;
  }

  const intptr_t gr_context_key = reinterpret_cast<intptr_t>(gr_context);
  if (slot && slot->gr_context_key != gr_context_key) {
    std::unique_ptr<Surface> replacement =
        slot->android_surface->CreateGPUSurface(gr_context);
    if (!replacement || !replacement->IsValid()) {
      slot.reset();
      destroyed = true;
      if (out_destroyed_existing != nullptr) {
        *out_destroyed_existing = destroyed;
      }
      return false;
    }
    slot->surface = std::move(replacement);
    slot->gr_context_key = gr_context_key;
    destroyed = true;
  }

  if (!slot) {
    slot = CreateLayer(id, size, gr_context, jni_facade, surface_factory);
  }
  if (out_destroyed_existing != nullptr) {
    *out_destroyed_existing = destroyed;
  }
  return slot != nullptr;
}

ImageLayer* ImageLayerPool::GetOrCreateBackgroundLayer(
    const DlISize& size,
    GrDirectContext* gr_context,
    const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
    const std::shared_ptr<AndroidSurfaceFactory>& surface_factory,
    bool* out_destroyed_existing) {
  if (!EnsureLayerMatches(background_layer_, ImageLayer::kBackgroundLayerId,
                          size, gr_context, jni_facade, surface_factory,
                          out_destroyed_existing)) {
    return nullptr;
  }
  return background_layer_.get();
}

ImageLayer* ImageLayerPool::GetOrCreateOverlayLayer(
    size_t overlay_index,
    const DlISize& size,
    GrDirectContext* gr_context,
    const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
    const std::shared_ptr<AndroidSurfaceFactory>& surface_factory,
    bool* out_destroyed_existing) {
  if (size.width <= 0 || size.height <= 0) {
    if (out_destroyed_existing != nullptr) {
      *out_destroyed_existing = false;
    }
    return nullptr;
  }
  if (overlay_index >= overlay_layers_.size()) {
    overlay_layers_.resize(overlay_index + 1);
  }
  if (!EnsureLayerMatches(
          overlay_layers_[overlay_index], static_cast<int>(overlay_index), size,
          gr_context, jni_facade, surface_factory, out_destroyed_existing)) {
    return nullptr;
  }
  return overlay_layers_[overlay_index].get();
}

bool ImageLayerPool::TrimUnusedOverlays(size_t used_overlay_count) {
  if (overlay_layers_.size() <= used_overlay_count) {
    return false;
  }
  bool destroyed = false;
  for (size_t i = used_overlay_count; i < overlay_layers_.size(); ++i) {
    if (overlay_layers_[i] != nullptr) {
      overlay_layers_[i].reset();
      destroyed = true;
    }
  }
  overlay_layers_.resize(used_overlay_count);
  return destroyed;
}

bool ImageLayerPool::DestroyBackgroundLayer() {
  if (!background_layer_) {
    return false;
  }
  background_layer_.reset();
  return true;
}

bool ImageLayerPool::DestroyAllLayers() {
  bool destroyed = DestroyBackgroundLayer();
  for (std::unique_ptr<ImageLayer>& layer : overlay_layers_) {
    if (layer != nullptr) {
      layer.reset();
      destroyed = true;
    }
  }
  overlay_layers_.clear();
  return destroyed;
}

}  // namespace flutter
