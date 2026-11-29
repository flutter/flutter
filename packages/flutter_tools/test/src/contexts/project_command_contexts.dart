// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/assemble.dart';
import 'package:flutter_tools/src/commands/channel.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/commands/downgrade.dart';
import 'package:flutter_tools/src/commands/packages.dart';
import 'package:flutter_tools/src/commands/update_packages.dart';
import 'package:flutter_tools/src/commands/upgrade.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/git.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/persistent_tool_state.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:process/process.dart';

import '../contexts.dart';

/// Concrete test implementation of [PubServiceContext].
class TestPubServiceContext({
  @override required final BotDetector botDetector,
  @override required final Cache cache,
  @override required final FeatureFlags featureFlags,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
}) implements PubServiceContext;

/// Concrete test implementation of [AssembleCommandContext].
class TestAssembleCommandContext({
  super.analytics,
  super.base,
  super.featureFlags,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final AndroidSdk? androidSdk,
  @override required final BuildSystem buildSystem,
  @override required final VisualStudio visualStudio,
  @override required final Xcode xcode,
}) extends TestFlutterCommandContext implements AssembleCommandContext;

/// Concrete test implementation of [ChannelCommandContext].
class TestChannelCommandContext({
  super.analytics,
  super.base,
  super.featureFlags,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final Git git,
}) extends TestFlutterCommandContext implements ChannelCommandContext;

/// Concrete test implementation of [CreateCommandContext].
class TestCreateCommandContext({
  super.analytics,
  super.base,
  super.cocoaPods,
  super.featureFlags,
  super.fs,
  super.gradleUtils,
  super.logger,
  super.platform,
  super.plistParser,
  super.processManager,
  super.pub,
  super.templatePathProvider,
  super.templateRenderer,
  @override required final Java? java,
}) extends TestFlutterCommandContext implements CreateCommandContext;

/// Concrete test implementation of [DowngradeCommandContext].
class TestDowngradeCommandContext({
  super.analytics,
  super.base,
  super.featureFlags,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final Git git,
  @override required final PersistentToolState persistentToolState,
}) extends TestFlutterCommandContext implements DowngradeCommandContext;

/// Concrete test implementation of [PackagesPubCommandContext].
class TestPackagesPubCommandContext({
  super.analytics,
  super.base,
  super.featureFlags,
  super.fs,
  super.gradleUtils,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
}) extends TestFlutterCommandContext implements PackagesPubCommandContext;

/// Concrete test implementation of [PackagesCommandContext].
class TestPackagesCommandContext({
  super.analytics,
  super.base,
  super.featureFlags,
  super.fs,
  super.gradleUtils,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final BuildSystem buildSystem,
}) extends TestFlutterCommandContext implements PackagesCommandContext;

/// Concrete test implementation of [UpdatePackagesCommandContext].
class TestUpdatePackagesCommandContext({
  super.analytics,
  super.base,
  super.featureFlags,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
}) extends TestFlutterCommandContext implements UpdatePackagesCommandContext;

/// Concrete test implementation of [UpgradeCommandContext].
class TestUpgradeCommandContext({
  super.analytics,
  super.base,
  super.featureFlags,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final Git git,
  @override required final PersistentToolState persistentToolState,
}) extends TestFlutterCommandContext implements UpgradeCommandContext;
