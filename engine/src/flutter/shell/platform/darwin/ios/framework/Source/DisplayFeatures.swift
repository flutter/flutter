// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import UIKit

/// The display features of a view, laid out the way `ViewportMetrics` expects them: four values
/// per feature in `bounds` (left, top, right, bottom) and one entry per feature in `types`,
/// `states` and `active`. `bounds` is in points; `FlutterViewController` scales it to physical
/// pixels.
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
  /// 1 for a feature that constrains layout, 0 for one that is reported but out of the way.
  @objc let active: [Int32]

  /// Exposed to Objective-C for the `FlutterViewController` tests.
  @objc init(bounds: [Double], types: [Int32], states: [Int32], active: [Int32]) {
    self.bounds = bounds
    self.types = types
    self.states = states
    self.active = active
    super.init()
  }

  /// No display features. Exposed to Objective-C for the `FlutterViewController` tests.
  @objc override convenience init() {
    self.init(bounds: [], types: [], states: [], active: [])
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
  /// * An inactive division (the device is flat) is a `fold` in `postureFlat` with its full frame
  ///   and `isActive == false`. The crease is still where it is, but it places no constraint on
  ///   layout; `DisplayFeatureSubScreen` skips inactive features, so a flat device is not split.
  /// * An active occlusion (a camera in use) is a `cutout` in the `unknown` state, as `dart:ui`
  ///   requires. An inactive occlusion is not reported: the display under an idle camera is
  ///   fully usable.
  convenience init(divisions: [Region], occlusions: [Region]) {
    var bounds: [Double] = []
    var types: [Int32] = []
    var states: [Int32] = []
    var active: [Int32] = []
    func append(_ region: Region, _ type: FeatureType, _ state: FeatureState) {
      bounds += [region.frame.minX, region.frame.minY, region.frame.maxX, region.frame.maxY]
      types.append(type.rawValue)
      states.append(state.rawValue)
      active.append(region.isActive ? 1 : 0)
    }
    for region in divisions {
      append(region, .fold, region.isActive ? .postureHalfOpened : .postureFlat)
    }
    for region in occlusions where region.isActive {
      append(region, .cutout, .unknown)
    }
    self.init(bounds: bounds, types: types, states: states, active: active)
  }
}

@available(iOS 27.1, *)
extension DisplayFeatureList.Region {
  init(_ region: UIView.ReservedRegion) {
    self.init(frame: region.frame, isActive: region.isActive)
  }
}
