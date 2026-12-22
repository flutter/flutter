// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// The GN syntax tree, as `gn format --dump-tree=json` describes it.
///
/// GN's own parser is the only parser: the converter never tokenizes GN
/// text itself. This library turns the JSON dump into typed nodes that keep
/// their source locations, so that every later complaint can name a file
/// and line.
library;

import 'dart:convert';
import 'dart:io';

import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

/// A position in a GN file.
@immutable
final class GnLocation {
  const GnLocation(this.file, this.line, this.column);

  final String file;
  final int line;
  final int column;

  @override
  String toString() => '$file:$line:$column';
}

/// An error about a GN construct, with its location.
final class GnError implements Exception {
  GnError(this.location, this.message) : isUnreadImport = false;

  /// An import of a file the converter's policy neither evaluates nor
  /// knows: the file imports a tree the converter does not read (the Dart
  /// runtime's, abseil's), which is all a dependency resolver needs to know
  /// about it (dependency_resolver.dart), where any other error is the
  /// converter's own.
  GnError.unreadImport(this.location, this.message) : isUnreadImport = true;

  final GnLocation location;
  final String message;
  final bool isUnreadImport;

  @override
  String toString() => '$location: $message';
}

/// A file the conversion looks for is not there, and its path lies in a tree
/// the converter was told the checkout does not have (`--absent-tree`): a
/// dependency of DEPS in a checkout that `gclient sync` never populated.
///
/// Not a [GnError], which a dependency resolver may take for "this file
/// says nothing": without the tree the converter cannot know what the file
/// would have said, and a conversion that went on would differ, silently,
/// from a synced checkout's. The message names the tree in a form the
/// fetch-time conversion reads (build_defs/repositories/repositories.bzl's
/// _convert_gn, which fetches the tree and runs the converter again).
final class AbsentTreeError implements Exception {
  AbsentTreeError(this.tree, this.path);

  /// The tree's GN directory (`//flutter/third_party/zlib`).
  final String tree;

  /// The GN path looked for.
  final String path;

  @override
  String toString() => '[absent-tree: $tree] $path is not in the checkout, which has no $tree';
}

/// A node of the GN syntax tree.
sealed class GnNode {
  GnNode(this.location);

  final GnLocation location;

  /// Comments on the lines before this node (`# ...`, without indentation).
  List<String> beforeComments = const <String>[];

  /// A comment on the same line, after the node.
  List<String> suffixComments = const <String>[];
}

/// `{ ... }` or a whole file.
final class GnBlock extends GnNode {
  GnBlock(super.location, this.statements);

  final List<GnNode> statements;
}

/// `name(args) { block }` -- a target, template invocation, `import`,
/// `foreach`, `assert`, ...
final class GnFunctionCall extends GnNode {
  GnFunctionCall(super.location, this.name, this.args, this.block);

  final String name;
  final List<GnNode> args;
  final GnBlock? block;
}

/// `if (condition) { then } else <orElse>` where `orElse` is a block or a
/// nested condition (`else if`).
final class GnCondition extends GnNode {
  GnCondition(super.location, this.condition, this.thenBlock, this.orElse);

  final GnNode condition;
  final GnBlock thenBlock;
  final GnNode? orElse;
}

/// A binary operator, including the assignments `=`, `+=` and `-=`.
final class GnBinary extends GnNode {
  GnBinary(super.location, this.op, this.left, this.right);

  final String op;
  final GnNode left;
  final GnNode right;

  bool get isAssignment => op == '=' || op == '+=' || op == '-=';
}

/// `!x` or `-x`.
final class GnUnary extends GnNode {
  GnUnary(super.location, this.op, this.operand);

  final String op;
  final GnNode operand;
}

final class GnIdentifier extends GnNode {
  GnIdentifier(super.location, this.name);

  final String name;
}

/// A string, boolean or integer literal.
final class GnLiteral extends GnNode {
  GnLiteral(super.location, this.raw);

  /// The literal as written: strings keep their quotes.
  final String raw;

  bool get isString => raw.startsWith('"');

  bool get isBool => raw == 'true' || raw == 'false';

  bool get isInteger => !isString && !isBool;

  /// The string value without quotes, with GN escapes resolved but `$`
  /// expansions kept verbatim.
  String get stringValue {
    if (!isString) {
      throw GnError(location, 'not a string literal: $raw');
    }
    final String body = raw.substring(1, raw.length - 1);
    final out = StringBuffer();
    for (var i = 0; i < body.length; i++) {
      final String c = body[i];
      if (c == r'\' && i + 1 < body.length) {
        final String next = body[i + 1];
        if (next == '"' || next == r'$' || next == r'\') {
          out.write(next);
          i++;
          continue;
        }
      }
      out.write(c);
    }
    return out.toString();
  }

