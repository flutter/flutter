// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_HYBRID_FRAME_PACKET_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_HYBRID_FRAME_PACKET_H_

#include <cstddef>
#include <cstdint>
#include <memory>
#include <mutex>
#include <optional>
#include <utility>
#include <vector>

#include "flutter/display_list/geometry/dl_geometry_types.h"
#include "flutter/flow/embedded_views.h"
#include "flutter/flow/surface.h"
#include "flutter/fml/macros.h"
#include "flutter/shell/platform/android/jni/platform_view_android_jni.h"
#include "flutter/shell/platform/android/surface/android_native_window.h"
#include "flutter/shell/platform/android/surface/android_surface.h"

class GrDirectContext;

namespace flutter {

// Move-only RAII handle for an Image acquired in Java's HybridImageStore.
// Calling TakeId() transfers ownership to Java presentation; otherwise the
// destructor releases the image via JNI so superseded or aborted packets never
// leak ImageReader slots.
class AcquiredHybridImage final {
 public:
  AcquiredHybridImage() noexcept = default;
  AcquiredHybridImage(int64_t image_id,
                      std::shared_ptr<PlatformViewAndroidJNI> jni_facade)
      : image_id_(image_id), jni_facade_(std::move(jni_facade)) {}
  ~AcquiredHybridImage() { Reset(); }

  AcquiredHybridImage(const AcquiredHybridImage&) = delete;
  AcquiredHybridImage& operator=(const AcquiredHybridImage&) = delete;

  AcquiredHybridImage(AcquiredHybridImage&& other) noexcept
      : image_id_(std::exchange(other.image_id_, 0)),
        jni_facade_(std::move(other.jni_facade_)) {}

  AcquiredHybridImage& operator=(AcquiredHybridImage&& other) noexcept {
    if (this != &other) {
      Reset();
      image_id_ = std::exchange(other.image_id_, 0);
      jni_facade_ = std::move(other.jni_facade_);
    }
    return *this;
  }

  void Reset() noexcept;
  explicit operator bool() const noexcept { return image_id_ != 0; }
  int64_t TakeId() noexcept { return std::exchange(image_id_, 0); }

 private:
  int64_t image_id_ = 0;
  std::shared_ptr<PlatformViewAndroidJNI> jni_facade_;
};

struct OverlaySlicePacket {
  int surface_id = 0;
  DlIRect bounds;
  AcquiredHybridImage image;
};

struct PlatformViewPacketEntry {
  int64_t view_id = 0;
  DlIRect bounds;
  int32_t physical_width = 0;
  int32_t physical_height = 0;
  MutatorsStack mutators_stack;
  std::optional<OverlaySlicePacket> overlay;
};

// Immutable move-only packet produced on 1.raster and drained in one UI turn.
struct FramePacket {
  uint64_t hc_epoch = 0;
  size_t trace_flow_id = 0;
  bool is_exit_frame = false;
  bool remove_background_after_traversal = false;
  AcquiredHybridImage background_image;
  std::vector<PlatformViewPacketEntry> views;
};

// Single-slot latest-wins mailbox transferring FramePackets from 1.raster to
// the Android UI thread without blocking either thread. Callers destroy any
// returned superseded packet outside the lock.
class FramePacketMailbox final {
 public:
  struct PublishResult {
    std::unique_ptr<FramePacket> superseded_packet;
    bool accepted = false;
    bool schedule_drain = false;
  };

  FramePacketMailbox() = default;
  ~FramePacketMailbox();

  PublishResult Publish(std::unique_ptr<FramePacket> packet);
  std::unique_ptr<FramePacket> Take();
  std::unique_ptr<FramePacket> ResetAndTake();
  std::unique_ptr<FramePacket> CloseAndTake();
  bool IsClosed() const;

 private:
  mutable std::mutex mutex_;
  std::unique_ptr<FramePacket> pending_;
  bool drain_scheduled_ = false;
  bool closed_ = false;

  FML_DISALLOW_COPY_AND_ASSIGN(FramePacketMailbox);
};

// Raster-thread-owned ImageReader rendering target (background or overlay).
struct ImageLayer {
  static constexpr int kBackgroundLayerId = -1;

  ImageLayer(int id,
             int reader_id,
             DlISize size,
             intptr_t gr_context_key,
             std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
             fml::RefPtr<AndroidNativeWindow> window,
             std::unique_ptr<AndroidSurface> android_surface,
             std::unique_ptr<Surface> surface);
  ~ImageLayer();

  int id = kBackgroundLayerId;
  int reader_id = 0;
  DlISize size;
  intptr_t gr_context_key = 0;
  std::shared_ptr<PlatformViewAndroidJNI> jni_facade;
  fml::RefPtr<AndroidNativeWindow> window;
  std::unique_ptr<AndroidSurface> android_surface;
  std::unique_ptr<Surface> surface;

  FML_DISALLOW_COPY_AND_ASSIGN(ImageLayer);
};

// Raster-thread-only pool of ImageLayer targets (zero platform-thread waits).
class ImageLayerPool final {
 public:
  ImageLayerPool() = default;
  ~ImageLayerPool();

  ImageLayer* GetOrCreateBackgroundLayer(
      const DlISize& size,
      GrDirectContext* gr_context,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
      const std::shared_ptr<AndroidSurfaceFactory>& surface_factory,
      bool* out_destroyed_existing = nullptr);

  ImageLayer* GetOrCreateOverlayLayer(
      size_t overlay_index,
      const DlISize& size,
      GrDirectContext* gr_context,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
      const std::shared_ptr<AndroidSurfaceFactory>& surface_factory,
      bool* out_destroyed_existing = nullptr);

  bool TrimUnusedOverlays(size_t used_overlay_count);
  bool DestroyBackgroundLayer();
  bool DestroyAllLayers();

  size_t OverlayLayerCount() const noexcept { return overlay_layers_.size(); }
  bool HasBackgroundLayer() const noexcept {
    return background_layer_ != nullptr;
  }

 private:
  static std::unique_ptr<ImageLayer> CreateLayer(
      int id,
      const DlISize& size,
      GrDirectContext* gr_context,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
      const std::shared_ptr<AndroidSurfaceFactory>& surface_factory);

  static bool EnsureLayerMatches(
      std::unique_ptr<ImageLayer>& slot,
      int id,
      const DlISize& size,
      GrDirectContext* gr_context,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade,
      const std::shared_ptr<AndroidSurfaceFactory>& surface_factory,
      bool* out_destroyed_existing);

  std::unique_ptr<ImageLayer> background_layer_;
  std::vector<std::unique_ptr<ImageLayer>> overlay_layers_;

  FML_DISALLOW_COPY_AND_ASSIGN(ImageLayerPool);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_HYBRID_FRAME_PACKET_H_
