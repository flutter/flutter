// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// See also dev/automated_tests/flutter_test/flutter_gold_test.dart

import 'dart:async';
import 'dart:convert';
import 'dart:io' hide Directory;
import 'dart:ui' as ui;

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_goldens/flutter_goldens.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as path;
import 'package:platform/platform.dart';
import 'package:process/process.dart';

import 'json_templates.dart';

// TODO(ianh): make sure all constructors order their arguments in a manner consistent with the defined parameter order

const String _kFlutterRoot = '/flutter';

// 1x1 transparent pixel
const List<int> _kTestPngBytes = <int>[
  137,
  80,
  78,
  71,
  13,
  10,
  26,
  10,
  0,
  0,
  0,
  13,
  73,
  72,
  68,
  82,
  0,
  0,
  0,
  1,
  0,
  0,
  0,
  1,
  8,
  6,
  0,
  0,
  0,
  31,
  21,
  196,
  137,
  0,
  0,
  0,
  11,
  73,
  68,
  65,
  84,
  120,
  1,
  99,
  97,
  0,
  2,
  0,
  0,
  25,
  0,
  5,
  144,
  240,
  54,
  245,
  0,
  0,
  0,
  0,
  73,
  69,
  78,
  68,
  174,
  66,
  96,
  130,
];

// The digest Flutter Gold gives [_kTestPngBytes]: the MD5 of its one pixel's
// four bytes, all zero.
const String _kTestPngDigest = 'f1d3ff8443297732862df21dc4e57262';

// 2x4 pixels of opaque RGB, each row stored with a different filter (sub,
// up, Paeth, average): (10, 20, 30) (40, 60, 90) / (1, 2, 3) (4, 5, 6) /
// (200, 100, 50) (7, 8, 9) / (11, 12, 13) (250, 251, 252).
const List<int> _kRgbPngBytes = <int>[
  137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0, 0, 4, 8, 2, 0, //
  0, 0, 43, 141, 121, 110, 0, 0, 0, 39, 73, 68, 65, 84, 120, 156, 1, 28, 0, 227, 255, 1, 10, 20,
  30, 30, 40, 60, 2, 247, 238, 229, 220, 201, 172, 4, 199, 98, 47, 63, 164, 215, 3, 167, 218, 244,
  241, 241, 241, 157, 223, 14, 62, 56, 95, 229, 253, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130,
];

// The MD5 of those eight pixels as RGBA with an alpha of 255.
const String _kRgbPngDigest = 'bb02127fa054fcb24314691b9063327a';

