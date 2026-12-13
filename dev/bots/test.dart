// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Runs the tests for the flutter/flutter repository.
//
// By default, test output is filtered and only errors are shown. (If a
// particular test takes longer than _quietTimeout in utils.dart, the output is
// shown then also, in case something has hung.)
//
//  --verbose stops the output cleanup and just outputs everything verbatim.
//
// By default, errors are non-fatal; all tests are executed and the output
// ends with a summary of the errors that were detected.
//
// Exit code is 1 if there was an error.
//
//  --abort-on-error causes the script to exit immediately when hitting an error.
//
// By default, all tests are run. However, the tests support being split by
// shard and subshard. Inspect the code to see what shards and subshards are
// supported, or run with `--dry-run` to get a list of tests that _would_ have
// been executed.
//
// For local testing you can just set the SHARD and SUBSHARD environment
// variables. For example, to run all the framework tests you can just set
// SHARD=framework_tests. Some shards support named subshards, like
// SHARD=framework_tests SUBSHARD=widgets. Others support arbitrary numbered
// subsharding, like SHARD=build_tests SUBSHARD=1_2 (where 1_2 means "one of
// two" as in run the first half of the tests).
//
// So for example to run specifically the third subshard of the Web tests you
// would set SHARD=web_tests SUBSHARD=2 (it's zero-based).
//
// By default, where supported, tests within a shard are executed in a random
// order to (eventually) catch inter-test dependencies.
//
//  --test-randomize-ordering-seed=<n> sets the shuffle seed for reproducing runs.
//
// On a Linux or macOS host the framework_tests and tool shards run their
// tests under Bazel, on the prebuilt engine in bin/cache (see bazel.dart).
//
//  --no-bazel runs them through `flutter test` and `dart test` instead, as
//  Windows does; --bazel asks for Bazel whatever the host, as does a SHARD or
//  SUBSHARD name ending in _bazel (SUBSHARD=widgets_bazel).
//
//  On a Linux bot the Bazel build runs its actions on Flutter's RBE instance
//  (the kernel compiles, and the headless tests: the framework's and the
//  pure-Dart packages'; the tool's shards stay on the bot). --no-bazel-rbe
//  keeps the whole build on the machine, as does FLUTTER_BAZEL_RBE=0 in the
//  environment; --bazel-rbe asks for RBE on a Linux host that is no bot
//  (gcloud credentials for the instance needed). A Mac builds locally.
//
// All other arguments are treated as arguments to pass to the flutter tool when
// running tests.

import 'dart:convert';
import 'dart:core' as system show print;
import 'dart:core' hide print;
import 'dart:io' as system show exit;
import 'dart:io' hide exit;
import 'dart:math' as math;

import 'package:path/path.dart' as path;

import 'all_targets_cached.dart';
import 'bazel.dart';
import 'run_command.dart';
import 'suite_runners/run_add_to_app_life_cycle_tests.dart';
import 'suite_runners/run_analyze_tests.dart';
import 'suite_runners/run_android_engine_tests.dart';
import 'suite_runners/run_android_hardware_smoke_tests.dart';
import 'suite_runners/run_android_java17_integration_tool_tests.dart';
import 'suite_runners/run_android_preview_integration_tool_tests.dart';
import 'suite_runners/run_customer_testing_tests.dart';
import 'suite_runners/run_docs_tests.dart';
import 'suite_runners/run_flutter_packages_tests.dart';
import 'suite_runners/run_framework_coverage_tests.dart';
import 'suite_runners/run_framework_tests.dart';
import 'suite_runners/run_fuchsia_precache.dart';
import 'suite_runners/run_skp_generator_tests.dart';
import 'suite_runners/run_test_harness_tests.dart';
import 'suite_runners/run_verify_binaries_codesigned_tests.dart';
import 'suite_runners/run_web_tests.dart';
import 'utils.dart';

typedef ShardRunner = Future<void> Function();

/// Environment variables to override the local engine when running `pub test`,
/// if such flags are provided to `test.dart`.
final Map<String, String> localEngineEnv = <String, String>{};

