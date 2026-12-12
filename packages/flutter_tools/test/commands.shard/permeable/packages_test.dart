// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart' hide IOSink;
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/packages.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:yaml/yaml.dart';

import '../../integration.shard/test_utils.dart';
import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  late FakeStdio mockStdio;

  setUp(() {
    mockStdio = FakeStdio()..stdout.terminalColumns = 80;
  });

  setUpAll(() {
    Cache.disableLocking();
  });

  group('packages get/upgrade', () {
    final localFs = LocalFileSystem.test(signals: FakeSignals());
    const Platform localPlatform = LocalPlatform();
    const ProcessManager localProcessManager = LocalProcessManager();
    const BotDetector fakeBotDetector = FakeBotDetector(true);
    late Directory tempDir;
    late FakeAnalytics fakeAnalytics;
    late BufferLogger logger;
    late Cache localCache;
    late CachedArtifacts localArtifacts;

    tearDownAll(localFs.dispose);

    setUp(() {
      final String flutterRoot = getFlutterRoot();
      logger = BufferLogger.test();
      localCache = Cache.test(
        flutterRoot: flutterRoot,
        rootOverride: localFs.directory(flutterRoot),
        fileSystem: localFs,
        logger: logger,
        platform: localPlatform,
        processManager: localProcessManager,
      );
      localArtifacts = CachedArtifacts(
        fileSystem: localFs,
        platform: localPlatform,
        cache: localCache,
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );
      tempDir = localFs.systemTempDirectory.createTempSync('flutter_tools_packages_test.');
      fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fs: MemoryFileSystem.test(),
        fakeFlutterVersion: FakeFlutterVersion(),
      );
    });

    tearDown(() {
      tryToDelete(tempDir);
    });

    ToolContext createLocalToolContext() => FakeToolContext(
      artifacts: localArtifacts,
      botDetector: fakeBotDetector,
      cache: localCache,
      fs: localFs,
      logger: logger,
      os: OperatingSystemUtils(
        fileSystem: localFs,
        logger: logger,
        platform: localPlatform,
        processManager: localProcessManager,
      ),
      platform: localPlatform,
      processManager: localProcessManager,
      projectFactory: FlutterProjectFactory(
        config: Config.test(name: Config.kFlutterSettings, logger: logger),
        featureFlags: TestFeatureFlags(isSwiftPackageManagerEnabled: true),
        fileSystem: localFs,
        logger: logger,
        plistParser: FakePlistParser(),
        xcode: FakeXcode(),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      ),
      stdio: mockStdio,
    );

    Future<String> createLocalProject({String name = 'flutter_project', List<String>? arguments}) {
      return createProject(
        tempDir,
        name: name,
        arguments: arguments,
        toolContext: createLocalToolContext(),
      );
    }

    Future<String> createProjectWithPlugin({
      String pluginName = 'plugin',
      List<String>? arguments,
    }) async {
      await createLocalProject(
        name: pluginName,
        arguments: <String>['--template=plugin', '--no-pub', '--platforms=ios,android'],
      );
      final String projectPath = await createLocalProject(arguments: arguments);
      final File pubspec = localFs.file(localFs.path.join(projectPath, 'pubspec.yaml'));
      String content = await pubspec.readAsString();
      final List<String> contentLines = LineSplitter.split(content).toList();
      final int depsIndex = contentLines.indexOf('dependencies:');
      expect(depsIndex, isNot(-1));
      contentLines.replaceRange(depsIndex, depsIndex + 1, <String>[
        'dependencies:',
        '  $pluginName:',
        '    path: ../$pluginName',
      ]);
      content = '${contentLines.join('\n')}\n';
      await pubspec.writeAsString(content, flush: true);
      return projectPath;
    }

    Future<PackagesCommand> runCommandIn(
      String projectPath,
      String verb, {
      List<String>? args,
      List<String>? globalArgs,
    }) async {
      final ToolContext toolContext = createLocalToolContext();
      final gradleUtils = GradleUtils(
        cache: localCache,
        logger: logger,
        operatingSystemUtils: toolContext.os,
        platform: localPlatform,
      );
      final pub = Pub.test(
        botDetector: fakeBotDetector,
        cache: localCache,
        fileSystem: localFs,
        flutterRoot: localCache.flutterRoot,
        logger: logger,
        platform: localPlatform,
        processManager: localProcessManager,
        stdio: mockStdio,
      );
      final command = PackagesCommand(
        context: TestPackagesCommandContext(
          analytics: fakeAnalytics,
          artifacts: localArtifacts,
          botDetector: fakeBotDetector,
          buildSystem: FlutterBuildSystem(
            fileSystem: localFs,
            logger: logger,
            platform: localPlatform,
          ),
          gradleUtils: gradleUtils,
          processManager: localProcessManager,
          pub: pub,
          terminal: toolContext.terminal,
          toolContext: toolContext,
        ),
      );
      final CommandRunner<void> runner = TestFlutterCommandRunner(
        analytics: fakeAnalytics,
        gradleUtils: gradleUtils,
        pub: pub,
        toolContext: toolContext,
      )..addCommand(command);
      await runner.run(<String>[
        ...?globalArgs,
        'packages',
        verb,
        ...?args,
        '--directory',
        projectPath,
      ]);
      return command;
    }

    void expectExists(String projectPath, String relPath) {
      expect(
        localFs.isFileSync(localFs.path.join(projectPath, relPath)),
        true,
        reason: '$projectPath/$relPath should exist, but does not',
      );
    }

    void expectContains(String projectPath, String relPath, String substring) {
      expectExists(projectPath, relPath);
      expect(
        localFs.file(localFs.path.join(projectPath, relPath)).readAsStringSync(),
        contains(substring),
        reason: '$projectPath/$relPath has unexpected content',
      );
    }

    void expectNotExists(String projectPath, String relPath) {
      expect(
        localFs.isFileSync(localFs.path.join(projectPath, relPath)),
        false,
        reason: '$projectPath/$relPath should not exist, but does',
      );
    }

    void expectNotContains(String projectPath, String relPath, String substring) {
      expectExists(projectPath, relPath);
      expect(
        localFs.file(localFs.path.join(projectPath, relPath)).readAsStringSync(),
        isNot(contains(substring)),
        reason: '$projectPath/$relPath has unexpected content',
      );
    }

    final pubOutput = <String>[
      localFs.path.join('.dart_tool', 'package_config.json'),
      'pubspec.lock',
    ];

    void convertToLegacyEphemeralModule(String projectPath) {
      final Directory projectDir = localFs.directory(projectPath);
      final File pubspec = projectDir.childFile('pubspec.yaml');
      final String pubspecContent = pubspec.readAsStringSync();
      expect(pubspecContent, contains('    iosEphemeral: false'));
      final List<String> lines = LineSplitter.split(pubspecContent).toList()
        ..remove('    iosEphemeral: false');
      pubspec.writeAsStringSync('${lines.join('\n')}\n', flush: true);
      projectDir.childDirectory('ios').deleteSync(recursive: true);
    }

    const pluginRegistrants = <String>[
      'ios/Runner/GeneratedPluginRegistrant.h',
      'ios/Runner/GeneratedPluginRegistrant.m',
      'android/app/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
    ];

    const modulePluginRegistrants = <String>[
      'ios/Runner/GeneratedPluginRegistrant.h',
      'ios/Runner/GeneratedPluginRegistrant.m',
      '.android/Flutter/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
    ];

    const ephemeralModulePluginRegistrants = <String>[
      '.ios/Flutter/FlutterPluginRegistrant/Classes/GeneratedPluginRegistrant.h',
      '.ios/Flutter/FlutterPluginRegistrant/Classes/GeneratedPluginRegistrant.m',
      '.android/Flutter/src/main/java/io/flutter/plugins/GeneratedPluginRegistrant.java',
    ];

    List<String> pluginWitnesses({required bool includeLegacyPluginsList}) {
      return <String>[
        if (includeLegacyPluginsList) '.flutter-plugins',
        '.flutter-plugins-dependencies',
        'ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift',
      ];
    }

    List<String> ephemeralModulePluginWitnesses({required bool includeLegacyPluginsList}) {
      return <String>[
        if (includeLegacyPluginsList) '.flutter-plugins',
        '.flutter-plugins-dependencies',
        '.ios/Podfile',
      ];
    }

    const pluginContentWitnesses = <String, String>{
      'ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift':
          '.package(name: "FlutterFramework", path: "../.packages/FlutterFramework")',
    };

    const iosPodContentWitnesses = <String, String>{
      'ios/Flutter/Debug.xcconfig':
          '#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.debug.xcconfig"',
      'ios/Flutter/Release.xcconfig':
          '#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.release.xcconfig"',
    };

    const ephemeralModulePluginContentWitnesses = <String, String>{
      '.ios/Config/Debug.xcconfig':
          '#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.debug.xcconfig"',
      '.ios/Config/Release.xcconfig':
          '#include? "Pods/Target Support Files/Pods-Runner/Pods-Runner.release.xcconfig"',
    };

    void expectDependenciesResolved(String projectPath) {
      for (final output in pubOutput) {
        expectExists(projectPath, output);
      }
    }

    void expectZeroPluginsInjected(String projectPath, {bool isEphemeralModule = false}) {
      final registrants = isEphemeralModule
          ? ephemeralModulePluginRegistrants
          : modulePluginRegistrants;
      for (final registrant in registrants) {
        expectExists(projectPath, registrant);
      }
      for (final String witness in pluginWitnesses(includeLegacyPluginsList: true)) {
        expectNotExists(projectPath, witness);
      }
      for (final String witness in ephemeralModulePluginWitnesses(includeLegacyPluginsList: true)) {
        expectNotExists(projectPath, witness);
      }
      if (isEphemeralModule) {
        expect(localFs.isDirectorySync(localFs.path.join(projectPath, 'ios')), false);
        ephemeralModulePluginContentWitnesses.forEach((String witness, String content) {
          expectNotContains(projectPath, witness, content);
        });
      } else {
        expect(localFs.isDirectorySync(localFs.path.join(projectPath, '.ios')), false);
        expectNotExists(projectPath, 'ios/Podfile');
        iosPodContentWitnesses.forEach((String witness, String content) {
          expectNotContains(projectPath, witness, content);
        });
      }
    }

    void expectPluginInjected(String projectPath, {required bool includeLegacyPluginsList}) {
      for (final registrant in pluginRegistrants) {
        expectExists(projectPath, registrant);
      }
      for (final String witness in pluginWitnesses(
        includeLegacyPluginsList: includeLegacyPluginsList,
      )) {
        expectExists(projectPath, witness);
      }
      if (!includeLegacyPluginsList) {
        expectNotExists(projectPath, '.flutter-plugins');
      }
      pluginContentWitnesses.forEach((String witness, String content) {
        expectContains(projectPath, witness, content);
      });
    }

    void expectModulePluginInjected(
      String projectPath, {
      required bool includeLegacyPluginsList,
      bool isEphemeralModule = false,
    }) {
      if (isEphemeralModule) {
        expect(localFs.isDirectorySync(localFs.path.join(projectPath, 'ios')), false);
        for (final registrant in ephemeralModulePluginRegistrants) {
          expectExists(projectPath, registrant);
        }
        for (final String witness in ephemeralModulePluginWitnesses(
          includeLegacyPluginsList: includeLegacyPluginsList,
        )) {
          expectExists(projectPath, witness);
        }
        if (!includeLegacyPluginsList) {
          expectNotExists(projectPath, '.flutter-plugins');
        }
        ephemeralModulePluginContentWitnesses.forEach((String witness, String content) {
          expectContains(projectPath, witness, content);
        });
        expectNotExists(
          projectPath,
          'ios/Flutter/ephemeral/Packages/FlutterGeneratedPluginSwiftPackage/Package.swift',
        );
      } else {
        expect(localFs.isDirectorySync(localFs.path.join(projectPath, '.ios')), false);
        for (final registrant in modulePluginRegistrants) {
          expectExists(projectPath, registrant);
        }
        for (final String witness in pluginWitnesses(
          includeLegacyPluginsList: includeLegacyPluginsList,
        )) {
          expectExists(projectPath, witness);
        }
        if (!includeLegacyPluginsList) {
          expectNotExists(projectPath, '.flutter-plugins');
        }
        pluginContentWitnesses.forEach((String witness, String content) {
          expectContains(projectPath, witness, content);
        });
        expectNotExists(projectPath, '.ios/Podfile');
        expectNotExists(projectPath, 'ios/Podfile');
      }
    }

    void removeGeneratedFiles(String projectPath) {
      final Iterable<String> allFiles = <List<String>>[
        pubOutput,
        modulePluginRegistrants,
        ephemeralModulePluginRegistrants,
        pluginWitnesses(includeLegacyPluginsList: true),
        ephemeralModulePluginWitnesses(includeLegacyPluginsList: true),
      ].expand<String>((List<String> list) => list);
      for (final path in allFiles) {
        final File file = localFs.file(localFs.path.join(projectPath, path));
        ErrorHandlingFileSystem.deleteIfExists(file);
      }
    }

    test('get fetches packages and has output from pub', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--no-pub', '--template=module'],
      );
      removeGeneratedFiles(projectPath);

      await runCommandIn(projectPath, 'get');

      expect(
        mockStdio.stdout.writes.map(utf8.decode),
        allOf(
          // The output of pub changed, adding backticks around the directory name.
          // These regexes are tolerant of the backticks being present or absent.
          contains(matches(RegExp(r'Resolving dependencies in .+flutter_project`?\.\.\.'))),
          contains(matches(RegExp(r'\+ flutter 0\.0\.0 from sdk flutter'))),
          contains(matches(RegExp(r'Changed \d+ dependencies in .+flutter_project`?!'))),
        ),
      );

      expectDependenciesResolved(projectPath);
      expectZeroPluginsInjected(projectPath);
      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'pub',
          variableName: 'get',
          label: 'success',
        ),
        true,
      );
    });

    test('get --offline fetches packages', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--no-pub', '--template=module'],
      );
      removeGeneratedFiles(projectPath);

      await runCommandIn(projectPath, 'get', args: <String>['--offline']);

      expectDependenciesResolved(projectPath);
      expectZeroPluginsInjected(projectPath);
    });

    test('get fetches packages for a workspace', () async {
      tempDir.childFile('pubspec.yaml').writeAsStringSync('''
name: workspace
environment:
  sdk: ^3.7.0-0
workspace:
  - flutter_project
''');
      final String projectPath = await createLocalProject(
        arguments: <String>['--no-pub', '--template=module'],
      );
      final File pubspecFile = fileSystem.file(fileSystem.path.join(projectPath, 'pubspec.yaml'));
      final pubspecYaml = loadYaml(pubspecFile.readAsStringSync()) as YamlMap;
      final pubspec = <String, Object?>{
        ...pubspecYaml.value.cast<String, Object?>(),
        'resolution': 'workspace',
        'environment': <String, Object?>{
          ...(pubspecYaml['environment'] as YamlMap).value.cast<String, Object?>(),
          'sdk': '^3.5.0-0',
        },
      };
      pubspecFile.writeAsStringSync(jsonEncode(pubspec));
      await runCommandIn(projectPath, 'get');

      expect(
        mockStdio.stdout.writes.map(utf8.decode),
        allOf(
          // The output of pub changed, adding backticks around the directory name.
          // These regexes are tolerant of the backticks being present or absent.
          contains(
            matches(
              RegExp(
                r'Resolving dependencies in .+' + RegExp.escape(tempDir.basename) + r'`?\.\.\.',
              ),
            ),
          ),
          contains(matches(RegExp(r'\+ flutter 0\.0\.0 from sdk flutter'))),
          contains(
            matches(
              RegExp(r'Changed \d+ dependencies in .+' + RegExp.escape(tempDir.basename) + r'`?!'),
            ),
          ),
        ),
      );
      expectDependenciesResolved(tempDir.path);
      expectZeroPluginsInjected(projectPath);
      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'pub',
          variableName: 'get',
          label: 'success',
        ),
        true,
      );
    });

    test('get creates plugin registrants for each app in workspace', () async {
      tempDir.childFile('pubspec.yaml').writeAsStringSync('''
name: workspace
environment:
  sdk: ^3.7.0-0
workspace:
  - flutter_project
''');
      await createLocalProject(
        name: 'plugin',
        arguments: <String>['--template=plugin', '--no-pub', '--platforms=ios,android'],
      );
      final String projectPath = await createLocalProject(arguments: <String>['--no-pub']);
      final File pubspecFile = fileSystem.file(fileSystem.path.join(projectPath, 'pubspec.yaml'));
      final pubspecYaml = loadYaml(pubspecFile.readAsStringSync()) as YamlMap;
      final pubspec = <String, Object?>{
        ...pubspecYaml.value.cast<String, Object?>(),
        'resolution': 'workspace',
        'environment': <String, Object?>{'sdk': '^3.5.0-0'},
        'dependencies': <String, Object?>{
          'plugin': <String, Object?>{'path': '../plugin'},
        },
      };
      pubspecFile.writeAsStringSync(jsonEncode(pubspec));
      await runCommandIn(tempDir.path, 'get');

      expect(
        mockStdio.stdout.writes.map(utf8.decode),
        allOf(
          // The output of pub changed, adding backticks around the directory name.
          // These regexes are tolerant of the backticks being present or absent.
          contains(
            matches(
              RegExp(
                r'Resolving dependencies in .+' + RegExp.escape(tempDir.basename) + r'`?\.\.\.',
              ),
            ),
          ),
          contains(matches(RegExp(r'\+ flutter 0\.0\.0 from sdk flutter'))),
          contains(
            matches(
              RegExp(r'Changed \d+ dependencies in .+' + RegExp.escape(tempDir.basename) + r'`?!'),
            ),
          ),
        ),
      );
      expectDependenciesResolved(tempDir.path);
      expectPluginInjected(projectPath, includeLegacyPluginsList: false);
      expect(
        analyticsTimingEventExists(
          sentEvents: fakeAnalytics.sentEvents,
          workflow: 'pub',
          variableName: 'get',
          label: 'success',
        ),
        true,
      );
    });

    test(
      'get does not generate platform tooling for a non-Flutter workspace root',
      // Regression test for https://github.com/flutter/flutter/issues/189550.
      () async {
        tempDir.childFile('pubspec.yaml').writeAsStringSync('''
name: workspace
environment:
  sdk: ^3.7.0-0
workspace:
  - flutter_project
''');
        // A stray platform directory in the plain Dart workspace root must not
        // be populated with Flutter project files.
        tempDir.childDirectory('ios').createSync();
        tempDir.childDirectory('android').createSync();
        final String projectPath = await createLocalProject(arguments: <String>['--no-pub']);
        final File pubspecFile = fileSystem.file(fileSystem.path.join(projectPath, 'pubspec.yaml'));
        final pubspecYaml = loadYaml(pubspecFile.readAsStringSync()) as YamlMap;
        final pubspec = <String, Object?>{
          ...pubspecYaml.value.cast<String, Object?>(),
          'resolution': 'workspace',
          'environment': <String, Object?>{'sdk': '^3.5.0-0'},
        };
        pubspecFile.writeAsStringSync(jsonEncode(pubspec));
        await runCommandIn(tempDir.path, 'get');

        expectDependenciesResolved(tempDir.path);
        expect(tempDir.childDirectory('ios').listSync(), isEmpty);
        expect(tempDir.childDirectory('android').listSync(), isEmpty);
        // The Flutter app member of the workspace is still processed.
        expectExists(projectPath, 'ios/Flutter/Generated.xcconfig');
      },
    );

    test('get generates files into lib/l10n', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--no-pub', '--template=module'],
      );
      final Directory projectDir = localFs.directory(projectPath);
      projectDir.childDirectory('lib').childDirectory('l10n').childFile('app_en.arb')
        ..createSync(recursive: true)
        ..writeAsStringSync('{ "hello": "Hello world!" }');
      String pubspecFileContent = projectDir.childFile('pubspec.yaml').readAsStringSync();
      pubspecFileContent = pubspecFileContent.replaceFirst(RegExp(r'\nflutter\:'), '''
flutter:
  generate: true
''');
      projectDir.childFile('pubspec.yaml').writeAsStringSync(pubspecFileContent);
      projectDir.childFile('l10n.yaml').createSync();
      await runCommandIn(projectPath, 'get');
      expect(
        projectDir
            .childDirectory('lib')
            .childDirectory('l10n')
            .childFile('app_localizations.dart')
            .existsSync(),
        true,
      );
    });

    test('set no plugins as usage value', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--no-pub', '--template=module'],
      );
      removeGeneratedFiles(projectPath);

      final PackagesCommand command = await runCommandIn(projectPath, 'get');
      final getCommand = command.subcommands['get']! as PackagesGetCommand;

      expect(
        (await getCommand.unifiedAnalyticsUsageValues('pub/get'))
            .eventData['packagesNumberPlugins'],
        0,
      );
    });

    test('set the number of plugins as usage value', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>[
          '--template=plugin',
          '--no-pub',
          '--platforms=ios,android,macos,windows',
        ],
      );
      final String exampleProjectPath = localFs.path.join(projectPath, 'example');

      final PackagesCommand command = await runCommandIn(exampleProjectPath, 'get');
      final getCommand = command.subcommands['get']! as PackagesGetCommand;

      // A plugin example depends on the plugin itself, and integration_test.
      expect(
        (await getCommand.unifiedAnalyticsUsageValues('pub/get'))
            .eventData['packagesNumberPlugins'],
        2,
      );
    });

    test('indicate that the project is not a module in usage value', () async {
      final String projectPath = await createLocalProject(arguments: <String>['--no-pub']);
      removeGeneratedFiles(projectPath);

      final PackagesCommand command = await runCommandIn(projectPath, 'get');
      final getCommand = command.subcommands['get']! as PackagesGetCommand;

      expect(
        (await getCommand.unifiedAnalyticsUsageValues('pub/get'))
            .eventData['packagesProjectModule'],
        false,
      );
    });

    test('indicate that the project is a module in usage value', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--no-pub', '--template=module'],
      );
      removeGeneratedFiles(projectPath);

      final PackagesCommand command = await runCommandIn(projectPath, 'get');
      final getCommand = command.subcommands['get']! as PackagesGetCommand;

      expect(
        (await getCommand.unifiedAnalyticsUsageValues('pub/get'))
            .eventData['packagesProjectModule'],
        true,
      );
    });

    test('indicate that Android project reports v2 in usage value', () async {
      final String projectPath = await createLocalProject(arguments: <String>['--no-pub']);
      removeGeneratedFiles(projectPath);

      final PackagesCommand command = await runCommandIn(projectPath, 'get');
      final getCommand = command.subcommands['get']! as PackagesGetCommand;

      expect(
        (await getCommand.unifiedAnalyticsUsageValues('pub/get'))
            .eventData['packagesAndroidEmbeddingVersion'],
        'v2',
      );
    });

    test('upgrade fetches packages', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--no-pub', '--template=module'],
      );
      removeGeneratedFiles(projectPath);

      await runCommandIn(projectPath, 'upgrade');

      expectDependenciesResolved(projectPath);
      expectZeroPluginsInjected(projectPath);
    });

    test('get fetches packages and injects plugin', () async {
      final String projectPath = await createProjectWithPlugin(
        arguments: <String>['--no-pub', '--template=module'],
      );
      removeGeneratedFiles(projectPath);

      await runCommandIn(projectPath, 'get');

      expectDependenciesResolved(projectPath);
      expectModulePluginInjected(projectPath, includeLegacyPluginsList: false);
    });

    test('get fetches packages in ephemeral module', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--no-pub', '--template=module'],
      );
      convertToLegacyEphemeralModule(projectPath);
      removeGeneratedFiles(projectPath);

      await runCommandIn(projectPath, 'get');

      expectDependenciesResolved(projectPath);
      expectZeroPluginsInjected(projectPath, isEphemeralModule: true);
    });

    test('get fetches packages and injects plugin in ephemeral module', () async {
      final String projectPath = await createProjectWithPlugin(
        arguments: <String>['--no-pub', '--template=module'],
      );
      convertToLegacyEphemeralModule(projectPath);
      removeGeneratedFiles(projectPath);

      await runCommandIn(projectPath, 'get');

      expectDependenciesResolved(projectPath);
      expectModulePluginInjected(
        projectPath,
        includeLegacyPluginsList: false,
        isEphemeralModule: true,
      );
    });

    test('get fetches packages and injects plugin in plugin project', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--template=plugin', '--no-pub', '--platforms=ios,android'],
      );
      final String exampleProjectPath = localFs.path.join(projectPath, 'example');
      removeGeneratedFiles(projectPath);
      removeGeneratedFiles(exampleProjectPath);

      await runCommandIn(projectPath, 'get');

      expectDependenciesResolved(projectPath);

      await runCommandIn(exampleProjectPath, 'get');

      expectDependenciesResolved(exampleProjectPath);
      expectPluginInjected(exampleProjectPath, includeLegacyPluginsList: false);
    });

    test('get explicit-packages-resolution omits ".flutter-plugins"', () async {
      final String projectPath = await createLocalProject(
        arguments: <String>['--template=plugin', '--no-pub', '--platforms=ios,android'],
      );
      final String exampleProjectPath = localFs.path.join(projectPath, 'example');
      removeGeneratedFiles(projectPath);
      removeGeneratedFiles(exampleProjectPath);

      // Running flutter packages get also resolves the dependencies in the example/ project.
      await runCommandIn(projectPath, 'get');

      expectDependenciesResolved(projectPath);
      expectDependenciesResolved(exampleProjectPath);
      expectPluginInjected(exampleProjectPath, includeLegacyPluginsList: false);
    });
  });

  group('packages test/pub', () {
    CommandRunner<void> createRunner({
      required FileSystem fs,
      required bool isBot,
      required ProcessManager processManager,
    }) {
      final logger = BufferLogger.test();
      final platform = FakePlatform(environment: <String, String>{});
      final stdio = FakeStdio()..stdout.terminalColumns = 80;
      final cache = Cache.test(
        flutterRoot: '/',
        fileSystem: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
      );
      return createTestCommandRunner(
        PackagesCommand(
          context: TestPackagesCommandContext(
            botDetector: FakeBotDetector(isBot),
            buildSystem: TestBuildSystem.all(BuildResult(success: true)),
            cache: cache,
            fs: fs,
            logger: logger,
            platform: platform,
            processManager: processManager,
            stdio: stdio,
          ),
        ),
      );
    }

    test('test without bot', () async {
      final fs = MemoryFileSystem.test();
      final processManager = FakeProcessManager.empty();
      fs.directory('/packages/flutter_tools').createSync(recursive: true);
      fs.file('pubspec.yaml').createSync();
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            '/bin/cache/dart-sdk/bin/dart',
            'pub',
            '--suppress-analytics',
            'run',
            'test',
          ],
        ),
      );
      await createRunner(
        fs: fs,
        isBot: false,
        processManager: processManager,
      ).run(<String>['packages', 'test']);

      expect(processManager, hasNoRemainingExpectations);
    });

    test('test with bot', () async {
      final fs = MemoryFileSystem.test();
      final processManager = FakeProcessManager.empty();
      fs.file('pubspec.yaml').createSync();
      processManager.addCommand(
        const FakeCommand(
          command: <String>[
            '/bin/cache/dart-sdk/bin/dart',
            'pub',
            '--suppress-analytics',
            '--trace',
            'run',
            'test',
          ],
        ),
      );
      await createRunner(
        fs: fs,
        isBot: true,
        processManager: processManager,
      ).run(<String>['packages', 'test']);

      expect(processManager, hasNoRemainingExpectations);
    });

    test('run pass arguments through to pub', () async {
      final fs = MemoryFileSystem.test();
      final processManager = FakeProcessManager.empty();
      fs.file('pubspec.yaml').createSync();
      final stdin = IOSink(StreamController<List<int>>().sink);
      processManager.addCommand(
        FakeCommand(
          command: const <String>[
            '/bin/cache/dart-sdk/bin/dart',
            'pub',
            '--suppress-analytics',
            'run',
            '--foo',
            'bar',
          ],
          stdin: stdin,
          processStartMode: ProcessStartMode.inheritStdio,
        ),
      );
      await createRunner(
        fs: fs,
        isBot: true,
        processManager: processManager,
      ).run(<String>['packages', '--verbose', 'pub', 'run', '--foo', 'bar']);

      expect(processManager, hasNoRemainingExpectations);
    });

    test('token pass arguments through to pub', () async {
      final fs = MemoryFileSystem.test();
      final processManager = FakeProcessManager.empty();
      fs.file('pubspec.yaml').createSync();
      final stdin = IOSink(StreamController<List<int>>().sink);
      processManager.addCommand(
        FakeCommand(
          command: const <String>[
            '/bin/cache/dart-sdk/bin/dart',
            'pub',
            '--suppress-analytics',
            'token',
            'list',
          ],
          stdin: stdin,
          processStartMode: ProcessStartMode.inheritStdio,
        ),
      );
      await createRunner(
        fs: fs,
        isBot: true,
        processManager: processManager,
      ).run(<String>['packages', '--verbose', 'pub', 'token', 'list']);

      expect(processManager, hasNoRemainingExpectations);
    });

    test('upgrade does not check for pubspec.yaml if -h/--help is passed', () async {
      final processManager = FakeProcessManager.empty();
      processManager.addCommand(
        FakeCommand(
          command: const <String>[
            '/bin/cache/dart-sdk/bin/dart',
            'pub',
            '--suppress-analytics',
            'upgrade',
            '-h',
          ],
          stdin: IOSink(StreamController<List<int>>().sink),
          processStartMode: ProcessStartMode.inheritStdio,
        ),
      );
      await createRunner(
        fs: MemoryFileSystem.test(),
        isBot: true,
        processManager: processManager,
      ).run(<String>['pub', 'upgrade', '-h']);

      expect(processManager, hasNoRemainingExpectations);
    });
  });
}
