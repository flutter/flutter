// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/commands/build_ios.dart';
import 'package:flutter_tools/src/commands/build_ios_framework.dart';
import 'package:flutter_tools/src/commands/build_macos.dart';
import 'package:flutter_tools/src/commands/build_swift_package.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/xcode.dart';

import '../contexts.dart';
import '../fakes.dart';

/// Concrete test implementation of [BuildFrameworkCommandContext].
class TestBuildFrameworkCommandContext extends TestFlutterCommandContext
    implements BuildFrameworkCommandContext {
  TestBuildFrameworkCommandContext({
    super.analytics,
    super.artifacts,
    super.base,
    super.cache,
    super.cocoaPods,
    super.featureFlags,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.platform,
    super.plistParser,
    super.processManager,
    super.templateRenderer,
    this._buildSystem,
    required this.xcode,
  });

  final BuildSystem? _buildSystem;

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  final Xcode xcode;
}

/// Concrete test implementation of [BuildIOSCommandContext].
class TestBuildIOSCommandContext extends TestFlutterCommandContext
    implements BuildIOSCommandContext {
  TestBuildIOSCommandContext({
    super.analytics,
    super.base,
    super.cocoaPods,
    super.featureFlags,
    super.fs,
    super.logger,
    super.platform,
    super.plistParser,
    super.processManager,
    super.templateRenderer,
    required this.botDetector,
    this._buildSystem,
    required this.xcode,
    required this.xcodeProjectInterpreter,
  });

  final BuildSystem? _buildSystem;

  @override
  final BotDetector botDetector;

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  final Xcode xcode;

  @override
  final XcodeProjectInterpreter xcodeProjectInterpreter;
}

/// Concrete test implementation of [BuildMacosCommandContext].
class TestBuildMacosCommandContext extends TestFlutterCommandContext
    implements BuildMacosCommandContext {
  TestBuildMacosCommandContext({
    super.analytics,
    super.base,
    super.cocoaPods,
    super.featureFlags,
    super.fs,
    super.logger,
    super.platform,
    super.plistParser,
    super.processManager,
    super.templateRenderer,
    required this.botDetector,
    this._buildSystem,
    required this.xcode,
    required this.xcodeProjectInterpreter,
  });

  final BuildSystem? _buildSystem;

  @override
  final BotDetector botDetector;

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  final Xcode xcode;

  @override
  final XcodeProjectInterpreter xcodeProjectInterpreter;
}

/// Concrete test implementation of [BuildSwiftPackageUtilsContext].
class TestBuildSwiftPackageUtilsContext extends TestFlutterCommandContext
    implements BuildSwiftPackageUtilsContext {
  TestBuildSwiftPackageUtilsContext({
    super.analytics,
    super.artifacts,
    super.base,
    super.cache,
    super.cocoaPods,
    super.config,
    super.featureFlags,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.platform,
    super.processManager,
    super.projectFactory,
    super.templatePathProvider,
    super.templateRenderer,
    this._buildSystem,
    this._xcode,
  });

  final BuildSystem? _buildSystem;
  final Xcode? _xcode;

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  late final Xcode xcode = _xcode ?? FakeXcode();
}

/// Concrete test implementation of [BuildSwiftPackageContext].
class TestBuildSwiftPackageContext extends TestFlutterCommandContext
    implements BuildSwiftPackageContext {
  TestBuildSwiftPackageContext({
    super.analytics,
    super.artifacts,
    super.base,
    super.cache,
    super.cocoaPods,
    super.config,
    super.featureFlags,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.platform,
    super.processManager,
    super.projectFactory,
    super.signals,
    super.templatePathProvider,
    super.templateRenderer,
    this._buildSystem,
    this._xcode,
  });

  final BuildSystem? _buildSystem;
  final Xcode? _xcode;

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  late final Xcode xcode = _xcode ?? FakeXcode();
}