/// When you call this, you can pass additional arguments to pass custom
/// arguments to flutter test. For example, you might want to call this
/// script with the parameter --local-engine=host_debug_unopt to
/// use your own build of the engine.
///
/// To run the tool_tests part, run it with SHARD=tool_tests
///
/// Examples:
/// SHARD=tool_tests bin/cache/dart-sdk/bin/dart dev/bots/test.dart
/// bin/cache/dart-sdk/bin/dart dev/bots/test.dart --local-engine=host_debug_unopt --local-engine-host=host_debug_unopt
Future<void> main(List<String> args) async {
  try {
    printProgress('STARTING ANALYSIS');
    var dryRunArgSet = false;
    for (final arg in args) {
      if (arg.startsWith('--local-engine=')) {
        localEngineEnv['FLUTTER_LOCAL_ENGINE'] = arg.substring('--local-engine='.length);
        flutterTestArgs.add(arg);
      } else if (arg.startsWith('--local-engine-host=')) {
        localEngineEnv['FLUTTER_LOCAL_ENGINE_HOST'] = arg.substring('--local-engine-host='.length);
        flutterTestArgs.add(arg);
      } else if (arg.startsWith('--local-engine-src-path=')) {
        localEngineEnv['FLUTTER_LOCAL_ENGINE_SRC_PATH'] = arg.substring(
          '--local-engine-src-path='.length,
        );
        flutterTestArgs.add(arg);
      } else if (arg.startsWith('--test-randomize-ordering-seed=')) {
        shuffleSeed = arg.substring('--test-randomize-ordering-seed='.length);
      } else if (arg.startsWith('--verbose')) {
        print = (Object? message) {
          system.print(message);
        };
      } else if (arg.startsWith('--abort-on-error')) {
        onError = () {
          system.exit(1);
        };
      } else if (arg == '--dry-run') {
        dryRunArgSet = true;
        printProgress('--dry-run enabled. Tests will not actually be executed.');
      } else if (arg == '--bazel') {
        enableBazel();
      } else if (arg == '--no-bazel') {
        disableBazel();
      } else if (arg == '--bazel-rbe') {
        enableBazelRbe();
      } else if (arg == '--no-bazel-rbe') {
        disableBazelRbe();
      } else {
        flutterTestArgs.add(arg);
      }
    }
    if (dryRunArgSet) {
      enableDryRun();
    }
    final webTestsSuite = WebTestsSuite(flutterTestArgs);
    await selectShard(<String, ShardRunner>{
      'add_to_app_life_cycle_tests': addToAppLifeCycleRunner,
      'build_tests': _runBuildTests,
      'framework_coverage': frameworkCoverageRunner,
      'framework_tests': frameworkTestsRunner,
      'tool_tests': _runToolTests,
      'tool_tests_commands': _runCommandsToolTests,
      'web_tool_tests': _runWebToolTests,
      'tool_integration_tests': _runIntegrationToolTests,
      'android_preview_tool_integration_tests': androidPreviewIntegrationToolTestsRunner,
      'android_java17_tool_integration_tests': androidJava17IntegrationToolTestsRunner,
      'tool_host_cross_arch_tests': _runToolHostCrossArchTests,
      // All the unit/widget tests run using `flutter test --platform=chrome`
      'web_canvaskit_tests': webTestsSuite.runWebCanvasKitUnitTests,
      // All the unit/widget tests run using `flutter test --platform=chrome --wasm`
      'web_skwasm_tests': webTestsSuite.runWebSkwasmUnitTests,
      // All web integration tests
      'web_long_running_tests': webTestsSuite.webLongRunningTestsRunner,
      'android_engine_vulkan_tests': () =>
          runAndroidEngineTests(impellerBackend: ImpellerBackend.vulkan),
      'android_engine_opengles_tests': () =>
          runAndroidEngineTests(impellerBackend: ImpellerBackend.opengles),
      'android_engine_hcpp_tests': runAndroidEngineHcppTests,
      'android_hardware_smoke_vulkan_tests': () =>
          runAndroidHardwareSmokeTests(backend: ImpellerBackend.vulkan),
      'android_hardware_smoke_opengles_tests': () =>
          runAndroidHardwareSmokeTests(backend: ImpellerBackend.opengles),
      'android_hardware_smoke_vulkan_instrumented_tests': () =>
          runAndroidHardwareSmokeTests(backend: ImpellerBackend.vulkan, runInstrumented: true),
      'android_hardware_smoke_opengles_instrumented_tests': () =>
          runAndroidHardwareSmokeTests(backend: ImpellerBackend.opengles, runInstrumented: true),
      'flutter_plugins': flutterPackagesRunner,
      'skp_generator': skpGeneratorTestsRunner,
      'customer_testing': customerTestingRunner,
      'customer_testing_devtools': customerTestingDevtoolsRunner,
      'customer_testing_flame': customerTestingFlameRunner,
      'analyze': analyzeRunner,
      'fuchsia_precache': fuchsiaPrecacheRunner,
      'snippets': _runSnippetsTests,
      'docs': docsRunner,
      'verify_binaries_codesigned': verifyCodesignedTestRunner,
      'verify_binaries_pre_codesigned': verifyPreCodesignedTestRunner,
      kTestHarnessShardName: testHarnessTestsRunner, // Used for testing this script; also run as part of SHARD=framework_tests, SUBSHARD=misc.
    });
  } catch (error, stackTrace) {
    foundError(<String>[
      'UNEXPECTED ERROR!',
      error.toString(),
      ...stackTrace.toString().split('\n'),
      'The test.dart script should be corrected to catch this error and call foundError().',
      '${yellow}Some tests are likely to have been skipped.$reset',
    ]);
    system.exit(255);
  }
  if (hasError) {
    reportErrorsAndExit('${bold}Test failed.$reset');
  }
  reportSuccessAndExit('${bold}Test successful.$reset');
}

