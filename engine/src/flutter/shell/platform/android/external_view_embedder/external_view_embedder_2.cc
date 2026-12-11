// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder_2.h"

#include <cmath>

#include "display_list/dl_color.h"
#include "flow/view_slicer.h"
#include "flutter/fml/closure.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/trace_event.h"
#include "fml/make_copyable.h"
#include "fml/synchronization/count_down_latch.h"

namespace flutter {

namespace {

// Converts a size in logical pixels to the whole number of physical pixels the
// platform view should be laid out at.
//
// Android view geometry is integral, so this conversion is lossy no matter
// what, but it must *round* rather than truncate. `size_points * dpr` is
// computed in double precision from a float `size_points`, so a platform view
// that exactly covers the screen lands a hair under the physical size (e.g.
// 1079.99996 for a 1080px wide screen at a device pixel ratio of 2.625).
// Truncating that drops a pixel off the right and bottom edges, and the Flutter
// content behind the platform view shows through as a thin line.
//
// See https://github.com/flutter/flutter/issues/189834.
int32_t ToPhysicalPixels(DlScalar size_points, double device_pixel_ratio) {
  return static_cast<int32_t>(std::round(size_points * device_pixel_ratio));
}

}  // namespace

AndroidExternalViewEmbedder2::AndroidExternalViewEmbedder2(
    const AndroidContext& android_context,
    std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
    std::shared_ptr<AndroidSurfaceFactory> surface_factory,
    std::shared_ptr<SurfaceTransactionRouter> transaction_router,
    const TaskRunners& task_runners)
    : ExternalViewEmbedder(),
      android_context_(android_context),
      jni_facade_(std::move(jni_facade)),
      surface_factory_(std::move(surface_factory)),
      surface_pool_(
          std::make_unique<SurfacePool>(/*use_new_surface_methods=*/true)),
      transaction_router_(std::move(transaction_router)),
      task_runners_(task_runners) {
  FML_DCHECK(transaction_router_);
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedder2::PrerollCompositeEmbeddedView(
    int64_t view_id,
    std::unique_ptr<EmbeddedViewParams> params) {
  TRACE_EVENT0("flutter",
               "AndroidExternalViewEmbedder2::PrerollCompositeEmbeddedView");

  DlRect view_bounds = DlRect::MakeSize(frame_size_);
  std::unique_ptr<EmbedderViewSlice> view;
  view = std::make_unique<DisplayListEmbedderViewSlice>(view_bounds);
  slices_.insert_or_assign(view_id, std::move(view));

  composition_order_.push_back(view_id);
  // Update params only if they changed.
  if (view_params_.count(view_id) == 1 &&
      view_params_.at(view_id) == *params.get()) {
    return;
  }
  view_params_.insert_or_assign(view_id, EmbeddedViewParams(*params.get()));
}

// |ExternalViewEmbedder|
DlCanvas* AndroidExternalViewEmbedder2::CompositeEmbeddedView(int64_t view_id) {
  if (slices_.count(view_id) == 1) {
    return slices_.at(view_id)->canvas();
  }
  return nullptr;
}

DlRect AndroidExternalViewEmbedder2::GetViewRect(
    int64_t view_id,
    const std::unordered_map<int64_t, EmbeddedViewParams>& view_params) {
  const EmbeddedViewParams& params = view_params.at(view_id);
  // https://github.com/flutter/flutter/issues/59821
  return params.finalBoundingRect();
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedder2::SubmitFlutterView(
    int64_t flutter_view_id,
    GrDirectContext* context,
    const std::shared_ptr<impeller::AiksContext>& aiks_context,
    std::unique_ptr<SurfaceFrame> frame) {
  const bool frame_size_changed = last_submitted_frame_size_.has_value() &&
                                  *last_submitted_frame_size_ != frame_size_;
  last_submitted_frame_size_ = frame_size_;

  // A frame mutates View state when it displays or hides platform views or
  // when the FlutterView resizes; those frames must reach SurfaceFlinger
  // together with the View hierarchy draw, which only the platform thread can
  // arrange (AttachedSurfaceControl.applyTransactionOnDraw).
  const bool primary_uses_java_transactions =
      FrameHasPlatformLayers() || !views_visible_last_frame_.empty() ||
      frame_size_changed;
  // Direct and platform-routed transactions are applied with different apply
  // tokens, so SurfaceFlinger does not order them against each other. Keep
  // routing platform -> direct transitions through the platform thread until
  // Java reports every prior platform frame committed or dropped
  // (PlatformViewAndroid::OnPlatformFramesCommitted). For direct -> platform
  // transitions, the posted platform task arms a non-blocking drain check on
  // |SurfaceTransactionRouter| so Java defers View mutations and the platform
  // transaction until all prior direct frames have committed; see
  // |SurfaceTransactionRouter|.
  const bool uses_java_transactions =
      primary_uses_java_transactions ||
      transaction_router_->HasUncommittedPlatformFrames();

  TRACE_EVENT1("flutter", "AndroidExternalViewEmbedder2::SubmitFlutterView",
               "route", uses_java_transactions ? "platform" : "direct");

  // The route is read by the swapchain of every surface submitted below, so it
  // is latched for the whole submission rather than consumed per surface.
  const SurfaceTransactionRouter::Route route =
      uses_java_transactions ? SurfaceTransactionRouter::Route::kPlatform
                             : SurfaceTransactionRouter::Route::kDirect;
  transaction_router_->SetFrameRoute(route);
  fml::ScopedCleanupClosure restore_transaction_route(
      [router = transaction_router_]() {
        router->SetFrameRoute(SurfaceTransactionRouter::Route::kDirect);
      });

  if (!FrameHasPlatformLayers()) {
    frame->Submit();
    if (uses_java_transactions) {
      // Every path that posts a platform task calling swapTransaction() must
      // call sealFrameTransactions() once to keep the per-frame queue paired
      // 1:1.
      jni_facade_->sealFrameTransactions();
      transaction_router_->OnPlatformFrameSubmitted();
      // This task must not use `this`: the embedder may be destroyed before the
      // platform thread gets to run it.
      task_runners_.GetPlatformTaskRunner()->PostTask(fml::MakeCopyable(
          [jni_facade = jni_facade_, overlay_layer_state = overlay_layer_state_,
           transaction_router = transaction_router_,
           views_visible_last_frame = views_visible_last_frame_]() {
            const bool wait_for_direct_commit =
                transaction_router->ArmDirectDrainNotificationIfNeeded();
            jni_facade->onBeginFrame2(wait_for_direct_commit);
            HideOverlayLayerIfNeeded(jni_facade.get(),
                                     overlay_layer_state.get());
            for (int64_t view_id : views_visible_last_frame) {
              jni_facade->hidePlatformView2(view_id);
            }

            jni_facade->swapTransaction();
            jni_facade->onEndFrame2();
          }));
    }
    views_visible_last_frame_.clear();
    return;
  }

  std::unordered_map<int64_t, DlRect> view_rects;
  for (auto platform_id : composition_order_) {
    view_rects[platform_id] = GetViewRect(platform_id, view_params_);
  }

  std::unordered_map<int64_t, DlRect> overlay_layers =
      SliceViews(frame->Canvas(),     //
                 composition_order_,  //
                 slices_,             //
                 view_rects           //
      );

  // If there is no overlay Surface, initialize one on the platform thread. This
  // will only be done once per application launch, as the singular overlay
  // surface is never released.
  if (!surface_pool_->HasLayers()) {
    std::shared_ptr<fml::CountDownLatch> latch =
        std::make_shared<fml::CountDownLatch>(1u);
    task_runners_.GetPlatformTaskRunner()->PostTask(
        fml::MakeCopyable([&, latch]() {
          surface_pool_->GetLayer(context, android_context_, jni_facade_,
                                  surface_factory_);
          latch->CountDown();
        }));
    latch->Wait();
  }
  surface_pool_->ResetLayers();

  // Create Overlay frame. If overlay surface creation failed,
  // all this work must be skipped.
  std::unique_ptr<SurfaceFrame> overlay_frame;
  if (surface_pool_->HasLayers()) {
    for (size_t i = 0; i < composition_order_.size(); i++) {
      int64_t view_id = composition_order_[i];
      std::unordered_map<int64_t, DlRect>::const_iterator overlay =
          overlay_layers.find(view_id);

      if (overlay == overlay_layers.end()) {
        continue;
      }
      if (overlay_frame == nullptr) {
        std::shared_ptr<OverlayLayer> layer = surface_pool_->GetLayer(
            context, android_context_, jni_facade_, surface_factory_);
        overlay_frame = layer->surface->AcquireFrame(frame_size_);
        if (overlay_frame == nullptr) {
          break;
        }
        overlay_frame->Canvas()->Clear(flutter::DlColor::kTransparent());
      }

      DlCanvas* overlay_canvas = overlay_frame->Canvas();
      int restore_count = overlay_canvas->GetSaveCount();
      overlay_canvas->Save();
      overlay_canvas->ClipRect(overlay->second);

      // For all following platform views that would cover this overlay,
      // emulate the effect by adding a difference clip. This makes the
      // overlays appear as if they are under the platform view, when in
      // reality there is only a single layer.
      for (size_t j = i + 1; j < composition_order_.size(); j++) {
        DlRect view_rect = GetViewRect(composition_order_[j], view_params_);
        overlay_canvas->ClipRect(view_rect, DlClipOp::kDifference);
      }

      slices_[view_id]->render_into(overlay_canvas);
      overlay_canvas->RestoreToCount(restore_count);
    }
  }
  bool overlay_layer_has_content_this_frame;
  if (overlay_frame != nullptr) {
    overlay_frame->set_submit_info({.frame_boundary = false});
    overlay_frame->Submit();
    overlay_layer_has_content_this_frame = true;
  } else {
    overlay_layer_has_content_this_frame = false;
  }

  frame->Submit();
  // Every path that posts a platform task calling swapTransaction() must call
  // sealFrameTransactions() once to keep the per-frame queue paired 1:1.
  jni_facade_->sealFrameTransactions();
  transaction_router_->OnPlatformFrameSubmitted();
  // This task must not use `this`: the embedder may be destroyed before the
  // platform thread gets to run it.
  task_runners_.GetPlatformTaskRunner()->PostTask(fml::MakeCopyable(
      [composition_order = composition_order_, view_params = view_params_,
       jni_facade = jni_facade_, device_pixel_ratio = device_pixel_ratio_,
       slices = std::move(slices_),
       views_visible_last_frame = views_visible_last_frame_,
       overlay_layer_state = overlay_layer_state_,
       transaction_router = transaction_router_,
       overlay_layer_has_content_this_frame]() mutable -> void {
        const bool wait_for_direct_commit =
            transaction_router->ArmDirectDrainNotificationIfNeeded();
        jni_facade->onBeginFrame2(wait_for_direct_commit);
        if (overlay_layer_has_content_this_frame) {
          ShowOverlayLayerIfNeeded(jni_facade.get(), overlay_layer_state.get());
        } else {
          HideOverlayLayerIfNeeded(jni_facade.get(), overlay_layer_state.get());
        }

        for (int64_t view_id : composition_order) {
          // Round, rather than truncate, the bounds onto the pixel grid. See
          // `ToPhysicalPixels` for why.
          const DlIRect view_rect =
              DlIRect::Round(GetViewRect(view_id, view_params));
          const EmbeddedViewParams& params = view_params.at(view_id);
          jni_facade->onDisplayPlatformView2(
              view_id,                //
              view_rect.GetX(),       //
              view_rect.GetY(),       //
              view_rect.GetWidth(),   //
              view_rect.GetHeight(),  //
              ToPhysicalPixels(params.sizePoints().width, device_pixel_ratio),
              ToPhysicalPixels(params.sizePoints().height, device_pixel_ratio),
              params.mutatorsStack()  //
          );
          // Remove from views visible last frame, so we can hide the rest.
          views_visible_last_frame.erase(view_id);
        }
        // Hide views that were visible last frame, but not in this frame.
        for (int64_t view_id : views_visible_last_frame) {
          jni_facade->hidePlatformView2(view_id);
        }

        jni_facade->swapTransaction();
        jni_facade->onEndFrame2();
      }));

  views_visible_last_frame_.clear();
  views_visible_last_frame_.insert(composition_order_.begin(),
                                   composition_order_.end());
}

// |ExternalViewEmbedder|
PostPrerollResult AndroidExternalViewEmbedder2::PostPrerollAction(
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {
  return PostPrerollResult::kSuccess;
}

bool AndroidExternalViewEmbedder2::FrameHasPlatformLayers() {
  return !composition_order_.empty();
}

// |ExternalViewEmbedder|
DlCanvas* AndroidExternalViewEmbedder2::GetRootCanvas() {
  // On Android, the root surface is created from the on-screen render target.
  return nullptr;
}

void AndroidExternalViewEmbedder2::Reset() {
  composition_order_.clear();
  slices_.clear();
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedder2::BeginFrame(
    GrDirectContext* context,
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedder2::PrepareFlutterView(
    DlISize frame_size,
    double device_pixel_ratio) {
  Reset();

  // The singular overlay surface is persistent, so it is resized in place by
  // |SurfacePool::GetLayer| rather than destroyed and recreated here.
  if (frame_size_ != frame_size) {
    // This should not block to prevent deadlocks with
    // setViewportMetrics.
    task_runners_.GetPlatformTaskRunner()->PostTask(fml::MakeCopyable(
        [jni_facade = jni_facade_, frame_size = frame_size]() {
          jni_facade->MaybeResizeSurfaceView(frame_size.width,
                                             frame_size.height);
        }));
  }
  surface_pool_->SetFrameSize(frame_size);

  frame_size_ = frame_size;
  device_pixel_ratio_ = device_pixel_ratio;
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedder2::CancelFrame() {
  Reset();
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedder2::EndFrame(
    bool should_resubmit_frame,
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {}

// |ExternalViewEmbedder|
bool AndroidExternalViewEmbedder2::SupportsDynamicThreadMerging() {
  return false;
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedder2::Teardown() {
  DestroySurfaces();
}

// |ExternalViewEmbedder|
void AndroidExternalViewEmbedder2::DestroySurfaces() {
  last_submitted_frame_size_ = std::nullopt;
  // |transaction_router_| is intentionally left alone: frames deferred in
  // PlatformViewsController2's queuedFrame are reported when detachFromView()
  // drops them, and frames already handed to ViewRootImpl may still commit on
  // a subsequent traversal; resetting the count could let a direct frame
  // overtake a still-pending ViewRootImpl transaction. If ViewRootImpl is torn
  // down without applying that transaction, the router degrades fail-safely to
  // the platform route.
  if (!surface_pool_->HasLayers()) {
    return;
  }
  fml::AutoResetWaitableEvent latch;
  fml::TaskRunner::RunNowOrPostTask(
      task_runners_.GetPlatformTaskRunner(), [&]() {
        surface_pool_->DestroyLayers(jni_facade_);
        *overlay_layer_state_ = OverlayLayerState::kDestroyed;
        latch.Signal();
      });
  latch.Wait();
  overlay_layer_state_ =
      std::make_shared<OverlayLayerState>(OverlayLayerState::kHidden);
}

void AndroidExternalViewEmbedder2::ShowOverlayLayerIfNeeded(
    PlatformViewAndroidJNI* jni_facade,
    OverlayLayerState* state) {
  if (*state == OverlayLayerState::kHidden) {
    jni_facade->showOverlaySurface2();
    *state = OverlayLayerState::kShown;
  }
}

void AndroidExternalViewEmbedder2::HideOverlayLayerIfNeeded(
    PlatformViewAndroidJNI* jni_facade,
    OverlayLayerState* state) {
  if (*state == OverlayLayerState::kShown) {
    jni_facade->hideOverlaySurface2();
    *state = OverlayLayerState::kHidden;
  }
}

}  // namespace flutter
