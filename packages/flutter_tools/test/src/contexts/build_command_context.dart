// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/commands/build.dart';
import 'package:flutter_tools/src/experimental/extension_build_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../android_common.dart';
import '../contexts.dart';
import '../fakes.dart';

/// Concrete test implementation of [VisualStudioContext].
class _TestVisualStudioContext({
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements VisualStudioContext;

/// Concrete test implementation of [BuildCommandContext].
class TestBuildCommandContext extends TestFlutterCommandContext implements BuildCommandContext {
  TestBuildCommandContext({
    super.base,
    super.artifacts,
    super.cache,
    super.config,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.processManager,
    super.processUtils,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.terminal,
    super.userMessages,
    this.analytics = const NoOpAnalytics(),
    this._androidBuilder,
    this.androidSdk,
    this.botDetector = const FakeBotDetector(false),
    this._buildSystem,
    this.buildTargets = const BuildTargetsImpl(),
    this._cocoaPods,
    this._extensionBuildManager,
    this._featureFlags,
    this._plistParser,
    this._templatePathProvider,
    this.templateRenderer = const MustacheTemplateRenderer(),
    this._visualStudio,
    this._xcode,
    this._xcodeProjectInterpreter,
  });

  final AndroidBuilder? _androidBuilder;
  final BuildSystem? _buildSystem;
  final CocoaPods? _cocoaPods;
  final ExtensionBuildManager? _extensionBuildManager;
  final FeatureFlags? _featureFlags;
  final PlistParser? _plistParser;
  final TemplatePathProvider? _templatePathProvider;
  final VisualStudio? _visualStudio;
  final Xcode? _xcode;
  final XcodeProjectInterpreter? _xcodeProjectInterpreter;

  @override
  final Analytics analytics;

  @override
  late final AndroidBuilder androidBuilder = _androidBuilder ?? FakeAndroidBuilder();

  @override
  final AndroidSdk? androidSdk;

  @override
  final BotDetector botDetector;

  @override
  late final BuildSystem buildSystem = _buildSystem ?? FakeBuildSystem();

  @override
  final BuildTargets buildTargets;

  @override
  late final CocoaPods cocoaPods = _cocoaPods ?? FakeCocoaPods();

  @override
  late final ExtensionBuildManager extensionBuildManager =
      _extensionBuildManager ??
      ExtensionBuildManager(
        extensionManager: FakeExtensionManager(),
        featureFlags: featureFlags,
        logger: logger,
      );

  @override
  late final FeatureFlags featureFlags = _featureFlags ?? TestFeatureFlags();

  @override
  late final PlistParser plistParser = _plistParser ?? FakePlistParser();

  @override
  late final TemplatePathProvider templatePathProvider =
      _templatePathProvider ?? TemplatePathProvider(flutterRoot: cache.flutterRoot);

  @override
  final TemplateRenderer templateRenderer;

  @override
  late final VisualStudio visualStudio =
      _visualStudio ??
      VisualStudio(
        context: _TestVisualStudioContext(
          fs: fs,
          logger: logger,
          os: os,
          platform: platform,
          processUtils: processUtils,
        ),
      );

  @override
  late final Xcode xcode = _xcode ?? FakeXcode();

  @override
  late final XcodeProjectInterpreter xcodeProjectInterpreter =
      _xcodeProjectInterpreter ?? FakeXcodeProjectInterpreter();
}