final String _toolsPath = path.join(flutterRoot, 'packages', 'flutter_tools');

/// The tool's test suites under Bazel, by shard (packages/flutter_tools/BUILD.bazel).
const String _bazelGeneralShard = '//packages/flutter_tools:general_shard';
const List<String> _bazelCommandsShards = <String>[
  '//packages/flutter_tools:commands_shard_hermetic',
  '//packages/flutter_tools:commands_shard_permeable',
];
const List<String> _bazelIntegrationShards = <String>[
  '//packages/flutter_tools:integration_shard',
  '//packages/flutter_tools:desktop_shard',
];

/// The integration shard's files that build an app, a plugin or a module for
/// Android through the tool and Gradle, on a Linux host
/// (packages/flutter_tools/BUILD.bazel's android_shard, which says what of
/// Gradle's comes from the network while a test runs).
const String _bazelAndroidShard = '//packages/flutter_tools:android_shard';

/// `flutter test` in the three projects with build hooks that the tool's
/// integration shard ends with, each as the tool run in the project from the
/// tests' SDK facsimile, on a Linux host (packages/flutter_tools/BUILD.bazel's
/// project_shard).
const String _bazelProjectShard = '//packages/flutter_tools:project_shard';

/// The build tests' builds, each project's for a platform as the tool run
/// in the project from the tests' SDK facsimile, on a Linux host
/// (packages/flutter_tools/BUILD.bazel's build shard).
const String _bazelBuildShard = '//packages/flutter_tools:build_shard';

/// The build shard's test for the builds of the project at [projectPath],
/// a path under the repository's root, for [platform] (`apk`, `linux`, or
/// `web_<program>`): `build_<the path, slashes to underscores>_<platform>`.
String _bazelBuildTest(String projectPath, String platform) {
  return '//packages/flutter_tools:build_${path.split(projectPath).join('_')}_$platform';
}

/// The build shard's tests for the builds [_runExampleProjectBuildTests]
/// makes of [exampleDirectory] on a Linux host: an Android one where the
/// project has an android directory, a Linux one where it has a linux one.
List<String> _bazelExampleProjectBuildTests(Directory exampleDirectory) {
  final String projectPath = path.relative(exampleDirectory.path, from: flutterRoot);
  return <String>[
    if (Directory(path.join(exampleDirectory.path, 'android')).existsSync())
      _bazelBuildTest(projectPath, 'apk'),
    if (Directory(path.join(exampleDirectory.path, 'linux')).existsSync())
      _bazelBuildTest(projectPath, 'linux'),
  ];
}

/// The build shard's test for [runForbiddenFromReleaseTests].
const String _bazelForbiddenFromReleaseTest =
    '//packages/flutter_tools:build_forbidden_from_release';

/// The build shard's test for [_flutterBuildDart2js] of [target] in
/// [relativePathToApplication].
String _bazelDart2jsBuildTest(String relativePathToApplication, String target) {
  return _bazelBuildTest(relativePathToApplication, 'web_${path.basenameWithoutExtension(target)}');
}

const String _bazelWebShard = '//packages/flutter_tools:web_shard';

/// What the tool's tests read from the host besides the SDK facsimile
/// (BazelShard.passEnvironment): the Java and the Android SDK the project
/// validator checks (analyze_suggestions_integration_test's General Info).
const List<String> _bazelToolEnvironment = <String>[
  'JAVA_HOME',
  'ANDROID_HOME',
  'ANDROID_SDK_ROOT',
];

Future<void> _runGeneralToolTests() async {
  final subpackageTestPaths = <String>[
    for (final Directory dir in Directory(
      path.join(_toolsPath, 'packages'),
    ).listSync().whereType<Directory>())
      if (Directory(path.join(dir.path, 'test')).existsSync())
        path.join('packages', path.basename(dir.path), 'test'),
  ]..sort();

  Future<void> runTests(List<String> testPaths, {bool allowNoTests = false}) {
    return runDartTest(
      _toolsPath,
      testPaths: testPaths,
      allowNoTests: allowNoTests,
      enableFlutterToolAsserts: false,

      // Detect unit test time regressions (poor time delay handling, etc).
      // This overrides the 15 minute default for tools tests.
      // See the README.md and dart_test.yaml files in the flutter_tools package.
      perTestTimeout: const Duration(seconds: 2),
    );
  }

  if (useBazel) {
    final shard = BazelShard();
    shard.passEnvironment(_bazelToolEnvironment);
    shard.cover(
      <String>[_bazelGeneralShard],
      root: _toolsPath,
      files: testFilesUnder(_toolsPath, path.join('test', 'general.shard')),
      orElse: (List<String> testPaths) => runTests(testPaths, allowNoTests: true),
    );
    await shard.run();
    // The tool's subpackages (packages/flutter_tools/packages) have no Bazel
    // test suites: their tests run as they do without --bazel.
    if (subpackageTestPaths.isNotEmpty) {
      await runTests(subpackageTestPaths);
    }
    return;
  }
  await runTests(<String>[path.join('test', 'general.shard'), ...subpackageTestPaths]);
}

