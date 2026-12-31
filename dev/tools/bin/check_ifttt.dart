// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Checks "if this, then that" (IFTTT) annotations.
///
/// A block of lines that must stay in sync with code somewhere else is
/// wrapped in a pair of directives, each on its own comment line: a
/// `LINT.IfChange` or `LINT.IfChange(label)` line before the guarded lines,
/// and a `LINT.ThenChange(path/to/other_file.kt:other_label)` line after
/// them.
///
/// The directives may use any line comment syntax (for example `//`, `#`,
/// `/*`, `*`, `<!--`, `--`, `;`, `::` or `REM`). `LINT.ThenChange` takes one
/// target or a bracketed list of targets, such as
/// `LINT.ThenChange([path/to/a.dart, //path/to/b.kt:label, :label_in_this_file])`.
/// A list may continue over several comment lines and may end with a comma.
///
/// Modes:
///
///  * `--validate-all` checks every directive in the files tracked by git:
///    syntax, unique labels, nesting, and that every target file and target
///    label exists.
///  * `--base <ref> --head <ref>` checks a diff. When a line strictly between
///    a `LINT.IfChange` line and its `LINT.ThenChange` line is added, changed
///    or removed, every target must change in the same diff. Adding or
///    removing blank lines doesn't count. A labeled target needs a change
///    strictly inside the target block; an unlabeled target needs any change
///    to the file.
///
///    A line that starts with `NO_IFTTT=<reason>` in the pull request
///    description (the `PR_BODY` environment variable) skips these co-change
///    violations. Directive syntax errors still fail. The reason can't be
///    empty or the literal `<reason>`, and a mention in the middle of a
///    sentence doesn't count. Such a line also works in a commit message in
///    `base..head`, but only for commits that are present locally: CI checks
///    out the merge commit with `fetch-depth: 2`, so there only the
///    description is reliable.
///
/// The script imports only `dart:` libraries and runs git, so CI can run it
/// with `bin/dart` without fetching any packages.
library;

import 'dart:convert';
import 'dart:io';

/// The path of this script, used when reporting errors that have no source
/// location.
const String _scriptPath = 'dev/tools/bin/check_ifttt.dart';

/// The characters that count as whitespace: Unicode whitespace and the ASCII
/// information separators U+001C to U+001F, but not the byte order mark.
///
/// `\s` and [String.trim] also match U+FEFF, so this is used instead to keep
/// a byte order mark from hiding a directive or blanking a line.
const String _space =
    r'[\t\n\x0B\f\r\x1C-\x1F \x85\xA0\u1680\u2000-\u200A\u2028\u2029\u202F\u205F\u3000]';

/// Comment tokens that may start a directive line, or a continuation line of
/// a multi-line target list. `REM` must not be followed by a letter, digit or
/// underscore.
const String _commentToken = r'(?://+|#+|;+|--|<!--|/\*+|\*+|::|[Rr][Ee][Mm](?![\p{L}\p{N}_]))';

/// A line holding a directive: optional indentation, a comment token, optional
/// spaces, then the directive name.
final RegExp _directive = RegExp(
  '^$_space*$_commentToken$_space*'
  r'LINT\.(?<kind>IfChange|ThenChange)(?<rest>.*)$',
  unicode: true,
  dotAll: true,
);
final RegExp _continuationPrefix = RegExp('^$_space*$_commentToken?', unicode: true);
const String _labelPattern = r'[A-Za-z0-9_.\-]+';
final RegExp _label = RegExp('^$_labelPattern\$');
final RegExp _ifChangeRest = RegExp(
  '''^(?:\\($_space*(?<quote>['"]?)(?<label>$_labelPattern)\\k<quote>$_space*\\))?'''
  '$_space*(?:-->|\\*/)?$_space*\$',
);
final RegExp _commentEnd = RegExp('^$_space*(?:-->|\\*/)?$_space*\$');
final RegExp _fence = RegExp('^$_space*(?:```|~~~)');
final RegExp _containsSpace = RegExp(_space);
final RegExp _spaceCharacter = RegExp('^$_space\$');

/// Removes leading and trailing [_space] characters from [text].
String _strip(String text) {
  var start = 0;
  int end = text.length;
  while (start < end && _spaceCharacter.hasMatch(text[start])) {
    start += 1;
  }
  while (end > start && _spaceCharacter.hasMatch(text[end - 1])) {
    end -= 1;
  }
  return text.substring(start, end);
}

/// `NO_IFTTT=<reason>` only counts at the start of a line, so that prose that
/// mentions it doesn't skip the check.
final RegExp _noIfttt = RegExp(r'^[ \t]*NO_IFTTT=(?<reason>[^\r\n]*)');
final RegExp _hunk = RegExp(r'^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@');