void main() {
  group('goldDigest', () {
    test('is the MD5 of the pixels as RGBA', () {
      expect(goldDigest(_kTestPngBytes), _kTestPngDigest);
      expect(goldDigest(Uint8List.fromList(_kTestPngBytes)), _kTestPngDigest);
    });

    test('undoes every row filter and gives an opaque image its alpha', () {
      expect(goldDigest(_kRgbPngBytes), _kRgbPngDigest);
    });

    test('rejects what is not a PNG image', () {
      expect(() => goldDigest(<int>[1, 2, 3]), throwsFormatException);
      expect(() => goldDigest(utf8.encode('not an image at all')), throwsFormatException);
      expect(
        () => goldDigest(_kTestPngBytes.sublist(0, _kTestPngBytes.length - 20)),
        throwsFormatException,
      );
    });

    test('rejects a PNG image it cannot decode', () {
      // Sixteen bits per sample, which the engine's encoder does not write.
      final deep = List<int>.of(_kTestPngBytes)..[24] = 16;
      expect(
        () => goldDigest(deep),
        throwsA(
          isA<FormatException>().having(
            (FormatException error) => error.message,
            'message',
            contains('16 bits per sample'),
          ),
        ),
      );
    });
  });

  group('SkiaGoldClient', () {
    test('web CanvasKit test', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'GOLDCTL': 'goldctl',
          'FLUTTER_ROOT': _kFlutterRoot,
          'FLUTTER_TEST_BROWSER': 'Chrome',
          'FLUTTER_WEB_RENDERER': 'canvaskit',
        },
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      final File goldenFile = fs.file('/workDirectory/temp/golden_file_test.png')
        ..createSync(recursive: true);

      const goldctlInvocation = RunInvocation(<String>[
        'goldctl',
        'imgtest',
        'add',
        '--work-dir',
        '/workDirectory/temp',
        '--test-name',
        'golden_file_test',
        '--png-file',
        '/workDirectory/temp/golden_file_test.png',
        '--passfail',
      ], null);
      process.processResults[goldctlInvocation] = ProcessResult(123, 0, '', '');

      expect(await skiaClient.imgtestAdd('golden_file_test.png', goldenFile), isTrue);
    });

    test('auth performs minimal work if already authorized', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );
      final File authFile = fs.file('/workDirectory/temp/auth_opt.json')
        ..createSync(recursive: true);
      authFile.writeAsStringSync(authTemplate());
      process.fallbackProcessResult = ProcessResult(123, 0, '', '');
      await skiaClient.auth();

      expect(process.workingDirectories, isEmpty);
    });

    test('gsutil is checked when authorization file is present', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );
      final File authFile = fs.file('/workDirectory/temp/auth_opt.json')
        ..createSync(recursive: true);
      authFile.writeAsStringSync(authTemplate(gsutil: true));
      expect(await skiaClient.clientIsAuthorized(), isFalse);
    });

    test('throws for error state from auth', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'GOLD_SERVICE_ACCOUNT': 'Service Account',
          'GOLDCTL': 'goldctl',
        },
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      process.fallbackProcessResult = ProcessResult(123, 1, 'Fallback failure', 'Fallback failure');

      expect(skiaClient.auth(), throwsException);
    });

    test('throws for error state from init', () {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot, 'GOLDCTL': 'goldctl'},
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      const gitInvocation = RunInvocation(<String>['git', 'rev-parse', 'HEAD'], '/flutter');
      const goldctlInvocation = RunInvocation(<String>[
        'goldctl',
        'imgtest',
        'init',
        '--instance',
        'flutter',
        '--work-dir',
        '/workDirectory/temp',
        '--commit',
        '12345678',
        '--keys-file',
        '/workDirectory/keys.json',
        '--failure-file',
        '/workDirectory/failures.json',
        '--passfail',
      ], null);
      process.processResults[gitInvocation] = ProcessResult(12345678, 0, '12345678', '');
      process.processResults[goldctlInvocation] = ProcessResult(
        123,
        1,
        'Expected failure',
        'Expected failure',
      );
      process.fallbackProcessResult = ProcessResult(123, 1, 'Fallback failure', 'Fallback failure');

      expect(skiaClient.imgtestInit(), throwsException);
    });

    test('Only calls init once', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot, 'GOLDCTL': 'goldctl'},
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      const gitInvocation = RunInvocation(<String>['git', 'rev-parse', 'HEAD'], '/flutter');
      const goldctlInvocation = RunInvocation(<String>[
        'goldctl',
        'imgtest',
        'init',
        '--instance',
        'flutter',
        '--work-dir',
        '/workDirectory/temp',
        '--commit',
        '1234',
        '--keys-file',
        '/workDirectory/keys.json',
        '--failure-file',
        '/workDirectory/failures.json',
        '--passfail',
      ], null);
      process.processResults[gitInvocation] = ProcessResult(1234, 0, '1234', '');
      process.processResults[goldctlInvocation] = ProcessResult(5678, 0, '5678', '');
      process.fallbackProcessResult = ProcessResult(123, 1, 'Fallback failure', 'Fallback failure');

      // First call
      await skiaClient.imgtestInit();

      // Remove fake process result.
      // If the init call is executed again, the fallback process will throw.
      process.processResults.remove(goldctlInvocation);

      // Second call
      await skiaClient.imgtestInit();
    });

    test('Only calls tryjob init once', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'GOLDCTL': 'goldctl',
          'SWARMING_TASK_ID': '4ae997b50dfd4d11',
          'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket.appspot.com/8885996262141582672',
          'GOLD_TRYJOB': 'refs/pull/49815/head',
        },
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      const gitInvocation = RunInvocation(<String>['git', 'rev-parse', 'HEAD'], '/flutter');
      const goldctlInvocation = RunInvocation(<String>[
        'goldctl',
        'imgtest',
        'init',
        '--instance',
        'flutter',
        '--work-dir',
        '/workDirectory/temp',
        '--commit',
        '1234',
        '--keys-file',
        '/workDirectory/keys.json',
        '--failure-file',
        '/workDirectory/failures.json',
        '--passfail',
        '--crs',
        'github',
        '--patchset_id',
        '1234',
        '--changelist',
        '49815',
        '--cis',
        'buildbucket',
        '--jobid',
        '8885996262141582672',
      ], null);
      process.processResults[gitInvocation] = ProcessResult(1234, 0, '1234', '');
      process.processResults[goldctlInvocation] = ProcessResult(5678, 0, '5678', '');
      process.fallbackProcessResult = ProcessResult(123, 1, 'Fallback failure', 'Fallback failure');

      // First call
      await skiaClient.tryjobInit();

      // Remove fake process result.
      // If the init call is executed again, the fallback process will throw.
      process.processResults.remove(goldctlInvocation);

      // Second call
      await skiaClient.tryjobInit();
    });

    test('throws for error state from imgtestAdd', () {
      final fs = MemoryFileSystem();
      final File goldenFile = fs.file('/workDirectory/temp/golden_file_test.png')
        ..createSync(recursive: true);
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot, 'GOLDCTL': 'goldctl'},
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );
      const goldctlInvocation = RunInvocation(<String>[
        'goldctl',
        'imgtest',
        'add',
        '--work-dir',
        '/workDirectory/temp',
        '--test-name',
        'golden_file_test',
        '--png-file',
        '/workDirectory/temp/golden_file_test.png',
        '--passfail',
      ], null);
      process.processResults[goldctlInvocation] = ProcessResult(
        123,
        1,
        'Expected failure',
        'Expected failure',
      );
      process.fallbackProcessResult = ProcessResult(123, 1, 'Fallback failure', 'Fallback failure');

      expect(skiaClient.imgtestAdd('golden_file_test', goldenFile), throwsException);
    });

    test('correctly inits tryjob for luci', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'GOLDCTL': 'goldctl',
          'SWARMING_TASK_ID': '4ae997b50dfd4d11',
          'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket.appspot.com/8885996262141582672',
          'GOLD_TRYJOB': 'refs/pull/49815/head',
        },
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      final List<String> ciArguments = skiaClient.getCIArguments();

      expect(
        ciArguments,
        equals(<String>[
          '--changelist',
          '49815',
          '--cis',
          'buildbucket',
          '--jobid',
          '8885996262141582672',
        ]),
      );
    });

    test('reads the tryjob ID from a LogDog prefix with a suffix', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'GOLDCTL': 'goldctl',
          'SWARMING_TASK_ID': '4ae997b50dfd4d11',
          'LOGDOG_STREAM_PREFIX':
              'buildbucket/cr-buildbucket/8885996262141582672/eb4bcd82f92d0185bef62ae80ef74f95',
          'GOLD_TRYJOB': 'refs/pull/49815/head',
        },
        operatingSystem: 'macos',
      );
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: FakeProcessManager(),
        platform: platform,
        httpClient: FakeHttpClient(),
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      expect(
        skiaClient.getCIArguments(),
        equals(<String>[
          '--changelist',
          '49815',
          '--cis',
          'buildbucket',
          '--jobid',
          '8885996262141582672',
        ]),
      );
    });

    test('throws when the LogDog prefix has no Buildbucket build ID', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'GOLDCTL': 'goldctl',
          'SWARMING_TASK_ID': '4ae997b50dfd4d11',
          'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket/eb4bcd82f92d0185bef62ae80ef74f95',
          'GOLD_TRYJOB': 'refs/pull/49815/head',
        },
        operatingSystem: 'macos',
      );
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: FakeProcessManager(),
        platform: platform,
        httpClient: FakeHttpClient(),
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      expect(
        skiaClient.getCIArguments,
        throwsA(
          isA<SkiaException>().having(
            (SkiaException error) => error.message,
            'message',
            contains('Could not find the Buildbucket build ID'),
          ),
        ),
      );
    });

    test('Creates traceID correctly', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'GOLDCTL': 'goldctl',
          'SWARMING_TASK_ID': '4ae997b50dfd4d11',
          'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket.appspot.com/8885996262141582672',
          'GOLD_TRYJOB': 'refs/pull/49815/head',
        },
        operatingSystem: 'linux',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      expect(skiaClient.getTraceID('flutter.golden.1'), equals('ae18c7a6aa48e0685525dfe8fdf79003'));
    });

    test('Creates traceID correctly - Browser', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'GOLDCTL': 'goldctl',
          'SWARMING_TASK_ID': '4ae997b50dfd4d11',
          'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket.appspot.com/8885996262141582672',
          'GOLD_TRYJOB': 'refs/pull/49815/head',
          'FLUTTER_TEST_BROWSER': 'chrome',
        },
        operatingSystem: 'linux',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );

      expect(skiaClient.getTraceID('flutter.golden.1'), equals('fe47bd22aa27a668eabe248d41dcf1af'));
    });

    test('Creates traceID correctly - locally', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );
      expect(skiaClient.getTraceID('flutter.golden.1'), equals('9968695b9ae78cdb77cbb2be621ca2d6'));
    });

    test('Creates traceID correctly - Browser locally - should defer to luci traceID', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'FLUTTER_TEST_BROWSER': 'chrome',
        },
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );
      final luciPlatform = FakePlatform(
        environment: <String, String>{
          'FLUTTER_ROOT': _kFlutterRoot,
          'GOLDCTL': 'goldctl',
          'SWARMING_TASK_ID': '4ae997b50dfd4d11',
          'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket.appspot.com/8885996262141582672',
          'GOLD_TRYJOB': 'refs/pull/49815/head',
          'FLUTTER_TEST_BROWSER': 'chrome',
        },
        operatingSystem: 'linux',
      );
      final luciClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: luciPlatform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );
      expect(
        skiaClient.getTraceID('flutter.golden.1'),
        equals(luciClient.getTraceID('flutter.golden.1')),
      );
    });

    test('throws for error state from imgtestAdd', () {
      final fs = MemoryFileSystem();
      final File goldenFile = fs.file('/workDirectory/temp/golden_file_test.png')
        ..createSync(recursive: true);
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot, 'GOLDCTL': 'goldctl'},
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );
      const goldctlInvocation = RunInvocation(<String>[
        'goldctl',
        'imgtest',
        'add',
        '--work-dir',
        '/workDirectory/temp',
        '--test-name',
        'golden_file_test',
        '--png-file',
        '/workDirectory/temp/golden_file_test.png',
        '--passfail',
      ], null);
      process.processResults[goldctlInvocation] = ProcessResult(
        123,
        1,
        'Expected failure',
        'Expected failure',
      );
      process.fallbackProcessResult = ProcessResult(123, 1, 'Fallback failure', 'Fallback failure');

      expect(
        skiaClient.imgtestAdd('golden_file_test', goldenFile),
        throwsA(
          isA<SkiaException>().having(
            (SkiaException error) => error.message,
            'message',
            contains('result-state.json'),
          ),
        ),
      );
    });

    test('throws for error state from tryjobAdd', () {
      final fs = MemoryFileSystem();
      final File goldenFile = fs.file('/workDirectory/temp/golden_file_test.png')
        ..createSync(recursive: true);
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot, 'GOLDCTL': 'goldctl'},
        operatingSystem: 'macos',
      );
      final process = FakeProcessManager();
      final fakeHttpClient = FakeHttpClient();
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
      final skiaClient = SkiaGoldClient(
        workDirectory,
        fs: fs,
        process: process,
        platform: platform,
        httpClient: fakeHttpClient,
        log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
      );
      const goldctlInvocation = RunInvocation(<String>[
        'goldctl',
        'imgtest',
        'add',
        '--work-dir',
        '/workDirectory/temp',
        '--test-name',
        'golden_file_test',
        '--png-file',
        '/workDirectory/temp/golden_file_test.png',
        '--passfail',
      ], null);
      process.processResults[goldctlInvocation] = ProcessResult(
        123,
        1,
        'Expected failure',
        'Expected failure',
      );
      process.fallbackProcessResult = ProcessResult(123, 1, 'Fallback failure', 'Fallback failure');
      expect(
        skiaClient.tryjobAdd('golden_file_test', goldenFile),
        throwsA(
          isA<SkiaException>().having(
            (SkiaException error) => error.message,
            'message',
            contains('result-state.json'),
          ),
        ),
      );
    });

    group('tryjobAddDirectory', () {
      late MemoryFileSystem fs;
      late FakeProcessManager process;
      late SkiaGoldClient skiaClient;
      late Directory images;

      setUp(() {
        fs = MemoryFileSystem();
        process = FakeProcessManager();
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        skiaClient = SkiaGoldClient(
          fs.directory('/workDirectory')..createSync(recursive: true),
          fs: fs,
          process: process,
          platform: FakePlatform(
            environment: <String, String>{
              'FLUTTER_ROOT': _kFlutterRoot,
              'GOLDCTL': 'goldctl',
              'SWARMING_TASK_ID': '4ae997b50dfd4d11',
              'LOGDOG_STREAM_PREFIX': 'buildbucket/cr-buildbucket.appspot.com/8885996262141582672',
              'GOLD_TRYJOB': 'refs/pull/49815/head',
            },
            operatingSystem: 'linux',
          ),
          httpClient: FakeHttpClient(),
          log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
        );
        images = fs.directory('/outputs/goldens')..createSync(recursive: true);
      });

      test('sends every image under the directory, named by its path', () async {
        // What a run left: two images, one under a directory of its name, and
        // a file that is no image.
        images.childFile('widgets.changed.png').writeAsBytesSync(_kTestPngBytes);
        images.childDirectory('material').childFile('new.png')
          ..createSync(recursive: true)
          ..writeAsBytesSync(_kTestPngBytes);
        images.childFile('notes.txt').writeAsStringSync('');

        RunInvocation add(String name, String file) => RunInvocation(<String>[
          'goldctl',
          'imgtest',
          'add',
          '--work-dir',
          '/workDirectory/temp',
          '--test-name',
          name,
          '--png-file',
          file,
        ], null);
        const untriaged =
            'Untriaged or negative image: https://flutter-gold.skia.org/detail?test=widgets.changed';
        process.processResults = <RunInvocation, ProcessResult>{
          const RunInvocation(<String>[
            'goldctl',
            'auth',
            '--work-dir',
            '/workDirectory/temp',
            '--luci',
          ], null): ProcessResult(
            1,
            0,
            '',
            '',
          ),
          const RunInvocation(<String>['git', 'rev-parse', 'HEAD'], '/flutter'): ProcessResult(
            1234,
            0,
            '1234',
            '',
          ),
          const RunInvocation(<String>[
            'goldctl',
            'imgtest',
            'init',
            '--instance',
            'flutter',
            '--work-dir',
            '/workDirectory/temp',
            '--commit',
            '1234',
            '--keys-file',
            '/workDirectory/keys.json',
            '--failure-file',
            '/workDirectory/failures.json',
            '--passfail',
            '--crs',
            'github',
            '--patchset_id',
            '1234',
            '--changelist',
            '49815',
            '--cis',
            'buildbucket',
            '--jobid',
            '8885996262141582672',
          ], null): ProcessResult(
            5678,
            0,
            '5678',
            '',
          ),
          add('material/new', '/outputs/goldens/material/new.png'): ProcessResult(2, 0, '', ''),
          add('widgets.changed', '/outputs/goldens/widgets.changed.png'): ProcessResult(
            3,
            1,
            untriaged,
            '',
          ),
        };

        expect(await skiaClient.tryjobAddDirectory(images), <String, String?>{
          'material/new': null,
          'widgets.changed': untriaged,
        });
        // The keys `flutter test` uploads a Linux image with.
        expect(
          json.decode(fs.file('/workDirectory/keys.json').readAsStringSync()),
          <String, Object?>{'Platform': 'linux', 'CI': 'luci'},
        );
      });

      test('runs nothing for a directory without an image', () async {
        images.childFile('notes.txt').writeAsStringSync('');
        // No process has a result: a call would fail the test.
        expect(await skiaClient.tryjobAddDirectory(images), isEmpty);
      });

      test('throws when an image cannot be sent', () {
        images.childFile('widgets.changed.png').writeAsBytesSync(_kTestPngBytes);
        process.fallbackProcessResult = ProcessResult(
          123,
          1,
          'Fallback failure',
          'Fallback failure',
        );
        expect(skiaClient.tryjobAddDirectory(images), throwsA(isA<SkiaException>()));
      });
    });

    group('Request Handling', () {
      test('image bytes are processed properly', () async {
        const expectation = '55109a4bed52acc780530f7a9aeff6c0';
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        final process = FakeProcessManager();
        final fakeHttpClient = FakeHttpClient();
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
        final skiaClient = SkiaGoldClient(
          workDirectory,
          fs: fs,
          process: process,
          platform: platform,
          httpClient: fakeHttpClient,
          log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
        );
        final Uri imageUrl = Uri.parse('https://flutter-gold.skia.org/img/images/$expectation.png');
        final fakeImageRequest = FakeHttpClientRequest();
        final fakeImageResponse = FakeHttpImageResponse(imageResponseTemplate());

        fakeHttpClient.request = fakeImageRequest;
        fakeImageRequest.response = fakeImageResponse;

        final List<int> masterBytes = await skiaClient.getImageBytes(expectation);

        expect(fakeHttpClient.lastUri, imageUrl);
        expect(masterBytes, equals(_kTestPngBytes));
      });

      test('image bytes are cached to local disk and reused', () async {
        const expectation = '55109a4bed52acc780530f7a9aeff6c0';
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        final process = FakeProcessManager();
        final fakeHttpClient = FakeHttpClient();
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory workDirectory = fs.directory('/workDirectory')..createSync(recursive: true);
        final skiaClient = SkiaGoldClient(
          workDirectory,
          fs: fs,
          process: process,
          platform: platform,
          httpClient: fakeHttpClient,
          log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
        );
        final fakeImageRequest = FakeHttpClientRequest();
        final fakeImageResponse = FakeHttpImageResponse(imageResponseTemplate());
        fakeHttpClient.request = fakeImageRequest;
        fakeImageRequest.response = fakeImageResponse;

        // First call fetches from network and caches to disk
        final List<int> firstBytes = await skiaClient.getImageBytes(expectation);
        expect(firstBytes, equals(_kTestPngBytes));

        final File cachedFile = fs.file(
          '$_kFlutterRoot/.dart_tool/flutter_goldens_cache/baselines/$expectation.png',
        );
        expect(cachedFile.existsSync(), isTrue);
        expect(cachedFile.readAsBytesSync(), equals(_kTestPngBytes));

        // Second call reads directly from disk without hitting httpClient
        fakeHttpClient.request = FakeHttpClientRequest(); // Not configured to respond
        final List<int> secondBytes = await skiaClient.getImageBytes(expectation);
        expect(secondBytes, equals(_kTestPngBytes));
      });
    });
  });

  group('FlutterGoldenFileComparator', () {
    test('calculates the basedir correctly from defaultComparator for local testing', () async {
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
        operatingSystem: 'macos',
      );
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final defaultComparator = FakeLocalFileComparator();
      final Directory flutterRoot = fs.directory(platform.environment['FLUTTER_ROOT'])
        ..createSync(recursive: true);
      defaultComparator.basedir = flutterRoot.childDirectory('baz').uri;
      final Directory basedir = FlutterGoldenFileComparator.getBaseDirectory(
        defaultComparator,
        platform: platform,
        fs: fs,
      );
      expect(basedir.uri, fs.directory('/flutter/bin/cache/pkg/skia_goldens/baz').uri);
    });

    test('ignores version number', () {
      final log = <String>[];
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
        operatingSystem: 'macos',
      );
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      final Directory basedir = fs.directory('flutter/test/library/')..createSync(recursive: true);
      final FlutterGoldenFileComparator comparator = FlutterPostSubmitFileComparator(
        basedir.uri,
        FakeSkiaGoldClient(),
        fs: fs,
        platform: platform,
        log: log.add,
      );
      final Uri key = comparator.getTestUri(Uri.parse('foo.png'), 1);
      expect(key, Uri.parse('foo.png'));
      expect(log, isEmpty);
    });

    test('adds namePrefix', () async {
      final log = <String>[];
      final fs = MemoryFileSystem();
      final platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
        operatingSystem: 'macos',
      );
      fs.directory(_kFlutterRoot).createSync(recursive: true);
      const libraryName = 'sidedishes';
      const namePrefix = 'tomatosalad';
      const fileName = 'lettuce.png';
      final fakeSkiaClient = FakeSkiaGoldClient();
      final Directory basedir = fs.directory('flutter/test/$libraryName/')
        ..createSync(recursive: true);
      final FlutterGoldenFileComparator comparator = FlutterPostSubmitFileComparator(
        basedir.uri,
        fakeSkiaClient,
        fs: fs,
        platform: platform,
        namePrefix: namePrefix,
        log: log.add,
      );
      await comparator.compare(Uint8List.fromList(_kTestPngBytes), Uri.parse(fileName));
      expect(fakeSkiaClient.testNames.single, '$namePrefix.$libraryName.$fileName');
      expect(log, isEmpty);
    });

    group('Post-Submit', () {
      test('asserts .png format', () async {
        final log = <String>[];
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient();
        final FlutterGoldenFileComparator comparator = FlutterPostSubmitFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: platform,
          log: log.add,
        );
        await expectLater(
          () async {
            return comparator.compare(
              Uint8List.fromList(_kTestPngBytes),
              Uri.parse('flutter.golden_test.1'),
            );
          },
          throwsA(
            isA<AssertionError>().having(
              (AssertionError error) => error.toString(),
              'description',
              contains(
                'Golden files in the Flutter framework must end with the file '
                'extension .png.',
              ),
            ),
          ),
        );
        expect(log, isEmpty);
      });

      test('calls init during compare', () {
        final log = <String>[];
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient();
        final FlutterGoldenFileComparator comparator = FlutterPostSubmitFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: platform,
          log: log.add,
        );
        expect(fakeSkiaClient.initCalls, 0);
        comparator.compare(
          Uint8List.fromList(_kTestPngBytes),
          Uri.parse('flutter.golden_test.1.png'),
        );
        expect(fakeSkiaClient.initCalls, 1);
        expect(log, isEmpty);
      });

      test('does not call init in during construction', () {
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient();
        expect(fakeSkiaClient.initCalls, 0);
        FlutterPostSubmitFileComparator.fromLocalFileComparator(
          localFileComparator: LocalFileComparator(Uri.parse('/test'), pathStyle: path.Style.posix),
          platform: platform,
          goldens: fakeSkiaClient,
          log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
          fs: fs,
          process: FakeProcessManager(),
          httpClient: FakeHttpClient(),
        );
        expect(fakeSkiaClient.initCalls, 0);
      });

      test('reports a failure as a TestFailure', () async {
        final log = <String>[];
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final FlutterGoldenFileComparator comparator = FlutterPostSubmitFileComparator(
          basedir.uri,
          ThrowsOnImgTestAddSkiaClient(
            message: 'Skia Gold received an unapproved image in post-submit',
          ),
          fs: fs,
          platform: platform,
          log: log.add,
        );
        await expectLater(
          () async {
            return comparator.compare(
              Uint8List.fromList(_kTestPngBytes),
              Uri.parse('flutter.golden_test.1.png'),
            );
          },
          throwsA(
            isA<TestFailure>().having(
              (TestFailure error) => error.toString(),
              'description',
              contains('Skia Gold received an unapproved image in post-submit'),
            ),
          ),
        );
        expect(log, isEmpty);
      });
    });

    group('Pre-Submit', () {
      test('asserts .png format', () async {
        final log = <String>[];
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient();
        final FlutterGoldenFileComparator comparator = FlutterPreSubmitFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: platform,
          log: log.add,
        );
        await expectLater(
          () async {
            return comparator.compare(
              Uint8List.fromList(_kTestPngBytes),
              Uri.parse('flutter.golden_test.1'),
            );
          },
          throwsA(
            isA<AssertionError>().having(
              (AssertionError error) => error.toString(),
              'description',
              contains(
                'Golden files in the Flutter framework must end with the file '
                'extension .png.',
              ),
            ),
          ),
        );
        expect(log, isEmpty);
      });

      test('calls init during compare', () {
        final log = <String>[];
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient();
        final FlutterGoldenFileComparator comparator = FlutterPreSubmitFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: platform,
          log: log.add,
        );
        expect(fakeSkiaClient.tryInitCalls, 0);
        comparator.compare(
          Uint8List.fromList(_kTestPngBytes),
          Uri.parse('flutter.golden_test.1.png'),
        );
        expect(fakeSkiaClient.tryInitCalls, 1);
        expect(log, isEmpty);
      });

      test('does not call init in during construction', () {
        final fs = MemoryFileSystem();
        final platform = FakePlatform(
          environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
          operatingSystem: 'macos',
        );
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient();
        expect(fakeSkiaClient.tryInitCalls, 0);
        FlutterPostSubmitFileComparator.fromLocalFileComparator(
          localFileComparator: LocalFileComparator(Uri.parse('/test'), pathStyle: path.Style.posix),
          platform: platform,
          goldens: fakeSkiaClient,
          log: (String message) => fail('skia gold client printed unexpected output: "$message"'),
          fs: fs,
          process: FakeProcessManager(),
          httpClient: FakeHttpClient(),
        );
        expect(fakeSkiaClient.tryInitCalls, 0);
      });
    });

    group('Local', () {
      test('asserts .png format', () async {
        final log = <String>[];
        final fs = MemoryFileSystem();
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient();
        final FlutterGoldenFileComparator comparator = FlutterLocalFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: FakePlatform(
            environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
            operatingSystem: 'macos',
          ),
          log: log.add,
        );
        const hash = '55109a4bed52acc780530f7a9aeff6c0';
        fakeSkiaClient.expectationForTestValues['flutter.golden_test.1'] = hash;
        fakeSkiaClient.imageBytesValues[hash] = _kTestPngBytes;
        fakeSkiaClient.cleanTestNameValues['library.flutter.golden_test.1.png'] =
            'flutter.golden_test.1';
        await expectLater(
          () async {
            return comparator.compare(
              Uint8List.fromList(_kTestPngBytes),
              Uri.parse('flutter.golden_test.1'),
            );
          },
          throwsA(
            isA<AssertionError>().having(
              (AssertionError error) => error.toString(),
              'description',
              contains(
                'Golden files in the Flutter framework must end with the file '
                'extension .png.',
              ),
            ),
          ),
        );
        expect(log, isEmpty);
      });

      test('passes when bytes match', () async {
        final log = <String>[];
        final fs = MemoryFileSystem();
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient();
        final FlutterGoldenFileComparator comparator = FlutterLocalFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: FakePlatform(
            environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
            operatingSystem: 'macos',
          ),
          log: log.add,
        );
        const hash = '55109a4bed52acc780530f7a9aeff6c0';
        fakeSkiaClient.expectationForTestValues['flutter.golden_test.1'] = hash;
        fakeSkiaClient.imageBytesValues[hash] = _kTestPngBytes;
        fakeSkiaClient.cleanTestNameValues['library.flutter.golden_test.1.png'] =
            'flutter.golden_test.1';
        expect(
          await comparator.compare(
            Uint8List.fromList(_kTestPngBytes),
            Uri.parse('flutter.golden_test.1.png'),
          ),
          isTrue,
        );
        expect(log, isEmpty);
      });

      test(
        'returns FlutterSkippingGoldenFileComparator when network connection is unavailable',
        () async {
          final fs = MemoryFileSystem();
          final platform = FakePlatform(
            environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
            operatingSystem: 'macos',
          );
          fs.directory(_kFlutterRoot).createSync(recursive: true);
          final fakeSkiaClient = FakeSkiaGoldClient();

          const hash = '55109a4bed52acc780530f7a9aeff6c0';
          fakeSkiaClient.expectationForTestValues['flutter.golden_test.1'] = hash;
          fakeSkiaClient.imageBytesValues[hash] = _kTestPngBytes;
          fakeSkiaClient.cleanTestNameValues['library.flutter.golden_test.1.png'] =
              'flutter.golden_test.1';
          final fakeDirectory = FakeDirectory();
          fakeDirectory.existsSyncValue = true;
          fakeDirectory.uri = Uri.parse('/flutter');

          fakeSkiaClient.getExpectationForTestThrowable = const OSError("Can't reach Gold");
          final FlutterGoldenFileComparator comparator1 =
              await FlutterLocalFileComparator.fromLocalFileComparator(
                localFileComparator: LocalFileComparator(
                  Uri.parse('/test'),
                  pathStyle: path.Style.posix,
                ),
                platform: platform,
                goldens: fakeSkiaClient,
                baseDirectory: fakeDirectory,
                log: (String message) =>
                    fail('skia gold client printed unexpected output: "$message"'),
                fs: fs,
                process: FakeProcessManager(),
                httpClient: FakeHttpClient(),
              );
          expect(comparator1.runtimeType, FlutterSkippingFileComparator);

          fakeSkiaClient.getExpectationForTestThrowable = const SocketException("Can't reach Gold");
          final FlutterGoldenFileComparator comparator2 =
              await FlutterLocalFileComparator.fromLocalFileComparator(
                localFileComparator: LocalFileComparator(
                  Uri.parse('/test'),
                  pathStyle: path.Style.posix,
                ),
                platform: platform,
                goldens: fakeSkiaClient,
                baseDirectory: fakeDirectory,
                log: (String message) =>
                    fail('skia gold client printed unexpected output: "$message"'),
                fs: fs,
                process: FakeProcessManager(),
                httpClient: FakeHttpClient(),
              );
          expect(comparator2.runtimeType, FlutterSkippingFileComparator);

          fakeSkiaClient.getExpectationForTestThrowable = const FormatException("Can't reach Gold");
          final FlutterGoldenFileComparator comparator3 =
              await FlutterLocalFileComparator.fromLocalFileComparator(
                localFileComparator: LocalFileComparator(
                  Uri.parse('/test'),
                  pathStyle: path.Style.posix,
                ),
                platform: platform,
                goldens: fakeSkiaClient,
                baseDirectory: fakeDirectory,
                log: (String message) =>
                    fail('skia gold client printed unexpected output: "$message"'),
                fs: fs,
                process: FakeProcessManager(),
                httpClient: FakeHttpClient(),
              );
          expect(comparator3.runtimeType, FlutterSkippingFileComparator);

          // reset property or it will carry on to other tests
          fakeSkiaClient.getExpectationForTestThrowable = null;
        },
      );

      test('passes with fuzzy pixel difference in browser test', () async {
        final log = <String>[];
        final fs = MemoryFileSystem();
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient()..isBrowserTestValue = true;
        final FlutterGoldenFileComparator comparator = FlutterLocalFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: FakePlatform(
            environment: <String, String>{
              'FLUTTER_ROOT': _kFlutterRoot,
              'FLUTTER_TEST_BROWSER': 'chrome',
            },
            operatingSystem: 'macos',
          ),
          log: log.add,
        );

        // 4x4 images (16 pixels)
        // Master: all white (255, 255, 255, 255)
        final masterRgba = List<int>.filled(4 * 4 * 4, 255);
        final Uint8List masterBytes = await _createPngFromRgba(masterRgba, 4, 4);

        // Test: pixel at (0, 0) has color delta of 15 (250, 250, 250, 255), within tolerance
        final testRgba = List<int>.from(masterRgba);
        testRgba[0] = 250;
        testRgba[1] = 250;
        testRgba[2] = 250;
        final Uint8List testBytes = await _createPngFromRgba(testRgba, 4, 4);

        const hash = '55109a4bed52acc780530f7a9aeff6c0';
        fakeSkiaClient.expectationForTestValues['library.flutter.golden_test.1'] = hash;
        fakeSkiaClient.imageBytesValues[hash] = masterBytes;
        fakeSkiaClient.cleanTestNameValues['library.flutter.golden_test.1.png'] =
            'library.flutter.golden_test.1';

        expect(await comparator.compare(testBytes, Uri.parse('flutter.golden_test.1.png')), isTrue);
        expect(log, isEmpty);
      });

      test('passes with 3x3 neighborhood pixel shift in browser test', () async {
        final log = <String>[];
        final fs = MemoryFileSystem();
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient()..isBrowserTestValue = true;
        final FlutterGoldenFileComparator comparator = FlutterLocalFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: FakePlatform(
            environment: <String, String>{
              'FLUTTER_ROOT': _kFlutterRoot,
              'FLUTTER_TEST_BROWSER': 'chrome',
            },
            operatingSystem: 'macos',
          ),
          log: log.add,
        );

        // 4x4 master image: all white except (0, 1) is red (255, 0, 0, 255)
        final masterRgba = List<int>.filled(4 * 4 * 4, 255);
        const int masterRedOffset = (1 * 4 + 0) * 4;
        masterRgba[masterRedOffset] = 255;

        masterRgba[masterRedOffset + 1] = 0;
        masterRgba[masterRedOffset + 2] = 0;
        masterRgba[masterRedOffset + 3] = 255;
        final Uint8List masterBytes = await _createPngFromRgba(masterRgba, 4, 4);

        // 4x4 test image: all white except (0, 0) is red (neighbor of (0, 1))
        final testRgba = List<int>.filled(4 * 4 * 4, 255);
        testRgba[0] = 255;
        testRgba[1] = 0;
        testRgba[2] = 0;
        testRgba[3] = 255;
        final Uint8List testBytes = await _createPngFromRgba(testRgba, 4, 4);

        const hash = '55109a4bed52acc780530f7a9aeff6c0';
        fakeSkiaClient.expectationForTestValues['library.flutter.golden_test.1'] = hash;
        fakeSkiaClient.imageBytesValues[hash] = masterBytes;
        fakeSkiaClient.cleanTestNameValues['library.flutter.golden_test.1.png'] =
            'library.flutter.golden_test.1';

        expect(await comparator.compare(testBytes, Uri.parse('flutter.golden_test.1.png')), isTrue);
        expect(log, isEmpty);
      });

      test('fails and outputs multimodal diff artifacts when exceeding fuzzy tolerance in browser test', () async {
        final log = <String>[];
        final fs = MemoryFileSystem();
        fs.directory(_kFlutterRoot).createSync(recursive: true);
        final Directory basedir = fs.directory('flutter/test/library/')
          ..createSync(recursive: true);
        final fakeSkiaClient = FakeSkiaGoldClient()..isBrowserTestValue = true;
        final FlutterGoldenFileComparator comparator = FlutterLocalFileComparator(
          basedir.uri,
          fakeSkiaClient,
          fs: fs,
          platform: FakePlatform(
            environment: <String, String>{
              'FLUTTER_ROOT': _kFlutterRoot,
              'FLUTTER_TEST_BROWSER': 'chrome',
            },
            operatingSystem: 'macos',
          ),
          log: log.add,
        );

        // 4x4 master image: all white
        final masterRgba = List<int>.filled(4 * 4 * 4, 255);
        final Uint8List masterBytes = await _createPngFromRgba(masterRgba, 4, 4);

        // 4x4 test image: 3 pixels completely black (3/16 = 18.75% > 10%)
        final testRgba = List<int>.filled(4 * 4 * 4, 255);
        for (var p = 0; p < 3; p += 1) {
          testRgba[p * 4] = 0;
          testRgba[p * 4 + 1] = 0;
          testRgba[p * 4 + 2] = 0;
          testRgba[p * 4 + 3] = 255;
        }
        final Uint8List testBytes = await _createPngFromRgba(testRgba, 4, 4);

        const hash = '55109a4bed52acc780530f7a9aeff6c0';
        fakeSkiaClient.expectationForTestValues['library.flutter.golden_test.1'] = hash;
        fakeSkiaClient.imageBytesValues[hash] = masterBytes;
        fakeSkiaClient.cleanTestNameValues['library.flutter.golden_test.1.png'] =
            'library.flutter.golden_test.1';

        await expectLater(
          () => comparator.compare(testBytes, Uri.parse('flutter.golden_test.1.png')),
          throwsA(
            isA<FlutterError>().having(
              (FlutterError error) => error.message,
              'message',
              allOf(
                contains('Golden comparison failed for test "library.flutter.golden_test.1.png"'),
                contains('Pixel difference: 18.75% (3 / 16 pixels differed, max allowed: 10.0%)'),
                contains(
                  'actual:   file:///flutter/.dart_tool/flutter_goldens_cache/failures/library.flutter.golden_test.1/actual.png',
                ),
                contains(
                  'expected: file:///flutter/.dart_tool/flutter_goldens_cache/failures/library.flutter.golden_test.1/expected.png',
                ),
                contains(
                  'diff:     file:///flutter/.dart_tool/flutter_goldens_cache/failures/library.flutter.golden_test.1/diff.png',
                ),
              ),
            ),
          ),
        );

        final File actual = fs.file(
          '$_kFlutterRoot/.dart_tool/flutter_goldens_cache/failures/library.flutter.golden_test.1/actual.png',
        );
        final File expected = fs.file(
          '$_kFlutterRoot/.dart_tool/flutter_goldens_cache/failures/library.flutter.golden_test.1/expected.png',
        );
        final File diff = fs.file(
          '$_kFlutterRoot/.dart_tool/flutter_goldens_cache/failures/library.flutter.golden_test.1/diff.png',
        );

        expect(actual.existsSync(), isTrue);
        expect(expected.existsSync(), isTrue);
        expect(diff.existsSync(), isTrue);
        expect(actual.readAsBytesSync(), equals(testBytes));
        expect(expected.readAsBytesSync(), equals(masterBytes));
        expect(diff.readAsBytesSync(), isNotEmpty);
      });
    });

    group('Offline', () {
      late MemoryFileSystem fs;
      late List<String> log;
      late Directory basedir;
      late FakeSkiaGoldClient fakeSkiaClient;

      FlutterOfflineFileComparator comparatorFor(
        Map<String, Set<String>> expectations, {
        Directory? failures,
        String? failuresLocation,
        bool passMismatches = false,
      }) {
        return FlutterOfflineFileComparator(
          basedir.uri,
          fakeSkiaClient,
          expectations,
          failures: failures,
          failuresLocation: failuresLocation,
          passMismatches: passMismatches,
          fs: fs,
          platform: FakePlatform(
            environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot},
            operatingSystem: 'linux',
          ),
          log: log.add,
        );
      }

      setUp(() {
        fs = MemoryFileSystem();
        log = <String>[];
        basedir = fs.directory('flutter/test/library/')..createSync(recursive: true);
        fakeSkiaClient = FakeSkiaGoldClient();
        fakeSkiaClient.cleanTestNameValues['library.flutter.golden_test.1.png'] =
            'library.flutter.golden_test.1';
      });

      test('is chosen when the environment names expectations', () {
        expect(
          FlutterOfflineFileComparator.isForEnvironment(
            FakePlatform(
              environment: <String, String>{'FLUTTER_GOLD_EXPECTATIONS': '/expectations.json'},
            ),
          ),
          isTrue,
        );
        expect(
          FlutterOfflineFileComparator.isForEnvironment(
            FakePlatform(environment: <String, String>{'FLUTTER_GOLD_EXPECTATIONS': ''}),
          ),
          isFalse,
        );
        expect(
          FlutterOfflineFileComparator.isForEnvironment(
            FakePlatform(environment: <String, String>{'FLUTTER_ROOT': _kFlutterRoot}),
          ),
          isFalse,
        );
      });

      test('passes an image whose digest Gold holds as positive', () async {
        final FlutterOfflineFileComparator comparator = comparatorFor(<String, Set<String>>{
          'library.flutter.golden_test.1': <String>{'0123', _kTestPngDigest},
        });
        expect(
          await comparator.compare(
            Uint8List.fromList(_kTestPngBytes),
            Uri.parse('flutter.golden_test.1.png'),
          ),
          isTrue,
        );
        expect(log, isEmpty);
        expect(basedir.childDirectory('failures').existsSync(), isFalse);
      });

      test('fails an image that is none of the positive ones, and writes it out', () async {
        final Directory failures = fs.directory('/outputs/goldens');
        final FlutterOfflineFileComparator comparator = comparatorFor(<String, Set<String>>{
          'library.flutter.golden_test.1': <String>{_kTestPngDigest},
        }, failures: failures);
        await expectLater(
          () => comparator.compare(
            Uint8List.fromList(_kRgbPngBytes),
            Uri.parse('flutter.golden_test.1.png'),
          ),
          throwsA(
            isA<FlutterError>().having(
              (FlutterError error) => error.toString(),
              'description',
              allOf(
                contains('Golden "library.flutter.golden_test.1.png"'),
                contains('Its digest is $_kRgbPngDigest'),
                contains('1 positive digest for the test'),
                contains('https://flutter-gold.skia.org/img/images/$_kTestPngDigest.png'),
                contains('/outputs/goldens/library.flutter.golden_test.1.png'),
              ),
            ),
          ),
        );
        expect(
          failures.childFile('library.flutter.golden_test.1.png').readAsBytesSync(),
          equals(_kRgbPngBytes),
        );
      });

      test(
        'passes an image that is none of the positive ones when told to, and writes it out',
        () async {
          final Directory failures = fs.directory('/outputs/goldens');
          final FlutterOfflineFileComparator comparator = comparatorFor(
            <String, Set<String>>{
              'library.flutter.golden_test.1': <String>{_kTestPngDigest},
            },
            failures: failures,
            failuresLocation: 'testlogs/library/test.outputs/goldens',
            passMismatches: true,
          );
          expect(
            await comparator.compare(
              Uint8List.fromList(_kRgbPngBytes),
              Uri.parse('flutter.golden_test.1.png'),
            ),
            isTrue,
          );
          expect(
            log.single,
            allOf(
              contains('Golden "library.flutter.golden_test.1.png"'),
              contains('the image is not one that Flutter Gold accepts for this test'),
              contains('Its digest is $_kRgbPngDigest'),
              contains(
                'The image was written to '
                'testlogs/library/test.outputs/goldens/library.flutter.golden_test.1.png',
              ),
              contains('The comparison passes: this run leaves the verdict to Flutter Gold.'),
            ),
          );
          expect(
            failures.childFile('library.flutter.golden_test.1.png').readAsBytesSync(),
            equals(_kRgbPngBytes),
          );
        },
      );

      test('passes an accepted image without a note or a file when mismatches pass', () async {
        final Directory failures = fs.directory('/outputs/goldens');
        final FlutterOfflineFileComparator comparator = comparatorFor(
          <String, Set<String>>{
            'library.flutter.golden_test.1': <String>{_kTestPngDigest},
          },
          failures: failures,
          passMismatches: true,
        );
        expect(
          await comparator.compare(
            Uint8List.fromList(_kTestPngBytes),
            Uri.parse('flutter.golden_test.1.png'),
          ),
          isTrue,
        );
        expect(log, isEmpty);
        expect(failures.existsSync(), isFalse);
      });

      test('names the place the runner will leave the image in, when told one', () async {
        final Directory failures = fs.directory('/sandbox/123/outputs/goldens');
        final FlutterOfflineFileComparator comparator = comparatorFor(
          <String, Set<String>>{
            'library.flutter.golden_test.1': <String>{_kTestPngDigest},
          },
          failures: failures,
          failuresLocation: 'testlogs/library/test.outputs/goldens',
        );
        await expectLater(
          () => comparator.compare(
            Uint8List.fromList(_kRgbPngBytes),
            Uri.parse('flutter.golden_test.1.png'),
          ),
          throwsA(
            isA<FlutterError>().having(
              (FlutterError error) => error.toString(),
              'description',
              allOf(
                contains(
                  'The image was written to '
                  'testlogs/library/test.outputs/goldens/library.flutter.golden_test.1.png',
                ),
                isNot(contains('/sandbox/123')),
              ),
            ),
          ),
        );
        // Written where the test can write, whatever the message says.
        expect(failures.childFile('library.flutter.golden_test.1.png').existsSync(), isTrue);
      });

      test('passes a test Gold has no expectations for, and writes its image out', () async {
        final FlutterOfflineFileComparator comparator = comparatorFor(<String, Set<String>>{
          'library.another_test': <String>{_kTestPngDigest},
        });
        expect(
          await comparator.compare(
            Uint8List.fromList(_kRgbPngBytes),
            Uri.parse('flutter.golden_test.1.png'),
          ),
          isTrue,
        );
        expect(log.single, contains('No expectations of Flutter Gold were given to this run'));
        expect(log.single, contains('library.flutter.golden_test.1.png'));
        expect(
          basedir
              .childDirectory('failures')
              .childFile('library.flutter.golden_test.1.png')
              .readAsBytesSync(),
          equals(_kRgbPngBytes),
        );
      });

      test('reads the positive digests of a response of Gold', () {
        final File file = fs.file('/expectations.json')
          ..writeAsStringSync(
            json.encode(<String, Object?>{
              'primary': <String, Object?>{
                'library.flutter.golden_test.1': <String, String>{
                  'aaaa': 'positive',
                  'bbbb': 'negative',
                  'cccc': 'positive',
                },
                'library.another_test': <String, String>{'dddd': 'negative'},
              },
            }),
          );
        expect(FlutterOfflineFileComparator.readExpectations(file), <String, Set<String>>{
          'library.flutter.golden_test.1': <String>{'aaaa', 'cccc'},
          'library.another_test': <String>{},
        });
      });

      test('rejects a file that is not a response of Gold', () {
        final File file = fs.file('/expectations.json')..writeAsStringSync('["positive"]');
        expect(() => FlutterOfflineFileComparator.readExpectations(file), throwsFormatException);
        file.writeAsStringSync('{"digest": "aaaa"}');
        expect(() => FlutterOfflineFileComparator.readExpectations(file), throwsFormatException);
      });

      test('takes the expectations and the failures directory from the environment', () async {
        fs
            .file('/expectations.json')
            .writeAsStringSync(
              json.encode(<String, Object?>{
                'primary': <String, Object?>{
                  'library.flutter.golden_test.1': <String, String>{'aaaa': 'positive'},
                },
              }),
            );
        final defaultComparator = FakeLocalFileComparator()..basedir = basedir.uri;
        final FlutterOfflineFileComparator comparator =
            FlutterOfflineFileComparator.fromLocalFileComparator(
              localFileComparator: defaultComparator,
              platform: FakePlatform(
                environment: <String, String>{
                  'FLUTTER_GOLD_EXPECTATIONS': '/expectations.json',
                  'FLUTTER_GOLD_FAILURES': '/outputs/goldens',
                  'FLUTTER_GOLD_FAILURES_LOCATION': 'testlogs/outputs/goldens',
                },
                operatingSystem: 'linux',
              ),
              log: log.add,
              fs: fs,
              process: FakeProcessManager(),
              httpClient: FakeHttpClient(),
            );
        expect(comparator.basedir, basedir.uri);
        expect(comparator.failures!.path, '/outputs/goldens');
        expect(comparator.failuresLocation, 'testlogs/outputs/goldens');
        expect(comparator.passMismatches, isFalse);
        expect(comparator.expectations, <String, Set<String>>{
          'library.flutter.golden_test.1': <String>{'aaaa'},
        });
        // The names are the client's, as with every other comparator.
        await expectLater(
          () => comparator.compare(
            Uint8List.fromList(_kTestPngBytes),
            Uri.parse('flutter.golden_test.1.png'),
          ),
          throwsA(isA<FlutterError>()),
        );
        expect(fs.file('/outputs/goldens/library.flutter.golden_test.1.png').existsSync(), isTrue);
      });

      test('takes what an image Gold does not accept does from the environment', () async {
        fs
            .file('/expectations.json')
            .writeAsStringSync(
              json.encode(<String, Object?>{
                'primary': <String, Object?>{
                  'library.flutter.golden_test.1': <String, String>{'aaaa': 'positive'},
                },
              }),
            );
        final defaultComparator = FakeLocalFileComparator()..basedir = basedir.uri;
        FlutterOfflineFileComparator comparatorWith(String? mismatch) {
          return FlutterOfflineFileComparator.fromLocalFileComparator(
            localFileComparator: defaultComparator,
            platform: FakePlatform(
              environment: <String, String>{
                'FLUTTER_GOLD_EXPECTATIONS': '/expectations.json',
                'FLUTTER_GOLD_FAILURES': '/outputs/goldens',
                'FLUTTER_GOLD_MISMATCH': ?mismatch,
              },
              operatingSystem: 'linux',
            ),
            log: log.add,
            fs: fs,
            process: FakeProcessManager(),
            httpClient: FakeHttpClient(),
          );
        }

        expect(comparatorWith(null).passMismatches, isFalse);
        expect(comparatorWith('').passMismatches, isFalse);
        expect(comparatorWith('fail').passMismatches, isFalse);
        expect(comparatorWith('pass').passMismatches, isTrue);
        expect(
          () => comparatorWith('yes'),
          throwsA(
            isA<ArgumentError>().having(
              (ArgumentError error) => error.toString(),
              'description',
              allOf(contains('FLUTTER_GOLD_MISMATCH'), contains('must be "fail" or "pass"')),
            ),
          ),
        );

        // With `pass` the image that would have failed passes, and is written out.
        expect(
          await comparatorWith('pass')
              .compare(Uint8List.fromList(_kTestPngBytes), Uri.parse('flutter.golden_test.1.png')),
          isTrue,
        );
        expect(log.single, contains('The comparison passes'));
        expect(fs.file('/outputs/goldens/library.flutter.golden_test.1.png').existsSync(), isTrue);
      });
    });
  });
}