  /// Whether the string contains a `$` expansion (an unescaped `$`).
  bool get hasExpansion => isString && RegExp(r'(^|[^\\])(\\\\)*\$').hasMatch(raw);

  bool get boolValue => raw == 'true';

  int get intValue => int.parse(raw);
}

/// `[ a, b, ... ]`, or the argument list of a call.
final class GnList extends GnNode {
  GnList(super.location, this.items);

  final List<GnNode> items;
}

/// `base.member` (index is an identifier) or `base[index]`.
final class GnAccessor extends GnNode {
  GnAccessor(super.location, this.base, this.index);

  final String base;
  final GnNode index;
}

/// A comment that stands on its own lines.
final class GnComment extends GnNode {
  GnComment(super.location, this.text);

  final String text;
}

/// [text] with LF line ends: CR LF as LF, and a CR at the very end gone.
///
/// A Windows checkout has CR LF in every file that git treats as text and
/// that has no rule of its own in the repository's .gitattributes -- the GN
/// files, testing/run_tests.py, the builders' JSON files --, where the
/// build's own files are LF on every host. GN keeps the CR at the end of a
/// comment (its tree has `# a comment\r`, and nothing else of the line
/// ends); what the converter reads there and writes into a generated file
/// must not carry it along, or a Windows host generates another file than
/// the one checked in.
String lfLineEnds(String text) {
  if (!text.contains('\r')) {
    return text;
  }
  final String lf = text.replaceAll('\r\n', '\n');
  return lf.endsWith('\r') ? lf.substring(0, lf.length - 1) : lf;
}

/// The content of the text file at [path] with LF line ends ([lfLineEnds]).
String readText(String path) => lfLineEnds(File(path).readAsStringSync());

/// Where [generated] first differs from [checkedIn], for a `--check` that
/// fails: the line's number and the two lines, each as a JSON string. What
/// differs when two lines look alike is what does not print: a CR, a tab, a
/// backslash where a slash should be.
String firstDifference(String checkedIn, String generated) {
  final List<String> before = checkedIn.split('\n');
  final List<String> after = generated.split('\n');
  String shown(List<String> lines, int index) {
    if (index >= lines.length) {
      return 'no such line';
    }
    final String line = lines[index];
    return jsonEncode(line.length > 200 ? '${line.substring(0, 200)}...' : line);
  }

  for (var i = 0; i < before.length || i < after.length; i++) {
    if (i >= before.length || i >= after.length || before[i] != after[i]) {
      return 'line ${i + 1}: checked in ${shown(before, i)}, generated ${shown(after, i)}';
    }
  }
  return 'no line differs';
}

/// Reads the JSON that `gn format --dump-tree=json` wrote for [file].
GnBlock parseGnTree(Object? json, {required String file}) {
  final GnNode node = _GnTreeReader(file).read(json);
  if (node is! GnBlock) {
    throw GnError(node.location, 'expected a BLOCK at the root, got ${node.runtimeType}');
  }
  return node;
}

/// Runs `gn format --dump-tree=json` on [path] and parses the result.
Future<GnBlock> loadGnFile(String path, {required String gnBinary}) async {
  final ProcessResult result = await Process.run(gnBinary, <String>[
    'format',
    '--dump-tree=json',
    path,
  ]);
  if (result.exitCode != 0) {
    throw GnError(GnLocation(path, 0, 0), 'gn format failed: ${result.stderr}');
  }
  return parseGnTree(jsonDecode(result.stdout as String), file: path);
}

/// A file's path as the converter holds it: absolute and normalized, in the
/// case it was given.
///
/// Not `canonicalize`, which on a Windows host lowercases as well: a GN
/// path is read off this one ([GnSourceTree.gnPath]), and GN's paths keep
/// their case -- the manifest, the mapping and every dependency name
/// `//flutter/third_party/angle/src/libANGLE/renderer/vulkan`, and a file
/// read as `.../libangle/...` is one the manifest does not know. [context]
/// is the host's, unless a test reads another host's paths.
String sourcePath(String path, {p.Context? context}) {
  final p.Context paths = context ?? p.context;
  return paths.normalize(paths.absolute(path));
}

