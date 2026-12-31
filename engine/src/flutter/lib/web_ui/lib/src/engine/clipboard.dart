// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/ui.dart' as ui;

import 'dom.dart';
import 'services.dart';

/// Handles clipboard related platform messages.
class ClipboardMessageHandler {
  /// Clipboard plain text format.
  @visibleForTesting
  static const String kTextPlainFormat = 'text/plain';

  /// Helper to handle clipboard functionality.
  ClipboardStrategy _clipboardStrategy = ClipboardStrategy();

  /// Handles the platform message which copies the given text or data to the
  /// clipboard.
  void setDataMethodCall(
    ui.PlatformMessageResponseCallback? callback,
    String? text, {
    Uint8List? data,
    String? format,
  }) {
    unawaited(_setDataAsync(callback, text, data: data, format: format));
  }

  Future<void> _setDataAsync(
    ui.PlatformMessageResponseCallback? callback,
    String? text, {
    Uint8List? data,
    String? format,
  }) async {
    const MethodCodec codec = JSONMethodCodec();
    try {
      await _clipboardStrategy.setData(text, data: data, format: format ?? kTextPlainFormat);
      callback!(codec.encodeSuccessEnvelope(null));
    } on Object catch (error) {
      final String message = (error is StateError) ? error.message : 'Clipboard.setData failed.';
      callback!(codec.encodeErrorEnvelope(code: 'copy_fail', message: message));
    }
  }

  /// Handles the platform message which pastes data from the clipboard.
  void getDataMethodCall(ui.PlatformMessageResponseCallback? callback, String? format) {
    unawaited(_getDataAsync(callback, format));
  }

  Future<void> _getDataAsync(ui.PlatformMessageResponseCallback? callback, String? format) async {
    const MethodCodec codec = JSONMethodCodec();
    final String targetFormat = format ?? kTextPlainFormat;
    try {
      if (targetFormat != kTextPlainFormat) {
        final Uint8List? bytes = await _clipboardStrategy.getBytes(targetFormat);
        if (bytes == null) {
          callback!(codec.encodeSuccessEnvelope(null));
          return;
        }
        final String? decodedText = targetFormat.startsWith('text/')
            ? utf8.decode(bytes, allowMalformed: true)
            : null;
        callback!(
          codec.encodeSuccessEnvelope(<String, Object?>{
            if (decodedText != null) 'text': decodedText,
            'data': bytes,
            'format': targetFormat,
          }),
        );
        return;
      }
      final String data = await _clipboardStrategy.getData();
      callback!(codec.encodeSuccessEnvelope(<String, Object?>{'text': data}));
    } on Object catch (error) {
      final String message = (error is StateError) ? error.message : 'Clipboard.getData failed.';
      callback!(codec.encodeErrorEnvelope(code: 'paste_fail', message: message));
    }
  }

  /// Handles the platform message which asks if the clipboard contains
  /// pasteable strings or data in the requested [format].
  void hasStringsMethodCall(ui.PlatformMessageResponseCallback? callback, [String? format]) {
    unawaited(_hasStringsAsync(callback, format));
  }

  Future<void> _hasStringsAsync(
    ui.PlatformMessageResponseCallback? callback,
    String? format,
  ) async {
    const MethodCodec codec = JSONMethodCodec();
    final String targetFormat = format ?? kTextPlainFormat;
    try {
      final bool hasValue = (targetFormat != kTextPlainFormat)
          ? await _clipboardStrategy.hasData(targetFormat)
          : (await _clipboardStrategy.getData()).isNotEmpty;
      callback!(codec.encodeSuccessEnvelope(<String, Object?>{'value': hasValue}));
    } on Object catch (error) {
      final String message = (error is StateError) ? error.message : 'Clipboard.hasStrings failed.';
      callback!(codec.encodeErrorEnvelope(code: 'has_strings_fail', message: message));
    }
  }

  /// Overrides the default clipboard strategy.
  @visibleForTesting
  set clipboardStrategy(ClipboardStrategy strategy) {
    _clipboardStrategy = strategy;
  }
}

/// Provides functionality for writing and reading text from the clipboard
/// using the Clipboard API.
///
/// See: https://developer.mozilla.org/en-US/docs/Web/API/Clipboard_API
class ClipboardStrategy {
  DomClipboard get _clipboard {
    final DomClipboard? clipboard = domWindow.navigator.clipboard;

    if (clipboard == null) {
      // This can happen when the browser is outdated or the context is not
      // secure.
      // See: https://developer.mozilla.org/en-US/docs/Web/API/Clipboard
      // See: https://developer.mozilla.org/en-US/docs/Web/Security/Secure_Contexts
      throw StateError('Clipboard is not available in the context.');
    }

    return clipboard;
  }

  /// Places the text or binary data onto the browser clipboard.
  Future<void> setData(
    String? text, {
    Uint8List? data,
    String format = ClipboardMessageHandler.kTextPlainFormat,
  }) async {
    final DomClipboard clipboard = _clipboard;
    if (format == ClipboardMessageHandler.kTextPlainFormat && text != null) {
      await clipboard.writeText(text);
      return;
    }
    final Uint8List? payload = data ?? (text != null ? utf8.encode(text) : null);
    if (payload == null) {
      await clipboard.writeText(text!);
      return;
    }
    final DomBlob blob = createDomBlobFromBytes(payload, format);
    final DomClipboardItem item = createDomClipboardItem(<String, DomBlob>{format: blob});
    await clipboard.write(<DomClipboardItem>[item]);
  }

  /// Returns text from the browser clipboard.
  Future<String> getData() async {
    return _clipboard.readText();
  }

  /// Returns binary data of the specified MIME [format] from the browser
  /// clipboard, or `null` if the format is not present.
  Future<Uint8List?> getBytes(String format) async {
    final List<DomClipboardItem> items = await _clipboard.read();
    for (final item in items) {
      if (item.types.contains(format)) {
        final DomBlob blob = await item.getType(format);
        return blob.toUint8List();
      }
    }
    return null;
  }

  /// Returns `true` if the browser clipboard contains data of the specified
  /// MIME [format].
  Future<bool> hasData(String format) async {
    final List<DomClipboardItem> items = await _clipboard.read();
    for (final item in items) {
      if (item.types.contains(format)) {
        return true;
      }
    }
    return false;
  }
}
