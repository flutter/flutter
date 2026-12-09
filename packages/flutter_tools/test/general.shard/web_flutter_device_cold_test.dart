// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/targets/web.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/isolated/web_flutter_device.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_cold.dart';
import 'package:flutter_tools/src/web/compiler_config.dart';
import 'package:flutter_tools/src/web/devfs_config.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/web/web_device.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart' hide FakeProcess;
import '../src/test_build_system.dart';
import 'web_flutter_device_test_helpers.dart';

void main() {
  late FakeWebDevFS fakeWebDevFS;
  late FakeWebDevice fakeWebDevice;
  late MemoryFileSystem fileSystem;
  late BufferLogger logger;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    logger = BufferLogger.test();
    fakeWebDevFS = FakeWebDevFS()..baseUri = Uri.parse('http://localhost:8080/');
    fakeWebDevice = FakeWebDevice();
    setUpWebProject(fileSystem);
  });

  (ColdRunner, WebFlutterDevice) createWebColdRunner({
    required DebuggingOptions debuggingOptions,
    BuildSystem? buildSystem,
    Device? device,
    bool prePopulateDevFS = true,
    bool stayResident = true,
    WebDebugConfig? webConfig,
  }) {
    final toolContext = FakeToolContext(
      fs: fileSystem,
      logger: logger,
      processManager: FakeProcessManager.any(),
      systemClock: SystemClock.fixed(DateTime(2001)),
    );
    final FlutterProject project = toolContext.projectFactory.fromDirectory(
      fileSystem.currentDirectory,
    );
    final webFlutterDevice = WebFlutterDevice(
      device ?? fakeWebDevice,
      buildInfo: debuggingOptions.buildInfo,
      developmentShaderCompiler: const FakeShaderCompiler(),
      flutterProject: project,
      generator: null,
      targetPlatform: TargetPlatform.web_javascript,
      templateRenderer: const MustacheTemplateRenderer(),
      toolContext: toolContext,
      webConfig: webConfig ?? debuggingOptions.webConfig,
    );
    if (prePopulateDevFS) {
      webFlutterDevice.devFS = fakeWebDevFS;
    }
    final runner = ColdRunner(
      <FlutterDevice>[webFlutterDevice],
      analytics: const NoOpAnalytics(),
      applicationPackageFactory: createTestApplicationPackageFactory(toolContext),
      assetBundleFactory: createTestAssetBundleFactory(fileSystem: fileSystem, logger: logger),
      buildSystem: buildSystem ?? TestBuildSystem.all(BuildResult(success: true)),
      buildTargets: const BuildTargetsImpl(),
      debuggingOptions: debuggingOptions,
      featureFlags: TestFeatureFlags(),
      stayResident: stayResident,
      target: fileSystem.path.join('lib', 'main.dart'),
      toolContext: toolContext,
      xcode: null,
    );
    return (runner, webFlutterDevice);
  }

  Future<Future<int>> startCold(ColdRunner runner) async {
    final appStarted = Completer<void>();
    final Future<int> runFuture = runner.run(appStartedCompleter: appStarted);
    await appStarted.future;
    return runFuture;
  }

  test('runs and completes connectionInfoCompleter without vmservice', () async {
    final (ColdRunner runner, _) = createWebColdRunner(
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
    );

    expect(runner.canHotReload, isFalse);
    expect(runner.reloadIsRestart, isTrue);
    expect(runner.supportsRestart, isTrue);
    expect(runner.supportsServiceProtocol, isFalse);

    final appStartedCompleter = Completer<void>();
    final connectionInfoCompleter = Completer<DebugConnectionInfo>();
    final Future<int> runFuture = runner.run(
      appStartedCompleter: appStartedCompleter,
      connectionInfoCompleter: connectionInfoCompleter,
    );
    await appStartedCompleter.future;
    final DebugConnectionInfo info = await connectionInfoCompleter.future;

    expect(info.httpUri, isNull);
    expect(info.wsUri, isNull);
    expect(fakeWebDevFS.wasMarkedReady, isTrue);

    await runner.exit();
    expect(await runFuture, 0);
    expect(fakeWebDevFS.wasDestroyed, isTrue);
  });

  // Regression test for https://github.com/flutter/flutter/issues/60613.
  test('calls appFailedToStart if initial compilation fails or startup throws', () async {
    for (final buildSystem in <BuildSystem>[
      TestBuildSystem.all(BuildResult(success: false)),
      TestBuildSystem.error(Exception('foo')),
    ]) {
      final (ColdRunner runner, _) = createWebColdRunner(
        debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
        buildSystem: buildSystem,
      );

      await expectLater(runner.run(), throwsToolExit());
      expect(await runner.waitForAppToFinish(), 1);
    }
  });

  test('restarts and reloads Chrome page with ignoreCache: true in release', () async {
    final chromeTab = FakeChromeTab('http://localhost:8080/index.html');
    final GoogleChromeDevice chromeDevice = createChromeDevice(
      chromeTab: chromeTab,
      fileSystem: fileSystem,
      logger: logger,
    );

    final (ColdRunner runner, _) = createWebColdRunner(
      device: chromeDevice,
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
    );
    final Future<int> runFuture = await startCold(runner);

    final OperationResult result = await runner.restart(fullRestart: true);

    expect(result.code, 0);
    expect(chromeTab.connection.commands, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Page.reload',
        'params': <String, Object>{'ignoreCache': true},
      },
    ]);
    expect(logger.statusText, contains('Restarted application in'));

    await runner.exit();
    expect(await runFuture, 0);
    expect(chromeTab.connection.wasClosed, isTrue);
    expect(fakeWebDevFS.wasDestroyed, isTrue);
  });

  test('fails cleanly on compilation errors during cold restart', () async {
    final (ColdRunner runner, _) = createWebColdRunner(
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      buildSystem: TestBuildSystem.list(<BuildResult>[
        BuildResult(success: true),
        BuildResult(success: false),
      ]),
    );
    final Future<int> runFuture = await startCold(runner);

    final OperationResult result = await runner.restart(fullRestart: true);
    expect(result.code, 1);
    expect(result.message, contains('Failed to recompile application.'));

    await runner.exit();
    expect(await runFuture, 0);
  });

  test('profile and Wasm builds disable service protocol while supporting restart', () {
    final (ColdRunner profileRunner, _) = createWebColdRunner(
      debuggingOptions: DebuggingOptions.enabled(BuildInfo.profile),
      stayResident: false,
    );
    expect(profileRunner.isRunningProfile, isTrue);
    expect(profileRunner.supportsServiceProtocol, isFalse);
    expect(profileRunner.canHotReload, isFalse);
    expect(profileRunner.supportsRestart, isTrue);

    for (final buildInfo in const <BuildInfo>[BuildInfo.debug, BuildInfo.profile]) {
      final (ColdRunner wasmRunner, _) = createWebColdRunner(
        debuggingOptions: DebuggingOptions.enabled(
          buildInfo,
          platformOptions: const <PlatformDebuggingOptions>[WebDebugConfig(useWasm: true)],
        ),
        stayResident: false,
      );
      expect(wasmRunner.isRunningDebug, isFalse);
      expect(wasmRunner.isRunningProfile, isFalse);
      expect(wasmRunner.supportsServiceProtocol, isFalse);
      expect(wasmRunner.supportsRestart, isTrue);
    }
  });

  // Regression test for https://github.com/flutter/flutter/issues/167887.
  test('debug Wasm restart reloads Chrome with ignoreCache: false', () async {
    final chromeTab = FakeChromeTab('http://localhost:8080/index.html');
    final GoogleChromeDevice chromeDevice = createChromeDevice(
      chromeTab: chromeTab,
      fileSystem: fileSystem,
      logger: logger,
    );

    final (ColdRunner runner, _) = createWebColdRunner(
      device: chromeDevice,
      debuggingOptions: DebuggingOptions.enabled(
        const BuildInfo(
          .debug,
          null,
          trackWidgetCreation: true,
          treeShakeIcons: false,
          packageConfigPath: '.dart_tool/package_config.json',
          extraFrontEndOptions: kDdcLibraryBundleFlags,
        ),
        platformOptions: const <PlatformDebuggingOptions>[WebDebugConfig(useWasm: true)],
      ),
    );
    final Future<int> runFuture = await startCold(runner);

    final OperationResult result = await runner.restart();
    expect(logger.statusText, contains('Restarted application in'));
    expect(result.code, 0);
    expect(chromeTab.connection.commands, <Map<String, Object?>>[
      <String, Object?>{
        'method': 'Page.reload',
        'params': <String, Object>{'ignoreCache': false},
      },
    ]);

    await runner.exit();
    expect(await runFuture, 0);
  });

  test('maps HttpException from ChromeTab.connect to ToolExit', () async {
    final chromeTab = FakeChromeTab(
      'http://localhost:8080/index.html',
      connectException: HttpException(
        'Connection closed before full header was received',
        uri: Uri.parse('http://localhost:50094/devtools/page/123'),
      ),
    );
    final GoogleChromeDevice chromeDevice = createChromeDevice(
      chromeTab: chromeTab,
      fileSystem: fileSystem,
      logger: logger,
    );

    final (ColdRunner runner, _) = createWebColdRunner(
      device: chromeDevice,
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
    );

    await expectLater(
      runner.run(),
      throwsToolExit(
        message: 'Failed to establish connection with the application instance in Chrome.',
      ),
    );
    expect(logger.errorText, contains('HttpException'));
  });

  test('logs hint and continues when project has no web directory', () async {
    fileSystem.directory('web').deleteSync(recursive: true);
    final (ColdRunner runner, _) = createWebColdRunner(
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      stayResident: false,
    );

    expect(await runner.run(), 0);
    expect(logger.statusText, contains('This application is not configured to build on the web.'));
    expect(logger.statusText, contains('To add web support to a project, run `flutter create .`.'));
  });

  test('throws ToolExit when port is outside valid TCP range', () async {
    for (final invalidPort in <int>[65536, -1]) {
      final (ColdRunner runner, _) = createWebColdRunner(
        debuggingOptions: DebuggingOptions.disabled(
          BuildInfo.release,
          platformOptions: <PlatformDebuggingOptions>[
            WebDebugConfig(devServerConfig: WebDevServerConfig(port: invalidPort)),
          ],
        ),
        stayResident: false,
      );
      await expectToolExitLater(runner.run(), matches('Invalid port: $invalidPort.*'));
    }
  });

  test('uses injected webConfig as the single source of truth over runner options', () async {
    WebCompilerConfig? capturedConfig;
    String? capturedDefine;
    final (ColdRunner runner, _) = createWebColdRunner(
      // Runner has default JS WebDebugConfig; WebFlutterDevice is given Wasm + webDefines.
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
      webConfig: const WebDebugConfig(
        useWasm: true,
        webDefines: <String, String>{'FROM_DEVICE': 'yes'},
      ),
      stayResident: false,
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        if (target is WebServiceWorker) {
          capturedConfig = target.compileConfigs.first;
        }
        capturedDefine = environment.defines['webDefine:FROM_DEVICE'];
      }),
    );

    expect(await runner.run(), 0);
    expect(capturedConfig, isA<WasmCompilerConfig>());
    expect(capturedDefine, 'yes');
  });

  test('dispose() closes WIP connection and is idempotent', () async {
    final chromeTab = FakeChromeTab('http://localhost:8080/index.html');
    final GoogleChromeDevice chromeDevice = createChromeDevice(
      chromeTab: chromeTab,
      fileSystem: fileSystem,
      logger: logger,
    );
    final (ColdRunner runner, WebFlutterDevice webDevice) = createWebColdRunner(
      device: chromeDevice,
      debuggingOptions: DebuggingOptions.disabled(BuildInfo.release),
    );
    final Future<int> runFuture = await startCold(runner);

    await webDevice.dispose();
    await webDevice.dispose();
    expect(chromeTab.connection.wasClosed, isTrue);

    await runner.exit();
    expect(await runFuture, 0);
  });

  test('passes web-defines across profile, debug wasm, and release restart rebuilds', () async {
    final cases = <(DebuggingOptions, bool)>[
      (
        DebuggingOptions.enabled(
          BuildInfo.profile,
          platformOptions: const <PlatformDebuggingOptions>[
            WebDebugConfig(webDefines: <String, String>{'VERSION': 'v1.2.3'}),
          ],
        ),
        false,
      ),
      (
        DebuggingOptions.enabled(
          BuildInfo.debug,
          platformOptions: const <PlatformDebuggingOptions>[
            WebDebugConfig(useWasm: true, webDefines: <String, String>{'VERSION': 'v1.2.3'}),
          ],
        ),
        false,
      ),
      (
        DebuggingOptions.disabled(
          BuildInfo.release,
          platformOptions: const <PlatformDebuggingOptions>[
            WebDebugConfig(webDefines: <String, String>{'VERSION': 'v1.2.3'}),
          ],
        ),
        true,
      ),
    ];

    for (final (DebuggingOptions options, bool performRestart) in cases) {
      var buildCount = 0;
      final (ColdRunner runner, _) = createWebColdRunner(
        debuggingOptions: options,
        stayResident: performRestart,
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          buildCount += 1;
          expect(environment.defines['webDefine:VERSION'], 'v1.2.3');
        }),
      );

      if (!performRestart) {
        expect(await runner.run(), 0);
        expect(buildCount, greaterThan(0));
      } else {
        final Future<int> runFuture = await startCold(runner);
        final OperationResult result = await runner.restart(fullRestart: true);
        expect(result.code, 0);
        expect(buildCount, 2);
        expect(logger.statusText, contains('Recompile complete. Page requires refresh.'));

        await runner.exit();
        expect(await runFuture, 0);
      }
    }
  });

  test('forwards WasmCompilerConfig defaults and JsCompilerConfig deprecatedJsInterop', () async {
    Future<WebCompilerConfig?> captureCompilerConfig(DebuggingOptions options) async {
      WebCompilerConfig? capturedConfig;
      final (ColdRunner runner, _) = createWebColdRunner(
        debuggingOptions: options,
        stayResident: false,
        buildSystem: TestBuildSystem.all(BuildResult(success: true), (
          Target target,
          Environment environment,
        ) {
          if (target is WebServiceWorker) {
            capturedConfig = target.compileConfigs.first;
          }
        }),
      );
      expect(await runner.run(), 0);
      return capturedConfig;
    }

    for (final buildInfo in const <BuildInfo>[BuildInfo.debug, BuildInfo.release]) {
      final WebCompilerConfig? config = await captureCompilerConfig(
        DebuggingOptions.disabled(
          buildInfo,
          platformOptions: const <PlatformDebuggingOptions>[WebDebugConfig(useWasm: true)],
        ),
      );
      expect(
        config,
        isA<WasmCompilerConfig>()
            .having((WasmCompilerConfig c) => c.optimizationLevel, 'optimizationLevel', isNull)
            .having((WasmCompilerConfig c) => c.stripWasm, 'stripWasm', isTrue),
      );
    }

    for (final deprecatedJsInterop in <bool?>[null, true, false]) {
      final WebCompilerConfig? config = await captureCompilerConfig(
        DebuggingOptions.disabled(
          BuildInfo(
            .release,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
            deprecatedJsInterop: deprecatedJsInterop,
          ),
        ),
      );
      expect(
        config,
        isA<JsCompilerConfig>().having(
          (JsCompilerConfig c) => c.deprecatedJsInterop,
          'deprecatedJsInterop',
          deprecatedJsInterop,
        ),
      );
    }
  });
}
