// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/commands/build_aar.dart';
import 'package:flutter_tools/src/commands/build_apk.dart';
import 'package:flutter_tools/src/commands/build_appbundle.dart';
import 'package:flutter_tools/src/commands/build_bundle.dart';
import 'package:flutter_tools/src/commands/build_linux.dart';
import 'package:flutter_tools/src/commands/build_web.dart';
import 'package:flutter_tools/src/commands/build_windows.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../contexts.dart';

/// Concrete test implementation of [VisualStudioContext].
class _TestVisualStudioContext({
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements VisualStudioContext;

/// Concrete test implementation of [BuildAarCommandContext].
class TestBuildAarCommandContext({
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
  @override required final AndroidBuilder androidBuilder,
  @override final AndroidSdk? androidSdk,
}) extends TestFlutterCommandContext implements BuildAarCommandContext;

/// Concrete test implementation of [BuildApkCommandContext].
class TestBuildApkCommandContext({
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
  @override required final AndroidBuilder androidBuilder,
  @override final AndroidSdk? androidSdk,
}) extends TestFlutterCommandContext implements BuildApkCommandContext;

/// Concrete test implementation of [BuildAppBundleCommandContext].
class TestBuildAppBundleCommandContext({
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
  @override required final AndroidBuilder androidBuilder,
  @override final AndroidSdk? androidSdk,
  @override
  final TemplatePathProvider templatePathProvider = const TemplatePathProvider(flutterRoot: ''),
  @override final TemplateRenderer templateRenderer = const MustacheTemplateRenderer(),
}) extends TestFlutterCommandContext implements BuildAppBundleCommandContext;

/// Concrete test implementation of [BuildBundleCommandContext].
class TestBuildBundleCommandContext({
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
  @override final Analytics analytics = const NoOpAnalytics(),
  @override final AndroidSdk? androidSdk,
  @override required final BuildSystem buildSystem,
  @override final BuildTargets buildTargets = const BuildTargetsImpl(),
  @override required final FeatureFlags featureFlags,
  VisualStudio? visualStudio,
}) extends TestFlutterCommandContext implements BuildBundleCommandContext {
  final VisualStudio? _visualStudio = visualStudio;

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
}

/// Concrete test implementation of [BuildLinuxCommandContext].
class TestBuildLinuxCommandContext({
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
  @override final Analytics analytics = const NoOpAnalytics(),
  @override required final FeatureFlags featureFlags,
}) extends TestFlutterCommandContext implements BuildLinuxCommandContext;

/// Concrete test implementation of [BuildWebCommandContext].
class TestBuildWebCommandContext({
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
  @override required final BuildSystem buildSystem,
  @override final BuildTargets buildTargets = const BuildTargetsImpl(),
  @override required final FeatureFlags featureFlags,
}) extends TestFlutterCommandContext implements BuildWebCommandContext;

/// Concrete test implementation of [BuildWindowsCommandContext].
class TestBuildWindowsCommandContext({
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
  @override final Analytics analytics = const NoOpAnalytics(),
  @override required final FeatureFlags featureFlags,
  @override required final VisualStudio visualStudio,
}) extends TestFlutterCommandContext implements BuildWindowsCommandContext;
