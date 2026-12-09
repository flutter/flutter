// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension/testing.dart';

import '../../src/common.dart';

final class _FakeService extends ToolExtensionService {
  _FakeService({this.onShutdown});

  final Future<void> Function(_FakeService service)? onShutdown;
  int shutdownCount = 0;

  @override
  String get namespace => DiagnosticsExtension.serviceNamespace;

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async => <String, ExtensionRpcHandler>{};

  @override
  Future<void> shutdown() {
    shutdownCount++;
    return onShutdown?.call(this) ?? Future<void>.value();
  }
}

void main() {
  group('ServiceTestHarness', () {
    test('captures extension.log messages with default and explicit timestamps', () {
      final service = _FakeService();
      final harness = ServiceTestHarness<_FakeService>(service);
      addTearDown(harness.dispose);

      final DateTime before = DateTime.now().toUtc();
      final explicitTime = DateTime.utc(2026, 1, 2, 3, 4, 5);
      service
        ..log('plain message')
        ..log('warning message', level: .warning, timestamp: explicitTime);
      final DateTime after = DateTime.now().toUtc();

      expect(harness.logs, hasLength(2));
      expect(harness.logs[0].level, ExtensionLogLevel.info);
      expect(harness.logs[0].message, 'plain message');
      expect(harness.logs[0].timestamp, isNotNull);
      expect(harness.logs[0].timestamp!.isUtc, isTrue);
      expect(harness.logs[0].timestamp!.isBefore(before), isFalse);
      expect(harness.logs[0].timestamp!.isAfter(after), isFalse);
      expect(harness.logs[1].level, ExtensionLogLevel.warning);
      expect(harness.logs[1].message, 'warning message');
      expect(harness.logs[1].timestamp, explicitTime);
      expect(harness.notifications, isEmpty);
      expect(() => harness.logs.clear(), throwsUnsupportedError);
      expect(() => harness.notifications.clear(), throwsUnsupportedError);
    });

    test('rejects malformed extension.log payloads', () {
      final harness = ServiceTestHarness<_FakeService>(_FakeService());
      addTearDown(harness.dispose);

      expect(
        () => harness.service.sendNotification(
          ToolExtensionEntryPoint.logNotificationMethod,
          <String, Object?>{'level': 'bogus', 'message': 'bad'},
        ),
        throwsFormatException,
      );
      expect(harness.logs, isEmpty);
    });

    test('captures custom notifications in order with unmodifiable params', () {
      final service = _FakeService();
      final harness = ServiceTestHarness<_FakeService>(service);
      addTearDown(harness.dispose);

      final params = <String, Object?>{'count': 42};
      service
        ..sendNotification(DeviceService.logEntryNotificationMethod, <String, Object?>{
          DeviceService.deviceIdParam: 'dev-1',
          DeviceService.lineKey: 'line 1',
        })
        ..sendNotification('custom.event', params);
      params['count'] = 99;

      expect(harness.logs, isEmpty);
      expect(harness.notifications, hasLength(2));
      expect(harness.notifications[0].method, DeviceService.logEntryNotificationMethod);
      expect(harness.notifications[0].params, <String, Object?>{
        DeviceService.deviceIdParam: 'dev-1',
        DeviceService.lineKey: 'line 1',
      });
      expect(harness.notifications[1].method, 'custom.event');
      expect(harness.notifications[1].params, <String, Object?>{'count': 42});
      expect(() => harness.notifications[1].params['count'] = 0, throwsUnsupportedError);
    });

    test('rejects attaching a second harness to the same service', () {
      final service = _FakeService();
      final harness = ServiceTestHarness<_FakeService>(service);
      addTearDown(harness.dispose);

      expect(
        () => ServiceTestHarness<_FakeService>(service),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            'Service "diagnostics" is already attached.',
          ),
        ),
      );
    });

    test('dispose captures logs and notifications during shutdown before detaching', () async {
      final service = _FakeService(
        onShutdown: (_FakeService s) async {
          s
            ..log('shutting down')
            ..sendNotification('custom.shutdown', const <String, Object?>{'ok': true});
        },
      );
      final harness = ServiceTestHarness<_FakeService>(service);
      addTearDown(harness.dispose);

      await harness.dispose();

      expect(service.shutdownCount, 1);
      expect(harness.logs.map((ExtensionLogMessage m) => m.message), <String>['shutting down']);
      expect(harness.notifications, hasLength(1));
      expect(harness.notifications.single.method, 'custom.shutdown');
      expect(() => service.log('after dispose'), throwsStateError);
      expect(
        () => service.sendNotification('custom.event', const <String, Object?>{}),
        throwsStateError,
      );

      // Reattaching and repeating dispose on the old harness must be idempotent
      // and must not detach the new harness.
      final reattached = ServiceTestHarness<_FakeService>(service);
      addTearDown(reattached.dispose);
      await harness.dispose();
      expect(service.shutdownCount, 1);
      service.log('on reattached');
      expect(reattached.logs.map((ExtensionLogMessage m) => m.message), <String>['on reattached']);
    });

    test('dispose detaches even when shutdown throws and remains idempotent', () async {
      for (final onShutdown in <Future<void> Function(_FakeService)>[
        (_FakeService _) async => throw StateError('async shutdown boom'),
        (_FakeService _) => throw StateError('sync shutdown boom'),
      ]) {
        final service = _FakeService(onShutdown: onShutdown);
        final harness = ServiceTestHarness<_FakeService>(service);
        addTearDown(harness.dispose);

        await expectLater(harness.dispose(), throwsStateError);
        expect(service.shutdownCount, 1);
        expect(() => service.log('after failed shutdown'), throwsStateError);

        // Subsequent dispose (e.g., from addTearDown) is a no-op.
        await harness.dispose();
        expect(service.shutdownCount, 1);
      }
    });

    test('concurrent dispose calls await the same shutdown and detach once', () async {
      final shutdownCompleter = Completer<void>();
      final service = _FakeService(
        onShutdown: (_FakeService s) async {
          await shutdownCompleter.future;
          s.log('shutdown complete');
        },
      );
      final harness = ServiceTestHarness<_FakeService>(service);
      addTearDown(harness.dispose);

      var secondCompleted = false;
      final Future<void> first = harness.dispose();
      final Future<void> second = harness.dispose().then((_) {
        secondCompleted = true;
      });

      await pumpEventQueue();
      expect(secondCompleted, isFalse);
      expect(service.shutdownCount, 1);
      service.log('during shutdown');

      shutdownCompleter.complete();
      await Future.wait<void>(<Future<void>>[first, second]);
      expect(secondCompleted, isTrue);
      expect(service.shutdownCount, 1);
      expect(() => service.log('after dispose'), throwsStateError);
      expect(harness.logs.map((ExtensionLogMessage m) => m.message), <String>[
        'during shutdown',
        'shutdown complete',
      ]);
    });
  });
}
