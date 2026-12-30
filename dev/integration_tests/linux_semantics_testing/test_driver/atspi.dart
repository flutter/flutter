// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// A minimal AT-SPI client, used to inspect the app as a screen reader would.
library;

import 'dart:async';

import 'package:meta/meta.dart';

import 'dbus.dart';

const String _accessibleInterface = 'org.a11y.atspi.Accessible';
const String _actionInterface = 'org.a11y.atspi.Action';
const String _editableTextInterface = 'org.a11y.atspi.EditableText';
const String _textInterface = 'org.a11y.atspi.Text';
const String _valueInterface = 'org.a11y.atspi.Value';

// Object path AT-SPI uses in references to indicate no object.
const String _nullObjectPath = '/org/a11y/atspi/null';

/// AT-SPI roles, from the AtspiRole enum.
///
/// The numeric values are used as the role names differ between AT-SPI
/// versions.
abstract final class AtspiRole {
  static const int checkBox = 7;
  static const int image = 27;
  static const int pushButton = 43;
  static const int slider = 51;
  static const int toggleButton = 62;
  static const int header = 71;
  static const int entry = 79;
  static const int link = 88;
}

/// AT-SPI state names, indexed by their value in the AtspiStateType enum.
const List<String> _stateNames = <String>[
  'invalid',
  'active',
  'armed',
  'busy',
  'checked',
  'collapsed',
  'defunct',
  'editable',
  'enabled',
  'expandable',
  'expanded',
  'focusable',
  'focused',
  'has-tooltip',
  'horizontal',
  'iconified',
  'modal',
  'multi-line',
  'multiselectable',
  'opaque',
  'pressed',
  'resizable',
  'selectable',
  'selected',
  'sensitive',
  'showing',
  'single-line',
  'stale',
  'transient',
  'vertical',
  'visible',
  'manages-descendants',
  'indeterminate',
  'required',
  'truncated',
  'animated',
  'invalid-entry',
  'supports-autocompletion',
  'selectable-text',
  'is-default',
  'visited',
  'checkable',
  'has-popup',
  'read-only',
];

/// A connection to the AT-SPI accessibility bus.
class AtspiClient {
  AtspiClient._(this._bus);

  final DBusClient _bus;

  /// Connects to the accessibility bus of the current session.
  static Future<AtspiClient> connect() async {
    final DBusClient session = await DBusClient.session();
    try {
      final List<Object?> values = await session.callMethod(
        destination: 'org.a11y.Bus',
        path: '/org/a11y/bus',
        interface: 'org.a11y.Bus',
        name: 'GetAddress',
        replySignature: 's',
      );
      return AtspiClient._(await DBusClient.connect(values[0]! as String));
    } finally {
      await session.close();
    }
  }

  /// The desktop, which has the running applications as children.
  AtspiAccessible get desktop =>
      AtspiAccessible._(this, 'org.a11y.atspi.Registry', '/org/a11y/atspi/accessible/root');

  /// Waits for an application with [name] to appear on the desktop.
  Future<AtspiAccessible> waitForApplication(
    String name, {
    Duration timeout = const Duration(seconds: 30),
  }) async {
    final DateTime end = DateTime.now().add(timeout);
    while (true) {
      for (final AtspiAccessible application in await desktop.getChildren()) {
        try {
          if (await application.getName() == name) {
            return application;
          }
        } on DBusErrorException catch (e) {
          // Ignore applications that have gone away.
          if (e.name == 'org.freedesktop.DBus.Error.ServiceUnknown' ||
              e.name == 'org.freedesktop.DBus.Error.NoReply') {
            continue;
          }
          rethrow;
        }
      }
      if (DateTime.now().isAfter(end)) {
        throw TimeoutException('Application $name not found on the AT-SPI desktop');
      }
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
  }

  /// Requests [event] (e.g. 'object:state-changed') be sent by applications.
  ///
  /// Applications only emit events that have a registered listener.
  Future<void> registerEvent(String event) async {
    await _bus.callMethod(
      destination: 'org.a11y.atspi.Registry',
      path: '/org/a11y/atspi/registry',
      interface: 'org.a11y.atspi.Registry',
      name: 'RegisterEvent',
      signature: 'sas',
      values: <Object?>[event, const <Object?>[]],
      replySignature: '',
    );
  }

  /// Gets the events emitted on the AT-SPI [interface] (e.g. 'Object').
  Stream<AtspiEvent> events(String interface) {
    return _bus
        .signals('org.a11y.atspi.Event.$interface')
        .map(
          (DBusSignal signal) => AtspiEvent._(
            signal.name,
            signal.values[0]! as String,
            AtspiAccessible._(this, signal.sender, signal.path),
          ),
        );
  }

  /// Closes the connection.
  Future<void> close() => _bus.close();
}

/// An event emitted by an accessible.
class AtspiEvent {
  AtspiEvent._(this.name, this.detail, this.source);

