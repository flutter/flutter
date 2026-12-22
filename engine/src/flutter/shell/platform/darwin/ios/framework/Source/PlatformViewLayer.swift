// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import QuartzCore

/// The kinds of mutation that can be applied to a platform view.
@objc(FlutterPlatformViewMutationInfoType)
enum PlatformViewMutationInfoType: Int, Sendable {
  case opacity
  case clipRect
  case clipRoundedRect
  case clipRoundedSuperellipse
  case clipPath
  case transform
  case backdropFilter
  case backdropClipRect
  case backdropClipRoundedRect
  case backdropClipRoundedSuperellipse
  case backdropClipPath
}

/// A mutation to apply to a platform view, such as a clip, a transform, or an opacity.
///
/// This class holds the same information as `flutter::Mutator`, using Core Graphics and Core
/// Animation types in place of engine types. It is modelled on `FlutterPlatformViewMutation` in the
/// embedder API.
///
/// This also adds the mutations supported on iOS but not yet in the embedder API: clip path, clip
/// rounded superellipse, backdrop filter, and the backdrop clips.
///
/// Rects, paths, and transforms are in physical pixels.
///
/// Instances are created on the raster thread and read on the platform thread. They're immutable.
@objc(FlutterPlatformViewMutationInfo)
final class PlatformViewMutationInfo: NSObject, @unchecked Sendable {

  @objc let type: PlatformViewMutationInfoType

  /// The opacity to apply.
  ///
  /// This is only set for opacity mutations.
  @objc let opacity: Double

  /// The bounds of the clip, or the area that a backdrop filter applies to.
  ///
  /// This is only set for rect, rounded rect, and rounded superellipse clips, their backdrop clip
  /// equivalents, and backdrop filter mutations.
  @objc let rect: CGRect

  /// The corner radii of the clip.
  ///
  /// This is only set for rounded rect and rounded superellipse clips, and their backdrop clip
  /// equivalents.
  @objc let cornerRadii: FlutterPlatformViewCornerRadii

  /// The path to clip to.
  ///
  /// This is only set for clip path and backdrop clip path mutations, and is nil for all others.
  @objc let path: CGPath?

  /// The transform to apply.
  ///
  /// This is only set for transform mutations.
  @objc let transform: CATransform3D

  /// The sigma of the Gaussian blur along the x axis.
  ///
  /// This is only set for backdrop filter mutations.
  @objc let blurSigmaX: Double

  /// The sigma of the Gaussian blur along the y axis.
  ///
  /// This is only set for backdrop filter mutations.
  @objc let blurSigmaY: Double

  private init(
    type: PlatformViewMutationInfoType, opacity: Double = 0, rect: CGRect = .zero,
    cornerRadii: FlutterPlatformViewCornerRadii = FlutterPlatformViewCornerRadii(),
    path: CGPath? = nil, transform: CATransform3D = CATransform3DIdentity,
    blurSigmaX: Double = 0, blurSigmaY: Double = 0
  ) {
    self.type = type
    self.opacity = opacity
    self.rect = rect
    self.cornerRadii = cornerRadii
    self.path = path
    self.transform = transform
    self.blurSigmaX = blurSigmaX
    self.blurSigmaY = blurSigmaY
  }