/// A GN source tree: resolves `//` paths against the root and loads files
/// (synchronously, as the evaluator needs them for imports), remembering
/// every file read so that a depfile can name them.
///
/// GN's secondary source root (`secondary_source` in `.gn`, the engine's
/// `//flutter/build/secondary/`) is a parallel tree of build files for
/// directories that cannot hold their own; a `BUILD.gn` there stands in for
/// the directory at the same path under the primary root, and `.gni` files
/// there are found when the primary tree lacks them.
final class GnSourceTree {
  GnSourceTree(
    String root, {
    required this.gnBinary,
    Iterable<String> absentTrees = const <String>[],
    p.Context? pathContext,
  }) : _paths = pathContext ?? p.context,
       root = sourcePath(root, context: pathContext),
       secondarySource = _dotGnPath(
         sourcePath(root, context: pathContext),
         pathContext ?? p.context,
         'secondary_source',
       ),
       buildconfig = _dotGnPath(
         sourcePath(root, context: pathContext),
         pathContext ?? p.context,
         'buildconfig',
       ),
       absentTrees = List<String>.unmodifiable(absentTrees);

  /// The directory holding `.gn`, as [sourcePath] spells it.
  final String root;
  final String gnBinary;

  /// How the host writes a file's path (a test may read another host's).
  final p.Context _paths;

  /// The GN directories of the trees this checkout is known not to have
  /// (the dependencies of DEPS, in a checkout without `gclient sync`): a
  /// path inside one that [resolve] does not find is an [AbsentTreeError],
  /// where any other missing file is just missing.
  final List<String> absentTrees;

  /// The secondary source root as a GN directory (`//flutter/build/secondary`),
  /// or null when `.gn` declares none.
  final String? secondarySource;

  /// The build configuration file as a GN path (`buildconfig` in `.gn`: the
  /// engine's `//build/config/BUILDCONFIG.gn`), or null when `.gn` names
  /// none. GN runs it before every build file; the converter does not, and
  /// reads of it what buildconfig.dart says.
  final String? buildconfig;

  final Map<String, GnBlock> _cache = <String, GnBlock>{};
  final Set<String> _loaded = <String>{};

  /// Every file loaded so far, in load order.
  List<String> get loadedFiles => List<String>.unmodifiable(_loaded);

  /// The GN path `.gn` assigns [name] (`secondary_source`, `buildconfig`),
  /// without a slash at its end; null when the root has no `.gn` or the
  /// file does not assign it.
  static String? _dotGnPath(String root, p.Context paths, String name) {
    final dotGn = File(paths.join(root, '.gn'));
    if (!dotGn.existsSync()) {
      return null;
    }
    final Match? match = RegExp(
      '^\\s*$name\\s*=\\s*"(//[^"]*?)/?"',
      multiLine: true,
    ).firstMatch(readText(dotGn.path));
    return match?.group(1);
  }

  /// The file for a GN path (`//flutter/fml/BUILD.gn`): under the root, or
  /// under the secondary source root when the root has no such file.
  String resolve(String gnPath) {
    if (!gnPath.startsWith('//')) {
      throw ArgumentError.value(gnPath, 'gnPath', 'not a GN path');
    }
    final String primary = _paths.join(root, gnPath.substring(2));
    if (File(primary).existsSync()) {
      return primary;
    }
    final String? secondary = secondarySource;
    if (secondary != null) {
      final String fallback = _paths.join(root, secondary.substring(2), gnPath.substring(2));
      if (File(fallback).existsSync()) {
        return fallback;
      }
    }
    // Found nowhere: a file that does not exist (a caller may ask to find
    // out), unless it would be in a tree the checkout lacks -- then nothing
    // can be said about it. A path that exists as a directory is there.
    if (absentTrees.isNotEmpty &&
        FileSystemEntity.typeSync(primary) == FileSystemEntityType.notFound) {
      for (final String tree in absentTrees) {
        if (gnPath == tree || gnPath.startsWith('$tree/')) {
          throw AbsentTreeError(tree, gnPath);
        }
      }
    }
    return primary;
  }

  /// The GN path of a file under the root, in the file's own case (GN's
  /// paths are told apart by it; see [sourcePath]); a file under the
  /// secondary source root is at the path it stands in for.
  String gnPath(String file) {
    final String absolute = sourcePath(file, context: _paths);
    if (!_paths.isWithin(root, absolute)) {
      throw GnError(GnLocation(file, 0, 0), 'not under the GN root $root');
    }
    String relative = p.posix.joinAll(_paths.split(_paths.relative(absolute, from: root)));
    final String? secondary = secondarySource;
    if (secondary != null && relative.startsWith('${secondary.substring(2)}/')) {
      relative = relative.substring(secondary.length - 2 + 1);
    }
    return '//$relative';
  }

