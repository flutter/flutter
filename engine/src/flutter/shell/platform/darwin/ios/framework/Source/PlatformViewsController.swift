// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import InternalFlutterSwiftCommon
import Metal
import UIKit

/// Manages the platform views embedded in a Flutter view.
///
/// This class handles the `flutter/platform_views` method channel calls that create and dispose of
/// platform views, and presents each frame produced by `IOSExternalViewEmbedder`: it adds the
/// platform views and the overlay views that display Flutter content above them to the Flutter view,
/// and orders them by the frame's composition order.
///
/// This class is main-actor isolated. `IOSExternalViewEmbedder` also reads `taskRunner` and calls
/// `flutterViewPixelFormat()` on the raster thread; both are nonisolated.
@MainActor
@objc(FlutterPlatformViewsController)
final class PlatformViewsController: NSObject {

  /// The values of the `gestureBlockingPolicy` argument of the `create` method channel call.
  private enum GestureBlockingPolicyArgument: String {
    case eager
    case waitUntilTouchesEnded
    case doNotBlockGesture
    case fallbackToPluginDefault
  }

  /// The views that display an overlay's layer.
  ///
  /// `view` hosts the layer as a sublayer, and is the size of the Flutter view. `clippingView` is
  /// the superview of `view`, and clips it to the overlay's rect. Resizing the clipping view instead
  /// of `view` keeps the size of the layer's surface unchanged between frames. Otherwise, an overlay
  /// whose size changes every frame, as in an animation, would reallocate its textures every frame.
  @MainActor
  private final class OverlayViews {
    let view: UIView
    let clippingView: UIView

    init(layer: CALayer) {
      view = UIView(frame: .zero)
      view.isUserInteractionEnabled = false
      view.layer.addSublayer(layer)

      clippingView = UIView(frame: .zero)
      clippingView.isUserInteractionEnabled = false
      clippingView.clipsToBounds = true
      clippingView.addSubview(view)
    }
  }

  /// The task runner used to post rendering tasks to the platform thread.
  ///
  /// `FlutterEngine` sets this once, when it creates its shell. `IOSExternalViewEmbedder` reads it
  /// on the raster thread to post frames to the platform thread.
  @objc nonisolated(unsafe) var taskRunner: TaskRunner?

  /// The flutter view controller.
  @objc weak var flutterViewController: (UIViewController & FlutterViewResponder)?

  /// Applies the layers of platform views in each frame to their views.
  private let mutator = PlatformViewMutator()

  private var factories: [String: FlutterPlatformViewFactory] = [:]

  /// The gesture recognizers blocking policy for each type of platform view.
  private var gestureRecognizersBlockingPoliciesByType:
    [String: FlutterPlatformViewGestureRecognizersBlockingPolicy] = [:]

  /// The platform views keyed by view ID.
  private var platformViews: [Int64: FlutterPlatformViewInfo] = [:]

  /// The IDs of views to be disposed, as requested via the `dispose` method channel call.
  ///
  /// These will be removed from the view hierarchy in `present(_:)`, in the same `CATransaction`
  /// that presents the next frame, or deferred to a later frame while the view is still in the
  /// composition order.
  private var viewsToDispose: Set<Int64> = []

  /// The composition order of the previous frame.
  private var previousCompositionOrderIds: [Int64] = []

  /// The views that display each overlay layer, keyed by the layer.
  ///
  /// `updateOverlay(_:viewId:overlayId:devicePixelRatio:)` creates the views the first time a frame
  /// includes the layer, and `removeUnusedOverlayViews(_:compositionOrder:)` removes them when a
  /// frame reports the layer as unused.
  private var overlayViews: [CALayer: OverlayViews] = [:]

  private weak var _flutterView: UIView?

  /// The layer of `flutterView`, which may be read on any thread. See `flutterViewPixelFormat()`.
  ///
  /// Weak references are safe to read concurrently with writes.
  private nonisolated(unsafe) weak var flutterViewLayer: CALayer?

