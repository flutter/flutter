// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// A minimal D-Bus client, implementing just enough of the
/// [D-Bus specification](https://dbus.freedesktop.org/doc/dbus-specification.html)
/// to call methods and receive signals over a Unix domain socket.
///
/// Values are represented as Dart types: integers as [int], booleans as
/// [bool], doubles as [double], strings, object paths and signatures as
/// [String], arrays and structures as [List], dictionaries as [Map] and
/// variants as [DBusVariant]. As Dart types don't map to a unique D-Bus type,
/// the signature of values sent must be provided.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

const int _methodCall = 1;
const int _methodReturn = 2;
const int _error = 3;
const int _signal = 4;

const int _noReplyExpected = 0x1;

const int _fieldPath = 1;
const int _fieldInterface = 2;
const int _fieldMember = 3;
const int _fieldErrorName = 4;
const int _fieldReplySerial = 5;
const int _fieldDestination = 6;
const int _fieldSender = 7;
const int _fieldSignature = 8;

/// A D-Bus variant, a value with its type.
class DBusVariant {
  const DBusVariant(this.signature, this.value);

  /// The signature of [value], e.g. 's'.
  final String signature;

  final Object? value;

  @override
  String toString() => 'DBusVariant($signature, $value)';
}

/// An error returned from a D-Bus method call.
class DBusErrorException implements Exception {
  DBusErrorException(this.name, this.message);

  /// The error name, e.g. 'org.freedesktop.DBus.Error.UnknownMethod'.
  final String name;

  final String message;

  @override
  String toString() => '$name: $message';
}

/// A signal received from D-Bus.
class DBusSignal {
  DBusSignal._(this.sender, this.path, this.interface, this.name, this.values);

  /// The unique bus name of the sender.
  final String sender;

  /// The object path the signal was emitted from.
  final String path;

  final String interface;

  final String name;

  final List<Object?> values;
}

class _Message {
  _Message(this.type, this.flags, this.serial, this.fields, this.signature, this.values);

  final int type;
  final int flags;
  final int serial;
  final Map<int, Object?> fields;
  final String signature;
  final List<Object?> values;
}

/// A connection to a D-Bus bus.
class DBusClient {
  DBusClient._(this._socket) {
    _socket.listen(_onData, onDone: _onDone, onError: (Object error) => _onDone());
  }

  final Socket _socket;
  Uint8List _buffer = Uint8List(0);
  bool _authenticated = false;
  Completer<String>? _authReply;
  int _nextSerial = 1;
  final Map<int, Completer<_Message>> _calls = <int, Completer<_Message>>{};
  final StreamController<DBusSignal> _signals = StreamController<DBusSignal>.broadcast();

  /// Connects to the session bus.
  static Future<DBusClient> session() {
    final String? address = Platform.environment['DBUS_SESSION_BUS_ADDRESS'];
    if (address == null) {
      throw StateError('DBUS_SESSION_BUS_ADDRESS not set');
    }
    return connect(address);
  }

  /// Connects to the bus at [address], e.g. 'unix:path=/run/user/1000/bus'.
  static Future<DBusClient> connect(String address) async {
    Object? lastError;
    for (final String entry in address.split(';')) {
      final int colon = entry.indexOf(':');
      if (colon < 0 || entry.substring(0, colon) != 'unix') {
        continue;
      }
      final params = <String, String>{
        for (final String param in entry.substring(colon + 1).split(','))
          if (param.contains('='))
            param.substring(0, param.indexOf('=')): Uri.decodeComponent(
              param.substring(param.indexOf('=') + 1),
            ),
      };
      // Linux abstract socket names are prefixed with '@' in Dart.
      final String? path =
          params['path'] ?? (params['abstract'] != null ? '@${params['abstract']}' : null);
      if (path == null) {
        continue;
      }
      try {
        final Socket socket = await Socket.connect(
          InternetAddress(path, type: InternetAddressType.unix),
          0,
        );
        final client = DBusClient._(socket);
        try {
          await client._authenticate();
          await client.callMethod(
            destination: 'org.freedesktop.DBus',
            path: '/org/freedesktop/DBus',
            interface: 'org.freedesktop.DBus',
            name: 'Hello',
            replySignature: 's',
          );
        } catch (_) {
          await client.close();
          rethrow;
        }
        return client;
      } catch (error) {
        lastError = error;
      }
    }
    throw lastError ?? ArgumentError('No supported D-Bus address in $address');
  }