/// The most lines that a multi-line `LINT.ThenChange` target list may span.
const int _maxThenChangeLines = 100;

/// A `LINT.ThenChange` target: a file, a block in a file, or both.
class Target {
  /// Creates a target parsed from [text].
  const Target(this.text, this.path, this.label);

  /// The target as written in the directive.
  final String text;

  /// The repository-relative path, or null for the file that holds the
  /// directive.
  final String? path;

  /// The label of the target block, or null for the whole file.
  final String? label;

  /// Returns the repository-relative path that this target names.
  String resolve(String currentPath) => path ?? currentPath;
}

/// Lines guarded by a `LINT.IfChange` / `LINT.ThenChange` pair.
class Block {
  /// Creates a block.
  const Block(this.path, this.label, this.start, this.end, this.targets);

  /// The repository-relative path of the file that holds the block.
  final String path;

  /// The label of the `LINT.IfChange` directive, if any.
  final String? label;

  /// The 1-based line of `LINT.IfChange`.
  final int start;

  /// The 1-based line on which `LINT.ThenChange` starts.
  final int end;

  /// The targets listed in `LINT.ThenChange`.
  final List<Target> targets;

  /// Whether any line number in [lines] is strictly inside the block.
  bool contains(Iterable<int> lines) => lines.any((int line) => start < line && line < end);

  /// The opening directive, for messages.
  String describe() => label == null ? 'LINT.IfChange' : 'LINT.IfChange($label)';
}

/// An error found in a file.
class Problem {
  /// Creates a problem at [line] of [path].
  const Problem(this.path, this.line, this.message);

  /// The repository-relative path of the file.
  final String path;

  /// The 1-based line number.
  final int line;

  /// The description of the error.
  final String message;
}

/// The directives in one file.
class ParsedFile {
  /// Creates the result of parsing a file whose content is [lines].
  ParsedFile(this.lines);

  /// The lines of the file, without line terminators.
  final List<String> lines;

  /// The well-formed blocks in the file.
  final List<Block> blocks = <Block>[];

  /// The directive errors in the file.
  final List<Problem> errors = <Problem>[];

  /// Returns the line numbers whose lines hold more than whitespace.
  Set<int> nonBlank(Iterable<int> lineNumbers) => <int>{
    for (final int number in lineNumbers)
      if (0 < number && number <= lines.length && _strip(lines[number - 1]).isNotEmpty) number,
  };

  /// Returns the block with [label], or null if there is none.
  Block? blockWithLabel(String label) {
    for (final Block block in blocks) {
      if (block.label == label) {
        return block;
      }
    }
    return null;
  }
}

/// A malformed directive.
class _SyntaxError implements Exception {
  const _SyntaxError(this.message);

  final String message;
}

/// Splits text into lines the same way git numbers them.
List<String> _splitLines(String content) {
  final List<String> lines = content.split('\n');
  if (lines.isNotEmpty && lines.last.isEmpty) {
    lines.removeLast();
  }
  return <String>[
    for (final String line in lines)
      if (line.endsWith('\r')) line.substring(0, line.length - 1) else line,
  ];
}

bool _isQuote(String character) => character == "'" || character == '"';

/// Normalizes a POSIX path the way Python's `posixpath.normpath` does.
String _normalizePath(String path) {
  if (path.isEmpty) {
    return '.';
  }
  var initialSlashes = 0;
  if (path.startsWith('/')) {
    initialSlashes = path.startsWith('//') && !path.startsWith('///') ? 2 : 1;
  }
  final components = <String>[];
  for (final String component in path.split('/')) {
    if (component.isEmpty || component == '.') {
      continue;
    }
    if (component != '..' ||
        (initialSlashes == 0 && components.isEmpty) ||
        (components.isNotEmpty && components.last == '..')) {
      components.add(component);
    } else if (components.isNotEmpty) {
      components.removeLast();
    }
  }
  final String normalized = '/' * initialSlashes + components.join('/');
  return normalized.isEmpty ? '.' : normalized;
}

