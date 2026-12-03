// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/runner/flutter_command_runner.dart';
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
]) {
  final FlutterCommandRunnerContext runnerContext = switch (command?.context) {
    final FlutterCommandContext commandContext => TestFlutterCommandRunnerContext.from(
      commandContext,
      analytics: analytics,
      featureFlags: featureFlags,
      toolContext: toolContext,
    ),
    null => TestFlutterCommandRunnerContext(
      analytics: analytics,
      featureFlags: featureFlags,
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
  final resolvedPub = Pub(
    context: _ToolContextPubServiceContext(
      featureFlags: resolvedFeatureFlags,
      toolContext: resolvedToolContext,
    ),
  );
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
  );
  await runner.run(<String>['create', ...arguments, projectPath]);
  return projectPath;
}

class TestFlutterCommandRunner extends FlutterCommandRunner {
  factory TestFlutterCommandRunner({
    FlutterCommandRunnerContext? context,
    Analytics? analytics,
    DeviceManager? deviceManager,
    DevtoolsLauncher? devtoolsLauncher,
    ExtensionManager? extensionManager,
    FeatureFlags? featureFlags,
    ToolContext? toolContext,
    bool verboseHelp = false,
  }) {
    final FlutterCommandRunnerContext resolvedContext =
        context != null &&
            analytics == null &&
            deviceManager == null &&
            devtoolsLauncher == null &&
            extensionManager == null &&
            featureFlags == null &&
            toolContext == null
        ? context
        : context != null
        ? TestFlutterCommandRunnerContext.from(
            context,
            analytics: analytics,
            deviceManager: deviceManager,
            devtoolsLauncher: devtoolsLauncher,
            extensionManager: extensionManager,
            featureFlags: featureFlags,
            toolContext: toolContext,
          )
        : TestFlutterCommandRunnerContext(
            analytics: analytics,
            deviceManager: deviceManager,
            devtoolsLauncher: devtoolsLauncher,
            extensionManager: extensionManager,
            featureFlags: featureFlags,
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

class _ToolContextPubServiceContext implements PubServiceContext {
  const _ToolContextPubServiceContext({required this.featureFlags, required this._toolContext});

  @override
  final FeatureFlags featureFlags;

  final ToolContext _toolContext;

  @override
  BotDetector get botDetector => _toolContext.botDetector;

  @override
  Cache get cache => _toolContext.cache;

  @override
  FileSystem get fs => _toolContext.fs;

  @override
  Logger get logger => _toolContext.logger;

  @override
  Platform get platform => _toolContext.platform;

  @override
  ProcessManager get processManager => _toolContext.processManager;
}