/// Helper that encodes a raw list of [rgbaPixels] of dimensions [width] x [height]
/// into PNG-formatted bytes for golden comparison test verification.
Future<Uint8List> _createPngFromRgba(List<int> rgbaPixels, int width, int height) async {
  final byteData = ByteData(rgbaPixels.length);
  for (var i = 0; i < rgbaPixels.length; i += 1) {
    byteData.setUint8(i, rgbaPixels[i]);
  }
  final completer = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    byteData.buffer.asUint8List(),
    width,
    height,
    ui.PixelFormat.rgba8888,
    completer.complete,
  );
  final ui.Image image = await completer.future;
  final ByteData? pngBytes = await image.toByteData(format: ui.ImageByteFormat.png);
  final Uint8List result = pngBytes!.buffer.asUint8List();
  image.dispose();
  return result;
}

@immutable
class RunInvocation {
  const RunInvocation(this.command, this.workingDirectory);

  final List<String> command;
  final String? workingDirectory;

  @override
  int get hashCode => Object.hash(Object.hashAll(command), workingDirectory);

  bool _commandEquals(List<String> other) {
    if (other == command) {
      return true;
    }
    if (other.length != command.length) {
      return false;
    }
    for (var index = 0; index < other.length; index += 1) {
      if (other[index] != command[index]) {
        return false;
      }
    }
    return true;
  }

