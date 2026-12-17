// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Testing
import UIKit

@testable import InternalFlutterSwift

// The Swift names of the types under test that are still implemented in Objective-C.
private typealias PlatformViewLayer = FlutterPlatformViewLayer
private typealias PlatformViewMutationInfo = FlutterPlatformViewMutationInfo

/// A platform view that returns a plain view.
private final class FakePlatformView: NSObject, FlutterPlatformView {
  private let embeddedView = UIView()

  func view() -> UIView {
    embeddedView
  }
}

/// Creates the mutations that the tests apply.
private enum Mutation {
  static func opacity(_ opacity: Double) -> PlatformViewMutationInfo {
    .mutation(withOpacity: opacity)
  }

  static func clipRect(_ rect: CGRect) -> PlatformViewMutationInfo {
    .mutation(withClipRect: rect)
  }

  static func clipRoundedRect(_ rect: CGRect, radius: CGFloat) -> PlatformViewMutationInfo {
    .mutation(withClipRoundedRect: rect, radii: cornerRadii(radius))
  }

  static func clipPath(_ path: CGPath) -> PlatformViewMutationInfo {
    .mutation(withClipPath: path)
  }

  static func transform(_ transform: CATransform3D) -> PlatformViewMutationInfo {
    .mutation(with: transform)
  }

  static func backdropFilter(_ rect: CGRect, blurSigmaX: Double, blurSigmaY: Double)
    -> PlatformViewMutationInfo
  {
    .mutation(withBackdropFilterRect: rect, blurSigmaX: blurSigmaX, blurSigmaY: blurSigmaY)
  }

  static func backdropClipRect(_ rect: CGRect) -> PlatformViewMutationInfo {
    .mutation(withBackdropClipRect: rect)
  }

  static func backdropClipRoundedRect(_ rect: CGRect, radius: CGFloat) -> PlatformViewMutationInfo {
    .mutation(withBackdropClipRoundedRect: rect, radii: cornerRadii(radius))
  }

  static func backdropClipRoundedSuperellipse(_ rect: CGRect, radius: CGFloat)
    -> PlatformViewMutationInfo
  {
    .mutation(withBackdropClipRoundedSuperellipse: rect, radii: cornerRadii(radius))
  }

  static func backdropClipPath(_ path: CGPath) -> PlatformViewMutationInfo {
    .mutation(withBackdropClipPath: path)
  }

  private static func cornerRadii(_ radius: CGFloat) -> FlutterPlatformViewCornerRadii {
    let size = CGSize(width: radius, height: radius)
    return FlutterPlatformViewCornerRadii(
      topLeft: size, topRight: size, bottomRight: size, bottomLeft: size)
  }
}

/// A platform view's views, arranged as `PlatformViewsController` arranges them: a touch
/// interceptor in a `ChildClippingView`, in a Flutter view.
@MainActor
private struct PlatformViewHierarchy {
  let flutterView = UIView(frame: CGRect(x: 0, y: 0, width: 100, height: 100))
  let clipView = ChildClippingView(frame: .zero)
  /// Kept alive here, since the touch interceptor holds it weakly.
  let platformViewsController = PlatformViewsController()
  let touchInterceptor: TouchInterceptingView
  let info: PlatformViewInfo

  init() {
    touchInterceptor = TouchInterceptingView(
      embeddedView: UIView(), platformViewsController: platformViewsController,
      gestureRecognizersBlockingPolicy: FlutterPlatformViewGestureRecognizersBlockingPolicyEager)
    clipView.addSubview(touchInterceptor)
    flutterView.addSubview(clipView)
    info = PlatformViewInfo(
      view: FakePlatformView(), touchInterceptor: touchInterceptor, rootView: clipView)
  }

  /// The visual effect views that the clip view's backdrop filters added, in filter order.
  var backdropFilterViews: [UIVisualEffectView] {
    clipView.backdropFilterSubviews
  }
}

