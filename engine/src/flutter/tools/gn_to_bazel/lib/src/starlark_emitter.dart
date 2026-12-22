// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Starlark generation: from the evaluated GN targets to a `BUILD.bazel`.
library;

import 'dart:io';

import 'package:path/path.dart' as p;

import 'bazel_mapping.dart';
import 'buildconfig.dart';
import 'dependency_resolver.dart';
import 'gn_ast.dart';
import 'gn_eval.dart';
import 'manifest.dart';

const String _licenseHeader = '''
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.
''';

/// One item of a Bazel list attribute: a string, a Starlark identifier that
/// is itself a list (`FLUTTER_COPTS`, hoisted to lead the attribute), or a
/// Starlark expression that is one element (`"X=\"" + ENGINE_VERSION + "\""`).
final class _Item {
  const _Item(
    this.text, {
    this.quoted = true,
    this.expression = false,
    this.comment,
    this.before = const <String>[],
  });

  final String text;
  final bool quoted;

  /// An unquoted item that is an element of the list rather than a list.
  final bool expression;

  /// A comment on the item's line (without `#`).
  final String? comment;

  /// Comment lines before the item (with their `#`).
  final List<String> before;

  String get starlark => quoted ? '"${text.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"' : text;

  /// This item with [comment] on its line, when given; itself otherwise.
  _Item withComment(String? comment) => comment == null
      ? this
      : _Item(text, quoted: quoted, expression: expression, comment: comment, before: before);
}

/// A copy's dependency edge into a wasm toolchain of its file
/// (`"//flutter/skwasm(:skwasm)"`): the dependency and the toolchain, with
/// the Bazel names of both.
final class _ToolchainEdge {
  const _ToolchainEdge({
    required this.gnLabel,
    required this.moduleLabel,
    required this.moduleName,
    required this.toolchainName,
    required this.platform,
  });

  /// The dependency as written, without the toolchain (`//flutter/skwasm`).
  final String gnLabel;

  /// Its Bazel label.
  final String moduleLabel;

  /// Its target name (`skwasm`), which names its outputs.
  final String moduleName;

  /// The toolchain's name (`skwasm`): its directory under the build
  /// directory.
  final String toolchainName;

  /// The platform standing for the toolchain (the wasm_platform this file
  /// declares for it).
  final String platform;
}

/// One element of a GN list variable as it reached the emitter.
final class _Element {
  const _Element(this.condition, this.value, this.assignment, this.comments);

  /// The condition the element is appended under.
  final Condition condition;
  final GnValue value;
  final GnAssignment assignment;

  /// The comments GN had around the element, with the assignment's own
  /// comments folded into the first element's `before`.
  final GnItemComments comments;

  /// A comment for the item's line: GN's suffix comment, and the condition
  /// the assumptions resolved (`defined()` tests, which templates use to
  /// forward optional variables, say nothing and are left out; a condition
  /// repeated -- a file's `if (is_ios)` inside the manifest's is_ios -- is
  /// said once).
  String? get note {
    final List<String> conditions = assignment.sourceConditions
        .where((String c) => !c.startsWith('defined(') && !c.startsWith('!(defined('))
        .toSet()
        .toList();
    final parts = <String>[
      for (final String suffix in comments.suffix) _uncomment(suffix),
      if (conditions.isNotEmpty) conditions.join(' && '),
    ];
    return parts.isEmpty ? null : parts.join('; ');
  }

  static String _uncomment(String comment) => comment.replaceFirst(RegExp(r'^#\s?'), '');
}

/// The config_settings a condition keys a `select()` with, and whether the
/// branch goes under them (`is_win`, `is_mac || is_ios`) or under the default
/// with those keys empty (`!is_win`, `!is_win && !is_mac`).
final class _SelectKeys {
  const _SelectKeys(this.settings, {required this.negated});

  final List<String> settings;
  final bool negated;
}

/// The archive entries a zip_bundle holds under some settings (`held`) and
/// under none of them (`otherwise`): one `select()` of its `files`.
final class _EntrySelect {
  _EntrySelect(this.settings);

  final List<String> settings;
  final Map<String, String> held = <String, String>{};
  final Map<String, String> otherwise = <String, String>{};
}

/// A list attribute: unconditional items, plus items per condition in the
/// order the conditions first appeared.
final class _ListAttribute {
  _ListAttribute({this.setLike = false, this.keepsRepeats = false});

  /// Whether the attribute is a set of labels Bazel rejects a duplicate in
  /// (deps, srcs, data), where an item under a condition implying another
  /// item's condition is a duplicate wherever it appears; a flag list keeps
  /// GN's repeats in GN's order.
  final bool setLike;

  /// Whether a repeated item means something (`-framework` before each
  /// framework among the link flags; an action's arguments), so that an
  /// item joining the unconditional part is never dropped as a duplicate;
  /// a compiler flag repeated says nothing new, and is dropped.
  final bool keepsRepeats;

  final List<_Item> always = <_Item>[];
  final Map<Condition, List<_Item>> conditional = <Condition, List<_Item>>{};

  /// Every item with its condition, in the order GN appended them: the
  /// attributes the compiler reads in order (copts, defines, linkopts, the
  /// include directories) are laid out run by run in this order, a select()
  /// per run of one condition, where GN interleaves its conditional appends
  /// with the rest. Items put into [always] directly (a group's members) are
  /// not here, and the layout falls back to the two parts when the counts
  /// disagree.
  final List<(Condition, _Item)> sequence = <(Condition, _Item)>[];

  /// Comment lines above the attribute (GN's comments on the `=` that
  /// defined the variable).
  final List<String> comments = <String>[];

  bool get isEmpty => always.isEmpty && conditional.isEmpty;

  /// Every item, under whatever condition.
  Iterable<_Item> get items =>
      always.followedBy(conditional.values.expand((List<_Item> items) => items));

  int get _count =>
      always.length + conditional.values.fold(0, (int n, List<_Item> items) => n + items.length);

  /// Whether [sequence] has every item, so that the order is known.
  bool get hasOrder => sequence.length == _count;

  void add(Condition condition, _Item item) {
    if (condition == Condition.always) {
      always.add(item);
    } else {
      conditional.putIfAbsent(condition, () => <_Item>[]).add(item);
    }
    sequence.add((condition, item));
  }

  /// Adds [item] under [condition] unless it is there already (two GN labels
  /// can translate to one Bazel label, which Bazel rejects as a duplicate)
  /// -- or in the unconditional part, which holds wherever the condition
  /// does (GN lists impeller_unittests' geometry_unittests outright and
  /// again under a backend; GN's deps are a set, Bazel's reject a duplicate),
  /// or under a condition the new one implies (skshaper lists skunicode
  /// under `skia_enable_skunicode` and again under `skia_use_harfbuzz &&
  /// skia_enable_skunicode`: wherever the second holds, the first does, and
  /// both select() branches would name it). An unconditional item,
  /// likewise, takes the place of its conditional copies (fml's Dart API
  /// headers, listed by GN outside the web build and by the manifest
  /// everywhere), and an item under a weaker condition the place of its
  /// copies under conditions implying it. Copies under conditions that
  /// merely overlap -- neither implies the other, both can hold
  /// (display_list/testing lists metal_screenshot under `is_mac` and again
  /// under `(is_mac || is_ios) && impeller_enable_metal`: a Mac with Metal
  /// matches both select()s) -- become one item under the disjunction of
  /// their conditions; copies under conditions that exclude each other
  /// (`is_mac`, `is_ios`) stay where GN put them.
  void addUnique(Condition condition, _Item item) {
    bool same(_Item existing) => existing.text == item.text;
    if (always.any(same)) {
      return;
    }
    if (condition == Condition.always) {
      _displace(same, (Condition when) => true);
      always.add(item);
      sequence.add((condition, item));
      return;
    }
    if (setLike) {
      for (final MapEntry<Condition, List<_Item>> entry in conditional.entries) {
        if (entry.value.any(same) && _implies(condition, entry.key)) {
          return;
        }
      }
      _displace(same, (Condition when) => when != condition && _implies(when, condition));
      final overlapping = <Condition>[
        for (final MapEntry<Condition, List<_Item>> entry in conditional.entries)
          if (entry.key != condition &&
              entry.value.any(same) &&
              entry.key.and(condition) != Condition.never)
            entry.key,
      ];
      if (overlapping.isNotEmpty) {
        final Condition merged = Condition.disjunction(<Condition>[condition, ...overlapping]);
        _displace(same, overlapping.contains);
        if (merged == Condition.always) {
          _displace(same, (Condition when) => true);
          always.add(item);
          sequence.add((merged, item));
          return;
        }
        _addConditional(merged, item, same);
        return;
      }
    }
    _addConditional(condition, item, same);
  }

  void _addConditional(Condition condition, _Item item, bool Function(_Item) same) {
    final List<_Item> bucket = conditional.putIfAbsent(condition, () => <_Item>[]);
    if (bucket.any(same)) {
      return;
    }
    bucket.add(item);
    sequence.add((condition, item));
  }

  /// Removes the items [same] matches from the conditional buckets [where]
  /// selects (and from the sequence), dropping emptied buckets.
  void _displace(bool Function(_Item) same, bool Function(Condition) where) {
    for (final Condition when in conditional.keys.toList()) {
      if (!where(when)) {
        continue;
      }
      final List<_Item> items = conditional[when]!;
      items.removeWhere(same);
      if (items.isEmpty) {
        conditional.remove(when);
      }
    }
    sequence.removeWhere(
      ((Condition, _Item) entry) =>
          entry.$1 != Condition.always && where(entry.$1) && same(entry.$2),
    );
  }

  /// Whether [stronger] holding guarantees [weaker] holds, as far as the
  /// shape says: the same condition, or a conjunction that has [weaker]
  /// among its terms (or all of [weaker]'s terms, when that is a
  /// conjunction too).
  static bool _implies(Condition stronger, Condition weaker) {
    if (stronger == weaker) {
      return true;
    }
    if (stronger is! ConditionAnd) {
      return false;
    }
    if (weaker is ConditionAnd) {
      return weaker.terms.every(stronger.terms.contains);
    }
    return stronger.terms.contains(weaker);
  }

  /// Moves the items under [condition] to the unconditional part, in their
  /// places; one the unconditional part already holds is dropped, unless
  /// the attribute keeps its repeats ([keepsRepeats]).
  void makeUnconditional(Condition condition) {
    final List<_Item>? items = conditional.remove(condition);
    if (items == null) {
      return;
    }
    for (final _Item item in items) {
      final bool present =
          !keepsRepeats && always.any((_Item existing) => existing.text == item.text);
      final int at = sequence.indexWhere(
        ((Condition, _Item) entry) => identical(entry.$2, item) && entry.$1 == condition,
      );
      if (present) {
        if (at >= 0) {
          sequence.removeAt(at);
        }
        continue;
      }
      always.insert(_placeAmongAlways(at), item);
      if (at >= 0) {
        sequence[at] = (Condition.always, item);
      }
    }
  }

  /// Where the item at [at] of [sequence] belongs in [always]: behind the
  /// nearest unconditional item before it in GN's order, or ahead of the
  /// nearest one after it; at the end where the order knows neither. (The
  /// unconditional part is what a list without a select() is written from:
  /// a define GN gives a Mac-only target under `!is_win` stays where GN
  /// has it.)
  int _placeAmongAlways(int at) {
    int placeOf(int index) => sequence[index].$1 == Condition.always
        ? always.indexWhere((_Item existing) => identical(existing, sequence[index].$2))
        : -1;
    if (at >= 0) {
      for (int i = at - 1; i >= 0; i--) {
        final int place = placeOf(i);
        if (place >= 0) {
          return place + 1;
        }
      }
      for (int i = at + 1; i < sequence.length; i++) {
        final int place = placeOf(i);
        if (place >= 0) {
          return place;
        }
      }
    }
    return always.length;
  }

  /// Removes the items under [condition] (one the target's own condition
  /// contradicts: a Linux-only branch in a target that exists on a Mac
  /// alone).
  void dropCondition(Condition condition) {
    if (conditional.remove(condition) == null) {
      return;
    }
    sequence.removeWhere(((Condition, _Item) entry) => entry.$1 == condition);
  }

  /// Removes [item] (that very object) from under [condition] and from the
  /// order; an emptied condition goes with it.
  void remove(Condition condition, _Item item) {
    if (condition == Condition.always) {
      always.removeWhere((_Item existing) => identical(existing, item));
    } else {
      final List<_Item>? items = conditional[condition];
      if (items != null) {
        items.removeWhere((_Item existing) => identical(existing, item));
        if (items.isEmpty) {
          conditional.remove(condition);
        }
      }
    }
    sequence.removeWhere(
      ((Condition, _Item) entry) => entry.$1 == condition && identical(entry.$2, item),
    );
  }
}

/// A generated rule.
/// The constants of @macos_sdk's sdk.bzl that name the host's Xcode by
/// absolute path (bazel_mapping.dart's referenceConstants for darwin_sdk.gni's
/// platform paths), each with the @macos_sdk target that gives a compile
/// the platform's Developer directories as inputs instead
/// (`platform_developer`, macos_sdk.bzl): a compile flag around one of them
/// reads the Xcode, which a remote worker has not, so render() turns the
/// two flags darwin/common's test_config makes of the platform path --
/// `-F<platform>/Developer/Library/Frameworks`, `-I<platform>/Developer/usr/lib`
/// -- into a dependency on that target, and marks a rule whose remaining
/// flags (a Swift module's swiftflags) still name the Xcode `no-remote-exec`.
const Map<String, String> _xcodePlatformConstants = <String, String>{
  'MACOS_PLATFORM_PATH': '@macos_sdk//:macos_developer',
  'IPHONESIMULATOR_PLATFORM_PATH': '@macos_sdk//:ios_simulator_developer',
  'IPHONEOS_PLATFORM_PATH': '@macos_sdk//:ios_developer',
};

/// The compile flags test_config makes of a platform path, as the emitter
/// spells them around the constant: what [_xcodePlatformConstants]'
/// targets stand in for.
const List<(String, String)> _platformDeveloperFlags = <(String, String)>[
  ('"-F" + ', ' + "/Developer/Library/Frameworks"'),
  ('"-I" + ', ' + "/Developer/usr/lib"'),
];

/// The @macos_sdk target a compile flag around a platform-path constant
/// stands for, or null when [text] is not one of the two
/// ([_platformDeveloperFlags]).
String? _platformDeveloperTarget(String text) {
  for (final MapEntry<String, String> constant in _xcodePlatformConstants.entries) {
    for (final (String prefix, String suffix) in _platformDeveloperFlags) {
      if (text == '$prefix${constant.key}$suffix') {
        return constant.value;
      }
    }
  }
  return null;
}

final class _Rule {
  _Rule(this.kind, this.name, List<String> comments) : comments = List<String>.of(comments);

  final String kind;
  final String name;
  final List<String> comments;
  final Map<String, _ListAttribute> lists = <String, _ListAttribute>{};
  final Map<String, String> scalars = <String, String>{};

  /// Whether the rule's `target_compatible_with` is its own (an
  /// Objective-C library's, from its sources' conditions) rather than its
  /// target's, which [convert] sets on every rule of a conditioned target.
  bool fixedCompatibility = false;

  /// A target's own unconditional compiler flags by attribute (`copts`,
  /// `conlyopts`, `cxxopts`), which lead the attribute as they lead GN's
  /// command line; spliced in once the copts constants are placed.
  final Map<String, List<_Item>> ownFlags = <String, List<_Item>>{};

  _ListAttribute list(String attribute) => lists.putIfAbsent(
    attribute,
    () => _ListAttribute(
      setLike: _setLikeAttributes.contains(attribute),
      keepsRepeats: _repeatingAttributes.contains(attribute),
    ),
  );

  /// The attributes in which a repeated item means something: the link
  /// flags (`-framework X -framework Y`) and an action's arguments.
  static const Set<String> _repeatingAttributes = <String>{'linkopts', 'args'};

  /// The label-list attributes Bazel rejects a duplicate in.
  static const Set<String> _setLikeAttributes = <String>{
    'srcs',
    'hdrs',
    'deps',
    'implementation_deps',
    'interface_deps',
    'data',
    'tools',
    'fixtures',
    'link_inputs',
    'exports',
  };
}

/// buildifier's order of two strings of a sorted list (labels): compared
/// piecewise after splitting on `.` and `:`, a prefix first.
int compareBuildifierStrings(String a, String b) {
  final List<String> sa = a.replaceAll(':', '.').split('.');
  final List<String> sb = b.replaceAll(':', '.').split('.');
  for (var i = 0; i < sa.length && i < sb.length; i++) {
    final int c = sa[i].compareTo(sb[i]);
    if (c != 0) {
      return c;
    }
  }
  if (sa.length != sb.length) {
    return sa.length.compareTo(sb.length);
  }
  return a.compareTo(b);
}

/// Whether a GN executable is a test: `testonly`, named `*tests`, which is
/// how run_tests.py's executables are declared -- or `*testrunner`, the one
/// gtest executable a builder runs directly (`licenses_cpp_testrunner`,
/// host_release_licenses' test step). The emitter makes such an executable
/// a `cc_test` (or a `flutter_cc_test`); the builder files' generator
/// resolves run_tests.py's names among them.
bool isTestTarget(GnTarget target) {
  if (target.rule != 'executable') {
    return false;
  }
  final List<GnValue>? testonly = target.variables['testonly']?.unconditionalItems;
  final bool isTestonly =
      testonly != null && testonly.length == 1 && testonly.single == const GnBoolValue(true);
  return isTestonly && (target.name.endsWith('tests') || target.name.endsWith('testrunner'));
}

/// Whether the emitter makes a `cc_test` of the executable [target] of
/// [gnPackage]: a test ([isTestTarget]), or a benchmark run_tests.py runs
/// (`benchmarkRuns`).
bool isBazelTest(GnTarget target, String gnPackage) {
  return target.rule == 'executable' &&
      (isTestTarget(target) || benchmarkRuns.containsKey('$gnPackage:${target.name}'));
}

/// Converts the targets of one GN file into the text of a `BUILD.bazel`.
///
/// [gnPackage] is the GN directory of the file (`//flutter/fml`). Targets
/// named in [skipTargets] are left out (with a note), as are the ones the
/// evaluation already skipped. [appendix] is Starlark to append verbatim:
/// what the GN file has no way to say (an `exports_files`, say). [layout]
/// says where the file lives, which decides how file paths are written.
/// [implicitDeps] are labels every target that compiles depends on (see
/// the manifest). [forwardedFlags] resolves the compiler flags a dependency
/// hands this file's targets (dependency_resolver.dart); one resolver serves a
/// whole run, and without one a resolver over [tree] is made -- or, with
/// no tree, one that finds none.
String emitBuildFile(
  GnFileEvaluation evaluation, {
  required String gnPackage,
  Set<String> skipTargets = const <String>{},
  String? appendix,
  OutputLayout layout = const OutputLayout.main(),
  List<String> implicitDeps = const <String>[],
  GnSourceTree? tree,
  DependencyResolver? forwardedFlags,
  List<String> unconvertedDeps = const <String>[],
  Set<String> filesGroups = const <String>{},
  Map<String, String> uncarriedDataDeps = const <String, String>{},
  Set<String> linkedStaticLibraries = const <String>{},
  Map<String, List<String>> extraSources = const <String, List<String>>{},
  Map<String, Map<String, List<String>>> extraSourcesWhen =
      const <String, Map<String, List<String>>>{},
  Map<String, List<String>> interfaceDeps = const <String, List<String>>{},
  Map<String, String> installNames = const <String, String>{},
}) {
  final DependencyResolver forwarded =
      forwardedFlags ??
      (tree == null
          ? DependencyResolver.none()
          : DependencyResolver(tree: tree, assumptions: evaluation.assumptions));
  final emitter = _Emitter(gnPackage, layout, implicitDeps, tree, evaluation.assumptions, forwarded)
    ..inheritedConfigs.addAll(evaluation.inheritedConfigs);
  _localizeOwnLabels(evaluation.targets, gnPackage);
  _rehomeGenDirs(evaluation.targets, gnPackage);
  for (final GnTarget target in evaluation.targets) {
    emitter.localTargets[target.name] = target;
    if (target.rule == 'config') {
      emitter.localConfigs[target.name] = target;
      continue;
    }
    for (final name in <String>['configs', 'public_configs', 'all_dependent_configs']) {
      for (final GnAssignment a in target.variables[name]?.assignments ?? const <GnAssignment>[]) {
        for (final GnValue v in a.items) {
          if (v is GnStringValue && v.value.startsWith(':')) {
            emitter.locallyUsedConfigs.add(v.value.substring(1));
          }
        }
      }
    }
  }
  final skipped = <String>[...evaluation.skipped];
  for (final GnTarget target in evaluation.targets) {
    if (skipTargets.contains(target.name)) {
      skipped.add(target.name);
    }
  }
  emitter.skippedTargets.addAll(skipped);
  emitter.unconvertedDeps.addAll(unconvertedDeps);
  emitter.filesGroups.addAll(filesGroups);
  emitter.uncarriedDataDeps.addAll(uncarriedDataDeps);
  for (final String name in uncarriedDataDeps.keys) {
    if (!evaluation.targets.any((GnTarget t) => t.name == name && t.rule == 'group')) {
      throw GnError(
        GnLocation(gnPackage, 0, 0),
        'uncarriedDataDeps names $name, which is not a group of the file',
      );
    }
  }
  for (final name in filesGroups) {
    if (emitter.localTargets[name]?.rule != 'group') {
      throw GnError(
        GnLocation(evaluation.file, 0, 0),
        'filesGroups names $name, which is not a group of the file',
      );
    }
  }
  emitter.extraSources.addAll(extraSources);
  for (final String name in extraSources.keys) {
    if (!emitter.localTargets.containsKey(name)) {
      throw GnError(
        GnLocation(evaluation.file, 0, 0),
        'extraSources names $name, which is not a target of the file',
      );
    }
  }
  emitter.extraSourcesWhen.addAll(extraSourcesWhen);
  for (final MapEntry<String, Map<String, List<String>>> entry in extraSourcesWhen.entries) {
    if (!emitter.localTargets.containsKey(entry.key)) {
      throw GnError(
        GnLocation(evaluation.file, 0, 0),
        'extraSourcesWhen names ${entry.key}, which is not a target of the file',
      );
    }
    for (final String variable in entry.value.keys) {
      // A variable the evaluation had a value for is no condition of the
      // file: what is listed under it would be listed always or never.
      if (evaluation.assumptions.names.contains(variable)) {
        throw GnError(
          GnLocation(evaluation.file, 0, 0),
          'extraSourcesWhen names $variable, which the file is evaluated with a value for',
        );
      }
    }
  }
  emitter.interfaceDeps.addAll(interfaceDeps);
  for (final String name in interfaceDeps.keys) {
    if (emitter.localTargets[name]?.rule != 'shared_library') {
      throw GnError(
        GnLocation(evaluation.file, 0, 0),
        'interfaceDeps names $name, which is not a shared_library of the file',
      );
    }
  }
  emitter.installNames.addAll(installNames);
  for (final String name in installNames.keys) {
    if (emitter.localTargets[name]?.rule != 'shared_library') {
      throw GnError(
        GnLocation(evaluation.file, 0, 0),
        'installNames names $name, which is not a shared_library of the file',
      );
    }
  }
  emitter.linkedStaticLibraries.addAll(linkedStaticLibraries);
  for (final name in linkedStaticLibraries) {
    final GnTarget? target = emitter.localTargets[name];
    if (target == null || !_Emitter._isCompleteStaticLibrary(target)) {
      throw GnError(
        GnLocation(evaluation.file, 0, 0),
        'linkedStaticLibraries names $name, which is not a complete static library of the file',
      );
    }
  }
  for (final GnTarget target in evaluation.targets) {
    if (skipTargets.contains(target.name)) {
      continue;
    }
    emitter.convert(target);
  }
  final List<String> unused = unconvertedDeps
      .where((String label) => !emitter.usedUnconvertedDeps.contains(label))
      .toList();
  if (unused.isNotEmpty) {
    throw GnError(
      GnLocation(evaluation.file, 0, 0),
      'unconvertedDeps lists ${unused.join(', ')}, which no group of the file depends on',
    );
  }
  return emitter.render(evaluation.file, skipped, appendix: appendix);
}

/// Target variables that say nothing Bazel needs.
const Set<String> _ignoredVariables = <String>{'check_includes', 'metadata', 'visibility'};

/// The variables GN's own target types read (`gn help` lists them); any
/// other variable assigned in a target's block is the block's helper, read
/// by its own strings or conditions (`build_embedder_api`), since GN rejects
/// an assignment nothing reads. The converter ignores such a variable: its
/// effect is already in the values it fed.
const Set<String> _gnTargetVariables = <String>{
  'all_dependent_configs',
  'allow_circular_includes_from',
  'arflags',
  'args',
  'asmflags',
  'assert_no_deps',
  'cflags',
  'cflags_c',
  'cflags_cc',
  'cflags_objc',
  'cflags_objcc',
  'check_includes',
  'complete_static_lib',
  'configs',
  'contents',
  'data',
  'data_deps',
  'data_keys',
  'defines',
  'depfile',
  'deps',
  'framework_dirs',
  'frameworks',
  'friend',
  'gen_deps',
  'include_dirs',
  'inputs',
  'ldflags',
  'lib_dirs',
  'libs',
  'metadata',
  'mnemonic',
  'output_conversion',
  'output_dir',
  'output_extension',
  'output_name',
  'output_prefix_override',
  'outputs',
  'pool',
  'precompiled_header',
  'precompiled_header_type',
  'precompiled_source',
  'public',
  'public_configs',
  'public_deps',
  'rebase',
  'response_file_contents',
  'script',
  'sources',
  'swiftflags',
  'testonly',
  'visibility',
  'walk_keys',
  'weak_frameworks',
  'write_runtime_deps',
};

/// Whether [variable] is a helper of its target's block rather than one of
/// GN's target variables (see [_gnTargetVariables]).
bool _isHelperVariable(GnVariable variable) => !_gnTargetVariables.contains(variable.name);

/// [text] with the paths under a generated directory that has a home in the
/// repository's own ([genDirHomes]) rewritten to that home, as a file of
/// [gnPackage] names them; null where it names none. The home is the
/// directory of that name in the package's own generated tree, except for
/// a file another package writes ([genDirFileOwners]), whose home is that
/// package's.
String? _rehomedGenPath(String text, String gnPackage) {
  String homeIn(String directory, String package) =>
      '$genDirRoot${package.substring(1)}/${p.basename(directory)}';
  var result = text;
  for (final MapEntry<String, String> owner in genDirFileOwners.entries) {
    final String directory = p.dirname(owner.key);
    result = result.replaceAll(
      owner.key,
      '${homeIn(directory, owner.value)}/${p.basename(owner.key)}',
    );
  }
  for (final MapEntry<String, String> home in genDirHomes.entries) {
    if (gnPackage != home.value && !gnPackage.startsWith('${home.value}/')) {
      continue;
    }
    // The directory itself or a path below it, not a longer name.
    result = result.replaceAllMapped(
      RegExp('${RegExp.escape(home.key)}(?![A-Za-z0-9_.-])'),
      (Match m) => homeIn(home.key, gnPackage),
    );
  }
  return result == text ? null : result;
}

/// Rewrites the paths under a generated directory that has a home in the
/// repository's own ([_rehomedGenPath]), wherever a target of the file of
/// [gnPackage] names one: an output, an include directory, an argument.
void _rehomeGenDirs(List<GnTarget> targets, String gnPackage) {
  if (genDirHomes.isEmpty) {
    return;
  }
  String? rehomed(String text) => _rehomedGenPath(text, gnPackage);

  GnValue? rehomedValue(GnValue value) {
    switch (value) {
      case GnStringValue(value: final String text):
        final String? result = rehomed(text);
        return result == null ? null : GnStringValue(result);
      case GnExpandedString(:final List<GnValue> parts):
        var changed = false;
        final out = <GnValue>[
          for (final GnValue part in parts)
            () {
              final GnValue? result = rehomedValue(part);
              changed = changed || result != null;
              return result ?? part;
            }(),
        ];
        return changed ? GnExpandedString(List<GnValue>.unmodifiable(out)) : null;
      default:
        return null;
    }
  }

  for (final target in targets) {
    for (final GnVariable variable in target.variables.values) {
      for (var i = 0; i < variable.assignments.length; i++) {
        final GnAssignment assignment = variable.assignments[i];
        var changed = false;
        final items = <GnValue>[
          for (final GnValue item in assignment.items)
            () {
              final GnValue? result = rehomedValue(item);
              changed = changed || result != null;
              return result ?? item;
            }(),
        ];
        if (changed) {
          variable.assignments[i] = GnAssignment(
            assignment.location,
            assignment.condition,
            assignment.op,
            items,
            sourceConditions: assignment.sourceConditions,
            comments: assignment.comments,
            itemComments: assignment.itemComments,
          );
        }
      }
    }
  }
}

/// The variables of a target that hold labels.
const Set<String> _labelListVariables = <String>{
  'all_dependent_configs',
  'configs',
  'data_deps',
  'deps',
  'public_configs',
  'public_deps',
};

/// Rewrites a label of the file's own package that is written in full as
/// the local `:name` it is: ANGLE's root file lists its configs through
/// `angle_root + ":internal_config"`, `angle_root` being the root itself,
/// and a config is this file's -- its flags inlined, its library a sibling
/// -- by the local form of its label.
void _localizeOwnLabels(List<GnTarget> targets, String gnPackage) {
  for (final target in targets) {
    for (final String name in _labelListVariables) {
      final GnVariable? variable = target.variables[name];
      if (variable == null) {
        continue;
      }
      for (var i = 0; i < variable.assignments.length; i++) {
        final GnAssignment assignment = variable.assignments[i];
        var changed = false;
        final items = <GnValue>[
          for (final GnValue item in assignment.items)
            if (item is GnStringValue &&
                !item.value.startsWith(':') &&
                !item.value.contains('(') &&
                item.value.contains(':') &&
                absoluteGnLabel(item.value, package: gnPackage).startsWith('$gnPackage:'))
              () {
                changed = true;
                return GnStringValue(item.value.substring(item.value.indexOf(':')));
              }()
            else
              item,
        ];
        if (changed) {
          variable.assignments[i] = GnAssignment(
            assignment.location,
            assignment.condition,
            assignment.op,
            items,
            sourceConditions: assignment.sourceConditions,
            comments: assignment.comments,
            itemComments: assignment.itemComments,
          );
        }
      }
    }
  }
}

/// The name of a library's file without the `lib` GN's tools put before
/// it: [name] is the target's `output_name` or its name, and GN adds the
/// prefix unless the name starts with it already
/// (Target::GetComputedOutputName) -- SwiftShader's
/// `output_name = "libvk_swiftshader"` is libvk_swiftshader.so, as
/// `vk_swiftshader` would be.
String libraryStem(String name) => name.startsWith('lib') ? name.substring(3) : name;

/// A shared library's `output_name` by platform: the name off Windows and
/// the name on it, each null where the target sets none. GN's Windows tools
/// put no `lib` before a library's name, so a file that wants one file name
/// everywhere says so twice: the tessellator's library is `libtessellator`
/// under `is_win` and `tessellator` off it (libtessellator.dll,
/// libtessellator.so). One string, or one under `is_win` and another off
/// it, is what is converted; with [strict] off any other shape is no name
/// at all, as for a reader that only wants the files it can know.
({String? name, String? windowsName}) sharedLibraryOutputNames(
  GnTarget target, {
  bool strict = true,
}) {
  final GnVariable? variable = target.variables['output_name'];
  if (variable == null) {
    return (name: null, windowsName: null);
  }
  final GnLocation location = variable.assignments.first.location;
  final List<GnScalarCase> cases;
  try {
    cases = variable.cases(location);
  } on GnError {
    if (strict) {
      rethrow;
    }
    return (name: null, windowsName: null);
  }
  String? name;
  String? windowsName;
  var known = true;
  for (final c in cases) {
    final GnValue value = c.value;
    if (value is! GnStringValue) {
      known = false;
    } else if (c.condition == Condition.always) {
      name = value.value;
      windowsName = value.value;
    } else if (c.condition == const ConditionVariable('is_win')) {
      windowsName = value.value;
    } else if (c.condition == const ConditionNot(ConditionVariable('is_win'))) {
      name = value.value;
    } else {
      known = false;
    }
  }
  if (!known) {
    if (strict) {
      throw GnError(
        location,
        'output_name of the shared library ${target.name} is converted when it is one string, '
        'or one under is_win and another off it, not $cases',
      );
    }
    return (name: null, windowsName: null);
  }
  return (name: name, windowsName: windowsName);
}

/// The warning set GN compiles a target with. BUILDCONFIG.gn gives every
/// target `chromium_code`, a third-party target trades it for
/// `no_chromium_code`, and both end with default_warning_flags, -Werror
/// included. A target that takes the first away and adds nothing has
/// neither: OCMock's `ocmock_src`, whose warnings GN leaves alone.
enum _WarningSet { chromiumCode, noChromiumCode, none }

final class _Emitter {
  _Emitter(
    this.gnPackage,
    this.layout,
    this.implicitDeps,
    this.tree,
    this.assumptions,
    this.forwarded,
  ) : package = BazelLabel.parse(bazelLabel(gnPackage, package: gnPackage));

  final String gnPackage;
  final OutputLayout layout;

  /// The source tree, when available: tells a rebased directory from a
  /// rebased file in an action's arguments.
  final GnSourceTree? tree;

  /// The assumptions the file was evaluated under, for the conditions the
  /// mapping tables state (ConfigCopts).
  final Assumptions assumptions;

  /// The compiler flags a dependency hands its dependents, which Bazel
  /// cannot carry along the dependency (dependency_resolver.dart).
  final DependencyResolver forwarded;

  /// Labels every compiled target depends on (the manifest's implicitDeps).
  final List<String> implicitDeps;

  /// The Bazel package of the generated file (`//engine/src/flutter/fml`,
  /// or `@skia//` for a repository root).
  final BazelLabel package;
  final List<_Rule> rules = <_Rule>[];

  /// The `config()` targets of the file, by name, for inlining.
  final Map<String, GnTarget> localConfigs = <String, GnTarget>{};

  /// Every target of the file, by name.
  final Map<String, GnTarget> localTargets = <String, GnTarget>{};

  /// The condition the target being converted exists under (its items carry
  /// it no longer: _dropImplied), for what the enumeration of a string's
  /// variables can rule out (`target_cpu == "wasm"` under is_android).
  Condition _targetCondition = Condition.always;

  /// The targets of the file that are not converted (the evaluation's
  /// skipped and the run's skipTargets): a template's label list leaves a
  /// dependency on one out, there being no target to name.
  final Set<String> skippedTargets = <String>{};

  /// Dependencies of the file's groups that have no Bazel counterpart yet
  /// (the manifest's unconvertedDeps), by absolute GN label; left out of the
  /// generated groups and listed in the header. [usedUnconvertedDeps] has
  /// the ones met.
  final Set<String> unconvertedDeps = <String>{};
  final Set<String> usedUnconvertedDeps = <String>{};

  /// Groups of the file that are groups of things to build, never linked
  /// against (the manifest's filesGroups): filegroups.
  final Set<String> filesGroups = <String>{};

  /// The file's groups whose `data_deps` are not carried, with the reason
  /// (the manifest's uncarriedDataDeps).
  final Map<String, String> uncarriedDataDeps = <String, String>{};

  /// The complete static libraries other targets link (the manifest's
  /// linkedStaticLibraries): cc_libraries of their dependencies.
  final Set<String> linkedStaticLibraries = <String>{};

  /// Files a target's compiles read that GN's check does not have it list
  /// (the manifest's extraSources), by target name.
  final Map<String, List<String>> extraSources = <String, List<String>>{};

  /// The same for what one platform's compiles read only (the manifest's
  /// extraSourcesWhen), by target name, then by the GN variable that holds
  /// there.
  final Map<String, Map<String, List<String>>> extraSourcesWhen =
      <String, Map<String, List<String>>>{};

  /// Libraries a shared library's dependents get besides what GN hands them
  /// (the manifest's interfaceDeps), by the shared library's name.
  final Map<String, List<String>> interfaceDeps = <String, List<String>>{};

  /// The install names of shared libraries on the Apple platforms (the
  /// manifest's installNames), by the shared library's name.
  final Map<String, String> installNames = <String, String>{};

  /// The shared libraries BUILDCONFIG.gn compiles without Windows' ThinLTO
  /// config, by GN label (buildconfig.dart); none without a tree, or in a
  /// tree without the file. Read when a shared library is converted: a file
  /// that has none does not depend on BUILDCONFIG.gn.
  late final Set<String> _windowsThinLtoOptOuts = () {
    final GnSourceTree? tree = this.tree;
    final String? buildconfig = tree?.buildconfig;
    if (tree == null || buildconfig == null) {
      return const <String>{};
    }
    final String file = tree.resolve(buildconfig);
    return File(file).existsSync() ? windowsThinLtoOptOuts(tree.load(file)) : const <String>{};
  }();

  /// The local configs some target of the file lists (whose compiler flags
  /// are therefore inlined there).
  final Set<String> locallyUsedConfigs = <String>{};

  /// Per target, the configs it inherits through `all_dependent_configs`
  /// (its own and its dependencies', see
  /// [GnFileEvaluation.inheritedConfigs]), each under the condition it
  /// reaches the target.
  final Map<String, Map<String, Condition>> inheritedConfigs = <String, Map<String, Condition>>{};

  /// `load()` statements: file label to the symbols used from it.
  final Map<String, Set<String>> loads = <String, Set<String>>{};

  void _use(String bzl, String symbol) {
    loads.putIfAbsent(_absoluteLabel(bzl), () => <String>{}).add(symbol);
  }

  /// The `config_setting_group`s this file declares for conjunctions of
  /// mixed settings, by condition (see [_conjunctionSetting]).
  final Map<Condition, String> _conjunctionGroups = <Condition, String>{};

  /// The `lib<name>.so` files the file's shared libraries produce.
  final Set<String> _sharedLibraryOutputs = <String>{};

  /// Whether the file's flutter_gpu_test_backends target has been declared
  /// (once, for all of the file's suites in [gpuBackendTests]).
  bool _declaredGpuBackends = false;

  /// Whether the file's flutter_vm_service_files target has been declared
  /// (one per package, for its executables of [vmServiceBinaries]).
  bool _declaredVmServiceFiles = false;

  /// Whether the file's flutter_icu_data_file target has been declared
  /// (one per package, for its executables of [icuDataBinaries]).
  bool _declaredIcuDataFile = false;

