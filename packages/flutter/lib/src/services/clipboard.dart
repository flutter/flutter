// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'system_channels.dart';

/// Data stored on the system clipboard.
///
/// The system clipboard can contain data of various media types, including
/// plain text in [text] and binary payloads (such as images) in [data].
@immutable
class ClipboardData {
  /// Creates data for the system clipboard.
  const ClipboardData({this.text, this.data, this.format});

  /// Plain text variant of this clipboard data.
  final String? text;

  /// Binary data variant of this clipboard data (for example, encoded image
  /// bytes).
  final Uint8List? data;

  /// The media type (MIME format) of [data], such as [Clipboard.kImagePng].
  final String? format;
}

/// Utility methods for interacting with the system's clipboard.
abstract final class Clipboard {
  // Constants for common [getData] [format] types.

  /// Plain text data format string.
  ///
  /// Used with [getData].
  static const String kTextPlain = 'text/plain';

  /// HTML text data format string.
  ///
  /// Used with [getData].
  static const String kTextHtml = 'text/html';

  /// PNG image data format string.
  ///
  /// Used with [getData].
  static const String kImagePng = 'image/png';

  /// JPEG image data format string.
  ///
  /// Used with [getData].
  static const String kImageJpeg = 'image/jpeg';

  /// GIF image data format string.
  ///
  /// Used with [getData].
  static const String kImageGif = 'image/gif';

  /// BMP image data format string.
  ///
  /// Used with [getData].
  static const String kImageBmp = 'image/bmp';

  /// WebP image data format string.
  ///
  /// Used with [getData].
  static const String kImageWebp = 'image/webp';

  /// URI list data format string.
  ///
  /// Used with [getData].
  static const String kUriList = 'text/uri-list';

  /// Arbitrary binary data format string.
  ///
  /// Used with [getData].
  static const String kApplicationOctetStream = 'application/octet-stream';

  /// Stores the given clipboard data on the clipboard.
  static Future<void> setData(ClipboardData data) async {
    final bool encodeTextAsBytes =
        data.data == null && data.text != null && data.format != null && data.format != kTextPlain;
    final Uint8List? payloadBytes = encodeTextAsBytes ? utf8.encode(data.text!) : data.data;
    await SystemChannels.platform.invokeMethod<void>('Clipboard.setData', <String, dynamic>{
      if (!encodeTextAsBytes &&
          (data.text != null || (payloadBytes == null && data.format == null)))
        'text': data.text,
      if (payloadBytes != null) 'data': payloadBytes,
      if (data.format != null) 'format': data.format,
    });
  }

  /// Retrieves data from the clipboard that matches the given format.
  ///
  /// The `format` argument specifies the media type, such as `text/plain` or
  /// `image/png`, of the data to obtain.
  ///
  /// Returns a future which completes to null if the data could not be
  /// obtained, and to a [ClipboardData] object if it could.
  static Future<ClipboardData?> getData(String format) async {
    final Map<String, dynamic>? result = await SystemChannels.platform
        .invokeMethod<Map<String, dynamic>>('Clipboard.getData', format);
    if (result == null) {
      return null;
    }
    final Object? rawData = result['data'];
    Uint8List? bytes;
    if (rawData is Uint8List) {
      bytes = rawData;
    } else if (rawData is List<int>) {
      bytes = Uint8List.fromList(rawData);
    } else if (rawData is List<dynamic>) {
      bytes = Uint8List.fromList(rawData.cast<int>());
    } else if (rawData is String) {
      bytes = base64Decode(rawData);
    }
    final resultFormat = result['format'] as String?;
    if (bytes != null) {
      final String resolvedFormat = resultFormat ?? format;
      final String? text =
          (result['text'] as String?) ??
          (resolvedFormat.startsWith('text/') ? utf8.decode(bytes, allowMalformed: true) : null);
      return ClipboardData(text: text, data: bytes, format: resolvedFormat);
    }
    return ClipboardData(text: result['text'] as String, format: resultFormat);
  }

  /// Returns a future that resolves to true if the clipboard contains data
  /// matching [format].
  static Future<bool> hasData(String format) async {
    final Map<String, dynamic>? result = await SystemChannels.platform
        .invokeMethod<Map<String, dynamic>>('Clipboard.hasStrings', format);
    if (result == null) {
      return false;
    }
    return result['value'] as bool;
  }

  /// Returns a future that resolves to true, if (and only if)
  /// the clipboard contains string data.
  ///
  /// See also:
  ///   * [The iOS hasStrings method](https://developer.apple.com/documentation/uikit/uipasteboard/1829416-hasstrings?language=objc).
  static Future<bool> hasStrings() => hasData(Clipboard.kTextPlain);
}