  @objc override init() {
    super.init()
  }

  /// The view that displays the Flutter content, to which platform views are added as subviews.
  ///
  /// `FlutterViewController` sets this when its surface appears, and sets it to nil when the surface
  /// is destroyed.
  @objc var flutterView: UIView? {
    get {
      assert(Thread.isMainThread)
      return _flutterView
    }
    set {
      assert(Thread.isMainThread)
      if _flutterView === newValue {
        return
      }
      _flutterView = newValue
      flutterViewLayer = newValue?.layer

      // Clear the platform views' last composited layers so that they are recomposited in the next
      // frame that includes them.
      // Otherwise views would keep clips computed against the previous Flutter view.
      for info in platformViews.values {
        info.lastCompositedLayer = nil
      }
    }
  }

  /// The pixel format of `flutterView`'s Metal layer.
  ///
  /// Returns `MTLPixelFormatBGRA8Unorm` if there is no Flutter view, or its layer isn't a Metal
  /// layer.
  ///
  /// `IOSExternalViewEmbedder` creates overlay layers with this pixel format, so that they match the
  /// Flutter view. This may be called on any thread.
  @objc nonisolated func flutterViewPixelFormat() -> MTLPixelFormat {
    (flutterViewLayer as? CAMetalLayer)?.pixelFormat ?? .bgra8Unorm
  }

  // MARK: - Method channel

  /// Handler for platform view message channels.
  @objc(onMethodCall:result:)
  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "create":
      onCreate(call, result: result)
    case "dispose":
      onDispose(call, result: result)
    case "acceptGesture":
      onAcceptGesture(call, result: result)
    case "rejectGesture":
      onRejectGesture(call, result: result)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func onCreate(_ call: FlutterMethodCall, result: FlutterResult) {
    let args = call.arguments as? [String: Any] ?? [:]

    let viewId = (args["id"] as? NSNumber)?.int64Value ?? 0
    // A missing argument arrives as nil and an explicit Dart null as NSNull, neither of which can be
    // converted to a view type.
    guard let viewType = args["viewType"] as? String else {
      result(
        FlutterError(
          code: "unknown_view",
          message: "'viewType' argument must be a string to create a platform view.",
          details: nil))
      return
    }
    if platformViews[viewId] != nil {
      result(
        FlutterError(
          code: "recreating_view",
          message: "trying to create an already created view",
          details: "view id: '\(viewId)'"))
      return
    }

    guard let factory = factories[viewType] else {
      result(
        FlutterError(
          code: "unregistered_view_type",
          message:
            "A UIKitView widget is trying to create a PlatformView with an unregistered type: < \(viewType) >",
          details:
            "If you are the author of the PlatformView, make sure `registerViewFactory` is invoked.\n"
            + "See: https://docs.flutter.dev/development/platform-integration/"
            + "platform-views#on-the-platform-side-1 for more details.\n"
            + "If you are not the author of the PlatformView, make sure to call "
            + "`GeneratedPluginRegistrant.register`."))
      return
    }

    var params: Any?
    if let codec = factory.createArgsCodec?(), let paramsArgument = args["params"] {
      // The framework sends the creation params encoded by the factory's codec, as typed data.
      guard let paramsData = paramsArgument as? FlutterStandardTypedData else {
        result(
          FlutterError(
            code: "invalid_creation_params",
            message: "'params' argument must be typed data to create a platform view.",
            details: "view id: '\(viewId)'"))
        return
      }
      params = codec.decode(paramsData.data)
    }

    // Even though `createWithFrame:viewIdentifier:arguments:` and `view` are declared nonnull, some
    // plugins return nil from them. Report an error.
    guard let embeddedView = FlutterPlatformViewFactoryCreate(factory, viewId, params) else {
      reportInvalidPlatformView(
        "The FlutterPlatformViewFactory for view type '\(viewType)' returned nil from "
          + "createWithFrame:viewIdentifier:arguments:.",
        viewId: viewId, result: result)
      return
    }
    guard let platformView = FlutterPlatformViewGetView(embeddedView) else {
      reportInvalidPlatformView(
        "The FlutterPlatformView created for view type '\(viewType)' returned nil from view.",
        viewId: viewId, result: result)
      return
    }

    // Set a unique view identifier, so the platform view can be identified in unit tests.
    platformView.accessibilityIdentifier = "platform_view[\(viewId)]"

    let gestureBlockingPolicy: FlutterPlatformViewGestureRecognizersBlockingPolicy
    switch (args["gestureBlockingPolicy"] as? String).flatMap(GestureBlockingPolicyArgument.init) {
    case .doNotBlockGesture:
      gestureBlockingPolicy = FlutterPlatformViewGestureRecognizersBlockingPolicyDoNotBlockGesture
    case .eager:
      gestureBlockingPolicy = FlutterPlatformViewGestureRecognizersBlockingPolicyEager
    case .waitUntilTouchesEnded:
      gestureBlockingPolicy =
        FlutterPlatformViewGestureRecognizersBlockingPolicyWaitUntilTouchesEnded
    case .fallbackToPluginDefault:
      gestureBlockingPolicy =
        gestureRecognizersBlockingPoliciesByType[viewType]
        ?? FlutterPlatformViewGestureRecognizersBlockingPolicyEager
    case nil:
      result(
        FlutterError(
          code: "unknown_gesture_blocking_policy",
          message: "Trying to create a platform view with an unknown gesture blocking policy",
          details: "view id: '\(viewId)'"))
      return
    }

    let touchInterceptor = FlutterTouchInterceptingView(
      embeddedView: platformView,
      platformViewsController: self,
      gestureRecognizersBlockingPolicy: gestureBlockingPolicy)

    let clippingView = ChildClippingView(frame: .zero)
    clippingView.addSubview(touchInterceptor)

    platformViews[viewId] = FlutterPlatformViewInfo(
      view: embeddedView, touchInterceptor: touchInterceptor, rootView: clippingView)

    result(nil)
  }

