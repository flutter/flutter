// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/assemble.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  setUpAll(() {
    Cache.disableLocking();
  });
  final StackTrace stackTrace = StackTrace.current;
  late FakeAnalytics fakeAnalytics;
  late MemoryFileSystem fileSystem;
  late BufferLogger logger;
  late Artifacts artifacts;
  late Cache cache;
  late FakeToolContext toolContext;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    fileSystem.file('pubspec.yaml').createSync();
    fakeAnalytics = getInitializedFakeAnalyticsInstance(
      fs: fileSystem,
      fakeFlutterVersion: FakeFlutterVersion(),
    );
    logger = BufferLogger.test();
    artifacts = Artifacts.test();
    cache = Cache.test(processManager: FakeProcessManager.any());
    toolContext = FakeToolContext(
      artifacts: artifacts,
      cache: cache,
      fs: fileSystem,
      logger: logger,
      processManager: FakeProcessManager.any(),
    );
  });

  test('flutter assemble can run a build', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );
    await commandRunner.run(<String>['assemble', '-o Output', 'debug_macos_bundle_flutter_assets']);

    expect(logger.traceText, contains('build succeeded.'));
  });

  for (final targetName in <String>['unpack_ios_vm_service', 'unpack_macos_vm_service']) {
    test('flutter assemble recognizes $targetName', () async {
      Target? builtTarget;
      final CommandRunner<void> commandRunner = createTestCommandRunner(
        AssembleCommand(
          androidContext: FakeAndroidContext(),
          buildSystem: TestBuildSystem.all(BuildResult(success: true), (
            Target target,
            Environment environment,
          ) {
            builtTarget = target;
          }),
          featureFlags: TestFeatureFlags(),
          context: TestFlutterCommandContext(toolContext: toolContext),
          xcode: null,
        ),
      );
      await commandRunner.run(<String>['assemble', '-o Output', targetName]);

      expect(builtTarget?.name, targetName);
      expect(logger.traceText, contains('build succeeded.'));
    });
  }

  test('flutter assemble can parse defines whose values contain =', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          expect(environment.defines, containsPair('FooBar', 'fizz=2'));
        }),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );
    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '-dFooBar=fizz=2',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(logger.traceText, contains('build succeeded.'));
  });

  test('flutter assemble can parse empty defines', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          expect(environment.defines, const {'DeferredComponents': 'false'});
        }),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );
    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '--DartDefines=',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(logger.traceText, contains('build succeeded.'));
  });

  test('flutter assemble can parse inputs', () async {
    final command = AssembleCommand(
      androidContext: FakeAndroidContext(),
      featureFlags: TestFeatureFlags(),
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.inputs, containsPair('Foo', 'Bar.txt'));
      }),
      context: TestFlutterCommandContext(toolContext: toolContext),
      xcode: null,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(command);
    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '-iFoo=Bar.txt',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(logger.traceText, contains('build succeeded.'));
    expect(await command.requiredArtifacts, isEmpty);
  });

  test('flutter assemble sets required artifacts from target platform', () async {
    final command = AssembleCommand(
      androidContext: FakeAndroidContext(),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      context: TestFlutterCommandContext(
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isMacOSEnabled: true),
        toolContext: toolContext,
      ),
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      xcode: null,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(command);
    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '-dTargetPlatform=darwin',
      '-dDarwinArchs=x86_64',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(await command.requiredArtifacts, <DevelopmentArtifact>{DevelopmentArtifact.macOS});
  });

  test('flutter assemble sends assemble-deferred-components', () async {
    final command = AssembleCommand(
      androidContext: FakeAndroidContext(),
      featureFlags: TestFeatureFlags(),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      context: TestFlutterCommandContext(analytics: fakeAnalytics, toolContext: toolContext),
      xcode: null,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(command, fakeAnalytics);
    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '-dTargetPlatform=android',
      '-dBuildMode=release',
      'android_aot_deferred_components_bundle_release_android-arm64',
    ]);
    expect(
      fakeAnalytics.sentEvents,
      contains(
        Event.flutterBuildInfo(
          label: 'assemble-deferred-components',
          buildType: 'android',
          settings: 'android_aot_deferred_components_bundle_release_android-arm64',
        ),
      ),
    );
  });

  test('flutter assemble sends usage values correctly with platform', () async {
    final command = AssembleCommand(
      androidContext: FakeAndroidContext(),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      context: TestFlutterCommandContext(
        analytics: fakeAnalytics,
        featureFlags: TestFeatureFlags(isMacOSEnabled: true),
        toolContext: toolContext,
      ),
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
      xcode: null,
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(command, fakeAnalytics);
    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '-dTargetPlatform=darwin',
      '-dDarwinArchs=x86_64',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(
      fakeAnalytics.sentEvents,
      contains(
        Event.commandUsageValues(
          workflow: 'assemble',
          commandHasTerminal: false,
          buildBundleTargetPlatform: 'darwin',
          buildBundleIsModule: false,
        ),
      ),
    );
  });

  test('flutter assemble throws ToolExit if not provided with output', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );

    expect(
      commandRunner.run(<String>['assemble', 'debug_macos_bundle_flutter_assets']),
      throwsToolExit(),
    );
  });

  test('flutter assemble can run a build if dart-defines are base64 encoded', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );

    await commandRunner.run([
      'assemble',
      '--output',
      'Output',
      '--dart-define=${base64.encode(utf8.encode('flutter.inspector.structuredErrors=true'))}',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(logger.traceText, contains('build succeeded.'));
  });

  test('flutter assemble throws ToolExit if dart-defines are not base64 encoded', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );

    const invalidDartDefines = [
      'flutter.inspector.structuredErrors%3Dtrue',
      '///',
      '@@@@',
      "'",
      '"',
      '`',
      r'\',
      r'$',
      ';',
      '/*',
      '*/',
      '//',
      '\n',
      '\r',
      '<',
      '>',
      '{',
      '}',
      '[',
      ']',
      '(',
      ')',
      '%',
      '=',
      '&',
      '?',
      '#',
    ];
    for (final invalidDartDefine in invalidDartDefines) {
      final command = <String>[
        'assemble',
        '--output',
        'Output',
        '-DartDefines=$invalidDartDefine',
        'debug_macos_bundle_flutter_assets',
      ];
      expect(
        commandRunner.run(command),
        throwsToolExit(
          message:
              'Error parsing assemble command: The -Pdart-defines argument contains non-base64 encoded data. '
              'Check your build command and try again.',
        ),
      );
    }
  });

  test('flutter assemble throws ToolExit if called with non-existent rule', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );

    expect(commandRunner.run(<String>['assemble', '-o Output', 'undefined']), throwsToolExit());
  });

  test('flutter assemble does not log stack traces during build failure', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(
          BuildResult(
            success: false,
            exceptions: <String, ExceptionMeasurement>{
              'hello': ExceptionMeasurement('hello', 'bar', stackTrace, fatal: true),
            },
          ),
        ),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );

    await expectLater(
      commandRunner.run(<String>['assemble', '-o Output', 'debug_macos_bundle_flutter_assets']),
      throwsToolExit(),
    );
    expect(logger.errorText, contains('Target hello failed: bar'));
    expect(logger.errorText, isNot(contains(stackTrace.toString())));
  });

  test('flutter assemble outputs JSON performance data to provided file', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(
          BuildResult(
            success: true,
            performance: <String, PerformanceMeasurement>{
              'hello': PerformanceMeasurement(
                target: 'hello',
                analyticsName: 'bar',
                elapsedMilliseconds: 123,
                skipped: false,
                succeeded: true,
              ),
            },
          ),
        ),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );

    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '--performance-measurement-file=out.json',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(fileSystem.file('out.json'), exists);
    expect(
      json.decode(fileSystem.file('out.json').readAsStringSync()),
      containsPair('targets', contains(containsPair('name', 'bar'))),
    );
  });

  test('flutter assemble does not inject engine revision with local-engine', () async {
    final localArtifacts = Artifacts.testLocalEngine(
      localEngine: 'out/host_release',
      localEngineHost: 'out/host_release',
    );
    final localToolContext = FakeToolContext(
      artifacts: localArtifacts,
      cache: cache,
      fs: fileSystem,
      logger: logger,
      processManager: FakeProcessManager.any(),
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          expect(environment.engineVersion, isNull);
        }),
        context: TestFlutterCommandContext(toolContext: localToolContext),
        xcode: null,
      ),
    );
    await commandRunner.run(<String>['assemble', '-o Output', 'debug_macos_bundle_flutter_assets']);
  });

  test('flutter assemble propagates local-engine flags to environment when passed via CLI with DeferredArtifacts', () async {
    fileSystem
        .directory('engine')
        .childDirectory('src')
        .childDirectory('out')
        .childDirectory('host_debug')
        .createSync(recursive: true);
    final deferredArtifacts = DeferredArtifacts(artifacts);
    final localToolContext = FakeToolContext(
      artifacts: deferredArtifacts,
      cache: cache,
      fs: fileSystem,
      logger: logger,
      processManager: FakeProcessManager.any(),
    );
    var buildInvoked = false;
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          buildInvoked = true;
          expect(environment.artifacts.usesLocalArtifacts, isTrue);
          expect(
            environment.artifacts.localEngineInfo?.targetOutPath,
            endsWith(fileSystem.path.join('engine', 'src', 'out', 'host_debug')),
          );
          expect(environment.engineVersion, isNull);
        }),
        context: TestFlutterCommandContext(toolContext: localToolContext),
        xcode: null,
      ),
    );
    await commandRunner.run(<String>[
      '--local-engine=host_debug',
      '--local-engine-host=host_debug',
      '--local-engine-src-path=./engine/src',
      'assemble',
      '-o Output',
      'debug_macos_bundle_flutter_assets',
    ]);
    expect(buildInvoked, isTrue);
  });

  test('flutter assemble only writes input and output files when the values change', () async {
    final BuildSystem buildSystem = TestBuildSystem.list(<BuildResult>[
      BuildResult(
        success: true,
        inputFiles: <File>[fileSystem.file('foo')..createSync()],
        outputFiles: <File>[fileSystem.file('bar')..createSync()],
      ),
      BuildResult(
        success: true,
        inputFiles: <File>[fileSystem.file('foo')..createSync()],
        outputFiles: <File>[fileSystem.file('bar')..createSync()],
      ),
      BuildResult(
        success: true,
        inputFiles: <File>[fileSystem.file('foo'), fileSystem.file('fizz')..createSync()],
        outputFiles: <File>[
          fileSystem.file('bar'),
          fileSystem.file(fileSystem.path.join('.dart_tool', 'fizz2'))..createSync(recursive: true),
        ],
      ),
    ]);
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: buildSystem,
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );
    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '--build-outputs=outputs',
      '--build-inputs=inputs',
      'debug_macos_bundle_flutter_assets',
    ]);

    final File inputs = fileSystem.file('inputs');
    final File outputs = fileSystem.file('outputs');
    expect(inputs.readAsStringSync(), contains('foo'));
    expect(outputs.readAsStringSync(), contains('bar'));

    final theDistantPast = DateTime(1991, 8, 23);
    inputs.setLastModifiedSync(theDistantPast);
    outputs.setLastModifiedSync(theDistantPast);
    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '--build-outputs=outputs',
      '--build-inputs=inputs',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(inputs.lastModifiedSync(), theDistantPast);
    expect(outputs.lastModifiedSync(), theDistantPast);

    await commandRunner.run(<String>[
      'assemble',
      '-o Output',
      '--build-outputs=outputs',
      '--build-inputs=inputs',
      'debug_macos_bundle_flutter_assets',
    ]);

    expect(inputs.readAsStringSync(), contains('foo'));
    expect(inputs.readAsStringSync(), contains('fizz'));
    expect(inputs.lastModifiedSync(), isNot(theDistantPast));
  });

  test('writePerformanceData outputs performance data in JSON form', () {
    final performanceMeasurement = <PerformanceMeasurement>[
      PerformanceMeasurement(
        analyticsName: 'foo',
        target: 'hidden',
        skipped: false,
        succeeded: true,
        elapsedMilliseconds: 123,
      ),
    ];
    final FileSystem localFileSystem = MemoryFileSystem.test();
    final File outFile = localFileSystem.currentDirectory
        .childDirectory('foo')
        .childFile('out.json');

    writePerformanceData(performanceMeasurement, outFile);

    expect(outFile, exists);
    expect(json.decode(outFile.readAsStringSync()), <String, Object>{
      'targets': <Object>[
        <String, Object>{
          'name': 'foo',
          'skipped': false,
          'succeeded': true,
          'elapsedMilliseconds': 123,
        },
      ],
    });
  });

  test('hides itself from usage unless --verbose', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.error(null),
        context: TestFlutterCommandContext(toolContext: toolContext),
        xcode: null,
      ),
    );

    // If all commands are hidden, hidden is ignored. Add a non-hidden stub command.
    commandRunner.addCommand(
      _StubCommand(context: TestFlutterCommandContext(toolContext: toolContext)),
    );

    await commandRunner.run(['--help']);
    expect(logger.statusText, isNot(contains('assemble')));
  });

  test('describes itself from usage if --verbose', () async {
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.error(null),
        context: TestFlutterCommandContext(toolContext: toolContext),
        verboseHelp: true,
        xcode: null,
      ),
    );

    // If all commands are hidden, hidden is ignored. Add a non-hidden stub command.
    commandRunner.addCommand(
      _StubCommand(context: TestFlutterCommandContext(toolContext: toolContext)),
    );

    await commandRunner.run(['--help' /* -- verbose omitted (verboseHelp: true) is set above */]);
    expect(logger.statusText, contains('assemble'));
  });

  test('flutter assemble fails if pubspec.yaml is missing', () async {
    final emptyFs = MemoryFileSystem.test();
    final emptyToolContext = FakeToolContext(
      artifacts: artifacts,
      cache: cache,
      fs: emptyFs,
      logger: logger,
      processManager: FakeProcessManager.any(),
    );
    final CommandRunner<void> commandRunner = createTestCommandRunner(
      AssembleCommand(
        androidContext: FakeAndroidContext(),
        featureFlags: TestFeatureFlags(),
        buildSystem: TestBuildSystem.error(null),
        context: TestFlutterCommandContext(toolContext: emptyToolContext),
        xcode: null,
      ),
    );

    await expectLater(
      commandRunner.run(<String>['assemble', '-o Output', 'debug_macos_bundle_flutter_assets']),
      throwsToolExit(message: 'No pubspec.yaml file found'),
    );
  });
}

final class _StubCommand extends FlutterCommand<FlutterCommandContext> {
  _StubCommand({required super.context});

  @override
  String get description => 'This is a stub';

  @override
  String get name => 'stub';

  @override
  Future<FlutterCommandResult> runCommand() async {
    return FlutterCommandResult.success();
  }
}
