// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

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
import 'package:flutter_tools/src/commands/ios_analyze.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/project_validator.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  group('ios analyze command', () {
    late BufferLogger logger;
    late FileSystem fileSystem;
    late Platform platform;
    late FakeProcessManager processManager;
    late AnalyzeCommand command;
    late CommandRunner<void> runner;

    setUpAll(() {
      Cache.disableLocking();
    });

    setUp(() {
      logger = BufferLogger.test();
      fileSystem = MemoryFileSystem.test();
      platform = FakePlatform();
      processManager = FakeProcessManager.empty();
      command = AnalyzeCommand(
        allProjectValidators: <ProjectValidator>[],
        suppressAnalytics: true,
        context: _TestAnalyzeCommandContext(
          artifacts: Artifacts.test(),
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        ),
      );
      runner = createTestCommandRunner(command);
    });

    test('can output json file', () async {
      final ios = FakeIosProject();
      final project = FakeFlutterProject(ios);
      const expectedConfig = 'someConfig';
      const expectedTarget = 'someTarget';
      const expectedOutputFile = '/someFile';
      ios.outputFileLocation = expectedOutputFile;
      await IOSAnalyze(
        project: project,
        option: IOSAnalyzeOption.outputUniversalLinkSettings,
        configuration: expectedConfig,
        target: expectedTarget,
        logger: logger,
      ).analyze();
      expect(logger.statusText, contains(expectedOutputFile));
      expect(ios.outputConfiguration, expectedConfig);
      expect(ios.outputTarget, expectedTarget);
    });

    test('can list build options', () async {
      final ios = FakeIosProject();
      final project = FakeFlutterProject(ios);
      const targets = <String>['target1', 'target2'];
      const configs = <String>['config1', 'config2'];
      ios.expectedProjectInfo = XcodeProjectInfo(targets, configs, const <String>[], logger);
      await IOSAnalyze(
        project: project,
        option: IOSAnalyzeOption.listBuildOptions,
        logger: logger,
      ).analyze();
      final jsonOutput = jsonDecode(logger.statusText) as Map<String, Object?>;
      expect(jsonOutput['targets'], unorderedEquals(targets));
      expect(jsonOutput['configurations'], unorderedEquals(configs));
    });

    test('throws if provide multiple path', () async {
      final Directory tempDir = fileSystem.systemTempDirectory.createTempSync('someTemp');
      final Directory anotherTempDir = fileSystem.systemTempDirectory.createTempSync('another');
      await expectLater(
        runner.run(<String>[
          'analyze',
          '--ios',
          '--list-build-options',
          tempDir.path,
          anotherTempDir.path,
        ]),
        throwsA(
          isA<Exception>().having(
            (Exception e) => e.toString(),
            'description',
            contains('The iOS analyze can process only one directory path'),
          ),
        ),
      );
    });

    test('throws if not enough parameters', () async {
      final Directory tempDir = fileSystem.systemTempDirectory.createTempSync('someTemp');
      await expectLater(
        runner.run(<String>['analyze', '--ios', '--output-universal-link-settings', tempDir.path]),
        throwsA(
          isA<Exception>().having(
            (Exception e) => e.toString(),
            'description',
            contains('"--configuration" must be provided'),
          ),
        ),
      );
    });
  });
}

class FakeFlutterProject extends Fake implements FlutterProject {
  FakeFlutterProject(this.ios);

  @override
  final IosProject ios;
}

class FakeIosProject extends Fake implements IosProject {
  String? outputConfiguration;
  String? outputTarget;
  late String outputFileLocation;
  late XcodeProjectInfo expectedProjectInfo;

  @override
  Future<String> outputsUniversalLinkSettings({
    required String configuration,
    required String target,
  }) async {
    outputConfiguration = configuration;
    outputTarget = target;
    return outputFileLocation;
  }

  @override
  Future<XcodeProjectInfo> projectInfo() async => expectedProjectInfo;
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