  /// Reports an `invalid_platform_view` error for the view with ID `viewId` to `result`.
  private func reportInvalidPlatformView(
    _ message: String, viewId: Int64, result: FlutterResult
  ) {
    Logger.logError(message)
    result(
      FlutterError(
        code: "invalid_platform_view", message: message, details: "view id: '\(viewId)'"))
  }

  private func onDispose(_ call: FlutterMethodCall, result: FlutterResult) {
    let viewId = (call.arguments as? NSNumber)?.int64Value ?? 0

    if platformViews[viewId] == nil {
      result(
        FlutterError(
          code: "unknown_view",
          message: "trying to dispose an unknown",
          details: "view id: '\(viewId)'"))
      return
    }
    // Views are disposed of in the next `present(_:)`.
    viewsToDispose.insert(viewId)
    result(nil)
  }

  private func onAcceptGesture(_ call: FlutterMethodCall, result: FlutterResult) {
    guard let info = platformViewInfo(forGestureCall: call, result: result) else {
      return
    }
    info.touchInterceptor.releaseGesture()
    result(nil)
  }

  private func onRejectGesture(_ call: FlutterMethodCall, result: FlutterResult) {
    guard let info = platformViewInfo(forGestureCall: call, result: result) else {
      return
    }
    info.touchInterceptor.blockGesture()
    result(nil)
  }

  /// Returns the platform view whose ID is in the arguments of an `acceptGesture` or
  /// `rejectGesture` method call.
  ///
  /// If there is no such platform view, this method reports an error to `result` and returns nil.
  private func platformViewInfo(
    forGestureCall call: FlutterMethodCall, result: FlutterResult
  ) -> FlutterPlatformViewInfo? {
    let args = call.arguments as? [String: Any] ?? [:]
    let viewId = (args["id"] as? NSNumber)?.int64Value ?? 0

    guard let info = platformViews[viewId] else {
      result(
        FlutterError(
          code: "unknown_view",
          message: "trying to set gesture state for an unknown view",
          details: "view id: '\(viewId)'"))
      return nil
    }
    return info
  }

