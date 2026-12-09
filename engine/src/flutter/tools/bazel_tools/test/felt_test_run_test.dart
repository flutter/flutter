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
/// what is the tree's own. With the baselines of the suite's screenshots
/// (WEB_UI_GOLD_BASELINES) the stand-in also says what felt would of a
/// screenshot, and the tests look at what the script makes of that.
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
if [[ -n "${FAKE_SAYS:-}" ]]; then
  echo "$FAKE_SAYS"
fi
if [[ -n "${FAKE_FAILURE:-}" ]]; then
  mkdir -p ".dart_tool/web_goldens_cache/failures/$FAKE_FAILURE"
  echo actual > ".dart_tool/web_goldens_cache/failures/$FAKE_FAILURE/actual.png"
  echo expected > ".dart_tool/web_goldens_cache/failures/$FAKE_FAILURE/expected.png"
fi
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

  group('with the baselines of the screenshots', () {
    const trace = '0123456789abcdef0123456789abcdef';
    const digest = 'fedcba9876543210fedcba9876543210';
    late String gold;
    late String outputs;

    // A set of gold.bzl's web_ui_gold_baselines, as another repository's
    // files in the runfiles: links, as every file there.
    void laySet({required List<String> names, bool baselines = true}) {
      final String fetched = p.join(root, 'external', '+gold+set');
      file(p.join(fetched, 'names.txt'), names.map((String name) => '$name\n').join());
      link(p.join(gold, 'names.txt'), p.join(fetched, 'names.txt'));
      if (baselines) {
        file(p.join(fetched, 'baselines', '$trace.digest'), digest);
        file(p.join(fetched, 'baselines', '$digest.png'), 'png');
        link(
          p.join(gold, 'baselines', '$trace.digest'),
          p.join(fetched, 'baselines', '$trace.digest'),
        );
        link(p.join(gold, 'baselines', '$digest.png'), p.join(fetched, 'baselines', '$digest.png'));
      }
    }

    io.ProcessResult runWithGold([Map<String, String> environment = const <String, String>{}]) {
      return run(
        arguments: <String>['--verbose'],
        environment: <String, String>{
          'WEB_UI_GOLD_BASELINES': gold,
          'TEST_UNDECLARED_OUTPUTS_DIR': outputs,
          ...environment,
        },
      );
    }

    setUp(() {
      gold = p.join(root, 'runfiles', '+gold+set');
      outputs = p.join(root, 'outputs');
      io.Directory(outputs).createSync();
    });

    test('felt runs offline, over them as its cache', () {
      laySet(names: <String>['engine.a_screenshot']);
      final io.ProcessResult result = runWithGold();
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(linesOf(result, 'arg:'), <String>[
        '--packages=${p.join(felt, package, '.dart_tool', 'package_config.json')}',
        'dev/felt.dill',
        'test',
        '--run',
        '--suite=the-suite',
        '--offline',
        '--verbose',
      ]);
      // felt's cache directory (dev/environment.dart's
      // webUiGoldensCacheDirectory): the tree's own, its baselines the build's.
      final String cache = p.join(felt, package, '.dart_tool', 'web_goldens_cache');
      expect(io.FileSystemEntity.isLinkSync(cache), isFalse);
      expect(io.Link(p.join(cache, 'baselines')).targetSync(), p.join(gold, 'baselines'));
      expect(io.File(p.join(cache, 'baselines', '$trace.digest')).readAsStringSync(), digest);
      expect(io.File(p.join(cache, 'baselines', '$digest.png')).readAsStringSync(), 'png');
      expect(io.Directory(outputs).listSync(), isEmpty);
    });

    test('a path from the runfiles is taken from there', () {
      laySet(names: <String>[]);
      final io.ProcessResult result = runWithGold(<String, String>{
        'WEB_UI_GOLD_BASELINES': '../+gold+set',
      });
      expect(result.exitCode, 0, reason: '${result.stderr}');
      final String cache = p.join(felt, package, '.dart_tool', 'web_goldens_cache');
      expect(
        io.Link(p.join(cache, 'baselines')).targetSync(),
        p.join(runfiles, '..', '+gold+set', 'baselines'),
      );
      expect(io.File(p.join(cache, 'baselines', '$trace.digest')).readAsStringSync(), digest);
    });

    test('a set that was not fetched leaves felt offline without baselines', () {
      laySet(names: <String>[], baselines: false);
      final io.ProcessResult result = runWithGold(<String, String>{
        'FAKE_SAYS': '[OFFLINE] No local baseline found for a_screenshot.png',
      });
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(linesOf(result, 'arg:'), contains('--offline'));
      final String cache = p.join(felt, package, '.dart_tool', 'web_goldens_cache');
      expect(io.Directory(cache).existsSync(), isTrue);
      expect(
        io.FileSystemEntity.typeSync(p.join(cache, 'baselines'), followLinks: false),
        io.FileSystemEntityType.notFound,
      );
    });

    test("felt's exit code is the script's, and what felt says is said", () {
      laySet(names: <String>['engine.a_screenshot']);
      final io.ProcessResult result = runWithGold(<String, String>{
        'FAKE_EXIT': '7',
        'FAKE_SAYS': 'Golden comparison failed for test: a_screenshot.png',
      });
      expect(result.exitCode, 7);
      expect(result.stdout, contains('Golden comparison failed for test: a_screenshot.png\n'));
    });

    test("the images of a comparison that failed go to the test's outputs", () {
      laySet(names: <String>['engine.a_screenshot']);
      final io.ProcessResult result = runWithGold(<String, String>{
        'FAKE_EXIT': '1',
        'FAKE_FAILURE': 'engine.a_screenshot',
      });
      expect(result.exitCode, 1);
      final String failure = p.join(outputs, 'goldens', 'engine.a_screenshot');
      expect(io.File(p.join(failure, 'actual.png')).readAsStringSync(), 'actual\n');
      expect(io.File(p.join(failure, 'expected.png')).readAsStringSync(), 'expected\n');
      expect(result.stderr, contains("are in the test's outputs, under goldens/"));
    });

    test('a screenshot without a baseline passes with the note felt writes of it', () {
      laySet(names: <String>['engine.a_screenshot']);
      final io.ProcessResult result = runWithGold(<String, String>{
        'FAKE_SAYS': '00:03 +2: a new test[OFFLINE] No local baseline found for a_new_one.png',
      });
      expect(result.exitCode, 0, reason: '${result.stderr}');
      expect(result.stderr, isEmpty);
    });

    test('a screenshot Gold has a baseline for and felt found none for is an error', () {
      laySet(names: <String>['engine.a_screenshot', 'engine.web_paragraph.another']);
      // The reporter's line runs into the note; a name may have dots.
      final io.ProcessResult result = runWithGold(<String, String>{
        'FAKE_SAYS':
            '00:03 +2: a test[OFFLINE] No local baseline found for a_screenshot.png\n'
            '[OFFLINE] No local baseline found for a_new_one.png\n'
            '[OFFLINE] No local baseline found for web_paragraph.another.png',
      });
      expect(result.exitCode, 1);
      expect(
        result.stderr,
        contains(
          'felt found no baseline for engine.a_screenshot engine.web_paragraph.another, though '
          "Flutter Gold has one under this suite's keys",
        ),
      );
      expect(result.stderr, isNot(contains('a_new_one')));
    });
  });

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
