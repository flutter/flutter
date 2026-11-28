// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/commands/analyze.dart';
import 'package:flutter_tools/src/commands/clean.dart';
import 'package:flutter_tools/src/commands/config.dart';
import 'package:flutter_tools/src/commands/custom_devices.dart';
import 'package:flutter_tools/src/commands/doctor.dart';
import 'package:flutter_tools/src/commands/emulators.dart';
import 'package:flutter_tools/src/custom_devices/custom_devices_config.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/emulator.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../contexts.dart';

/// Concrete test implementation of [AnalyzeCommandContext].
class TestAnalyzeCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BotDetector botDetector,
  @override required final ShutdownHooks shutdownHooks,
}) extends TestFlutterCommandContext implements AnalyzeCommandContext;

/// Concrete test implementation of [CleanCommandContext].
class TestCleanCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final Xcode xcode,
  @override required final XcodeProjectInterpreter xcodeProjectInterpreter,
}) extends TestFlutterCommandContext implements CleanCommandContext;

/// Concrete test implementation of [ConfigCommandContext].
class TestConfigCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final AndroidSdk? androidSdk,
  @override required final AndroidStudio? androidStudio,
  @override required final FeatureFlags featureFlags,
  @override required final Java? java,
}) extends TestFlutterCommandContext implements ConfigCommandContext;

/// Concrete test implementation of [CustomDevicesCommandContext].
class TestCustomDevicesCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final Analytics analytics,
  @override required final BuildSystem buildSystem,
  @override required final BuildTargets buildTargets,
  @override required final CustomDevicesConfig customDevicesConfig,
  @override required final FeatureFlags featureFlags,
  @override required final VisualStudio visualStudio,
}) extends TestFlutterCommandContext implements CustomDevicesCommandContext;

/// Concrete test implementation of [DoctorCommandContext].
class TestDoctorCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final AndroidSdk? androidSdk,
  @override required final Doctor doctor,
  @override required final Java? java,
}) extends TestFlutterCommandContext implements DoctorCommandContext;

/// Concrete test implementation of [EmulatorsCommandContext].
class TestEmulatorsCommandContext({
  super.base,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final Doctor doctor,
  @override required final EmulatorManager emulatorManager,
}) extends TestFlutterCommandContext implements EmulatorsCommandContext;
