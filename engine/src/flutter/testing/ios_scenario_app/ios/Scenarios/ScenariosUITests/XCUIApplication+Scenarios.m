// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#import "XCUIApplication+Scenarios.h"

@implementation XCUIApplication (Scenarios)

+ (instancetype)scenariosApplicationWithLaunchArguments:(NSArray<NSString*>*)launchArguments {
  XCUIApplication* application = [[XCUIApplication alloc] init];
  NSString* enableEmbedderAPI = NSProcessInfo.processInfo.environment[@"FLUTTER_IOS_EMBEDDER_API"];
  if (enableEmbedderAPI.boolValue) {
    application.launchArguments = [launchArguments arrayByAddingObject:@"--enable-embedder-api"];
  } else {
    application.launchArguments = launchArguments;
  }
  return application;
}

@end
