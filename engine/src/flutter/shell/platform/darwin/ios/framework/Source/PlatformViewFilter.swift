// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import InternalFlutterSwiftCommon
import UIKit

/// A blur filter applied to the area behind a platform view.
///
/// This object produces a `backdropFilterView`. To blur a view, add `backdropFilterView` as a
/// subview of it.
///
/// `UIVisualEffectView` doesn't support a custom blur radius, so this reaches into its private view
/// hierarchy to find the Gaussian blur `CAFilter` it uses, and applies a copy of it with
/// `blurRadius`. If Apple changes the implementation of `UIVisualEffectView` so that the filter
/// can't be found, `init` returns nil.
@MainActor
final class PlatformViewFilter {

  /// The Gaussian blur `CAFilter` found in `UIVisualEffectView`'s backdrop view, which is copied
  /// for each filter.
  private static var gaussianBlurFilter: NSObject?

  /// The index of `_UIVisualEffectBackdropView` in `UIVisualEffectView`'s subviews.
  private static var indexOfBackdropView: Int?

  /// The index of `_UIVisualEffectSubview` in `UIVisualEffectView`'s subviews.
  private static var indexOfVisualEffectSubview: Int?

  /// Whether `prepareOnce(_:)` has inspected a `UIVisualEffectView`.
  private static var preparedOnce = false

  /// The rect of the blur effect, in the coordinate system of `backdropFilterView`'s superview.
  let frame: CGRect

  /// The blur intensity.
  ///
  /// This is set as the `inputRadius` of the Gaussian blur filter.
  let blurRadius: CGFloat

  /// The corner radius of `backdropFilterView`.
  let cornerRadius: CGFloat

  /// Whether the clip shape is a rounded superellipse (continuous corner curve).
  let isRoundedSuperellipse: Bool

  /// The view that `backdropFilterView` returns.
  private var visualEffectView: UIVisualEffectView

  /// Whether `backdropFilterView` has been configured at least once.
  private var backdropFilterViewConfigured = false

  /// Creates a blur filter that configures `visualEffectView` to blur the area described by
  /// `frame`, `cornerRadius`, and `isRoundedSuperellipse` with `blurRadius`.
  ///
  /// Returns nil if the implementation of `UIVisualEffectView` has changed in a way that prevents
  /// setting the blur radius.
  init?(
    frame: CGRect, blurRadius: CGFloat, cornerRadius: CGFloat, isRoundedSuperellipse: Bool,
    visualEffectView: UIVisualEffectView
  ) {
    self.frame = frame
    self.blurRadius = blurRadius
    self.cornerRadius = cornerRadius
    self.isRoundedSuperellipse = isRoundedSuperellipse
    self.visualEffectView = visualEffectView

    Self.prepareOnce(visualEffectView)
    if !Self.isUIVisualEffectViewImplementationValid {
      Logger.logError(
        "Apple's API for UIVisualEffectView changed. Update the implementation to access the "
          + "gaussianBlur CAFilter.")
      return nil
    }
  }

  /// The view that blurs the area behind the platform view.
  ///
  /// It's a `UIVisualEffectView` modified to use `blurRadius`, without adding any color saturation.
  var backdropFilterView: UIVisualEffectView {
    if !backdropFilterViewConfigured {
      updateVisualEffectView(visualEffectView)
      backdropFilterViewConfigured = true
    }
    return visualEffectView
  }

  /// Clears what `prepareOnce(_:)` found, for testing.
  static func resetPreparation() {
    preparedOnce = false
    gaussianBlurFilter = nil
    indexOfBackdropView = nil
    indexOfVisualEffectSubview = nil
  }