Future<void> _runCommandsToolTests() async {
  final List<String>? testPaths = _selectWeightedToolTests('commands');
  if (testPaths == null) {
    return;
  }

  Future<void> runTests(List<String> testPaths, {bool allowNoTests = false}) {
    return runDartTest(
      _toolsPath,
      forceSingleCore: true,
      testPaths: testPaths,
      allowNoTests: allowNoTests,
    );
  }

  if (useBazel) {
    // The permeable half runs the tool over the cache's facsimile: the
    // desktop's and the web's engine artifacts must be in bin/cache.
    await precacheForBazelToolTests();
    final shard = BazelShard();
    shard.passEnvironment(_bazelToolEnvironment);
    shard.cover(
      _bazelCommandsShards,
      root: _toolsPath,
      files: testPaths,
      whole: false,
      orElse: (List<String> testPaths) => runTests(testPaths, allowNoTests: true),
    );
    await shard.run();
    return;
  }
  await runTests(testPaths);
}

Future<void> _runWebToolTests() async {
  final List<String>? testPaths = _selectWeightedToolTests('web');
  if (testPaths == null) {
    return;
  }

  Future<void> runTests(List<String> testPaths, {bool allowNoTests = false}) {
    return runDartTest(
      _toolsPath,
      forceSingleCore: true,
      testPaths: testPaths,
      includeLocalEngineEnv: true,
      allowNoTests: allowNoTests,
    );
  }

  if (useBazel) {
    await precacheForBazelToolTests();
    final shard = BazelShard();
    shard.passEnvironment(_bazelToolEnvironment);
    shard.cover(
      <String>[_bazelWebShard],
      root: _toolsPath,
      files: testPaths,
      whole: false,
      orElse: (List<String> testPaths) => runTests(testPaths, allowNoTests: true),
    );
    await shard.run();
    return;
  }
  await runTests(testPaths);
}

// TODO(jmagman): https://github.com/flutter/flutter/issues/189302 remove when it gets to stable.
Future<void> _runToolHostCrossArchTests() async {}

Future<void> _runIntegrationToolTests() async {
  final List<String>? testPaths = _selectWeightedToolTests('integration');
  if (testPaths == null) {
    return;
  }

  Future<void> runTests(List<String> testPaths, {bool allowNoTests = false}) {
    return runDartTest(
      _toolsPath,
      forceSingleCore: true,
      testPaths: testPaths,
      collectMetrics: true,
      allowNoTests: allowNoTests,
    );
  }

  if (useBazel) {
    // The tests build through the tool from the cache's facsimile: the
    // desktop's and the web's engine artifacts must be in bin/cache, and
    // Android's where the files that build for Android run under Bazel.
    final bool android = Platform.isLinux;
    await precacheForBazelToolTests(android: android);
    final shard = BazelShard();
    shard.passEnvironment(_bazelToolEnvironment);
    if (android) {
      shard.shareGradleHome();
    }
    shard.cover(
      <String>[..._bazelIntegrationShards, if (android) _bazelAndroidShard],
      root: _toolsPath,
      files: testPaths,
      whole: false,
      orElse: (List<String> testPaths) => runTests(testPaths, allowNoTests: true),
    );
    // The three projects below, in the same Bazel run where they have
    // targets: on a Linux host, in the subshard that runs them.
    final bool projects =
        Platform.isLinux && (Platform.environment[kSubshardKey]?.startsWith('1_') ?? true);
    if (projects) {
      shard.addSuites(<String>[_bazelProjectShard]);
    }
    await shard.run();
    if (projects) {
      return;
    }
  } else {
    await runTests(testPaths);
  }

  // Unlike the files above, every subshard would run all three of these.
  // Run them in the first subshard only.
  final String? subshard = Platform.environment[kSubshardKey];
  if (subshard != null && !subshard.startsWith('1_')) {
    return;
  }
  await runFlutterTest(path.join(flutterRoot, 'dev', 'integration_tests', 'hook_user_defines'));
  await runFlutterTest(path.join(flutterRoot, 'dev', 'integration_tests', 'link_hook'));
  await runFlutterTest(
    path.join(flutterRoot, 'dev', 'integration_tests', 'data_asset_app'),
    environment: <String, String>{'FLUTTER_DART_DATA_ASSETS': 'true'},
  );
}