  Future<void> _authenticate() async {
    // Authenticate as the user owning this process, which the server checks
    // against the socket credentials.
    final RegExpMatch? uid = RegExp(
      r'^Uid:\s+(\d+)',
      multiLine: true,
    ).firstMatch(File('/proc/self/status').readAsStringSync());
    if (uid == null) {
      throw StateError('Unable to determine user ID');
    }
    final String hexUid = ascii
        .encode(uid[1]!)
        .map((int c) => c.toRadixString(16).padLeft(2, '0'))
        .join();
    _socket.add(<int>[0]);
    final String reply = await _authCommand('AUTH EXTERNAL $hexUid');
    if (!reply.startsWith('OK ')) {
      throw StateError('D-Bus authentication failed: $reply');
    }
    _authenticated = true;
    _socket.add(ascii.encode('BEGIN\r\n'));
  }

  Future<String> _authCommand(String command) {
    final completer = Completer<String>();
    _authReply = completer;
    _socket.add(ascii.encode('$command\r\n'));
    return completer.future;
  }

  /// Calls method [name] on the object at [path] owned by [destination].
  ///
  /// [values] are sent with types given by [signature]. Throws
  /// [DBusErrorException] if an error is returned, and [FormatException] if
  /// [replySignature] is given and the returned values don't match it.
  Future<List<Object?>> callMethod({
    required String destination,
    required String path,
    required String interface,
    required String name,
    String signature = '',
    List<Object?> values = const <Object?>[],
    String? replySignature,
  }) async {
    // The message is sent synchronously, so calls are processed in order.
    final int serial = _nextSerial++;
    final completer = Completer<_Message>();
    _calls[serial] = completer;
    _send(
      _methodCall,
      0,
      serial,
      <int, DBusVariant>{
        _fieldPath: DBusVariant('o', path),
        _fieldInterface: DBusVariant('s', interface),
        _fieldMember: DBusVariant('s', name),
        _fieldDestination: DBusVariant('s', destination),
      },
      signature,
      values,
    );
    final _Message reply = await completer.future;
    if (reply.type == _error) {
      throw DBusErrorException(
        reply.fields[_fieldErrorName]! as String,
        reply.values.isNotEmpty && reply.values[0] is String ? reply.values[0]! as String : '',
      );
    }
    if (replySignature != null && reply.signature != replySignature) {
      throw FormatException(
        '$interface.$name returned (${reply.signature}), expected ($replySignature)',
      );
    }
    return reply.values;
  }

  /// Gets the signals emitted on [interface].
  ///
  /// The signals are subscribed to when the stream is listened to. Method
  /// calls made after this will be processed after the subscription.
  Stream<DBusSignal> signals(String interface) {
    final rule = "type='signal',interface='$interface'";
    Future<void> callBus(String name) => callMethod(
      destination: 'org.freedesktop.DBus',
      path: '/org/freedesktop/DBus',
      interface: 'org.freedesktop.DBus',
      name: name,
      signature: 's',
      values: <Object?>[rule],
      replySignature: '',
    );
    late StreamController<DBusSignal> controller;
    StreamSubscription<DBusSignal>? subscription;
    controller = StreamController<DBusSignal>(
      onListen: () {
        subscription = _signals.stream
            .where((DBusSignal signal) => signal.interface == interface)
            .listen(controller.add);
        callBus('AddMatch').catchError(controller.addError);
      },
      onCancel: () async {
        await subscription?.cancel();
        if (!_signals.isClosed) {
          await callBus('RemoveMatch');
        }
      },
    );
    return controller.stream;
  }

  /// Closes the connection.
  Future<void> close() async {
    _socket.destroy();
    _onDone();
  }

  void _send(
    int type,
    int flags,
    int serial,
    Map<int, DBusVariant> fields,
    String signature,
    List<Object?> values,
  ) {
    final body = _Writer();
    final List<String> types = _splitSignature(signature);
    if (types.length != values.length) {
      throw ArgumentError('${values.length} values given for signature ($signature)');
    }
    for (var i = 0; i < types.length; i++) {
      body.write(types[i], values[i]);
    }
    if (signature.isNotEmpty) {
      fields[_fieldSignature] = DBusVariant('g', signature);
    }

    final header = _Writer()
      ..write('y', 0x6c) // 'l', little endian.
      ..write('y', type)
      ..write('y', flags)
      ..write('y', 1) // Protocol version.
      ..write('u', body.bytes.length)
      ..write('u', serial)
      ..write('a(yv)', <Object?>[
        for (final MapEntry<int, DBusVariant> field in fields.entries)
          <Object?>[field.key, field.value],
      ])
      ..align(8);
    _socket.add(<int>[...header.bytes, ...body.bytes]);
  }

