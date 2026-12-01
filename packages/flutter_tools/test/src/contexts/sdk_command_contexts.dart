// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/android/android_builder.dart';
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
import 'package:flutter_tools/src/emulator.dart';
import 'package:flutter_tools/src/experimental/extension_clean_manager.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';

import '../android_common.dart';
import '../contexts.dart';
import '../fakes.dart';

/// Concrete test implementation of [AnalyzeCommandContext].
class TestAnalyzeCommandContext extends TestFlutterCommandContext implements AnalyzeCommandContext {
  TestAnalyzeCommandContext({
    super.analytics,
    super.base,
    super.featureFlags,
    super.fs,
    super.logger,
    super.platform,
    super.processManager,
    this._androidBuilder,
    required this.botDetector,
    required this.shutdownHooks,
  });

  final AndroidBuilder? _androidBuilder;

  @override
  late final AndroidBuilder androidBuilder = _androidBuilder ?? FakeAndroidBuilder();

  @override
  final BotDetector botDetector;

  @override
  final ShutdownHooks shutdownHooks;
}

/// Concrete test implementation of [CleanCommandContext].
class TestCleanCommandContext extends TestFlutterCommandContext implements CleanCommandContext {
  TestCleanCommandContext({
    super.analytics,
    super.base,
    super.featureFlags,
    super.fs,
    super.logger,
    super.platform,
    super.processManager,
    this._extensionCleanManager,
    required this.xcode,
    required this.xcodeProjectInterpreter,
  });

  final ExtensionCleanManager? _extensionCleanManager;

  @override
  late final ExtensionCleanManager extensionCleanManager =
      _extensionCleanManager ??
      ExtensionCleanManager(
        extensionManager: FakeExtensionManager(),
        featureFlags: featureFlags,
        logger: logger,
      );

  @override
  final Xcode xcode;

  @override
  final XcodeProjectInterpreter xcodeProjectInterpreter;
}

/// Concrete test implementation of [ConfigCommandContext].
class TestConfigCommandContext extends TestFlutterCommandContext implements ConfigCommandContext {
  TestConfigCommandContext({
    super.analytics,
    super.base,
    super.featureFlags,
    super.fs,
    super.logger,
    super.platform,
    super.processManager,
    required this.androidSdk,
    required this.androidStudio,
    this._extensionManager,
    required this.java,
  });

  final ExtensionManager? _extensionManager;

  @override
  final AndroidSdk? androidSdk;

  @override
  final AndroidStudio? androidStudio;

  @override
  late final ExtensionManager extensionManager = _extensionManager ?? FakeExtensionManager();

  @override
  final Java? java;
}

/// Concrete test implementation of [CustomDevicesCommandContext].
class TestCustomDevicesCommandContext({
  super.analytics,
  super.base,
  super.featureFlags,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final BuildSystem buildSystem,
  @override required final BuildTargets buildTargets,
  @override required final CustomDevicesConfig customDevicesConfig,
  @override required final VisualStudio visualStudio,
}) extends TestFlutterCommandContext implements CustomDevicesCommandContext;

/// Concrete test implementation of [DoctorCommandContext].
class TestDoctorCommandContext extends TestFlutterCommandContext implements DoctorCommandContext {
  TestDoctorCommandContext({
    super.analytics,
    super.base,
    super.doctor,
    super.featureFlags,
    super.fs,
    super.logger,
    super.platform,
    super.processManager,
    required this.androidSdk,
    this._extensionManager,
    required this.java,
  });

  final ExtensionManager? _extensionManager;

  @override
  final AndroidSdk? androidSdk;

  @override
  late final ExtensionManager extensionManager = _extensionManager ?? FakeExtensionManager();

  @override
  final Java? java;
}

/// Concrete test implementation of [EmulatorsCommandContext].
class TestEmulatorsCommandContext({
  super.analytics,
  super.base,
  super.doctor,
  super.featureFlags,
  super.fs,
  super.logger,
  super.platform,
  super.processManager,
  @override required final EmulatorManager emulatorManager,
}) extends TestFlutterCommandContext implements EmulatorsCommandContext;
