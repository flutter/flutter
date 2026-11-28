// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/runner/flutter_command_runner.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'contexts.dart';
import 'contexts/project_command_contexts.dart';
import 'fakes.dart';

export 'package:test/test.dart' hide isInstanceOf, test;

CommandRunner<void> createTestCommandRunner([
  FlutterCommand? command,
  Analytics? analytics,
  ToolContext? toolContext,
  FeatureFlags? featureFlags,
  Pub? pub,
  ApplicationPackageFactory? applicationPackageFactory,
  FlutterCommandContext? commandContext,
]) {
  final FlutterCommandContext? resolvedContext = commandContext ?? toolContext ?? command?.context;
  final runner = TestFlutterCommandRunner(
    analytics: analytics,
    applicationPackageFactory: applicationPackageFactory,
    commandContext: resolvedContext,
    featureFlags: featureFlags,
    pub: pub,
  );
  if (command != null) {
    runner.addCommand(command);
  }
  return runner;
}

/// Creates a flutter project in the [temp] directory using the
/// [arguments] list if specified, or `--no-pub` if not.
/// Returns the path to the flutter project.
Future<String> createProject(
  Directory temp, {
  String name = 'flutter_project',
  List<String>? arguments,
  ToolContext? toolContext,
  FlutterCommandContext? commandContext,
}) async {
  arguments ??= <String>['--no-pub'];
  final String projectPath = temp.fileSystem.path.join(temp.path, name);
  final FlutterCommandContext resolvedContext =
      commandContext ?? toolContext ?? TestFlutterCommandContext(fs: temp.fileSystem);
  final FeatureFlags resolvedFeatureFlags = TestFeatureFlags();
  final resolvedPub = Pub(
    context: TestPubServiceContext(
      botDetector: toolContext?.botDetector ?? const FakeBotDetector(false),
      cache: resolvedContext.cache,
      featureFlags: resolvedFeatureFlags,
      fs: resolvedContext.fs,
      logger: resolvedContext.logger,
      platform: resolvedContext.platform,
      processManager: resolvedContext.processManager,
    ),
  );
  final createContext = TestCreateCommandContext(
    base: resolvedContext,
    cocoaPods: FakeCocoaPods(),
    featureFlags: resolvedFeatureFlags,
    gradleUtils: FakeGradleUtils(),
    java: null,
    plistParser: FakePlistParser(),
    pub: resolvedPub,
    templatePathProvider: TemplatePathProvider(flutterRoot: resolvedContext.cache.flutterRoot),
    templateRenderer: const MustacheTemplateRenderer(),
  );
  final command = CreateCommand(context: createContext);
  final CommandRunner<void> runner = createTestCommandRunner(
    command,
    null,
    null,
    resolvedFeatureFlags,
    resolvedPub,
    null,
    createContext,
  );
  await runner.run(<String>['create', ...arguments, projectPath]);
  return projectPath;
}

class TestFlutterCommandRunner extends FlutterCommandRunner {
  factory TestFlutterCommandRunner({
    FlutterCommandRunnerContext? context,
    FlutterCommandContext? commandContext,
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
        context ??
        TestFlutterCommandRunnerContext(
          base: commandContext ?? toolContext,
          analytics: analytics,
          applicationPackageFactory: applicationPackageFactory,
          cocoaPods: cocoaPods,
          deviceManager: deviceManager,
          devtoolsLauncher: devtoolsLauncher,
          doctor: doctor,
          extensionManager: extensionManager,
          featureFlags: featureFlags,
          gradleUtils: gradleUtils ?? androidContext?.gradleUtils,
          plistParser: plistParser,
          pub: pub,
          templatePathProvider: templatePathProvider,
          templateRenderer: templateRenderer,
        );
    return TestFlutterCommandRunner._(context: resolvedContext, verboseHelp: verboseHelp);
  }

  TestFlutterCommandRunner._({required super.context, super.verboseHelp});

  @override
  Future<void> runCommand(ArgResults topLevelResults) async {
    // For compatibility with tests that set this to a relative path.
    context.cache.flutterRoot = context.fs.path.normalize(
      context.fs.path.absolute(context.cache.flutterRoot),
    );
    return super.runCommand(topLevelResults);
  }

  @override
  void printUsage() {
    context.logger.printStatus(usage);
  }
}
