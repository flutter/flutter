// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// EXPERIMENT ONLY, DO NOT LAND.
//
// A/B test of UberSDF instancing (https://github.com/flutter/flutter/pull/197584)
// in a single DeviceLab job, so that both configurations run back to back on
// the same machine. Both configurations enable SDF rendering; "on" also enables
// instancing. The flags reach the engine through environment variables read by
// an experiment-only override in shell/common/switches.cc.
//
// Runs one discarded warm-up, then the configurations in ABBA order so linear
// drift (thermals, caches) cancels out, and reports each run plus the per-
// configuration means and the relative change.

import 'package:flutter_devicelab/framework/devices.dart';
import 'package:flutter_devicelab/framework/framework.dart';
import 'package:flutter_devicelab/framework/task_result.dart';
import 'package:flutter_devicelab/framework/utils.dart';
import 'package:flutter_devicelab/tasks/new_gallery.dart';

const Map<String, String> _kOff = <String, String>{'FLUTTER_EXPERIMENT_SDF': '1'};
const Map<String, String> _kOn = <String, String>{
  'FLUTTER_EXPERIMENT_SDF': '1',
  'FLUTTER_EXPERIMENT_SDF_INSTANCING': '1',
};

/// Run order after the warm-up. ABBA repeated [_kRounds] times.
const int _kRounds = 1;
const List<String> _kOrder = <String>['off', 'on', 'on', 'off'];

const List<String> _kSummaryKeys = <String>[
  'average_frame_rasterizer_time_millis',
  '90th_percentile_frame_rasterizer_time_millis',
  '99th_percentile_frame_rasterizer_time_millis',
  'average_frame_build_time_millis',
  '90th_percentile_frame_build_time_millis',
];

Future<TaskResult> _runOnce(String label, Map<String, String> environment) async {
  section('SDF instancing A/B: $label');
  return NewGalleryPerfTest(enableImpeller: true, runEnvironment: environment).run();
}

Future<void> main() async {
  deviceOperatingSystem = DeviceOperatingSystem.windows;

  await task(() async {
    final TaskResult warmup = await _runOnce('warmup (off, discarded)', _kOff);
    if (warmup.failed) {
      return warmup;
    }

    final results = <String, TaskResult>{};
    final samples = <String, List<Map<String, dynamic>>>{
      'off': <Map<String, dynamic>>[],
      'on': <Map<String, dynamic>>[],
    };
    var run = 0;
    for (var round = 0; round < _kRounds; round++) {
      for (final String config in _kOrder) {
        run++;
        final label = '${config}_$run';
        final TaskResult result = await _runOnce(label, config == 'on' ? _kOn : _kOff);
        if (result.failed) {
          return TaskResult.failure('Run $label failed: ${result.message}');
        }
        results[label] = result;
        samples[config]!.add(result.data!);
      }
    }

    final merged = TaskResult.merge(results);
    final data = <String, dynamic>{...?merged.data};
    final buffer = StringBuffer(
      '\nSDF instancing A/B summary (mean of ${samples['off']!.length} runs each)\n',
    );
    for (final String key in _kSummaryKeys) {
      double mean(String config) {
        final List<num> values = samples[config]!.map((d) => d[key] as num).toList();
        return values.reduce((a, b) => a + b) / values.length;
      }

      final double off = mean('off');
      final double on = mean('on');
      final double change = off == 0 ? 0 : (on - off) / off * 100;
      data['off/$key'] = off;
      data['on/$key'] = on;
      data['change_percent/$key'] = change;
      buffer.writeln(
        '  ${key.padRight(46)} off ${off.toStringAsFixed(3).padLeft(8)}  '
        'on ${on.toStringAsFixed(3).padLeft(8)}  '
        '${change >= 0 ? '+' : ''}${change.toStringAsFixed(1)}%',
      );
    }
    print(buffer);

    return TaskResult.success(
      data,
      benchmarkScoreKeys: <String>[
        for (final key in _kSummaryKeys) ...<String>['off/$key', 'on/$key', 'change_percent/$key'],
      ],
    );
  });
}