  @override
  bool operator ==(Object other) {
    if (other.runtimeType != runtimeType) {
      return false;
    }
    return other is RunInvocation &&
        _commandEquals(other.command) &&
        other.workingDirectory == workingDirectory;
  }

  @override
  String toString() => '$command ($workingDirectory)';
}

class FakeProcessManager extends Fake implements ProcessManager {
  Map<RunInvocation, ProcessResult> processResults = <RunInvocation, ProcessResult>{};

  /// Used if [processResults] does not contain a matching invocation.
  ProcessResult? fallbackProcessResult;

  final List<String?> workingDirectories = <String?>[];

  @override
  Future<ProcessResult> run(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    Encoding? stdoutEncoding = systemEncoding,
    Encoding? stderrEncoding = systemEncoding,
  }) async {
    workingDirectories.add(workingDirectory);
    final ProcessResult? result =
        processResults[RunInvocation(command.cast<String>(), workingDirectory)];
    if (result == null && fallbackProcessResult == null) {
      printOnFailure(
        'ProcessManager.run was called with $command ($workingDirectory) unexpectedly - $processResults.',
      );
      fail('See above.');
    }
    return result ?? fallbackProcessResult!;
  }
}

// See also dev/automated_tests/flutter_test/flutter_gold_test.dart
class FakeSkiaGoldClient extends Fake implements SkiaGoldClient {
  bool isBrowserTestValue = false;
  @override
  bool get isBrowserTest => isBrowserTestValue;

