// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "flutter/shell/platform/darwin/ios/ios_external_view_embedder.h"
#include "fml/task_runner.h"

#include <iterator>

#include "flutter/common/constants.h"
#include "flutter/flow/surface_frame.h"
#include "flutter/flow/view_slicer.h"
#include "flutter/fml/make_copyable.h"
#include "flutter/fml/trace_event.h"
#import "flutter/shell/platform/darwin/ios/InternalFlutterSwift/InternalFlutterSwift.h"
#import "flutter/shell/platform/darwin/ios/framework/Source/FlutterPlatformViewFrame.h"
#include "flutter/shell/platform/darwin/ios/framework/Source/overlay_layer_pool.h"
#import "flutter/shell/platform/darwin/ios/ios_surface.h"
#import "flutter/shell/platform/darwin/ios/platform_view_layer_conversion.h"

FLUTTER_ASSERT_ARC

namespace flutter {

IOSExternalViewEmbedder::IOSExternalViewEmbedder(
    __weak FlutterPlatformViewsController* platform_views_controller,
    const std::shared_ptr<IOSContext>& context,
    fml::RefPtr<fml::TaskRunner> platform_task_runner,
    fml::RefPtr<fml::TaskRunner> raster_task_runner)
    : platform_views_controller_(platform_views_controller),
      ios_context_(context),
      platform_task_runner_(std::move(platform_task_runner)),
      raster_task_runner_(std::move(raster_task_runner)) {
  FML_CHECK(ios_context_);
  FML_CHECK(platform_task_runner_);
  FML_CHECK(raster_task_runner_);
}

IOSExternalViewEmbedder::~IOSExternalViewEmbedder() = default;

void IOSExternalViewEmbedder::SetFlutterViewPixelFormat(MTLPixelFormat pixel_format) {
  FML_DCHECK(raster_task_runner_->RunsTasksOnCurrentThread());
  flutter_view_pixel_format_ = pixel_format;
}

// |ExternalViewEmbedder|
DlCanvas* IOSExternalViewEmbedder::GetRootCanvas() {
  // On iOS, the root surface is created from the on-screen render target. Only the surfaces for the
  // various overlays are controlled by this class.
  return nullptr;
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::CancelFrame() {
  TRACE_EVENT0("flutter", "IOSExternalViewEmbedder::CancelFrame");
  ResetFrameState();
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::BeginFrame(
    GrDirectContext* context,
    const fml::RefPtr<fml::RasterThreadMerger>& raster_thread_merger) {}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::PrepareFlutterView(DlISize frame_size, double device_pixel_ratio) {
  FML_DCHECK(device_pixel_ratio > 0);
  ResetFrameState();
  frame_size_ = frame_size;
  device_pixel_ratio_ = device_pixel_ratio;
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::PrerollCompositeEmbeddedView(
    int64_t view_id,
    std::unique_ptr<EmbeddedViewParams> params) {
  TRACE_EVENT0("flutter", "IOSExternalViewEmbedder::PrerollCompositeEmbeddedView");
  DlRect view_bounds = DlRect::MakeSize(frame_size_);
  slices_.insert_or_assign(view_id, std::make_unique<DisplayListEmbedderViewSlice>(view_bounds));

  composition_order_.push_back(view_id);
  composition_params_[view_id] = std::move(*params);
}

// |ExternalViewEmbedder|
DlCanvas* IOSExternalViewEmbedder::CompositeEmbeddedView(int64_t view_id) {
  TRACE_EVENT0("flutter", "IOSExternalViewEmbedder::CompositeEmbeddedView");
  FML_DCHECK(slices_.find(view_id) != slices_.end());
  return slices_[view_id]->canvas();
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::SubmitFlutterView(
    int64_t flutter_view_id,
    GrDirectContext* context,
    const std::shared_ptr<impeller::AiksContext>& aiks_context,
    std::unique_ptr<SurfaceFrame> frame) {
  TRACE_EVENT0("flutter", "IOSExternalViewEmbedder::SubmitFlutterView");

  // TODO(dkwingsmt): This class only supports rendering into the implicit view.
  // Properly support multi-view in the future.
  FML_DCHECK(flutter_view_id == kFlutterImplicitViewId);
  // `layer_pool_` isn't synchronized, so it must only be used on the raster thread.
  FML_DCHECK(raster_task_runner_->RunsTasksOnCurrentThread());
  FML_CHECK(platform_views_controller_);
  SubmitFrame(std::move(frame));
  TRACE_EVENT0("flutter", "IOSExternalViewEmbedder::DidSubmitFrame");
}

// |ExternalViewEmbedder|
bool IOSExternalViewEmbedder::SupportsDynamicThreadMerging() {
  return false;
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::PushFilterToVisitedPlatformViews(
    const std::shared_ptr<DlImageFilter>& filter,
    const DlRect& filter_rect) {
  for (int64_t id : visited_platform_views_) {
    composition_params_[id].PushImageFilter(filter, filter_rect);
  }
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::PushVisitedPlatformView(int64_t view_id) {
  visited_platform_views_.push_back(view_id);
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::PushClipRectToVisitedPlatformViews(const DlRect& clip_rect) {
  for (int64_t id : visited_platform_views_) {
    composition_params_[id].PushPlatformViewClipRect(clip_rect);
  }
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::PushClipRRectToVisitedPlatformViews(const DlRoundRect& clip_rrect) {
  for (int64_t id : visited_platform_views_) {
    composition_params_[id].PushPlatformViewClipRRect(clip_rrect);
  }
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::PushClipRSuperellipseToVisitedPlatformViews(
    const DlRoundSuperellipse& clip_rse) {
  for (int64_t id : visited_platform_views_) {
    composition_params_[id].PushPlatformViewClipRSuperellipse(clip_rse);
  }
}

// |ExternalViewEmbedder|
void IOSExternalViewEmbedder::PushClipPathToVisitedPlatformViews(const DlPath& clip_path) {
  for (int64_t id : visited_platform_views_) {
    composition_params_[id].PushPlatformViewClipPath(clip_path);
  }
}

void IOSExternalViewEmbedder::SubmitFrame(std::unique_ptr<SurfaceFrame> background_frame) {
  TRACE_EVENT0("flutter", "PlatformViewsController::SubmitFrame");
  FlutterPlatformViewsController* controller = platform_views_controller_;

  // No platform views to render when neither this frame nor the previous one had any.
  if (composition_order_.empty() && !had_platform_views_) {
    // The Flutter view may still need to be resized.
    __weak FlutterPlatformViewsController* weak_controller = controller;
    CGSize frame_size = CGSizeMake(frame_size_.width, frame_size_.height);
    fml::TaskRunner::RunNowOrPostTask(platform_task_runner_, [weak_controller, frame_size]() {
      [weak_controller performResize:frame_size];
    });

    background_frame->Submit();
    return;
  }
  had_platform_views_ = !composition_order_.empty();

  NSMutableArray<FlutterPlatformViewLayer*>* layers =
      [NSMutableArray arrayWithCapacity:composition_order_.size()];
  NSMutableDictionary<NSNumber*, FlutterPlatformViewOverlay*>* overlays =
      [NSMutableDictionary dictionary];
  std::vector<std::shared_ptr<OverlayLayer>> used_layers;
  std::vector<std::unique_ptr<SurfaceFrame>> surface_frames;
  surface_frames.reserve(composition_order_.size());
  std::unordered_map<int64_t, DlRect> view_rects;

  for (int64_t view_id : composition_order_) {
    const EmbeddedViewParams& params = composition_params_.at(view_id);
    view_rects[view_id] = params.finalBoundingRect();
    [layers
        addObject:GetPlatformViewLayerFromEmbeddedViewParams(view_id, params, device_pixel_ratio_)];
  }

  std::unordered_map<int64_t, DlRect> overlay_layers =
      SliceViews(background_frame->Canvas(), composition_order_, slices_, view_rects);

  size_t required_overlay_layers = 0;
  for (int64_t view_id : composition_order_) {
    std::unordered_map<int64_t, DlRect>::const_iterator overlay = overlay_layers.find(view_id);
    if (overlay == overlay_layers.end()) {
      continue;
    }
    required_overlay_layers++;
  }

  // Remove the overlay layers if the Flutter view's pixel format has changed, in order to create
  // new ones in the new format. The format changes if the Flutter view's surface is recreated after
  // its layer's format changes.
  //
  // TODO(cbracken): https://github.com/flutter/flutter/issues/189373
  //
  // Onece we're back on CAMetalLayer, update the format directly on the layers.
  // We can't do that today since FlutterMetalLayer bakes the pixel format into its IOSurfaces when
  // it creates them, and only drops them on a drawable size change.
  //
  // This is rare (e.g. moving the window to an external display) so the cost of recreating them is
  // negligible.
  std::vector<std::shared_ptr<OverlayLayer>> stale_layers;
  if (layer_pool_.size() > 0 && layer_pool_.pixel_format() != flutter_view_pixel_format_) {
    stale_layers = layer_pool_.RemoveAllLayers();
  }

  // Add any overlay layers this frame needs that aren't already in the pool.
  CreateMissingOverlays(required_overlay_layers);

  for (int64_t view_id : composition_order_) {
    std::unordered_map<int64_t, DlRect>::const_iterator overlay = overlay_layers.find(view_id);
    if (overlay == overlay_layers.end()) {
      continue;
    }
    std::shared_ptr<OverlayLayer> layer = layer_pool_.GetNextLayer();
    if (!layer) {
      continue;
    }

    std::unique_ptr<SurfaceFrame> frame = layer->surface->AcquireFrame(frame_size_);
    // If frame is null, AcquireFrame already printed out an error message.
    if (!frame) {
      continue;
    }
    DlCanvas* overlay_canvas = frame->Canvas();
    int restore_count = overlay_canvas->GetSaveCount();
    overlay_canvas->Save();
    overlay_canvas->ClipRect(overlay->second);
    overlay_canvas->Clear(DlColor::kTransparent());
    slices_[view_id]->render_into(overlay_canvas);
    overlay_canvas->RestoreToCount(restore_count);

    // This flutter view is never the last in a frame, since we always submit the
    // underlay view last.
    frame->set_submit_info({.frame_boundary = false, .present_with_transaction = true});
    frame->Encode();
    const DlRect& rect = overlay->second;
    overlays[@(view_id)] = [[FlutterPlatformViewOverlay alloc]
        initWithLayer:layer->ca_layer
                 rect:CGRectMake(rect.GetX(), rect.GetY(), rect.GetWidth(), rect.GetHeight())];
    used_layers.push_back(layer);
    surface_frames.push_back(std::move(frame));
  }

  auto previous_submit_info = background_frame->submit_info();
  background_frame->set_submit_info({
      .frame_damage = previous_submit_info.frame_damage,
      .buffer_damage = previous_submit_info.buffer_damage,
      .present_with_transaction = true,
  });
  background_frame->Encode();
  surface_frames.push_back(std::move(background_frame));

  // Mark all layers as available, so they can be used in the next frame.
  std::vector<std::shared_ptr<OverlayLayer>> unused_layers = layer_pool_.RemoveUnusedLayers();
  layer_pool_.RecycleLayers();

  // Report the removed layers as unused so that the platform views controller removes their views.
  unused_layers.insert(unused_layers.end(), std::make_move_iterator(stale_layers.begin()),
                       std::make_move_iterator(stale_layers.end()));

  NSMutableArray<CALayer*>* unused_overlay_layers =
      [NSMutableArray arrayWithCapacity:unused_layers.size()];
  for (const std::shared_ptr<OverlayLayer>& layer : unused_layers) {
    [unused_overlay_layers addObject:layer->ca_layer];
  }

  // The block holds the overlay layers so that their surfaces are not destroyed before the frame
  // has been presented.
  auto submit_surface_frames = fml::MakeCopyable([surface_frames = std::move(surface_frames),  //
                                                  used_layers = std::move(used_layers),        //
                                                  unused_layers = std::move(unused_layers)]() {
    for (const auto& frame : surface_frames) {
      frame->Submit();
    }
  });
  FlutterPlatformViewFrame* frame =
      [[FlutterPlatformViewFrame alloc] initWithLayers:layers
                                              overlays:overlays
                                   unusedOverlayLayers:unused_overlay_layers
                                      devicePixelRatio:device_pixel_ratio_
                                               present:^{
                                                 submit_surface_frames();
                                               }];

  fml::TaskRunner::RunNowOrPostTask(platform_task_runner_,
                                    [controller, frame]() { [controller presentFrame:frame]; });
}

void IOSExternalViewEmbedder::CreateMissingOverlays(size_t required_overlay_layers) {
  TRACE_EVENT0("flutter", "PlatformViewsController::CreateMissingLayers");

  if (required_overlay_layers <= layer_pool_.size()) {
    return;
  }
  size_t missing_layer_count = required_overlay_layers - layer_pool_.size();

  for (size_t i = 0; i < missing_layer_count; i++) {
    layer_pool_.CreateLayer(ios_context_, device_pixel_ratio_, flutter_view_pixel_format_);
  }
}

void IOSExternalViewEmbedder::ResetFrameState() {
  slices_.clear();
  composition_order_.clear();
  composition_params_.clear();
  visited_platform_views_.clear();
}

}  // namespace flutter
