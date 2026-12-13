// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Testing
import UIKit

@testable import InternalFlutterSwift

// The Swift names of the types under test, which are still implemented in Objective-C.
private typealias ClippingMaskView = FlutterClippingMaskView
private typealias ClippingMaskViewPool = FlutterClippingMaskViewPool

/// The frame of the mask views in these tests.
private let maskViewFrame = CGRect(x: 0, y: 0, width: 100, height: 100)

/// Returns the alpha, from 0 to 255, of the pixel at `point` in `maskView` once it's displayed.
@MainActor
private func alpha(at point: CGPoint, in maskView: ClippingMaskView) -> UInt8 {
  // The clip methods don't mark the view as needing display.
  maskView.setNeedsDisplay()
  maskView.layer.displayIfNeeded()

  var pixel: [UInt8] = [0, 0, 0, 0]
  pixel.withUnsafeMutableBytes { buffer in
    guard
      let context = CGContext(
        data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else {
      return
    }
    context.translateBy(x: -point.x, y: -point.y)
    maskView.layer.render(in: context)
  }
  return pixel[3]
}

@MainActor
@Suite struct ClippingMaskViewTests {

  /// Verifies that a rotated clip rect clips to the rotated rect, not to its bounding box.
  @Test func rotatedClipRectClipsToTheRotatedRect() {
    let maskView = ClippingMaskView(frame: maskViewFrame, devicePixelRatio: 1)
    maskView.clipRect(maskViewFrame, matrix: CATransform3DIdentity)
    // Rotate a 50x50 square by 45 degrees about the center of the mask view, which makes a diamond
    // whose corners are 35 points from the center.
    var rotation = CATransform3DMakeTranslation(50, 50, 0)
    rotation = CATransform3DRotate(rotation, .pi / 4, 0, 0, 1)
    rotation = CATransform3DTranslate(rotation, -50, -50, 0)
    maskView.clipRect(CGRect(x: 25, y: 25, width: 50, height: 50), matrix: rotation)

    // The center is inside the diamond.
    #expect(alpha(at: CGPoint(x: 50, y: 50), in: maskView) == 255)
    // This point is inside the diamond's bounding box, but outside the diamond.
    #expect(alpha(at: CGPoint(x: 25, y: 25), in: maskView) == 0)
  }

  /// Verifies that the mask view doesn't receive touches.
  ///
  /// iOS sometimes adds a mask view as a subview of the view it masks, where it would otherwise
  /// block touches to the platform view. See https://github.com/flutter/flutter/issues/66044.
  @Test func pointInsideIsAlwaysFalse() {
    let maskView = ClippingMaskView(frame: maskViewFrame, devicePixelRatio: 1)

    #expect(!maskView.point(inside: CGPoint(x: 50, y: 50), with: nil))
  }
}

@MainActor
@Suite struct ClippingMaskViewPoolTests {

  /// Verifies that a mask view reused from the pool doesn't keep its previous clips.
  @Test func reusedMaskViewHasNoPreviousClips() throws {
    let pool = ClippingMaskViewPool(capacity: 1)
    let maskView = pool.getMaskView(withFrame: maskViewFrame, devicePixelRatio: 1)
    maskView.clipRect(CGRect(x: 0, y: 0, width: 10, height: 10), matrix: CATransform3DIdentity)
    pool.insertView(toPoolIfNeeded: maskView)

    let reusedMaskView = pool.getMaskView(withFrame: maskViewFrame, devicePixelRatio: 1)
    try #require(reusedMaskView === maskView)
    reusedMaskView.clipRect(
      CGRect(x: 25, y: 25, width: 50, height: 50), matrix: CATransform3DIdentity)

    // This point is outside the previous clip, and inside the new one.
    #expect(alpha(at: CGPoint(x: 50, y: 50), in: reusedMaskView) == 255)
  }

  /// Verifies that a mask view reused from the pool converts its clips with the new device pixel
  /// ratio.
  @Test func reusedMaskViewUsesTheNewDevicePixelRatio() throws {
    let pool = ClippingMaskViewPool(capacity: 1)
    let maskView = pool.getMaskView(withFrame: maskViewFrame, devicePixelRatio: 1)
    pool.insertView(toPoolIfNeeded: maskView)

    let reusedMaskView = pool.getMaskView(withFrame: maskViewFrame, devicePixelRatio: 2)
    try #require(reusedMaskView === maskView)
    // In physical pixels. With a device pixel ratio of 2, this is (25, 25, 50, 50) in points.
    reusedMaskView.clipRect(
      CGRect(x: 50, y: 50, width: 100, height: 100), matrix: CATransform3DIdentity)

    // This point is inside the clip in points, and outside it if the clip were converted with the
    // previous device pixel ratio of 1.
    #expect(alpha(at: CGPoint(x: 30, y: 30), in: reusedMaskView) == 255)
  }
}
