// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:args/args.dart';
import 'package:args/command_runner.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/runner/flutter_command_runner.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'contexts.dart';
import 'fake_process_manager.dart';
import 'fakes.dart';

export 'package:test/test.dart' hide isInstanceOf, test;

CommandRunner<void> createTestCommandRunner([
  FlutterCommand? command,
  Analytics? analytics,
  FlutterCommandRunnerContext? runnerContext,
  FeatureFlags? featureFlags,
]) {
  final FlutterCommandRunnerContext resolvedContext = switch ((runnerContext, command?.context)) {
    (final FlutterCommandRunnerContext explicitContext, _)
        when analytics == null && featureFlags == null =>
      explicitContext,
    (final FlutterCommandRunnerContext explicitContext, _) => TestFlutterCommandRunnerContext.from(
      explicitContext,
      analytics: analytics,
      featureFlags: featureFlags,
    ),
    (null, final FlutterCommandContext commandContext) => TestFlutterCommandRunnerContext.from(
      commandContext,
      analytics: analytics,
      featureFlags: featureFlags,
    ),
    (null, null) => TestFlutterCommandRunnerContext(
      analytics: analytics,
      featureFlags: featureFlags,
    ),
  };
  final runner = TestFlutterCommandRunner(context: resolvedContext);
  if (command != null) {
    runner.addCommand(command);
  }
  return runner;
}

class _CreateProjectContext extends TestPubAndToolingCommandContext
    implements CreateCommandContext, PubServiceContext {
  _CreateProjectContext({
    this._botDetector,
    super.cache,
    super.config,
    required super.featureFlags,
    super.fs,
    super.logger,
    super.os,
    super.platform,
    this._processManager,
    super.projectFactory,
    super.stdio,
    super.terminal,
  });

  final BotDetector? _botDetector;
  final ProcessManager? _processManager;

  @override
  late final BotDetector botDetector = _botDetector ?? const FakeBotDetector(false);

  @override
  JavaLocator get javaLocator => const JavaLocator.fixed(null);

  @override
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.any();

  late final Pub _resolvedPub = Pub(context: this);

  @override
  Pub get pub => _resolvedPub;
}

/// Creates a flutter project in the [temp] directory using the
/// [arguments] list if specified, or `--no-pub` if not.
/// Returns the path to the flutter project.
Future<String> createProject(
  Directory temp, {
  String name = 'flutter_project',
  List<String>? arguments,
  BotDetector? botDetector,
  Cache? cache,
  Config? config,
  FeatureFlags? featureFlags,
  FileSystem? fileSystem,
  Logger? logger,
  OperatingSystemUtils? os,
  Platform? platform,
  ProcessManager? processManager,
  FlutterProjectFactory? projectFactory,
  ShutdownHooks? shutdownHooks,
  Stdio? stdio,
  AnsiTerminal? terminal,
}) async {
  arguments ??= <String>['--no-pub'];
  final FileSystem resolvedFs = fileSystem ?? temp.fileSystem;
  final String projectPath = resolvedFs.path.join(temp.path, name);
  final FeatureFlags resolvedFeatureFlags = featureFlags ?? TestFeatureFlags();
  final createContext = _CreateProjectContext(
    botDetector: botDetector,
    cache: cache,
    config: config,
    featureFlags: resolvedFeatureFlags,
    fs: resolvedFs,
    logger: logger,
    os: os,
    platform: platform,
    processManager: processManager,
    projectFactory: projectFactory,
    stdio: stdio,
    terminal: terminal,
  );
  final command = CreateCommand(context: createContext);
  final CommandRunner<void> runner = createTestCommandRunner(
    command,
    null,
    TestFlutterCommandRunnerContext.from(
      createContext,
      botDetector: createContext.botDetector,
      processManager: createContext.processManager,
      shutdownHooks: shutdownHooks,
    ),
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
    bool verboseHelp = false,
  }) {
    final FlutterCommandRunnerContext resolvedContext =
        context != null &&
            analytics == null &&
            deviceManager == null &&
            devtoolsLauncher == null &&
            extensionManager == null &&
            featureFlags == null
        ? context
        : context != null
        ? TestFlutterCommandRunnerContext.from(
            context,
            analytics: analytics,
            deviceManager: deviceManager,
            devtoolsLauncher: devtoolsLauncher,
            extensionManager: extensionManager,
            featureFlags: featureFlags,
          )
        : TestFlutterCommandRunnerContext(
            analytics: analytics,
            deviceManager: deviceManager,
            devtoolsLauncher: devtoolsLauncher,
            extensionManager: extensionManager,
            featureFlags: featureFlags,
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