/// This subshard's share of `packages/flutter_tools/test/<shard>.shard`,
/// balanced by `dev/bots/tool_test_durations.json`. Null after reporting an
/// error if that file is unusable.
List<String>? _selectWeightedToolTests(String shard) {
  final List<String> allTests =
      Directory(path.join(_toolsPath, 'test', '$shard.shard'))
          .listSync(recursive: true)
          .whereType<File>()
          .map<String>((FileSystemEntity entry) => path.relative(entry.path, from: _toolsPath))
          .where((String testPath) => path.basename(testPath).endsWith('_test.dart'))
          .toList()
        ..sort();

  final Map<String, int>? durations = _loadToolTestDurations();
  if (durations == null) {
    return null;
  }
  // Unknown files get this shard's median.
  final known = <int>[
    for (final MapEntry(key: file, value: seconds) in durations.entries)
      if (file.startsWith('test/$shard.shard/')) seconds,
  ]..sort();
  final int defaultDuration = known.isEmpty ? 0 : known[known.length ~/ 2];
  int weight(String testPath) {
    return durations[path.posix.joinAll(path.split(testPath))] ?? defaultDuration;
  }

  return selectWeightedSubshard<String>(allTests, weight: weight);
}

/// Seconds per tool test file on this host, keyed by path relative to
/// `packages/flutter_tools` with forward slashes. Null after reporting an
/// error if the file is missing or invalid.
Map<String, int>? _loadToolTestDurations() {
  final file = File(path.join(flutterRoot, 'dev', 'bots', 'tool_test_durations.json'));
  void fail(String reason) {
    foundError(<String>['$red$reason$reset', 'Run: dart dev/bots/update_tool_test_durations.dart']);
  }

  if (!file.existsSync()) {
    fail('${file.path} is missing.');
    return null;
  }
  try {
    final hosts = json.decode(file.readAsStringSync()) as Map<String, Object?>;
    return Map<String, int>.from(hosts[Platform.operatingSystem]! as Map<String, Object?>);
  } on FormatException catch (e) {
    fail('${file.path} is not valid JSON: $e');
  } on TypeError catch (e) {
    fail('${file.path} is not {host: {file: seconds}} or lacks "${Platform.operatingSystem}": $e');
  }
  return null;
}

/// The widget preview scaffold's tests under Bazel
/// (dev/integration_tests/widget_preview_scaffold/test/BUILD.bazel).
const String _bazelWidgetPreviewScaffoldTests =
    '//dev/integration_tests/widget_preview_scaffold/test:tests';

Future<void> _runWidgetPreviewScaffoldToolTests() async {
  final String scaffold = path.join(
    flutterRoot,
    'dev',
    'integration_tests',
    'widget_preview_scaffold',
  );
  // On a Linux host, where the subshard's one builder is and the suite has
  // been run.
  if (useBazel && Platform.isLinux) {
    final shard = BazelShard();
    shard.cover(
      <String>[_bazelWidgetPreviewScaffoldTests],
      root: scaffold,
      files: testFilesUnder(scaffold),
      // A file the suite leaves out (its BUILD file says which, and why)
      // runs as without --bazel.
      orElse: (List<String> tests) => runFlutterTest(scaffold, tests: tests, allowNoTests: true),
    );
    await shard.run();
    return;
  }
  await runFlutterTest(scaffold);
}

Future<void> _runToolTests() async {
  await selectSubshard(<String, ShardRunner>{
    'general': _runGeneralToolTests,
    'widget_preview_scaffold': _runWidgetPreviewScaffoldToolTests,
  });
}

/// dev/snippets' tests under Bazel (dev/snippets/BUILD.bazel).
const String _bazelSnippetsTests = '//dev/snippets:tests';

Future<void> _runSnippetsTests() async {
  final String snippetsPath = path.join(flutterRoot, 'dev', 'snippets');
  final List<String> allTests = Directory(path.join(snippetsPath, 'test'))
      .listSync(recursive: true)
      .whereType<File>()
      .map<String>((FileSystemEntity entry) => path.relative(entry.path, from: _toolsPath))
      .where((String testPath) => path.basename(testPath).endsWith('_test.dart'))
      .toList();
  final List<String> testPaths = selectIndexOfTotalSubshard<String>(allTests);

  Future<void> runTests(List<String> testPaths, {bool allowNoTests = false}) {
    return runDartTest(
      snippetsPath,
      forceSingleCore: true,
      testPaths: testPaths,
      collectMetrics: true,
      allowNoTests: allowNoTests,
    );
  }

  if (useBazel) {
    final shard = BazelShard();
    shard.cover(
      <String>[_bazelSnippetsTests],
      // The paths above are relative to the tool's directory.
      root: _toolsPath,
      files: testPaths,
      whole: testPaths.length == allTests.length,
      orElse: (List<String> testPaths) => runTests(testPaths, allowNoTests: true),
    );
    await shard.run();
    return;
  }
  await runTests(testPaths);
}

