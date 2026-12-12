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
    // Left, top, right, bottom, in points.
    #expect(features.bounds == [455.5, 0, 495.5, 669])
  }

  @Test func inactiveDivisionIsAZeroWidthFlatFold() {
    let features = DisplayFeatureList(divisions: [.division(active: false)], occlusions: [])

    #expect(features.types == [DisplayFeatureList.FeatureType.fold.rawValue])
    #expect(features.states == [DisplayFeatureList.FeatureState.postureFlat.rawValue])
    // The crease line through the centre of the 40pt region.
    #expect(features.bounds == [475.5, 0, 475.5, 669])
  }

  @Test func creaseOfAHorizontalDivisionRunsAlongItsLength() {
    // The division of a device held in landscape.
    let division = DisplayFeatureList.Region(
      frame: CGRect(x: 0, y: 455.5, width: 669, height: 40), isActive: false)
    let features = DisplayFeatureList(divisions: [division], occlusions: [])

    #expect(features.bounds == [0, 475.5, 669, 475.5])
  }

  @Test func activeOcclusionIsACutoutInTheUnknownState() {
    let features = DisplayFeatureList(divisions: [], occlusions: [.occlusion(active: true)])

    #expect(features.types == [DisplayFeatureList.FeatureType.cutout.rawValue])
    // dart:ui asserts this pairing in the DisplayFeature constructor.
    #expect(features.states == [DisplayFeatureList.FeatureState.unknown.rawValue])
    #expect(features.bounds == [867, 0, 951, 120])
  }

  @Test func inactiveOcclusionIsNotReported() {
    let features = DisplayFeatureList(divisions: [], occlusions: [.occlusion(active: false)])

    #expect(features.types.isEmpty)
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
    #expect(features.bounds.count == 8)
  }

  @Test func emptyInitializerReportsNothing() {
    let features = DisplayFeatureList()

    #expect(features.bounds.isEmpty)
    #expect(features.types.isEmpty)
    #expect(features.states.isEmpty)
  }

  @available(iOS 27.1, *)
  @MainActor
  @Test func aViewWithNoReservedRegionsReportsNothing() {
    let features = DisplayFeatureList(view: UIView())

    #expect(features.types.isEmpty)
  }
}