/// Returns the blur radius of the Gaussian blur filter in `visualEffectView`'s backdrop view.
private func blurRadius(of visualEffectView: UIVisualEffectView) -> Double? {
  let backdropView = visualEffectView.subviews.first {
    NSStringFromClass(type(of: $0)).hasSuffix("BackdropView")
  }
  let filters = backdropView?.layer.filters?.compactMap { $0 as? NSObject } ?? []
  let gaussianBlur = filters.first { ($0.value(forKey: "name") as? String) == "gaussianBlur" }
  return (gaussianBlur?.value(forKey: "inputRadius") as? NSNumber)?.doubleValue
}

/// Makes `PlatformViewFilter` behave as if `UIVisualEffectView`'s private implementation has
/// changed, so that it can't create filters until `PlatformViewFilter.resetPreparation()` is called.
///
/// Returns whether it worked, so that tests fail clearly if a change to `UIVisualEffectView` stops
/// it from working.
@MainActor
private func breakPlatformViewFilter() -> Bool {
  PlatformViewFilter.resetPreparation()
  let visualEffectView = UIVisualEffectView(effect: UIBlurEffect(style: .light))
  let backdropView = visualEffectView.subviews.first {
    NSStringFromClass(type(of: $0)).hasSuffix("BackdropView")
  }
  let filters = backdropView?.layer.filters?.compactMap { $0 as? NSObject } ?? []
  let gaussianBlur = filters.first { ($0.value(forKey: "name") as? String) == "gaussianBlur" }
  gaussianBlur?.setValue("notGaussianBlur", forKey: "name")
  // Creating a filter caches what it finds in the visual effect view.
  let filter = PlatformViewFilter(
    frame: .zero, blurRadius: 1, cornerRadius: 0, isRoundedSuperellipse: false,
    visualEffectView: visualEffectView)
  return filter == nil
}

/// Tests that apply layers to a platform view's views with `PlatformViewMutator`.
///
/// `PlatformViewFilter` caches what it finds in `UIVisualEffectView`'s private implementation. The
/// tests reset the cache before they start, and any test that breaks it resets it when it finishes,
/// so that other tests can create filters.
@MainActor
@Suite(.serialized) struct PlatformViewMutatorTests {

  /// The device pixel ratio that the tests apply layers with.
  private let devicePixelRatio: CGFloat = 2

  /// The platform view's bounding rect, in physical pixels: 40×30 points at (10, 15).
  private let boundingRect = CGRect(x: 20, y: 30, width: 80, height: 60)

  /// The layer tree always starts the mutations with a scale by the device pixel ratio.
  private var screenScale: PlatformViewMutationInfo {
    Mutation.transform(CATransform3DMakeScale(devicePixelRatio, devicePixelRatio, 1))
  }

  /// A rect that covers the whole platform view, in physical pixels.
  private let coveringRect = CGRect(x: 0, y: 0, width: 200, height: 200)

  private let mutator = PlatformViewMutator()
  private let views = PlatformViewHierarchy()

  init() {
    PlatformViewFilter.resetPreparation()
  }

  /// Applies a layer with `mutations` to `views`.
  private func apply(_ mutations: [PlatformViewMutationInfo], attached: Bool = true) {
    let layer = PlatformViewLayer(
      viewId: 0, boundingRect: boundingRect, size: boundingRect.size, mutations: mutations)
    mutator.apply(
      layer, to: views.info, flutterView: attached ? views.flutterView : nil,
      devicePixelRatio: devicePixelRatio)
  }

  /// Verifies that the clip view's frame is the bounding rect, and the touch interceptor's size is
  /// the layer's size, both in points.
  @Test func setsFramesInPoints() {
    apply([screenScale])

    #expect(views.clipView.frame == CGRect(x: 10, y: 15, width: 40, height: 30))
    #expect(views.touchInterceptor.bounds == CGRect(x: 0, y: 0, width: 40, height: 30))
  }

