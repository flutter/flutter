// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:collection';

import 'package:flutter_tools_core/flutter_tools_core.dart';

import '../protocol_base/provider.dart';
import '../protocol_base/service.dart';

/// A non-log JSON-RPC notification emitted by a [ToolExtensionService].
typedef ExtensionRecordedNotification = ({String method, Map<String, Object?> params});

/// In-process test harness for a [ToolExtensionService].
///
/// Attaches in-memory notification capture so unit tests can invoke service
/// methods directly without spawning an isolate while capturing
/// `'extension.log'` and custom notifications.
final class ServiceTestHarness<T extends ToolExtensionService> {
  ServiceTestHarness(this.service) {
    if (service.notificationSender != null) {
      throw StateError('Service "${service.namespace}" is already attached.');
    }
    service.notificationSender = _handleNotification;
  }

  /// The extension service instance under test.
  final T service;

  final _logs = <ExtensionLogMessage>[];
  final _notifications = <ExtensionRecordedNotification>[];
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
      service.notificationSender = null;
    }
  }
}
