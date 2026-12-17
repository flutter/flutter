// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import UIKit

/// A view that acts as a clipping mask for a `ChildClippingView`.
///
/// When a view sets a `ClippingMaskView` as its `mask`, the view's alpha channel is replaced with the
/// alpha channel of the mask view. This view sets the alpha of the area left after applying all of
/// its clips to 1, and of the area that was clipped out to 0.
///
/// A single path, or any number of rects, is drawn by the backing `CAShapeLayer`. Multiple clips that
/// include a non-rect path are drawn in software, in `draw(_:)`, since computing the intersection of
/// arbitrary paths is hard.
@objc(FlutterClippingMaskView)
final class ClippingMaskView: UIView {

  /// A scale transform that reverses the device pixel ratio.
  ///
  /// The transforms passed to the clip methods are in physical pixels. They're concatenated with this
  /// transform to convert them to points.
  ///
  /// The device pixel ratio is the number of physical pixels per point. See
  /// https://developer.apple.com/documentation/uikit/uiscreen/1617836-scale for information about
  /// screen scale, which is the device pixel ratio of a screen.
  fileprivate var reverseDevicePixelRatio: CATransform3D

  /// The clip paths, in points.
  private var paths: [CGPath] = []

  /// Whether any of `paths` isn't an axis-aligned rect.
  private var containsNonRectPath = false

  /// The intersection of all the clip rects so far, in points.
  ///
  /// This is only used while `containsNonRectPath` is false.
  private var rectSoFar: CGRect = .zero

  override class var layerClass: AnyClass {
    CAShapeLayer.self
  }

  private var shapeLayer: CAShapeLayer {
    // `layerClass` is `CAShapeLayer`.
    layer as! CAShapeLayer
  }

  init(frame: CGRect, devicePixelRatio: CGFloat) {
    reverseDevicePixelRatio = Self.reverseTransform(forDevicePixelRatio: devicePixelRatio)
    super.init(frame: frame)
    backgroundColor = .clear
    rectSoFar = bounds
  }

  required init?(coder: NSCoder) {
    fatalError("init(coder:) is not supported")
  }

  /// Removes all clips.
  func reset() {
    paths.removeAll()
    rectSoFar = bounds
    containsNonRectPath = false
    shapeLayer.path = nil
    setNeedsDisplay()
  }

