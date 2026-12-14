// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import UIKit

/// The views that make up an embedded platform view. These consist of the plugin-provided view,
/// the touch interceptor wrapper view, and the clipping view at the root of the hierarchy.
///
/// This class is main-actor isolated, since it holds views.
@MainActor
final class PlatformViewInfo {
  /// The platform view created by the plugin's factory.
  ///
  /// Nothing reads this. It keeps the plugin's object alive as long as its view.
  let view: any FlutterPlatformView

  /// The view that wraps `view.view()` and intercepts its touches.
  let touchInterceptor: FlutterTouchInterceptingView

  /// The view at the root of the platform view's hierarchy, which clips it.
  let rootView: UIView

  /// The layer that this platform view was last composited with.
  ///
  /// `PlatformViewsController` composites the platform view in `present(_:)` only if its layer in
  /// the frame differs from this one.
  ///
  /// This value is nil for a new platform view. The controller also sets it to nil in the following
  /// cases, so that the platform view is composited in the next frame that includes it:
  /// * when the platform view is removed from the Flutter view
  /// * when the Flutter view changes
  var lastCompositedLayer: FlutterPlatformViewLayer?

  init(
    view: any FlutterPlatformView, touchInterceptor: FlutterTouchInterceptingView,
    rootView: UIView
  ) {
    self.view = view
    self.touchInterceptor = touchInterceptor
    self.rootView = rootView
  }
}
