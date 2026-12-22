// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/external_view_embedder_2.h"

#include <cmath>
#include <utility>

#include "display_list/dl_color.h"
#include "flow/view_slicer.h"
#include "flutter/fml/closure.h"
#include "flutter/fml/logging.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/trace_event.h"
#include "fml/make_copyable.h"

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
  const std::optional<DlISize> resize_to_apply =
      std::exchange(pending_surface_resize_, std::nullopt);
  const bool surface_resized = transaction_router_->ConsumeSurfaceResized();

  // Read |HasUncommittedPlatformFrames| before |HasPendingOverlaySync| so that
  // when Java records pending overlay sync before releasing the last
  // uncommitted platform frame count, this load pair cannot miss both.
  const bool has_uncommitted_platform_frames =
      transaction_router_->HasUncommittedPlatformFrames();
  const bool has_pending_overlay_sync =
      transaction_router_->HasPendingOverlaySync();

  // A frame mutates View state when it displays or hides platform views,
  // resizes the FlutterView or root swapchain, or flushes pending overlay
  // reparent/visibility sync; those frames must reach SurfaceFlinger together
  // with the View hierarchy draw, which only the platform thread can arrange
  // (AttachedSurfaceControl.applyTransactionOnDraw).
  const bool primary_uses_java_transactions =
      FrameHasPlatformLayers() || !views_visible_last_frame_.empty() ||
      frame_size_changed || resize_to_apply.has_value() || surface_resized ||
      has_pending_overlay_sync;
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
      primary_uses_java_transactions || has_uncommitted_platform_frames;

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
    const bool frame_submitted = frame->Submit();
    if (frame_submitted) {
      last_submitted_frame_size_ = frame_size_;
    }
    if (uses_java_transactions) {
      if (!frame_submitted) {
        // The root surface failed to submit on Route::kPlatform (for example,
        // createTransaction() returned null or publish failed). Reset any
        // in-progress pending frame state in Java, restore resize flags, and
        // keep views_visible_last_frame_ intact so a retry frame still
        // reconciles View state instead of mutating Views without a matching
        // buffer.
        jni_facade_->discardPendingTransactions();
        if (resize_to_apply.has_value() &&
            !pending_surface_resize_.has_value()) {
          pending_surface_resize_ = resize_to_apply;
        }
        if (surface_resized) {
          transaction_router_->OnSurfaceResized();
        }
        return;
      }
      // Every path that posts a platform task calling swapTransaction() must
      // call sealFrameTransactions() once to keep the per-frame queue paired
      // 1:1.
      const int64_t frame_id = jni_facade_->sealFrameTransactions();
      transaction_router_->OnPlatformFrameSubmitted();
      // This task must not use `this`: the embedder may be destroyed before the
      // platform thread gets to run it.
      task_runners_.GetPlatformTaskRunner()->PostTask(fml::MakeCopyable(
          [jni_facade = jni_facade_, overlay_layer_state = overlay_layer_state_,
           transaction_router = transaction_router_,
           views_visible_last_frame = views_visible_last_frame_,
           resize_to_apply, frame_id]() {
            const bool wait_for_direct_commit =
                transaction_router->ArmDirectDrainNotificationIfNeeded();
            if (!jni_facade->onBeginFrame2(wait_for_direct_commit, frame_id)) {
              return;
            }
            if (resize_to_apply.has_value()) {
              jni_facade->MaybeResizeSurfaceView(resize_to_apply->width,
                                                 resize_to_apply->height);
            }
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

  surface_pool_->ResetLayers();

  // Create the overlay frame on the raster thread when an overlay slice is
  // present. The backing SurfaceControl is reparented to the root surface on
  // the platform thread when the frame's transactions are committed.
  std::shared_ptr<OverlayLayer> overlay_layer;
  std::unique_ptr<SurfaceFrame> overlay_frame;
  for (size_t i = 0; i < composition_order_.size(); i++) {
    int64_t view_id = composition_order_[i];
    std::unordered_map<int64_t, DlRect>::const_iterator overlay =
        overlay_layers.find(view_id);

    if (overlay == overlay_layers.end()) {
      continue;
    }
    if (overlay_frame == nullptr) {
      overlay_layer = surface_pool_->GetLayer(context, android_context_,
                                              jni_facade_, surface_factory_);
      if (overlay_layer == nullptr || overlay_layer->surface == nullptr) {
        FML_LOG(WARNING)
            << "Failed to acquire overlay layer; dropping overlay content for "
               "this frame.";
        break;
      }
      overlay_frame = overlay_layer->surface->AcquireFrame(frame_size_);
      if (overlay_frame == nullptr) {
        FML_DLOG(WARNING)
            << "Failed to acquire overlay frame; dropping overlay content for "
               "this frame.";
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
  const bool overlay_layer_has_content_this_frame = (overlay_frame != nullptr);
  bool overlay_submitted = true;
  if (overlay_frame != nullptr) {
    overlay_frame->set_submit_info({.frame_boundary = false});
    overlay_submitted = overlay_frame->Submit();
  }

  const bool root_submitted = frame->Submit();
  if (!overlay_submitted || !root_submitted) {
    // One or both surfaces failed to submit on Route::kPlatform (for example,
    // createTransaction() returned null). Discard any transaction published by
    // the surviving surface so it cannot leak into a later frame's batch, and
    // restore resize flags for the retry frame.
    jni_facade_->discardPendingTransactions();
    if (resize_to_apply.has_value() && !pending_surface_resize_.has_value()) {
      pending_surface_resize_ = resize_to_apply;
    }
    if (surface_resized) {
      transaction_router_->OnSurfaceResized();
    }
    return;
  }
  last_submitted_frame_size_ = frame_size_;
  // Every path that posts a platform task calling swapTransaction() must call
  // sealFrameTransactions() once to keep the per-frame queue paired 1:1.
  const int64_t frame_id = jni_facade_->sealFrameTransactions();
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
       overlay_layer_has_content_this_frame, resize_to_apply,
       frame_id]() mutable -> void {
        const bool wait_for_direct_commit =
            transaction_router->ArmDirectDrainNotificationIfNeeded();
        if (!jni_facade->onBeginFrame2(wait_for_direct_commit, frame_id)) {
          return;
        }
        if (resize_to_apply.has_value()) {
          jni_facade->MaybeResizeSurfaceView(resize_to_apply->width,
                                             resize_to_apply->height);
        }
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
    if (!has_prepared_non_empty_frame_ && !frame_size.IsEmpty()) {
      // On initial launch (before any non-empty frame has been prepared) there
      // is no previous buffer on screen to keep in sync with; deliver the
      // resize callback asynchronously without forcing the first frame onto
      // Route::kPlatform.
      task_runners_.GetPlatformTaskRunner()->PostTask([jni_facade = jni_facade_,
                                                       frame_size]() {
        jni_facade->MaybeResizeSurfaceView(frame_size.width, frame_size.height);
      });
    } else {
      // Record subsequent size changes (including collapse/restore through
      // 0x0) so |SubmitFlutterView| delivers |MaybeResizeSurfaceView| inside
      // the frame's platform task (gated by |onBeginFrame2| and synchronized
      // with the resized buffer).
      pending_surface_resize_ = frame_size;
    }
  }
  if (!frame_size.IsEmpty()) {
    has_prepared_non_empty_frame_ = true;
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
  // Discard any stale root-swapchain resize signal from the torn-down surface.
  transaction_router_->ConsumeSurfaceResized();
  // |transaction_router_| is intentionally left alone: frames deferred in
  // PlatformViewsController2's queuedFrame are reported when detachFromView()
  // drops them, and frames already handed to ViewRootImpl may still commit on
  // a subsequent traversal; resetting the count could let a direct frame
  // overtake a still-pending ViewRootImpl transaction. If ViewRootImpl is torn
  // down without applying that transaction, the router degrades fail-safely to
  // the platform route.
  if (!surface_pool_->HasLayers() && !surface_pool_->HasJavaOverlay()) {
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
