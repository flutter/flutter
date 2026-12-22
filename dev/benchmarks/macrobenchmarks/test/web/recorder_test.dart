// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:macrobenchmarks/src/web/recorder.dart';

// These mirror the recorder's defaults, so the tests assume no
// `BENCHMARK_MEASURED_SAMPLES` define is set.
const int _warmUpCount = 200;
const int _measuredCount = 100;

/// Warm-up magnitudes (0..199 µs) never overlap the measured ones.
Duration _warmUpDuration(int i) => Duration(microseconds: i);

/// Measured magnitudes are distinct per series and per index so ordering
/// and warm-up exclusion are both observable.
Duration _measuredDuration(int seriesOffset, int i) => Duration(microseconds: seriesOffset + i);

/// Feeds a [Profile] that uses automatic warm-up through `addDataPoint`,
/// interleaving a reported series and an unreported series.
Profile _autoProfile({
  void Function(Profile profile)? onCreate,
  void Function(int sampleIndex)? afterSample,
}) {
  final profile = Profile(name: 'bench_test');
  onCreate?.call(profile);
  for (var i = 0; i < _warmUpCount + _measuredCount; i += 1) {
    final bool warmUp = i < _warmUpCount;
    final int j = i - _warmUpCount;
    profile.addDataPoint(
      'drawFrameDuration',
      warmUp ? _warmUpDuration(i) : _measuredDuration(5000, j),
      reported: true,
    );
    profile.addDataPoint(
      'sceneBuildDuration',
      warmUp ? _warmUpDuration(i) : _measuredDuration(9000, j),
      reported: false,
    );
    afterSample?.call(i);
  }
  return profile;
}

const Set<String> _legacyKeys = <String>{
  'name',
  'scoreKeys',
  'drawFrameDuration.average',
  'drawFrameDuration.outlierAverage',
  'drawFrameDuration.outlierRatio',
  'drawFrameDuration.noise',
  'sceneBuildDuration.average',
  'sceneBuildDuration.outlierAverage',
  'sceneBuildDuration.outlierRatio',
  'sceneBuildDuration.noise',
};

/// The warm-up magnitudes recorded by [_autoProfile] for every series.
final List<double> _expectedWarmUpSamples = <double>[
  for (var i = 0; i < _warmUpCount; i += 1) i.toDouble(),
];