  void _onData(Uint8List data) {
    _buffer =
        (BytesBuilder(copy: false)
              ..add(_buffer)
              ..add(data))
            .takeBytes();

    if (!_authenticated) {
      final int end = _indexOfLineEnd(_buffer);
      if (end >= 0) {
        final String line = ascii.decode(_buffer.sublist(0, end));
        _buffer = _buffer.sublist(end + 2);
        _authReply?.complete(line);
        _authReply = null;
      }
      return;
    }

    while (_buffer.length >= 16) {
      final data = ByteData.sublistView(_buffer);
      final Endian endian = _buffer[0] == 0x6c ? Endian.little : Endian.big;
      final int bodyLength = data.getUint32(4, endian);
      final int fieldsLength = data.getUint32(12, endian);
      final int length = _alignUp(16 + fieldsLength, 8) + bodyLength;
      if (_buffer.length < length) {
        return;
      }
      final message = Uint8List.sublistView(_buffer, 0, length);
      _buffer = Uint8List.sublistView(_buffer, length);
      _handleMessage(_parseMessage(message));
    }
  }

  void _handleMessage(_Message message) {
    switch (message.type) {
      case _methodReturn:
      case _error:
        _calls.remove(message.fields[_fieldReplySerial])?.complete(message);
      case _signal:
        _signals.add(
          DBusSignal._(
            message.fields[_fieldSender] as String? ?? '',
            message.fields[_fieldPath]! as String,
            message.fields[_fieldInterface]! as String,
            message.fields[_fieldMember]! as String,
            message.values,
          ),
        );
      case _methodCall:
        // No objects are exported, so reject all calls.
        final sender = message.fields[_fieldSender] as String?;
        if ((message.flags & _noReplyExpected) == 0 && sender != null) {
          _send(
            _error,
            _noReplyExpected,
            _nextSerial++,
            <int, DBusVariant>{
              _fieldErrorName: const DBusVariant('s', 'org.freedesktop.DBus.Error.UnknownMethod'),
              _fieldReplySerial: DBusVariant('u', message.serial),
              _fieldDestination: DBusVariant('s', sender),
            },
            's',
            <Object?>['Unknown method'],
          );
        }
    }
  }

  void _onDone() {
    _authReply?.completeError(StateError('D-Bus connection closed'));
    _authReply = null;
    for (final Completer<_Message> call in _calls.values) {
      call.completeError(StateError('D-Bus connection closed'));
    }
    _calls.clear();
    if (!_signals.isClosed) {
      _signals.close();
    }
  }
}

int _indexOfLineEnd(Uint8List data) {
  for (var i = 0; i + 1 < data.length; i++) {
    if (data[i] == 0x0d && data[i + 1] == 0x0a) {
      return i;
    }
  }
  return -1;
}

_Message _parseMessage(Uint8List bytes) {
  final reader = _Reader(
    ByteData.sublistView(bytes),
    bytes[0] == 0x6c ? Endian.little : Endian.big,
  );
  reader.read('y'); // Endianness.
  final type = reader.read('y')! as int;
  final flags = reader.read('y')! as int;
  reader.read('y'); // Protocol version.
  reader.read('u'); // Body length.
  final serial = reader.read('u')! as int;
  final fields = <int, Object?>{
    for (final Object? field in reader.read('a(yv)')! as List<Object?>)
      (field! as List<Object?>)[0]! as int: ((field as List<Object?>)[1]! as DBusVariant).value,
  };
  reader.align(8);
  final String signature = fields[_fieldSignature] as String? ?? '';
  final values = <Object?>[for (final String type in _splitSignature(signature)) reader.read(type)];
  return _Message(type, flags, serial, fields, signature, values);
}

int _alignUp(int offset, int alignment) => (offset + alignment - 1) ~/ alignment * alignment;

int _alignment(String type) => switch (type[0]) {
  'y' || 'g' || 'v' => 1,
  'n' || 'q' => 2,
  'x' || 't' || 'd' || '(' || '{' => 8,
  _ => 4,
};

/// Splits [signature] into its single complete types.
List<String> _splitSignature(String signature) {
  final types = <String>[];
  var start = 0;
  while (start < signature.length) {
    var end = start;
    while (signature[end] == 'a') {
      end++;
    }
    if (signature[end] == '(' || signature[end] == '{') {
      var depth = 0;
      do {
        if (signature[end] == '(' || signature[end] == '{') {
          depth++;
        } else if (signature[end] == ')' || signature[end] == '}') {
          depth--;
        }
        end++;
      } while (depth > 0 && end < signature.length);
      if (depth > 0) {
        throw FormatException('Invalid D-Bus signature', signature);
      }
    } else {
      end++;
    }
    types.add(signature.substring(start, end));
    start = end;
  }
  return types;
}

/// Writes values in little endian D-Bus wire format.
class _Writer {
  final List<int> bytes = <int>[];

  void align(int alignment) {
    while (bytes.length % alignment != 0) {
      bytes.add(0);
    }
  }

  void _fixed(int size, void Function(ByteData data) set) {
    align(size);
    final data = ByteData(size);
    set(data);
    bytes.addAll(data.buffer.asUint8List());
  }