  /// The GN directory (`//flutter/fml`) of a file under the root.
  String gnDirectory(String file) => p.posix.dirname(gnPath(file));

  /// Loads and parses [file].
  GnBlock load(String file) {
    final String absolute = sourcePath(file, context: _paths);
    return _cache.putIfAbsent(absolute, () {
      _loaded.add(absolute);
      final ProcessResult result = Process.runSync(gnBinary, <String>[
        'format',
        '--dump-tree=json',
        absolute,
      ]);
      if (result.exitCode != 0) {
        throw GnError(GnLocation(absolute, 0, 0), 'gn format failed: ${result.stderr}');
      }
      return parseGnTree(jsonDecode(result.stdout as String), file: absolute);
    });
  }
}

final class _GnTreeReader {
  _GnTreeReader(this.file);

  final String file;

  GnNode read(Object? json) {
    if (json is! Map<String, Object?>) {
      throw GnError(GnLocation(file, 0, 0), 'malformed tree node: $json');
    }
    final GnLocation location = _location(json);
    final String type = json['type'] as String? ?? '';
    final String value = json['value'] as String? ?? '';
    final children = <GnNode>[
      for (final Object? child in json['child'] as List<Object?>? ?? const <Object?>[]) read(child),
    ];

    final GnNode node = switch (type) {
      'BLOCK' => GnBlock(location, children),
      'BLOCK_COMMENT' => GnComment(location, lfLineEnds(value)),
      'LIST' => GnList(location, children),
      'LITERAL' => GnLiteral(location, value),
      'IDENTIFIER' => GnIdentifier(location, value),
      'UNARY' => GnUnary(location, value, _single(children, location, 'UNARY')),
      'BINARY' => _binary(location, value, children),
      'ACCESSOR' => GnAccessor(location, value, _single(children, location, 'ACCESSOR')),
      'CONDITION' => _condition(location, children),
      'FUNCTION' => _function(location, value, children),
      _ => throw GnError(location, 'unknown node type $type'),
    };
    node.beforeComments = _comments(json['before_comment']);
    node.suffixComments = _comments(json['suffix_comment']);
    return node;
  }

  GnLocation _location(Map<String, Object?> json) {
    final location = json['location'] as Map<String, Object?>?;
    if (location == null) {
      return GnLocation(file, 0, 0);
    }
    return GnLocation(
      file,
      location['begin_line'] as int? ?? 0,
      location['begin_column'] as int? ?? 0,
    );
  }

  static List<String> _comments(Object? json) {
    if (json is! List<Object?>) {
      return const <String>[];
    }
    return List<String>.unmodifiable(json.cast<String>().map(lfLineEnds));
  }

  static GnNode _single(List<GnNode> children, GnLocation location, String type) {
    if (children.length != 1) {
      throw GnError(location, '$type node with ${children.length} children');
    }
    return children.single;
  }

  static GnBinary _binary(GnLocation location, String op, List<GnNode> children) {
    if (children.length != 2) {
      throw GnError(location, 'BINARY node with ${children.length} children');
    }
    return GnBinary(location, op, children[0], children[1]);
  }

  static GnCondition _condition(GnLocation location, List<GnNode> children) {
    if (children.length < 2 || children.length > 3) {
      throw GnError(location, 'CONDITION node with ${children.length} children');
    }
    final GnNode thenBlock = children[1];
    if (thenBlock is! GnBlock) {
      throw GnError(location, 'CONDITION without a block');
    }
    final GnNode? orElse = children.length == 3 ? children[2] : null;
    if (orElse != null && orElse is! GnBlock && orElse is! GnCondition) {
      throw GnError(location, 'else branch is neither a block nor a condition');
    }
    return GnCondition(location, children[0], thenBlock, orElse);
  }

  static GnFunctionCall _function(GnLocation location, String name, List<GnNode> children) {
    if (children.isEmpty || children.first is! GnList) {
      throw GnError(location, 'call of $name without an argument list');
    }
    final List<GnNode> args = (children.first as GnList).items;
    GnBlock? block;
    if (children.length == 2) {
      final GnNode second = children[1];
      if (second is! GnBlock) {
        throw GnError(location, 'call of $name followed by a ${second.runtimeType}');
      }
      block = second;
    } else if (children.length > 2) {
      throw GnError(location, 'call of $name with ${children.length} children');
    }
    return GnFunctionCall(location, name, args, block);
  }
}
