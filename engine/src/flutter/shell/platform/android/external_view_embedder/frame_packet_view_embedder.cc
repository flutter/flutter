// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/frame_packet_view_embedder.h"

#include <cmath>
#include <utility>

#include "flow/view_slicer.h"
#include "flutter/common/constants.h"
#include "flutter/fml/logging.h"
#include "flutter/fml/make_copyable.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/trace_event.h"

namespace flutter {

namespace {

constexpr const char* kPacketTraceCategory = "flutter";
constexpr const char* kPacketTraceFlowName = "HybridCompositionFramePacket";
// Cap consecutive retries after aborted submits so persistent GPU/OOM failure
// cannot spin on every VSync.
constexpr int kMaxConsecutiveAbortRetries = 3;

// Round logical->physical size rather than truncating (see #189834).
int32_t ToPhysicalPixels(DlScalar size_points, double device_pixel_ratio) {
  return static_cast<int32_t>(std::round(size_points * device_pixel_ratio));
}

template <typename DrawFn>
bool RenderToLayer(ImageLayer* layer, const DlISize& size, DrawFn&& draw) {
  if (!layer || !layer->surface) {
    return false;
  }
  std::unique_ptr<SurfaceFrame> layer_frame =
      layer->surface->AcquireFrame(size);
  if (!layer_frame) {
    return false;
  }
  if (DlCanvas* canvas = layer_frame->Canvas()) {
    canvas->Clear(DlColor::kTransparent());
    draw(canvas);
  }
  return layer_frame->Submit();
}

}  // namespace

AndroidFramePacketViewEmbedder::AndroidFramePacketViewEmbedder(
    const AndroidContext& android_context,
    std::shared_ptr<PlatformViewAndroidJNI> jni_facade,
    std::shared_ptr<AndroidSurfaceFactory> surface_factory,
    const TaskRunners& task_runners,
    std::shared_ptr<HybridCompositionState> hc_state,
    std::shared_ptr<DeferredRootSurfaceSlot> deferred_root_surface_slot,
    ScheduleFrameCallback schedule_frame_callback)
    : ExternalViewEmbedder(),
      android_context_(android_context),
      jni_facade_(std::move(jni_facade)),
      surface_factory_(std::move(surface_factory)),
      task_runners_(task_runners),
      hc_state_(hc_state ? std::move(hc_state)
                         : std::make_shared<HybridCompositionState>()),
      deferred_root_surface_slot_(std::move(deferred_root_surface_slot)),
      schedule_frame_callback_(std::move(schedule_frame_callback)),
      mailbox_(std::make_shared<FramePacketMailbox>()) {
  (void)android_context_;
}

AndroidFramePacketViewEmbedder::~AndroidFramePacketViewEmbedder() {
  if (std::unique_ptr<FramePacket> pending = mailbox_->CloseAndTake()) {
    TRACE_FLOW_END(kPacketTraceCategory, kPacketTraceFlowName,
                   pending->trace_flow_id);
  }
  RestoreRootRenderContextIfNeeded(image_layer_pool_.DestroyAllLayers());
  hc_background_synchronized_ = false;
  if (hc_state_) {
    hc_state_->hc_session_active.store(false, std::memory_order_release);
  }
}

void AndroidFramePacketViewEmbedder::PrerollCompositeEmbeddedView(
    int64_t view_id,
    std::unique_ptr<EmbeddedViewParams> params) {
  TRACE_EVENT0("flutter",
               "AndroidFramePacketViewEmbedder::PrerollCompositeEmbeddedView");
  slices_.insert_or_assign(view_id,
                           std::make_unique<DisplayListEmbedderViewSlice>(
                               DlRect::MakeSize(frame_size_)));
  composition_order_.push_back(view_id);
  if (view_params_.count(view_id) == 1 &&
      view_params_.at(view_id) == *params.get()) {
    return;
  }
  view_params_.insert_or_assign(view_id, EmbeddedViewParams(*params.get()));
}

DlCanvas* AndroidFramePacketViewEmbedder::CompositeEmbeddedView(
    int64_t view_id) {
  auto it = slices_.find(view_id);
  return (it != slices_.end() && it->second) ? it->second->canvas() : nullptr;
}

DlRect AndroidFramePacketViewEmbedder::GetViewRect(int64_t view_id) const {
  // TODO(egarciad): https://github.com/flutter/flutter/issues/59821
  return view_params_.at(view_id).finalBoundingRect();
}

DeferredRootSurface* AndroidFramePacketViewEmbedder::GetDeferredRootSurface()
    const {
  if (!deferred_root_surface_slot_ ||
      !deferred_root_surface_slot_->has_value()) {
    return nullptr;
  }
  const fml::WeakPtr<DeferredRootSurface>& weak = **deferred_root_surface_slot_;
  return weak ? weak.get() : nullptr;
}

sk_sp<DisplayList> AndroidFramePacketViewEmbedder::GetRootDisplayList(
    SurfaceFrame& frame) const {
  if (DeferredRootSurface* deferred_root = GetDeferredRootSurface()) {
    return deferred_root->GetOrBuildDisplayList(frame);
  }
  return frame.BuildDisplayList();
}

void AndroidFramePacketViewEmbedder::RestoreRootRenderContextIfNeeded(
    bool destroyed_any_layer) const {
  if (!destroyed_any_layer) {
    return;
  }
  if (DeferredRootSurface* deferred_root = GetDeferredRootSurface()) {
    deferred_root->MakeRenderContextCurrent();
  }
}

void AndroidFramePacketViewEmbedder::FlattenSlicesIntoCanvas(
    DlCanvas* canvas,
    std::optional<DlIRect> clip_damage) const {
  if (canvas == nullptr) {
    return;
  }
  DlAutoCanvasRestore save(canvas, clip_damage.has_value());
  if (clip_damage.has_value()) {
    canvas->ClipRect(DlRect::Make(*clip_damage));
  }
  for (int64_t view_id : composition_order_) {
    auto it = slices_.find(view_id);
    if (it == slices_.end() || !it->second) {
      continue;
    }
    if (it->second->canvas() != nullptr) {
      it->second->end_recording();
    }
    it->second->render_into(canvas);
  }
}

void AndroidFramePacketViewEmbedder::AbortFrameAndScheduleRetry() {
  TRACE_EVENT0("flutter",
               "AndroidFramePacketViewEmbedder::AbortFrameAndScheduleRetry");
  // Always restore root render context on abort: SetNativeWindow() on Impeller
  // OpenGLES clears the current EGL context even when no prior layer was
  // destroyed.
  RestoreRootRenderContextIfNeeded(/*destroyed_any_layer=*/true);
  if (consecutive_abort_retries_ >= kMaxConsecutiveAbortRetries) {
    FML_LOG(ERROR) << "Reached Hybrid Composition retry limit ("
                   << kMaxConsecutiveAbortRetries << "); skipping retry.";
    return;
  }
  ++consecutive_abort_retries_;
  PostScheduleFrame();
}

void AndroidFramePacketViewEmbedder::DrainUnacquiredReaders(
    const std::vector<int>& reader_ids,
    size_t start_index) const {
  if (!jni_facade_) {
    return;
  }
  for (size_t i = start_index; i < reader_ids.size(); ++i) {
    const int64_t stale_id = jni_facade_->AcquireHybridImage(reader_ids[i]);
    if (stale_id != 0) {
      jni_facade_->ReleaseHybridImage(stale_id);
    }
  }
}

void AndroidFramePacketViewEmbedder::PostScheduleFrame() const {
  if (const fml::RefPtr<fml::TaskRunner>& platform_runner =
          task_runners_.GetPlatformTaskRunner()) {
    platform_runner->PostTask([cb = schedule_frame_callback_]() {
      if (cb) {
        cb();
      }
    });
  }
}

void AndroidFramePacketViewEmbedder::PublishPacket(
    std::unique_ptr<FramePacket> packet) {
  FramePacketMailbox::PublishResult result =
      mailbox_->Publish(std::move(packet));
  if (result.superseded_packet) {
    TRACE_FLOW_STEP(kPacketTraceCategory, kPacketTraceFlowName,
                    result.superseded_packet->trace_flow_id);
    TRACE_FLOW_END(kPacketTraceCategory, kPacketTraceFlowName,
                   result.superseded_packet->trace_flow_id);
    result.superseded_packet.reset();
  }
  if (!result.accepted || !result.schedule_drain) {
    return;
  }
  const fml::RefPtr<fml::TaskRunner>& platform_runner =
      task_runners_.GetPlatformTaskRunner();
  if (!platform_runner) {
    if (std::unique_ptr<FramePacket> unscheduled = mailbox_->Take()) {
      TRACE_FLOW_END(kPacketTraceCategory, kPacketTraceFlowName,
                     unscheduled->trace_flow_id);
    }
    return;
  }
  platform_runner->PostTask(
      [mailbox = mailbox_, hc_state = hc_state_, jni_facade = jni_facade_]() {
        DrainMailboxOnPlatformThread(mailbox, hc_state, jni_facade);
      });
}

void AndroidFramePacketViewEmbedder::DrainMailboxOnPlatformThread(
    const std::shared_ptr<FramePacketMailbox>& mailbox,
    const std::shared_ptr<HybridCompositionState>& hc_state,
    const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade) {
  TRACE_EVENT0("flutter", "AndroidFramePacketViewEmbedder::DrainPacket");
  std::unique_ptr<FramePacket> packet = mailbox->Take();
  if (!packet) {
    return;
  }
  TRACE_FLOW_END(kPacketTraceCategory, kPacketTraceFlowName,
                 packet->trace_flow_id);

  const uint64_t live_epoch =
      hc_state ? hc_state->hc_epoch.load(std::memory_order_acquire) : 0;
  if (packet->hc_epoch != live_epoch || !jni_facade) {
    return;
  }

  jni_facade->FlutterViewBeginHybridFrame(packet->background_image.TakeId());
  if (!packet->is_exit_frame) {
    for (PlatformViewPacketEntry& entry : packet->views) {
      jni_facade->FlutterViewOnDisplayHybridPlatformView(
          static_cast<int32_t>(entry.view_id), entry.bounds.GetX(),
          entry.bounds.GetY(), entry.bounds.GetWidth(),
          entry.bounds.GetHeight(), entry.physical_width, entry.physical_height,
          std::move(entry.mutators_stack));
      if (entry.overlay && entry.overlay->image) {
        OverlaySlicePacket& overlay = *entry.overlay;
        jni_facade->FlutterViewDisplayHybridOverlaySurface(
            overlay.surface_id, overlay.bounds.GetX(), overlay.bounds.GetY(),
            overlay.bounds.GetWidth(), overlay.bounds.GetHeight(),
            overlay.image.TakeId());
      }
    }
  }
  jni_facade->FlutterViewEndHybridFrame(
      packet->is_exit_frame, packet->remove_background_after_traversal);
}

void AndroidFramePacketViewEmbedder::SubmitFlutterView(
    int64_t flutter_view_id,
    GrDirectContext* context,
    const std::shared_ptr<impeller::AiksContext>& aiks_context,
    std::unique_ptr<SurfaceFrame> frame) {
  TRACE_EVENT0("flutter", "AndroidFramePacketViewEmbedder::SubmitFlutterView");
  FML_DCHECK(flutter_view_id == kFlutterImplicitViewId);
  (void)aiks_context;

  if (!frame) {
    return;
  }

  const bool alive =
      hc_state_ && hc_state_->hc_views_alive.load(std::memory_order_acquire);
  const bool active =
      hc_state_ && hc_state_->hc_session_active.load(std::memory_order_relaxed);
  const bool sync_bg_live =
      !hc_state_ || hc_state_->synchronize_to_native_view_hierarchy.load(
                        std::memory_order_acquire);
  const bool root_transparent =
      hc_state_ &&
      hc_state_->root_surface_transparent.load(std::memory_order_acquire);
  const bool has_pv = FrameHasPlatformLayers();
  const DeferredRootSurface* deferred_root = GetDeferredRootSurface();
  const bool is_direct_non_deferred_frame =
      deferred_root != nullptr && !deferred_root->IsDeferredFrame(*frame);

  // Non-HC steady state.
  if (!active && !has_pv) {
    if (frame->Submit()) {
      consecutive_abort_retries_ = 0;
    }
    return;
  }

  // Disposed before first HC frame, or hc_views_alive flipped false->true
  // between AcquireFrame and SubmitFlutterView.
  if (!active && has_pv && (!alive || is_direct_non_deferred_frame)) {
    FlattenSlicesIntoCanvas(frame->Canvas(),
                            frame->submit_info().buffer_damage);
    if (frame->Submit()) {
      consecutive_abort_retries_ = 0;
      if (alive) {
        PostScheduleFrame();
      }
    } else if (alive) {
      AbortFrameAndScheduleRetry();
    }
    return;
  }

  // HC exit: replay scene onto root surface, optionally supply one final
  // matching background image for zero-flash teardown, and destroy pooled GPU
  // layers.
  if (active && (!alive || !has_pv)) {
    if (has_pv) {
      FlattenSlicesIntoCanvas(frame->Canvas(), std::nullopt);
    }
    sk_sp<DisplayList> root_dl = GetRootDisplayList(*frame);
    bool destroyed_any_layer = false;
    ImageLayer* exit_bg_layer = nullptr;
    if (hc_background_synchronized_ && jni_facade_ && surface_factory_) {
      bool destroyed_existing = false;
      ImageLayer* bg_layer = image_layer_pool_.GetOrCreateBackgroundLayer(
          frame_size_, context, jni_facade_, surface_factory_,
          &destroyed_existing);
      destroyed_any_layer |= destroyed_existing;
      if (RenderToLayer(bg_layer, frame_size_, [&root_dl](DlCanvas* canvas) {
            if (root_dl) {
              canvas->DrawDisplayList(root_dl);
            }
          })) {
        exit_bg_layer = bg_layer;
      }
    }

    const bool root_submit_ok = frame->Submit();

    AcquiredHybridImage exit_bg_image;
    if (exit_bg_layer != nullptr && jni_facade_) {
      const int64_t image_id =
          jni_facade_->AcquireHybridImage(exit_bg_layer->reader_id);
      if (image_id != 0) {
        exit_bg_image = AcquiredHybridImage(image_id, jni_facade_);
      }
    }

    destroyed_any_layer |= image_layer_pool_.DestroyAllLayers();
    if (root_submit_ok) {
      consecutive_abort_retries_ = 0;
      RestoreRootRenderContextIfNeeded(destroyed_any_layer);
    } else {
      FML_LOG(WARNING)
          << "Failed submitting root surface during HC exit; scheduling retry.";
      AbortFrameAndScheduleRetry();
    }
    hc_background_synchronized_ = false;
    if (hc_state_) {
      hc_state_->hc_session_active.store(false, std::memory_order_release);
    }

    auto packet = std::make_unique<FramePacket>();
    packet->hc_epoch = current_frame_hc_epoch_;
    packet->trace_flow_id = fml::tracing::TraceNonce();
    packet->is_exit_frame = true;
    packet->background_image = std::move(exit_bg_image);
    TRACE_FLOW_BEGIN(kPacketTraceCategory, kPacketTraceFlowName,
                     packet->trace_flow_id);
    PublishPacket(std::move(packet));
    return;
  }

  // Active HC frame (entry or steady state).
  std::unordered_map<int64_t, DlRect> view_rects;
  view_rects.reserve(composition_order_.size());
  for (int64_t platform_id : composition_order_) {
    view_rects[platform_id] = GetViewRect(platform_id);
  }
  std::unordered_map<int64_t, DlRect> overlay_layers =
      SliceViews(frame->Canvas(), composition_order_, slices_, view_rects);

  bool destroyed_any_layer = false;
  bool remove_background_after_traversal = false;
  ImageLayer* submitted_bg_layer = nullptr;
  std::vector<int> submitted_readers;

  if (sync_bg_live) {
    if (!hc_background_synchronized_ && root_transparent) {
      if (DeferredRootSurface* deferred = GetDeferredRootSurface()) {
        if (std::unique_ptr<SurfaceFrame> clear_frame =
                deferred->AcquireInnerFrame(frame_size_)) {
          if (DlCanvas* clear_canvas = clear_frame->Canvas()) {
            clear_canvas->Clear(DlColor::kTransparent());
          }
          clear_frame->Submit();
        }
      }
    }
    sk_sp<DisplayList> root_dl = GetRootDisplayList(*frame);
    bool destroyed_existing = false;
    ImageLayer* bg_layer = image_layer_pool_.GetOrCreateBackgroundLayer(
        frame_size_, context, jni_facade_, surface_factory_,
        &destroyed_existing);
    destroyed_any_layer |= destroyed_existing;
    if (!RenderToLayer(bg_layer, frame_size_, [&root_dl](DlCanvas* canvas) {
          if (root_dl) {
            canvas->DrawDisplayList(root_dl);
          }
        })) {
      AbortFrameAndScheduleRetry();
      return;
    }
    submitted_bg_layer = bg_layer;
    submitted_readers.push_back(bg_layer->reader_id);
  } else {
    if (!frame->Submit()) {
      AbortFrameAndScheduleRetry();
      return;
    }
    if (hc_background_synchronized_) {
      destroyed_any_layer |= image_layer_pool_.DestroyBackgroundLayer();
    }
    remove_background_after_traversal = true;
  }

  auto packet = std::make_unique<FramePacket>();
  packet->hc_epoch = current_frame_hc_epoch_;
  packet->is_exit_frame = false;
  packet->remove_background_after_traversal = remove_background_after_traversal;
  packet->views.reserve(composition_order_.size());

  struct SubmittedOverlay {
    size_t view_index;
    ImageLayer* layer;
    DlIRect bounds;
  };
  std::vector<SubmittedOverlay> submitted_overlays;
  size_t overlay_index = 0;

  for (int64_t view_id : composition_order_) {
    const EmbeddedViewParams& params = view_params_.at(view_id);
    packet->views.push_back(PlatformViewPacketEntry{
        .view_id = view_id,
        .bounds = DlIRect::Round(GetViewRect(view_id)),
        .physical_width =
            ToPhysicalPixels(params.sizePoints().width, device_pixel_ratio_),
        .physical_height =
            ToPhysicalPixels(params.sizePoints().height, device_pixel_ratio_),
        .mutators_stack = params.mutatorsStack(),
        .overlay = std::nullopt,
    });

    auto overlay_it = overlay_layers.find(view_id);
    if (overlay_it != overlay_layers.end()) {
      const DlIRect overlay_bounds = DlIRect::RoundOut(overlay_it->second);
      if (!overlay_bounds.IsEmpty()) {
        bool destroyed_existing = false;
        ImageLayer* overlay_layer = image_layer_pool_.GetOrCreateOverlayLayer(
            overlay_index, frame_size_, context, jni_facade_, surface_factory_,
            &destroyed_existing);
        destroyed_any_layer |= destroyed_existing;
        EmbedderViewSlice* slice = slices_.at(view_id).get();
        if (!RenderToLayer(overlay_layer, frame_size_,
                           [slice, overlay_bounds](DlCanvas* canvas) {
                             // Render in untranslated full-screen coordinates
                             // (matching EmbedderExternalViewEmbedder); the
                             // overlay HybridLayerView crops from
                             // overlay_bounds's origin. Clip to overlay_bounds
                             // so parts of the slice already painted to the
                             // background stay transparent here.
                             DlAutoCanvasRestore save(canvas,
                                                      /*do_save=*/true);
                             canvas->ClipRect(DlRect::Make(overlay_bounds));
                             slice->render_into(canvas);
                           })) {
          DrainUnacquiredReaders(submitted_readers);
          AbortFrameAndScheduleRetry();
          return;
        }
        submitted_overlays.push_back(
            {packet->views.size() - 1, overlay_layer, overlay_bounds});
        submitted_readers.push_back(overlay_layer->reader_id);
        ++overlay_index;
      }
    }
  }

  // Batch acquires after all GPU submits so layers pipeline concurrently before
  // awaiting API 33+ SyncFences.
  size_t next_reader_index = 0;
  if (submitted_bg_layer != nullptr) {
    ++next_reader_index;
    const int64_t bg_id =
        jni_facade_
            ? jni_facade_->AcquireHybridImage(submitted_bg_layer->reader_id)
            : 0;
    if (bg_id == 0) {
      DrainUnacquiredReaders(submitted_readers, next_reader_index);
      AbortFrameAndScheduleRetry();
      return;
    }
    packet->background_image = AcquiredHybridImage(bg_id, jni_facade_);
  }

  for (const SubmittedOverlay& submitted : submitted_overlays) {
    ++next_reader_index;
    const int64_t overlay_id =
        jni_facade_
            ? jni_facade_->AcquireHybridImage(submitted.layer->reader_id)
            : 0;
    if (overlay_id == 0) {
      DrainUnacquiredReaders(submitted_readers, next_reader_index);
      AbortFrameAndScheduleRetry();
      return;
    }
    packet->views[submitted.view_index].overlay = OverlaySlicePacket{
        .surface_id = submitted.layer->id,
        .bounds = submitted.bounds,
        .image = AcquiredHybridImage(overlay_id, jni_facade_),
    };
  }

  destroyed_any_layer |= image_layer_pool_.TrimUnusedOverlays(overlay_index);
  RestoreRootRenderContextIfNeeded(destroyed_any_layer);

  hc_background_synchronized_ = sync_bg_live;
  consecutive_abort_retries_ = 0;
  if (hc_state_) {
    hc_state_->hc_session_active.store(true, std::memory_order_release);
  }

  packet->trace_flow_id = fml::tracing::TraceNonce();
  TRACE_FLOW_BEGIN(kPacketTraceCategory, kPacketTraceFlowName,
                   packet->trace_flow_id);
  PublishPacket(std::move(packet));
}

bool AndroidFramePacketViewEmbedder::FrameHasPlatformLayers() const {
  return !composition_order_.empty();
}

DlCanvas* AndroidFramePacketViewEmbedder::GetRootCanvas() {
  return nullptr;
}

void AndroidFramePacketViewEmbedder::Reset() {
  composition_order_.clear();
  slices_.clear();
}

void AndroidFramePacketViewEmbedder::BeginFrame(
    GrDirectContext* context,
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {
  current_frame_hc_epoch_ =
      hc_state_ ? hc_state_->hc_epoch.load(std::memory_order_acquire) : 0;
  frame_began_ = true;
}

void AndroidFramePacketViewEmbedder::PrepareFlutterView(
    DlISize frame_size,
    double device_pixel_ratio) {
  if (!frame_began_) {
    current_frame_hc_epoch_ =
        hc_state_ ? hc_state_->hc_epoch.load(std::memory_order_acquire) : 0;
  }
  Reset();

  if (frame_size_ != frame_size) {
    RestoreRootRenderContextIfNeeded(image_layer_pool_.DestroyAllLayers());
    if (const fml::RefPtr<fml::TaskRunner>& platform_runner =
            task_runners_.GetPlatformTaskRunner();
        platform_runner && jni_facade_) {
      platform_runner->PostTask(fml::MakeCopyable([jni_facade = jni_facade_,
                                                   frame_size = frame_size]() {
        jni_facade->MaybeResizeSurfaceView(frame_size.width, frame_size.height);
      }));
    }
  }

  frame_size_ = frame_size;
  device_pixel_ratio_ = device_pixel_ratio;
}

void AndroidFramePacketViewEmbedder::CancelFrame() {
  Reset();
  frame_began_ = false;
}

void AndroidFramePacketViewEmbedder::EndFrame(
    bool should_resubmit_frame,
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {
  frame_began_ = false;
}

void AndroidFramePacketViewEmbedder::Teardown() {
  TRACE_EVENT0("flutter", "AndroidFramePacketViewEmbedder::Teardown");
  ReleaseSurfaceResources(/*end_session=*/false);
}

void AndroidFramePacketViewEmbedder::EndHybridCompositionSession() {
  TRACE_EVENT0("flutter",
               "AndroidFramePacketViewEmbedder::EndHybridCompositionSession");
  ReleaseSurfaceResources(/*end_session=*/true);
}

void AndroidFramePacketViewEmbedder::ReleaseSurfaceResources(bool end_session) {
  if (hc_state_) {
    hc_state_->hc_epoch.fetch_add(1, std::memory_order_acq_rel);
  }
  if (std::unique_ptr<FramePacket> pending = mailbox_->ResetAndTake()) {
    TRACE_FLOW_END(kPacketTraceCategory, kPacketTraceFlowName,
                   pending->trace_flow_id);
  }

  bool session_active = false;
  auto raster_cleanup = [this, end_session, &session_active]() {
    RestoreRootRenderContextIfNeeded(image_layer_pool_.DestroyAllLayers());
    consecutive_abort_retries_ = 0;
    if (end_session) {
      hc_background_synchronized_ = false;
      if (hc_state_) {
        hc_state_->hc_session_active.store(false, std::memory_order_release);
      }
    }
    session_active = hc_state_ && hc_state_->hc_session_active.load(
                                      std::memory_order_relaxed);
  };

  const fml::RefPtr<fml::TaskRunner>& raster_runner =
      task_runners_.GetRasterTaskRunner();
  if (!raster_runner || raster_runner->RunsTasksOnCurrentThread()) {
    raster_cleanup();
  } else {
    fml::AutoResetWaitableEvent latch;
    raster_runner->PostTask([&raster_cleanup, &latch]() {
      raster_cleanup();
      latch.Signal();
    });
    latch.Wait();
  }

  // Re-bump hc_epoch and re-drain the mailbox after raster_cleanup completes so
  // any in-flight frame that ran on 1.raster ahead of raster_cleanup (and
  // snapshotted the first bumped epoch) cannot resurrect stale HC views on
  // main.
  if (hc_state_) {
    hc_state_->hc_epoch.fetch_add(1, std::memory_order_acq_rel);
  }
  if (std::unique_ptr<FramePacket> trailing = mailbox_->ResetAndTake()) {
    TRACE_FLOW_END(kPacketTraceCategory, kPacketTraceFlowName,
                   trailing->trace_flow_id);
  }

  if (session_active) {
    // Java keeps the frame it is presenting: the window's first draw on the
    // next root surface happens before any new packet reaches the UI thread.
    TRACE_EVENT_INSTANT0("flutter", "HybridCompositionSessionKept");
    return;
  }

  // The session is over, and the exit packet that told Java so may be one of
  // the packets dropped above.
  if (jni_facade_) {
    const fml::RefPtr<fml::TaskRunner>& platform_runner =
        task_runners_.GetPlatformTaskRunner();
    if (!platform_runner || platform_runner->RunsTasksOnCurrentThread()) {
      jni_facade_->FlutterViewTeardownHybridComposition();
    } else {
      platform_runner->PostTask([jni_facade = jni_facade_]() {
        jni_facade->FlutterViewTeardownHybridComposition();
      });
    }
  }
}

}  // namespace flutter