  /// The event name, e.g. 'StateChanged'.
  final String name;

  /// The event detail, e.g. the state that changed.
  final String detail;

  /// The accessible that emitted the event.
  final AtspiAccessible source;

  @override
  String toString() => '$name:$detail';
}

/// An accessible object exposed over AT-SPI.
@immutable
class AtspiAccessible {
  const AtspiAccessible._(this._client, this.busName, this.path);

  final AtspiClient _client;

  /// The unique bus name of the application containing this accessible.
  final String busName;

  /// The object path of this accessible.
  final String path;

  @override
  bool operator ==(Object other) =>
      other is AtspiAccessible && other.busName == busName && other.path == path;

  @override
  int get hashCode => Object.hash(busName, path);

  @override
  String toString() => '$busName:$path';

  Future<List<Object?>> _call(
    String interface,
    String name,
    String replySignature, {
    String signature = '',
    List<Object?> values = const <Object?>[],
  }) {
    return _client._bus.callMethod(
      destination: busName,
      path: path,
      interface: interface,
      name: name,
      signature: signature,
      values: values,
      replySignature: replySignature,
    );
  }

  Future<Object?> _getProperty(String interface, String name) async {
    final List<Object?> values = await _call(
      'org.freedesktop.DBus.Properties',
      'Get',
      'v',
      signature: 'ss',
      values: <Object?>[interface, name],
    );
    return (values[0]! as DBusVariant).value;
  }

  Future<void> _setProperty(String interface, String name, DBusVariant value) async {
    await _call(
      'org.freedesktop.DBus.Properties',
      'Set',
      '',
      signature: 'ssv',
      values: <Object?>[interface, name, value],
    );
  }

  AtspiAccessible _fromReference(Object? value) {
    final reference = value! as List<Object?>;
    return AtspiAccessible._(_client, reference[0]! as String, reference[1]! as String);
  }

  /// Gets the accessible name.
  Future<String> getName() async => (await _getProperty(_accessibleInterface, 'Name'))! as String;

  /// Gets the accessible description.
  Future<String> getDescription() async =>
      (await _getProperty(_accessibleInterface, 'Description'))! as String;

  /// Gets the role, e.g. [AtspiRole.pushButton].
  Future<int> getRole() async => (await _call(_accessibleInterface, 'GetRole', 'u'))[0]! as int;

  /// Gets the child accessibles.
  ///
  /// Uses ChildCount and GetChildAtIndex rather than GetChildren, as older
  /// versions of at-spi2-atk don't return the plug embedded in a socket from
  /// GetChildren. Children removed while being read are skipped.
  Future<List<AtspiAccessible>> getChildren() async {
    final count = (await _getProperty(_accessibleInterface, 'ChildCount'))! as int;
    final children = <AtspiAccessible>[];
    for (var i = 0; i < count; i++) {
      final List<Object?> values = await _call(
        _accessibleInterface,
        'GetChildAtIndex',
        '(so)',
        signature: 'i',
        values: <Object?>[i],
      );
      final reference = values[0]! as List<Object?>;
      // Skip children that have been removed since ChildCount was read.
      if (reference[1] != _nullObjectPath) {
        children.add(_fromReference(reference));
      }
    }
    return children;
  }

