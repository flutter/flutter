// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:image/image.dart';
import 'package:path/path.dart' as p;
import 'package:skia_gold_client/skia_gold_client.dart';
import 'package:test/test.dart';

import '../../dev/send_screenshots.dart';

/// A client that records what it is asked to send.
class FakeSkiaGoldClient implements SkiaGoldClient {
  FakeSkiaGoldClient(
    this.set,
    this.lane, {
    this.refused = const <String>{},
    this.authorized = true,
  });

  final String set;
  final int lane;

  /// The screenshots Gold refuses.
  final Set<String> refused;
  final bool authorized;

  int authCalls = 0;
  final List<(String, String, int, double, int)> added = <(String, String, int, double, int)>[];

  @override
  Future<void> auth() async {
    authCalls += 1;
    if (!authorized) {
      throw SkiaGoldProcessError(
        command: const <String>['goldctl', 'auth'],
        stdout: '',
        stderr: 'no credentials',
        message: 'Skia Gold authorization failed.',
      );
    }
  }

  @override
  Future<void> addImg(
    String testName,
    File goldenFile, {
    double differentPixelsRate = 0.01,
    int pixelColorDelta = 0,
    required int screenshotSize,
  }) async {
    expect(authCalls, 1, reason: 'a client is authorized once, before it sends');
    if (refused.contains(testName)) {
      throw SkiaGoldProcessError(
        command: <String>['goldctl', 'imgtest', 'add', testName],
        stdout: 'Untriaged',
        stderr: '',
        message: 'Skia Gold received an unapproved image in post-submit testing.',
      );
    }
    added.add((testName, goldenFile.path, screenshotSize, differentPixelsRate, pixelColorDelta));
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Uint8List _png(List<List<int>> pixels, {int numChannels = 4}) {
  final image = Image(width: pixels.length, height: 1, numChannels: numChannels);
  for (var x = 0; x < pixels.length; x += 1) {
    final List<int> pixel = pixels[x];
    if (numChannels == 4) {
      image.setPixelRgba(x, 0, pixel[0], pixel[1], pixel[2], pixel[3]);
    } else {
      image.setPixelRgb(x, 0, pixel[0], pixel[1], pixel[2]);
    }
  }
  return encodePng(image);
}

void main() {
  late Directory temporary;

  setUp(() {
    temporary = Directory.systemTemp.createTempSync('send_screenshots_test.');
  });

  tearDown(() {
    temporary.deleteSync(recursive: true);
  });

  /// Writes a screenshot of [pixels] and its record as a test of [suite]
  /// leaves them; the record's file.
  File record(
    String suite,
    String test,
    String name,
    List<List<int>> pixels, {
    double differentPixelsRate = 0.1,
    int pixelColorDelta = 21,
  }) {
    final directory = Directory(p.join(temporary.path, suite, test, 'test.outputs', 'screenshots'))
      ..createSync(recursive: true);
    File(p.join(directory.path, name)).writeAsBytesSync(_png(pixels));
    return File(p.join(directory.path, '$name.json'))..writeAsStringSync(
      json.encode(<String, Object>{
        'name': name,
        'screenshotSize': pixels.length,
        'differentPixelsRate': differentPixelsRate,
        'pixelColorDelta': pixelColorDelta,
      }),
    );
  }

  String digestOf(List<List<int>> pixels) {
    return md5.convert(<int>[for (final List<int> pixel in pixels) ...pixel]).toString();
  }

  group('goldDigest', () {
    test('is the MD5 of the pixels as RGBA, row by row', () {
      const pixels = <List<int>>[
        <int>[1, 2, 3, 255],
        <int>[250, 251, 252, 255],
      ];
      expect(goldDigest(_png(pixels)), digestOf(pixels));
      // One opaque white pixel: the MD5 of ff ff ff ff.
      expect(
        goldDigest(
          _png(const <List<int>>[
            <int>[255, 255, 255, 255],
          ]),
        ),
        'a54f0041a9e15b050f25c463f1db7449',
      );
    });

    test('takes alpha as it is, not premultiplied', () {
      const pixels = <List<int>>[
        <int>[255, 0, 0, 128],
        <int>[10, 20, 30, 0],
      ];
      expect(goldDigest(_png(pixels)), digestOf(pixels));
    });

    test('takes an image without alpha as opaque', () {
      expect(
        goldDigest(
          _png(const <List<int>>[
            <int>[1, 2, 3],
            <int>[4, 5, 6],
          ], numChannels: 3),
        ),
        digestOf(const <List<int>>[
          <int>[1, 2, 3, 255],
          <int>[4, 5, 6, 255],
        ]),
      );
    });

    test('refuses what is not a PNG image', () {
      expect(
        () => goldDigest(Uint8List.fromList(utf8.encode('not an image'))),
        throwsFormatException,
      );
    });
  });

  group('RecordedScreenshot.read', () {
    test('reads what compareImage wrote beside a screenshot', () {
      final File file = record(
        'suite',
        'a_test',
        'picture.png',
        const <List<int>>[
          <int>[1, 2, 3, 255],
        ],
        differentPixelsRate: 0.25,
        pixelColorDelta: 6,
      );
      final screenshot = RecordedScreenshot.read(file);
      expect(screenshot.name, 'picture.png');
      expect(screenshot.file.path, p.join(file.parent.path, 'picture.png'));
      expect(screenshot.screenshotSize, 1);
      expect(screenshot.differentPixelsRate, 0.25);
      expect(screenshot.pixelColorDelta, 6);
    });

    test('takes a rate written as a whole number', () {
      final File file = record('suite', 'a_test', 'picture.png', const <List<int>>[
        <int>[1, 2, 3, 255],
      ]);
      file.writeAsStringSync(
        '{"name": "picture.png", "screenshotSize": 1, "differentPixelsRate": 1, "pixelColorDelta": 3}',
      );
      expect(RecordedScreenshot.read(file).differentPixelsRate, 1.0);
    });

    test('refuses a file that is no record, and a record without its screenshot', () {
      final File file = record('suite', 'a_test', 'picture.png', const <List<int>>[
        <int>[1, 2, 3, 255],
      ]);
      final String good = file.readAsStringSync();

      file.writeAsStringSync('{"name": "picture.png"}');
      expect(() => RecordedScreenshot.read(file), throwsFormatException);
      file.writeAsStringSync('not JSON');
      expect(() => RecordedScreenshot.read(file), throwsFormatException);

      file.writeAsStringSync(good);
      File(p.join(file.parent.path, 'picture.png')).deleteSync();
      expect(
        () => RecordedScreenshot.read(file),
        throwsA(
          isA<FormatException>().having(
            (FormatException error) => error.message,
            'message',
            contains('picture.png'),
          ),
        ),
      );
    });
  });

  group('recordedScreenshots', () {
    test("finds the records in the tests' outputs, in the order of their paths", () {
      const pixel = <List<int>>[
        <int>[1, 2, 3, 255],
      ];
      record('suite', 'b_test', 'second.png', pixel);
      record('suite', 'a_test', 'first.png', pixel);
      record('suite', p.join('nested', 'c_test'), 'third.png', pixel);
      // Not records: a JSON file elsewhere in a test's outputs, and a
      // screenshots directory that is not a test's.
      File(p.join(temporary.path, 'suite', 'a_test', 'test.outputs', 'results.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');
      File(p.join(temporary.path, 'suite', 'a_test', 'screenshots', 'stray.json'))
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');

      final List<RecordedScreenshot> screenshots = recordedScreenshots(
        Directory(p.join(temporary.path, 'suite')),
      );
      expect(screenshots.map((RecordedScreenshot screenshot) => screenshot.name), <String>[
        'first.png',
        'second.png',
        'third.png',
      ]);
    });

    test('is empty for a suite that left no outputs', () {
      expect(recordedScreenshots(Directory(p.join(temporary.path, 'no_such_suite'))), isEmpty);
    });
  });

  group('positiveDigests', () {
    test("are the digests of Skia Gold's expectations that are positive", () {
      final Object? expectations = json.decode('''
{"primary": {
  "engine.one": {"aaa": "positive", "bbb": "negative", "ccc": "positive"},
  "engine.two": {"ddd": "untriaged"},
  "other": {"eee": "positive"}
}}''');
      expect(positiveDigests(expectations), <String, Set<String>>{
        'engine.one': <String>{'aaa', 'ccc'},
        'engine.two': <String>{},
        'other': <String>{'eee'},
      });
    });

    test('refuses another response', () {
      expect(() => positiveDigests(json.decode('{"error": "x"}')), throwsFormatException);
      expect(() => positiveDigests(json.decode('[]')), throwsFormatException);
    });
  });

  test('keySetName is the values in the order of the keys, a true key by its name', () {
    expect(
      keySetName(const <String, String>{
        'Renderer': 'skwasm',
        'Browser': 'chrome',
        'Wasm': 'true',
        'Platform': 'linux',
        'CanvasKitVariant': 'chromium',
      }),
      'chrome-chromium-linux-skwasm-wasm',
    );
  });

  test("tryjobChangelist is the pull request of a presubmit's GOLD_TRYJOB", () {
    expect(
      tryjobChangelist(const <String, String>{'GOLD_TRYJOB': 'refs/pull/196005/head'}),
      '196005',
    );
    expect(tryjobChangelist(const <String, String>{'GOLD_TRYJOB': 'refs/heads/master'}), isNull);
    expect(tryjobChangelist(const <String, String>{}), isNull);
  });

  test('isMainBranchVersion tells the main branch from a release branch', () {
    expect(isMainBranchVersion('# A comment.\n\nnone\n'), isTrue);
    expect(isMainBranchVersion('# A comment.\n3.21\n'), isFalse);
    expect(isMainBranchVersion(''), isFalse);
  });

  test("releaseVersionFile is the engine's, found from a directory inside it", () {
    final engine = Directory(p.join(temporary.path, 'engine', 'src', 'flutter'));
    final package = Directory(p.join(engine.path, 'lib', 'web_ui'))..createSync(recursive: true);
    expect(releaseVersionFile(package), isNull);

    final file = File(p.join(engine.path, '.engine-release.version'))..writeAsStringSync('none\n');
    expect(releaseVersionFile(package)?.path, file.path);
    expect(releaseVersionFile(engine)?.path, file.path);
    expect(releaseVersionFile(temporary), isNull);
  });

  group('sendScreenshots', () {
    const keys = <String, String>{'Browser': 'chrome', 'Renderer': 'canvaskit'};
    const white = <List<int>>[
      <int>[255, 255, 255, 255],
    ];
    const black = <List<int>>[
      <int>[0, 0, 0, 255],
    ];
    late List<FakeSkiaGoldClient> clients;
    late StringBuffer log;

    setUp(() {
      clients = <FakeSkiaGoldClient>[];
      log = StringBuffer();
    });

    FakeSkiaGoldClient newClient(String set, Map<String, String> clientKeys, int lane) {
      expect(clientKeys, keys);
      final client = FakeSkiaGoldClient(set, lane);
      clients.add(client);
      return client;
    }

    Map<String, (Map<String, String>, List<RecordedScreenshot>)> recorded(int count) {
      return <String, (Map<String, String>, List<RecordedScreenshot>)>{
        'chrome-canvaskit': (
          keys,
          <RecordedScreenshot>[
            for (var index = 0; index < count; index += 1)
              RecordedScreenshot.read(
                record(
                  'suite',
                  'a_test',
                  'picture_$index.png',
                  index.isEven ? white : black,
                  differentPixelsRate: 0.5,
                  pixelColorDelta: index,
                ),
              ),
          ],
        ),
      };
    }

    test(
      'sends every screenshot with its parameters when nothing is known to be accepted',
      () async {
        final SendResult result = await sendScreenshots(
          recorded(3),
          newClient: newClient,
          accepted: null,
          log: log,
          lanes: 1,
        );
        expect(result.sent, 3);
        expect(result.accepted, 0);
        expect(result.failures, isEmpty);
        expect(clients, hasLength(1));
        expect(clients.single.set, 'chrome-canvaskit');
        expect(clients.single.added, <(String, String, int, double, int)>[
          for (var index = 0; index < 3; index += 1)
            (
              'picture_$index.png',
              p.join(
                temporary.path,
                'suite',
                'a_test',
                'test.outputs',
                'screenshots',
                'picture_$index.png',
              ),
              1,
              0.5,
              index,
            ),
        ]);
      },
    );

    test('does not send a screenshot whose image is accepted for its test', () async {
      final SendResult result = await sendScreenshots(
        recorded(4),
        newClient: newClient,
        accepted: <String, Set<String>>{
          // The white picture's digest, for two tests that drew white and
          // for one that drew black.
          'engine.picture_0': <String>{digestOf(white)},
          'engine.picture_2': <String>{'another', digestOf(white)},
          'engine.picture_1': <String>{digestOf(white)},
        },
        log: log,
        lanes: 1,
      );
      expect(result.accepted, 2);
      expect(result.sent, 2);
      expect(
        clients.single.added.map(((String, String, int, double, int) call) => call.$1),
        <String>['picture_1.png', 'picture_3.png'],
      );
    });

    test('makes no client for a set whose screenshots are all accepted', () async {
      final SendResult result = await sendScreenshots(
        recorded(1),
        newClient: newClient,
        accepted: <String, Set<String>>{
          'engine.picture_0': <String>{digestOf(white)},
        },
        log: log,
      );
      expect(result.accepted, 1);
      expect(result.sent, 0);
      expect(clients, isEmpty);
    });

    test('deals a set to several clients, each screenshot to one', () async {
      final SendResult result = await sendScreenshots(
        recorded(10),
        newClient: newClient,
        accepted: null,
        log: log,
      );
      expect(result.sent, 10);
      expect(clients.map((FakeSkiaGoldClient client) => client.lane), <int>[0, 1, 2, 3]);
      expect(
        <String>[
          for (final FakeSkiaGoldClient client in clients)
            for (final (String, String, int, double, int) call in client.added) call.$1,
        ]..sort(),
        <String>[for (var index = 0; index < 10; index += 1) 'picture_$index.png'],
      );
      // No more clients than screenshots.
      clients.clear();
      await sendScreenshots(recorded(2), newClient: newClient, accepted: null, log: log);
      expect(clients, hasLength(2));
    });

    test('sends nothing in a dry run, and says what it would send', () async {
      final SendResult result = await sendScreenshots(
        recorded(2),
        newClient: newClient,
        accepted: <String, Set<String>>{
          'engine.picture_0': <String>{digestOf(white)},
        },
        log: log,
        dryRun: true,
      );
      expect(result.sent, 1);
      expect(result.accepted, 1);
      expect(clients, isEmpty);
      expect(log.toString(), contains('would send picture_1.png'));
    });

    test('goes on after a screenshot Skia Gold refuses, and reports it', () async {
      final SendResult result = await sendScreenshots(
        recorded(3),
        newClient: (String set, Map<String, String> clientKeys, int lane) {
          final client = FakeSkiaGoldClient(set, lane, refused: const <String>{'picture_1.png'});
          clients.add(client);
          return client;
        },
        accepted: null,
        log: log,
        lanes: 1,
      );
      expect(result.sent, 2);
      expect(result.failures, hasLength(1));
      expect(result.failures.single, contains('picture_1.png'));
      expect(result.failures.single, contains('unapproved image'));
      expect(
        clients.single.added.map(((String, String, int, double, int) call) => call.$1),
        <String>['picture_0.png', 'picture_2.png'],
      );
    });

    test('reports a client that is not authorized, and sends nothing through it', () async {
      final SendResult result = await sendScreenshots(
        recorded(2),
        newClient: (String set, Map<String, String> clientKeys, int lane) {
          final client = FakeSkiaGoldClient(set, lane, authorized: false);
          clients.add(client);
          return client;
        },
        accepted: null,
        log: log,
        lanes: 1,
      );
      expect(result.sent, 0);
      expect(result.failures, hasLength(1));
      expect(result.failures.single, contains('authorization failed'));
      expect(clients.single.added, isEmpty);
    });
  });
}
