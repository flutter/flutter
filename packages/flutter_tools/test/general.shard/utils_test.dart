// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';

import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/utils.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:stack_trace/stack_trace.dart';

import '../src/common.dart';

void main() {
  group('SettingsFile', () {
    test('parse', () {
      final file = SettingsFile.parse('''
# ignore comment
foo=bar
baz=qux
''');
      expect(file.values['foo'], 'bar');
      expect(file.values['baz'], 'qux');
      expect(file.values, hasLength(2));
    });
  });

  group('Version', () {
    test('can parse and compare', () {
      expect(Version(0, null, null).toString(), equals('0'));
      expect(const Version.withText(1, 2, 3, 'versionText').toString(), 'versionText');

      final Version v1 = Version.parse('1')!;
      expect(v1.major, equals(1));
      expect(v1.minor, equals(0));
      expect(v1.patch, equals(0));

      expect(v1, greaterThan(Version(0, 0, 0)));

      final Version v2 = Version.parse('1.2')!;
      expect(v2.major, equals(1));
      expect(v2.minor, equals(2));
      expect(v2.patch, equals(0));

      final Version v3 = Version.parse('1.2.3')!;
      expect(v3.major, equals(1));
      expect(v3.minor, equals(2));
      expect(v3.patch, equals(3));

      final Version v4 = Version.parse('1.12')!;
      expect(v4, greaterThan(v2));

      expect(v3, greaterThan(v2));
      expect(v2, greaterThan(v1));

      final v5 = Version(1, 2, 0, text: 'foo');
      expect(v5, equals(v2));

      expect(Version.parse('Preview2.2'), isNull);
    });

    group('isWithinVersionRange', () {
      test('unknown not included', () {
        expect(isWithinVersionRange('unknown', min: '1.0.0', max: '1.1.3'), isFalse);
      });

      test('pre java 8 format included', () {
        expect(isWithinVersionRange('1.0.0_201', min: '1.0.0', max: '1.1.3'), isTrue);
      });

      test('min included by default', () {
        expect(isWithinVersionRange('1.0.0', min: '1.0.0', max: '1.1.3'), isTrue);
      });

      test('max included by default', () {
        expect(isWithinVersionRange('1.1.3', min: '1.0.0', max: '1.1.3'), isTrue);
      });

      test('inclusive min excluded', () {
        expect(
          isWithinVersionRange('1.0.0', min: '1.0.0', max: '1.1.3', inclusiveMin: false),
          isFalse,
        );
      });

      test('inclusive max excluded', () {
        expect(
          isWithinVersionRange('1.1.3', min: '1.0.0', max: '1.1.3', inclusiveMax: false),
          isFalse,
        );
      });

      test('lower value excluded', () {
        expect(isWithinVersionRange('0.1.0', min: '1.0.0', max: '1.1.3'), isFalse);
      });

      test('higher value excluded', () {
        expect(isWithinVersionRange('1.1.4', min: '1.0.0', max: '1.1.3'), isFalse);
      });

      test('middle value included', () {
        expect(isWithinVersionRange('1.1.0', min: '1.0.0', max: '1.1.3'), isTrue);
      });
    });
  });

  group('Misc', () {
    test('snakeCase', () async {
      expect(snakeCase('abc'), equals('abc'));
      expect(snakeCase('abC'), equals('ab_c'));
      expect(snakeCase('aBc'), equals('a_bc'));
      expect(snakeCase('aBC'), equals('a_b_c'));
      expect(snakeCase('Abc'), equals('abc'));
      expect(snakeCase('AbC'), equals('ab_c'));
      expect(snakeCase('ABc'), equals('a_bc'));
      expect(snakeCase('ABC'), equals('a_b_c'));
    });

    test('kebabCase', () async {
      expect(kebabCase('abc'), equals('abc'));
      expect(kebabCase('abC'), equals('ab-c'));
      expect(kebabCase('aBc'), equals('a-bc'));
      expect(kebabCase('aBC'), equals('a-b-c'));
      expect(kebabCase('Abc'), equals('abc'));
      expect(kebabCase('AbC'), equals('ab-c'));
      expect(kebabCase('ABc'), equals('a-bc'));
      expect(kebabCase('ABC'), equals('a-b-c'));
    });

    test('sentenceCase', () async {
      expect(sentenceCase('abc'), equals('Abc'));
      expect(sentenceCase('ab_c'), equals('Ab_c'));
      expect(sentenceCase('a b c'), equals('A b c'));
      expect(sentenceCase('a B c'), equals('A B c'));
      expect(sentenceCase('Abc'), equals('Abc'));
      expect(sentenceCase('ab_c'), equals('Ab_c'));
      expect(sentenceCase('a_bc'), equals('A_bc'));
      expect(sentenceCase('a_b_c'), equals('A_b_c'));
    });

    test('snakeCaseToTitleCase', () async {
      expect(snakeCaseToTitleCase('abc'), equals('Abc'));
      expect(snakeCaseToTitleCase('ab_c'), equals('Ab C'));
      expect(snakeCaseToTitleCase('a_b_c'), equals('A B C'));
      expect(snakeCaseToTitleCase('a_B_c'), equals('A B C'));
      expect(snakeCaseToTitleCase('Abc'), equals('Abc'));
      expect(snakeCaseToTitleCase('ab_c'), equals('Ab C'));
      expect(snakeCaseToTitleCase('a_bc'), equals('A Bc'));
      expect(snakeCaseToTitleCase('a_b_c'), equals('A B C'));
    });
  });

  group('text wrapping', () {
    const lineLength = 40;
    const longLine = 'This is a long line that needs to be wrapped.';
    final longLineWithNewlines =
        'This is a long line with newlines that\n'
        'needs to be wrapped.\n\n'
        '${'0123456789' * 5}';
    final longAnsiLineWithNewlines =
        '${AnsiTerminal.red}This${AnsiTerminal.resetAll} is a long line with newlines that\n'
        'needs to be wrapped.\n\n'
        '${AnsiTerminal.green}0123456789${AnsiTerminal.resetAll}'
        '${'0123456789' * 3}'
        '${AnsiTerminal.green}0123456789${AnsiTerminal.resetAll}';
    const onlyAnsiSequences = '${AnsiTerminal.red}${AnsiTerminal.resetAll}';
    final indentedLongLineWithNewlines =
        '    This is an indented long line with newlines that\n'
        'needs to be wrapped.\n\tAnd preserves tabs.\n      \n  '
        '${'0123456789' * 5}';
    const shortLine = 'Short line.';
    const indentedLongLine =
        '    This is an indented long line that needs to be '
        'wrapped and indentation preserved.';
    test('does not wrap by default in tests', () {
      expect(wrapText(longLine, columnWidth: 80, shouldWrap: true), equals(longLine));
    });

    test('can override wrap preference if preference is off', () {
      expect(
        wrapText(longLine, columnWidth: lineLength, shouldWrap: true),
        equals('''
This is a long line that needs to be
wrapped.'''),
      );
    });

    test('can override wrap preference if preference is on', () {
      expect(wrapText(longLine, shouldWrap: false, columnWidth: 80), equals(longLine));
    });

    test('does not wrap at all if not told to wrap', () {
      expect(wrapText(longLine, columnWidth: 80, shouldWrap: false), equals(longLine));
    });

    test('does not wrap short lines.', () {
      expect(wrapText(shortLine, columnWidth: lineLength, shouldWrap: true), equals(shortLine));
    });

    test('able to wrap long lines', () {
      expect(
        wrapText(longLine, columnWidth: lineLength, shouldWrap: true),
        equals('''
This is a long line that needs to be
wrapped.'''),
      );
    });

    test('able to handle dynamically changing terminal column size', () {
      expect(
        wrapText(longLine, columnWidth: 20, shouldWrap: true),
        equals('''
This is a long line
that needs to be
wrapped.'''),
      );

      expect(
        wrapText(longLine, columnWidth: lineLength, shouldWrap: true),
        equals('''
This is a long line that needs to be
wrapped.'''),
      );
    });

    test('wrap long lines with no whitespace', () {
      expect(
        wrapText('0123456789' * 5, columnWidth: lineLength, shouldWrap: true),
        equals('''
0123456789012345678901234567890123456789
0123456789'''),
      );
    });

    test('refuses to wrap to a column smaller than 10 characters', () {
      expect(
        wrapText('$longLine ${'0123456789' * 4}', columnWidth: 1, shouldWrap: true),
        equals('''
This is a
long line
that needs
to be
wrapped.
0123456789
0123456789
0123456789
0123456789'''),
      );
    });
    test('preserves indentation', () {
      expect(
        wrapText(indentedLongLine, columnWidth: lineLength, shouldWrap: true),
        equals('''
    This is an indented long line that
    needs to be wrapped and indentation
    preserved.'''),
      );
    });

    test('preserves indentation and stripping trailing whitespace', () {
      expect(
        wrapText('$indentedLongLine   ', columnWidth: lineLength, shouldWrap: true),
        equals('''
    This is an indented long line that
    needs to be wrapped and indentation
    preserved.'''),
      );
    });

    test('wraps text with newlines', () {
      expect(
        wrapText(longLineWithNewlines, columnWidth: lineLength, shouldWrap: true),
        equals('''
This is a long line with newlines that
needs to be wrapped.

0123456789012345678901234567890123456789
0123456789'''),
      );
    });

    test('wraps text with ANSI sequences embedded', () {
      expect(
        wrapText(longAnsiLineWithNewlines, columnWidth: lineLength, shouldWrap: true),
        equals('''
${AnsiTerminal.red}This${AnsiTerminal.resetAll} is a long line with newlines that
needs to be wrapped.

${AnsiTerminal.green}0123456789${AnsiTerminal.resetAll}012345678901234567890123456789
${AnsiTerminal.green}0123456789${AnsiTerminal.resetAll}'''),
      );
    });

    test('wraps text with only ANSI sequences', () {
      expect(
        wrapText(onlyAnsiSequences, columnWidth: lineLength, shouldWrap: true),
        equals('${AnsiTerminal.red}${AnsiTerminal.resetAll}'),
      );
    });

    test('preserves indentation in the presence of newlines', () {
      expect(
        wrapText(indentedLongLineWithNewlines, columnWidth: lineLength, shouldWrap: true),
        equals('''
    This is an indented long line with
    newlines that
needs to be wrapped.
\tAnd preserves tabs.

  01234567890123456789012345678901234567
  890123456789'''),
      );
    });

    test('removes trailing whitespace when wrapping', () {
      expect(
        wrapText('$longLine     \t', columnWidth: lineLength, shouldWrap: true),
        equals('''
This is a long line that needs to be
wrapped.'''),
      );
    });

    test('honors hangingIndent parameter', () {
      expect(
        wrapText(longLine, columnWidth: lineLength, hangingIndent: 6, shouldWrap: true),
        equals('''
This is a long line that needs to be
      wrapped.'''),
      );
    });

    test('handles hangingIndent with a single unwrapped line.', () {
      expect(
        wrapText(shortLine, columnWidth: lineLength, hangingIndent: 6, shouldWrap: true),
        equals('''
Short line.'''),
      );
    });

    test('handles hangingIndent with two unwrapped lines and the second is empty.', () {
      expect(
        wrapText('$shortLine\n', columnWidth: lineLength, hangingIndent: 6, shouldWrap: true),
        equals('''
Short line.
'''),
      );
    });

    test('honors hangingIndent parameter on already indented line.', () {
      expect(
        wrapText(indentedLongLine, columnWidth: lineLength, hangingIndent: 6, shouldWrap: true),
        equals('''
    This is an indented long line that
          needs to be wrapped and
          indentation preserved.'''),
      );
    });

    test('honors hangingIndent and indent parameters at the same time.', () {
      expect(
        wrapText(
          indentedLongLine,
          columnWidth: lineLength,
          indent: 6,
          hangingIndent: 6,
          shouldWrap: true,
        ),
        equals('''
          This is an indented long line
                that needs to be wrapped
                and indentation
                preserved.'''),
      );
    });

    test('honors indent parameter on already indented line.', () {
      expect(
        wrapText(indentedLongLine, columnWidth: lineLength, indent: 6, shouldWrap: true),
        equals('''
          This is an indented long line
          that needs to be wrapped and
          indentation preserved.'''),
      );
    });

    test('honors hangingIndent parameter on already indented line.', () {
      expect(
        wrapText(
          indentedLongLineWithNewlines,
          columnWidth: lineLength,
          hangingIndent: 6,
          shouldWrap: true,
        ),
        equals('''
    This is an indented long line with
          newlines that
needs to be wrapped.
	And preserves tabs.

  01234567890123456789012345678901234567
        890123456789'''),
      );
    });

    test('', () {
      expect(
        wrapText(
          '${' ' * 7}abc def ghi',
          columnWidth: 20,
          hangingIndent: 5,
          indent: 3,
          shouldWrap: true,
        ),
        equals(
          '          abc def\n'
          '          ghi',
        ),
      );
      expect(
        wrapText('abc def ghi', columnWidth: 0, hangingIndent: 5, shouldWrap: true),
        equals(
          'abc def\n'
          'ghi',
        ),
      );
      expect(
        wrapText('abc def ghi', columnWidth: 0, indent: 5, shouldWrap: true),
        equals(
          'abc def\n'
          'ghi',
        ),
      );
      expect(
        wrapText('     abc def ghi', columnWidth: 0, shouldWrap: true),
        equals(
          'abc def\n'
          'ghi',
        ),
      );
      expect(
        wrapText(
          'abc def ghi',
          columnWidth: kMinColumnWidth - 2,
          hangingIndent: 5,
          shouldWrap: true,
        ),
        equals(
          'abc def\n'
          'ghi',
        ),
      );
      expect(
        wrapText('abc def ghi', columnWidth: kMinColumnWidth - 2, indent: 5, shouldWrap: true),
        equals(
          'abc def\n'
          'ghi',
        ),
      );
      expect(
        wrapText('     abc def ghi', columnWidth: kMinColumnWidth - 2, shouldWrap: true),
        equals(
          'abc def\n'
          'ghi',
        ),
      );
      expect(
        wrapText(
          'abc def ghi jkl',
          columnWidth: kMinColumnWidth + 2,
          hangingIndent: 5,
          shouldWrap: true,
        ),
        equals(
          'abc def ghi\n'
          '  jkl',
        ),
      );
      expect(
        wrapText('abc def ghi', columnWidth: kMinColumnWidth + 2, indent: 5, shouldWrap: true),
        equals(
          '  abc def\n'
          '  ghi',
        ),
      );
      expect(
        wrapText('     abc def ghi', columnWidth: kMinColumnWidth + 2, shouldWrap: true),
        equals(
          '  abc def\n'
          '  ghi',
        ),
      );
    });
  });

  test('getSizeAsMB', () async {
    expect(
      // ignore: avoid_redundant_argument_values
      getSizeAsPlatformMB(10 * 1000 * 1000, platform: FakePlatform(operatingSystem: 'linux')),
      '10.0MB',
    );
    expect(
      getSizeAsPlatformMB(10 * 1000 * 1000, platform: FakePlatform(operatingSystem: 'macos')),
      '10.0MB',
    );
    expect(
      getSizeAsPlatformMB(10 * 1000 * 1000, platform: FakePlatform(operatingSystem: 'windows')),
      '9.5MB',
    );
    expect(
      getSizeAsPlatformMB(10 * 1000 * 1000, platform: FakePlatform(operatingSystem: 'android')),
      '10.0MB',
    );
    expect(
      getSizeAsPlatformMB(10 * 1000 * 1000, platform: FakePlatform(operatingSystem: 'ios')),
      '10.0MB',
    );
    expect(
      getSizeAsPlatformMB(10 * 1000 * 1000, platform: FakePlatform(operatingSystem: 'web')),
      '10.0MB',
    );
  });

  test('Stream.transformWithCallSite', () async {
    final inputController = StreamController<String>();
    const jsonMap = <String, Object?>{'foo': 123};
    const invalidJson = 'Hello world!';

    final validCompleter = Completer<void>();
    final errorCompleter = Completer<void>();

    // Wrap the callsite of `transformWithCallSite` with a named function to be more confident
    // that the top frame is the location we expect without actually needing to check exact line
    // and column numbers.
    void listenToStream() {
      inputController.stream
          .transformWithCallSite(json.decoder)
          .listen(
            (result) {
              expect(validCompleter.isCompleted, false);
              expect(result, jsonMap);
              validCompleter.complete();
            },
            onError: (Object e, StackTrace st) {
              expect(errorCompleter.isCompleted, false);
              expect(e, isA<FormatException>());
              final trace = Trace.from(st);
              // Validate that the top stack frame corresponds to where `transformWithCallSite`
              // was invoked.
              expect(trace.frames.first.member, 'main.<fn>.listenToStream');
              errorCompleter.complete();
            },
          );
    }

    listenToStream();

    // Write both valid and invalid JSON to the stream.
    inputController.add(json.encode(jsonMap));
    inputController.add(invalidJson);

    await inputController.sink.close();
    await validCompleter.future;
    await errorCompleter.future;
  });

  group('Utf8AllowMalformedByteToLineTransformer', () {
    Future<List<String>> splitLines(List<List<int>> chunks) {
      final stream = Stream<List<int>>.fromIterable(chunks);
      return stream.transform(const Utf8AllowMalformedByteToLineTransformer()).toList();
    }

    test('splits on line feeds and keeps line terminators', () async {
      final List<String> lines = await splitLines(<List<int>>[
        utf8.encode('foo\nba'),
        utf8.encode('r\r\nbaz\n'),
      ]);
      expect(lines, <String>['foo\n', 'bar\r\n', 'baz\n']);
    });

    test('decodes malformed UTF-8 to replacement characters', () async {
      // In Latin-1, 'é' is 0xE9, a UTF-8 lead byte that is not followed by a
      // continuation byte here.
      final List<String> lines = await splitLines(<List<int>>[latin1.encode('café\n')]);
      expect(lines, <String>['caf\uFFFD\n']);
    });

    test('decodes multi-byte characters split across chunks', () async {
      final List<String> lines = await splitLines(<List<int>>[
        <int>[0x63, 0x61, 0x66, 0xC3],
        <int>[0xA9, 0x0A],
      ]);
      expect(lines, <String>['café\n']);
    });

    test('does not emit bytes after the last line feed', () async {
      final List<String> lines = await splitLines(<List<int>>[utf8.encode('foo\nbar')]);
      expect(lines, <String>['foo\n']);
    });
  });

  test('formatTable', () {
    expect(formatTable(<List<String>>[]), isEmpty);

    expect(() => formatTable(<List<String>>[<String>[]]), throwsException);
    expect(() => formatTable(<List<String>>[<String>[], <String>[]]), throwsException);

    expect(
      formatTable(<List<String>>[
        <String>['Col1', 'Col2'],
        <String>['Value1', 'Value2'],
      ]).join('\n'),
      '''
Col1   • Col2
Value1 • Value2''',
    );

    expect(
      formatTable(<List<String>>[
        <String>['A', 'B', 'C'],
        <String>['LongValue', 'Short', 'Tiny'],
      ]).join('\n'),
      '''
A         • B     • C
LongValue • Short • Tiny''',
    );

    expect(
      formatTable(<List<String>>[
        <String>['A', 'B'],
        <String>['1', '2'],
      ], separator: ' | ').join('\n'),
      '''
A | B
1 | 2''',
    );
  });

  test('formatTable with indent', () {
    expect(
      formatTable(<List<String>>[
        <String>['A', 'B'],
        <String>['1', '2'],
      ], indent: 2).join('\n'),
      '''
  A • B
  1 • 2''',
    );
  });
}
