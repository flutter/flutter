// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Testing
import UIKit

@testable import InternalFlutterSwift

// The iPhone Duo inner display as measured on the simulator: 951x669pt with a 40pt division
// through the centre, an active occlusion in the top right corner, and an occlusion for the camera
// that is inactive while the camera is off. The camera's coordinates are rounded.
extension DisplayFeatureList.Region {
  fileprivate static func division(active: Bool) -> Self {
    Self(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: active)
  }

  fileprivate static let corner = Self(
    frame: CGRect(x: 867, y: 0, width: 84, height: 120), isActive: true)

  fileprivate static let idleCamera = Self(
    frame: CGRect(x: 677, y: 21, width: 58, height: 37), isActive: false)
}

@Suite struct DisplayFeatureListTests {
  @Test func activeDivisionIsAHalfOpenedFold() {
    let features = DisplayFeatureList(divisions: [.division(active: true)], occlusions: [])

    #expect(features.types == [DisplayFeatureList.FeatureType.fold.rawValue])
    #expect(features.states == [DisplayFeatureList.FeatureState.postureHalfOpened.rawValue])
    #expect(features.active == [1])
    // Left, top, right, bottom, in points.
    #expect(features.bounds == [455.5, 0, 495.5, 669])
  }

  @Test func inactiveDivisionIsAFlatFoldWithItsFrame() {
    let features = DisplayFeatureList(divisions: [.division(active: false)], occlusions: [])

    #expect(features.types == [DisplayFeatureList.FeatureType.fold.rawValue])
    #expect(features.states == [DisplayFeatureList.FeatureState.postureFlat.rawValue])
    #expect(features.active == [0])
    #expect(features.bounds == [455.5, 0, 495.5, 669])
  }

  @Test func activeOcclusionIsACutoutInTheUnknownState() {
    let features = DisplayFeatureList(divisions: [], occlusions: [.corner])

    #expect(features.types == [DisplayFeatureList.FeatureType.cutout.rawValue])
    // dart:ui asserts this pairing in the DisplayFeature constructor.
    #expect(features.states == [DisplayFeatureList.FeatureState.unknown.rawValue])
    #expect(features.active == [1])
    #expect(features.bounds == [867, 0, 951, 120])
  }

  @Test func inactiveOcclusionIsAnInactiveCutoutWithItsFrame() {
    let features = DisplayFeatureList(divisions: [], occlusions: [.idleCamera])

    #expect(features.types == [DisplayFeatureList.FeatureType.cutout.rawValue])
    #expect(features.states == [DisplayFeatureList.FeatureState.unknown.rawValue])
    #expect(features.active == [0])
    #expect(features.bounds == [677, 21, 735, 58])
  }

  @Test func divisionsComeBeforeOcclusionsInParallelArrays() {
    let features = DisplayFeatureList(
      divisions: [.division(active: true)],
      occlusions: [.corner, .idleCamera])

    #expect(
      features.types == [
        DisplayFeatureList.FeatureType.fold.rawValue,
        DisplayFeatureList.FeatureType.cutout.rawValue,
        DisplayFeatureList.FeatureType.cutout.rawValue,
      ])
    #expect(features.states.count == 3)
    #expect(features.active == [1, 1, 0])
    #expect(features.bounds.count == 12)
  }

  @Test func emptyInitializerReportsNothing() {
    let features = DisplayFeatureList()

    #expect(features.bounds.isEmpty)
    #expect(features.types.isEmpty)
    #expect(features.states.isEmpty)
    #expect(features.active.isEmpty)
  }

  @available(iOS 27.1, *)
  @MainActor
  @Test func aViewWithNoReservedRegionsReportsNothing() {
    let features = DisplayFeatureList(view: UIView())

    #expect(features.types.isEmpty)
  }
}
