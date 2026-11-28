// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/template.dart';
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
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/persistent_tool_state.dart';
import 'package:flutter_tools/src/template.dart';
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
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final AndroidSdk? androidSdk,
  @override required final BuildSystem buildSystem,
  @override required final FeatureFlags featureFlags,
  @override required final VisualStudio visualStudio,
  @override required final Xcode xcode,
}) extends TestFlutterCommandContext implements AssembleCommandContext;

/// Concrete test implementation of [ChannelCommandContext].
class TestChannelCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final Git git,
}) extends TestFlutterCommandContext implements ChannelCommandContext;

/// Concrete test implementation of [CreateCommandContext].
class TestCreateCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final CocoaPods cocoaPods,
  @override required final FeatureFlags featureFlags,
  @override required final GradleUtils gradleUtils,
  @override required final Java? java,
  @override required final PlistParser plistParser,
  @override required final Pub pub,
  @override required final TemplatePathProvider templatePathProvider,
  @override required final TemplateRenderer templateRenderer,
}) extends TestFlutterCommandContext implements CreateCommandContext;

/// Concrete test implementation of [DowngradeCommandContext].
class TestDowngradeCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final Git git,
  @override required final PersistentToolState persistentToolState,
}) extends TestFlutterCommandContext implements DowngradeCommandContext;

/// Concrete test implementation of [PackagesPubCommandContext].
class TestPackagesPubCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final FeatureFlags featureFlags,
}) extends TestFlutterCommandContext implements PackagesPubCommandContext;

/// Concrete test implementation of [PackagesCommandContext].
class TestPackagesCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final BuildSystem buildSystem,
  @override required final FeatureFlags featureFlags,
}) extends TestFlutterCommandContext implements PackagesCommandContext;

/// Concrete test implementation of [UpdatePackagesCommandContext].
class TestUpdatePackagesCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final FeatureFlags featureFlags,
}) extends TestFlutterCommandContext implements UpdatePackagesCommandContext;

/// Concrete test implementation of [UpgradeCommandContext].
class TestUpgradeCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final FeatureFlags featureFlags,
  @override required final Git git,
  @override required final PersistentToolState persistentToolState,
}) extends TestFlutterCommandContext implements UpgradeCommandContext;
