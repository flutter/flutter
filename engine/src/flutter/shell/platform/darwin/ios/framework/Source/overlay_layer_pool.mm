// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/darwin/ios/framework/Source/overlay_layer_pool.h"

#include <utility>

#include "flutter/fml/platform/darwin/cf_utils.h"
#import "flutter/shell/platform/darwin/common/framework/Headers/FlutterMacros.h"
#import "flutter/shell/platform/darwin/ios/ios_surface.h"
#import "flutter/shell/platform/darwin/ios/rendering_api_selection.h"

FLUTTER_ASSERT_ARC

namespace flutter {

CALayer* CreateOverlayCALayer(CGFloat contents_scale, MTLPixelFormat pixel_format) {
  // Use an explicit transaction, since this may be called on a thread other than the main thread.
  [CATransaction begin];
  [CATransaction setDisableActions:YES];
  CALayer* layer = [[GetCoreAnimationLayerClass() alloc] init];
  layer.opaque = NO;
  layer.allowsGroupOpacity = NO;
  layer.contentsScale = contents_scale;
  layer.rasterizationScale = contents_scale;
  if ([layer isKindOfClass:[CAMetalLayer class]]) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunguarded-availability-new"
    CAMetalLayer* metal_layer = (CAMetalLayer*)layer;
#pragma clang diagnostic pop
    metal_layer.pixelFormat = pixel_format;
    if (pixel_format == MTLPixelFormatRGBA16Float || pixel_format == MTLPixelFormatBGRA10_XR) {
      fml::CFRef<CGColorSpaceRef> color_space(
          CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB));
      metal_layer.colorspace = color_space;
    }
  }
  [CATransaction commit];
  return layer;
}

OverlayLayer::OverlayLayer(CALayer* ca_layer,
                           std::unique_ptr<IOSSurface> ios_surface,
                           std::unique_ptr<Surface> surface)
    : ca_layer(ca_layer), ios_surface(std::move(ios_surface)), surface(std::move(surface)) {};

// OverlayLayerPool
////////////////////////////////////////////////////////

std::shared_ptr<OverlayLayer> OverlayLayerPool::GetNextLayer() {
  std::shared_ptr<OverlayLayer> result;
  if (available_layer_index_ < layers_.size()) {
    result = layers_[available_layer_index_];
    available_layer_index_++;
  }

  return result;
}

void OverlayLayerPool::CreateLayer(const std::shared_ptr<IOSContext>& ios_context,
                                   CGFloat contents_scale,
                                   MTLPixelFormat pixel_format) {
  // All layers in the pool must have the same pixel format.
  // `IOSExternalViewEmbedder` calls `RemoveAllLayers` when the Flutter view's format changes.
  FML_DCHECK(layers_.empty() || pixel_format_ == pixel_format);
  pixel_format_ = pixel_format;
  CALayer* ca_layer = CreateOverlayCALayer(contents_scale, pixel_format);
  std::unique_ptr<IOSSurface> ios_surface = IOSSurface::Create(ios_context, ca_layer);
  std::unique_ptr<Surface> surface = ios_surface->CreateGPUSurface();
  layers_.push_back(
      std::make_shared<OverlayLayer>(ca_layer, std::move(ios_surface), std::move(surface)));
}

void OverlayLayerPool::RecycleLayers() {
  available_layer_index_ = 0;
}

std::vector<std::shared_ptr<OverlayLayer>> OverlayLayerPool::RemoveUnusedLayers() {
  std::vector<std::shared_ptr<OverlayLayer>> results;
  for (size_t i = available_layer_index_; i < layers_.size(); i++) {
    results.push_back(layers_[i]);
  }
  // Leave at least one overlay layer, to work around cases where scrolling
  // platform views under an app bar continually adds and removes an
  // overlay layer. This logic could be removed if https://github.com/flutter/flutter/issues/150646
  // is fixed.
  static constexpr size_t kLeakLayerCount = 1;
  size_t erase_offset = std::max(available_layer_index_, kLeakLayerCount);
  if (erase_offset < layers_.size()) {
    layers_.erase(layers_.begin() + erase_offset, layers_.end());
  }
  return results;
}

std::vector<std::shared_ptr<OverlayLayer>> OverlayLayerPool::RemoveAllLayers() {
  std::vector<std::shared_ptr<OverlayLayer>> results = std::exchange(layers_, {});
  available_layer_index_ = 0;
  return results;
}

size_t OverlayLayerPool::size() const {
  return layers_.size();
}

}  // namespace flutter
