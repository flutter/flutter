// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/analyze.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/project_validator.dart';
import 'package:flutter_tools/src/project_validator_result.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';

class ProjectValidatorDummy extends ProjectValidator {
  @override
  Future<List<ProjectValidatorResult>> start(
    FlutterProject project, {
    Logger? logger,
    FileSystem? fileSystem,
  }) async {
    return <ProjectValidatorResult>[
      const ProjectValidatorResult(
        name: 'pass',
        value: 'value',
        status: StatusProjectValidator.success,
      ),
      const ProjectValidatorResult(
        name: 'fail',
        value: 'my error',
        status: StatusProjectValidator.error,
      ),
      const ProjectValidatorResult(
        name: 'pass two',
        value: 'pass',
        warning: 'my warning',
        status: StatusProjectValidator.warning,
      ),
    ];
  }

  @override
  bool supportsProject(FlutterProject project) {
    return true;
  }

  @override
  String get title => 'First Dummy';
}

class ProjectValidatorSecondDummy extends ProjectValidator {
  @override
  Future<List<ProjectValidatorResult>> start(
    FlutterProject project, {
    Logger? logger,
    FileSystem? fileSystem,
  }) async {
    return <ProjectValidatorResult>[
      const ProjectValidatorResult(
        name: 'second',
        value: 'pass',
        status: StatusProjectValidator.success,
      ),
      const ProjectValidatorResult(
        name: 'other fail',
        value: 'second fail',
        status: StatusProjectValidator.error,
      ),
    ];
  }

  @override
  bool supportsProject(FlutterProject project) {
    return true;
  }

  @override
  String get title => 'Second Dummy';
}

class ProjectValidatorCrash extends ProjectValidator {
  @override
  Future<List<ProjectValidatorResult>> start(
    FlutterProject project, {
    Logger? logger,
    FileSystem? fileSystem,
  }) async {
    throw Exception('my exception');
  }

  @override
  bool supportsProject(FlutterProject project) {
    return true;
  }

  @override
  String get title => 'Crash';
}

void main() {
  late FileSystem fileSystem;
  late ProcessManager processManager;
  late Platform platform;

  group('analyze --suggestions command', () {
    setUp(() {
      Cache.disableLocking();
      fileSystem = MemoryFileSystem.test();
      fileSystem
          .directory('/Users/bkonyi/flutter/widget_preview_analysis_server/bin/cache')
          .createSync(recursive: true);
      fileSystem.file('pubspec.yaml').writeAsStringSync('''
name: foo_project
environment:
  sdk: ^3.7.0-0
''');
      processManager = FakeProcessManager.empty();
      platform = FakePlatform();
    });

    tearDown(() {
      Cache.enableLocking();
    });

    test('success, error and warning', () async {
      final loggerTest = BufferLogger.test();
      final command = AnalyzeCommand(
        allProjectValidators: <ProjectValidator>[
          ProjectValidatorDummy(),
          ProjectValidatorSecondDummy(),
        ],
        suppressAnalytics: true,
        context: _TestAnalyzeCommandContext(
          artifacts: Artifacts.test(),
          fs: fileSystem,
          logger: loggerTest,
          platform: platform,
          processManager: processManager,
        ),
      );
      final CommandRunner<void> runner = createTestCommandRunner(command);

      await runner.run(<String>['analyze', '--suggestions', '--no-pub', './']);

      const expected =
          '\n'
          '┌──────────────────────────────────────────┐\n'
          '│ First Dummy                              │\n'
          '│ [✓] pass: value                          │\n'
          '│ [✗] fail: my error                       │\n'
          '│ [!] pass two: pass (warning: my warning) │\n'
          '│ Second Dummy                             │\n'
          '│ [✓] second: pass                         │\n'
          '│ [✗] other fail: second fail              │\n'
          '└──────────────────────────────────────────┘\n';

      expect(loggerTest.statusText, contains(expected));
    });

    test('crash', () async {
      final loggerTest = BufferLogger.test();
      final command = AnalyzeCommand(
        allProjectValidators: <ProjectValidator>[ProjectValidatorCrash()],
        suppressAnalytics: true,
        context: _TestAnalyzeCommandContext(
          artifacts: Artifacts.test(),
          fs: fileSystem,
          logger: loggerTest,
          platform: platform,
          processManager: processManager,
        ),
      );
      final CommandRunner<void> runner = createTestCommandRunner(command);

      await runner.run(<String>['analyze', '--suggestions', '--no-pub', './']);

      const expected = '[☠] Exception: my exception: #0      ProjectValidatorCrash.start';

      expect(loggerTest.statusText, contains(expected));
    });

    test('--watch and --suggestions not compatible together', () async {
      final loggerTest = BufferLogger.test();
      final command = AnalyzeCommand(
        allProjectValidators: <ProjectValidator>[],
        suppressAnalytics: true,
        context: _TestAnalyzeCommandContext(
          artifacts: Artifacts.test(),
          fs: fileSystem,
          logger: loggerTest,
          platform: platform,
          processManager: processManager,
        ),
      );
      final CommandRunner<void> runner = createTestCommandRunner(command);
      Future<void> result() =>
          runner.run(<String>['analyze', '--suggestions', '--watch', '--no-pub']);

      expect(result, throwsToolExit(message: 'flag --watch is not compatible with --suggestions'));
    });
  });
}

class _TestAnalyzeCommandContext extends TestPubAndToolingCommandContext
    implements AnalyzeCommandContext {
  _TestAnalyzeCommandContext({
    this._artifacts,
    this._processManager,
    super.fs,
    super.logger,
    super.platform,
  });

  final Artifacts? _artifacts;
  final ProcessManager? _processManager;

  @override
  AndroidBuilder get androidBuilder => throw UnimplementedError('androidBuilder');

  @override
  late final Artifacts artifacts = _artifacts ?? Artifacts.test();

  @override
  final BotDetector botDetector = const FakeBotDetector(false);

  @override
  late final ProcessManager processManager = _processManager ?? FakeProcessManager.empty();

  @override
  final ShutdownHooks shutdownHooks = ShutdownHooks();

  @override
  late final AnsiTerminal terminal = AnsiTerminal(platform: platform, stdio: stdio);
}