  Map<String, String> expectationForTestValues = <String, String>{};

  Exception? getExpectationForTestThrowable;
  @override
  Future<String> getExpectationForTest(String testName) async {
    if (getExpectationForTestThrowable != null) {
      throw getExpectationForTestThrowable!;
    }
    return expectationForTestValues[testName] ?? '';
  }

  @override
  Future<void> auth() async {}

  final List<String> testNames = <String>[];

  int initCalls = 0;
  @override
  Future<void> imgtestInit() async => initCalls += 1;
  @override
  Future<bool> imgtestAdd(String testName, File goldenFile) async {
    testNames.add(testName);
    return true;
  }

  int tryInitCalls = 0;
  @override
  Future<void> tryjobInit() async => tryInitCalls += 1;
  @override
  Future<String?> tryjobAdd(String testName, File goldenFile) async => null;

  Map<String, List<int>> imageBytesValues = <String, List<int>>{};
  @override
  Future<List<int>> getImageBytes(String imageHash) async => imageBytesValues[imageHash]!;

  Map<String, String> cleanTestNameValues = <String, String>{};
  @override
  String cleanTestName(String fileName) => cleanTestNameValues[fileName] ?? '';
}

class ThrowsOnImgTestAddSkiaClient extends Fake implements SkiaGoldClient {
  ThrowsOnImgTestAddSkiaClient({required this.message});
  final String message;

  @override
  Future<void> imgtestInit() async {
    // Assume this function works.
  }

  @override
  Future<bool> imgtestAdd(String testName, File goldenFile) {
    throw SkiaException(message);
  }
}

class FakeLocalFileComparator extends Fake implements LocalFileComparator {
  @override
  late Uri basedir;
}

class FakeDirectory extends Fake implements Directory {
  late bool existsSyncValue;
  @override
  bool existsSync() => existsSyncValue;

  @override
  late Uri uri;
}

class FakeHttpClient extends Fake implements HttpClient {
  late Uri lastUri;
  late FakeHttpClientRequest request;

  @override
  Future<HttpClientRequest> getUrl(Uri url) async {
    lastUri = url;
    return request;
  }
}

class FakeHttpClientRequest extends Fake implements HttpClientRequest {
  late FakeHttpImageResponse response;

  @override
  Future<HttpClientResponse> close() async {
    return response;
  }
}

class FakeHttpImageResponse extends Fake implements HttpClientResponse {
  FakeHttpImageResponse(this.response);

  final List<List<int>> response;

  @override
  Future<void> forEach(void Function(List<int> element) action) async {
    response.forEach(action);
  }
}
