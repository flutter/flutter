// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:collection';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_core/json.dart';
import 'package:json_rpc_2/json_rpc_2.dart' as json_rpc;

import '../protocol_base/provider.dart';
import '../protocol_base/service.dart';

const _nonInteractivePromptError = ToolExtensionException(
  'Cannot prompt for user input in a non-interactive terminal.',
);

/// A non-log JSON-RPC notification emitted by a [ToolExtensionService].
typedef ExtensionRecordedNotification = ({String method, Map<String, Object?> params});

/// In-process test harness for a [ToolExtensionService].
///
/// Attaches in-memory notification capture and host-request stubs so unit tests
/// can invoke service methods directly without spawning an isolate while
/// capturing `'extension.log'` and custom notifications and handling
/// [ToolExtensionService.getConfigurationValues],
/// [ToolExtensionService.promptForInput], and
/// [ToolExtensionService.promptForOption].
///
/// Matching [ToolExtensionEntryPoint.run], constructing the harness attaches
/// only notification capture; call [initialize] to run
/// [ToolExtensionService.initialize] and attach host-request stubs afterward.
final class ServiceTestHarness<T extends ToolExtensionService> {
  /// Attaches [service] to in-memory notification capture and configures
  /// host-request stubs activated by [initialize].
  ///
  /// [configurationValues] defaults to an empty map and is copied on attach and
  /// on each [ToolExtensionService.getConfigurationValues] call.
  /// `onPromptForInput` and `onPromptForOption` return the host RPC's final
  /// reply directly (for example, an empty string from `onPromptForInput` is
  /// not replaced with `defaultValue`), and omitting either throws a
  /// [ToolExtensionException] to match a non-interactive host terminal. For
  /// `promptForOption`, `options` must be non-empty, and `defaultChoiceIndex`
  /// and any non-null returned index must be in range.
  ServiceTestHarness(
    this.service, {
    Map<String, Object?> configurationValues = const <String, Object?>{},
    this._onPromptForInput,
    this._onPromptForOption,
  }) : _configurationValues = Map<String, Object?>.of(configurationValues) {
    if (service.notificationSender != null || service.requestSender != null) {
      throw StateError('Service "${service.namespace}" is already attached.');
    }
    service.notificationSender = _handleNotification;
  }

  /// The extension service instance under test.
  final T service;

  final Map<String, Object?> _configurationValues;
  final FutureOr<String?> Function({
    required bool echo,
    required String message,
    String? defaultValue,
  })?
  _onPromptForInput;
  final FutureOr<int?> Function({
    required String message,
    required List<String> options,
    int? defaultChoiceIndex,
  })?
  _onPromptForOption;
  final _logs = <ExtensionLogMessage>[];
  final _notifications = <ExtensionRecordedNotification>[];
  Future<void>? _initializeFuture;
  Future<void>? _disposeFuture;

  /// All `'extension.log'` notifications emitted by [service] in order.
  late final List<ExtensionLogMessage> logs = UnmodifiableListView<ExtensionLogMessage>(_logs);

  /// All non-log JSON-RPC notifications emitted by [service] in order.
  late final List<ExtensionRecordedNotification> notifications =
      UnmodifiableListView<ExtensionRecordedNotification>(_notifications);

  void _handleNotification(String method, Map<String, Object?> params) {
    if (method == ToolExtensionEntryPoint.logNotificationMethod) {
      _logs.add(ExtensionLogMessage.fromJson(params));
      return;
    }
    _notifications.add((method: method, params: Map<String, Object?>.unmodifiable(params)));
  }

  Future<Object?> _handleRequest(String method, [Object? parameters]) async {
    final params = parameters! as Map<String, Object?>;
    switch (method) {
      case ToolExtensionService.getConfigurationValuesMethod:
        return Map<String, Object?>.of(_configurationValues);
      case ToolExtensionService.promptForInputMethod:
        if (_onPromptForInput == null) {
          throw _nonInteractivePromptError;
        }
        final String? value = await _onPromptForInput(
          echo: params.optionalField<bool>(
            ToolExtensionService.promptEchoParam,
            defaultValue: true,
          ),
          message: params.requiredField<String>(ToolExtensionService.promptMessageParam),
          defaultValue: params.nullableField<String>(ToolExtensionService.promptDefaultValueParam),
        );
        return <String, Object?>{ToolExtensionService.promptValueKey: value};
      case ToolExtensionService.promptForOptionMethod:
        final String message = params.requiredField<String>(
          ToolExtensionService.promptMessageParam,
        );
        final List<String> options = params
            .stringIterable(ToolExtensionService.promptOptionsParam)
            .toList();
        final int? defaultChoiceIndex = params.nullableField<int>(
          ToolExtensionService.promptDefaultChoiceIndexParam,
        );
        if (options.isEmpty) {
          throw json_rpc.RpcException.invalidParams(
            'Field "${ToolExtensionService.promptOptionsParam}" must not be empty.',
          );
        }
        if (defaultChoiceIndex != null &&
            (defaultChoiceIndex < 0 || defaultChoiceIndex >= options.length)) {
          throw json_rpc.RpcException.invalidParams(
            'Default choice index $defaultChoiceIndex is out of range for '
            '${options.length} option(s).',
          );
        }
        if (_onPromptForOption == null) {
          throw _nonInteractivePromptError;
        }
        final int? selectedIndex = await _onPromptForOption(
          message: message,
          options: options,
          defaultChoiceIndex: defaultChoiceIndex,
        );
        if (selectedIndex != null) {
          RangeError.checkValidIndex(
            selectedIndex,
            options,
            ToolExtensionService.promptSelectedIndexKey,
          );
        }
        return <String, Object?>{ToolExtensionService.promptSelectedIndexKey: selectedIndex};
      default:
        throw json_rpc.RpcException.methodNotFound(method);
    }
  }

  /// Awaits [ToolExtensionService.initialize] and then attaches host-request
  /// stubs to [service].
  ///
  /// Host requests throw [StateError] until this completes, matching
  /// [ToolExtensionEntryPoint.run]. Concurrent or repeated calls await the same
  /// initialization.
  Future<void> initialize() async {
    if (_disposeFuture != null) {
      throw StateError('Cannot initialize a disposed ServiceTestHarness.');
    }
    await (_initializeFuture ??= _initialize());
  }

  Future<void> _initialize() async {
    await service.initialize();
    if (_disposeFuture == null) {
      service.requestSender = _handleRequest;
    }
  }

  /// Awaits [ToolExtensionService.shutdown] and detaches from [service].
  Future<void> dispose() async {
    if (_disposeFuture case final Future<void> pending) {
      try {
        await pending;
      } on Object {
        // Already surfaced to the first caller.
      }
      return;
    }
    await (_disposeFuture = _dispose());
  }

  Future<void> _dispose() async {
    try {
      await service.shutdown();
    } finally {
      service
        ..notificationSender = null
        ..requestSender = null;
    }
  }
}
