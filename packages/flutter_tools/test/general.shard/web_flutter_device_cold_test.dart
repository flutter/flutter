// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/targets/web.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/isolated/web_flutter_device.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_cold.dart';
import 'package:flutter_tools/src/web/compiler_config.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../src/common.dart';
import '../src/fakes.dart' show TestFeatureFlags;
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
    BuildSystem? buildSystem,
    DebuggingOptions? debuggingOptions,
    Device? device,
    bool stayResident = true,
    WebDebugConfig? webConfig,
  }) {
    final DebuggingOptions options =
        debuggingOptions ?? DebuggingOptions.disabled(BuildInfo.release);
    final WebDeviceHarness harness = createWebDeviceHarness(
      buildInfo: options.buildInfo,
      devFS: fakeWebDevFS,
      device: device ?? fakeWebDevice,
      fileSystem: fileSystem,
      logger: logger,
      webConfig: webConfig ?? options.webConfig,
    );
    final runner = ColdRunner(
      <FlutterDevice>[harness.webDevice],
      analytics: const NoOpAnalytics(),
      applicationPackageFactory: harness.packageFactory,
      assetBundleFactory: harness.assetBundleFactory,
      buildSystem: buildSystem ?? TestBuildSystem.all(BuildResult(success: true)),
      buildTargets: const BuildTargetsImpl(),
      debuggingOptions: options,
      featureFlags: TestFeatureFlags(),
      stayResident: stayResident,
      target: fileSystem.path.join('lib', 'main.dart'),
      toolContext: harness.toolContext,
      xcode: null,
    );
    return (runner, harness.webDevice);
  }

  (ColdRunner, WebFlutterDevice) createChromeColdRunner(
    FakeChromeTab chromeTab, {
    DebuggingOptions? debuggingOptions,
  }) => createWebColdRunner(
    debuggingOptions: debuggingOptions,
    device: createChromeDevice(chromeTab: chromeTab, fileSystem: fileSystem, logger: logger),
  );

  Future<Future<int>> startCold(ColdRunner runner) async {
    final appStarted = Completer<void>();
    final Future<int> runFuture = runner.run(appStartedCompleter: appStarted);
    await appStarted.future;
    return runFuture;
  }

  Future<(WebCompilerConfig?, Map<String, String>)> captureColdBuild({
    DebuggingOptions? debuggingOptions,
    WebDebugConfig? webConfig,
  }) async {
    WebCompilerConfig? capturedConfig;
    var capturedDefines = <String, String>{};
    final (ColdRunner runner, _) = createWebColdRunner(
      debuggingOptions: debuggingOptions,
      stayResident: false,
      webConfig: webConfig,
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        if (target is WebServiceWorker) {
          capturedConfig = target.compileConfigs.first;
        }
        capturedDefines = environment.defines;
      }),
    );
    expect(await runner.run(), 0);
    return (capturedConfig, capturedDefines);
  }

  test('runs and completes connectionInfoCompleter without vmservice', () async {
    final (ColdRunner runner, _) = createWebColdRunner();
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
      final (ColdRunner runner, _) = createWebColdRunner(buildSystem: buildSystem);
      await expectLater(runner.run(), throwsToolExit());
      expect(await runner.waitForAppToFinish(), 1);
    }
  });

  // Regression test for https://github.com/flutter/flutter/issues/167887.
  test('restarts Chrome with expected ignoreCache for release and debug Wasm', () async {
    final cases = <(DebuggingOptions, bool)>[
      (DebuggingOptions.disabled(BuildInfo.release), true),
      (
        DebuggingOptions.enabled(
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
        false,
      ),
    ];
    for (final (DebuggingOptions options, bool expectedIgnoreCache) in cases) {
      logger.clear();
      fakeWebDevFS = FakeWebDevFS()..baseUri = Uri.parse('http://localhost:8080/');
      final chromeTab = FakeChromeTab('http://localhost:8080/index.html');
      final (ColdRunner runner, _) = createChromeColdRunner(chromeTab, debuggingOptions: options);
      final Future<int> runFuture = await startCold(runner);
      expect((await runner.restart(fullRestart: true)).code, 0);
      expect(chromeTab.connection.commands, <Map<String, Object?>>[
        <String, Object?>{
          'method': 'Page.reload',
          'params': <String, Object>{'ignoreCache': expectedIgnoreCache},
        },
      ]);
      expect(logger.statusText, contains('Restarted application in'));
      await runner.exit();
      expect(await runFuture, 0);
    }
  });

  test('fails cleanly on compilation errors during cold restart', () async {
    final (ColdRunner runner, _) = createWebColdRunner(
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

  test('maps HttpException from ChromeTab.connect to ToolExit', () async {
    final chromeTab = FakeChromeTab(
      'http://localhost:8080/index.html',
      connectException: HttpException(
        'Connection closed before full header was received',
        uri: Uri.parse('http://localhost:50094/devtools/page/123'),
      ),
    );
    final (ColdRunner runner, _) = createChromeColdRunner(chromeTab);
    await expectLater(
      runner.run(),
      throwsToolExit(
        message: 'Failed to establish connection with the application instance in Chrome.',
      ),
    );
    expect(logger.errorText, contains('HttpException'));
  });

  test('dispose() closes WIP connection and is idempotent', () async {
    final chromeTab = FakeChromeTab('http://localhost:8080/index.html');
    final (ColdRunner runner, WebFlutterDevice webDevice) = createChromeColdRunner(chromeTab);
    final Future<int> runFuture = await startCold(runner);
    await webDevice.dispose();
    await webDevice.dispose();
    expect(chromeTab.connection.wasClosed, isTrue);
    await runner.exit();
    expect(await runFuture, 0);
  });

  test('rebuilds with web-defines and prints refresh hint without WIP on restart', () async {
    var buildCount = 0;
    final (ColdRunner runner, _) = createWebColdRunner(
      debuggingOptions: DebuggingOptions.disabled(
        BuildInfo.release,
        platformOptions: const <PlatformDebuggingOptions>[
          WebDebugConfig(webDefines: <String, String>{'VERSION': 'v1.2.3'}),
        ],
      ),
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        buildCount += 1;
        expect(environment.defines['webDefine:VERSION'], 'v1.2.3');
      }),
    );
    final Future<int> runFuture = await startCold(runner);
    expect((await runner.restart(fullRestart: true)).code, 0);
    expect(buildCount, 2);
    expect(logger.statusText, contains('Recompile complete. Page requires refresh.'));
    await runner.exit();
    expect(await runFuture, 0);
  });

  test(
    'forwards injected webConfig, web-defines, Wasm defaults, and deprecatedJsInterop',
    () async {
      final (
        WebCompilerConfig? overrideCfg,
        Map<String, String> overrideDefs,
      ) = await captureColdBuild(
        webConfig: const WebDebugConfig(
          useWasm: true,
          webDefines: <String, String>{'FROM_DEVICE': 'yes'},
        ),
      );
      expect(overrideCfg, isA<WasmCompilerConfig>());
      expect(overrideDefs['webDefine:FROM_DEVICE'], 'yes');

      for (final (BuildInfo info, bool useWasm) in const <(BuildInfo, bool)>[
        (BuildInfo.profile, false),
        (BuildInfo.debug, true),
        (BuildInfo.release, true),
      ]) {
        final (WebCompilerConfig? config, Map<String, String> defines) = await captureColdBuild(
          debuggingOptions: DebuggingOptions.enabled(
            info,
            platformOptions: <PlatformDebuggingOptions>[
              WebDebugConfig(useWasm: useWasm, webDefines: const <String, String>{'V': '1'}),
            ],
          ),
        );
        expect(defines['webDefine:V'], '1');
        if (useWasm) {
          final wasm = config! as WasmCompilerConfig;
          expect(wasm.optimizationLevel, isNull);
          expect(wasm.stripWasm, isTrue);
        }
      }

      for (final deprecatedJsInterop in <bool?>[null, true, false]) {
        final (WebCompilerConfig? config, _) = await captureColdBuild(
          debuggingOptions: DebuggingOptions.disabled(
            BuildInfo(
              .release,
              null,
              treeShakeIcons: false,
              packageConfigPath: '.dart_tool/package_config.json',
              deprecatedJsInterop: deprecatedJsInterop,
            ),
          ),
        );
        expect((config! as JsCompilerConfig).deprecatedJsInterop, deprecatedJsInterop);
      }
    },
  );
}
