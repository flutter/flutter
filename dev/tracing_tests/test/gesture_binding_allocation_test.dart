// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:developer' as developer;
import 'dart:isolate' as isolate;

import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vm_service/vm_service.dart';
import 'package:vm_service/vm_service_io.dart';

class _NoOpHitTestTarget implements HitTestTarget {
  @override
  void handleEvent(PointerEvent event, HitTestEntry entry) {}
}

// Positive control to confirm Context allocation tracing is active.
@pragma('vm:never-inline')
int Function() _allocateContextForControl(int value) {
  return () => value;
}

ProfileFunction? _firstDartFrame(CpuSample sample, List<ProfileFunction> functions) {
  for (final int index in sample.stack ?? const <int>[]) {
    final ProfileFunction profileFunction = functions[index];
    if (profileFunction.function is FuncRef) {
      return profileFunction;
    }
  }
  return null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late VmService vmService;
  late String isolateId;

  setUpAll(() async {
    final developer.ServiceProtocolInfo info = await developer.Service.getInfo();
    if (info.serverUri == null) {
      fail('This test _must_ be run with --enable-vmservice.');
    }
    vmService = await vmServiceConnectUri(
      'ws://localhost:${info.serverUri!.port}${info.serverUri!.path}ws',
    );
    isolateId = developer.Service.getIsolateId(isolate.Isolate.current)!;
  });

  tearDownAll(() async {
    await vmService.dispose();
  });

  test(
    'GestureBinding.dispatchEvent does not allocate Context on non-throwing path',
    () async {
      final AllocationProfile profile = await vmService.getAllocationProfile(isolateId);
      final String contextClassId = profile.members!
          .firstWhere((ClassHeapStats stats) => stats.classRef?.name == 'Context')
          .classRef!
          .id!;

      final GestureBinding binding = GestureBinding.instance;
      final hitTestResult = HitTestResult()
        ..add(HitTestEntry(_NoOpHitTestTarget()))
        ..add(HitTestEntry(_NoOpHitTestTarget()));
      const moveEvent = PointerMoveEvent(position: Offset(10, 20));
      const addedEvent = PointerAddedEvent(position: Offset(10, 20));

      await vmService.clearCpuSamples(isolateId);
      await vmService.setTraceClassAllocation(isolateId, contextClassId, true);
      try {
        // Trigger one known Context allocation as a positive control.
        final int Function() controlClosure = _allocateContextForControl(42);
        expect(controlClosure(), 42);

        for (var i = 0; i < 100; i += 1) {
          binding.dispatchEvent(moveEvent, hitTestResult);
          binding.dispatchEvent(addedEvent, null);
        }
      } finally {
        await vmService.setTraceClassAllocation(isolateId, contextClassId, false);
      }

      final CpuSamples traces = await vmService.getAllocationTraces(
        isolateId,
        classId: contextClassId,
      );

      final List<ProfileFunction> functions = traces.functions ?? const <ProfileFunction>[];
      final List<CpuSample> samples = traces.samples ?? const <CpuSample>[];

      final bool sawControl = samples.any((CpuSample sample) {
        final ProfileFunction? frame = _firstDartFrame(sample, functions);
        return (frame?.function as FuncRef?)?.name == '_allocateContextForControl';
      });
      expect(
        sawControl,
        isTrue,
        reason: 'Expected Context allocation tracing to record the control closure.',
      );

      final dispatchEventAllocations = <String>[];
      for (final sample in samples) {
        final ProfileFunction? frame = _firstDartFrame(sample, functions);
        if (frame == null) {
          continue;
        }
        final func = frame.function as FuncRef;
        final String? resolvedUrl = frame.resolvedUrl;
        if (func.name == 'dispatchEvent' &&
            resolvedUrl != null &&
            resolvedUrl.endsWith('/gestures/binding.dart')) {
          dispatchEventAllocations.add('$resolvedUrl:${func.name}');
        }
      }

      expect(
        dispatchEventAllocations,
        isEmpty,
        reason: 'GestureBinding.dispatchEvent should not allocate Context objects.',
      );
    },
    skip: isBrowser, // [intended] uses dart:isolate and io.
  );
}
