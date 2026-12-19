// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import UIKit

/// The Flutter content painted above a platform view.
///
/// The content is rendered to `layer`, which `IOSExternalViewEmbedder` creates on the raster
/// thread. `FlutterPlatformViewsController` displays `layer` in a view the size of the Flutter
/// view, inside a clipping view that clips it to `rect`. Resizing a layer's surface reallocates its
/// textures, so the controller resizes the clipping view when `rect` changes and leaves `layer` the
/// size of the Flutter view.
///
/// Instances are created on the raster thread and read on the platform thread. They're immutable,
/// and the raster thread doesn't touch `layer` after creating the overlay.
@objc(FlutterPlatformViewOverlay)
final class PlatformViewOverlay: NSObject, @unchecked Sendable {

  /// The layer that the Flutter content is rendered to.
  ///
  /// `IOSExternalViewEmbedder` reuses overlay layers across frames, so the controller can reuse the
  /// views it creates for each one.
  let layer: CALayer

  /// The region of the Flutter view that the Flutter content covers, in physical pixels.
  ///
  /// This is the smallest rect that contains the parts of the content that overlap this platform
  /// view or any platform view below it.
  let rect: CGRect

  @objc(initWithLayer:rect:)
  init(layer: CALayer, rect: CGRect) {
    self.layer = layer
    self.rect = rect
  }
}

/// The platform views and overlays that make up one frame, along with the closure that presents
/// the frame's Flutter content.
///
/// The raster thread builds each frame from the layer data produced by the engine, and hands it to
/// `[FlutterPlatformViewsController presentFrame:]` on the platform thread. That method updates the
/// platform views and overlays from this frame and calls `present()`.
///
/// Instances are safe to hand from the raster thread to the platform thread. These are immutable,
/// apart from whether `present()` has been called, which is main-actor isolated.
@objc(FlutterPlatformViewFrame)
final class PlatformViewFrame: NSObject, @unchecked Sendable {

  /// The platform views in the frame, in composition order.
  let layers: [FlutterPlatformViewLayer]

  /// The overlays in the frame, keyed by the ID of the platform view that each one is painted above.
  let overlays: [Int64: PlatformViewOverlay]

  /// The layers of the overlays that an earlier frame used and this frame does not.
  ///
  /// `FlutterPlatformViewsController` removes them, and the views it created for them, from the
  /// Flutter view in `presentFrame:`.
  let unusedOverlayLayers: [CALayer]

  /// The number of physical pixels per point in the frame.
  ///
  /// `FlutterPlatformViewsController` divides the rects, sizes, and transforms of the frame's layers
  /// and overlays by this to convert them from physical pixels to points.
  let devicePixelRatio: CGFloat

  /// Presents the Flutter content of the frame.
  private let presentContent: () -> Void

  /// Whether `present()` has been called.
  @MainActor private var isPresented = false

  @objc(initWithLayers:overlays:unusedOverlayLayers:devicePixelRatio:present:)
  init(
    layers: [FlutterPlatformViewLayer], overlays: [Int64: PlatformViewOverlay],
    unusedOverlayLayers: [CALayer], devicePixelRatio: CGFloat, present: @escaping () -> Void
  ) {
    self.layers = layers
    self.overlays = overlays
    self.unusedOverlayLayers = unusedOverlayLayers
    self.devicePixelRatio = devicePixelRatio
    presentContent = present
  }

  /// Presents the Flutter content of the frame.
  ///
  /// `IOSExternalViewEmbedder` encodes the GPU work for the frame's surfaces before it builds the
  /// frame. The `presentContent` closure passed to `init` submits them.
  /// `FlutterPlatformViewsController` calls this method in the same `CATransaction` in which it
  /// updates the platform views and overlays.
  ///
  /// This method must be called at most once, since submitting the same surfaces twice is an error.
  @MainActor
  func present() {
    assert(!isPresented, "A platform view frame was presented more than once.")
    guard !isPresented else {
      return
    }
    isPresented = true
    presentContent()
  }
}
