// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder_wrapper.h"

#include <utility>

#include "flutter/impeller/renderer/backend/vulkan/context_vk.h"
#include "flutter/shell/platform/android/android_rendering_selector.h"

namespace flutter {

AndroidExternalViewEmbedderWrapper::AndroidExternalViewEmbedderWrapper(
    bool meets_hcpp_criteria,
    const AndroidContext& android_context,
    std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
    std::shared_ptr<AndroidSurfaceFactory> surface_factory,
    const TaskRunners& task_runners)
    : ExternalViewEmbedder(),
      meets_hcpp_criteria_(meets_hcpp_criteria),
      android_context_(android_context),
      task_runners_(task_runners),
      jni_facade_(std::move(jni_facade)),
      surface_factory_(std::move(surface_factory)) {}

bool AndroidExternalViewEmbedderWrapper::IsUsingHcppLocked() const {
  if (hcpp_view_embedder_) {
    return true;
  }
  if (non_hcpp_view_embedder_) {
    return false;
  }
  if (!meets_hcpp_criteria_ ||
      android_context_.RenderingApi() != AndroidRenderingAPI::kImpellerVulkan) {
    return false;
  }
  const std::shared_ptr<impeller::Context> impeller_context =
      android_context_.GetImpellerContext();
  return impeller_context != nullptr &&
         impeller::ContextVK::Cast(*impeller_context)
             .GetShouldEnableSurfaceControlSwapchain();
}

ExternalViewEmbedder& AndroidExternalViewEmbedderWrapper::GetEmbedder() {
  std::lock_guard<std::mutex> lock(init_mutex_);
  if (!non_hcpp_view_embedder_ && !hcpp_view_embedder_) {
    if (IsUsingHcppLocked()) {
      hcpp_view_embedder_ = std::make_unique<AndroidExternalViewEmbedder2>(
          android_context_, jni_facade_, surface_factory_, task_runners_);
    } else {
      non_hcpp_view_embedder_ = std::make_unique<AndroidExternalViewEmbedder>(
          android_context_, jni_facade_, surface_factory_, task_runners_);
    }
  }
  return hcpp_view_embedder_
             ? static_cast<ExternalViewEmbedder&>(*hcpp_view_embedder_)
             : static_cast<ExternalViewEmbedder&>(*non_hcpp_view_embedder_);
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedderWrapper::PrerollCompositeEmbeddedView(
    int64_t view_id,
    std::unique_ptr<EmbeddedViewParams> params) {
  GetEmbedder().PrerollCompositeEmbeddedView(view_id, std::move(params));
}

// |ExternalViewEmbedder|
DlCanvas* AndroidExternalViewEmbedderWrapper::CompositeEmbeddedView(
    int64_t view_id) {
  return GetEmbedder().CompositeEmbeddedView(view_id);
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedderWrapper::SubmitFlutterView(
    int64_t flutter_view_id,
    GrDirectContext* context,
    const std::shared_ptr<impeller::AiksContext>& aiks_context,
    std::unique_ptr<SurfaceFrame> frame) {
  GetEmbedder().SubmitFlutterView(flutter_view_id, context, aiks_context,
                                  std::move(frame));
}

// |ExternalViewEmbedder|
PostPrerollResult AndroidExternalViewEmbedderWrapper::PostPrerollAction(
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {
  return GetEmbedder().PostPrerollAction(raster_thread_merger);
}

DlCanvas* AndroidExternalViewEmbedderWrapper::GetRootCanvas() {
  // On Android, the root surface is created from the on-screen render target.
  return nullptr;
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedderWrapper::BeginFrame(
    GrDirectContext* context,
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {
  GetEmbedder().BeginFrame(context, raster_thread_merger);
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedderWrapper::PrepareFlutterView(
    DlISize frame_size,
    double device_pixel_ratio) {
  GetEmbedder().PrepareFlutterView(frame_size, device_pixel_ratio);
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedderWrapper::CancelFrame() {
  GetEmbedder().CancelFrame();
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedderWrapper::EndFrame(
    bool should_resubmit_frame,
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {
  GetEmbedder().EndFrame(should_resubmit_frame, raster_thread_merger);
}

// |ExternalViewEmbedder|
bool AndroidExternalViewEmbedderWrapper::SupportsDynamicThreadMerging() {
  return GetEmbedder().SupportsDynamicThreadMerging();
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedderWrapper::Teardown() {
  GetEmbedder().Teardown();
}

}  // namespace flutter