  // MARK: - Platform views

  /// Sets the factory used to construct embedded UI views.
  @objc(registerViewFactory:withId:gestureRecognizersBlockingPolicy:)
  func register(
    _ factory: FlutterPlatformViewFactory,
    withId factoryId: String,
    gestureRecognizersBlockingPolicy: FlutterPlatformViewGestureRecognizersBlockingPolicy
  ) {
    precondition(factories[factoryId] == nil)
    factories[factoryId] = factory
    gestureRecognizersBlockingPoliciesByType[factoryId] = gestureRecognizersBlockingPolicy
  }

  /// Returns the `FlutterTouchInterceptingView` with the provided view ID.
  ///
  /// Returns nil if there is no platform view with the provided ID.
  @objc(flutterTouchInterceptingViewForId:)
  func flutterTouchInterceptingView(forId viewId: Int64) -> FlutterTouchInterceptingView? {
    platformViews[viewId]?.touchInterceptor
  }

  /// Returns the `FlutterPlatformView`'s `view` object associated with the view ID.
  ///
  /// Returns nil if there is no platform view with the provided ID.
  @objc(platformViewForId:)
  func platformView(forId viewId: Int64) -> UIView? {
    flutterTouchInterceptingView(forId: viewId)?.embeddedView()
  }

  /// Returns the platform view ID if the platform view (or any of its descendant views) is the
  /// first responder.
  ///
  /// Returns -1 if no such platform view is found.
  @objc func firstResponderPlatformViewId() -> Int {
    for (viewId, info) in platformViews
    where info.rootView.flt_hasFirstResponderInViewHierarchySubtree {
      return Int(viewId)
    }
    return -1
  }

  /// The composition order from the previous frame.
  @objc var previousCompositionOrder: [NSNumber] {
    previousCompositionOrderIds.map { NSNumber(value: $0) }
  }

  /// Discards all platform view instances and removes their views from the Flutter view.
  ///
  /// `PlatformViewIOS::OnPreEngineRestart` calls this on the platform thread during hot restart.
  ///
  /// This method doesn't clear the state of the frame being built (composition order, slices,
  /// composition params, visited views). That state is managed by `IOSExternalViewEmbedder` on the
  /// raster thread and is cleared in `IOSExternalViewEmbedder::PrepareFlutterView` at the start of
  /// the next frame.
  @objc func reset() {
    // `platformViews` must only be modified on the platform thread.
    taskRunner?.runNowOrPostTask { [self] in
      MainActor.assumeIsolated {
        for info in platformViews.values {
          info.rootView.removeFromSuperview()
        }
        platformViews.removeAll()
        previousCompositionOrderIds.removeAll()

        // Discard any pending disposals, since their views were removed above.
        // If we don't do this, `present(_:)` would incorrectly dispose a view created with the same
        // ID after the hot restart.
        viewsToDispose.removeAll()
      }
    }
  }

  // MARK: - Frames

  /// Sets the intrinsic content size of the Flutter view to `frameSize`.
  ///
  /// Does nothing if there is no Flutter view.
  @objc func performResize(_ frameSize: CGSize) {
    Tracing.withTrace("PlatformViewsController::PerformResize") {
      assert(Thread.isMainThread)
      (flutterView as? FlutterView)?.setIntrinsicContentSize(frameSize)
    }
  }

  /// Updates the buffers and mutates the platform views in a `CATransaction` on the platform thread.
  ///
  /// This method composites only the platform views whose layers in `frame` differ from the layers
  /// they were last composited with.
  ///
  /// If there is no Flutter view, this method submits the frame's surfaces but doesn't add any views
  /// to the view hierarchy. Setting `flutterView` clears the platform views' last composited layers,
  /// so the next frame composites all of them.
  @objc(presentFrame:)
  func present(_ frame: FlutterPlatformViewFrame) {
    Tracing.withTrace("PlatformViewsController::PerformSubmit") {
      presentWithoutTracing(frame)
    }
  }