  /// Finds the Gaussian blur filter and the indices of the subviews to modify in
  /// `visualEffectView`, the first time it's called.
  private static func prepareOnce(_ visualEffectView: UIVisualEffectView) {
    guard !preparedOnce else {
      return
    }
    for (index, view) in visualEffectView.subviews.enumerated() {
      let className = NSStringFromClass(type(of: view))
      if className.hasSuffix("BackdropView") {
        indexOfBackdropView = index
        let filters = view.layer.filters?.compactMap { $0 as? NSObject } ?? []
        if let filter = filters.first(where: {
          ($0.value(forKey: "name") as? String) == "gaussianBlur"
            && $0.value(forKey: "inputRadius") is NSNumber
        }) {
          gaussianBlurFilter = filter
        }
      } else if className.hasSuffix("VisualEffectSubview") {
        indexOfVisualEffectSubview = index
      }
    }
    preparedOnce = true
  }

  private static var isUIVisualEffectViewImplementationValid: Bool {
    indexOfBackdropView != nil && indexOfVisualEffectSubview != nil && gaussianBlurFilter != nil
  }

  /// Configures `visualEffectView` with this filter's parameters, and makes it the
  /// `backdropFilterView`.
  fileprivate func updateVisualEffectView(_ visualEffectView: UIVisualEffectView) {
    guard let gaussianBlurFilter = Self.gaussianBlurFilter?.copy() as? NSObject,
      let indexOfBackdropView = Self.indexOfBackdropView,
      let indexOfVisualEffectSubview = Self.indexOfVisualEffectSubview
    else {
      assertionFailure("PlatformViewFilter was used after its preparation was reset.")
      return
    }
    gaussianBlurFilter.setValue(blurRadius, forKey: "inputRadius")
    visualEffectView.subviews[indexOfBackdropView].layer.filters = [gaussianBlurFilter]
    visualEffectView.subviews[indexOfVisualEffectSubview].layer.backgroundColor =
      UIColor.clear.cgColor

    visualEffectView.frame = frame
    visualEffectView.layer.cornerRadius = cornerRadius
    visualEffectView.layer.cornerCurve = isRoundedSuperellipse ? .continuous : .circular
    visualEffectView.clipsToBounds = true

    self.visualEffectView = visualEffectView
  }
}

/// The root view of a platform view, which clips the platform view to its bounds and displays its
/// backdrop filters.
@objc
final class ChildClippingView: UIView {

  /// The views that display the filters applied by the last call to `applyBlurBackdropFilters(_:)`,
  /// in the same order.
  @objc private(set) var backdropFilterSubviews: [UIVisualEffectView] = []

  // This view's frame is the platform view's bounding box, which is larger than the visible area
  // when the platform view is rotated or clipped. Only accept touches on the visible part.
  // See https://github.com/flutter/flutter/issues/195738
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    guard maskContains(point) else {
      return false
    }
    return subviews.contains { $0.point(inside: convert(point, to: $0), with: event) }
  }

  /// Whether `point` (in this view's coordinates) is inside the mask's clips. True if there's no
  /// mask.
  private func maskContains(_ point: CGPoint) -> Bool {
    guard let mask else {
      return true
    }
    guard let clippingMaskView = mask as? ClippingMaskView else {
      assertionFailure("Expected a ClippingMaskView as the mask of a ChildClippingView.")
      return true
    }
    // Convert `point` into the mask's coordinates, which the clip paths use.
    let pointInMask = CGPoint(
      x: point.x - mask.frame.origin.x, y: point.y - mask.frame.origin.y)
    return clippingMaskView.contains(pointInMask)
  }

  // This view only positions and clips the platform view, so it never takes a touch itself.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    let view = super.hitTest(point, with: event)
    return view === self ? nil : view
  }

  /// Applies `filters` as blur backdrop filters to this view, reusing the views of the previous
  /// filters where possible.
  func applyBlurBackdropFilters(_ filters: [PlatformViewFilter]) {
    for (index, filter) in filters.enumerated() {
      if index < backdropFilterSubviews.count {
        filter.updateVisualEffectView(backdropFilterSubviews[index])
      } else {
        let backdropFilterView = filter.backdropFilterView
        addSubview(backdropFilterView)
        backdropFilterSubviews.append(backdropFilterView)
      }
    }
    while backdropFilterSubviews.count > filters.count {
      backdropFilterSubviews.removeLast().removeFromSuperview()
    }
  }
}