/// Parses one target.
Target _parseTarget(String text) {
  if (text.length >= 2 && _isQuote(text[0])) {
    if (text[text.length - 1] != text[0]) {
      throw _SyntaxError('unbalanced quotes in target $text');
    }
    text = _strip(text.substring(1, text.length - 1));
  } else if (text.isNotEmpty && (_isQuote(text[0]) || _isQuote(text[text.length - 1]))) {
    throw _SyntaxError('unbalanced quotes in target $text');
  }
  if (text.isEmpty) {
    throw const _SyntaxError('empty target');
  }
  if (_containsSpace.hasMatch(text)) {
    throw _SyntaxError('target "$text" contains whitespace');
  }
  final original = text;
  if (text.startsWith('//')) {
    text = text.substring(2);
  }
  String? path = text;
  String? label;
  if (text.startsWith(':')) {
    path = null;
    label = text.substring(1);
  } else if (text.contains(':')) {
    final int colon = text.lastIndexOf(':');
    path = text.substring(0, colon);
    label = text.substring(colon + 1);
  }
  if (label != null && !_label.hasMatch(label)) {
    throw _SyntaxError('invalid label in target "$original"');
  }
  if (path != null) {
    final String normalized = _normalizePath(path);
    if (path.isEmpty ||
        path.startsWith('/') ||
        normalized != path ||
        normalized == '.' ||
        normalized == '..' ||
        normalized.startsWith('../')) {
      throw _SyntaxError(
        'target "$original" must be a normalized path relative to the repository root',
      );
    }
  }
  return Target(original, path, label);
}

/// Parses the text between the parentheses of `LINT.ThenChange`.
List<Target> _parseTargets(String body) {
  body = _strip(body);
  final List<String> items;
  if (body.startsWith('[')) {
    if (!body.endsWith(']')) {
      throw const _SyntaxError('target list starting with "[" must end with "]"');
    }
    items = <String>[
      for (final String item in body.substring(1, body.length - 1).split(',')) _strip(item),
    ];
    if (items.isNotEmpty && items.last.isEmpty) {
      items.removeLast(); // Trailing comma.
    }
    if (items.isEmpty) {
      throw const _SyntaxError('LINT.ThenChange needs at least one target');
    }
  } else if (body.isEmpty) {
    throw const _SyntaxError('LINT.ThenChange needs at least one target');
  } else if (body.contains(',')) {
    throw const _SyntaxError('use LINT.ThenChange([a, b]) for more than one target');
  } else {
    items = <String>[body];
  }
  return <Target>[for (final String item in items) _parseTarget(item)];
}

/// Finds the `LINT.IfChange` / `LINT.ThenChange` directives in a file.
ParsedFile parseContent(String path, String content) {
  final List<String> lines = _splitLines(content);
  final result = ParsedFile(lines);
  final String lowerPath = path.toLowerCase();
  final bool skipFences = lowerPath.endsWith('.md') || lowerPath.endsWith('.markdown');
  var inFence = false;
  int? openStart;
  String? openLabel;
  final labels = <String, int>{};
  var index = 0;
  while (index < lines.length) {
    final String line = lines[index];
    final int lineNumber = index + 1;
    index += 1;
    if (skipFences && _fence.hasMatch(line)) {
      inFence = !inFence;
      continue;
    }
    if (inFence) {
      continue;
    }
    final RegExpMatch? match = _directive.firstMatch(line);
    if (match == null) {
      continue;
    }
    final String rest = match.namedGroup('rest')!;
    if (match.namedGroup('kind') == 'IfChange') {
      final RegExpMatch? restMatch = _ifChangeRest.firstMatch(rest);
      if (restMatch == null) {
        result.errors.add(
          Problem(
            path,
            lineNumber,
            'malformed LINT.IfChange; expected LINT.IfChange or LINT.IfChange(label)',
          ),
        );
        continue;
      }
      if (openStart != null) {
        result.errors.add(
          Problem(
            path,
            lineNumber,
            'nested LINT.IfChange; the LINT.IfChange on line $openStart has no LINT.ThenChange',
          ),
        );
      }
      final String? label = restMatch.namedGroup('label');
      if (label != null) {
        final int? previous = labels[label];
        if (previous != null) {
          result.errors.add(
            Problem(
              path,
              lineNumber,
              'duplicate label "$label"; it is also used on line $previous',
            ),
          );
        } else {
          labels[label] = lineNumber;
        }
      }
      openStart = lineNumber;
      openLabel = label;
      continue;
    }

    // The block ends here. Its target list may span several lines.
    if (!rest.startsWith('(')) {
      result.errors.add(
        Problem(
          path,
          lineNumber,
          'malformed LINT.ThenChange; expected LINT.ThenChange(target) or '
          'LINT.ThenChange([target, ...])',
        ),
      );
      openStart = null;
      openLabel = null;
      continue;
    }
    String buffer = rest.substring(1);
    var consumed = 1;
    List<Target>? targets;
    String? error;
    while (!buffer.contains(')')) {
      if (index >= lines.length ||
          consumed >= _maxThenChangeLines ||
          _directive.hasMatch(lines[index])) {
        error = 'unterminated LINT.ThenChange; expected ")"';
        break;
      }
      buffer += ' ${lines[index].replaceFirst(_continuationPrefix, '')}';
      index += 1;
      consumed += 1;
    }
    if (error == null) {
      final int close = buffer.indexOf(')');
      if (!_commentEnd.hasMatch(buffer.substring(close + 1))) {
        error = 'unexpected text after LINT.ThenChange(...)';
      } else {
        try {
          targets = _parseTargets(buffer.substring(0, close));
        } on _SyntaxError catch (syntaxError) {
          error = syntaxError.message;
        }
      }
    }
    if (error != null) {
      result.errors.add(Problem(path, lineNumber, error));
      openStart = null;
      openLabel = null;
      continue;
    }
    if (openStart == null) {
      result.errors.add(Problem(path, lineNumber, 'LINT.ThenChange without a LINT.IfChange'));
      continue;
    }
    for (final Target target in targets!) {
      if (target.path == null && target.label == openLabel) {
        result.errors.add(
          Problem(path, lineNumber, 'target "${target.text}" points at its own block'),
        );
      }
    }
    result.blocks.add(Block(path, openLabel, openStart, lineNumber, targets));
    openStart = null;
    openLabel = null;
  }
  if (openStart != null) {
    result.errors.add(Problem(path, openStart, 'LINT.IfChange without a LINT.ThenChange'));
  }
  return result;
}