  /// Verifies that the transforms are combined innermost first, then converted to points and
  /// offset by the clip view's origin, around the touch interceptor's top left corner.
  @Test func appliesTransformsInPointsRelativeToTheClipView() {
    apply([screenScale, Mutation.transform(CATransform3DMakeTranslation(5, 7, 0))])

    // The translation by (5, 7) points, less the clip view's origin of (10, 15).
    let layer = views.touchInterceptor.layer
    #expect(CATransform3DEqualToTransform(layer.transform, CATransform3DMakeTranslation(-5, -8, 0)))
    #expect(layer.anchorPoint == .zero)
    #expect(layer.position == .zero)
  }

  /// Verifies that opacities multiply, and aren't applied again when the layer is reapplied.
  @Test func multipliesOpacities() {
    apply([screenScale, Mutation.opacity(0.5), Mutation.opacity(0.5)])
    #expect(views.touchInterceptor.alpha == 0.25)

    apply([screenScale, Mutation.opacity(0.5), Mutation.opacity(0.5)])
    #expect(views.touchInterceptor.alpha == 0.25)
  }

  /// Verifies that clips add a mask view that covers the Flutter view, and that the mask view is
  /// removed when the clips are.
  @Test func clipsAddAMaskViewThatCoversTheFlutterView() throws {
    let path = CGPath(rect: CGRect(x: 0, y: 0, width: 10, height: 10), transform: nil)
    apply([
      screenScale,
      Mutation.clipRect(CGRect(x: 0, y: 0, width: 30, height: 20)),
      Mutation.clipRoundedRect(CGRect(x: 0, y: 0, width: 30, height: 20), radius: 4),
      Mutation.clipPath(path),
    ])

    let maskView = try #require(views.clipView.mask as? ClippingMaskView)
    // The mask view's origin is the Flutter view's, in the clip view's coordinates.
    #expect(maskView.frame == CGRect(x: -10, y: -15, width: 100, height: 100))

    apply([screenScale])
    #expect(views.clipView.mask == nil)
  }

  /// Verifies that a backdrop filter adds a visual effect view that covers the part of the filter
  /// rect inside the clip view, blurred by the x sigma, which doesn't intercept touches.
  @Test func backdropFilterAddsAVisualEffectView() throws {
    // (0, 0, 30, 30) in points, which overlaps the clip view at (10, 15, 20, 15).
    let filterRect = CGRect(x: 0, y: 0, width: 60, height: 60)
    apply([screenScale, Mutation.backdropFilter(filterRect, blurSigmaX: 5, blurSigmaY: 2)])

    let backdropFilterViews = views.backdropFilterViews
    try #require(backdropFilterViews.count == 1)
    let visualEffectView = backdropFilterViews[0]
    #expect(visualEffectView.frame == CGRect(x: 0, y: 0, width: 20, height: 15))
    #expect(!visualEffectView.isUserInteractionEnabled)
    let radius = try #require(blurRadius(of: visualEffectView))
    #expect(abs(radius - 5) < 0.01)
  }

  /// Verifies that a backdrop filter whose rect doesn't overlap the clip view adds no visual effect
  /// view.
  @Test func backdropFilterOutsideTheClipViewIsSkipped() {
    let filterRect = CGRect(x: 120, y: 120, width: 20, height: 20)
    apply([screenScale, Mutation.backdropFilter(filterRect, blurSigmaX: 5, blurSigmaY: 5)])

    #expect(views.backdropFilterViews.isEmpty)
  }

  /// Verifies that a rounded superellipse backdrop clip gives the next backdrop filter continuous
  /// corners.
  @Test func backdropClipRoundedSuperellipseUsesContinuousCorners() throws {
    apply([
      screenScale,
      Mutation.backdropClipRoundedSuperellipse(coveringRect, radius: 6),
      Mutation.backdropFilter(coveringRect, blurSigmaX: 5, blurSigmaY: 5),
    ])

    let backdropFilterViews = views.backdropFilterViews
    try #require(backdropFilterViews.count == 1)
    #expect(backdropFilterViews[0].layer.cornerRadius == 6)
    #expect(backdropFilterViews[0].layer.cornerCurve == .continuous)
  }

