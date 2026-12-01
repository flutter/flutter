// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_TESTING_IOS_SCENARIO_APP_IOS_SCENARIOS_SCENARIOSUITESTS_XCUIAPPLICATION_SCENARIOS_H_
#define FLUTTER_TESTING_IOS_SCENARIO_APP_IOS_SCENARIOS_SCENARIOSUITESTS_XCUIAPPLICATION_SCENARIOS_H_

#import <XCTest/XCTest.h>

NS_ASSUME_NONNULL_BEGIN

@interface XCUIApplication (Scenarios)

/// Returns an application that launches the Scenarios app with the specified launch arguments.
///
/// If the `FLUTTER_IOS_EMBEDDER_API` environment variable is set in the test runner process, also
/// passes `--enable-embedder-api` to run the app with the iOS embedder API enabled.
+ (instancetype)scenariosApplicationWithLaunchArguments:(NSArray<NSString*>*)launchArguments;

@end

NS_ASSUME_NONNULL_END

#endif  // FLUTTER_TESTING_IOS_SCENARIO_APP_IOS_SCENARIOS_SCENARIOSUITESTS_XCUIAPPLICATION_SCENARIOS_H_