/// A git command that failed.
class GitException implements Exception {
  /// Creates an exception with [message].
  const GitException(this.message);

  /// The description of the failure.
  final String message;

  @override
  String toString() => message;
}

/// The result of a git command.
class _GitResult {
  const _GitResult(this.exitCode, this.stdout, this.stderr);

  final int exitCode;
  final List<int> stdout;
  final List<int> stderr;
}

_GitResult _git(String repo, List<String> arguments, {bool check = true}) {
  final ProcessResult completed = Process.runSync(
    'git',
    <String>['-c', 'core.quotePath=false', ...arguments],
    workingDirectory: repo,
    stdoutEncoding: null,
    stderrEncoding: null,
  );
  final result = _GitResult(
    completed.exitCode,
    completed.stdout as List<int>,
    completed.stderr as List<int>,
  );
  if (check && result.exitCode != 0) {
    throw GitException('git ${arguments.join(' ')} failed: ${_decode(result.stderr).trim()}');
  }
  return result;
}

String _decode(List<int> data) => utf8.decode(data, allowMalformed: true);

/// Returns the text of [path] at [ref], or null if it isn't a text file.
String? _show(String repo, String ref, String path) {
  final _GitResult completed = _git(repo, <String>['show', '$ref:$path'], check: false);
  if (completed.exitCode != 0 || completed.stdout.contains(0)) {
    return null;
  }
  return _decode(completed.stdout);
}

String _escapeData(String text) =>
    text.replaceAll('%', '%25').replaceAll('\r', '%0D').replaceAll('\n', '%0A');

String _escapeProperty(String text) =>
    _escapeData(text).replaceAll(':', '%3A').replaceAll(',', '%2C');

/// Prints problems as plain text or as GitHub workflow commands.
class Reporter {
  /// Creates a reporter that writes to [out], or to stdout by default.
  Reporter({required this.githubAnnotations, StringSink? out}) : _out = out ?? stdout;

  /// Whether to print errors and warnings as GitHub workflow commands.
  final bool githubAnnotations;

  final StringSink _out;

  /// The number of errors reported so far.
  int count = 0;

  /// Reports an error at [line] of [path].
  void error(String path, int line, String message) {
    count += 1;
    if (githubAnnotations) {
      _out.writeln('::error file=${_escapeProperty(path)},line=$line::${_escapeData(message)}');
    } else {
      _out.writeln('$path:$line: error: $message');
    }
  }

  /// Prints [message] as is.
  void info(String message) {
    _out.writeln(message);
  }

  /// Reports a warning that doesn't fail the check.
  void warning(String message) {
    if (githubAnnotations) {
      _out.writeln('::warning::${_escapeData(message)}');
    } else {
      _out.writeln('warning: $message');
    }
  }
}