Future<void> runForbiddenFromReleaseTests() async {
  // Build a release APK to get the snapshot json.
  final Directory tempDirectory = Directory.systemTemp.createTempSync('flutter_forbidden_imports.');
  final command = <String>[
    'build',
    'apk',
    '--target-platform',
    'android-arm64',
    '--release',
    '--analyze-size',
    '--code-size-directory',
    tempDirectory.path,
    '-v',
  ];

  await runCommand(
    flutter,
    command,
    workingDirectory: path.join(flutterRoot, 'examples', 'hello_world'),
  );

  // First, a smoke test.
  final smokeTestArgs = <String>[
    path.join(flutterRoot, 'dev', 'forbidden_from_release_tests', 'bin', 'main.dart'),
    '--snapshot',
    path.join(tempDirectory.path, 'snapshot.arm64-v8a.json'),
    '--package-config',
    path.join(flutterRoot, '.dart_tool', 'package_config.json'),
    '--forbidden-type',
    'package:flutter/src/widgets/framework.dart::Widget',
  ];
  await runCommand(
    dart,
    smokeTestArgs,
    workingDirectory: flutterRoot,
    expectedExit: ExpectedExit.nonZero,
  );

  // Actual test.
  final args = <String>[
    path.join(flutterRoot, 'dev', 'forbidden_from_release_tests', 'bin', 'main.dart'),
    '--snapshot',
    path.join(tempDirectory.path, 'snapshot.arm64-v8a.json'),
    '--package-config',
    path.join(flutterRoot, '.dart_tool', 'package_config.json'),
    '--forbidden-type',
    'package:flutter/src/widgets/widget_inspector.dart::WidgetInspectorService',
    '--forbidden-type',
    'package:flutter/src/widgets/framework.dart::DebugCreator',
    '--forbidden-type',
    'package:flutter/src/foundation/print.dart::debugPrint',
  ];
  await runCommand(dart, args, workingDirectory: flutterRoot);
}

/// Verifies that APK, and IPA (if on macOS), and native desktop builds the
/// examples apps without crashing. It does not actually launch the apps. That
/// happens later in the devicelab. This is just a smoke-test. In particular,
/// this will verify we can build when there are spaces in the path name for the
/// Flutter SDK and target app.
///
/// Also does some checking about types included in hello_world.
Future<void> _runBuildTests() async {
  final List<Directory> exampleDirectories =
      Directory(path.join(flutterRoot, 'examples'))
          .listSync()
          // API example builds will be tested in a separate shard.
          .where(
            (FileSystemEntity entity) => entity is Directory && path.basename(entity.path) != 'api',
          )
          .cast<Directory>()
          .toList()
        ..add(Directory(path.join(flutterRoot, 'packages', 'integration_test', 'example')))
        // Depends on the google_mobile_ads plugin, so its Android and iOS builds
        // exercise native plugin integration that would otherwise only be built
        // by post-submit devicelab benchmarks. See flutter/flutter#185538.
        ..add(Directory(path.join(flutterRoot, 'dev', 'benchmarks', 'platform_views_layout')))
        ..add(
          Directory(
            path.join(flutterRoot, 'dev', 'integration_tests', 'android_semantics_testing'),
          ),
        )
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'android_views')))
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'channels')))
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'data_asset_app')))
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'hybrid_android_views')))
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'flutter_gallery')))
        ..add(
          Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'ios_platform_view_tests')),
        )
        ..add(
          Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'ios_app_with_extensions')),
        )
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'platform_interaction')))
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'record_use_test_app')))
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'spell_check')))
        ..add(Directory(path.join(flutterRoot, 'dev', 'integration_tests', 'ui')));

  // The web compilation tests: the web integration app; a program that
  // should not fail to compile with dart:io; one that should be able to
  // compile with a call to BackgroundIsolateBinaryMessenger.ensureInitialized.
  final dart2jsBuilds = <(String, String)>[
    (path.join('dev', 'integration_tests', 'web'), path.join('lib', 'main.dart')),
    (
      path.join('dev', 'integration_tests', 'web_compile_tests'),
      path.join('lib', 'dart_io_import.dart'),
    ),
    (
      path.join('dev', 'integration_tests', 'web_compile_tests'),
      path.join('lib', 'background_isolate_binary_messenger.dart'),
    ),
  ];

  // The tests are randomly distributed into subshards so as to get a uniform
  // distribution of costs, but the seed is fixed so that issues are reproducible.
  // Each with the build shard's tests that stand for it under Bazel on a
  // Linux host.
  final tests = <(ShardRunner, List<String>)>[
    for (final Directory exampleDirectory in exampleDirectories)
      (
        () => _runExampleProjectBuildTests(exampleDirectory),
        _bazelExampleProjectBuildTests(exampleDirectory),
      ),
    for (final (String application, String target) in dart2jsBuilds)
      (
        () => _flutterBuildDart2js(application, target),
        <String>[_bazelDart2jsBuildTest(application, target)],
      ),
    (runForbiddenFromReleaseTests, const <String>[_bazelForbiddenFromReleaseTest]),
  ]..shuffle(math.Random(0));

  if (useBazel && Platform.isLinux) {
    // The builds run the tool from the cache's facsimile: the desktop's,
    // the web's and Android's engine artifacts must be in bin/cache.
    await precacheForBazelToolTests(android: true);
    final shard = BazelShard();
    shard.passEnvironment(_bazelToolEnvironment);
    shard.shareGradleHome();
    for (final (ShardRunner run, List<String> targets) in selectIndexOfTotalSubshard(tests)) {
      shard.coverStep(_bazelBuildShard, targets, orElse: run);
    }
    await shard.run();
    return;
  }
  await runShardRunnerIndexOfTotalSubshard(<ShardRunner>[
    for (final (ShardRunner run, _) in tests) run,
  ]);
}

