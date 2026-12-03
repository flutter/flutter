// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/file.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/create.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/flutter_project_metadata.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:process/process.dart';

import '../src/common.dart';
import '../src/contexts.dart';
import '../src/fakes.dart';
import '../src/test_flutter_command_runner.dart';
import '../src/throwing_pub.dart';
import 'test_utils.dart';

void main() {
  group('pass analyze template:', () {
    late Directory tempDir;

    setUp(() {
      tempDir = fileSystem.systemTempDirectory.createTempSync(
        'flutter_tools_analyze_all_template.',
      );
    });

    tearDown(() {
      tryToDelete(tempDir);
    });

    // Iterate the enum rather than a hand-written list, so templates added
    // later (such as package_ffi) are analyzed without updating this test.
    for (final FlutterTemplateType template in FlutterTemplateType.values) {
      test('analysis for ${template.cliName}', () async {
        final String flutterRoot = getFlutterRoot();
        final logger = BufferLogger.test();
        final cache = Cache.test(
          flutterRoot: flutterRoot,
          rootOverride: fileSystem.directory(flutterRoot),
          fileSystem: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        );
        final os = OperatingSystemUtils(
          fileSystem: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
        );
        final featureFlags = TestFeatureFlags(isNativeAssetsEnabled: true);
        final String projectPath = fileSystem.path.join(tempDir.path, 'flutter_project');
        final commandContext = _TestCreateCommandContext(
          cache: cache,
          featureFlags: featureFlags,
          fs: fileSystem,
          logger: logger,
          os: os,
          platform: platform,
          processManager: processManager,
          pub: const ThrowingPub(),
          templatePathProvider: TemplatePathProvider(flutterRoot: flutterRoot),
          templateRenderer: const MustacheTemplateRenderer(),
        );
        final command = CreateCommand(context: commandContext);
        final CommandRunner<void> runner = createTestCommandRunner(command);
        await runner.run(<String>[
          'create',
          '--no-pub',
          '--template',
          template.cliName,
          projectPath,
        ]);
        final ProcessResult result = await processManager.run(<String>[
          'flutter',
          'analyze',
        ], workingDirectory: projectPath);

        expect(result, const ProcessResultMatcher());
      });
    }
  });
}

class _TestCreateCommandContext extends TestFlutterCommandContext implements CreateCommandContext {
  _TestCreateCommandContext({
    required this.processManager,
    required this.pub,
    required this.templatePathProvider,
    required this.templateRenderer,
    super.cache,
    super.featureFlags,
    super.fs,
    super.logger,
    super.os,
    super.platform,
  });

  @override
  Artifacts get artifacts => Artifacts.test();

  @override
  CocoaPods get cocoaPods => FakeCocoaPods();

  @override
  GradleUtils get gradleUtils =>
      GradleUtils(cache: cache, logger: logger, operatingSystemUtils: os, platform: platform);

  @override
  JavaLocator get javaLocator => const JavaLocator.fixed(null);

  @override
  PlistParser get plistParser => FakePlistParser();

  @override
  final ProcessManager processManager;

  @override
  late final ProcessUtils processUtils = ProcessUtils(
    logger: logger,
    processManager: processManager,
  );

  @override
  final Pub pub;

  @override
  final TemplatePathProvider templatePathProvider;

  @override
  final TemplateRenderer templateRenderer;

  @override
  late final AnsiTerminal terminal = AnsiTerminal(platform: platform, stdio: stdio);
}
