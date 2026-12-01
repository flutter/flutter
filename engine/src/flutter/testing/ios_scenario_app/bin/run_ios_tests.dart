// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io' as io;

import 'package:args/args.dart';
import 'package:engine_repo_tools/engine_repo_tools.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as path;

void main(List<String> args) async {
  if (!io.Platform.isMacOS) {
    io.stderr.writeln('This script is only supported on macOS.');
    io.exitCode = 1;
    return;
  }

  // Search from this script's own location rather than the current directory,
  // so the script can be run from anywhere.
  final Engine? engine = Engine.tryFindWithin(path.dirname(path.fromUri(io.Platform.script)));
  if (engine == null) {
    io.stderr.writeln('Must be run from within the engine repository.');
    io.exitCode = 1;
    return;
  }

  // Parse the command-line arguments.
  final ArgResults results;
  try {
    results = _args.parse(args);
  } on FormatException catch (e) {
    io.stderr.writeln(e.message);
    io.stderr.writeln('Usage: run_ios_tests.dart [options] [ios_engine_variant]');
    io.stderr.writeln(_args.usage);
    io.exitCode = 1;
    return;
  }
  if (results.rest.length > 1 || results.flag('help')) {
    io.stderr.writeln('Usage: run_ios_tests.dart [options] [ios_engine_variant]');
    io.stderr.writeln(_args.usage);
    io.exitCode = 1;
    return;
  }

  // Collect cleanup tasks to run when the script terminates.
  final cleanup = <FutureOr<void> Function()>{};

  final String iosEngineVariant;
  if (results.rest case [final variant]) {
    iosEngineVariant = variant;
  } else if (ffi.Abi.current() == ffi.Abi.macosArm64) {
    iosEngineVariant = 'ios_debug_sim_unopt_arm64';
  } else {
    iosEngineVariant = 'ios_debug_sim_unopt';
  }

  // Null if the tests should create and dispose their own temporary directory.
  String? dumpXcresultOnFailurePath;
  if (results.option('dump-xcresult-on-failure') case final String path) {
    dumpXcresultOnFailurePath = path;
  }

  // Run the actual script.
  final completer = Completer<void>();
  unawaited(
    runZonedGuarded(
      () async {
        await _run(
          cleanup,
          engine,
          iosEngineVariant: iosEngineVariant,
          deviceName: results.option('device-name')!,
          deviceIdentifier: results.option('device-identifier')!,
          osRuntime: results.option('os-runtime')!,
          osVersion: results.option('os-version')!,
          dumpXcresultOnFailure: dumpXcresultOnFailurePath,
          enableEmbedderApi: results.flag('enable-embedder-api'),
        );
        completer.complete();
      },
      (e, s) {
        if (e is _ToolFailure) {
          io.stderr.writeln(e);
          io.exitCode = 1;
        } else {
          io.stderr.writeln('Uncaught exception: $e\n$s');
          io.exitCode = 255;
        }
        completer.complete();
      },
    ),
  );

  // We can't await the result of runZonedGuarded becauase async errors in futures never cross different errorZone boundaries.
  await completer.future;

  // Run cleanup tasks.
  for (final task in cleanup) {
    await task();
  }
}

void _deleteIfPresent(io.FileSystemEntity entity) {
  if (entity.existsSync()) {
    entity.deleteSync(recursive: true);
  }
}

