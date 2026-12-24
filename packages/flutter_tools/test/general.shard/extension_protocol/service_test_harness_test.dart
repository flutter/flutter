// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:flutter_tools_extension/testing.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;

import '../../src/common.dart';

final class _FakeService extends ToolExtensionService {
  _FakeService({this.onInitialize, this.onShutdown});

  final Future<void> Function(_FakeService service)? onInitialize;
  final Future<void> Function(_FakeService service)? onShutdown;
  int initializeCount = 0;
  int shutdownCount = 0;

  @override
  String get namespace => DiagnosticsExtension.serviceNamespace;

  @override
  Future<Map<String, ExtensionRpcHandler>> initialize() async {
    initializeCount++;
    await onInitialize?.call(this);
    return <String, ExtensionRpcHandler>{};
  }

  Future<Object?> callHostRequest(String method, Map<String, Object?> params) =>
      sendHostRequest(method, params);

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
      Map<String, Object?>? configDuringShutdown;
      final service = _FakeService(
        onShutdown: (_FakeService s) async {
          configDuringShutdown = await s.getConfigurationValues();
          s
            ..log('shutting down')
            ..sendNotification('custom.shutdown', const <String, Object?>{'ok': true});
        },
      );
      final harness = ServiceTestHarness<_FakeService>(
        service,
        configurationValues: const <String, Object?>{'mode': 'test'},
      );
      addTearDown(harness.dispose);
      await harness.initialize();

      await harness.dispose();

      expect(service.shutdownCount, 1);
      expect(configDuringShutdown, const <String, Object?>{'mode': 'test'});
      expect(harness.logs.map((ExtensionLogMessage m) => m.message), <String>['shutting down']);
      expect(harness.notifications, hasLength(1));
      expect(harness.notifications.single.method, 'custom.shutdown');
      expect(() => service.log('after dispose'), throwsStateError);
      expect(
        () => service.sendNotification('custom.event', const <String, Object?>{}),
        throwsStateError,
      );
      await expectLater(service.getConfigurationValues(), throwsStateError);