  /// Registers the `load("file", "symbol", ...)` lines at the top of
  /// [appendix] as the file's own and returns the appendix without them.
  String _takeLoads(String appendix) {
    final List<String> lines = appendix.trim().split('\n');
    var first = 0;
    while (first < lines.length) {
      final String line = lines[first].trim();
      if (line.isEmpty) {
        first++;
        continue;
      }
      final RegExpMatch? load = _loadStatement.firstMatch(line);
      if (load == null) {
        break;
      }
      for (final RegExpMatch symbol in _quotedString.allMatches(load.group(2)!)) {
        _use(load.group(1)!, symbol.group(1)!);
      }
      first++;
    }
    return lines.sublist(first).join('\n');
  }

  static final RegExp _loadStatement = RegExp(r'^load\("([^"]+)"((?:,\s*"[^"]+")+)\)$');
  static final RegExp _quotedString = RegExp(r'"([^"]+)"');

  /// [label] as written from the generated file without shortening: a
  /// main-repository label (`//engine/src/...`) is qualified with the main
  /// repository's name when the file lives in an external repository.
  String _absoluteLabel(String label) {
    if (layout.isMain || !label.startsWith('//')) {
      return label;
    }
    return '$mainRepositoryName$label';
  }

  // -------------------------------------------------------------------------
  // Targets
  // -------------------------------------------------------------------------

  void convert(GnTarget target) {
    final int first = rules.length;
    _targetCondition = target.condition;
    _convertTarget(target);
    _targetCondition = Condition.always;
    // A target GN defines only under a condition exists in Bazel but is
    // incompatible wherever the condition does not hold: dependents cannot
    // build it there, as in GN they could not name it. The settings the
    // target's select()s add to the file (config_setting_groups of its
    // conditions) are not targets of GN's and take no compatibility: a
    // setting holds or not, wherever it is asked.
    if (target.condition != Condition.always) {
      final int last = rules.length;
      final String compatibility = _compatibility(target);
      for (final _Rule rule in rules.sublist(first, last)) {
        if (rule.kind == 'selects.config_setting_group') {
          continue;
        }
        if (!rule.fixedCompatibility) {
          rule.scalars['target_compatible_with'] = compatibility;
        }
        // Items under a condition the target's own implies (a file-level
        // list defined in the same `if (enable_unittests)` block as the
        // target that reads it) are unconditional within the target, which
        // exists nowhere else: no select() for them -- and a macro that
        // inspects the list in Starlark gets a list. Items under a condition
        // the target's own contradicts (the GLFW shell's Linux-only branch
        // in the macOS shell's group) are nothing: the target never sees
        // them where it exists.
        for (final _ListAttribute list in rule.lists.values) {
          _dropImplied(list, target.condition);
          _dropContradicted(list, target.condition);
        }
      }
    }
  }

  /// Moves the items of [list] whose condition [context] implies (context &&
  /// condition is context) to its unconditional part -- those not already
  /// there (impeller_unittests lists geometry_unittests outright and again
  /// under a backend; Bazel rejects a duplicated dependency).
  static void _dropImplied(_ListAttribute list, Condition context) {
    final implied = <Condition>[
      for (final Condition c in list.conditional.keys)
        if (context.and(c) == context) c,
    ];
    implied.forEach(list.makeUnconditional);
  }

  /// Removes the items of [list] whose condition [context] contradicts
  /// (context && condition is never).
  static void _dropContradicted(_ListAttribute list, Condition context) {
    final contradicted = <Condition>[
      for (final Condition c in list.conditional.keys)
        if (context.and(c) == Condition.never) c,
    ];
    contradicted.forEach(list.dropCondition);
  }

  /// `target_compatible_with` for a target defined under its condition:
  /// compatible where the condition's settings hold, `@platforms//:incompatible`
  /// elsewhere.
  String _compatibility(GnTarget target) => _compatibilityOf(target.condition, target);

  /// `target_compatible_with` for [condition] (a target's, or an Objective-C
  /// library's sources'): compatible where its settings hold,
  /// `@platforms//:incompatible` elsewhere.
  String _compatibilityOf(Condition condition, GnTarget target) {
    final _SelectKeys keys = _selectKeys(
      condition,
      _Rule(target.rule, target.name, const <String>[]),
      target.location,
      () => 'defining ${target.rule} ${target.name}',
    );
    const incompatible = '["@platforms//:incompatible"]';
    final out = StringBuffer('select({\n');
    for (final String setting in keys.settings) {
      out.writeln('        "$setting": ${keys.negated ? incompatible : '[]'},');
    }
    out
      ..writeln('        "//conditions:default": ${keys.negated ? '[]' : incompatible},')
      ..write('    })');
    return out.toString();
  }

  void _convertTarget(GnTarget target) {
    final TemplateMapping? template = templateMappings[target.rule];
    if (template != null) {
      _convertTemplate(target, template);
      return;
    }
    switch (target.rule) {
      case 'static_library' when _isCompleteStaticLibrary(target):
        _convertCompleteStaticLibrary(target);
      case 'source_set' when _isSwiftTarget(target):
        _convertSwiftTarget(target);
      case 'source_set':
      case 'static_library':
        _convertCcTarget(target, 'cc_library', library: true);
      case 'executable' when _isWasmExecutable(target):
        _convertTemplate(target, templateMappings[wasmExecutableRule]!);
      case 'executable':
        _convertCcTarget(
          target,
          _isTest(target) || benchmarkRuns.containsKey('$gnPackage:${target.name}')
              ? 'cc_test'
              : 'cc_binary',
          library: false,
        );
      case 'shared_library' when _isFrameworkModuleCheck(target):
        _convertFrameworkModuleCheck(target);
      case 'shared_library':
        _convertCcTarget(target, 'cc_binary', library: false, shared: true);
      case 'config':
        _convertConfig(target);
      case 'group':
        _convertGroup(target);
      case 'action':
        _convertAction(target);
      case 'copy':
        _convertCopy(target);
      case 'generated_file':
        _convertGeneratedFile(target);
      default:
        throw GnError(target.location, '${target.rule}() is not converted yet');
    }
  }