  void write(String type, Object? value) {
    switch (type[0]) {
      case 'y':
        bytes.add(value! as int);
      case 'b':
        _fixed(4, (ByteData d) => d.setUint32(0, value! as bool ? 1 : 0, Endian.little));
      case 'n':
        _fixed(2, (ByteData d) => d.setInt16(0, value! as int, Endian.little));
      case 'q':
        _fixed(2, (ByteData d) => d.setUint16(0, value! as int, Endian.little));
      case 'i':
        _fixed(4, (ByteData d) => d.setInt32(0, value! as int, Endian.little));
      case 'u':
        _fixed(4, (ByteData d) => d.setUint32(0, value! as int, Endian.little));
      case 'x':
        _fixed(8, (ByteData d) => d.setInt64(0, value! as int, Endian.little));
      case 't':
        _fixed(8, (ByteData d) => d.setUint64(0, value! as int, Endian.little));
      case 'd':
        _fixed(8, (ByteData d) => d.setFloat64(0, value! as double, Endian.little));
      case 's' || 'o':
        final List<int> data = utf8.encode(value! as String);
        write('u', data.length);
        bytes
          ..addAll(data)
          ..add(0);
      case 'g':
        final List<int> data = utf8.encode(value! as String);
        bytes
          ..add(data.length)
          ..addAll(data)
          ..add(0);
      case 'v':
        final variant = value! as DBusVariant;
        write('g', variant.signature);
        write(variant.signature, variant.value);
      case 'a':
        final String elementType = type.substring(1);
        write('u', 0);
        final int lengthOffset = bytes.length - 4;
        align(_alignment(elementType));
        final int start = bytes.length;
        final Iterable<Object?> elements = elementType[0] == '{'
            ? (value! as Map<Object?, Object?>).entries.map(
                (MapEntry<Object?, Object?> e) => <Object?>[e.key, e.value],
              )
            : value! as List<Object?>;
        for (final element in elements) {
          write(elementType, element);
        }
        final length = ByteData(4)..setUint32(0, bytes.length - start, Endian.little);
        bytes.setRange(lengthOffset, lengthOffset + 4, length.buffer.asUint8List());
      case '(' || '{':
        align(8);
        final List<String> types = _splitSignature(type.substring(1, type.length - 1));
        final members = value! as List<Object?>;
        if (members.length != types.length) {
          throw ArgumentError('${members.length} values given for $type');
        }
        for (var i = 0; i < types.length; i++) {
          write(types[i], members[i]);
        }
      default:
        throw ArgumentError('Unsupported D-Bus type $type');
    }
  }
}

/// Reads values in D-Bus wire format.
class _Reader {
  _Reader(this._data, this._endian);

  final ByteData _data;
  final Endian _endian;
  int _offset = 0;

  void align(int alignment) {
    _offset = _alignUp(_offset, alignment);
  }

  T _fixed<T>(int size, T Function(int offset) get) {
    align(size);
    final T value = get(_offset);
    _offset += size;
    return value;
  }

  String _string(int length) {
    final String value = utf8.decode(Uint8List.sublistView(_data, _offset, _offset + length));
    _offset += length + 1;
    return value;
  }

  Object? read(String type) {
    switch (type[0]) {
      case 'y':
        return _data.getUint8(_offset++);
      case 'b':
        return _fixed(4, (int o) => _data.getUint32(o, _endian) != 0);
      case 'n':
        return _fixed(2, (int o) => _data.getInt16(o, _endian));
      case 'q':
        return _fixed(2, (int o) => _data.getUint16(o, _endian));
      case 'i':
        return _fixed(4, (int o) => _data.getInt32(o, _endian));
      case 'u' || 'h':
        return _fixed(4, (int o) => _data.getUint32(o, _endian));
      case 'x':
        return _fixed(8, (int o) => _data.getInt64(o, _endian));
      case 't':
        return _fixed(8, (int o) => _data.getUint64(o, _endian));
      case 'd':
        return _fixed(8, (int o) => _data.getFloat64(o, _endian));
      case 's' || 'o':
        return _string(read('u')! as int);
      case 'g':
        return _string(_data.getUint8(_offset++));
      case 'v':
        final signature = read('g')! as String;
        return DBusVariant(signature, read(signature));
      case 'a':
        final length = read('u')! as int;
        final String elementType = type.substring(1);
        align(_alignment(elementType));
        final int end = _offset + length;
        if (elementType[0] == '{') {
          final map = <Object?, Object?>{};
          while (_offset < end) {
            final entry = read(elementType)! as List<Object?>;
            map[entry[0]] = entry[1];
          }
          return map;
        }
        return <Object?>[for (; _offset < end;) read(elementType)];
      case '(' || '{':
        align(8);
        return <Object?>[
          for (final String member in _splitSignature(type.substring(1, type.length - 1)))
            read(member),
        ];
      default:
        throw FormatException('Unsupported D-Bus type $type');
    }
  }
}
