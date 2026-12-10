// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "XCUIApplication+Scenarios.h"

@implementation XCUIApplication (Scenarios)

+ (instancetype)scenariosApplicationWithLaunchArguments:(NSArray<NSString*>*)launchArguments {
  XCUIApplication* application = [[XCUIApplication alloc] init];
  // UI tests run in a separate runner process, so the scheme's launch arguments are passed to the
  // runner, not the app. Forward the embedder API flag to the app.
  if ([NSProcessInfo.processInfo.arguments containsObject:@"--enable-embedder-api"]) {
    application.launchArguments = [launchArguments arrayByAddingObject:@"--enable-embedder-api"];
  } else {
    application.launchArguments = launchArguments;
  }
  return application;
}

@end
