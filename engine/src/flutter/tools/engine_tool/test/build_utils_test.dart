// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io;

import 'package:engine_tool/src/build_utils.dart';
import 'package:engine_tool/src/label.dart';
import 'package:engine_tool/src/logger.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

import 'src/matchers.dart';
import 'src/utils.dart';

void main() {
  late TestEnvironment testEnv;

  setUp(() {
    testEnv = TestEnvironment.withTestEngine();
    final String srcPath = testEnv.environment.engine.srcDir.path;
    io.Directory(p.join(srcPath, 'flutter', 'fml')).createSync(recursive: true);
    io.Directory(p.join(srcPath, 'third_party', 'dart')).createSync(recursive: true);
  });

  tearDown(() {
    testEnv.cleanup();
  });

  group('suggestTargetPattern', () {
    String? suggest(String pattern) => suggestTargetPattern(testEnv.environment, pattern);

    test('returns null for patterns that already start with //', () {
      expect(suggest('//flutter/fml:bad!name'), isNull);
    });

    test('prefixes paths relative to the src directory with //', () {
      expect(suggest('flutter/fml'), '//flutter/fml');
      expect(suggest('flutter/fml:fml_unittests'), '//flutter/fml:fml_unittests');
      expect(suggest('flutter/fml/...'), '//flutter/fml/...');
      expect(suggest('third_party/dart:all'), '//third_party/dart:all');
    });

    test('resolves paths relative to the src/flutter directory', () {
      expect(suggest('fml'), '//flutter/fml');
      expect(suggest('fml:fml_unittests'), '//flutter/fml:fml_unittests');
      expect(suggest('./fml/...'), '//flutter/fml/...');
      expect(suggest('fml/'), '//flutter/fml');
    });

    test('resolves absolute paths within the src directory', () {
      final String srcPath = testEnv.environment.engine.srcDir.path;
      expect(
        suggest('${p.join(srcPath, 'flutter', 'fml')}:fml_unittests'),
        '//flutter/fml:fml_unittests',
      );
      expect(suggest('${p.join(srcPath, 'flutter', 'fml')}/...'), '//flutter/fml/...');
    });

    test('returns null when no matching directory exists', () {
      expect(suggest('does/not/exist'), isNull);
      expect(suggest('../../outside'), isNull);
      expect(suggest(p.join(io.Directory.systemTemp.path, 'elsewhere')), isNull);
      final String srcPath = testEnv.environment.engine.srcDir.path;
      expect(suggest('${p.join(srcPath, 'flutter', 'fmll')}:fml_unittests'), isNull);
    });
  });

  group('splitPathPattern', () {
    test('splits POSIX paths', () {
      expect(splitPathPattern('fml', context: p.posix), (
        package: 'fml',
        target: '',
        recursive: false,
      ));
      expect(splitPathPattern('/src/flutter/fml:fml_unittests', context: p.posix), (
        package: '/src/flutter/fml',
        target: ':fml_unittests',
        recursive: false,
      ));
      expect(splitPathPattern('fml/...', context: p.posix), (
        package: 'fml/',
        target: '',
        recursive: true,
      ));
      expect(splitPathPattern('...', context: p.posix), (package: '', target: '', recursive: true));
    });

    test('does not split on a Windows drive letter', () {
      expect(splitPathPattern(r'C:\src\flutter\fml', context: p.windows), (
        package: r'C:\src\flutter\fml',
        target: '',
        recursive: false,
      ));
      expect(splitPathPattern(r'C:\src\flutter\fml:fml_unittests', context: p.windows), (
        package: r'C:\src\flutter\fml',
        target: ':fml_unittests',
        recursive: false,
      ));
    });

    test('recognizes backslash-separated recursive patterns', () {
      expect(splitPathPattern(r'C:\src\flutter\fml\...', context: p.windows), (
        package: r'C:\src\flutter\fml\',
        target: '',
        recursive: true,
      ));
      expect(splitPathPattern(r'fml\...', context: p.windows), (
        package: r'fml\',
        target: '',
        recursive: true,
      ));
    });
  });

  group('parseTargetPatterns', () {
    test('parses valid patterns', () {
      expect(parseTargetPatterns(testEnv.environment, ['//flutter/fml:all', '//flutter/...']), [
        TargetPattern('//flutter/fml', 'all'),
        TargetPattern('//flutter/...'),
      ]);
      expect(testEnv.testLogs, isEmpty);
    });

    test('logs a hint without a stack trace for a relative path', () {
      expect(parseTargetPatterns(testEnv.environment, ['flutter/fml']), isNull);
      expect(testEnv.testLogs, [
        logRecord(
          allOf(
            contains('Invalid target pattern "flutter/fml"'),
            contains('Package name must start with "//"'),
            contains('Did you mean "//flutter/fml"?'),
            contains('//flutter/fml:fml_unittests'),
            isNot(contains('#0')),
          ),
          level: Logger.errorLevel,
        ),
      ]);
    });

    test('omits the suggestion when none can be inferred', () {
      expect(parseTargetPatterns(testEnv.environment, ['//flutter/fml:bad!name']), isNull);
      expect(testEnv.testLogs, [
        logRecord(
          allOf(
            contains('Invalid target pattern "//flutter/fml:bad!name"'),
            isNot(contains('Did you mean')),
            contains('Target patterns are GN labels'),
          ),
          level: Logger.errorLevel,
        ),
      ]);
    });
  });
}
