// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// A key and value read from one line of a `gradle.properties` file.
typedef GradlePropertyEntry = ({String key, String value});

/// Reads one line of a `gradle.properties` file with the rules that
/// `java.util.Properties` applies to a single line.
///
/// Leading whitespace is skipped, and a line that starts with `#` or `!` is a
/// comment. The key ends at the first `=`, `:`, or whitespace. Whitespace
/// around that separator is skipped, and the value keeps trailing whitespace.
/// A bare key has the value `''`.
///
/// Returns null for a blank or comment line. Escapes and line continuations
/// are not handled.
GradlePropertyEntry? parseGradlePropertyLine(String line) {
  final String text = line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
  var index = 0;
  while (index < text.length && _isWhitespace(text[index])) {
    index++;
  }
  if (index == text.length || text[index] == '#' || text[index] == '!') {
    return null;
  }
  final keyStart = index;
  while (index < text.length && !_isWhitespace(text[index]) && !_isSeparator(text[index])) {
    index++;
  }
  final String key = text.substring(keyStart, index);
  while (index < text.length && _isWhitespace(text[index])) {
    index++;
  }
  if (index < text.length && _isSeparator(text[index])) {
    index++;
    while (index < text.length && _isWhitespace(text[index])) {
      index++;
    }
  }
  return (key: key, value: text.substring(index));
}

/// The value of the last [key] entry in [contents], the text of a
/// `gradle.properties` file, read with [parseGradlePropertyLine].
///
/// Returns null when [contents] has no [key] entry. As in
/// `java.util.Properties`, a later entry replaces an earlier one.
String? lastGradlePropertyValue(String contents, String key) {
  String? value;
  for (final String line in contents.split('\n')) {
    final GradlePropertyEntry? entry = parseGradlePropertyLine(line);
    if (entry != null && entry.key == key) {
      value = entry.value;
    }
  }
  return value;
}

/// Reads [value] as a boolean: `true` or `false`, ignoring case, and without
/// trimming, as Kotlin's `String.toBoolean()` reads `true`.
///
/// Returns null for any other value, including a value with trailing
/// whitespace, which the Android Gradle Plugin rejects.
bool? parseGradlePropertyBool(String value) {
  return switch (value.toLowerCase()) {
    'true' => true,
    'false' => false,
    _ => null,
  };
}

bool _isWhitespace(String char) => char == ' ' || char == '\t' || char == '\f';

bool _isSeparator(String char) => char == '=' || char == ':';