  @objc(mutationWithOpacity:)
  static func mutation(withOpacity opacity: Double) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .opacity, opacity: opacity)
  }

  @objc(mutationWithClipRect:)
  static func mutation(withClipRect rect: CGRect) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .clipRect, rect: rect)
  }

  @objc(mutationWithClipRoundedRect:radii:)
  static func mutation(
    withClipRoundedRect rect: CGRect, radii: FlutterPlatformViewCornerRadii
  ) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .clipRoundedRect, rect: rect, cornerRadii: radii)
  }

  @objc(mutationWithClipRoundedSuperellipse:radii:)
  static func mutation(
    withClipRoundedSuperellipse rect: CGRect, radii: FlutterPlatformViewCornerRadii
  ) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .clipRoundedSuperellipse, rect: rect, cornerRadii: radii)
  }

  @objc(mutationWithClipPath:)
  static func mutation(withClipPath path: CGPath) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .clipPath, path: path)
  }

  @objc(mutationWithTransform:)
  static func mutation(withTransform transform: CATransform3D) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .transform, transform: transform)
  }

  @objc(mutationWithBackdropFilterRect:blurSigmaX:blurSigmaY:)
  static func mutation(
    withBackdropFilterRect rect: CGRect, blurSigmaX: Double, blurSigmaY: Double
  ) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(
      type: .backdropFilter, rect: rect, blurSigmaX: blurSigmaX, blurSigmaY: blurSigmaY)
  }

  @objc(mutationWithBackdropClipRect:)
  static func mutation(withBackdropClipRect rect: CGRect) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .backdropClipRect, rect: rect)
  }

  @objc(mutationWithBackdropClipRoundedRect:radii:)
  static func mutation(
    withBackdropClipRoundedRect rect: CGRect, radii: FlutterPlatformViewCornerRadii
  ) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .backdropClipRoundedRect, rect: rect, cornerRadii: radii)
  }

  @objc(mutationWithBackdropClipRoundedSuperellipse:radii:)
  static func mutation(
    withBackdropClipRoundedSuperellipse rect: CGRect, radii: FlutterPlatformViewCornerRadii
  ) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(
      type: .backdropClipRoundedSuperellipse, rect: rect, cornerRadii: radii)
  }

  @objc(mutationWithBackdropClipPath:)
  static func mutation(withBackdropClipPath path: CGPath) -> PlatformViewMutationInfo {
    PlatformViewMutationInfo(type: .backdropClipPath, path: path)
  }

  override func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? PlatformViewMutationInfo else {
      return false
    }
    if self === other {
      return true
    }
    return type == other.type && opacity == other.opacity && rect == other.rect
      && cornerRadii == other.cornerRadii
      && CATransform3DEqualToTransform(transform, other.transform)
      && blurSigmaX == other.blurSigmaX && blurSigmaY == other.blurSigmaY && path == other.path
  }

  override var hash: Int {
    var hasher = Hasher()
    hasher.combine(type)
    hasher.combine(opacity)
    hasher.combine(transform.m41)
    hasher.combine(blurSigmaX)
    return hasher.finalize()
  }
}

/// The position, size, and mutations of a platform view in a frame.
///
/// This class holds the same information as `flutter::EmbeddedViewParams`, using Core Graphics
/// types in place of engine types. It is modelled on a `FlutterLayer` which in the embedder API,
/// contains a `FlutterPlatformView`.
///
/// Instances are created on the raster thread and read on the platform thread. They're immutable.
@objc(FlutterPlatformViewLayer)
final class PlatformViewLayer: NSObject, Sendable {

  /// The ID of the platform view.
  @objc let viewId: Int64

  /// The bounding rect of the platform view once its transforms have been applied, in physical
  /// pixels.
  @objc let boundingRect: CGRect

  /// The size of the platform view before its transforms are applied, scaled by the device pixel
  /// ratio.
  @objc let size: CGSize

  /// The mutations to apply to the platform view.
  ///
  /// These are ordered outermost first. The outermost mutation is the one furthest from the
  /// platform view in the layer tree.
  @objc let mutations: [PlatformViewMutationInfo]

  @objc(initWithViewId:boundingRect:size:mutations:)
  init(
    viewId: Int64, boundingRect: CGRect, size: CGSize, mutations: [PlatformViewMutationInfo]
  ) {
    self.viewId = viewId
    self.boundingRect = boundingRect
    self.size = size
    self.mutations = mutations
  }

  override func isEqual(_ object: Any?) -> Bool {
    guard let other = object as? PlatformViewLayer else {
      return false
    }
    return self === other
      || (viewId == other.viewId && boundingRect == other.boundingRect && size == other.size
        && mutations == other.mutations)
  }

  override var hash: Int {
    var hasher = Hasher()
    hasher.combine(viewId)
    hasher.combine(size.width)
    hasher.combine(size.height)
    hasher.combine(mutations.count)
    return hasher.finalize()
  }
}

extension FlutterPlatformViewCornerRadii: Equatable {
  /// Whether all four corners of `lhs` and `rhs` have the same radii.
  public static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.topLeft == rhs.topLeft && lhs.topRight == rhs.topRight
      && lhs.bottomRight == rhs.bottomRight && lhs.bottomLeft == rhs.bottomLeft
  }
}