void main() {
  tearDown(() {
    Profile.phaseListener = null;
  });

  test('toJson without options emits exactly the legacy key set', () {
    // No phaseListener is set, so this also covers the warm-up switch
    // completing without one.
    final Profile profile = _autoProfile();
    expect(profile.isWarmingUp, isFalse);
    expect(profile.isRunning, isFalse);

    final Map<String, dynamic> json = profile.toJson();

    expect(json.keys.toSet(), _legacyKeys);
    expect(json['name'], 'bench_test');
    expect(json['scoreKeys'], <String>[
      'drawFrameDuration.average',
      'drawFrameDuration.outlierRatio',
    ]);
    expect(json['drawFrameDuration.average'], 5049.5);
    expect(json['sceneBuildDuration.average'], 9049.5);
  });

  test('toJson(reportSamples: true) adds measured and warm-up samples in order', () {
    final Profile profile = _autoProfile();

    final Map<String, dynamic> json = profile.toJson(reportSamples: true);

    expect(json.keys.toSet(), <String>{
      ..._legacyKeys,
      'drawFrameDuration.samples',
      'drawFrameDuration.warmUpSamples',
      'sceneBuildDuration.samples',
      'sceneBuildDuration.warmUpSamples',
    });
    expect(json['scoreKeys'], <String>[
      'drawFrameDuration.average',
      'drawFrameDuration.outlierRatio',
    ]);
    expect(json['drawFrameDuration.samples'], isA<List<double>>());
    expect(json['drawFrameDuration.samples'], <double>[
      for (var i = 0; i < _measuredCount; i += 1) 5000.0 + i,
    ]);
    expect(json['sceneBuildDuration.samples'], <double>[
      for (var i = 0; i < _measuredCount; i += 1) 9000.0 + i,
    ]);
    // Both the reported and the unreported series report their warm-up.
    expect(json['drawFrameDuration.warmUpSamples'], isA<List<double>>());
    expect(json['drawFrameDuration.warmUpSamples'], _expectedWarmUpSamples);
    expect(json['sceneBuildDuration.warmUpSamples'], isA<List<double>>());
    expect(json['sceneBuildDuration.warmUpSamples'], _expectedWarmUpSamples);
    // The aggregate statistics are unaffected by sample reporting.
    expect(json['drawFrameDuration.average'], 5049.5);
    expect(json['sceneBuildDuration.average'], 9049.5);
  });

  test('phaseListener fires once with measure at the automatic warm-up switch', () {
    final calls = <(String, BenchmarkPhase, bool)>[];
    late Profile profile;
    Profile.phaseListener = (String benchmarkName, BenchmarkPhase phase) {
      calls.add((benchmarkName, phase, profile.isWarmingUp));
    };
    final callsAfterSample = <int, int>{};
    _autoProfile(
      onCreate: (Profile created) => profile = created,
      afterSample: (int i) => callsAfterSample[i] = calls.length,
    );

    // Silent through warm-up, fires on the sample that ends warm-up, then
    // stays silent for every measured sample.
    expect(callsAfterSample[_warmUpCount - 2], 0);
    expect(callsAfterSample[_warmUpCount - 1], 1);
    expect(callsAfterSample[_warmUpCount + _measuredCount - 1], 1);
    expect(calls, <(String, BenchmarkPhase, bool)>[('bench_test', BenchmarkPhase.measure, false)]);
  });

  test('phaseListener fires once when stopWarmingUp is called manually', () {
    final calls = <(String, BenchmarkPhase)>[];
    Profile.phaseListener = (String benchmarkName, BenchmarkPhase phase) {
      calls.add((benchmarkName, phase));
    };
    final profile = Profile(name: 'custom_warm_up', useCustomWarmUp: true);
    profile.addDataPoint('frame', _warmUpDuration(1), reported: true);
    expect(calls, isEmpty);

    profile.stopWarmingUp();
    expect(profile.isWarmingUp, isFalse);
    expect(calls, <(String, BenchmarkPhase)>[('custom_warm_up', BenchmarkPhase.measure)]);

    expect(profile.stopWarmingUp, throwsStateError);
    expect(calls, <(String, BenchmarkPhase)>[('custom_warm_up', BenchmarkPhase.measure)]);
  });

  test('toJson(reportSamples: true) splits each series at its own warm-up and keeps outliers', () {
    final profile = Profile(name: 'custom_warm_up', useCustomWarmUp: true);
    for (var i = 0; i < 3; i += 1) {
      profile.addDataPoint('layout', _warmUpDuration(i), reported: true);
    }
    profile.addDataPoint('paint', _warmUpDuration(7), reported: false);
    profile.stopWarmingUp();
    final layoutMeasured = <double>[
      for (var i = 0; i < 10; i += 1)
        if (i == 4) 100000.0 else 1000.0,
    ];
    for (final value in layoutMeasured) {
      profile.addDataPoint('layout', Duration(microseconds: value.toInt()), reported: true);
    }
    profile.addDataPoint('paint', _measuredDuration(9000, 0), reported: false);
    profile.addDataPoint('paint', _measuredDuration(9000, 1), reported: false);
    profile.stopBenchmark();

    final Map<String, dynamic> json = profile.toJson(reportSamples: true);

    // The 100000 µs sample is classified as an outlier, yet it is still a
    // measured sample and is reported in place.
    expect(json['layout.outlierAverage'], 100000.0);
    expect(json['layout.average'], 1000.0);
    expect(json['layout.samples'], layoutMeasured);
    expect(json['paint.samples'], <double>[9000.0, 9001.0]);
    // Each series is split at its own warm-up boundary.
    expect(json['layout.warmUpSamples'], <double>[0.0, 1.0, 2.0]);
    expect(json['paint.warmUpSamples'], <double>[7.0]);
  });

  test('extraData is merged after samples and may override them', () {
    final Profile profile = _autoProfile();
    profile.extraData['drawFrameDuration.samples'] = 'overridden';
    profile.extraData['drawFrameDuration.warmUpSamples'] = 'overridden warm-up';
    profile.extraData['totalUploadedBytes'] = 42;

    final Map<String, dynamic> json = profile.toJson(reportSamples: true);

    expect(json['drawFrameDuration.samples'], 'overridden');
    expect(json['drawFrameDuration.warmUpSamples'], 'overridden warm-up');
    expect(json['totalUploadedBytes'], 42);
    expect(json['sceneBuildDuration.samples'], <double>[
      for (var i = 0; i < _measuredCount; i += 1) 9000.0 + i,
    ]);
    expect(json['sceneBuildDuration.warmUpSamples'], _expectedWarmUpSamples);
  });

  test('toJson(reportSamples: true) returns fresh lists and does not change the profile', () {
    final Profile profile = _autoProfile();
    final expectedSamples = <double>[for (var i = 0; i < _measuredCount; i += 1) 5000.0 + i];

    final Map<String, dynamic> first = profile.toJson(reportSamples: true);
    (first['drawFrameDuration.samples'] as List<double>).clear();
    (first['drawFrameDuration.warmUpSamples'] as List<double>).clear();

    expect(profile.extraData, isEmpty);
    expect(profile.toJson().keys.toSet(), _legacyKeys);
    final Map<String, dynamic> second = profile.toJson(reportSamples: true);
    expect(second['drawFrameDuration.samples'], expectedSamples);
    expect(second['drawFrameDuration.warmUpSamples'], _expectedWarmUpSamples);
    expect(second['drawFrameDuration.average'], 5049.5);
  });

  test('phaseListener is read at each warm-up switch, not when the profile is created', () {
    final replaced = <(String, BenchmarkPhase)>[];
    final current = <(String, BenchmarkPhase)>[];
    Profile.phaseListener = (String benchmarkName, BenchmarkPhase phase) {
      replaced.add((benchmarkName, phase));
    };
    final early = Profile(name: 'created_before_swap', useCustomWarmUp: true);
    Profile.phaseListener = (String benchmarkName, BenchmarkPhase phase) {
      current.add((benchmarkName, phase));
    };

    early.stopWarmingUp();
    _autoProfile();

    expect(replaced, isEmpty);
    expect(current, <(String, BenchmarkPhase)>[
      ('created_before_swap', BenchmarkPhase.measure),
      ('bench_test', BenchmarkPhase.measure),
    ]);
  });

  test('toJson without options with custom warm-up emits exactly legacy key set', () {
    final profile = Profile(name: 'custom_legacy', useCustomWarmUp: true);
    profile.addDataPoint('frame', _warmUpDuration(1), reported: true);
    profile.stopWarmingUp();
    profile.addDataPoint('frame', _measuredDuration(5000, 0), reported: true);
    profile.stopBenchmark();

    final Map<String, dynamic> json = profile.toJson();
    expect(json.containsKey('frame.samples'), isFalse);
    expect(json.keys.toSet(), <String>{
      'name',
      'scoreKeys',
      'frame.average',
      'frame.outlierAverage',
      'frame.outlierRatio',
      'frame.noise',
    });
  });

  group('JSON round trip', () {
    const scalarSuffixes = <String>['average', 'outlierAverage', 'outlierRatio', 'noise'];
    const seriesNames = <String>['drawFrameDuration', 'sceneBuildDuration'];

    // What consumers see is the JSON posted to the benchmark server, and the
    // JS and Wasm encoders print doubles differently (`5000` vs `5000.0`), so
    // values are compared numerically rather than by runtime type.
    Map<String, dynamic> roundTrip(Map<String, dynamic> json) =>
        jsonDecode(jsonEncode(json)) as Map<String, dynamic>;

    List<double> decodedMagnitudes(Object? value) {
      expect(value, isA<List<dynamic>>());
      final list = value! as List<dynamic>;
      expect(list, everyElement(isA<num>()));
      return <double>[for (final Object? element in list) (element! as num).toDouble()];
    }

    test('preserves samples, warm-up samples, statistics and scoreKeys', () {
      final Map<String, dynamic> json = _autoProfile().toJson(reportSamples: true);
      final Map<String, dynamic> decoded = roundTrip(json);

      expect(decoded.keys.toSet(), json.keys.toSet());
      expect(decoded['name'], 'bench_test');
      expect(decoded['scoreKeys'], json['scoreKeys']);
      expect(decodedMagnitudes(decoded['drawFrameDuration.samples']), <double>[
        for (var i = 0; i < _measuredCount; i += 1) 5000.0 + i,
      ]);
      expect(decodedMagnitudes(decoded['sceneBuildDuration.samples']), <double>[
        for (var i = 0; i < _measuredCount; i += 1) 9000.0 + i,
      ]);
      for (final series in seriesNames) {
        expect(decodedMagnitudes(decoded['$series.warmUpSamples']), _expectedWarmUpSamples);
        for (final suffix in scalarSuffixes) {
          final key = '$series.$suffix';
          expect(decoded[key], isA<num>(), reason: key);
          expect((decoded[key] as num).toDouble(), json[key], reason: key);
        }
      }
    });

    test('preserves exactly the legacy key set when samples are not reported', () {
      final Map<String, dynamic> json = _autoProfile().toJson();
      final Map<String, dynamic> decoded = roundTrip(json);

      expect(decoded.keys.toSet(), _legacyKeys);
      expect(decoded['scoreKeys'], json['scoreKeys']);
      for (final series in seriesNames) {
        for (final suffix in scalarSuffixes) {
          final key = '$series.$suffix';
          expect((decoded[key] as num).toDouble(), json[key], reason: key);
        }
      }
    });
  });

  group('ParagraphRecorder', () {
    tearDown(() {
      ui.PlatformDispatcher.instance.onBeginFrame = null;
      ui.PlatformDispatcher.instance.onDrawFrame = null;
    });

    test('clears PlatformDispatcher frame callbacks on completion', () async {
      final recorder = _TestParagraphRecorder();
      final Profile profile = await recorder.run();

      expect(ui.PlatformDispatcher.instance.onBeginFrame, isNull);
      expect(ui.PlatformDispatcher.instance.onDrawFrame, isNull);
      expect(
        profile.scoreData.keys,
        containsAll(<String>[
          'buildDuration',
          'layoutDuration',
          'cachedLayoutDuration',
          'paintDuration',
          'cachedPaintDuration',
          'totalDuration',
          'cachedTotalDuration',
        ]),
      );
    });

    test('clears PlatformDispatcher frame callbacks and completes once on error', () async {
      final failure = StateError('buildParagraphs failed');
      final recorder = _TestParagraphRecorder(onBuildError: failure);

      Object? caughtError;
      await runZonedGuarded(
        () async {
          try {
            await recorder.run();
          } on Object catch (error) {
            caughtError = error;
          }
        },
        (Object error, StackTrace stackTrace) {
          // Ignore the rethrown uncaught error on the frame callback zone.
        },
      );

      expect(caughtError, same(failure));
      expect(ui.PlatformDispatcher.instance.onBeginFrame, isNull);
      expect(ui.PlatformDispatcher.instance.onDrawFrame, isNull);
      // Clean up the unpaired `startMeasureFrame` call from the failed frame.
      endMeasureFrame();
    });
  });
}

class _TestParagraphRecorder extends ParagraphRecorder {
  _TestParagraphRecorder({this.onBuildError}) : super(name: 'test_paragraph');

  final Object? onBuildError;
  int _completedSamples = 0;

  @override
  double get layoutWidth => 200.0;

  @override
  double get relayoutWidth => 160.0;

  @override
  ui.Offset paragraphOffset(int index, ui.Offset baseOffset) => baseOffset;

  @override
  List<ui.Paragraph> buildParagraphs(int iteration) {
    if (onBuildError != null) {
      throw onBuildError!;
    }
    final builder = ui.ParagraphBuilder(ui.ParagraphStyle(fontSize: 14.0))
      ..addText('Sample $iteration');
    return <ui.Paragraph>[builder.build()];
  }

  @override
  bool shouldContinue() {
    _completedSamples += 1;
    if (_completedSamples == 1) {
      profile!.stopWarmingUp();
      return true;
    }
    profile!.stopBenchmark();
    return false;
  }
}