      // Reattaching and repeating dispose on the old harness must be idempotent
      // and must not detach the new harness.
      final reattached = ServiceTestHarness<_FakeService>(
        service,
        configurationValues: const <String, Object?>{'mode': 'reattached'},
      );
      addTearDown(reattached.dispose);
      await reattached.initialize();
      await harness.dispose();
      expect(service.shutdownCount, 1);
      service.log('on reattached');
      expect(reattached.logs.map((ExtensionLogMessage m) => m.message), <String>['on reattached']);
      expect(await service.getConfigurationValues(), const <String, Object?>{'mode': 'reattached'});
    });

    test('dispose detaches even when shutdown throws and remains idempotent', () async {
      for (final onShutdown in <Future<void> Function(_FakeService)>[
        (_FakeService _) async => throw StateError('async shutdown boom'),
        (_FakeService _) => throw StateError('sync shutdown boom'),
      ]) {
        final service = _FakeService(onShutdown: onShutdown);
        final harness = ServiceTestHarness<_FakeService>(service);
        addTearDown(harness.dispose);
        await harness.initialize();

        await expectLater(harness.dispose(), throwsStateError);
        expect(service.shutdownCount, 1);
        expect(() => service.log('after failed shutdown'), throwsStateError);
        await expectLater(service.getConfigurationValues(), throwsStateError);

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

    test('provides default host-request responses when stubs are omitted', () async {
      final service = _FakeService();
      final harness = ServiceTestHarness<_FakeService>(service);
      addTearDown(harness.dispose);
      await harness.initialize();

      expect(await service.getConfigurationValues(), isEmpty);
      final Matcher nonInteractiveError = throwsA(
        isA<ToolExtensionException>()
            .having(
              (ToolExtensionException e) => e.code,
              'code',
              ToolExtensionException.domainErrorCode,
            )
            .having(
              (ToolExtensionException e) => e.message,
              'message',
              'Cannot prompt for user input in a non-interactive terminal.',
            ),
      );
      await expectLater(
        service.promptForInput(message: 'Enter token', defaultValue: 'fallback'),
        nonInteractiveError,
      );
      await expectLater(
        service.promptForOption(
          message: 'Select target',
          options: const <String>['alpha', 'beta'],
          defaultChoiceIndex: 0,
        ),
        nonInteractiveError,
      );
      await expectLater(
        service.callHostRequest('unknown.method', const <String, Object?>{}),
        throwsA(
          isA<json_rpc.RpcException>().having(
            (json_rpc.RpcException e) => e.code,
            'code',
            error_code.METHOD_NOT_FOUND,
          ),
        ),
      );
    });

    test('forwards configurationValues and prompt stubs with isolated copies', () async {
      final service = _FakeService();
      final sourceConfig = <String, Object?>{'sdk-dir': '/opt/custom_os', 'enabled': true};
      final inputCalls = <({bool echo, String message, String? defaultValue})>[];
      final optionCalls = <Map<String, Object?>>[];
      final inputResponses = <String?>['secret-token', null];
      final optionResponses = <int?>[1, null];

      final harness = ServiceTestHarness<_FakeService>(
        service,
        configurationValues: sourceConfig,
        onPromptForInput: ({required bool echo, required String message, String? defaultValue}) {
          inputCalls.add((echo: echo, message: message, defaultValue: defaultValue));
          return inputResponses.removeAt(0);
        },
        onPromptForOption:
            ({
              required String message,
              required List<String> options,
              int? defaultChoiceIndex,
            }) async {
              optionCalls.add(<String, Object?>{
                'message': message,
                'options': options,
                'defaultChoiceIndex': defaultChoiceIndex,
              });
              return optionResponses.removeAt(0);
            },
      );
      addTearDown(harness.dispose);
      await harness.initialize();

      sourceConfig['extra'] = 'ignored';
      final Map<String, Object?> config = await service.getConfigurationValues();
      expect(config, const <String, Object?>{'sdk-dir': '/opt/custom_os', 'enabled': true});
      config['sdk-dir'] = 'mutated';
      expect(await service.getConfigurationValues(), const <String, Object?>{
        'sdk-dir': '/opt/custom_os',
        'enabled': true,
      });

      expect(
        await service.promptForInput(message: 'Enter PIN', defaultValue: '0000', echo: false),
        'secret-token',
      );
      expect(await service.promptForInput(message: 'Enter host'), isNull);
      expect(inputCalls, const <({bool echo, String message, String? defaultValue})>[
        (echo: false, message: 'Enter PIN', defaultValue: '0000'),
        (echo: true, message: 'Enter host', defaultValue: null),
      ]);

      expect(
        await service.promptForOption(
          message: 'Pick profile',
          options: const <String>['dev', 'prod'],
          defaultChoiceIndex: 0,
        ),
        1,
      );
      expect(
        await service.promptForOption(message: 'Pick target', options: const <String>['a', 'b']),
        isNull,
      );
      expect(optionCalls, const <Map<String, Object?>>[
        <String, Object?>{
          'message': 'Pick profile',
          'options': <String>['dev', 'prod'],
          'defaultChoiceIndex': 0,
        },
        <String, Object?>{
          'message': 'Pick target',
          'options': <String>['a', 'b'],
          'defaultChoiceIndex': null,
        },
      ]);
    });

    test('validates promptForOption arguments and returned index', () async {
      final Matcher throwsInvalidParams = throwsA(
        isA<json_rpc.RpcException>().having(
          (json_rpc.RpcException e) => e.code,
          'code',
          error_code.INVALID_PARAMS,
        ),
      );
      final service = _FakeService();
      final unstubbed = ServiceTestHarness<_FakeService>(service);
      addTearDown(unstubbed.dispose);
      await unstubbed.initialize();

      // Validation runs before the non-interactive stub check.
      await expectLater(
        service.promptForOption(message: 'Empty', options: const <String>[]),
        throwsInvalidParams,
      );
      for (final badDefault in const <int>[-1, 1]) {
        await expectLater(
          service.promptForOption(
            message: 'Bad default',
            options: const <String>['only'],
            defaultChoiceIndex: badDefault,
          ),
          throwsInvalidParams,
        );
      }
      await unstubbed.dispose();

      var badReturn = -1;
      final stubbed = ServiceTestHarness<_FakeService>(
        service,
        onPromptForOption: ({
          required String message,
          required List<String> options,
          int? defaultChoiceIndex,
        }) => badReturn,
      );
      addTearDown(stubbed.dispose);
      await stubbed.initialize();
      for (final index in const <int>[-1, 1]) {
        badReturn = index;
        await expectLater(
          service.promptForOption(message: 'Pick', options: const <String>['only']),
          throwsRangeError,
        );
      }
    });

    test('initialize attaches host requests only after service.initialize completes', () async {
      final initCompleter = Completer<void>();
      final service = _FakeService(
        onInitialize: (_FakeService s) async {
          s.log('initializing');
          await expectLater(s.getConfigurationValues(), throwsStateError);
          await initCompleter.future;
        },
      );
      final harness = ServiceTestHarness<_FakeService>(
        service,
        configurationValues: const <String, Object?>{'ready': true},
      );
      addTearDown(harness.dispose);

      await expectLater(service.getConfigurationValues(), throwsStateError);

      final Future<void> first = harness.initialize();
      final Future<void> second = harness.initialize();
      await pumpEventQueue();
      expect(service.initializeCount, 1);
      expect(harness.logs.map((ExtensionLogMessage m) => m.message), <String>['initializing']);
      await expectLater(service.getConfigurationValues(), throwsStateError);

      initCompleter.complete();
      await Future.wait<void>(<Future<void>>[first, second]);
      await harness.initialize();
      expect(service.initializeCount, 1);
      expect(await service.getConfigurationValues(), const <String, Object?>{'ready': true});

      await harness.dispose();
      await expectLater(harness.initialize(), throwsStateError);
    });

    test('initialize leaves host requests detached on failure or racing dispose', () async {
      for (final onInitialize in <Future<void> Function(_FakeService)>[
        (_FakeService _) async => throw StateError('async init boom'),
        (_FakeService _) => throw StateError('sync init boom'),
      ]) {
        final service = _FakeService(onInitialize: onInitialize);
        final harness = ServiceTestHarness<_FakeService>(service);
        addTearDown(harness.dispose);

        await expectLater(harness.initialize(), throwsStateError);
        await expectLater(service.getConfigurationValues(), throwsStateError);
      }

      final initCompleter = Completer<void>();
      final service = _FakeService(onInitialize: (_FakeService _) => initCompleter.future);
      final harness = ServiceTestHarness<_FakeService>(service);
      addTearDown(harness.dispose);

      final Future<void> initFuture = harness.initialize();
      await pumpEventQueue();
      await harness.dispose();

      final reattached = ServiceTestHarness<_FakeService>(service);
      addTearDown(reattached.dispose);
      initCompleter.complete();
      await initFuture;
      await expectLater(service.getConfigurationValues(), throwsStateError);
    });
  });
}
