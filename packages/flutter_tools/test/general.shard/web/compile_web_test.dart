// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/build_system/targets/web.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
import '../../src/test_build_system.dart';

/// Concrete test implementation of [WebCompileContext].
class _TestWebCompileContext({
  @override required final Analytics analytics,
  @override required final Artifacts artifacts,
  @override required final BuildSystem buildSystem,
  @override required final BuildTargets buildTargets,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FeatureFlags featureFlags,
  @override required final FlutterVersion flutterVersion,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final FlutterProjectFactory projectFactory,
  @override required final AnsiTerminal terminal,
}) implements WebCompileContext;

void main() {
  late MemoryFileSystem fileSystem;
  late FakeAnalytics fakeAnalytics;
  late BufferLogger logger;
  late FakeFlutterVersion flutterVersion;
  late FlutterProject flutterProject;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    logger = BufferLogger.test();
    flutterVersion = FakeFlutterVersion(frameworkVersion: '1.0.0', engineRevision: '9.8.7');
    fakeAnalytics = getInitializedFakeAnalyticsInstance(
      fs: fileSystem,
      fakeFlutterVersion: flutterVersion,
    );
    fileSystem.currentDirectory.childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: my_app
environement:
  sdk: '^3.5.0'
''');

    flutterProject = FlutterProject.fromDirectoryTest(fileSystem.currentDirectory);
    writePackageConfigFiles(directory: flutterProject.directory, mainLibName: 'my_app');
  });

  test('WebBuilder sets environment on success', () async {
    final buildSystem = TestBuildSystem.all(BuildResult(success: true), (
      Target target,
      Environment environment,
    ) {
      expect(target, isA<WebServiceWorker>());
      expect(environment.defines, <String, String>{
        'TargetFile': 'target',
        'HasWebPlugins': 'false',
        'BuildMode': 'debug',
        'DartObfuscation': 'false',
        'TrackWidgetCreation': 'true',
        'TreeShakeIcons': 'false',
      });

      expect(environment.engineVersion, '9.8.7');
      expect(environment.generateDartPluginRegistry, isFalse);
    });

    final webBuilder = WebBuilder(
      context: _TestWebCompileContext(
        analytics: fakeAnalytics,
        artifacts: FakeArtifacts(fileSystem: fileSystem),
        buildSystem: buildSystem,
        buildTargets: const BuildTargetsImpl(),
        cache: FakeCache(fileSystem: fileSystem),
        config: FakeConfig(),
        featureFlags: TestFeatureFlags(),
        flutterVersion: flutterVersion,
        fs: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: FakeProcessManager.any(),
        projectFactory: FlutterProjectFactory(
          config: FakeConfig(),
          fileSystem: fileSystem,
          logger: logger,
        ),
        terminal: FakeTerminal(),
      ),
    );
    await webBuilder.buildWeb(
      flutterProject,
      'target',
      BuildInfo.debug,
      compilerConfigs: <WebCompilerConfig>[
        const WasmCompilerConfig(optimizationLevel: 0, stripWasm: false),
        const JsCompilerConfig.run(nativeNullAssertions: true, renderer: WebRendererMode.canvaskit),
      ],
    );

    expect(logger.statusText, contains('Compiling target for the Web...'));
    expect(logger.errorText, isEmpty);
    // Runs ScrubGeneratedPluginRegistrant migrator.
    expect(logger.traceText, contains('generated_plugin_registrant.dart not found. Skipping.'));

    expect(
      fakeAnalytics.sentEvents,
      containsAll(<Event>[
        Event.flutterBuildInfo(
          label: 'web-compile',
          buildType: 'web',
          settings: 'dryRun: false; optimizationLevel: 0; web-renderer: skwasm,canvaskit; web-target: wasm,js;',
        ),
      ]),
    );

    expect(
      analyticsTimingEventExists(
        sentEvents: fakeAnalytics.sentEvents,
        workflow: 'build',
        variableName: 'dual-compile',
      ),
      true,
    );
  });

  test('WebBuilder throws tool exit on failure', () async {
    final buildSystem = TestBuildSystem.all(
      BuildResult(
        success: false,
        exceptions: <String, ExceptionMeasurement>{
          'hello': ExceptionMeasurement(
            'hello',
            const FormatException('illegal character in input string'),
            StackTrace.current,
          ),
        },
      ),
    );

    final webBuilder = WebBuilder(
      context: _TestWebCompileContext(
        analytics: fakeAnalytics,
        artifacts: FakeArtifacts(fileSystem: fileSystem),
        buildSystem: buildSystem,
        buildTargets: const BuildTargetsImpl(),
        cache: FakeCache(fileSystem: fileSystem),
        config: FakeConfig(),
        featureFlags: TestFeatureFlags(),
        flutterVersion: flutterVersion,
        fs: fileSystem,
        logger: logger,
        platform: FakePlatform(),
        processManager: FakeProcessManager.any(),
        projectFactory: FlutterProjectFactory(
          config: FakeConfig(),
          fileSystem: fileSystem,
          logger: logger,
        ),
        terminal: FakeTerminal(),
      ),
    );
    await expectLater(
      () async => webBuilder.buildWeb(
        flutterProject,
        'target',
        BuildInfo.debug,
        compilerConfigs: <WebCompilerConfig>[
          const JsCompilerConfig.run(
            nativeNullAssertions: true,
            renderer: WebRendererMode.canvaskit,
          ),
        ],
      ),
      throwsToolExit(message: 'Failed to compile application for the Web.'),
    );

    expect(
      logger.errorText,
      contains('Target hello failed: FormatException: illegal character in input string'),
    );
    expect(fakeAnalytics.sentEvents, isEmpty);
  });

  for (final deprecatedJsInterop in <bool>[true, false]) {
    test(
      'WebBuilder includes deprecatedJsInterop=$deprecatedJsInterop in buildEventAnalyticsValues on success and failure',
      () async {
        final buildSystem = TestBuildSystem.list(<BuildResult>[
          BuildResult(success: true),
          BuildResult(
            success: false,
            exceptions: <String, ExceptionMeasurement>{
              'dart2js': ExceptionMeasurement(
                'dart2js',
                const FormatException('disallowed legacy web import'),
                StackTrace.current,
              ),
            },
          ),
        ]);

        final webBuilder = WebBuilder(
          context: _TestWebCompileContext(
            analytics: fakeAnalytics,
            artifacts: FakeArtifacts(fileSystem: fileSystem),
            buildSystem: buildSystem,
            buildTargets: const BuildTargetsImpl(),
            cache: FakeCache(fileSystem: fileSystem),
            config: FakeConfig(),
            featureFlags: TestFeatureFlags(),
            flutterVersion: flutterVersion,
            fs: fileSystem,
            logger: logger,
            platform: FakePlatform(),
            processManager: FakeProcessManager.any(),
            projectFactory: FlutterProjectFactory(
              config: FakeConfig(),
              fileSystem: fileSystem,
              logger: logger,
            ),
            terminal: FakeTerminal(),
          ),
        );
        final compilerConfigs = <WebCompilerConfig>[
          const WasmCompilerConfig(optimizationLevel: 4, dryRun: true),
          JsCompilerConfig(optimizationLevel: 4, deprecatedJsInterop: deprecatedJsInterop),
        ];

        await webBuilder.buildWeb(
          flutterProject,
          'target',
          BuildInfo.release,
          compilerConfigs: compilerConfigs,
        );

        await expectLater(
          () async => webBuilder.buildWeb(
            flutterProject,
            'target',
            BuildInfo.release,
            compilerConfigs: compilerConfigs,
          ),
          throwsToolExit(message: 'Failed to compile application for the Web.'),
        );

        expect(
          fakeAnalytics.sentEvents,
          containsAll(<Event>[
            Event.flutterBuildInfo(
              label: 'web-compile',
              buildType: 'web',
              settings:
                  'deprecatedJsInterop: $deprecatedJsInterop; dryRun: true; web-renderer: skwasm,canvaskit; web-target: wasm,js;',
            ),
            Event.flutterBuildInfo(
              label: 'web-compile',
              buildType: 'web',
              settings:
                  'deprecatedJsInterop: $deprecatedJsInterop; dryRun: true; web-renderer: skwasm,canvaskit; web-target: wasm,js;',
              error: 'dart2js-failure',
            ),
          ]),
        );
      },
    );
  }

  Future<void> testRendererModeFromDartDefines(WebRendererMode webRenderer) async {
    test('WebRendererMode.${webRenderer.name} can be initialized from dart defines', () {
      final computed = WebRendererMode.fromDartDefines(webRenderer.dartDefines, useWasm: true);

      expect(computed, webRenderer);
    });
  }

  WebRendererMode.values.forEach(testRendererModeFromDartDefines);

  test(
    'WebRendererMode.fromDartDefines sets a wasm-aware default for unknown dart defines.',
    () async {
      var computed = WebRendererMode.fromDartDefines(<String>{}, useWasm: false);
      expect(computed, WebRendererMode.getDefault(useWasm: false));

      computed = WebRendererMode.fromDartDefines(<String>{}, useWasm: true);
      expect(computed, WebRendererMode.getDefault(useWasm: true));
    },
  );

  test(
    'WebBuilder passes flutterVersion.engineRevision to WebServiceWorker on local engine builds',
    () async {
      final buildSystem = TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.engineVersion, isNull);
        expect(
          target,
          isA<WebServiceWorker>().having(
            (WebServiceWorker t) => t.engineRevision,
            'engineRevision',
            '9.8.7',
          ),
        );
      });

      final webBuilder = WebBuilder(
        context: _TestWebCompileContext(
          analytics: fakeAnalytics,
          artifacts: Artifacts.testLocalEngine(
            localEngine: 'out/host_debug_unopt',
            localEngineHost: 'out/host_debug_unopt',
            fileSystem: fileSystem,
          ),
          buildSystem: buildSystem,
          buildTargets: const BuildTargetsImpl(),
          cache: FakeCache(fileSystem: fileSystem),
          config: FakeConfig(),
          featureFlags: TestFeatureFlags(),
          flutterVersion: flutterVersion,
          fs: fileSystem,
          logger: logger,
          platform: FakePlatform(),
          processManager: FakeProcessManager.any(),
          projectFactory: FlutterProjectFactory(
            config: FakeConfig(),
            fileSystem: fileSystem,
            logger: logger,
          ),
          terminal: FakeTerminal(),
        ),
      );
      await webBuilder.buildWeb(
        flutterProject,
        'target',
        BuildInfo.debug,
        compilerConfigs: const <WebCompilerConfig>[],
      );
    },
  );
}
