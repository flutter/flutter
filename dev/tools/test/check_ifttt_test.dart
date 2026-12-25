// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

@TestOn('vm')
library;

import 'dart:io' as io;

import 'package:test/test.dart';

import '../bin/check_ifttt.dart' as check_ifttt;

// The fixtures spell the directives as %IF% and %THEN% so that this file holds
// no real directives for `check_ifttt.dart --validate-all` to find.
const String _if =
    'LINT.'
    'IfChange';
const String _then =
    'LINT.'
    'ThenChange';

/// Dedents [text] like Python's `textwrap.dedent`, drops leading newlines, and
/// replaces the %IF% and %THEN% placeholders.
String fixture(String text) {
  final List<String> lines = text.split('\n');
  int? indent;
  for (final line in lines) {
    if (line.trim().isEmpty) {
      continue;
    }
    final int width = line.length - line.trimLeft().length;
    if (indent == null || width < indent) {
      indent = width;
    }
  }
  final String dedented = <String>[
    for (final line in lines)
      if (line.trim().isEmpty) '' else line.substring(indent!),
  ].join('\n');
  return dedented
      .replaceFirst(RegExp(r'^\n+'), '')
      .replaceAll('%IF%', _if)
      .replaceAll('%THEN%', _then);
}

check_ifttt.ParsedFile parse(String text, {String path = 'a.dart'}) =>
    check_ifttt.parseContent(path, fixture(text));

List<(int, String)> errorMessages(check_ifttt.ParsedFile parsed) => <(int, String)>[
  for (final check_ifttt.Problem problem in parsed.errors) (problem.line, problem.message),
];

List<(String?, String?)> pathsAndLabels(Iterable<check_ifttt.Target> targets) =>
    <(String?, String?)>[
      for (final check_ifttt.Target target in targets) (target.path, target.label),
    ];

final String _devNull = io.Platform.isWindows ? 'NUL' : '/dev/null';

final Map<String, String> _gitEnvironment = <String, String>{
  'GIT_CONFIG_NOSYSTEM': '1',
  'GIT_CONFIG_GLOBAL': _devNull,
  'GIT_AUTHOR_NAME': 'Test',
  'GIT_AUTHOR_EMAIL': 'test@example.com',
  'GIT_COMMITTER_NAME': 'Test',
  'GIT_COMMITTER_EMAIL': 'test@example.com',
};

/// A temporary git repository to run the checker against.
class TestRepo {
  TestRepo() : directory = io.Directory.systemTemp.createTempSync('check_ifttt_test_') {
    git(<String>['init', '-q']);
    git(<String>['config', 'core.hooksPath', _devNull]);
    git(<String>['config', 'commit.gpgsign', 'false']);
  }

  final io.Directory directory;

  String get path => directory.path;

  void dispose() {
    directory.deleteSync(recursive: true);
  }

  String git(List<String> arguments) {
    final io.ProcessResult result = io.Process.runSync(
      'git',
      arguments,
      workingDirectory: path,
      environment: _gitEnvironment,
    );
    if (result.exitCode != 0) {
      fail('git ${arguments.join(' ')} failed: ${result.stderr}');
    }
    return result.stdout as String;
  }

  io.File file(String relativePath) => io.File('$path/$relativePath');

  void write(String relativePath, String text) {
    file(relativePath)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(fixture(text));
  }

  void replace(String relativePath, String old, String replacement) {
    final String content = file(relativePath).readAsStringSync();
    expect(content, contains(old));
    file(relativePath).writeAsStringSync(content.replaceAll(old, replacement));
  }

  void remove(String relativePath) {
    git(<String>['rm', '-q', relativePath]);
  }

  String commit([String message = 'change']) {
    git(<String>['add', '-A']);
    git(<String>['commit', '-q', '--allow-empty', '-m', message]);
    return git(<String>['rev-parse', 'HEAD']).trim();
  }

  (int, String) validate() {
    final output = StringBuffer();
    final reporter = check_ifttt.Reporter(githubAnnotations: false, out: output);
    final int errors = check_ifttt.validateAll(path, reporter);
    return (errors, output.toString());
  }

