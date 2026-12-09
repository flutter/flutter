// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io;

import 'package:bazel_tools/bazel_tools.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// build_defs/web/felt_test_run.sh starts felt, for one of lib/web_ui's
/// tests under Bazel, from a tree it makes of the test's runfiles: felt's
/// server serves a file only when the file really lies in the directory
/// served, and the runfiles are links. These tests run the script itself on
/// a made-up runfiles tree, with a stand-in for the Dart VM that says where
/// it was started and with what, and then look at the tree it was started
/// in: what the server would serve from it, what is a link to where, and
/// what is the tree's own.
void main() {
  final String repoRoot = findRepositoryRoot()!;
  final String script = p.join(repoRoot, 'build_defs', 'web', 'felt_test_run.sh');
  const package = 'engine/src/flutter/lib/web_ui';
  const webTests = 'engine/src/out/web_tests';
  const bundle = 'dart2js-canvaskit-ui';
  const compiled = 'sub/a_test.dart.browser_test.dart.js';
  const font = 'assets/fonts/Roboto-VariableFont_wdth,wght.ttf';

  late io.Directory temp;
  late String root;
  late String dart;
  late String runfiles;
  late String felt;

  void file(String path, [String content = '']) {
    io.File(path)
      ..createSync(recursive: true)
      ..writeAsStringSync(content);
  }

  void link(String path, String target) {
    io.Link(path).createSync(target, recursive: true);
  }

  // The runfiles' bundle and artifacts, each as Bazel lays a directory of
  // the build: by one link to the directory (the runfiles tree itself), or
  // as a directory of links to its files (the same tree in the sandbox).
  void lay(String name, String directory, List<String> files, {required bool byFile}) {
    final String path = p.join(runfiles, webTests, name);
    if (byFile) {
      for (final relative in files) {
        link(p.join(path, relative), p.join(directory, relative));
      }
    } else {
      link(path, directory);
    }
  }

  setUp(() {
    // The real path: a Mac's temporary directory is itself behind a link.
    temp = io.Directory.systemTemp.createTempSync('felt_test_run_test');
    root = temp.resolveSymbolicLinksSync();
    runfiles = p.join(root, 'runfiles', '_main');
    felt = p.join(root, 'tmp', 'felt', '_main');
    io.Directory(p.join(root, 'tmp')).createSync();

    // The trees the runfiles' links lead to: the checkout, the build's
    // outputs, another repository.
    final String source = p.join(root, 'source', package);
    file(p.join(source, 'lib', 'src', 'engine', 'alarm_clock.dart'), 'alarm');
    file(p.join(source, 'test', 'ui', 'a fixture.png'), 'png');
    file(p.join(source, 'test', 'felt_config.yaml'), 'yaml');
    file(p.join(source, 'dev', 'felt.dill'), 'dill');
    file(p.join(source, 'pubspec.yaml'), 'pubspec');
    file(p.join(root, 'source', 'DEPS'), 'deps');
    file(p.join(root, 'build', 'bundle', 'results.json'), 'results');
    file(p.join(root, 'build', 'bundle', compiled), 'js');
    file(p.join(root, 'build', 'artifacts', 'assets', 'FontManifest.json'), 'manifest');
    file(p.join(root, 'build', 'artifacts', font), 'font');
    file(p.join(root, 'build', 'package_config.json'), 'config');
    file(p.join(root, 'external', '+pub+x', 'lib', 'x.dart'), 'x');

    // The runfiles: real directories, every file a link.
    for (final relative in <String>[
      'lib/src/engine/alarm_clock.dart',
      'test/ui/a fixture.png',
      'test/felt_config.yaml',
      'dev/felt.dill',
      'pubspec.yaml',
    ]) {
      link(p.join(runfiles, package, relative), p.join(source, relative));
    }
    link(
      p.join(runfiles, package, '.dart_tool', 'package_config.json'),
      p.join(root, 'build', 'package_config.json'),
    );
    link(p.join(runfiles, 'DEPS'), p.join(root, 'source', 'DEPS'));
    link(
      p.join(root, 'runfiles', '+pub+x', 'lib', 'x.dart'),
      p.join(root, 'external', '+pub+x', 'lib', 'x.dart'),
    );

    dart = p.join(root, 'dart');
    io.File(dart).writeAsStringSync(r'''
#!/bin/bash
echo "cwd:$PWD"
printf 'arg:%s\n' "$@"
echo "home:$HOME"
mkdir -p .dart_tool/test_results
echo result > .dart_tool/test_results/written
exit "${FAKE_EXIT:-0}"
''');
    final io.ProcessResult chmod = io.Process.runSync('chmod', <String>['+x', dart]);
    expect(chmod.exitCode, 0);
  });

  tearDown(() {
    temp.deleteSync(recursive: true);
  });

  // The script as a test's launcher starts it: from the runfiles' main
  // directory, in an environment that holds the PATH, the test's temporary
  // directory and what the test names -- the test may itself run under
  // Bazel, whose variables for it are not this run's.
  io.ProcessResult run({
    List<String> arguments = const <String>[],
    Map<String, String> environment = const <String, String>{},
    bool byFile = true,
  }) {
    if (!io.FileSystemEntity.isLinkSync(p.join(runfiles, webTests, 'artifacts')) &&
        !io.Directory(p.join(runfiles, webTests, 'artifacts')).existsSync()) {
      lay('test_bundles/$bundle', p.join(root, 'build', 'bundle'), <String>[
        'results.json',
        compiled,
      ], byFile: byFile);
      lay('artifacts', p.join(root, 'build', 'artifacts'), <String>[
        'assets/FontManifest.json',
        font,
      ], byFile: byFile);
    }
    return io.Process.runSync(
      'bash',
      <String>[script, dart, package, webTests, bundle, 'the-suite', ...arguments],
      workingDirectory: runfiles,
      environment: <String, String>{
        'PATH': io.Platform.environment['PATH'] ?? '/usr/bin:/bin',
        'TEST_TMPDIR': p.join(root, 'tmp'),
        ...environment,
      },
      includeParentEnvironment: false,
    );
  }

  List<String> linesOf(io.ProcessResult result, String prefix) => (result.stdout as String)
      .split('\n')
      .where((String line) => line.startsWith(prefix))
      .map((String line) => line.substring(prefix.length))
      .toList();

  // The check of felt's server (lib/web_ui/dev/test_platform.dart's
  // resolveFileInDirectory; shelf_static's is the same): a file is served
  // when its real path lies within the real path of the directory served.
  bool served(String directory, String relative) {
    final String path = p.join(directory, relative);
    if (!io.FileSystemEntity.isFileSync(path)) {
      return false;
    }
    return p.isWithin(
      io.Directory(directory).resolveSymbolicLinksSync(),
      io.File(path).resolveSymbolicLinksSync(),
    );
  }

  test("felt starts in the package of a tree of the test's own, with its arguments", () {
    final io.ProcessResult result = run(arguments: <String>['--verbose', 'two words']);
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(linesOf(result, 'cwd:'), <String>[p.join(felt, package)]);
    expect(linesOf(result, 'arg:'), <String>[
      '--packages=${p.join(felt, package, '.dart_tool', 'package_config.json')}',
      'dev/felt.dill',
      'test',
      '--run',
      '--suite=the-suite',
      '--verbose',
      'two words',
    ]);
    expect(linesOf(result, 'home:'), <String>[p.join(root, 'tmp', 'home')]);
    expect(io.Directory(p.join(root, 'tmp', 'home')).existsSync(), isTrue);
  });

  test("felt's exit code is the script's", () {
    expect(run(environment: <String, String>{'FAKE_EXIT': '7'}).exitCode, 7);
  });

  for (final byFile in <bool>[true, false]) {
    final how = byFile ? 'their files linked one by one' : 'each linked as a directory';
    test('the server serves the bundle, the artifacts and the package from that tree ($how)', () {
      final io.ProcessResult result = run(byFile: byFile);
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stderr, isEmpty);
      final String bundleDirectory = p.join(felt, webTests, 'test_bundles', bundle);
      final String artifacts = p.join(felt, webTests, 'artifacts');
      expect(served(bundleDirectory, 'results.json'), isTrue);
      expect(served(bundleDirectory, compiled), isTrue);
      expect(served(artifacts, 'assets/FontManifest.json'), isTrue);
      expect(served(artifacts, font), isTrue);
      expect(served(p.join(felt, package), 'lib/src/engine/alarm_clock.dart'), isTrue);
      expect(served(p.join(felt, package), 'test/ui/a fixture.png'), isTrue);
      expect(served(p.join(felt, package, 'test', 'ui'), 'a fixture.png'), isTrue);

      // From the runfiles themselves none of it would be, but for a
      // directory linked whole.
      expect(served(p.join(runfiles, package), 'lib/src/engine/alarm_clock.dart'), isFalse);
      expect(served(p.join(runfiles, package, 'test', 'ui'), 'a fixture.png'), isFalse);
      expect(served(p.join(runfiles, webTests, 'artifacts'), font), !byFile);

      // The build's directories are not copied: the tree links to them.
      expect(io.Link(bundleDirectory).resolveSymbolicLinksSync(), p.join(root, 'build', 'bundle'));
      expect(io.Link(artifacts).resolveSymbolicLinksSync(), p.join(root, 'build', 'artifacts'));
      expect(io.FileSystemEntity.isLinkSync(bundleDirectory), isTrue);
      expect(io.FileSystemEntity.isLinkSync(artifacts), isTrue);
    });
  }

  test(
    'a directory whose files really lie under other names is copied, and the script says so',
    () {
      // Files kept by their content's hash, as a store of build outputs keeps them.
      file(p.join(root, 'store', '1234'), 'results');
      file(p.join(root, 'store', '5678'), 'js');
      final String inRunfiles = p.join(runfiles, webTests, 'test_bundles', bundle);
      link(p.join(inRunfiles, 'results.json'), p.join(root, 'store', '1234'));
      link(p.join(inRunfiles, compiled), p.join(root, 'store', '5678'));
      lay('artifacts', p.join(root, 'build', 'artifacts'), <String>[
        'assets/FontManifest.json',
        font,
      ], byFile: true);

      final io.ProcessResult result = run();
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stderr, contains('is copied'));
      final String bundleDirectory = p.join(felt, webTests, 'test_bundles', bundle);
      expect(io.FileSystemEntity.isLinkSync(bundleDirectory), isFalse);
      expect(served(bundleDirectory, 'results.json'), isTrue);
      expect(served(bundleDirectory, compiled), isTrue);
      expect(io.File(p.join(bundleDirectory, compiled)).readAsStringSync(), 'js');
    },
  );

  test("lib and test are copies; the rest of the tree is the runfiles' own, by links", () {
    final io.ProcessResult result = run();
    expect(result.exitCode, 0, reason: '${result.stderr}');
    final String inFelt = p.join(felt, package);
    for (final relative in <String>[
      'lib/src/engine/alarm_clock.dart',
      'test/ui/a fixture.png',
      'test/felt_config.yaml',
    ]) {
      expect(io.FileSystemEntity.isLinkSync(p.join(inFelt, relative)), isFalse, reason: relative);
      expect(io.FileSystemEntity.isFileSync(p.join(inFelt, relative)), isTrue, reason: relative);
    }
    expect(io.Link(p.join(inFelt, 'dev')).targetSync(), p.join(runfiles, package, 'dev'));
    expect(io.File(p.join(inFelt, 'dev', 'felt.dill')).readAsStringSync(), 'dill');
    expect(
      io.Link(p.join(inFelt, 'pubspec.yaml')).targetSync(),
      p.join(runfiles, package, 'pubspec.yaml'),
    );
    expect(io.Link(p.join(felt, 'DEPS')).targetSync(), p.join(runfiles, 'DEPS'));
    // The other repositories lie beside the main one, seven directories
    // above felt's package configuration, which names them from its place.
    expect(
      io.Link(p.join(root, 'tmp', 'felt', '+pub+x')).targetSync(),
      p.join(root, 'runfiles', '+pub+x'),
    );
    final String above = p.joinAll(<String>[
      inFelt,
      '.dart_tool',
      for (var i = 0; i < 7; i++) '..',
    ]);
    expect(io.File(p.join(above, '+pub+x', 'lib', 'x.dart')).readAsStringSync(), 'x');
  });

  test(
    "the package's .dart_tool is the tree's own: what felt writes stays out of the runfiles",
    () {
      final io.ProcessResult result = run();
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final String inFelt = p.join(felt, package, '.dart_tool');
      expect(io.FileSystemEntity.isLinkSync(inFelt), isFalse);
      expect(io.File(p.join(inFelt, 'test_results', 'written')).existsSync(), isTrue);
      expect(io.File(p.join(inFelt, 'package_config.json')).readAsStringSync(), 'config');
      expect(
        io.Directory(p.join(runfiles, package, '.dart_tool'))
            .listSync()
            .map((io.FileSystemEntity entity) => p.basename(entity.path)),
        <String>['package_config.json'],
      );
    },
  );

  test('a second run in the same temporary directory starts from a fresh tree', () {
    expect(run().exitCode, 0);
    file(p.join(felt, package, 'left_over'), 'x');
    final io.ProcessResult result = run();
    expect(result.exitCode, 0, reason: '${result.stderr}');
    expect(io.File(p.join(felt, package, 'left_over')).existsSync(), isFalse);
    expect(
      io.File(p.join(felt, package, '.dart_tool', 'test_results', 'written')).existsSync(),
      isTrue,
    );
  });
}