Future<void> _runExampleProjectBuildTests(Directory exampleDirectory, [File? mainFile]) async {
  // Only verify caching with flutter gallery.
  final bool verifyCaching = exampleDirectory.path.contains('flutter_gallery');
  final String examplePath = path.relative(exampleDirectory.path, from: Directory.current.path);
  final additionalArgs = <String>[
    if (mainFile != null) path.relative(mainFile.path, from: exampleDirectory.absolute.path),
  ];
  if (Directory(path.join(examplePath, 'android')).existsSync()) {
    await _flutterBuildApk(
      examplePath,
      release: false,
      additionalArgs: additionalArgs,
      verifyCaching: verifyCaching,
    );
    await _flutterBuildApk(
      examplePath,
      release: true,
      additionalArgs: additionalArgs,
      verifyCaching: verifyCaching,
    );
  } else {
    print('Example project ${path.basename(examplePath)} has no android directory, skipping apk');
  }
  if (Platform.isMacOS) {
    if (Directory(path.join(examplePath, 'ios')).existsSync()) {
      await _flutterBuildIpa(
        examplePath,
        release: false,
        additionalArgs: additionalArgs,
        verifyCaching: verifyCaching,
      );
      await _flutterBuildIpa(
        examplePath,
        release: true,
        additionalArgs: additionalArgs,
        verifyCaching: verifyCaching,
      );
    } else {
      print('Example project ${path.basename(examplePath)} has no ios directory, skipping ipa');
    }
  }
  if (Platform.isLinux) {
    if (Directory(path.join(examplePath, 'linux')).existsSync()) {
      await _flutterBuildLinux(
        examplePath,
        release: false,
        additionalArgs: additionalArgs,
        verifyCaching: verifyCaching,
      );
      await _flutterBuildLinux(
        examplePath,
        release: true,
        additionalArgs: additionalArgs,
        verifyCaching: verifyCaching,
      );
    } else {
      print('Example project ${path.basename(examplePath)} has no linux directory, skipping Linux');
    }
  }
  if (Platform.isMacOS) {
    if (Directory(path.join(examplePath, 'macos')).existsSync()) {
      await _flutterBuildMacOS(
        examplePath,
        release: false,
        additionalArgs: additionalArgs,
        verifyCaching: verifyCaching,
      );
      await _flutterBuildMacOS(
        examplePath,
        release: true,
        additionalArgs: additionalArgs,
        verifyCaching: verifyCaching,
      );
    } else {
      print('Example project ${path.basename(examplePath)} has no macos directory, skipping macOS');
    }
  }
  if (Platform.isWindows) {
    if (Directory(path.join(examplePath, 'windows')).existsSync()) {
      await _flutterBuildWin32(
        examplePath,
        release: false,
        additionalArgs: additionalArgs,
        verifyCaching: verifyCaching,
      );
      await _flutterBuildWin32(
        examplePath,
        release: true,
        additionalArgs: additionalArgs,
        verifyCaching: verifyCaching,
      );
    } else {
      print(
        'Example project ${path.basename(examplePath)} has no windows directory, skipping Win32',
      );
    }
  }
}

