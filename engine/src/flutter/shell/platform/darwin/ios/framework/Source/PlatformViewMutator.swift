// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import UIKit

/// Applies the frames, transforms, clips, opacity, and backdrop filters described by
/// `FlutterPlatformViewLayer`s to the views of platform views.
///
/// `FlutterPlatformViewsController` uses this class to apply layers to platform views in
/// `presentFrame:`.
///
/// This class is main-actor isolated, since it updates views.
@MainActor
@objc(FlutterPlatformViewMutator)
final class PlatformViewMutator: NSObject {

  /// The number of clipping mask views kept for reuse.
  private static let maskViewPoolCapacity = 5

  /// A rounded rect backdrop clip, which applies to the next backdrop filter.
  private struct PendingRoundedRectClip {
    var topLeftRadius: CGFloat
    var topRightRadius: CGFloat
    var bottomRightRadius: CGFloat
    var bottomLeftRadius: CGFloat
    var isRoundedSuperellipse: Bool
  }

  private let maskViewPool = FlutterClippingMaskViewPool(
    capacity: PlatformViewMutator.maskViewPoolCapacity)

  /// Whether blurred backdrop filters can be applied.
  ///
  /// Defaults to true, but becomes false if blurred backdrop filters cannot be applied.
  private var canApplyBlurBackdrop = true

  /// Applies `layer` to `platformView`.
  ///
  /// This method sets the frames of `platformView`'s root view (a `ChildClippingView`) and touch
  /// intercepting view, then applies the layer's mutations. It doesn't apply the mutations if
  /// `flutterView` is nil.
  ///
  /// It divides by `devicePixelRatio` to convert the layer from physical pixels to points.
  @objc(applyLayer:toPlatformView:flutterView:devicePixelRatio:)
  func apply(
    _ layer: FlutterPlatformViewLayer,
    to platformView: FlutterPlatformViewInfo,
    flutterView: UIView?,
    devicePixelRatio: CGFloat
  ) {
    // Objective-C callers aren't checked for main-actor isolation.
    assert(Thread.isMainThread)

    // TODO(https://github.com/flutter/flutter/issues/109700)
    let frame = CGRect(
      x: 0, y: 0, width: layer.size.width / devicePixelRatio,
      height: layer.size.height / devicePixelRatio)
    let touchInterceptor = platformView.touchInterceptor
    touchInterceptor.layer.transform = CATransform3DIdentity
    touchInterceptor.frame = frame
    touchInterceptor.alpha = 1

    // The frame of the clipping view should be the final bounding rect.
    // Because the translate matrix in the Mutator Stack also includes the offset, when we apply the
    // transforms matrix in `applyMutations(_:to:flutterView:devicePixelRatio:)`, we need to
    // remember to do a reverse translate.
    let rect = layer.boundingRect
    platformView.rootView.frame = CGRect(
      x: rect.origin.x / devicePixelRatio, y: rect.origin.y / devicePixelRatio,
      width: rect.size.width / devicePixelRatio, height: rect.size.height / devicePixelRatio)

    guard let flutterView else {
      return
    }
    applyMutations(
      layer.mutations, to: touchInterceptor, flutterView: flutterView,
      devicePixelRatio: devicePixelRatio)
  }

  /// Sets a clipping mask view from the pool as the mask of `clipView`, unless it already has one,
  /// and returns the mask view.
  private func installMaskViewIfNeeded(
    on clipView: UIView, flutterView: UIView, devicePixelRatio: CGFloat
  ) -> FlutterClippingMaskView {
    if let maskView = clipView.mask as? FlutterClippingMaskView {
      return maskView
    }
    let frame = CGRect(
      x: -clipView.frame.origin.x, y: -clipView.frame.origin.y,
      width: flutterView.bounds.width, height: flutterView.bounds.height)
    let maskView = maskViewPool.getMaskView(withFrame: frame, devicePixelRatio: devicePixelRatio)
    clipView.mask = maskView
    return maskView
  }

