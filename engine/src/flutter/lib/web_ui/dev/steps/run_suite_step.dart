// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io' as io;

import 'package:path/path.dart' as pathlib;
// TODO(yjbanov): remove hacks when this is fixed:
//                https://github.com/dart-lang/test/issues/1521
import 'package:skia_gold_client/skia_gold_client.dart';
import 'package:test_api/backend.dart' as hack;
import 'package:test_core/src/executable.dart' as test;
import 'package:test_core/src/runner/hack_register_platform.dart' as hack;

import '../browser.dart';
import '../common.dart';
import '../environment.dart';
import '../exceptions.dart';
import '../felt_config.dart';
import '../pipeline.dart';
import '../test_platform.dart';
import '../utils.dart';

/// Runs a test suite.
///
/// Assumes the artifacts from previous steps are available, either from
/// running them prior to this step locally, or by having the build graph copy
/// them from another bot.
class RunSuiteStep implements PipelineStep {
  RunSuiteStep(
    this.suite, {
    required this.startPaused,
    required this.isVerbose,
    required this.doUpdateScreenshotGoldens,
    required this.requireSkiaGold,
    required this.overridePathToCanvasKit,
    required this.useDwarf,
    this.testFiles,
    this.isOffline = false,
    this.refreshGoldens = false,
    this.screenshotRecords,
  });

  /// The test suite to run.
  final TestSuite suite;

  /// Whether to start the test in paused mode.
  final bool startPaused;

  /// Whether to output verbose diagnostic logs.
  final bool isVerbose;

  /// Whether to update screenshots in golden directory instead of comparing.
  final bool doUpdateScreenshotGoldens;

  /// Require Skia Gold to be available and reachable.
  final bool requireSkiaGold;

  /// An optional override path to CanvasKit artifacts.
  final String? overridePathToCanvasKit;

  /// Whether to use DWARF stack traces.
  final bool useDwarf;

  /// Specific test files to run within the suite.
  final Set<FilePath>? testFiles;

  /// Whether to run tests offline using cached baselines.
  final bool isOffline;

  /// Whether to force refresh cached goldens from Skia Gold.
  final bool refreshGoldens;

  /// Where to write each screenshot with the parameters of its comparison
  /// instead of comparing it, for a later step to send to Skia Gold.
  final io.Directory? screenshotRecords;

  @override
  String get description => 'run_suite';

  @override
  bool get isSafeToInterrupt => true;

  @override
  Future<void> interrupt() async {}

  @override
  Future<void> run() async {
    _prepareTestResultsDirectory();
    final BrowserEnvironment browserEnvironment = getBrowserEnvironment(
      suite.runConfig.browser,
      useDwarf: useDwarf,
      browserFlags: suite.runConfig.browserFlags,
    );
    await browserEnvironment.prepare();

    final SkiaGoldClient? skiaClient = await _createSkiaClient();
    final String configurationFilePath = pathlib.join(
      environment.webUiRootDir.path,
      browserEnvironment.packageTestConfigurationYamlFile,
    );
    final String bundleBuildPath = getBundleBuildDirectory(suite.testBundle).path;
    final testArgs = <String>[
      ...<String>['-r', 'compact'],
      // Disable concurrency. Running with concurrency proved to be flaky.
      '--concurrency=1',
      if (startPaused) '--pause-after-load',
      '--platform=${browserEnvironment.packageTestRuntime.identifier}',
      '--precompiled=$bundleBuildPath',
      '--configuration=$configurationFilePath',
      if (AnsiColors.shouldEscape) '--color' else '--no-color',

      // TODO(jacksongardner): Set the default timeout to five minutes when
      // https://github.com/dart-lang/test/issues/2006 is fixed.
      '--',
      ..._collectTestPaths(),
    ];

    hack.registerPlatformPlugin(<hack.Runtime>[browserEnvironment.packageTestRuntime], () {
      return BrowserPlatform.start(
        suite,
        browserEnvironment: browserEnvironment,
        doUpdateScreenshotGoldens: doUpdateScreenshotGoldens,
        skiaClient: skiaClient,
        overridePathToCanvasKit: overridePathToCanvasKit,
        isVerbose: isVerbose,
        isOffline: isOffline,
        refreshGoldens: refreshGoldens,
        screenshotRecords: screenshotRecords,
      );
    });

    print('[${suite.name.ansiCyan}] Running...');

    // We want to run tests with the test set's directory as a working directory.
    final testSetDirectory = io.Directory(
      pathlib.join(environment.webUiTestDir.path, suite.testBundle.testSet.directory),
    );
    final dynamic originalCwd = io.Directory.current;
    io.Directory.current = testSetDirectory;
    try {
      await test.main(testArgs);
    } finally {
      io.Directory.current = originalCwd;
      await browserEnvironment.cleanup();
    }

    // Since we are just calling `main()` on the test executable, it will modify
    // the exit code. We use this as a signal that there were some tests that failed.
    if (io.exitCode != 0) {
      print('[${suite.name.ansiCyan}] ${'Some tests failed.'.ansiRed}');
      // Change the exit code back to 0 when we're done. Failures will be bubbled up
      // at the end of the pipeline and we'll exit abnormally if there were any
      // failures in the pipeline.
      io.exitCode = 0;
      throw ToolExit('Some unit tests failed in suite ${suite.name.ansiCyan}.');
    } else {
      print('[${suite.name.ansiCyan}] ${'All tests passed!'.ansiGreen}');
    }
  }