  private func presentWithoutTracing(_ frame: FlutterPlatformViewFrame) {
    assert(Thread.isMainThread)

    let compositionOrder = frame.layers.map { $0.viewId }

    CATransaction.begin()

    // Configure Flutter overlay views.
    var overlayId: Int64 = 0
    for layer in frame.layers {
      guard let overlay = frame.overlays[NSNumber(value: layer.viewId)] else {
        continue
      }
      updateOverlay(
        overlay, viewId: layer.viewId, overlayId: overlayId,
        devicePixelRatio: frame.devicePixelRatio)
      overlayId += 1
    }

    // Dispose unused Flutter Views.
    for view in computeViewsToDispose(compositionOrder: compositionOrder) {
      view.removeFromSuperview()
    }

    // Composite Platform Views.
    for layer in frame.layers {
      let info = platformViews[layer.viewId]
      // Recomposite only the views whose layers changed since they were last composited.
      if info?.lastCompositedLayer == layer {
        continue
      }
      compositeLayer(layer, devicePixelRatio: frame.devicePixelRatio)
      info?.lastCompositedLayer = layer
    }

    // Present callbacks.
    frame.present()

    // If a layer was allocated in the previous frame, but it's not used in the current frame,
    // then it can be removed from the scene.
    removeUnusedOverlayViews(frame.unusedOverlayLayers, compositionOrder: compositionOrder)

    // Organize the layers by their z indexes.
    bringOverlaysIntoView(frame.overlays, compositionOrder: compositionOrder)

    CATransaction.commit()
  }

  /// Composites the platform view described by `layer`.
  ///
  /// This method sets the frames of the view's `ChildClippingView` and
  /// `FlutterTouchInterceptingView`, then applies the layer's mutations.
  ///
  /// It divides by `devicePixelRatio` to convert the layer from physical pixels to points.
  @objc(compositeLayer:devicePixelRatio:)
  func compositeLayer(_ layer: FlutterPlatformViewLayer, devicePixelRatio: CGFloat) {
    // The platform view may have been discarded by `reset` while this frame was in flight.
    guard let platformView = platformViews[layer.viewId] else {
      return
    }
    mutator.apply(
      layer, to: platformView, flutterView: flutterView, devicePixelRatio: devicePixelRatio)
  }

  /// Sets the frames and accessibility identifiers of the views that display `overlay`, creating
  /// them if this is the first frame that includes `overlay.layer`.
  ///
  /// `viewId` is the ID of the platform view above which the overlay is painted, and `overlayId` is
  /// the index of the overlay within the overlays in the frame.
  ///
  /// This method divides by `devicePixelRatio` to convert the overlay's rect from physical pixels to
  /// points.
  private func updateOverlay(
    _ overlay: FlutterPlatformViewOverlay, viewId: Int64, overlayId: Int64,
    devicePixelRatio: CGFloat
  ) {
    let views: OverlayViews
    if let existingViews = overlayViews[overlay.layer] {
      views = existingViews
    } else {
      views = OverlayViews(layer: overlay.layer)
      overlayViews[overlay.layer] = views
    }

    // Set the size of the clipping view, which clips the overlay view to `overlay.rect`.
    let rect = overlay.rect
    views.clippingView.frame = CGRect(
      x: rect.origin.x / devicePixelRatio, y: rect.origin.y / devicePixelRatio,
      width: rect.size.width / devicePixelRatio, height: rect.size.height / devicePixelRatio)

    // Set a unique view identifier.
    // This allows the clipping view to be identified in XCUITests.
    views.clippingView.accessibilityIdentifier = "platform_view[\(viewId)].overlay[\(overlayId)]"

    // Make the overlay view the size of the Flutter view, and line it up with the Flutter view.
    if let flutterView {
      views.view.frame = flutterView.convert(flutterView.bounds, to: views.clippingView)
    } else {
      views.view.frame = .zero
    }

    // Set a unique view identifier.
    // This allows the overlay view to be identified in XCUITests.
    views.view.accessibilityIdentifier = "platform_view[\(viewId)].overlay_view[\(overlayId)]"

    // Make the overlay layer fill the overlay view, at the frame's scale. `IOSExternalViewEmbedder`
    // reuses overlay layers across frames, so the device pixel ratio may have changed since the
    // layer was created.
    //
    // The layer isn't the backing layer of a view, so Core Animation animates changes to it unless
    // actions are disabled.
    let layer = overlay.layer
    let bounds = views.view.bounds
    if layer.frame != bounds || layer.contentsScale != devicePixelRatio {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      layer.frame = bounds
      layer.contentsScale = devicePixelRatio
      layer.rasterizationScale = devicePixelRatio
      CATransaction.commit()
    }
  }