/// Checks every directive in the files tracked by git in [repo].
///
/// Returns the number of errors.
int validateAll(String repo, Reporter reporter) {
  final int startCount = reporter.count;
  final tracked = <String>{
    for (final String path in _decode(_git(repo, <String>['ls-files', '-z']).stdout).split('\x00'))
      if (path.isNotEmpty) path,
  };
  final _GitResult grep = _git(repo, <String>[
    'grep',
    '-l',
    '-z',
    '-I',
    '-E',
    r'LINT\.(IfChange|ThenChange)',
  ], check: false);
  if (grep.exitCode != 0 && grep.exitCode != 1) {
    throw GitException('git grep failed: ${_decode(grep.stderr).trim()}');
  }
  final candidates = <String>[
    for (final String path in _decode(grep.stdout).split('\x00'))
      if (path.isNotEmpty) path,
  ]..sort();
  final parsed = <String, ParsedFile>{};

  ParsedFile parse(String path) => parsed.putIfAbsent(
    path,
    () => parseContent(path, _decode(File('$repo/$path').readAsBytesSync())),
  );

  var blockCount = 0;
  for (final path in candidates) {
    final ParsedFile parsedFile = parse(path);
    for (final Problem problem in parsedFile.errors) {
      reporter.error(problem.path, problem.line, problem.message);
    }
    for (final Block block in parsedFile.blocks) {
      blockCount += 1;
      for (final Target target in block.targets) {
        final String targetPath = target.resolve(path);
        if (!tracked.contains(targetPath)) {
          reporter.error(path, block.end, 'target file "$targetPath" does not exist');
          continue;
        }
        final String? label = target.label;
        if (label == null) {
          continue;
        }
        if (parse(targetPath).blockWithLabel(label) == null) {
          reporter.error(
            path,
            block.end,
            'target "${target.text}": no LINT.IfChange($label) in $targetPath',
          );
        }
      }
    }
  }
  final int errors = reporter.count - startCount;
  reporter.info(
    'Checked $blockCount LINT.IfChange block(s) in ${candidates.length} file(s): '
    '$errors error(s).',
  );
  return errors;
}

/// One file in a diff, with the changed line numbers on each side.
class FileChange {
  /// Creates a change from [oldPath] to [newPath].
  FileChange(this.oldPath, this.newPath);

  /// The path in the base version, or null when the file was added.
  final String? oldPath;

  /// The path in the head version, or null when the file was deleted.
  final String? newPath;

  /// Changed line numbers in the base version.
  final Set<int> deletedLines = <int>{};

  /// Changed line numbers in the head version.
  final Set<int> addedLines = <int>{};
}

/// Parses `git diff --name-status -z` output.
List<FileChange> _parseNameStatus(String output) {
  final List<String> fields = output.split('\x00');
  final changes = <FileChange>[];
  var index = 0;
  while (index < fields.length && fields[index].isNotEmpty) {
    final String kind = fields[index][0];
    String? oldPath;
    String? newPath;
    if (kind == 'R' || kind == 'C') {
      oldPath = kind == 'C' ? null : fields[index + 1];
      newPath = fields[index + 2];
      index += 3;
    } else {
      final String path = fields[index + 1];
      index += 2;
      oldPath = kind == 'A' ? null : path;
      newPath = kind == 'D' ? null : path;
    }
    changes.add(FileChange(oldPath, newPath));
  }
  return changes;
}

const Map<int, int> _escapes = <int, int>{
  0x6E: 10, // n
  0x74: 9, // t
  0x22: 34, // "
  0x5C: 92, // \
  0x61: 7, // a
  0x62: 8, // b
  0x66: 12, // f
  0x72: 13, // r
  0x76: 11, // v
};

/// Removes the C-style quoting that git uses for unusual paths.
String unquoteDiffPath(String text) {
  if (!(text.length >= 2 && text.startsWith('"') && text.endsWith('"'))) {
    return text;
  }
  final List<int> body = utf8.encode(text.substring(1, text.length - 1));
  final result = <int>[];
  var index = 0;
  while (index < body.length) {
    final int byte = body[index];
    if (byte == 0x5C && index + 1 < body.length) {
      final int following = body[index + 1];
      if (0x30 <= following && following <= 0x37) {
        final int end = index + 4 < body.length ? index + 4 : body.length;
        result.add(int.parse(ascii.decode(body.sublist(index + 1, end)), radix: 8));
        index += 4;
        continue;
      }
      result.add(_escapes[following] ?? following);
      index += 2;
      continue;
    }
    result.add(byte);
    index += 1;
  }
  return _decode(result);
}

/// Returns the path in a `--- a/x` or `+++ b/x` line (null for /dev/null).
String? _patchPath(String line, String prefix) {
  String text = line.substring(4);
  if (text.endsWith('\t')) {
    text = text.substring(0, text.length - 1);
  }
  text = unquoteDiffPath(text);
  if (text == '/dev/null') {
    return null;
  }
  if (text.startsWith(prefix)) {
    return text.substring(prefix.length);
  }
  return text;
}