/// Runs the script.
///
/// The [cleanup] set contains cleanup tasks to run when the script is either
/// completed normally or terminated early. For example, deleting a temporary
/// directory or killing a process.
///
/// Each named argument cooresponds to a flag or option in the `ArgParser`.
Future<void> _run(
  Set<FutureOr<void> Function()> cleanup,
  Engine engine, {
  required String iosEngineVariant,
  required String deviceName,
  required String deviceIdentifier,
  required String osRuntime,
  required String osVersion,
  required String? dumpXcresultOnFailure,
  required bool enableEmbedderApi,
}) async {
  // Terminate early on SIGINT.
  late final StreamSubscription<void> sigint;
  sigint = io.ProcessSignal.sigint.watch().listen((_) {
    throw _ToolFailure('Received SIGINT');
  });
  cleanup.add(sigint.cancel);

  _ensureSimulatorsRotateAutomaticallyForPlatformViewRotationTest();
  _deleteAnyExistingDevices(deviceName: deviceName);
  _createDevice(deviceName: deviceName, deviceIdentifier: deviceIdentifier, osRuntime: osRuntime);

  final (String scenarioPath, io.Directory resultBundle) = _buildResultBundlePath(
    engine: engine,
    iosEngineVariant: iosEngineVariant,
  );

  cleanup.add(() => _deleteIfPresent(resultBundle));

  final io.Process process;
  if (enableEmbedderApi) {
    final io.Directory derivedData = io.Directory.systemTemp.createTempSync(
      'ios_scenario_derived_data',
    );
    cleanup.add(() => _deleteIfPresent(derivedData));
    final String xctestrunPath = await _buildForTesting(
      cleanup,
      outScenariosPath: scenarioPath,
      derivedDataPath: derivedData.path,
      osVersion: osVersion,
      deviceName: deviceName,
      iosEngineVariant: iosEngineVariant,
    );
    _addEmbedderApiLaunchArgument(xctestrunPath);
    process = await _runTestsWithoutBuilding(
      resultBundlePath: resultBundle.path,
      xctestrunPath: xctestrunPath,
      osVersion: osVersion,
      deviceName: deviceName,
    );
  } else {
    process = await _runTests(
      outScenariosPath: scenarioPath,
      resultBundlePath: resultBundle.path,
      osVersion: osVersion,
      deviceName: deviceName,
      iosEngineVariant: iosEngineVariant,
    );
  }
  cleanup.add(process.kill);

  // Create a temporary directory, if needed.
  var storePath = dumpXcresultOnFailure;
  if (storePath == null) {
    final io.Directory dumpDir = io.Directory.systemTemp.createTempSync();
    storePath = dumpDir.path;
    cleanup.add(() => dumpDir.delete(recursive: true));
  }

  if (await process.exitCode != 0) {
    final String outputPath = _zipAndStoreFailedTestResults(
      iosEngineVariant: iosEngineVariant,
      resultBundle: resultBundle,
      storePath: storePath,
    );
    io.stderr.writeln('Failed test results are stored at $outputPath');
    throw _ToolFailure('test failed.');
  } else {
    io.stderr.writeln('test succcess.');
  }
  _deleteIfPresent(resultBundle);
}

/// Exception thrown when the tool should halt execution intentionally.
final class _ToolFailure implements Exception {
  _ToolFailure(this.message);

  final String message;

  @override
  String toString() => message;
}

final _args = ArgParser()
  ..addFlag('help', abbr: 'h', help: 'Prints usage information.', negatable: false)
  ..addFlag(
    'enable-embedder-api',
    help: 'Runs the tests with the iOS embedder API enabled.',
    negatable: false,
  )
  ..addOption(
    'device-name',
    help: 'The name of the iOS simulator device to use.',
    defaultsTo: 'iPhone SE (3rd generation)',
  )
  ..addOption(
    'device-identifier',
    help: 'The identifier of the iOS simulator device to use.',
    defaultsTo: 'com.apple.CoreSimulator.SimDeviceType.iPhone-SE-3rd-generation',
  )
  ..addOption(
    'os-runtime',
    help: 'The OS runtime of the iOS simulator device to use.',
    defaultsTo: 'com.apple.CoreSimulator.SimRuntime.iOS-27-2',
  )
  ..addOption(
    'os-version',
    help: 'The OS version of the iOS simulator device to use.',
    defaultsTo: '27.2',
  )
  ..addOption(
    'dump-xcresult-on-failure',
    help:
        'The path to dump the xcresult bundle to if the test fails.\n\n'
        'Defaults to the environment variable FLUTTER_TEST_OUTPUTS_DIR, '
        'otherwise to a randomly generated temporary directory.',
    defaultsTo: io.Platform.environment['FLUTTER_TEST_OUTPUTS_DIR'],
  );

