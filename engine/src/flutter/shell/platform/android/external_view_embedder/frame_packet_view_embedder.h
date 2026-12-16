// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_FRAME_PACKET_VIEW_EMBEDDER_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_FRAME_PACKET_VIEW_EMBEDDER_H_

#include <cstdint>
#include <functional>
#include <memory>
#include <optional>
#include <unordered_map>
#include <vector>

#include "flutter/common/task_runners.h"
#include "flutter/display_list/display_list.h"
#include "flutter/flow/embedded_views.h"
#include "flutter/fml/memory/weak_ptr.h"
#include "flutter/shell/platform/android/context/android_context.h"
#include "flutter/shell/platform/android/external_view_embedder/hybrid_frame_packet.h"
#include "flutter/shell/platform/android/jni/platform_view_android_jni.h"
#include "flutter/shell/platform/android/surface/android_surface.h"
#include "flutter/shell/platform/android/surface/deferred_root_surface.h"

namespace flutter {

// Hybrid Composition without thread merging. The raster thread renders each
// frame into ImageReader backed layers and hands the result to the platform
// thread as a Frame Packet, so neither thread waits for the other.
// `AndroidExternalViewEmbedder` is the implementation that merges the two
// threads instead.
class AndroidFramePacketViewEmbedder final : public ExternalViewEmbedder {
 public:
  using ScheduleFrameCallback = std::function<void()>;

  AndroidFramePacketViewEmbedder(
      const AndroidContext& android_context,
      std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
      std::shared_ptr<AndroidSurfaceFactory> surface_factory,
      const TaskRunners& task_runners,
      std::shared_ptr<HybridCompositionState> hc_state = nullptr,
      std::shared_ptr<DeferredRootSurfaceSlot> deferred_root_surface_slot =
          nullptr,
      ScheduleFrameCallback schedule_frame_callback = nullptr);

  ~AndroidFramePacketViewEmbedder() override;

  // |ExternalViewEmbedder|
  void PrerollCompositeEmbeddedView(
      int64_t view_id,
      std::unique_ptr<flutter::EmbeddedViewParams> params) override;
  DlCanvas* CompositeEmbeddedView(int64_t view_id) override;
  void SubmitFlutterView(
      int64_t flutter_view_id,
      GrDirectContext* context,
      const std::shared_ptr<impeller::AiksContext>& aiks_context,
      std::unique_ptr<SurfaceFrame> frame) override;
  DlCanvas* GetRootCanvas() override;
  void BeginFrame(GrDirectContext* context,
                  const fml::RefPtr<fml::RasterThreadMerger>&
                      raster_thread_merger) override;
  void PrepareFlutterView(DlISize frame_size,
                          double device_pixel_ratio) override;
  void CancelFrame() override;
  void EndFrame(bool should_resubmit_frame,
                const fml::RefPtr<fml::RasterThreadMerger>&
                    raster_thread_merger) override;

  // |ExternalViewEmbedder|
  // The root surface was destroyed. Releases the GPU layers and drops any
  // packet Java has not presented, but keeps the Hybrid Composition session:
  // Java goes on presenting the last frame, and the first frame on the next
  // root surface continues or exits the session like any other frame.
  void Teardown() override;

  // Ends the Hybrid Composition session and releases what `Teardown` releases.
  // For an engine restart, where every platform view is disposed.
  void EndHybridCompositionSession();

  DlRect GetViewRect(int64_t view_id) const;

 private:
  void ReleaseSurfaceResources(bool end_session);
  DeferredRootSurface* GetDeferredRootSurface() const;
  sk_sp<DisplayList> GetRootDisplayList(SurfaceFrame& frame) const;
  void RestoreRootRenderContextIfNeeded(bool destroyed_any_layer) const;
  void FlattenSlicesIntoCanvas(DlCanvas* canvas,
                               std::optional<DlIRect> clip_damage) const;
  void AbortFrameAndScheduleRetry();
  void DrainUnacquiredReaders(const std::vector<int>& reader_ids,
                              size_t start_index = 0) const;
  void PostScheduleFrame() const;
  void PublishPacket(std::unique_ptr<FramePacket> packet);
  static void DrainMailboxOnPlatformThread(
      const std::shared_ptr<FramePacketMailbox>& mailbox,
      const std::shared_ptr<HybridCompositionState>& hc_state,
      const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade);
  void Reset();
  bool FrameHasPlatformLayers() const;

  const AndroidContext& android_context_;
  const std::shared_ptr<PlatformViewAndroidJNI> jni_facade_;
  const std::shared_ptr<AndroidSurfaceFactory> surface_factory_;
  const TaskRunners task_runners_;
  const std::shared_ptr<HybridCompositionState> hc_state_;
  const std::shared_ptr<DeferredRootSurfaceSlot> deferred_root_surface_slot_;
  const ScheduleFrameCallback schedule_frame_callback_;
  const std::shared_ptr<FramePacketMailbox> mailbox_;
  ImageLayerPool image_layer_pool_;

  DlISize frame_size_;
  double device_pixel_ratio_ = 0.0;
  std::vector<int64_t> composition_order_;
  std::unordered_map<int64_t, std::unique_ptr<EmbedderViewSlice>> slices_;
  std::unordered_map<int64_t, EmbeddedViewParams> view_params_;
  uint64_t current_frame_hc_epoch_ = 0;
  bool frame_began_ = false;
  bool hc_background_synchronized_ = false;
  int consecutive_abort_retries_ = 0;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_FRAME_PACKET_VIEW_EMBEDDER_H_
