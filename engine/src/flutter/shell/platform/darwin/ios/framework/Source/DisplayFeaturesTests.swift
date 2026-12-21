// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import Testing
import UIKit

@testable import InternalFlutterSwift

// The iPhone Duo inner display as measured on the simulator: 951x669pt with a 40pt division
// through the centre and an 84x120pt camera region in the top right corner.
extension DisplayFeatureList.Region {
  fileprivate static func division(active: Bool) -> Self {
    Self(frame: CGRect(x: 455.5, y: 0, width: 40, height: 669), isActive: active)
  }

  fileprivate static func occlusion(active: Bool) -> Self {
    Self(frame: CGRect(x: 867, y: 0, width: 84, height: 120), isActive: active)
  }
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
    // The region keeps its frame while inactive; the flag says it is out of the way.
    #expect(features.bounds == [455.5, 0, 495.5, 669])
  }

  @Test func activeOcclusionIsACutoutInTheUnknownState() {
    let features = DisplayFeatureList(divisions: [], occlusions: [.occlusion(active: true)])

    #expect(features.types == [DisplayFeatureList.FeatureType.cutout.rawValue])
    // dart:ui asserts this pairing in the DisplayFeature constructor.
    #expect(features.states == [DisplayFeatureList.FeatureState.unknown.rawValue])
    #expect(features.active == [1])
    #expect(features.bounds == [867, 0, 951, 120])
  }

  @Test func inactiveOcclusionIsNotReported() {
    let features = DisplayFeatureList(divisions: [], occlusions: [.occlusion(active: false)])

    #expect(features.types.isEmpty)
    #expect(features.active.isEmpty)
    #expect(features.bounds.isEmpty)
  }

  @Test func divisionsComeBeforeOcclusionsInParallelArrays() {
    let features = DisplayFeatureList(
      divisions: [.division(active: true)],
      occlusions: [.occlusion(active: true), .occlusion(active: false)])

    #expect(
      features.types == [
        DisplayFeatureList.FeatureType.fold.rawValue,
        DisplayFeatureList.FeatureType.cutout.rawValue,
      ])
    #expect(features.states.count == 2)
    #expect(features.active == [1, 1])
    #expect(features.bounds.count == 8)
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
