// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/commands/build_ios.dart';
import 'package:flutter_tools/src/commands/build_ios_framework.dart';
import 'package:flutter_tools/src/commands/build_macos.dart';
import 'package:flutter_tools/src/commands/build_swift_package.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcode.dart';

import '../contexts.dart';

/// Concrete test implementation of [BuildFrameworkCommandContext].
class TestBuildFrameworkCommandContext({
  super.artifacts,
  super.base,
  super.cache,
  super.flutterVersion,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final CocoaPods cocoaPods,
  @override required final PlistParser plistParser,
  @override required final Xcode xcode,
}) extends TestFlutterCommandContext implements BuildFrameworkCommandContext;

/// Concrete test implementation of [BuildIOSCommandContext].
class TestBuildIOSCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final CocoaPods cocoaPods,
  @override required final PlistParser plistParser,
  @override required final Xcode xcode,
  @override required final XcodeProjectInterpreter xcodeProjectInterpreter,
}) extends TestFlutterCommandContext implements BuildIOSCommandContext;

/// Concrete test implementation of [BuildMacosCommandContext].
class TestBuildMacosCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final CocoaPods cocoaPods,
  @override required final FeatureFlags featureFlags,
  @override required final PlistParser plistParser,
  @override required final Xcode xcode,
  @override required final XcodeProjectInterpreter xcodeProjectInterpreter,
}) extends TestFlutterCommandContext implements BuildMacosCommandContext;

/// Concrete test implementation of [BuildSwiftPackageUtilsContext].
class TestBuildSwiftPackageUtilsContext({
  super.artifacts,
  super.base,
  super.cache,
  super.config,
  super.flutterVersion,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  super.projectFactory,
}) extends TestFlutterCommandContext implements BuildSwiftPackageUtilsContext;

/// Concrete test implementation of [BuildSwiftPackageContext].
class TestBuildSwiftPackageContext({
  super.artifacts,
  super.base,
  super.cache,
  super.config,
  super.flutterVersion,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  super.projectFactory,
  super.signals,
}) extends TestFlutterCommandContext implements BuildSwiftPackageContext;
