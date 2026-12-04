// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart' as io;
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/packages.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart' show FakeFlutterVersion;
import '../../src/package_config.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

const minimalV2EmbeddingManifest = r'''
<manifest xmlns:android="http://schemas.android.com/apk/res/android">
    <application
        android:name="${applicationName}">
        <meta-data
            android:name="flutterEmbedding"
            android:value="2" />
    </application>
</manifest>
''';

void main() {
  late FileSystem fileSystem;
  late _PubTestProcessManager processManager;
  late BufferLogger logger;

  setUp(() {
    Cache.disableLocking();
    fileSystem = MemoryFileSystem.test();
    processManager = _PubTestProcessManager(fileSystem);
    logger = BufferLogger.test();
  });

  tearDown(() {
    Cache.enableLocking();
  });

  PackagesGetCommand createPackagesGetCommand(
    String commandName,
    String description,
    PubContext pubContext,
  ) {
    final commandContext = TestPackagesCommandContext(
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      fs: fileSystem,
      logger: logger,
      processManager: processManager,
    );
    return PackagesGetCommand(commandName, description, pubContext, context: commandContext);
  }

  test('pub shows help', () async {
    final commandContext = TestPackagesCommandContext(
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      fs: fileSystem,
      logger: logger,
    );
    final command = PackagesCommand(context: commandContext);
    final CommandRunner<void> runner = createTestCommandRunner(command);
    await runner.run(<String>['pub']);

    expect(
      logger.statusText,
      allOf(
        contains('Commands for managing Flutter packages.'),
        contains('Usage: flutter pub <subcommand> [arguments]'),
      ),
    );
  });

  test(
    'pub get usage values are resilient to missing package config files before running "pub get"',
    () async {
      fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
      fileSystem.currentDirectory.childFile('.flutter-plugins').createSync();
      fileSystem.currentDirectory.childFile('.flutter-plugins-dependencies').createSync();
      fileSystem.currentDirectory.childDirectory('android').childFile('AndroidManifest.xml')
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      final PackagesGetCommand command = createPackagesGetCommand('get', '', PubContext.pubGet);
      final CommandRunner<void> commandRunner = createTestCommandRunner(command);

      await commandRunner.run(<String>['get']);

      expect(
        await command.unifiedAnalyticsUsageValues('pub'),
        Event.commandUsageValues(
          workflow: 'pub',
          commandHasTerminal: false,
          packagesNumberPlugins: 0,
          packagesProjectModule: false,
          packagesAndroidEmbeddingVersion: 'v2',
        ),
      );
    },
  );

  test(
    'pub get usage values are resilient to poorly formatted package config before "pub get"',
    () async {
      fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
      fileSystem.currentDirectory.childFile('.flutter-plugins').createSync();
      fileSystem.currentDirectory.childFile('.flutter-plugins-dependencies').createSync();
      fileSystem.currentDirectory.childFile('.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsBytesSync(<int>[0]);
      fileSystem.currentDirectory.childDirectory('android').childFile('AndroidManifest.xml')
        ..createSync(recursive: true)
        ..writeAsStringSync(minimalV2EmbeddingManifest);

      final PackagesGetCommand command = createPackagesGetCommand('get', '', PubContext.pubGet);
      final CommandRunner<void> commandRunner = createTestCommandRunner(command);

      await commandRunner.run(<String>['get']);

      expect(
        await command.unifiedAnalyticsUsageValues('pub'),
        Event.commandUsageValues(
          workflow: 'pub',
          commandHasTerminal: false,
          packagesNumberPlugins: 0,
          packagesProjectModule: false,
          packagesAndroidEmbeddingVersion: 'v2',
        ),
      );
    },
  );

  test('pub get on target directory', () async {
    fileSystem.currentDirectory.childDirectory('target').createSync();
    final Directory targetDirectory = fileSystem.currentDirectory.childDirectory('target');
    targetDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');

    final PackagesGetCommand command = createPackagesGetCommand('get', '', PubContext.pubGet);
    final CommandRunner<void> commandRunner = createTestCommandRunner(command);

    await commandRunner.run(<String>['get', '--directory=${targetDirectory.path}']);
    final FlutterProject rootProject = FlutterProject.fromDirectoryTest(targetDirectory, logger);
    final File packageConfigFile = rootProject.dartTool.childFile('package_config.json');

    expect(packageConfigFile.existsSync(), true);
    expect(json.decode(packageConfigFile.readAsStringSync()), <String, Object>{
      'configVersion': 2,
      'packages': <Object?>[
        <String, Object?>{
          'name': 'my_app',
          'rootUri': '../',
          'packageUri': 'lib/',
          'languageVersion': '3.7',
        },
      ],
    });
  });

  test("pub get doesn't treat unknown flag as directory", () async {
    fileSystem.currentDirectory.childDirectory('target').createSync();
    fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
    final PackagesGetCommand command = createPackagesGetCommand('get', '', PubContext.pubGet);
    final CommandRunner<void> commandRunner = createTestCommandRunner(command);
    await commandRunner.run(<String>['get', '--unknown-flag']);
    expect(
      processManager.lastCommand,
      containsAllInOrder(<String>['get', '--unknown-flag', '--example', '--directory', '.']),
    );
  });

  test("pub get doesn't treat -v as directory", () async {
    fileSystem.currentDirectory.childDirectory('target').createSync();
    fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
    final PackagesGetCommand command = createPackagesGetCommand('get', '', PubContext.pubGet);
    final CommandRunner<void> commandRunner = createTestCommandRunner(command);
    await commandRunner.run(<String>['get', '-v']);
    expect(
      processManager.lastCommand,
      containsAllInOrder(<String>['get', '-v', '--example', '--directory', '.']),
    );
  });

  // Regression test for https://github.com/flutter/flutter/issues/144898
  // Regression test for https://github.com/flutter/flutter/issues/160145
  test("pub add doesn't treat dependency syntax as directory", () async {
    fileSystem.currentDirectory.childDirectory('target').createSync();
    fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
    fileSystem.currentDirectory.childDirectory('example').createSync(recursive: true);
    fileSystem.currentDirectory.childDirectory('android').childFile('AndroidManifest.xml')
      ..createSync(recursive: true)
      ..writeAsStringSync(minimalV2EmbeddingManifest);

    final PackagesGetCommand command = createPackagesGetCommand('add', '', PubContext.pubAdd);
    final CommandRunner<void> commandRunner = createTestCommandRunner(command);
    const availableSyntax = <String>[
      'foo:{"path":"../foo"}',
      'foo:{"hosted":"my-pub.dev"}',
      'foo:{"sdk":"flutter"}',
      'foo:{"git":"https://github.com/foo/foo"}',
    ];
    for (final syntax in availableSyntax) {
      await commandRunner.run(<String>['add', syntax]);
      expect(
        processManager.lastCommand,
        containsAllInOrder(<String>['add', syntax, '--example', '--directory', '.']),
      );
    }
  });

  test("pub get skips example directory if it doesn't contain a pubspec.yaml", () async {
    fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
    fileSystem.currentDirectory.childDirectory('example').createSync(recursive: true);
    fileSystem.currentDirectory.childDirectory('android').childFile('AndroidManifest.xml')
      ..createSync(recursive: true)
      ..writeAsStringSync(minimalV2EmbeddingManifest);

    final PackagesGetCommand command = createPackagesGetCommand('get', '', PubContext.pubGet);
    final CommandRunner<void> commandRunner = createTestCommandRunner(command);

    await commandRunner.run(<String>['get']);

    expect(
      await command.unifiedAnalyticsUsageValues('pub'),
      Event.commandUsageValues(
        workflow: 'pub',
        commandHasTerminal: false,
        packagesNumberPlugins: 0,
        packagesProjectModule: false,
        packagesAndroidEmbeddingVersion: 'v2',
      ),
    );
  });

  test('pub get throws error on missing directory', () async {
    final PackagesGetCommand command = createPackagesGetCommand('get', '', PubContext.pubGet);
    final CommandRunner<void> commandRunner = createTestCommandRunner(command);

    try {
      await commandRunner.run(<String>['get', '--directory=missing_dir']);
      fail('expected an exception');
    } on Exception catch (e) {
      expect(e.toString(), contains('Expected to find project root in missing_dir'));
    }
  });

  test('packages forward command forwards command name and arguments to pub', () async {
    final commandContext = TestPackagesCommandContext(
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      fs: fileSystem,
      logger: logger,
      processManager: processManager,
    );
    fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
    final command = PackagesCommand(context: commandContext);
    final CommandRunner<void> runner = createTestCommandRunner(command);
    await runner.run(<String>['pub', 'outdated', '--json']);
    expect(
      processManager.lastCommand,
      containsAllInOrder(<String>['pub', '--suppress-analytics', 'outdated', '--json']),
    );
    expect(processManager.lastStartMode, io.ProcessStartMode.inheritStdio);
  });

  test('interactive pub subcommands inherit stdio', () async {
    final commandContext = TestPackagesCommandContext(
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      fs: fileSystem,
      logger: logger,
      processManager: processManager,
    );
    fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
    final command = PackagesCommand(context: commandContext);
    final CommandRunner<void> runner = createTestCommandRunner(command);

    for (final args in const <List<String>>[
      <String>['pub', 'cache', 'clean'],
      <String>['pub', 'pub', 'cache', 'clean'],
      <String>['pub', 'get'],
    ]) {
      processManager.lastStartMode = null;
      await runner.run(args);
      expect(
        processManager.lastStartMode,
        io.ProcessStartMode.inheritStdio,
        reason: 'Expected "${args.join(' ')}" to inherit stdio.',
      );
    }
  });

  CommandRunner<void> createPackagesRunner({
    Analytics? analytics,
    Map<String, String> environment = const <String, String>{},
    bool propagateAnalytics = false,
  }) {
    final platform = FakePlatform(environment: environment);
    final ProcessManager effectiveProcessManager = propagateAnalytics
        ? ErrorHandlingProcessManager(
            delegate: processManager,
            platform: platform,
            analytics: () => analytics!,
          )
        : processManager;
    return createTestCommandRunner(
      PackagesCommand(
        context: TestPackagesCommandContext(
          analytics: analytics,
          buildSystem: TestBuildSystem.all(BuildResult(success: true)),
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: effectiveProcessManager,
        ),
      ),
    );
  }

  test('pub global omits --suppress-analytics and inherits stdio', () async {
    final CommandRunner<void> runner = createPackagesRunner();

    for (final args in const <List<String>>[
      <String>['pub', 'global', 'activate', 'webdev'],
      <String>['pub', 'global', 'run', 'webdev', 'serve'],
    ]) {
      processManager.lastCommand = null;
      processManager.lastStartMode = null;
      await runner.run(args);
      expect(processManager.lastCommand?.skip(1).toList(), args);
      expect(processManager.lastStartMode, io.ProcessStartMode.inheritStdio);
    }

    processManager.lastCommand = null;
    await runner.run(<String>['pub', 'global', '--suppress-analytics', 'activate', 'webdev']);
    expect(processManager.lastCommand?.skip(1).toList(), <String>[
      'pub',
      'global',
      '--suppress-analytics',
      'activate',
      'webdev',
    ]);
  });

  test('non-global pub subcommands keep --suppress-analytics', () async {
    fileSystem.currentDirectory.childFile('pubspec.yaml').writeAsStringSync('name: my_app');
    final CommandRunner<void> runner = createPackagesRunner();

    for (final args in const <List<String>>[
      <String>['pub', 'get'],
      <String>['pub', 'run', 'foo'],
      <String>['pub', 'cache', 'list'],
      <String>['pub', 'outdated', '--json'],
    ]) {
      processManager.lastCommand = null;
      await runner.run(args);
      expect(
        processManager.lastCommand,
        containsAllInOrder(<String>['pub', '--suppress-analytics', ...args.skip(1)]),
        reason: 'Expected "${args.join(' ')}" to pass --suppress-analytics.',
      );
    }
  });

  test('packages pub passthrough omits --suppress-analytics only for global', () async {
    final CommandRunner<void> runner = createPackagesRunner();

    const globalPassthroughCases = <List<String>>[
      <String>['global', 'activate', 'webdev'],
      <String>['-v', '--no-color', '--directory=foo', 'global', 'list'],
      <String>['-C', 'foo', 'global', 'list'],
      <String>['-Cfoo', 'global', 'list'],
      <String>['--directory', 'foo', 'global', 'run', 'webdev'],
    ];
    for (final pubArgs in globalPassthroughCases) {
      processManager.lastCommand = null;
      await runner.run(<String>['packages', 'pub', ...pubArgs]);
      expect(processManager.lastCommand?.skip(1).toList(), <String>[
        'pub',
        ...pubArgs,
      ], reason: 'Expected "packages pub ${pubArgs.join(' ')}" to omit --suppress-analytics.');
    }

    const suppressedPassthroughCases = <List<String>>[
      <String>['get'],
      <String>['run', 'global'],
      <String>['-C', 'global', 'get'],
      <String>['--directory', 'global', 'get'],
      <String>['-C'],
      <String>['--directory'],
      <String>['--', 'global', 'list'],
      <String>['--suppress-analytics', 'global', 'list'],
    ];
    for (final pubArgs in suppressedPassthroughCases) {
      processManager.lastCommand = null;
      await runner.run(<String>['packages', 'pub', ...pubArgs]);
      expect(processManager.lastCommand?.skip(1).toList(), <String>[
        'pub',
        '--suppress-analytics',
        ...pubArgs,
      ], reason: 'Expected "packages pub ${pubArgs.join(' ')}" to keep --suppress-analytics.');
    }
  });

  group('pub global analytics environment propagation', () {
    Analytics createOnboardedAnalytics() => getInitializedFakeAnalyticsInstance(
      fs: MemoryFileSystem.test(),
      fakeFlutterVersion: FakeFlutterVersion(),
    );

    Future<Map<String, String>?> runPropagating({
      required Analytics analytics,
      List<String> args = const <String>['pub', 'global', 'activate', 'webdev'],
      Map<String, String> environment = const <String, String>{},
    }) async {
      processManager.lastCommand = null;
      processManager.lastEnvironment = null;
      await createPackagesRunner(
        analytics: analytics,
        environment: environment,
        propagateAnalytics: true,
      ).run(args);
      return processManager.lastEnvironment;
    }

    test('sets DASH__SUPPRESS_ANALYTICS=false and DASH__TOOL=flutter-tool when okToSend', () async {
      final Analytics analytics = createOnboardedAnalytics();
      expect(analytics.okToSend, isTrue);

      final Map<String, String>? env = await runPropagating(analytics: analytics);

      expect(processManager.lastCommand?.skip(1).toList(), <String>[
        'pub',
        'global',
        'activate',
        'webdev',
      ]);
      expect(env?['DASH__SUPPRESS_ANALYTICS'], 'false');
      expect(env?['DASH__TOOL'], 'flutter-tool');
    });

    test('preserves valid parent DASH__TOOL', () async {
      final Map<String, String>? env = await runPropagating(
        analytics: createOnboardedAnalytics(),
        args: const <String>['pub', 'global', 'list'],
        environment: const <String, String>{'DASH__TOOL': 'vscode-plugins'},
      );

      expect(env?['DASH__SUPPRESS_ANALYTICS'], 'false');
      expect(env?['DASH__TOOL'], 'vscode-plugins');
    });

    test('suppresses via DASH__SUPPRESS_ANALYTICS=true for --suppress-analytics flags', () async {
      for (final args in const <List<String>>[
        <String>['--suppress-analytics', 'pub', 'global', 'activate', 'webdev'],
        <String>['pub', '--suppress-analytics', 'global', 'activate', 'webdev'],
      ]) {
        final Map<String, String>? env = await runPropagating(
          analytics: createOnboardedAnalytics(),
          args: args,
        );
        expect(
          env?['DASH__SUPPRESS_ANALYTICS'],
          'true',
          reason: 'Expected "${args.join(' ')}" to set DASH__SUPPRESS_ANALYTICS=true.',
        );
      }
    });

    test('suppresses via DASH__SUPPRESS_ANALYTICS=true when telemetry is disabled', () async {
      final Analytics analytics = createOnboardedAnalytics();
      await analytics.setTelemetry(false);

      final Map<String, String>? env = await runPropagating(analytics: analytics);
      expect(env?['DASH__SUPPRESS_ANALYTICS'], 'true');
    });

    test('suppresses via DASH__SUPPRESS_ANALYTICS=true during first-run consent pending', () async {
      final fakeVersion = FakeFlutterVersion();
      final analyticsFs = MemoryFileSystem.test();
      final FakeAnalytics analytics = Analytics.fake(
        tool: DashTool.flutterTool,
        homeDirectory: analyticsFs.currentDirectory,
        dartVersion: fakeVersion.dartSdkVersion,
        fs: analyticsFs,
        flutterChannel: fakeVersion.channel,
        flutterVersion: fakeVersion.getVersionString(),
      );
      expect(analytics.telemetryEnabled, isTrue);
      expect(analytics.okToSend, isFalse);

      final Map<String, String>? env = await runPropagating(analytics: analytics);
      expect(env?['DASH__SUPPRESS_ANALYTICS'], 'true');
    });

    test('suppresses via DASH__SUPPRESS_ANALYTICS=true when inherited from parent', () async {
      final Map<String, String>? env = await runPropagating(
        analytics: createOnboardedAnalytics(),
        environment: const <String, String>{'DASH__SUPPRESS_ANALYTICS': 'true'},
      );
      expect(env?['DASH__SUPPRESS_ANALYTICS'], 'true');
    });

    test('suppresses via DASH__SUPPRESS_ANALYTICS=true for NoOpAnalytics (bots / FLUTTER_SUPPRESS_ANALYTICS)', () async {
      final Map<String, String>? env = await runPropagating(analytics: const NoOpAnalytics());
      expect(env?['DASH__SUPPRESS_ANALYTICS'], 'true');
    });
  });
}

class _PubTestProcessManager extends Fake implements ProcessManager {
  _PubTestProcessManager(this.fileSystem);

  final FileSystem fileSystem;
  List<String>? lastCommand;
  Map<String, String>? lastEnvironment;
  io.ProcessStartMode? lastStartMode;

  @override
  bool canRun(Object? executable, {String? workingDirectory}) => true;

  @override
  Future<io.Process> start(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    io.ProcessStartMode mode = io.ProcessStartMode.normal,
  }) async {
    final stringCommand = <String>[for (final e in command) e.toString()];
    lastCommand = stringCommand;
    lastEnvironment = environment;
    lastStartMode = mode;
    String? dir;
    const directoryFlagPrefix = '--directory=';
    for (final (index, arg) in stringCommand.indexed) {
      if (arg == '--directory' && index + 1 < stringCommand.length) {
        dir = stringCommand[index + 1];
        break;
      }
      if (arg.startsWith(directoryFlagPrefix)) {
        dir = arg.substring(directoryFlagPrefix.length);
        break;
      }
    }
    final Directory targetDir = dir != null
        ? fileSystem.directory(dir)
        : fileSystem.currentDirectory;
    writePackageConfigFiles(directory: targetDir, mainLibName: 'my_app');
    return FakeProcess();
  }

  @override
  io.ProcessResult runSync(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    covariant Object? stdoutEncoding = io.systemEncoding,
    covariant Object? stderrEncoding = io.systemEncoding,
  }) {
    if (command.contains('tag')) {
      return io.ProcessResult(1, 0, '1.2.3', '');
    }
    return io.ProcessResult(1, 0, '1234567890abcdef', '');
  }
}
