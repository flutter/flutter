// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// An opt-out that Flutter writes to `gradle.properties` as a marker comment
/// directly followed by a `<property>=false` entry.
///
/// Only such pairs are Flutter's. An entry without a marker, or with another
/// value, belongs to the developer.
class FlutterMarkedOptOut {
  /// Creates an opt-out for [property] written below any of [markers].
  FlutterMarkedOptOut({required String property, required this.markers})
    : _falseEntry = RegExp(
        // Any `=`, `:`, or whitespace separator that `.properties` files allow.
        '^\\s*${RegExp.escape(property)}(?:\\s*[=:]\\s*|\\s+)false\\s*\$',
      );

  /// The comments that Flutter writes above the `false` entry.
  final Set<String> markers;

  final RegExp _falseEntry;

  /// Whether [fileContents] contains a marker line directly followed by the
  /// `false` entry.
  bool isIn(String fileContents) => removeFrom(fileContents) != fileContents;

  /// Returns [fileContents] without each marker line that is directly followed
  /// by the `false` entry, and without that entry.
  ///
  /// Returns [fileContents] unchanged when it contains no such pair. Line
  /// endings of the remaining lines are kept.
  String removeFrom(String fileContents) {
    final List<String> lines = fileContents.split('\n');
    final kept = <String>[];
    for (var i = 0; i < lines.length; i++) {
      if (markers.contains(lines[i].trim()) &&
          i + 1 < lines.length &&
          _falseEntry.hasMatch(lines[i + 1])) {
        i++;
        continue;
      }
      kept.add(lines[i]);
    }
    if (kept.length == lines.length) {
      return fileContents;
    }
    return kept.join('\n');
  }
}