  // In some scenarios, when this view is set as the mask of a `ChildClippingView`, iOS adds it as a
  // subview of the `ChildClippingView`, where it would block touch events. Ignore any touch events
  // sent to this view.
  // See https://github.com/flutter/flutter/issues/66044
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    false
  }

  override func draw(_ rect: CGRect) {
    // It's hard to compute intersection of arbitrary non-rect paths, so fall back to software
    // rendering.
    if containsNonRectPath && paths.count > 1 {
      guard let context = UIGraphicsGetCurrentContext() else {
        return
      }
      context.saveGState()
      // For mask view, only the alpha channel is used.
      context.setAlpha(1)
      for path in paths {
        context.addPath(path)
        context.clip()
      }
      context.fill(rect)
      context.restoreGState()
      return
    }

    // Either a single path, or multiple rect paths. Use hardware rendering with `CAShapeLayer`.
    super.draw(rect)
    if shapeLayer.path == nil {
      // Multiple paths must all be rects, so their intersection is `rectSoFar`.
      shapeLayer.path = paths.count == 1 ? paths[0] : CGPath(rect: rectSoFar, transform: nil)
    }
  }

  /// Adds a clip to `clipRect`, transformed by `matrix`.
  func clipRect(_ clipRect: CGRect, matrix: CATransform3D) {
    // `matrix` is in physical pixels. Convert it to points.
    let matrixInPoints = CATransform3DConcat(matrix, reverseDevicePixelRatio)
    paths.append(transformedPath(CGPath(rect: clipRect, transform: nil), matrix: matrixInPoints))
    let affine = affineTransform(from: matrixInPoints)
    // Make sure the rect is not rotated (only translated or scaled).
    if affine.b == 0 && affine.c == 0 {
      rectSoFar = rectSoFar.intersection(clipRect.applying(affine))
    } else {
      containsNonRectPath = true
    }
  }

  /// Adds a clip to the rounded rect described by `clipRect` and `radii`, transformed by `matrix`.
  func clipRRect(_ clipRect: CGRect, radii: FlutterPlatformViewCornerRadii, matrix: CATransform3D) {
    if clipRect.size.isEmptyForClipping {
      return
    }
    if radii.areAllCornersSquare {
      self.clipRect(clipRect, matrix: matrix)
      return
    }

    containsNonRectPath = true
    let path =
      radii.areAllCornersSame
      ? CGPath(
        roundedRect: clipRect, cornerWidth: radii.topLeft.width,
        cornerHeight: radii.topLeft.height, transform: nil)
      : Self.roundedRectPath(clipRect, radii: radii)
    // `matrix` is in physical pixels. Convert it to points.
    let matrixInPoints = CATransform3DConcat(matrix, reverseDevicePixelRatio)
    // TODO(cyanglaz): iOS does not seem to support hard edge on CAShapeLayer. It clearly stated
    // that the CAShaperLayer will be drawn antialiased. Need to figure out a way to do the hard
    // edge clipping on iOS.
    paths.append(transformedPath(path, matrix: matrixInPoints))
  }

  /// Adds a clip to `path`, transformed by `matrix`.
  func clipPath(_ path: CGPath, matrix: CATransform3D) {
    containsNonRectPath = true
    // `matrix` is in physical pixels. Convert it to points.
    let matrixInPoints = CATransform3DConcat(matrix, reverseDevicePixelRatio)
    paths.append(transformedPath(path, matrix: matrixInPoints))
  }

  /// Returns a path for a rounded rect with different radii for each corner.
  private static func roundedRectPath(_ rect: CGRect, radii: FlutterPlatformViewCornerRadii)
    -> CGPath
  {
    let left = rect.minX
    let top = rect.minY
    let right = rect.maxX
    let bottom = rect.maxY
    let topLeft = radii.topLeft
    let topRight = radii.topRight
    let bottomLeft = radii.bottomLeft
    let bottomRight = radii.bottomRight

    // These calculations are off, the curves added below are Bezier curves which, for round rects,
    // should have control points a "magic distance" from the end point of the horizontal/vertical
    // section to the corner.
    let path = CGMutablePath()
    // Start at the top left corner, after the top left radius.
    path.move(to: CGPoint(x: left + topLeft.width, y: top))
    // Move horizontally right to the top right corner and add the top right curve.
    path.addLine(to: CGPoint(x: right - topRight.width, y: top))
    path.addCurve(
      to: CGPoint(x: right, y: top + topRight.height),
      control1: CGPoint(x: right, y: top),
      control2: CGPoint(x: right, y: top + topRight.height))
    // Move vertically down to the bottom right corner and add the bottom right curve.
    path.addLine(to: CGPoint(x: right, y: bottom - bottomRight.height))
    path.addCurve(
      to: CGPoint(x: right - bottomRight.width, y: bottom),
      control1: CGPoint(x: right, y: bottom),
      control2: CGPoint(x: right - bottomRight.width, y: bottom))
    // Move horizontally left to the bottom left corner and add the bottom left curve.
    path.addLine(to: CGPoint(x: left + bottomLeft.width, y: bottom))
    path.addCurve(
      to: CGPoint(x: left, y: bottom - bottomLeft.height),
      control1: CGPoint(x: left, y: bottom),
      control2: CGPoint(x: left, y: bottom - bottomLeft.height))
    // Move vertically up to the top left corner and add the top left curve.
    path.addLine(to: CGPoint(x: left, y: top + topLeft.height))
    path.addCurve(
      to: CGPoint(x: left + topLeft.width, y: top),
      control1: CGPoint(x: left, y: top),
      control2: CGPoint(x: left + topLeft.width, y: top))
    path.closeSubpath()
    return path
  }

  /// Returns the affine part of `matrix`, ignoring its z and perspective components.
  private func affineTransform(from matrix: CATransform3D) -> CGAffineTransform {
    CGAffineTransform(
      a: matrix.m11, b: matrix.m12, c: matrix.m21, d: matrix.m22, tx: matrix.m41, ty: matrix.m42)
  }

  /// Returns `path` transformed by the affine part of `matrix`.
  private func transformedPath(_ path: CGPath, matrix: CATransform3D) -> CGPath {
    var affine = affineTransform(from: matrix)
    // `copy(using:)` only returns nil for an invalid path. An empty path clips out everything, as a
    // null path would have.
    return path.copy(using: &affine) ?? CGMutablePath()
  }

  fileprivate static func reverseTransform(forDevicePixelRatio devicePixelRatio: CGFloat)
    -> CATransform3D
  {
    CATransform3DMakeScale(1 / devicePixelRatio, 1 / devicePixelRatio, 1)
  }
}