Future<void> _flutterBuildApk(
  String relativePathToApplication, {
  required bool release,
  bool verifyCaching = false,
  List<String> additionalArgs = const <String>[],
}) async {
  printProgress(
    '${green}Testing APK ${release ? 'release' : 'debug'} build$reset for $cyan$relativePathToApplication$reset...',
  );
  await _flutterBuild(
    relativePathToApplication,
    'APK',
    'apk',
    release: release,
    verifyCaching: verifyCaching,
    additionalArgs: additionalArgs,
  );
}

Future<void> _flutterBuildIpa(
  String relativePathToApplication, {
  required bool release,
  List<String> additionalArgs = const <String>[],
  bool verifyCaching = false,
}) async {
  assert(Platform.isMacOS);
  printProgress(
    '${green}Testing IPA ${release ? 'release' : 'debug'} build$reset for $cyan$relativePathToApplication$reset...',
  );
  await _flutterBuild(
    relativePathToApplication,
    'IPA',
    'ios',
    release: release,
    verifyCaching: verifyCaching,
    additionalArgs: <String>[...additionalArgs, '--no-codesign'],
  );
}

Future<void> _flutterBuildLinux(
  String relativePathToApplication, {
  required bool release,
  bool verifyCaching = false,
  List<String> additionalArgs = const <String>[],
}) async {
  assert(Platform.isLinux);
  await runCommand(flutter, <String>['config', '--enable-linux-desktop']);
  printProgress(
    '${green}Testing Linux ${release ? 'release' : 'debug'} build$reset for $cyan$relativePathToApplication$reset...',
  );
  await _flutterBuild(
    relativePathToApplication,
    'Linux',
    'linux',
    release: release,
    verifyCaching: verifyCaching,
    additionalArgs: additionalArgs,
  );
}

Future<void> _flutterBuildMacOS(
  String relativePathToApplication, {
  required bool release,
  bool verifyCaching = false,
  List<String> additionalArgs = const <String>[],
}) async {
  assert(Platform.isMacOS);
  await runCommand(flutter, <String>['config', '--enable-macos-desktop']);
  printProgress(
    '${green}Testing macOS ${release ? 'release' : 'debug'} build$reset for $cyan$relativePathToApplication$reset...',
  );
  await _flutterBuild(
    relativePathToApplication,
    'macOS',
    'macos',
    release: release,
    verifyCaching: verifyCaching,
    additionalArgs: additionalArgs,
  );
}

Future<void> _flutterBuildWin32(
  String relativePathToApplication, {
  required bool release,
  bool verifyCaching = false,
  List<String> additionalArgs = const <String>[],
}) async {
  assert(Platform.isWindows);
  printProgress(
    '${green}Testing ${release ? 'release' : 'debug'} Windows build$reset for $cyan$relativePathToApplication$reset...',
  );
  await _flutterBuild(
    relativePathToApplication,
    'Windows',
    'windows',
    release: release,
    verifyCaching: verifyCaching,
    additionalArgs: additionalArgs,
  );
}

Future<void> _flutterBuild(
  String relativePathToApplication,
  String platformLabel,
  String platformBuildName, {
  required bool release,
  bool verifyCaching = false,
  List<String> additionalArgs = const <String>[],
}) async {
  await runCommand(flutter, <String>[
    'build',
    platformBuildName,
    if (verifyCaching) '--performance-measurement-file=perf.json',
    ...additionalArgs,
    if (release) '--release' else '--debug',
    '-v',
  ], workingDirectory: path.join(flutterRoot, relativePathToApplication));

  if (verifyCaching) {
    printProgress(
      '${green}Testing $platformLabel cache$reset for $cyan$relativePathToApplication$reset...',
    );
    await runCommand(flutter, <String>[
      'build',
      platformBuildName,
      '--performance-measurement-file=perf.json',
      ...additionalArgs,
      if (release) '--release' else '--debug',
      '-v',
    ], workingDirectory: path.join(flutterRoot, relativePathToApplication));
    final file = File(path.join(flutterRoot, relativePathToApplication, 'perf.json'));
    if (!_allTargetsCached(file)) {
      foundError(<String>[
        '${red}Not all build targets cached after second run.$reset',
        'The target performance data was: ${file.readAsStringSync().replaceAll('},', '},\n')}',
      ]);
    }
  }
}

bool _allTargetsCached(File performanceFile) {
  if (dryRun) {
    return true;
  }
  return allTargetsCached(performanceFile);
}

Future<void> _flutterBuildDart2js(String relativePathToApplication, String target) async {
  printProgress('${green}Testing Dart2JS build$reset for $cyan$relativePathToApplication$reset...');
  await runCommand(
    flutter,
    <String>['build', 'web', '-v', '--target=$target'],
    workingDirectory: path.join(flutterRoot, relativePathToApplication),
    environment: <String, String>{'FLUTTER_WEB': 'true'},
  );
}
