// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_OVERLAY_LAYER_POOL_H_
#define FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_OVERLAY_LAYER_POOL_H_

#include <Metal/Metal.h>
#include <memory>

#import <QuartzCore/QuartzCore.h>

#include "flow/surface.h"

#import "flutter/shell/platform/darwin/ios/ios_context.h"

namespace flutter {

class IOSSurface;

/// @brief Creates the Core Animation layer that an overlay renders to.
///
/// The layer is a `CAMetalLayer`, or a `FlutterMetalLayer` if enabled, configured with
/// `contents_scale` and `pixel_format`.
///
/// This doesn't use UIKit, so it may be called on any thread.
CALayer* CreateOverlayCALayer(CGFloat contents_scale, MTLPixelFormat pixel_format);

/// @brief State holder for a Flutter overlay layer.
///
/// The overlay's Flutter content is rendered to `ca_layer`. `FlutterPlatformViewsController` adds
/// `ca_layer` to the view hierarchy on the platform thread.
struct OverlayLayer {
  OverlayLayer(CALayer* ca_layer,
               std::unique_ptr<IOSSurface> ios_surface,
               std::unique_ptr<Surface> surface);

  ~OverlayLayer() = default;

  CALayer* ca_layer;
  std::unique_ptr<IOSSurface> ios_surface;
  std::unique_ptr<Surface> surface;
};

/// @brief Storage for Overlay layers across frames.
///
/// This class does not synchronize access to its layers. It must only be used on the raster thread.
class OverlayLayerPool {
 public:
  OverlayLayerPool() = default;

  ~OverlayLayerPool() = default;

  /// @brief Gets a layer from the pool if available.
  ///
  /// The layer is marked as used until [RecycleLayers] is called.
  std::shared_ptr<OverlayLayer> GetNextLayer();

  /// @brief Create a new overlay layer.
  ///
  /// `contents_scale` is the number of physical pixels per point. All layers in the pool must have
  /// the same `pixel_format`. Call [RemoveAllLayers] first in order to create layers in a different
  /// format.
  void CreateLayer(const std::shared_ptr<IOSContext>& ios_context,
                   CGFloat contents_scale,
                   MTLPixelFormat pixel_format);

  /// @brief Removes unused layers from the pool. Returns the unused layers.
  std::vector<std::shared_ptr<OverlayLayer>> RemoveUnusedLayers();

  /// @brief Removes all layers from the pool. Returns the removed layers.
  std::vector<std::shared_ptr<OverlayLayer>> RemoveAllLayers();

  /// @brief Marks the layers in the pool as available for reuse.
  void RecycleLayers();

  /// @brief The count of layers currently in the pool.
  size_t size() const;

  /// @brief The pixel format of the layers in the pool.
  ///
  /// If the pool is empty, this is the format of the last layer created, or
  /// `MTLPixelFormatInvalid` if no layer has been created.
  MTLPixelFormat pixel_format() const { return pixel_format_; }

 private:
  OverlayLayerPool(const OverlayLayerPool&) = delete;
  OverlayLayerPool& operator=(const OverlayLayerPool&) = delete;

  // The pixel format of the layers in `layers_`.
  MTLPixelFormat pixel_format_ = MTLPixelFormatInvalid;

  // The index of the entry in the layers_ vector that determines the beginning of the unused
  // layers. For example, consider the following vector:
  //  _____
  //  | 0 |
  /// |---|
  /// | 1 | <-- available_layer_index_
  /// |---|
  /// | 2 |
  /// |---|
  ///
  /// This indicates that entries starting from 1 can be reused meanwhile the entry at position 0
  /// cannot be reused.
  size_t available_layer_index_ = 0;
  std::vector<std::shared_ptr<OverlayLayer>> layers_;
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_DARWIN_IOS_FRAMEWORK_SOURCE_OVERLAY_LAYER_POOL_H_