  /// Gets the names of the states this accessible is in.
  Future<Set<String>> getStates() async {
    final List<Object?> values = await _call(_accessibleInterface, 'GetState', 'au');
    final List<int> words = (values[0]! as List<Object?>).cast<int>();
    final states = <String>{};
    for (var i = 0; i < _stateNames.length; i++) {
      final int word = i ~/ 32;
      if (word < words.length && (words[word] & (1 << (i % 32))) != 0) {
        states.add(_stateNames[i]);
      }
    }
    return states;
  }

  /// Gets the object attributes.
  Future<Map<String, String>> getAttributes() async {
    final List<Object?> values = await _call(_accessibleInterface, 'GetAttributes', 'a{ss}');
    return (values[0]! as Map<Object?, Object?>).cast<String, String>();
  }

  /// Gets the names of the actions that can be performed.
  Future<List<String>> getActionNames() async {
    final count = (await _getProperty(_actionInterface, 'NActions'))! as int;
    return <String>[
      for (int i = 0; i < count; i++)
        (await _call(_actionInterface, 'GetName', 's', signature: 'i', values: <Object?>[i]))[0]!
            as String,
    ];
  }

  /// Performs the action with [name].
  Future<void> doAction(String name) async {
    final int index = (await getActionNames()).indexOf(name);
    if (index < 0) {
      throw ArgumentError('$this has no action $name');
    }
    await _call(_actionInterface, 'DoAction', 'b', signature: 'i', values: <Object?>[index]);
  }

  /// Gets the current value of a range, e.g. a slider.
  Future<double> getCurrentValue() async =>
      (await _getProperty(_valueInterface, 'CurrentValue'))! as double;

  /// Gets the minimum value of a range.
  Future<double> getMinimumValue() async =>
      (await _getProperty(_valueInterface, 'MinimumValue'))! as double;

  /// Gets the maximum value of a range.
  Future<double> getMaximumValue() async =>
      (await _getProperty(_valueInterface, 'MaximumValue'))! as double;

  /// Sets the current value of a range.
  Future<void> setCurrentValue(double value) =>
      _setProperty(_valueInterface, 'CurrentValue', DBusVariant('d', value));

  /// Gets the text contents.
  Future<String> getText() async {
    final List<Object?> values = await _call(
      _textInterface,
      'GetText',
      's',
      signature: 'ii',
      values: const <Object?>[0, -1],
    );
    return values[0]! as String;
  }

  /// Replaces the text contents with [text].
  Future<void> setTextContents(String text) async {
    await _call(
      _editableTextInterface,
      'SetTextContents',
      'b',
      signature: 's',
      values: <Object?>[text],
    );
  }

  /// Finds the first descendant (including this) for which [test] is true.
  ///
  /// The tree may be updated while it is being searched, so accessibles that
  /// are removed during the search are skipped.
  Future<AtspiAccessible?> find(Future<bool> Function(AtspiAccessible accessible) test) async {
    try {
      if (await test(this)) {
        return this;
      }
      for (final AtspiAccessible child in await getChildren()) {
        final AtspiAccessible? result = await child.find(test);
        if (result != null) {
          return result;
        }
      }
    } on DBusErrorException catch (e) {
      if (e.name == 'org.freedesktop.DBus.Error.UnknownObject') {
        return null;
      }
      rethrow;
    }
    return null;
  }

  /// Finds the first descendant with [name].
  Future<AtspiAccessible> findByName(String name) async {
    final AtspiAccessible? result = await find(
      (AtspiAccessible a) async => await a.getName() == name,
    );
    if (result == null) {
      throw StateError("No '$name' found");
    }
    return result;
  }

  /// Finds the first descendant with [role] and [name].
  Future<AtspiAccessible> findByRole(int role, {String? name}) async {
    final AtspiAccessible? result = await find(
      (AtspiAccessible a) async =>
          await a.getRole() == role && (name == null || await a.getName() == name),
    );
    if (result == null) {
      throw StateError('No $role${name != null ? " '$name'" : ''} found');
    }
    return result;
  }
}