/// Adds the changed line numbers from a `-U0` patch to [changes].
void _parseHunks(String patch, List<FileChange> changes) {
  final byNew = <String, FileChange>{
    for (final FileChange change in changes)
      if (change.newPath != null) change.newPath!: change,
  };
  final byOld = <String, FileChange>{
    for (final FileChange change in changes)
      if (change.oldPath != null && change.newPath == null) change.oldPath!: change,
  };
  FileChange? current;
  String? oldPath;
  var inHeader = false;
  for (final String line in patch.split('\n')) {
    if (line.startsWith('diff --git ')) {
      current = null;
      oldPath = null;
      inHeader = true;
    } else if (inHeader && line.startsWith('--- ')) {
      oldPath = _patchPath(line, 'a/');
    } else if (inHeader && line.startsWith('+++ ')) {
      final String? newPath = _patchPath(line, 'b/');
      current = newPath != null ? byNew[newPath] : byOld[oldPath];
    } else if (line.startsWith('@@ ')) {
      // Hunk content lines start with "+", "-", " " or "\", so only a hunk
      // header can match here.
      inHeader = false;
      final RegExpMatch? match = _hunk.firstMatch(line);
      if (current == null || match == null) {
        continue;
      }
      final int oldStart = int.parse(match[1]!);
      final int oldCount = match[2] == null ? 1 : int.parse(match[2]!);
      final int newStart = int.parse(match[3]!);
      final int newCount = match[4] == null ? 1 : int.parse(match[4]!);
      current.deletedLines.addAll(<int>[for (var i = 0; i < oldCount; i++) oldStart + i]);
      current.addedLines.addAll(<int>[for (var i = 0; i < newCount; i++) newStart + i]);
    }
  }
}

/// Returns the changed files and lines between [base] and [head].
List<FileChange> readDiff(String repo, String base, String head) {
  // Explicit prefixes and hunk context keep user configuration such as
  // diff.noprefix or diff.interHunkContext from changing the patch format.
  const options = <String>[
    '--no-color',
    '--no-ext-diff',
    '--no-textconv',
    '--src-prefix=a/',
    '--dst-prefix=b/',
    '--inter-hunk-context=0',
    '--find-renames',
  ];
  final _GitResult nameStatus = _git(repo, <String>[
    'diff',
    '--name-status',
    '-z',
    ...options,
    base,
    head,
  ]);
  final List<FileChange> changes = _parseNameStatus(_decode(nameStatus.stdout));
  final _GitResult patch = _git(repo, <String>['diff', '--unified=0', ...options, base, head]);
  _parseHunks(_decode(patch.stdout), changes);
  return changes;
}

/// Finds a `NO_IFTTT=<reason>` line in [texts].
///
/// Returns the first valid reason, if any, and whether a `NO_IFTTT=` line
/// without a valid reason came before it.
(String?, bool) findNoIfttt(Iterable<String?> texts) {
  var sawEmpty = false;
  for (final text in texts) {
    for (final String line in (text ?? '').split('\n')) {
      final RegExpMatch? match = _noIfttt.firstMatch(line);
      if (match == null) {
        continue;
      }
      final String reason = _strip(match.namedGroup('reason')!);
      if (reason.isNotEmpty && reason != '<reason>') {
        return (reason, sawEmpty);
      }
      sawEmpty = true;
    }
  }
  return (null, sawEmpty);
}

/// Parsed versions of changed files, cached per side of the diff.
class _Side {
  _Side(this.repo, this.ref);

  final String repo;
  final String ref;
  final Map<String, ParsedFile?> _cache = <String, ParsedFile?>{};

  ParsedFile? parse(String? path) {
    if (path == null) {
      return null;
    }
    return _cache.putIfAbsent(path, () {
      final String? content = _show(repo, ref, path);
      return content == null ? null : parseContent(path, content);
    });
  }
}

/// Finds the head version of a base block, or null.
Block? _correspondingBlock(Block oldBlock, ParsedFile oldFile, ParsedFile? newFile) {
  if (newFile == null) {
    return null;
  }
  final String? label = oldBlock.label;
  if (label != null) {
    return newFile.blockWithLabel(label);
  }
  final oldUnlabeled = <Block>[
    for (final Block block in oldFile.blocks)
      if (block.label == null) block,
  ];
  final newUnlabeled = <Block>[
    for (final Block block in newFile.blocks)
      if (block.label == null) block,
  ];
  if (oldUnlabeled.length == newUnlabeled.length) {
    return newUnlabeled[oldUnlabeled.indexOf(oldBlock)];
  }
  return null;
}