  io.Directory _prepareTestResultsDirectory() {
    final resultsDirectory = io.Directory(
      pathlib.join(environment.webUiTestResultsDirectory.path, suite.name),
    );
    if (resultsDirectory.existsSync()) {
      resultsDirectory.deleteSync(recursive: true);
    }
    resultsDirectory.createSync(recursive: true);
    return resultsDirectory;
  }

  List<String> _collectTestPaths() {
    final io.Directory bundleBuild = getBundleBuildDirectory(suite.testBundle);
    final resultsJsonFile = io.File(pathlib.join(bundleBuild.path, 'results.json'));
    if (!resultsJsonFile.existsSync()) {
      throw ToolExit(
        'Could not find built bundle ${suite.testBundle.name.ansiMagenta} for suite ${suite.name.ansiCyan}.',
      );
    }
    final String jsonString = resultsJsonFile.readAsStringSync();
    final jsonContents = const JsonDecoder().convert(jsonString) as Map<String, Object?>;
    final results = jsonContents['results']! as Map<String, Object?>;
    final testPaths = <String>[];
    results.forEach((Object? k, Object? v) {
      final result = v! as String;
      final testPath = k! as String;
      if (testFiles != null) {
        if (!testFiles!.contains(FilePath.fromTestSet(suite.testBundle.testSet, testPath))) {
          return;
        }
      }
      if (result == 'success') {
        testPaths.add(testPath);
      }
    });
    return testPaths;
  }

  Future<SkiaGoldClient?> _createSkiaClient() async {
    if (suite.testBundle.compileConfigs.length > 1) {
      // Multiple compile configs are only used for our fallback tests, which
      // do not collect goldens.
      print('Did not create SkiaGoldClient. Reason: Multiple compile configs.');
      return null;
    }
    if (suite.runConfig.browser == BrowserName.safari) {
      // Goldens from Safari produce too many diffs, disabled for now.
      // See https://github.com/flutter/flutter/issues/143591
      print('Did not create SkiaGoldClient. Reason: Safari browser.');
      return null;
    }

    final Renderer renderer = suite.testBundle.compileConfigs.first.renderer;
    final CanvasKitVariant? variant = suite.runConfig.variant;
    final io.Directory workDirectory = getSkiaGoldDirectoryForSuite(suite);
    if (workDirectory.existsSync()) {
      workDirectory.deleteSync(recursive: true);
    }
    final isWasm = suite.testBundle.compileConfigs.first.compiler == Compiler.dart2wasm;
    final bool singleThreaded =
        suite.runConfig.forceSingleThreadedSkwasm || !suite.runConfig.crossOriginIsolated;
    String rendererName = renderer.name;
    if (renderer == Renderer.skwasm) {
      if (suite.runConfig.enableWimp) {
        rendererName = singleThreaded ? 'wimp_st' : 'wimp';
      } else {
        rendererName = singleThreaded ? 'skwasm_st' : 'skwasm';
      }
    }
    final bool isWebParagraph = suite.runConfig.enableWebParagraph;

    final dimensions = <String, String>{
      // All Flutter Web Engine screenshot tryjobs run on Linux on CI (LUCI).
      // Hardcoding 'Platform': 'linux' ensures that local test runs on macOS
      // and Windows query and match the official Linux CI golden baselines
      // stored in Skia Gold.
      'Platform': 'linux',
      'Browser': suite.runConfig.browser.name,
      if (isWasm) 'Wasm': 'true',
      'Renderer': rendererName,
      'CanvasKitVariant': ?variant?.name,
      if (isWebParagraph) 'WebParagraph': 'true',
    };
    final skiaClient = SkiaGoldClient(
      workDirectory,
      dimensions: dimensions,
      // Each screenshot test has a 30-second timeout, and the first test also
      // runs `imgtest init` before `imgtest add`. A 5s x 3 budget keeps a
      // stalled goldctl call well under the test timeout.
      goldctlTimeoutPolicy: (timeout: const Duration(seconds: 5), maxAttempts: 3),
    );

    final (bool success, String? reason) = await _checkSkiaClient(skiaClient);
    if (success) {
      print('Created SkiaGoldClient. Dimensions: $dimensions');
      return skiaClient;
    }

    print('Did not create SkiaGoldClient. Reason: $reason.');
    if (requireSkiaGold) {
      throw ToolExit('Skia Gold is required but is unavailable.');
    }

    return null;
  }

  /// Checks whether the Skia Client is usable in this environment.
  Future<(bool, String?)> _checkSkiaClient(SkiaGoldClient skiaClient) async {
    // When offline, we don't attempt network connectivity to Skia Gold, but we still
    // return true so SkiaGoldClient is instantiated for local offline baseline comparisons.
    if (isOffline) {
      return (true, null);
    }
    // Now let's check whether Skia Gold is reachable or not.
    if (isLuci) {
      if (SkiaGoldClient.isAvailable()) {
        try {
          await skiaClient.auth();
          return (true, null);
        } catch (error) {
          print(error);
        }
      }
    } else {
      try {
        // Check if we can reach Gold.
        await skiaClient.getExpectationForTest('');
        return (true, null);
      } on io.OSError catch (error) {
        return (false, 'OSError occurred, could not reach Gold: $error');
      } on io.SocketException catch (error) {
        return (false, 'SocketException occurred, could not reach Gold: $error');
      } on io.IOException catch (error) {
        return (false, 'Network error occurred, could not reach Gold: $error');
      } on FormatException catch (error) {
        return (false, 'Format error occurred, could not parse Gold response: $error');
      }
    }

    return (false, 'Unknown');
  }
}
