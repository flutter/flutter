// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import UIKit

/// The display features of a view, laid out the way `ViewportMetrics` expects them: four values
/// per feature in `bounds` (left, top, right, bottom) and one entry per feature in `types` and
/// `states`. `bounds` is in points; `FlutterViewController` scales it to physical pixels.
@objc(FlutterDisplayFeatureList)
final class DisplayFeatureList: NSObject {
  /// Mirrors the index order of `dart:ui`'s `DisplayFeatureType`.
  enum FeatureType: Int32 {
    case unknown = 0
    case fold = 1
    case hinge = 2
    case cutout = 3
  }

  /// Mirrors the index order of `dart:ui`'s `DisplayFeatureState`.
  enum FeatureState: Int32 {
    case unknown = 0
    case postureFlat = 1
    case postureHalfOpened = 2
  }

  /// What the mapping reads of a `UIView.ReservedRegion`, which cannot be created in a test.
  struct Region: Equatable {
    /// In the view's coordinates, in points.
    let frame: CGRect
    let isActive: Bool
  }

  @objc let bounds: [Double]
  @objc let types: [Int32]
  @objc let states: [Int32]

  /// Exposed to Objective-C for the `FlutterViewController` tests.
  @objc init(bounds: [Double], types: [Int32], states: [Int32]) {
    self.bounds = bounds
    self.types = types
    self.states = states
    super.init()
  }

  /// No display features. Exposed to Objective-C for the `FlutterViewController` tests.
  @objc override convenience init() {
    self.init(bounds: [], types: [], states: [])
  }

  /// The display features of `view`, read from its reserved regions.
  ///
  /// Call this during layout. UIKit tracks the reserved regions read in `viewDidLayoutSubviews`
  /// and lays the view out again when they change, so a read made there follows the fold as the
  /// device opens and closes without any other observation:
  /// https://developer.apple.com/documentation/uikit/automatic-observation-tracking
  @available(iOS 27.1, *)
  @MainActor
  @objc convenience init(view: UIView) {
    self.init(
      divisions: view.reservedRegions(kind: .division, options: .includeInactive).map(Region.init),
      occlusions: view.reservedRegions(kind: .occlusion).map(Region.init))
  }

  /// Maps reserved regions to display features the way the Android embedder maps its folding
  /// features and cutouts:
  ///
  /// * An active division (the device is partially folded) is a `fold` in `postureHalfOpened`
  ///   with the frame of the region. A fold rather than a hinge, because the inner display is one
  ///   continuous panel.
  /// * An inactive division (the device is flat) is a `fold` in `postureFlat` with zero width: the
  ///   crease line through the centre of the region. An inactive region places no constraint on
  ///   layout, and a zero-width flat fold is how `dart:ui` describes a crease that does not impede
  ///   drawing. Reported with its full frame instead, `DisplayFeatureSubScreen` would treat it as
  ///   an obstruction and split every dialog on a flat device.
  /// * An active occlusion (a camera in use) is a `cutout` in the `unknown` state, as `dart:ui`
  ///   requires. An inactive occlusion is not reported: the display under an idle camera is
  ///   fully usable.
  convenience init(divisions: [Region], occlusions: [Region]) {
    var bounds: [Double] = []
    var types: [Int32] = []
    var states: [Int32] = []
    func append(_ frame: CGRect, _ type: FeatureType, _ state: FeatureState) {
      bounds += [frame.minX, frame.minY, frame.maxX, frame.maxY]
      types.append(type.rawValue)
      states.append(state.rawValue)
    }
    for region in divisions {
      if region.isActive {
        append(region.frame, .fold, .postureHalfOpened)
      } else {
        append(Self.crease(of: region.frame), .fold, .postureFlat)
      }
    }
    for region in occlusions where region.isActive {
      append(region.frame, .cutout, .unknown)
    }
    self.init(bounds: bounds, types: types, states: states)
  }

  /// The zero-width line through the centre of a division, along its longer side.
  private static func crease(of frame: CGRect) -> CGRect {
    if frame.width < frame.height {
      return CGRect(x: frame.midX, y: frame.minY, width: 0, height: frame.height)
    }
    return CGRect(x: frame.minX, y: frame.midY, width: frame.width, height: 0)
  }
}

@available(iOS 27.1, *)
extension DisplayFeatureList.Region {
  init(_ region: UIView.ReservedRegion) {
    self.init(frame: region.frame, isActive: region.isActive)
  }
}
