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

@MainActor
@Suite struct ChildClippingViewTests {

  /// Verifies that the view only accepts touches inside its subviews.
  @Test func hitTests() {
    let childClippingView = ChildClippingView(frame: CGRect(x: 0, y: 0, width: 500, height: 500))
    let childView = UIView(frame: CGRect(x: 100, y: 100, width: 100, height: 100))
    childClippingView.addSubview(childView)

    #expect(!childClippingView.point(inside: CGPoint(x: 50, y: 50), with: nil))
    #expect(!childClippingView.point(inside: CGPoint(x: 99, y: 100), with: nil))
    #expect(!childClippingView.point(inside: CGPoint(x: 100, y: 99), with: nil))
    #expect(!childClippingView.point(inside: CGPoint(x: 201, y: 200), with: nil))
    #expect(!childClippingView.point(inside: CGPoint(x: 200, y: 201), with: nil))
    #expect(!childClippingView.point(inside: CGPoint(x: 99, y: 200), with: nil))
    #expect(!childClippingView.point(inside: CGPoint(x: 200, y: 299), with: nil))

    #expect(childClippingView.point(inside: CGPoint(x: 150, y: 150), with: nil))
    #expect(childClippingView.point(inside: CGPoint(x: 100, y: 100), with: nil))
    #expect(childClippingView.point(inside: CGPoint(x: 199, y: 100), with: nil))
    #expect(childClippingView.point(inside: CGPoint(x: 100, y: 199), with: nil))
    #expect(childClippingView.point(inside: CGPoint(x: 199, y: 199), with: nil))

    // With no clips there is no mask, so only the subviews decide what gets hit.
    #expect(childClippingView.mask == nil)

    // The clipping view never takes a touch itself.
    #expect(childClippingView.hitTest(CGPoint(x: 150, y: 150), with: nil) === childView)
    childView.isUserInteractionEnabled = false
    #expect(childClippingView.hitTest(CGPoint(x: 150, y: 150), with: nil) == nil)
  }

  /// Verifies that the view releases its backdrop filter views when it's released, including
  /// those it has replaced.
  @Test func releasesBackdropFilterSubviewsOnDealloc() throws {
    PlatformViewFilter.resetPreparation()
    weak var weakVisualEffectView1: UIVisualEffectView?
    weak var weakVisualEffectView2: UIVisualEffectView?

    try autoreleasepool {
      let clippingView = ChildClippingView(frame: .zero)
      let visualEffectView1 = UIVisualEffectView(effect: UIBlurEffect(style: .light))
      weakVisualEffectView1 = visualEffectView1
      let filter1 = try #require(makeFilter(visualEffectView: visualEffectView1))
      clippingView.applyBlurBackdropFilters([filter1])

      // Replace the blur filter to validate the original and new `UIVisualEffectView`s are
      // released.
      let visualEffectView2 = UIVisualEffectView(effect: UIBlurEffect(style: .dark))
      weakVisualEffectView2 = visualEffectView2
      let filter2 = try #require(makeFilter(visualEffectView: visualEffectView2))
      clippingView.applyBlurBackdropFilters([filter2])

      #expect(!clippingView.backdropFilterSubviews.isEmpty)
    }
    #expect(weakVisualEffectView1 == nil)
    #expect(weakVisualEffectView2 == nil)
  }
}