/// Checks that the IFTTT blocks changed between [base] and [head] in [repo]
/// also changed their targets.
///
/// A `NO_IFTTT=<reason>` line in [prBody] or in a commit message skips the
/// co-change violations, but not directive syntax errors. Returns the number
/// of errors.
int checkDiff(String repo, String base, String head, Reporter reporter, {String? prBody}) {
  final int startCount = reporter.count;
  final List<FileChange> changes = readDiff(repo, base, head);
  final baseSide = _Side(repo, base);
  final headSide = _Side(repo, head);
  final byPath = <String, FileChange>{};
  for (final change in changes) {
    for (final path in <String?>[change.oldPath, change.newPath]) {
      if (path != null) {
        byPath.putIfAbsent(path, () => change);
      }
    }
  }

  // Errors in the directives of changed files can't be skipped with NO_IFTTT.
  for (final change in changes) {
    final ParsedFile? newFile = headSide.parse(change.newPath);
    if (newFile != null) {
      for (final Problem problem in newFile.errors) {
        reporter.error(problem.path, problem.line, problem.message);
      }
    }
  }
  final int structuralErrors = reporter.count - startCount;

  // Collect the blocks whose guarded lines changed, keyed to avoid duplicates.
  // Adding or removing blank lines doesn't count as a change. A removed block
  // keeps its base line number, so the key says which side the block is from;
  // otherwise it could replace a head block that now starts on the same line.
  final triggered = <(String, int, bool), Block>{};
  for (final change in changes) {
    final ParsedFile? oldFile = baseSide.parse(change.oldPath);
    final ParsedFile? newFile = headSide.parse(change.newPath);
    if (newFile != null) {
      final Set<int> added = newFile.nonBlank(change.addedLines);
      for (final Block block in newFile.blocks) {
        if (block.contains(added)) {
          triggered[(block.path, block.start, false)] = block;
        }
      }
    }
    if (oldFile != null) {
      final Set<int> deleted = oldFile.nonBlank(change.deletedLines);
      for (final Block block in oldFile.blocks) {
        if (change.newPath == null || block.contains(deleted)) {
          final Block? current = _correspondingBlock(block, oldFile, newFile);
          if (current != null) {
            triggered[(current.path, current.start, false)] = current;
          } else {
            triggered[(block.path, block.start, true)] = block;
          }
        }
      }
    }
  }

  bool targetChanged(Target target, String sourcePath) {
    final FileChange? change = byPath[target.resolve(sourcePath)];
    if (change == null) {
      return false;
    }
    final String? label = target.label;
    if (label == null || change.newPath == null) {
      return true;
    }
    final ParsedFile? newFile = headSide.parse(change.newPath);
    final ParsedFile? oldFile = baseSide.parse(change.oldPath);
    final Block? newBlock = newFile?.blockWithLabel(label);
    final Block? oldBlock = oldFile?.blockWithLabel(label);
    return (newBlock != null && newBlock.contains(newFile!.nonBlank(change.addedLines))) ||
        (oldBlock != null && oldBlock.contains(oldFile!.nonBlank(change.deletedLines)));
  }

  final List<(String, int, bool)> keys = triggered.keys.toList()
    ..sort(((String, int, bool) a, (String, int, bool) b) {
      final int byPath = a.$1.compareTo(b.$1);
      if (byPath != 0) {
        return byPath;
      }
      final int byLine = a.$2.compareTo(b.$2);
      return byLine != 0 ? byLine : (a.$3 ? 1 : 0) - (b.$3 ? 1 : 0);
    });
  var violations = <(Block, List<String>)>[];
  for (final key in keys) {
    final Block block = triggered[key]!;
    final missing = <String>[
      for (final Target target in block.targets)
        if (!targetChanged(target, block.path)) target.text,
    ];
    if (missing.isNotEmpty) {
      violations.add((block, missing));
    }
  }

  if (violations.isNotEmpty) {
    final (String? reason, bool sawEmpty) = findNoIfttt(<String?>[
      prBody,
      ..._commitMessages(repo, base, head),
    ]);
    if (reason != null) {
      reporter.warning(
        'Skipping ${violations.length} IFTTT violation(s) because of NO_IFTTT=$reason',
      );
      violations = <(Block, List<String>)>[];
    } else if (sawEmpty) {
      reporter.warning(
        'NO_IFTTT= needs a reason, for example a line '
        'NO_IFTTT=the targets are updated in a later PR',
      );
    }
  }
  for (final (Block block, List<String> missing) in violations) {
    reporter.error(
      block.path,
      block.start,
      'lines guarded by ${block.describe()} changed, but '
      '${missing.length == 1 ? 'this target' : 'these targets'} did not: '
      '${missing.join(', ')}. Update the target(s) in the same change, or add a '
      'line NO_IFTTT=<reason> to the pull request description.',
    );
  }
  reporter.info(
    'Checked ${changes.length} changed file(s), ${triggered.length} changed '
    'LINT.IfChange block(s): ${structuralErrors + violations.length} error(s).',
  );
  return reporter.count - startCount;
}

