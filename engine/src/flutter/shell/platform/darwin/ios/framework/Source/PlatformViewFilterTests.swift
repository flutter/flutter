// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Testing
import UIKit

@testable import InternalFlutterSwift

/// Returns a filter for `visualEffectView`, with a 10×10 frame and a blur radius of 5.
@MainActor
private func makeFilter(visualEffectView: UIVisualEffectView) -> PlatformViewFilter? {
  PlatformViewFilter(
    frame: CGRect(x: 0, y: 0, width: 10, height: 10), blurRadius: 5, cornerRadius: 0,
    isRoundedSuperellipse: false, visualEffectView: visualEffectView)
}

/// Whether `view`'s class name ends with `suffix`.
private func classNameOf(_ view: UIView, hasSuffix suffix: String) -> Bool {
  NSStringFromClass(type(of: view)).hasSuffix(suffix)
}

/// These tests check how `PlatformViewFilter` handles changes to `UIVisualEffectView`'s private
/// implementation, which it reads once and caches. Each test resets the cache before it starts, and
/// the tests that change the implementation also reset it when they finish, so that later tests
/// can create filters.
@MainActor
@Suite(.serialized) struct PlatformViewFilterTests {

  init() {
    PlatformViewFilter.resetPreparation()
  }

  /// Verifies that a filter can be created from a standard `UIVisualEffectView`.
  @Test func applyBackdropFilterCorrectAPI() {
    let visualEffectView = UIVisualEffectView(effect: UIBlurEffect(style: .light))
    #expect(makeFilter(visualEffectView: visualEffectView) != nil)
  }

  /// Verifies that no filter is created from a `UIVisualEffectView` with no blur effect.
  @Test func applyBackdropFilterAPIChangedInvalidUIVisualEffectView() {
    defer { PlatformViewFilter.resetPreparation() }
    let visualEffectView = UIVisualEffectView()
    #expect(makeFilter(visualEffectView: visualEffectView) == nil)
  }

  /// Verifies that no filter is created if the backdrop view has no `gaussianBlur` filter.
  @Test func applyBackdropFilterAPIChangedNoGaussianBlurFilter() {
    defer { PlatformViewFilter.resetPreparation() }
    let visualEffectView = UIVisualEffectView(effect: UIBlurEffect(style: .light))
    setGaussianBlurFilterValue("notGaussianBlur", forKey: "name", in: visualEffectView)
    #expect(makeFilter(visualEffectView: visualEffectView) == nil)
  }

  /// Verifies that no filter is created if the `gaussianBlur` filter's input radius isn't a number.
  @Test func applyBackdropFilterAPIChangedInvalidInputRadius() {
    defer { PlatformViewFilter.resetPreparation() }
    let visualEffectView = UIVisualEffectView(effect: UIBlurEffect(style: .light))
    setGaussianBlurFilterValue("invalidInputRadius", forKey: "inputRadius", in: visualEffectView)
    #expect(makeFilter(visualEffectView: visualEffectView) == nil)
  }

  /// Verifies that the filter clears the background colour of the visual effect subview, and
  /// doesn't keep the `UIVisualEffectView` alive.
  @Test func backdropFilterVisualEffectSubviewBackgroundColor() throws {
    weak var weakVisualEffectView: UIVisualEffectView?

    try autoreleasepool {
      let visualEffectView = UIVisualEffectView(effect: UIBlurEffect(style: .light))
      weakVisualEffectView = visualEffectView
      let filter = try #require(makeFilter(visualEffectView: visualEffectView))
      var visualEffectSubviewBackgroundColor: CGColor?
      for view in filter.backdropFilterView.subviews
      where classNameOf(view, hasSuffix: "VisualEffectSubview") {
        visualEffectSubviewBackgroundColor = view.layer.backgroundColor
      }
      #expect(visualEffectSubviewBackgroundColor == UIColor.clear.cgColor)
    }
    #expect(weakVisualEffectView == nil)
  }

  /// Sets `value` for `key` on the `gaussianBlur` filter of `visualEffectView`'s backdrop view.
  private func setGaussianBlurFilterValue(
    _ value: String, forKey key: String, in visualEffectView: UIVisualEffectView
  ) {
    guard
      let backdropView = visualEffectView.subviews.first(where: {
        classNameOf($0, hasSuffix: "BackdropView")
      })
    else {
      return
    }
    let filters = backdropView.layer.filters?.compactMap { $0 as? NSObject } ?? []
    let gaussianBlur = filters.first { ($0.value(forKey: "name") as? String) == "gaussianBlur" }
    gaussianBlur?.setValue(value, forKey: key)
  }
}
