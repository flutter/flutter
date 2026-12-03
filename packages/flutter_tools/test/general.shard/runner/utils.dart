// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/runner/flutter_command_runner.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/contexts.dart';
import '../../src/test_flutter_command_runner.dart';

typedef CommandFunction = Future<FlutterCommandResult> Function();

class DummyFlutterCommand extends FlutterCommand<TargetDevicesCommandContext>
    with TargetDevicesCommandMixin<TargetDevicesCommandContext> {
  DummyFlutterCommand({
    this.shouldUpdateCache = false,
    this.noUsagePath = false,
    this.name = 'dummy',
    this.commandFunction,
    this.packagesPath,
    this.fileSystemScheme,
    this.fileSystemRoots = const <String>[],
    TargetDevicesCommandContext? context,
    Analytics? analytics,
    FeatureFlags? featureFlags,
    DeviceManager? deviceManager,
    Doctor? doctor,
  }) : super(
         context:
             context != null &&
                 analytics == null &&
                 deviceManager == null &&
                 doctor == null &&
                 featureFlags == null
             ? context
             : context != null
             ? TestTargetDevicesCommandContext.from(
                 context,
                 analytics: analytics,
                 deviceManager: deviceManager,
                 doctor: doctor,
                 featureFlags: featureFlags,
               )
             : TestTargetDevicesCommandContext(
                 analytics: analytics,
                 deviceManager: deviceManager,
                 doctor: doctor,
                 featureFlags: featureFlags,
               ),
       );

  @override
  FlutterCommandRunner? get runner => super.runner ?? _fallbackRunner;
  late final FlutterCommandRunner _fallbackRunner = TestFlutterCommandRunner(
    context: TestFlutterCommandRunnerContext.from(context),
  );

  final bool noUsagePath;
  final CommandFunction? commandFunction;

  @override
  final bool shouldUpdateCache;

  @override
  String get description => 'does nothing';

  @override
  Future<String?> get usagePath async => noUsagePath ? null : super.usagePath;

  @override
  final String name;

  @override
  Future<FlutterCommandResult> runCommand() async {
    return commandFunction == null ? FlutterCommandResult.fail() : await commandFunction!();
  }

  @override
  final String? packagesPath;

  @override
  final String? fileSystemScheme;

  @override
  final List<String> fileSystemRoots;
}