  /// Verifies that the innermost rounded backdrop clip sets the corners of the next backdrop filter,
  /// and that later backdrop filters don't use it.
  @Test func innermostBackdropClipAppliesToTheNextFilterOnly() throws {
    apply([
      screenScale,
      Mutation.backdropClipRoundedRect(coveringRect, radius: 4),
      Mutation.backdropClipRoundedSuperellipse(coveringRect, radius: 8),
      Mutation.backdropFilter(coveringRect, blurSigmaX: 5, blurSigmaY: 5),
      Mutation.backdropFilter(coveringRect, blurSigmaX: 5, blurSigmaY: 5),
    ])

    let backdropFilterViews = views.backdropFilterViews
    try #require(backdropFilterViews.count == 2)
    #expect(backdropFilterViews[0].layer.cornerRadius == 8)
    #expect(backdropFilterViews[0].layer.cornerCurve == .continuous)
    #expect(backdropFilterViews[1].layer.cornerRadius == 0)
    #expect(backdropFilterViews[1].layer.cornerCurve == .circular)
  }

  /// Verifies that backdrop clip rects and paths don't change the corners of the next backdrop
  /// filter.
  @Test func backdropClipRectAndPathDoNotChangeTheCorners() throws {
    let path = CGPath(rect: coveringRect, transform: nil)
    apply([
      screenScale,
      Mutation.backdropClipRoundedRect(coveringRect, radius: 4),
      Mutation.backdropClipRect(coveringRect),
      Mutation.backdropClipPath(path),
      Mutation.backdropFilter(coveringRect, blurSigmaX: 5, blurSigmaY: 5),
    ])

    let backdropFilterViews = views.backdropFilterViews
    try #require(backdropFilterViews.count == 1)
    #expect(backdropFilterViews[0].layer.cornerRadius == 4)
    #expect(backdropFilterViews[0].layer.cornerCurve == .circular)
  }

  /// Verifies that without a Flutter view, the frames are set but the mutations aren't applied.
  @Test func withoutAFlutterViewOnlySetsFrames() {
    apply(
      [
        screenScale,
        Mutation.transform(CATransform3DMakeTranslation(5, 7, 0)),
        Mutation.opacity(0.5),
        Mutation.clipRect(CGRect(x: 0, y: 0, width: 30, height: 20)),
      ],
      attached: false)

    #expect(views.clipView.frame == CGRect(x: 10, y: 15, width: 40, height: 30))
    #expect(views.touchInterceptor.frame == CGRect(x: 0, y: 0, width: 40, height: 30))
    #expect(CATransform3DIsIdentity(views.touchInterceptor.layer.transform))
    #expect(views.touchInterceptor.alpha == 1)
    #expect(views.clipView.mask == nil)
  }

  /// Verifies that once a backdrop filter can't be created, the mutator stops applying backdrop
  /// filters, and leaves the existing ones in place.
  @Test func failingToCreateABackdropFilterDisablesBackdropFilters() throws {
    defer { PlatformViewFilter.resetPreparation() }
    let backdropFilter = Mutation.backdropFilter(coveringRect, blurSigmaX: 5, blurSigmaY: 5)
    apply([screenScale, backdropFilter])
    let originalViews = views.backdropFilterViews
    try #require(originalViews.count == 1)

    try #require(breakPlatformViewFilter())
    apply([screenScale, backdropFilter, backdropFilter])
    #expect(views.backdropFilterViews == originalViews)

    // The mutator doesn't try again, even once filters can be created.
    PlatformViewFilter.resetPreparation()
    apply([screenScale, backdropFilter, backdropFilter])
    #expect(views.backdropFilterViews == originalViews)
  }
}
