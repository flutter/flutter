// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' show PathExistsException;

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/test.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/native_assets.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/test/coverage_collector.dart';
import 'package:flutter_tools/src/test/runner.dart';
import 'package:flutter_tools/src/test/test_device.dart';
import 'package:flutter_tools/src/test/test_time_recorder.dart';
import 'package:flutter_tools/src/test/test_wrapper.dart';
import 'package:flutter_tools/src/test/watcher.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test/fake.dart';
import 'package:vm_service/vm_service.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_devices.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fake_vm_services.dart';
import '../../src/fakes.dart';
import '../../src/logging_logger.dart';
import '../../src/package_config.dart';
import '../../src/test_flutter_command_runner.dart';

const _pubspecContents = '''
name: my_app
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter''';

void main() {
  Cache.disableLocking();
  late MemoryFileSystem fs;
  late LoggingLogger logger;
  late FakeToolContext toolContext;

  setUp(() {
    const hostPlatform = LocalPlatform();
    fs = MemoryFileSystem.test(
      style: hostPlatform.isWindows ? FileSystemStyle.windows : FileSystemStyle.posix,
    );

    final Directory package = fs.directory('package');

    package.childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync(_pubspecContents);

    writePackageConfigFiles(
      directory: package,
      packages: <String, String>{
        'test_api': 'file:///path/to/pubcache/.pub-cache/hosted/pub.dartlang.org/test_api-0.2.19',
        'integration_test': 'file:///path/to/flutter/packages/integration_test',
      },
      mainLibName: 'my_app',
      devDependencies: <String>['test_api', 'integration_test'],
    );
    package.childDirectory('test').childFile('some_test.dart').createSync(recursive: true);
    package
        .childDirectory('integration_test')
        .childFile('some_integration_test.dart')
        .createSync(recursive: true);

    fs.currentDirectory = package.path;

    logger = LoggingLogger();
    toolContext = FakeToolContext(
      fs: fs,
      logger: logger,
      platform: FakePlatform(operatingSystem: hostPlatform.operatingSystem),
      processManager: FakeProcessManager.any(),
    );
  });

  test('accepts --[no-]deprecated-js-interop', () {
    expectAcceptsDeprecatedJsInteropFlag(
      TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: FakePackageTest(),
      ),
    );
  });

  test('Missing dependencies in pubspec', () async {
    // Clear the dependencies already added in [setUp].
    fs.file('pubspec.yaml').writeAsStringSync('');
    fs.directory('.dart_tool').childFile('package_config.json').writeAsStringSync('');

    final fakePackageTest = FakePackageTest();
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testWrapper: fakePackageTest,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    expect(() => commandRunner.run(const <String>['test', '--no-pub']), throwsToolExit());
  });

  test('Missing dependencies in pubspec for integration tests', () async {
    // Only use the flutter_test dependency, integration_test is deliberately
    // absent.
    fs.file('pubspec.yaml').writeAsStringSync('''
dev_dependencies:
  flutter_test:
    sdk: flutter
    ''');
    writePackageConfigFiles(
      directory: fs.currentDirectory,
      packages: <String, String>{
        'test_api': 'file:///path/to/pubcache/.pub-cache/hosted/pub.dartlang.org/test_api-0.2.19',
      },
      mainLibName: 'my_app',
    );

    final fakePackageTest = FakePackageTest();
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testWrapper: fakePackageTest,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    expect(
      () => commandRunner.run(const <String>['test', '--no-pub', 'integration_test']),
      throwsToolExit(),
    );
  });

  test(
    'Confirmation that the reporter, timeout, and concurrency args are not set by default',
    () async {
      final fakePackageTest = FakePackageTest();

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub']);

      expect(fakePackageTest.lastArgs, isNot(contains('-r')));
      expect(fakePackageTest.lastArgs, isNot(contains('compact')));
      expect(fakePackageTest.lastArgs, isNot(contains('--timeout')));
      expect(fakePackageTest.lastArgs, isNot(contains('30s')));
      expect(fakePackageTest.lastArgs, isNot(contains('--ignore-timeouts')));
      expect(fakePackageTest.lastArgs, isNot(contains('--concurrency')));
    },
  );

  group('shard-index and total-shards', () {
    test('with the params they are Piped to package:test', () async {
      final fakePackageTest = FakePackageTest();

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>[
        'test',
        '--total-shards=1',
        '--shard-index=2',
        '--no-pub',
      ]);

      expect(fakePackageTest.lastArgs, contains('--total-shards=1'));
      expect(fakePackageTest.lastArgs, contains('--shard-index=2'));
    });

    test('without the params they not Piped to package:test', () async {
      final fakePackageTest = FakePackageTest();

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub']);

      expect(fakePackageTest.lastArgs, isNot(contains('--total-shards')));
      expect(fakePackageTest.lastArgs, isNot(contains('--shard-index')));
    });

    test(
      'passes boolean selectors and multiple tags/exclude-tags through to package:test',
      () async {
        final fakePackageTest = FakePackageTest();
        final testCommand = TestCommand(
          assetBundleFactory: AssetBundleFactory.defaultInstance(
            fileSystem: fs,
            flutterRoot: '',
            logger: logger,
            platform: toolContext.platform,
          ),
          templateRenderer: const MustacheTemplateRenderer(),
          context: TestFlutterCommandContext(toolContext: toolContext),
          testWrapper: fakePackageTest,
        );
        final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

        await commandRunner.run(<String>[
          'test',
          '--no-pub',
          '--tags=a || b',
          '--tags=c',
          '--exclude-tags=d && e',
          '--exclude-tags=f',
        ]);
        expect(
          fakePackageTest.lastArgs,
          containsAllInOrder(<String>[
            '--tags',
            'a || b',
            '--tags',
            'c',
            '--exclude-tags',
            'd && e',
            '--exclude-tags',
            'f',
          ]),
        );
      },
    );
  });

  test('passes -n and -N through to package:test as --name and --plain-name', () async {
    final fakePackageTest = FakePackageTest();
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testWrapper: fakePackageTest,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>[
      'test',
      '--no-pub',
      '-n',
      'foo.*',
      '-nbar',
      '-N',
      'baz',
      '-Nqux',
    ]);
    expect(
      fakePackageTest.lastArgs,
      containsAllInOrder(<String>[
        '--name',
        'foo.*',
        '--name',
        'bar',
        '--plain-name',
        'baz',
        '--plain-name',
        'qux',
      ]),
    );
  });

  group('--reporter/-r', () {
    String? passedReporter(List<String> args) {
      final int i = args.indexOf('-r');
      if (i < 0) {
        expect(args, isNot(contains('--reporter')));
        expect(args, isNot(contains(matches(RegExp(r'^(-r|--reporter=)')))));
        return null;
      } else {
        return args[i + 1];
      }
    }

    Future<void> expectPassesReporter(String value) async {
      final fakePackageTest = FakePackageTest();
      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(<String>['test', '--no-pub', '-r', value]);
      expect(passedReporter(fakePackageTest.lastArgs!), equals(value));

      await commandRunner.run(<String>['test', '--no-pub', '-r$value']);
      expect(passedReporter(fakePackageTest.lastArgs!), equals(value));

      await commandRunner.run(<String>['test', '--no-pub', '--reporter', value]);
      expect(passedReporter(fakePackageTest.lastArgs!), equals(value));

      await commandRunner.run(<String>['test', '--no-pub', '--reporter=$value']);
      expect(passedReporter(fakePackageTest.lastArgs!), equals(value));
    }

    test('accepts valid values and passes them through', () async {
      await expectPassesReporter('compact');
      await expectPassesReporter('expanded');
      await expectPassesReporter('failures-only');
      await expectPassesReporter('github');
      await expectPassesReporter('json');
      await expectPassesReporter('silent');
    });

    test('by default, passes no reporter', () async {
      final fakePackageTest = FakePackageTest();
      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(<String>['test', '--no-pub']);
      expect(passedReporter(fakePackageTest.lastArgs!), isNull);
    });
  });

  test('Supports coverage and machine', () async {
    final fakePackageTest = FakePackageTest();

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testWrapper: fakePackageTest,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    expect(
      () => commandRunner.run(const <String>[
        'test',
        '--no-pub',
        '--machine',
        '--coverage',
        '--',
        'test/fake_test.dart',
      ]),
      throwsA(isA<ToolExit>().having((ToolExit toolExit) => toolExit.message, 'message', isNull)),
    );
  });

  test('Coverage provides current library name to Coverage Collector by default', () async {
    const currentPackageName = 'my_app';
    final fakeVmServiceHost = FakeVmServiceHost(
      requests: <VmServiceExpectation>[
        FakeVmServiceRequest(
          method: 'getVM',
          jsonResponse:
              (VM.parse(<String, Object>{})!
                    ..isolates = <IsolateRef>[
                      IsolateRef.parse(<String, Object>{'id': '1'})!,
                    ])
                  .toJson(),
        ),
        FakeVmServiceRequest(
          method: 'getSourceReport',
          args: <String, Object>{
            'isolateId': '1',
            'reports': <Object>['Coverage'],
            'forceCompile': true,
            'reportLines': true,
            'libraryFilters': <String>['package:$currentPackageName/'],
            'librariesAlreadyCompiled': <Object>[],
          },
          jsonResponse: SourceReport(ranges: <SourceReportRange>[]).toJson(),
        ),
      ],
    );
    final testRunner = FakeFlutterTestRunner(0, null, fakeVmServiceHost);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);
    await commandRunner.run(const <String>[
      'test',
      '--no-pub',
      '--coverage',
      '--',
      'test/some_test.dart',
    ]);
    expect(fakeVmServiceHost.hasRemainingExpectations, false);
    expect((testRunner.lastTestWatcher! as CoverageCollector).libraryNames, <String>{
      currentPackageName,
    });
  });

  test(
    'Coverage provides current library name and workspace names to Coverage Collector by default',
    () async {
      final Directory package = fs.currentDirectory;
      package.childFile('pubspec.yaml').writeAsStringSync('''
name: my_app
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter
workspace:
- child1
- child2
''');
      package.childDirectory('child1').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: child1
resolution: workspace
''');
      package.childDirectory('child2').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: child2
resolution: workspace
workspace:
- example
''');
      package.childDirectory('child2').childDirectory('example').childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: child2_example
resolution: workspace
''');

      final fakeVmServiceHost = FakeVmServiceHost(
        requests: <VmServiceExpectation>[
          FakeVmServiceRequest(
            method: 'getVM',
            jsonResponse:
                (VM.parse(<String, Object>{})!
                      ..isolates = <IsolateRef>[
                        IsolateRef.parse(<String, Object>{'id': '1'})!,
                      ])
                    .toJson(),
          ),
          FakeVmServiceRequest(
            method: 'getSourceReport',
            args: <String, Object>{
              'isolateId': '1',
              'reports': <Object>['Coverage'],
              'forceCompile': true,
              'reportLines': true,
              'libraryFilters': <String>[
                'package:my_app/',
                'package:child1/',
                'package:child2/',
                'package:child2_example/',
              ],
              'librariesAlreadyCompiled': <Object>[],
            },
            jsonResponse: SourceReport(ranges: <SourceReportRange>[]).toJson(),
          ),
        ],
      );
      final testRunner = FakeFlutterTestRunner(0, null, fakeVmServiceHost);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);
      await commandRunner.run(const <String>[
        'test',
        '--no-pub',
        '--coverage',
        '--',
        'test/some_test.dart',
      ]);
      expect(fakeVmServiceHost.hasRemainingExpectations, false);
      expect((testRunner.lastTestWatcher! as CoverageCollector).libraryNames, <String>{
        'my_app',
        'child1',
        'child2',
        'child2_example',
      });
    },
  );

  test('Coverage provides library names matching regexps to Coverage Collector', () async {
    final fakeVmServiceHost = FakeVmServiceHost(
      requests: <VmServiceExpectation>[
        FakeVmServiceRequest(
          method: 'getVM',
          jsonResponse:
              (VM.parse(<String, Object>{})!
                    ..isolates = <IsolateRef>[
                      IsolateRef.parse(<String, Object>{'id': '1'})!,
                    ])
                  .toJson(),
        ),
        FakeVmServiceRequest(
          method: 'getSourceReport',
          args: <String, Object>{
            'isolateId': '1',
            'reports': <Object>['Coverage'],
            'forceCompile': true,
            'reportLines': true,
            'libraryFilters': <String>['package:test_api/'],
            'librariesAlreadyCompiled': <Object>[],
          },
          jsonResponse: SourceReport(ranges: <SourceReportRange>[]).toJson(),
        ),
      ],
    );
    final testRunner = FakeFlutterTestRunner(0, null, fakeVmServiceHost);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);
    await commandRunner.run(const <String>[
      'test',
      '--no-pub',
      '--coverage',
      '--coverage-package=^test',
      '--',
      'test/some_test.dart',
    ]);
    expect(fakeVmServiceHost.hasRemainingExpectations, false);
    expect((testRunner.lastTestWatcher! as CoverageCollector).libraryNames, <String>{'test_api'});
  });

  test('Coverage provides error message if regular expression syntax is invalid', () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    expect(
      () => commandRunner.run(const <String>[
        'test',
        '--no-pub',
        '--coverage',
        r'--coverage-package="$+"',
        '--',
        'test/some_test.dart',
      ]),
      throwsToolExit(
        message: RegExp(
          r'Regular expression syntax is invalid. FormatException: Nothing to repeat[ \t\n]*"\$\+"',
        ),
      ),
    );
  });

  group('Pipes to package:test', () {
    Future<void> expectPassesArgument(String value, [String? passValue]) async {
      final fakePackageTest = FakePackageTest();
      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(<String>['test', '--no-pub', value]);
      expect(fakePackageTest.lastArgs, contains(passValue ?? value));
    }

    test('passes various CLI options through to package:test', () async {
      await expectPassesArgument('--start-paused', '--pause-after-load');
      await expectPassesArgument('--fail-fast');
      await expectPassesArgument('--run-skipped');
      await expectPassesArgument('--test-randomize-ordering-seed=random');
    });

    test('passes --preset through to package:test', () async {
      final fakePackageTest = FakePackageTest();
      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(<String>['test', '--no-pub', '--preset=foo', '--preset=bar']);
      expect(
        fakePackageTest.lastArgs,
        containsAllInOrder(<String>['--preset', 'foo', '--preset', 'bar']),
      );
    });

    test('passes -P through to package:test', () async {
      final fakePackageTest = FakePackageTest();
      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(<String>['test', '--no-pub', '-Pfoo', '-Pbar']);
      expect(
        fakePackageTest.lastArgs,
        containsAllInOrder(<String>['--preset', 'foo', '--preset', 'bar']),
      );
    });
  });

  test('Pipes enable-vmService', () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>[
      'test',
      '--no-pub',
      '--enable-vmservice',
      '--',
      'test/fake_test.dart',
    ]);
    expect(testRunner.lastEnableVmServiceValue, true);

    await commandRunner.run(const <String>[
      'test',
      '--no-pub',
      '--start-paused',
      '--no-enable-vmservice',
      '--',
      'test/fake_test.dart',
    ]);
    expect(testRunner.lastEnableVmServiceValue, true);

    await commandRunner.run(const <String>['test', '--no-pub', '--', 'test/fake_test.dart']);
    expect(testRunner.lastEnableVmServiceValue, false);
  });

  test('--experimental-faster-testing logs deprecation warning and runs tests', () async {
    final testRunner = FakeFlutterTestRunner(0);
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>[
      'test',
      '--no-pub',
      '--no-test-assets',
      '--experimental-faster-testing',
    ]);

    expect(
      logger.warningText,
      contains(
        'The "--experimental-faster-testing" flag is deprecated and no longer '
        'has any effect. This flag will be removed in a future version of Flutter.',
      ),
    );
    expect(testRunner.lastExecutionSpec, isNotNull);
  });

  test('omitting --experimental-faster-testing does not log deprecation warning', () async {
    final testRunner = FakeFlutterTestRunner(0);
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub', '--no-test-assets']);

    expect(logger.warningText, isNot(contains('--experimental-faster-testing')));
    expect(testRunner.lastExecutionSpec, isNotNull);
  });

  test('Verbose prints phase timings', () async {
    final testRunner = FakeFlutterTestRunner(0, const Duration(milliseconds: 1));

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
      verbose: true,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub', '--', 'test/fake_test.dart']);

    // Expect one message for each phase.
    final List<String> logPhaseMessages = logger.messages
        .where((String m) => m.startsWith('Runtime for phase '))
        .toList();
    expect(logPhaseMessages, hasLength(TestTimePhases.values.length));

    // As we force the `runTests` command to take at least 1 ms expect at least
    // one phase to take a non-zero amount of time.
    final List<String> logPhaseMessagesNonZero = logPhaseMessages
        .where((String m) => !m.contains(Duration.zero.toString()))
        .toList();
    expect(logPhaseMessagesNonZero, isNotEmpty);
  });

  test('Non-verbose does not prints phase timings', () async {
    final testRunner = FakeFlutterTestRunner(0, const Duration(milliseconds: 1));

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub', '--', 'test/fake_test.dart']);

    final List<String> logPhaseMessages = logger.messages
        .where((String m) => m.startsWith('Runtime for phase '))
        .toList();
    expect(logPhaseMessages, isEmpty);
  });

  test('Pipes different args when running Integration Tests', () async {
    final fakePackageTest = FakePackageTest();

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testWrapper: fakePackageTest,
    );
    final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
      deviceManager: _FakeDeviceManager(<Device>[
        FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
      ]),
      toolContext: toolContext,
    )..addCommand(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub', 'integration_test']);

    expect(fakePackageTest.lastArgs, contains('--concurrency=1'));
  });

  test('Overrides concurrency when running Integration Tests', () async {
    final fakePackageTest = FakePackageTest();

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testWrapper: fakePackageTest,
    );
    final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
      deviceManager: _FakeDeviceManager(<Device>[
        FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
      ]),
      toolContext: toolContext,
    )..addCommand(testCommand);

    await commandRunner.run(const <String>[
      'test',
      '--no-pub',
      '--concurrency=100',
      'integration_test',
    ]);

    expect(fakePackageTest.lastArgs, contains('--concurrency=1'));
  });

  group('Detecting Integration Tests', () {
    test('when integration_test is not passed', () async {
      final fakePackageTest = FakePackageTest();

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
        deviceManager: _FakeDeviceManager(<Device>[
          FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
        ]),
        toolContext: toolContext,
      )..addCommand(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub']);

      expect(testCommand.isIntegrationTest, false);
    });

    test('when integration_test is passed', () async {
      final fakePackageTest = FakePackageTest();

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
        deviceManager: _FakeDeviceManager(<Device>[
          FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
        ]),
        toolContext: toolContext,
      )..addCommand(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', 'integration_test']);

      expect(testCommand.isIntegrationTest, true);
    });

    test('when relative path to integration test is passed', () async {
      final fakePackageTest = FakePackageTest();

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
        deviceManager: _FakeDeviceManager(<Device>[
          FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
        ]),
        toolContext: toolContext,
      )..addCommand(testCommand);

      await commandRunner.run(const <String>[
        'test',
        '--no-pub',
        'integration_test/some_integration_test.dart',
      ]);

      expect(testCommand.isIntegrationTest, true);
    });

    test('when absolute path to integration test is passed', () async {
      final fakePackageTest = FakePackageTest();

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
        deviceManager: _FakeDeviceManager(<Device>[
          FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
        ]),
        toolContext: toolContext,
      )..addCommand(testCommand);

      await commandRunner.run(const <String>[
        'test',
        '--no-pub',
        '/package/integration_test/some_integration_test.dart',
      ]);

      expect(testCommand.isIntegrationTest, true);
    });

    test('when absolute unnormalized path to integration test is passed', () async {
      final fakePackageTest = FakePackageTest();

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testWrapper: fakePackageTest,
      );
      final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
        deviceManager: _FakeDeviceManager(<Device>[
          FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
        ]),
        toolContext: toolContext,
      )..addCommand(testCommand);

      await commandRunner.run(const <String>[
        'test',
        '--no-pub',
        '/package/../package/integration_test/some_integration_test.dart',
      ]);

      expect(testCommand.isIntegrationTest, true);
    });

    test('when both test and integration test are passed', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      expect(
        () => commandRunner.run(const <String>[
          'test',
          '--no-pub',
          'test/some_test.dart',
          'integration_test/some_integration_test.dart',
        ]),
        throwsToolExit(),
      );
    });
  });

  group('Required artifacts', () {
    test('for default invocation', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub']);

      expect(await testCommand.requiredArtifacts, isEmpty);
    });

    test('when platform is chrome', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', '--platform=chrome']);

      expect(await testCommand.requiredArtifacts, <DevelopmentArtifact>[DevelopmentArtifact.web]);
    });

    test('Overrides concurrency when running web tests', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>[
        'test',
        '--no-pub',
        '--concurrency=100',
        '--platform=chrome',
      ]);

      expect(testRunner.lastConcurrency, 1);
    });

    test('when running integration tests', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
        deviceManager: _FakeDeviceManager(<Device>[
          FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
        ]),
        toolContext: toolContext,
      )..addCommand(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', 'integration_test']);

      expect(await testCommand.requiredArtifacts, <DevelopmentArtifact>[
        DevelopmentArtifact.universal,
        DevelopmentArtifact.androidGenSnapshot,
      ]);
    });
  });

  test('Integration tests when no devices are connected', () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
      deviceManager: _FakeDeviceManager(<Device>[]),
      toolContext: toolContext,
    )..addCommand(testCommand);

    expect(
      () => commandRunner.run(const <String>['test', '--no-pub', 'integration_test']),
      throwsToolExit(),
    );
  });

  // TODO(jiahaog): Remove this when web is supported. https://github.com/flutter/flutter/issues/66264
  test('Integration tests when only web devices are connected', () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
      deviceManager: _FakeDeviceManager(<Device>[FakeDevice('ephemeral', 'ephemeral')]),
      toolContext: toolContext,
    )..addCommand(testCommand);

    expect(
      () => commandRunner.run(const <String>['test', '--no-pub', 'integration_test']),
      throwsToolExit(),
    );
  });

  test('Integration tests set the correct dart-defines', () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
      deviceManager: _FakeDeviceManager(<Device>[
        FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android),
      ]),
      toolContext: toolContext,
    )..addCommand(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub', 'integration_test']);

    expect(
      testRunner.lastDebuggingOptionsValue.buildInfo.dartDefines,
      contains('INTEGRATION_TEST_SHOULD_REPORT_RESULTS_TO_NATIVE=false'),
    );
  });

  test('Integration tests given flavor', () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = TestFlutterCommandRunner(
      deviceManager: _FakeDeviceManager(<Device>[
        FakeDevice('ephemeral', 'ephemeral', type: PlatformType.android, supportsFlavors: true),
      ]),
      toolContext: toolContext,
    )..addCommand(testCommand);

    await commandRunner.run(const <String>[
      'test',
      '--no-pub',
      '--flavor',
      'dev',
      'integration_test',
    ]);

    expect(testRunner.lastDebuggingOptionsValue.buildInfo.flavor, contains('dev'));
  });

  test('Builds the asset manifest by default', () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub']);

    final bool fileExists = await fs.isFile(
      fs.path.join('build', 'unit_test_assets', 'AssetManifest.bin'),
    );
    expect(fileExists, true);
  });

  test('builds asset bundle using --flavor', () async {
    final testRunner = FakeFlutterTestRunner(0);
    fs.file('vanilla.txt').writeAsStringSync('vanilla');
    fs.file('orange.txt').writeAsStringSync('orange');
    fs.file('pubspec.yaml').writeAsStringSync('''
name: my_app
flutter:
  assets:
    - path: vanilla.txt
      flavors:
        - vanilla
    - path: orange.txt
      flavors:
        - orange
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter''');
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub', '--flavor', 'vanilla']);

    final bool vanillaExists = await fs.isFile(
      fs.path.join('build', 'unit_test_assets', 'vanilla.txt'),
    );
    expect(vanillaExists, true, reason: 'vanilla.txt should be bundled');
    final bool orangeExists = await fs.isFile(
      fs.path.join('build', 'unit_test_assets', 'orange.txt'),
    );
    expect(orangeExists, false, reason: 'orange.txt should not be bundled');
  });

  test('correctly considers --flavor when validating the cached asset bundle', () async {
    final testRunner = FakeFlutterTestRunner(0);
    final Platform platform = toolContext.platform;
    final testToolContext = FakeToolContext(
      fs: fs,
      logger: logger,
      platform: platform,
      processManager: FakeProcessManager.empty(),
    );
    fs.file('vanilla.txt').writeAsStringSync('vanilla');
    fs.file('flavorless.txt').writeAsStringSync('flavorless');
    fs.file('pubspec.yaml').writeAsStringSync('''
name: my_app
flutter:
  assets:
    - path: vanilla.txt
      flavors:
        - vanilla
    - flavorless.txt
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter''');
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: testToolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    const buildArgsFlavorless = <String>['test', '--no-pub'];

    const buildArgsVanilla = <String>['test', '--no-pub', '--flavor', 'vanilla'];

    final File builtVanillaAssetFile = fs.file(
      fs.path.join('build', 'unit_test_assets', 'vanilla.txt'),
    );
    final File builtFlavorlessAssetFile = fs.file(
      fs.path.join('build', 'unit_test_assets', 'flavorless.txt'),
    );

    await commandRunner.run(buildArgsVanilla);
    await commandRunner.run(buildArgsFlavorless);

    expect(builtVanillaAssetFile, isNot(exists));
    expect(builtFlavorlessAssetFile, exists);

    await commandRunner.run(buildArgsVanilla);

    expect(builtVanillaAssetFile, exists);
  });

  test("Don't build the asset manifest if --no-test-assets if informed", () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub', '--no-test-assets']);

    final bool fileExists = await fs.isFile(
      fs.path.join('build', 'unit_test_assets', 'AssetManifest.bin'),
    );
    expect(fileExists, false);
  });

  test('Rebuild the asset bundle if an asset file has changed since previous build', () async {
    final testRunner = FakeFlutterTestRunner(0);
    final Platform platform = toolContext.platform;
    final testToolContext = FakeToolContext(
      fs: fs,
      logger: logger,
      platform: platform,
      processManager: FakeProcessManager.empty(),
    );
    fs.file('asset.txt').writeAsStringSync('1');
    fs.file('pubspec.yaml').writeAsStringSync('''
name: my_app
flutter:
  assets:
    - asset.txt
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter''');
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: testToolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub']);

    fs.file('asset.txt').writeAsStringSync('2');

    await commandRunner.run(const <String>['test', '--no-pub']);

    final String fileContent = fs
        .file(fs.path.join('build', 'unit_test_assets', 'asset.txt'))
        .readAsStringSync();
    expect(fileContent, '2');
  });

  test('builds asset bundle with data assets from hook', () async {
    final testRunner = FakeFlutterTestRunner(0);
    final Platform platform = toolContext.platform;
    final testToolContext = FakeToolContext(
      fs: fs,
      logger: logger,
      platform: platform,
      processManager: FakeProcessManager.empty(),
    );
    final File dataAssetFile = fs.file(fs.path.join('data', 'hook_asset.txt'))
      ..createSync(recursive: true)
      ..writeAsStringSync('from_hook');
    fs.file('pubspec.yaml').writeAsStringSync(_pubspecContents);
    final nativeAssetsBuilder = _FakeNativeAssetsBuilderWithDataAssets(
      FlutterHookResult(
        buildStart: DateTime.now(),
        buildEnd: DateTime.now(),
        dataAssets: <HookAsset>[
          HookAsset(file: dataAssetFile.uri, name: 'data/hook_asset.txt', package: 'my_app'),
        ],
        dependencies: <Uri>[dataAssetFile.uri],
      ),
    );
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: testToolContext),
      testRunner: testRunner,
      nativeAssetsBuilder: nativeAssetsBuilder,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub']);

    final File bundledDataAsset = fs.file(
      fs.path.join('build', 'unit_test_assets', 'packages/my_app/data/hook_asset.txt'),
    );
    final File assetManifestBin = fs.file(
      fs.path.join('build', 'unit_test_assets', 'AssetManifest.bin'),
    );
    expect(bundledDataAsset, exists);
    expect(bundledDataAsset.readAsStringSync(), 'from_hook');
    final List<int> initialManifestBytes = assetManifestBin.readAsBytesSync();

    // Delete the dependency file; hook now produces no data assets.
    dataAssetFile.deleteSync();
    nativeAssetsBuilder.hookResult = FlutterHookResult(
      buildStart: DateTime.now(),
      buildEnd: DateTime.now(),
      dataAssets: const <HookAsset>[],
      dependencies: <Uri>[dataAssetFile.uri],
    );

    await commandRunner.run(const <String>['test', '--no-pub']);

    expect(assetManifestBin.readAsBytesSync(), isNot(equals(initialManifestBytes)));
  });

  test('Rebuild the asset bundle if the asset manifest on disk does not match the newly generated asset manifest', () async {
    final testRunner = FakeFlutterTestRunner(0);
    final Platform platform = toolContext.platform;
    final testToolContext = FakeToolContext(
      fs: fs,
      logger: logger,
      platform: platform,
      processManager: FakeProcessManager.empty(),
    );
    fs.file('asset.txt').writeAsStringSync('1');
    fs.file('pubspec.yaml').writeAsStringSync('''
name: my_app
flutter:
  assets:
    - asset.txt
dev_dependencies:
  flutter_test:
    sdk: flutter
  integration_test:
    sdk: flutter''');
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: testToolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub']);

    final File manifestFile = fs.file(
      fs.path.join('build', 'unit_test_assets', 'AssetManifest.bin'),
    );
    expect(manifestFile, exists);

    // Simulate a stale manifest on disk (e.g. from an older Flutter version with different schema/contents).
    manifestFile.writeAsBytesSync(<int>[0, 1, 2, 3]);

    await commandRunner.run(const <String>['test', '--no-pub']);

    final List<int> manifestBytes = manifestFile.readAsBytesSync();
    expect(manifestBytes, isNot(<int>[0, 1, 2, 3]));
  });

  test(
    'copies NativeAssetsManifest.json when File.copy throws PathExistsException on Windows',
    () async {
      final exceptionHandler = FileExceptionHandler();
      final windowsMemoryFs = MemoryFileSystem.test(
        style: FileSystemStyle.windows,
        opHandle: exceptionHandler.opHandle,
      );
      final Platform windowsPlatform = FakePlatform(operatingSystem: 'windows');
      final errorHandlingFs = ErrorHandlingFileSystem(
        delegate: windowsMemoryFs,
        platform: windowsPlatform,
      );

      final Directory package = windowsMemoryFs.directory('package');
      package.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(_pubspecContents);
      writePackageConfigFiles(
        directory: package,
        packages: <String, String>{
          'test_api':
              'file:///C:/path/to/pubcache/.pub-cache/hosted/pub.dartlang.org/test_api-0.2.19',
          'integration_test': 'file:///C:/path/to/flutter/packages/integration_test',
        },
        mainLibName: 'my_app',
        devDependencies: <String>['test_api', 'integration_test'],
      );
      package.childDirectory('test').childFile('some_test.dart').createSync(recursive: true);
      windowsMemoryFs.currentDirectory = package.path;

      const manifestContents = '{"format-version":[1,0,0],"native-assets":{}}';
      final File nativeAssetsManifestFile =
          windowsMemoryFs.file(
              windowsMemoryFs.path.join('build', 'native_assets', 'windows', 'native_assets.json'),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync(manifestContents);
      final File copiedNativeAssetsManifest =
          windowsMemoryFs.file(
              windowsMemoryFs.path.join('build', 'unit_test_assets', 'NativeAssetsManifest.json'),
            )
            ..createSync(recursive: true)
            ..writeAsStringSync('{"stale":true}');

      const errorAlreadyExists = 183;
      exceptionHandler.addError(
        nativeAssetsManifestFile,
        FileSystemOp.copy,
        PathExistsException(
          nativeAssetsManifestFile.path,
          const OSError('Cannot create a file when that file already exists.', errorAlreadyExists),
          "Cannot copy file to '${copiedNativeAssetsManifest.path}'",
        ),
      );

      final nativeAssetsBuilder = _FakeNativeAssetsBuilderWithDataAssets(
        FlutterHookResult(
          buildStart: DateTime.now(),
          buildEnd: DateTime.now(),
          dataAssets: const <HookAsset>[],
          dependencies: const <Uri>[],
        ),
        nativeAssetsManifest: nativeAssetsManifestFile.uri,
      );
      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: errorHandlingFs,
          flutterRoot: '',
          logger: logger,
          platform: windowsPlatform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(
          toolContext: FakeToolContext(
            fs: errorHandlingFs,
            logger: logger,
            platform: windowsPlatform,
            processManager: FakeProcessManager.empty(),
          ),
        ),
        testRunner: FakeFlutterTestRunner(0),
        nativeAssetsBuilder: nativeAssetsBuilder,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', '--no-test-assets']);

      expect(copiedNativeAssetsManifest, exists);
      expect(copiedNativeAssetsManifest.readAsStringSync(), manifestContents);
    },
  );

  group('Fatal Logs', () {
    test("doesn't fail when --fatal-warnings is set and no warning output", () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      try {
        await commandRunner.run(const <String>[
          'test',
          '--no-pub',
          '--${FlutterOptions.kFatalWarnings}',
        ]);
      } on Exception {
        fail('Unexpected exception thrown');
      }
    });
    test('fails if --fatal-warnings specified and warnings emitted', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      toolContext.logger.printWarning('Warning: Mild annoyance, Will Robinson!');
      expect(
        commandRunner.run(const <String>['test', '--no-pub', '--${FlutterOptions.kFatalWarnings}']),
        throwsToolExit(
          message:
              'Logger received warning output during the run, and "--${FlutterOptions.kFatalWarnings}" is enabled.',
        ),
      );
    });
    test('fails when --fatal-warnings is set and only errors emitted', () async {
      final testRunner = FakeFlutterTestRunner(0);
      final logger = BufferLogger.test();
      final testToolContext = FakeToolContext(
        fs: fs,
        logger: logger,
        platform: toolContext.platform,
        processManager: toolContext.processManager,
      );

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: testToolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      logger.printError('Error: Danger Will Robinson!');
      expect(
        commandRunner.run(const <String>['test', '--no-pub', '--${FlutterOptions.kFatalWarnings}']),
        throwsToolExit(
          message:
              'Logger received error output during the run, and "--${FlutterOptions.kFatalWarnings}" is enabled.',
        ),
      );
    });
  });

  group('File Reporter', () {
    test('defaults to unset null value', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub']);
      expect(testRunner.lastFileReporterValue, null);
    });

    test('when set --file-reporter value is passed on', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', '--file-reporter=json:out.jsonl']);
      expect(testRunner.lastFileReporterValue, 'json:out.jsonl');
    });

    test('Enables Impeller', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', '--enable-impeller']);
      expect(testRunner.lastDebuggingOptionsValue.enableImpeller, ImpellerStatus.enabled);
    });

    test('Enables Flutter GPU', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>[
        'test',
        '--no-pub',
        '--enable-impeller',
        '--enable-flutter-gpu',
      ]);
      expect(testRunner.lastDebuggingOptionsValue.enableFlutterGpu, true);
    });

    test('Enables the iOS embedder API', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', '--enable-embedder-api']);
      expect(testRunner.lastDebuggingOptionsValue.enableEmbedderApi, isTrue);
    });

    test('Leaves the iOS embedder API disabled by default', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub']);
      expect(testRunner.lastDebuggingOptionsValue.enableEmbedderApi, isFalse);
    });

    test('forwards an explicit --[no-]enable-hcpp as a launch override', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', '--no-enable-hcpp']);
      expect(testRunner.lastDebuggingOptionsValue.enableHcpp, isFalse);
    });

    test('sends no hcpp launch override when --enable-hcpp was not passed', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub']);
      expect(testRunner.lastDebuggingOptionsValue.enableHcpp, isNull);
    });

    test('uninstallApp defaults to true', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub']);
      expect(testRunner.lastDebuggingOptionsValue.uninstallApp, true);
    });

    test('--no-uninstall sets uninstallApp to false', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', '--no-uninstall']);
      expect(testRunner.lastDebuggingOptionsValue.uninstallApp, false);
    });

    test('Passes web renderer into debugging options', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(<String>[
        'test',
        '--no-pub',
        '--platform=chrome',
        ...WebRendererMode.canvaskit.toCliDartDefines,
      ]);
      expect(testRunner.lastDebuggingOptionsValue.webConfig.renderer, WebRendererMode.canvaskit);
    });

    test('Web renderer defaults to Skwasm when using wasm', () async {
      final testRunner = FakeFlutterTestRunner(0);

      final testCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        testRunner: testRunner,
      );
      final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

      await commandRunner.run(const <String>['test', '--no-pub', '--platform=chrome', '--wasm']);
      expect(testRunner.lastDebuggingOptionsValue.webConfig.renderer, WebRendererMode.skwasm);
    });
  });

  test('Can test in a pub workspace', () async {
    final String root = fs.path.rootPrefix(fs.currentDirectory.absolute.path);
    final Directory package = fs.directory('${root}package').absolute;
    package.childFile('pubspec.yaml').createSync(recursive: true);
    package.childFile('pubspec.yaml').writeAsStringSync('''
name: workspace
workspace:
  - app/
''');
    writePackageConfigFiles(
      mainLibName: 'my_app',
      mainLibRootUri: 'app',
      directory: package,
      packages: <String, String>{
        'workspace': package.path,
        'test_api': 'file:///path/to/pubcache/.pub-cache/hosted/pub.dartlang.org/test_api-0.2.19',
        'integration_test': 'file:///path/to/flutter/packages/integration_test',
      },
      dependencies: <String>[],
      devDependencies: <String>['test_api', 'integration_test'],
    );

    final Directory app = package.childDirectory('app');
    app.createSync();
    app.childFile('pubspec.yaml').writeAsStringSync('''
$_pubspecContents
resolution: workspace
''');
    app.childDirectory('test').childFile('some_test.dart').createSync(recursive: true);
    app
        .childDirectory('integration_test')
        .childFile('some_integration_test.dart')
        .createSync(recursive: true);

    fs.currentDirectory = app;

    final testRunner = FakeFlutterTestRunner(0);
    final fakePackageTest = FakePackageTest();
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testWrapper: fakePackageTest,
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--no-pub']);
    expect(
      testRunner.lastDebuggingOptionsValue.buildInfo.packageConfigPath,
      package.childDirectory('.dart_tool').childFile('package_config.json').path,
    );
  });

  group('pub workspace test assets', () {
    void writeWorkspaceMetadata(
      Directory workspaceRoot, {
      required Map<String, String> memberRoots,
      required Map<String, List<String>> dependencies,
      Map<String, List<String>> devDependencies = const <String, List<String>>{},
    }) {
      writePackageConfigFiles(
        directory: workspaceRoot,
        mainLibName: 'workspace_root',
        packages: <String, String>{
          ...memberRoots,
          'test_api': 'file:///path/to/pubcache/.pub-cache/hosted/pub.dartlang.org/test_api-0.2.19',
        },
      );
      final rootNames = <String>['workspace_root', ...memberRoots.keys];
      workspaceRoot
          .childDirectory('.dart_tool')
          .childFile('package_graph.json')
          .writeAsStringSync(
            json.encode(<String, Object?>{
              'configVersion': 1,
              'roots': rootNames,
              'packages': <Object?>[
                for (final String name in rootNames)
                  <String, Object?>{
                    'name': name,
                    'dependencies': dependencies[name] ?? const <String>[],
                    'devDependencies': devDependencies[name] ?? const <String>[],
                  },
                <String, Object?>{'name': 'test_api', 'dependencies': const <String>[]},
              ],
            }),
          );
    }

    TestCommand createWorkspaceTestCommand(
      FakeFlutterTestRunner testRunner, {
      ToolContext? customToolContext,
    }) {
      final ToolContext activeToolContext = customToolContext ?? toolContext;
      return TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: activeToolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        toolContext: activeToolContext,
        testRunner: testRunner,
      );
    }

    Directory createMemberWorkspace(String dirName) {
      final String root = fs.path.rootPrefix(fs.currentDirectory.absolute.path);
      final Directory workspaceRoot = fs.directory('$root$dirName').absolute
        ..createSync(recursive: true);
      workspaceRoot.childFile('pubspec.yaml').writeAsStringSync('''
name: workspace_root
flutter:
  assets:
    - assets/root_only.txt
workspace:
  - apps/app
  - packages/my_assets
''');
      workspaceRoot.childDirectory('assets').childFile('root_only.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('root only');

      final Directory assetsPkg = workspaceRoot
          .childDirectory('packages')
          .childDirectory('my_assets');
      assetsPkg.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: my_assets
resolution: workspace
flutter:
  assets:
    - assets/dep_asset.txt
''');
      assetsPkg.childDirectory('assets').childFile('dep_asset.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('dep asset');

      final Directory app = workspaceRoot.childDirectory('apps').childDirectory('app');
      app.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: app
resolution: workspace
dependencies:
  my_assets: any
flutter:
  assets:
    - assets/app_asset.txt
''');
      app.childDirectory('assets').childFile('app_asset.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('app asset');
      app.childDirectory('test').childFile('app_test.dart').createSync(recursive: true);

      writeWorkspaceMetadata(
        workspaceRoot,
        memberRoots: const <String, String>{'app': 'apps/app', 'my_assets': 'packages/my_assets'},
        dependencies: const <String, List<String>>{
          'workspace_root': <String>[],
          'app': <String>['my_assets'],
          'my_assets': <String>[],
        },
        devDependencies: const <String, List<String>>{
          'app': <String>['test_api'],
        },
      );

      fs.currentDirectory = workspaceRoot;
      return app;
    }

    test(
      'builds member and transitive dependency assets when testing a member from workspace root',
      () async {
        final Directory app = createMemberWorkspace('workspace');

        final testRunner = FakeFlutterTestRunner(0);
        final CommandRunner<void> commandRunner = createTestCommandRunner(
          createWorkspaceTestCommand(testRunner),
        );

        await commandRunner.run(const <String>['test', '--no-pub', 'apps/app']);

        final Directory expectedAssetsDir = app
            .childDirectory('build')
            .childDirectory('unit_test_assets');
        expect(
          testRunner.lastExecutionSpec!.testAssetDirectory,
          fs.currentDirectory.childDirectory('build').childDirectory('unit_test_assets').path,
        );
        expect(
          fs.file(fs.path.join(expectedAssetsDir.path, 'assets/app_asset.txt')).readAsStringSync(),
          'app asset',
        );
        expect(
          fs
              .file(fs.path.join(expectedAssetsDir.path, 'packages/my_assets/assets/dep_asset.txt'))
              .readAsStringSync(),
          'dep asset',
        );
        expect(
          fs.file(fs.path.join(expectedAssetsDir.path, 'assets/root_only.txt')),
          isNot(exists),
        );

        // Updating the member pubspec triggers a rebuild of the member's asset bundle.
        app.childDirectory('assets').childFile('added_asset.txt').writeAsStringSync('added');
        app.childFile('pubspec.yaml').writeAsStringSync('''
name: app
resolution: workspace
dependencies:
  my_assets: any
flutter:
  assets:
    - assets/app_asset.txt
    - assets/added_asset.txt
''');

        await commandRunner.run(const <String>['test', '--no-pub', 'apps/app']);
        expect(
          fs
              .file(fs.path.join(expectedAssetsDir.path, 'assets/added_asset.txt'))
              .readAsStringSync(),
          'added',
        );
      },
    );

    test('resolves member asset bundle when test path includes query parameters', () async {
      final Directory app = createMemberWorkspace('workspace_query');

      final testRunner = FakeFlutterTestRunner(0);
      final CommandRunner<void> commandRunner = createTestCommandRunner(
        createWorkspaceTestCommand(testRunner),
      );

      await commandRunner.run(const <String>[
        'test',
        '--no-pub',
        'apps/app/test/app_test.dart?name=foo',
      ]);

      final Directory expectedAssetsDir = app
          .childDirectory('build')
          .childDirectory('unit_test_assets');
      expect(
        testRunner.lastExecutionSpec!.testAssetDirectory,
        fs.currentDirectory.childDirectory('build').childDirectory('unit_test_assets').path,
      );
      expect(
        fs.file(fs.path.join(expectedAssetsDir.path, 'assets/app_asset.txt')).readAsStringSync(),
        'app asset',
      );
    });

    test('honors custom build-dir config for workspace member test assets', () async {
      final Directory app = createMemberWorkspace('workspace_custom_build');
      final config = Config.test()..setValue('build-dir', 'custom_build');
      final customToolContext = FakeToolContext(
        config: config,
        fs: fs,
        logger: logger,
        platform: toolContext.platform,
        processManager: FakeProcessManager.any(),
      );

      final testRunner = FakeFlutterTestRunner(0);
      final CommandRunner<void> commandRunner = createTestCommandRunner(
        createWorkspaceTestCommand(testRunner, customToolContext: customToolContext),
      );

      await commandRunner.run(const <String>['test', '--no-pub', 'apps/app']);

      final Directory expectedAssetsDir = app
          .childDirectory('custom_build')
          .childDirectory('unit_test_assets');
      expect(
        testRunner.lastExecutionSpec!.testAssetDirectory,
        fs.currentDirectory.childDirectory('custom_build').childDirectory('unit_test_assets').path,
      );
      expect(
        fs.file(fs.path.join(expectedAssetsDir.path, 'assets/app_asset.txt')).readAsStringSync(),
        'app asset',
      );
    });

    test(
      'builds per-member asset bundles when testing multiple workspace members from workspace root',
      () async {
        final String root = fs.path.rootPrefix(fs.currentDirectory.absolute.path);
        final Directory workspaceRoot = fs.directory('${root}workspace_multi').absolute
          ..createSync(recursive: true);
        workspaceRoot.childFile('pubspec.yaml').writeAsStringSync('''
name: workspace_root
workspace:
  - apps/app_a
  - apps/app_b
''');

        final Directory appA = workspaceRoot.childDirectory('apps').childDirectory('app_a');
        appA.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: app_a
resolution: workspace
flutter:
  assets:
    - assets/shared_name.txt
''');
        appA.childDirectory('assets').childFile('shared_name.txt')
          ..createSync(recursive: true)
          ..writeAsStringSync('from A');
        appA.childDirectory('test').childFile('a_test.dart').createSync(recursive: true);

        final Directory appB = workspaceRoot.childDirectory('apps').childDirectory('app_b');
        appB.childFile('pubspec.yaml')
          ..createSync(recursive: true)
          ..writeAsStringSync('''
name: app_b
resolution: workspace
flutter:
  assets:
    - assets/shared_name.txt
''');
        appB.childDirectory('assets').childFile('shared_name.txt')
          ..createSync(recursive: true)
          ..writeAsStringSync('from B');
        appB.childDirectory('test').childFile('b_test.dart').createSync(recursive: true);

        writeWorkspaceMetadata(
          workspaceRoot,
          memberRoots: const <String, String>{'app_a': 'apps/app_a', 'app_b': 'apps/app_b'},
          dependencies: const <String, List<String>>{},
          devDependencies: const <String, List<String>>{
            'app_a': <String>['test_api'],
            'app_b': <String>['test_api'],
          },
        );

        fs.currentDirectory = workspaceRoot;

        final testRunner = FakeFlutterTestRunner(0);
        final CommandRunner<void> commandRunner = createTestCommandRunner(
          createWorkspaceTestCommand(testRunner),
        );

        await commandRunner.run(const <String>['test', '--no-pub', 'apps/app_a', 'apps/app_b']);

        final Directory assetsDirA = appA
            .childDirectory('build')
            .childDirectory('unit_test_assets');
        final Directory assetsDirB = appB
            .childDirectory('build')
            .childDirectory('unit_test_assets');
        expect(
          fs.file(fs.path.join(assetsDirA.path, 'assets/shared_name.txt')).readAsStringSync(),
          'from A',
        );
        expect(
          fs.file(fs.path.join(assetsDirB.path, 'assets/shared_name.txt')).readAsStringSync(),
          'from B',
        );
        expect(
          testRunner.lastExecutionSpec!.testAssetDirectory,
          workspaceRoot.childDirectory('build').childDirectory('unit_test_assets').path,
        );
      },
    );

    test('resolves nested workspace member when testing from workspace root', () async {
      final String root = fs.path.rootPrefix(fs.currentDirectory.absolute.path);
      final Directory workspaceRoot = fs.directory('${root}workspace_nested').absolute
        ..createSync(recursive: true);
      workspaceRoot.childFile('pubspec.yaml').writeAsStringSync('''
name: workspace_root
workspace:
  - child
  - child/example
''');

      final Directory child = workspaceRoot.childDirectory('child');
      child.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: child
resolution: workspace
flutter:
  assets:
    - assets/child_asset.txt
''');
      child.childDirectory('assets').childFile('child_asset.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('child asset');

      final Directory example = child.childDirectory('example');
      example.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync('''
name: child_example
resolution: workspace
flutter:
  assets:
    - assets/example_asset.txt
''');
      example.childDirectory('assets').childFile('example_asset.txt')
        ..createSync(recursive: true)
        ..writeAsStringSync('example asset');
      example.childDirectory('test').childFile('example_test.dart').createSync(recursive: true);

      writeWorkspaceMetadata(
        workspaceRoot,
        memberRoots: const <String, String>{'child': 'child', 'child_example': 'child/example'},
        dependencies: const <String, List<String>>{},
        devDependencies: const <String, List<String>>{
          'child_example': <String>['test_api'],
        },
      );

      fs.currentDirectory = workspaceRoot;

      final testRunner = FakeFlutterTestRunner(0);
      final CommandRunner<void> commandRunner = createTestCommandRunner(
        createWorkspaceTestCommand(testRunner),
      );

      await commandRunner.run(const <String>['test', '--no-pub', 'child/example']);

      final Directory expectedAssetsDir = example
          .childDirectory('build')
          .childDirectory('unit_test_assets');
      expect(
        testRunner.lastExecutionSpec!.testAssetDirectory,
        workspaceRoot.childDirectory('build').childDirectory('unit_test_assets').path,
      );
      expect(
        fs
            .file(fs.path.join(expectedAssetsDir.path, 'assets/example_asset.txt'))
            .readAsStringSync(),
        'example asset',
      );
      expect(
        fs.file(fs.path.join(expectedAssetsDir.path, 'assets/child_asset.txt')),
        isNot(exists),
      );
    });
  });

  test('The dart test exit code should be forwarded', () async {
    final testRunner = FakeFlutterTestRunner(79);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    expect(
      () => commandRunner.run(const <String>['test', '--no-pub']),
      throwsToolExit(exitCode: 79),
    );
  });

  test('passes regular expression lookahead in --name argument to test runner', () async {
    final testRunner = FakeFlutterTestRunner(0);

    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: '',
        logger: logger,
        platform: toolContext.platform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(toolContext: toolContext),
      testRunner: testRunner,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await commandRunner.run(const <String>['test', '--name', r'^(?!Golden).+', '--no-pub']);

    expect(testRunner.lastNames, <String>[r'^(?!Golden).+']);
  });

  test('throws ToolExit when test argument contains Windows reserved characters', () async {
    final windowsFs = MemoryFileSystem(style: FileSystemStyle.windows);
    final windowsPlatform = FakePlatform(operatingSystem: 'windows');
    final ProcessManager windowsProcessManager = FakeProcessManager.any();
    final Directory package = windowsFs.directory('package');
    package.childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync(_pubspecContents);
    writePackageConfigFiles(
      directory: package,
      packages: <String, String>{
        'test_api': 'file:///path/to/pubcache/.pub-cache/hosted/pub.dartlang.org/test_api-0.2.19',
        'integration_test': 'file:///path/to/flutter/packages/integration_test',
      },
      mainLibName: 'my_app',
      devDependencies: <String>['test_api', 'integration_test'],
    );
    windowsFs.currentDirectory = package.path;

    final fakePackageTest = FakePackageTest();
    final testCommand = TestCommand(
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: windowsFs,
        flutterRoot: '',
        logger: BufferLogger.test(),
        platform: windowsPlatform,
      ),
      templateRenderer: const MustacheTemplateRenderer(),
      context: TestFlutterCommandContext(
        toolContext: FakeToolContext(
          fs: windowsFs,
          logger: BufferLogger.test(),
          platform: windowsPlatform,
          processManager: windowsProcessManager,
        ),
      ),
      testWrapper: fakePackageTest,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(testCommand);

    await expectLater(
      () => commandRunner.run(const <String>['test', '--no-pub', r'test\foo*bar_test.dart']),
      throwsToolExit(
        message: r'Invalid test path "test\foo*bar_test.dart": Illegal character in path',
      ),
    );
  });

  group('TestFilterSpecification and TestExecutionSpecification', () {
    test('TestFilterSpecification has expected defaults', () {
      const filter = TestFilterSpecification();
      expect(filter.names, isEmpty);
      expect(filter.plainNames, isEmpty);
      expect(filter.tags, isEmpty);
      expect(filter.excludeTags, isEmpty);
      expect(filter.presets, isEmpty);
      expect(filter.runSkipped, isFalse);
      expect(filter.shardIndex, isNull);
      expect(filter.totalShards, isNull);
    });

    test('TestExecutionSpecification.toPackageTestArgs generates minimal args by default', () {
      final spec = TestExecutionSpecification(
        debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
        buildInfo: BuildInfo.debug,
      );

      expect(spec.toPackageTestArgs(supportsColor: false), <String>[
        '--no-color',
        '--chain-stack-traces',
      ]);
      expect(spec.toPackageTestArgs(supportsColor: true), <String>['--chain-stack-traces']);
    });

    test(
      'TestExecutionSpecification.toPackageTestArgs serializes all filter and execution flags',
      () {
        final spec = TestExecutionSpecification(
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
          buildInfo: BuildInfo.debug,
          filter: const TestFilterSpecification(
            names: <String>['foo.*'],
            plainNames: <String>['bar'],
            tags: <String>['smoke'],
            excludeTags: <String>['slow'],
            presets: <String>['ci'],
            runSkipped: true,
            shardIndex: 1,
            totalShards: 4,
          ),
          reporter: 'expanded',
          fileReporter: 'json:out.json',
          timeout: '30s',
          ignoreTimeouts: true,
          concurrency: 4,
          randomSeed: '42',
          failFast: true,
        );

        expect(spec.toPackageTestArgs(supportsColor: false, pauseAfterLoad: true), <String>[
          '--no-color',
          '--pause-after-load',
          '-r',
          'expanded',
          '--file-reporter=json:out.json',
          '--timeout',
          '30s',
          '--ignore-timeouts',
          '--concurrency=4',
          '--name',
          'foo.*',
          '--plain-name',
          'bar',
          '--test-randomize-ordering-seed=42',
          '--tags',
          'smoke',
          '--exclude-tags',
          'slow',
          '--preset',
          'ci',
          '--fail-fast',
          '--run-skipped',
          '--total-shards=4',
          '--shard-index=1',
          '--chain-stack-traces',
        ]);
      },
    );

    test(
      'TestExecutionSpecification.toPackageTestArgs prefers machine json reporter over reporter',
      () {
        final spec = TestExecutionSpecification(
          debuggingOptions: DebuggingOptions.enabled(BuildInfo.debug),
          buildInfo: BuildInfo.debug,
          machine: true,
          reporter: 'expanded',
        );

        expect(spec.toPackageTestArgs(supportsColor: true), <String>[
          '-r',
          'json',
          '--chain-stack-traces',
        ]);
      },
    );

    test('preserves expected hidden options and test-specific --wasm help text', () {
      final defaultCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
      );

      expect(defaultCommand.argParser.options['track-widget-creation']!.hide, isFalse);
      expect(
        defaultCommand.argParser.options['wasm']!.help,
        startsWith('Compile to WebAssembly rather than JavaScript.'),
      );

      final hiddenByDefault = <String>{
        for (final entry in defaultCommand.argParser.options.entries)
          if (entry.value.hide) entry.key,
      };
      expect(
        hiddenByDefault,
        unorderedEquals(<String>[
          'frontend-server-starter-path',
          'enable-experiment',
          'enable-impeller',
          'machine',
          'enable-flutter-gpu',
          'enable-hcpp',
          'enable-embedder-api',
          'deprecated-js-interop',
          'fatal-warnings',
          'experimental-faster-testing',
          'disable-service-auth-codes',
          'disable-service-origin-check',
          'ipv6',
          'platform',
          'enable-vmservice',
          'cross-origin-isolation',
          'disable-dds',
        ]),
      );

      final verboseCommand = TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: toolContext.platform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(toolContext: toolContext),
        verboseHelp: true,
      );
      final hiddenInVerboseMode = <String>{
        for (final entry in verboseCommand.argParser.options.entries)
          if (entry.value.hide) entry.key,
      };
      expect(hiddenInVerboseMode, isEmpty);
    });
  });

  group('AppleDouble and non-UTF-8 test file handling', () {
    // AppleDouble v2 header: magic number (0x00051607), version 2 (0x00020000),
    // followed by invalid UTF-8 bytes (0xFF, 0xFE, 0x80, 0xC0).
    const appleDoubleBytes = <int>[
      0x00,
      0x05,
      0x16,
      0x07,
      0x00,
      0x02,
      0x00,
      0x00,
      0xFF,
      0xFE,
      0x80,
      0xC0,
    ];
    // UTF-16 LE byte order mark (0xFF, 0xFE) followed by UTF-16 LE encoded "vo".
    const invalidUtf8Bytes = <int>[0xFF, 0xFE, 0x76, 0x00, 0x6F, 0x00];

    TestCommand createTestCommand(
      MemoryFileSystem fileSystem,
      FakeFlutterTestRunner testRunner, {
      Platform? platform,
    }) {
      final Platform resolvedPlatform = platform ?? FakePlatform();
      final testLogger = BufferLogger.test();
      return TestCommand(
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fileSystem,
          flutterRoot: '',
          logger: testLogger,
          platform: resolvedPlatform,
        ),
        templateRenderer: const MustacheTemplateRenderer(),
        context: TestFlutterCommandContext(
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: testLogger,
            platform: resolvedPlatform,
            processManager: FakeProcessManager.empty(),
          ),
        ),
        testRunner: testRunner,
      );
    }

    Directory setUpPackage(MemoryFileSystem fileSystem) {
      final Directory package = fileSystem.currentDirectory.childDirectory('package')
        ..createSync(recursive: true);
      package.childFile('pubspec.yaml')
        ..createSync(recursive: true)
        ..writeAsStringSync(_pubspecContents);
      writePackageConfigFiles(
        directory: package,
        packages: <String, String>{
          'test_api': 'file:///path/to/pubcache/.pub-cache/hosted/pub.dartlang.org/test_api-0.2.19',
          'integration_test': 'file:///path/to/flutter/packages/integration_test',
        },
        mainLibName: 'my_app',
        devDependencies: <String>['test_api', 'integration_test'],
      );
      fileSystem.currentDirectory = package.path;
      return package;
    }

    test('ignores AppleDouble sidecar files during default test directory discovery', () async {
      final fileSystem = MemoryFileSystem.test();
      final Directory testDir = setUpPackage(fileSystem).childDirectory('test');
      final File validTest = testDir.childFile('some_test.dart')..createSync(recursive: true);
      final File leadingUnderscoreTest = testDir.childFile('_helper_test.dart')
        ..createSync(recursive: true);
      testDir.childFile('._some_test.dart')
        ..createSync(recursive: true)
        ..writeAsBytesSync(appleDoubleBytes);
      testDir.childDirectory('nested').childFile('._nested_test.dart')
        ..createSync(recursive: true)
        ..writeAsBytesSync(appleDoubleBytes);

      final testRunner = FakeFlutterTestRunner(0);
      final CommandRunner<void> commandRunner = createTestCommandRunner(
        createTestCommand(fileSystem, testRunner),
      );

      await commandRunner.run(const <String>['test', '--no-pub', '--no-test-assets']);

      expect(
        testRunner.lastTestFiles,
        unorderedEquals(<Uri>[Uri.file(validTest.path), Uri.file(leadingUnderscoreTest.path)]),
      );
    });

    test('throws ToolExit when test directory contains only AppleDouble sidecar files', () async {
      final fileSystem = MemoryFileSystem.test();
      final Directory testDir = setUpPackage(fileSystem).childDirectory('test');
      testDir.childFile('._some_test.dart')
        ..createSync(recursive: true)
        ..writeAsBytesSync(appleDoubleBytes);

      final testRunner = FakeFlutterTestRunner(0);
      final CommandRunner<void> commandRunner = createTestCommandRunner(
        createTestCommand(fileSystem, testRunner),
      );

      await expectLater(
        () => commandRunner.run(const <String>['test', '--no-pub', '--no-test-assets']),
        throwsToolExit(message: 'Test directory "test" does not appear to contain any test files.'),
      );
      expect(testRunner.lastTestFiles, isNull);
    });

    test(
      'throws ToolExit when an explicit directory argument contains only AppleDouble files',
      () async {
        final fileSystem = MemoryFileSystem.test();
        final Directory package = setUpPackage(fileSystem);
        final Directory subDir = package.childDirectory('test').childDirectory('empty_or_sidecars');
        subDir.childFile('._some_test.dart')
          ..createSync(recursive: true)
          ..writeAsBytesSync(appleDoubleBytes);

        final testRunner = FakeFlutterTestRunner(0);
        final CommandRunner<void> commandRunner = createTestCommandRunner(
          createTestCommand(fileSystem, testRunner),
        );

        await expectLater(
          () => commandRunner.run(<String>['test', '--no-pub', '--no-test-assets', subDir.path]),
          throwsToolExit(
            message: 'Specified test directories do not appear to contain any test files.',
          ),
        );
        expect(testRunner.lastTestFiles, isNull);
      },
    );

    test('throws ToolExit when a discovered test file is not valid UTF-8', () async {
      final fileSystem = MemoryFileSystem.test();
      final Directory testDir = setUpPackage(fileSystem).childDirectory('test');
      final File invalidFile = testDir.childFile('utf16_test.dart')
        ..createSync(recursive: true)
        ..writeAsBytesSync(invalidUtf8Bytes);

      final testRunner = FakeFlutterTestRunner(0);
      final CommandRunner<void> commandRunner = createTestCommandRunner(
        createTestCommand(fileSystem, testRunner),
      );

      await expectLater(
        () => commandRunner.run(const <String>['test', '--no-pub', '--no-test-assets']),
        throwsToolExit(message: 'Failed to read test file "${invalidFile.path}"'),
      );
      expect(testRunner.lastTestFiles, isNull);
    });

    test('throws ToolExit when an explicit test file with query parameters is not valid UTF-8 on Windows', () async {
      final fileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final Directory testDir = setUpPackage(fileSystem).childDirectory('test');
      final File invalidFile = testDir.childFile('binary_test.dart')
        ..createSync(recursive: true)
        ..writeAsBytesSync(invalidUtf8Bytes);

      final testRunner = FakeFlutterTestRunner(0);
      final CommandRunner<void> commandRunner = createTestCommandRunner(
        createTestCommand(
          fileSystem,
          testRunner,
          platform: FakePlatform(operatingSystem: 'windows'),
        ),
      );

      await expectLater(
        () => commandRunner.run(const <String>[
          'test',
          '--no-pub',
          '--no-test-assets',
          r'test\binary_test.dart?line=1',
        ]),
        throwsToolExit(message: 'Failed to read test file "${invalidFile.path}"'),
      );
      expect(testRunner.lastTestFiles, isNull);
    });

    test(
      'throws ToolExit without UTF-8 hint when reading a test file fails with an OS error',
      () async {
        late String unreadableTestPath;
        var failReads = false;
        final fileSystem = MemoryFileSystem.test(
          opHandle: (String context, FileSystemOp operation) {
            if (failReads && operation == FileSystemOp.read && context == unreadableTestPath) {
              throw FileSystemException(
                'Cannot read file',
                context,
                const OSError('Input/output error', 5),
              );
            }
          },
        );
        final Directory testDir = setUpPackage(fileSystem).childDirectory('test');
        final File unreadableFile = testDir.childFile('io_error_test.dart')
          ..createSync(recursive: true)
          ..writeAsStringSync('void main() {}');
        unreadableTestPath = unreadableFile.path;
        failReads = true;

        final testRunner = FakeFlutterTestRunner(0);
        final CommandRunner<void> commandRunner = createTestCommandRunner(
          createTestCommand(fileSystem, testRunner),
        );

        await expectLater(
          () => commandRunner.run(const <String>['test', '--no-pub', '--no-test-assets']),
          throwsA(
            isA<ToolExit>().having(
              (ToolExit error) => error.message,
              'message',
              allOf(
                contains('Failed to read test file "${unreadableFile.path}": Input/output error.'),
                isNot(contains('UTF-8')),
              ),
            ),
          ),
        );
        expect(testRunner.lastTestFiles, isNull);
      },
    );
  });
}

class FakeFlutterTestRunner extends Fake implements FlutterTestRunner {
  FakeFlutterTestRunner(this.exitCode, [this.leastRunTime, this.fakeVmServiceHost]);

  int exitCode;
  Duration? leastRunTime;
  List<Uri>? lastTestFiles;
  TestExecutionSpecification? lastExecutionSpec;
  bool? get lastEnableVmServiceValue => lastExecutionSpec?.enableVmService;
  DebuggingOptions get lastDebuggingOptionsValue => lastExecutionSpec!.debuggingOptions;
  String? get lastFileReporterValue => lastExecutionSpec?.fileReporter;
  int? get lastConcurrency => lastExecutionSpec?.concurrency;
  TestWatcher? get lastTestWatcher => lastExecutionSpec?.watcher;
  FakeVmServiceHost? fakeVmServiceHost;
  List<String> get lastNames => lastExecutionSpec?.filter.names ?? const <String>[];

  @override
  Future<int> runTests(
    TestWrapper testWrapper,
    List<Uri> testFiles,
    TestExecutionSpecification spec,
  ) async {
    lastTestFiles = testFiles;
    lastExecutionSpec = spec;

    if (leastRunTime != null) {
      await Future<void>.delayed(leastRunTime!);
    }

    final TestWatcher? watcher = spec.watcher;
    if (watcher is CoverageCollector) {
      await watcher.collectCoverage(
        TestTestDevice(),
        serviceOverride: fakeVmServiceHost?.vmService,
      );
    }

    return exitCode;
  }
}

class TestTestDevice extends Fake implements TestDevice {
  @override
  Future<void> get finished => Future<void>.delayed(const Duration(seconds: 1));

  @override
  Future<void> kill() => Future<void>.value();

  @override
  Future<Uri?> get vmServiceUri => Future<Uri?>.value(Uri());

  @override
  Future<StreamChannel<String>> start(String entrypointPath) {
    throw UnimplementedError();
  }
}

class FakePackageTest implements TestWrapper {
  List<String>? lastArgs;

  @override
  Future<void> main(List<String> args) async {
    lastArgs = args;
  }

  @override
  void registerPlatformPlugin(
    Iterable<Runtime> runtimes,
    FutureOr<PlatformPlugin> Function() platforms,
  ) {}
}

class _FakeDeviceManager extends DeviceManager {
  _FakeDeviceManager(this._connectedDevices)
    : super(logger: BufferLogger.test(), fileSystem: MemoryFileSystem.test());

  final List<Device> _connectedDevices;

  @override
  Future<List<Device>> getAllDevices({DeviceDiscoveryFilter? filter}) async =>
      filteredDevices(filter);

  @override
  List<DeviceDiscovery> get deviceDiscoverers => <DeviceDiscovery>[];

  List<Device> filteredDevices(DeviceDiscoveryFilter? filter) {
    if (filter?.deviceConnectionInterface == DeviceConnectionInterface.wireless) {
      return <Device>[];
    }
    return _connectedDevices;
  }
}

class _FakeNativeAssetsBuilderWithDataAssets extends Fake
    implements TestCompilerNativeAssetsBuilder {
  _FakeNativeAssetsBuilderWithDataAssets(this.hookResult, {this.nativeAssetsManifest});

  FlutterHookResult hookResult;
  final Uri? nativeAssetsManifest;

  @override
  Future<Uri?> build(
    BuildInfo buildInfo, {
    required FeatureFlags featureFlags,
    required ToolContext toolContext,
  }) async => nativeAssetsManifest;

  @override
  Future<TestCompilerNativeAssetsBuildResult> buildWithHookResult(
    BuildInfo buildInfo, {
    required FeatureFlags featureFlags,
    required ToolContext toolContext,
  }) async => (nativeAssetsManifest: nativeAssetsManifest, flutterHookResult: hookResult);
}