List<String> _commitMessages(String repo, String base, String head) {
  final _GitResult completed = _git(repo, <String>[
    'log',
    '--format=%B%x00',
    '$base..$head',
  ], check: false);
  if (completed.exitCode != 0) {
    return const <String>[];
  }
  return _decode(completed.stdout).split('\x00');
}

const String _usage =
    'usage: check_ifttt.dart [-h] [--validate-all] [--base BASE] [--head HEAD]\n'
    '                        [--github-annotations] [--repo REPO]';

const String _help = '''

Checks LINT.IfChange / LINT.ThenChange annotations.

options:
  -h, --help            show this help message and exit
  --validate-all        check every directive in the tracked files
  --base BASE           base git ref of the diff to check. A line
                        NO_IFTTT=<reason> in the PR_BODY environment variable
                        skips co-change violations; directive syntax errors
                        still fail
  --head HEAD           head git ref of the diff to check (default: HEAD)
  --github-annotations  print errors as GitHub workflow commands
  --repo REPO           repository root (default: from the working directory)''';

/// A command line that can't be parsed.
class _UsageException implements Exception {
  const _UsageException(this.message);

  final String message;
}

/// The parsed command line.
class _Options {
  _Options.parse(List<String> arguments) {
    var index = 0;
    while (index < arguments.length) {
      final String argument = arguments[index];
      index += 1;
      final int equals = argument.indexOf('=');
      final String name = argument.startsWith('--') && equals != -1
          ? argument.substring(0, equals)
          : argument;
      final String? inlineValue = name == argument ? null : argument.substring(equals + 1);

      String value() {
        if (inlineValue != null) {
          return inlineValue;
        }
        if (index >= arguments.length || arguments[index].startsWith('-')) {
          throw _UsageException('argument $name: expected one argument');
        }
        return arguments[index++];
      }

      void noValue() {
        if (inlineValue != null) {
          throw _UsageException("argument $name: ignored explicit argument '$inlineValue'");
        }
      }

      switch (name) {
        case '-h' || '--help':
          noValue();
          help = true;
        case '--validate-all':
          noValue();
          validateAll = true;
        case '--github-annotations':
          noValue();
          githubAnnotations = true;
        case '--base':
          base = value();
        case '--head':
          head = value();
        case '--repo':
          repo = value();
        default:
          throw _UsageException('unrecognized arguments: $argument');
      }
    }
    if (!help && !validateAll && base == null) {
      throw const _UsageException('pass --validate-all, --base <ref>, or both');
    }
  }

  bool help = false;
  bool validateAll = false;
  bool githubAnnotations = false;
  String? base;
  String head = 'HEAD';
  String? repo;
}

/// Runs the checker with command line [arguments] and returns the exit code.
///
/// The exit code is 0 when there are no errors, 1 when there are errors, and
/// 2 when the command line is invalid. [environment] supplies `PR_BODY` and
/// defaults to [Platform.environment]. [workingDirectory] is used to find the
/// repository when `--repo` isn't given.
int run(
  List<String> arguments, {
  StringSink? out,
  StringSink? err,
  Map<String, String>? environment,
  String? workingDirectory,
}) {
  out ??= stdout;
  err ??= stderr;
  final _Options options;
  try {
    options = _Options.parse(arguments);
  } on _UsageException catch (error) {
    err.writeln(_usage);
    err.writeln('check_ifttt.dart: error: ${error.message}');
    return 2;
  }
  if (options.help) {
    out.writeln(_usage);
    out.writeln(_help);
    return 0;
  }
  final reporter = Reporter(githubAnnotations: options.githubAnnotations, out: out);
  try {
    final String repo =
        options.repo ??
        _decode(
          _git(workingDirectory ?? Directory.current.path, <String>[
            'rev-parse',
            '--show-toplevel',
          ]).stdout,
        ).trim();
    var errors = 0;
    if (options.validateAll) {
      errors += validateAll(repo, reporter);
    }
    final String? base = options.base;
    if (base != null) {
      errors += checkDiff(
        repo,
        base,
        options.head,
        reporter,
        prBody: (environment ?? Platform.environment)['PR_BODY'],
      );
    }
    return errors > 0 ? 1 : 0;
  } on GitException catch (error) {
    reporter.error(_scriptPath, 1, error.message);
  } on FileSystemException catch (error) {
    reporter.error(_scriptPath, 1, error.toString());
  } on ProcessException catch (error) {
    reporter.error(_scriptPath, 1, error.toString());
  }
  return 1;
}

void main(List<String> arguments) {
  exitCode = run(arguments);
}
