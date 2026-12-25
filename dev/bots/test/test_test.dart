// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io' hide Platform;

import 'package:collection/collection.dart';
import 'package:file/file.dart' as fs;
import 'package:file/memory.dart';
import 'package:path/path.dart' as path;
import 'package:process/process.dart';

import '../suite_runners/run_flutter_packages_tests.dart';
import '../utils.dart';
import 'common.dart';

/// Fails a test if the exit code of `result` is not the expected value. This
/// is favored over `expect(result.exitCode, expectedExitCode)` because this
/// will include the process result's stdio in the failure message.
void expectExitCode(ProcessResult result, int expectedExitCode) {
  if (result.exitCode != expectedExitCode) {
    fail(
      'Process ${result.pid} exited with the wrong exit code.\n'
      '\n'
      'EXPECTED: exit code $expectedExitCode\n'
      'ACTUAL: exit code ${result.exitCode}\n'
      '\n'
      'STDOUT:\n'
      '${result.stdout}\n'
      'STDERR:\n'
      '${result.stderr}',
    );
  }
}

void main() {
  group('verifyVersion()', () {
    late MemoryFileSystem fileSystem;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
    });

    test('passes for valid version strings', () async {
      const valid_versions = <String>[
        '1.2.3',
        '12.34.56',
        '1.2.3.pre.1',
        '1.2.3-4.5.pre',
        '1.2.3-5.0.pre.12',
      ];
      for (final version in valid_versions) {
        final fs.File file = fileSystem.file('version');
        file.writeAsStringSync(jsonEncode(<String, String>{'flutterVersion': version}));

        await expectLater(
          Version.resolveFile(file),
          completion(isA<VersionOk>()),
          reason: '$version is valid but verifyVersionFile said it was bad',
        );
      }
    });

    test('fails for invalid version strings', () async {
      const invalid_versions = <String>[
        '1.2.3.4',
        '1.2.3.',
        '1.2.pre.1',
        '1.2.3-pre.1',
        '1.2.3-pre.1+hotfix.1',
        '  1.2.3',
        '1.2.3-hotfix.1',
      ];
      for (final version in invalid_versions) {
        final fs.File file = fileSystem.file('version');
        file.writeAsStringSync(jsonEncode(<String, String>{'flutterVersion': version}));

        await expectLater(
          Version.resolveFile(file),
          completion(
            isA<VersionError>().having(
              (VersionError e) => e.error,
              'error',
              'The version logic generated an invalid version string: "$version".',
            ),
          ),
          reason: '$version is invalid but verifyVersionFile said it was fine',
        );
      }
    });
  });

  group('flutter/packages version', () {
    final memoryFileSystem = MemoryFileSystem();
    final fs.File packagesVersionFile = memoryFileSystem.file(
      path.join('bin', 'internal', 'flutter_packages.version'),
    );
    const kSampleHash = '592b5b27431689336fa4c721a099eedf787aeb56';
    setUpAll(() {
      packagesVersionFile.createSync(recursive: true);
    });

    test('commit hash', () async {
      packagesVersionFile.writeAsStringSync(kSampleHash);
      final String actualHash = await getFlutterPackagesVersion(
        flutterRoot: flutterRoot,
        fileSystem: memoryFileSystem,
        packagesVersionFile: packagesVersionFile.path,
      );
      expect(actualHash, kSampleHash);
    });

    test('commit hash with newlines', () async {
      packagesVersionFile.writeAsStringSync('\n$kSampleHash\n');
      final String actualHash = await getFlutterPackagesVersion(
        flutterRoot: flutterRoot,
        fileSystem: memoryFileSystem,
        packagesVersionFile: packagesVersionFile.path,
      );
      expect(actualHash, kSampleHash);
    });
  });

  group('test.dart script', () {
    const ProcessManager processManager = LocalProcessManager();

    Future<ProcessResult> runScript([
      Map<String, String>? environment,
      List<String> otherArgs = const <String>[],
    ]) async {
      final String dart = path.absolute(
        path.join('..', '..', 'bin', 'cache', 'dart-sdk', 'bin', 'dart'),
      );
      final ProcessResult scriptProcess = processManager.runSync(<String>[
        dart,
        'test.dart',
        ...otherArgs,
      ], environment: environment);
      return scriptProcess;
    }

    test('subshards tests correctly', () async {
      // When updating this test, try to pick shard numbers that ensure we're checking
      // that unequal test distributions don't miss tests.
      ProcessResult result = await runScript(<String, String>{
        'SHARD': kTestHarnessShardName,
        'SUBSHARD': '1_3',
      });
      expectExitCode(result, 0);
      expect(result.stdout, contains('Selecting subshard 1 of 3 (tests 1-3 of 9)'));

      result = await runScript(<String, String>{'SHARD': kTestHarnessShardName, 'SUBSHARD': '3_3'});
      expectExitCode(result, 0);
      expect(result.stdout, contains('Selecting subshard 3 of 3 (tests 7-9 of 9)'));
    });

    test('exits with code 1 when SUBSHARD index greater than total', () async {
      final ProcessResult result = await runScript(<String, String>{
        'SHARD': kTestHarnessShardName,
        'SUBSHARD': '100_99',
      });
      expectExitCode(result, 1);
      expect(result.stdout, contains('Invalid subshard name'));
    });

    test('exits with code 1 when SUBSHARD index is less than 1', () async {
      final ProcessResult result = await runScript(<String, String>{
        'SHARD': kTestHarnessShardName,
        'SUBSHARD': '0_3',
      });
      expectExitCode(result, 1);
      expect(result.stdout, contains('Invalid subshard name'));
    });

    for (final shard in <String>[
      'tool_integration_tests',
      'tool_tests_commands',
      'web_tool_tests',
    ]) {
      test('$shard subshards by weight', () async {
        final ProcessResult result = await runScript(
          <String, String>{'SHARD': shard, 'SUBSHARD': '2_3'},
          <String>['--dry-run'],
        );
        expectExitCode(result, 0);
        expect(
          result.stdout,
          contains(RegExp(r'Selecting subshard 2 of 3 \(\d+ of \d+ tests, estimated weight \d+\)')),
        );
      });
    }

    for (final (String subshard, bool runsApps) in <(String, bool)>[
      ('1_15', true),
      ('2_15', false),
      ('10_15', false),
    ]) {
      test('tool_integration_tests $subshard app tests', () async {
        final ProcessResult result = await runScript(
          <String, String>{'SHARD': 'tool_integration_tests', 'SUBSHARD': subshard},
          <String>['--dry-run', '--no-bazel'],
        );
        expectExitCode(result, 0);
        expect(result.stdout, runsApps ? contains('link_hook') : isNot(contains('link_hook')));
      });
    }

    test('tool_tests general includes flutter_tools subpackage tests', () async {
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'tool_tests', 'SUBSHARD': 'general'},
        <String>['--dry-run', '--no-bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains(path.join('test', 'general.shard')));
      expect(result.stdout, contains(path.join('packages', 'flutter_tools_core', 'test')));
      expect(
        result.stdout,
        contains(path.join('packages', 'flutter_tools_extension_linux_prototype', 'test')),
      );
    });

    test('tool_tests general under Bazel runs the subpackage tests through the tools', () async {
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'tool_tests', 'SUBSHARD': 'general'},
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains('//packages/flutter_tools:general_shard'));
      expect(result.stdout, contains('|> bin/cache/dart-sdk/bin/dart'));
      expect(result.stdout, contains(path.join('packages', 'flutter_tools_core', 'test')));
      expect(
        result.stdout,
        contains(path.join('packages', 'flutter_tools_extension_linux_prototype', 'test')),
      );
    }, testOn: 'posix');

    test('exits with code 255 when invalid SUBSHARD name', () async {
      final ProcessResult result = await runScript(<String, String>{
        'SHARD': kTestHarnessShardName,
        'SUBSHARD': 'invalid_name',
      });
      expectExitCode(result, 255);
      expect(result.stdout, contains('Invalid subshard name'));
    });

    test('--dry-run prints every test that would run', () async {
      final ProcessResult result = await runScript(<String, String>{}, <String>['--dry-run']);
      expectExitCode(result, 0);
      expect(result.stdout, contains('|> bin/flutter'));
    }, testOn: 'posix');

    test('a _bazel subshard runs the subshard under Bazel', () async {
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'framework_tests', 'SUBSHARD': 'widgets_bazel'},
        <String>['--dry-run'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains('SUBSHARD=widgets_bazel'));
      expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
      expect(result.stdout, contains('--config=prebuilt_engine'));
      expect(result.stdout, contains('//packages/flutter/test/widgets:widgets'));
      expect(
        result.stdout,
        contains('//packages/flutter/test/widgets:widgets_without_creation_locations'),
      );
      expect(result.stdout, contains('//packages/flutter/test_release:tests'));
      expect(result.stdout, isNot(contains('--track-widget-creation')));
    }, testOn: 'posix');

    test('_bazel names on a shard and a numbered subshard run its files under Bazel', () async {
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'tool_tests_commands_bazel', 'SUBSHARD': '1_3_bazel'},
        <String>['--dry-run'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains('SHARD=tool_tests_commands_bazel'));
      expect(
        result.stdout,
        contains(RegExp(r'Selecting subshard 1 of 3 \(\d+ of \d+ tests, estimated weight \d+\)')),
      );
      expect(result.stdout, contains('precache'));
      expect(result.stdout, contains('//packages/flutter_tools:test_commands.shard_'));
      expect(result.stdout, isNot(contains('//packages/flutter_tools:commands_shard_hermetic')));
    }, testOn: 'posix');

    test("the web shards run the framework's batches under Bazel on Linux", () async {
      for (final (String shard, String suite, String flag) in <(String, String, String)>[
        ('web_canvaskit_tests', '//packages/flutter/test:web_canvaskit_tests', ''),
        ('web_skwasm_tests', '//packages/flutter/test:web_skwasm_tests', '  --wasm\n'),
      ]) {
        // A numbered subshard: the suite (a dry run queries nothing and so
        // names it whole), with the web SDK in bin/cache; no `flutter test`
        // over the package's files.
        ProcessResult result = await runScript(
          <String, String>{'SHARD': shard, 'SUBSHARD': '3_8'},
          <String>['--dry-run', '--bazel'],
        );
        expectExitCode(result, 0);
        expect(result.stdout, contains('  precache\n  --linux\n  --web\n'));
        expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
        expect(result.stdout, contains('  $suite\n'));
        expect(result.stdout, isNot(contains('  --platform=chrome\n')));

        // The last subshard also runs the two packages' web tests, as it
        // does without --bazel.
        result = await runScript(
          <String, String>{'SHARD': shard, 'SUBSHARD': '8_8'},
          <String>['--dry-run', '--bazel'],
        );
        expectExitCode(result, 0);
        expect(result.stdout, contains('  $suite\n'));
        expect(result.stdout, contains('  --platform=chrome\n$flag'));
        expect(result.stdout, contains(path.join('packages', 'flutter_web_plugins')));

        // Without --bazel: the tool over the subshard's slice of the files.
        result = await runScript(
          <String, String>{'SHARD': shard, 'SUBSHARD': '3_8'},
          <String>['--dry-run', '--no-bazel'],
        );
        expectExitCode(result, 0);
        expect(result.stdout, isNot(contains('bazelisk')));
        expect(result.stdout, contains('  --platform=chrome\n$flag'));
      }
    }, testOn: 'linux');

    test('the long-running web shard runs as its Bazel suite on Linux', () async {
      // A dry run queries nothing and so names the suite whole, with the web
      // SDK in bin/cache; none of the shard's own commands.
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'web_long_running_tests', 'SUBSHARD': '2_5'},
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains('  precache\n  --linux\n  --web\n'));
      expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
      expect(result.stdout, contains('  //packages/flutter_tools:web_long_running_shard\n'));
      expect(result.stdout, isNot(contains('chromedriver')));
      expect(result.stdout, isNot(contains('  drive\n')));
    }, testOn: 'linux');

    test('tool_integration_tests under Bazel has Android in bin/cache on Linux', () async {
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'tool_integration_tests', 'SUBSHARD': '2_9'},
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains('  precache\n  --linux\n  --web\n  --android\n'));
      expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
      expect(result.stdout, contains('//packages/flutter_tools:test_integration.shard_'));
    }, testOn: 'linux');

    test('tool_integration_tests under Bazel leaves Android out of bin/cache on a Mac', () async {
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'tool_integration_tests', 'SUBSHARD': '2_10'},
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains('  precache\n  --macos\n  --web\n'));
      expect(result.stdout, isNot(contains('--android')));
    }, testOn: 'mac-os');

    test(
      'tool_integration_tests under Bazel runs the three projects in its first subshard',
      () async {
        ProcessResult result = await runScript(
          <String, String>{'SHARD': 'tool_integration_tests', 'SUBSHARD': '1_9'},
          <String>['--dry-run', '--bazel'],
        );
        expectExitCode(result, 0);
        expect(result.stdout, contains('//packages/flutter_tools:project_shard'));
        expect(result.stdout, isNot(contains(path.join('dev', 'integration_tests', 'link_hook'))));

        result = await runScript(
          <String, String>{'SHARD': 'tool_integration_tests', 'SUBSHARD': '2_9'},
          <String>['--dry-run', '--bazel'],
        );
        expectExitCode(result, 0);
        expect(result.stdout, isNot(contains('//packages/flutter_tools:project_shard')));
        expect(result.stdout, isNot(contains(path.join('dev', 'integration_tests', 'link_hook'))));

        result = await runScript(
          <String, String>{'SHARD': 'tool_integration_tests', 'SUBSHARD': '1_9'},
          <String>['--dry-run', '--no-bazel'],
        );
        expectExitCode(result, 0);
        expect(result.stdout, isNot(contains('bazelisk')));
        expect(result.stdout, contains(path.join('dev', 'integration_tests', 'link_hook')));
      },
      testOn: 'linux',
    );

    test(
      'tool_integration_tests under Bazel runs the three projects through the tool on a Mac',
      () async {
        final ProcessResult result = await runScript(
          <String, String>{'SHARD': 'tool_integration_tests', 'SUBSHARD': '1_10'},
          <String>['--dry-run', '--bazel'],
        );
        expectExitCode(result, 0);
        expect(result.stdout, isNot(contains('//packages/flutter_tools:project_shard')));
        expect(result.stdout, contains(path.join('dev', 'integration_tests', 'link_hook')));
      },
      testOn: 'mac-os',
    );

    test('build_tests under Bazel runs the builds as tests of the build shard', () async {
      // The whole shard as one subshard, named: on a bot the shard that runs
      // this test has a SUBSHARD of its own, which the script would inherit.
      ProcessResult result = await runScript(
        <String, String>{'SHARD': 'build_tests', 'SUBSHARD': '1_1'},
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains('  precache\n  --linux\n  --web\n  --android\n'));
      expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
      expect(result.stdout, contains('//packages/flutter_tools:build_examples_hello_world_apk\n'));
      expect(
        result.stdout,
        contains('//packages/flutter_tools:build_examples_hello_world_linux\n'),
      );
      expect(
        result.stdout,
        contains('//packages/flutter_tools:build_dev_integration_tests_web_web_main\n'),
      );
      expect(result.stdout, contains('//packages/flutter_tools:build_forbidden_from_release\n'));
      // No build through the checkout's tool; a project that builds for no
      // platform of this host still says so.
      expect(result.stdout, isNot(contains('  build\n')));
      expect(
        result.stdout,
        contains('Example project platform_channel_swift has no android directory, skipping apk'),
      );

      result = await runScript(
        <String, String>{'SHARD': 'build_tests', 'SUBSHARD': '1_5'},
        <String>['--dry-run', '--no-bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, isNot(contains('bazelisk')));
      expect(result.stdout, contains('  build\n'));
    }, testOn: 'linux');

    test('the shards that build for Android share one Gradle home under Bazel', () async {
      const home = '/a/bazel/home';
      final String gradleHome = path.join(home, 'gradle');
      for (final shard in <Map<String, String>>[
        <String, String>{'SHARD': 'build_tests', 'SUBSHARD': '1_5'},
        <String, String>{'SHARD': 'tool_integration_tests', 'SUBSHARD': '2_9'},
      ]) {
        final ProcessResult result = await runScript(
          <String, String>{...shard, 'BAZEL_CI_HOME': home},
          <String>['--dry-run', '--bazel'],
        );
        expectExitCode(result, 0);
        // The tests' launchers name the directory; the sandboxes let them
        // write there.
        expect(
          result.stdout,
          contains(
            '  --//build_defs/android:gradle_home=$gradleHome\n'
            '  --sandbox_writable_path=$gradleHome\n',
          ),
          reason: '$shard',
        );
      }
      // A shard that builds nothing for Android keeps each test's own.
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'tool_tests', 'SUBSHARD': 'general', 'BAZEL_CI_HOME': home},
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
      expect(result.stdout, isNot(contains('gradle_home')));
      expect(result.stdout, isNot(contains('--sandbox_writable_path')));
    }, testOn: 'linux');

    test("a bot's dry run under Bazel makes no directory", () async {
      // On a bot the Bazel commands get a TMPDIR under Bazel's home, which
      // a run makes before its first command. A dry run starts none and
      // makes nothing: this home could not be made.
      const home = '/a/bazel/home';
      final ProcessResult result = await runScript(
        <String, String>{
          'SHARD': 'tool_tests',
          'SUBSHARD': 'general',
          'BAZEL_CI_HOME': home,
          'LUCI_CI': 'True',
        },
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
      expect(Directory(home).existsSync(), isFalse);
    }, testOn: 'linux');

    test('the build shard has a test for every build of build_tests on Linux', () async {
      // What test.dart asks Bazel for, every subshard's together (the whole
      // shard as one subshard, named: a bot's own SUBSHARD is not this
      // shard's).
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'build_tests', 'SUBSHARD': '1_1'},
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      final asked = <String>{
        for (final RegExpMatch match in RegExp(
          r'^\s*//packages/flutter_tools:(build_\S+)$',
          multiLine: true,
        ).allMatches(result.stdout as String))
          match.group(1)!,
      };

      // What packages/flutter_tools/BUILD.bazel declares: a test for each
      // project of its two lists, for each program of its web compiles, and
      // the release build's -- and the builds it says it has no test for,
      // whose steps test.dart runs through the tool when Bazel has answered.
      final String build = File(path.join('..', '..', 'packages', 'flutter_tools', 'BUILD.bazel'))
          .readAsStringSync();
      String block(String name, String open, String close) {
        final RegExpMatch? match = RegExp(
          '^$name = ${RegExp.escape(open)}\n(.*?)^${RegExp.escape(close)}\$',
          multiLine: true,
          dotAll: true,
        ).firstMatch(build);
        expect(match, isNotNull, reason: '$name is not in the BUILD file');
        return match!.group(1)!;
      }

      Iterable<String> strings(String text) =>
          RegExp('"([^"]+)"').allMatches(text).map((RegExpMatch match) => match.group(1)!);
      String name(String project, String platform) =>
          'build_${project.replaceAll('/', '_')}_$platform';

      final declared = <String>{
        for (final String project in strings(block('_BUILD_ANDROID', '[', ']')))
          name(project, 'apk'),
        for (final String project in strings(block('_BUILD_LINUX', '[', ']')))
          name(project, 'linux'),
        'build_forbidden_from_release',
      };
      final RegExpMatch? without = RegExp(
        r'^_BUILD_WITHOUT = \[(.*)\]$',
        multiLine: true,
      ).firstMatch(build);
      expect(without, isNotNull, reason: '_BUILD_WITHOUT is not in the BUILD file');
      for (final String entry in strings(without!.group(1)!)) {
        final List<String> parts = entry.split(':');
        declared.add(name(parts.first, parts.last));
      }
      String? project;
      for (final String line in block('_BUILD_WEB', '{', '}').split('\n')) {
        final RegExpMatch? key = RegExp(r'^\s+"([^"]+)": \[(.*)$').firstMatch(line);
        if (key != null) {
          project = key.group(1);
        }
        for (final String program in strings(key == null ? line : key.group(2)!)) {
          declared.add(name(project!, 'web_${path.basenameWithoutExtension(program)}'));
        }
      }
      expect(declared, asked);
    }, testOn: 'linux');

    test('snippets under Bazel runs the snippets suite, and through the tools without', () async {
      // The whole shard as one subshard, named: on a bot the shard that runs
      // this test has a SUBSHARD of its own, which the script would inherit.
      ProcessResult result = await runScript(
        <String, String>{'SHARD': 'snippets', 'SUBSHARD': '1_1'},
        <String>['--dry-run', '--bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
      expect(result.stdout, contains('//dev/snippets:tests'));
      expect(result.stdout, isNot(contains('|> bin/cache/dart-sdk/bin/dart')));

      result = await runScript(
        <String, String>{'SHARD': 'snippets', 'SUBSHARD': '1_1'},
        <String>['--dry-run', '--no-bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, isNot(contains('bazelisk')));
      expect(result.stdout, contains('|> bin/cache/dart-sdk/bin/dart'));
      expect(result.stdout, contains(path.join('dev', 'snippets', 'test')));
    }, testOn: 'posix');

    test(
      'the widget preview scaffold under Bazel runs its suite, and flutter test without',
      () async {
        const environment = <String, String>{
          'SHARD': 'tool_tests',
          'SUBSHARD': 'widget_preview_scaffold',
        };
        ProcessResult result = await runScript(environment, <String>['--dry-run', '--bazel']);
        expectExitCode(result, 0);
        expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
        expect(
          result.stdout,
          contains('//dev/integration_tests/widget_preview_scaffold/test:tests'),
        );
        expect(result.stdout, isNot(contains('|> bin/flutter')));

        result = await runScript(environment, <String>['--dry-run', '--no-bazel']);
        expectExitCode(result, 0);
        expect(result.stdout, isNot(contains('bazelisk')));
        expect(
          result.stdout,
          contains(
            '|> bin/flutter (${path.join('dev', 'integration_tests', 'widget_preview_scaffold')})',
          ),
        );
      },
      testOn: 'linux',
    );

    for (final shard in <String>['android_java17', 'android_preview']) {
      test(
        "${shard}_tool_integration_tests under Bazel hands its suite the machine's JDK and SDK",
        () async {
          // The whole shard as one subshard, named: on a bot the shard that
          // runs this test has a SUBSHARD of its own, which the script would
          // inherit.
          final environment = <String, String>{
            'SHARD': '${shard}_tool_integration_tests',
            'SUBSHARD': '1_1',
            'JAVA_HOME': '/a/jdk',
            'ANDROID_HOME': '/an/sdk',
          };
          ProcessResult result = await runScript(environment, <String>['--dry-run', '--bazel']);
          expectExitCode(result, 0);
          expect(result.stdout, contains(RegExp(r'\|> \S*bazelisk')));
          expect(result.stdout, contains('//packages/flutter_tools:${shard}_shard'));
          expect(result.stdout, contains('--test_env=JAVA_HOME'));
          expect(result.stdout, contains('--test_env=ANDROID_HOME'));

          result = await runScript(environment, <String>['--dry-run', '--no-bazel']);
          expectExitCode(result, 0);
          expect(result.stdout, isNot(contains('bazelisk')));
          expect(result.stdout, contains(path.join('test', '${shard}_integration.shard')));
        },
        testOn: 'linux',
      );
    }

    test('--no-bazel runs a shard through the tools', () async {
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'tool_tests', 'SUBSHARD': 'general'},
        <String>['--dry-run', '--no-bazel'],
      );
      expectExitCode(result, 0);
      expect(result.stdout, contains('|> bin/cache/dart-sdk/bin/dart'));
      expect(result.stdout, isNot(contains('bazelisk')));
    }, testOn: 'posix');

    test('--bazel refuses a local engine', () async {
      // Not a dry run: --dry-run makes errors non-fatal. The refusal comes
      // before anything runs.
      final ProcessResult result = await runScript(
        <String, String>{'SHARD': 'tool_tests', 'SUBSHARD': 'general'},
        <String>['--bazel', '--local-engine=host_debug_unopt'],
      );
      expectExitCode(result, 1);
      expect(result.stdout, contains('cannot take --local-engine'));
    }, testOn: 'posix');
  });

  test('selectTestsForSubShard distributes tests amongst subshards correctly', () async {
    List<int> makeTests(int count) => List<int>.generate(count, (int index) => index);

    void testSubsharding(int testCount, int subshardCount) {
      String failureReason(String reason) {
        return 'Subsharding test failed for testCount=$testCount, subshardCount=$subshardCount.\n'
            '$reason';
      }

      final List<int> tests = makeTests(testCount);
      final subshards = List<List<int>>.generate(subshardCount, (int index) {
        final int subShardIndex = index + 1;
        final (int start, int end) = selectTestsForSubShard(
          testCount: tests.length,
          subShardIndex: subShardIndex,
          subShardCount: subshardCount,
        );
        return tests.sublist(start, end);
      });

      final List<int> testedTests = subshards.flattened.toList();
      final deduped = Set<int>.from(subshards.flattened);
      expect(
        testedTests,
        hasLength(deduped.length),
        reason: failureReason('Subshards may have had duplicate tests.'),
      );
      expect(
        testedTests,
        unorderedEquals(tests),
        reason: failureReason('One or more tests were not assigned to a subshard.'),
      );

      final int minimumTestsPerShard = (testCount / subshardCount).floor();
      for (var i = 0; i < subshards.length; i++) {
        final int extraTestsInThisShard = subshards[i].length - minimumTestsPerShard;
        expect(
          extraTestsInThisShard,
          isNonNegative,
          reason: failureReason(
            'Subsharding uneven. Subshard ${i + 1} had too few tests: ${subshards[i].length}',
          ),
        );
        expect(
          extraTestsInThisShard,
          lessThanOrEqualTo(1),
          reason: failureReason(
            'Subsharding uneven. Subshard ${i + 1} had too many tests: ${subshards[i].length}',
          ),
        );
      }
    }

    testSubsharding(9, 3);
    testSubsharding(25, 8);
    testSubsharding(30, 15);
  });

  group('partitionByWeight', () {
    int identity(int w) => w;

    test('assigns every item to exactly one bucket and preserves order', () {
      final weights = <int>[5, 1, 9, 3, 10, 7, 2, 8, 4, 6];
      final List<List<int>> buckets = partitionByWeight<int>(weights, 3, identity);
      expect(buckets, hasLength(3));
      expect(buckets.flattened, unorderedEquals(weights));
      for (final bucket in buckets) {
        // Items keep their relative order from the input list.
        final List<int> positions = bucket.map(weights.indexOf).toList();
        expect(positions, orderedEquals(positions.toList()..sort()));
      }
    });

    test('balances by weight, not by count', () {
      // One heavy item and many light ones. By count this would be 4/4; by
      // weight the heavy item should sit alone.
      final weights = <int>[100, 1, 1, 1, 1, 1, 1, 1];
      final List<List<int>> buckets = partitionByWeight<int>(weights, 2, identity);
      expect(buckets.map((List<int> b) => b.sum), unorderedEquals(<int>[100, 7]));
    });

    test('no bucket exceeds the ideal by more than the heaviest item', () {
      final weights = List<int>.generate(97, (int i) => (i * 37) % 61 + 1);
      for (final bucketCount in <int>[1, 2, 5, 7, 10]) {
        final List<List<int>> buckets = partitionByWeight<int>(weights, bucketCount, identity);
        final double ideal = weights.sum / bucketCount;
        final int heaviest = weights.max;
        for (final bucket in buckets) {
          expect(
            bucket.sum,
            lessThanOrEqualTo(ideal + heaviest),
            reason: 'bucketCount=$bucketCount',
          );
        }
      }
    });

    test('is deterministic', () {
      final weights = <int>[3, 3, 3, 3, 3, 3, 1, 1, 1];
      final List<List<int>> first = partitionByWeight<int>(weights, 4, identity);
      final List<List<int>> second = partitionByWeight<int>(weights, 4, identity);
      expect(first, equals(second));
    });

    test('spreads equal weights, including zero, by count', () {
      for (final w in <int>[0, 5]) {
        final List<List<int>> buckets = partitionByWeight<int>(
          List<int>.filled(10, w),
          3,
          identity,
        );
        expect(
          buckets.map((List<int> b) => b.length),
          unorderedEquals(<int>[4, 3, 3]),
          reason: 'w=$w',
        );
      }
    });

    test('handles more buckets than items', () {
      final List<List<int>> buckets = partitionByWeight<int>(<int>[2, 1], 4, identity);
      expect(buckets, hasLength(4));
      expect(buckets.where((List<int> b) => b.isEmpty), hasLength(2));
      expect(buckets.flattened, unorderedEquals(<int>[2, 1]));
    });
  });
}
