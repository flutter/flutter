// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_EXTERNAL_VIEW_EMBEDDER_WRAPPER_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_EXTERNAL_VIEW_EMBEDDER_WRAPPER_H_

#include <mutex>

#include "flutter/common/task_runners.h"
#include "flutter/flow/embedded_views.h"
#include "flutter/shell/platform/android/context/android_context.h"
#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder.h"
#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder_2.h"
#include "flutter/shell/platform/android/jni/platform_view_android_jni.h"
#include "flutter/shell/platform/android/surface/android_surface.h"

namespace flutter {

// Defers external view embedder selection (HCPP vs Classic HC) until the
// Impeller context setup finishes on the raster thread.
class AndroidExternalViewEmbedderWrapper final : public ExternalViewEmbedder {
 public:
  AndroidExternalViewEmbedderWrapper(
      bool meets_hcpp_criteria,
      const AndroidContext& android_context,
      std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
      std::shared_ptr<AndroidSurfaceFactory> surface_factory,
      const TaskRunners& task_runners,
      std::shared_ptr<HybridCompositionState> hc_state = nullptr,
      std::shared_ptr<DeferredRootSurfaceSlot> deferred_root_surface_slot =
          nullptr,
      AndroidExternalViewEmbedder::ScheduleFrameCallback
          schedule_frame_callback = nullptr);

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
  PostPrerollResult PostPrerollAction(
      const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger)
      override;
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
  bool SupportsDynamicThreadMerging() override;
  bool SupportsPartialRepaint() const override;
  bool DidLastSubmitSucceed() const override;
  void Teardown() override;

  void TeardownClassicHybridComposition();

 private:
  bool IsUsingHcppLocked() const;
  void EnsureInitialized();

  const bool meets_hcpp_criteria_;
  const AndroidContext& android_context_;
  const TaskRunners& task_runners_;
  std::shared_ptr<PlatformViewAndroidJNI> jni_facade_;
  std::shared_ptr<AndroidSurfaceFactory> surface_factory_;
  std::shared_ptr<HybridCompositionState> hc_state_;
  std::shared_ptr<DeferredRootSurfaceSlot> deferred_root_surface_slot_;
  AndroidExternalViewEmbedder::ScheduleFrameCallback schedule_frame_callback_;
  mutable std::mutex init_mutex_;
  std::unique_ptr<AndroidExternalViewEmbedder> non_hcpp_view_embedder_;
  std::unique_ptr<AndroidExternalViewEmbedder2> hcpp_view_embedder_;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_EXTERNAL_VIEW_EMBEDDER_EXTERNAL_VIEW_EMBEDDER_WRAPPER_H_