  (int, String) check(
    String base, {
    String head = 'HEAD',
    String? prBody,
    bool annotations = false,
  }) {
    final output = StringBuffer();
    final reporter = check_ifttt.Reporter(githubAnnotations: annotations, out: output);
    final int errors = check_ifttt.checkDiff(path, base, head, reporter, prBody: prBody);
    return (errors, output.toString());
  }
}

const String _dart = '''
    import 'x.dart';

    // %IF%(abi)
    const String arm = 'armeabi-v7a';
    const String arm64 = 'arm64-v8a';
    // %THEN%(gradle/Constants.kt:abi)

    void main() {}
    ''';

const String _kotlin = '''
    package x

    // %IF%(abi)
    const val ARM = "armeabi-v7a"
    const val ARM64 = "arm64-v8a"
    // %THEN%(//lib/abi.dart:abi)

    fun unrelated() = 1
    ''';

void main() {
  group('parseContent', () {
    test('unlabeled single target', () {
      final check_ifttt.ParsedFile parsed = parse('''
        // %IF%
        const int x = 1;
        // %THEN%(b.kt)
        ''');
      expect(parsed.errors, isEmpty);
      expect(parsed.blocks, hasLength(1));
      final check_ifttt.Block block = parsed.blocks.single;
      expect(block.label, isNull);
      expect((block.start, block.end), (1, 3));
      expect(pathsAndLabels(block.targets), <(String?, String?)>[('b.kt', null)]);
    });

    test('labels, quotes and comment styles', () {
      final check_ifttt.ParsedFile parsed = parse('''
        # %IF%(hash)
        x = 1
        # %THEN%("b.py:other")
        <!-- %IF%('xml.label-1') -->
        <a/>
        <!-- %THEN%('//dir/c.xml') -->
        /* %IF%(block) */
        int y;
        /* %THEN%(:hash) */
        REM %IF%(bat)
        set A=1
        REM %THEN%(d.bat)
        ''', path: 'mixed.txt');
      expect(parsed.errors, isEmpty);
      expect(
        <String?>[for (final check_ifttt.Block block in parsed.blocks) block.label],
        <String>['hash', 'xml.label-1', 'block', 'bat'],
      );
      expect(
        pathsAndLabels(<check_ifttt.Target>[
          for (final check_ifttt.Block block in parsed.blocks) ...block.targets,
        ]),
        <(String?, String?)>[
          ('b.py', 'other'),
          ('dir/c.xml', null),
          (null, 'hash'),
          ('d.bat', null),
        ],
      );
    });

    test('single-line target list', () {
      final check_ifttt.ParsedFile parsed = parse('''
        // %IF%(a)
        x
        // %THEN%(["b.kt:one", 'c.dart', //d/e.gradle, :z,])
        // %IF%(z)
        y
        // %THEN%(:a)
        ''');
      expect(parsed.errors, isEmpty);
      expect(
        <String>[for (final check_ifttt.Target target in parsed.blocks[0].targets) target.text],
        <String>['b.kt:one', 'c.dart', '//d/e.gradle', ':z'],
      );
      expect(pathsAndLabels(parsed.blocks[0].targets), <(String?, String?)>[
        ('b.kt', 'one'),
        ('c.dart', null),
        ('d/e.gradle', null),
        (null, 'z'),
      ]);
    });

    test('multi-line target list', () {
      final check_ifttt.ParsedFile parsed = parse('''
        // %IF%(a)
        x
        // %THEN%([
        //     //b/c.kt:one,
        //     "d.dart",
        // ])
        // %IF%(after)
        y
        // %THEN%(e.dart)
        ''');
      expect(parsed.errors, isEmpty);
      expect((parsed.blocks[0].start, parsed.blocks[0].end), (1, 3));
      expect(pathsAndLabels(parsed.blocks[0].targets), <(String?, String?)>[
        ('b/c.kt', 'one'),
        ('d.dart', null),
      ]);
      expect(parsed.blocks[1].label, 'after');
      expect((parsed.blocks[1].start, parsed.blocks[1].end), (7, 9));
    });

    test('multi-line target list in a block comment', () {
      final check_ifttt.ParsedFile parsed = parse('''
        /* %IF% */
        x
        /* %THEN%([
             b.kt,
             c.kt
           ]) */
        ''');
      expect(parsed.errors, isEmpty);
      expect(
        <String?>[for (final check_ifttt.Target target in parsed.blocks[0].targets) target.path],
        <String>['b.kt', 'c.kt'],
      );
    });

    test('CRLF line endings', () {
      final String content = fixture('''
        // %IF%(a)
        x
        // %THEN%(b.kt)
        ''').replaceAll('\n', '\r\n');
      final check_ifttt.ParsedFile parsed = check_ifttt.parseContent('a.dart', content);
      expect(parsed.errors, isEmpty);
      expect(parsed.blocks[0].targets[0].path, 'b.kt');
    });

    test('directives outside comments are ignored', () {
      final check_ifttt.ParsedFile parsed = parse('''
        final String a = '// %IF%(x)';
        print("# %THEN%(b.kt)");
        foo(); // %IF%
        The %IF% directive starts a block.
        ''');
      expect(parsed.errors, isEmpty);
      expect(parsed.blocks, isEmpty);
    });

    test('Markdown code fences are ignored', () {
      final check_ifttt.ParsedFile parsed = parse('''
        Example:
        ```dart
        // %IF%(example)
        const x = 1;
        // %THEN%(other.kt:example)
        ```
        <!-- %IF%(real) -->
        text
        <!-- %THEN%(b.md) -->
        ''', path: 'README.md');
      expect(parsed.errors, isEmpty);
      expect(
        <String?>[for (final check_ifttt.Block block in parsed.blocks) block.label],
        <String>['real'],
      );
    });

    test('code fences are not special outside Markdown', () {
      final check_ifttt.ParsedFile parsed = parse('''
        ```
        // %IF%
        x
        // %THEN%(b.kt)
        ```
        ''');
      expect(parsed.blocks, hasLength(1));
    });

    test('nested', () {
      final check_ifttt.ParsedFile parsed = parse('''
        // %IF%(a)
        // %IF%(b)
        x
        // %THEN%(c.kt)
        ''');
      expect(errorMessages(parsed), <(int, String)>[
        (2, 'nested LINT.IfChange; the LINT.IfChange on line 1 has no LINT.ThenChange'),
      ]);
    });

    test('unclosed', () {
      final check_ifttt.ParsedFile parsed = parse('''
        x
        // %IF%(a)
        y
        ''');
      expect(errorMessages(parsed), <(int, String)>[
        (2, 'LINT.IfChange without a LINT.ThenChange'),
      ]);
    });

    test('orphan LINT.ThenChange', () {
      final check_ifttt.ParsedFile parsed = parse('''
        x
        // %THEN%(b.kt)
        ''');
      expect(errorMessages(parsed), <(int, String)>[
        (2, 'LINT.ThenChange without a LINT.IfChange'),
      ]);
    });

    test('duplicate label', () {
      final check_ifttt.ParsedFile parsed = parse('''
        // %IF%(a)
        x
        // %THEN%(b.kt)
        // %IF%(a)
        y
        // %THEN%(c.kt)
        ''');
      expect(errorMessages(parsed), <(int, String)>[
        (4, 'duplicate label "a"; it is also used on line 1'),
      ]);
    });

    test('self target', () {
      final check_ifttt.ParsedFile parsed = parse('''
        // %IF%(a)
        x
        // %THEN%(:a)
        ''');
      expect(errorMessages(parsed), <(int, String)>[(3, 'target ":a" points at its own block')]);
    });

    test('syntax errors', () {
      const cases = <String, String>{
        '// %IF% is great': 'malformed LINT.IfChange',
        '// %IF%()': 'malformed LINT.IfChange',
        '// %IF%(bad label)': 'malformed LINT.IfChange',
        '// %IF%s': 'malformed LINT.IfChange',
        '// %THEN% b.kt': 'malformed LINT.ThenChange',
        '// %THEN%()': 'LINT.ThenChange needs at least one target',
        '// %THEN%([])': 'LINT.ThenChange needs at least one target',
        '// %THEN%(a.kt, b.kt)': 'use LINT.ThenChange([a, b])',
        '// %THEN%([a.kt, , b.kt])': 'empty target',
        '// %THEN%([a.kt)': 'must end with "]"',
        '// %THEN%("a.kt)': 'unbalanced quotes',
        '// %THEN%(../a.kt)': 'must be a normalized path',
        '// %THEN%(/a.kt)': 'must be a normalized path',
        '// %THEN%(a/./b.kt)': 'must be a normalized path',
        '// %THEN%(a.kt:bad/label)': 'invalid label',
        '// %THEN%(a.kt) trailing': 'unexpected text after',
        '// %THEN%([\n// a.kt,\n': 'unterminated LINT.ThenChange',
      };
      cases.forEach((String line, String expected) {
        final check_ifttt.ParsedFile parsed = parse(
          line.contains('%THEN%') ? '// %IF%(ok)\nx\n$line\n' : '$line\n',
        );
        expect(parsed.errors, hasLength(1), reason: '$line: ${errorMessages(parsed)}');
        expect(parsed.errors.single.message, contains(expected), reason: line);
      });
    });

    test('unterminated list stops at the next directive', () {
      final check_ifttt.ParsedFile parsed = parse('''
        // %IF%(a)
        x
        // %THEN%([b.kt,
        // %IF%(c)
        y
        // %THEN%(d.kt)
        ''');
      expect(errorMessages(parsed), <(int, String)>[
        (3, 'unterminated LINT.ThenChange; expected ")"'),
      ]);
      expect(
        <String?>[for (final check_ifttt.Block block in parsed.blocks) block.label],
        <String>['c'],
      );
    });

    test('contains is strict', () {
      final check_ifttt.Block block = parse('''
        // %IF%
        x
        // %THEN%(b.kt)
        ''').blocks.single;
      expect(block.contains(<int>{1}), isFalse);
      expect(block.contains(<int>{2}), isTrue);
      expect(block.contains(<int>{3}), isFalse);
    });
  });

  group('helpers', () {
    test('findNoIfttt', () {
      expect(check_ifttt.findNoIfttt(<String>['Fixes x.\n\nNO_IFTTT=targets move in #123\n']), (
        'targets move in #123',
        false,
      ));
      expect(check_ifttt.findNoIfttt(<String>['NO_IFTTT=', 'NO_IFTTT= because']), (
        'because',
        true,
      ));
      expect(check_ifttt.findNoIfttt(<String>['NO_IFTTT=   \nmore']), (null, true));
      expect(check_ifttt.findNoIfttt(<String?>[null, 'nothing here', 'XNO_IFTTT=reason']), (
        null,
        false,
      ));
      expect(check_ifttt.findNoIfttt(<String>['  NO_IFTTT=indented reason']), (
        'indented reason',
        false,
      ));
      expect(check_ifttt.findNoIfttt(<String>['NO_IFTTT=<reason>']), (null, true));
    });

    test('findNoIfttt ignores mentions in the middle of a sentence', () {
      expect(check_ifttt.findNoIfttt(<String>['Add `NO_IFTTT=<reason>` to skip.']), (null, false));
      expect(check_ifttt.findNoIfttt(<String>['Use NO_IFTTT=why to skip the check.']), (
        null,
        false,
      ));
      expect(check_ifttt.findNoIfttt(<String>['- NO_IFTTT=bullet']), (null, false));
      expect(
        check_ifttt.findNoIfttt(<String>['Mention NO_IFTTT=x here.\nNO_IFTTT=real reason\n']),
        ('real reason', false),
      );
    });

    test('GitHub annotations are escaped', () {
      final output = StringBuffer();
      final reporter = check_ifttt.Reporter(githubAnnotations: true, out: output);
      reporter.error('dir/a,b:c.dart', 7, '50% done\nnext line');
      reporter.warning('skipped: 100%');
      expect(
        output.toString(),
        '::error file=dir/a%2Cb%3Ac.dart,line=7::50%25 done%0Anext line\n'
        '::warning::skipped: 100%25\n',
      );
    });

    test('plain errors', () {
      final output = StringBuffer();
      final reporter = check_ifttt.Reporter(githubAnnotations: false, out: output);
      reporter.error('a.dart', 3, 'bad');
      expect(output.toString(), 'a.dart:3: error: bad\n');
      expect(reporter.count, 1);
    });

    test('unquoteDiffPath', () {
      expect(check_ifttt.unquoteDiffPath('b/plain.txt'), 'b/plain.txt');
      expect(check_ifttt.unquoteDiffPath(r'"b/tab\there"'), 'b/tab\there');
      expect(check_ifttt.unquoteDiffPath(r'"b/\303\251.txt"'), 'b/\u00e9.txt');
      expect(check_ifttt.unquoteDiffPath(r'"b/quote\"d"'), 'b/quote"d');
    });
  });

  group('validateAll', () {
    late TestRepo repo;

    setUp(() {
      repo = TestRepo();
    });

    tearDown(() {
      repo.dispose();
    });

    test('valid repository', () {
      repo.write('lib/abi.dart', _dart);
      repo.write('gradle/Constants.kt', _kotlin);
      repo.write('README.md', '''
        ```
        // %IF%(example)
        // %THEN%(missing.kt:example)
        ```
        ''');
      repo.commit();
      final (int errors, String output) = repo.validate();
      expect(errors, 0, reason: output);
      expect(output, contains('Checked 2 LINT.IfChange block(s) in 3 file(s): 0 error(s).'));
    });

    test('missing target file and label', () {
      repo.write('lib/abi.dart', '''
        // %IF%(abi)
        x
        // %THEN%([gradle/Missing.kt, gradle/Constants.kt:nope, :also_missing])
        ''');
      repo.write('gradle/Constants.kt', _kotlin);
      repo.commit();
      final (int errors, String output) = repo.validate();
      expect(errors, 3, reason: output);
      expect(
        output,
        contains('lib/abi.dart:3: error: target file "gradle/Missing.kt" does not exist'),
      );
      expect(
        output,
        contains(
          'lib/abi.dart:3: error: target "gradle/Constants.kt:nope": '
          'no LINT.IfChange(nope) in gradle/Constants.kt',
        ),
      );
      expect(
        output,
        contains('target ":also_missing": no LINT.IfChange(also_missing) in lib/abi.dart'),
      );
    });

    test('syntax errors are reported', () {
      repo.write('a.py', '''
        # %IF%(a)
        x = 1
        ''');
      repo.commit();
      final (int errors, String output) = repo.validate();
      expect(errors, 1);
      expect(output, contains('a.py:1: error: LINT.IfChange without a LINT.ThenChange'));
    });

    test('no directives', () {
      repo.write('a.txt', 'hello\n');
      repo.commit();
      expect(repo.validate().$1, 0);
    });
  });

  group('checkDiff', () {
    late TestRepo repo;
    late String base;

    setUp(() {
      repo = TestRepo();
      repo.write('lib/abi.dart', _dart);
      repo.write('gradle/Constants.kt', _kotlin);
      repo.write('notes.txt', 'one\ntwo\n');
      base = repo.commit('base');
    });

    tearDown(() {
      repo.dispose();
    });

    test('no changes', () {
      expect(repo.check(base, head: base).$1, 0);
    });

    test('change outside a block passes', () {
      repo.replace('lib/abi.dart', 'void main() {}', 'void main() { print(1); }');
      repo.commit();
      expect(repo.check(base).$1, 0);
    });

    test('guarded change without target fails', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(
        output,
        contains(
          'lib/abi.dart:3: error: lines guarded by LINT.IfChange(abi) changed, '
          'but this target did not: gradle/Constants.kt:abi.',
        ),
      );
    });

    test('guarded change with target passes', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.replace('gradle/Constants.kt', '"arm64-v8a"', '"arm64"');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 0, reason: output);
    });

    test('labeled target needs a change inside the target block', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.replace('gradle/Constants.kt', 'fun unrelated() = 1', 'fun unrelated() = 2');
      repo.commit();
      expect(repo.check(base).$1, 1);
    });

    test('unlabeled target needs any change', () {
      repo.write('a.dart', '''
        // %IF%
        guarded
        // %THEN%(notes.txt)
        ''');
      final String base = repo.commit();
      repo.replace('a.dart', 'guarded', 'changed');
      repo.commit();
      expect(repo.check(base).$1, 1);
      repo.replace('notes.txt', 'two', 'three');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 0, reason: output);
    });

    test('adding a guarded line triggers', () {
      repo.replace(
        'lib/abi.dart',
        'const String arm64',
        "const String x86 = 'x86';\nconst String arm64",
      );
      repo.commit();
      expect(repo.check(base).$1, 1);
    });

    test('deleting a guarded line triggers', () {
      repo.replace('lib/abi.dart', "const String arm = 'armeabi-v7a';\n", '');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(output, contains('lib/abi.dart:3: error:'));
    });

    test('adding only annotations passes', () {
      repo.write('a.dart', 'int a = 1;\nint b = 2;\n');
      repo.write('b.kt', 'val a = 1\n');
      final String base = repo.commit();
      repo.write('a.dart', '''
        // %IF%(x)
        int a = 1;
        // %THEN%(b.kt:x)
        int b = 2;
        ''');
      repo.write('b.kt', '''
        // %IF%(x)
        val a = 1
        // %THEN%(a.dart:x)
        ''');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 0, reason: output);
    });

    test('editing only directive lines passes', () {
      repo.replace(
        'lib/abi.dart',
        '// $_then(gradle/Constants.kt:abi)',
        '// $_then([gradle/Constants.kt:abi, notes.txt])',
      );
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 0, reason: output);
    });

    test('blank line changes are ignored', () {
      repo.replace('lib/abi.dart', 'const String arm64', '\n\nconst String arm64');
      repo.commit();
      expect(repo.check(base).$1, 0);
      repo.replace('lib/abi.dart', '\n\nconst String arm64', 'const String arm64');
      repo.commit();
      expect(repo.check('HEAD^1').$1, 0);
    });

    test('a blank line in the target block does not update it', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.replace('gradle/Constants.kt', 'const val ARM64', '\nconst val ARM64');
      repo.commit();
      expect(repo.check(base).$1, 1);
    });

    test('a whitespace-only change to a line still counts', () {
      repo.replace('lib/abi.dart', 'const String arm64', '  const String arm64');
      repo.commit();
      expect(repo.check(base).$1, 1);
    });

    test('updating only some targets fails', () {
      repo.write('a.dart', '''
        // %IF%
        guarded
        // %THEN%([
        //   notes.txt,
        //   gradle/Constants.kt:abi,
        // ])
        ''');
      final String base = repo.commit();
      repo.replace('a.dart', 'guarded', 'changed');
      repo.replace('notes.txt', 'two', 'three');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(output, contains('but this target did not: gradle/Constants.kt:abi.'));
    });

    test('same-file label', () {
      repo.write('a.dart', '''
        // %IF%(one)
        a
        // %THEN%(:two)
        b
        // %IF%(two)
        c
        // %THEN%(:one)
        ''');
      final String base = repo.commit();
      repo.replace('a.dart', 'a\n', 'A\n');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(output, contains('LINT.IfChange(one) changed, but this target did not: :two.'));
      repo.replace('a.dart', 'c\n', 'C\n');
      repo.commit();
      expect(repo.check(base).$1, 0);
    });

    test('deleting a file requires its targets to change', () {
      repo.remove('lib/abi.dart');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(output, contains('lib/abi.dart:3: error:'));
    });

    test('deleting both files passes', () {
      repo.remove('lib/abi.dart');
      repo.remove('gradle/Constants.kt');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 0, reason: output);
    });

    test('deleting the target file passes', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.remove('gradle/Constants.kt');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 0, reason: output);
    });

    test('removing a whole block triggers', () {
      repo.replace(
        'lib/abi.dart',
        fixture('''
        // %IF%(abi)
        const String arm = 'armeabi-v7a';
        const String arm64 = 'arm64-v8a';
        // %THEN%(gradle/Constants.kt:abi)
        '''),
        '',
      );
      repo.commit();
      expect(repo.check(base).$1, 1);
    });

    test('a removed block is checked when another block moves to its line', () {
      repo.write('a.dart', '''
        // %IF%(a)
        x
        // %THEN%(notes.txt)
        // %IF%(b)
        y
        // %THEN%(gradle/Constants.kt)
        ''');
      final String base = repo.commit();
      repo.write('a.dart', '''
        // %IF%(b)
        Y
        // %THEN%(gradle/Constants.kt)
        ''');
      repo.replace('gradle/Constants.kt', 'fun unrelated() = 1', 'fun unrelated() = 2');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(
        output,
        contains(
          'a.dart:1: error: lines guarded by LINT.IfChange(a) changed, '
          'but this target did not: notes.txt.',
        ),
      );
      expect(output, contains('2 changed LINT.IfChange block(s)'));
    });

    test('a removed unlabeled block is checked when another block moves to its line', () {
      repo.write('a.dart', '''
        // %IF%
        x
        // %THEN%(notes.txt)
        // %IF%(b)
        y
        // %THEN%(gradle/Constants.kt)
        ''');
      final String base = repo.commit();
      repo.write('a.dart', '''
        // %IF%(b)
        Y
        // %THEN%(gradle/Constants.kt)
        ''');
      repo.replace('gradle/Constants.kt', 'fun unrelated() = 1', 'fun unrelated() = 2');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(
        output,
        contains(
          'a.dart:1: error: lines guarded by LINT.IfChange changed, '
          'but this target did not: notes.txt.',
        ),
      );
    });

    test('a pure rename passes', () {
      repo.git(<String>['mv', 'gradle/Constants.kt', 'gradle/Renamed.kt']);
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 0, reason: output);
    });

    test('a rename with a guarded change fails', () {
      repo.git(<String>['mv', 'lib/abi.dart', 'lib/abi_renamed.dart']);
      repo.replace('lib/abi_renamed.dart', "'arm64-v8a'", "'arm64'");
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(output, contains('lib/abi_renamed.dart:3: error:'));
    });

    test('a renamed target with a change passes', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.replace('lib/abi.dart', 'gradle/Constants.kt:abi', 'gradle/Renamed.kt:abi');
      repo.git(<String>['mv', 'gradle/Constants.kt', 'gradle/Renamed.kt']);
      repo.replace('gradle/Renamed.kt', '"arm64-v8a"', '"arm64"');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 0, reason: output);
    });

    test('a new file with a block', () {
      repo.write('new.dart', '''
        // %IF%
        x
        // %THEN%(notes.txt)
        ''');
      repo.commit();
      final (int errors, String output) = repo.check(base);
      expect(errors, 1, reason: output);
      expect(output, contains('new.dart:1: error:'));
    });

    test('a deleted SQL-style line is not a patch header', () {
      repo.write('q.sql', '''
        -- %IF%
        -- not a header
        -- %THEN%(notes.txt)
        ''');
      final String base = repo.commit();
      repo.replace('q.sql', '-- not a header\n', '');
      repo.commit();
      expect(repo.check(base).$1, 1);
    });

    test('NO_IFTTT in the PR description passes', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.commit();
      final (int errors, String output) = repo.check(
        base,
        prBody: 'Text\r\nNO_IFTTT=Kotlin side lands in #1\r\n',
      );
      expect(errors, 0, reason: output);
      expect(
        output,
        contains('Skipping 1 IFTTT violation(s) because of NO_IFTTT=Kotlin side lands in #1'),
      );
    });

    test('NO_IFTTT in a commit message passes', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.commit('Change ABI\n\nNO_IFTTT=intentional divergence');
      expect(repo.check(base).$1, 0);
    });

    test('NO_IFTTT in prose does not skip', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.commit('Explain the flag\n\nThe description contains NO_IFTTT=<reason>.');
      var (int errors, String output) = repo.check(
        base,
        prBody: 'Add `NO_IFTTT=reason` to skip it.',
      );
      expect(errors, 1, reason: output);
      (errors, output) = repo.check(base, prBody: 'Docs.\nNO_IFTTT=Kotlin follows in #2\n');
      expect(errors, 0, reason: output);
    });

    test('an empty NO_IFTTT fails', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.commit();
      final (int errors, String output) = repo.check(base, prBody: 'NO_IFTTT=\n');
      expect(errors, 1, reason: output);
      expect(output, contains('NO_IFTTT= needs a reason'));
    });

    test('NO_IFTTT does not skip syntax errors', () {
      repo.write('bad.dart', '''
        // %IF%(a)
        x
        ''');
      repo.commit();
      final (int errors, String output) = repo.check(base, prBody: 'NO_IFTTT=please');
      expect(errors, 1, reason: output);
      expect(output, contains('bad.dart:1: error: LINT.IfChange without a LINT.ThenChange'));
    });

    test('GitHub annotations', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.commit();
      final (int errors, String output) = repo.check(base, annotations: true);
      expect(errors, 1);
      expect(
        output,
        contains('::error file=lib/abi.dart,line=3::lines guarded by LINT.IfChange(abi) changed'),
      );
    });

    test('command line', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.commit();

      (int, String, String) run(List<String> arguments, {String prBody = ''}) {
        final out = StringBuffer();
        final err = StringBuffer();
        final int code = check_ifttt.run(
          arguments,
          out: out,
          err: err,
          environment: <String, String>{'PR_BODY': prBody},
          workingDirectory: repo.path,
        );
        return (code, out.toString(), err.toString());
      }

      final (int failed, String failedOutput, _) = run(<String>[
        '--validate-all',
        '--base',
        'HEAD^1',
        '--head',
        'HEAD',
        '--github-annotations',
      ]);
      expect(failed, 1, reason: failedOutput);
      expect(failedOutput, contains('::error file=lib/abi.dart,line=3::'));
      final (int skipped, String skippedOutput, _) = run(<String>[
        '--base=HEAD^1',
      ], prBody: 'NO_IFTTT=reason');
      expect(skipped, 0, reason: skippedOutput);
      final (int valid, String validOutput, _) = run(<String>['--validate-all']);
      expect(valid, 0, reason: validOutput);
      final (int usage, _, String usageError) = run(<String>[]);
      expect(usage, 2);
      expect(usageError, contains('pass --validate-all, --base <ref>, or both'));
      expect(run(<String>['--base']).$1, 2);
      expect(run(<String>['--validate-all', 'extra']).$1, 2);
      final (int badRef, String badRefOutput, _) = run(<String>['--base', 'no-such-ref']);
      expect(badRef, 1);
      expect(badRefOutput, contains('error'));
    });

    test('the script runs without package dependencies', () {
      repo.replace('lib/abi.dart', "'arm64-v8a'", "'arm64'");
      repo.commit();
      // A copy outside of any package has no package configuration, so this
      // fails if the script imports anything but dart: libraries. The copy
      // isn't tracked by git, so the checker ignores it.
      final String script = io.File('bin/check_ifttt.dart')
          .copySync(repo.file('check.dart').path)
          .path;
      final io.ProcessResult result = io.Process.runSync(
        _dartExecutable(),
        <String>[script, '--validate-all', '--base', 'HEAD^1'],
        workingDirectory: repo.path,
        environment: <String, String>{'PR_BODY': ''},
      );
      expect(result.exitCode, 1, reason: '${result.stdout}${result.stderr}');
      expect(
        result.stdout,
        contains('lib/abi.dart:3: error: lines guarded by LINT.IfChange(abi) changed'),
      );
    });
  });
}

/// Returns the Dart executable to run the script with.
///
/// `flutter test` runs tests in `flutter_tester`, so this falls back to the
/// Dart SDK in the Flutter cache.
String _dartExecutable() {
  final String executable = io.Platform.resolvedExecutable;
  final String name = executable.split(io.Platform.pathSeparator).last;
  if (name == 'dart' || name == 'dart.exe') {
    return executable;
  }
  // The tests run in dev/tools.
  final String flutterRoot =
      io.Platform.environment['FLUTTER_ROOT'] ?? io.Directory.current.parent.parent.path;
  return <String>[
    flutterRoot,
    'bin',
    'cache',
    'dart-sdk',
    'bin',
    if (io.Platform.isWindows) 'dart.exe' else 'dart',
  ].join(io.Platform.pathSeparator);
}