void _ensureSimulatorsRotateAutomaticallyForPlatformViewRotationTest() {
  // Can also be set via Simulator Device > Rotate Device Automatically.
  final io.ProcessResult result = io.Process.runSync('defaults', const [
    'write',
    'com.apple.iphonesimulator',
    'RotateWindowWhenSignaledByGuest',
    '-int 1',
  ]);
  if (result.exitCode != 0) {
    throw Exception('Failed to enable automatic rotation for iOS simulator: ${result.stderr}');
  }
}

void _deleteAnyExistingDevices({required String deviceName}) {
  io.stderr.writeln('Deleting any existing simulator devices named $deviceName...');

  bool deleteSimulator() {
    final io.ProcessResult result = io.Process.runSync('xcrun', ['simctl', 'delete', deviceName]);
    if (result.exitCode == 0) {
      io.stderr.writeln('Deleted $deviceName');
      return true;
    } else {
      return false;
    }
  }

  while (deleteSimulator()) {}
}

void _createDevice({
  required String deviceName,
  required String deviceIdentifier,
  required String osRuntime,
}) {
  io.stderr.writeln('Creating $deviceName $deviceIdentifier $osRuntime...');
  final io.ProcessResult result = io.Process.runSync('xcrun', [
    'simctl',
    'create',
    deviceName,
    deviceIdentifier,
    osRuntime,
  ]);
  if (result.exitCode != 0) {
    throw Exception('Failed to create simulator device: ${result.stderr}');
  }
}

@useResult
(String scenarios, io.Directory resultBundle) _buildResultBundlePath({
  required Engine engine,
  required String iosEngineVariant,
}) {
  final String scenarioPath = path.normalize(
    path.join(engine.outDir.path, iosEngineVariant, 'ios_scenario_app', 'Scenarios'),
  );

  // Create a temporary directory to store the test results.
  final io.Directory result = io.Directory(scenarioPath).createTempSync('ios_scenario_xcresult');
  return (scenarioPath, result);
}

@useResult
Future<io.Process> _runTests({
  required String resultBundlePath,
  required String outScenariosPath,
  required String osVersion,
  required String deviceName,
  required String iosEngineVariant,
  List<String> xcodeBuildExtraArgs = const [],
}) async {
  return io.Process.start('xcodebuild', [
    '-project',
    path.join(outScenariosPath, 'Scenarios.xcodeproj'),
    '-sdk',
    'iphonesimulator',
    '-scheme',
    'Scenarios',
    '-resultBundlePath',
    path.join(resultBundlePath, 'ios_scenario.xcresult'),
    '-destination',
    'platform=iOS Simulator,OS=$osVersion,name=$deviceName',
    'clean',
    'test',
    'FLUTTER_ENGINE=$iosEngineVariant',
    ...xcodeBuildExtraArgs,
  ], mode: io.ProcessStartMode.inheritStdio);
}

/// Builds the tests and returns the path of the generated `.xctestrun` file.
Future<String> _buildForTesting(
  Set<FutureOr<void> Function()> cleanup, {
  required String outScenariosPath,
  required String derivedDataPath,
  required String osVersion,
  required String deviceName,
  required String iosEngineVariant,
}) async {
  final io.Process process = await io.Process.start('xcodebuild', [
    '-project',
    path.join(outScenariosPath, 'Scenarios.xcodeproj'),
    '-sdk',
    'iphonesimulator',
    '-scheme',
    'Scenarios',
    '-destination',
    'platform=iOS Simulator,OS=$osVersion,name=$deviceName',
    '-derivedDataPath',
    derivedDataPath,
    'clean',
    'build-for-testing',
    'FLUTTER_ENGINE=$iosEngineVariant',
  ], mode: io.ProcessStartMode.inheritStdio);
  cleanup.add(process.kill);
  if (await process.exitCode != 0) {
    throw _ToolFailure('build failed.');
  }

  final productsDir = io.Directory(path.join(derivedDataPath, 'Build', 'Products'));
  final List<String> xctestrunPaths = [
    for (final io.FileSystemEntity entity in productsDir.listSync())
      if (entity is io.File && entity.path.endsWith('.xctestrun')) entity.path,
  ];
  if (xctestrunPaths.length != 1) {
    throw _ToolFailure(
      'Expected one .xctestrun file in ${productsDir.path}, found: $xctestrunPaths',
    );
  }
  return xctestrunPaths.single;
}