  /// Appends the overlay views and platform views to the Flutter view, and sets their z order based
  /// on the composition order.
  private func bringOverlaysIntoView(
    _ overlays: [NSNumber: FlutterPlatformViewOverlay], compositionOrder: [Int64]
  ) {
    guard let flutterView else {
      return
    }

    previousCompositionOrderIds = compositionOrder
    var desiredPlatformSubviews: [UIView] = []
    for platformViewId in compositionOrder {
      if let platformViewRoot = platformViews[platformViewId]?.rootView {
        desiredPlatformSubviews.append(platformViewRoot)
      }

      if let overlay = overlays[NSNumber(value: platformViewId)],
        let overlayClippingView = overlayViews[overlay.layer]?.clippingView
      {
        desiredPlatformSubviews.append(overlayClippingView)
      }
    }

    let desiredPlatformSubviewsSet = Set(desiredPlatformSubviews)
    let existingPlatformSubviews = flutterView.subviews.filter {
      desiredPlatformSubviewsSet.contains($0)
    }

    // Manipulate view hierarchy only if needed, to address a performance issue where
    // this method is called even when view hierarchy stays the same.
    // See: https://github.com/flutter/flutter/issues/121833
    // TODO(hellohuanlin): investigate if it is possible to skip unnecessary bringOverlaysIntoView.
    if desiredPlatformSubviews != existingPlatformSubviews {
      for subview in desiredPlatformSubviews {
        // `addSubview` will automatically reorder subview if it is already added.
        flutterView.addSubview(subview)
      }
    }
  }

  /// Removes the views of `unusedOverlayLayers`, and platform views that aren't needed in the
  /// current frame.
  private func removeUnusedOverlayViews(_ unusedOverlayLayers: [CALayer], compositionOrder: [Int64])
  {
    for layer in unusedOverlayLayers {
      overlayViews[layer]?.clippingView.removeFromSuperview()
      layer.removeFromSuperlayer()
      overlayViews[layer] = nil
    }

    // Remove unused platform views.
    for viewId in previousCompositionOrderIds where !compositionOrder.contains(viewId) {
      let info = platformViews[viewId]
      info?.rootView.removeFromSuperview()
      // Clear the layer so that the view is composited in the next frame that includes it.
      info?.lastCompositedLayer = nil
    }
  }

  /// Returns the views to be disposed (as requested via the `dispose` method channel call) and
  /// removes them from `platformViews`. Any views still in `compositionOrder` are not returned,
  /// but are instead kept in `viewsToDispose` for disposal on a later call.
  private func computeViewsToDispose(compositionOrder: [Int64]) -> [UIView] {
    guard !viewsToDispose.isEmpty else {
      return []
    }

    var views: [UIView] = []
    var viewsToDelayDispose: Set<Int64> = []
    for viewId in viewsToDispose {
      if compositionOrder.contains(viewId) {
        viewsToDelayDispose.insert(viewId)
        continue
      }
      if let rootView = platformViews[viewId]?.rootView {
        views.append(rootView)
      }
      platformViews.removeValue(forKey: viewId)
    }
    viewsToDispose = viewsToDelayDispose
    return views
  }
}
