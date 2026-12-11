// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:ffi' show Abi;
import 'dart:io';

import 'package:path/path.dart' as path;

import '../bazel.dart';
import '../luci_resultdb.dart';
import '../suite_runners/run_web_tests.dart';
import '../tool_subsharding.dart';
import '../utils.dart';
import 'common.dart';

void main() {
  group('bazelTestTarget', () {
    test('names a file for its path under the package', () {
      expect(
        bazelTestTarget(
          'packages/flutter_tools',
          'packages/flutter_tools/test/commands.shard/hermetic/build_apk_test.dart',
        ),
        '//packages/flutter_tools:test_commands.shard_hermetic_build_apk_test',
      );
      expect(
        bazelTestTarget(
          'packages/flutter/test/widgets',
          'packages/flutter/test/widgets/binding_test.dart',
        ),
        '//packages/flutter/test/widgets:binding_test',
      );
      expect(
        bazelTestTarget('dev/bots', 'dev/bots/test/bazel_test.dart'),
        '//dev/bots:test_bazel_test',
      );
    });

    test('takes an absolute path', () {
      expect(
        bazelTestTarget(
          'dev/bots',
          path.join(flutterRoot, 'dev', 'bots', 'test', 'bazel_test.dart'),
        ),
        '//dev/bots:test_bazel_test',
      );
    });

    test('refuses a file outside the package', () {
      expect(
        () => bazelTestTarget(
          'packages/flutter_tools',
          'packages/flutter/test/widgets/binding_test.dart',
        ),
        throwsArgumentError,
      );
      expect(() => bazelTestTarget('dev/bots', 'dev/bots/test/fixture.json'), throwsArgumentError);
    });
  });

  group('bazelPackageOf', () {
    test("is the label's package", () {
      expect(bazelPackageOf('//packages/flutter_tools:general_shard'), 'packages/flutter_tools');
      expect(bazelPackageOf('//:framework_tests_impeller'), '');
      expect(() => bazelPackageOf('packages/flutter_tools:general_shard'), throwsArgumentError);
      expect(() => bazelPackageOf('//packages/flutter_tools'), throwsArgumentError);
    });
  });

  group('bazelCoversStep', () {
    // What build_tests asks of the build shard for two of its projects, and
    // what the shard has: no Linux build of platform_channel.
    const helloWorld = <String>[
      '//packages/flutter_tools:build_examples_hello_world_apk',
      '//packages/flutter_tools:build_examples_hello_world_linux',
    ];
    const platformChannel = <String>[
      '//packages/flutter_tools:build_examples_platform_channel_apk',
      '//packages/flutter_tools:build_examples_platform_channel_linux',
    ];
    const available = <String>{
      '//packages/flutter_tools:build_examples_hello_world_apk',
      '//packages/flutter_tools:build_examples_hello_world_linux',
      '//packages/flutter_tools:build_examples_platform_channel_apk',
    };

    test('a step runs under Bazel when the suite has every test of it', () {
      expect(bazelCoversStep(helloWorld, available), isTrue);
      expect(bazelCoversStep(<String>[helloWorld.first], available), isTrue);
    });

    test('a step runs as without --bazel, whole, when the suite lacks one of its tests', () {
      expect(bazelCoversStep(platformChannel, available), isFalse);
      expect(bazelCoversStep(<String>[platformChannel.last], available), isFalse);
      expect(bazelCoversStep(helloWorld, const <String>{}), isFalse);
    });

    test('a step with no test runs as without --bazel', () {
      expect(bazelCoversStep(const <String>[], available), isFalse);
      expect(bazelCoversStep(const <String>[], null), isFalse);
    });

    test('a dry run, which queries nothing, takes the suite to have every test', () {
      expect(bazelCoversStep(platformChannel, null), isTrue);
    });
  });

  group('bazelSuiteSlice', () {
    // Nine batches, as a query gives them: in no order.
    const batches = <String>[
      '//packages/flutter/test/widgets:web_canvaskit_2',
      '//packages/flutter/test:web_canvaskit_0',
      '//packages/flutter/test/animation:web_canvaskit_0',
      '//packages/flutter/test/material:web_canvaskit_1',
      '//packages/flutter/test/widgets:web_canvaskit_0',
      '//packages/flutter/test/material:web_canvaskit_0',
      '//packages/flutter/test/widgets:web_canvaskit_3',
      '//packages/flutter/test/widgets:web_canvaskit_1',
      '//packages/flutter/test/cupertino:web_canvaskit_0',
    ];

    test('a subshard takes every nth test of the sorted labels, from its own', () {
      expect(bazelSuiteSlice(batches, index: 1, total: 4), <String>[
        '//packages/flutter/test/animation:web_canvaskit_0',
        '//packages/flutter/test/widgets:web_canvaskit_0',
        '//packages/flutter/test:web_canvaskit_0',
      ]);
      expect(bazelSuiteSlice(batches, index: 4, total: 4), <String>[
        '//packages/flutter/test/material:web_canvaskit_1',
        '//packages/flutter/test/widgets:web_canvaskit_3',
      ]);
    });

    test('the subshards share out the suite: every test once', () {
      for (final total in <int>[1, 2, 8, 9, 12]) {
        final taken = <String>[
          for (var index = 1; index <= total; index += 1)
            ...bazelSuiteSlice(batches, index: index, total: total),
        ];
        expect(taken..sort(), batches.toList()..sort(), reason: '$total subshards');
      }
      // More subshards than tests: the last ones run nothing.
      expect(bazelSuiteSlice(batches, index: 12, total: 12), isEmpty);
    });

    test('refuses a subshard that is not one', () {
      expect(() => bazelSuiteSlice(batches, index: 0, total: 8), throwsArgumentError);
      expect(() => bazelSuiteSlice(batches, index: 9, total: 8), throwsArgumentError);
    });

    test('bazelFilesWithoutBatch names the files of a directory the suite does not know', () {
      // What a query of the batches' files prints: a file of a package, one
      // in a directory below a package, one of the parent package.
      const batchFiles = <String>[
        '//packages/flutter/test/animation:curves_test.dart',
        '//packages/flutter/test/material:cupertino/adaptive_test.dart',
        '//packages/flutter/test:dart/browser_environment_test.dart',
        'Loading: 0 packages loaded',
      ];
      expect(
        bazelFilesWithoutBatch(
          <String>[
            path.join('test', 'newcomer', 'second_test.dart'),
            path.join('test', 'animation', 'curves_test.dart'),
            path.join('test', 'dart', 'browser_environment_test.dart'),
            path.join('test', 'material', 'cupertino', 'adaptive_test.dart'),
            path.join('test', 'newcomer', 'first_test.dart'),
          ],
          batchFiles,
          packageDirectory: path.join('packages', 'flutter'),
        ),
        <String>[
          path.join('test', 'newcomer', 'second_test.dart'),
          path.join('test', 'newcomer', 'first_test.dart'),
        ],
      );
      // The same file of another project is not that file.
      expect(
        bazelFilesWithoutBatch(
          <String>[path.join('test', 'animation', 'curves_test.dart')],
          batchFiles,
          packageDirectory: path.join('packages', 'flutter_test'),
        ),
        <String>[path.join('test', 'animation', 'curves_test.dart')],
      );
      expect(
        bazelFilesWithoutBatch(<String>[], batchFiles, packageDirectory: 'packages/flutter'),
        isEmpty,
      );
    });
  });

  group("the framework's tests in a browser", () {
    test('the batches leave out the files the web shards leave out', () {
      // packages/flutter/test/framework_tests.bzl deals every test file of a
      // directory into the batches but WEB_TEST_KNOWN_FAILURES, which is to
      // be run_web_tests.dart's list: a file there and not here would fail
      // its batch's compile, one here and not there would not run. (The
      // file's lines end as the checkout's do: with \r\n on a Windows bot.)
      final String macro = File(
        path.join('..', '..', 'packages', 'flutter', 'test', 'framework_tests.bzl'),
      ).readAsStringSync().replaceAll('\r\n', '\n');
      final Match list = RegExp(
        r'^WEB_TEST_KNOWN_FAILURES = \[\n(.*?)^\]',
        multiLine: true,
        dotAll: true,
      ).firstMatch(macro)!;
      final known = <String>[
        for (final Match file in RegExp('"([^"]+)"').allMatches(list.group(1)!)) file.group(1)!,
      ];
      expect(known..sort(), WebTestsSuite.kWebTestFileKnownFailures.toList()..sort());
    });
  });

  group('bazelSuiteParts', () {
    // The fifty parts, as a query gives them: in no order.
    final parts = <String>[
      for (var part = 50; part >= 1; part -= 1)
        '//packages/flutter_tools:web_long_running_${part.toString().padLeft(2, '0')}',
    ];

    test('gives the parts in the order of their numbers', () {
      late List<String> given;
      final List<String> taken = bazelSuiteParts(parts, (List<String> sorted) {
        given = sorted;
        return sorted;
      });
      expect(taken, hasLength(50));
      expect(given.first, '//packages/flutter_tools:web_long_running_01');
      expect(given[9], '//packages/flutter_tools:web_long_running_10');
      expect(given.last, '//packages/flutter_tools:web_long_running_50');
    });

    test("a numbered subshard's share is the share of the runs it takes without --bazel", () {
      // The third of five subshards takes the 21st to the 30th of fifty runs
      // (selectTestsForSubShard, by which the shard cuts its runs), and the
      // 21st to the 30th part.
      final (int start, int end) = selectTestsForSubShard(
        testCount: 50,
        subShardIndex: 3,
        subShardCount: 5,
      );
      expect((start, end), (20, 30));
      final List<String> taken = bazelSuiteParts(
        parts,
        (List<String> sorted) => sorted.sublist(start, end),
      );
      expect(taken, <String>[
        for (var part = 21; part <= 30; part += 1)
          '//packages/flutter_tools:web_long_running_$part',
      ]);
    });
  });

  group("the long-running web shard's chromedriver and browser", () {
    test('the port is 4444 unless the variable names one', () {
      expect(WebTestsSuite.chromeDriverPort(<String, String>{}), 4444);
      expect(
        WebTestsSuite.chromeDriverPort(<String, String>{
          WebTestsSuite.kChromeDriverPortVariable: '4467',
        }),
        4467,
      );
    });

    test('flutter drive is told nothing by default', () {
      // Its own port, 4444, and the Chrome chromedriver finds.
      expect(WebTestsSuite.webDriverOptions(<String, String>{}), isEmpty);
      expect(
        WebTestsSuite.webDriverOptions(<String, String>{
          WebTestsSuite.kChromeDriverPortVariable: '4444',
          'CHROME_EXECUTABLE': '',
        }),
        isEmpty,
      );
    });

    test('flutter drive is told the port that is not its default', () {
      expect(
        WebTestsSuite.webDriverOptions(<String, String>{
          WebTestsSuite.kChromeDriverPortVariable: '4467',
        }),
        <String>['--driver-port=4467'],
      );
    });

    test('flutter drive is told the browser CHROME_EXECUTABLE names', () {
      expect(
        WebTestsSuite.webDriverOptions(<String, String>{'CHROME_EXECUTABLE': '/opt/pinned/chrome'}),
        <String>['--chrome-binary=/opt/pinned/chrome'],
      );
      expect(
        WebTestsSuite.webDriverOptions(<String, String>{
          WebTestsSuite.kChromeDriverPortVariable: '4467',
          'CHROME_EXECUTABLE': '/opt/pinned/chrome',
        }),
        <String>['--driver-port=4467', '--chrome-binary=/opt/pinned/chrome'],
      );
    });
  });

  group('retried', () {
    test('stops at the first attempt that succeeds, without a pause', () async {
      var attempts = 0;
      final slept = <Duration>[];
      final bool got = await retried(
        () async {
          attempts += 1;
          return true;
        },
        pauses: kBazelDownloadPauses,
        sleep: (Duration pause) async => slept.add(pause),
      );
      expect(got, isTrue);
      expect(attempts, 1);
      expect(slept, isEmpty);
    });

    test(
      'tries again after each pause, and tells of each failure another attempt follows',
      () async {
        var attempts = 0;
        final slept = <Duration>[];
        final heard = <String>[];
        final bool got = await retried(
          () async {
            attempts += 1;
            return attempts == 3;
          },
          pauses: const <Duration>[Duration(seconds: 1), Duration(seconds: 2)],
          onRetry: (int failures, Duration pause) => heard.add('$failures:${pause.inSeconds}'),
          sleep: (Duration pause) async => slept.add(pause),
        );
        expect(got, isTrue);
        expect(attempts, 3);
        expect(slept, const <Duration>[Duration(seconds: 1), Duration(seconds: 2)]);
        expect(heard, <String>['1:1', '2:2']);
      },
    );

    test('gives up after one attempt more than there are pauses', () async {
      var attempts = 0;
      final heard = <int>[];
      final bool got = await retried(
        () async {
          attempts += 1;
          return false;
        },
        pauses: const <Duration>[Duration(seconds: 1), Duration(seconds: 2)],
        onRetry: (int failures, Duration pause) => heard.add(failures),
        sleep: (Duration pause) async {},
      );
      expect(got, isFalse);
      expect(attempts, 3);
      // The last failure is not followed by an attempt, and is not told of.
      expect(heard, <int>[1, 2]);
    });

    test('makes one attempt where there is no pause', () async {
      var attempts = 0;
      final bool got = await retried(() async {
        attempts += 1;
        return false;
      }, pauses: const <Duration>[]);
      expect(got, isFalse);
      expect(attempts, 1);
    });

    test("a shard's downloads are tried three times", () {
      expect(kBazelDownloadPauses, hasLength(2));
    });
  });

  group('testFilesUnder', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('bazel_test.');
      for (final file in <String>[
        'test/b_test.dart',
        'test/a_test.dart',
        'test/nested/deep/c_test.dart',
        'test/helper.dart',
        'test_release/d_test.dart',
        'lib/e_test.dart',
      ]) {
        File(path.join(root.path, file))
          ..createSync(recursive: true)
          ..writeAsStringSync('');
      }
    });

    tearDown(() {
      root.deleteSync(recursive: true);
    });

    test('lists the test files under test/, sorted, relative to the root', () {
      expect(testFilesUnder(root.path), <String>[
        path.join('test', 'a_test.dart'),
        path.join('test', 'b_test.dart'),
        path.join('test', 'nested', 'deep', 'c_test.dart'),
      ]);
    });

    test('lists another directory', () {
      expect(testFilesUnder(root.path, 'test_release'), <String>[
        path.join('test_release', 'd_test.dart'),
      ]);
      expect(testFilesUnder(root.path, path.join('test', 'nested')), <String>[
        path.join('test', 'nested', 'deep', 'c_test.dart'),
      ]);
    });

    test('is empty for a directory that is not there', () {
      expect(testFilesUnder(root.path, 'integration_test'), isEmpty);
    });
  });

  group('bazelisk', () {
    test('has a release asset for each supported host', () {
      expect(bazeliskAssetName(Abi.linuxX64), 'bazelisk-linux-amd64');
      expect(bazeliskAssetName(Abi.linuxArm64), 'bazelisk-linux-arm64');
      expect(bazeliskAssetName(Abi.macosX64), 'bazelisk-darwin-amd64');
      expect(bazeliskAssetName(Abi.macosArm64), 'bazelisk-darwin-arm64');
      expect(() => bazeliskAssetName(Abi.windowsX64), throwsUnsupportedError);
    });

    test("is DEPS' version", () {
      // dev/bots is the working directory: `dart test` here, and
      // //dev/bots:tests under Bazel, with the root's DEPS among its data.
      final deps = File(path.join('..', '..', 'DEPS'));
      expect(deps.readAsStringSync(), contains("'version': 'version:3@$kBazeliskVersion'"));
    });
  });

  group('bazelRbeOptions', () {
    const none = <String, String>{};

    test('is --config=rbe on a Linux bot and nowhere else by default', () {
      expect(bazelRbeOptions(onBot: true, onLinux: true, environment: none), <String>[
        '--config=rbe',
      ]);
      expect(bazelRbeOptions(onBot: true, onLinux: false, environment: none), isEmpty);
      expect(bazelRbeOptions(onBot: false, onLinux: true, environment: none), isEmpty);
      expect(kBazelRbeOnBots, isTrue);
    });

    test('is switched off for a run by $kBazelRbeEnvironmentVariable', () {
      for (final no in <String>['0', 'false', 'no']) {
        expect(
          bazelRbeOptions(
            onBot: true,
            onLinux: true,
            environment: <String, String>{kBazelRbeEnvironmentVariable: no},
          ),
          isEmpty,
        );
      }
      expect(
        bazelRbeOptions(
          onBot: true,
          onLinux: true,
          environment: <String, String>{kBazelRbeEnvironmentVariable: '1'},
        ),
        <String>['--config=rbe'],
      );
    });

    test('follows --bazel-rbe and --no-bazel-rbe on a Linux host, bot or not', () {
      expect(bazelRbeOptions(onBot: true, onLinux: true, environment: none, rbe: false), isEmpty);
      expect(bazelRbeOptions(onBot: false, onLinux: true, environment: none, rbe: true), <String>[
        '--config=rbe',
      ]);
      // The flag outranks the environment; the host outranks the flag.
      expect(
        bazelRbeOptions(
          onBot: true,
          onLinux: true,
          environment: <String, String>{kBazelRbeEnvironmentVariable: '0'},
          rbe: true,
        ),
        <String>['--config=rbe'],
      );
      expect(bazelRbeOptions(onBot: true, onLinux: false, environment: none, rbe: true), isEmpty);
    });

    test('is what bazelTestOptions gives a bot', () {
      final List<String> options = bazelTestOptions();
      expect(options.contains('--config=rbe'), bazelRbeOptions().isNotEmpty);
      expect(options, contains('--config=prebuilt_engine'));
    });

    test('bazelTestOptions compares goldens off a bot, and in a presubmit that can reach Gold', () {
      final String? changelist = isLuci ? goldTryjobChangelist() : null;
      final List<String> options = bazelTestOptions();
      expect(
        options.contains('--no//build_defs/dart:golden_comparisons'),
        isLuci && changelist == null,
      );
      expect(
        options.where((String option) => option.startsWith('--repo_env=FLUTTER_GOLD_CHANGELIST=')),
        changelist == null ? isEmpty : <String>['--repo_env=FLUTTER_GOLD_CHANGELIST=$changelist'],
      );
      // A mismatch fails its test by default; where the images go to Gold
      // afterwards it passes, and the verdict is Gold's.
      expect(
        options.where((String option) => option.startsWith('--//build_defs/dart:golden_mismatch')),
        changelist == null ? isEmpty : <String>['--//build_defs/dart:golden_mismatch=pass'],
      );
    });
  });

  group('bazelBotCacheOptions', () {
    test("leaves a bot's shard without a disk cache and without the repo contents cache", () {
      expect(bazelBotCacheOptions(onBot: true), <String>[
        '--disk_cache=',
        '--repo_contents_cache=',
      ]);
      // A query and `bazel info` build nothing and take no disk cache option;
      // about the repositories they say what the test command says.
      expect(bazelBotCacheOptions(onBot: true, build: false), <String>['--repo_contents_cache=']);
    });

    test("leaves a developer's caches where the root .bazelrc puts them", () {
      expect(bazelBotCacheOptions(onBot: false), isEmpty);
      expect(bazelBotCacheOptions(onBot: false, build: false), isEmpty);
    });

    test('is what bazelTestOptions gives a bot', () {
      final List<String> options = bazelTestOptions();
      expect(
        options.where((String option) => option.startsWith('--disk_cache')),
        isLuci ? <String>['--disk_cache='] : isEmpty,
      );
      expect(options.contains('--repo_contents_cache='), isLuci);
    });
  });

  group('bazelEnvironment', () {
    test("gives a bot's Bazel commands a TMPDIR under Bazel's home", () {
      final String home = path.join('task', 'bazel_ci');
      expect(bazelEnvironment(onBot: true, home: home), <String, String>{
        'BAZELISK_HOME': path.join(home, 'bazelisk'),
        'TMPDIR': path.join(home, kBazelBotActionsTmp),
      });
    });

    test('puts that TMPDIR beside the output root, not around it', () {
      // What can write to its TMPDIR must not reach the output root, where
      // the repositories Bazel fetched are.
      const option = '--output_user_root=';
      final String outputRoot = bazelStartupOptions()
          .singleWhere((String startupOption) => startupOption.startsWith(option))
          .substring(option.length);
      final String tmp = bazelEnvironment(onBot: true)['TMPDIR']!;
      expect(path.dirname(tmp), path.dirname(outputRoot));
      expect(path.basename(tmp), isNot(path.basename(outputRoot)));
    });

    test("leaves a developer's TMPDIR as it is", () {
      expect(bazelEnvironment(onBot: false, home: 'home'), <String, String>{
        'BAZELISK_HOME': path.join('home', 'bazelisk'),
      });
    });

    test('follows the host by default', () {
      final Map<String, String> environment = bazelEnvironment();
      expect(environment['BAZELISK_HOME'], path.join(bazelHome(), 'bazelisk'));
      expect(environment.containsKey('TMPDIR'), isLuci);
    });

    test('bazelCommandEnvironment makes the TMPDIR it names', () {
      final Directory root = Directory.systemTemp.createTempSync('bazel_test.');
      try {
        final String home = path.join(root.path, 'bazel_ci');
        final Map<String, String> environment = bazelCommandEnvironment(onBot: true, home: home);
        expect(environment, bazelEnvironment(onBot: true, home: home));
        expect(Directory(environment['TMPDIR']!).existsSync(), isTrue);
        // A second command finds the directory there.
        expect(bazelCommandEnvironment(onBot: true, home: home), environment);

        // Off a bot there is none to make.
        final String developer = path.join(root.path, 'developer');
        expect(
          bazelCommandEnvironment(onBot: false, home: developer),
          bazelEnvironment(onBot: false, home: developer),
        );
        expect(Directory(developer).existsSync(), isFalse);
      } finally {
        root.deleteSync(recursive: true);
      }
    });
  });

  group('golden images for Flutter Gold', () {
    test('goldTryjobChangelist is the pull request of a presubmit that can reach Gold', () {
      const tryjob = <String, String>{
        'SWARMING_TASK_ID': '4ae997b50dfd4d11',
        'GOLDCTL': '/cache/goldctl',
        'GOLD_TRYJOB': 'refs/pull/196005/head',
        'GIT_BRANCH': 'master',
      };
      expect(goldTryjobChangelist(tryjob), '196005');
      expect(goldTryjobChangelist(<String, String>{...tryjob, 'GIT_BRANCH': 'main'}), '196005');
      // Off a bot; a bot without goldctl; post-submit; no branch.
      for (final String missing in tryjob.keys) {
        expect(
          goldTryjobChangelist(<String, String>{...tryjob}..remove(missing)),
          isNull,
          reason: 'without $missing',
        );
      }
      // A release branch's pull request; a ref that is no pull request's.
      expect(
        goldTryjobChangelist(<String, String>{...tryjob, 'GIT_BRANCH': 'flutter-3.44-candidate.0'}),
        isNull,
      );
      expect(
        goldTryjobChangelist(<String, String>{...tryjob, 'GOLD_TRYJOB': 'refs/heads/master'}),
        isNull,
      );
      expect(goldTryjobChangelist(<String, String>{}), isNull);
    });

    test("bazelGoldenImageGroups sends a browser's images apart, with its keys", () {
      const web = <String, String>{
        'FLUTTER_TEST_BROWSER': 'chrome',
        'FLUTTER_WEB_RENDERER': 'canvaskit',
      };
      const wasm = <String, String>{
        'FLUTTER_TEST_BROWSER': 'chrome',
        'FLUTTER_WEB_RENDERER': 'skwasm',
      };
      final List<(Map<String, String>, List<String>)> groups = bazelGoldenImageGroups(
        <String>[
          '//packages/flutter/test/widgets:web_skwasm_0',
          '//packages/flutter/test/widgets:text_test',
          '//packages/flutter/test/material:web_canvaskit_1',
          '//packages/flutter/test/material:web_canvaskit_0',
          '//packages/flutter/test/material:app_bar_test',
        ],
        <String, Map<String, String>>{
          '//packages/flutter/test/material:web_canvaskit_0': web,
          '//packages/flutter/test/material:web_canvaskit_1': web,
          '//packages/flutter/test/widgets:web_skwasm_0': wasm,
        },
      );
      expect(groups, hasLength(3));
      expect(groups[0].$1, isEmpty);
      expect(groups[0].$2, <String>[
        '//packages/flutter/test/material:app_bar_test',
        '//packages/flutter/test/widgets:text_test',
      ]);
      expect(groups[1].$1, web);
      expect(groups[1].$2, <String>[
        '//packages/flutter/test/material:web_canvaskit_0',
        '//packages/flutter/test/material:web_canvaskit_1',
      ]);
      expect(groups[2].$1, wasm);
      expect(groups[2].$2, <String>['//packages/flutter/test/widgets:web_skwasm_0']);
      // Nothing but VM tests: one sending, as it was.
      final List<(Map<String, String>, List<String>)> plain = bazelGoldenImageGroups(<String>[
        '//a:b',
        '//a:a',
      ], const <String, Map<String, String>>{});
      expect(plain, hasLength(1));
      expect(plain.single.$1, isEmpty);
      expect(plain.single.$2, <String>['//a:a', '//a:b']);
    });

    test('bazelGoldenImageDirectories are the directories of images a target left', () {
      final Directory logs = Directory.systemTemp.createTempSync('bazel_test.');
      try {
        String goldens(String target, [String? shard]) => path.joinAll(<String>[
          logs.path,
          'packages',
          'flutter',
          'test',
          'widgets',
          target,
          ?shard,
          'test.outputs',
          'goldens',
        ]);
        List<String> directories(String target) => <String>[
          for (final Directory directory in bazelGoldenImageDirectories(
            logs.path,
            '//packages/flutter/test/widgets:$target',
          ))
            directory.path,
        ];

        // A target that did not run, one that left its results alone, and one
        // whose directory holds no image.
        expect(directories('absent_test'), isEmpty);
        File(path.join(path.dirname(goldens('passing_test')), 'test_results.json'))
            .createSync(recursive: true);
        expect(directories('passing_test'), isEmpty);
        File(path.join(goldens('other_test'), 'notes.txt')).createSync(recursive: true);
        expect(directories('other_test'), isEmpty);

        // A target that failed an image, and one that left one under a
        // directory of the golden's name.
        File(path.join(goldens('failing_test'), 'widgets.a.png')).createSync(recursive: true);
        expect(directories('failing_test'), <String>[goldens('failing_test')]);
        File(path.join(goldens('nested_test'), 'widgets.b', 'c.png')).createSync(recursive: true);
        expect(directories('nested_test'), <String>[goldens('nested_test')]);

        // A sharded target: the shards that left an image, in shard order, of
        // the latest shard count.
        for (final shard in <String>['shard_3_of_3', 'shard_1_of_3', 'shard_1_of_2']) {
          File(path.join(goldens('sharded_test', shard), 'widgets.d.png'))
              .createSync(recursive: true);
        }
        Directory(goldens('sharded_test', 'shard_2_of_3')).createSync(recursive: true);
        expect(directories('sharded_test'), <String>[
          goldens('sharded_test', 'shard_1_of_3'),
          goldens('sharded_test', 'shard_3_of_3'),
        ]);
      } finally {
        logs.deleteSync(recursive: true);
      }
    });
  });

  group('the results of a run', () {
    test("bazelTestResultsFiles are the target's JSON reporter files under bazel-testlogs", () {
      final Directory logs = Directory.systemTemp.createTempSync('bazel_test.');
      try {
        // A target that left none; one that ran whole; one that ran as three
        // shards, of which the second left nothing, after an earlier run of
        // two whose directories stayed.
        expect(bazelTestResultsFiles(logs.path, '//packages/flutter_tools:test_a_test'), isEmpty);
        final String whole = path.join(
          logs.path,
          'packages',
          'flutter_tools',
          'test_general.shard_foo_test',
          'test.outputs',
          'test_results.json',
        );
        File(whole)
          ..createSync(recursive: true)
          ..writeAsStringSync('');
        expect(
          bazelTestResultsFiles(
            logs.path,
            '//packages/flutter_tools:test_general.shard_foo_test',
          ).map((File file) => file.path),
          <String>[whole],
        );
        String shard(int index) => path.join(
          logs.path,
          'something_test',
          'shard_${index}_of_3',
          'test.outputs',
          'test_results.json',
        );
        for (final index in <int>[3, 1]) {
          File(shard(index))
            ..createSync(recursive: true)
            ..writeAsStringSync('');
        }
        Directory(path.dirname(path.dirname(shard(2)))).createSync(recursive: true);
        File(
            path.join(
              logs.path,
              'something_test',
              'shard_1_of_2',
              'test.outputs',
              'test_results.json',
            ),
          )
          ..createSync(recursive: true)
          ..writeAsStringSync('');
        expect(
          bazelTestResultsFiles(logs.path, '//:something_test').map((File file) => file.path),
          <String>[shard(1), shard(3)],
        );
      } finally {
        logs.deleteSync(recursive: true);
      }
    });

    // A JSON reporter file naming one suite at [suitePath].
    TestFileReporterResults resultsOf(Directory root, String suitePath) {
      final file = File(path.join(root.path, 'test_results.json'))
        ..writeAsStringSync(
          '{"protocolVersion":"0.1.1","runnerVersion":null,"pid":1,"type":"start","time":0}\n'
          '{"suite":{"id":0,"platform":"vm","path":"$suitePath"},"type":"suite","time":0}\n'
          '{"test":{"id":1,"name":"a test","suiteID":0,"groupIDs":[],"metadata":{"skip":false,"skipReason":null},"line":null,"column":null,"url":null},"type":"testStart","time":1}\n'
          '{"testID":1,"result":"success","skipped":false,"hidden":false,"type":"testDone","time":2}\n'
          '{"success":true,"type":"done","time":3}\n',
        );
      return TestFileReporterResults.fromFile(file);
    }

    test('bazelSuiteWorkingDirectory resolves a suite path against the package, then the root', () {
      final Directory root = Directory.systemTemp.createTempSync('bazel_test.');
      try {
        File(path.join(root.path, 'dev', 'bots', 'test', 'x_test.dart'))
          ..createSync(recursive: true)
          ..writeAsStringSync('');
        // A dart_test names its suite relative to its package directory.
        expect(
          bazelSuiteWorkingDirectory(
            '//dev/bots:test_x_test',
            resultsOf(root, 'test/x_test.dart'),
            root: root.path,
          ),
          path.join(root.path, 'dev', 'bots'),
        );
        // A flutter_test names its suite by its repository path.
        expect(
          bazelSuiteWorkingDirectory(
            '//dev/bots:test_x_test',
            resultsOf(root, 'dev/bots/test/x_test.dart'),
            root: root.path,
          ),
          root.path,
        );
        expect(
          bazelSuiteWorkingDirectory(
            '//dev/bots:test_x_test',
            resultsOf(root, '/absolute/elsewhere_test.dart'),
            root: root.path,
          ),
          isNull,
        );
      } finally {
        root.deleteSync(recursive: true);
      }
    });

    test('bazelSuiteRootDirectory is the runfiles root of a suite path under one', () {
      final Directory root = Directory.systemTemp.createTempSync('bazel_test.');
      try {
        // A flutter_tool_test: `flutter test` names its suite by absolute
        // path, in the runfiles tree of the sandbox.
        const runfiles =
            '/sandbox/7/execroot/_main/bazel-out/k8-fastbuild/bin/packages/flutter_tools/'
            'project_link_hook.launcher.sh.runfiles/_main';
        expect(
          bazelSuiteRootDirectory(
            resultsOf(root, '$runfiles/dev/integration_tests/link_hook/test/link_hook_test.dart'),
            root: root.path,
          ),
          runfiles,
        );
        expect(
          bazelSuiteRootDirectory(resultsOf(root, 'test/x_test.dart'), root: root.path),
          root.path,
        );
        expect(
          bazelSuiteRootDirectory(
            resultsOf(root, '/absolute/elsewhere_test.dart'),
            root: root.path,
          ),
          root.path,
        );
      } finally {
        root.deleteSync(recursive: true);
      }
    }, testOn: 'posix');

    test("bazelTestResults reads each target's file, names the module by the file", () {
      final Directory root = Directory.systemTemp.createTempSync('bazel_test.');
      try {
        final String testlogs = path.join(root.path, 'testlogs');
        File(path.join(root.path, 'dev', 'bots', 'test', 'x_test.dart'))
          ..createSync(recursive: true)
          ..writeAsStringSync('');
        // A dart_test's file (the suite relative to dev/bots) and a
        // flutter_test's (the suite by its repository path); a third target
        // left none.
        resultsOf(
          Directory(path.join(testlogs, 'dev', 'bots', 'test_x_test', 'test.outputs'))
            ..createSync(recursive: true),
          'test/x_test.dart',
        );
        resultsOf(
          Directory(
            path.join(testlogs, 'packages', 'flutter', 'test', 'widgets', 'y_test', 'test.outputs'),
          )..createSync(recursive: true),
          'packages/flutter/test/widgets/y_test.dart',
        );
        // A flutter_tool_test's file (the suite by its absolute path in the
        // test's runfiles tree).
        resultsOf(
          Directory(
            path.join(testlogs, 'packages', 'flutter_tools', 'project_link_hook', 'test.outputs'),
          )..createSync(recursive: true),
          '/sandbox/7/execroot/_main/bazel-out/k8-fastbuild/bin/packages/flutter_tools/'
          'project_link_hook.launcher.sh.runfiles/_main/'
          'dev/integration_tests/link_hook/test/link_hook_test.dart',
        );
        // A sharded target: a file per shard, each its own ordinal.
        for (final shard in <int>[1, 2]) {
          resultsOf(
            Directory(
              path.join(
                testlogs,
                'packages',
                'flutter',
                'test',
                'widgets',
                'w_test',
                'shard_${shard}_of_2',
                'test.outputs',
              ),
            )..createSync(recursive: true),
            'packages/flutter/test/widgets/w_test.dart',
          );
        }
        final BazelTestResults results = bazelTestResults(testlogs, <String>{
          '//dev/bots:test_x_test',
          '//packages/flutter/test/widgets:y_test',
          '//packages/flutter/test/widgets:w_test',
          '//packages/flutter/test/widgets:z_test',
          '//packages/flutter_tools:project_link_hook',
        }, root: root.path);
        expect(results.files, 5);
        expect(results.missing, 1);
        expect(results.results.map((LuciTestResult result) => result.testId.moduleName), <String>[
          'dev/bots/test/x_test.dart',
          'packages/flutter/test/widgets/w_test.dart',
          'packages/flutter/test/widgets/w_test.dart',
          'packages/flutter/test/widgets/y_test.dart',
          'dev/integration_tests/link_hook/test/link_hook_test.dart',
        ]);
        expect(results.results.map((LuciTestResult result) => result.status), everyElement('PASS'));
        expect(results.results.map((LuciTestResult result) => result.resultId), <String>[
          '0-0',
          '1-0',
          '2-0',
          '3-0',
          '4-0',
        ]);
      } finally {
        root.deleteSync(recursive: true);
      }
    });
  });
}
