// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io;

import 'package:bazel_tools/bazel_tools.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// build_defs/web/unused_inputs.sh says which inputs of a web engine test's
/// compile the compiler did not read, for Bazel's unused-inputs list: every
/// file of lib/web_ui/test is an input of every compile, and an edit should
/// recompile only what reads the file. The compilers name what they read by
/// the paths of where the action ran. These tests run the script itself on
/// what dart2js and dart2wasm write, from each of those places: a list made
/// against one place alone once called every input unused on a remote
/// worker, and an edit to a test then recompiled nothing.
void main() {
  final String repoRoot = findRepositoryRoot()!;
  final String script = p.join(repoRoot, 'build_defs', 'web', 'unused_inputs.sh');
  const entry = 'engine/src/flutter/lib/web_ui/test/ui/a_golden_test.dart';
  const helper = 'engine/src/flutter/lib/web_ui/test/ui/utils.dart';
  const common = 'engine/src/flutter/lib/web_ui/test/common/test_initialization.dart';
  const otherTest = 'engine/src/flutter/lib/web_ui/test/ui/another_test.dart';
  const fixture = 'engine/src/flutter/lib/web_ui/test/ui/a fixture.png';
  // The same file name in another directory: not what the compile read.
  const namesake = 'engine/src/flutter/lib/web_ui/test/engine/utils.dart';
  const candidates = <String>[entry, helper, common, otherTest, fixture, namesake];

  // Where a compile runs: Bazel's execroot, a sandbox's, a remote worker's.
  const places = <String, String>{
    'the execroot': '/home/someone/.cache/bazel/_bazel_someone/0123abcd/execroot/_main',
    'a sandbox': '/home/someone/.cache/bazel/_bazel_someone/0123abcd/sandbox/linux-sandbox/42/execroot/_main',
    "a remote worker's directory": '/b/f/w',
  };

  late io.Directory temp;

  setUp(() {
    temp = io.Directory.systemTemp.createTempSync('unused_inputs_test');
    io.File(p.join(temp.path, 'candidates')).writeAsStringSync('${candidates.join('\n')}\n');
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  // The candidates the script calls unused, given the [deps] files' contents.
  List<String> unused(List<String> deps) {
    final files = <String>[];
    for (var i = 0; i < deps.length; i++) {
      final file = io.File(p.join(temp.path, 'deps$i'))..writeAsStringSync(deps[i]);
      files.add(file.path);
    }
    final String out = p.join(temp.path, 'unused');
    final io.ProcessResult result = io.Process.runSync(
      'bash',
      <String>[script, p.join(temp.path, 'candidates'), out, ...files],
      environment: <String, String>{'PATH': io.Platform.environment['PATH'] ?? '/usr/bin:/bin'},
      includeParentEnvironment: false,
    );
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(result.stderr, isEmpty);
    return io.File(out).readAsLinesSync();
  }

  // dart2js's .deps: a URL a line, the package configuration and the SDK's
  // libraries among the files of the package.
  String dart2jsDeps(String place) =>
      'file://$place/bazel-out/k8-fastbuild/bin/engine/src/flutter/lib/web_ui/test_package_config.json\n'
      'file://$place/engine/src/flutter/lib/web_ui/lib/canvas.dart\n'
      'file://$place/$common\n'
      'file://$place/$entry\n'
      'file://$place/$helper\n'
      'org-dartlang-sdk:///lib/core/core.dart\n';

  // dart2wasm's depfile: make's syntax, one line, absolute paths.
  String dart2wasmDeps(String place) =>
      '$place/bazel-out/k8-fastbuild/bin/out/a_golden_test.dart.browser_test.dart.wasm: '
      '$place/$entry '
      '$place/external/+synced_deps+dart_sdk_linux_x64/lib/_internal/wasm/common/boxed_bool.dart '
      '$place/$helper '
      '$place/$common\n';

  for (final MapEntry<String, String> place in places.entries) {
    test('what dart2js read from ${place.key} is not unused', () {
      expect(unused(<String>[dart2jsDeps(place.value)]), <String>[namesake, fixture, otherTest]);
    });

    test('what dart2wasm read from ${place.key} is not unused', () {
      expect(unused(<String>[dart2wasmDeps(place.value)]), <String>[namesake, fixture, otherTest]);
    });
  }

  test('what either of two compiles read is not unused', () {
    // The fallbacks bundle compiles a file twice, and each compile reads its own.
    const first = 'file:///b/f/w/$entry\nfile:///b/f/w/$helper\n';
    const second = '/b/f/w/out.wasm: /b/f/w/$entry /b/f/w/$otherTest\n';
    expect(unused(<String>[first, second]), <String>[common, namesake, fixture]);
  });

  test('a compile that names none of them leaves them all unused, sorted', () {
    expect(unused(<String>['org-dartlang-sdk:///lib/core/core.dart\n']), <String>[
      common,
      namesake,
      fixture,
      entry,
      otherTest,
      helper,
    ]);
  });

  test('a path that only ends like a candidate in its last names is not the candidate', () {
    // Another checkout's file of the same name and directory names, short of
    // the whole path from the execroot.
    expect(unused(<String>['file:///elsewhere/lib/web_ui/test/ui/utils.dart\n']), contains(helper));
  });
}