/// A pool of `ClippingMaskView`s.
///
/// When asked for a mask view, the pool reuses one of its available mask views, or creates a new
/// one if there are none. Mask views are returned to the pool with `insertView(toPoolIfNeeded:)`,
/// which keeps at most `capacity` of them.
@MainActor
@objc(FlutterClippingMaskViewPool)
final class ClippingMaskViewPool: NSObject {

  /// The maximum number of mask views the pool keeps, which limits the memory it uses.
  private let capacity: Int

  /// The mask views available for reuse.
  private var pool: Set<ClippingMaskView> = []

  /// Creates a pool that keeps at most `capacity` mask views for reuse.
  @objc(initWithCapacity:)
  init(capacity: Int) {
    self.capacity = capacity
    super.init()
  }

  /// Returns a mask view from the pool, reset with `frame` and `devicePixelRatio`, or a new mask
  /// view if the pool is empty.
  ///
  /// `devicePixelRatio` is the number of physical pixels per point that the mask view converts its
  /// clips with.
  @objc(getMaskViewWithFrame:devicePixelRatio:)
  func getMaskView(withFrame frame: CGRect, devicePixelRatio: CGFloat) -> ClippingMaskView {
    assert(pool.count <= capacity)
    guard let maskView = pool.popFirst() else {
      return ClippingMaskView(frame: frame, devicePixelRatio: devicePixelRatio)
    }
    maskView.frame = frame
    maskView.reverseDevicePixelRatio = ClippingMaskView.reverseTransform(
      forDevicePixelRatio: devicePixelRatio)
    maskView.reset()
    return maskView
  }

  /// Returns `maskView` to the pool, unless the pool is full.
  @objc(insertViewToPoolIfNeeded:)
  func insertView(toPoolIfNeeded maskView: ClippingMaskView) {
    assert(!pool.contains(maskView))
    assert(pool.count <= capacity)
    guard pool.count < capacity else {
      return
    }
    pool.insert(maskView)
  }
}

extension CGSize {
  /// Whether this size has no area, for the purposes of clipping.
  fileprivate var isEmptyForClipping: Bool {
    !(width > 0 && height > 0)
  }
}

extension FlutterPlatformViewCornerRadii {
  /// Whether none of the corners are rounded.
  fileprivate var areAllCornersSquare: Bool {
    topLeft.isEmptyForClipping && topRight.isEmptyForClipping && bottomLeft.isEmptyForClipping
      && bottomRight.isEmptyForClipping
  }

  /// Whether all of the corners have the same radii.
  fileprivate var areAllCornersSame: Bool {
    // The tolerance that `impeller::RoundingRadii::AreAllCornersSame` uses.
    let tolerance: CGFloat = 1e-3
    return [topRight, bottomRight, bottomLeft].allSatisfy {
      abs(topLeft.width - $0.width) <= tolerance && abs(topLeft.height - $0.height) <= tolerance
    }
  }
}
