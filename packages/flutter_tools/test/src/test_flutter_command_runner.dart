// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/runner/flutter_command_runner.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'contexts.dart';
import 'fakes.dart';

export 'package:test/test.dart' hide isInstanceOf, test;

CommandRunner<void> createTestCommandRunner([
  FlutterCommand? command,
  Analytics? analytics,
  ToolContext? toolContext,
  FeatureFlags? featureFlags,
  Pub? pub,
  ApplicationPackageFactory? applicationPackageFactory,
]) {
  final FlutterCommandRunnerContext runnerContext = switch (command?.context) {
    final FlutterCommandContext commandContext => TestFlutterCommandRunnerContext.from(
      commandContext,
      analytics: analytics,
      applicationPackageFactory: applicationPackageFactory,
      featureFlags: featureFlags,
      pub: pub,
      toolContext: toolContext,
    ),
    null => TestFlutterCommandRunnerContext(
      analytics: analytics,
      applicationPackageFactory: applicationPackageFactory,
      featureFlags: featureFlags,
      pub: pub,
      toolContext: toolContext,
    ),
  };
  final runner = TestFlutterCommandRunner(context: runnerContext);
  if (command != null) {
    runner.addCommand(command);
  }
  return runner;
}

class _CreateProjectContext extends TestPubAndToolingCommandContext
    implements CreateCommandContext {
  _CreateProjectContext({
    required super.pub,
    required super.featureFlags,
    required super.toolContext,
  });

  @override
  Java? get java => null;

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  AnsiTerminal get terminal => toolContext.terminal;
}

/// Creates a flutter project in the [temp] directory using the
/// [arguments] list if specified, or `--no-pub` if not.
/// Returns the path to the flutter project.
Future<String> createProject(
  Directory temp, {
  String name = 'flutter_project',
  List<String>? arguments,
  ToolContext? toolContext,
}) async {
  arguments ??= <String>['--no-pub'];
  final String projectPath = temp.fileSystem.path.join(temp.path, name);
  final ToolContext resolvedToolContext = toolContext ?? FakeToolContext(fs: temp.fileSystem);
  final FeatureFlags resolvedFeatureFlags = TestFeatureFlags();
  final resolvedPub = Pub(featureFlags: resolvedFeatureFlags, toolContext: resolvedToolContext);
  final command = CreateCommand(
    context: _CreateProjectContext(
      featureFlags: resolvedFeatureFlags,
      pub: resolvedPub,
      toolContext: resolvedToolContext,
    ),
  );
  final CommandRunner<void> runner = createTestCommandRunner(
    command,
    null,
    resolvedToolContext,
    resolvedFeatureFlags,
    resolvedPub,
  );
  await runner.run(<String>['create', ...arguments, projectPath]);
  return projectPath;
}

class TestFlutterCommandRunner extends FlutterCommandRunner {
  factory TestFlutterCommandRunner({
    FlutterCommandRunnerContext? context,
    Analytics? analytics,
    AndroidContext? androidContext,
    ApplicationPackageFactory? applicationPackageFactory,
    CocoaPods? cocoaPods,
    DeviceManager? deviceManager,
    DevtoolsLauncher? devtoolsLauncher,
    Doctor? doctor,
    ExtensionManager? extensionManager,
    FeatureFlags? featureFlags,
    GradleUtils? gradleUtils,
    PlistParser? plistParser,
    Pub? pub,
    TemplatePathProvider? templatePathProvider,
    TemplateRenderer? templateRenderer,
    ToolContext? toolContext,
    bool verboseHelp = false,
  }) {
    final FlutterCommandRunnerContext resolvedContext =
        context != null &&
            analytics == null &&
            androidContext == null &&
            applicationPackageFactory == null &&
            cocoaPods == null &&
            deviceManager == null &&
            devtoolsLauncher == null &&
            doctor == null &&
            extensionManager == null &&
            featureFlags == null &&
            gradleUtils == null &&
            plistParser == null &&
            pub == null &&
            templatePathProvider == null &&
            templateRenderer == null &&
            toolContext == null
        ? context
        : context != null
        ? TestFlutterCommandRunnerContext.from(
            context,
            analytics: analytics,
            androidContext: androidContext,
            applicationPackageFactory: applicationPackageFactory,
            cocoaPods: cocoaPods,
            deviceManager: deviceManager,
            devtoolsLauncher: devtoolsLauncher,
            doctor: doctor,
            extensionManager: extensionManager,
            featureFlags: featureFlags,
            gradleUtils: gradleUtils,
            plistParser: plistParser,
            pub: pub,
            templatePathProvider: templatePathProvider,
            templateRenderer: templateRenderer,
            toolContext: toolContext,
          )
        : TestFlutterCommandRunnerContext(
            analytics: analytics,
            androidContext: androidContext,
            applicationPackageFactory: applicationPackageFactory,
            cocoaPods: cocoaPods,
            deviceManager: deviceManager,
            devtoolsLauncher: devtoolsLauncher,
            doctor: doctor,
            extensionManager: extensionManager,
            featureFlags: featureFlags,
            gradleUtils: gradleUtils,
            plistParser: plistParser,
            pub: pub,
            templatePathProvider: templatePathProvider,
            templateRenderer: templateRenderer,
            toolContext: toolContext,
          );
    return TestFlutterCommandRunner._(context: resolvedContext, verboseHelp: verboseHelp);
  }

  TestFlutterCommandRunner._({required super.context, super.verboseHelp}) : _context = context;

  final FlutterCommandRunnerContext _context;

  @override
  Future<void> runCommand(ArgResults topLevelResults) async {
    final FlutterCommandRunnerContext(:Cache cache, :FileSystem fs) = _context;
    // For compatibility with tests that set this to a relative path.
    cache.flutterRoot = fs.path.normalize(fs.path.absolute(cache.flutterRoot));
    return super.runCommand(topLevelResults);
  }

  @override
  void printUsage() {
    _context.logger.printStatus(usage);
  }
}
