// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:path/path.dart' as path;

import '../bazel.dart';
import '../utils.dart';

/// The directory's tests under Bazel (packages/flutter_tools/BUILD.bazel).
const String _bazelShard = '//packages/flutter_tools:android_java17_shard';

/// To run this test locally:
///
/// 1. Connect an Android device or emulator.
/// 2. Run `dart pub get` in dev/bots
/// 3. Set flutter to use Java 17
///    flutter config --jdk-dir=<Path to java 17>
///    On a Mac you can run `/usr/libexec/java_home -V1 to find the installed
///    versions of java. Remember to clear this value after testing.
///    `flutter config --jdk-dir=`
/// 4. Run the following command from the root of the Flutter repository:
///
/// ```sh
/// SHARD=android_java17_tool_integration_tests bin/cache/dart-sdk/bin/dart dev/bots/test.dart
/// ```
Future<void> androidJava17IntegrationToolTestsRunner() async {
  final String toolsPath = path.join(flutterRoot, 'packages', 'flutter_tools');

  final List<String> allTests =
      Directory(path.join(toolsPath, 'test', 'android_java17_integration.shard'))
          .listSync(recursive: true)
          .whereType<File>()
          .map<String>((FileSystemEntity entry) => path.relative(entry.path, from: toolsPath))
          .where((String testPath) => path.basename(testPath).endsWith('_test.dart'))
          .toList();

  final List<String> testPaths = selectIndexOfTotalSubshard<String>(allTests);

  Future<void> runTests(List<String> testPaths, {bool allowNoTests = false}) {
    return runDartTest(
      toolsPath,
      forceSingleCore: true,
      testPaths: testPaths,
      collectMetrics: true,
      allowNoTests: allowNoTests,
    );
  }

  // On a Linux host, where the tool's files that build for Android have
  // Bazel targets.
  if (useBazel && Platform.isLinux) {
    // The tests build through the tool from the cache's facsimile.
    await precacheForBazelToolTests(android: true);
    final shard = BazelShard();
    // The JDK and the Android SDK are this machine's -- the builder's
    // dependencies, which are what the shard is about: the tests' build
    // tools take them from the environment.
    shard.passEnvironment(bazelToolEnvironment);
    shard.cover(
      <String>[_bazelShard],
      root: toolsPath,
      files: testPaths,
      whole: testPaths.length == allTests.length,
      orElse: (List<String> testPaths) => runTests(testPaths, allowNoTests: true),
    );
    await shard.run();
    return;
  }
  await runTests(testPaths);
}