  /// Applies `mutations` to `embeddedView` and its superview, a `ChildClippingView`.
  ///
  /// Clips are applied to the `ChildClippingView` using a `FlutterClippingMaskView`. Transforms are
  /// applied to `embeddedView`.
  ///
  /// This method is only called when `embeddedView` needs to be recomposited in the current frame.
  /// See `-[FlutterPlatformViewsController presentFrame:]` for details.
  ///
  /// This method divides by `devicePixelRatio` to convert the transforms and the backdrop filter
  /// rect from physical pixels to points.
  private func applyMutations(
    _ mutations: [FlutterPlatformViewMutationInfo],
    to embeddedView: UIView,
    flutterView: UIView,
    devicePixelRatio: CGFloat
  ) {
    Self.resetAnchor(embeddedView.layer)
    guard let clipView = embeddedView.superview as? ChildClippingView else {
      assertionFailure("Platform views must be embedded in a ChildClippingView.")
      return
    }

    // Returns the clip view's mask view, installing it for the first clip.
    func maskView() -> FlutterClippingMaskView {
      installMaskViewIfNeeded(
        on: clipView, flutterView: flutterView, devicePixelRatio: devicePixelRatio)
    }

    var transformMatrix = CATransform3DIdentity
    var blurFilters: [PlatformViewFilter] = []
    var pendingClipRRects: [PendingRoundedRectClip] = []

    if let mask = clipView.mask {
      if let maskView = mask as? FlutterClippingMaskView {
        maskViewPool.insertView(toPoolIfNeeded: maskView)
      } else {
        assertionFailure("Platform view masks must be clipping mask views.")
      }
      clipView.mask = nil
    }
    for mutation in mutations {
      switch mutation.type {
      case .transform:
        transformMatrix = CATransform3DConcat(mutation.transform, transformMatrix)
      case .clipRect:
        maskView().clipRect(mutation.rect, matrix: transformMatrix)
      case .clipRoundedRect, .clipRoundedSuperellipse:
        maskView().clipRRect(mutation.rect, radii: mutation.cornerRadii, matrix: transformMatrix)
      case .clipPath:
        guard let path = mutation.path else {
          assertionFailure("Clip path mutations must have a path.")
          break
        }
        maskView().clipPath(path, matrix: transformMatrix)
      case .opacity:
        embeddedView.alpha = mutation.opacity * embeddedView.alpha
      case .backdropFilter:
        guard canApplyBlurBackdrop else {
          break
        }
        // `filterRect` is in global coordinates. We need to convert to local space.
        let filterRect = mutation.rect.applying(
          CGAffineTransform(scaleX: 1 / devicePixelRatio, y: 1 / devicePixelRatio))
        // `filterRect` represents the rect that should be filtered inside the `flutterView`.
        // The `PlatformViewFilter` needs the frame inside the `clipView` that needs to be
        // filtered.
        let intersection = filterRect.intersection(clipView.frame)
        guard !intersection.isNull else {
          break
        }
        let frameInClipView = flutterView.convert(intersection, to: clipView)
        // sigma_x is arbitrarily chosen as the radius value because Quartz sets
        // sigma_x and sigma_y equal to each other. DlBlurImageFilter's Tile Mode
        // is not supported in Quartz's gaussianBlur CAFilter, so it is not used
        // to blur the PlatformView.
        let blurRadius = mutation.blurSigmaX
        let visualEffectView = UIVisualEffectView(effect: UIBlurEffect(style: .light))
        // The visual effect shouldn't swallow touches.
        // See: https://github.com/flutter/flutter/issues/191203
        visualEffectView.isUserInteractionEnabled = false

        // TODO(https://github.com/flutter/flutter/issues/179126)
        // If there are multiple clips, this uses the innermost to decide whether it's a rounded
        // superellipse. The assumption is that the innermost is the tightest.
        let innermostClip = pendingClipRRects.last
        let cornerRadius = innermostClip?.topLeftRadius ?? 0
        let isRoundedSuperellipse = innermostClip?.isRoundedSuperellipse ?? false
        pendingClipRRects.removeAll()
        visualEffectView.layer.cornerRadius = cornerRadius
        visualEffectView.layer.cornerCurve = isRoundedSuperellipse ? .continuous : .circular
        visualEffectView.clipsToBounds = true

        if let filter = PlatformViewFilter(
          frame: frameInClipView,
          blurRadius: blurRadius,
          cornerRadius: cornerRadius,
          isRoundedSuperellipse: isRoundedSuperellipse,
          visualEffectView: visualEffectView)
        {
          blurFilters.append(filter)
        } else {
          canApplyBlurBackdrop = false
        }
      case .backdropClipRect:
        // The frame already handles cropping into the rect so this can
        // no-op
        break
      case .backdropClipRoundedRect, .backdropClipRoundedSuperellipse:
        let radii = mutation.cornerRadii
        pendingClipRRects.append(
          PendingRoundedRectClip(
            topLeftRadius: radii.topLeft.width,
            topRightRadius: radii.topRight.width,
            bottomRightRadius: radii.bottomRight.width,
            bottomLeftRadius: radii.bottomLeft.width,
            isRoundedSuperellipse: mutation.type == .backdropClipRoundedSuperellipse))
      case .backdropClipPath:
        // TODO(https://github.com/flutter/flutter/issues/179127)
        break
      @unknown default:
        break
      }
    }

    if canApplyBlurBackdrop {
      clipView.applyBlurBackdropFilters(blurFilters)
    }

    // The UIKit frame is set based on the logical resolution (points) instead of physical.
    // (https://developer.apple.com/library/archive/documentation/DeviceInformation/Reference/iOSDeviceCompatibility/Displays/Displays.html).
    // However, flow is based on the physical resolution. For example, 1000 pixels in flow equals
    // 500 points in UIKit for devices that has screenScale of 2. We need to scale the
    // transformMatrix down to the logical resolution before applying it to the layer of
    // PlatformView.
    let pointScale = 1.0 / devicePixelRatio
    transformMatrix = CATransform3DConcat(
      transformMatrix, CATransform3DMakeScale(pointScale, pointScale, 1))

    // Reverse the offset of the clipView.
    // The clipView's frame includes the final translate of the final transform matrix.
    // Thus, this translate needs to be reversed so the platform view can layout at the correct
    // offset.
    //
    // Note that the transforms are not applied to the clipping paths because clipping paths happen
    // on the mask view, whose origin is always (0,0) to the `flutterView`.
    let origin = clipView.frame.origin
    transformMatrix = CATransform3DConcat(
      transformMatrix, CATransform3DMakeTranslation(-origin.x, -origin.y, 0))

    embeddedView.layer.transform = transformMatrix
  }

  /// Resets the anchor of `layer` to match the transform operation from flow.
  ///
  /// The position of `layer` is unchanged after resetting the anchor.
  private static func resetAnchor(_ layer: CALayer) {
    // Flow uses (0, 0) to apply transform matrix so we need to match that in Quartz.
    layer.anchorPoint = .zero
    layer.position = .zero
  }
}