  /// generated_file("x") with `contents`: a `gn_generated_file`
  /// (build_defs/gn) writing the lines, named after GN's output
  /// path under the build directory (or under the package's own gen dir,
  /// when it is there), with the output on record for install. The
  /// `metadata`-walking form (`data_keys`: the entitlements lists of the
  /// macOS archives) has its walk done here, at conversion time
  /// ([_walkedMetadata]): the lines are what GN would collect, each under
  /// the condition of the dependency path that reaches it.
  void _convertGeneratedFile(GnTarget target) {
    _use('//build_defs/gn:gn_action.bzl', 'gn_generated_file');
    final rule = _Rule('gn_generated_file', target.name, target.comments);
    List<String>? dataKeys;
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'outputs':
          final List<GnValue>? items = variable.unconditionalItems;
          if (items == null || items.length != 1 || items.single is! GnStringValue) {
            throw GnError(
              variable.assignments.first.location,
              'generated_file ${target.name} must name one unconditional output',
            );
          }
          final String output = (items.single as GnStringValue).value;
          final GnLocation location = variable.assignments.first.location;
          final genDir = '$genDirRoot${gnPackage.substring(1)}/';
          final String out = output.startsWith(genDir)
              ? output.substring(genDir.length)
              : _buildDirectoryPath(output, location);
          rule.scalars['out'] = _starlarkString(out);
          rule
              .list('outputs')
              .add(
                Condition.always,
                _Item(
                  output
                      .replaceFirst('$genDirRoot/', r'$root_gen_dir/')
                      .replaceFirst('$buildDirRoot/', r'$root_out_dir/'),
                ),
              );
        case 'contents':
          // Lines of a file, as they are (not flags: no tokenizer escapes).
          _forEachItem(variable, into: rule.list('content'), (_Element e) {
            rule.list('content').add(e.condition, _item(_string(e), e));
          });
        case 'deps':
        case 'public_deps':
          _labelsInto(rule.list('deps'), variable, target);
        case 'testonly':
          _scalar(rule, 'testonly', variable);
        case 'data_keys':
          final List<GnValue>? items = variable.unconditionalItems;
          if (items == null || items.isEmpty || items.any((GnValue v) => v is! GnStringValue)) {
            throw GnError(
              variable.assignments.first.location,
              'generated_file ${target.name} must name its data_keys unconditionally',
            );
          }
          dataKeys = <String>[for (final GnValue v in items) (v as GnStringValue).value];
        case 'output_conversion' || 'walk_keys' || 'rebase':
          throw GnError(
            variable.assignments.first.location,
            'generated_file variable ${variable.name} is not converted yet',
          );
        default:
          if (_ignoredVariables.contains(variable.name) ||
              variable.forwarded ||
              _isHelperVariable(variable)) {
            break;
          }
          throw GnError(
            variable.assignments.first.location,
            'variable ${variable.name} of generated_file ${target.name} is not converted yet',
          );
      }
    }
    if (!rule.scalars.containsKey('out')) {
      throw GnError(target.location, 'generated_file ${target.name} has no outputs');
    }
    if (dataKeys != null) {
      if (rule.lists.containsKey('content')) {
        throw GnError(
          target.location,
          'generated_file ${target.name} has both contents and data_keys',
        );
      }
      for (final (Condition condition, String line) in _walkedMetadata(target, dataKeys)) {
        rule.list('content').add(condition, _Item(line));
      }
    }
    rules.add(rule);
  }

  /// What GN's generated_file collects for [keys]: walking the target's
  /// `deps` (and `public_deps`, `data_deps`) depth-first, each target's
  /// own `metadata` scope first and its dependencies after, in order, once
  /// per target -- as GN's metadata walk goes with no `walk_keys`. The
  /// targets of this file are read here, those of other files through the
  /// resolver, under the generation's assumptions; a target the resolver
  /// cannot read (a synced tree's) contributes nothing, which is right as
  /// long as such trees carry no metadata under the engine's keys (the
  /// entitlement keys: none does). Each line comes under the conjunction
  /// of the conditions on the path to it and of its own listing.
  List<(Condition, String)> _walkedMetadata(GnTarget target, List<String> keys) {
    final lines = <(Condition, String)>[];
    final visited = <String>{};
    void visit(String label, Condition under) {
      final String stripped = label.split('(').first;
      final String absolute = absoluteGnLabel(stripped, package: gnPackage, implicitName: true);
      if (!visited.add(absolute)) {
        return;
      }
      final int colon = absolute.indexOf(':');
      final String directory = absolute.substring(0, colon);
      final String name = absolute.substring(colon + 1);
      final GnTarget? dep = directory == gnPackage
          ? localTargets[name]
          : forwarded.targetOf(absolute);
      if (dep == null) {
        // A target the converter does not read: a hand-written package's,
        // whose metadata the mapping mirrors (unreadMetadata), or a tree
        // outside the engine's, which carries none of its keys.
        final Map<String, List<String>>? known = unreadMetadata[absolute];
        if (known != null) {
          for (final key in keys) {
            for (final String line in known[key] ?? const <String>[]) {
              lines.add((under, line));
            }
          }
        } else if (absolute.startsWith('//flutter/') &&
            !absolute.startsWith('//flutter/third_party/') &&
            !unreadMetadataPackages.contains(directory) &&
            directory != gnPackage &&
            forwarded.evaluationOf(directory) == null) {
          throw GnError(
            target.location,
            'the metadata walk of ${target.name} reaches $absolute, whose file the converter '
            'does not read; mirror its metadata in unreadMetadata (bazel_mapping.dart)',
          );
        }
        return;
      }
      for (final GnAssignment assignment
          in dep.variables['metadata']?.assignments ?? const <GnAssignment>[]) {
        for (final GnValue value in assignment.items) {
          if (value is! GnScopeValue) {
            continue;
          }
          for (final key in keys) {
            for (final GnListItem item in value.variables[key]?.liveItems ?? const <GnListItem>[]) {
              final GnValue line = item.value;
              if (line is! GnStringValue) {
                throw GnError(
                  item.assignment.location,
                  'metadata $key of ${dep.name} holds $line, which the walk cannot write as a line',
                );
              }
              lines.add((under.and(assignment.condition).and(item.condition), line.value));
            }
          }
        }
      }
      for (final edge in const <String>['deps', 'public_deps', 'data_deps']) {
        for (final GnListItem item in dep.variables[edge]?.liveItems ?? const <GnListItem>[]) {
          final GnValue next = item.value;
          if (next is GnStringValue) {
            visit(
              absoluteGnLabel(next.value, package: directory, implicitName: true),
              under.and(item.condition),
            );
          }
        }
      }
    }

    for (final edge in const <String>['deps', 'public_deps', 'data_deps']) {
      for (final GnListItem item in target.variables[edge]?.liveItems ?? const <GnListItem>[]) {
        final GnValue dep = item.value;
        if (dep is GnStringValue) {
          visit(dep.value, item.condition);
        }
      }
    }
    return lines;
  }

  static bool _isCompleteStaticLibrary(GnTarget target) {
    if (target.rule != 'static_library') {
      return false;
    }
    final List<GnValue>? complete = target.variables['complete_static_lib']?.unconditionalItems;
    return complete != null && complete.length == 1 && complete.single == const GnBoolValue(true);
  }

  /// A `static_library` with `complete_static_lib`: an archive of every
  /// object in its dependency closure, which GN writes as an artifact
  /// (`$target_out_dir/lib<output_name>.a`; the Impeller SDK's
  /// `libimpeller.a`). Bazel's `cc_static_library` is the same archive
  /// (`lib<name>.a` in the package, so the rule is named after GN's
  /// `output_name` with an alias under the GN name, like a shared
  /// library's), behind `--experimental_cc_static_library` in Bazel 8
  /// (.bazelrc). Nothing compiles in it, so GN's configs and flags on it
  /// have nothing to apply to and are not written. One that other targets
  /// link rather than ship (the manifest's linkedStaticLibraries: OCMock's
  /// `ocmock`, which the Objective-C suites list in deps) is a `cc_library`
  /// of its dependencies under GN's name: dependents link the same objects
  /// -- every one, since those suites link with -ObjC, as GN's complete
  /// archive would give them -- where cc_static_library's archive is an
  /// artifact no cc rule can depend on.
  void _convertCompleteStaticLibrary(GnTarget target) {
    final bool linked = linkedStaticLibraries.contains(target.name);
    final List<GnValue>? outputName = target.variables['output_name']?.unconditionalItems;
    final String name =
        !linked &&
            outputName != null &&
            outputName.length == 1 &&
            outputName.single is GnStringValue
        ? (outputName.single as GnStringValue).value
        : target.name;
    final kind = linked ? 'cc_library' : 'cc_static_library';
    _use(linked ? '@rules_cc//cc:defs.bzl' : '@rules_cc//cc:cc_static_library.bzl', kind);
    final rule = _Rule(kind, name, target.comments);
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'deps':
        case 'public_deps':
          _depsInto(rule, variable, target);
        case 'testonly':
          _scalar(rule, 'testonly', variable);
        case 'complete_static_lib':
        case 'output_name':
        // Compile and link settings, with nothing here to compile or link.
        case 'all_dependent_configs':
        case 'asmflags':
        case 'cflags':
        case 'cflags_c':
        case 'cflags_cc':
        case 'cflags_objc':
        case 'cflags_objcc':
        case 'configs':
        case 'defines':
        case 'framework_dirs':
        case 'frameworks':
        case 'include_dirs':
        case 'ldflags':
        case 'lib_dirs':
        case 'libs':
        case 'public_configs':
          break;
        default:
          if (_ignoredVariables.contains(variable.name) ||
              variable.forwarded ||
              _isHelperVariable(variable)) {
            break;
          }
          throw GnError(
            variable.assignments.first.location,
            'variable ${variable.name} of complete static library ${target.name} is not converted yet',
          );
      }
    }
    rules.add(rule);
    if (name != target.name) {
      rules.add(_Rule('alias', target.name, const <String>[])..scalars['actual'] = '":$name"');
    }
  }

  /// group("x") forwards its dependencies: a `cc_library` with only `deps`
  /// (its actions and copies as `srcs` and `data`), which is what a GN group
  /// does for linking -- a `filegroup` when it is a group of things to
  /// build that nothing links against (the manifest's filesGroups: the root
  /// group `flutter` and what it reaches; wasm links). With nothing to
  /// compile it cannot keep a private dependency private (Bazel's
  /// implementation_deps need sources), so `deps` and `public_deps` both
  /// become `deps`. A shared library among them is the library's import
  /// where a compiled target of the file depends on the group
  /// ([_isLinkedThrough]), and the library itself where none does.
  void _convertGroup(GnTarget target) {
    if (filesGroups.contains(target.name) || _isWasmGroup(target)) {
      _convertFilesGroup(target);
      return;
    }
    _use('@rules_cc//cc:defs.bzl', 'cc_library');
    final rule = _Rule('cc_library', target.name, target.comments);
    final propagated = <ForwardedFlag>[];
    final bool links = _isLinkedThrough(target);
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'deps':
          _depsInto(rule, variable, target, links: links);
        case 'public_deps':
          _depsInto(rule, variable, target, links: links);
          _forwardedFlagsInto(propagated, variable, target);
        case 'testonly':
          _scalar(rule, 'testonly', variable);
        case 'public_configs':
        case 'all_dependent_configs':
          _configsInto(
            rule,
            variable,
            target,
            warningSet: _WarningSet.chromiumCode,
            publicConfigs: const <String>{},
            propagatedFlags: propagated,
          );
        case 'data_deps' when uncarriedDataDeps.containsKey(target.name):
          // Run-time files the rule does not carry (the manifest's
          // uncarriedDataDeps): on record, with the reason.
          final labels = <String>[
            for (final GnListItem item in variable.liveItems)
              if (item.value case GnStringValue(:final String value)) value,
          ];
          if (labels.isNotEmpty) {
            rule.comments.add(
              "# GN's data_deps are not carried (${labels.join(', ')}): "
              '${uncarriedDataDeps[target.name]}.',
            );
          }
        default:
          if (_ignoredVariables.contains(variable.name) ||
              variable.forwarded ||
              _isHelperVariable(variable)) {
            break;
          }
          throw GnError(
            variable.assignments.first.location,
            'variable ${variable.name} of group ${target.name} is not converted yet',
          );
      }
    }
    _checkPropagatedFlags(target, propagated);
    _inheritedConfigsInto(rule, target);
    rules.add(rule);
  }

  /// The GN rules whose targets are compiled and linked.
  static const Set<String> _compiledRules = <String>{
    'executable',
    'loadable_module',
    'shared_library',
    'source_set',
    'static_library',
  };

  /// Whether a compiled target of this file depends on the group [group],
  /// directly or through other groups of the file. GN links what a group
  /// lists into the binary of whatever depends on it, so for such a group a
  /// shared library among its dependencies is something to link against: a
  /// Mac's ANGLE reaches the Vulkan loader through two groups its Vulkan
  /// backend lists. A group that only groups and installs name is a set of
  /// things to build (the embedder's `flutter_engine` over its dylib, which
  /// the installs take from it), and holds the library itself.
  bool _isLinkedThrough(GnTarget group) {
    final pending = <String>[group.name];
    final seen = <String>{};
    while (pending.isNotEmpty) {
      final String name = pending.removeLast();
      if (!seen.add(name)) {
        continue;
      }
      for (final GnTarget dependent in localTargets.values) {
        final bool depends = <String>['deps', 'public_deps'].any(
          (String edge) => (dependent.variables[edge]?.liveItems ?? const <GnListItem>[]).any(
            (GnListItem item) => switch (item.value) {
              GnStringValue(:final String value) =>
                value.startsWith(':') && _localName(value) == name,
              _ => false,
            },
          ),
        );
        if (!depends) {
          continue;
        }
        if (_compiledRules.contains(dependent.rule)) {
          return true;
        }
        if (dependent.rule == 'group') {
          pending.add(dependent.name);
        }
      }
    }
    return false;
  }

  /// Whether a group stands for wasm modules: every dependency is a link in
  /// a wasm toolchain of this file (CanvasKit's `group("canvaskit") {
  /// public_deps = [ ":canvaskit_js" ] }`, which the web SDK's copies name),
  /// a group of files rather than of libraries.
  bool _isWasmGroup(GnTarget target) {
    var any = false;
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'deps' || 'public_deps':
          for (final GnListItem item in variable.liveItems) {
            final GnValue value = item.value;
            if (value is! GnStringValue || !_isLocalWasmLink(_withoutToolchain(value.value))) {
              return false;
            }
            any = true;
          }
        case 'testonly':
          break;
        default:
          if (!_ignoredVariables.contains(variable.name) &&
              !variable.forwarded &&
              !_isHelperVariable(variable)) {
            return false;
          }
      }
    }
    return any;
  }

  /// A group of files as a filegroup: its dependencies' files are its own
  /// (what a copy of the group's outputs takes).
  void _convertFilesGroup(GnTarget target) {
    final rule = _Rule('filegroup', target.name, target.comments);
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        // What the group reaches at run time (data_deps: the validation
        // layers' group over its library) is as much its files.
        case 'deps' || 'public_deps' || 'data_deps':
          _labelsInto(rule.list('srcs'), variable, target, withViews: false);
        case 'testonly':
          _scalar(rule, 'testonly', variable);
        default:
          break;
      }
    }
    rules.add(rule);
  }

  /// What a dependent of the shared library [target] gets from it in GN --
  /// its `public_deps`, its `public_configs` and the `all_dependent_configs`
  /// that reach it -- as the macro's `interface_deps`: the dependencies of
  /// the `<name>_import` library a compiled target links the dylib through
  /// (flutter_shared_library), since a cc_import carries no headers or
  /// include directories of its own (ios_test_flutter includes OCMock's
  /// headers through ocmock_src's all-dependent config).
  /// Private deps stay out, as GN keeps their headers from dependents'
  /// checks; the rule's own `deps`, which carry them, link the library.
  /// The ldflags of its public configs stay out too: GN gives those to the
  /// links of its direct dependents, which take them by themselves
  /// ([_propagatedLinkConfigsInto]), where the import would hand them to
  /// everything that links it.
  void _sharedLibraryInterfaceInto(_Rule rule, GnTarget target, Set<String> publicConfigs) {
    final interface = _Rule(rule.kind, rule.name, const <String>[]);
    final GnVariable? publicDeps = target.variables['public_deps'];
    if (publicDeps != null) {
      _depsInto(interface, publicDeps, target, links: true);
    }
    final unused = <ForwardedFlag>[];
    for (final name in <String>['public_configs', 'all_dependent_configs']) {
      final GnVariable? variable = target.variables[name];
      if (variable != null) {
        _configsInto(
          interface,
          variable,
          target,
          warningSet: _WarningSet.chromiumCode,
          publicConfigs: publicConfigs,
          propagatedFlags: unused,
          links: false,
        );
      }
    }
    _inheritedConfigsInto(interface, target);
    for (final String label in interfaceDeps[target.name] ?? const <String>[]) {
      interface.list('deps').addUnique(Condition.always, _Item(_localLabel(label)));
    }
    final _ListAttribute? collected = interface.lists['deps'];
    if (collected == null || collected.isEmpty) {
      return;
    }
    final _ListAttribute into = rule.list('interface_deps');
    for (final _Item item in collected.always) {
      into.addUnique(Condition.always, item);
    }
    for (final MapEntry<Condition, List<_Item>> entry in collected.conditional.entries) {
      for (final _Item item in entry.value) {
        into.addUnique(entry.key, item);
      }
    }
  }

  /// The configs [target] inherits through `all_dependent_configs` as
  /// dependencies on their libraries, each under the condition it reaches
  /// the target -- and on their ldflags libraries ([_convertConfig]): GN
  /// applies such a config to every dependent, and so to its link.
  void _inheritedConfigsInto(_Rule rule, GnTarget target) {
    for (final MapEntry<String, Condition> inherited
        in (inheritedConfigs[target.name] ?? const <String, Condition>{}).entries) {
      rule.list('deps').addUnique(inherited.value, _Item(_localLabel(inherited.key)));
      final String label = _gnLabel(inherited.key);
      final GnTarget? config = _configAt(label);
      if (config != null && _bringsLdflags(config, label)) {
        final ldflags = _Item(_localLabel('${inherited.key}$ldflagsSuffix'));
        rule.list('deps').addUnique(inherited.value, ldflags);
      }
    }
  }

  /// action("x") becomes a `gn_action` (build_defs/gn): the script
  /// runs once with GN's arguments, in which `rebase_path(f, root_build_dir)`
  /// results become the rule's path tokens -- `$(execpath label)` for a
  /// source file, `$(src dir)` for a source directory, `$(gen path)` for
  /// anything under `$target_gen_dir`. Outputs are declared relative to the
  /// package, which is where GN's `$target_gen_dir` puts them. A file the
  /// arguments name that GN never declared as an input is declared here:
  /// the sandbox holds declared inputs only.
  void _convertAction(GnTarget target) {
    // An action known by its script (dart_pkg.py) is a macro invocation,
    // its variables the macro's arguments.
    final List<GnValue>? scriptItems = target.variables['script']?.unconditionalItems;
    if (scriptItems != null && scriptItems.length == 1 && scriptItems.single is GnStringValue) {
      final String script = (scriptItems.single as GnStringValue).value;
      final TemplateMapping? byScript =
          scriptMappings[script.startsWith('//')
              ? script
              : _normalized('$gnPackage/$script', target.location)];
      if (byScript != null) {
        _convertTemplate(target, byScript);
        return;
      }
    }
    _use('//build_defs/gn:gn_action.bzl', 'gn_action');
    final rule = _Rule('gn_action', target.name, target.comments);
    final GnVariable? args = target.variables['args'];
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'script':
          final List<GnValue>? items = variable.unconditionalItems;
          if (items == null || items.length != 1 || items.single is! GnStringValue) {
            throw GnError(variable.assignments.first.location, 'script must be one plain string');
          }
          final String script = (items.single as GnStringValue).value;
          rule.scalars['script'] = '"${_filePath(script, variable.assignments.first.location)}"';
          // What the script imports beside itself, for the sandbox.
          for (final String label in scriptInputs[_gnPath(script)] ?? const <String>[]) {
            rule.list('inputs').addUnique(Condition.always, _Item(_localLabel(label)));
          }
          // What it reads outside its inputs, in the action's key; and the
          // programs it runs that are none of its inputs: among the
          // action's tools, each one's path in the environment.
          final entries = <String, String>{
            for (final MapEntry<String, String> entry
                in (scriptEnvironment[_gnPath(script)] ?? const <String, String>{}).entries)
              entry.key: _constantSymbol(entry.value),
          };
          for (final MapEntry<String, ScriptTool> entry
              in (scriptTools[_gnPath(script)] ?? const <String, ScriptTool>{}).entries) {
            final ScriptTool tool = entry.value;
            final String repository = tool.repository.symbol;
            _use(tool.repository.file, repository);
            entries[entry.key] = '"\$(execpath " + $repository + "${tool.target})"';
            for (final file in <String>[tool.target, ...tool.files]) {
              rule
                  .list('tools')
                  .addUnique(
                    Condition.always,
                    _Item('$repository + "$file"', quoted: false, expression: true),
                  );
            }
          }
          if (entries.isNotEmpty) {
            final List<String> names = entries.keys.toList()..sort();
            rule.scalars['env'] = names.length == 1
                ? '{${_starlarkString(names.single)}: ${entries[names.single]}}'
                : '{\n${names.map((String name) => '        ${_starlarkString(name)}: ${entries[name]},\n').join()}    }';
          }
        case 'sources':
          _actionFilesInto(rule, 'srcs', variable, target);
        case 'inputs':
          _actionFilesInto(rule, 'inputs', variable, target);
        case 'outputs':
          _outputsInto(rule, variable, target);
        case 'args':
          break; // After the inputs, which it may add to.
        case 'deps':
        case 'public_deps':
          _actionDepsInto(rule, variable, target);
        case 'testonly':
          _scalar(rule, 'testonly', variable);
        case 'depfile':
        case 'pool':
          // The sandbox declares every input; pools are a scheduling matter.
          break;
        case 'data':
          // `data = outputs` (the validation layers' JSON manifest): the
          // outputs are the action's files already, which a dependent
          // carries; anything else is not converted.
          final List<GnValue>? data = variable.unconditionalItems;
          final List<GnValue>? outputs = target.variables['outputs']?.unconditionalItems;
          if (data == null || outputs == null || !data.every(outputs.contains)) {
            throw GnError(
              variable.assignments.first.location,
              'action variable data is converted only as a subset of the outputs',
            );
          }
        case 'response_file_contents':
          break; // With the arguments, whose kind of list it is (below).
        case 'public_configs':
          // For the targets that depend on the action, which take them with
          // its outputs (_actionPublicConfigsInto).
          break;
        case 'data_deps' || 'metadata' || 'assert_no_deps' || 'all_dependent_configs':
          throw GnError(
            variable.assignments.first.location,
            'action variable ${variable.name} is not converted yet',
          );
        default:
          // GN refuses an assignment that has no effect, so any other
          // variable of the block is a helper whose value reached the
          // attributes above.
          break;
      }
    }
    // GN's response file: arguments too many for a command line (ANGLE's
    // thousand sources, whose hash versions its program cache), which the
    // rule writes to a file and names where `args` says
    // `{{response_file_name}}`.
    final GnVariable? responseFile = target.variables['response_file_contents'];
    if (responseFile != null) {
      _argsInto(rule, responseFile, target, into: 'response_file_contents');
    }
    if (args != null) {
      _argsInto(rule, args, target);
    }
    rules.add(rule);
  }

  /// An action's `deps`: labels, except that one with a toolchain the
  /// mapping knows as a platform ([toolchainPlatforms]: the validation
  /// layer's `($apilevel26_toolchain)`) is a `platform_deps` entry, built
  /// for that platform by the rule's transition, with the toolchain's
  /// directory of the build directory on record (`platform_build_dir`),
  /// where its outputs sit; one action builds for one such platform.
  void _actionDepsInto(_Rule rule, GnVariable variable, GnTarget target) {
    _forEachItem(variable, into: rule.list('deps'), (_Element e) {
      final String gnLabel = _string(e);
      final int paren = gnLabel.indexOf('(');
      final String toolchain = paren > 0 && gnLabel.endsWith(')')
          ? gnLabel.substring(paren + 1, gnLabel.length - 1)
          : '';
      final String? platform = toolchainPlatforms[toolchain];
      if (platform == null) {
        final String label = bazelLabel(
          gnLabel,
          package: gnPackage,
          location: e.assignment.location,
        );
        rule.list('deps').addUnique(e.condition, _item(_localLabel(label), e));
        return;
      }
      final platformText = '"${_localLabel(platform)}"';
      final String? before = rule.scalars['platform'];
      if (before != null && before != platformText) {
        throw GnError(
          e.assignment.location,
          'the deps of ${target.name} name two toolchains ($before, $platformText); one platform per action',
        );
      }
      rule.scalars['platform'] = platformText;
      rule.scalars['platform_build_dir'] = '"${toolchainDirectories[toolchain]!}"';
      final String label = bazelLabel(
        _withoutToolchain(gnLabel),
        package: gnPackage,
        location: e.assignment.location,
      );
      rule.list('platform_deps').addUnique(e.condition, _item(_localLabel(label), e));
    });
  }

  /// An action's `sources` or `inputs` into [attribute]: files, the outputs
  /// of another target (`sources += get_target_outputs(":gen")`) as the
  /// target itself, a file of the generated tree that a target the
  /// converter sees writes (the Metal shaders' `.air` file, the next
  /// action's source) as that target too, and a file of the build
  /// directory (`inputs = [ "$root_build_dir/libflutter.so" ]`) as its path
  /// under it in `build_inputs`, for the rule to find among what the deps
  /// place there.
  void _actionFilesInto(_Rule rule, String attribute, GnVariable variable, GnTarget target) {
    _forEachItem(variable, into: rule.list(attribute), (_Element e) {
      if (e.value case GnTargetOutputsValue(:final String label, :final List<String> patterns)) {
        if (patterns.isNotEmpty) {
          throw GnError(e.assignment.location, 'filtered outputs of $label in ${variable.name}');
        }
        rule
            .list(attribute)
            .addUnique(
              e.condition,
              _item(
                _localLabel(bazelLabel(label, package: gnPackage, location: e.assignment.location)),
                e,
              ),
            );
        return;
      }
      for (final _Element element in _enumeratedElements(e)) {
        final String raw = _rawString(element);
        final String path = raw.contains(rebasedPathMarker) ? _unmarked(raw) : _string(element);
        if (path.contains(rebasedPathMarker)) {
          throw GnError(e.assignment.location, 'a rebased path inside a file name: $raw');
        }
        if (path.startsWith('$buildDirRoot/')) {
          rule
              .list('build_inputs')
              .addUnique(
                element.condition,
                _item(path.substring(buildDirRoot.length + 1), element),
              );
          continue;
        }
        // gn_action declares its outputs by path, not as labels: the
        // action that writes the file is what a rule can name.
        final String? producer = path.startsWith('$genDirRoot/')
            ? _producedOutputLabel(path, target, e.assignment.location, actionItself: true)
            : null;
        rule
            .list(attribute)
            .addUnique(
              element.condition,
              _item(producer ?? _filePath(path, e.assignment.location), element),
            );
      }
    });
  }

  /// An action's outputs. GN requires them under the build directory: one
  /// under `$target_gen_dir` is `outputs`, relative to the package, where
  /// the rule declares it; one elsewhere under the build directory (the
  /// embedding's jars at its root) is `build_outputs`, as its path under
  /// the build directory. A name around an enumerated variable
  /// (`flutter_embedding_$flutter_runtime_mode.jar`) is one per value.
  void _outputsInto(
    _Rule rule,
    GnVariable variable,
    GnTarget target, {
    String attribute = 'outputs',
  }) {
    final genDir = '$genDirRoot${gnPackage.substring(1)}/';
    _forEachItem(variable, into: rule.list(attribute), (_Element e) {
      for (final _Element element in _enumeratedElements(e)) {
        // A path around a constant (the Maven tree's, with the engine
        // version in it): an expression, its first literal part placing it.
        if (_isConstantString(element.value)) {
          final expanded = element.value as GnExpandedString;
          final GnValue first = expanded.parts.first;
          final String head = first is GnStringValue ? first.value : '';
          final String? under = head.startsWith(genDir)
              ? genDir
              : head.startsWith('$buildDirRoot/')
              ? '$buildDirRoot/'
              : null;
          if (under == null) {
            throw GnError(
              e.assignment.location,
              'output $expanded of ${target.name} is neither under its target_gen_dir nor under the build directory',
            );
          }
          final stripped = GnExpandedString(<GnValue>[
            GnStringValue(head.substring(under.length)),
            ...expanded.parts.sublist(1),
          ]);
          rule
              .list(under == genDir ? attribute : 'build_outputs')
              .addUnique(
                element.condition,
                _item(
                  _constantExpression(stripped, element),
                  element,
                  quoted: false,
                  expression: true,
                ),
              );
          continue;
        }
        final String path = _string(element);
        if (path.startsWith(genDir)) {
          // A directory output (the javadoc tree) is declared as one.
          final String under = path.substring(genDir.length);
          final bool directory =
              actionDirectoryOutputs['$gnPackage:${target.name}']?.contains(under) ?? false;
          rule
              .list(directory ? 'output_dirs' : attribute)
              .addUnique(element.condition, _item(under, element));
        } else if (path.startsWith('$buildDirRoot/')) {
          // A directory output under the build directory itself (the
          // sky_engine package copied for release) is declared as one.
          final String under = path.substring(buildDirRoot.length + 1);
          final bool directory =
              actionDirectoryOutputs['$gnPackage:${target.name}']?.contains(under) ?? false;
          rule
              .list(directory ? 'build_output_dirs' : 'build_outputs')
              .addUnique(element.condition, _item(under, element));
        } else {
          throw GnError(
            e.assignment.location,
            'output $path of ${target.name} is neither under its target_gen_dir nor under the build directory',
          );
        }
      }
    });
  }

  /// [element] with a value around an enumerated variable spelled out, one
  /// element per value under that value's condition ([_enumerated]); any
  /// other element is itself.
  List<_Element> _enumeratedElements(_Element element) {
    return <_Element>[
      for (final GnScalarCase scalarCase in _enumerated(<GnScalarCase>[
        GnScalarCase(element.condition, element.value, element.assignment),
      ], element.assignment.location))
        _Element(scalarCase.condition, scalarCase.value, element.assignment, element.comments),
    ];
  }

  /// An action's `args`, with each rebased path replaced by the rule's token
  /// for it, and an argument around an enumerated variable
  /// (`flutter_runtime_mode`, or `"--mode=$flutter_runtime_mode"`) spelled
  /// out as one argument per value under that value's condition
  /// ([_enumeratedElements]).
  void _argsInto(_Rule rule, GnVariable variable, GnTarget target, {String into = 'args'}) {
    final _ListAttribute attribute = rule.list(into);
    // The files named already, under any condition (the whole file's
    // condition, which the target's platform carries, goes at the layout).
    final declared = <String>{
      for (final String list in <String>['srcs', 'inputs', 'tools'])
        for (final _Item item in rule.list(list).items) item.text,
    };
    _forEachItem(variable, into: attribute, (_Element e) {
      // The outputs of a target (`args += rebase_path(sources,
      // root_build_dir)` with the generated sources among them): the
      // target's file, which must be one.
      if (e.value case GnTargetOutputPathsValue(:final String label, base: '')) {
        final String local = _localLabel(
          bazelLabel(label, package: gnPackage, location: e.assignment.location),
        );
        attribute.add(e.condition, _item('\$(execpath $local)', e));
        return;
      }
      for (final _Element element in _enumeratedElements(e)) {
        // A bare variable the Bazel side keeps as a constant (version.gni's
        // engine_version, content_hash): the constant, as an expression.
        if (element.value case GnReference(:final String name)
            when referenceConstants.containsKey(name)) {
          attribute.add(
            element.condition,
            _item(_constant(name, element), element, quoted: false, expression: true),
          );
          continue;
        }
        // An argument around a constant (a Maven path with the engine
        // version in it): an expression. A rebased path among its parts
        // must be a build-directory path, whose token wraps the constants.
        if (_isConstantString(element.value)) {
          final expanded = element.value as GnExpandedString;
          final parts = <GnValue>[];
          var inPath = false;
          for (final GnValue part in expanded.parts) {
            if (part is! GnStringValue) {
              parts.add(part);
              continue;
            }
            final out = StringBuffer();
            final List<String> pieces = part.value.split(rebasedPathMarker);
            for (var i = 0; i < pieces.length; i++) {
              if (i > 0) {
                inPath = !inPath;
                if (inPath) {
                  if (pieces[i] == buildDirRoot) {
                    out.write(r'$(built .');
                    continue;
                  }
                  if (!pieces[i].startsWith('$buildDirRoot/')) {
                    throw GnError(
                      e.assignment.location,
                      'a rebased path around a constant must be in the build directory: $expanded',
                    );
                  }
                  out.write('\$(built ${pieces[i].substring(buildDirRoot.length + 1)}');
                  continue;
                }
                out.write(')');
              }
              out.write(pieces[i]);
            }
            parts.add(GnStringValue(out.toString()));
          }
          if (inPath) {
            throw GnError(e.assignment.location, 'unbalanced rebased path in argument $expanded');
          }
          attribute.add(
            element.condition,
            _item(
              _constantExpression(GnExpandedString(parts), element),
              element,
              quoted: false,
              expression: true,
            ),
          );
          continue;
        }
        final String text = _rawString(element);
        final List<String> parts = text.split(rebasedPathMarker);
        if (parts.length.isEven) {
          throw GnError(e.assignment.location, 'unbalanced rebased path in argument $text');
        }
        final out = StringBuffer();
        for (var i = 0; i < parts.length; i++) {
          if (i.isEven) {
            out.write(parts[i]);
            continue;
          }
          out.write(_pathToken(parts[i], e.assignment.location, rule, declared, target));
        }
        attribute.add(element.condition, _item(out.toString(), element));
      }
    });
  }

  /// The rule's token for the absolute GN path [path] named by a
  /// `rebase_path(..., root_build_dir)`.
  String _pathToken(
    String path,
    GnLocation location,
    _Rule rule,
    Set<String> declared,
    GnTarget target,
  ) {
    if (path.startsWith('$genDirRoot/')) {
      final String? relative = layout.relativePath('//${path.substring(genDirRoot.length + 1)}');
      if (relative == null) {
        throw GnError(location, 'generated path $path is outside the output repository');
      }
      return '\$(gen $relative)';
    }
    if (path == buildDirRoot) {
      // The build directory itself (`rebase_path(root_build_dir,
      // root_build_dir)`, a script's output directory): where the action's
      // build outputs are declared.
      return r'$(built .)';
    }
    if (path.startsWith('$buildDirRoot/')) {
      // A file of the build directory: one of the action's own build
      // outputs, or one the deps place there, which the rule finds by the
      // path.
      return '\$(built ${path.substring(buildDirRoot.length + 1)})';
    }
    // A directory may be written with a trailing slash (`"$dir/layers/"`).
    final String bare = path.length > 2 && path.endsWith('/')
        ? path.substring(0, path.length - 1)
        : path;
    final String file = _filePath(bare, location);
    final bool isDirectory = switch (tree) {
      final GnSourceTree t => _isDirectory(t, bare, file, location),
      null => !declared.contains(file),
    };
    if (isDirectory) {
      // A directory of another repository (the embedding's dependency jars
      // in @android_embedding_dependencies): its label, which the rule
      // resolves to the repository's place in the execution root.
      if (file.startsWith('@')) {
        return '\$(src $file)';
      }
      // The directory relative to the output repository's root: as the
      // layout places it, or, for a synced tree's repository whose files
      // the label table names (`@vulkan_validation_layers//:layers`), as
      // the label's path.
      final ownRepository = '${layout.repository}//:';
      final String? relative;
      if (!file.startsWith('@') && !file.startsWith('//')) {
        // Relative to this package.
        relative = file == '.'
            ? package.package
            : package.package.isEmpty
            ? file
            : '${package.package}/$file';
      } else if (file.startsWith(ownRepository) && layout.repository.isNotEmpty) {
        relative = file.substring(ownRepository.length);
      } else {
        relative = layout.relativePath(bare);
      }
      if (relative == null) {
        throw GnError(location, 'directory $path is outside the output repository');
      }
      return '\$(src $relative)';
    }
    if (!declared.contains(file)) {
      // A program the script runs (javac) is a tool, with what it loads.
      final List<String>? runtime = toolRuntimes[file];
      final list = runtime == null ? 'inputs' : 'tools';
      rule.list(list).addUnique(Condition.always, _Item(file));
      for (final String label in runtime ?? const <String>[]) {
        rule.list(list).addUnique(Condition.always, _Item(label));
      }
      declared.add(file);
    }
    final label = file.startsWith('//') || file.startsWith('@') ? file : ':$file';
    return '\$(execpath $label)';
  }

  /// Whether [path], which an action's arguments name and [_filePath] has
  /// as [file], is a directory.
  ///
  /// The checkout says so for a path of the repository the file is
  /// generated into: every checkout that generates it has those. A path
  /// with another repository's label (`@repo//:path`) is a directory when
  /// [repositoryDirectories] names it, and only then -- the same on a host
  /// whose checkout lacks that repository's tree, where there is nothing
  /// to ask. Where the checkout has the path, the two have to agree.
  bool _isDirectory(GnSourceTree tree, String path, String file, GnLocation location) {
    final FileSystemEntityType type = FileSystemEntity.typeSync(tree.resolve(path));
    if (!file.startsWith('@')) {
      return type == FileSystemEntityType.directory;
    }
    final bool named = repositoryDirectories.contains(file);
    if (named && type == FileSystemEntityType.file) {
      throw GnError(
        location,
        '$path is a file, and repositoryDirectories (bazel_mapping.dart) names $file a directory',
      );
    }
    if (!named && type == FileSystemEntityType.directory) {
      throw GnError(
        location,
        '$path is a directory of another repository: name $file in repositoryDirectories '
        '(bazel_mapping.dart), or a host whose checkout lacks the tree takes it for a file '
        'and generates another BUILD file',
      );
    }
    return named;
  }

  /// The engine's test executables are testonly and named `*tests`
  /// (`fml_unittests`, `display_list_rendertests`); testonly benchmarks and
  /// tools stay binaries -- but for the benchmarks run_tests.py runs
  /// ([benchmarkRuns]), which are tests tagged `benchmark` and `manual`.
  static bool _isTest(GnTarget target) => isTestTarget(target);

  /// An `executable()` with `output_extension = "js"`: a link in a wasm
  /// toolchain (CanvasKit's), converted through [wasmExecutableRule]'s
  /// mapping.
  static bool _isWasmExecutable(GnTarget target) {
    final List<GnValue>? items = target.variables['output_extension']?.unconditionalItems;
    return items != null &&
        items.length == 1 &&
        items.single is GnStringValue &&
        (items.single as GnStringValue).value == 'js';
  }

  /// A known template becomes a call of its Bazel macro, with the arguments
  /// the mapping names translated by kind (see [TemplateMapping.arguments]).
  void _convertTemplate(GnTarget target, TemplateMapping template) {
    _use(template.bzl, template.symbol);
    final rule = _Rule(template.symbol, target.name, target.comments);
    for (final GnVariable variable in target.variables.values) {
      final TemplateArgument? argument = template.arguments[variable.name];
      if (argument == null) {
        // A variable the block itself read, and the mapping does not name,
        // is the block's helper (`exe = ""`, then `"gen_snapshot$exe"`); one
        // nothing read must be an argument the mapping lacks.
        if (_ignoredVariables.contains(variable.name) ||
            target.readVariables.contains(variable.name)) {
          continue;
        }
        throw GnError(
          variable.assignments.first.location,
          '${target.rule}() argument ${variable.name} is not handled by the ${template.symbol} macro mapping',
        );
      }
      switch (argument.kind) {
        case TemplateArgumentKind.files:
          _filesInto(rule.list(argument.attribute), _withoutTargetOutputs(variable));
          final Map<String, List<String>> targets = _targetOutputs(variable);
          if (targets.isNotEmpty) {
            rule.scalars['${argument.attribute}_targets'] = _dictText(targets);
          }
        case TemplateArgumentKind.labels:
          _labelsInto(rule.list(argument.attribute), variable, target);
        case TemplateArgumentKind.configs:
          _forEachItem(variable, into: rule.list(argument.attribute), (_Element e) {
            final String config = _string(e);
            final String label;
            if (config.startsWith(':')) {
              if (!localConfigs.containsKey(config.substring(1))) {
                throw GnError(e.assignment.location, 'unknown local config $config');
              }
              label = config;
            } else {
              final ConfigEffect? effect = configEffects[_gnLabel(config)];
              if (effect is! ConfigDependency) {
                throw GnError(
                  e.assignment.location,
                  'config $config has no Bazel dependency mapping for a ${template.symbol} macro',
                );
              }
              label = _localLabel(effect.label);
            }
            rule.list(argument.attribute).addUnique(e.condition, _item(label, e));
          });
        case TemplateArgumentKind.file:
          final String? file = _singleString(variable);
          if (file == null) {
            throw GnError(variable.assignments.first.location, '${variable.name} has no value');
          }
          rule.scalars[argument.attribute] =
              '"${_filePath(file, variable.assignments.first.location)}"';
        case TemplateArgumentKind.scalar:
          _scalar(rule, argument.attribute, variable);
        case TemplateArgumentKind.strings:
          _stringsInto(rule.list(argument.attribute), variable);
        case TemplateArgumentKind.actionArgs:
          _argsInto(rule, variable, target);
        case TemplateArgumentKind.pathStrings:
          _pathStringsInto(rule, argument, variable);
        case TemplateArgumentKind.scope:
          rule.scalars[argument.attribute] = _scopeText(variable);
        case TemplateArgumentKind.pathString:
          final String? text = _singleString(variable);
          if (text == null) {
            throw GnError(variable.assignments.first.location, '${variable.name} has no value');
          }
          rule.scalars[argument.attribute] = _starlarkString(
            _withPathTokens(text, variable.assignments.first.location, rule, target),
          );
        case TemplateArgumentKind.ignored:
          break;
        case TemplateArgumentKind.archiveEntries:
          final String entries = _archiveEntriesText(variable, target, rule);
          if (entries.isNotEmpty) {
            rule.scalars[argument.attribute] = entries;
          }
        case TemplateArgumentKind.package:
          final String? directory = _singleString(variable);
          if (directory == null) {
            throw GnError(variable.assignments.first.location, '${variable.name} has no value');
          }
          rule.scalars[argument.attribute] =
              '"${_packageLabel(directory, variable.assignments.first.location)}"';
        case TemplateArgumentKind.sourceDirectory:
          _sourceDirectoryInto(rule, argument, variable);
        case TemplateArgumentKind.directory:
          // The package's own directory, which the macro globs itself; any
          // other is a directorySources directory, its files in `inputs`.
          if (_singleString(variable) == '.') {
            rule.scalars[argument.attribute] = _starlarkString('.');
          } else {
            _sourceDirectoryInto(rule, argument, variable);
          }
        case TemplateArgumentKind.buildPath:
          rule.scalars[argument.attribute] = _buildPathText(rule, variable);
        case TemplateArgumentKind.builtFile:
          // A target's output: the one `get_target_outputs()` item, which
          // the evaluator keeps for `[0]` of the outputs (the copied
          // dylib); else the path, as buildPath has it.
          final Map<String, List<String>> targets = _targetOutputs(variable);
          if (targets.isNotEmpty) {
            final MapEntry<String, List<String>> target = targets.entries.single;
            if (target.value.isNotEmpty) {
              throw GnError(
                variable.assignments.first.location,
                '${variable.name} is a filtered get_target_outputs(), not one output',
              );
            }
            rule.scalars['${argument.attribute}_target'] = '"${target.key}"';
          } else {
            rule.scalars[argument.attribute] = _buildPathText(rule, variable);
          }
      }
      // An argument the macro applies only under a predicate (the GLES
      // exclusions, under impeller_enable_opengles): items under a condition
      // that predicate implies are unconditional there, which keeps the
      // list a list for the macro to inspect in Starlark.
      final String? appliedUnder = argument.appliedUnder;
      final _ListAttribute? list = rule.lists[argument.attribute];
      if (appliedUnder != null && list != null) {
        _dropImplied(list, ConditionVariable(appliedUnder));
      }
    }
    if (template.compiles) {
      _templateCoptsInto(rule, target);
    }
    // What GN discovers after the fact (templateAttributeOverrides).
    templateAttributeOverrides['$gnPackage:${target.name}']?.forEach((
      String attribute,
      String text,
    ) {
      rule.scalars[attribute] = text;
    });
    rules.add(rule);
  }

  /// The compiler options a cc rule gets ([_convertCcTarget]), for a macro
  /// that compiles the target's sources itself ([TemplateMapping.compiles]:
  /// the wasm links): the invocation's own cflags ahead, as GN orders them;
  /// then the copts constant its configs amount to -- the invocation writes
  /// none (a wasm_lib's are the template's own), so chromium_code holds and
  /// the question is //flutter:config, by [_isEngineCode]; then what its
  /// dependencies' public configs hand it. GN's wasm compiles get no
  /// chromium_code defines (FLUTTER_LOCAL_DEFINES is empty there), so the
  /// defines attribute is left as the invocation wrote it.
  void _templateCoptsInto(_Rule rule, GnTarget target) {
    // The invocation's unconditional cflags come out of the ordered
    // sequence (they lead, outside any select()) and go back in front once
    // the constant and the forwarded flags are in, as _convertCcTarget lays
    // a cc rule's own flags.
    final _ListAttribute copts = rule.list('copts');
    final own = List<_Item>.of(copts.always);
    copts.always.clear();
    copts.sequence.removeWhere(((Condition, _Item) entry) => entry.$1 == Condition.always);
    final constant = _isEngineCode(target) ? 'FLUTTER_COPTS' : 'CHROMIUM_CODE_COPTS';
    _use('//build_defs/cc:copts.bzl', constant);
    copts.always.add(_Item(constant, quoted: false));
    for (final name in const <String>['deps', 'public_deps']) {
      final GnVariable? deps = target.variables[name];
      if (deps != null) {
        _propagatedFlagsInto(rule, deps, byLanguage: false);
      }
    }
    copts.always.insertAll(0, own);
  }

  /// A zip_bundle's `files` -- `{ source, destination }` scopes -- as the
  /// macro's dictionary of destination to the label of the file placed
  /// there: the unconditional entries as a literal, those under a condition
  /// in a `select()` joined to it with `|` (Bazel merges the dictionaries;
  /// a condition that does not hold adds nothing). A source under the build
  /// directory is the output of a target ([_buildOutputLabel]); any other
  /// is a source file.
  String _archiveEntriesText(GnVariable variable, GnTarget target, _Rule rule) {
    // An archive of one directory of the build directory (the web SDK's:
    // every entry an output under flutter_web_sdk at its path below it,
    // `rebase_path(source, "$root_build_dir/flutter_web_sdk")`) is one
    // build_directory_tree over the bundle's deps, whose closure places the
    // files -- GN's own source of the list.
    final String? under = _archiveDirectory(variable);
    if (under != null) {
      _use(templateMappings['zip_bundle']!.bzl, 'build_directory_tree');
      final name = '${target.name}_tree';
      final tree = _Rule('build_directory_tree', name, <String>[
        '# `${variable.name}`: what the deps place under $under in the build directory, at',
        '# its path below it.',
      ])..scalars['under'] = _starlarkString(under);
      final GnVariable? deps = target.variables['deps'];
      if (deps != null) {
        _labelsInto(tree.list('srcs'), deps, target);
      }
      rules.add(tree);
      rule.list('trees').add(Condition.always, _Item(':$name'));
      return '';
    }
    final always = <String, String>{};
    final conditional = <Condition, Map<String, String>>{};
    // The entries whose source is an output of the build, with its path
    // under the build directory (the rule's `sources`: where ninja's build
    // of the archive leaves the file, and an install lays it).
    final alwaysSources = <String, String>{};
    final conditionalSources = <Condition, Map<String, String>>{};
    for (final GnListItem item in variable.liveItems) {
      final GnLocation location = item.assignment.location;
      final GnValue value = item.value;
      if (value is! GnScopeValue) {
        throw GnError(
          location,
          'an entry of ${variable.name} is $value, not a { source, destination } scope',
        );
      }
      // Every output of a copy at its build-directory path (the GTK bundle:
      // `foreach(source, get_target_outputs(":publish_headers_linux"))` with
      // `destination = rebase_path(source, root_build_dir)`): a zip_tree of
      // the copy's files, rooted so that each lands where the copy's output
      // pattern puts it.
      final GnValue? sourceValue = value.variables['source']?.unconditionalItems?.singleOrNull;
      final GnValue? destinationValue =
          value.variables['destination']?.unconditionalItems?.singleOrNull;
      // The one output of an action of this file at a destination of its
      // own (the javadoc tree at the archive's root: `source =
      // javadoc_dir[0]`, `destination = "/"`): the action, whose file it
      // is; the file's build-directory path from the action's outputs. (A
      // copy's outputs, one per source, are the tree below.)
      if (sourceValue is GnTargetOutputsValue &&
          sourceValue.patterns.isEmpty &&
          destinationValue is GnStringValue &&
          _singleActionOutput(sourceValue.label) != null) {
        final String gnLabel = sourceValue.label;
        final String output = _singleActionOutput(gnLabel)!;
        final String at = destinationValue.value;
        final Map<String, String> entries = item.condition == Condition.always
            ? always
            : conditional.putIfAbsent(item.condition, () => <String, String>{});
        if (entries.containsKey(at)) {
          throw GnError(location, 'two entries of ${variable.name} go to $at');
        }
        entries[at] = _localLabel(bazelLabel(gnLabel, package: gnPackage, location: location));
        final Map<String, String> sources = item.condition == Condition.always
            ? alwaysSources
            : conditionalSources.putIfAbsent(item.condition, () => <String, String>{});
        sources[at] = _buildDirectoryPath(output, location);
        continue;
      }
      if (sourceValue is GnTargetOutputsValue || destinationValue is GnTargetOutputPathsValue) {
        if (sourceValue is! GnTargetOutputsValue ||
            destinationValue is! GnTargetOutputPathsValue ||
            sourceValue.label != destinationValue.label) {
          throw GnError(
            location,
            "an entry over a target's outputs must place each at its build-directory path "
            '(destination = rebase_path(source, root_build_dir))',
          );
        }
        _use(templateMappings['zip_bundle']!.bzl, 'zip_tree');
        final String gnLabel = sourceValue.label;
        final name = '${target.name}_${gnLabel.substring(gnLabel.indexOf(':') + 1)}';
        final tree = _Rule('zip_tree', name, const <String>[])
          ..scalars['root'] = _starlarkString(_copyTreeRoot(gnLabel, location))
          ..scalars['destination'] = '""';
        tree
            .list('srcs')
            .add(
              Condition.always,
              _Item(_localLabel(bazelLabel(gnLabel, package: gnPackage, location: location))),
            );
        rules.add(tree);
        rule.list('trees').add(item.condition, _Item(':$name'));
        continue;
      }
      // A destination (or source) that varies with a condition -- GN's
      // `"${path_prefix}platform_strong.dill"` with the prefix set under the
      // release mode -- is an entry per case, each under its condition.
      for (final GnScalarCase source in _scopeMember(value, 'source', location)) {
        for (final GnScalarCase destination in _scopeMember(value, 'destination', location)) {
          final Condition condition = item.condition
              .and(source.condition)
              .and(destination.condition);
          if (condition == Condition.never) {
            continue;
          }
          // A source written as `rebase_path("$root_out_dir/...")` (the Android
          // shell's archive of the host gen_snapshot) is the path itself.
          final String path = _unmarked((source.value as GnStringValue).value);
          final String at = (destination.value as GnStringValue).value;
          // A directory: a zip_tree of its files, named after the bundle
          // and the destination, in the bundle's `trees`.
          final DirectorySource? directory =
              directorySources[path.startsWith('//')
                  ? path
                  : _normalized('$gnPackage/$path', location)];
          if (directory != null) {
            _use(templateMappings['zip_bundle']!.bzl, 'zip_tree');
            final name = '${target.name}_${at.isEmpty ? 'tree' : at.replaceAll('/', '_')}';
            final tree = _Rule('zip_tree', name, const <String>[])
              ..scalars['root'] = _starlarkString(directory.root)
              ..scalars['destination'] = _starlarkString(at);
            tree.list('srcs').add(Condition.always, _Item(_localLabel(directory.label)));
            rules.add(tree);
            rule.list('trees').add(condition, _Item(':$name'));
            continue;
          }
          final bool built = path.startsWith('$buildDirRoot/') || path.startsWith('$genDirRoot/');
          final String label = built
              ? _buildOutputLabel(path, target, location)
              : _filePath(path, location);
          final Map<String, String> entries = condition == Condition.always
              ? always
              : conditional.putIfAbsent(condition, () => <String, String>{});
          if (entries.containsKey(at)) {
            throw GnError(location, 'two entries of ${variable.name} go to $at');
          }
          entries[at] = label;
          if (built) {
            final Map<String, String> sources = condition == Condition.always
                ? alwaysSources
                : conditionalSources.putIfAbsent(condition, () => <String, String>{});
            sources[at] = _buildDirectoryPath(_unmarked(path), location);
          }
        }
      }
    }
    if (always.isEmpty && conditional.isEmpty) {
      return '';
    }
    if (alwaysSources.isNotEmpty || conditionalSources.isNotEmpty) {
      rule.scalars['sources'] = _entryDictText(alwaysSources, conditionalSources, variable, rule);
    }
    return _entryDictText(always, conditional, variable, rule);
  }

  /// A dictionary attribute of entries by destination: the unconditional
  /// ones as a literal, those under a condition in a `select()` joined to
  /// it with `|` (Bazel merges the dictionaries; a condition that does not
  /// hold adds nothing).
  String _entryDictText(
    Map<String, String> always,
    Map<Condition, Map<String, String>> conditional,
    GnVariable variable,
    _Rule rule,
  ) {
    // One select() per set of settings: entries under a setting and entries
    // under its negation (the patched SDK's two layouts, by the release
    // mode) are the two branches of one.
    final selects = <String, _EntrySelect>{};
    for (final MapEntry<Condition, Map<String, String>> group in conditional.entries) {
      final _SelectKeys keys = _selectKeys(
        group.key,
        rule,
        variable.assignments.first.location,
        () => 'of an entry of ${variable.name}',
      );
      final _EntrySelect entry = selects.putIfAbsent(
        keys.settings.join(' '),
        () => _EntrySelect(keys.settings),
      );
      (keys.negated ? entry.otherwise : entry.held).addAll(group.value);
    }
    final parts = <String>[if (always.isNotEmpty || selects.isEmpty) _stringDictText(always)];
    for (final _EntrySelect select in selects.values) {
      final out = StringBuffer('select({\n');
      for (final String setting in select.settings) {
        out.write(
          '        ${_starlarkString(setting)}: ${_stringDictText(select.held, indent: 8)},\n',
        );
      }
      out.write(
        '        "//conditions:default": ${_stringDictText(select.otherwise, indent: 8)},\n',
      );
      out.write('    })');
      parts.add(out.toString());
    }
    return parts.join(' | ');
  }

  /// The directory of the build directory an archive's entries all come
  /// from, at their paths below it -- each entry's destination being
  /// `rebase_path(source, "$root_build_dir/<dir>")` of a source under it,
  /// a target's outputs (symbolic, with that base) or a literal path -- or
  /// null when the entries are not all of that form.
  String? _archiveDirectory(GnVariable variable) {
    String? under;
    var any = false;
    for (final GnListItem item in variable.liveItems) {
      final GnValue value = item.value;
      if (value is! GnScopeValue) {
        return null;
      }
      final GnValue? source = value.variables['source']?.unconditionalItems?.singleOrNull;
      final GnValue? destination = value.variables['destination']?.unconditionalItems?.singleOrNull;
      String base;
      switch ((source, destination)) {
        case (
              GnTargetOutputsValue(label: final String from) ||
                  GnTargetOutputPathsValue(label: final String from, base: ''),
              GnTargetOutputPathsValue(label: final String to, base: final String b),
            )
            when from == to && b.isNotEmpty:
          base = b;
        case (GnStringValue(value: final String path), GnStringValue(value: final String at)):
          final String absolute = _unmarked(path);
          const int start = buildDirRoot.length + 1;
          final int end = absolute.length - at.length - 1;
          if (!absolute.startsWith('$buildDirRoot/') ||
              at.isEmpty ||
              !absolute.endsWith('/$at') ||
              end <= start ||
              buildOutputLabels.containsKey(absolute)) {
            // Not under a directory of the build directory (a file at its
            // root, artifacts.zip's flutter_tester), or a named output
            // (the host toolchain's gen_snapshot under clang_x64/): an entry
            // of its own.
            return null;
          }
          base = absolute.substring(start, end);
        default:
          return null;
      }
      if (under != null && under != base) {
        return null;
      }
      under = base;
      any = true;
    }
    return any ? under : null;
  }

  /// The zip_tree `root` for the outputs of the copy [gnLabel]: a copy whose
  /// outputs are `$root_out_dir/<dir>/{{source_file_part}}` places each
  /// source at `<dir>/<name>` in the build directory, and its Bazel files
  /// are the sources themselves (gn_copy), so the root is the sources'
  /// directory above `<dir>` -- the same for every source, or the shape is
  /// not one a tree can say.
  String _copyTreeRoot(String gnLabel, GnLocation location) {
    final int colon = gnLabel.indexOf(':');
    final String directory = gnLabel.substring(0, colon);
    final String name = gnLabel.substring(colon + 1);
    final GnTarget? copy = directory == gnPackage
        ? localTargets[name]
        : forwarded.targetOf(gnLabel);
    if (copy == null || copy.rule != 'copy') {
      throw GnError(location, '$gnLabel is not a copy() the converter can read');
    }
    // Unconditional within the copy: a file evaluated under a condition
    // (shell/platform/linux under is_linux) has every list under it.
    final List<GnValue>? outputs = copy.variables['outputs']?.itemsWithin(copy.condition);
    final List<GnValue>? sources = copy.variables['sources']?.itemsWithin(copy.condition);
    const prefix = '$buildDirRoot/';
    const suffix = '/{{source_file_part}}';
    final GnValue? output = outputs?.singleOrNull;
    // `<dir>` between the prefix and the suffix, which share no character:
    // a copy into the build root itself has no directory a tree could stand
    // for.
    final String? under =
        output is GnStringValue &&
            output.value.startsWith(prefix) &&
            output.value.endsWith(suffix) &&
            output.value.length > prefix.length + suffix.length
        ? output.value.substring(prefix.length, output.value.length - suffix.length)
        : null;
    if (under == null || sources == null) {
      throw GnError(
        location,
        'the outputs of $gnLabel are not `\$root_out_dir/<dir>/{{source_file_part}}` over its sources',
      );
    }
    String? root;
    for (final GnValue source in sources) {
      if (source is! GnStringValue) {
        throw GnError(location, 'a source of $gnLabel is not a path');
      }
      final String absolute = source.value.startsWith('//')
          ? source.value
          : _normalized('$directory/${source.value}', location);
      final String? relative = layout.relativePath(absolute);
      final tail = '/$under/${p.basename(absolute)}';
      if (relative == null || !relative.endsWith(tail)) {
        throw GnError(
          location,
          '${source.value} of $gnLabel does not lie under a `$under` directory, as its output does',
        );
      }
      final String candidate = relative.substring(0, relative.length - tail.length);
      if (root != null && root != candidate) {
        throw GnError(
          location,
          'the sources of $gnLabel lie under different roots: $root, $candidate',
        );
      }
      root = candidate;
    }
    return root ?? '';
  }

  /// The string [member] of [scope] (`source`, `destination`): its one
  /// value, or one per condition it takes a value under.
  List<GnScalarCase> _scopeMember(GnScopeValue scope, String member, GnLocation location) {
    final GnVariable? variable = scope.variables[member];
    if (variable == null || variable.isList) {
      throw GnError(location, 'the scope has no $member string');
    }
    final List<GnScalarCase> cases = _enumerated(variable.cases(location), location);
    if (cases.isEmpty || cases.any((GnScalarCase c) => c.value is! GnStringValue)) {
      throw GnError(location, "the scope's $member is not a string");
    }
    return cases;
  }

  /// Whether `name == "value"` can hold under the assumptions: the value
  /// itself is not assumed otherwise, and for an OS name or a platform name
  /// neither is the OS predicate it asserts (nor, for a platform name, the
  /// CPU).
  bool _assumptionsAllow(String name, String value) {
    final GnValue? assumed = assumptions[name];
    if (assumed is GnStringValue) {
      return assumed.value == value;
    }
    String? osPredicate;
    String? cpu;
    if (name == 'target_os' || name == 'current_os') {
      osPredicate = osNamePredicates[value];
    } else if (name == 'full_target_platform_name') {
      final ({String osPredicate, String cpu})? parts = targetPlatformParts(value);
      osPredicate = parts?.osPredicate;
      cpu = parts?.cpu;
    } else if (name == 'target_cpu') {
      cpu = value;
    }
    if (osPredicate != null && assumptions[osPredicate] == const GnBoolValue(false)) {
      return false;
    }
    if (cpu != null) {
      final GnValue? assumedCpu = assumptions['target_cpu'];
      if (assumedCpu is GnStringValue && assumedCpu.value != cpu) {
        return false;
      }
    }
    return true;
  }

  /// [cases] with every string around a reference to a variable whose
  /// values the mapping enumerates (`flutter_runtime_mode`:
  /// [comparisonSettings]) spelled out, one case per value under the
  /// case's condition and that value's -- `"linux-x64-$flutter_runtime_mode"`
  /// under `flutter_runtime_mode != "debug"` is three cases, one per other
  /// mode -- since a `select()` cannot nest one. Other strings stay as they
  /// are.
  List<GnScalarCase> _enumerated(List<GnScalarCase> cases, GnLocation location) {
    final out = <GnScalarCase>[];
    for (final scalarCase in cases) {
      // The bare variable (`flutter_runtime_mode` as an argument) is the
      // string of just its expansion.
      final GnValue value = switch (scalarCase.value) {
        final GnReference reference when comparisonSettings.containsKey(reference.name) =>
          GnExpandedString(<GnValue>[reference]),
        final GnValue other => other,
      };
      if (value is! GnExpandedString) {
        out.add(scalarCase);
        continue;
      }
      // The enumerated variables among the references; a reference the
      // Bazel side keeps as a constant (engine_version in the Maven tree's
      // paths) stays in the string, for an expression to spell out.
      final names = <String>{
        for (final GnValue part in value.parts)
          if (part is GnReference && comparisonSettings.containsKey(part.name)) part.name,
      };
      final bool others = value.parts.any(
        (GnValue part) =>
            part is GnReference &&
            !comparisonSettings.containsKey(part.name) &&
            !referenceConstants.containsKey(part.name),
      );
      if (names.isEmpty || others) {
        out.add(scalarCase);
        continue;
      }
      // One case per combination of the variables' values -- those the
      // assumptions allow: a platform name whose OS or CPU is assumed away
      // (`wasm-wasm` with target_cpu x64) is no case.
      var combinations = <Map<String, String>>[<String, String>{}];
      for (final name in names) {
        combinations = <Map<String, String>>[
          for (final partial in combinations)
            for (final String option in enumeratedValues[name] ?? comparisonSettings[name]!.keys)
              if (_assumptionsAllow(name, option)) <String, String>{...partial, name: option},
        ];
      }
      for (final bound in combinations) {
        Condition condition = scalarCase.condition;
        for (final MapEntry<String, String> b in bound.entries) {
          condition = condition.and(ConditionComparison(b.key, true, b.value));
        }
        if (condition == Condition.never ||
            _targetCondition.and(condition) == Condition.never ||
            !_toolsGnBuilds(condition)) {
          continue;
        }
        final parts = <GnValue>[];
        for (final GnValue part in value.parts) {
          final GnValue piece = switch (part) {
            GnReference(:final String name) when bound.containsKey(name) => GnStringValue(
              bound[name]!,
            ),
            _ => part,
          };
          if (piece is GnStringValue && parts.isNotEmpty && parts.last is GnStringValue) {
            parts[parts.length - 1] = GnStringValue(
              (parts.last as GnStringValue).value + piece.value,
            );
          } else {
            parts.add(piece);
          }
        }
        final GnValue text = parts.length == 1 && parts.single is GnStringValue
            ? parts.single
            : GnExpandedString(List<GnValue>.unmodifiable(parts));
        out.add(GnScalarCase(condition, text, scalarCase.assignment));
      }
    }
    return out;
  }

  /// Whether a case's condition names an OS and a CPU tools/gn builds
  /// together ([targetPlatformNames]: `darwin-arm64`, never `darwin-arm`).
  /// The expansion over the CPUs is the converter's own device -- GN
  /// evaluates one configuration -- so a pair tools/gn never configures is
  /// no case; a condition naming no OS, or no CPU, is left alone.
  static bool _toolsGnBuilds(Condition condition) {
    final List<Condition> terms = condition is ConditionAnd
        ? condition.terms
        : <Condition>[condition];
    String? os;
    String? cpu;
    for (final term in terms) {
      switch (term) {
        case ConditionVariable(:final String name) when exclusiveOsPredicates.contains(name):
          os = name;
        case ConditionComparison(
          name: 'target_cpu' || 'current_cpu',
          equals: true,
          :final String value,
        ):
          cpu = value;
        default:
          break;
      }
    }
    if (os == null || cpu == null) {
      return true;
    }
    final String platform = switch (os) {
      'is_mac' => 'darwin',
      'is_win' => 'windows',
      _ => os.substring('is_'.length),
    };
    return targetPlatformNames.contains('$platform-$cpu');
  }

  /// Whether [value] is a string around references the Bazel side keeps as
  /// constants (version.gni's engine_version, content_hash) and nothing
  /// else: the Maven tree's paths, which an expression spells out.
  static bool _isConstantString(GnValue value) =>
      value is GnExpandedString &&
      value.parts.every(
        (GnValue part) =>
            part is GnStringValue ||
            part is GnReference && referenceConstants.containsKey(part.name),
      );

  /// A string around constants as a Starlark expression: its literal parts
  /// quoted, the constants as themselves, joined with `+`; a path token
  /// (`$(built ...)`) opened in one literal part and closed in a later one
  /// wraps the constants between ([_argsInto]'s rebased paths).
  String _constantExpression(GnExpandedString value, _Element element, {bool quoted = true}) {
    final pieces = <String>[];
    for (final GnValue part in value.parts) {
      switch (part) {
        case GnStringValue(value: final String text):
          if (text.isNotEmpty) {
            pieces.add(quoted ? _starlarkString(text) : text);
          }
        case GnReference(:final String name):
          pieces.add(_constant(name, element));
        default:
          throw GnError(element.assignment.location, 'unexpected $part in a string');
      }
    }
    return pieces.join(' + ');
  }

  /// The one plain output of an action of this file (`:gen_android_javadoc`'s
  /// javadoc tree), or null for anything else: a target of another file, a
  /// copy, an action of several outputs or of an output pattern.
  String? _singleActionOutput(String label) {
    final String gnLabel = _gnLabel(label);
    final int colon = gnLabel.lastIndexOf(':');
    if (gnLabel.substring(0, colon) != gnPackage) {
      return null;
    }
    final GnTarget? producer = localTargets[gnLabel.substring(colon + 1)];
    if (producer == null || producer.rule != 'action') {
      return null;
    }
    final List<GnValue> outputs =
        producer.variables['outputs']?.liveItems.map((GnListItem i) => i.value).toList() ??
        const <GnValue>[];
    if (outputs.length != 1) {
      return null;
    }
    return switch (outputs.single) {
      GnStringValue(:final String value) when !value.contains('{{') => value,
      _ => null,
    };
  }

  /// Whether the build output [path] is the one output of an action of this
  /// file: what a rule that takes a single file can take the action for.
  bool _onlyOutputOfAnAction(String path) => localTargets.values.any((GnTarget producer) {
    if (producer.rule != 'action') {
      return false;
    }
    final List<GnValue> outputs =
        producer.variables['outputs']?.liveItems.map((GnListItem i) => i.value).toList() ??
        const <GnValue>[];
    return outputs.length == 1 &&
        switch (outputs.single) {
          GnStringValue(:final String value) => value == path,
          _ => false,
        };
  });

  /// The label of the target that produces the build output [path]
  /// (`//@out/font-subset`, `//@gen/flutter/lib/snapshot/isolate_snapshot.bin`):
  /// a target of this file, or of another file that [bundle]'s `deps` name,
  /// read through the resolver; else the table of outputs the converter
  /// cannot see produced ([buildOutputLabels]: the wrapped and hand-written
  /// trees). [actionItself] as in [_producedOutputLabel].
  String _buildOutputLabel(
    String path,
    GnTarget bundle,
    GnLocation location, {
    bool actionItself = false,
  }) {
    final String? label = _producedOutputLabel(path, bundle, location, actionItself: actionItself);
    if (label != null) {
      return label;
    }
    final String spelled = path
        .replaceFirst('$genDirRoot/', r'$root_gen_dir/')
        .replaceFirst('$buildDirRoot/', r'$root_out_dir/');
    throw GnError(
      location,
      'no target of this file or of the deps of ${bundle.name} produces $spelled '
      '(buildOutputLabels in bazel_mapping.dart names the outputs of the wrapped trees)',
    );
  }

  /// [_buildOutputLabel], or null when nothing the converter can see
  /// produces [path]. With [actionItself], a file an action writes is the
  /// action, not the file's own label (see [_buildOutputs]).
  String? _producedOutputLabel(
    String path,
    GnTarget bundle,
    GnLocation location, {
    bool actionItself = false,
  }) {
    String? label = _buildOutputs(
      localTargets.values.toList(),
      gnPackage,
      actionItself: actionItself,
    )[path];
    if (label == null) {
      // The bundle's deps in other files, and what a group among them
      // forwards (`//flutter/shell/testing` is a group over flutter_tester).
      final pending = <String>[
        for (final GnListItem dep in bundle.variables['deps']?.liveItems ?? const <GnListItem>[])
          if (dep.value is GnStringValue) _gnLabel((dep.value as GnStringValue).value),
      ];
      final seen = <String>{};
      while (pending.isNotEmpty && label == null) {
        final String gnLabel = pending.removeAt(0);
        final int colon = gnLabel.indexOf(':');
        if (colon < 0 || gnLabel.substring(0, colon) == gnPackage || !seen.add(gnLabel)) {
          continue;
        }
        final String directory = gnLabel.substring(0, colon);
        final GnTarget? target = forwarded.targetOf(gnLabel);
        if (target == null) {
          continue;
        }
        if (target.rule == 'group') {
          for (final name in <String>['deps', 'public_deps']) {
            for (final GnListItem dep
                in target.variables[name]?.liveItems ?? const <GnListItem>[]) {
              if (dep.value is GnStringValue) {
                pending.add(
                  absoluteGnLabel(
                    (dep.value as GnStringValue).value,
                    package: directory,
                    implicitName: true,
                  ),
                );
              }
            }
          }
          continue;
        }
        // The dependency's outputs as its own file would write them (a
        // generated directory with a home in the repository:
        // _rehomedGenPath), which is how this file names them.
        final Map<String, String> outputs = _buildOutputs(
          <GnTarget>[target],
          directory,
          actionItself: actionItself,
        );
        label = outputs[path];
        if (label == null) {
          for (final MapEntry<String, String> output in outputs.entries) {
            if (_rehomedGenPath(output.key, directory) == path) {
              label = output.value;
              break;
            }
          }
        }
      }
    }
    if (label != null) {
      return _localLabel(bazelLabel(label, package: gnPackage, location: location));
    }
    final String? known = buildOutputLabels[path];
    if (known != null) {
      return _localLabel(known);
    }
    return null;
  }

  /// GN's substitution for a source's file name, in a copy's output pattern.
  static const String _sourceFilePart = '{{source_file_part}}';

  /// The build outputs of [targets] (of the GN directory [directory]), each
  /// as the GN label of what produces it: an executable's file is its
  /// `output_name` or name, a shared library's `lib<name>.so` (and the
  /// Apple platforms' `lib<name>.dylib`; on Windows `<name>.dll`, and
  /// beside it what GN's link leaves there, the import library
  /// `<name>.dll.lib` and `<name>.dll.pdb`, each a target of that name
  /// which flutter_shared_library declares), a complete static library's
  /// `lib<name>.a` under its `obj/` directory, and a copy's, an action's or
  /// a generated_file's its `outputs` -- the source itself for a copy that
  /// keeps the file as it is (one that lists its outputs, or one that
  /// names a directory for all of them, `{{source_file_part}}`), the output
  /// file for one that renames or an action that generates. The host's
  /// file names: these files are the Linux host's.
  ///
  /// With [actionItself], every output of an action is the action instead
  /// of a file's label: for a rule that takes the file from what the action
  /// provides (gn_action's `srcs` and `inputs`; the rule declares its
  /// outputs by path, so a file under its generated directory has no label
  /// of its own), where the file's label is for one that names a declared
  /// output (a renaming copy's, a hand-written rule's).
  static Map<String, String> _buildOutputs(
    List<GnTarget> targets,
    String directory, {
    bool actionItself = false,
  }) {
    final outputs = <String, String>{};
    for (final target in targets) {
      final label = '$directory:${target.name}';
      String name() {
        final List<GnValue>? outputName = target.variables['output_name']?.unconditionalItems;
        return outputName != null && outputName.length == 1 && outputName.single is GnStringValue
            ? (outputName.single as GnStringValue).value
            : target.name;
      }

      switch (target.rule) {
        case 'executable':
          // The platform's file: Windows' has `.exe` after the name.
          outputs['$buildDirRoot/${name()}'] = label;
          outputs['$buildDirRoot/${name()}.exe'] = label;
        case 'shared_library':
          // The platform's file: .so off the Apple platforms, .dylib on
          // them, and on Windows, whose tools put nothing before a name,
          // <name>.dll (flutter_shared_library declares them under GN's
          // name).
          final ({String? name, String? windowsName}) names = sharedLibraryOutputNames(
            target,
            strict: false,
          );
          final String stem = libraryStem(names.name ?? name());
          outputs['$buildDirRoot/lib$stem.so'] = label;
          outputs['$buildDirRoot/lib$stem.dylib'] = label;
          final dll = '${names.windowsName ?? name()}.dll';
          outputs['$buildDirRoot/$dll'] = label;
          // What GN's link leaves beside the DLL: each a target of GN's
          // name for the file.
          for (final String product in windowsLinkProducts) {
            outputs['$buildDirRoot/$dll$product'] = '$directory:$dll$product';
          }
        case 'static_library':
          final List<GnValue>? complete =
              target.variables['complete_static_lib']?.unconditionalItems;
          if (complete != null &&
              complete.length == 1 &&
              complete.single == const GnBoolValue(true)) {
            final objDir = '$buildDirRoot/obj${directory.substring(1)}';
            outputs['$objDir/lib${libraryStem(name())}.a'] = label;
            // On Windows, whose tools put nothing before a library's name
            // and end it in .lib.
            outputs['$objDir/${name()}.lib'] = label;
          }
        case 'copy' || 'action' || 'generated_file':
          // An action's outputs may be partly conditional (android_jar's
          // engine jar, named by the CPU, beside flutter.jar): the live
          // items, of which the plain strings are read below. A
          // generated_file's output (the entitlements lists) is under its
          // gen dir: the file of the package, as a copy's.
          final List<GnValue>? files = target.rule == 'action'
              ? target.variables['outputs']?.liveItems.map((GnListItem i) => i.value).toList()
              : target.variables['outputs']?.itemsWithin(target.condition);
          final List<GnValue>? sources = target.variables['sources']?.itemsWithin(target.condition);
          if (files == null) {
            break;
          }
          final genDir = '$genDirRoot${directory.substring(1)}/';
          for (var i = 0; i < files.length; i++) {
            final GnValue file = files[i];
            if (file is GnStringValue &&
                target.rule == 'copy' &&
                files.length == 1 &&
                file.value.endsWith('/$_sourceFilePart') &&
                !file.value
                    .substring(0, file.value.length - _sourceFilePart.length)
                    .contains('{{')) {
              // A copy of several files into one directory, each under its
              // own name (the embedders' public headers at the build
              // root): every output is its source, as it is for a copy
              // that lists its outputs one by one.
              final String into = file.value.substring(
                0,
                file.value.length - _sourceFilePart.length,
              );
              for (final GnValue source in sources ?? const <GnValue>[]) {
                if (source is GnStringValue) {
                  outputs['$into${source.value.split('/').last}'] = source.value.startsWith('//')
                      ? source.value.replaceFirst(RegExp(r'/(?=[^/]*$)'), ':')
                      : '$directory:${source.value}';
                }
              }
              continue;
            }
            if (file is! GnStringValue || file.value.contains('{{')) {
              continue;
            }
            // A copy that keeps the file as it is (an output outside its own
            // gen dir: the artifact layout's) is the file: the copy itself
            // when it is the one file, else the source of that output. One
            // that renames under its gen dir, and an action, name the output
            // file.
            final String? source =
                sources != null && sources.length == files.length && sources[i] is GnStringValue
                ? (sources[i] as GnStringValue).value
                : null;
            if (actionItself && target.rule == 'action') {
              outputs[file.value] = label;
            } else if (file.value.startsWith(genDir)) {
              outputs[file.value] = '$directory:${file.value.substring(genDir.length)}';
            } else if (files.length == 1) {
              outputs[file.value] = label;
            } else if (target.rule == 'action' && file.value.startsWith('$buildDirRoot/')) {
              // One of an action's several build outputs (android_jar's
              // flutter.jar beside the engine's jar): the action, from which
              // an archive takes the file at the output's path
              // (zip_bundle's `sources`; gn_action's build_outputs).
              outputs[file.value] = label;
            } else if (target.rule == 'copy' && source != null) {
              outputs[file.value] = source.startsWith('//')
                  ? source.replaceFirst(RegExp(r'/(?=[^/]*$)'), ':')
                  : '$directory:$source';
            }
          }
      }
    }
    return outputs;
  }

  /// The label of the package at the GN directory [directory] (a source
  /// directory or its generated twin: `$root_gen_dir/flutter/lib/ui` names
  /// the package of `//flutter/lib/ui`), which must be one the layout knows.
  String _packageLabel(String directory, GnLocation location) {
    String absolute = directory.startsWith('//')
        ? directory
        : _normalized('$gnPackage/$directory', location);
    if (absolute == genDirRoot) {
      absolute = '//';
    } else if (absolute.startsWith('$genDirRoot/')) {
      absolute = '//${absolute.substring(genDirRoot.length + 1)}';
    }
    if (absolute.length > 2 && absolute.endsWith('/')) {
      absolute = absolute.substring(0, absolute.length - 1);
    }
    final String? relative = layout.relativePath(absolute);
    final String spelled = directory.replaceFirst(genDirRoot, r'$root_gen_dir');
    if (relative == null) {
      throw GnError(location, '$spelled is outside the output repository');
    }
    if (relative != package.package && layout.owningPackage(relative) != relative) {
      throw GnError(location, '$spelled is not a package the layout knows');
    }
    return '//$relative';
  }

  /// [variable] without the `get_target_outputs()` items of its assignments.
  GnVariable _withoutTargetOutputs(GnVariable variable) {
    if (!variable.assignments.any(
      (GnAssignment a) => a.items.any((GnValue v) => v is GnTargetOutputsValue),
    )) {
      return variable;
    }
    final copy = GnVariable(variable.name, isList: variable.isList, forwarded: variable.forwarded);
    for (final GnAssignment a in variable.assignments) {
      final items = <GnValue>[];
      final comments = <GnItemComments>[];
      for (var i = 0; i < a.items.length; i++) {
        if (a.items[i] is GnTargetOutputsValue) {
          continue;
        }
        items.add(a.items[i]);
        comments.add(a.commentsOf(i));
      }
      copy.assignments.add(
        GnAssignment(
          a.location,
          a.condition,
          a.op,
          items,
          sourceConditions: a.sourceConditions,
          comments: a.comments,
          itemComments: comments,
        ),
      );
    }
    return copy;
  }

  /// The `get_target_outputs()` items of [variable]: Bazel label (as written
  /// from this file) to the `filter_include` patterns kept. Unconditional
  /// only: a conditional one would need a select() over a dictionary.
  Map<String, List<String>> _targetOutputs(GnVariable variable) {
    final targets = <String, List<String>>{};
    for (final GnAssignment a in variable.assignments) {
      for (final GnValue v in a.items) {
        if (v is! GnTargetOutputsValue) {
          continue;
        }
        if (!a.isUnconditional || a.op == '-=') {
          throw GnError(
            a.location,
            'get_target_outputs() under a condition or removed is not supported',
          );
        }
        final String label = _localLabel(
          bazelLabel(v.label, package: gnPackage, location: a.location),
        );
        if (targets.containsKey(label) && targets[label] != v.patterns) {
          throw GnError(
            a.location,
            'get_target_outputs($label) listed twice with different patterns',
          );
        }
        targets[label] = v.patterns;
      }
    }
    return targets;
  }

  /// A Starlark dictionary of label to string list, laid out as buildifier
  /// lays BUILD files out: a dictionary or list of more than one element goes
  /// one element per line (an attribute's text starts after four spaces).
  static String _dictText(Map<String, List<String>> entries) {
    String list(List<String> values, String indent) {
      if (values.length <= 1) {
        return '[${values.map(_starlarkString).join()}]';
      }
      final out = StringBuffer('[\n');
      for (final value in values) {
        out.writeln('$indent    ${_starlarkString(value)},');
      }
      return '$out$indent]';
    }

    if (entries.length == 1) {
      final MapEntry<String, List<String>> e = entries.entries.single;
      return '{${_starlarkString(e.key)}: ${list(e.value, '    ')}}';
    }
    final out = StringBuffer('{\n');
    for (final MapEntry<String, List<String>> e in entries.entries) {
      out.writeln('        ${_starlarkString(e.key)}: ${list(e.value, '        ')},');
    }
    return '$out    }';
  }

  /// A dictionary of strings (a test's `env`) in the same layout.
  /// A dictionary of strings as Starlark text, its lines indented for an
  /// attribute value ([indent] 4) or a `select()` branch (8), as buildifier
  /// lays them out.
  static String _stringDictText(Map<String, String> entries, {int indent = 4}) {
    if (entries.isEmpty) {
      return '{}';
    }
    if (entries.length == 1) {
      final MapEntry<String, String> e = entries.entries.single;
      return '{${_starlarkString(e.key)}: ${_starlarkString(e.value)}}';
    }
    final out = StringBuffer('{\n');
    for (final MapEntry<String, String> e in entries.entries) {
      out.writeln('${' ' * (indent + 4)}${_starlarkString(e.key)}: ${_starlarkString(e.value)},');
    }
    return '$out${' ' * indent}}';
  }

  /// [text] as a Starlark string literal.
  static String _starlarkString(String text) =>
      '"${text.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

  /// [text] with each rebased path (see _argsInto) replaced by the rule's
  /// token for it.
  String _withPathTokens(String text, GnLocation location, _Rule rule, GnTarget target) {
    final List<String> parts = text.split(rebasedPathMarker);
    if (parts.length.isEven) {
      throw GnError(location, 'unbalanced rebased path in $text');
    }
    final declared = <String>{
      for (final String list in <String>['srcs', 'inputs', 'shaders'])
        for (final _Item item in rule.list(list).always) item.text,
    };
    final out = StringBuffer();
    for (var i = 0; i < parts.length; i++) {
      out.write(i.isEven ? parts[i] : _pathToken(parts[i], location, rule, declared, target));
    }
    return out.toString();
  }

  /// A source directory argument (web_sdk's `input_dir`, `exclude_pattern`):
  /// the directory's path relative to the repository root, and, where the
  /// mapping names an inputs attribute, the filegroup over its files
  /// ([directorySources]) there.
  void _sourceDirectoryInto(_Rule rule, TemplateArgument argument, GnVariable variable) {
    final GnLocation location = variable.assignments.first.location;
    final String? raw = _singleString(variable);
    if (raw == null) {
      throw GnError(location, '${variable.name} has no value');
    }
    String path = _unmarked(raw);
    if (path.contains(rebasedPathMarker)) {
      throw GnError(location, 'a rebased path inside a directory name: $raw');
    }
    if (path.length > 2 && path.endsWith('/')) {
      path = path.substring(0, path.length - 1);
    }
    final String absolute = _gnPath(path);
    final DirectorySource? directory = directorySources[absolute];
    final String? inputs = argument.inputs;
    if (inputs != null) {
      if (directory == null) {
        throw GnError(
          location,
          '${variable.name} names $absolute, a directory directorySources does not list '
          '(a filegroup over its files is needed)',
        );
      }
      rule.list(inputs).addUnique(Condition.always, _Item(_localLabel(directory.label)));
    }
    rule.scalars[argument.attribute] = _starlarkString(
      directory?.root ?? _repositoryPath(absolute, location),
    );
  }

  /// A GN directory as a path relative to the output repository's root.
  String _repositoryPath(String absolute, GnLocation location) {
    final String? relative = layout.relativePath(absolute);
    if (relative == null) {
      throw GnError(location, '$absolute is outside the output repository');
    }
    return relative;
  }

  /// copy("x") becomes a `gn_copy`: its sources as they are, GN's
  /// destination recorded (see build_defs/gn) -- or, when the
  /// outputs are under the target's own gen dir and name the files, either
  /// literally (a renaming copy, which GN allows for one source) or through
  /// `{{source_file_part}}`/`{{source_name_part}}` with more than the bare
  /// name around them (the Linux shell's schemas go to
  /// `assets/{{source_name_part}}/gschemas.compiled`), the copies under
  /// their new names (`outs`), expanded here per source as GN expands them.
  ///
  /// A copy whose dependency edges name a wasm toolchain of this file
  /// (`"//flutter/skwasm(:skwasm)"`: the web SDK's copies of the modules,
  /// third_party/canvaskit) is built for that toolchain's platform
  /// (`platform`, which gn_copy's transition applies to what it names), and
  /// its sources -- the module's outputs under the toolchain's directory of
  /// the build directory, `$root_out_dir/skwasm/skwasm.js` -- are the module
  /// itself, whose files they are.
  void _convertCopy(GnTarget target) {
    _use('//build_defs/gn:gn_action.bzl', 'gn_copy');
    final rule = _Rule('gn_copy', target.name, target.comments);
    final _ToolchainEdge? edge = _toolchainEdge(target);
    if (edge != null) {
      rule.scalars['platform'] = '"${_localLabel(edge.platform)}"';
    }
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'sources':
          if (edge != null) {
            _moduleOutputsInto(rule, variable, edge, target);
          } else {
            // A source under the build directory (the embedder's
            // `$root_out_dir/libflutter_engine.dylib`, copied into its
            // framework) is the target that produces it, as a zip_bundle's
            // entries resolve (_buildOutputLabel); one under the generated
            // directory is that too when a target the converter sees
            // produces it, else the file's twin path in the package (a
            // template's output, `$target_gen_dir/iplr/no_uniforms.frag.iplr`,
            // which the package declares under that name); any other is a
            // file -- given as an absolute path (sky_engine's
            // `rebase_path(sources, "", lib_path)`), the file at that path.
            _forEachItem(variable, into: rule.list('srcs'), (_Element e) {
              final String raw = _rawString(e);
              final String path = raw.contains(rebasedPathMarker) ? _unmarked(raw) : _string(e);
              if (path.contains(rebasedPathMarker)) {
                throw GnError(e.assignment.location, 'a rebased path inside a file name: $raw');
              }
              final GnLocation location = e.assignment.location;
              final String item = path.startsWith('$buildDirRoot/')
                  ? _buildOutputLabel(path, target, location)
                  : path.startsWith('$genDirRoot/')
                  ? _producedOutputLabel(path, target, location) ?? _filePath(path, location)
                  : _filePath(path, location);
              rule.list('srcs').addUnique(e.condition, _item(item, e));
            });
          }
        case 'outputs':
          // As GN wrote them, for the record.
          _forEachItem(variable, into: rule.list('outputs'), (_Element e) {
            final String text = _string(e)
                .replaceFirst('$genDirRoot/', r'$root_gen_dir/')
                .replaceFirst('$buildDirRoot/', r'$root_out_dir/');
            rule.list('outputs').add(e.condition, _item(text, e));
          });
          final List<GnValue>? items = variable.unconditionalItems;
          if (items == null || !items.every((GnValue v) => v is GnStringValue)) {
            break;
          }
          final genDir = '$genDirRoot${gnPackage.substring(1)}/';
          if (!items.every((GnValue v) => (v as GnStringValue).value.startsWith(genDir))) {
            // Outputs elsewhere in the build directory
            // (`$root_out_dir/flutter_embedder.h`,
            // `$root_gen_dir/dart-pkg/sky_engine/lib/async/{{source_file_part}}`)
            // are the layout's, which packaging and install assemble from
            // the files by name (a zip_bundle entry naming the output gets
            // the source; gn_copy places its files by `outputs`): the files
            // travel as they are, the destinations are on record -- except
            // that a copy which renames its file renames it here too, so
            // that the file carries the name the layout has for it.
            _buildDirectoryRenamesInto(rule, items.cast<GnStringValue>(), variable, target);
            break;
          }
          if (items.every((GnValue v) => !(v as GnStringValue).value.contains('{{'))) {
            _outputsInto(rule, variable, target, attribute: 'outs');
          } else {
            _expandedOutputsInto(rule, items.cast<GnStringValue>(), variable, target);
          }
        case 'deps':
        case 'public_deps':
          if (edge != null) {
            // The module is among the sources (its files); any other
            // dependency orders, as ever.
            _forEachItem(variable, into: rule.list('deps'), (_Element e) {
              if (_withoutToolchain(_string(e)) == edge.gnLabel) {
                return;
              }
              final String label = bazelLabel(
                _string(e),
                package: gnPackage,
                location: e.assignment.location,
              );
              rule.list('deps').addUnique(e.condition, _item(_localLabel(label), e));
            });
          } else {
            _labelsInto(rule.list('deps'), variable, target);
          }
        case 'testonly':
          _scalar(rule, 'testonly', variable);
        default:
          if (_ignoredVariables.contains(variable.name) ||
              variable.forwarded ||
              _isHelperVariable(variable)) {
            break;
          }
          throw GnError(
            variable.assignments.first.location,
            'variable ${variable.name} of copy ${target.name} is not converted yet',
          );
      }
    }
    rules.add(rule);
  }

  /// The wasm toolchain a copy's dependency edges name
  /// (`"//flutter/skwasm(:skwasm)"`), when they name one of this file's:
  /// GN builds the dependency in that toolchain, a platform here. Null for
  /// a copy whose edges name no toolchain (or `$default_toolchain`, which
  /// is the one configuration a Bazel build has).
  _ToolchainEdge? _toolchainEdge(GnTarget target) {
    _ToolchainEdge? edge;
    for (final name in const <String>['deps', 'public_deps']) {
      final GnVariable? variable = target.variables[name];
      if (variable == null) {
        continue;
      }
      for (final GnListItem item in variable.liveItems) {
        final GnValue value = item.value;
        if (value is! GnStringValue) {
          continue;
        }
        final GnLocation location = item.assignment.location;
        final String label = value.value;
        final int paren = label.indexOf('(');
        if (paren < 0 || !label.endsWith(')')) {
          continue;
        }
        final String toolchain = label.substring(paren + 1, label.length - 1);
        if (toolchain == r'$default_toolchain') {
          continue;
        }
        if (!toolchain.startsWith(':')) {
          throw GnError(
            location,
            "copy ${target.name} names toolchain $toolchain, which is not one of this file's",
          );
        }
        final String toolchainName = toolchain.substring(1);
        if (localTargets[toolchainName]?.rule != 'wasm_toolchain') {
          throw GnError(
            location,
            'copy ${target.name} names toolchain $toolchain, which is not a wasm_toolchain of '
            'this file',
          );
        }
        final String gnLabel = label.substring(0, paren);
        final String absolute = absoluteGnLabel(gnLabel, package: gnPackage, implicitName: true);
        final found = _ToolchainEdge(
          gnLabel: gnLabel,
          moduleLabel: bazelLabel(gnLabel, package: gnPackage, location: location),
          moduleName: absolute.substring(absolute.indexOf(':') + 1),
          toolchainName: toolchainName,
          platform: bazelLabel(toolchain, package: gnPackage, location: location),
        );
        if (edge != null &&
            (edge.gnLabel != found.gnLabel || edge.toolchainName != toolchainName)) {
          throw GnError(
            location,
            'copy ${target.name} names more than one dependency in a toolchain '
            '(${edge.gnLabel}(:${edge.toolchainName}) and $label)',
          );
        }
        edge = found;
      }
    }
    return edge;
  }

  /// [label] without its `(toolchain)` suffix.
  static String _withoutToolchain(String label) {
    final int paren = label.indexOf('(');
    return paren > 0 && label.endsWith(')') ? label.substring(0, paren) : label;
  }

  /// The sources of a copy with a toolchain edge: the module's outputs
  /// under the toolchain's directory of the build directory
  /// (`$root_out_dir/<toolchain>/<module>.js`, `.wasm`, `.js.symbols`, and
  /// `.wasm.map` under is_debug, where the unoptimized link writes one),
  /// which are the module target's files -- the one source here, with the
  /// files GN names as `files`, under their conditions, since a copy may
  /// name fewer than the module writes (CanvasKit's leave the source map).
  void _moduleOutputsInto(_Rule rule, GnVariable variable, _ToolchainEdge edge, GnTarget target) {
    const outputs = <String>['.js', '.wasm', '.js.symbols', '.wasm.map'];
    final directory = '$buildDirRoot/${edge.toolchainName}/';
    final _ListAttribute srcs = rule.list('srcs');
    final _ListAttribute files = rule.list('files');
    _forEachItem(variable, into: srcs, (_Element e) {
      final String path = _string(e);
      final String file = path.startsWith(directory) ? path.substring(directory.length) : '';
      if (!outputs.any((String extension) => file == '${edge.moduleName}$extension')) {
        throw GnError(
          e.assignment.location,
          'source ${_rawString(e)} of copy ${target.name} is not an output of ${edge.gnLabel} '
          'in toolchain :${edge.toolchainName} (${edge.moduleName}.js, .wasm, .js.symbols, '
          '.wasm.map)',
        );
      }
      srcs.addUnique(e.condition, _item(_localLabel(edge.moduleLabel), e, note: false));
      files.addUnique(e.condition, _Item(file));
    });
  }

  /// A copy elsewhere in the build directory whose literal outputs rename
  /// their sources (`embedder.h` to `$root_out_dir/flutter_embedder.h`): the
  /// outputs' paths under the build directory (`flutter_embedder.h`,
  /// `gen/...`) as `outs`, so that the Bazel file bears the layout's name. A
  /// copy keeping its files' names, or one with source expansions in its
  /// outputs, adds nothing: its files travel as they are.
  void _buildDirectoryRenamesInto(
    _Rule rule,
    List<GnStringValue> outputs,
    GnVariable variable,
    GnTarget target,
  ) {
    if (outputs.any((GnStringValue output) => output.value.contains('{{'))) {
      return;
    }
    final GnLocation location = variable.assignments.first.location;
    final List<GnValue>? sources = target.variables['sources']?.itemsWithin(target.condition);
    if (sources == null || sources.length != outputs.length) {
      throw GnError(
        location,
        'copy ${target.name} names ${outputs.length} literal output(s) for its sources, '
        'which must be as many and unconditional',
      );
    }
    final names = <String>[
      for (final GnStringValue output in outputs) _buildDirectoryPath(output.value, location),
    ];
    var renames = false;
    for (var i = 0; i < names.length; i++) {
      final GnValue source = sources[i];
      if (source is! GnStringValue) {
        throw GnError(location, 'a source of copy ${target.name} is not a path');
      }
      if (p.basename(_unmarked(source.value)) != p.basename(names[i])) {
        renames = true;
      }
    }
    if (!renames) {
      return;
    }
    for (final name in names) {
      rule.list('outs').addUnique(Condition.always, _Item(name));
    }
  }

  /// GN's path under the build directory for an output under the build
  /// root (`$root_out_dir/x` is `x`) or the generated-file tree
  /// (`$root_gen_dir/x` is `gen/x`).
  static String _buildDirectoryPath(String output, GnLocation location) {
    if (output.startsWith('$buildDirRoot/')) {
      return output.substring(buildDirRoot.length + 1);
    }
    if (output.startsWith('$genDirRoot/')) {
      return 'gen/${output.substring(genDirRoot.length + 1)}';
    }
    throw GnError(location, 'output $output is not under the build directory');
  }

  /// A copy's output pattern with source expansions: under the target's own
  /// gen dir, each source's expansion is an `outs` entry, unless the pattern
  /// is the bare `{{source_file_part}}` (the copy keeps the names, and the
  /// sources travel as they are); anywhere else (`$root_out_dir/...`, the
  /// artifact layout) the destination is recorded alone.
  void _expandedOutputsInto(
    _Rule rule,
    List<GnStringValue> patterns,
    GnVariable variable,
    GnTarget target,
  ) {
    final genDir = '$genDirRoot${gnPackage.substring(1)}/';
    if (patterns.length != 1 || !patterns.single.value.startsWith(genDir)) {
      return;
    }
    final String pattern = patterns.single.value.substring(genDir.length);
    if (pattern == '{{source_file_part}}') {
      return;
    }
    final GnLocation location = variable.assignments.first.location;
    final List<GnValue>? sources = target.variables['sources']?.itemsWithin(target.condition);
    if (sources == null) {
      throw GnError(location, 'the sources of copy ${target.name} depend on a condition');
    }
    for (final GnValue source in sources) {
      if (source is! GnStringValue) {
        throw GnError(location, 'a source of copy ${target.name} is not a path');
      }
      final String file = p.basename(source.value);
      final String expanded = pattern
          .replaceAll('{{source_file_part}}', file)
          .replaceAll('{{source_name_part}}', p.basenameWithoutExtension(file));
      if (expanded.contains('{{')) {
        throw GnError(location, 'output pattern $pattern of copy ${target.name} is not supported');
      }
      rule.list('outs').addUnique(Condition.always, _Item(expanded));
    }
  }

  /// A `source_set`/`static_library` ([library]), an `executable`, or a
  /// `shared_library` ([shared]: a `flutter_shared_library`
  /// (build_defs/cc/shared_library.bzl), which declares the `cc_binary`
  /// named after the file GN produces on each platform family --
  /// `lib<output_name>.so` off the Apple platforms, `lib<output_name>.dylib`
  /// on them, as Bazel names a shared binary by its file -- under GN's name
  /// as an alias of the platform's). An executable with an `output_name` of
  /// its own (`_font-subset`, producing `font-subset`) is named and aliased
  /// the same way, since a cc_binary's file is its name.
  /// A `source_set()` whose sources are Swift: GN compiles it as one module
  /// through its `tool("swift")` (build/toolchain/darwin/swiftc.py).
  static bool _isSwiftTarget(GnTarget target) {
    final GnVariable? sources = target.variables['sources'];
    if (sources == null) {
      return false;
    }
    final items = <GnValue>[for (final GnAssignment a in sources.assignments) ...a.items];
    return items.isNotEmpty &&
        items.every((GnValue v) => v is GnStringValue && v.value.endsWith('.swift'));
  }

  /// A Swift source_set as a `flutter_swift_library`
  /// (build_defs/cc/swift_library.bzl): its sources, its bridging header,
  /// its `public` headers, its dependencies, and the `swiftflags` of the
  /// target and of its local configs -- the one compile setting GN hands a
  /// Swift compile besides the include directories (its `tool("swift")`
  /// takes `{{swiftflags}}` and `{{include_dirs}}`; cflags, defines and the
  /// rest apply to no Swift compile). A config's `lib_dirs` is darwin_sdk.gni's
  /// Swift library directories or nothing (the rule carries them); its
  /// libraries and frameworks go to whatever links the module, as a
  /// cc_library's would, and its ldflags to the links GN gives them to
  /// ([_convertConfig]).
  void _convertSwiftTarget(GnTarget target) {
    _use('//build_defs/cc:swift_library.bzl', 'flutter_swift_library');
    final rule = _Rule('flutter_swift_library', target.name, target.comments);
    final configVariables = <GnVariable>[];
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'sources':
          _filesInto(rule.list('srcs'), variable);
        case 'public':
          _filesInto(rule.list('hdrs'), variable);
        case 'deps':
        case 'public_deps':
          _depsInto(rule, variable, target, links: true);
        case 'bridge_header':
          final String? file = _singleString(variable);
          if (file == null) {
            throw GnError(variable.assignments.first.location, 'bridge_header has no value');
          }
          rule.scalars['bridge_header'] =
              '"${_filePath(file, variable.assignments.first.location)}"';
        case 'module_name':
          _scalar(rule, 'module_name', variable);
        case 'swiftflags':
          _swiftFlagsInto(rule, variable, Condition.always);
        case 'include_dirs':
          _includeDirsInto(rule, variable, Condition.always);
        case 'lib_dirs':
          _libraryDirsInto(rule, variable, Condition.always);
        case 'framework_dirs':
          _frameworkDirsInto(rule, variable, Condition.always);
        case 'libs':
        case 'frameworks':
          _linkFlagsInto(rule, variable);
        case 'ldflags':
          // A module links nothing: a source_set's ldflags do nothing in
          // GN and reach nobody.
          break;
        case 'configs':
        case 'public_configs':
        case 'all_dependent_configs':
          configVariables.add(variable);
        case 'testonly':
          _scalar(rule, 'testonly', variable);
        default:
          if (_ignoredVariables.contains(variable.name) ||
              variable.forwarded ||
              _isHelperVariable(variable)) {
            break;
          }
          throw GnError(
            variable.assignments.first.location,
            'variable ${variable.name} of a Swift target is not converted yet',
          );
      }
    }
    // GN applies a config once however many times it is reached (`gn help
    // configs`: "if a config appears more than once, only the first
    // occurrence will be used" -- test_utils_swift lists `:config` and
    // `:test_config`, whose configs name `:config` again).
    final applied = <GnTarget>{};
    for (final variable in configVariables) {
      for (final GnAssignment assignment in variable.assignments) {
        if (assignment.op == '-=') {
          throw GnError(
            assignment.location,
            'removing a config from a Swift target is not supported',
          );
        }
        for (final _Element element in _elements(assignment, withComments: true)) {
          final String config = _string(element);
          // A config of this file, or of another converted file (the macOS
          // shell's Swift target takes darwin/common's `:config`), read
          // through the resolver: its settings apply here as a local
          // config's do -- the include directory as a dependency on the
          // library spanning it (genDirIncludeTargets), the swiftflags as
          // they are. A config the tables map (a toolchain's) is theirs.
          final bool mapped =
              configEffects.containsKey(config) || configEffects.containsKey(_gnLabel(config));
          final GnTarget? known = config.startsWith(':')
              ? localConfigs[config.substring(1)]
              : (mapped ? null : _remoteConfig(config));
          if (known != null) {
            _swiftConfigInto(
              rule,
              known,
              element.condition,
              applied,
              package: config.startsWith(':') ? null : _gnPackageOf(_gnLabel(config)),
            );
            // A config the module hands every dependent: its ldflags too,
            // for their links (_convertConfig).
            if (variable.name == 'all_dependent_configs' &&
                _bringsLdflags(known, _gnLabel(config))) {
              final String library = bazelLabel(
                '${_gnLabel(config)}$ldflagsSuffix',
                package: gnPackage,
                location: assignment.location,
              );
              rule.list('deps').addUnique(element.condition, _Item(_localLabel(library)));
            }
            continue;
          }
          final ConfigEffect? effect = configEffects[config] ?? configEffects[_gnLabel(config)];
          switch (effect) {
            case ConfigDependency(:final String label, :final bool linkFlags):
              // The config's defines and include directories, for the
              // bridging header's imports; its compiler flags apply to no
              // Swift compile. A library of link flags alone is a module's
              // dependency only where the module hands the config to every
              // dependent (_convertConfig).
              if (!linkFlags || variable.name == 'all_dependent_configs') {
                rule.list('deps').addUnique(element.condition, _item(label, element));
              }
            case ConfigWarningSet() || ConfigImplied() || ConfigToolchain() || ConfigCopts():
              // C and C++ compiler settings: nothing of a Swift compile.
              break;
            case null:
              throw GnError(assignment.location, 'config $config has no Bazel mapping');
          }
        }
      }
    }
    // GN's default include dirs (BUILDCONFIG.gn) and what the file leaves
    // implicit, as for a compiled target: the bridging header's imports.
    if (layout.isMain) {
      rule.list('deps').addUnique(Condition.always, _Item(_localLabel(defaultIncludeDirsLabel)));
    }
    for (final String dep in implicitDeps) {
      rule.list('deps').addUnique(Condition.always, _Item(_localLabel(dep)));
    }
    rules.add(rule);
  }

  /// A local config applied to a Swift target: its `swiftflags` and
  /// include directories under [under], its link flags, its own configs
  /// the same way; see [_convertSwiftTarget] for the rest.
  /// A config() of another converted file, by its GN label, through the
  /// resolver (which evaluates that file under its assumptions); null for
  /// anything else -- a label the tables map (configEffects), or a file
  /// the converter does not read.
  GnTarget? _remoteConfig(String config) {
    if (config.startsWith(':')) {
      return null;
    }
    // An absolute label, or one relative to this file's directory
    // (SwiftShader's WSI lists `../Vulkan:swiftshader_libvulkan_private_config`).
    return forwarded.configOf(_gnLabel(config));
  }

  void _swiftConfigInto(
    _Rule rule,
    GnTarget config,
    Condition under,
    Set<GnTarget> applied, {
    bool linkFlags = true,
    String? package,
  }) {
    if (!applied.add(config)) {
      return;
    }
    for (final GnVariable variable in config.variables.values) {
      switch (variable.name) {
        case final String name when !_configVariables.contains(name):
          // A local of the config block (see _convertConfig).
          break;
        case 'swiftflags':
          _swiftFlagsInto(rule, variable, under);
        case 'include_dirs':
          _includeDirsInto(rule, variable, under);
        case 'lib_dirs' || 'framework_dirs' || 'libs' || 'frameworks' || 'ldflags' when !linkFlags:
          // The executable's own conversion carries them (an executable's
          // Swift companion, _splitSwiftSources).
          break;
        case 'lib_dirs':
          _libraryDirsInto(rule, variable, under);
        case 'framework_dirs':
          _frameworkDirsInto(rule, variable, under);
        case 'libs' || 'frameworks':
          _linkFlagsInto(rule, variable, under: under);
        case 'ldflags':
          // A module links nothing. The ldflags reach the links GN gives
          // them to through the config's ldflags library (_convertConfig).
          break;
        case 'configs':
          _forEachItem(variable, into: rule.list('deps'), (_Element e) {
            // A config's own configs: of its file -- this one, or the
            // remote config's ([package]: test_config's `:config` is
            // darwin/common's, wherever test_config is listed).
            final String nested = _string(e);
            final GnTarget? known = nested.startsWith(':')
                ? (package == null
                      ? localConfigs[nested.substring(1)]
                      : forwarded.configOf('$package$nested'))
                : _remoteConfig(nested);
            if (known == null) {
              throw GnError(
                e.assignment.location,
                'config $nested of ${config.name} on a Swift target is not converted yet',
              );
            }
            _swiftConfigInto(
              rule,
              known,
              under.and(e.condition),
              applied,
              linkFlags: linkFlags,
              package: nested.startsWith(':') ? package : _gnPackageOf(_gnLabel(nested)),
            );
          });
        case 'cflags' || 'cflags_c' || 'cflags_cc' || 'cflags_objc' || 'cflags_objcc' || 'defines':
          // GN hands a Swift compile neither (its tool("swift") takes the
          // swiftflags and the include directories alone).
          break;
        case 'visibility':
          break;
        default:
          if (variable.forwarded) {
            break;
          }
          _requireEmpty(
            variable,
            why:
                'config variable ${variable.name} of ${config.name} cannot be applied to '
                'the Swift target ${rule.name}; convert it by hand',
          );
      }
    }
  }

  /// `swiftflags` of a Swift target or of a config applied to it, each
  /// under its own condition and [under].
  void _swiftFlagsInto(_Rule rule, GnVariable variable, Condition under) {
    _forEachItem(variable, into: rule.list('swiftflags'), (_Element e) {
      rule.list('swiftflags').add(under.and(e.condition), _flagItem(e));
    });
  }

  void _convertCcTarget(
    GnTarget target,
    String kind, {
    required bool library,
    bool shared = false,
  }) {
    // A suite that opens a window (displayTests) runs under a display:
    // testing.bzl's macro, with cc_test's attributes. A suite run_tests.py
    // runs through gtest-parallel (gtestParallelSuites) is the macro that
    // does the same, or the display macro told to. A suite it runs on the
    // Android device (androidDeviceTests) is android_device_test.bzl's
    // macro: the executable, and a launcher that pushes and runs it.
    final gnLabel = '$gnPackage:${target.name}';
    final bool display = kind == 'cc_test' && displayTests.contains(gnLabel);
    final bool gtestParallel = kind == 'cc_test' && gtestParallelSuites.contains(gnLabel);
    final bool androidDevice = kind == 'cc_test' && androidDeviceTests.contains(gnLabel);
    final ruleKind = display
        ? 'flutter_display_test'
        : gtestParallel
        ? 'flutter_cc_test'
        : androidDevice
        ? 'flutter_android_device_test'
        : shared
        ? 'flutter_shared_library'
        : kind;
    if (display || gtestParallel) {
      _use('//build_defs/testing:testing.bzl', ruleKind);
    } else if (androidDevice) {
      _use('//build_defs/testing:android_device_test.bzl', ruleKind);
    } else if (shared) {
      _use('//build_defs/cc:shared_library.bzl', ruleKind);
    } else {
      _use('@rules_cc//cc:defs.bzl', kind);
    }
    // An executable's output_name is the rule's name, GN's name an alias
    // (below): a binary's, and a test's too (the Android suites run by
    // their file names: impeller_toolkit_android_unittests for
    // toolkit/android's `unittests`). A shared library keeps GN's name: the
    // macro names the platform's file (`lib<output_name>.so` or `.dylib`)
    // and aliases it.
    final ({String? name, String? windowsName}) libraryNames = shared
        ? sharedLibraryOutputNames(target)
        : (name: null, windowsName: null);
    final String? outputName = shared
        ? libraryNames.name
        : _singleString(target.variables['output_name']);
    final String name = (kind == 'cc_binary' || kind == 'cc_test') && !shared && outputName != null
        ? outputName
        : target.name;
    final rule = _Rule(ruleKind, name, target.comments);
    if (shared) {
      // The macro adds the `lib` itself ([libraryStem]).
      final String stem = libraryStem(outputName ?? target.name);
      rule.scalars['output_name'] = '"$stem"';
      // GN's name on Windows where it is another one than the macro's own
      // for that platform, `<output_name>.dll`: GN's tools put no `lib`
      // before a name there and take none away, so the DLL has the name the
      // GN file says, whole (libEGL.dll of ANGLE's `libEGL`, whose Linux
      // file is libEGL.so; vk_swiftshader.dll of SwiftShader's
      // `vk_swiftshader`, which is `libvk_swiftshader` off Windows for the
      // same libvk_swiftshader.so either name would give). Where Windows is
      // ruled out the file's branches for it are not read, and its name
      // there is not known: nothing is said, and the macro's DLL, which no
      // build for Windows reaches yet, has the macro's name.
      final String windowsName = libraryNames.windowsName ?? target.name;
      final windowsRead = assumptions.apply(const ConditionVariable('is_win')) != Condition.never;
      if (windowsRead && windowsName != stem) {
        rule.scalars['windows_output_name'] = '"$windowsName"';
      }
      // An output_extension GN sets for Linux (the Khronos loader's `so.1`:
      // libvulkan.so.1, the name its clients open): a third file of the
      // macro's, Linux's alone. Any other shape would rename the file on a
      // platform the macro has no word for.
      final GnVariable? extension = target.variables['output_extension'];
      if (extension != null) {
        final List<GnScalarCase> cases = extension.cases(target.location);
        final GnValue? value = cases.length == 1 ? cases.single.value : null;
        if (value is! GnStringValue ||
            cases.single.condition != const ConditionVariable('is_linux')) {
          throw GnError(
            extension.assignments.first.location,
            'output_extension of the shared library ${target.name} is converted when it is one '
            'string under is_linux, not $cases',
          );
        }
        rule.scalars['linux_output_extension'] = '"${value.value}"';
      }
      // The dylib's install name where the manifest gives one (installNames:
      // a library the build's own targets link against and run with).
      final String? installName = installNames[target.name];
      if (installName != null) {
        rule.scalars['apple_install_name'] = '"$installName"';
      }
      // BUILDCONFIG.gn's shared_library template takes Windows' ThinLTO
      // config off the libraries it names (buildconfig.dart): what the
      // library's own `configs -=` of it comes to.
      if (_windowsThinLtoOptOuts.contains(gnLabel)) {
        _removeToolchainConfig(
          rule,
          configEffects[windowsThinLtoConfig]! as ConfigToolchain,
          Condition.always,
          'BUILDCONFIG.gn: configs -= $windowsThinLtoConfig',
        );
      }
    }
    if (kind == 'cc_test') {
      // A device suite is pushed unstripped and run whole on an emulator:
      // large, whatever the table says of the suite's own time.
      rule.scalars['size'] = androidDevice
          ? '"large"'
          : '"${testSizes[target.name] ?? defaultTestSize}"';
      final int? shards = testShardCounts[target.name];
      if (shards != null) {
        if (!display && !gtestParallel) {
          throw GnError(
            target.location,
            '${target.name} is in testShardCounts but is neither a display test nor '
            'run through gtest-parallel: only testing/xvfb_run.sh and '
            'testing/gtest_parallel_run.sh hand the shard variables on, so a plain '
            'cc_test cannot be sharded',
          );
        }
        rule.scalars['shard_count'] = '$shards';
      }
      // How run_tests.py runs the suite (testRuns), which GN cannot say;
      // a benchmark it runs (benchmarkRuns) the same way, tagged out of
      // wildcard runs.
      final TestRun? benchmark = benchmarkRuns[gnLabel];
      if (benchmark != null) {
        rule.list('tags').addUnique(Condition.always, const _Item('benchmark'));
        rule.list('tags').addUnique(Condition.always, const _Item('manual'));
      }
      final TestRun? run = benchmark ?? testRuns[gnLabel];
      if (run != null) {
        // The arguments by host where the hosts differ (macArgs): a Linux
        // host's under its setting, a Mac's under its own.
        final List<String>? macArgs = run.macArgs;
        if (macArgs == null) {
          for (final String arg in run.args) {
            rule.list('args').addUnique(Condition.always, _Item(arg));
          }
        } else {
          for (final String arg in run.args) {
            rule.list('args').add(const ConditionComparison('host_os', true, 'linux'), _Item(arg));
          }
          for (final String arg in macArgs) {
            rule.list('args').add(const ConditionComparison('host_os', true, 'mac'), _Item(arg));
          }
        }
        final List<String>? macRunnerArgs = run.macRunnerArgs;
        if (run.runnerArgs.isNotEmpty ||
            macRunnerArgs != null ||
            run.macAllowedFailureOutput.isNotEmpty) {
          if (!gtestParallel) {
            throw GnError(
              target.location,
              '${target.name} has options of the runner in testRuns (runnerArgs, macRunnerArgs '
              'or macAllowedFailureOutput) but is not in gtestParallelSuites',
            );
          }
          // The runner's options by host where the hosts differ
          // (macRunnerArgs), as the binary's above.
          if (macRunnerArgs == null) {
            for (final String arg in run.runnerArgs) {
              rule.list('runner_args').addUnique(Condition.always, _Item(arg));
            }
          } else {
            for (final String arg in run.runnerArgs) {
              rule
                  .list('runner_args')
                  .add(const ConditionComparison('host_os', true, 'linux'), _Item(arg));
            }
            for (final String arg in macRunnerArgs) {
              rule
                  .list('runner_args')
                  .add(const ConditionComparison('host_os', true, 'mac'), _Item(arg));
            }
          }
          for (final String allowed in run.macAllowedFailureOutput) {
            rule
                .list('allowed_failure_output')
                .add(const ConditionComparison('host_os', true, 'mac'), _Item(allowed));
          }
        }
        for (final String label in run.data) {
          rule.list('data').addUnique(Condition.always, _Item(_localLabel(label)));
        }
        if (run.env.isNotEmpty) {
          rule.scalars['env'] = _stringDictText(run.env);
        }
        if (run.flaky) {
          rule.scalars['flaky'] = 'True';
        }
        // The binary under GN's name of the executable (runsUnderGnName),
        // which the suite's launcher makes a copy for.
        if (run.runsUnderGnName) {
          if (!gtestParallel) {
            throw GnError(
              target.location,
              '${target.name} has runsUnderGnName in testRuns but is not in '
              'gtestParallelSuites: a cc_test is its own binary and has the name already',
            );
          }
          rule.scalars['executable_name'] = '"${outputName ?? target.name}"';
        }
      }
      if (display && gtestParallel) {
        rule.scalars['gtest_parallel'] = 'True';
      }
      // run_tests.py's Vulkan validation environment goes to the Impeller
      // suites (--type impeller), and names SwiftShader's manifest and the
      // layer next to the binary: a display test without the backends
      // (gpuBackendTests) gets none.
      if (display && !gpuBackendTests.contains('$gnPackage:${target.name}')) {
        rule.scalars['vulkan_validation'] = 'False';
      }
      // A D-Bus session bus of the test's own (sessionBusTests), which the
      // display wrapper starts.
      if (sessionBusTests.contains('$gnPackage:${target.name}')) {
        if (!display) {
          throw GnError(
            target.location,
            '${target.name} is in sessionBusTests but is not a display test: only '
            'testing/xvfb_run.sh starts the bus',
          );
        }
        rule.scalars['session_bus'] = 'True';
      }
    }
    // The GPU test backends next to the binary (gpuBackendTests), which
    // GN's data_deps place in the build directory: one copy per package. An
    // executable that is not a test (flutter_tester_opengles, which the Dart
    // suites run) carries them as runfiles for the tests that run it.
    if (!library && !shared && gpuBackendTests.contains('$gnPackage:${target.name}')) {
      if (!_declaredGpuBackends) {
        _declaredGpuBackends = true;
        _use('//build_defs/testing:testing.bzl', 'flutter_gpu_test_backends');
        rules.add(
          _Rule('flutter_gpu_test_backends', gpuBackendsTargetName, const <String>[
            '# SwiftShader, its ICD manifest and the Vulkan loader, next to the',
            '# suites below (GN: data_deps of //flutter/third_party/swiftshader and',
            '# ANGLE).',
          ]),
        );
      }
      rule.list('data').addUnique(Condition.always, const _Item(':$gpuBackendsTargetName'));
    }
    // The VM service isolate's kernel and AOT snapshot next to the binary
    // (vmServiceBinaries), where GN's root group lays them: one copy per
    // package.
    if (!library && !shared && vmServiceBinaries.contains('$gnPackage:${target.name}')) {
      if (!_declaredVmServiceFiles) {
        _declaredVmServiceFiles = true;
        _use('//build_defs/testing:testing.bzl', 'flutter_vm_service_files');
        rules.add(
          _Rule('flutter_vm_service_files', vmServiceFilesTargetName, const <String>[
            "# The VM service isolate's kernel (debug) or AOT snapshot (profile), next",
            '# to the executables below that start it (GN: the root group lays',
            "# //flutter/shell/vmservice's files in the build directory).",
          ]),
        );
      }
      rule.list('data').addUnique(Condition.always, const _Item(':$vmServiceFilesTargetName'));
    }
    // ICU's data file next to the binary on Windows (icuDataBinaries),
    // where GN's copy_icudata lays it for every executable: one copy per
    // package.
    if (!library && !shared && icuDataBinaries.contains('$gnPackage:${target.name}')) {
      if (!_declaredIcuDataFile) {
        _declaredIcuDataFile = true;
        _use('//build_defs/testing:testing.bzl', 'flutter_icu_data_file');
        rules.add(
          _Rule('flutter_icu_data_file', icuDataFileTargetName, const <String>[
            "# ICU's data file next to the suites below, for Windows (GN: @icu's",
            '# copy_icudata lays icudtl.dat in the build directory, next to every',
            '# executable).',
          ]),
        );
      }
      rule.list('data').addUnique(Condition.always, const _Item(':$icuDataFileTargetName'));
    }
    if (shared) {
      _sharedLibraryOutputs.add('lib${libraryStem(outputName ?? target.name)}.so');
    }
    _WarningSet warningSet = _WarningSet.chromiumCode;
    // With an explicit `public` list the headers in `sources` are private.
    final bool explicitPublic = target.variables.containsKey('public');
    // Configs that reach dependents anyway are not inlined privately as well.
    final publicConfigs = <String>{
      for (final String name in <String>['public_configs', 'all_dependent_configs'])
        for (final GnAssignment a in target.variables[name]?.assignments ?? const <GnAssignment>[])
          for (final GnValue v in a.items)
            if (v is GnStringValue) v.value,
    };

    // Three passes: the target's own variables, then its configs, then what
    // its dependencies hand it, so that the flags follow each other as they
    // do on GN's command line: the target's own, its configs', and last the
    // public configs of its dependencies.
    final configVariables = <GnVariable>[];
    final depVariables = <GnVariable>[];
    // The compiler flags this target hands its dependents, for the check
    // against what they will derive from this file.
    final propagated = <ForwardedFlag>[];
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'sources':
          _sourcesInto(rule, variable, target, splitHeaders: library && !explicitPublic);
        case 'public':
          // A library's public headers; a binary's (the iOS shell's dylib
          // lists the framework's) are sources of it, as cc_binary takes
          // headers -- and its Objective-C companion's hdrs, below.
          _filesInto(rule.list(library ? 'hdrs' : 'srcs'), variable);
        case 'deps':
        case 'public_deps':
          // Both are Bazel deps: GN's include paths make every header of
          // every transitive dependency visible, private or not, and its
          // check follows only the first edge; a sandboxed compile sees
          // declared inputs alone. What a private GN dep keeps from
          // dependents is the propagation of its public configs, which
          // Bazel's implementation_deps would model at the price of
          // compiles that cannot find the headers their dependencies'
          // headers include. The defines dependents gain this way are what
          // the parity check against GN measures.
          _depsInto(rule, variable, target, links: true);
          depVariables.add(variable);
          if (variable.name == 'public_deps') {
            _forwardedFlagsInto(propagated, variable, target);
          }
        case 'defines':
          _stringsInto(rule.list('local_defines'), variable, defines: true);
        case 'include_dirs':
          _includeDirsInto(rule, variable, Condition.always);
        case 'configs':
        case 'public_configs':
        case 'all_dependent_configs':
          configVariables.add(variable);
        case 'ldflags' when library:
          // A library links nothing: the ldflags of a source_set or a
          // static_library do nothing in GN and reach nobody.
          break;
        case 'libs':
        case 'frameworks':
        case 'ldflags':
          _linkFlagsInto(rule, variable);
        case 'cflags':
        case 'cflags_c':
        case 'cflags_cc':
        case 'cflags_objc':
        case 'cflags_objcc':
          _compilerFlagsInto(rule, variable, Condition.always, own: true);
        case 'testonly':
          // cc_test is testonly by definition.
          if (kind != 'cc_test') {
            _scalar(rule, 'testonly', variable);
          }
        case 'lib_dirs':
          _libraryDirsInto(rule, variable, Condition.always);
        case 'framework_dirs':
          _frameworkDirsInto(rule, variable, Condition.always);
        case 'swiftflags':
          // Flags of a Swift compile, of which a C/C++ target has none.
          break;
        case 'inputs':
          // Files the link reads besides its objects: the version script
          // ldflags names (the Android shell's android_exports.lst), which
          // the ldflags rendering lists as a linker input already; GN's
          // `inputs` declares the same dependency, so the files join
          // additional_linker_inputs (once).
          _forEachItem(variable, into: rule.list('additional_linker_inputs'), (_Element e) {
            final String file = _filePath(_string(e), e.assignment.location);
            final label = file.startsWith('//') || file.startsWith('@') ? file : ':$file';
            rule.list('additional_linker_inputs').addUnique(e.condition, _Item(label));
          });
        case 'output_name' when target.rule == 'source_set' || shared:
          // A source_set produces no file, so GN ignores the name (harfbuzz's
          // GN sets one); a shared library's is in the rule's name already;
          // on anything else it would rename the output.
          break;
        case 'output_name' when target.rule == 'executable':
          // The rule's name, with an alias under the target's (above); a
          // test named after its own target (flutter_tester's template
          // forwards the name) is the file Bazel produces anyway.
          break;
        case 'output_extension' when shared:
          // The macro's linux_output_extension (above).
          break;
        case 'data_deps' when shared || !variable.forwarded:
          // What the target reads at run time without linking it: a shared
          // library opens another by name (ANGLE's libEGL opens libGLESv2,
          // which GN places beside it in the build directory), a test
          // library's users load a snapshot (//flutter/testing:fixture_test
          // and the VM service's AOT snapshot in the profile mode). The
          // rule's `data`, with it wherever its runfiles go; an executable
          // that looks for the file next to itself has a copy there besides
          // (vmServiceBinaries). What a template forwards to a target that
          // is linked stays unread, with the template's other bookkeeping
          // (below): ANGLE's templates hand every target of a sanitized
          // build the symbolizer that way, a label with no Bazel home.
          _forEachItem(variable, into: rule.list('data'), (_Element e) {
            final String label = bazelLabel(
              _string(e),
              package: gnPackage,
              location: e.assignment.location,
            );
            rule.list('data').addUnique(e.condition, _item(_localLabel(label), e));
          });
        default:
          if (_ignoredVariables.contains(variable.name) ||
              variable.forwarded ||
              _isHelperVariable(variable)) {
            // A template forwards its invoker's bookkeeping (`enabled`, ...)
            // along with the real variables; GN ignores it just the same.
            break;
          }
          throw GnError(
            variable.assignments.first.location,
            'variable ${variable.name} is not converted yet',
          );
      }
    }
    for (final variable in configVariables) {
      warningSet = _configsInto(
        rule,
        variable,
        target,
        warningSet: warningSet,
        publicConfigs: publicConfigs,
        propagatedFlags: propagated,
      );
    }
    // A dependency's flags come last. Where a config of the target turns a
    // warning on and a dependency's public config turns it off for whoever
    // includes its headers, off is what GN compiles with (ANGLE's extra
    // warnings and the Vulkan headers' -Wno-redundant-parens).
    for (final variable in depVariables) {
      _propagatedFlagsInto(rule, variable);
    }
    // And the ldflags of the dependencies' public configs, on a target
    // that links (_convertConfig).
    if (_links(rule)) {
      for (final variable in depVariables) {
        _propagatedLinkConfigsInto(rule, variable);
      }
    }
    // Nothing depends on a binary: what its public_deps would hand on goes
    // nowhere, and GN's own check only concerns dependents.
    if (kind == 'cc_library' || shared) {
      _checkPropagatedFlags(target, propagated);
    }

    // GN applies a dependency's all_dependent_configs to this target and to
    // everything that depends on it, through private dependencies too;
    // Bazel's implementation_deps would stop them, so the configs become
    // public deps of their own (under the condition each reaches this
    // target: a merged optional() target names its public config only
    // when the feature is on).
    _inheritedConfigsInto(rule, target);

    if (shared) {
      _sharedLibraryInterfaceInto(rule, target, publicConfigs);
    }

    // A header-only library compiles nothing: GN ignores its flags and
    // defines (they apply to no compile and propagate to no one), and so
    // does the generated rule. Its private configs stay, as
    // implementation_deps: their link flags reach the binaries that link
    // the library, as GN's do (the GTK shell's flutter_linux lists the
    // epoxy config and compiles nothing; libflutter_linux_gtk.so needs
    // -lepoxy), and their defines and include directories reach nothing,
    // which is what a private config of a target without compiles amounts
    // to in GN.
    final bool compiles = !(rule.lists['srcs']?.isEmpty ?? true);
    if (!compiles) {
      const <String>[
        'copts',
        'conlyopts',
        'cxxopts',
        _objcCoptsAttribute,
        'local_defines',
      ].forEach(rule.lists.remove);
    }
    if (compiles) {
      // GN applies chromium_code (or no_chromium_code) to every target, and
      // //flutter:config (-Wunreachable-code) to engine code: targets that
      // list it, their direct dependents, and dependents through public_deps.
      // The Bazel toolchain carries the rest. A target with neither config
      // (OCMock's ocmock_src takes chromium_code away and adds nothing) gets
      // no constant: GN gives it no default_warning_flags and no -Werror,
      // and the toolchain's own copy of that list, which is not fatal, is
      // all it has here.
      _warningSetInto(rule, target, warningSet);
      // GN links every object of a source_set into the dependent binary,
      // whereas a static_library is an archive the linker picks from. Code
      // that registers itself from static initializers (gtest suites in a
      // helper source_set, for one) relies on the former.
      if (target.rule == 'source_set') {
        rule.scalars['alwayslink'] = 'True';
      } else if (target.rule == 'static_library' &&
          library &&
          (rule.lists['hdrs']?.isEmpty ?? true)) {
        // An archive of sources whose headers another library carries
        // (icu_bidi over ICU's): buildifier would have it alwayslink,
        // which a static_library is not.
        rule.comments.add('# buildifier: disable=no-hdrs-no-alwayslink');
      }
      // GN's default include dirs, applied to every target by BUILDCONFIG.gn.
      if (layout.isMain) {
        rule.list('deps').addUnique(Condition.always, _Item(_localLabel(defaultIncludeDirsLabel)));
      }
      // The target's own flags lead, as in GN's command line (see
      // _compilerFlagsInto); the constants and the configs' flags follow.
      for (final MapEntry<String, List<_Item>> own in rule.ownFlags.entries) {
        rule.list(own.key).always.insertAll(0, own.value);
      }
    }
    // What GN leaves implicit (the headers of the tree, say) is a public
    // dependency, so that dependents outside the file see it too -- of a
    // header-only library as well, whose headers include the tree's.
    for (final String dep in implicitDeps) {
      rule.list('deps').addUnique(Condition.always, _Item(_localLabel(dep)));
    }
    // cc_binary and cc_test have no `includes`; a target's own include_dirs
    // ride a header-only library it depends on, which puts the same -I on
    // the same compiles.
    final _ListAttribute? includes = rule.lists['includes'];
    if (includes != null) {
      _dropForeignIncludeDirs(rule, includes, target);
    }
    if (kind != 'cc_library' && includes != null && !includes.isEmpty) {
      rule.lists.remove('includes');
      final helper = _Rule('cc_library', '${target.name}_include_dirs', const <String>[]);
      helper.lists['includes'] = includes;
      rules.add(helper);
      rule.list('deps').addUnique(Condition.always, _Item(':${helper.name}'));
    }
    if (shared) {
      // GN's default deps link the C++ runtime into every shared library;
      // Bazel's link_extra_libs reaches executables only.
      rule.list('deps').addUnique(Condition.always, _Item(_localLabel(cxxRuntimeLabel)));
    }
    // What the compiles read beyond GN's sources (the manifest's
    // extraSources, labels or package-relative paths): sources of the rule,
    // which the companions below take the headers of as a binary's -- or a
    // library's `hdrs`, where a header of GN's sources would be, with no
    // `public` list, so that dependents' compiles see it too (the
    // embedding's task queue header, which its suite's compiles include
    // through platform_message_handler_ios.h).
    // extraSourcesWhen lists the same under a GN variable, as GN's own
    // conditional sources are (fml's windows_shim.h under is_win), with the
    // variable as the item's note, like theirs.
    final extras = <(Condition, String?, String)>[
      for (final String extra in extraSources[target.name] ?? const <String>[])
        (Condition.always, null, extra),
      for (final MapEntry<String, List<String>> when
          in (extraSourcesWhen[target.name] ?? const <String, List<String>>{}).entries)
        for (final String extra in when.value) (ConditionVariable(when.key), when.key, extra),
    ];
    for (final (Condition condition, String? note, String extra) in extras) {
      final bool isLabel = extra.startsWith('//') || extra.startsWith(':') || extra.startsWith('@');
      final bool header = library && !explicitPublic && _headerExtensions.any(extra.endsWith);
      rule
          .list(header ? 'hdrs' : 'srcs')
          .addUnique(condition, _Item(isLabel ? _localLabel(extra) : extra, comment: note));
    }
    _splitObjcSources(rule, target, name: name, library: library, test: kind == 'cc_test');
    _splitSwiftSources(rule, target, name: name, library: library, test: kind == 'cc_test');
    rules.add(rule);
    if (name != target.name) {
      // GN's name for the library or executable, for dependents and the
      // command line.
      rules.add(_Rule('alias', target.name, const <String>[])..scalars['actual'] = '":$name"');
    }
  }

  /// The warning set's constant at the head of [rule]'s copts and, for
  /// chromium_code, the config's defines at the head of its local defines:
  /// what GN's chromium_code or no_chromium_code gives a target that
  /// compiles. With neither config, nothing.
  void _warningSetInto(_Rule rule, GnTarget target, _WarningSet warningSet) {
    if (warningSet != _WarningSet.none) {
      final constant = warningSet == _WarningSet.noChromiumCode
          ? 'FLUTTER_THIRD_PARTY_COPTS'
          : _isEngineCode(target)
          ? 'FLUTTER_COPTS'
          : 'CHROMIUM_CODE_COPTS';
      _use('//build_defs/cc:copts.bzl', constant);
      rule.list('copts').always.insert(0, _Item(constant, quoted: false));
    }
    if (warningSet == _WarningSet.chromiumCode) {
      _use('//build_defs/cc:copts.bzl', 'FLUTTER_LOCAL_DEFINES');
      rule
          .list('local_defines')
          .always
          .insert(0, const _Item('FLUTTER_LOCAL_DEFINES', quoted: false));
    }
  }

  /// The flag GN's umbrella-import check of a framework puts on its compile
  /// and its link: the build directory as a framework search path
  /// (`-F` + `rebase_path("$root_out_dir")`, which the evaluator marks as
  /// the build directory's root).
  static const String _buildDirectorySearchPath =
      '-F$rebasedPathMarker$buildDirRoot$rebasedPathMarker';

  /// Whether [target], a shared_library, is GN's umbrella-import check of a
  /// framework (the macOS shell's `_generate_symlinks_and_verify_framework_module`,
  /// the iOS shell's `copy_and_verify_framework_module`): a link against a
  /// framework the build assembles in the build directory, found through
  /// `-F$root_out_dir` -- a directory no cc rule can name, which
  /// framework_module_check (build_defs/dist/framework.bzl) assembles for
  /// its own compile and link.
  static bool _isFrameworkModuleCheck(GnTarget target) {
    return target.variables['ldflags']?.liveItems.any(
          (GnListItem item) => item.value == const GnStringValue(_buildDirectorySearchPath),
        ) ??
        false;
  }

  /// The umbrella-import check as a framework_module_check: the sources,
  /// the framework (`frameworks`' one entry, which the deps place), the
  /// flags less the search path the rule sets, the deps.
  void _convertFrameworkModuleCheck(GnTarget target) {
    _use('//build_defs/dist:framework.bzl', 'framework_module_check');
    final rule = _Rule('framework_module_check', target.name, target.comments);
    final configVariables = <GnVariable>[];
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case 'sources':
          _filesInto(rule.list('srcs'), variable);
        case 'deps':
        case 'public_deps':
          // The copies and links that place the bundle: the rule's deps
          // (a cc rule would take the actions among them as sources).
          _labelsInto(rule.list('deps'), variable, target);
        case 'frameworks':
          final List<GnValue>? frameworks = variable.unconditionalItems;
          if (frameworks == null || frameworks.length != 1 || frameworks.single is! GnStringValue) {
            throw GnError(
              variable.assignments.first.location,
              'the umbrella-import check ${target.name} must name one framework',
            );
          }
          rule.scalars['framework'] = '"${(frameworks.single as GnStringValue).value}"';
        case 'cflags_objc' || 'cflags_objcc' || 'cflags':
          _forEachItem(variable, into: rule.list('copts'), (_Element e) {
            if (e.value != const GnStringValue(_buildDirectorySearchPath)) {
              rule.list('copts').add(e.condition, _flagItem(e));
            }
          });
        case 'ldflags':
          _forEachItem(variable, into: rule.list('linkopts'), (_Element e) {
            if (e.value != const GnStringValue(_buildDirectorySearchPath)) {
              rule.list('linkopts').add(e.condition, _flagItem(e));
            }
          });
        case 'defines':
          _stringsInto(rule.list('local_defines'), variable, defines: true);
        case 'configs':
        case 'public_configs':
          configVariables.add(variable);
        case 'visibility':
          break;
        default:
          if (_ignoredVariables.contains(variable.name) ||
              variable.forwarded ||
              _isHelperVariable(variable)) {
            break;
          }
          throw GnError(
            variable.assignments.first.location,
            'variable ${variable.name} of the umbrella-import check ${target.name} is not converted yet',
          );
      }
    }
    // No `frameworks` (the iOS shell's check compiles against the bundle
    // and links nothing of it): the rule takes the one bundle the deps
    // place.
    _WarningSet warningSet = _WarningSet.chromiumCode;
    for (final variable in configVariables) {
      warningSet = _configsInto(
        rule,
        variable,
        target,
        warningSet: warningSet,
        publicConfigs: const <String>{},
        propagatedFlags: <ForwardedFlag>[],
      );
    }
    // The check's one file is first-party code to GN: -Wall -Wextra, the
    // warning list with -Werror, chromium_code's defines. A warning in a
    // header the umbrella imports fails the check there, and so here.
    _warningSetInto(rule, target, warningSet);
    rules.add(rule);
  }

  /// The pseudo-attribute a target's `cflags_objc` and `cflags_objcc`
  /// collect in, for its Objective-C library.
  static const String _objcCoptsAttribute = 'objc_copts';

  /// The Objective-C sources of [rule] (`.m`, `.mm`), which Bazel's C++ rules
  /// refuse, go to a `flutter_objc_library` beside it, `<name>_objc`
  /// (build_defs/cc/objc_library.bzl): the same headers, flags, defines and
  /// dependencies, the target's Objective-C flags besides, alwayslink as the
  /// target is, compatible where the sources are listed (the Apple
  /// platforms); [rule] depends on it under the same conditions, so that the
  /// objects link as GN links them. With no Objective-C source nothing
  /// changes, and the Objective-C flags a target lists all the same go
  /// nowhere, as in GN they apply to no compile.
  void _splitObjcSources(
    _Rule rule,
    GnTarget target, {
    required String name,
    required bool library,
    required bool test,
  }) {
    final _ListAttribute? objcCopts = rule.lists.remove(_objcCoptsAttribute);
    final _ListAttribute? srcs = rule.lists['srcs'];
    if (srcs == null) {
      return;
    }
    bool isObjc(_Item item) =>
        item.quoted && (item.text.endsWith('.m') || item.text.endsWith('.mm'));
    final objc = <(Condition, _Item)>[
      for (final (Condition, _Item) entry in srcs.sequence)
        if (isObjc(entry.$2)) entry,
    ];
    if (objc.isEmpty) {
      return;
    }
    srcs.always.removeWhere(isObjc);
    for (final Condition under in srcs.conditional.keys.toList()) {
      srcs.conditional[under]!.removeWhere(isObjc);
      if (srcs.conditional[under]!.isEmpty) {
        srcs.conditional.remove(under);
      }
    }
    srcs.sequence.removeWhere(((Condition, _Item) entry) => isObjc(entry.$2));

    _use('//build_defs/cc:objc_library.bzl', 'flutter_objc_library');
    final companion = _Rule('flutter_objc_library', '${name}_objc', <String>[
      '# The Objective-C(++) sources of $name, which cc_library takes none of',
      '# (build_defs/cc/objc_library.bzl); $name links them in on the Apple',
      '# platforms.',
    ]);
    companion.fixedCompatibility = true;
    for (final (Condition under, _Item item) in objc) {
      companion.list('srcs').addUnique(under, item);
    }
    // The headers the .mm files include: the target's, and the headers
    // among a binary's sources.
    final _ListAttribute? hdrs = rule.lists['hdrs'];
    if (hdrs != null) {
      _copyList(hdrs, companion.list('hdrs'), unique: true);
    }
    for (final (Condition under, _Item item) in srcs.sequence) {
      final int dot = item.text.lastIndexOf('.');
      if (item.quoted && dot >= 0 && _headerExtensions.contains(item.text.substring(dot))) {
        companion.list('hdrs').addUnique(under, item);
      }
    }
    for (final attribute in <String>[
      'textual_hdrs',
      'copts',
      'local_defines',
      'defines',
      'includes',
    ]) {
      final _ListAttribute? list = rule.lists[attribute];
      if (list != null && (attribute != 'includes' || library)) {
        _copyList(
          list,
          companion.list(attribute),
          unique: _Rule._setLikeAttributes.contains(attribute),
        );
      }
    }
    // GN's objcxx tool reads cflags_cc too, between the other two lists
    // ({{cflags}} {{cflags_cc}} {{cflags_objcc}}: build/toolchain/mac), and
    // GN writes a target's cflags_cc into its ninja file only when the
    // target has a C++ source: in a target of .mm files alone the variable
    // is empty. Ninja's own commands for the Mac host build show both
    // (11-23): each of its 227 .mm compiles has the target's cflags_cc,
    // -stdlib=libc++ among them, exactly when the target compiles a C++
    // file as well. So the target's C++ flags (its cxxopts: its own
    // cflags_cc and those its dependencies' public configs forward) follow
    // the copts here and precede the Objective-C flags, where the target
    // has a C++ source. Without them the Mac could not compile
    // accessibility_unittests_objc, which needs googletest's
    // -Wno-inconsistent-missing-override; with them in every such library,
    // 76 .mm files of targets without a C++ source had warnings off that
    // GN leaves on. GN's objc tool reads cflags_c in their place; this
    // rule has one list of flags, so a .m file beside C++ sources gets the
    // C++ flags too.
    final _ListAttribute? cxxopts = rule.lists['cxxopts'];
    if (cxxopts != null) {
      final Condition withCxxSource = _whereCxxSource(srcs, target);
      if (withCxxSource != Condition.never) {
        _copyList(cxxopts, companion.list('copts'), unique: false, where: withCxxSource);
      }
    }
    // The Objective-C flags, once each under a condition: GN gives
    // cflags_objc to .m and cflags_objcc to .mm compiles, and the two
    // lists are one here (see _constant). A target's own unconditional
    // flags were spliced into `always` (ownFlags) and are not in the
    // sequence, so the list is walked as _copyList walks one -- the Mac
    // found gpu_surface_metal's companion without its ARC flags (10-27).
    if (objcCopts != null) {
      final seen = <(Condition, String)>{};
      final Iterable<(Condition, _Item)> entries = objcCopts.hasOrder
          ? objcCopts.sequence
          : <(Condition, _Item)>[
              for (final _Item item in objcCopts.always) (Condition.always, item),
              for (final MapEntry<Condition, List<_Item>> entry in objcCopts.conditional.entries)
                for (final _Item item in entry.value) (entry.key, item),
            ];
      // config.gni's list has -fapplication-extension under is_mac: where
      // the target's condition does not say which Apple platform (a target
      // under shell_enable_metal), the macOS list goes under is_mac and
      // the other under its negation (iOS, when it is built).
      const isMac = ConditionVariable('is_mac');
      for (final (Condition under, _Item item) in entries) {
        if (!item.quoted && item.text == 'FLUTTER_CFLAGS_OBJC' && !_impliesMac(under)) {
          _use(_coptsBzl, 'MACOS_CFLAGS_OBJC');
          for (final (Condition split, _Item flags) in <(Condition, _Item)>[
            (under.and(isMac), const _Item('MACOS_CFLAGS_OBJC', quoted: false)),
            (under.and(isMac.negated), item),
          ]) {
            if (seen.add((split, flags.text))) {
              companion.list('copts').add(split, flags);
            }
          }
          continue;
        }
        if (seen.add((under, item.text))) {
          companion.list('copts').add(under, item);
        }
      }
    }
    for (final attribute in <String>['deps', 'implementation_deps']) {
      final _ListAttribute? list = rule.lists[attribute];
      if (list != null) {
        _copyList(list, companion.list('deps'), unique: true);
      }
    }
    for (final scalar in <String>['alwayslink', 'testonly']) {
      final String? value = rule.scalars[scalar];
      if (value != null) {
        companion.scalars[scalar] = value;
      }
    }
    // A binary's or a test's own sources: GN links the target's objects
    // whole, so the library is alwayslink (a test's .mm hold gtest
    // registrations nothing refers to); a test's is testonly, as Bazel's
    // test rules are without saying so. (Found on the Mac, 10-27:
    // fml_unittests' companion depended on testonly fixtures.)
    if (!library) {
      companion.scalars['alwayslink'] = 'True';
    }
    if (test) {
      companion.scalars['testonly'] = 'True';
    }
    // Compatible where its sources are listed, within the target's own
    // condition -- and on the Apple platforms at most, whatever the listing
    // says (applePlatforms): GN's other toolchains have no objc tool and
    // write such sources nowhere (an unconditional example_mtl.m in a file
    // Linux reads), where Bazel's objc_library fails to analyze. The target
    // depends on it under the same conditions.
    Condition listed = Condition.never;
    for (final (Condition under, _) in objc) {
      listed = listed.or(under);
      rule.list('deps').addUnique(under, _Item(':${companion.name}'));
    }
    final Condition compatible = target.condition.and(listed).and(applePlatforms);
    if (compatible != Condition.always) {
      companion.scalars['target_compatible_with'] = _compatibilityOf(compatible, target);
    }
    rules.add(companion);
    // An executable whose every compiled source is Objective-C, listed
    // outright (the Impeller SDK's Metal example), has nothing to link
    // elsewhere -- GN's ninja would link it from no objects -- so it is of
    // the Apple platforms too, within its own condition. A test is not:
    // gtest's main links it with no source of its own, as GN builds
    // testing_unittests on Linux (its one .mm under test_enable_metal);
    // nor is a target whose Objective-C is conditional, which elsewhere is
    // a binary of its other sources, or of none.
    bool compiles(_Item item) {
      final int dot = item.text.lastIndexOf('.');
      return !item.quoted || dot < 0 || !_headerExtensions.contains(item.text.substring(dot));
    }

    final bool othersRemain =
        srcs.always.any(compiles) ||
        srcs.conditional.values.any((List<_Item> items) => items.any(compiles)) ||
        srcs.sequence.any(((Condition, _Item) entry) => compiles(entry.$2));
    if (!library && !test && listed == Condition.always && !othersRemain) {
      final Condition owner = target.condition.and(applePlatforms);
      if (owner != Condition.always) {
        rule.scalars['target_compatible_with'] = _compatibilityOf(owner, target);
        rule.fixedCompatibility = true;
      }
    }
  }

  /// The Swift sources of an executable (`.swift`, which no cc rule
  /// compiles): a `flutter_swift_library` beside it, `<name>_swift`, the
  /// module named after GN's target as GN's tool("swift") names an
  /// executable's module, with the target's dependencies (the modules the
  /// sources import reach the compile through them: swift_library.bzl's
  /// aspect), the target's own swiftflags and the Swift side of its configs
  /// -- swiftflags and include directories; the link flags are the
  /// executable's own, through the configs' libraries --, alwayslink as a
  /// binary's own objects are (a Swift Testing suite's tests are found
  /// through their metadata, which nothing refers to), testonly as the
  /// target is, and of the Apple platforms; the executable links it. An
  /// executable's alone: a source_set of Swift sources is a
  /// flutter_swift_library itself ([_convertSwiftTarget]), and a library
  /// mixing Swift with other sources is not converted.
  void _splitSwiftSources(
    _Rule rule,
    GnTarget target, {
    required String name,
    required bool library,
    required bool test,
  }) {
    final _ListAttribute? srcs = rule.lists['srcs'];
    if (srcs == null) {
      return;
    }
    bool isSwift(_Item item) => item.quoted && item.text.endsWith('.swift');
    final swift = <(Condition, _Item)>[
      for (final (Condition, _Item) entry in srcs.sequence)
        if (isSwift(entry.$2)) entry,
    ];
    if (swift.isEmpty) {
      return;
    }
    if (library) {
      throw GnError(
        target.location,
        'Swift sources beside other sources in a library (${target.name}) are not converted yet',
      );
    }
    srcs.always.removeWhere(isSwift);
    for (final Condition under in srcs.conditional.keys.toList()) {
      srcs.conditional[under]!.removeWhere(isSwift);
      if (srcs.conditional[under]!.isEmpty) {
        srcs.conditional.remove(under);
      }
    }
    srcs.sequence.removeWhere(((Condition, _Item) entry) => isSwift(entry.$2));

    _use('//build_defs/cc:swift_library.bzl', 'flutter_swift_library');
    final companion = _Rule('flutter_swift_library', '${name}_swift', <String>[
      '# The Swift sources of $name, as the module GN compiles them into',
      '# (build_defs/cc/swift_library.bzl); $name links them in.',
    ]);
    companion.fixedCompatibility = true;
    for (final (Condition under, _Item item) in swift) {
      companion.list('srcs').addUnique(under, item);
    }
    companion.scalars['module_name'] = '"${target.name}"';
    final GnVariable? swiftflags = target.variables['swiftflags'];
    if (swiftflags != null) {
      _swiftFlagsInto(companion, swiftflags, Condition.always);
    }
    final applied = <GnTarget>{};
    for (final variableName in const <String>[
      'configs',
      'public_configs',
      'all_dependent_configs',
    ]) {
      final GnVariable? variable = target.variables[variableName];
      if (variable == null) {
        continue;
      }
      for (final GnAssignment assignment in variable.assignments) {
        if (assignment.op == '-=') {
          // The warning sets and the toolchain's configs: C and C++
          // compiler settings, nothing of a Swift compile.
          continue;
        }
        for (final _Element element in _elements(assignment, withComments: true)) {
          final String config = _string(element);
          final bool mapped =
              configEffects.containsKey(config) || configEffects.containsKey(_gnLabel(config));
          final GnTarget? known = config.startsWith(':')
              ? localConfigs[config.substring(1)]
              : (mapped ? null : _remoteConfig(config));
          if (known != null) {
            _swiftConfigInto(
              companion,
              known,
              element.condition,
              applied,
              linkFlags: false,
              package: config.startsWith(':') ? null : _gnPackageOf(_gnLabel(config)),
            );
          }
        }
      }
    }
    final _ListAttribute? deps = rule.lists['deps'];
    if (deps != null) {
      _copyList(deps, companion.list('deps'), unique: true);
    }
    if (layout.isMain) {
      companion
          .list('deps')
          .addUnique(Condition.always, _Item(_localLabel(defaultIncludeDirsLabel)));
    }
    for (final String dep in implicitDeps) {
      companion.list('deps').addUnique(Condition.always, _Item(_localLabel(dep)));
    }
    if (test) {
      companion.scalars['testonly'] = 'True';
    }
    final Condition compatible = target.condition.and(applePlatforms);
    if (compatible != Condition.always) {
      companion.scalars['target_compatible_with'] = _compatibilityOf(compatible, target);
    }
    rule.list('deps').addUnique(Condition.always, _Item(':${companion.name}'));
    rules.add(companion);
  }

  /// What GN counts as a C++ source (its SOURCE_CPP).
  static const Set<String> _cxxSourceExtensions = <String>{'.cc', '.cpp', '.cxx', '.c++'};

  /// The condition under which [srcs], a target's sources without the
  /// Objective-C ones, has a C++ source: under it GN gives the target's
  /// `cflags_cc` to its Objective-C++ compiles, and otherwise not
  /// ([_splitObjcSources]).
  static Condition _whereCxxSource(_ListAttribute srcs, GnTarget target) {
    String extensionOf(_Item item) {
      final int dot = item.text.lastIndexOf('.');
      return dot < 0 ? '' : item.text.substring(dot);
    }

    bool isCxx(_Item item) => item.quoted && _cxxSourceExtensions.contains(extensionOf(item));
    if (srcs.always.any(isCxx)) {
      return Condition.always;
    }
    // With no C++ source outright, every other source has to say what it
    // is: a list by name or another target's output may hold one.
    for (final _Item item in srcs.items) {
      final String extension = extensionOf(item);
      if (!item.quoted ||
          !(_sourceExtensions.contains(extension) || _headerExtensions.contains(extension))) {
        throw GnError(
          target.location,
          '${target.name} lists ${item.text} beside Objective-C sources and no C++ source '
          'outright: whether the target has a C++ source, which decides whether its '
          'Objective-C++ compiles get cflags_cc, cannot be told from it',
        );
      }
    }
    final under = <Condition>[
      for (final MapEntry<Condition, List<_Item>> entry in srcs.conditional.entries)
        if (entry.value.any(isCxx)) entry.key,
    ];
    return under.isEmpty ? Condition.never : Condition.disjunction(under);
  }

  /// Copies [from]'s items into [to] under their conditions, in order; with
  /// [where], under their conditions and it.
  static void _copyList(
    _ListAttribute from,
    _ListAttribute to, {
    required bool unique,
    Condition where = Condition.always,
  }) {
    final Iterable<(Condition, _Item)> entries = from.hasOrder
        ? from.sequence
        : <(Condition, _Item)>[
            for (final _Item item in from.always) (Condition.always, item),
            for (final MapEntry<Condition, List<_Item>> entry in from.conditional.entries)
              for (final _Item item in entry.value) (entry.key, item),
          ];
    for (final (Condition under, _Item item) in entries) {
      final Condition when = where == Condition.always ? under : under.and(where);
      if (when == Condition.never) {
        continue;
      }
      if (unique) {
        to.addUnique(when, item);
      } else {
        to.add(when, item);
      }
    }
  }

  /// An include directory in another repository (`include_dirs =
  /// [ "${spirv_headers}/include" ]`) has no `includes` form, which is
  /// package-relative. When the target depends on that repository, the
  /// directory is the one its dependency's public config carries (the GN
  /// pattern: a dependency plus its include dir), so it is dropped with a
  /// note; otherwise it is an error.
  void _dropForeignIncludeDirs(_Rule rule, _ListAttribute includes, GnTarget target) {
    // The repositories the target depends on, through targets of this file
    // too.
    final depRepositories = <String>{};
    final visited = <String>{};
    void visit(GnTarget t) {
      if (!visited.add(t.name)) {
        return;
      }
      for (final name in <String>['deps', 'public_deps']) {
        for (final GnAssignment a in t.variables[name]?.assignments ?? const <GnAssignment>[]) {
          for (final GnValue v in a.items) {
            if (v is! GnStringValue) {
              continue;
            }
            final String label = bazelLabel(v.value, package: gnPackage, location: a.location);
            if (label.startsWith('@')) {
              final int slashes = label.indexOf('//');
              depRepositories.add(slashes < 0 ? label : label.substring(0, slashes));
            } else if (label.startsWith(':')) {
              final GnTarget? local = localTargets[label.substring(1)];
              if (local != null) {
                visit(local);
              }
            }
          }
        }
      }
    }

    visit(target);
    bool foreign(_Item item) => item.text.startsWith('@');
    for (final item in <_Item>[
      ...includes.always.where(foreign),
      for (final List<_Item> items in includes.conditional.values) ...items.where(foreign),
    ]) {
      final String repository = item.text.substring(0, item.text.indexOf('//'));
      // Without a dependency on the repository the directory cannot be
      // expressed, and the target cannot need it beyond what its own
      // dependencies carry: a file-wide GN config applied where nothing
      // includes from that tree. The sandboxed compile is the check.
      rule.comments.add(
        depRepositories.contains(repository)
            ? '# include_dirs: ${item.text} comes with the dependency on $repository.'
            : '# include_dirs: ${item.text} dropped; no dependency on $repository carries it.',
      );
    }
    includes.always.removeWhere(foreign);
    for (final List<_Item> items in includes.conditional.values) {
      items.removeWhere(foreign);
    }
    includes.conditional.removeWhere((Condition c, List<_Item> items) => items.isEmpty);
  }

  /// Whether GN compiles [target] with //flutter:config (-Wunreachable-code,
  /// the FLUTTER_COPTS/CHROMIUM_CODE_COPTS difference): it lists the config
  /// itself, privately or publicly, or depends -- over `deps` or
  /// `public_deps` alike -- on a target that hands it on
  /// ([_forwardsFlutterConfig]).
  bool _isEngineCode(GnTarget target) {
    if (_listsFlutterConfig(target, gnPackage, const <String>[
      'configs',
      'public_configs',
      'all_dependent_configs',
    ])) {
      return true;
    }
    final visiting = <String>{};
    for (final name in const <String>['deps', 'public_deps']) {
      for (final String dep in _stringItems(target, name)) {
        if (_forwardsFlutterConfig(
          absoluteGnLabel(dep, package: gnPackage, implicitName: true),
          visiting,
        )) {
          return true;
        }
      }
    }
    return false;
  }

  /// Whether the target [gnLabel] hands //flutter:config to its dependents:
  /// lists it among its public configs, or depends publicly on a target
  /// that does (GN applies a dependency's public configs to the dependent
  /// and forwards them along the dependency's own public_deps; impellerc
  /// gets fml's through compiler_lib's public_deps). A target of this file
  /// is read from this conversion, one of another file from that file's
  /// evaluation under the run's assumptions (dependency_resolver); a file
  /// the resolver cannot read (a synced tree's, the secondary tree's
  /// fontconfig facade) hands nothing. display_list's dl_path depends on
  /// impeller/geometry, which lists the config privately, and GN compiles
  /// it without -Wunreachable-code.
  bool _forwardsFlutterConfig(String gnLabel, Set<String> visiting) {
    if (!visiting.add(gnLabel)) {
      return false;
    }
    final int colon = gnLabel.indexOf(':');
    final String directory = gnLabel.substring(0, colon);
    final GnTarget? target = directory == gnPackage
        ? localTargets[gnLabel.substring(colon + 1)]
        : forwarded.targetOf(gnLabel);
    if (target == null) {
      return false;
    }
    if (_listsFlutterConfig(target, directory, const <String>[
      'public_configs',
      'all_dependent_configs',
    ])) {
      return true;
    }
    for (final String dep in _stringItems(target, 'public_deps')) {
      if (_forwardsFlutterConfig(
        absoluteGnLabel(dep, package: directory, implicitName: true),
        visiting,
      )) {
        return true;
      }
    }
    return false;
  }

  /// Whether [target], of GN directory [directory], names //flutter:config
  /// in one of [variables].
  static bool _listsFlutterConfig(GnTarget target, String directory, List<String> variables) {
    for (final name in variables) {
      for (final String item in _stringItems(target, name)) {
        if (absoluteGnLabel(item, package: directory, implicitName: true) == flutterConfigLabel) {
          return true;
        }
      }
    }
    return false;
  }

  /// The strings [target]'s [variable] is assigned (`=`, `+=`), under any
  /// condition. A `-=` is passed over rather than applied: GN's
  /// `configs -= [ x ]` takes out an item BUILDCONFIG put there, which the
  /// file's own list never held, and //flutter:config is never taken out.
  static Iterable<String> _stringItems(GnTarget target, String variable) sync* {
    for (final GnAssignment a
        in target.variables[variable]?.assignments ?? const <GnAssignment>[]) {
      if (a.op == '-=') {
        continue;
      }
      for (final GnValue v in a.items) {
        if (v is GnStringValue) {
          yield v.value;
        }
      }
    }
  }

  /// The attribute the flags of a GN flag variable (`cflags`, `cflags_c`,
  /// ...) collect in. GN's tools read the variables by language -- a C
  /// compile gets `cflags` and `cflags_c`, a C++ one `cflags` and
  /// `cflags_cc` -- and so do the attributes. The Objective-C flags go to
  /// the target's Objective-C library ([_splitObjcSources]), not to its C++
  /// compiles.
  static String _flagAttribute(String variable) => switch (variable) {
    'cflags_c' => 'conlyopts',
    'cflags_cc' => 'cxxopts',
    'cflags_objc' || 'cflags_objcc' => _objcCoptsAttribute,
    _ => 'copts',
  };

  /// `cflags*` of a target or a config into the rule's flag attributes,
  /// under [condition] on top of each item's own. A target's [own] flags
  /// come before every config's in GN's command line (lib/ui turns
  /// `-Wimplicit-float-conversion` on and `default_warning_flags` then turns
  /// its int-to-float part back off), so they are kept apart and rendered
  /// ahead of the copts constants; a flag under a condition still follows,
  /// in its `select()`.
  void _compilerFlagsInto(
    _Rule rule,
    GnVariable variable,
    Condition condition, {
    bool own = false,
  }) {
    final String attribute = _flagAttribute(variable.name);
    _forEachItem(variable, into: rule.list(attribute), (_Element e) {
      final _Item item = _flagItem(e);
      // GN's compiler config fixes the language standard in its own
      // cflags_c/cflags_cc, which follow every target's flags, so a
      // target's -std= or /std: never takes effect there (skcms asks for
      // C11 and compiles C++20). Bazel's copts come last and would win.
      if (item.quoted && isLanguageStandardFlag(item.text)) {
        return;
      }
      final Condition under = condition.and(e.condition);
      if (own && under == Condition.always) {
        rule.ownFlags.putIfAbsent(attribute, () => <_Item>[]).add(item);
        return;
      }
      rule.list(attribute).add(under, item);
    });
  }

  /// The flags a dependency hands its dependents through a public config
  /// ([forwarded]), added to the rule that lists the dependency, under the
  /// dependency's condition and the flag's own, each to the attribute of
  /// its GN variable ([_flagAttribute]): the Vulkan allocator's config
  /// turns warnings off in `cflags_cc`, which GN gives the C++ compiles of
  /// whoever depends on it and not the C ones (the Impeller SDK's C
  /// examples). With [byLanguage] off they all go to `copts`, for a macro
  /// that takes no other attribute ([_templateCoptsInto]).
  void _propagatedFlagsInto(_Rule rule, GnVariable variable, {bool byLanguage = true}) {
    _forEachItem(variable, into: _ListAttribute(), (_Element e) {
      for (final ForwardedFlag flag in forwarded.flagsOf(_gnLabel(_string(e)))) {
        // The flag's condition under this file's assumptions (a platform
        // the file defers, manifest.dart's `assume`, is a constant here
        // where the dependency's file has it as a condition).
        final Condition under = assumptions.apply(e.condition.and(flag.condition));
        if (under == Condition.never) {
          continue;
        }
        final _Item item = switch (flag.flag) {
          GnStringValue(:final String value) => _Item(
            _tokenizerEscaped(value),
            comment: 'from ${_string(e)}',
          ),
          _ => _flagValueItem(flag.flag, e, comment: 'from ${_string(e)}'),
        };
        rule.list(byLanguage ? _flagAttribute(flag.variable) : 'copts').addUnique(under, item);
      }
    });
  }

  /// The ldflags a dependency's public configs hand this target's link
  /// ([DependencyResolver.linkConfigsOf]): a dependency on each such
  /// config's ldflags library (_convertConfig), under the condition the
  /// config reaches this target.
  void _propagatedLinkConfigsInto(_Rule rule, GnVariable variable) {
    _forEachItem(variable, into: _ListAttribute(), (_Element e) {
      for (final ForwardedLinkConfig config in forwarded.linkConfigsOf(_gnLabel(_string(e)))) {
        final Condition under = assumptions.apply(e.condition.and(config.condition));
        if (under == Condition.never) {
          continue;
        }
        final String label = _ldflagsLibrary(config.config, e.assignment.location);
        rule
            .list('deps')
            .addUnique(under, _Item(_localLabel(label), comment: 'from ${_string(e)}'));
      }
    });
  }

  /// The flags the public dependencies of [variable] hand this target
  /// ([forwarded]), which GN hands on to its dependents in turn -- public
  /// configs travel along public_deps chains -- collected into
  /// [propagated] for [_checkPropagatedFlags].
  void _forwardedFlagsInto(List<ForwardedFlag> propagated, GnVariable variable, GnTarget target) {
    _forEachItem(variable, into: _ListAttribute(), (_Element e) {
      if (_isUnconvertedDep(target, _string(e))) {
        return;
      }
      for (final ForwardedFlag flag in forwarded.flagsOf(_gnLabel(_string(e)))) {
        propagated.add(forwardedUnder(e.condition, flag));
      }
    });
  }

  /// A target that hands compiler flags to its dependents -- through its
  /// own public configs, or those of its public_deps, which GN forwards --
  /// is read twice: by its own conversion, into [propagated], and by its
  /// dependents' through dependency_resolver.dart. The two readings must agree,
  /// or the dependents compile with other flags than the owner's file says.
  void _checkPropagatedFlags(GnTarget target, List<ForwardedFlag> propagated) {
    final Set<ForwardedFlag> actual = propagated.toSet();
    final Set<ForwardedFlag> derived = publicFlagsOf(
      target,
      gnPackage: gnPackage,
      localConfigs: localConfigs,
      forwarded: forwarded.flagsOf,
      remoteConfig: forwarded.configOf,
    ).toSet();
    if (derived.length != actual.length || !derived.containsAll(actual)) {
      throw GnError(
        target.location,
        'converting $gnPackage:${target.name} finds it handing ${_describe(actual)} to its '
        'dependents, and dependency_resolver.dart derives ${_describe(derived)}: the two '
        'readings of its public configs and public_deps disagree',
      );
    }
  }

  static String _describe(Set<ForwardedFlag> flags) {
    return <String>[
      for (final ForwardedFlag f in flags)
        <String>[
          '${f.flag}',
          if (f.variable != 'cflags') '(${f.variable})',
          if (f.condition != Condition.always) 'under `${f.condition}`',
        ].join(' '),
    ].toString();
  }

  /// A GN label as written in this file, as `//dir:name`.
  String _gnLabel(String value) => absoluteGnLabel(value, package: gnPackage, implicitName: true);

  /// The package of an absolute GN label (`//dir` of `//dir:name`).
  static String _gnPackageOf(String label) => label.substring(0, label.indexOf(':'));

  /// Whether [rule] links -- an executable, a test, a shared library --
  /// rather than being linked: where GN applies ldflags.
  static bool _links(_Rule rule) =>
      rule.kind != 'cc_library' &&
      rule.kind != 'flutter_objc_library' &&
      rule.kind != 'flutter_swift_library';

  /// The config() a GN label (`//dir:name`) names: one of this file, or of
  /// another converted file, through the resolver; null for a config the
  /// tables hold the effect of (configEffects), or of a file the converter
  /// does not read.
  GnTarget? _configAt(String label) {
    if (configEffects.containsKey(label)) {
      return null;
    }
    if (_gnPackageOf(label) == gnPackage) {
      final GnTarget? local = localConfigs[label.substring(label.indexOf(':') + 1)];
      if (local != null) {
        return local;
      }
    }
    return forwarded.configOf(label);
  }

  /// Whether [config], the config() of GN label [label], brings ldflags to
  /// what it applies to: its own, or those of a config it lists
  /// ([bringsLdflags]).
  bool _bringsLdflags(GnTarget config, String label) =>
      bringsLdflags(config, label: label, configAt: _configAt);

  /// The library that holds the ldflags of the config of GN label [config]:
  /// the one the tables name for a config they map to its link flags alone
  /// ([isLinkFlagsLibrary]), else the converted config's `<name>_ldflags`
  /// (_convertConfig).
  String _ldflagsLibrary(String config, GnLocation location) {
    final ConfigEffect? effect = configEffects[config];
    if (effect is ConfigDependency && effect.linkFlags) {
      return effect.label;
    }
    return bazelLabel('$config$ldflagsSuffix', package: gnPackage, location: location);
  }

  /// The ldflags libraries of the configs a config of this file lists --
  /// [variable], its `configs` -- as dependencies of [rule], each under
  /// [under] and the condition it is listed under: GN applies a config's
  /// configs wherever it applies the config (_convertConfig).
  void _listedLdflagsInto(_Rule rule, GnVariable variable, Condition under) {
    for (final GnListItem item in variable.liveItems) {
      final GnValue value = item.value;
      if (value is! GnStringValue) {
        continue;
      }
      final String label = _gnLabel(value.value);
      final GnTarget? listed = _configAt(label);
      final Condition when = assumptions.apply(under.and(item.condition));
      if (listed == null || !_bringsLdflags(listed, label) || when == Condition.never) {
        continue;
      }
      final String library = bazelLabel(
        '$label$ldflagsSuffix',
        package: gnPackage,
        location: item.assignment.location,
      );
      rule.list('deps').addUnique(when, _Item(_localLabel(library)));
    }
  }

  /// config("x") becomes a header-only library carrying the defines, include
  /// directories, libraries and frameworks, which dependents list in deps;
  /// Bazel propagates those the way GN propagates a config. Its ldflags are
  /// a second library's, `x_ldflags`, which only what GN applies them to
  /// depends on (below). Compiler flags cannot
  /// travel that way: a target of this file that lists the config gets them
  /// inlined (and its dependents, for a public config, derive them from
  /// this file: dependency_resolver.dart); a config with flags that no target
  /// here lists is refused.
  void _convertConfig(GnTarget target) {
    _use('@rules_cc//cc:defs.bzl', 'cc_library');
    final rule = _Rule('cc_library', target.name, target.comments);
    for (final GnVariable variable in target.variables.values) {
      switch (variable.name) {
        case final String name when !_configVariables.contains(name):
          // A local of the config block: scratch for the values below. GN
          // rejects an assignment nothing reads ("had no effect"), unless
          // the name starts with `_`, so a name outside config()'s own
          // variables is one the block itself uses (the Linux shell's
          // `warning_flags`, read by its cflags and cflags_cc).
          break;
        case 'defines':
          _stringsInto(rule.list('defines'), variable, defines: true);
        case 'include_dirs':
          // A directory outside the tree is a compile flag (see
          // _includeDirsInto), carried as the cflags are: by the targets of
          // this file that list the config.
          if (variable.liveItems.any((GnListItem i) => i.value is GnExpandedString) &&
              !locallyUsedConfigs.contains(target.name)) {
            throw GnError(
              variable.assignments.first.location,
              'include_dirs of ${target.name} names a directory outside the tree, a compile '
              'flag Bazel cannot propagate, and no target of this file lists the config; '
              'convert it by hand',
            );
          }
          _includeDirsInto(rule, variable, Condition.always, treeOnly: true);
        case 'libs':
        case 'frameworks':
          _linkFlagsInto(rule, variable);
        case 'ldflags':
          // In a library of their own (below).
          break;
        case 'visibility':
          // Local configs are only ever used by their own package.
          break;
        case 'lib_dirs':
          // The Swift library directories (dropped: flutter_swift_library
          // carries them), or a directory outside the tree as a link flag
          // (see _libraryDirsInto); a Swift target listing the config takes
          // its swiftflags (_swiftConfigInto), a C/C++ one none.
          _libraryDirsInto(rule, variable, Condition.always);
        case 'framework_dirs':
          _frameworkDirsInto(rule, variable, Condition.always);
        case 'swiftflags':
          break;
        case 'configs':
          // A config's own configs apply wherever it applies: dependencies.
          // The ldflags they bring travel apart, as its own do (below). A
          // listed config that the tables map to its link flags alone would
          // ride the dependency to every link; none is listed so today.
          for (final GnListItem item in variable.liveItems) {
            final GnValue value = item.value;
            if (value is GnStringValue && isLinkFlagsLibrary(_gnLabel(value.value))) {
              throw GnError(
                item.assignment.location,
                'config ${target.name} lists ${value.value}, a config of link flags alone '
                '(configEffects): not converted yet',
              );
            }
          }
          _labelsInto(rule.list('deps'), variable, target);
        case 'cflags' || 'cflags_c' || 'cflags_cc' || 'cflags_objc' || 'cflags_objcc'
            when locallyUsedConfigs.contains(target.name):
          // Carried by the targets of this file that list the config.
          break;
        default:
          if (variable.forwarded) {
            break;
          }
          // `cflags_objcc = []`, `lib_dirs = []`: nothing to propagate.
          _requireEmpty(
            variable,
            why:
                'config variable ${variable.name} cannot be propagated by Bazel; convert it by hand',
          );
      }
    }
    rules.add(rule);
    // The config's ldflags, in a library of their own beside it. GN gives
    // a config's ldflags to the link of the target the config applies to
    // and lets them go no further: on a library they do nothing, and they
    // reach a dependent's link only through public_configs (direct
    // dependents, and on along public_deps) or all_dependent_configs.
    // Bazel hands a library's linkopts to everything that links it, so
    // the ldflags cannot sit with the defines and the libraries, which do
    // travel that way: only what GN applies them to depends on this
    // library (_configsInto, _propagatedLinkConfigsInto). SwiftShader's
    // WSI has `-weak_framework Metal` in a public config; its driver, a
    // direct dependent, links Metal weakly, and flutter_tester, which
    // reaches WSI through a static library, does not. A config that lists
    // another brings that one's ldflags wherever it applies itself, so its
    // ldflags library depends on the other's (ANGLE's angle_backend_config
    // lists the Metal backend's config, which links Metal weakly).
    if (_bringsLdflags(target, '$gnPackage:${target.name}')) {
      final linkRule = _Rule('cc_library', '${target.name}$ldflagsSuffix', const <String>[]);
      final GnVariable? ldflags = target.variables['ldflags'];
      if (ldflags != null) {
        _linkFlagsInto(linkRule, ldflags);
      }
      final GnVariable? listed = target.variables['configs'];
      if (listed != null) {
        _listedLdflagsInto(linkRule, listed, Condition.always);
      }
      rules.add(linkRule);
    }
  }

  /// The variables GN's config() reads (`gn help config`); anything else in
  /// a config block is a local.
  static const Set<String> _configVariables = <String>{
    ...flagVariables,
    'asmflags',
    'configs',
    'defines',
    'framework_dirs',
    'frameworks',
    'include_dirs',
    'inputs',
    'ldflags',
    'lib_dirs',
    'libs',
    'precompiled_header',
    'precompiled_source',
    'rustenv',
    'rustflags',
    'swiftflags',
    'testonly',
    'visibility',
    'weak_frameworks',
  };

  /// Copies a private config of this file into [rule] (see [_configsInto]).
  /// [use] is the assignment that listed the config; its condition applies
  /// on top of the config's own. With [flagsOnly], only the compiler flags
  /// (what a public config cannot carry as a dependency).
  void _inlineConfig(_Rule rule, GnTarget config, GnAssignment use, {bool flagsOnly = false}) {
    for (final GnVariable variable in config.variables.values) {
      if (flagVariables.contains(variable.name)) {
        _compilerFlagsInto(rule, variable, use.condition);
        continue;
      }
      if (variable.name == 'include_dirs') {
        // A directory outside the tree is a compile flag like the cflags
        // (see _includeDirsInto): inlined whichever way the config is
        // listed; the directories of the tree only with the rest.
        _includeDirsInto(rule, variable, use.condition, flagsOnly: flagsOnly);
        continue;
      }
      if (flagsOnly) {
        continue;
      }
      final String attribute;
      switch (variable.name) {
        case final String name when !_configVariables.contains(name):
          // A local of the config block (see _convertConfig).
          continue;
        case 'defines':
          attribute = 'local_defines';
        case 'ldflags' when !_links(rule):
          // A library links nothing, and ldflags go no further than the
          // target they apply to (_convertConfig).
          continue;
        case 'libs' || 'frameworks' || 'ldflags':
          _linkFlagsInto(rule, variable, under: use.condition);
          continue;
        case 'visibility':
          continue;
        case 'lib_dirs':
          _libraryDirsInto(rule, variable, use.condition);
          continue;
        case 'framework_dirs':
          _frameworkDirsInto(rule, variable, use.condition);
          continue;
        case 'swiftflags':
          // Flags of a Swift compile, of which this target has none.
          continue;
        case 'configs':
          // The config's own configs apply to the target along with it.
          if (!flagsOnly) {
            _forEachItem(variable, into: rule.list('deps'), (_Element e) {
              final String label = bazelLabel(
                _string(e),
                package: gnPackage,
                location: e.assignment.location,
              );
              rule
                  .list('deps')
                  .addUnique(use.condition.and(e.condition), _Item(_localLabel(label)));
            });
            // And the ldflags they bring, where the target links
            // (_convertConfig).
            if (_links(rule)) {
              _listedLdflagsInto(rule, variable, use.condition);
            }
          }
          continue;
        default:
          if (variable.forwarded) {
            continue;
          }
          _requireEmpty(
            variable,
            why:
                'config variable ${variable.name} of ${config.name} cannot be applied to '
                '${rule.name} by Bazel; convert it by hand',
          );
          continue;
      }
      _forEachItem(variable, into: rule.list(attribute), (_Element e) {
        final String text = switch (attribute) {
          'includes' => _filePath(_string(e), e.assignment.location),
          'local_defines' => _tokenizerEscaped(_defineText(_string(e), e)),
          _ => _tokenizerEscaped(_string(e)),
        };
        final item = _Item(text, comment: e.note, before: <String>[...e.comments.before]);
        rule.list(attribute).addUnique(use.condition.and(e.condition), item);
      });
    }
  }

  /// Accepts a variable only while it holds nothing.
  void _requireEmpty(GnVariable variable, {String? why}) {
    final List<GnValue>? items = variable.unconditionalItems;
    if (items == null || items.isNotEmpty) {
      throw GnError(
        variable.assignments.first.location,
        why ?? 'variable ${variable.name} is not converted yet',
      );
    }
  }

  /// `libs`, `frameworks` and `ldflags` all become `linkopts`; [under] is
  /// the condition of the listing that brings them (an inlined config's).
  void _linkFlagsInto(_Rule rule, GnVariable variable, {Condition under = Condition.always}) {
    final _ListAttribute linkopts = rule.list('linkopts');
    switch (variable.name) {
      case 'libs':
        _forEachItem(variable, into: linkopts, (_Element e) {
          final String lib = _string(e);
          if (lib.contains('/')) {
            throw GnError(e.assignment.location, 'library path $lib in libs is not supported');
          }
          // GN's link line names a library by the toolchain's lib_switch
          // and the name: `-l` on the POSIX toolchains; nothing on Windows
          // (build/toolchain/win), where the name is the file's
          // (`OpenGL32.lib`) and the linker takes it as an input.
          final flag = lib.endsWith('.lib') ? lib : '-l$lib';
          linkopts.add(under.and(e.condition), _item(flag, e));
        });
      case 'frameworks':
        _forEachItem(variable, into: linkopts, (_Element e) {
          final String framework = _string(e).replaceFirst(RegExp(r'\.framework$'), '');
          linkopts
            ..add(under.and(e.condition), _item('-framework', e, note: false))
            ..add(under.and(e.condition), _Item(framework, comment: e.note));
        });
      case 'ldflags':
        _forEachItem(variable, into: linkopts, (_Element e) {
          if (e.value is! GnStringValue || !_rawString(e).contains(rebasedPathMarker)) {
            linkopts.add(
              under.and(e.condition),
              e.value is GnStringValue
                  ? _item(_tokenizerEscaped(_string(e)), e)
                  : _flagValueItem(_withoutExecutableRelativePrefix(e.value), e),
            );
            return;
          }
          // A flag naming a source file through rebase_path(..., root_build_dir)
          // (a linker version script): the file is a linker input, and the
          // flag names it with $(execpath), which Bazel expands in linkopts.
          final List<String> parts = _rawString(e).split(rebasedPathMarker);
          if (parts.length.isEven) {
            throw GnError(e.assignment.location, 'unbalanced rebased path in ldflags');
          }
          final out = StringBuffer();
          for (var i = 0; i < parts.length; i++) {
            if (i.isEven) {
              out.write(_tokenizerEscaped(parts[i]));
              continue;
            }
            final String path = parts[i];
            if (path.startsWith('$genDirRoot/') || path.startsWith(buildDirRoot)) {
              throw GnError(
                e.assignment.location,
                'only a source file can be named in ldflags; $path is generated',
              );
            }
            final String file = _filePath(path, e.assignment.location);
            final label = file.startsWith('//') || file.startsWith('@') ? file : ':$file';
            rule.list('additional_linker_inputs').addUnique(Condition.always, _Item(label));
            out.write('\$(execpath $label)');
          }
          linkopts.add(under.and(e.condition), _item(out.toString(), e));
        });
    }
  }

  // -------------------------------------------------------------------------
  // Variables
  // -------------------------------------------------------------------------

  /// Calls [visit] for every item of a list variable with the condition it
  /// is appended under ([GnVariable.liveItems]: removals only
  /// unconditionally).
  ///
  /// The comments on the `=` that defined the variable describe the whole
  /// list and go above [into], the attribute the items end up in; comments on
  /// a `+=` describe the addition and go with its first item.
  void _forEachItem(
    GnVariable variable,
    void Function(_Element) visit, {
    required _ListAttribute into,
  }) {
    for (final GnAssignment assignment in variable.assignments) {
      if (assignment.op == '=') {
        into.comments.addAll(assignment.comments);
      }
    }
    // A compiler flag list's `-isystem <rebased include dir>` pairs go (see
    // withoutSystemIncludeDirs); the resolver drops them the same way for
    // the flags a config hands on.
    final List<GnListItem> items = flagVariables.contains(variable.name)
        ? withoutSystemIncludeDirs(variable.liveItems)
        : variable.liveItems;
    for (final item in items) {
      visit(_element(item, withComments: item.assignment.op == '+='));
    }
  }

  /// The elements of one assignment; with [withComments], the comment lines
  /// before the assignment itself go with its first element.
  static List<_Element> _elements(GnAssignment assignment, {required bool withComments}) {
    return <_Element>[
      for (var i = 0; i < assignment.items.length; i++)
        _element(GnListItem(assignment, i), withComments: withComments),
    ];
  }

  static _Element _element(GnListItem item, {required bool withComments}) {
    final GnAssignment assignment = item.assignment;
    return _Element(
      item.condition,
      item.value,
      assignment,
      item.index == 0 && withComments && assignment.comments.isNotEmpty
          ? GnItemComments(
              before: <String>[...assignment.comments, ...item.comments.before],
              suffix: item.comments.suffix,
            )
          : item.comments,
    );
  }

  static String _string(_Element element) {
    final String value = _rawString(element);
    if (value.contains(rebasedPathMarker)) {
      throw GnError(
        element.assignment.location,
        'a rebase_path(..., root_build_dir) result is only usable in the args of an action()',
      );
    }
    return value;
  }

  /// [_string] for an action's args, where a rebased path belongs. A label
  /// whose only expansion is its toolchain
  /// (`"$dart_src/runtime/bin:analyze_snapshot($host_toolchain)"`) is kept
  /// as written, for the label table to read the toolchain off.
  static String _rawString(_Element element) {
    final GnValue value = element.value;
    if (value is GnExpandedString) {
      final List<GnValue> parts = value.parts;
      if (parts.length == 3 &&
          parts[0] is GnStringValue &&
          parts[1] is GnReference &&
          parts[2] == const GnStringValue(')') &&
          (parts[0] as GnStringValue).value.endsWith('(')) {
        return '${(parts[0] as GnStringValue).value}\$${(parts[1] as GnReference).name})';
      }
    }
    if (value is! GnStringValue) {
      throw GnError(element.assignment.location, 'expected a string, got $value');
    }
    return value.value;
  }

  /// An item for [element] with its comments; [note] false leaves the line
  /// comment for a following item.
  static _Item _item(
    String text,
    _Element element, {
    bool quoted = true,
    bool expression = false,
    bool note = true,
  }) {
    return _Item(
      text,
      quoted: quoted,
      expression: expression,
      comment: note ? element.note : null,
      before: element.comments.before,
    );
  }

  _Item _flagItem(_Element element) => _flagValueItem(element.value, element);

  /// A flag [value] as an item: a string escaped for Bazel's tokenizer, a
  /// reference its constant, a string around references an expression.
  /// [element] is the listing the flag comes from (its comments; the
  /// condition the Objective-C constant is chosen under).
  _Item _flagValueItem(GnValue value, _Element element, {String? comment}) {
    switch (value) {
      case GnStringValue(value: final String text):
        return _item(_tokenizerEscaped(text), element).withComment(comment);
      case GnReference(:final String name):
        return _item(_constant(name, element), element, quoted: false).withComment(comment);
      case GnExpandedString(:final List<GnValue> parts):
        // `"X=\"$engine_version\""` as `"X=\\\"" + ENGINE_VERSION + "\\\""`; the
        // constant's value is taken as it is.
        final String text = parts
            .map(
              (GnValue part) => switch (part) {
                GnReference(:final String name) => _constant(name, element),
                _ => _Item(_tokenizerEscaped((part as GnStringValue).value)).starlark,
              },
            )
            .join(' + ');
        return _item(text, element, quoted: false, expression: true).withComment(comment);
      default:
        throw GnError(element.assignment.location, 'unexpected flag value $value');
    }
  }

  /// An rpath relative to the executable, of a directory outside the tree:
  /// `-Wl,-rpath,@executable_path/$_platform_framework_path`, where the
  /// path was rebased against GN's build directory (darwin/common's
  /// swift_testing_config, for the Testing framework). In GN's layout the
  /// executable sits in that directory, so the rpath names the platform's
  /// Frameworks directory itself; Bazel's executable sits elsewhere, and
  /// the directory is named as it is -- the `@executable_path/` (or
  /// `@loader_path/`) before the constant goes. Anything else is itself.
  static GnValue _withoutExecutableRelativePrefix(GnValue value) {
    if (value case GnExpandedString(:final List<GnValue> parts)
        when parts.length >= 2 && parts[0] is GnStringValue && parts[1] is GnReference) {
      final String head = (parts[0] as GnStringValue).value;
      for (final prefix in const <String>['@executable_path/', '@loader_path/']) {
        if (head.endsWith(prefix)) {
          return GnExpandedString(<GnValue>[
            GnStringValue(head.substring(0, head.length - prefix.length)),
            ...parts.sublist(1),
          ]);
        }
      }
    }
    return value;
  }

  /// [value] with [prefix] before it: a directory as the flag that names it
  /// (`-I`, `-F`, `-L` before an absolute path or a string around a
  /// constant).
  static GnValue _prefixed(String prefix, GnValue value) {
    return switch (value) {
      GnStringValue(value: final String text) => GnStringValue('$prefix$text'),
      GnReference() => GnExpandedString(<GnValue>[GnStringValue(prefix), value]),
      GnExpandedString(:final List<GnValue> parts) when parts.first is GnStringValue =>
        GnExpandedString(<GnValue>[
          GnStringValue('$prefix${(parts.first as GnStringValue).value}'),
          ...parts.sublist(1),
        ]),
      GnExpandedString(:final List<GnValue> parts) => GnExpandedString(<GnValue>[
        GnStringValue(prefix),
        ...parts,
      ]),
      _ => throw ArgumentError.value(value, 'value', 'not a string'),
    };
  }

  /// A string for an attribute Bazel reads with Make-variable substitution
  /// and Bourne tokenization (`defines`, `local_defines`, `copts`,
  /// `linkopts`). GN hands the compiler the string as it is, so Bazel's
  /// reading of it must give the same string: quotes, backslashes and
  /// whitespace escaped, `$` doubled. Most flags come through unchanged.
  static String _tokenizerEscaped(String value) =>
      value.replaceAllMapped(_tokenizerSpecial, (Match m) => '\\${m[0]}').replaceAll(r'$', r'$$');

  static final RegExp _tokenizerSpecial = RegExp(r'''[\\"' \t]''');

  /// The Starlark constant for a reference to [name], loaded from its file.
  String _constant(String name, _Element element) {
    ReferenceConstant? constant = referenceConstants[name];
    if (constant == null) {
      throw GnError(element.assignment.location, 'no Bazel constant for $name');
    }
    // config.gni's flutter_cflags_objc and flutter_cflags_objcc are one list
    // (objcc is objc), with -fapplication-extension under is_mac: one
    // constant for both, the macOS one where the flags apply on a Mac --
    // so that a target's Objective-C library (which takes both lists, where
    // GN gives each to its own compiles) carries the flags once.
    if (name == 'flutter_cflags_objc' || name == 'flutter_cflags_objcc') {
      constant = _impliesMac(_targetCondition.and(element.condition))
          ? const ReferenceConstant(_coptsBzl, 'MACOS_CFLAGS_OBJC')
          : const ReferenceConstant(_coptsBzl, 'FLUTTER_CFLAGS_OBJC');
    }
    _use(constant.file, constant.symbol);
    return constant.symbol;
  }

  /// The Bazel-side constant for the GN reference [name] (the mapping's
  /// [referenceConstants]) where no GN value stands behind it (a
  /// [scriptEnvironment] entry): its symbol, its `.bzl` loaded.
  String _constantSymbol(String name) {
    final ReferenceConstant constant = referenceConstants[name]!;
    _use(constant.file, constant.symbol);
    return constant.symbol;
  }

  static const String _coptsBzl = '//build_defs/cc:copts.bzl';

  /// Whether [condition] holding means `is_mac` does: the variable itself,
  /// or a conjunction with it among the terms.
  static bool _impliesMac(Condition condition) {
    const isMac = ConditionVariable('is_mac');
    return condition == isMac || (condition is ConditionAnd && condition.terms.contains(isMac));
  }

  /// Strings into [attribute]; [defines] applies [_defineText].
  void _stringsInto(_ListAttribute attribute, GnVariable variable, {bool defines = false}) {
    _forEachItem(variable, into: attribute, (_Element e) {
      // A `.gni` list the Bazel side keeps as a constant (config.gni's
      // feature_defines_list) stands as itself, like a flag list does; so
      // does a string around a reference (version.gni's arguments).
      if (e.value is! GnStringValue) {
        attribute.add(e.condition, _flagItem(e));
        return;
      }
      final String text = defines ? _defineText(_string(e), e) : _string(e);
      attribute.add(e.condition, _item(_tokenizerEscaped(text), e));
    });
  }

  /// A define's value, with a generated file's GN path (`$target_gen_dir`,
  /// `get_label_info(..., "target_gen_dir")`) as the file's path at run time
  /// relative to the source directory the test helpers report: GN's
  /// GetSourcePath() is the source root, under which the build directory
  /// sits; Bazel's is `engine/src/` in the runfiles tree, under which the
  /// generated files sit too (the embedder's JIT snapshot paths). A path in
  /// the build directory proper has no such place.
  String _defineText(String text, _Element e) {
    if (text.contains(buildDirRoot)) {
      throw GnError(
        e.assignment.location,
        'a build-directory path in a define has no run-time counterpart; convert by hand',
      );
    }
    return text.replaceAll('$genDirRoot/', '');
  }

  void _labelsInto(
    _ListAttribute attribute,
    GnVariable variable,
    GnTarget target, {
    bool withViews = true,
  }) {
    _forEachItem(variable, into: attribute, (_Element e) {
      final String gnLabel = _string(e);
      // A dependency on a target of this file that is not converted (the
      // entitlement lists an archive depends on) has nothing to name; the
      // file's header lists the target.
      if (gnLabel.startsWith(':') && skippedTargets.contains(_localName(gnLabel))) {
        return;
      }
      if (_isUnconvertedDep(target, gnLabel) ||
          _isUnconvertedPackageDep(gnLabel, e.assignment.location)) {
        return;
      }
      final String label = bazelLabel(gnLabel, package: gnPackage, location: e.assignment.location);
      attribute.addUnique(e.condition, _item(_localLabel(label), e));
      if (withViews) {
        _rootIncludeViewsInto(attribute, label, e.condition);
      }
    });
  }

  /// A dependency into a repository with header views brings them along:
  /// the headers under the engine's root-relative spellings, as GN's root
  /// include directories give every target.
  void _rootIncludeViewsInto(_ListAttribute attribute, String label, Condition condition) {
    for (final MapEntry<String, List<String>> views in rootIncludeViews.entries) {
      if (label.startsWith(views.key)) {
        for (final String view in views.value) {
          attribute.addUnique(condition, _Item(view));
        }
      }
    }
  }

  /// GN's `action()` targets of this file, whose outputs a dependent takes
  /// as sources: in GN a dependency on an action only orders it before the
  /// compile, the files being on disk; in Bazel the compile's inputs must
  /// name them.
  bool _isLocalAction(String gnLabel) =>
      _localRule(gnLabel) == 'action' && !_isLocalFilesAction(gnLabel);

  /// Whether a `:name` label names an action of this file whose script the
  /// tables map to a macro of files (TemplateMapping.files: the xcframework
  /// over the assembled bundle, which the iOS shell's test library lists
  /// in deps so that the framework is built with it): data of a binary, as
  /// a copy() is, not a source.
  bool _isLocalFilesAction(String gnLabel) {
    if (!gnLabel.startsWith(':')) {
      return false;
    }
    final GnTarget? local = localTargets[_localName(gnLabel)];
    if (local == null || local.rule != 'action') {
      return false;
    }
    final List<GnValue>? scriptItems = local.variables['script']?.unconditionalItems;
    if (scriptItems == null || scriptItems.length != 1 || scriptItems.single is! GnStringValue) {
      return false;
    }
    final String script = (scriptItems.single as GnStringValue).value;
    final TemplateMapping? byScript =
        scriptMappings[script.startsWith('//')
            ? script
            : _normalized('$gnPackage/$script', local.location)];
    return byScript?.files ?? false;
  }

  /// GN's `copy()` targets of this file, whose products a dependent reads
  /// at run time (the Linux shell's suite reads the compiled GSettings
  /// schemas its copy places under the fixtures directory), and the targets
  /// of templates whose macros produce files rather than libraries
  /// ([TemplateMapping.files]: the test fixtures' AOT snapshot of the VM
  /// service, which //flutter/testing:fixture_test lists in the profile
  /// mode): in GN the dependency orders the action and the binary finds the
  /// file in the build directory; in Bazel the files must be the binary's
  /// runfiles.
  bool _isLocalData(String gnLabel) {
    return _isLocalWasmLink(gnLabel) ||
        _isLocalFilesAction(gnLabel) ||
        _isFilesRule(_localRule(gnLabel) ?? _ruleElsewhere(gnLabel)) ||
        _isFilesGroup(gnLabel);
  }

  /// Whether [gnLabel] names a group the manifest marks as a group of things
  /// to build (filesGroups), of this file or another: a filegroup, which a
  /// C++ target carries as data.
  bool _isFilesGroup(String gnLabel) {
    final String label = _gnLabel(_withoutToolchain(gnLabel));
    final int colon = label.indexOf(':');
    if (colon < 0) {
      return false;
    }
    final String directory = label.substring(0, colon);
    final String name = label.substring(colon + 1);
    return directory == gnPackage
        ? filesGroups.contains(name)
        : manifestEntry(directory)?.filesGroups.contains(name) ?? false;
  }

  /// Whether a `:name` label names a link in a wasm toolchain of this file:
  /// a wasm_lib, or an executable with `output_extension = "js"`.
  bool _isLocalWasmLink(String gnLabel) {
    if (!gnLabel.startsWith(':')) {
      return false;
    }
    final GnTarget? local = localTargets[_withoutToolchain(gnLabel).substring(1)];
    if (local == null) {
      return false;
    }
    return local.rule == 'wasm_lib' || (local.rule == 'executable' && _isWasmExecutable(local));
  }

  /// Whether a target of GN rule [rule] is files rather than a library: a
  /// `copy()`, or a template whose macro's target is files (an archive, a
  /// snapshot).
  static bool _isFilesRule(String? rule) =>
      rule == 'copy' || (templateMappings[rule]?.files ?? false);

  /// The GN rule of a target of another file (`//flutter/shell/platform/
  /// embedder:embedder-archive`), through the resolver; null when it cannot
  /// say.
  String? _ruleElsewhere(String gnLabel) {
    if (gnLabel.startsWith(':')) {
      return null;
    }
    return forwarded.targetOf(_gnLabel(gnLabel))?.rule;
  }

  /// The GN rule of a target of this file named by a `:name` label, or null
  /// for any other label.
  String? _localRule(String gnLabel) {
    if (!gnLabel.startsWith(':')) {
      return null;
    }
    return localTargets[_localName(gnLabel)]?.rule;
  }

  /// The target name of a local label (`:name`, `:name(toolchain)`).
  static String _localName(String gnLabel) {
    final String name = gnLabel.substring(1);
    final int paren = name.indexOf('(');
    return paren >= 0 ? name.substring(0, paren) : name;
  }

  /// Like [_labelsInto] for a compiled target's dependencies: those on
  /// actions of this file go to `srcs` instead, those on copies and
  /// file-producing templates of this file to `data`.
  /// Whether [gnLabel], a dependency of [target], is one the manifest
  /// leaves out of a group (unconvertedDeps: no Bazel counterpart yet); the
  /// header lists it.
  bool _isUnconvertedDep(GnTarget target, String gnLabel) {
    if (target.rule != 'group') {
      return false;
    }
    final String label = _gnLabel(_withoutToolchain(gnLabel));
    if (!unconvertedDeps.contains(label)) {
      return false;
    }
    usedUnconvertedDeps.add(label);
    return true;
  }

  /// The dependencies left out because their package has no Bazel build
  /// yet (see [_isUnconvertedPackageDep]), for the file's header.
  final Set<String> unconvertedPackageDeps = <String>{};

  /// Whether [gnLabel] names a target of a main-repository package that
  /// neither the manifest converts nor a hand-written BUILD file covers: a
  /// branch GN has for a platform the migration has not reached (the darwin
  /// packages under is_mac, the Metal backends). Such a dependency is left
  /// out and listed in the header rather than written, so that the file
  /// loads and queries whole on every platform; the platform's build wants
  /// the package converted, which the header says. A dependency into
  /// another repository (Skia's, Dart's) is never this: those convert when
  /// the repository is fetched.
  bool _isUnconvertedPackageDep(String gnLabel, GnLocation location) {
    if (tree == null) {
      return false;
    }
    final String absolute = _gnLabel(_withoutToolchain(gnLabel));
    final int colon = absolute.indexOf(':');
    final String directory = colon < 0 ? absolute : absolute.substring(0, colon);
    if (directory == gnPackage || _convertedPackages.contains(directory)) {
      return false;
    }
    final String label = bazelLabel(gnLabel, package: gnPackage, location: location);
    if (!label.startsWith('//')) {
      return false;
    }
    // A label the mapping tables send elsewhere (the Dart wrap's targets
    // for //flutter/third_party/dart's) names something that exists; the
    // question is only about a GN directory mapped to its own place.
    final int labelColon = label.indexOf(':');
    final String labelPackage = labelColon < 0
        ? label.substring(2)
        : label.substring(2, labelColon);
    if (labelPackage != 'engine/src${directory.substring(1)}') {
      return false;
    }
    // The main repository's root is two levels above GN's (engine/src).
    final String path = p.join(tree!.root, '..', '..', labelPackage);
    if (File(p.join(path, 'BUILD.bazel')).existsSync() ||
        File(p.join(path, 'BUILD')).existsSync()) {
      return false;
    }
    unconvertedPackageDeps.add(absolute);
    return true;
  }

  static final Set<String> _convertedPackages = <String>{
    for (final ConvertedFile file in convertedFiles) file.gnPackage,
  };

  /// GN's `deps`/`public_deps` into [rule]'s lists: actions of this file
  /// as sources, copies and files as data, the rest as deps. With
  /// [links], a dependency on a shared_library is the library's cc_import
  /// (a compiled target links against it, and so does one that reaches it
  /// through a group); without, the library itself, a thing to build.
  void _depsInto(_Rule rule, GnVariable variable, GnTarget target, {bool links = false}) {
    _forEachItem(variable, into: rule.list('deps'), (_Element e) {
      final String gnLabel = _string(e);
      if (_isUnconvertedDep(target, gnLabel) ||
          _isUnconvertedPackageDep(gnLabel, e.assignment.location)) {
        return;
      }
      final String label = bazelLabel(gnLabel, package: gnPackage, location: e.assignment.location);
      final bool action = _isLocalAction(gnLabel);
      // An action that writes resource scripts and nothing else gives a
      // compile nothing: the shared library that lists the scripts among
      // its sources has the action as one of its `windows_resources`
      // ([_windowsLibrarySource]; a target of another kind that lists one
      // is an error there), and no rule takes a script as a source. A
      // target that depends on such an action without listing its scripts
      // has no place for it.
      if (action && _localActionOutputsAll(gnLabel, (String file) => file.endsWith('.rc'))) {
        if (!_sourcesHaveOutputsOf(target, gnLabel)) {
          throw GnError(
            e.assignment.location,
            '${target.name} depends on $gnLabel, an action that writes resource scripts alone: '
            'converted where the target is a shared library that lists them among its sources '
            '(flutter_shared_library compiles them: windows_resources)',
          );
        }
        return;
      }
      // A public dependency on an action that generates headers publishes
      // them: the library's own headers, for its dependents' compiles too
      // (GN's public_deps let a dependent include what the dependency
      // makes: ANGLE's version headers); a private one's outputs are the
      // target's sources.
      final list = action
          ? (variable.name == 'public_deps' &&
                    rule.kind == 'cc_library' &&
                    _localActionMakesHeadersOnly(gnLabel)
                ? 'hdrs'
                : 'srcs')
          : _isLocalData(gnLabel)
          ? 'data'
          : 'deps';
      if (action) {
        _actionPublicConfigsInto(rule, gnLabel, e);
      }
      // A dependency on a shared_library links against it: the macro's
      // cc_import of the library (flutter_shared_library's `<name>_import`),
      // as Bazel's C++ rules link no cc_binary named in deps. A label the
      // tables give another target for is that target as it is (ANGLE's
      // shared libraries behind gl_wrap's facade, which carries them as
      // run-time files for the suite that opens them by name).
      final bool sharedLibrary =
          links &&
          list == 'deps' &&
          !hasLabelOverride(gnLabel, package: gnPackage) &&
          (_localRule(gnLabel) ?? _ruleElsewhere(gnLabel)) == 'shared_library';
      rule
          .list(list)
          .addUnique(e.condition, _item(_localLabel(sharedLibrary ? '${label}_import' : label), e));
      _rootIncludeViewsInto(rule.list(list), label, e.condition);
    });
  }

  /// Whether every output of the action [gnLabel] of this file is a header:
  /// what a dependent library's `hdrs` can hold.
  bool _localActionMakesHeadersOnly(String gnLabel) => _localActionOutputsAll(
    gnLabel,
    (String file) => file.endsWith('.h') || file.endsWith('.hpp') || file.endsWith('.inc'),
  );

  /// Whether the action [gnLabel] of this file has outputs and [test] holds
  /// of each one's path.
  bool _localActionOutputsAll(String gnLabel, bool Function(String file) test) {
    final GnTarget action = localTargets[_localName(gnLabel)]!;
    final List<GnListItem> outputs = action.variables['outputs']?.liveItems ?? const <GnListItem>[];
    return outputs.isNotEmpty &&
        outputs.every(
          (GnListItem item) => switch (item.value) {
            GnStringValue(:final String value) => test(value),
            _ => false,
          },
        );
  }

  /// Whether [target] lists every output of the action [gnLabel] of this
  /// file among its sources.
  bool _sourcesHaveOutputsOf(GnTarget target, String gnLabel) {
    final sources = <String>{
      for (final GnListItem item in target.variables['sources']?.liveItems ?? const <GnListItem>[])
        if (item.value case GnStringValue(:final String value)) value,
    };
    return _localActionOutputsAll(gnLabel, sources.contains);
  }

  /// The public configs of the action [gnLabel] of this file (the include
  /// directory of the header it generates), which GN applies to whatever
  /// depends on the action: dependencies of [rule] on the configs'
  /// libraries, as the rule's own public configs are, under the conditions
  /// of the [dependency] and of the listing. The action's own rule has no
  /// way to carry them.
  void _actionPublicConfigsInto(_Rule rule, String gnLabel, _Element dependency) {
    final GnTarget action = localTargets[_localName(gnLabel)]!;
    final GnVariable? configs = action.variables['public_configs'];
    if (configs == null) {
      return;
    }
    for (final GnListItem item in configs.liveItems) {
      final GnValue value = item.value;
      final GnTarget? config = value is GnStringValue && value.value.startsWith(':')
          ? localConfigs[value.value.substring(1)]
          : null;
      if (config == null || flagsOfConfig(config).isNotEmpty) {
        throw GnError(
          item.assignment.location,
          'a public config of the action ${action.name} is converted when it is a config of '
          'the same file without compiler flags',
        );
      }
      rule
          .list('deps')
          .addUnique(dependency.condition.and(item.condition), _Item(':${config.name}'));
    }
  }

  /// The shortest way to write [label] from the generated file: `:x` within
  /// its package, `//pkg:x` within its repository. An absolute label's `//`
  /// is the main repository, as everywhere in the mapping tables.
  String _localLabel(String label) {
    final parsed = label.startsWith(':')
        ? BazelLabel(package.repository, package.package, label.substring(1))
        : BazelLabel.parse(label);
    return parsed.relativeTo(repository: package.repository, package: package.package);
  }

  /// [gnPath] (`//dir/sub/../file`) with its `.` and `..` segments resolved,
  /// as GN resolves them; `..` above the root is an error.
  static String _normalized(String gnPath, GnLocation location) {
    if (!gnPath.contains('/./') &&
        !gnPath.contains('/../') &&
        !gnPath.endsWith('/..') &&
        !gnPath.substring(2).contains('//')) {
      return gnPath;
    }
    final segments = <String>[];
    for (final String segment in gnPath.substring(2).split('/')) {
      switch (segment) {
        // An empty segment is a doubled slash (GN's "$dir/" + "/file"),
        // which GN reads past.
        case '.' || '':
          break;
        case '..':
          if (segments.isEmpty) {
            throw GnError(location, '$gnPath leaves the source root');
          }
          segments.removeLast();
        default:
          segments.add(segment);
      }
    }
    return '//${segments.join('/')}';
  }

  /// How a GN file path (a source, header or include directory) is written
  /// in the generated file: relative to the package when the package owns
  /// it, as a `//pkg:file` label when another package of the repository
  /// does. A path outside the output repository is an error: the GN file
  /// then names something Bazel cannot see from here.
  String _filePath(String gnFilePath, GnLocation location) {
    // A file of the machine, named by its absolute path (a Mac's emoji
    // font among the text tests' fixtures): a file of @host_files.
    if (gnFilePath.startsWith('/') && !gnFilePath.startsWith('//')) {
      if (!hostFiles.contains(gnFilePath)) {
        throw GnError(
          location,
          '$gnFilePath is an absolute path of the machine that is not among the host files '
          "(bazel_mapping.dart's hostFiles, build_defs/repositories/host_files.bzl)",
        );
      }
      return hostFileLabel(gnFilePath);
    }
    String absolute = gnFilePath.startsWith('//')
        ? _normalized(gnFilePath, location)
        : gnFilePath == '.'
        ? gnPackage
        : _normalized('$gnPackage/$gnFilePath', location);
    // A generated directory (`$target_gen_dir`, `get_label_info(...,
    // "target_gen_dir")`) as an include directory: Bazel's `includes`
    // names the source directory and its twin in the output tree at once,
    // so the path is the source path's.
    if (absolute == genDirRoot) {
      absolute = '//';
    } else if (absolute.startsWith('$genDirRoot/')) {
      absolute = '//${absolute.substring(genDirRoot.length + 1)}';
    }
    if (absolute.length > 2 && absolute.endsWith('/')) {
      absolute = absolute.substring(0, absolute.length - 1);
    }
    final String? relative = layout.relativePath(absolute);
    if (relative == null || layout.isMain) {
      // A file of another repository (a synced tree, which the main
      // repository ignores), which is a single package here.
      for (final MapEntry<String, String> entry in labelRepositoryPrefixes.entries) {
        if (entry.value.endsWith('//') &&
            (absolute.startsWith(entry.key) || '$absolute/' == entry.key)) {
          final String rest = '$absolute/' == entry.key ? '' : absolute.substring(entry.key.length);
          // The file of the repository being generated, named from its
          // root package (the secondary tree's GN over the synced tree
          // writes `$_checkout_dir/layers/x.cpp`): relative to it, as
          // `includes` needs and `srcs` reads best.
          if (entry.value == '${layout.repository}//' && package.package.isEmpty) {
            return rest.isEmpty ? '.' : rest;
          }
          return rest.isEmpty ? entry.value : '${entry.value}:$rest';
        }
      }
      // A file of a repository whose targets are not converted, which
      // exports its files (the Dart tree's core library sources).
      for (final MapEntry<String, String> entry in fileRepositoryPrefixes.entries) {
        if (absolute.startsWith(entry.key)) {
          return '${entry.value}:${absolute.substring(entry.key.length)}';
        }
      }
    }
    if (relative == null) {
      throw GnError(
        location,
        '$gnFilePath is outside the output repository '
        '${layout.repository.isEmpty ? '' : layout.repository} (root ${layout.repositoryGnRoot})',
      );
    }
    // The deepest package owns a file: the one being generated (which the
    // layout need not list) or another the layout knows.
    final String current = package.package;
    final bool underCurrent = relative == current || relative.startsWith('$current/');
    String? owner = layout.owningPackage(relative);
    if (underCurrent && (owner == null || owner.length < current.length)) {
      owner = current;
    }
    if (owner == null) {
      throw GnError(location, '$gnFilePath is outside the package of the generated file');
    }
    final ownerPrefix = owner.isEmpty ? '' : '$owner/';
    if (owner == current) {
      return relative == owner ? '.' : relative.substring(ownerPrefix.length);
    }
    final String rest = relative == owner ? '' : relative.substring(ownerPrefix.length);
    return '//$owner:$rest';
  }

  /// A path under the build directory as GN wrote it (`$root_out_dir/...`,
  /// `$root_gen_dir/...`), as a Starlark string for a rule to place or find
  /// a file by (BuildDirectoryInfo); a `select()` over the cases of a path
  /// that differs by platform (the embedder's `.dylib` on a Mac, `.so`
  /// elsewhere).
  String _buildPathText(_Rule rule, GnVariable variable) {
    final GnLocation location = variable.assignments.first.location;
    final cases = <GnScalarCase>[
      for (final GnScalarCase c in _enumerated(variable.cases(location), location))
        if (c.value case GnStringValue(value: final String path))
          GnScalarCase(
            c.condition,
            GnStringValue(switch (path) {
              _ when path.startsWith('$genDirRoot/') => path.replaceFirst(
                '$genDirRoot/',
                r'$root_gen_dir/',
              ),
              _ when path.startsWith('$buildDirRoot/') => path.replaceFirst(
                '$buildDirRoot/',
                r'$root_out_dir/',
              ),
              _ => throw GnError(
                c.assignment.location,
                '${variable.name} is not a path under the build directory',
              ),
            }),
            c.assignment,
          )
        else
          throw GnError(c.assignment.location, '${variable.name} must be a string'),
    ];
    if (cases.isEmpty) {
      throw GnError(location, '${variable.name} has no value');
    }
    if (cases.length == 1 && cases.single.condition == Condition.always) {
      return _scalarText(cases.single);
    }
    return _renderScalarSelect(cases, rule, variable);
  }

  /// A scope of booleans and strings (a wasm toolchain's
  /// extra_toolchain_args) as a dictionary, in GN's order.
  String _scopeText(GnVariable variable) {
    final GnLocation location = variable.assignments.first.location;
    final List<GnValue>? items = variable.unconditionalItems;
    if (items == null || items.length != 1 || items.single is! GnScopeValue) {
      throw GnError(location, '${variable.name} is not one unconditional scope');
    }
    final scope = items.single as GnScopeValue;
    final out = StringBuffer('{\n');
    for (final GnVariable member in scope.variables.values) {
      final List<GnValue>? values = member.unconditionalItems;
      if (values == null || values.length != 1) {
        throw GnError(location, '${variable.name}.${member.name} is not one unconditional value');
      }
      final String text = switch (values.single) {
        GnBoolValue(:final bool value) => value ? 'True' : 'False',
        GnStringValue(:final String value) => _starlarkString(value),
        GnIntValue(:final int value) => '$value',
        final GnValue other => throw GnError(
          location,
          '${variable.name}.${member.name} is $other, not a boolean, string or integer',
        ),
      };
      out.writeln('        "${member.name}": $text,');
    }
    out.write('    }');
    return out.toString();
  }

  /// Strings among which a `rebase_path()` result names a file (a wasm
  /// module's `--js-library` and its library): the file's `$(execpath)`,
  /// with the file listed in the attribute the rule expands against.
  void _pathStringsInto(_Rule rule, TemplateArgument argument, GnVariable variable) {
    final _ListAttribute strings = rule.list(argument.attribute);
    final _ListAttribute inputs = rule.list(argument.inputs!);
    _forEachItem(variable, into: strings, (_Element e) {
      if (e.value is! GnStringValue) {
        strings.add(e.condition, _flagItem(e));
        return;
      }
      final String raw = _rawString(e);
      if (!raw.contains(rebasedPathMarker)) {
        strings.add(e.condition, _item(_tokenizerEscaped(_string(e)), e));
        return;
      }
      // The item is a rebased path, or a string with rebased paths inside
      // it (CanvasKit's `--closure-args=--externs=$externs_path`): each
      // becomes the file's $(execpath), which the rule expands anywhere in
      // the string.
      final buffer = StringBuffer();
      final List<String> parts = raw.split(rebasedPathMarker);
      if (parts.length.isEven) {
        throw GnError(e.assignment.location, 'an unterminated rebased path in a string: $raw');
      }
      for (var i = 0; i < parts.length; i++) {
        if (i.isEven) {
          buffer.write(_tokenizerEscaped(parts[i]));
          continue;
        }
        final String file = _filePath(parts[i], e.assignment.location);
        buffer.write('\$(execpath $file)');
        inputs.addUnique(e.condition, _Item(file));
      }
      strings.add(e.condition, _item(buffer.toString(), e));
    });
  }

  void _filesInto(_ListAttribute attribute, GnVariable variable) {
    _forEachItem(variable, into: attribute, (_Element e) {
      // A source given as an absolute path (sky_engine's
      // `rebase_path(sources, "", lib_path)`) is the file at that path.
      final String raw = _rawString(e);
      final String path = raw.contains(rebasedPathMarker) ? _unmarked(raw) : _string(e);
      if (path.contains(rebasedPathMarker)) {
        throw GnError(e.assignment.location, 'a rebased path inside a file name: $raw');
      }
      attribute.addUnique(e.condition, _item(_filePath(path, e.assignment.location), e));
    });
  }

  /// [path] without the marks of a `rebase_path()` result: a source given
  /// as an absolute path (sky_engine's `rebase_path(sources, "", lib_path)`)
  /// is the file at that path.
  static String _unmarked(String path) {
    if (path.length >= 2 &&
        path.startsWith(rebasedPathMarker) &&
        path.endsWith(rebasedPathMarker) &&
        !path.substring(1, path.length - 1).contains(rebasedPathMarker)) {
      return path.substring(1, path.length - 1);
    }
    return path;
  }

  /// `include_dirs`: `includes` entries, except that a generated directory
  /// of an ancestor package (`$root_gen_dir/flutter`) is a dependency on
  /// the target whose `includes` already spans it (see
  /// [genDirIncludeTargets]), and a source directory outside this package
  /// is a dependency on the library that carries it when
  /// [includeDirLibraries] names one; [under] is the condition of the
  /// config that carries them, when they are inlined. A directory outside
  /// the tree, named around a constant (darwin/common's test_config:
  /// `$mac_platform_path/Developer/usr/lib`), is the compile flag GN makes
  /// of every include directory, `-I<dir>` -- `copts`, or `swiftflags` on a
  /// Swift module (GN's swift tool takes `{{include_dirs}}` too) -- since
  /// Bazel's `includes` name directories of the tree alone. [flagsOnly]
  /// takes those alone: a public config's directories of the tree reach
  /// the listing target through the dependency on the config's library;
  /// [treeOnly] the directories of the tree alone: a config's library,
  /// whose flags the listing targets carry.
  void _includeDirsInto(
    _Rule rule,
    GnVariable variable,
    Condition under, {
    bool flagsOnly = false,
    bool treeOnly = false,
  }) {
    _forEachItem(variable, into: rule.list('includes'), (_Element e) {
      if (e.value is GnExpandedString) {
        if (treeOnly) {
          return;
        }
        final attribute = rule.kind == 'flutter_swift_library' ? 'swiftflags' : 'copts';
        rule
            .list(attribute)
            .add(under.and(e.condition), _flagValueItem(_prefixed('-I', e.value), e));
        return;
      }
      if (flagsOnly) {
        return;
      }
      final String path = _string(e);
      final String? ancestor = _genDirIncludeTarget(path);
      if (ancestor != null) {
        rule.list('deps').addUnique(under.and(e.condition), _Item(_localLabel(ancestor)));
        return;
      }
      // A directory of another repository or package that one of its
      // libraries carries (includeDirLibraries): the dependency puts the
      // same -I on the compile. This package's own directories are
      // `includes` whatever the table says: the library named for them is
      // in this package (the accessibility tree's root config carries the
      // tree's root), and would depend on itself.
      final String directory = _gnPath(path);
      if (directory != gnPackage && !directory.startsWith('$gnPackage/')) {
        final String? library = includeDirLibraries[directory];
        if (library != null) {
          rule.list('deps').addUnique(under.and(e.condition), _Item(_localLabel(library)));
          return;
        }
      }
      // `includes` names directories of this package. One of another
      // repository goes with a note where the dependency on that repository
      // carries it (_dropForeignIncludeDirs); one of another package of
      // this repository that no library carries has no words here: the
      // file's path comes back as a label (`//third_party/llvm:include`),
      // which `includes` would take for a directory of that name.
      final String include = _filePath(path, e.assignment.location);
      if (!include.startsWith('@') && (include.startsWith('//') || include.contains(':'))) {
        throw GnError(
          e.assignment.location,
          'include directory $path is in another package of the repository ($include): '
          "name the library that carries it in bazel_mapping.dart's includeDirLibraries",
        );
      }
      rule.list('includes').addUnique(under.and(e.condition), _item(include, e));
    });
  }

  /// `framework_dirs`: GN's link tools take them as `-F<dir>` among the
  /// ldflags (`framework_dir_switch`; compiles never see them, which is why
  /// a config spells a compile-side `-F` out in cflags), so each is a
  /// `linkopts` entry; [under] is the condition of the config that carries
  /// them. A directory outside the tree, around a constant
  /// (`$mac_platform_path/Developer/Library/Frameworks`) or absolute, is
  /// what is converted; one of the tree or the build directory (the
  /// umbrella-import check's `$root_out_dir`) waits for a rule that takes
  /// the bundle as a link input.
  void _frameworkDirsInto(_Rule rule, GnVariable variable, Condition under) {
    final _ListAttribute linkopts = rule.list('linkopts');
    _forEachItem(variable, into: linkopts, (_Element e) {
      // A GN path (`//...`) is the tree's or the build directory's; a
      // system-absolute one has a single slash.
      final bool outside =
          e.value is GnExpandedString ||
          (_string(e).startsWith('/') && !_string(e).startsWith('//'));
      if (!outside) {
        throw GnError(
          e.assignment.location,
          'framework_dirs names ${_string(e)}, a directory of the tree or the build '
          'directory: only a directory outside them (around a constant, or absolute) is converted',
        );
      }
      linkopts.add(under.and(e.condition), _flagValueItem(_prefixed('-F', e.value), e));
    });
  }

  /// `lib_dirs`: darwin_sdk.gni's Swift library directories
  /// (swiftLibraryDirsVariables), which flutter_swift_library's objects
  /// carry as link flags wherever they link, so that listing is dropped;
  /// a directory outside the tree around a constant (test_config's
  /// `$mac_platform_path/Developer/usr/lib`) is the `-L<dir>` GN puts among
  /// the ldflags, a `linkopts` entry under [under]. Any other library
  /// search path is not converted.
  void _libraryDirsInto(_Rule rule, GnVariable variable, Condition under) {
    final _ListAttribute linkopts = rule.list('linkopts');
    _forEachItem(variable, into: linkopts, (_Element e) {
      final GnValue item = e.value;
      if (item is GnReference && swiftLibraryDirsVariables.contains(item.name)) {
        return;
      }
      if (item is! GnExpandedString) {
        throw GnError(
          e.assignment.location,
          "lib_dirs holds $item; only darwin_sdk.gni's ${swiftLibraryDirsVariables.join(' or ')} "
          '(which flutter_swift_library carries), a directory around a constant, or nothing is '
          'converted',
        );
      }
      linkopts.add(under.and(e.condition), _flagValueItem(_prefixed('-L', item), e));
    });
  }

  /// A GN path as written in this file, as `//dir`.
  String _gnPath(String path) =>
      path.startsWith('//') ? path : _normalized('$gnPackage/$path', GnLocation(gnPackage, 0, 0));

  /// The dependency standing for a generated include directory of an
  /// ancestor package, or null when the directory is this package's or a
  /// plain source directory.
  String? _genDirIncludeTarget(String path) {
    final absolute = path.startsWith('//') ? path : '$gnPackage/$path';
    if (!absolute.startsWith(genDirRoot)) {
      return null;
    }
    final directory = absolute == genDirRoot
        ? '//'
        : '//${absolute.substring(genDirRoot.length + 1)}';
    if (directory == gnPackage || directory.startsWith('$gnPackage/')) {
      return null;
    }
    return genDirIncludeTargets[directory];
  }

  static const Set<String> _headerExtensions = <String>{'.h', '.hh', '.hpp', '.inc'};

  /// Libraries without an explicit `public` list get their headers in
  /// `hdrs` (GN's default `public` is all of them); otherwise, and for
  /// binaries and tests, everything is a source. A file listed twice (Skia's
  /// generated lists repeat shared headers) is kept once, as Bazel insists.
  void _sourcesInto(
    _Rule rule,
    GnVariable variable,
    GnTarget target, {
    required bool splitHeaders,
  }) {
    _forEachItem(variable, into: rule.list('srcs'), (_Element e) {
      // The outputs of another target (`sources += get_target_outputs(
      // ":icudtl_asm")`, the Android shell's assembly of icudtl.dat): the
      // target itself, whose files Bazel compiles by their extensions.
      if (e.value case GnTargetOutputsValue(:final String label, :final List<String> patterns)) {
        if (patterns.isNotEmpty) {
          throw GnError(e.assignment.location, 'filtered outputs of $label in sources');
        }
        rule
            .list('srcs')
            .addUnique(
              e.condition,
              _item(
                _localLabel(bazelLabel(label, package: gnPackage, location: e.assignment.location)),
                e,
              ),
            );
        // bin_to_assembly's output `.incbin`s its input by path: the compile
        // of the assembly reads the blob too (lib/snapshot's hand-written
        // file lists them the same way).
        final int colon = label.lastIndexOf(':');
        final GnTarget? producer = label.substring(0, colon) == gnPackage
            ? localTargets[label.substring(colon + 1)]
            : null;
        if (producer != null && producer.rule == 'bin_to_assembly') {
          final String? input = _singleString(producer.variables['input']);
          if (input != null) {
            rule
                .list('additional_compiler_inputs')
                .addUnique(e.condition, _Item(_filePath(input, e.assignment.location)));
          }
        }
        return;
      }
      final String path = _string(e);
      final int dot = path.lastIndexOf('.');
      final String extension = dot < 0 ? '' : path.substring(dot);
      // A generated file named by its build-directory path (the embedder's
      // `$root_build_dir/gen/.../icudtl.dat.S`, the Android shell's assembly
      // of icudtl.dat): the target that produces it, as a zip_bundle's
      // entries resolve (_buildOutputLabel) -- an action itself where an
      // action writes it, since gn_action declares its outputs by path
      // (the header ANGLE's Metal backend embeds its shader library in,
      // one of the backend's sources).
      if (path.startsWith('$buildDirRoot/') || path.startsWith('$genDirRoot/')) {
        final String label = _localLabel(
          _buildOutputLabel(path, target, e.assignment.location, actionItself: true),
        );
        // A resource script that an action of the build writes (the Khronos
        // loader's, of its template and the build's version): the action is
        // the script, for the attribute that takes a shared library's.
        if (extension == '.rc') {
          if (rule.kind != 'flutter_shared_library' || !_onlyOutputOfAnAction(path)) {
            throw GnError(
              e.assignment.location,
              '${_shown(path)}, a generated resource script among the sources of ${target.name}, '
              'is converted where it is the one output of an action of the same file and the '
              'target is a shared library (flutter_shared_library has the attribute for one, '
              'windows_resources)',
            );
          }
          _windowsLibrarySource(rule, e, path, extension, target, label: label);
          return;
        }
        rule.list('srcs').addUnique(e.condition, _item(label, e));
        for (final String input in buildOutputCompilerInputs[path] ?? const <String>[]) {
          rule.list('additional_compiler_inputs').addUnique(e.condition, _Item(input));
        }
        return;
      }
      // What only a Windows link reads of a shared library's sources: the
      // macro's own attributes, not sources of a compile.
      if (rule.kind == 'flutter_shared_library' && (extension == '.def' || extension == '.rc')) {
        _windowsLibrarySource(rule, e, path, extension, target);
        return;
      }
      // GN's toolchain for Windows compiles a resource script and links the
      // result into whatever the target is linked into; no other rule has
      // an attribute for one, and among the textual headers below it would
      // be dropped without a word.
      if (extension == '.rc') {
        throw GnError(
          e.assignment.location,
          '$path, a resource script, is among the sources of ${target.name}, which is no shared '
          'library: only flutter_shared_library has an attribute for one (windows_resources)',
        );
      }
      final String list;
      if (splitHeaders && _headerExtensions.contains(extension)) {
        list = 'hdrs';
      } else if (_headerExtensions.contains(extension) || _sourceExtensions.contains(extension)) {
        list = 'srcs';
      } else {
        // A file Bazel's C++ rules would refuse in srcs (glslang's
        // spirv.hpp11): GN compiles nothing from it either, so it is a
        // textual header, which takes any file.
        list = 'textual_hdrs';
      }
      rule.list(list).addUnique(e.condition, _item(_filePath(path, e.assignment.location), e));
    });
  }

  /// A source of a shared library that only a Windows link reads: its
  /// module definition file (`.def`: the DLL's exports, which GN's link
  /// takes as `/DEF:`) or a resource script (`.rc`, which GN's toolchain
  /// compiles with the resource compiler and links). flutter_shared_library
  /// has an attribute for each, `windows_def_file` and `windows_resources`,
  /// and gives them to its DLL alone; so the file has to be under `is_win`
  /// and nothing else, as SwiftShader's driver has its two. (What the macro
  /// does with a script: build_defs/cc/shared_library.bzl.) [label] is the
  /// action that writes the script where one does (the Khronos loader's),
  /// in place of a file of the tree.
  void _windowsLibrarySource(
    _Rule rule,
    _Element e,
    String path,
    String extension,
    GnTarget target, {
    String? label,
  }) {
    if (e.condition != const ConditionVariable('is_win')) {
      final where = e.condition == Condition.always ? 'unconditional' : 'under ${e.condition}';
      throw GnError(
        e.assignment.location,
        '${_shown(path)} of the shared library ${target.name} is converted when it is under '
        'is_win and nothing else; here it is $where',
      );
    }
    final String file = label ?? _filePath(path, e.assignment.location);
    if (extension == '.rc') {
      rule.list('windows_resources').addUnique(Condition.always, _item(file, e, note: false));
      return;
    }
    if (rule.scalars.containsKey('windows_def_file')) {
      throw GnError(
        e.assignment.location,
        '$path is a second module definition file of the shared library ${target.name}',
      );
    }
    rule.scalars['windows_def_file'] = '"$file"';
  }

  /// [path] as GN's source has it, for a message: a build output under the
  /// variable that names its directory, a file of the tree as it is.
  static String _shown(String path) => path.startsWith('$genDirRoot/')
      ? path.replaceFirst('$genDirRoot/', r'$root_gen_dir/')
      : path.replaceFirst('$buildDirRoot/', r'$root_build_dir/');

  /// What Bazel compiles from `srcs` -- and what GN compiles that a
  /// companion rule takes from there: Objective-C (_splitObjcSources) and
  /// Swift (_splitSwiftSources).
  static const Set<String> _sourceExtensions = <String>{
    '.c',
    '.cc',
    '.cpp',
    '.cxx',
    '.c++',
    '.C',
    '.m',
    '.mm',
    '.swift',
    '.S',
    '.s',
    '.asm',
    '.o',
    '.a',
    '.lo',
    '.so',
    '.def',
  };

  /// Applies `configs`, `public_configs` or `all_dependent_configs`;
  /// returns the warning set the target is left with.
  ///
  /// A public config becomes a dependency on the header-only library that
  /// stands for it, so that its defines and include directories reach
  /// dependents as GN propagates them; its compiler flags, which cannot,
  /// are inlined into the target itself (GN applies a target's public
  /// configs to it) and noted in [propagatedFlags] for the dependents'
  /// side. A private config of the same file is inlined instead: its
  /// defines become `local_defines` (a dependency's `defines` would leak to
  /// dependents, which GN's private configs never do), its include
  /// directories `includes`, its link flags `linkopts`, its compiler flags
  /// `copts`. A private config of another file is an `implementation_deps`
  /// entry, which Bazel applies to this target's compiles alone -- GN's
  /// private semantics -- except on a binary, which has no such attribute
  /// and no dependents. A config's ldflags apply where GN applies them and
  /// nowhere else ([_convertConfig]): inlined with a private config of this
  /// file on a target that links, a dependency on the config's ldflags
  /// library otherwise. [links] says whether [rule] stands for a target
  /// that links -- by its kind, when null; a shared library's interface, a
  /// rule of the library's kind, does not.
  _WarningSet _configsInto(
    _Rule rule,
    GnVariable variable,
    GnTarget target, {
    required _WarningSet warningSet,
    required Set<String> publicConfigs,
    required List<ForwardedFlag> propagatedFlags,
    bool? links,
  }) {
    var result = warningSet;
    final private = variable.name == 'configs';
    // Whether the ldflags these configs bring apply here (_convertConfig):
    // on a target that links, and wherever the config is handed to every
    // dependent, whose links a library's dependency reaches.
    final bool ldflags = (links ?? _links(rule)) || variable.name == 'all_dependent_configs';
    for (final GnAssignment assignment in variable.assignments) {
      for (final _Element element in _elements(assignment, withComments: true)) {
        final String config = _string(element);
        final GnTarget? local = config.startsWith(':') ? localConfigs[config.substring(1)] : null;
        if (local != null && private) {
          if (publicConfigs.contains(config)) {
            // The public listing of the same config does everything.
            continue;
          }
          if (assignment.op == '-=') {
            throw GnError(assignment.location, 'removing config $config is not supported');
          }
          _inlineConfig(rule, local, assignment);
          continue;
        }
        if (local != null) {
          _inlineConfig(rule, local, assignment, flagsOnly: true);
          for (final ForwardedFlag flag in flagsOfConfig(local)) {
            propagatedFlags.add(forwardedUnder(assignment.condition, flag));
          }
        }
        // A config of another converted file (the macOS shell's Swift
        // suite lists darwin/common's test configs), read through the
        // resolver: a dependency on its library (its defines, include
        // directories and link flags, as a local public listing's), its
        // compiler flags inlined and, listed publicly, handed on. The
        // tables come first: a toolchain config (//build/config/...) has
        // its mapping there, and its file is not one the converter reads
        // (build/config/compiler's is_posix).
        final bool mapped =
            configEffects.containsKey(config) || configEffects.containsKey(_gnLabel(config));
        final GnTarget? remote = local == null && !mapped ? _remoteConfig(config) : null;
        if (remote != null) {
          if (assignment.op == '-=') {
            throw GnError(assignment.location, 'removing config $config is not supported');
          }
          _inlineConfig(rule, remote, assignment, flagsOnly: true);
          if (!private) {
            for (final ForwardedFlag flag in flagsOfConfig(remote)) {
              propagatedFlags.add(forwardedUnder(assignment.condition, flag));
            }
          }
          final String label = bazelLabel(
            config,
            package: gnPackage,
            location: assignment.location,
          );
          rule
              .list(private && rule.kind == 'cc_library' ? 'implementation_deps' : 'deps')
              .addUnique(assignment.condition, _item(_localLabel(label), element));
          // Its ldflags library, where GN applies ldflags (_convertConfig):
          // on a target that links, and on any target that hands the config
          // to all its dependents.
          if (ldflags && _bringsLdflags(remote, _gnLabel(config))) {
            final String linkLabel = bazelLabel(
              '${_gnLabel(config)}$ldflagsSuffix',
              package: gnPackage,
              location: assignment.location,
            );
            rule.list('deps').addUnique(assignment.condition, _Item(_localLabel(linkLabel)));
          }
          continue;
        }
        final ConfigEffect? effect = config.startsWith(':')
            ? ConfigDependency(config)
            : configEffects[config] ?? configEffects[_gnLabel(config)];
        if (effect == null) {
          throw GnError(assignment.location, 'config $config has no Bazel mapping');
        }
        switch (effect) {
          case ConfigWarningSet(:final bool chromiumCode):
            if (!assignment.isUnconditional) {
              throw GnError(assignment.location, 'conditional warning set is not supported');
            }
            // `configs += [no_chromium_code]` trades the set, whether
            // `configs -= [chromium_code]` stands before it or after it.
            // The removal alone leaves the target with neither.
            if (assignment.op != '-=') {
              result = chromiumCode ? _WarningSet.chromiumCode : _WarningSet.noChromiumCode;
            } else if (chromiumCode && result == _WarningSet.chromiumCode) {
              result = _WarningSet.none;
            } else if (!chromiumCode && result == _WarningSet.noChromiumCode) {
              result = _WarningSet.none;
            }
          case ConfigDependency(
            :final String label,
            :final List<(Condition, List<String>)> coptsByCondition,
            :final bool linkFlags,
          ):
            if (assignment.op == '-=') {
              throw GnError(assignment.location, 'removing config $config is not supported');
            }
            // A library of the config's link flags alone (the tables' word)
            // is a dependency where GN applies ldflags, as a converted
            // config's ldflags library is (_convertConfig).
            if (!linkFlags || ldflags) {
              final attribute = private && local == null && rule.kind == 'cc_library'
                  ? 'implementation_deps'
                  : 'deps';
              rule.list(attribute).addUnique(assignment.condition, _item(label, element));
            }
            // A config of this file with ldflags: its ldflags library too,
            // where GN applies them (_convertConfig).
            if (local != null && ldflags && _bringsLdflags(local, _gnLabel(config))) {
              rule.list('deps').addUnique(assignment.condition, _Item('$label$ldflagsSuffix'));
            }
            // The config's compiler flags, which the dependency cannot
            // carry: on this target's compiles, after its own flags and
            // the constants, where a config's flags sit in GN -- each
            // group under the table's condition for it, as GN would have
            // evaluated it here.
            for (final (Condition condition, List<String> flags) in coptsByCondition) {
              final Condition under = assignment.condition.and(assumptions.apply(condition));
              if (under == Condition.never) {
                continue;
              }
              for (final flag in flags) {
                rule.list('copts').addUnique(under, _Item(flag, comment: 'from $config'));
              }
              if (!private) {
                // Listed publicly, the config's flags reach dependents too.
                for (final flag in flags) {
                  propagatedFlags.add((
                    condition: under,
                    flag: GnStringValue(flag),
                    variable: 'cflags',
                  ));
                }
              }
            }
          case ConfigImplied():
            break;
          case ConfigCopts(
            :final List<(Condition, List<String>)> copts,
            :final List<(Condition, List<String>)> linkopts,
          ):
            if (assignment.op == '-=') {
              throw GnError(assignment.location, 'removing config $config is not supported');
            }
            if (!private) {
              throw GnError(
                assignment.location,
                'config $config carries flags alone and can only be listed privately',
              );
            }
            for (final (Condition condition, List<String> flags) in copts) {
              // The table's condition as GN would have evaluated it here.
              final Condition under = assignment.condition.and(assumptions.apply(condition));
              if (under == Condition.never) {
                continue;
              }
              for (final flag in flags) {
                rule.list('copts').addUnique(under, _Item(flag, comment: 'from $config'));
              }
            }
            // Its link flags, on a target that links: a library's private
            // config has no link to apply them to.
            if (rule.kind != 'cc_library') {
              for (final (Condition condition, List<String> flags) in linkopts) {
                final Condition under = assignment.condition.and(assumptions.apply(condition));
                if (under == Condition.never) {
                  continue;
                }
                for (final flag in flags) {
                  rule.list('linkopts').addUnique(under, _Item(flag, comment: 'from $config'));
                }
              }
            }
          case final ConfigToolchain toolchain:
            if (assignment.op != '-=') {
              // Already on every compile.
              break;
            }
            // Under the removal's own condition, when it has one
            // (swiftshader.gni's configs_to_delete).
            _removeToolchainConfig(rule, toolchain, assignment.condition, 'configs -= $config');
        }
      }
    }
    return result;
  }

  /// Takes a config of the toolchain's back off [rule] under [condition]:
  /// the flags that undo it on the rule's compiles, and the toolchain
  /// features that are the config turned off for the rule. [comment] says
  /// whose removal it is.
  void _removeToolchainConfig(
    _Rule rule,
    ConfigToolchain config,
    Condition condition,
    String comment,
  ) {
    for (final String flag in config.removalCopts) {
      rule.list('copts').addUnique(condition, _Item(flag, comment: comment));
    }
    for (final String feature in config.removalFeatures) {
      rule.list('features').addUnique(condition, _Item('-$feature', comment: comment));
    }
  }

  /// The value of a variable that must be one unconditional string, or null
  /// when the variable is not set.
  String? _singleString(GnVariable? variable) {
    if (variable == null) {
      return null;
    }
    final List<GnValue>? items = variable.unconditionalItems;
    if (items == null || items.length != 1 || items.single is! GnStringValue) {
      throw GnError(
        variable.assignments.first.location,
        '${variable.name} must be a single unconditional string',
      );
    }
    return (items.single as GnStringValue).value;
  }

  void _scalar(_Rule rule, String attribute, GnVariable variable) {
    final List<GnScalarCase> cases = _enumerated(
      variable.cases(variable.assignments.first.location),
      variable.assignments.first.location,
    );
    if (cases.isEmpty) {
      throw GnError(variable.assignments.first.location, '${variable.name} has no value');
    }
    if (cases.length == 1 && cases.single.condition == Condition.always) {
      rule.scalars[attribute] = _scalarText(cases.single);
      return;
    }
    rule.scalars[attribute] = _renderScalarSelect(cases, rule, variable);
  }

  static String _scalarText(GnScalarCase scalarCase) {
    return switch (scalarCase.value) {
      GnBoolValue(:final bool value) => value ? 'True' : 'False',
      GnIntValue(:final int value) => '$value',
      GnStringValue(:final String value) => '"$value"',
      final GnValue other => throw GnError(
        scalarCase.assignment.location,
        'unsupported value $other',
      ),
    };
  }

  /// `select()` over the cases of a scalar: a case under a config_setting
  /// (or several, `is_mac || is_ios`) keys its value; the one case under a
  /// negation, if any, is the default; where no case holds the attribute is
  /// unset (`None`), as GN leaves the variable undefined there.
  String _renderScalarSelect(List<GnScalarCase> cases, _Rule rule, GnVariable variable) {
    // The cases exclude each other by construction (each stands only where
    // no later write happens), so their keys never match together. The one
    // key added beside them -- `None` under the complement of a case that is
    // a negation, where GN leaves the variable undefined -- must not overlap
    // another case either, or Bazel would find two keys with two values.
    final branches = <String, String>{};
    final resolved = <GnScalarCase, _SelectKeys>{
      for (final scalarCase in cases)
        scalarCase: _selectKeys(
          scalarCase.condition,
          rule,
          scalarCase.assignment.location,
          () => 'of the value of ${variable.name} (${rule.kind} ${rule.name})',
        ),
    };
    for (final scalarCase in cases) {
      final _SelectKeys keys = resolved[scalarCase]!;
      if (!keys.negated) {
        for (final String setting in keys.settings) {
          branches[setting] = _scalarText(scalarCase);
        }
      }
    }
    String? fallback;
    for (final scalarCase in cases) {
      final _SelectKeys keys = resolved[scalarCase]!;
      if (!keys.negated) {
        continue;
      }
      if (fallback != null) {
        throw GnError(
          scalarCase.assignment.location,
          'two values of ${variable.name} hold under negations; a select() has one default',
        );
      }
      fallback = _scalarText(scalarCase);
      // The complement's terms, one per key: `!is_win && !is_mac` (the
      // else of a chain) has `is_win` and `is_mac`, which are other cases'
      // own keys and keep their values; a term that merely overlaps another
      // case would make two keys match with two values.
      final List<Condition> complementTerms = switch (scalarCase.condition) {
        ConditionAnd(:final List<Condition> terms) => <Condition>[
          for (final Condition t in terms) t.negated,
        ],
        final Condition c => <Condition>[c.negated],
      };
      for (var i = 0; i < keys.settings.length; i++) {
        final String setting = keys.settings[i];
        if (branches.containsKey(setting)) {
          continue;
        }
        final Condition term = complementTerms[i];
        for (final other in cases) {
          if (other != scalarCase && term.and(other.condition) != Condition.never) {
            throw GnError(
              scalarCase.assignment.location,
              '${variable.name} is unset where `$term` holds without `${other.condition}`, '
              'which a select() cannot say beside the value under `${other.condition}`; '
              'give the assignment under `${scalarCase.condition}` an else branch',
            );
          }
        }
        branches[setting] = 'None';
      }
    }
    final out = StringBuffer('select({\n');
    for (final MapEntry<String, String> branch in branches.entries) {
      out.writeln('        "${branch.key}": ${branch.value},');
    }
    out
      ..writeln('        "//conditions:default": ${fallback ?? 'None'},')
      ..write('    })');
    return out.toString();
  }

  // -------------------------------------------------------------------------
  // Rendering
  // -------------------------------------------------------------------------

  String render(String gnFile, List<String> skipped, {String? appendix}) {
    // An appendix's own `load()`s (a rule or macro the generated part does
    // not use) belong with the file's; buildifier would move them there.
    if (appendix != null) {
      appendix = _takeLoads(appendix);
    }
    // A cc_library declares lib<name>.so as an implicit output; when a
    // shared library of the file produces that very file (GN's
    // `tessellator` source_set, which makes no file, next to
    // `tessellator_shared` with output_name "tessellator"), the library
    // gives it up. Dependents link it statically either way.
    for (final _Rule rule in rules) {
      if (rule.kind == 'cc_library' && _sharedLibraryOutputs.contains('lib${rule.name}.so')) {
        rule.scalars['linkstatic'] = 'True';
      }
    }
    // A target whose compiles read the host's Xcode by absolute path --
    // darwin/common's test_config names the platform's Developer
    // directories (XCTest, the Testing framework) as `-F`/`-I` flags around
    // the platform-path constants of @macos_sdk's sdk.bzl -- would compile
    // on the Mac alone: a worker has no Xcode (the Apple toolchains'
    // remote-compile mode, build/bazel:apple_remote_compiles, sends the
    // compiles to Linux workers; the first iOS test build there stopped at
    // `'XCTest/XCTest.h' file not found`, 11-05). The two flags become a
    // dependency on the platform's `:..._developer` (macos_sdk.bzl's
    // platform_developer: the same `-F` and `-I` on views of the
    // directories, exec-root paths, the directories as inputs), under the
    // flags' own conditions; a rule whose Swift flags still name the Xcode
    // (the swift rules take no CcInfo for `-F`) keeps `no-remote-exec`,
    // which reaches its actions (Bazel propagates tags to actions) -- Swift
    // compiles run on the Mac in any case.
    for (final _Rule rule in rules) {
      final _ListAttribute? copts = rule.lists['copts'];
      if (copts != null) {
        final _ListAttribute deps = rule.list('deps');
        final replaced = <(Condition, _Item)>[];
        for (final (Condition condition, _Item item) in copts.sequence) {
          final String? target = _platformDeveloperTarget(item.text);
          if (target != null) {
            replaced.add((condition, item));
            deps.addUnique(condition, _Item(target, comment: item.comment));
          }
        }
        for (final (Condition condition, _Item item) in replaced) {
          copts.remove(condition, item);
        }
      }
      final bool readsXcode = <String>['copts', 'swiftflags'].any(
        (String attribute) =>
            rule.lists[attribute]?.items.any(
              (_Item item) => _xcodePlatformConstants.keys.any(item.text.contains),
            ) ??
            false,
      );
      if (readsXcode) {
        rule.list('tags').addUnique(Condition.always, const _Item('no-remote-exec'));
      }
    }
    // The rules first, into their own buffer: rendering a select() under a
    // conjunction may add that conjunction's config_setting_group to the
    // rules (rendered in its turn, by index) and a load() to the file's,
    // which the header below must then carry.
    final body = StringBuffer();
    for (var i = 0; i < rules.length; i++) {
      body.writeln();
      _renderRule(body, rules[i]);
    }
    final out = StringBuffer()
      ..write(_licenseHeader)
      ..writeln()
      ..writeln('# Generated from $gnPackage/BUILD.gn by gn_to_bazel; do not edit.');
    if (skipped.isNotEmpty) {
      out.writeln('# Not converted: ${skipped.join(', ')}.');
    }
    if (usedUnconvertedDeps.isNotEmpty) {
      final List<String> left = unconvertedDeps.where(usedUnconvertedDeps.contains).toList();
      out.writeln('# Dependencies left out, having no Bazel counterpart yet: ${left.join(', ')}.');
    }
    if (unconvertedPackageDeps.isNotEmpty) {
      final List<String> left = unconvertedPackageDeps.toList()..sort();
      out.writeln(
        '# Dependencies left out, their packages not converted yet (a platform the '
        'migration has not reached): ${left.join(', ')}.',
      );
    }
    out.writeln();
    // A symbol registered for an item that did not reach the file (the
    // Objective-C flag constants of a target without Objective-C sources,
    // which GN applies to no compile) is not loaded: buildifier rejects
    // an unused load.
    final String text = body.toString() + (appendix ?? '');
    final loadFiles = <String>[
      for (final MapEntry<String, Set<String>> load in loads.entries)
        if (load.value.any((String symbol) => _mentions(text, symbol))) load.key,
    ]..sort(_compareLoads);
    for (final bzl in loadFiles) {
      final List<String> symbols =
          loads[bzl]!.where((String symbol) => _mentions(text, symbol)).toList()..sort();
      out.writeln('load("$bzl", ${symbols.map((String s) => '"$s"').join(', ')})');
    }
    // One blank line between the header and the package() (a file of
    // filegroups alone loads nothing).
    if (loadFiles.isNotEmpty) {
      out.writeln();
    }
    out
      ..writeln('package(default_visibility = ["//visibility:public"])')
      ..write(body);
    if (appendix != null) {
      out
        ..writeln()
        ..writeln("# What GN has no words for; maintained in the converter's manifest")
        ..writeln('# (tools/gn_to_bazel/lib/src/manifest.dart).')
        ..writeln()
        ..write(appendix.trim())
        ..writeln();
    }
    return out.toString();
  }

  /// Whether [symbol] occurs in [text] as a word (not inside another name).
  static bool _mentions(String text, String symbol) =>
      RegExp('(?<![A-Za-z0-9_])${RegExp.escape(symbol)}(?![A-Za-z0-9_])').hasMatch(text);

  /// buildifier's order: `@` loads first, then by the package's path
  /// components and the file name, so that a package precedes its
  /// subpackages (`//a/b:x.bzl` before `//a/b/c:y.bzl`, where a plain string
  /// comparison would put `/` before `:`).
  static int _compareLoads(String a, String b) {
    final bool externalA = a.startsWith('@');
    final bool externalB = b.startsWith('@');
    if (externalA != externalB) {
      return externalA ? -1 : 1;
    }
    List<String> key(String label) {
      final int colon = label.indexOf(':');
      final String package = colon < 0 ? label : label.substring(0, colon);
      final String file = colon < 0 ? '' : label.substring(colon + 1);
      return <String>[...package.split('/'), ':$file'];
    }

    final List<String> ka = key(a);
    final List<String> kb = key(b);
    for (var i = 0; i < ka.length && i < kb.length; i++) {
      final int c = ka[i].compareTo(kb[i]);
      if (c != 0) {
        return c;
      }
    }
    return ka.length.compareTo(kb.length);
  }

  // buildifier's priority table, as far as the generated files use it.
  static const List<String> _leadingAttributes = <String>[
    'name',
    'size',
    'testonly',
    'src',
    'srcs',
    'out',
    'outs',
    'hdrs',
  ];
  // buildifier's order: `deps` and `alwayslink` trail; `implementation_deps`
  // is not in its priority table and sorts with the rest. (So in every
  // release up to 10.2.0; buildifier's main branch has since ranked
  // `implementation_deps` with `deps`. When a release does, this follows,
  // with the hand-written files that list the attribute.)
  static const List<String> _trailingAttributes = <String>['deps', 'alwayslink'];

  static int _attributeRank(String attribute) {
    final int leading = _leadingAttributes.indexOf(attribute);
    if (leading >= 0) {
      return leading;
    }
    final int trailing = _trailingAttributes.indexOf(attribute);
    if (trailing >= 0) {
      return _leadingAttributes.length + 1 + trailing;
    }
    return _leadingAttributes.length;
  }

  void _renderRule(StringBuffer out, _Rule rule) {
    rule.comments.forEach(out.writeln);
    out.writeln('${rule.kind}(');
    out.writeln('    name = "${rule.name}",');
    final List<String> attributes = <String>{...rule.lists.keys, ...rule.scalars.keys}.toList()
      ..sort((String a, String b) {
        final int byRank = _attributeRank(a).compareTo(_attributeRank(b));
        return byRank != 0 ? byRank : a.compareTo(b);
      });
    for (final attribute in attributes) {
      final String? scalar = rule.scalars[attribute];
      if (scalar != null) {
        out.writeln('    $attribute = $scalar,');
        continue;
      }
      final _ListAttribute list = rule.lists[attribute]!;
      if (list.isEmpty) {
        continue;
      }
      for (final String comment in list.comments) {
        out.writeln('    $comment');
      }
      out.write('    $attribute = ');
      _renderList(out, list, rule, attribute);
      out.writeln(',');
    }
    out.writeln(')');
  }

  /// Attributes whose order carries no meaning; the emitter sorts them the
  /// way buildifier would, so that GN's order and comments (which buildifier
  /// does not sort across) do not leak into the result. The names are from
  /// buildifier's table of sortable list arguments (`fixtures` is not, but
  /// GN's order of fixtures carries no meaning either). `includes` is in
  /// buildifier's table too, but its order is the compiler's search order --
  /// freetype2's `include/freetype-flutter-config` ahead of `include`, so
  /// that Flutter's public-macros.h hides the API where the stock one
  /// exports it -- so the emitter keeps GN's and marks a list buildifier
  /// would reorder `# do not sort` ([_keptOrderAttributes]).
  static const Set<String> _sortedAttributes = <String>{
    'srcs',
    'hdrs',
    'deps',
    'implementation_deps',
    'interface_deps',
    'data',
    'tags',
    'tools',
    'visibility',
    'fixtures',
  };

  /// Attributes buildifier sorts whose order the build reads: emitted in
  /// GN's order, `# do not sort` leading a list that is not in buildifier's.
  static const Set<String> _keptOrderAttributes = <String>{'includes'};

  void _renderList(StringBuffer out, _ListAttribute list, _Rule rule, String attribute) {
    final bool sorted = _sortedAttributes.contains(attribute);
    final bool keepOrder = _keptOrderAttributes.contains(attribute);
    final parts = <String>[];
    // Bare list constants (FLUTTER_COPTS, FLUTTER_LOCAL_DEFINES) stand as
    // themselves wherever they sit; the elements between them form list
    // literals (a target's own flags lead its copts, ahead of the
    // constants, as in GN). A constant's comment (the condition a target's
    // MACOS_CFLAGS_OBJC came under, now the target's own) has no place in
    // the expression, as in a select() branch.
    bool constant(_Item item) => !item.quoted && !item.expression;
    final elements = <_Item>[];
    void flush() {
      if (elements.isNotEmpty) {
        parts.add(
          _renderItems(sorted ? _sortItems(elements) : elements, indent: 4, keepOrder: keepOrder),
        );
        elements.clear();
      }
    }

    void unconditional(List<_Item> items) {
      for (final item in items) {
        if (constant(item)) {
          flush();
          parts.add(item.text);
        } else {
          elements.add(item);
        }
      }
      flush();
    }

    if (!sorted && list.hasOrder && list.sequence.isNotEmpty) {
      // In GN's order: a run of unconditional items, a select() for a run
      // under one condition, and so on -- the compiler reads these
      // attributes in order (an include directory's place is its priority).
      // A list whose conditional items all became unconditional
      // (_dropImplied: an action's args with one path under the file's
      // condition) keeps GN's order the same way.
      Condition? current;
      final run = <_Item>[];
      void flushRun() {
        if (run.isEmpty) {
          return;
        }
        if (current == Condition.always) {
          unconditional(run);
        } else {
          parts.add(_renderSelect(current!, List<_Item>.of(run), rule, keepOrder: keepOrder));
        }
        run.clear();
      }

      for (final (Condition condition, _Item item) in list.sequence) {
        if (condition != current) {
          flushRun();
          current = condition;
        }
        run.add(item);
      }
      flushRun();
      out.write(parts.join(' + '));
      return;
    }
    unconditional(list.always);
    if (parts.isEmpty && list.conditional.isEmpty) {
      parts.add('[]');
    }
    for (final MapEntry<Condition, List<_Item>> entry in list.conditional.entries) {
      parts.add(
        _renderSelect(
          entry.key,
          sorted ? _sortItems(entry.value) : entry.value,
          rule,
          keepOrder: keepOrder,
        ),
      );
    }
    out.write(parts.join(' + '));
  }

  /// A select() branch's items: list constants (FLUTTER_CFLAGS_OBJC under
  /// test_enable_metal) stand as themselves, joined by `+` with the list
  /// literals of the elements around them, as [_renderList] lays out an
  /// attribute; a constant's comment has no place in the expression.
  static String _renderBranch(List<_Item> items, {required int indent, bool keepOrder = false}) {
    if (!items.any((_Item item) => !item.quoted && !item.expression)) {
      return _renderItems(items, indent: indent, keepOrder: keepOrder);
    }
    final parts = <String>[];
    final elements = <_Item>[];
    void flush() {
      if (elements.isNotEmpty) {
        parts.add(_renderItems(elements, indent: indent, keepOrder: keepOrder));
        elements.clear();
      }
    }

    for (final item in items) {
      if (!item.quoted && !item.expression) {
        flush();
        parts.add(item.text);
      } else {
        elements.add(item);
      }
    }
    flush();
    return parts.join(' + ');
  }

  /// buildifier's order for string lists: plain names, then `:local`, then
  /// `//absolute`, then `@external`; within a group, the strings compared
  /// piecewise after splitting on `.` and `:`.
  static List<_Item> _sortItems(List<_Item> items) {
    int phase(_Item item) {
      if (!item.quoted) {
        return -1;
      }
      if (item.text.startsWith(':')) {
        return 1;
      }
      if (item.text.startsWith('//')) {
        return 2;
      }
      if (item.text.startsWith('@')) {
        return 3;
      }
      return 0;
    }

    return List<_Item>.of(items)..sort((_Item a, _Item b) {
      final int byPhase = phase(a).compareTo(phase(b));
      if (byPhase != 0) {
        return byPhase;
      }
      return compareBuildifierStrings(a.text, b.text);
    });
  }

  /// Whether [items] already stand in buildifier's order ([_sortItems]).
  static bool _inBuildifierOrder(List<_Item> items) {
    final List<_Item> sorted = _sortItems(items);
    for (var i = 0; i < items.length; i++) {
      if (items[i].text != sorted[i].text) {
        return false;
      }
    }
    return true;
  }

  /// A list literal of [items]; with [keepOrder], in their order, led by
  /// `# do not sort` when it is not the order buildifier would put them in.
  static String _renderItems(List<_Item> items, {required int indent, bool keepOrder = false}) {
    if (items.isEmpty) {
      return '[]';
    }
    if (items.length == 1 && items.single.comment == null && items.single.before.isEmpty) {
      return '[${items.single.starlark}]';
    }
    final String pad = ' ' * (indent + 4);
    final out = StringBuffer('[\n');
    if (keepOrder && !_inBuildifierOrder(items)) {
      out.writeln('$pad# do not sort');
    }
    for (final item in items) {
      for (final String comment in item.before) {
        out.writeln('$pad$comment');
      }
      out.write('$pad${item.starlark},');
      if (item.comment != null) {
        out.write('  # ${item.comment}');
      }
      out.writeln();
    }
    out.write('${' ' * indent}]');
    return out.toString();
  }

  /// `select()` for the items appended under [condition].
  String _renderSelect(
    Condition condition,
    List<_Item> items,
    _Rule rule, {
    bool keepOrder = false,
  }) {
    final _SelectKeys keys = _selectKeys(
      condition,
      rule,
      GnLocation('$gnPackage/BUILD.gn', 0, 0),
      () => 'on ${rule.kind} ${rule.name}',
    );
    final String branch = _renderBranch(items, indent: 8, keepOrder: keepOrder);
    final out = StringBuffer('select({\n');
    for (final String setting in keys.settings) {
      out.writeln('        "$setting": ${keys.negated ? '[]' : branch},');
    }
    out.writeln('        "//conditions:default": ${keys.negated ? branch : '[]'},');
    out.write('    })');
    return out.toString();
  }

  /// How [condition] maps onto the keys of a `select()`: the settings of
  /// its variables, and whether the branch belongs under them or, for a
  /// negation (`!is_win`; `!is_win && !is_mac`, the `else` of a chain),
  /// under the default with those keys empty.
  _SelectKeys _selectKeys(
    Condition condition,
    _Rule rule,
    GnLocation location,
    String Function() where,
  ) {
    switch (condition) {
      case ConditionVariable():
      case ConditionComparison(equals: true):
        return _SelectKeys(<String>[_setting(condition, rule)], negated: false);
      case ConditionComparison(equals: false):
        return _SelectKeys(<String>[_setting(condition.negated, rule)], negated: true);
      case ConditionNot(:final Condition operand):
        return _SelectKeys(<String>[_setting(operand, rule)], negated: true);
      case ConditionOr(:final List<Condition> terms):
        // A conjunction among the alternatives (Skia's fontmgr_custom:
        // `skia_enable_fontmgr_android || ...`, the former being
        // `!is_wasm && skia_use_freetype`) is its match_all group, one key
        // among the others.
        return _SelectKeys(<String>[
          for (final Condition t in terms)
            if (t case ConditionAnd(terms: final List<Condition> conjuncts))
              _conjunctionSetting(t, conjuncts, rule, location, where)
            else
              _setting(t, rule),
        ], negated: false);
      case ConditionAnd(:final List<Condition> terms)
          when terms.every(
            (Condition t) => t is ConditionNot || t is ConditionComparison && !t.equals,
          ):
        return _SelectKeys(<String>[
          for (final Condition t in terms) _setting(t.negated, rule),
        ], negated: true);
      case ConditionAnd(:final List<Condition> terms):
        return _SelectKeys(<String>[
          _conjunctionSetting(condition, terms, rule, location, where),
        ], negated: false);
      default:
        throw GnError(
          location,
          'condition `$condition` ${where()} cannot be expressed as a select()',
        );
    }
  }

  /// A `config_setting_group(match_all = ...)` of this file for a
  /// conjunction of mixed settings (`impeller_enable_opengles && !is_wasm`):
  /// each asserted term by its setting, each denied OS predicate by the
  /// complement group of //engine/src/flutter/build/bazel. One per distinct
  /// condition, named after it.
  String _conjunctionSetting(
    Condition condition,
    List<Condition> terms,
    _Rule rule,
    GnLocation location,
    String Function() where,
  ) {
    final String? existing = _conjunctionGroups[condition];
    if (existing != null) {
      return existing;
    }
    final settings = <String>[];
    for (final term in terms) {
      switch (term) {
        case ConditionVariable():
        case ConditionComparison():
          settings.add(_setting(term, rule));
        case ConditionNot(operand: ConditionVariable(:final String name))
            when negatedSettings.containsKey(name):
          settings.add(_absoluteLabel(negatedSettings[name]!));
        case ConditionOr(terms: final List<Condition> alternatives):
          // A disjunction among the terms (`impeller_supports_rendering &&
          // enable_unittests`, the former being the three backends): its
          // own match_any group, one member of this one.
          settings.add(_disjunctionSetting(term, alternatives, rule, location, where));
        default:
          throw GnError(
            location,
            'condition `$condition` ${where()} cannot be expressed as a select(): '
            'no config_setting holds exactly when `$term` does',
          );
      }
    }
    return _group(condition, 'match_all', settings);
  }

  /// A `config_setting_group(match_any = ...)` for a disjunction that is a
  /// term of a conjunction (a select() key can hold a disjunction's terms
  /// side by side, but a match_all member cannot).
  String _disjunctionSetting(
    Condition condition,
    List<Condition> terms,
    _Rule rule,
    GnLocation location,
    String Function() where,
  ) {
    final String? existing = _conjunctionGroups[condition];
    if (existing != null) {
      return existing;
    }
    final settings = <String>[];
    for (final term in terms) {
      switch (term) {
        case ConditionVariable():
        case ConditionComparison():
          settings.add(_setting(term, rule));
        case ConditionNot(operand: ConditionVariable(:final String name))
            when negatedSettings.containsKey(name):
          settings.add(_absoluteLabel(negatedSettings[name]!));
        default:
          throw GnError(
            location,
            'condition `$condition` ${where()} cannot be expressed as a select(): '
            'no config_setting holds exactly when `$term` does',
          );
      }
    }
    return _group(condition, 'match_any', settings);
  }

  /// The group for [condition] over [settings], added to the file's rules
  /// once and named after the condition.
  String _group(Condition condition, String kind, List<String> settings) {
    final name =
        'when_${condition.gnSource.replaceAll('&&', 'and').replaceAll('||', 'or').replaceAll('!', 'not_').replaceAll(RegExp('[^A-Za-z0-9_]+'), '_').replaceAll(RegExp('_+'), '_').replaceAll(RegExp(r'^_|_$'), '')}';
    _use('@bazel_skylib//lib:selects.bzl', 'selects');
    final group = _Rule('selects.config_setting_group', name, <String>[
      '# `$condition`, for the select()s of this file.',
    ]);
    // Two terms one setting answers for (`is_wasm && target_os == "wasm"`:
    // both are the emscripten platform) are one member: config_setting_group
    // refuses a setting named twice.
    for (final setting in settings) {
      group.list(kind).addUnique(Condition.always, _Item(setting));
    }
    rules.add(group);
    _conjunctionGroups[condition] = ':$name';
    return ':$name';
  }

  /// The config_setting that is true exactly when [condition] (a variable,
  /// an equality, or a denied variable with a complement setting -- a term
  /// of a disjunction, `!enable_backtrace || is_wasm`) holds.
  String _setting(Condition condition, _Rule rule) {
    final String? setting = switch (condition) {
      ConditionVariable(:final String name) => conditionSettings[name],
      ConditionComparison(:final String name, equals: true, :final String value) =>
        comparisonSettings[name]?[value],
      ConditionComparison(:final String name, equals: false, :final String value) =>
        comparisonNegatedSettings[name]?[value],
      ConditionNot(operand: ConditionVariable(:final String name)) => negatedSettings[name],
      _ => null,
    };
    if (setting == null) {
      throw GnError(
        GnLocation('$gnPackage/BUILD.gn', 0, 0),
        'no config_setting for `$condition` (used by ${rule.kind} ${rule.name})',
      );
    }
    return _absoluteLabel(setting);
  }
}