/// Adds `--enable-embedder-api` to the launch arguments of the hosted unit test targets in an
/// `.xctestrun` file.
///
/// The UI tests launch the app themselves, and add the argument when `FLUTTER_IOS_EMBEDDER_API`
/// is set in the test runner's environment.
void _addEmbedderApiLaunchArgument(String xctestrunPath) {
  final io.ProcessResult toJson = io.Process.runSync('plutil', [
    '-convert',
    'json',
    '-o',
    '-',
    xctestrunPath,
  ]);
  if (toJson.exitCode != 0) {
    throw _ToolFailure('Failed to read $xctestrunPath: ${toJson.stderr}');
  }
  final xctestrun = json.decode(toJson.stdout as String) as Map<String, Object?>;
  final List<Map<String, Object?>> testTargets;
  if (xctestrun['TestConfigurations'] case final List<Object?> configurations) {
    // Format version 2.
    testTargets = [
      for (final Map<String, Object?> configuration in configurations.cast())
        ...(configuration['TestTargets']! as List<Object?>).cast(),
    ];
  } else {
    // Format version 1.
    testTargets = [
      for (final MapEntry<String, Object?> entry in xctestrun.entries)
        if (entry.key != '__xctestrun_metadata__') entry.value! as Map<String, Object?>,
    ];
  }
  for (final target in testTargets) {
    if (target['IsUITestBundle'] == true) {
      continue;
    }
    target['CommandLineArguments'] = [
      ...?target['CommandLineArguments'] as List<Object?>?,
      '--enable-embedder-api',
    ];
  }
  io.File(xctestrunPath).writeAsStringSync(json.encode(xctestrun));

  final io.ProcessResult toXml = io.Process.runSync('plutil', ['-convert', 'xml1', xctestrunPath]);
  if (toXml.exitCode != 0) {
    throw _ToolFailure('Failed to write $xctestrunPath: ${toXml.stderr}');
  }
}

/// Runs the tests from an `.xctestrun` file with the iOS embedder API enabled.
///
/// Xcode passes `TEST_RUNNER_`-prefixed environment variables to the test runner with the prefix
/// removed, which is how the UI tests see `FLUTTER_IOS_EMBEDDER_API`.
@useResult
Future<io.Process> _runTestsWithoutBuilding({
  required String resultBundlePath,
  required String xctestrunPath,
  required String osVersion,
  required String deviceName,
}) async {
  return io.Process.start(
    'xcodebuild',
    [
      '-resultBundlePath',
      path.join(resultBundlePath, 'ios_scenario.xcresult'),
      '-destination',
      'platform=iOS Simulator,OS=$osVersion,name=$deviceName',
      'test-without-building',
      '-xctestrun',
      xctestrunPath,
    ],
    environment: {'TEST_RUNNER_FLUTTER_IOS_EMBEDDER_API': '1'},
    mode: io.ProcessStartMode.inheritStdio,
  );
}

@useResult
String _zipAndStoreFailedTestResults({
  required String iosEngineVariant,
  required io.Directory resultBundle,
  required String storePath,
}) {
  final String outputPath = path.join(storePath, '${iosEngineVariant.replaceAll('/', '_')}.zip');
  final io.ProcessResult result = io.Process.runSync('zip', [
    '-q',
    '-r',
    outputPath,
    resultBundle.path,
  ]);
  if (result.exitCode != 0) {
    throw Exception(
      'Failed to zip the test results (exit code = ${result.exitCode}).\n\n'
      'Stderr: ${result.stderr}\n\n'
      'Stdout: ${result.stdout}',
    );
  }
  return outputPath;
}
