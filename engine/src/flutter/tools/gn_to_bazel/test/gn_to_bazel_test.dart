// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:engine_build_configs/engine_build_configs.dart';
import 'package:gn_to_bazel/gn_to_bazel.dart';
import 'package:path/path.dart' as p;
import 'package:test/test.dart';

/// The engine checkout's `gn`, found relative to this package
/// (`engine/src/flutter/tools/gn_to_bazel`) or named by `$GN`.
final String gnBinary = () {
  final String? fromEnvironment = Platform.environment['GN'];
  if (fromEnvironment != null) {
    return fromEnvironment;
  }
  return p.join(Directory.current.path, '..', '..', 'third_party', 'gn', 'gn');
}();

/// Parses [gn] (the text of a BUILD.gn) with the real GN parser.
Future<GnBlock> parse(String gn) async {
  final Directory temp = Directory.systemTemp.createTempSync('gn_to_bazel_test');
  addTearDown(() => temp.deleteSync(recursive: true));
  final file = File(p.join(temp.path, 'BUILD.gn'))..writeAsStringSync(gn);
  return loadGnFile(file.path, gnBinary: gnBinary);
}

Future<GnFileEvaluation> evaluate(
  String gn, {
  Assumptions? assumptions,
  Set<String> externalVariables = knownExternalVariables,
  Set<String> templates = const <String>{'test_fixtures'},
  Set<String> skip = const <String>{},
  Map<String, Condition> targetConditions = const <String, Condition>{},
}) async {
  return evaluateGnFile(
    await parse(gn),
    assumptions: assumptions ?? linuxHostAssumptions(),
    templates: templates,
    externalVariables: externalVariables,
    booleanVariables: knownBooleanVariables,
    skipTargets: skip,
    targetConditions: targetConditions,
  );
}

Future<String> convert(
  String gn, {
  Assumptions? assumptions,
  String gnPackage = '//flutter/example',
  Set<String> externalVariables = knownExternalVariables,
  Set<String> templates = const <String>{'test_fixtures'},
  Set<String> skip = const <String>{},
  String? appendix,
  OutputLayout layout = const OutputLayout.main(),
  Map<String, Condition> targetConditions = const <String, Condition>{},
  Set<String> linkedStaticLibraries = const <String>{},
  Map<String, List<String>> extraSources = const <String, List<String>>{},
  Map<String, Map<String, List<String>>> extraSourcesWhen =
      const <String, Map<String, List<String>>>{},
  Map<String, List<String>> interfaceDeps = const <String, List<String>>{},
  Map<String, String> installNames = const <String, String>{},
  Map<String, String> uncarriedDataDeps = const <String, String>{},
}) async {
  return emitBuildFile(
    await evaluate(
      gn,
      assumptions: assumptions,
      externalVariables: externalVariables,
      templates: templates,
      skip: skip,
      targetConditions: targetConditions,
    ),
    gnPackage: gnPackage,
    skipTargets: skip,
    appendix: appendix,
    layout: layout,
    linkedStaticLibraries: linkedStaticLibraries,
    extraSources: extraSources,
    extraSourcesWhen: extraSourcesWhen,
    interfaceDeps: interfaceDeps,
    installNames: installNames,
    uncarriedDataDeps: uncarriedDataDeps,
  );
}

/// A GN source tree in a temporary directory holding [files] (paths relative
/// to the root, contents), for tests of imports and templates.
GnSourceTree sourceTree(Map<String, String> files) {
  final Directory root = Directory.systemTemp.createTempSync('gn_to_bazel_tree');
  addTearDown(() => root.deleteSync(recursive: true));
  File(p.join(root.path, '.gn')).writeAsStringSync('buildconfig = "//BUILDCONFIG.gn"\n');
  for (final MapEntry<String, String> file in files.entries) {
    File(p.join(root.path, file.key))
      ..createSync(recursive: true)
      ..writeAsStringSync(file.value);
  }
  return GnSourceTree(root.path, gnBinary: gnBinary);
}

/// A BUILDCONFIG.gn with Windows' ThinLTO config as the engine's has it: the
/// config among the defaults of an optimized Windows build, and the
/// `shared_library` template that takes it off one library by label.
const String thinLtoBuildconfig = r'''
_native_compiler_configs = [ "//build/config/compiler:compiler" ]
_win_thin_lto_config = "//build/config/compiler:win_thin_lto"
_use_win_thin_lto_config = is_win && !is_debug
if (_use_win_thin_lto_config) {
  _native_compiler_configs += [ _win_thin_lto_config ]
}
if (_use_win_thin_lto_config) {
  assert(!use_flutter_cxx, "Conflicts with the shared_library template above.")

  template("shared_library") {
    target("shared_library", target_name) {
      forward_variables_from(invoker, "*")
      _label = get_label_info(":$target_name", "label_no_toolchain")
      if (_label == "//flutter/loader:libvulkan") {
        configs -= [ _win_thin_lto_config ]
      }
    }
  }
}
''';

/// Evaluates [file] of [tree] with imports under `//lib/` evaluated and
/// `//known/config.gni` taken as known, like the engine's policy.
GnFileEvaluation evaluateIn(
  GnSourceTree tree,
  String file, {
  Assumptions? assumptions,
  Set<String> templates = const <String>{},
  ImportPolicy importPolicy = const ImportPolicy(
    evaluatedPrefixes: <String>{'//lib/'},
    known: <String>{'//known/config.gni', '//flutter/build/zip_bundle.gni'},
  ),
}) {
  return evaluateGnFile(
    tree.load(tree.resolve(file)),
    assumptions: assumptions ?? linuxHostAssumptions(),
    templates: templates,
    externalVariables: knownExternalVariables,
    booleanVariables: knownBooleanVariables,
    tree: tree,
    importPolicy: importPolicy,
  );
}

/// The unconditional string items of [variable] of [target].
List<String> strings(GnTarget target, String variable) {
  return <String>[
    for (final GnValue value in target.variables[variable]!.unconditionalItems!)
      (value as GnStringValue).value,
  ];
}

/// Matches a [GnError] whose message mentions [line] of the input and
/// contains [message].
Matcher throwsGnError({required int line, required String message}) {
  return throwsA(
    isA<GnError>()
        .having((GnError e) => e.location.line, 'line', line)
        .having((GnError e) => e.message, 'message', contains(message)),
  );
}

/// The variables testing/run_tests.py's `make_test` calls name in a
/// literal `extra_env`, by suite ([script] is the script's text).
Map<String, Set<String>> makeTestExtraEnv(String script) {
  final result = <String, Set<String>>{};
  for (final RegExpMatch call in RegExp(r"make_test\(\s*'(\w+)'").allMatches(script)) {
    // The call's text, to the parenthesis that closes it.
    var depth = 1;
    int end = call.end;
    while (end < script.length && depth > 0) {
      final String character = script[end];
      if (character == '(') {
        depth++;
      } else if (character == ')') {
        depth--;
      }
      end++;
    }
    final RegExpMatch? env = RegExp(r'extra_env=\{([^}]*)\}')
        .firstMatch(script.substring(call.start, end));
    if (env != null) {
      result[call.group(1)!] = RegExp(r"'(\w+)'\s*:")
          .allMatches(env.group(1)!)
          .map((RegExpMatch m) => m.group(1)!)
          .toSet();
    }
  }
  return result;
}

/// Matches a file's path that ends with [parts], a path written with
/// slashes, however the host and the code that made it separate the parts:
/// on a Windows host a path joined of a root and a GN path has both kinds.
Matcher endsWithPath(String parts) => predicate<String>(
  (String path) => p.split(p.normalize(path)).join('/').endsWith(parts),
  'a path ending with $parts',
);

void main() {
  group('gn_ast', () {
    test('keeps node types, locations and comments', () async {
      final GnBlock tree = await parse('''
import("//flutter/common/config.gni")

# A leading comment.
source_set("x") {
  sources = [
    "a.cc",
    # About b.
    "b.cc",  # Trailing.
  ]
  if (is_win) {
    sources += [ "c.cc" ]
  } else if (is_mac) {
    sources -= [ "a.cc" ]
  } else {
    defines = [ "D=1" ]
  }
}
''');
      expect(tree.statements, hasLength(2));
      final call = tree.statements[1] as GnFunctionCall;
      expect(call.name, 'source_set');
      expect(call.beforeComments, <String>['# A leading comment.']);
      expect(call.location.line, 4);
      expect((call.args.single as GnLiteral).stringValue, 'x');

      final List<GnNode> body = call.block!.statements;
      final sources = body[0] as GnBinary;
      expect(sources.op, '=');
      expect((sources.left as GnIdentifier).name, 'sources');
      final list = sources.right as GnList;
      expect(list.items, hasLength(2));
      expect(list.items[1].beforeComments, <String>['# About b.']);
      expect(list.items[1].suffixComments, <String>['# Trailing.']);
      expect(list.items[1].location.line, 8);

      final condition = body[1] as GnCondition;
      expect((condition.condition as GnIdentifier).name, 'is_win');
      expect(condition.orElse, isA<GnCondition>());
      final elseIf = condition.orElse! as GnCondition;
      expect(elseIf.orElse, isA<GnBlock>());
      expect((elseIf.thenBlock.statements.single as GnBinary).op, '-=');
    });

    test('a file with CR LF line ends reads as the same file with LF', () async {
      // A Windows checkout has the repository's GN files with CR LF (git's
      // text=auto; the build's own files have a rule and are LF), and GN
      // leaves the CR at the end of every comment: its tree of such a file
      // is the LF file's but for that. The converter copies comments into
      // what it generates, so with the CR a Windows host generated another
      // file than the one checked in -- for every GN file with a comment
      // that is kept.
      const gn = '''
# A comment at the top of the file.

# A comment by itself.

# A comment of two lines
# before a target.
source_set("a") {
  # Before the sources.
  sources = [
    "a.cc",  # after a source
    "b.cc",
  ]
  if (is_win) {
    defines = [ "X" ]  # after an assignment
  }
}
''';
      final String crlf = gn.replaceAll('\n', '\r\n');
      expect(crlf.split('\r\n'), hasLength(gn.split('\n').length));

      // The tree: every comment as in the LF file's.
      List<String> comments(GnNode node) => <String>[
        ...node.beforeComments,
        if (node is GnComment) node.text,
        ...node.suffixComments,
        ...switch (node) {
          GnBlock(:final List<GnNode> statements) => statements.expand(comments),
          GnList(:final List<GnNode> items) => items.expand(comments),
          GnBinary(:final GnNode left, :final GnNode right) => <String>[
            ...comments(left),
            ...comments(right),
          ],
          GnFunctionCall(:final List<GnNode> args, :final GnBlock? block) => <String>[
            ...args.expand(comments),
            if (block != null) ...comments(block),
          ],
          GnCondition(:final GnBlock thenBlock) => comments(thenBlock),
          _ => const <String>[],
        },
      ];
      final List<String> ofLf = comments(await parse(gn));
      expect(ofLf, <String>[
        '# A comment at the top of the file.',
        '# A comment by itself.',
        '# A comment of two lines',
        '# before a target.',
        '# Before the sources.',
        '# after a source',
        '# after an assignment',
      ]);
      expect(comments(await parse(crlf)), ofLf);

      // And what is generated: the same text, with no CR in it.
      final String generated = await convert(gn);
      expect(generated, contains('# before a target.\ncc_library(\n'));
      expect(generated, contains('    # Before the sources.\n'));
      expect(generated, contains('# after a source\n'));
      expect(await convert(crlf), generated);
    });

    test('text is read with LF line ends', () {
      expect(lfLineEnds('a\r\nb\r\n'), 'a\nb\n');
      // A comment of GN's tree: the CR, and no LF after it.
      expect(lfLineEnds('# a comment\r'), '# a comment');
      // Text with LF is the text itself; a CR inside a line is the line's.
      expect(lfLineEnds('a\nb\n'), 'a\nb\n');
      expect(lfLineEnds('a\rb\n'), 'a\rb\n');
      expect(lfLineEnds(''), '');

      final Directory temp = Directory.systemTemp.createTempSync('gn_to_bazel_text');
      addTearDown(() => temp.deleteSync(recursive: true));
      final file = File(p.join(temp.path, 'run_tests.py'))
        ..writeAsBytesSync(utf8.encode("flags = [\r\n  'a',\r\n]\r\n"));
      expect(readText(file.path), "flags = [\n  'a',\n]\n");
    });

    test('a check that fails says where the two texts first differ', () {
      expect(firstDifference('a\nb\nc\n', 'a\nB\nd\n'), 'line 2: checked in "b", generated "B"');
      // What does not print is spelled out: this is where a host's fault
      // of that kind was a guess before.
      expect(
        firstDifference('# a comment\nx\n', '# a comment\r\nx\n'),
        r'line 1: checked in "# a comment", generated "# a comment\r"',
      );
      expect(
        firstDifference('srcs = ["a/b.cc"]\n', 'srcs = ["a\\b.cc"]\n'),
        r'line 1: checked in "srcs = [\"a/b.cc\"]", generated "srcs = [\"a\\b.cc\"]"',
      );
      // One text longer than the other.
      expect(firstDifference('a\n', 'a\nb\n'), 'line 2: checked in "", generated "b"');
      expect(firstDifference('a', 'a\nb'), 'line 2: checked in no such line, generated "b"');
      expect(firstDifference('a\nb', 'a'), 'line 2: checked in "b", generated no such line');
      // A long line is cut.
      final String long = 'x' * 300;
      expect(
        firstDifference(long, '${long}y'),
        'line 1: checked in "${'x' * 200}...", generated "${'x' * 200}..."',
      );
      expect(firstDifference('a\n', 'a\n'), 'no line differs');
    });

    test('resolves string escapes', () async {
      final GnBlock tree = await parse(r'''
x = "a\"b\$c"
''');
      final assignment = tree.statements.single as GnBinary;
      final literal = assignment.right as GnLiteral;
      expect(literal.stringValue, r'a"b$c');
      expect(literal.hasExpansion, isFalse);
      expect(GnLiteral(literal.location, r'"$x/y"').hasExpansion, isTrue);
    });
  });

  group('gn_eval', () {
    test('folds conditions the assumptions decide and keeps the rest', () async {
      final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  sources = [ "a.cc" ]
  if (is_linux) {
    sources += [ "linux.cc" ]
  }
  if (is_win) {
    sources += [ "win.cc" ]
  }
  if (enable_backtrace && !is_wasm) {
    sources += [ "backtrace.cc" ]
  }
  if (slimpeller) {
    sources += [ "slim.cc" ]
  } else {
    sources += [ "full.cc" ]
  }
}
''');
      final GnTarget target = evaluation.targets.single;
      expect(target.rule, 'source_set');
      expect(target.name, 'x');
      expect(target.condition, Condition.always);
      final List<GnAssignment> assignments = target.variables['sources']!.assignments;
      expect(assignments.map((GnAssignment a) => a.items.single.toString()), <String>[
        '"a.cc"',
        '"linux.cc"',
        '"backtrace.cc"',
        '"slim.cc"',
        '"full.cc"',
      ]);
      expect(assignments[1].condition, Condition.always);
      expect(assignments[1].sourceConditions, <String>['is_linux']);
      expect(assignments[2].condition, Condition.always);
      expect(assignments[2].sourceConditions, <String>['enable_backtrace && !is_wasm']);
      expect(assignments[3].condition, const ConditionVariable('slimpeller'));
      expect(assignments[4].condition, const ConditionNot(ConditionVariable('slimpeller')));
      expect(assignments[4].sourceConditions, <String>['!(slimpeller)']);
    });

    test('keeps get_target_outputs() as a value naming the target, filtered', () async {
      final GnFileEvaluation evaluation = await evaluate('''
group("x") {
  testonly = true
  fixtures = [ "a.png" ] + filter_include(get_target_outputs("//flutter/test:stages"), [ "*.iplr" ])
  fixtures += get_target_outputs("//flutter/other:bundle")
  names = filter_include([ "a.iplr", "b.txt", "c.iplr" ], [ "*.iplr" ])
}
''');
      final GnTarget target = evaluation.targets.single;
      expect(
        target.variables['fixtures']!.assignments.expand((GnAssignment a) => a.items),
        <GnValue>[
          const GnStringValue('a.png'),
          const GnTargetOutputsValue('//flutter/test:stages', <String>['*.iplr']),
          const GnTargetOutputsValue('//flutter/other:bundle', <String>[]),
        ],
      );
      expect(target.variables['names']!.assignments.single.items, <GnValue>[
        const GnStringValue('a.iplr'),
        const GnStringValue('c.iplr'),
      ]);
    });

    test('applies assumptions to a condition built outside evaluation', () {
      final Assumptions assumptions = linuxHostAssumptions();
      const Condition debug = ConditionVariable('is_debug');
      expect(assumptions.apply(const ConditionVariable('is_win')), Condition.never);
      expect(assumptions.apply(const ConditionNot(ConditionVariable('is_win'))), Condition.always);
      expect(assumptions.apply(debug), debug);
      expect(
        assumptions.apply(
          const ConditionAnd(<Condition>[
            ConditionNot(ConditionVariable('is_win')),
            ConditionNot(debug),
          ]),
        ),
        const ConditionNot(debug),
      );
      expect(
        assumptions.apply(const ConditionAnd(<Condition>[ConditionVariable('is_win'), debug])),
        Condition.never,
      );
    });

    test('evaluates string comparisons and else-if chains', () async {
      final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  if (target_os == "wasm") {
    sources = [ "wasm.cc" ]
  } else if (target_os != "fuchsia") {
    sources = [ "other.cc" ]
  } else {
    sources = [ "fuchsia.cc" ]
  }
  if (flutter_runtime_mode == "release") {
    defines = [ "RELEASE" ]
  }
}
''');
      final GnTarget target = evaluation.targets.single;
      expect(target.variables['sources']!.unconditionalItems, <GnValue>[
        const GnStringValue('other.cc'),
      ]);
      final GnAssignment defines = target.variables['defines']!.assignments.single;
      expect(defines.condition, const ConditionComparison('flutter_runtime_mode', true, 'release'));
      expect(defines.condition.gnSource, 'flutter_runtime_mode == "release"');
    });

    test('applies -= and the += on configs that set_defaults allows', () async {
      final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  sources = [
    "a.cc",
    "b.cc",
  ]
  sources -= [ "a.cc" ]
  configs += [ "//build/config/compiler:no_chromium_code" ]
  configs -= [ "//build/config/compiler:chromium_code" ]
}
''');
      final GnTarget target = evaluation.targets.single;
      expect(target.variables['sources']!.unconditionalItems, <GnValue>[
        const GnStringValue('b.cc'),
      ]);
      expect(target.variables['configs']!.assignments.map((GnAssignment a) => a.op), <String>[
        '+=',
        '-=',
      ]);
    });

    test('follows local variables and string concatenation', () async {
      final GnFileEvaluation evaluation = await evaluate('''
common_sources = [ "common.cc" ]
source_set("x") {
  sources = common_sources + [ "x.cc" ]
  defines = [ "PREFIX_" + "SUFFIX" ]
}
''');
      final GnTarget target = evaluation.targets.single;
      expect(target.variables['sources']!.unconditionalItems, <GnValue>[
        const GnStringValue('common.cc'),
        const GnStringValue('x.cc'),
      ]);
      expect(target.variables['defines']!.unconditionalItems, <GnValue>[
        const GnStringValue('PREFIX_SUFFIX'),
      ]);
      await expectLater(
        evaluate('''
source_set("x") {
  sources = [ "a.cc" ]
  sources += "b.cc"
}
'''),
        throwsGnError(line: 3, message: '+= of a scalar to the list sources'),
      );
    });

    test('expands known strings and leaves the rest alone', () async {
      final GnFileEvaluation evaluation = await evaluate(r'''
source_set("x") {
  sources = [ "a.cc" ]
  deps = [ "$dart_src/runtime/bin:elf_loader" ]
}
''');
      expect(evaluation.targets.single.variables['deps']!.unconditionalItems, <GnValue>[
        const GnStringValue('//flutter/third_party/dart/runtime/bin:elf_loader'),
      ]);
      await expectLater(
        evaluate(r'''
source_set("x") {
  sources = [ "$mystery_dir/a.cc" ]
}
'''),
        throwsGnError(line: 2, message: r'string expansion of $mystery_dir is not supported'),
      );
    });

    test('keeps an external variable inside a string as a reference', () async {
      final GnFileEvaluation evaluation = await evaluate(r'''
source_set("version") {
  sources = [ "version.cc" ]
  defines = [
    "FLUTTER_ENGINE_VERSION=\"$engine_version\"",
    "BOTH=${engine_version}$content_hash",
  ]
}
''');
      expect(evaluation.targets.single.variables['defines']!.unconditionalItems, <GnValue>[
        const GnExpandedString(<GnValue>[
          GnStringValue('FLUTTER_ENGINE_VERSION="'),
          GnReference('engine_version'),
          GnStringValue('"'),
        ]),
        const GnExpandedString(<GnValue>[
          GnStringValue('BOTH='),
          GnReference('engine_version'),
          GnReference('content_hash'),
        ]),
      ]);
    });

    test('expands a local holding a bare external reference', () async {
      // darwin/common's test_config: `_platform_path = mac_platform_path`
      // under is_mac, read by cflags and include_dirs. Under is_ios the
      // local holds ios_platform_path, which the generation scope assumes
      // as a reference per case of use_ios_simulator (darwin_sdk.gni picks
      // the iPhoneSimulator or the iPhoneOS platform's path by it): a value
      // per case, each the string around its reference.
      final GnFileEvaluation evaluation = await evaluate(r'''
config("test_config") {
  if (is_ios) {
    _platform_path = ios_platform_path
  } else if (is_mac) {
    _platform_path = mac_platform_path
  }
  cflags = [ "-F$_platform_path/Developer/Library/Frameworks" ]
  include_dirs = [ "$_platform_path/Developer/usr/lib" ]
}
''', assumptions: generationAssumptions());
      final GnTarget config = evaluation.targets.single;
      expect(
        config.variables['cflags']!.liveItems.map(
          (GnListItem item) => '${item.condition}: ${item.value}',
        ),
        <String>[
          r'is_ios && use_ios_simulator: "-F$ios_simulator_platform_path/Developer/Library/Frameworks"',
          r'is_ios && !use_ios_simulator: "-F$ios_device_platform_path/Developer/Library/Frameworks"',
          r'is_mac: "-F$mac_platform_path/Developer/Library/Frameworks"',
        ],
      );
      expect(
        config.variables['include_dirs']!.liveItems.map(
          (GnListItem item) => '${item.condition}: ${item.value}',
        ),
        <String>[
          r'is_ios && use_ios_simulator: "$ios_simulator_platform_path/Developer/usr/lib"',
          r'is_ios && !use_ios_simulator: "$ios_device_platform_path/Developer/usr/lib"',
          r'is_mac: "$mac_platform_path/Developer/usr/lib"',
        ],
      );
    });

    test('expands a string of two cased variables into their combinations', () async {
      // darwin/common's Swift target triple,
      // `"$darwin_target_arch-apple-ios$ios_testing_deployment_target$darwin_target_sim"`:
      // the CPU's name (darwin_sdk.gni: x86_64 for x64) by the simulator's
      // suffix, each combination under the conjunction of its cases.
      final GnFileEvaluation evaluation = await evaluate(r'''
config("test_config") {
  if (is_ios) {
    swiftflags = [
      "-target",
      "$darwin_target_arch-apple-ios$ios_testing_deployment_target$darwin_target_sim",
    ]
  }
}
''', assumptions: generationAssumptions());
      final GnTarget config = evaluation.targets.single;
      expect(
        config.variables['swiftflags']!.liveItems.map(
          (GnListItem item) => '${item.condition}: ${item.value}',
        ),
        <String>[
          'is_ios: "-target"',
          'is_ios && current_cpu == "arm64" && use_ios_simulator: "arm64-apple-ios15.0-simulator"',
          'is_ios && current_cpu == "arm64" && !use_ios_simulator: "arm64-apple-ios15.0"',
          'is_ios && current_cpu == "x64" && use_ios_simulator: "x86_64-apple-ios15.0-simulator"',
          'is_ios && current_cpu == "x64" && !use_ios_simulator: "x86_64-apple-ios15.0"',
        ],
      );
      // A predicate's cases read outright, and `is_apple` (BUILDCONFIG.gn's
      // `is_ios || is_mac`) as the two conditions.
      final GnFileEvaluation direct = await evaluate(r'''
source_set("x") {
  sources = [ "x.cc" ]
  if (is_apple) {
    sources += [ "apple.cc" ]
  }
  defines = [ "SIM=$darwin_target_sim" ]
}
''', assumptions: generationAssumptions());
      final GnTarget x = direct.targets.single;
      expect(
        x.variables['sources']!.liveItems.map(
          (GnListItem item) => '${item.condition}: ${item.value}',
        ),
        <String>['true: "x.cc"', 'is_ios || is_mac: "apple.cc"'],
      );
      expect(
        x.variables['defines']!.liveItems.map(
          (GnListItem item) => '${item.condition}: ${item.value}',
        ),
        <String>['use_ios_simulator: "SIM=-simulator"', '!use_ios_simulator: "SIM="'],
      );
    });

    test('expands a local holding a reference per case', () async {
      // The same config with is_ios a condition too (the iOS port's
      // reading): a value per case, each the string around its reference.
      final GnFileEvaluation evaluation = await evaluate(
        r'''
config("test_config") {
  if (is_ios) {
    _platform_path = ios_platform_path
  } else if (is_mac) {
    _platform_path = mac_platform_path
  }
  cflags = [ "-F$_platform_path/Developer/Library/Frameworks" ]
}
''',
        assumptions: Assumptions(const <String, GnValue>{}),
        externalVariables: <String>{...knownExternalVariables, 'ios_platform_path'},
      );
      final GnTarget config = evaluation.targets.single;
      expect(
        config.variables['cflags']!.liveItems.map(
          (GnListItem item) => '${item.condition}: ${item.value}',
        ),
        <String>[
          r'is_ios: "-F$ios_platform_path/Developer/Library/Frameworks"',
          r'is_mac: "-F$mac_platform_path/Developer/Library/Frameworks"',
        ],
      );
    });

    test('follows boolean variables, decided or not', () async {
      final GnFileEvaluation evaluation = await evaluate('''
use_swiftshader = enable_unittests && shell_enable_gl
use_slim = slimpeller && !is_fuchsia
if (use_swiftshader) {
  source_set("gl") {
    sources = [ "gl.cc" ]
  }
}
source_set("x") {
  sources = [ "x.cc" ]
  if (use_slim) {
    sources += [ "slim.cc" ]
  }
}
''');
      expect(evaluation.targets.map((GnTarget t) => t.name), <String>['gl', 'x']);
      expect(evaluation.targets[0].condition, Condition.always);
      final GnAssignment slim = evaluation.targets[1].variables['sources']!.assignments[1];
      expect(slim.condition, const ConditionVariable('slimpeller'));
    });

    test('compares two known strings', () async {
      final GnFileEvaluation evaluation = await evaluate('''
if (current_toolchain == host_toolchain) {
  source_set("host_only") {
    sources = [ "a.cc" ]
  }
}
''');
      expect(evaluation.targets.single.condition, Condition.always);
      await expectLater(
        evaluate('''
if (current_toolchain == unknown_toolchain) {
  source_set("x") {
    sources = [ "a.cc" ]
  }
}
'''),
        throwsGnError(line: 1, message: 'needs both values to be known'),
      );
    });

    test(
      "`target_os == host_os` is decided where the assumptions say the tree is the hosts'",
      () async {
        // ANGLE's metal_backend.gni compiles the Metal backend's shaders at
        // build time under `!is_ios && target_os == host_os`. Neither side is
        // a string the generation scope can compare (the target OS is open,
        // the host is the generation's own). For a tree only the hosts build
        // the manifest says the two are one (targetOsIsHostOs); without that
        // word the comparison is the error it was.
        const gn = '''
if (target_os == host_os) {
  source_set("for_the_host") {
    sources = [ "a.cc" ]
  }
}
if (host_os != current_os) {
  source_set("cross") {
    sources = [ "b.cc" ]
  }
}
''';
        final GnFileEvaluation evaluation = await evaluate(
          gn,
          assumptions: generationAssumptions().withValues(<String, GnValue>{
            targetOsIsHostOs: const GnBoolValue(true),
          }),
        );
        expect(evaluation.targets.map((GnTarget t) => t.name), <String>['for_the_host']);
        expect(evaluation.targets.single.condition, Condition.always);
        await expectLater(
          evaluate(gn, assumptions: generationAssumptions()),
          throwsGnError(
            line: 1,
            message: 'comparison of target_os with host_os needs both values to be known',
          ),
        );
      },
    );

    test(
      r'`current_toolchain == default_toolchain` holds; `($default_toolchain)` is dropped',
      () async {
        // glslang's shape: an action defined in the default toolchain alone
        // and named with the suffix. A Bazel package is loaded once per
        // configuration, so the test holds and the suffix says nothing --
        // with the toolchains open (the generation scope) as with them known.
        for (final assumptions in <Assumptions>[generationAssumptions(), linuxHostAssumptions()]) {
          final GnFileEvaluation evaluation = await evaluate(r'''
if (current_toolchain == default_toolchain) {
  source_set("build_info") {
    sources = [ "info.cc" ]
  }
}
if (default_toolchain != current_toolchain) {
  source_set("elsewhere") {
    sources = [ "e.cc" ]
  }
}
source_set("lib") {
  sources = [ "lib.cc" ]
  public_deps = [ ":build_info($default_toolchain)" ]
  deps = [ "//flutter/other:thing(${default_toolchain})" ]
}
''', assumptions: assumptions);
          expect(evaluation.targets.map((GnTarget t) => '${t.name} [${t.condition}]'), <String>[
            'build_info [true]',
            'lib [true]',
          ]);
          expect(strings(evaluation.targets[1], 'public_deps'), <String>[':build_info']);
          expect(strings(evaluation.targets[1], 'deps'), <String>['//flutter/other:thing']);
        }
      },
    );

    test('compares a string written under conditions case by case', () async {
      // skia.gni's skia_gl_standard: "webgl" where is_wasm, "" otherwise.
      // `== "webgl"` is the wasm case's condition, `== "gles"` no case at
      // all, `!= "gles"` every case.
      final GnFileEvaluation evaluation = await evaluate('''
if (is_wasm) {
  gl_standard = "webgl"
} else {
  gl_standard = ""
}
source_set("x") {
  sources = [ "x.cc" ]
  if (gl_standard == "webgl") {
    defines = [ "WEBGL" ]
  }
  if (gl_standard == "gles") {
    sources += [ "gles.cc" ]
  }
  if (gl_standard != "gles") {
    sources += [ "not_gles.cc" ]
  }
}
''', assumptions: generationAssumptions());
      final GnTarget target = evaluation.targets.single;
      expect(
        target.variables['defines']!.assignments.map((GnAssignment a) => a.toString()),
        <String>['[is_wasm] = ["WEBGL"]'],
      );
      expect(
        target.variables['sources']!.assignments.map((GnAssignment a) => a.toString()),
        <String>['[true] = ["x.cc"]', '[true] += ["not_gles.cc"]'],
      );
    });

    test("an OS name's comparison the assumptions deny is decided", () async {
      // `target_os != "win"` where is_win is false (the generation scope),
      // `full_target_platform_name == "windows-x64"` the same;
      // `target_os == "wasm"` stays open there, as `target_os != "android"`
      // does since the Android platform (skcms's condition), and
      // `full_target_platform_name == "ios-arm64"` since the iOS port.
      final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  sources = [ "x.cc" ]
  if (target_os != "win") {
    sources += [ "not_win.cc" ]
  }
  if (full_target_platform_name == "windows-x64") {
    sources += [ "win.cc" ]
  }
  if (full_target_platform_name == "ios-arm64") {
    sources += [ "ios.cc" ]
  }
  if (target_os == "wasm") {
    sources += [ "wasm.cc" ]
  }
}
''', assumptions: generationAssumptions());
      expect(
        evaluation.targets.single.variables['sources']!.assignments.map(
          (GnAssignment a) => a.toString(),
        ),
        <String>[
          '[true] = ["x.cc"]',
          '[true] += ["not_win.cc"]',
          '[full_target_platform_name == "ios-arm64"] += ["ios.cc"]',
          '[target_os == "wasm"] += ["wasm.cc"]',
        ],
      );
    });

    test("an out directory's assumptions follow its arguments and what GN derives from them", () {
      // The oracle's reading of a GN out directory: the directory's own
      // arguments (gn args --list) over the Linux host build's, with the
      // OS predicates, toolchains, platform names and testing.gni's
      // predicates as BUILDCONFIG.gn and config.gni derive them from the
      // target and the host -- an iOS simulator build on an arm64 Mac here.
      final Assumptions ios = outDirectoryAssumptions(const <String, GnValue>{
        'host_os': GnStringValue('mac'),
        'host_cpu': GnStringValue('arm64'),
        'target_os': GnStringValue('ios'),
        'target_cpu': GnStringValue('arm64'),
        'use_ios_simulator': GnBoolValue(true),
        'is_debug': GnBoolValue(true),
        'flutter_runtime_mode': GnStringValue('debug'),
        'skia_use_gl': GnBoolValue(false),
        'skia_use_metal': GnBoolValue(true),
        'impeller_enable_metal': GnBoolValue(true),
        'impeller_enable_opengles': GnBoolValue(false),
        'impeller_enable_vulkan': GnBoolValue(false),
        'disable_vma_stl_shared_mutex': GnBoolValue(true),
      });
      expect(ios['is_ios'], const GnBoolValue(true));
      expect(ios['is_mac'], const GnBoolValue(false));
      expect(ios['is_linux'], const GnBoolValue(false));
      expect(ios['is_apple'], const GnBoolValue(true));
      expect(ios['current_os'], const GnStringValue('ios'));
      expect(ios['current_cpu'], const GnStringValue('arm64'));
      expect(ios['host_toolchain'], const GnStringValue('//build/toolchain/mac:clang_arm64'));
      expect(
        ios['default_toolchain'],
        const GnStringValue('//build/toolchain/mac:ios_clang_arm_sim'),
      );
      expect(
        ios['current_toolchain'],
        const GnStringValue('//build/toolchain/mac:ios_clang_arm_sim'),
      );
      expect(ios['use_ios_simulator'], const GnBoolValue(true));
      expect(ios['is_debug'], const GnBoolValue(true));
      // testing.gni: no host-toolchain suites on iOS, the iOS suite in debug.
      expect(ios['enable_unittests'], const GnBoolValue(false));
      expect(ios['enable_ios_unittests'], const GnBoolValue(true));
      // config.gni: no engine artifacts outside the host toolchain on iOS;
      // the host's prebuilt SDK; the names.
      expect(ios['build_engine_artifacts'], const GnBoolValue(false));
      expect(
        ios['prebuilt_dart_sdk'],
        const GnStringValue('//flutter/prebuilts/macos-arm64/dart-sdk'),
      );
      expect(ios['full_platform_name'], const GnStringValue('darwin-arm64'));
      expect(ios['full_target_platform_name'], const GnStringValue('ios-arm64'));
      // The directory's arguments take the Linux values' place.
      expect(ios['skia_use_gl'], const GnBoolValue(false));
      expect(ios['impeller_enable_metal'], const GnBoolValue(true));
      expect(ios['disable_vma_stl_shared_mutex'], const GnBoolValue(true));
      // The runtime mode is the directory's too.
      expect(ios['flutter_runtime_mode'], const GnStringValue('debug'));

      // A Mac's host build: the host toolchain is the default one.
      final Assumptions mac = outDirectoryAssumptions(const <String, GnValue>{
        'host_os': GnStringValue('mac'),
        'host_cpu': GnStringValue('arm64'),
        'target_os': GnStringValue('mac'),
        'target_cpu': GnStringValue('arm64'),
      });
      expect(mac['default_toolchain'], const GnStringValue('//build/toolchain/mac:clang_arm64'));
      expect(mac['enable_unittests'], const GnBoolValue(true));
      expect(mac['build_engine_artifacts'], const GnBoolValue(true));
      expect(mac['platform_name'], const GnStringValue('darwin'));
      expect(mac['is_mac'], const GnBoolValue(true));

      // The Linux host's own directory reads as the Linux assumptions.
      final Assumptions linux = outDirectoryAssumptions(const <String, GnValue>{
        'host_os': GnStringValue('linux'),
        'host_cpu': GnStringValue('x64'),
        'target_os': GnStringValue(''),
        'target_cpu': GnStringValue(''),
      });
      final Assumptions host = linuxHostAssumptions();
      for (final String name in host.names) {
        expect(linux[name], host[name], reason: name);
      }
    });

    test('the generation scope is the host scope less what GN derives from the target', () {
      // Every value generationAssumptions fixes is the host's; what it
      // leaves open is exactly the target (its OS, CPU, toolchains and
      // names) and the arguments GN derives from it, each with a
      // config_setting. An argument added to linuxHostAssumptions lands
      // here, to be classified: derived (and given a setting) or an input
      // of tools/gn's (and kept, as Skia's are).
      final Assumptions host = linuxHostAssumptions();
      final Assumptions generation = generationAssumptions();
      for (final String name in generation.names) {
        final GnValue? value = generation[name];
        if (value is GnConditionValue) {
          final GnValue? expected = host[name];
          if (name == 'using_sanitizer' || name == 'skia_enable_ganesh') {
            // BUILDCONFIG.gn's formula over is_asan, and tools/gn's over
            // slimpeller (Skia's Ganesh backend where the build is not a
            // Slimpeller one): settings both scopes leave open, so the same
            // formula in both.
            expect(expected, value, reason: name);
            continue;
          }
          // An argument the web build passes differently: a formula over
          // the OS that comes out as the host's value on the host.
          expect(expected, isA<GnBoolValue>(), reason: name);
          expect(
            host.apply(value.condition),
            ConditionConstant((expected! as GnBoolValue).value),
            reason: name,
          );
          continue;
        }
        if (value is GnCasedValue && value.variable == 'target_os') {
          // An argument tools/gn passes per target OS (skia_gl_standard):
          // the host's value is its linux case.
          expect(host[name], GnStringValue(value.values['linux']!), reason: name);
          continue;
        }
        expect(value, host[name], reason: name);
      }
      expect(
        generation.names.where((String n) => generation[n] is GnConditionValue).toList()..sort(),
        // ... and is_apple, BUILDCONFIG.gn's `is_ios || is_mac`, its Ozone
        // platforms, which are `is_linux`, its using_sanitizer, which is
        // `is_asan`, and Skia's Ganesh backend, which is `!slimpeller`.
        <String>[
          ...perTargetOsArguments.keys,
          'is_apple',
          'ozone_platform_wayland',
          'ozone_platform_x11',
          'skia_enable_ganesh',
          'using_sanitizer',
        ]..sort(),
      );
      expect(host.names.where((String name) => generation[name] == null).toList()..sort(), <String>[
        'build_engine_artifacts',
        'current_cpu',
        'current_os',
        'current_toolchain',
        'default_toolchain',
        'disable_vma_stl_shared_mutex',
        // A setting (build/bazel:embedder_for_target); off on the host.
        'embedder_for_target',
        'enable_backtrace',
        // The iOS embedding's XCTest suite's condition, a setting (testing's
        // ios_unittests_enabled); off on the host.
        'enable_ios_unittests',
        'enable_unittests',
        'full_target_platform_name',
        'host_toolchain',
        'impeller_enable_metal',
        'impeller_enable_opengles',
        'impeller_enable_vulkan',
        'is_android',
        // The macOS port and the iOS port:
        // is_mac and is_ios are the Apple platforms' (is_apple is their
        // formula, above).
        'is_ios',
        'is_linux',
        'is_mac',
        'is_wasm',
        'shell_enable_gl',
        'shell_enable_metal',
        'shell_enable_software',
        'shell_enable_vulkan',
        // The wasm toolchains set these per variant: the web build's
        // settings (webVariantArguments).
        'skia_use_icu',
        'skia_use_libpng_decode',
        'skia_use_libpng_encode',
        'skia_use_rust_png_decode',
        'skia_use_rust_png_encode',
        'skia_use_wuffs',
        'target_cpu',
        'target_os',
        'target_platform_name',
        'test_enable_gl',
        'test_enable_metal',
        'test_enable_software',
        'test_enable_vulkan',
        'use_flutter_cxx',
      ]);
    });

    test('a disjunction of a conjunction and its denied terms always holds', () {
      // The condition a name defined in both branches of an `if` on a
      // conjunction is defined under (skcms's arch() template); and the
      // duals of the conjunction's simplifications.
      const a = ConditionVariable('a');
      const b = ConditionVariable('b');
      final Condition both = Condition.conjunction(const <Condition>[a, b]);
      expect(Condition.disjunction(<Condition>[both, both.negated]), Condition.always);
      expect(Condition.disjunction(<Condition>[both, a.negated, b.negated]), Condition.always);
      expect(
        Condition.disjunction(<Condition>[
          a,
          Condition.conjunction(<Condition>[a.negated, b]),
        ]),
        Condition.disjunction(const <Condition>[a, b]),
      );
      expect(Condition.disjunction(<Condition>[a, both]), a);
    });

    test('a disjunction narrows the alternatives said beside a conjunction, and the dual', () {
      // display_list/testing lists a dependency under `is_mac` and again
      // under `(is_mac || is_ios) && impeller_enable_metal`: once, under
      // `is_mac || (is_ios && impeller_enable_metal)`.
      const a = ConditionVariable('a');
      const b = ConditionVariable('b');
      const c = ConditionVariable('c');
      final Condition abAndC = Condition.conjunction(<Condition>[
        Condition.disjunction(const <Condition>[a, b]),
        c,
      ]);
      expect(
        Condition.disjunction(<Condition>[a, abAndC]),
        Condition.disjunction(<Condition>[
          a,
          Condition.conjunction(const <Condition>[b, c]),
        ]),
      );
      // Every alternative said beside it: the conjunction goes.
      expect(
        Condition.disjunction(<Condition>[a, b, abAndC]),
        Condition.disjunction(const <Condition>[a, b]),
      );
      // The dual: `a && ((a && b) || c)` is `a && (b || c)`.
      final Condition abOrC = Condition.disjunction(<Condition>[
        Condition.conjunction(const <Condition>[a, b]),
        c,
      ]);
      expect(
        Condition.conjunction(<Condition>[a, abOrC]),
        Condition.conjunction(<Condition>[
          a,
          Condition.disjunction(const <Condition>[b, c]),
        ]),
      );
      expect(
        Condition.conjunction(<Condition>[a, b, abOrC]),
        Condition.conjunction(const <Condition>[a, b]),
      );
    });

    test('a conjunction takes a disjunction once whatever the order of its terms', () {
      // GN's `is_ios || is_mac` (fml's Objective-C sources) beside the
      // converter's is_apple, `is_mac || is_ios` in the other order: one
      // term, not a group of the two spellings.
      const a = ConditionVariable('a');
      const b = ConditionVariable('b');
      const c = ConditionVariable('c');
      final Condition ab = Condition.disjunction(const <Condition>[a, b]);
      final Condition ba = Condition.disjunction(const <Condition>[b, a]);
      expect(Condition.conjunction(<Condition>[ab, ba]), ab);
      expect(
        Condition.conjunction(<Condition>[c, ab, ba]),
        Condition.conjunction(<Condition>[c, ab]),
      );
      expect(
        Condition.conjunction(<Condition>[
          ab,
          Condition.disjunction(const <Condition>[b, c]),
        ]),
        isNot(ab),
      );
    });

    test(
      '`current_toolchain == host_toolchain` with neither assumed is the host predicate',
      () async {
        // The web scope: the toolchains open (a wasm build has the host's
        // toolchain beside its own), the comparison GN's "the host's own build".
        final open = Assumptions(const <String, GnValue>{});
        final GnFileEvaluation evaluation = await evaluate('''
if (current_toolchain == host_toolchain) {
  source_set("host_only") {
    sources = [ "a.cc" ]
  }
}
if (host_toolchain != current_toolchain) {
  source_set("target_only") {
    sources = [ "b.cc" ]
  }
}
''', assumptions: open);
        expect(evaluation.targets[0].condition, const ConditionVariable(hostToolchainPredicate));
        expect(
          evaluation.targets[1].condition,
          const ConditionVariable(hostToolchainPredicate).negated,
        );
        // Emitted: the host group of build/bazel, and its complement in a
        // conjunction.
        final String output = await convert('''
source_set("x") {
  sources = [ "x.cc" ]
  if (current_toolchain == host_toolchain) {
    sources += [ "host.cc" ]
  }
  if (is_wasm && current_toolchain != host_toolchain) {
    sources += [ "wasm_target.cc" ]
  }
}
''', assumptions: open);
        expect(output, contains('load("@bazel_skylib//lib:selects.bzl", "selects")'));
        expect(
          output,
          contains(
            '        "//engine/src/flutter/build/bazel:host_toolchain": [\n'
            '            "host.cc",  # current_toolchain == host_toolchain\n'
            '        ],\n',
          ),
        );
        expect(
          output,
          contains(
            'selects.config_setting_group(\n'
            '    name = "when_is_wasm_and_not_is_host_toolchain",\n'
            '    match_all = [\n'
            '        "@platforms//os:emscripten",\n'
            '        "//engine/src/flutter/build/bazel:not_host_toolchain",\n'
            '    ],\n'
            ')\n',
          ),
        );
      },
    );

    test('knows the OS predicates and the values of one variable exclude each other', () {
      const Condition mac = ConditionVariable('is_mac');
      const Condition ios = ConditionVariable('is_ios');
      const Condition slim = ConditionVariable('slimpeller');
      const Condition wasm = ConditionComparison('target_os', true, 'wasm');
      const Condition fuchsia = ConditionComparison('target_os', true, 'fuchsia');
      // The path of `else if (is_mac)` after `if (is_ios)`.
      expect(ios.negated.and(mac), mac);
      expect(mac.and(ios), Condition.never);
      expect(mac.and(mac), mac);
      expect(mac.and(mac.negated), Condition.never);
      expect(mac.or(mac.negated), Condition.always);
      expect(mac.negated.or(ios.negated), Condition.always);
      expect(mac.negated.or(ios), mac.negated);
      expect(wasm.and(fuchsia), Condition.never);
      // An OS name or a platform name compared asserts the OS predicate it
      // names (and the platform name its CPU): `is_linux` beside
      // `target_os == "wasm"` or `full_target_platform_name == "wasm-wasm"`
      // never holds, and `wasm-wasm` beside `target_cpu == "x64"` neither.
      const Condition linux = ConditionVariable('is_linux');
      const Condition wasmWasm = ConditionComparison(
        'full_target_platform_name',
        true,
        'wasm-wasm',
      );
      const Condition linuxX64 = ConditionComparison(
        'full_target_platform_name',
        true,
        'linux-x64',
      );
      const Condition x64 = ConditionComparison('target_cpu', true, 'x64');
      expect(linux.and(wasm), Condition.never);
      expect(linux.and(wasmWasm), Condition.never);
      expect(wasmWasm.and(x64), Condition.never);
      expect(linux.and(linuxX64), const ConditionAnd(<Condition>[linux, linuxX64]));
      expect(linuxX64.and(x64), const ConditionAnd(<Condition>[linuxX64, x64]));
      expect(targetPlatformParts('darwin-arm64'), (osPredicate: 'is_mac', cpu: 'arm64'));
      expect(targetPlatformParts('windows-x64'), (osPredicate: 'is_win', cpu: 'x64'));
      expect(targetPlatformParts('nonsense'), isNull);
      expect(wasm.and(fuchsia.negated), wasm);
      expect(wasm.negated.or(fuchsia.negated), Condition.always);
      // A denial beside a disjunction of other members of its family is
      // said already (`(is_win || is_linux) && !is_mac`); beside one that
      // has a term from elsewhere it is not, and beside one that names the
      // denied member that member goes.
      const Condition win = ConditionVariable('is_win');
      expect(win.or(linux).and(mac.negated), const ConditionOr(<Condition>[win, linux]));
      expect(mac.negated.and(win.or(linux)), const ConditionOr(<Condition>[win, linux]));
      expect(
        slim.and(win.or(linuxX64)).and(mac.negated),
        const ConditionAnd(<Condition>[
          slim,
          ConditionOr(<Condition>[win, linuxX64]),
        ]),
      );
      expect(
        win.or(slim).and(mac.negated),
        const ConditionAnd(<Condition>[
          ConditionOr(<Condition>[win, slim]),
          ConditionNot(mac),
        ]),
      );
      expect(win.or(mac).and(mac.negated), win);
      // Unrelated predicates are left alone, in order; so is anything that
      // would take more than one look (no resolution). A disjunction beside
      // the negation of one of its terms is absorbed, though: `!(slim &&
      // mac) && slim` is `!mac && slim` -- the shape of a scalar's earlier
      // case once a later write under a second condition overrides it.
      expect(slim.and(mac), const ConditionAnd(<Condition>[slim, mac]));
      expect(
        mac.or(ios).negated,
        const ConditionAnd(<Condition>[ConditionNot(mac), ConditionNot(ios)]),
      );
      expect(
        slim.and(mac).negated.and(slim),
        const ConditionAnd(<Condition>[ConditionNot(mac), slim]),
      );
    });

    test('reads a scalar reassigned under conditions by its cases', () async {
      final GnFileEvaluation evaluation = await evaluate('''
include_gl = !is_fuchsia && !is_win
if (slimpeller) {
  include_gl = false
}
if (is_win) {
  flavor = "win"
} else if (is_mac) {
  flavor = "mac"
} else {
  flavor = "posix"
}
if (is_mac) {
  verbose = true
} else {
  verbose = false
}
source_set("x") {
  sources = [ "x.cc" ]
  if (include_gl) {
    sources += [ "gl.cc" ]
  }
  if (verbose) {
    sources += [ "verbose.cc" ]
  }
  output_name = flavor
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      final GnTarget target = evaluation.targets.single;
      final List<GnAssignment> sources = target.variables['sources']!.assignments;
      expect(
        sources[1].condition,
        const ConditionAnd(<Condition>[
          ConditionNot(ConditionVariable('is_fuchsia')),
          ConditionNot(ConditionVariable('is_win')),
          ConditionNot(ConditionVariable('slimpeller')),
        ]),
      );
      expect(sources[2].condition, const ConditionVariable('is_mac'));
      final List<GnScalarCase> flavors = target.variables['output_name']!.cases(target.location);
      expect(flavors.map((GnScalarCase c) => '$c'), <String>[
        '[is_win] "win"',
        '[is_mac] "mac"',
        '[!is_win && !is_mac] "posix"',
      ]);
    });

    test('simplifies the cases of a scalar overridden under a second condition', () async {
      // build/archives' prefix: a value per runtime mode, then `-ddm` added
      // under dart_dynamic_modules. Each earlier case stands where the
      // later write does not happen, `a && !(b && a)`, which is `a && !b`.
      final GnFileEvaluation evaluation = await evaluate(r'''
source_set("x") {
  if (flutter_runtime_mode != "debug") {
    prefix = "linux-x64-$flutter_runtime_mode"
  } else {
    prefix = "linux-x64"
  }
  if (dart_dynamic_modules) {
    prefix = "$prefix-ddm"
  }
  output_name = prefix
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      final GnTarget target = evaluation.targets.single;
      expect(
        target.variables['output_name']!
            .cases(target.location)
            .map((GnScalarCase c) => '${c.condition}'),
        <String>[
          'flutter_runtime_mode != "debug" && !dart_dynamic_modules',
          'flutter_runtime_mode == "debug" && !dart_dynamic_modules',
          'dart_dynamic_modules && flutter_runtime_mode != "debug"',
          'dart_dynamic_modules && flutter_runtime_mode == "debug"',
        ],
      );
      expect(
        Condition.conjunction(const <Condition>[
          ConditionVariable('a'),
          ConditionVariable('b'),
          ConditionOr(<Condition>[
            ConditionNot(ConditionVariable('a')),
            ConditionNot(ConditionVariable('b')),
          ]),
        ]),
        Condition.never,
      );
      expect(
        Condition.conjunction(const <Condition>[
          ConditionVariable('a'),
          ConditionOr(<Condition>[ConditionVariable('a'), ConditionVariable('b')]),
        ]),
        const ConditionVariable('a'),
      );
    });

    test('takes is_clang as given under any assumptions', () async {
      final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  sources = [ "x.cc" ]
  if (is_clang) {
    cflags = [ "-Wno-shadow" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        evaluation.targets.single.variables['cflags']!.assignments.single.condition,
        Condition.always,
      );
    });

    test('leaves skipped targets alone', () async {
      final GnFileEvaluation evaluation = await evaluate(
        '''
mystery_template("snapshot") {
  dart_main = "//flutter/x/main.dart"
  deps = [ exec_script("nope.py") ]
}
source_set("x") {
  sources = [ "x.cc" ]
}
''',
        skip: <String>{'snapshot'},
      );
      expect(evaluation.skipped, <String>['snapshot']);
      expect(evaluation.targets.map((GnTarget t) => t.name), <String>['x']);
    });

    test('answers defined() from the scope', () async {
      final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  sources = [ "x.cc" ]
  if (!defined(defines)) {
    defines = []
  }
  defines += [ "X=1" ]
  if (defined(enable_unittests) && !defined(never_declared)) {
    defines += [ "Y=1" ]
  }
}
''');
      expect(evaluation.targets.single.variables['defines']!.unconditionalItems, <GnValue>[
        const GnStringValue('X=1'),
        const GnStringValue('Y=1'),
      ]);
    });

    test('records imports and comments', () async {
      final GnFileEvaluation evaluation = await evaluate('''
import("//flutter/common/config.gni")

# Says what x is for.
source_set("x") {
  # Why these sources.
  sources = [
    "a.cc",
    # Why b.
    "b.cc",
  ]
}
''');
      expect(evaluation.imports, <String>['//flutter/common/config.gni']);
      final GnTarget target = evaluation.targets.single;
      expect(target.comments, <String>['# Says what x is for.']);
      final GnAssignment sources = target.variables['sources']!.assignments.single;
      expect(sources.comments, <String>['# Why these sources.']);
      expect(sources.commentsOf(0).isEmpty, isTrue);
      expect(sources.commentsOf(1).before, <String>['# Why b.']);
    });

    test('foreach runs its body per element, in the enclosing scope', () async {
      // GN's foreach opens no scope: the body writes the enclosing
      // variables, the loop variable shadows a variable of the same name
      // only for the loop, and an element a condition adds to the list runs
      // the body under that condition (never under this host: not at all).
      final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  f = "kept"
  names = [ "a", "b" ]
  if (is_mac) {
    names += [ "mac" ]
  }
  if (flutter_runtime_mode == "release") {
    names += [ "release" ]
  }
  sources = []
  foreach(f, names) {
    sources += [ f + ".cc" ]
  }
  output_name = f
}
''');
      final GnTarget target = evaluation.targets.single;
      expect(
        target.variables['sources']!.liveItems.map((GnListItem i) => '[${i.condition}] ${i.value}'),
        <String>[
          '[true] "a.cc"',
          '[true] "b.cc"',
          '[flutter_runtime_mode == "release"] "release.cc"',
        ],
      );
      expect(target.variables['output_name']!.unconditionalItems, <GnValue>[
        const GnStringValue('kept'),
      ]);
      // The loop variable is gone afterwards when it was not there before.
      await expectLater(
        evaluate('''
source_set("x") {
  sources = []
  foreach(f, [ "a" ]) {
    sources += [ f + ".cc" ]
  }
  output_name = f
}
'''),
        throwsGnError(line: 6, message: 'unknown variable f'),
      );
      await expectLater(
        evaluate('''
source_set("x") {
  foreach(f, "a") {
    sources = [ f ]
  }
}
'''),
        throwsGnError(line: 2, message: 'foreach() over something other than a list'),
      );
    });

    group('is strict about', () {
      test('exec_script and other calls in expressions', () async {
        // exec_script() as a statement does nothing the converter can use.
        await expectLater(
          evaluate('''
exec_script("check.py", [])
'''),
          throwsGnError(line: 1, message: 'exec_script() is not supported'),
        );
        await expectLater(
          evaluate('''
source_set("x") {
  sources = read_file("list.txt", "list lines")
}
'''),
          throwsGnError(line: 2, message: 'read_file() in an expression is not supported'),
        );
      });

      test('forward_variables_from outside a template', () async {
        await expectLater(
          evaluate('''
source_set("x") {
  forward_variables_from(invoker, [ "sources" ])
}
'''),
          throwsGnError(line: 2, message: 'invoker is not a scope'),
        );
      });

      test('unknown variables, functions and templates', () async {
        await expectLater(
          evaluate('''
source_set("x") {
  sources = extra_sources
}
'''),
          throwsGnError(line: 2, message: 'unknown variable extra_sources'),
        );
        await expectLater(
          evaluate('''
source_set("x") {
  if (use_thing) {
    sources = [ "a.cc" ]
  }
}
'''),
          throwsGnError(line: 2, message: 'unknown variable use_thing in condition'),
        );
        await expectLater(
          evaluate('''
my_template("x") {
  sources = [ "a.cc" ]
}
'''),
          throwsGnError(line: 1, message: 'unknown function or template my_template()'),
        );
      });

      test('string expansions', () async {
        await expectLater(
          evaluate(r'''
source_set("x") {
  sources = [ "$mystery_dir/a.cc" ]
}
'''),
          throwsGnError(line: 2, message: r'string expansion of $mystery_dir is not supported'),
        );
      });

      test('reassignment under a condition', () async {
        await expectLater(
          evaluate('''
source_set("x") {
  sources = [ "a.cc" ]
  if (slimpeller) {
    sources = [ "b.cc" ]
  }
}
'''),
          throwsGnError(line: 4, message: 'conditional reassignment of sources'),
        );
      });

      test('targets nested in conditions the assumptions cannot decide', () async {
        final GnFileEvaluation evaluation = await evaluate('''
if (enable_unittests) {
  source_set("linux_only") {
    sources = [ "a.cc" ]
  }
}
if (slimpeller) {
  source_set("maybe") {
    sources = [ "b.cc" ]
  }
} else {
  source_set("otherwise") {
    sources = [ "c.cc" ]
  }
}
''');
        expect(evaluation.targets[0].condition, Condition.always);
        expect(evaluation.targets[1].condition, const ConditionVariable('slimpeller'));
        // The target exists in Bazel but is incompatible where GN would not
        // define it.
        final String output = emitBuildFile(evaluation, gnPackage: '//flutter/example');
        expect(
          output,
          contains('''
cc_library(
    name = "maybe",
    srcs = ["b.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    target_compatible_with = select({
        "//engine/src/flutter/common:slimpeller_enabled": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
'''),
        );
        expect(
          output,
          contains('''
    target_compatible_with = select({
        "//engine/src/flutter/common:slimpeller_enabled": ["@platforms//:incompatible"],
        "//conditions:default": [],
    }),
'''),
        );
        // Under --assume=none, enable_unittests is the testing package's
        // setting; a conjunction of mixed settings has no select().
        final String open = await convert('''
if (enable_unittests) {
  source_set("tests_only") {
    sources = [ "a.cc" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
        expect(
          open,
          contains('''
    target_compatible_with = select({
        "//engine/src/flutter/testing:unittests_enabled": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
'''),
        );
        // A conjunction of mixed settings keys a config_setting_group of
        // the file; a denied OS predicate is its complement group, and so
        // is a denied flag that has one (slimpeller). A denied flag without
        // a complement stays an error.
        final String mixed = await convert(
          '''
if (enable_unittests && !is_wasm) {
  source_set("x") {
    sources = [ "a.cc" ]
  }
}
impeller_shaders("entity_shaders") {
  name = "entity"
  if (impeller_enable_opengles && !is_wasm) {
    gles_language_version = 460
  }
  shaders = [ "shaders/solid_fill.vert" ]
}
''',
          templates: <String>{'impeller_shaders'},
          assumptions: Assumptions(const <String, GnValue>{}),
        );
        expect(
          mixed,
          contains('''
load("@bazel_skylib//lib:selects.bzl", "selects")
'''),
        );
        expect(
          mixed,
          contains('''
# `enable_unittests && !is_wasm`, for the select()s of this file.
selects.config_setting_group(
    name = "when_enable_unittests_and_not_is_wasm",
    match_all = [
        "//engine/src/flutter/testing:unittests_enabled",
        "//engine/src/flutter/build/bazel:not_wasm",
    ],
)
'''),
        );
        expect(
          mixed,
          contains('''
    target_compatible_with = select({
        ":when_enable_unittests_and_not_is_wasm": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
'''),
        );
        expect(
          mixed,
          contains('''
    gles_language_version = select({
        ":when_impeller_enable_opengles_and_not_is_wasm": 460,
        "//conditions:default": None,
    }),
'''),
        );
        final String notSlim = await convert('''
if (enable_unittests && !slimpeller) {
  source_set("x") {
    sources = [ "a.cc" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
        expect(
          notSlim,
          contains('''
selects.config_setting_group(
    name = "when_enable_unittests_and_not_slimpeller",
    match_all = [
        "//engine/src/flutter/testing:unittests_enabled",
        "//engine/src/flutter/common:slimpeller_disabled",
    ],
)
'''),
        );
        await expectLater(
          convert('''
if (enable_unittests && !impeller_enable_vulkan) {
  source_set("x") {
    sources = [ "a.cc" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{})),
          throwsGnError(
            line: 2,
            message: 'no config_setting holds exactly when `!impeller_enable_vulkan` does',
          ),
        );
      });

      test("Skia's Ganesh backend is where the build is not a Slimpeller one", () async {
        // tools/gn sets slimpeller for an iOS build (or --slimpeller) and
        // turns skia_enable_ganesh off with it, and gives Android and iOS
        // skia_gl_standard = "gles". The generation scope reads the first
        // as `!slimpeller` (common's slimpeller_enabled holds on iOS and
        // with the flag; its complement serves a conjunction) and the
        // second per target OS. GN's iOS build has SLIMPELLER=1 and
        // SK_ASSUME_GL_ES=1 and no SK_GANESH; until 11-23 Bazel's had it
        // the other way round.
        final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  defines = []
  if (skia_enable_ganesh) {
    defines += [ "SK_GANESH" ]
  }
  if (skia_enable_ganesh && is_linux) {
    defines += [ "GANESH_ON_LINUX" ]
  }
  if (skia_gl_standard == "gles") {
    defines += [ "SK_ASSUME_GL_ES=1" ]
  }
  if (skia_enable_graphite) {
    defines += [ "SK_GRAPHITE" ]
  }
}
''', assumptions: generationAssumptions());
        expect(
          output,
          contains('''
    local_defines = FLUTTER_LOCAL_DEFINES + select({
        "//engine/src/flutter/common:slimpeller_enabled": [],
        "//conditions:default": [
            "SK_GANESH",  # skia_enable_ganesh
        ],
    }) + select({
        ":when_not_slimpeller_and_is_linux": [
            "GANESH_ON_LINUX",  # skia_enable_ganesh && is_linux
        ],
        "//conditions:default": [],
    }) + select({
        "@platforms//os:android": [
            "SK_ASSUME_GL_ES=1",  # skia_gl_standard == "gles"
        ],
        "@platforms//os:ios": [
            "SK_ASSUME_GL_ES=1",  # skia_gl_standard == "gles"
        ],
        "//conditions:default": [],
    }),
'''),
        );
        expect(
          output,
          contains('''
# `!slimpeller && is_linux`, for the select()s of this file.
selects.config_setting_group(
    name = "when_not_slimpeller_and_is_linux",
    match_all = [
        "//engine/src/flutter/common:slimpeller_disabled",
        "@platforms//os:linux",
    ],
)
'''),
        );
        expect(output, isNot(contains('SK_GRAPHITE')));
      });

      test("Skia's directory font manager follows Skia's FreeType, as a setting", () async {
        // skia.gni: skia_enable_fontmgr_custom_directory = skia_use_freetype
        // && !is_canvaskit, and skia_use_freetype = is_android || is_linux ||
        // is_canvaskit; tools/gn passes it false for the web build. So it
        // holds on Linux and on Android, not on the web, and not on a Mac or
        // on iOS, where Skia has CoreText and no FreeType. No scope fixes it:
        // it is the group of build/bazel/web that says exactly that, beside
        // skia_use_freetype's own settings, which are off on the Apple
        // platforms. Until 11-23 it was a formula over the OS that held on a
        // Mac and on iOS too, and Bazel's builds there compiled the font
        // manager that GN's leave out.
        const name = 'skia_enable_fontmgr_custom_directory';
        const web = '//engine/src/flutter/build/bazel/web';
        expect(generationAssumptions()[name], isNull);
        expect(linuxHostAssumptions()[name], isNull);
        expect(perTargetOsArguments.containsKey(name), isFalse);
        expect(knownExternalVariables, contains(name));
        expect(conditionSettings[name], '$web:${name}_on');
        expect(negatedSettings[name], '$web:${name}_off');

        // Read in a disjunction, as Skia's fontmgr_custom reads it, it is
        // one key beside the others.
        final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  defines = []
  if (skia_enable_fontmgr_custom_directory || skia_enable_fontmgr_custom_embedded) {
    defines += [ "CUSTOM" ]
  }
}
''', assumptions: generationAssumptions());
        expect(output, contains('"$web:${name}_on": ['));
        expect(output, contains('"$web:skia_enable_fontmgr_custom_embedded_on": ['));
      });
    });

    group('imports, arguments and templates', () {
      test('evaluates imports the policy names and records the known ones', () {
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/lists.gni': '''
_private = [ "hidden.cc" ]
example_sources = [
  "a.cc",
  "b.cc",
]
example_sources += _private
''',
          'flutter/example/BUILD.gn': '''
import("//known/config.gni")
import("../../lib/lists.gni")

source_set("x") {
  sources = example_sources
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(tree, '//flutter/example/BUILD.gn');
        expect(evaluation.imports, <String>['//known/config.gni', '//lib/lists.gni']);
        expect(strings(evaluation.targets.single, 'sources'), <String>[
          'a.cc',
          'b.cc',
          'hidden.cc',
        ]);
        // The depfile names what was read.
        expect(tree.loadedFiles.map((String f) => tree.gnPath(f)), <String>[
          '//flutter/example/BUILD.gn',
          '//lib/lists.gni',
        ]);
      });

      test('get_path_info() of a list gives the list of absolute paths', () {
        // The client wrapper's core_wrapper_files.gni: file lists made
        // absolute where the .gni lives, read by the BUILD.gn beside it.
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/lib/files.gni': '''
lib_sources = get_path_info([
                              "a.cc",
                              "sub/b.cc",
                            ],
                            "abspath")
lib_headers = get_path_info([ "include/x.h" ], "abspath")
''',
          'flutter/lib/BUILD.gn': '''
import("files.gni")

source_set("x") {
  sources = lib_sources
  public = lib_headers
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(
          tree,
          '//flutter/lib/BUILD.gn',
          importPolicy: const ImportPolicy(evaluatedPrefixes: <String>{'//flutter/lib/'}),
        );
        expect(strings(evaluation.targets.single, 'sources'), <String>[
          '//flutter/lib/a.cc',
          '//flutter/lib/sub/b.cc',
        ]);
        expect(strings(evaluation.targets.single, 'public'), <String>['//flutter/lib/include/x.h']);
        final String output = emitBuildFile(evaluation, gnPackage: '//flutter/lib', tree: tree);
        expect(output, contains('    srcs = [\n        "a.cc",\n        "sub/b.cc",\n    ],\n'));
        expect(output, contains('    hdrs = ["include/x.h"],\n'));
      });

      test('keeps underscore names private and rejects unknown imports', () {
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/lists.gni': '_private = [ "hidden.cc" ]\n',
          'a/BUILD.gn': '''
import("//lib/lists.gni")
source_set("x") {
  sources = _private
}
''',
          'b/BUILD.gn': '''
import("//elsewhere/other.gni")
''',
        });
        expect(
          () => evaluateIn(tree, '//a/BUILD.gn'),
          throwsGnError(line: 3, message: 'unknown variable _private'),
        );
        expect(
          () => evaluateIn(tree, '//b/BUILD.gn'),
          throwsGnError(
            line: 1,
            message: 'import of //elsewhere/other.gni is neither evaluated nor known',
          ),
        );
      });

      test('declare_args() defaults yield to the assumptions', () {
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/args.gni': '''
declare_args() {
  enable_x = true
  x_level = 2
  x_name = "default"
}
''',
          'a/BUILD.gn': '''
import("//lib/args.gni")
source_set("x") {
  sources = [ "a.cc" ]
  defines = [ "NAME=" + x_name ]
  if (enable_x) {
    sources += [ "x.cc" ]
  }
  if (x_level >= 2) {
    defines += [ "LEVEL2" ]
  }
}
''',
        });
        final GnTarget defaults = evaluateIn(tree, '//a/BUILD.gn').targets.single;
        expect(strings(defaults, 'sources'), <String>['a.cc', 'x.cc']);
        expect(strings(defaults, 'defines'), <String>['NAME=default', 'LEVEL2']);

        final GnTarget overridden = evaluateIn(
          tree,
          '//a/BUILD.gn',
          assumptions: Assumptions(const <String, GnValue>{
            'enable_x': GnBoolValue(false),
            'x_level': GnIntValue(1),
            'x_name': GnStringValue('custom'),
          }),
        ).targets.single;
        expect(strings(overridden, 'sources'), <String>['a.cc']);
        expect(strings(overridden, 'defines'), <String>['NAME=custom']);
      });

      test('an argument the Bazel side defines keeps its name', () async {
        // impeller/tools/args.gni's shape: backend arguments with
        // per-platform defaults, and arguments derived from them.
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/args.gni': '''
declare_args() {
  impeller_enable_metal = is_mac || is_ios
  impeller_enable_vulkan = is_linux || is_win || enable_unittests
}
declare_args() {
  impeller_enable_compute = impeller_enable_vulkan || impeller_enable_metal
}
''',
          'flutter/a/BUILD.gn': '''
import("//lib/args.gni")
source_set("x") {
  sources = [ "a.cc" ]
  if (impeller_enable_vulkan) {
    sources += [ "vk.cc" ]
  }
  if (impeller_enable_compute) {
    sources += [ "compute.cc" ]
  }
}
''',
        });
        // Under --assume=none the arguments are their Bazel settings; the
        // derived one is the formula over them.
        final GnTarget open = evaluateIn(
          tree,
          '//flutter/a/BUILD.gn',
          assumptions: Assumptions(const <String, GnValue>{}),
        ).targets.single;
        final List<GnAssignment> sources = open.variables['sources']!.assignments;
        expect(sources[1].condition, const ConditionVariable('impeller_enable_vulkan'));
        expect(
          sources[2].condition,
          const ConditionOr(<Condition>[
            ConditionVariable('impeller_enable_vulkan'),
            ConditionVariable('impeller_enable_metal'),
          ]),
        );
        expect(
          emitBuildFile(
            evaluateIn(
              tree,
              '//flutter/a/BUILD.gn',
              assumptions: Assumptions(const <String, GnValue>{}),
            ),
            gnPackage: '//flutter/a',
          ),
          contains('''
    }) + select({
        "//engine/src/flutter/impeller/tools:vulkan": [
            "compute.cc",  # impeller_enable_compute
        ],
        "//engine/src/flutter/impeller/tools:metal": [
            "compute.cc",  # impeller_enable_compute
        ],
        "//conditions:default": [],
    }),
'''),
        );
        // The host assumptions decide them, as before.
        final GnTarget host = evaluateIn(tree, '//flutter/a/BUILD.gn').targets.single;
        expect(strings(host, 'sources'), <String>['a.cc', 'vk.cc', 'compute.cc']);
      });

      test('a placeholder group yields to the real target of its name', () async {
        // impeller_component's shape: an empty group stands in for a
        // testonly component when unit tests are off; the real target's
        // type is a variable written once in the branch that uses it.
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/component.gni': '''
template("component") {
  if (defined(invoker.testonly) && invoker.testonly && !enable_unittests) {
    group(target_name) {
      not_needed(invoker, "*")
    }
  } else {
    target_type = "source_set"
    if (defined(invoker.target_type)) {
      target_type = invoker.target_type
    }
    target(target_type, target_name) {
      forward_variables_from(invoker, "*")
    }
  }
}
''',
          'flutter/a/BUILD.gn': '''
import("//lib/component.gni")
component("x_unittests") {
  testonly = true
  sources = [ "x_unittests.cc" ]
}
component("x") {
  sources = [ "x.cc" ]
}
''',
          'flutter/b/BUILD.gn': '''
if (slimpeller) {
  source_set("twice") {
    sources = [ "a.cc" ]
  }
}
if (is_debug) {
  source_set("twice") {
    sources = [ "b.cc" ]
  }
}
''',
        });
        final GnFileEvaluation open = evaluateIn(
          tree,
          '//flutter/a/BUILD.gn',
          assumptions: Assumptions(const <String, GnValue>{}),
        );
        // The placeholder group is resolved away in the evaluation: one
        // target per name, the real one under its condition.
        expect(open.targets.map((GnTarget t) => '${t.rule} ${t.name} [${t.condition}]'), <String>[
          'source_set x_unittests [enable_unittests]',
          'source_set x [true]',
        ]);
        final String output = emitBuildFile(open, gnPackage: '//flutter/a');
        expect('cc_library('.allMatches(output).length, 2);
        expect(
          output,
          contains('''
cc_library(
    name = "x_unittests",
    testonly = True,
    srcs = ["x_unittests.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    target_compatible_with = select({
        "//engine/src/flutter/testing:unittests_enabled": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
'''),
        );
        expect(
          () => emitBuildFile(
            evaluateIn(
              tree,
              '//flutter/b/BUILD.gn',
              assumptions: Assumptions(const <String, GnValue>{}),
            ),
            gnPackage: '//flutter/b',
          ),
          throwsGnError(line: 7, message: 'target twice is defined more than once'),
        );
      });

      test('two definitions of a name in branches that cannot both run become one target', () {
        // Skia's optional() shape: the feature's sources and public config
        // when it is enabled, an empty source set otherwise, under an
        // argument the host assumptions leave open (skia_use_fontconfig is
        // the fontconfig flag). One cc_library, each branch's variables
        // under its condition, the public config inherited by dependents
        // under the same condition; what both branches set the same way
        // stays unconditional.
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/optional.gni': '''
declare_args() {
  skia_use_fontconfig = is_linux
}
declare_args() {
  skia_enable_fontmgr_fontconfig = skia_use_fontconfig
}
template("optional") {
  if (invoker.enabled) {
    config(target_name + "_public") {
      defines = invoker.public_defines
    }
    source_set(target_name) {
      visibility = [ ":*" ]
      configs = [ ":lib_config" ]
      forward_variables_from(invoker, "*", [ "configs", "public_defines" ])
      all_dependent_configs = [ ":" + target_name + "_public" ]
    }
  } else {
    source_set(target_name) {
      visibility = [ ":*" ]
      configs = [ ":lib_config" ]
      forward_variables_from(invoker, "*", [ "configs", "public_defines", "public_deps", "deps", "sources", "public" ])
    }
  }
}
''',
          'flutter/a/BUILD.gn': '''
import("//lib/optional.gni")
config("lib_config") {
  defines = [ "LIB" ]
}
optional("fontmgr_fontconfig") {
  enabled = skia_enable_fontmgr_fontconfig
  public_defines = [ "SK_FONTMGR_FONTCONFIG_AVAILABLE" ]
  public = [ "fontmgr_fontconfig.h" ]
  sources = [ "fontmgr_fontconfig.cc" ]
  deps = [ ":typeface" ]
}
source_set("typeface") {
  sources = [ "typeface.cc" ]
}
source_set("skia") {
  sources = [ "skia.cc" ]
  deps = [ ":fontmgr_fontconfig" ]
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(tree, '//flutter/a/BUILD.gn');
        expect(
          evaluation.targets.map((GnTarget t) => '${t.rule} ${t.name} [${t.condition}]'),
          <String>[
            'config lib_config [true]',
            'config fontmgr_fontconfig_public [skia_use_fontconfig]',
            'source_set fontmgr_fontconfig [true]',
            'source_set typeface [true]',
            'source_set skia [true]',
          ],
        );
        final GnTarget merged = evaluation.targets[2];
        expect(strings(merged, 'configs'), <String>[':lib_config']);
        expect(merged.variables['sources']!.unconditionalItems, isNull);
        expect(
          merged.variables['sources']!.assignments.map((GnAssignment a) => a.toString()),
          <String>['[skia_use_fontconfig] += ["fontmgr_fontconfig.cc"]'],
        );
        expect(
          evaluation.inheritedConfigs['skia']!.map(
            (String config, Condition when) => MapEntry<String, String>(config, '$when'),
          ),
          <String, String>{':fontmgr_fontconfig_public': 'skia_use_fontconfig'},
        );
        final String output = emitBuildFile(evaluation, gnPackage: '//flutter/a', tree: tree);
        expect(
          output,
          contains('''
cc_library(
    name = "fontmgr_fontconfig_public",
    defines = ["SK_FONTMGR_FONTCONFIG_AVAILABLE"],
    target_compatible_with = select({
        "//engine/src/flutter/txt:fontconfig": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

cc_library(
    name = "fontmgr_fontconfig",
    srcs = select({
        "//engine/src/flutter/txt:fontconfig": [
            "fontmgr_fontconfig.cc",  # skia_use_fontconfig
        ],
        "//conditions:default": [],
    }),
    hdrs = select({
        "//engine/src/flutter/txt:fontconfig": [
            "fontmgr_fontconfig.h",  # skia_use_fontconfig
        ],
        "//conditions:default": [],
    }),
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES + ["LIB"],
    deps = ["//engine/src:include_root"] + select({
        "//engine/src/flutter/txt:fontconfig": [
            ":fontmgr_fontconfig_public",  # skia_use_fontconfig
            ":typeface",  # skia_use_fontconfig
        ],
        "//conditions:default": [],
    }),
    alwayslink = True,
)
'''),
        );
        expect(
          output,
          contains('''
cc_library(
    name = "skia",
    srcs = ["skia.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        ":fontmgr_fontconfig",
        "//engine/src:include_root",
    ] + select({
        "//engine/src/flutter/txt:fontconfig": [":fontmgr_fontconfig_public"],
        "//conditions:default": [],
    }),
    alwayslink = True,
)
'''),
        );
        // Decided either way, the file is the one branch, as before.
        final GnFileEvaluation off = evaluateIn(
          tree,
          '//flutter/a/BUILD.gn',
          assumptions: linuxHostAssumptions().withValues(const <String, GnValue>{
            'skia_use_fontconfig': GnBoolValue(false),
          }),
        );
        expect(off.targets.map((GnTarget t) => t.name), <String>[
          'lib_config',
          'fontmgr_fontconfig',
          'typeface',
          'skia',
        ]);
        expect(off.targets[1].variables.containsKey('sources'), isFalse);
        expect(off.inheritedConfigs['skia'], isEmpty);
      });

      test('an item both definitions of a name append is in the list under either', () {
        // skcms's arch() under the generation scope: a source set in both
        // branches of an `if` on a conjunction (`current_cpu == "x64" &&
        // target_os != "android"`, the latter decided). The target exists
        // under either branch, so unconditionally; a dependency both
        // branches add (skia_source_set's raw_ptr) is unconditional too,
        // not listed once under each branch -- the denied branch has no
        // config_setting of its own.
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/a/BUILD.gn': '''
template("arch") {
  if (invoker.enabled) {
    source_set(target_name) {
      forward_variables_from(invoker, "*")
      deps += [ ":common" ]
    }
  } else {
    source_set(target_name) {
      forward_variables_from(invoker, "*", [ "sources", "cflags", "deps" ])
      deps = [ ":common" ]
    }
  }
}
arch("hsw") {
  enabled = current_cpu == "x64" && target_os != "android"
  sources = [ "hsw.cc" ]
  cflags = [ "-mavx2" ]
  deps = [ ":extra" ]
}
source_set("common") {
  sources = [ "common.cc" ]
}
source_set("extra") {
  sources = [ "extra.cc" ]
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(
          tree,
          '//flutter/a/BUILD.gn',
          assumptions: generationAssumptions(),
        );
        final GnTarget merged = evaluation.targets.first;
        expect(merged.name, 'hsw');
        expect(merged.condition, Condition.always);
        expect(
          merged.variables['deps']!.assignments.map((GnAssignment a) => a.toString()),
          <String>[
            '[current_cpu == "x64" && target_os != "android"] += [":extra"]',
            '[true] += [":common"]',
          ],
        );
        final String output = emitBuildFile(evaluation, gnPackage: '//flutter/a', tree: tree);
        expect(
          output,
          contains('''
cc_library(
    name = "hsw",
    srcs = select({
        ":when_current_cpu_x64_and_target_os_not_android": [
            "hsw.cc",  # current_cpu == "x64" && target_os != "android"
        ],
        "//conditions:default": [],
    }),
    copts = CHROMIUM_CODE_COPTS + select({
        ":when_current_cpu_x64_and_target_os_not_android": [
            "-mavx2",  # current_cpu == "x64" && target_os != "android"
        ],
        "//conditions:default": [],
    }),
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        ":common",
        "//engine/src:include_root",
    ] + select({
        ":when_current_cpu_x64_and_target_os_not_android": [
            ":extra",  # current_cpu == "x64" && target_os != "android"
        ],
        "//conditions:default": [],
    }),
    alwayslink = True,
)
'''),
        );
      });

      test('runs templates as closures with invoker and target_name', () {
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/templates.gni': '''
_extra_deps = [ "//lib:extra" ]

template("my_lib") {
  source_set(target_name) {
    forward_variables_from(invoker, "*", [ "deps" ])
    deps = _extra_deps
    if (defined(invoker.deps)) {
      deps += invoker.deps
    }
    if (defined(invoker.flavour)) {
      defines = [ "FLAVOUR_" + invoker.flavour ]
    }
  }
  _invocation = target_name
  group(target_name + "_group") {
    deps = [ ":" + _invocation, ":" + target_name ]
  }
}

template("my_other_lib") {
  static_library(target_name) {
    forward_variables_from(invoker, [ "sources", "missing" ])
  }
}
''',
          'a/BUILD.gn': '''
import("//lib/templates.gni")

# About x.
my_lib("x") {
  sources = [ "a.cc" ]
  deps = [ "//lib:dep" ]
  flavour = "vanilla"
}

my_other_lib("y") {
  sources = [ "b.cc" ]
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(tree, '//a/BUILD.gn');
        expect(evaluation.targets.map((GnTarget t) => t.name), <String>['x', 'x_group', 'y']);
        final GnTarget x = evaluation.targets[0];
        expect(x.rule, 'source_set');
        expect(x.comments, <String>['# About x.']);
        expect(strings(x, 'sources'), <String>['a.cc']);
        expect(strings(x, 'deps'), <String>['//lib:extra', '//lib:dep']);
        expect(strings(x, 'defines'), <String>['FLAVOUR_vanilla']);
        // Forwarded variables are marked, so that bookkeeping like `flavour`
        // can be told from what the template wrote.
        expect(x.variables['flavour']!.forwarded, isTrue);
        expect(x.variables['deps']!.forwarded, isFalse);
        final GnTarget group = evaluation.targets[1];
        expect(group.rule, 'group');
        expect(group.comments, isEmpty);
        // target_name reflects the innermost scope (GN's reference): inside
        // the group's block it is the group's own name, and the template's
        // invocation name is what it saved outside.
        expect(strings(group, 'deps'), <String>[':x', ':x_group']);
        final GnTarget y = evaluation.targets[2];
        expect(y.rule, 'static_library');
        expect(strings(y, 'sources'), <String>['b.cc']);
        expect(y.variables.containsKey('missing'), isFalse);
      });

      test('reads an invoker member through the scopes that enclose the invocation', () {
        // GN looks `invoker.x` up in the invocation's block and then in the
        // scopes around the invocation (Scope::GetValue; the invoker keeps
        // its containing scope): impeller's shaders_vk.gni reads
        // impeller_shaders' own `metal_version` that way. With names,
        // forward_variables_from() reads the same way; with "*" it takes the
        // block's own variables alone.
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/templates.gni': '''
template("inner") {
  source_set(target_name) {
    forward_variables_from(invoker, [ "sources", "testonly" ])
    defines = []
    if (defined(invoker.flavour)) {
      defines += [ "FLAVOUR_" + invoker.flavour ]
    }
    if (defined(invoker.absent)) {
      defines += [ "ABSENT" ]
    }
    forward_variables_from(invoker, "*", [ "sources", "testonly" ])
  }
}

template("outer") {
  flavour = "vanilla"
  testonly = true
  inner(target_name) {
    sources = invoker.sources
  }
}
''',
          'a/BUILD.gn': '''
import("//lib/templates.gni")

outer("x") {
  sources = [ "a.cc" ]
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(tree, '//a/BUILD.gn');
        final GnTarget x = evaluation.targets.single;
        expect(strings(x, 'sources'), <String>['a.cc']);
        expect(strings(x, 'defines'), <String>['FLAVOUR_vanilla']);
        expect(x.variables.containsKey('testonly'), isTrue);
        expect(x.variables.containsKey('flavour'), isFalse);
      });

      test('defines target_name in the invocation block, as GN does', () {
        // impeller/display_list's local templates read invoker.target_name
        // (GN's FillTargetBlockScope sets it in the block's scope); the
        // forwarded "*" leaves it out, the body having its own.
        final GnSourceTree tree = sourceTree(<String, String>{
          'a/BUILD.gn': '''
template("suite") {
  target_name = invoker.target_name
  source_set(target_name) {
    forward_variables_from(invoker, "*")
    sources += [ "common.cc" ]
  }
}

suite("x") {
  sources = [ "x.cc" ]
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(tree, '//a/BUILD.gn');
        final GnTarget x = evaluation.targets.single;
        expect(x.name, 'x');
        expect(strings(x, 'sources'), <String>['x.cc', 'common.cc']);
        expect(x.variables.containsKey('target_name'), isFalse);
      });

      test('a template invokes another, forwarding into its own scope', () {
        // publish.gni's shape: publish_client_wrapper_extension invokes
        // publish_client_wrapper_core, which invokes publish_client_wrapper;
        // each forwards an optional invoker variable into template scope,
        // tests it with defined() and derives the copies' destination from
        // it, and the inner template names a file of its own directory.
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/publish.gni': r'''
_readme = get_path_info("README", "abspath")

template("publish") {
  forward_variables_from(invoker, [ "suffix" ])
  if (defined(suffix)) {
    dir = "$root_out_dir/wrapper_$suffix"
  } else {
    dir = "$root_out_dir/wrapper"
  }
  group(target_name) {
    forward_variables_from(invoker, [ "public_deps" ])
    deps = [ ":${target_name}_sources" ]
  }
  copy("${target_name}_sources") {
    sources = invoker.sources + [ _readme ]
    outputs = [ "$dir/{{source_file_part}}" ]
  }
}

template("publish_extension") {
  publish("${target_name}_core") {
    forward_variables_from(invoker, [ "suffix" ])
    sources = [ "//lib/core.cc" ]
  }
  publish(target_name) {
    forward_variables_from(invoker, [ "sources", "suffix" ])
    public_deps = [ ":${target_name}_core" ]
  }
}
''',
          'a/BUILD.gn': '''
import("//lib/publish.gni")

publish_extension("wrapper_a") {
  sources = [ "a.cc" ]
  suffix = "a"
}

publish("plain") {
  sources = [ "p.cc" ]
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(tree, '//a/BUILD.gn');
        expect(evaluation.targets.map((GnTarget t) => t.name), <String>[
          'wrapper_a_core',
          'wrapper_a_core_sources',
          'wrapper_a',
          'wrapper_a_sources',
          'plain',
          'plain_sources',
        ]);
        final GnTarget core = evaluation.targets[1];
        expect(core.rule, 'copy');
        expect(strings(core, 'sources'), <String>['//lib/core.cc', '//lib/README']);
        expect(strings(core, 'outputs'), <String>['$buildDirRoot/wrapper_a/{{source_file_part}}']);
        final GnTarget wrapper = evaluation.targets[2];
        expect(wrapper.rule, 'group');
        expect(strings(wrapper, 'public_deps'), <String>[':wrapper_a_core']);
        expect(strings(wrapper, 'deps'), <String>[':wrapper_a_sources']);
        expect(strings(evaluation.targets[3], 'sources'), <String>['a.cc', '//lib/README']);
        // Without a suffix, defined() is false and the plain destination is
        // used; the template-scope variable of one invocation does not leak
        // into the next.
        final GnTarget plain = evaluation.targets[5];
        expect(strings(plain, 'outputs'), <String>['$buildDirRoot/wrapper/{{source_file_part}}']);
        expect(evaluation.targets[4].variables.containsKey('public_deps'), isFalse);
      });

      test("+= on an enclosing scope's variable modifies a copy, as GN does", () {
        // The embedder's embedder_source_set forwards public_configs into
        // template scope and the target block appends to it
        // (Scope::GetValueForcedToCurrentScope); the template-scope value
        // stays as it was for a second target.
        final GnSourceTree tree = sourceTree(<String, String>{
          'a/BUILD.gn': '''
config("a_config") {
  defines = [ "A" ]
}

config("b_config") {
  defines = [ "B" ]
}

template("twice") {
  forward_variables_from(invoker, "*")
  source_set(target_name) {
    sources = [ "x.cc" ]
    public_configs += [ ":a_config" ]
  }
  source_set(target_name + "_plain") {
    sources = [ "y.cc" ]
  }
}

twice("x") {
  public_configs = [ ":b_config" ]
}
''',
        });
        final GnFileEvaluation evaluation = evaluateIn(tree, '//a/BUILD.gn');
        final GnTarget x = evaluation.targets.singleWhere((GnTarget t) => t.name == 'x');
        expect(strings(x, 'public_configs'), <String>[':b_config', ':a_config']);
        final GnTarget plain = evaluation.targets.singleWhere((GnTarget t) => t.name == 'x_plain');
        expect(plain.variables.containsKey('public_configs'), isFalse);
      });

      test('is strict about templates too', () {
        final GnSourceTree tree = sourceTree(<String, String>{
          'lib/templates.gni': '''
template("clobbering") {
  source_set(target_name) {
    sources = [ "own.cc" ]
    forward_variables_from(invoker, [ "sources" ])
  }
}
''',
          'a/BUILD.gn': '''
import("//lib/templates.gni")
clobbering("x") {
  sources = [ "a.cc" ]
}
''',
          'lib/targets.gni': '''
source_set("in_gni") {
  sources = [ "a.cc" ]
}
''',
          'b/BUILD.gn': 'import("//lib/targets.gni")\n',
        });
        expect(
          () => evaluateIn(tree, '//a/BUILD.gn'),
          throwsGnError(line: 4, message: 'forward_variables_from() would clobber sources'),
        );
        expect(
          () => evaluateIn(tree, '//b/BUILD.gn'),
          throwsGnError(line: 1, message: 'target defined in an imported file'),
        );
      });

      test('short-circuits && and || and compares integers', () async {
        final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  sources = [ "a.cc" ]
  if (is_android && defined(ndk_api) && ndk_api >= 30) {
    sources += [ "android.cc" ]
  }
  if (is_linux || never_declared) {
    sources += [ "linux.cc" ]
  }
}
''');
        expect(strings(evaluation.targets.single, 'sources'), <String>['a.cc', 'linux.cc']);
      });

      test('reads a variable with conditional appends as conditional items', () async {
        final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  _sources = [ "a.cc" ]
  if (is_win) {
    _sources += [ "win.cc" ]
  }
  if (slimpeller) {
    _sources += [ "slim.cc" ]
  }
  sources = _sources
}
''');
        final List<GnAssignment> sources =
            evaluation.targets.single.variables['sources']!.assignments;
        expect(sources, hasLength(2));
        expect(sources[0].op, '=');
        expect(sources[0].condition, Condition.always);
        expect(sources[0].items, <GnValue>[const GnStringValue('a.cc')]);
        expect(sources[1].op, '+=');
        expect(sources[1].condition, const ConditionVariable('slimpeller'));
        expect(sources[1].items, <GnValue>[const GnStringValue('slim.cc')]);
      });

      test('converts action() with rebased paths and generated outputs', () async {
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/example/gen.py': '',
          'flutter/example/CHANGES': '',
          'flutter/example/grammars/core.json': '',
          'flutter/example/BUILD.gn': r'''
action("tables") {
  script = "gen.py"
  grammar_dir = "grammars"
  out_file = "${target_gen_dir}/tables.inc"
  sources = [ "$grammar_dir/core.json" ]
  outputs = [ out_file ]
  args = [
    "--grammar=" + rebase_path("$grammar_dir/core.json", root_build_dir),
    "--grammar-dir",
    rebase_path(grammar_dir, root_build_dir),
    rebase_path("CHANGES", root_build_dir),
    "--out",
    rebase_path(out_file, root_build_dir),
  ]
}

config("gen_dirs") {
  include_dirs = [ get_label_info(":tables", "target_gen_dir") + "/include" ]
}

source_set("lib") {
  sources = [ "lib.cc" ]
  deps = [ ":tables" ]
  configs += [ ":gen_dirs" ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          tree: tree,
        );
        expect(
          output,
          contains(r'''
gn_action(
    name = "tables",
    srcs = ["grammars/core.json"],
    args = [
        "--grammar=$(execpath :grammars/core.json)",
        "--grammar-dir",
        "$(src engine/src/flutter/example/grammars)",
        "$(execpath :CHANGES)",
        "--out",
        "$(gen engine/src/flutter/example/tables.inc)",
    ],
    inputs = ["CHANGES"],
    outputs = ["tables.inc"],
    script = "gen.py",
)
'''),
        );
        // The action's outputs are sources of its dependent; the generated
        // include directory is the package's (Bazel's `includes` spans the
        // output tree).
        expect(output, contains('srcs = [\n        "lib.cc",\n        ":tables",\n    ],'));
        expect(output, contains('includes = ["include"]'));
        expect(output, contains('load("//build_defs/gn:gn_action.bzl", "gn_action")'));
      });

      test("what a script reads outside its inputs: a value in the action's environment, "
          'a program among its tools', () async {
        // copy_info_plist.py asks git for the engine's revision and runs
        // the checkout's clang++ for its version line, finding both through
        // its own real path. The action gives it both: the revision as a
        // value of its environment (which is then in the action's key), the
        // compiler as one of its tools, named in the environment by its
        // path. The compiler is the host's, whichever checkout it is from.
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/build/copy_info_plist.py': '',
          'flutter/example/Info.plist': '',
          'flutter/example/BUILD.gn': r'''
action("info_plist") {
  script = "//flutter/build/copy_info_plist.py"
  sources = [ "Info.plist" ]
  outputs = [ "$target_gen_dir/Info.plist" ]
  args = [
    "--source",
    rebase_path(sources[0], root_build_dir),
    "--destination",
    rebase_path(outputs[0], root_build_dir),
  ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          // The script is another package's file.
          layout: const OutputLayout.main(
            packages: <String>{'engine/src/flutter/build', 'engine/src/flutter/example'},
          ),
          tree: tree,
        );
        expect(output, contains('    script = "//engine/src/flutter/build:copy_info_plist.py",\n'));
        expect(output, contains('load("@host_platform//:host.bzl", "HOST_CLANG")\n'));
        expect(
          output,
          contains(r'''
    env = {
        "FLUTTER_CLANG": "$(execpath " + HOST_CLANG + "//:bin/clang++)",
        "FLUTTER_ENGINE_VERSION": ENGINE_VERSION,
    },
'''),
        );
        // The link and the binary it stands for.
        expect(
          output,
          contains('''
    tools = [
        HOST_CLANG + "//:bin/clang++",
        HOST_CLANG + "//:bin/llvm",
    ],
'''),
        );
      });

      test("names a test after its output_name, with GN's name as an alias", () async {
        // The Android suites run_tests.py pushes by file name
        // (impeller_toolkit_android_unittests for toolkit/android's
        // `unittests`), as a binary with an output_name is named.
        final String output = await convert('''
source_set("unittests_lib") {
  testonly = true
  sources = [ "x_unittests.cc" ]
}
executable("unittests") {
  testonly = true
  output_name = "impeller_toolkit_android_unittests"
  deps = [ ":unittests_lib" ]
}
''');
        expect(output, contains('cc_test(\n    name = "impeller_toolkit_android_unittests",'));
        expect(
          output,
          contains(
            'alias(\n    name = "unittests",\n    actual = ":impeller_toolkit_android_unittests",',
          ),
        );
      });

      test('converts action() outputs and inputs in the build directory', () async {
        // The Android embedding's Java actions: outputs at the build root
        // named by the runtime mode, an input another action puts there, a
        // bare enumerated variable as an argument, a program run by its
        // absolute path (the JDK's), and a target's outputs among the
        // sources and arguments.
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/example/gen.py': '',
          'flutter/example/pack.py': '',
          'flutter/example/a.java': '',
          'flutter/example/BUILD.gn': r'''
action("config") {
  script = "gen.py"
  outputs = [ "$target_gen_dir/Config.java" ]
  args = [ "--mode", flutter_runtime_mode ]
}

action("jar") {
  script = "pack.py"
  sources = [ "a.java" ]
  sources += get_target_outputs(":config")
  jar_path = "$root_out_dir/embedding_$flutter_runtime_mode.jar"
  outputs = [ jar_path, "$target_gen_dir/jar.d" ]
  _jarbin = rebase_path("//flutter/third_party/java/openjdk/bin/jar")
  args = [
    "--jar-bin=$_jarbin",
    "--jar-path=" + rebase_path(jar_path, root_build_dir),
    "--depfile=" + rebase_path("$target_gen_dir/jar.d", root_build_dir),
  ] + rebase_path(sources, root_build_dir)
  deps = [ ":config" ]
}

action("bundle") {
  script = "pack.py"
  inputs = [ "$root_build_dir/embedding_$flutter_runtime_mode.jar", "$root_build_dir/libflutter.so" ]
  outputs = [ "$root_build_dir/flutter.jar" ]
  args = [
    "--output",
    rebase_path("$root_build_dir/flutter.jar", root_build_dir),
    "--native",
    rebase_path("$root_build_dir/libflutter.so", root_build_dir),
  ]
  deps = [ ":jar" ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          tree: tree,
        );
        // The bare variable: one argument per mode, under the mode.
        expect(
          output,
          contains(r'''
    args = ["--mode"] + select({
        "//engine/src/flutter/common:runtime_mode_debug": ["debug"],
        "//conditions:default": [],
    }) + select({
        "//engine/src/flutter/common:runtime_mode_profile": ["profile"],
'''),
        );
        // The jar: a tool with its runtime, a build output per mode named
        // by its path under the build directory, the depfile a plain
        // output, and the generated source as its target's file.
        expect(output, contains(r'"--jar-bin=$(execpath @openjdk//:bin/jar)"'));
        expect(
          output,
          contains(r'''
    tools = [
        "@openjdk//:bin/jar",
        "@openjdk//:runtime",
    ],
'''),
        );
        expect(
          output,
          contains(r'''
    build_outputs = select({
        "//engine/src/flutter/common:runtime_mode_debug": ["embedding_debug.jar"],
        "//conditions:default": [],
    }) + select({
'''),
        );
        expect(
          output,
          contains(
            r'"//engine/src/flutter/common:runtime_mode_debug": ["--jar-path=$(built embedding_debug.jar)"]',
          ),
        );
        expect(output, contains(r'"--depfile=$(gen engine/src/flutter/example/jar.d)"'));
        expect(output, contains('outputs = ["jar.d"]'));
        expect(output, contains(r'"$(execpath :config)"'));
        expect(output, contains('srcs = [\n        "a.java",\n        ":config",\n    ],'));
        // The bundle: its inputs of the build directory are build_inputs,
        // its own output a build output, both named by their paths there.
        expect(
          output,
          contains(r'''
    build_inputs = select({
        "//engine/src/flutter/common:runtime_mode_debug": ["embedding_debug.jar"],
        "//conditions:default": [],
    }) + select({
'''),
        );
        expect(
          output,
          contains('    }) + ["libflutter.so"],\n    build_outputs = ["flutter.jar"],'),
        );
        expect(output, contains(r'"$(built flutter.jar)"'));
        expect(output, contains(r'"$(built libflutter.so)"'));
      });

      test('keeps rebase_path() and exec_script() opaque until they are used', () async {
        final GnFileEvaluation evaluation = await evaluate('''
_unused = rebase_path("//somewhere", "//elsewhere")
_also_unused = exec_script("list.py", [], "list lines")
source_set("x") {
  sources = [ "a.cc" ]
}
''');
        expect(strings(evaluation.targets.single, 'sources'), <String>['a.cc']);
        await expectLater(
          convert('''
source_set("x") {
  sources = [ "a.cc" ]
  include_dirs = [ rebase_path("//somewhere", "//elsewhere") ]
}
'''),
          throwsGnError(
            line: 3,
            message: 'expected a string, got <rebase_path("//somewhere", "//elsewhere")>',
          ),
        );
        // A path rebased to the build directory is for an action's args.
        await expectLater(
          convert('''
source_set("x") {
  sources = [ "a.cc" ]
  include_dirs = [ rebase_path("//somewhere", root_build_dir) ]
}
'''),
          throwsGnError(line: 3, message: 'only usable in the args of an action()'),
        );
      });

      test(
        'evaluates string_replace(), cased assumptions and paths relative to the build directory',
        () async {
          // The Android embedding's jar names: the ABI (config.gni's table
          // by current_cpu, a cased assumption) with its dashes replaced,
          // joined to the runtime mode (a bare reference), as a path under
          // the build directory (the three-argument rebase_path).
          final GnFileEvaluation evaluation = await evaluate(r'''
action("jar") {
  script = "pack.py"
  artifact_id = string_replace(android_app_abi, "-", "_") + "_" + flutter_runtime_mode
  jar_filename = "$artifact_id.jar"
  outputs = [ "$root_build_dir/$jar_filename" ]
  args = [
    "--output",
    rebase_path("flutter.jar", root_build_dir, root_build_dir),
    "--native",
    rebase_path(jar_filename, root_build_dir, root_build_dir),
    "--abi",
    android_app_abi,
  ]
}
''');
          final GnTarget jar = evaluation.targets.single;
          final List<GnScalarCase> id = jar.variables['artifact_id']!.cases(jar.location);
          expect(id.map((GnScalarCase c) => c.condition.toString()), <String>[
            'current_cpu == "x86"',
            'current_cpu == "arm"',
            'current_cpu == "x64"',
            'current_cpu == "arm64"',
            'current_cpu == "riscv64"',
          ]);
          expect(id[1].value.toString(), r'"armeabi_v7a_$flutter_runtime_mode"');
          final List<GnValue> args = jar.variables['args']!.liveItems
              .map((GnListItem i) => i.value)
              .toList();
          expect(args[1], const GnStringValue('\u0001//@out/flutter.jar\u0001'));
          final List<GnListItem> natives = jar.variables['args']!.liveItems
              .where((GnListItem i) => i.value.toString().contains('v8a_'))
              .toList();
          expect(
            natives.single.value.toString(),
            '"\u0001//@out/arm64_v8a_\$flutter_runtime_mode.jar\u0001"',
          );
          expect(natives.single.condition.toString(), 'current_cpu == "arm64"');
          // The bare ABI: its five cases, the last riscv64's.
          expect(args.last, const GnStringValue('riscv64'));
          expect(
            jar.variables['args']!.liveItems.last.condition.toString(),
            'current_cpu == "riscv64"',
          );
        },
      );

      test('evaluates string_join(), keeping the build-directory paths of its strings', () async {
        // The Flutter GPU fixtures' shader bundle: a JSON object joined
        // from one entry per shader, each naming its source by the
        // fixtures directory's rebased path.
        final GnFileEvaluation evaluation = await evaluate(r'''
action("shaders") {
  script = "impellerc.py"
  fixtures = rebase_path("//flutter/impeller/fixtures")
  entries = [
    "\"Unlit\": {\"file\": \"${fixtures}/unlit.frag\"}",
    "\"Compute\": {\"file\": \"${fixtures}/compute.comp\"}",
  ]
  bundle = "{" + string_join(", ", entries) + "}"
  args = [ "--shader-bundle=$bundle" ]
  outputs = [ "$root_build_dir/test.shaderbundle" ]
}
''');
        final GnTarget shaders = evaluation.targets.single;
        const bundle =
            '--shader-bundle={"Unlit": {"file": "\u0001//flutter/impeller/fixtures\u0001/unlit.frag"}, '
            '"Compute": {"file": "\u0001//flutter/impeller/fixtures\u0001/compute.comp"}}';
        expect(strings(shaders, 'args'), <String>[bundle]);
      });

      test(
        "evaluates nested lists by index, as the validation layers' foreach reads them",
        () async {
          final GnFileEvaluation evaluation = await evaluate(r'''
layer_sources = [ "a.cpp", "b.cpp" ]
layers = [ [ "khronos", layer_sources, [ ":glslang" ], [] ] ]
foreach(layer_info, layers) {
  name = layer_info[0]
  shared_library("VkLayer_$name") {
    sources = layer_info[1]
    deps = [ ":utils" ]
    if (layer_info[2] != "") {
      deps += layer_info[2]
    }
    defines = layer_info[3]
  }
}
''');
          final GnTarget layer = evaluation.targets.single;
          expect(layer.name, 'VkLayer_khronos');
          expect(strings(layer, 'sources'), <String>['a.cpp', 'b.cpp']);
          expect(strings(layer, 'deps'), <String>[':utils', ':glslang']);
          expect(strings(layer, 'defines'), <String>[]);
        },
      );

      test('keeps the order of arguments around a cased string', () async {
        // `[ "--platform", _platform, dir ]` with _platform cased by OS:
        // the select() sits where the element is, not after the list.
        final String output = await convert(r'''
action("json") {
  script = "gen.py"
  outputs = [ "$root_out_dir/data/layer.json" ]
  if (flutter_runtime_mode == "debug") {
    _platform = "Debug"
  } else {
    _platform = "Other"
  }
  args = [ "--platform", _platform, rebase_path("$root_out_dir/data", root_build_dir), rebase_path(root_build_dir, root_build_dir) ]
  data = outputs
}
''');
        expect(
          output,
          contains(r'''
    args = ["--platform"] + select({
        "//engine/src/flutter/common:runtime_mode_debug": [
            "Debug",  # flutter_runtime_mode == "debug"
        ],
        "//conditions:default": [],
    }) + select({
        "//engine/src/flutter/common:runtime_mode_debug": [],
        "//conditions:default": [
            "Other",  # !(flutter_runtime_mode == "debug")
        ],
    }) + [
        "$(built data)",
        "$(built .)",
    ],
    build_outputs = ["data/layer.json"],
'''),
        );
      });

      test('builds a dependency with a toolchain for its platform, and archives one of several build outputs', () async {
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/example/pack.py': '',
          'flutter/example/javac.py': '',
          'flutter/example/BUILD.gn': r'''
import("//flutter/build/zip_bundle.gni")

action("jar") {
  script = "pack.py"
  outputs = [ "$root_build_dir/flutter.jar", "$root_build_dir/engine.jar" ]
  args = [
    "--output", rebase_path("flutter.jar", root_build_dir, root_build_dir),
    "--version", engine_version,
  ]
  deps = [ ":java" ]
  apilevel26_toolchain = "//build/toolchain/android:clang_arm64_apilevel26"
  validation_layer_target = "//third_party/vulkan_validation_layers($apilevel26_toolchain)"
  deps += [ validation_layer_target ]
  validation_layer_out_dir = get_label_info(validation_layer_target, "root_out_dir")
  args += [ "--native_lib", rebase_path("$validation_layer_out_dir/libVkLayer_khronos_validation.so") ]
}

action("java") {
  script = "javac.py"
  outputs = [ "$target_gen_dir/java.d" ]
}

zip_bundle("jar_zip") {
  output = "android-arm64/artifacts.zip"
  files = [
    {
      source = "$root_build_dir/flutter.jar"
      destination = "flutter.jar"
    },
  ]
  deps = [ ":jar" ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn', templates: <String>{'zip_bundle'}),
          gnPackage: '//flutter/example',
          tree: tree,
        );
        expect(
          output,
          contains(r'''
    args = [
        "--output",
        "$(built flutter.jar)",
        "--version",
        ENGINE_VERSION,
        "--native_lib",
        "$(built clang_arm64_apilevel26/libVkLayer_khronos_validation.so)",
    ],
    build_outputs = [
        "flutter.jar",
        "engine.jar",
    ],
    platform = "//engine/src/flutter/build/bazel/toolchains:android_arm64_api26",
    platform_build_dir = "clang_arm64_apilevel26",
    platform_deps = ["@vulkan_validation_layers"],
    script = "pack.py",
    deps = [":java"],
'''),
        );
        expect(output, contains('load("@engine_version//:version.bzl", "ENGINE_VERSION")'));
        expect(output, contains('files = {"flutter.jar": ":jar"}'));
        expect(output, contains('sources = {"flutter.jar": "flutter.jar"}'));
      });

      test(
        'lays a Maven tree out: foreach passes, get_path_info parts, constants in paths',
        () async {
          // The Android embedding's embedding_jars: a foreach over sources
          // named by the runtime mode, each pass reading the name and
          // extension of its own source, into outputs and arguments whose
          // paths carry the engine version (a constant on the Bazel side).
          final GnSourceTree tree = sourceTree(<String, String>{
            'flutter/example/android_artifacts.py': '',
            'flutter/example/BUILD.gn': r'''
action("embedding_jars") {
  script = "android_artifacts.py"
  base_sources = [
    "$root_out_dir/flutter_embedding_$flutter_runtime_mode.jar",
    "$root_out_dir/flutter_embedding_$flutter_runtime_mode.pom",
  ]
  sources = base_sources
  outputs = []
  args = []
  base_name = "$root_out_dir/zip_archives/download.flutter.io/io/flutter/" +
              "flutter_embedding_$flutter_runtime_mode/1.0.0-$engine_version/" +
              "flutter_embedding_$flutter_runtime_mode-1.0.0-${engine_version}"
  foreach(source, base_sources) {
    extension = get_path_info(source, "extension")
    name = get_path_info(source, "name")
    if (extension == "jar") {
      outputs += [ "${base_name}.jar" ]
      args += [
        "-i",
        rebase_path("$root_out_dir/${name}.jar", root_build_dir),
        rebase_path("${base_name}.jar", root_build_dir),
      ]
    } else {
      outputs += [ "${base_name}.${extension}" ]
      args += [
        "-i",
        rebase_path(source, root_build_dir),
        rebase_path("${base_name}.${extension}", root_build_dir),
      ]
    }
  }
}
''',
          });
          final String output = emitBuildFile(
            evaluateIn(tree, '//flutter/example/BUILD.gn'),
            gnPackage: '//flutter/example',
            tree: tree,
          );
          // The jar pass: the source by its name, the destination an
          // expression around the version, under the mode.
          expect(
            output,
            contains(r'''
    args = [
        "-i",  # extension == "jar"
    ] + select({
        "//engine/src/flutter/common:runtime_mode_debug": [
            "$(built flutter_embedding_debug.jar)",  # extension == "jar"
        ],
        "//conditions:default": [],
    }) + select({'''),
          );
          expect(
            output,
            contains(
              r'"$(built zip_archives/download.flutter.io/io/flutter/flutter_embedding_debug/1.0.0-" + ENGINE_VERSION + "/flutter_embedding_debug-1.0.0-" + ENGINE_VERSION + ".jar)",  # extension == "jar"',
            ),
          );
          // The pom pass: GN's else branch, the extension spelled out.
          expect(
            output,
            contains(r'"$(built flutter_embedding_debug.pom)",  # !(extension == "jar")'),
          );
          expect(
            output,
            contains(
              r'"zip_archives/download.flutter.io/io/flutter/flutter_embedding_debug/1.0.0-" + ENGINE_VERSION + "/flutter_embedding_debug-1.0.0-" + ENGINE_VERSION + ".pom",  # !(extension == "jar")',
            ),
          );
          expect(output, contains('build_inputs = select({'));
          expect(
            output,
            contains(
              '"//engine/src/flutter/common:runtime_mode_debug": ["flutter_embedding_debug.jar"],',
            ),
          );
        },
      );

      test('declares a directory output and archives it at the root', () async {
        // The Android javadoc: an action whose output is a directory (the
        // mapping says which), zipped by a bundle whose entry is the
        // target's one output at "/".
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/shell/platform/android/gen_javadoc.py': '',
          'flutter/third_party/android_embedding_dependencies/lib/a.jar': '',
          'flutter/shell/platform/android/BUILD.gn': r'''
import("//flutter/build/zip_bundle.gni")

action("gen_android_javadoc") {
  script = "gen_javadoc.py"
  outputs = [ "$target_gen_dir/javadocs" ]
  args = [
    "--out-dir",
    rebase_path(outputs[0], root_build_dir),
    "--dependencies",
    rebase_path("//flutter/third_party/android_embedding_dependencies/lib", root_build_dir),
  ]
}

zip_bundle("android_javadoc") {
  output = "android-javadoc.zip"
  javadoc_dir = get_target_outputs(":gen_android_javadoc")
  files = [
    {
      source = javadoc_dir[0]
      destination = "/"
    },
  ]
  deps = [ ":gen_android_javadoc" ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(
            tree,
            '//flutter/shell/platform/android/BUILD.gn',
            templates: <String>{'zip_bundle'},
          ),
          gnPackage: '//flutter/shell/platform/android',
          tree: tree,
        );
        expect(output, contains('output_dirs = ["javadocs"]'));
        expect(output, isNot(contains('outputs = ["javadocs"]')));
        // A directory of another repository: its label, for the rule to
        // place.
        expect(output, contains(r'"$(src @android_embedding_dependencies//:lib)"'));
        expect(output, contains('files = {"/": ":gen_android_javadoc"}'));
        expect(output, contains('sources = {"/": "gen/flutter/shell/platform/android/javadocs"}'));
      });

      test("another repository's directory is one by the list, with or without its tree", () {
        // DEPS fetches the Android trees for a Mac and an x64 Linux host. A
        // Windows host's checkout has no android_embedding_dependencies,
        // and its converter, which asked the checkout, took the jars'
        // directory for a file: `$(execpath ...)` and one more input in the
        // javadoc action, in a BUILD file that was not the one checked in.
        String generated(Map<String, String> files, {String directory = 'lib'}) {
          final GnSourceTree tree = sourceTree(<String, String>{
            'flutter/shell/platform/android/list_jars.py': '',
            ...files,
            'flutter/shell/platform/android/BUILD.gn':
                '''
action("jars") {
  script = "list_jars.py"
  outputs = [ "\$target_gen_dir/jars.txt" ]
  args = [
    "--dependencies",
    rebase_path("//flutter/third_party/android_embedding_dependencies/$directory", root_build_dir),
  ]
}
''',
          });
          return emitBuildFile(
            evaluateIn(tree, '//flutter/shell/platform/android/BUILD.gn'),
            gnPackage: '//flutter/shell/platform/android',
            tree: tree,
          );
        }

        expect(repositoryDirectories, contains('@android_embedding_dependencies//:lib'));
        final String withTree = generated(<String, String>{
          'flutter/third_party/android_embedding_dependencies/lib/a.jar': '',
        });
        expect(withTree, contains(r'"$(src @android_embedding_dependencies//:lib)"'));
        // A directory is no input: the rule places it.
        expect(withTree, isNot(contains('"@android_embedding_dependencies//:lib"')));
        // Without the tree: the same file.
        expect(generated(const <String, String>{}), withTree);

        // A path the list does not name is a file where the checkout has
        // nothing (the JDK's programs under a Mac's Contents/Home/, on a
        // Linux host) -- a token of its own, and an input --,
        final String absent = generated(const <String, String>{}, directory: 'other');
        expect(absent, contains(r'"$(execpath @android_embedding_dependencies//:other)"'));
        expect(absent, contains('"@android_embedding_dependencies//:other"'));
        // and where it has a file.
        expect(
          generated(<String, String>{
            'flutter/third_party/android_embedding_dependencies/other': '',
          }, directory: 'other'),
          absent,
        );
        // Where it has a directory the conversion stops: the host without
        // the tree could not tell.
        expect(
          () => generated(<String, String>{
            'flutter/third_party/android_embedding_dependencies/other/a.jar': '',
          }, directory: 'other'),
          throwsA(
            isA<GnError>().having(
              (GnError e) => e.message,
              'message',
              allOf(
                startsWith(
                  '//flutter/third_party/android_embedding_dependencies/other is a directory '
                  'of another repository',
                ),
                contains('name @android_embedding_dependencies//:other in repositoryDirectories'),
              ),
            ),
          ),
        );
        // As it does at a file that the list names a directory.
        expect(
          () => generated(<String, String>{
            'flutter/third_party/android_embedding_dependencies/lib': '',
          }),
          throwsA(
            isA<GnError>().having(
              (GnError e) => e.message,
              'message',
              '//flutter/third_party/android_embedding_dependencies/lib is a file, and '
                  'repositoryDirectories (bazel_mapping.dart) names '
                  '@android_embedding_dependencies//:lib a directory',
            ),
          ),
        );
      });

      test('rebases paths to absolute ones and to the current directory', () async {
        // sky_engine's way of naming the Dart SDK's sources: a base rebased
        // to an absolute path, a directory under it, a list under that; and
        // a script named relative to the current directory, which the
        // source-absolute path serves as.
        final GnFileEvaluation evaluation = await evaluate(r'''
lib_root = rebase_path("//third_party/dart/sdk/lib")
copy("async") {
  lib_path = rebase_path("async", "", lib_root)
  sources = rebase_path([ "async.dart", "sub/timer.dart" ], "", lib_path)
  outputs = [ "$root_gen_dir/pkg/lib/async/{{source_file_part}}" ]
}
action("x") {
  script = rebase_path("//flutter/build/tools/x.py", ".", "//")
  sources = [ "//flutter/a.txt" ]
  outputs = [ "$root_gen_dir/x.out" ]
  args = rebase_path(sources, root_build_dir) + [ "--absolute" ] + rebase_path([ "//flutter/b.txt" ], "", "//")
}
''');
        final GnTarget copy = evaluation.targets[0];
        expect(strings(copy, 'sources'), <String>[
          '\u0001//third_party/dart/sdk/lib/async/async.dart\u0001',
          '\u0001//third_party/dart/sdk/lib/async/sub/timer.dart\u0001',
        ]);
        final GnTarget action = evaluation.targets[1];
        expect(strings(action, 'script'), <String>['//flutter/build/tools/x.py']);
        expect(strings(action, 'args'), <String>[
          '\u0001//flutter/a.txt\u0001',
          '--absolute',
          '\u0001//flutter/b.txt\u0001',
        ]);
        await expectLater(
          evaluate('''
x = rebase_path("a", "", "relative/base")
'''),
          throwsGnError(line: 1, message: 'is not a path rebase_path() can rebase from'),
        );
      });
    });
  });

  group('sky_engine', () {
    // The shapes of sky/packages/sky_engine/BUILD.gn: copies of files of
    // other packages and of the Dart tree into the gen directory, a
    // generated_file with contents, an action converted by its script, the
    // web SDK's rewriter template.
    String convertSkyEngine() {
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/dart/sdk/lib/async/async_sources.gni': '''
async_sdk_sources = [
  "async.dart",
  "timer.dart",
]
''',
        'flutter/lib/ui/dart_ui.gni': '''
dart_ui_files = [
  "//flutter/lib/ui/ui.dart",
]
dart_ui_fix_data_file = "//flutter/lib/ui/fix_dart_ui.yaml"
''',
        'flutter/lib/ui/BUILD.gn': '',
        'flutter/build/dart/rules.gni': '',
        'flutter/web_sdk/web_sdk.gni': '',
        'flutter/sky/packages/sky_engine/BUILD.gn': r'''
import("//flutter/build/dart/rules.gni")
import("//flutter/lib/ui/dart_ui.gni")
import("//flutter/web_sdk/web_sdk.gni")
import("$dart_src/sdk/lib/async/async_sources.gni")

copy("copy_sky_engine_authors") {
  sources = [ "//AUTHORS" ]
  outputs = [ "$root_gen_dir/dart-pkg/sky_engine/{{source_file_part}}" ]
}

dart_sdk_lib_path = rebase_path("$dart_src/sdk/lib")

copy("async") {
  lib_path = rebase_path("async", "", dart_sdk_lib_path)
  sources = rebase_path(async_sdk_sources, "", lib_path)
  outputs = [ "$root_gen_dir/dart-pkg/sky_engine/lib/async/{{source_file_part}}" ]
}

copy("copy_dart_ui") {
  sources = dart_ui_files
  outputs = [ "$root_gen_dir/dart-pkg/sky_engine/lib/ui/{{source_file_part}}" ]
}

copy("copy_dart_ui_fix_data") {
  sources = [ dart_ui_fix_data_file ]
  outputs = [ "$root_gen_dir/dart-pkg/sky_engine/lib/fix_data/fix_dart_ui.yaml" ]
}

copy("renamed") {
  sources = [ "//flutter/lib/ui/fix_dart_ui.yaml" ]
  outputs = [ "$root_gen_dir/dart-pkg/sky_engine/lib/fix_data/renamed.yaml" ]
}

web_ui_ui_web_with_output("copy_dart_ui_web") {
  output_dir = "$root_gen_dir/dart-pkg/sky_engine/lib/ui_web/"
}

group("copy_dart_sdk") {
  deps = [ ":async" ]
}

generated_file("_embedder_yaml") {
  outputs = [ "$root_gen_dir/dart-pkg/sky_engine/lib/_embedder.yaml" ]
  contents = [
    "# Generated.",
    "",
    "embedded_libs:",
    "  \"dart:async\": \"async/async.dart\"",
  ]
}

action("sky_engine") {
  package_name = "sky_engine"
  pkg_directory = rebase_path("$root_gen_dir/dart-pkg", root_build_dir)
  stamp_file = "$root_gen_dir/dart-pkg/${package_name}.stamp"
  sources = [
    "LICENSE",
    "pubspec.yaml",
  ]
  deps = [
    ":_embedder_yaml",
    ":copy_dart_sdk",
    ":copy_dart_ui",
    ":copy_dart_ui_web",
  ]
  if (!is_fuchsia) {
    deps += [ ":copy_sky_engine_authors" ]
  }
  service_isolate_dir = "$dart_src/sdk/lib/_internal/vm/bin/"
  sdk_ext_directory = [ "$root_gen_dir/sky/bindings" ]
  sdk_ext_files = [ "$service_isolate_dir/vmservice_io.dart" ]
  outputs = [ stamp_file ]
  script = rebase_path("//flutter/build/dart/tools/dart_pkg.py", ".", "//")
  inputs = [ script ] + sources
  args = [
    "--package-name",
    package_name,
    "--pkg-directory",
    pkg_directory,
    "--stamp-file",
    rebase_path(stamp_file, root_build_dir),
    "--package-sources",
  ] + rebase_path(sources, root_build_dir) + [ "--sdk-ext-directories" ] +
      rebase_path(sdk_ext_directory, root_build_dir) + [ "--sdk-ext-files" ] +
      rebase_path(sdk_ext_files, root_build_dir)
}
''',
      });
      return emitBuildFile(
        evaluateIn(
          tree,
          '//flutter/sky/packages/sky_engine/BUILD.gn',
          templates: <String>{'web_ui_ui_web_with_output'},
          importPolicy: engineImportPolicy,
        ),
        gnPackage: '//flutter/sky/packages/sky_engine',
        tree: tree,
        layout: mainRepositoryLayout,
        forwardedFlags: DependencyResolver(tree: tree, assumptions: linuxHostAssumptions()),
      );
    }

    test('copies files of the root, of another package and of the Dart tree', () {
      final String output = convertSkyEngine();
      expect(
        output,
        contains(r'''
gn_copy(
    name = "copy_sky_engine_authors",
    srcs = ["//engine/src:AUTHORS"],
    outputs = ["$root_gen_dir/dart-pkg/sky_engine/{{source_file_part}}"],
)
'''),
      );
      expect(
        output,
        contains(r'''
gn_copy(
    name = "async",
    srcs = [
        "@dart//:sdk/lib/async/async.dart",
        "@dart//:sdk/lib/async/timer.dart",
    ],
    outputs = ["$root_gen_dir/dart-pkg/sky_engine/lib/async/{{source_file_part}}"],
)
'''),
      );
      expect(output, contains('srcs = ["//engine/src/flutter/lib/ui:ui.dart"],'));
      // A copy into the gen directory keeping the name travels as it is; one
      // renaming its file is produced under GN's path in the build directory.
      expect(
        output,
        contains(r'''
gn_copy(
    name = "copy_dart_ui_fix_data",
    srcs = ["//engine/src/flutter/lib/ui:fix_dart_ui.yaml"],
    outputs = ["$root_gen_dir/dart-pkg/sky_engine/lib/fix_data/fix_dart_ui.yaml"],
)
'''),
      );
      expect(
        output,
        contains(r'''
gn_copy(
    name = "renamed",
    srcs = ["//engine/src/flutter/lib/ui:fix_dart_ui.yaml"],
    outs = ["gen/dart-pkg/sky_engine/lib/fix_data/renamed.yaml"],
    outputs = ["$root_gen_dir/dart-pkg/sky_engine/lib/fix_data/renamed.yaml"],
)
'''),
      );
    });

    test('generated_file with contents, the rewriter template, the action by its script', () {
      final String output = convertSkyEngine();
      expect(
        output,
        contains(r'''
gn_generated_file(
    name = "_embedder_yaml",
    out = "gen/dart-pkg/sky_engine/lib/_embedder.yaml",
    content = [
        "# Generated.",
        "",
        "embedded_libs:",
        "  \"dart:async\": \"async/async.dart\"",
    ],
    outputs = ["$root_gen_dir/dart-pkg/sky_engine/lib/_embedder.yaml"],
)
'''),
      );
      expect(
        output,
        contains(r'''
web_ui_ui_web_with_output(
    name = "copy_dart_ui_web",
    output_dir = "$root_gen_dir/dart-pkg/sky_engine/lib/ui_web/",
)
'''),
      );
      expect(
        output,
        contains(r'''
dart_pkg(
    name = "sky_engine",
    srcs = [
        "LICENSE",
        "pubspec.yaml",
    ],
    package = "sky_engine",
    sdk_ext = ["@dart//:sdk/lib/_internal/vm/bin/vmservice_io.dart"],
    deps = [
        ":_embedder_yaml",
        ":copy_dart_sdk",
        ":copy_dart_ui",
        ":copy_dart_ui_web",
        ":copy_sky_engine_authors",  # !is_fuchsia
    ],
)
'''),
      );
      expect(output, contains('load("//build_defs/dart:dart_pkg.bzl", "dart_pkg")'));
      expect(output, isNot(contains('gn_action(')));
    });

    test('generated_file over metadata walks the deps at conversion time', () async {
      // The macOS archives' entitlements lists: GN collects `data_keys` from
      // the metadata of the deps and of theirs, depth-first, each target
      // once. The walk is done here -- this file's targets directly, other
      // files' through the resolver -- each line under the conditions on
      // its path, in GN's order; the file's `deps` stay the rule's.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/x/BUILD.gn': r'''
executable("tool") {
  sources = [ "a.cc" ]
  deps = [ ":lib", "//flutter/y:helper" ]
  metadata = {
    entitlement_file_path = [ "tool" ]
  }
}
source_set("lib") {
  sources = [ "l.cc" ]
  if (is_android) {
    metadata = {
      entitlement_file_path = [ "lib-android" ]
    }
  }
}
generated_file("entitlements") {
  outputs = [ "$target_gen_dir/entitlements.txt" ]
  data_keys = [ "entitlement_file_path" ]
  deps = [ ":tool" ]
}
''',
        'flutter/y/BUILD.gn': r'''
executable("helper") {
  sources = [ "h.cc" ]
  metadata = {
    entitlement_file_path = [ "helper" ]
    without_entitlement_file_path = [ "other" ]
  }
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/x/BUILD.gn', assumptions: generationAssumptions()),
        gnPackage: '//flutter/x',
        tree: tree,
      );
      expect(
        output,
        contains(
          'gn_generated_file(\n'
          '    name = "entitlements",\n'
          '    out = "entitlements.txt",\n'
          '    content = ["tool"] + select({\n'
          '        "@platforms//os:android": ["lib-android"],\n'
          '        "//conditions:default": [],\n'
          '    }) + ["helper"],\n'
          '    outputs = ["\$root_gen_dir/flutter/x/entitlements.txt"],\n'
          '    deps = [":tool"],\n'
          ')\n',
        ),
      );
      expect(output, isNot(contains('"other"')));
    });
  });

  group('starlark_emitter', () {
    test('converts libraries, configs and tests', () async {
      final String output = await convert('''
config("example_config") {
  defines = [ "EXAMPLE=1" ]
  include_dirs = [ "include" ]
}

# The library.
source_set("example") {
  sources = [
    "example.cc",
    "example.h",
    "detail/impl.cc",
  ]
  public_configs = [
    ":example_config",
    "//flutter:config",
  ]
  deps = [ "//flutter/fml" ]
  public_deps = [ "//flutter/third_party/icu" ]
  if (is_linux) {
    libs = [ "pthread" ]
  }
}

config("dynamic_symbols") {
  if (is_clang && is_linux) {
    ldflags = [ "-rdynamic" ]
  }
}

executable("example_unittests") {
  testonly = true
  sources = [ "example_unittests.cc" ]
  deps = [
    ":example",
    "//flutter/testing",
  ]
  public_configs = [ ":dynamic_symbols" ]
}
''');
      expect(output, '''
# Copyright 2013 The Flutter Authors. All rights reserved.
# Use of this source code is governed by a BSD-style license that can be
# found in the LICENSE file.

# Generated from //flutter/example/BUILD.gn by gn_to_bazel; do not edit.

load("@rules_cc//cc:defs.bzl", "cc_library", "cc_test")
load("//build_defs/cc:copts.bzl", "FLUTTER_COPTS", "FLUTTER_LOCAL_DEFINES")

package(default_visibility = ["//visibility:public"])

cc_library(
    name = "example_config",
    defines = ["EXAMPLE=1"],
    includes = ["include"],
)

# The library.
cc_library(
    name = "example",
    srcs = [
        "detail/impl.cc",
        "example.cc",
    ],
    hdrs = ["example.h"],
    copts = FLUTTER_COPTS,
    linkopts = [
        "-lpthread",  # is_linux
    ],
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        ":example_config",
        "//engine/src:include_root",
        "//engine/src/flutter:config",
        "//engine/src/flutter/fml",
        "@icu",
    ],
    alwayslink = True,
)

cc_library(
    name = "dynamic_symbols",
)

cc_library(
    name = "dynamic_symbols_ldflags",
    linkopts = [
        "-rdynamic",  # is_clang && is_linux
    ],
)

cc_test(
    name = "example_unittests",
    size = "small",
    srcs = ["example_unittests.cc"],
    copts = FLUTTER_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        ":dynamic_symbols",
        ":dynamic_symbols_ldflags",
        ":example",
        "//engine/src:include_root",
        "//engine/src/flutter/testing",
    ],
)
''');
    });

    test('static libraries are not alwayslink; tests may have no sources', () async {
      final String output = await convert('''
static_library("archive") {
  sources = [ "a.cc" ]
}

executable("archive_unittests") {
  testonly = true
  sources = []
  deps = [
    ":archive",
    "//flutter/third_party/googletest:gtest",
    "//flutter/third_party/googletest:gmock",
    "//flutter/third_party/googletest:gtest_main",
  ]
}
''');
      expect(output, isNot(contains('alwayslink = True')));
      // An archive with no headers of its own: buildifier would have it
      // alwayslink, which a static_library is not.
      expect(
        output,
        contains('# buildifier: disable=no-hdrs-no-alwayslink\ncc_library(\n    name = "archive",'),
      );
      // gmock and gtest are one Bazel target; the duplicate is dropped.
      expect(
        output,
        contains('''
cc_test(
    name = "archive_unittests",
    size = "small",
    deps = [
        ":archive",
        "@googletest//:gtest",
        "@googletest//:gtest_main",
        "@googletest_tree//:root_includes",
        "@googletest_tree//:third_party_dir_includes",
    ],
)
'''),
      );
      final String kinds = await convert('''
executable("x_rendertests") {
  testonly = true
  sources = [ "a.cc" ]
}
executable("x_benchmarks") {
  testonly = true
  sources = [ "b.cc" ]
}
executable("x_tool") {
  sources = [ "c.cc" ]
}
''');
      expect(kinds, contains('cc_test(\n    name = "x_rendertests",'));
      expect(kinds, contains('cc_binary(\n    name = "x_benchmarks",\n    testonly = True,'));
      expect(kinds, contains('cc_binary(\n    name = "x_tool",\n    srcs'));
    });

    test('renders the runtime mode and slimpeller as select()', () async {
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (flutter_runtime_mode == "profile") {
    sources += [ "profile.cc" ]
  }
  if (flutter_runtime_mode != "debug") {
    sources += [ "optimized.cc" ]
  }
  if (!slimpeller) {
    sources += [ "skia.cc" ]
  }
}
''');
      expect(
        output,
        contains('''
    srcs = ["a.cc"] + select({
        "//engine/src/flutter/common:runtime_mode_profile": [
            "profile.cc",  # flutter_runtime_mode == "profile"
        ],
        "//conditions:default": [],
    }) + select({
        "//engine/src/flutter/common:runtime_mode_debug": [],
        "//conditions:default": [
            "optimized.cc",  # flutter_runtime_mode != "debug"
        ],
    }) + select({
        "//engine/src/flutter/common:slimpeller_enabled": [],
        "//conditions:default": [
            "skia.cc",  # !slimpeller
        ],
    }),
'''),
      );
    });

    test('appends the manifest appendix and lists skipped targets', () async {
      final String output = await convert(
        '''
source_set("x") {
  sources = [ "x.cc" ]
}
source_set("later") {
  sources = [ "later.cc" ]
  deps = [ "//flutter/not_yet" ]
}
''',
        skip: <String>{'later'},
        appendix: 'exports_files(["fixtures_location.cc"])\n',
      );
      expect(output, contains('# Not converted: later.\n'));
      expect(output, isNot(contains('not_yet')));
      expect(
        output,
        endsWith('''
    alwayslink = True,
)

# What GN has no words for; maintained in the converter's manifest
# (tools/gn_to_bazel/lib/src/manifest.dart).

exports_files(["fixtures_location.cc"])
'''),
      );
    });

    test("an appendix's load() statements join the file's", () async {
      final String output = await convert(
        '''
source_set("x") {
  sources = [ "x.cc" ]
}
''',
        appendix: '''
load("@rules_cc//cc:defs.bzl", "cc_test")
load("//build_defs/testing:testing.bzl", "flutter_test_fixtures")

flutter_test_fixtures(name = "x_fixtures")

cc_test(
    name = "x_unittests",
    deps = [":x"],
)
''',
      );
      expect(
        output,
        contains('''
load("@rules_cc//cc:defs.bzl", "cc_library", "cc_test")
load("//build_defs/cc:copts.bzl", "CHROMIUM_CODE_COPTS", "FLUTTER_LOCAL_DEFINES")
load("//build_defs/testing:testing.bzl", "flutter_test_fixtures")
'''),
      );
      expect(
        output,
        endsWith('''
# (tools/gn_to_bazel/lib/src/manifest.dart).

flutter_test_fixtures(name = "x_fixtures")

cc_test(
    name = "x_unittests",
    deps = [":x"],
)
'''),
      );
    });

    test('renders undecided conditions as select()', () async {
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (is_win) {
    sources += [ "win.cc" ]
  } else {
    sources += [ "posix.cc" ]
  }
  if (is_mac || is_ios) {
    sources += [ "apple.cc" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains('''
    srcs = ["a.cc"] + select({
        "@platforms//os:windows": [
            "win.cc",  # is_win
        ],
        "//conditions:default": [],
    }) + select({
        "@platforms//os:windows": [],
        "//conditions:default": [
            "posix.cc",  # !(is_win)
        ],
    }) + select({
        "@platforms//os:macos": [
            "apple.cc",  # is_mac || is_ios
        ],
        "@platforms//os:ios": [
            "apple.cc",  # is_mac || is_ios
        ],
        "//conditions:default": [],
    }),
'''),
      );
    });

    test('rejects conditions without a config_setting', () async {
      // is_component_build (BUILDCONFIG.gn) has none: the engine never sets it.
      await expectLater(
        convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (is_component_build) {
    sources += [ "component.cc" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{})),
        throwsA(
          isA<GnError>().having(
            (GnError e) => e.message,
            'message',
            contains('no config_setting for `is_component_build`'),
          ),
        ),
      );
      // shell/config.gni's arguments have theirs (//flutter/shell's appendix).
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (shell_enable_metal) {
    sources += [ "metal.cc" ]
  }
  if (test_enable_vulkan && !is_wasm) {
    sources += [ "vulkan_test.cc" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(output, contains('"//engine/src/flutter/shell:enable_metal": ['));
      // A denied variable in a disjunction, and an OS name compared,
      // asserted and denied (fml's backtrace and wasm branches).
      final String fml = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (enable_backtrace && !is_wasm) {
    sources += [ "backtrace.cc" ]
  } else {
    sources += [ "backtrace_stub.cc" ]
  }
  if (target_os == "wasm") {
    sources += [ "wasm.cc" ]
  }
  if (target_os != "wasm" && is_linux) {
    sources += [ "linux_not_wasm.cc" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        fml,
        contains(
          '        "//engine/src/flutter/common:backtrace_disabled": [\n'
          '            "backtrace_stub.cc",  # !(enable_backtrace && !is_wasm)\n'
          '        ],\n'
          '        "@platforms//os:emscripten": [\n'
          '            "backtrace_stub.cc",  # !(enable_backtrace && !is_wasm)\n'
          '        ],\n',
        ),
      );
      expect(
        fml,
        contains(
          '        "@platforms//os:emscripten": [\n            "wasm.cc",  # target_os == "wasm"\n',
        ),
      );
      expect(
        fml,
        contains(
          '    match_all = [\n'
          '        "//engine/src/flutter/build/bazel:not_wasm",\n'
          '        "@platforms//os:linux",\n'
          '    ],\n',
        ),
      );
      expect(
        output,
        contains(
          '    match_all = [\n'
          '        "//engine/src/flutter/shell:test_enable_vulkan",\n'
          '        "//engine/src/flutter/build/bazel:not_wasm",\n'
          '    ],\n',
        ),
      );
    });

    test('spells a platform name out per pair the assumptions allow', () async {
      // font_subset's archive path with the OS open: one case per
      // full_target_platform_name the OS predicates and target_cpu leave
      // possible -- the Linux pairs and wasm under `is_linux || is_wasm`,
      // and under target_cpu x64 only linux-x64.
      const gn = r'''
import("//flutter/build/zip_bundle.gni")
zip_bundle("font_subset") {
  output = "${full_target_platform_name}/font-subset.zip"
  files = [
    {
      source = "$root_out_dir/font-subset"
      destination = "font-subset"
    },
  ]
  deps = [ ":font_subset_bin" ]
}
executable("font_subset_bin") {
  output_name = "font-subset"
  sources = [ "main.cc" ]
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
        'is_win': GnBoolValue(false),
      });
      final String output = await convert(gn, assumptions: open, templates: <String>{'zip_bundle'});
      expect(
        output,
        contains(
          '    output = select({\n'
          '        "//engine/src/flutter/common:platform_linux_arm64": "linux-arm64/font-subset.zip",\n'
          '        "//engine/src/flutter/common:platform_linux_x64": "linux-x64/font-subset.zip",\n'
          '        "//engine/src/flutter/common:platform_wasm_wasm": "wasm-wasm/font-subset.zip",\n'
          '        "//conditions:default": None,\n'
          '    }),\n',
        ),
      );
      final String x64 = await convert(
        gn,
        assumptions: open.withValues(const <String, GnValue>{'target_cpu': GnStringValue('x64')}),
        templates: <String>{'zip_bundle'},
      );
      expect(
        x64,
        contains(
          '    output = select({\n'
          '        "//engine/src/flutter/common:platform_linux_x64": "linux-x64/font-subset.zip",\n'
          '        "//conditions:default": None,\n'
          '    }),\n',
        ),
      );
      // Under the host assumptions the name is a string.
      expect(
        await convert(gn, templates: <String>{'zip_bundle'}),
        contains('    output = "linux-x64/font-subset.zip",\n'),
      );
    });

    test("an executable's file is its name with .exe where is_win holds", () async {
      // tools/font_subset names the file its executable leaves in the build
      // directory by the platform -- `font-subset.exe` under is_win --, and
      // packs it under that name: both files are the executable's, and with
      // the OS open the archive's entry is a select().
      const gn = r'''
import("//flutter/build/zip_bundle.gni")
executable("_font-subset") {
  output_name = "font-subset"
  sources = [ "main.cc" ]
}
zip_bundle("font_subset") {
  output = "font-subset.zip"
  font_subset_bin = "font-subset"
  if (is_win) {
    font_subset_bin = "${font_subset_bin}.exe"
  }
  files = [
    {
      source = "$root_build_dir/$font_subset_bin"
      destination = font_subset_bin
    },
  ]
  deps = [ ":_font-subset" ]
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      final String output = await convert(gn, assumptions: open, templates: <String>{'zip_bundle'});
      expect(
        output,
        contains(
          '    files = select({\n'
          '        "@platforms//os:windows": {"font-subset.exe": ":_font-subset"},\n'
          '        "//conditions:default": {"font-subset": ":_font-subset"},\n'
          '    }),\n',
        ),
      );
      // Where Windows is ruled out the entry is the one file's.
      expect(
        await convert(gn, templates: <String>{'zip_bundle'}),
        contains('    files = {"font-subset": ":_font-subset"},\n'),
      );
    });

    test('a library of libs is named the way its platform links it', () async {
      // GN's toolchains write a library of `libs` as their lib_switch and
      // the name: `-l` on the POSIX ones, nothing on Windows
      // (build/toolchain/win), where the name is the file's and the linker
      // takes it as an input. `-lOpenGL32.lib` is no argument of lld-link.
      const gn = r'''
source_set("ports") {
  sources = [ "ports.cc" ]
  libs = []
  if (is_win) {
    libs += [ "OpenGL32.lib" ]
  } else {
    libs += [ "dl" ]
  }
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      expect(
        await convert(gn, assumptions: open),
        contains(
          '    linkopts = select({\n'
          '        "@platforms//os:windows": [\n'
          '            "OpenGL32.lib",  # is_win\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }) + select({\n'
          '        "@platforms//os:windows": [],\n'
          '        "//conditions:default": [\n'
          '            "-ldl",  # !(is_win)\n'
          '        ],\n'
          '    }),\n',
        ),
      );
      // Where Windows is ruled out the other branch is the whole list.
      expect(
        await convert(gn),
        contains(
          '    linkopts = [\n'
          '        "-ldl",  # !(is_win)\n'
          '    ],\n',
        ),
      );
    });

    test('a disjunction inside a conjunction is a match_any group inside the match_all', () async {
      // impeller/tools/component.gni: `impeller_supports_rendering &&
      // enable_unittests`, the former the disjunction of the three backends.
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if ((impeller_enable_metal || impeller_enable_opengles || impeller_enable_vulkan) && enable_unittests) {
    sources += [ "rendering_tests.cc" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains(
          'selects.config_setting_group(\n'
          '    name = "when_impeller_enable_metal_or_impeller_enable_opengles_or_impeller_enable_vulkan_and_enable_unittests",\n'
          '    match_all = [\n'
          '        ":when_impeller_enable_metal_or_impeller_enable_opengles_or_impeller_enable_vulkan",\n'
          '        "//engine/src/flutter/testing:unittests_enabled",\n'
          '    ],\n'
          ')\n',
        ),
      );
      expect(
        output,
        contains(
          'selects.config_setting_group(\n'
          '    name = "when_impeller_enable_metal_or_impeller_enable_opengles_or_impeller_enable_vulkan",\n'
          '    match_any = [\n'
          '        "//engine/src/flutter/impeller/tools:metal",\n'
          '        "//engine/src/flutter/impeller/tools:opengles",\n'
          '        "//engine/src/flutter/impeller/tools:vulkan",\n'
          '    ],\n'
          ')\n',
        ),
      );
    });

    test('a predicate read as a value is the predicate', () async {
      // gpu.gni's invocations: the test_enable_* arguments assigned to the
      // invoker's members, tested in the template.
      final String output = await convert('''
template("configuration") {
  group(target_name) {
    public_deps = []
    if (invoker.enable_software) {
      public_deps += [ "//flutter/shell/gpu:gpu_surface_software" ]
    }
  }
}
configuration("gpu") {
  enable_software = test_enable_software
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains(
          '    deps = select({\n'
          '        "//engine/src/flutter/shell:test_enable_software": [\n'
          '            "//engine/src/flutter/shell/gpu:gpu_surface_software",  # invoker.enable_software\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
    });

    test("a conditional target's conjunction group takes no compatibility", () async {
      // A target under a condition is incompatible elsewhere; the
      // config_setting_group its select() adds to the file is a setting, not
      // a target, and selects.config_setting_group has no such attribute.
      final String output = await convert('''
if (is_linux) {
  source_set("x") {
    sources = [ "a.cc" ]
    if (shell_enable_vulkan && !is_wasm) {
      sources += [ "vulkan.cc" ]
    }
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains('    target_compatible_with = select({\n        "@platforms//os:linux": [],\n'),
      );
      expect(
        output,
        contains(
          'selects.config_setting_group(\n'
          '    name = "when_shell_enable_vulkan_and_not_is_wasm",\n'
          '    match_all = [\n'
          '        "//engine/src/flutter/shell:enable_vulkan",\n'
          '        "//engine/src/flutter/build/bazel:not_wasm",\n'
          '    ],\n'
          ')\n',
        ),
      );
    });

    test("items under a condition the target's own implies are unconditional", () async {
      // lib/ui/fixtures/shaders: a file-level list defined in the same
      // `if (enable_unittests)` block as the target that reads it. The
      // target is incompatible elsewhere; within it the items always hold,
      // and a macro that inspects the list gets a list, not a select().
      final String output = await convert('''
if (enable_unittests) {
  test_sources = [ "a_test.cc", "b_test.cc" ]
  source_set("x") {
    sources = test_sources
    if (is_wasm) {
      sources += [ "wasm.cc" ]
    }
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains(
          '    srcs = [\n'
          '        "a_test.cc",  # enable_unittests\n'
          '        "b_test.cc",  # enable_unittests\n'
          '    ] + select({\n'
          '        "@platforms//os:emscripten": [\n'
          '            "wasm.cc",  # is_wasm\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(output, contains('"//engine/src/flutter/testing:unittests_enabled": [],'));
    });

    test('list constants in a select() branch stand as themselves', () async {
      // testing's suites: cflags_objc = flutter_cflags_objc under
      // test_enable_metal -- a list, joined to the branch with `+`. The
      // Objective-C flags go to the target's Objective-C library (its .mm
      // sources), once for GN's two lists, which are one, and split by the
      // platform: config.gni's macOS list on a Mac (test_enable_metal says
      // nothing of the OS), the generic one elsewhere; the C++ library keeps
      // the C++ flags and links the Objective-C library in.
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc", "b.mm" ]
  if (test_enable_metal) {
    cflags_objc = flutter_cflags_objc
    cflags_objcc = flutter_cflags_objcc
    cflags = [ "-fobjc-weak" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains(
          'flutter_objc_library(\n'
          '    name = "x_objc",\n'
          '    srcs = ["b.mm"],\n'
          '    copts = CHROMIUM_CODE_COPTS + select({\n'
          '        "//engine/src/flutter/shell:test_enable_metal": [\n'
          '            "-fobjc-weak",  # test_enable_metal\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }) + select({\n'
          '        ":when_test_enable_metal_and_is_mac": MACOS_CFLAGS_OBJC,\n'
          '        "//conditions:default": [],\n'
          '    }) + select({\n'
          '        ":when_test_enable_metal_and_not_is_mac": FLUTTER_CFLAGS_OBJC,\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(output, isNot(contains('FLUTTER_CFLAGS_OBJCC')));
      expect(
        output,
        contains(
          'cc_library(\n'
          '    name = "x",\n'
          '    srcs = ["a.cc"],\n'
          '    copts = CHROMIUM_CODE_COPTS + select({\n'
          '        "//engine/src/flutter/shell:test_enable_metal": [\n'
          '            "-fobjc-weak",  # test_enable_metal\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(output, contains('        ":x_objc",\n'));
    });

    test("a target's cflags_cc reach its Objective-C library beside a C++ source", () async {
      // GN's objcxx tool reads {{cflags}} {{cflags_cc}} {{cflags_objcc}}
      // (build/toolchain/mac): the C++ flags, which the C++ rule holds as
      // cxxopts, follow the Objective-C library's copts and precede its
      // Objective-C flags. accessibility_unittests' .mm needs googletest's
      // -Wno-inconsistent-missing-override, a cflags_cc.
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc", "b.mm" ]
  cflags = [ "-fobjc-weak" ]
  cflags_cc = [ "-Wno-inconsistent-missing-override" ]
  cflags_objcc = [ "-fobjc-arc" ]
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains(
          'flutter_objc_library(\n'
          '    name = "x_objc",\n'
          '    srcs = ["b.mm"],\n'
          '    copts = ["-fobjc-weak"] + CHROMIUM_CODE_COPTS + [\n'
          '        "-Wno-inconsistent-missing-override",\n'
          '        "-fobjc-arc",\n'
          '    ],\n',
        ),
      );
      expect(
        output,
        contains(
          'cc_library(\n'
          '    name = "x",\n'
          '    srcs = ["a.cc"],\n'
          '    copts = ["-fobjc-weak"] + CHROMIUM_CODE_COPTS,\n'
          '    cxxopts = ["-Wno-inconsistent-missing-override"],\n',
        ),
      );
    });

    test("a target's cflags_cc stay out of its Objective-C library without a C++ source", () async {
      // GN writes cflags_cc into a target's ninja file only when the target
      // has a C++ source, so the .mm files of a target without one compile
      // without them. Ninja's commands for the Mac host build (11-23):
      // flutter_desktop_darwin_unittests, all .mm, has no
      // -Wno-inconsistent-missing-override and no -stdlib=libc++;
      // accessibility_unittests, with its .cc files, has both.
      final String output = await convert('''
source_set("x") {
  sources = [ "b.h", "b.mm" ]
  cflags_cc = [ "-Wno-inconsistent-missing-override" ]
  cflags_objcc = [ "-fobjc-arc" ]
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      final int start = output.indexOf('flutter_objc_library(');
      final int end = output.indexOf('cc_library(');
      expect(start, isNonNegative);
      expect(end, greaterThan(start));
      final String library = output.substring(start, end);
      expect(library, contains('    srcs = ["b.mm"],\n'));
      expect(library, contains('"-fobjc-arc"'));
      expect(library, isNot(contains('-Wno-inconsistent-missing-override')));
    });

    test("a target's cflags_cc reach its Objective-C library where its C++ source is", () async {
      // A C++ source under a condition: GN's target has cflags_cc for its
      // .mm compiles where the condition holds.
      final String output = await convert('''
source_set("x") {
  sources = [ "b.mm" ]
  if (is_mac) {
    sources += [ "a.cc" ]
  }
  cflags_cc = [ "-Wno-inconsistent-missing-override" ]
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      final int start = output.indexOf('flutter_objc_library(');
      final int end = output.indexOf('cc_library(');
      expect(start, isNonNegative);
      expect(end, greaterThan(start));
      expect(
        output.substring(start, end),
        contains(
          'select({\n'
          '        "@platforms//os:macos": ["-Wno-inconsistent-missing-override"],\n'
          '        "//conditions:default": [],\n'
          '    })',
        ),
      );
    });

    test("another target's output as the only other source of an Objective-C target with "
        'C++ flags is an error', () {
      // Whether such a target has a C++ source decides what its .mm files
      // are compiled with, and the label of the producing target does not
      // say what it produces.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/example/gen.py': '',
        'flutter/example/b.mm': '',
        'flutter/example/BUILD.gn': r'''
action("gen") {
  script = "gen.py"
  outputs = [ "$target_gen_dir/a.cc" ]
}

source_set("x") {
  sources = [ "b.mm" ]
  sources += get_target_outputs(":gen")
  cflags_cc = [ "-Wno-inconsistent-missing-override" ]
  deps = [ ":gen" ]
}
''',
      });
      expect(
        () => emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          tree: tree,
        ),
        throwsA(
          isA<GnError>().having(
            (GnError e) => e.message,
            'message',
            contains('whether the target has a C++ source'),
          ),
        ),
      );
    });

    test('the Objective-C flags of a target without Objective-C sources go nowhere', () async {
      // GN applies cflags_objc to no compile of such a target; neither the
      // flags nor their constant's load reach the file.
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  cflags_objc = flutter_cflags_objc
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(output, isNot(contains('FLUTTER_CFLAGS_OBJC')));
      expect(output, isNot(contains('flutter_objc_library')));
    });

    test('a source_set of Swift sources is a flutter_swift_library', () async {
      // darwin/common's InternalFlutterSwiftCommon: Swift sources behind a
      // bridging header, `public` headers, a local config with the Swift
      // flags (-enable-testing under the unit tests) and darwin_sdk.gni's
      // Swift library directories as lib_dirs -- which the rule carries, so
      // the listing goes; the config's cc_library form drops both too. A
      // C++ target listing the config takes neither.
      final String output = await convert('''
config("config") {
  lib_dirs = mac_swift_lib_paths
  swiftflags = []
  if (enable_unittests) {
    swiftflags += [ "-enable-testing" ]
  }
}
source_set("bindings") {
  sources = [ "bindings.h", "bindings.mm" ]
  configs += [ ":config" ]
}
source_set("Module") {
  configs += [ ":config" ]
  bridge_header = "Module-Bridging-Header.h"
  sources = [ "a.swift", "b.swift" ]
  public = [ "public.h" ]
  deps = [ ":bindings" ]
}
''', assumptions: generationAssumptions());
      expect(
        output,
        contains(
          'flutter_swift_library(\n'
          '    name = "Module",\n'
          '    srcs = [\n'
          '        "a.swift",\n'
          '        "b.swift",\n'
          '    ],\n'
          '    hdrs = ["public.h"],\n'
          '    bridge_header = "Module-Bridging-Header.h",\n'
          '    swiftflags = select({\n'
          '        "//engine/src/flutter/testing:unittests_enabled": [\n'
          '            "-enable-testing",  # enable_unittests\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n'
          '    deps = [\n'
          '        ":bindings",\n'
          '        "//engine/src:include_root",\n'
          '    ],\n'
          ')\n',
        ),
      );
      expect(
        output,
        contains('load("//build_defs/cc:swift_library.bzl", "flutter_swift_library")'),
      );
      expect(output, contains('cc_library(\n    name = "config",\n)\n'));
      expect(output, isNot(contains('mac_swift_lib_paths')));
      expect(output, isNot(contains('MACOS_SWIFT_LIBRARY_DIRS')));
      // The Swift target's alone: the config's cc_library form and the
      // Objective-C target listing the config carry none.
      expect('swiftflags'.allMatches(output).length, 1);
      await expectLater(
        convert('''
config("config") {
  lib_dirs = [ "/usr/local/lib" ]
}
'''),
        throwsGnError(line: 2, message: 'lib_dirs holds'),
      );
    });

    test("a config's directories outside the tree are flags around the constant", () async {
      // darwin/common's test_config: the Xcode platform's Developer
      // directories through mac_platform_path (a constant of @macos_sdk),
      // read from a local. GN hands compiles `-I` for include_dirs and the
      // cflags; links get lib_dirs as `-L` and framework_dirs as `-F` among
      // the ldflags. Bazel's `includes` name directories of the tree alone,
      // so the include directory is a compile flag -- and the two compile
      // flags of the platform path (`-F.../Developer/Library/Frameworks`,
      // `-I.../Developer/usr/lib`) become a dependency on @macos_sdk's
      // `:macos_developer` (the same flags on views of the directories,
      // exec-root paths, the directories as inputs, so that a worker can
      // compile): on the targets that list the config (inlined, publicly
      // or privately), forwarded to the dependents of a public listing; a
      // Swift module keeps them as swiftflags, and the tag that keeps its
      // compile on the Mac; the link flags sit on the config's library and
      // on whatever inlines it.
      const commonGn = r'''
config("test_config") {
  _platform_path = mac_platform_path
  cflags = [
    "-fvisibility=default",
    "-F$_platform_path/Developer/Library/Frameworks",
  ]
  swiftflags = [ "-F$_platform_path/Developer/Library/Frameworks" ]
  include_dirs = [ "$_platform_path/Developer/usr/lib" ]
  framework_dirs = [ "$_platform_path/Developer/Library/Frameworks" ]
  lib_dirs = [ "$_platform_path/Developer/usr/lib" ]
}
source_set("helper") {
  sources = [ "helper.cc" ]
  public_configs = [ ":test_config" ]
}
source_set("utils_swift") {
  testonly = true
  public_configs = [ ":test_config" ]
  sources = [ "utils.swift" ]
}
executable("common_unittests") {
  testonly = true
  sources = [ "common_unittests.cc" ]
  configs += [ ":test_config" ]
  deps = [ ":helper" ]
}
''';
      final String output = await convert(commonGn);
      expect(output, contains('load("@macos_sdk//:sdk.bzl", "MACOS_PLATFORM_PATH")'));
      // The config's library: the link flags; the compile flags are the
      // listing targets'.
      expect(
        output,
        contains(
          'cc_library(\n'
          '    name = "test_config",\n'
          '    linkopts = [\n'
          '        "-F" + MACOS_PLATFORM_PATH + "/Developer/Library/Frameworks",\n'
          '        "-L" + MACOS_PLATFORM_PATH + "/Developer/usr/lib",\n'
          '    ],\n'
          ')\n',
        ),
      );
      // A public listing: the flags inlined, the library a dependency, the
      // platform's Developer directories a dependency in place of their two
      // compile flags (no tag: the compile may run on a worker, which has
      // the views as inputs).
      expect(
        output,
        contains(
          '    name = "helper",\n'
          '    srcs = ["helper.cc"],\n'
          '    copts = CHROMIUM_CODE_COPTS + ["-fvisibility=default"],\n'
          '    local_defines = FLUTTER_LOCAL_DEFINES,\n'
          '    deps = [\n'
          '        ":test_config",\n'
          '        "//engine/src:include_root",\n'
          '        "@macos_sdk//:macos_developer",\n'
          '    ],\n',
        ),
      );
      // The config's own library reads nothing: no tag.
      expect(
        output,
        contains(
          '    name = "test_config",\n'
          '    linkopts = [\n'
          '        "-F" + MACOS_PLATFORM_PATH + "/Developer/Library/Frameworks",\n'
          '        "-L" + MACOS_PLATFORM_PATH + "/Developer/usr/lib",\n'
          '    ],\n'
          ')\n',
        ),
      );
      // A private listing inlines everything: the compile flags (the
      // platform's as the dependency), the link flags.
      expect(
        output,
        contains(
          '    name = "common_unittests",\n'
          '    size = "small",\n'
          '    srcs = ["common_unittests.cc"],\n'
          '    copts = CHROMIUM_CODE_COPTS + ["-fvisibility=default"],\n'
          '    linkopts = [\n'
          '        "-F" + MACOS_PLATFORM_PATH + "/Developer/Library/Frameworks",\n'
          '        "-L" + MACOS_PLATFORM_PATH + "/Developer/usr/lib",\n'
          '    ],\n'
          '    local_defines = FLUTTER_LOCAL_DEFINES,\n'
          '    deps = [\n'
          '        ":helper",\n'
          '        "//engine/src:include_root",\n'
          '        "@macos_sdk//:macos_developer",\n'
          '    ],\n',
        ),
      );
      // A Swift module: the swiftflags and the include directory as -I
      // (GN's swift tool takes {{include_dirs}}), the link flags; it keeps
      // the flags around the constant (the swift rules take no CcInfo for
      // `-F`) and so the tag that keeps its compile on the Mac.
      expect(
        output,
        contains(
          '    name = "utils_swift",\n'
          '    testonly = True,\n'
          '    srcs = ["utils.swift"],\n'
          '    linkopts = [\n'
          '        "-F" + MACOS_PLATFORM_PATH + "/Developer/Library/Frameworks",\n'
          '        "-L" + MACOS_PLATFORM_PATH + "/Developer/usr/lib",\n'
          '    ],\n'
          '    swiftflags = [\n'
          '        "-F" + MACOS_PLATFORM_PATH + "/Developer/Library/Frameworks",\n'
          '        "-I" + MACOS_PLATFORM_PATH + "/Developer/usr/lib",\n'
          '    ],\n'
          '    tags = ["no-remote-exec"],\n',
        ),
      );
      // A dependent of the public listing, in another file: the compile
      // flags forwarded through the resolver, the expression among them.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/common/BUILD.gn': commonGn,
        'flutter/example/BUILD.gn': '''
executable("other_unittests") {
  testonly = true
  sources = [ "other_unittests.cc" ]
  deps = [ "//flutter/common:helper" ]
}
''',
      });
      final String user = emitBuildFile(
        evaluateIn(tree, '//flutter/example/BUILD.gn'),
        gnPackage: '//flutter/example',
        tree: tree,
      );
      expect(
        user,
        contains(
          '    copts = CHROMIUM_CODE_COPTS + [\n'
          '        "-fvisibility=default",  # from //flutter/common:helper\n'
          '    ],\n',
        ),
      );
      expect(
        user,
        contains('        "@macos_sdk//:macos_developer",  # from //flutter/common:helper\n'),
      );
      expect(user, isNot(contains('no-remote-exec')));
      // A framework directory of the tree waits for a rule that takes the
      // bundle as a link input.
      await expectLater(
        convert(r'''
config("c") {
  framework_dirs = [ "$root_out_dir" ]
}
'''),
        throwsGnError(line: 2, message: 'framework_dirs names'),
      );
    });

    test(
      'a Swift Testing suite: the config with the rebased platform path, the Swift executable',
      () async {
        // darwin/common's swift_testing_config rebases the platform's
        // Frameworks directory against root_out_dir for a -F and an rpath
        // relative to the executable: a directory outside the tree is itself
        // wherever it is named, so the -F takes the constant and the rpath
        // drops its `@executable_path/` (GN's executable sat in the directory
        // the path was rebased against). An executable of Swift sources is a
        // flutter_swift_library the cc_test links, with the module named after
        // GN's target, the Swift side of its configs and its dependencies.
        const commonGn = r'''
config("test_config") {
  _platform_path = mac_platform_path
  swiftflags = [ "-F$_platform_path/Developer/Library/Frameworks" ]
  include_dirs = [ "$_platform_path/Developer/usr/lib" ]
}
config("swift_testing_config") {
  _platform_path = mac_platform_path
  _platform_framework_path =
      rebase_path("$_platform_path/Developer/Library/Frameworks", root_out_dir)
  ldflags = [
    "-F$_platform_framework_path",
    "-Wl,-rpath,@executable_path/$_platform_framework_path",
  ]
  frameworks = [ "Testing.framework" ]
}
source_set("swift_testing_main") {
  testonly = true
  public_configs = [ ":test_config", ":swift_testing_config" ]
  sources = [ "SwiftTestingMain.swift" ]
}
executable("common_swift_unittests") {
  testonly = true
  public_configs = [ ":test_config", ":swift_testing_config" ]
  sources = [ "LoggerTests.swift" ]
  deps = [ ":swift_testing_main" ]
}
''';
        final String output = await convert(commonGn, gnPackage: '//flutter/common');
        // The framework stays with the config's library, for every link
        // that reaches it, as GN's `frameworks` travel; the ldflags are a
        // library of their own, for the links GN gives them to.
        expect(
          output,
          contains(
            'cc_library(\n'
            '    name = "swift_testing_config",\n'
            '    linkopts = [\n'
            '        "-framework",\n'
            '        "Testing",\n'
            '    ],\n'
            ')\n'
            '\n'
            'cc_library(\n'
            '    name = "swift_testing_config_ldflags",\n'
            '    linkopts = [\n'
            '        "-F" + MACOS_PLATFORM_PATH + "/Developer/Library/Frameworks",\n'
            '        "-Wl,-rpath," + MACOS_PLATFORM_PATH + "/Developer/Library/Frameworks",\n'
            '    ],\n'
            ')\n',
          ),
        );
        // A module links nothing: the framework goes to whatever links it,
        // the ldflags do not.
        expect(
          output,
          contains(
            '    name = "swift_testing_main",\n'
            '    testonly = True,\n'
            '    srcs = ["SwiftTestingMain.swift"],\n'
            '    linkopts = [\n'
            '        "-framework",\n'
            '        "Testing",\n'
            '    ],\n'
            '    swiftflags = [\n',
          ),
        );
        expect(
          output,
          contains(
            'flutter_swift_library(\n'
            '    name = "common_swift_unittests_swift",\n'
            '    testonly = True,\n'
            '    srcs = ["LoggerTests.swift"],\n'
            '    module_name = "common_swift_unittests",\n'
            '    swiftflags = [\n'
            '        "-F" + MACOS_PLATFORM_PATH + "/Developer/Library/Frameworks",\n'
            '        "-I" + MACOS_PLATFORM_PATH + "/Developer/usr/lib",\n'
            '    ],\n'
            '    tags = ["no-remote-exec"],\n'
            '    target_compatible_with = select({\n'
            '        "@platforms//os:ios": [],\n'
            '        "@platforms//os:macos": [],\n'
            '        "//conditions:default": ["@platforms//:incompatible"],\n'
            '    }),\n'
            '    deps = [\n'
            '        ":swift_testing_config",\n'
            '        ":swift_testing_config_ldflags",\n'
            '        ":swift_testing_main",\n'
            '        ":test_config",\n'
            '        "//engine/src:include_root",\n'
            '    ],\n'
            ')\n',
          ),
        );
        expect(
          output,
          contains(
            'cc_test(\n'
            '    name = "common_swift_unittests",\n'
            '    size = "small",\n',
          ),
        );
        expect(output, contains('        ":common_swift_unittests_swift",\n'));
        expect(output, isNot(contains('textual_hdrs')));
        // The same configs listed by a suite of another file: a dependency on
        // each config's library and on the ldflags library of the one that
        // has ldflags, the flags inlined, the nested `:config` of the remote
        // file resolved in its own package.
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/common/BUILD.gn': commonGn,
          'flutter/example/BUILD.gn': '''
executable("other_swift_unittests") {
  testonly = true
  public_configs = [
    "//flutter/common:test_config",
    "//flutter/common:swift_testing_config",
  ]
  sources = [ "OtherTests.swift" ]
  deps = [ "//flutter/common:swift_testing_main" ]
}
''',
        });
        final String user = emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          tree: tree,
        );
        expect(
          user,
          contains(
            '    deps = [\n'
            '        "//engine/src:include_root",\n'
            '        "//engine/src/flutter/common:swift_testing_config",\n'
            '        "//engine/src/flutter/common:swift_testing_config_ldflags",\n'
            '        "//engine/src/flutter/common:swift_testing_main",\n'
            '        "//engine/src/flutter/common:test_config",\n'
            '    ],\n',
          ),
        );
        expect(user, contains('    module_name = "other_swift_unittests",\n'));
        expect(
          user,
          contains('        "-I" + MACOS_PLATFORM_PATH + "/Developer/usr/lib",\n    ],\n'),
        );
      },
    );

    test("a framework's umbrella-import check is a framework_module_check", () async {
      // The macOS shell's _generate_symlinks_and_verify_framework_module: a
      // shared library of one Objective-C file linked against the bundle
      // assembled in the build directory, found through -F$root_out_dir --
      // a directory no cc rule can name; the rule assembles the bundle the
      // deps place and sets the search path itself, so the flag goes and
      // the rest of the flags stay. Its one file is first-party code, as
      // any target's that keeps chromium_code: the warning set with -Werror
      // and the config's defines, so that a warning in a header the
      // umbrella imports fails the check as it fails GN's.
      final String output = await convert(r'''
copy("copy_headers") {
  sources = [ "Foo.h" ]
  outputs = [ "$root_out_dir/Foo.framework/Headers/{{source_file_part}}" ]
}
shared_library("verify_framework_module") {
  framework_search_path = rebase_path("$root_out_dir")
  visibility = [ ":*" ]
  cflags_objc = [ "-F$framework_search_path" ]
  ldflags = [
    "-F$framework_search_path",
    "-fapplication-extension",
    "-Xlinker",
    "-fatal_warnings",
  ]
  frameworks = [ "Foo.framework" ]
  sources = [ "UmbrellaImportTests.m" ]
  deps = [ ":copy_headers" ]
}
''');
      expect(
        output,
        contains(
          'framework_module_check(\n'
          '    name = "verify_framework_module",\n'
          '    srcs = ["UmbrellaImportTests.m"],\n'
          '    copts = CHROMIUM_CODE_COPTS,\n'
          '    framework = "Foo.framework",\n'
          '    linkopts = [\n'
          '        "-fapplication-extension",\n'
          '        "-Xlinker",\n'
          '        "-fatal_warnings",\n'
          '    ],\n'
          '    local_defines = FLUTTER_LOCAL_DEFINES,\n'
          '    deps = [":copy_headers"],\n'
          ')\n',
        ),
      );
      expect(output, contains('load("//build_defs/dist:framework.bzl", "framework_module_check")'));
      expect(
        output,
        isNot(contains('flutter_shared_library(\n    name = "verify_framework_module"')),
      );
    });

    test('a complete static library is an archive, or the library its dependents link', () async {
      // The Impeller SDK's libimpeller.a is an artifact (cc_static_library,
      // named after output_name with GN's name an alias); OCMock's `ocmock`
      // is what the Objective-C suites list in deps, which no cc rule could
      // do with the archive: a cc_library of its dependencies
      // (linkedStaticLibraries). OCMock's source_set removes the toolchain's
      // hidden visibility (a default config) and the warning set.
      const gn = '''
config("ocmock_config") {
  include_dirs = [ "Source" ]
}
source_set("ocmock_src") {
  configs -= [
    "//build/config/compiler:chromium_code",
    "//build/config/gcc:symbol_visibility_hidden",
    "//build/config:symbol_visibility_hidden",
  ]
  all_dependent_configs = [ ":ocmock_config" ]
  cflags = [ "-fvisibility=default" ]
  sources = [ "Source/OCMock/OCMockObject.m" ]
  frameworks = [ "Foundation.framework" ]
}
static_library("ocmock") {
  complete_static_lib = true
  public_deps = [ ":ocmock_src" ]
}
static_library("libimpeller") {
  complete_static_lib = true
  output_name = "impeller"
  deps = [ ":ocmock_src" ]
}
''';
      final String output = await convert(gn, linkedStaticLibraries: <String>{'ocmock'});
      expect(
        output,
        contains(
          'cc_library(\n'
          '    name = "ocmock",\n'
          '    deps = [":ocmock_src"],\n'
          ')\n',
        ),
      );
      expect(
        output,
        contains(
          'cc_static_library(\n'
          '    name = "impeller",\n'
          '    deps = [":ocmock_src"],\n'
          ')\n'
          '\n'
          'alias(\n'
          '    name = "libimpeller",\n'
          '    actual = ":impeller",\n'
          ')\n',
        ),
      );
      expect(
        output,
        contains(
          '        "-fvisibility=default",  # configs -= //build/config/gcc:symbol_visibility_hidden\n'
          '        "-U_LIBCPP_DISABLE_VISIBILITY_ANNOTATIONS",  # configs -= //build/config/gcc:symbol_visibility_hidden\n',
        ),
      );
      // Without the manifest's word, the archive.
      expect(await convert(gn), contains('cc_static_library(\n    name = "ocmock",\n'));
      await expectLater(
        convert(gn, linkedStaticLibraries: <String>{'ocmock_src'}),
        throwsGnError(line: 0, message: 'linkedStaticLibraries names ocmock_src'),
      );
    });

    test('Objective-C sources under is_mac make a macOS library', () async {
      // fml: .mm under is_mac || is_ios (is_ios a constant), with
      // config.gni's macOS flags; the library is compatible on macOS alone
      // and the C++ library links it there.
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (is_mac) {
    sources += [ "b.mm" ]
    cflags_objcc = flutter_cflags_objcc
  }
}
''', assumptions: generationAssumptions());
      expect(
        output,
        contains(
          'flutter_objc_library(\n'
          '    name = "x_objc",\n'
          '    srcs = select({\n'
          '        "@platforms//os:macos": [\n'
          '            "b.mm",  # is_mac\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n'
          '    copts = CHROMIUM_CODE_COPTS + select({\n'
          '        "@platforms//os:macos": MACOS_CFLAGS_OBJC,\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(
        output,
        contains(
          '    target_compatible_with = select({\n'
          '        "@platforms//os:macos": [],\n'
          '        "//conditions:default": ["@platforms//:incompatible"],\n'
          '    }),\n',
        ),
      );
      expect(
        output,
        contains(
          '    deps = ["//engine/src:include_root"] + select({\n'
          '        "@platforms//os:macos": [":x_objc"],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
    });

    test("a target's own Objective-C flags reach its library, the macOS list on a Mac", () {
      // shell/gpu's gpu_surface_metal: under shell_enable_metal (macOS or
      // iOS) with config.gni's flags unconditionally -- a target's own
      // flags, which the emitter keeps apart from the conditional ones
      // (ownFlags) and the companion lost (found on the Mac, 10-27: no
      // -fobjc-arc). The constant is the macOS list under is_mac and the
      // other elsewhere, since the target's condition names no platform.
      final GnSourceTree tree = sourceTree(<String, String>{
        'known/config.gni': '',
        'flutter/x/BUILD.gn': '''
import("//known/config.gni")
if (shell_enable_metal) {
  source_set("gpu_surface_metal") {
    cflags_objc = flutter_cflags_objc
    cflags_objcc = flutter_cflags_objcc
    sources = [ "a.cc", "b.mm" ]
  }
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/x/BUILD.gn', assumptions: generationAssumptions()),
        gnPackage: '//flutter/x',
      );
      expect(
        output,
        contains(
          'flutter_objc_library(\n'
          '    name = "gpu_surface_metal_objc",\n'
          '    srcs = ["b.mm"],\n'
          '    copts = CHROMIUM_CODE_COPTS + select({\n'
          '        "@platforms//os:macos": MACOS_CFLAGS_OBJC,\n'
          '        "//conditions:default": [],\n'
          '    }) + select({\n'
          '        "@platforms//os:macos": [],\n'
          '        "//conditions:default": FLUTTER_CFLAGS_OBJC,\n'
          '    }),\n',
        ),
      );
    });

    test("a test's Objective-C sources make a testonly, alwayslink library", () async {
      // fml_unittests: its .mm hold gtest registrations nothing refers to
      // (GN links the executable's objects whole) and depend on testonly
      // fixtures, which Bazel's test rule may and a plain library may not
      // (found on the Mac, 10-27).
      final String output = await convert('''
import("//flutter/testing/testing.gni")
executable("x_unittests") {
  testonly = true
  sources = [ "a_unittests.cc" ]
  if (is_mac) {
    sources += [ "b_unittests.mm" ]
  }
  deps = [ "//flutter/testing" ]
}
''', assumptions: generationAssumptions());
      expect(
        output,
        contains(
          'flutter_objc_library(\n'
          '    name = "x_unittests_objc",\n'
          '    testonly = True,\n'
          '    srcs = select({\n'
          '        "@platforms//os:macos": [\n'
          '            "b_unittests.mm",  # is_mac\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(
        output,
        contains('    alwayslink = True,\n)\n\ncc_test(\n    name = "x_unittests",\n'),
      );
    });

    test('a file a compile reads beyond GN sources is a source of the rule', () async {
      // darwin/common's Objective-C suite includes the iOS embedding's task
      // queue header, which no target of a macOS build owns: GN's check
      // passes over it (listed in GN's sources it would be the suite's own,
      // an error for the iOS targets that include it), a
      // sandboxed compile must be given it. The manifest's extraSources
      // puts it in the rule's srcs, and in the Objective-C companion's hdrs
      // as a binary's headers go.
      const gn = '''
import("//flutter/testing/testing.gni")
executable("x_unittests") {
  testonly = true
  sources = [ "a_unittests.cc", "a_utils.h" ]
  if (is_mac) {
    sources += [ "b_unittests.mm" ]
  }
  deps = [ "//flutter/testing" ]
}
''';
      final String output = await convert(
        gn,
        assumptions: generationAssumptions(),
        extraSources: <String, List<String>>{
          'x_unittests': <String>[
            '//engine/src/flutter/shell/platform/darwin/ios:flutter_task_queue_dispatch.h',
            'c_utils.h',
          ],
        },
      );
      expect(
        output,
        contains(
          'cc_test(\n'
          '    name = "x_unittests",\n'
          '    size = "small",\n'
          '    srcs = [\n'
          '        "a_unittests.cc",\n'
          '        "a_utils.h",\n'
          '        "c_utils.h",\n'
          '        "//engine/src/flutter/shell/platform/darwin/ios:flutter_task_queue_dispatch.h",\n'
          '    ],\n',
        ),
      );
      expect(
        output,
        contains(
          '    name = "x_unittests_objc",\n'
          '    testonly = True,\n'
          '    srcs = select({\n'
          '        "@platforms//os:macos": [\n'
          '            "b_unittests.mm",  # is_mac\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n'
          '    hdrs = [\n'
          '        "a_utils.h",\n'
          '        "c_utils.h",\n'
          '        "//engine/src/flutter/shell/platform/darwin/ios:flutter_task_queue_dispatch.h",\n'
          '    ],\n',
        ),
      );
      // The name must be a target of the file.
      await expectLater(
        convert(
          gn,
          assumptions: generationAssumptions(),
          extraSources: <String, List<String>>{
            'y_unittests': <String>['c_utils.h'],
          },
        ),
        throwsGnError(line: 0, message: 'extraSources names y_unittests'),
      );
    });

    test('a file one platform alone reads is listed under its condition', () async {
      // On Windows, fml's headers include platform/win/windows_shim.h, which
      // no GN target lists. The manifest's extraSourcesWhen lists it where
      // is_win holds, beside the headers GN lists there, and nowhere else:
      // among a library's headers, among a binary's sources.
      const gn = '''
source_set("x") {
  sources = [ "a.cc", "a.h" ]
  if (is_win) {
    sources += [ "a_win.cc", "a_win.h" ]
  }
}
executable("x_tool") {
  sources = [ "m.cc" ]
  deps = [ ":x" ]
}
''';
      final Assumptions reached = generationAssumptions().without(const <String>{'is_win'});
      final String output = await convert(
        gn,
        assumptions: reached,
        extraSourcesWhen: <String, Map<String, List<String>>>{
          'x': <String, List<String>>{
            'is_win': <String>['shim_win.h'],
          },
          'x_tool': <String, List<String>>{
            'is_win': <String>['m_win.h'],
          },
        },
      );
      expect(
        output,
        contains(
          '    hdrs = ["a.h"] + select({\n'
          '        "@platforms//os:windows": [\n'
          '            "a_win.h",  # is_win\n'
          '            "shim_win.h",  # is_win\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(
        output,
        contains(
          '    srcs = ["m.cc"] + select({\n'
          '        "@platforms//os:windows": [\n'
          '            "m_win.h",  # is_win\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(output, isNot(contains('"shim_win.h",\n')));
      // The name must be a target of the file.
      await expectLater(
        convert(
          gn,
          assumptions: reached,
          extraSourcesWhen: <String, Map<String, List<String>>>{
            'y': <String, List<String>>{
              'is_win': <String>['shim_win.h'],
            },
          },
        ),
        throwsGnError(line: 0, message: 'extraSourcesWhen names y, which is not a target'),
      );
      // The variable must be a condition of the file: where the evaluation
      // has a value for it (is_win in a file the Windows port has not
      // reached), the entry would say always or never.
      await expectLater(
        convert(
          gn,
          assumptions: generationAssumptions(),
          extraSourcesWhen: <String, Map<String, List<String>>>{
            'x': <String, List<String>>{
              'is_win': <String>['shim_win.h'],
            },
          },
        ),
        throwsGnError(line: 0, message: 'extraSourcesWhen names is_win'),
      );
    });

    test("a shared library's dependents get its interface through the import", () async {
      // GN hands a dependent of a shared_library the library's public_deps,
      // its public_configs and the all-dependent configs that reach it
      // (ocmock_src's Source include directory through ocmock_shared); a
      // compiled dependent links the dylib through the macro's
      // `<name>_import`, a cc_library over the cc_import carrying those as
      // `interface_deps`. The manifest's interfaceDeps adds what GN's check
      // does not follow (a library of the headers the include directory
      // finds).
      const gn = '''
config("src_config") {
  include_dirs = [ "Source" ]
}
config("lib_config") {
  defines = [ "LIB_PUBLIC" ]
}
source_set("src") {
  sources = [ "Source/a.h", "Source/a.mm" ]
  all_dependent_configs = [ ":src_config" ]
}
source_set("pub") {
  sources = [ "pub.h", "pub.cc" ]
}
source_set("priv") {
  sources = [ "priv.h", "priv.cc" ]
}
shared_library("lib") {
  deps = [ ":priv", ":src" ]
  public_deps = [ ":pub" ]
  public_configs = [ ":lib_config" ]
}
executable("user") {
  sources = [ "user.cc" ]
  deps = [ ":lib" ]
}
''';
      final String output = await convert(
        gn,
        assumptions: generationAssumptions(),
        interfaceDeps: <String, List<String>>{
          'lib': <String>['//engine/src/flutter/example:lib_headers'],
        },
      );
      expect(
        output,
        contains(
          'flutter_shared_library(\n'
          '    name = "lib",\n'
          '    interface_deps = [\n'
          '        ":lib_config",\n'
          '        ":lib_headers",\n'
          '        ":pub",\n'
          '        ":src_config",\n'
          '    ],\n'
          // GN's file for a library named `lib` is lib.so: the prefix is
          // there already.
          '    output_name = "",\n',
        ),
      );
      // The dependent links the import, not the binary.
      expect(output, contains('    deps = [\n        ":lib_import",\n'));
      expect(output, isNot(contains('":priv",\n        ":src_config"')));
      // The name must be a shared library of the file.
      await expectLater(
        convert(
          gn,
          assumptions: generationAssumptions(),
          interfaceDeps: <String, List<String>>{
            'pub': <String>['//engine/src/flutter/example:lib_headers'],
          },
        ),
        throwsGnError(line: 0, message: 'interfaceDeps names pub'),
      );
    });

    test('an argument the macro applies under a predicate loses that condition', () async {
      // impeller/fixtures: gles_exclusions under impeller_enable_opengles,
      // which impeller_shaders asks `in` of, and applies to the GLES backend
      // alone -- a list, not a select().
      final String output = await convert(
        '''
import("//flutter/impeller/tools/impeller.gni")
impeller_shaders("fixtures") {
  name = "fixtures"
  shaders = [ "a.frag", "b.comp" ]
  if (impeller_enable_opengles) {
    gles_exclusions = [ "b.comp" ]
  }
}
''',
        gnPackage: '//flutter/impeller/fixtures',
        assumptions: Assumptions(const <String, GnValue>{}),
        templates: <String>{'impeller_shaders'},
      );
      expect(
        output,
        contains(
          '    gles_exclusions = [\n        "b.comp",  # impeller_enable_opengles\n    ],\n',
        ),
      );
      expect(output, isNot(contains('gles_exclusions = select')));
    });

    test('a dependency listed outright is not listed again under a condition', () async {
      // impeller_unittests: geometry_unittests in deps and again under
      // impeller_supports_rendering; GN's deps are a set, Bazel rejects the
      // duplicate the select() would make.
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  deps = [ "//flutter/fml" ]
  if (is_wasm) {
    deps += [ "//flutter/fml", "//flutter/testing" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains(
          '    deps = [\n'
          '        "//engine/src:include_root",\n'
          '        "//engine/src/flutter/fml",\n'
          '    ] + select({\n'
          '        "@platforms//os:emscripten": [\n'
          '            "//engine/src/flutter/testing",  # is_wasm\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
    });

    test('a dependency listed under two overlapping conditions is listed once, under their disjunction', () async {
      // display_list/testing's surface provider: metal_screenshot under
      // is_mac and again under `(is_mac || is_ios) && impeller_enable_metal`.
      // A Mac with Metal matches both branches, and Bazel rejects the
      // duplicate; the two conditions exclude each other nowhere, so the
      // item goes under `is_mac || (is_ios && impeller_enable_metal)`: the
      // macOS key beside the conjunction's group. A copy under an exclusive
      // condition (is_ios beside is_mac) stays in its own select().
      final String output = await convert('''
import("//flutter/impeller/tools/impeller.gni")
source_set("x") {
  sources = [ "a.cc" ]
  deps = [ "//flutter/fml" ]
  if (is_mac) {
    deps += [ "//flutter/testing:metal" ]
  }
  if (is_mac || is_ios) {
    if (impeller_enable_metal) {
      deps += [ "//flutter/testing:metal" ]
    }
  }
  if (is_ios) {
    deps += [ "//flutter/testing:skia" ]
  }
  if (is_mac) {
    deps += [ "//flutter/testing:skia" ]
  }
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains(
          '    ] + select({\n'
          '        ":when_is_ios_and_impeller_enable_metal": [\n'
          '            "//engine/src/flutter/testing:metal",  # is_mac || is_ios && impeller_enable_metal\n'
          '        ],\n'
          '        "@platforms//os:macos": [\n'
          '            "//engine/src/flutter/testing:metal",  # is_mac || is_ios && impeller_enable_metal\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }) + select({\n'
          '        "@platforms//os:ios": [\n'
          '            "//engine/src/flutter/testing:skia",  # is_ios\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }) + select({\n'
          '        "@platforms//os:macos": [\n'
          '            "//engine/src/flutter/testing:skia",  # is_mac\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(output, contains('name = "when_is_ios_and_impeller_enable_metal"'));
    });

    test("an ordered attribute keeps GN's interleaving of conditional appends", () async {
      // impeller_public_config's defines: IMPELLER_DEBUG under the runtime
      // mode first, the rest after -- the compiler reads defines, copts and
      // include directories in order, so the select() sits where GN's append
      // was. deps, which buildifier sorts, keep the two-part layout.
      final String output = await convert('''
config("x") {
  defines = []
  if (flutter_runtime_mode == "debug") {
    defines += [ "A_DEBUG=1" ]
  }
  defines += [ "B=1" ]
  if (is_wasm) {
    defines += [ "C_WASM=1" ]
  }
  defines += [ "D=1" ]
}
''', assumptions: Assumptions(const <String, GnValue>{}));
      expect(
        output,
        contains(
          '    defines = select({\n'
          '        "//engine/src/flutter/common:runtime_mode_debug": [\n'
          '            "A_DEBUG=1",  # flutter_runtime_mode == "debug"\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }) + ["B=1"] + select({\n'
          '        "@platforms//os:emscripten": [\n'
          '            "C_WASM=1",  # is_wasm\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }) + ["D=1"],\n',
        ),
      );
    });

    test('renders a scalar with several cases as select()', () async {
      // metal_version as impeller/renderer writes it (an else-if chain over
      // the OS predicates, undefined elsewhere); vulkan_language_version
      // written once under a condition; testonly with a default.
      final String output = await convert(
        '''
impeller_shaders("entity_shaders") {
  name = "entity"
  testonly = true
  if (is_win) {
    testonly = false
  }
  if (is_ios) {
    metal_version = "2.4"
  } else if (is_mac) {
    metal_version = "2.1"
  }
  if (slimpeller) {
    vulkan_language_version = 130
  }
  shaders = [ "shaders/solid_fill.vert" ]
}
source_set("x") {
  sources = [ "x.cc" ]
  if (is_win) {
    sources += [ "win.cc" ]
  } else if (is_mac) {
    sources += [ "mac.cc" ]
  } else {
    sources += [ "posix.cc" ]
  }
}
''',
        templates: <String>{'impeller_shaders'},
        assumptions: Assumptions(const <String, GnValue>{}),
      );
      expect(
        output,
        contains('''
impeller_shaders(
    name = "entity_shaders",
    testonly = select({
        "@platforms//os:windows": False,
        "//conditions:default": True,
    }),
    library_name = "entity",
    metal_version = select({
        "@platforms//os:ios": "2.4",
        "@platforms//os:macos": "2.1",
        "//conditions:default": None,
    }),
    shaders = ["shaders/solid_fill.vert"],
    vulkan_language_version = select({
        "//engine/src/flutter/common:slimpeller_enabled": 130,
        "//conditions:default": None,
    }),
)
'''),
      );
      // The else-if chain's branches key on their own OS; the final else
      // (neither) empties both keys and keeps the branch as the default.
      expect(
        output,
        contains('''
    srcs = ["x.cc"] + select({
        "@platforms//os:windows": [
            "win.cc",  # is_win
        ],
        "//conditions:default": [],
    }) + select({
        "@platforms//os:macos": [
            "mac.cc",  # !(is_win) && is_mac
        ],
        "//conditions:default": [],
    }) + select({
        "@platforms//os:windows": [],
        "@platforms//os:macos": [],
        "//conditions:default": [
            "posix.cc",  # !(is_win) && !(is_mac)
        ],
    }),
'''),
      );
    });

    test('rejects scalar cases a select() cannot hold', () async {
      // A value under a conjunction keys a config_setting_group when every
      // term has a setting (`!is_win && slimpeller`). Two shapes have no
      // select(): a negated case whose complement overlaps another case
      // (`!is_win` then `!slimpeller`: unset where slimpeller holds and
      // is_win does, which no key can say beside the group's value), and a
      // denied flag inside a conjunction when the flag has no complement
      // setting (`!impeller_enable_vulkan`; slimpeller has one). A name that
      // varies no target can have.
      final String grouped = await convert(
        '''
impeller_shaders("entity_shaders") {
  name = "entity"
  if (!is_win && slimpeller) {
    metal_version = "2.1"
  }
  shaders = [ "shaders/solid_fill.vert" ]
}
''',
        templates: <String>{'impeller_shaders'},
        assumptions: Assumptions(const <String, GnValue>{}),
      );
      expect(
        grouped,
        contains('''
    metal_version = select({
        ":when_not_is_win_and_slimpeller": "2.1",
        "//conditions:default": None,
    }),
'''),
      );
      expect(
        grouped,
        contains('''
selects.config_setting_group(
    name = "when_not_is_win_and_slimpeller",
    match_all = [
        "//engine/src/flutter/build/bazel:not_win",
        "//engine/src/flutter/common:slimpeller_enabled",
    ],
)
'''),
      );
      await expectLater(
        convert(
          '''
impeller_shaders("entity_shaders") {
  name = "entity"
  if (!is_win) {
    metal_version = "2.1"
  }
  if (!slimpeller) {
    metal_version = "2.4"
  }
  shaders = [ "shaders/solid_fill.vert" ]
}
''',
          templates: <String>{'impeller_shaders'},
          assumptions: Assumptions(const <String, GnValue>{}),
        ),
        throwsGnError(line: 7, message: 'metal_version is unset where `slimpeller` holds without'),
      );
      await expectLater(
        convert(
          '''
impeller_shaders("entity_shaders") {
  name = "entity"
  if (!impeller_enable_vulkan) {
    metal_version = "2.1"
  }
  if (!is_win) {
    metal_version = "2.4"
  }
  shaders = [ "shaders/solid_fill.vert" ]
}
''',
          templates: <String>{'impeller_shaders'},
          assumptions: Assumptions(const <String, GnValue>{}),
        ),
        throwsGnError(
          line: 4,
          message: 'no config_setting holds exactly when `!impeller_enable_vulkan` does',
        ),
      );
      // A shared library's name may differ by is_win (the next test), and by
      // nothing else: the macro has a word for Windows' file alone.
      await expectLater(
        convert('''
shared_library("loader") {
  if (is_mac) {
    output_name = "vulkan.1"
  } else {
    output_name = "vulkan"
  }
  sources = [ "a.cc" ]
}
''', assumptions: Assumptions(const <String, GnValue>{})),
        throwsGnError(
          line: 3,
          message:
              'output_name of the shared library loader is converted when it is one string, '
              'or one under is_win and another off it',
        ),
      );
    });

    test("a shared library's output_name under is_win is the macro's Windows name", () async {
      // impeller/tessellator: GN's Windows tools put no `lib` before a
      // library's name, so the file says libtessellator there and
      // tessellator elsewhere, for one file name on every platform
      // (libtessellator.dll, libtessellator.so), and an archive names the
      // platform's file.
      const gn = r'''
import("//flutter/build/zip_bundle.gni")
shared_library("tessellator_shared") {
  if (is_win) {
    output_name = "libtessellator"
  } else {
    output_name = "tessellator"
  }
  sources = [ "a.cc" ]
}
zip_bundle("artifacts") {
  output = "artifacts.zip"
  if (is_win) {
    library = "libtessellator.dll"
  } else {
    library = "libtessellator.so"
  }
  files = [
    {
      source = "$root_build_dir/$library"
      destination = library
    },
  ]
  deps = [ ":tessellator_shared" ]
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      final String output = await convert(gn, assumptions: open, templates: <String>{'zip_bundle'});
      expect(
        output,
        contains(
          '    output_name = "tessellator",\n'
          '    windows_output_name = "libtessellator",\n',
        ),
      );
      expect(
        output,
        contains(
          '    files = select({\n'
          '        "@platforms//os:windows": {"libtessellator.dll": ":tessellator_shared"},\n'
          '        "//conditions:default": {"libtessellator.so": ":tessellator_shared"},\n'
          '    }),\n',
        ),
      );
      // Where Windows is ruled out there is the one name, and the one file.
      final String closed = await convert(gn, templates: <String>{'zip_bundle'});
      expect(closed, contains('    output_name = "tessellator",\n'));
      expect(closed, isNot(contains('windows_output_name')));
      expect(closed, contains('    files = {"libtessellator.so": ":tessellator_shared"},\n'));
    });

    test('a DLL has the name the GN file gives the library, whole', () async {
      // GN's Windows tools put no `lib` before a library's name and take
      // none away. ANGLE's `libEGL` is libEGL.so and libEGL.dll: the macro,
      // which adds the `lib` off Windows, is told the DLL's name. SwiftShader's
      // driver is `vk_swiftshader` under is_win and `libvk_swiftshader` off
      // it, for vk_swiftshader.dll and libvk_swiftshader.so: the macro's own
      // two names for the one output_name, and nothing more to say.
      const gn = '''
shared_library("libEGL") {
  sources = [ "a.cc" ]
}
shared_library("driver") {
  if (is_win) {
    output_name = "vk_driver"
  } else {
    output_name = "libvk_driver"
  }
  sources = [ "b.cc" ]
}
shared_library("named") {
  output_name = "libnamed"
  sources = [ "c.cc" ]
}
shared_library("plain") {
  sources = [ "d.cc" ]
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      final String output = await convert(gn, assumptions: open);
      expect(
        output,
        contains(
          '    output_name = "EGL",\n'
          '    windows_output_name = "libEGL",\n',
        ),
      );
      expect(
        output,
        contains(
          '    output_name = "vk_driver",\n'
          '    deps = [\n',
        ),
      );
      expect(
        output,
        contains(
          '    output_name = "named",\n'
          '    windows_output_name = "libnamed",\n',
        ),
      );
      expect(
        output,
        contains(
          '    output_name = "plain",\n'
          '    deps = [\n',
        ),
      );
      expect('windows_output_name'.allMatches(output), hasLength(2));
      // Where Windows is ruled out the file's branches for it are not read
      // (the driver's name would come out as the other platforms'): the
      // name there is not known, and nothing is said of it.
      final String closed = await convert(gn);
      expect(closed, contains('    output_name = "EGL",\n'));
      expect(closed, contains('    output_name = "vk_driver",\n'));
      expect(closed, isNot(contains('windows_output_name')));
    });

    test(
      "a shared library's .def and .rc under is_win are the macro's Windows attributes",
      () async {
        // SwiftShader's Vulkan driver: under is_win its sources are a module
        // definition file, which GN's link names (/DEF:), and a resource
        // script, which GN's toolchain compiles and links into the DLL.
        // Neither is a source of a compile, and cc_binary takes neither in
        // srcs: each is an attribute of the macro, which gives it to its DLL
        // alone -- so neither is under a select.
        const gn = '''
shared_library("driver") {
  sources = [ "a.cc" ]
  if (is_win) {
    sources += [
      "Driver.rc",
      "driver.def",
    ]
  }
}
''';
        final open = Assumptions(const <String, GnValue>{
          'is_android': GnBoolValue(false),
          'is_fuchsia': GnBoolValue(false),
          'is_ios': GnBoolValue(false),
          'is_mac': GnBoolValue(false),
          'is_qnx': GnBoolValue(false),
        });
        final String output = await convert(gn, assumptions: open);
        expect(
          output,
          contains(
            'flutter_shared_library(\n'
            '    name = "driver",\n'
            '    srcs = ["a.cc"],\n'
            '    copts = CHROMIUM_CODE_COPTS,\n'
            '    local_defines = FLUTTER_LOCAL_DEFINES,\n'
            '    output_name = "driver",\n'
            '    windows_def_file = "driver.def",\n'
            '    windows_resources = ["Driver.rc"],\n'
            '    deps = [\n',
          ),
        );
        // Where Windows is ruled out the two are no sources at all.
        final String closed = await convert(gn);
        expect(closed, isNot(contains('windows_')));
        expect(closed, isNot(contains('driver.def')));
        expect(closed, isNot(contains('Driver.rc')));
      },
    );

    test("a shared library's .def or .rc anywhere but under is_win is an error", () async {
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      // The macro's two attributes are its DLL's: a file every platform's
      // library would list has no place in them.
      for (final file in <String>['driver.def', 'Driver.rc']) {
        await expectLater(
          convert('''
shared_library("driver") {
  sources = [
    "a.cc",
    "$file",
  ]
}
''', assumptions: open),
          throwsGnError(
            line: 2,
            message:
                '$file of the shared library driver is converted when it is under is_win and '
                'nothing else; here it is unconditional',
          ),
          reason: file,
        );
      }
      // Under Windows and something more.
      await expectLater(
        convert('''
shared_library("driver") {
  sources = [ "a.cc" ]
  if (is_win && is_debug) {
    sources += [ "driver.def" ]
  }
}
''', assumptions: open),
        throwsGnError(
          line: 4,
          message: 'under is_win and nothing else; here it is under is_win && is_debug',
        ),
      );
      // A link names one module definition file.
      await expectLater(
        convert('''
shared_library("driver") {
  sources = [ "a.cc" ]
  if (is_win) {
    sources += [
      "driver.def",
      "more.def",
    ]
  }
}
''', assumptions: open),
        throwsGnError(
          line: 4,
          message: 'more.def is a second module definition file of the shared library driver',
        ),
      );
    });

    test('a resource script of a target that is no shared library is an error', () async {
      // GN compiles one and links the result into what the target is linked
      // into. Only flutter_shared_library has an attribute for it; as a
      // textual header of a library, which takes any file, it would vanish
      // from the build without a word.
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      for (final rule in <String>['source_set', 'static_library', 'executable']) {
        await expectLater(
          convert('''
$rule("thing") {
  sources = [ "a.cc" ]
  if (is_win) {
    sources += [ "thing.rc" ]
  }
}
''', assumptions: open),
          throwsGnError(
            line: 4,
            message:
                'thing.rc, a resource script, is among the sources of thing, which is no shared '
                'library',
          ),
          reason: rule,
        );
      }
      // Where Windows is ruled out the file is no source.
      final String closed = await convert('''
source_set("thing") {
  sources = [ "a.cc" ]
  if (is_win) {
    sources += [ "thing.rc" ]
  }
}
''');
      expect(closed, contains('    srcs = ["a.cc"],\n'));
      expect(closed, isNot(contains('thing.rc')));
    });

    // The Khronos loader's shape: under is_win an action writes the
    // resource script from a template of the tree; the library lists the
    // output among its sources and the action among its deps.
    String generatedScript(String rest, {String outputs = r'"$target_gen_dir/loader.rc"'}) =>
        'if (is_win) {\n'
        '  action("gen_rc") {\n'
        '    script = "gen.py"\n'
        '    inputs = [ "loader.rc" ]\n'
        '    outputs = [ $outputs ]\n'
        '  }\n'
        '}\n'
        '\n'
        '$rest';

    String convertWithScript(String gn, {bool windows = true}) {
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/example/gen.py': '',
        'flutter/example/loader.rc': '',
        'flutter/example/BUILD.gn': gn,
      });
      return emitBuildFile(
        evaluateIn(
          tree,
          '//flutter/example/BUILD.gn',
          assumptions: windows
              ? Assumptions(const <String, GnValue>{
                  'is_android': GnBoolValue(false),
                  'is_fuchsia': GnBoolValue(false),
                  'is_ios': GnBoolValue(false),
                  'is_mac': GnBoolValue(false),
                  'is_qnx': GnBoolValue(false),
                })
              : null,
        ),
        gnPackage: '//flutter/example',
        tree: tree,
      );
    }

    test('a resource script that an action writes is the action among windows_resources', () {
      final String gn = generatedScript(r'''
shared_library("vulkan") {
  sources = [ "a.c" ]
  deps = []
  if (is_win) {
    sources += [
      "$target_gen_dir/loader.rc",
      "vulkan-1.def",
    ]
    deps += [ ":gen_rc" ]
  }
}
''');
      final String output = convertWithScript(gn);
      // The macro's attribute takes the action, whose one output is the
      // script; the dependency on it adds nothing to a compile, and a
      // cc_binary takes no script among its srcs.
      expect(
        output,
        contains(
          '    windows_def_file = "vulkan-1.def",\n'
          '    windows_resources = [":gen_rc"],\n',
        ),
      );
      expect(output, contains('    srcs = ["a.c"],\n'));
      expect('":gen_rc"'.allMatches(output), hasLength(1));
      expect(output, contains('gn_action(\n    name = "gen_rc",\n'));
      // Where Windows is ruled out there is neither the action nor the
      // script.
      final String closed = convertWithScript(gn, windows: false);
      expect(closed, isNot(contains('gen_rc')));
      expect(closed, isNot(contains('windows_')));
    });

    test('a generated resource script anywhere else is an error', () {
      // A target that is no shared library has no attribute for it.
      expect(
        () => convertWithScript(
          generatedScript(r'''
executable("tool") {
  sources = [ "a.c" ]
  if (is_win) {
    sources += [ "$target_gen_dir/loader.rc" ]
    deps = [ ":gen_rc" ]
  }
}
'''),
        ),
        throwsGnError(
          line: 12,
          message:
              r'$root_gen_dir/flutter/example/loader.rc, a generated resource script among the '
              'sources of tool, is converted where it is the one output of an action of the '
              'same file and the target is a shared library',
        ),
      );
      // An action with a second output is not the script: the attribute
      // takes a label for one file.
      expect(
        () => convertWithScript(
          generatedScript(r'''
shared_library("vulkan") {
  sources = [ "a.c" ]
  if (is_win) {
    sources += [ "$target_gen_dir/loader.rc" ]
    deps = [ ":gen_rc" ]
  }
}
''', outputs: r'"$target_gen_dir/loader.rc", "$target_gen_dir/more.rc"'),
        ),
        throwsGnError(line: 12, message: 'a generated resource script among the sources of vulkan'),
      );
      // Under is_win and something more: the DLL's attribute has no
      // conditions.
      expect(
        () => convertWithScript(
          generatedScript(r'''
shared_library("vulkan") {
  sources = [ "a.c" ]
  if (is_win && is_debug) {
    sources += [ "$target_gen_dir/loader.rc" ]
    deps = [ ":gen_rc" ]
  }
}
'''),
        ),
        throwsGnError(
          line: 12,
          message:
              r'$root_gen_dir/flutter/example/loader.rc of the shared library vulkan is '
              'converted when it is under is_win and nothing else; here it is under is_win && '
              'is_debug',
        ),
      );
      // A dependency on the action alone: nothing takes its script, and as
      // a source of a compile Bazel would refuse it.
      for (final (String rule, String name) in <(String, String)>[
        ('source_set', 'lib'),
        ('shared_library', 'vulkan'),
      ]) {
        expect(
          () => convertWithScript(
            generatedScript('''
$rule("$name") {
  sources = [ "a.c" ]
  if (is_win) {
    deps = [ ":gen_rc" ]
  }
}
'''),
          ),
          throwsGnError(
            line: 12,
            message:
                '$name depends on :gen_rc, an action that writes resource scripts alone: '
                'converted where the target is a shared library that lists them among its sources',
          ),
          reason: rule,
        );
      }
    });

    test("removing the Windows NOMINMAX config undefines the toolchain's macro", () async {
      // //build/config/win:nominmax, a default config as :unicode is: the
      // Khronos loader removes both under is_win.
      const gn = '''
source_set("x") {
  sources = [ "a.cc" ]
  if (is_win) {
    configs -= [ "//build/config/win:nominmax" ]
  }
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      final String output = await convert(gn, assumptions: open);
      expect(
        output,
        contains(
          '    copts = CHROMIUM_CODE_COPTS + select({\n'
          '        "@platforms//os:windows": [\n'
          '            "/UNOMINMAX",  # configs -= //build/config/win:nominmax\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      final String closed = await convert(gn);
      expect(closed, isNot(contains('NOMINMAX')));
    });

    test("removing the Windows Unicode config undefines the toolchain's two macros", () async {
      // //build/config/win:unicode is a default config of a Windows build;
      // its _UNICODE and UNICODE are the Windows toolchain's, on every
      // compile. SwiftShader's templates remove the config under is_win:
      // the two are undefined again, on Windows alone.
      const gn = '''
source_set("x") {
  sources = [ "a.cc" ]
  if (is_win) {
    configs -= [ "//build/config/win:unicode" ]
  }
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      final String output = await convert(gn, assumptions: open);
      expect(
        output,
        contains(
          '    copts = CHROMIUM_CODE_COPTS + select({\n'
          '        "@platforms//os:windows": [\n'
          '            "/U_UNICODE",  # configs -= //build/config/win:unicode\n'
          '            "/UUNICODE",  # configs -= //build/config/win:unicode\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      // Where Windows is ruled out nothing removes it, and nothing is said.
      final String closed = await convert(gn);
      expect(closed, isNot(contains('UNICODE')));
      expect(closed, contains('    copts = CHROMIUM_CODE_COPTS,\n'));
    });

    test("an executable's output_name names the rule, with an alias under the target's", () async {
      // flutter_tester's template forwards output_name = target_name: the
      // file Bazel produces anyway.
      final String output = await convert('''
executable("tester") {
  output_name = "tester"
  sources = [ "a.cc" ]
}
''');
      expect(output, contains('cc_binary(\n    name = "tester",\n'));
      expect(output, isNot(contains('output_name')));
      expect(output, isNot(contains('alias(')));
      // font-subset: the target `_font-subset` produces `font-subset`, and a
      // cc_binary's file is its name.
      final String renamed = await convert('''
executable("_font-subset") {
  output_name = "font-subset"
  sources = [ "a.cc" ]
}
''');
      expect(renamed, contains('cc_binary(\n    name = "font-subset",\n'));
      expect(
        renamed,
        contains('alias(\n    name = "_font-subset",\n    actual = ":font-subset",\n)'),
      );
      expect(renamed, isNot(contains('output_name')));
      // A test the same way: the file name is what a runner pushes to a
      // device (the Android suites), GN's name the alias.
      final String test = await convert('''
executable("a_unittests") {
  testonly = true
  output_name = "a_tests"
  sources = [ "a.cc" ]
}
''');
      expect(test, contains('cc_test(\n    name = "a_tests",'));
      expect(test, contains('alias(\n    name = "a_unittests",\n    actual = ":a_tests",'));
    });

    test('keeps comments and shortens labels into the package', () async {
      final String output = await convert('''
source_set("x") {
  sources = [ "x.cc" ]

  # Why these.
  deps = [
    "//flutter/example:y",
    # The library itself.
    "//flutter/example",
    "//flutter/fml",
  ]
  if (is_linux) {
    # Linux needs this one.
    deps += [ "//flutter/example:linux" ]
  }
}
''');
      expect(
        output,
        contains('''
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    # Why these.
    deps = [
        # The library itself.
        ":example",
        # Linux needs this one.
        ":linux",  # is_linux
        ":y",
        "//engine/src:include_root",
        "//engine/src/flutter/fml",
    ],
'''),
      );
    });

    test('drops the warning set for no_chromium_code', () async {
      final String output = await convert('''
source_set("x") {
  sources = [ "x.cc" ]
  configs -= [ "//build/config/compiler:chromium_code" ]
  configs += [ "//build/config/compiler:no_chromium_code" ]
}
''');
      expect(output, contains('copts = FLUTTER_THIRD_PARTY_COPTS,'));
      expect(output, isNot(contains('FLUTTER_LOCAL_DEFINES')));
    });

    test('a target that only takes chromium_code away has no warning set', () async {
      // OCMock's ocmock_src: GN compiles it with neither chromium_code nor
      // no_chromium_code, so with no default_warning_flags and no -Werror.
      // No constant then: the toolchain's copy of the list, which is not
      // fatal, is all the target gets. Until 11-23 it got the third-party
      // set, -Werror included, which GN's command lines do not have.
      final String output = await convert('''
source_set("x") {
  sources = [ "x.cc" ]
  configs -= [ "//build/config/compiler:chromium_code" ]
  cflags = [ "-Wno-misleading-indentation" ]
}
''');
      expect(output, contains('"-Wno-misleading-indentation"'));
      expect(output, isNot(contains('_COPTS')));
      expect(output, isNot(contains('FLUTTER_LOCAL_DEFINES')));
      // The two lines of a third-party target are one trade in either order.
      final String traded = await convert('''
source_set("x") {
  sources = [ "x.cc" ]
  configs += [ "//build/config/compiler:no_chromium_code" ]
  configs -= [ "//build/config/compiler:chromium_code" ]
}
''');
      expect(traded, contains('copts = FLUTTER_THIRD_PARTY_COPTS,'));
      expect(traded, isNot(contains('FLUTTER_LOCAL_DEFINES')));
    });

    test('keeps language-specific flags apart, drops -std= and repeated files', () async {
      final String output = await convert('''
source_set("x") {
  sources = [
    "a.c",
    "b.cc",
    "shared.h",
    "shared.h",
  ]
  cflags = [
    "-std=c11",
    "-Wno-something",
  ]
  cflags_c = [ "-Wno-c-only" ]
  cflags_cc = [
    "-std=c++17",
    "-fno-rtti",
  ]
}
''');
      expect(
        output,
        contains('''
cc_library(
    name = "x",
    srcs = [
        "a.c",
        "b.cc",
    ],
    hdrs = ["shared.h"],
    conlyopts = ["-Wno-c-only"],
    copts = ["-Wno-something"] + CHROMIUM_CODE_COPTS,
    cxxopts = ["-fno-rtti"],
'''),
      );
      expect(output, isNot(contains('-std=')));
    });

    test("drops the language standard in clang-cl's spelling too", () async {
      // SPIRV-Tools' config: `-std=c++17` off Windows and `/std:c++17` on
      // it. GN's compiler config sets C++20 after either, on a target's own
      // flags and on those a config brings.
      const gn = r'''
config("internal") {
  if (!is_win) {
    cflags = [ "-std=c++17" ]
  } else {
    cflags = [
      "/std:c++17",
      "/Zc:__cplusplus",
    ]
  }
}

source_set("x") {
  sources = [ "b.cc" ]
  if (is_win) {
    cflags_cc = [ "/std:c++17" ]
  }
  configs += [ ":internal" ]
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      final String output = await convert(gn, assumptions: open);
      expect(output, contains('"/Zc:__cplusplus",'));
      expect(output, isNot(contains('std:c++17')));
      expect(output, isNot(contains('-std=')));
    });

    test('an explicit public list becomes hdrs; private configs are inlined', () async {
      final String output = await convert('''
config("private_config") {
  defines = [ "IMPLEMENTATION=1" ]
  include_dirs = [ "src" ]
  ldflags = [ "-Wl,--private" ]
}

config("public_config") {
  defines = [ "PUBLIC=1" ]
}

static_library("lib") {
  public = [ "include/lib.h" ]
  sources = [
    "src/lib.cc",
    "src/lib_priv.h",
  ]
  configs += [ ":private_config" ]
  public_configs = [ ":public_config" ]
  if (is_debug) {
    defines = [ "DEBUG_ONLY" ]
  }
}

static_library("headers_only_private_config") {
  sources = [ "src/other.h" ]
  configs += [ ":private_config" ]
}
''');
      expect(
        output,
        contains('''
cc_library(
    name = "lib",
    srcs = [
        "src/lib.cc",
        "src/lib_priv.h",
    ],
    hdrs = ["include/lib.h"],
    copts = CHROMIUM_CODE_COPTS,
    includes = ["src"],
    local_defines = FLUTTER_LOCAL_DEFINES + ["IMPLEMENTATION=1"] + select({
        "//engine/src/flutter/build/bazel:unoptimized": [
            "DEBUG_ONLY",  # is_debug
        ],
        "//conditions:default": [],
    }),
    deps = [
        ":public_config",
        "//engine/src:include_root",
    ],
)
'''),
      );
      // A headers-only target has nothing to compile the private defines
      // into; what remains of the config still applies. Not its ldflags, on
      // either library: a library links nothing, and GN hands a private
      // config's ldflags to nobody else.
      expect(
        output,
        contains('''
cc_library(
    name = "headers_only_private_config",
    hdrs = ["src/other.h"],
    includes = ["src"],
)
'''),
      );
      // The private config is still a target of its own, for anyone who
      // lists it publicly, and its ldflags a second one, for a target that
      // links.
      expect(
        output,
        contains('cc_library(\n    name = "private_config",\n    defines = ["IMPLEMENTATION=1"],'),
      );
      expect(
        output,
        contains(
          'cc_library(\n'
          '    name = "private_config_ldflags",\n'
          '    linkopts = ["-Wl,--private"],\n'
          ')\n',
        ),
      );
    });

    test("a config's ldflags reach the links GN gives them to, and no others", () {
      // GN gives a config's ldflags to the link of the target the config
      // applies to. On a source_set they do nothing; a public config's reach
      // the direct dependents and whoever a public_deps chain hands the
      // config to; an all_dependent_config's reach every dependent. Bazel
      // hands a library's linkopts to everything that links it, so the
      // ldflags are a library of their own, `<config>_ldflags`, which only
      // those targets depend on (SwiftShader's WSI links Metal weakly in a
      // public config: its driver does, and flutter_tester, which reaches
      // WSI through a static library, does not).
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/lib/BUILD.gn': '''
config("link_config") {
  defines = [ "WITH_LINK=1" ]
  ldflags = [ "-Wl,--flag" ]
}

config("outer_config") {
  configs = [ ":link_config" ]
}

source_set("leaf") {
  sources = [ "leaf.cc" ]
  public_configs = [ ":link_config" ]
}

source_set("through_private") {
  sources = [ "private.cc" ]
  deps = [ ":leaf" ]
}

source_set("through_public") {
  sources = [ "public.cc" ]
  public_deps = [ ":leaf" ]
}

source_set("outer") {
  sources = [ "outer.cc" ]
  public_configs = [ ":outer_config" ]
}

source_set("everywhere") {
  sources = [ "everywhere.cc" ]
  all_dependent_configs = [ ":link_config" ]
}

source_set("inherits") {
  sources = [ "inherits.cc" ]
  deps = [ ":everywhere" ]
}

shared_library("shared") {
  sources = [ "shared.cc" ]
  public_configs = [ ":link_config" ]
}

source_set("exporting") {
  sources = [ "exporting.cc" ]
  public_configs = [ "//flutter:export_dynamic_symbols" ]
}

source_set("exporting_privately") {
  sources = [ "exporting_privately.cc" ]
  configs += [ "//flutter:export_dynamic_symbols" ]
}
''',
        'flutter/app/BUILD.gn': '''
executable("direct") {
  sources = [ "main.cc" ]
  deps = [ "//flutter/lib:leaf" ]
}

executable("indirect") {
  sources = [ "main.cc" ]
  deps = [ "//flutter/lib:through_private" ]
}

executable("forwarded") {
  sources = [ "main.cc" ]
  deps = [ "//flutter/lib:through_public" ]
}

executable("nested") {
  sources = [ "main.cc" ]
  deps = [ "//flutter/lib:outer" ]
}

executable("own") {
  sources = [ "main.cc" ]
  configs += [ "//flutter/lib:outer_config" ]
}

executable("of_shared") {
  sources = [ "main.cc" ]
  deps = [ "//flutter/lib:shared" ]
}

executable("exports") {
  sources = [ "main.cc" ]
  deps = [ "//flutter/lib:exporting" ]
}

executable("exports_itself") {
  sources = [ "main.cc" ]
  deps = [ "//flutter/lib:exporting_privately" ]
  configs += [ "//flutter:export_dynamic_symbols" ]
}

executable("exports_nothing") {
  sources = [ "main.cc" ]
  deps = [ "//flutter/lib:exporting_privately" ]
}
''',
      });
      // The text of the rule [name] of [output], up to its closing line.
      String rule(String output, String name) {
        final int start = output.indexOf('    name = "$name",\n');
        expect(start, isNonNegative, reason: 'no rule $name');
        return output.substring(start, output.indexOf('\n)\n', start));
      }

      final String lib = emitBuildFile(
        evaluateIn(tree, '//flutter/lib/BUILD.gn'),
        gnPackage: '//flutter/lib',
        tree: tree,
      );
      // The config's library carries what Bazel may hand to everyone; the
      // ldflags are the second library's.
      expect(
        lib,
        contains(
          'cc_library(\n'
          '    name = "link_config",\n'
          '    defines = ["WITH_LINK=1"],\n'
          ')\n'
          '\n'
          'cc_library(\n'
          '    name = "link_config_ldflags",\n'
          '    linkopts = ["-Wl,--flag"],\n'
          ')\n',
        ),
      );
      // A config that lists it brings them along wherever it applies: its
      // ldflags library depends on the other's.
      expect(
        lib,
        contains(
          'cc_library(\n'
          '    name = "outer_config",\n'
          '    deps = [":link_config"],\n'
          ')\n'
          '\n'
          'cc_library(\n'
          '    name = "outer_config_ldflags",\n'
          '    deps = [":link_config_ldflags"],\n'
          ')\n',
        ),
      );
      // A library links nothing: neither the one that lists the config
      // publicly nor a library that depends on it takes the ldflags.
      for (final name in <String>['leaf', 'through_private', 'through_public', 'outer']) {
        expect(rule(lib, name), isNot(contains('_ldflags')), reason: name);
      }
      // One that hands the config to every dependent hands on its ldflags
      // too, and so does whatever inherits the config from it.
      expect(rule(lib, 'everywhere'), contains('        ":link_config_ldflags",\n'));
      expect(rule(lib, 'inherits'), contains('        ":link_config_ldflags",\n'));
      // A shared library links with its public config's ldflags. Its import,
      // which everything that links against it takes, has the config alone:
      // the direct dependents take the ldflags themselves (below).
      expect(rule(lib, 'shared'), contains('        ":link_config_ldflags",\n'));
      expect(rule(lib, 'shared'), contains('    interface_deps = [":link_config"],\n'));

      final String app = emitBuildFile(
        evaluateIn(tree, '//flutter/app/BUILD.gn'),
        gnPackage: '//flutter/app',
        tree: tree,
      );
      const linkLibrary = '"//engine/src/flutter/lib:link_config_ldflags"';
      const outerLibrary = '"//engine/src/flutter/lib:outer_config_ldflags"';
      // A direct dependent of the library links with them; one that reaches
      // it through another library's private dependency does not; one that
      // reaches it along public_deps does.
      expect(rule(app, 'direct'), contains(linkLibrary));
      expect(rule(app, 'indirect'), isNot(contains('_ldflags')));
      expect(rule(app, 'forwarded'), contains(linkLibrary));
      // The config that lists another: through a dependency's public config,
      // and listed by the target itself.
      expect(rule(app, 'nested'), contains(outerLibrary));
      expect(rule(app, 'own'), contains(outerLibrary));
      // A direct dependent of the shared library.
      expect(rule(app, 'of_shared'), contains(linkLibrary));
      // A config the tables map to a library of its link flags alone
      // (//flutter:export_dynamic_symbols) goes the same way: no library
      // depends on that library; the links GN gives the flags to do -- a
      // direct dependent of a public listing, a target that lists the
      // config itself -- and a dependent of a private listing does not.
      const symbols = '"//engine/src/flutter:export_dynamic_symbols"';
      expect(rule(lib, 'exporting'), isNot(contains(symbols)));
      expect(rule(lib, 'exporting_privately'), isNot(contains(symbols)));
      expect(rule(app, 'exports'), contains(symbols));
      expect(rule(app, 'exports_itself'), contains(symbols));
      expect(rule(app, 'exports_nothing'), isNot(contains(symbols)));
    });

    test('lays files out by package in an external repository', () async {
      // The Skia layout: the engine's //flutter/skia/BUILD.gn generates the
      // root of @skia, whose files are Skia's synced tree.
      const layout = OutputLayout.repository(
        '@skia',
        repositoryGnRoot: '//flutter/third_party/skia',
        packages: <String>{'', 'modules/skcms'},
      );
      final String output = await convert(
        r'''
_skia_root = "//flutter/third_party/skia"

source_set("example") {
  include_dirs = [ _skia_root ]
  sources = [
    "$_skia_root/src/a.cc",
    "//flutter/third_party/skia/src/b.cc",
    "//flutter/third_party/skia/modules/skcms/c.cc",
  ]
  public = [ "$_skia_root/include/a.h" ]
  deps = [
    "modules/skcms",
    "//flutter/third_party/skia/modules/skcms:other",
    "//flutter/fml",
    "//flutter/third_party/icu",
  ]
  if (is_debug) {
    defines = [ "DEBUG_ONLY" ]
  }
}
''',
        gnPackage: '//flutter/skia',
        layout: layout,
      );
      expect(output, contains('# Generated from //flutter/skia/BUILD.gn by gn_to_bazel'));
      // The engine's own files and settings are reached through the main
      // repository's name.
      expect(
        output,
        contains(
          'load("@flutter//build_defs/cc:copts.bzl", '
          '"CHROMIUM_CODE_COPTS", "FLUTTER_LOCAL_DEFINES")',
        ),
      );
      expect(
        output,
        contains('''
cc_library(
    name = "example",
    srcs = [
        "src/a.cc",
        "src/b.cc",
        "//modules/skcms:c.cc",
    ],
    hdrs = ["include/a.h"],
    copts = CHROMIUM_CODE_COPTS,
    includes = ["."],
    local_defines = FLUTTER_LOCAL_DEFINES + select({
        "@flutter//engine/src/flutter/build/bazel:unoptimized": [
            "DEBUG_ONLY",  # is_debug
        ],
        "//conditions:default": [],
    }),
    deps = [
        "//modules/skcms",
        "//modules/skcms:other",
        "@flutter//engine/src/flutter/fml",
        "@icu",
    ],
'''),
      );
      await expectLater(
        convert(
          '''
source_set("x") {
  sources = [ "//flutter/elsewhere/a.cc" ]
}
''',
          gnPackage: '//flutter/skia',
          layout: layout,
        ),
        throwsGnError(line: 2, message: 'is outside the output repository @skia'),
      );
    });

    test('implicit deps reach every target that compiles', () async {
      const layout = OutputLayout.repository(
        '@skia',
        repositoryGnRoot: '//flutter/third_party/skia',
        packages: <String>{'', 'modules/skcms'},
      );
      final GnFileEvaluation evaluation = await evaluate('''
config("headers_only") {
  defines = [ "X" ]
}
source_set("compiled") {
  sources = [ "//flutter/third_party/skia/modules/skcms/a.cc" ]
}
''');
      final String output = emitBuildFile(
        evaluation,
        gnPackage: '//flutter/skia/modules/skcms',
        layout: layout,
        implicitDeps: const <String>['@skia//:skia_headers'],
      );
      expect(
        output,
        contains('''
cc_library(
    name = "compiled",
    srcs = ["a.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = ["//:skia_headers"],
    alwayslink = True,
)
'''),
      );
      expect(
        output,
        contains('cc_library(\n    name = "headers_only",\n    defines = ["X"],\n)\n'),
      );
    });

    test('a .gni list read by reference in defines is its copts.bzl constant', () async {
      final String output = await convert('''
config("flutter_config") {
  defines = feature_defines_list
}
''');
      expect(output, contains('load("//build_defs/cc:copts.bzl", "FLUTTER_FEATURE_DEFINES")\n'));
      expect(
        output,
        contains(
          'cc_library(\n    name = "flutter_config",\n    defines = FLUTTER_FEATURE_DEFINES,\n)\n',
        ),
      );
    });

    test('a string around an external reference is a concatenation; defines are escaped '
        "for Bazel's tokenizer", () async {
      final String output = await convert(r'''
source_set("version") {
  sources = [ "version.cc" ]
  defines = [
    "FLUTTER_ENGINE_VERSION=\"$engine_version\"",
    "SKIA_VERSION=\"$skia_version\"",
  ]
  public_configs = [ "//flutter:config" ]
}

config("quoted") {
  defines = [ "GREETING=\"hello world\"" ]
}
''');
      expect(
        output,
        contains('load("@engine_version//:version.bzl", "ENGINE_VERSION", "SKIA_VERSION")\n'),
      );
      // Bazel tokenizes `defines` like a shell, so the quotes GN hands the
      // compiler verbatim are escaped (`\"` in the attribute value).
      expect(
        output,
        contains(r'''
    local_defines = FLUTTER_LOCAL_DEFINES + [
        "FLUTTER_ENGINE_VERSION=\\\"" + ENGINE_VERSION + "\\\"",
        "SKIA_VERSION=\\\"" + SKIA_VERSION + "\\\"",
    ],
'''),
      );
      expect(
        output,
        contains(r'''
cc_library(
    name = "quoted",
    defines = ["GREETING=\\\"hello\\ world\\\""],
)
'''),
      );
    });

    test('an include directory of another repository is a dependency on its library', () async {
      final String output = await convert('''
config("gles_config") {
  include_dirs = [ "//flutter/third_party/angle/include" ]
}

source_set("gles") {
  sources = [
    "gles.cc",
    "//flutter/third_party/angle/include/GLES3/gl3.h",
  ]
  public_configs = [ ":gles_config" ]
}
''');
      expect(
        output,
        contains('cc_library(\n    name = "gles_config",\n    deps = ["@angle//:headers"],\n)\n'),
      );
      expect(output, contains('"@angle//:include/GLES3/gl3.h"'));

      // A directory of another package of this repository (the core client
      // wrapper's include/flutter, which the GLFW wrapper's config names):
      // a dependency on the library its package's appendix adds -- and, in
      // that package itself, a plain `includes`, as the library is there.
      const gn = '''
config("relative_core_wrapper_headers") {
  include_dirs = [ "//flutter/shell/platform/common/client_wrapper/include/flutter" ]
}
''';
      expect(
        await convert(gn, gnPackage: '//flutter/shell/platform/glfw/client_wrapper'),
        contains(
          'cc_library(\n    name = "relative_core_wrapper_headers",\n'
          '    deps = ["//engine/src/flutter/shell/platform/common/client_wrapper:relative_core_wrapper_headers"],\n)\n',
        ),
      );
      expect(
        await convert(gn, gnPackage: '//flutter/shell/platform/common/client_wrapper'),
        contains(
          'cc_library(\n    name = "relative_core_wrapper_headers",\n'
          '    includes = ["include/flutter"],\n)\n',
        ),
      );
    });

    test('a suite run_tests.py runs with arguments gets them as args and data', () async {
      final GnFileEvaluation evaluation = await evaluate('''
executable("flow_unittests") {
  testonly = true
  sources = [ "flow_run_all_unittests.cc" ]
  deps = [ "//flutter/testing:testing_lib" ]
}
''');
      final String output = emitBuildFile(evaluation, gnPackage: '//flutter/flow');
      expect(
        output,
        contains('''
    args = [
        "--golden-dir=engine/src/flutter/testing/resources",
        "--font-file=engine/src/flutter/txt/third_party/fonts/Roboto-Regular.ttf",
    ],
'''),
      );
      expect(
        output,
        contains('''
    data = [
        "//engine/src/flutter/testing:resources",
        "//engine/src/flutter/txt:third_party/fonts/Roboto-Regular.ttf",
    ],
'''),
      );
      expect(output, contains('size = "medium"'));
    });

    test('a suite that opens a window becomes a flutter_display_test', () async {
      // impeller_dart_unittests (displayTests): cc_test's attributes, the GPU
      // backends beside the binary and run_tests.py's arguments -- by host,
      // since a Mac adds the shuffle flags (macArgs) -- on the macro that
      // runs the binary under a display.
      final GnFileEvaluation evaluation = await evaluate('''
executable("impeller_dart_unittests") {
  testonly = true
  deps = [
    "renderer:renderer_dart_unittests",
    "//flutter/testing",
  ]
}
''');
      final String output = emitBuildFile(evaluation, gnPackage: '//flutter/impeller');
      expect(
        output,
        contains(
          'load("//build_defs/testing:testing.bzl", "flutter_display_test", "flutter_gpu_test_backends")',
        ),
      );
      expect(
        output,
        contains('''
flutter_display_test(
    name = "impeller_dart_unittests",
    size = "small",
    args = select({
        "//engine/src/flutter/build/bazel:host_os_is_linux": [
            "--enable_vulkan_validation",
            "--gtest_filter=*Metal",
        ],
        "//conditions:default": [],
    }) + select({
        "//engine/src/flutter/build/bazel:host_os_is_mac": [
            "--gtest_repeat=2",
            "--gtest_shuffle",
            "--enable_vulkan_validation",
            "--gtest_filter=*Metal",
        ],
        "//conditions:default": [],
    }),
    data = [":gpu_test_backends"],
    deps = [
        "//engine/src/flutter/impeller/renderer:renderer_dart_unittests",
        "//engine/src/flutter/testing",
    ],
)
'''),
      );
      expect(output, isNot(contains('cc_test')));
    });

    test(
      "a sharded suite under the runner: a Mac's filter and allowance are the runner's",
      () async {
        // impeller_unittests (gtestParallelSuites, testShardCounts,
        // displayTests): the display macro told to put the binary through the
        // runner, in shards the runner splits; a Mac's gtest filter as the
        // runner's option and run_tests.py's allowed_failure_output, both under
        // the host's setting (macRunnerArgs, macAllowedFailureOutput). A Linux
        // run has neither, and the binary no arguments on either host.
        final GnFileEvaluation evaluation = await evaluate('''
executable("impeller_unittests") {
  testonly = true
  deps = [
    "base:base_unittests",
    "//flutter/testing",
  ]
}
''');
        final String output = emitBuildFile(evaluation, gnPackage: '//flutter/impeller');
        expect(
          output,
          contains('''
flutter_display_test(
    name = "impeller_unittests",
    size = "large",
    allowed_failure_output = select({
        "//engine/src/flutter/build/bazel:host_os_is_mac": [
            "[MTLCompiler createVertexStageAndLinkPipelineWithFragment:",
            "[MTLCompiler pipelineStateWithVariant:",
        ],
        "//conditions:default": [],
    }),
    data = [":gpu_test_backends"],
    gtest_parallel = True,
    runner_args = select({
        "//engine/src/flutter/build/bazel:host_os_is_mac": ["--gtest_filter=-*OpenGLES:*OpenGLESSDF:*Vulkan*"],
        "//conditions:default": [],
    }),
    shard_count = 16,
    deps = [
        "//engine/src/flutter/impeller/base:base_unittests",
        "//engine/src/flutter/testing",
    ],
)
'''),
        );
        expect(output, isNot(contains('host_os_is_linux')));
        expect(output, isNot(contains('    args = ')));
      },
    );

    test(
      "a Mac's suites of run_tests.py's list go through the runner; the Swift one does not",
      () async {
        // availability_version_check_unittests (gtestParallelSuites: the
        // script's list on a Mac) becomes a flutter_cc_test like a Linux
        // suite. framework_common_swift_unittests is of that list too and
        // stays a cc_test: a Swift Testing binary, in which gtest-parallel
        // finds no test to list and would run none.
        final GnFileEvaluation evaluation = await evaluate('''
executable("availability_version_check_unittests") {
  testonly = true
  sources = [ "availability_version_check_unittests.cc" ]
  deps = [ "//flutter/testing" ]
}

executable("framework_common_swift_unittests") {
  testonly = true
  sources = [ "swift_main.cc" ]
  deps = [ "//flutter/testing" ]
}
''');
        final String output = emitBuildFile(
          evaluation,
          gnPackage: '//flutter/shell/platform/darwin/common',
        );
        expect(
          output,
          contains('flutter_cc_test(\n    name = "availability_version_check_unittests",'),
        );
        expect(output, contains('\ncc_test(\n    name = "framework_common_swift_unittests",'));
        expect(
          gtestParallelSuites,
          containsAll(<String>[
            '//flutter/impeller:impeller_unittests',
            '//flutter/third_party/accessibility:accessibility_unittests',
            '//flutter/shell/platform/darwin/common:availability_version_check_unittests',
            '//flutter/shell/platform/darwin/common:framework_common_unittests',
            '//flutter/third_party/spring_animation:spring_animation_unittests',
          ]),
        );
        expect(
          gtestParallelSuites,
          isNot(
            contains('//flutter/shell/platform/darwin/common:framework_common_swift_unittests'),
          ),
        );
        expect(gtestParallelSuites, isNot(contains('//flutter/impeller:impeller_dart_unittests')));
      },
    );

    test("a Mac's filter and allowance for impeller_unittests are run_tests.py's own", () {
      // The script is the source of both. When it changes the filter it
      // gives the runner for a Mac's impeller_unittests, or the strings of
      // its allowed_failure_output, or allows a second suite's failures,
      // testRuns has to follow: this fails until it does.
      final String script = readText(
        p.join(Directory.current.path, '..', '..', 'testing', 'run_tests.py'),
      );
      List<String> strings(String list) => RegExp(
        r"^\s*'([^']*)',?\s*$",
        multiLine: true,
      ).allMatches(list).map((RegExpMatch m) => m.group(1)!).toList();
      final TestRun run = testRuns['//flutter/impeller:impeller_unittests']!;
      final RegExpMatch? flags = RegExp(
        r'mac_impeller_unittests_flags = repeat_flags \+ \[\n(.*?)\n\s*\]',
        dotAll: true,
      ).firstMatch(script);
      expect(flags, isNotNull, reason: 'run_tests.py: no mac_impeller_unittests_flags');
      expect(strings(flags!.group(1)!), run.macRunnerArgs);
      final List<RegExpMatch> allowed = RegExp(
        r'allowed_failure_output=\[\n(.*?)\n\s*\]',
        dotAll: true,
      ).allMatches(script).toList();
      expect(allowed, hasLength(1), reason: 'run_tests.py allows the failures of one command');
      expect(strings(allowed.single.group(1)!), run.macAllowedFailureOutput);
      // That command is the Mac's impeller_unittests, through the runner.
      final int call = script.lastIndexOf('run_engine_executable(', allowed.single.start);
      final String arguments = script.substring(call, allowed.single.start);
      expect(arguments, contains("'impeller_unittests',"));
      expect(arguments, contains('mac_impeller_unittests_flags,'));
      expect(arguments, contains('gtest=True,'));
    });

    test(r"wasm_lib becomes a wasm_module; a rebase_path() among its ldflags is the file's $(execpath)", () {
      // skwasm's shape: a module over the engine's and Skia's libraries, a
      // JavaScript library named on the link line by its rebased path and
      // listed among the inputs, flags under is_debug.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/skw/BUILD.gn': '''
template("variant") {
  wasm_lib(target_name) {
    public_configs = [ "//flutter:config" ]
    sources = [
      "canvas.cc",
      "helpers.h",
    ]
    cflags = [ "-mreference-types" ]
    ldflags = [
      "-lGL",
      "--js-library",
      rebase_path("library_support.js"),
    ]
    inputs = [ rebase_path("library_support.js") ]
    if (invoker.is_heavy) {
      sources += [ "animated_image.cc" ]
    }
    if (is_debug) {
      ldflags += [ "-sASSERTIONS=1" ]
    } else {
      ldflags += [ "--closure=1" ]
    }
    deps = [ "//flutter/display_list" ]
  }
}
variant("m") {
  is_heavy = true
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/skw/BUILD.gn', templates: <String>{'wasm_lib'}),
        gnPackage: '//flutter/skw',
        tree: tree,
      );
      expect(output, contains('load("//build_defs/web:wasm.bzl", "wasm_module")'));
      expect(
        output,
        contains(r'''
wasm_module(
    name = "m",
    srcs = [
        "animated_image.cc",  # invoker.is_heavy
        "canvas.cc",
        "helpers.h",
    ],
    copts = ["-mreference-types"] + FLUTTER_COPTS,
    link_inputs = ["library_support.js"],
    linkopts = [
        "-lGL",
        "--js-library",
        "$(execpath library_support.js)",
    ] + select({
        "//engine/src/flutter/build/bazel:unoptimized": [
            "-sASSERTIONS=1",  # is_debug
        ],
        "//conditions:default": [],
    }) + select({
        "//engine/src/flutter/build/bazel:unoptimized": [],
        "//conditions:default": [
            "--closure=1",  # !(is_debug)
        ],
    }),
    deps = [
        "//engine/src/flutter:config",
        "//engine/src/flutter/display_list",
    ],
)
'''),
      );
    });

    test("a copy naming a module in a wasm toolchain is the module's files under the toolchain's platform", () {
      // The web SDK's copies (third_party/canvaskit): the module's outputs
      // under the toolchain's directory of the build directory, the
      // toolchain named on the dependency edge; the files GN names, by
      // name, with the unoptimized build's source map under its condition
      // (a copy may name fewer files than the module writes).
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/ck/BUILD.gn': r'''
template("skw_toolchain") {
  wasm_toolchain(target_name) {
    extra_toolchain_args = {
      skia_use_icu = invoker.heavy
      wasm_use_workers = true
    }
  }
}
skw_toolchain("skw") {
  heavy = false
}
copy("skw_group") {
  visibility = [ "//flutter/web_sdk:*" ]
  public_deps = [ "//flutter/skwasm(:skw)" ]
  sources = [
    "$root_out_dir/skw/skwasm.js",
    "$root_out_dir/skw/skwasm.js.symbols",
    "$root_out_dir/skw/skwasm.wasm",
  ]
  if (is_debug) {
    if (!wasm_use_dwarf) {
      sources += [ "$root_out_dir/skw/skwasm.wasm.map" ]
    }
  }
  outputs = [ "$root_out_dir/flutter_web_sdk/canvaskit/{{source_file_part}}" ]
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(
          tree,
          '//flutter/ck/BUILD.gn',
          templates: <String>{'wasm_lib', 'wasm_toolchain'},
        ),
        gnPackage: '//flutter/ck',
        tree: tree,
      );
      expect(
        output,
        contains(r'''
gn_copy(
    name = "skw_group",
    srcs = ["//engine/src/flutter/skwasm"],
    files = [
        "skwasm.js",
        "skwasm.js.symbols",
        "skwasm.wasm",
    ] + select({
        "//engine/src/flutter/build/bazel:unoptimized": ["skwasm.wasm.map"],
        "//conditions:default": [],
    }),
    outputs = ["$root_out_dir/flutter_web_sdk/canvaskit/{{source_file_part}}"],
    platform = ":skw",
)
'''),
      );
    });

    test("a wasm link compiles with the engine's copts: the constant and the flags its "
        'dependencies hand it, after its own cflags', () {
      // wimp's shape: a wasm_lib over impeller, whose public config turns
      // warnings off for whoever includes it; and CanvasKit's executable,
      // which lists no //flutter:config and depends on nothing that does.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/quiet/BUILD.gn': '''
config("quiet_public") {
  cflags = [ "-Wno-shadow" ]
}

source_set("quiet") {
  sources = [ "q.cc" ]
  public_configs = [ ":quiet_public" ]
}
''',
        'flutter/mod/BUILD.gn': '''
wasm_lib("mod") {
  sources = [ "m.cc" ]
  cflags = [ "-mreference-types" ]
  public_configs = [ "//flutter:config" ]
  deps = [ "//flutter/quiet" ]
}

executable("ck_js") {
  output_extension = "js"
  output_name = "ck"
  sources = [ "ck.cpp" ]
  deps = [ "//flutter/quiet" ]
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/mod/BUILD.gn', templates: <String>{'wasm_lib'}),
        gnPackage: '//flutter/mod',
        tree: tree,
        forwardedFlags: DependencyResolver(tree: tree, assumptions: linuxHostAssumptions()),
      );
      expect(
        output,
        contains('''
wasm_module(
    name = "mod",
    srcs = ["m.cc"],
    copts = ["-mreference-types"] + FLUTTER_COPTS + [
        "-Wno-shadow",  # from //flutter/quiet
    ],
'''),
      );
      expect(
        output,
        contains('''
wasm_executable(
    name = "ck_js",
    srcs = ["ck.cpp"],
    copts = CHROMIUM_CODE_COPTS + [
        "-Wno-shadow",  # from //flutter/quiet
    ],
'''),
      );
    });

    test(
      'an executable with output_extension "js" is a wasm_executable; its group is a filegroup',
      () {
        // CanvasKit's shape (flutter/skia/modules/canvaskit): a template over
        // executable() in the wasm toolchain, a rebased path inside a flag,
        // and the group the web SDK's copies name.
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/ckm/BUILD.gn': r'''
template("ck_lib") {
  _lib_name = target_name
  executable("${_lib_name}_js") {
    forward_variables_from(invoker, [ "sources", "ldflags", "deps", "check_includes" ])
    output_extension = "js"
    output_name = "${_lib_name}"
  }
  group("$_lib_name") {
    public_deps = [ ":${_lib_name}_js" ]
  }
}
ck_lib("canvaskit") {
  check_includes = false
  deps = [ "//flutter/display_list" ]
  sources = [ "bindings.cpp" ]
  externs_path = rebase_path("externs.js")
  ldflags = [
    "--pre-js",
    rebase_path("release.js"),
    "--closure-args=--externs=$externs_path",
    "-sEXPORT_NAME=CanvasKitInit",
  ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/ckm/BUILD.gn', templates: <String>{'wasm_lib'}),
          gnPackage: '//flutter/ckm',
          tree: tree,
        );
        expect(
          output,
          contains(r'''
wasm_executable(
    name = "canvaskit_js",
    srcs = ["bindings.cpp"],
    copts = CHROMIUM_CODE_COPTS,
    link_inputs = [
        "release.js",
        "externs.js",
    ],
    linkopts = [
        "--pre-js",
        "$(execpath release.js)",
        "--closure-args=--externs=$(execpath externs.js)",
        "-sEXPORT_NAME=CanvasKitInit",
    ],
    output_name = "canvaskit",
    deps = ["//engine/src/flutter/display_list"],
)

filegroup(
    name = "canvaskit",
    srcs = [":canvaskit_js"],
)
'''),
        );
      },
    );

    test('sdk_rewriter takes its directory as a filegroup; a mapped template defined in the file is the rule', () {
      // web_sdk/BUILD.gn's shape: sdk_rewriter over a directory of another
      // package (directorySources), its exclusion a rebased path, and the
      // file's own _compile_platform template, whose mapping stands for
      // its body.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/wsdk/BUILD.gn': r'''
template("_compile_platform") {
  action(target_name) {
    script = "//build/gn_run_binary.py"
    outputs = [ invoker.output_dill ]
    args = [ invoker.kernel_target ]
  }
}
sdk_rewriter("web_engine_library") {
  library_name = "engine"
  api_file = "engine.dart"
  input_dir = "//flutter/lib/web_ui/lib/src/engine/"
  output_dir = "$root_out_dir/flutter_web_sdk/lib/_engine/"
  exclude_pattern = rebase_path("//flutter/lib/web_ui/lib/src/engine/skwasm")
}
_compile_platform("dart2js_full") {
  kernel_target = "dart2js"
  summary_only = false
  output_dill = "$root_out_dir/flutter_web_sdk/kernel/dart2js_platform.dill"
  null_environment = true
}
''',
        'flutter/wsdk/engine.dart': '',
      });
      final String output = emitBuildFile(
        evaluateIn(
          tree,
          '//flutter/wsdk/BUILD.gn',
          templates: <String>{'sdk_rewriter', '_compile_platform'},
        ),
        gnPackage: '//flutter/wsdk',
        tree: tree,
      );
      expect(
        output,
        contains(r'''
sdk_rewriter(
    name = "web_engine_library",
    srcs = ["//engine/src/flutter/lib/web_ui:web_engine_sources"],
    api_file = "engine.dart",
    exclude = "engine/src/flutter/lib/web_ui/lib/src/engine/skwasm",
    input_dir = "engine/src/flutter/lib/web_ui/lib/src/engine",
    library_name = "engine",
    output_dir = "$root_out_dir/flutter_web_sdk/lib/_engine/",
)

web_platform_dill(
    name = "dart2js_full",
    kernel_target = "dart2js",
    null_environment = True,
    output_dill = "$root_out_dir/flutter_web_sdk/kernel/dart2js_platform.dill",
    summary_only = False,
)
'''),
      );
    });

    test(
      'check_forbidden_native_symbols names its library by path, or as the output of a copy',
      () {
        // The Android embedding's shape (the library at its path under the
        // build directory, from the shared library's root_out_dir) beside the
        // macOS framework's (the dylib the copy writes, get_target_outputs()[0]).
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/sym/BUILD.gn': r'''
_flutter_shell_native_output_name = "flutter"

shared_library("flutter_shell_native") {
  output_name = _flutter_shell_native_output_name
  sources = [ "a.cc" ]
}

check_forbidden_native_symbols("check_native_symbols") {
  deps = [ ":flutter_shell_native" ]
  _out_dir = get_label_info(":flutter_shell_native", "root_out_dir")
  library = "$_out_dir/lib$_flutter_shell_native_output_name.so"
}

copy("copy_dylib") {
  visibility = [ ":*" ]
  sources = [ "$root_out_dir/libflutter.so" ]
  outputs = [ "$root_out_dir/FlutterMacOS.framework/FlutterMacOS" ]
  deps = [ ":flutter_shell_native" ]
}

check_forbidden_native_symbols("check_dylib_symbols") {
  visibility = [ ":*" ]
  deps = [ ":copy_dylib" ]
  _dylib_outputs = get_target_outputs(":copy_dylib")
  library = _dylib_outputs[0]
}
''',
          'flutter/sym/a.cc': '',
        });
        final String output = emitBuildFile(
          evaluateIn(
            tree,
            '//flutter/sym/BUILD.gn',
            templates: <String>{'check_forbidden_native_symbols'},
          ),
          gnPackage: '//flutter/sym',
          tree: tree,
        );
        expect(
          output,
          contains(r'''
check_forbidden_native_symbols(
    name = "check_native_symbols",
    library = "$root_out_dir/libflutter.so",
    deps = [":flutter_shell_native"],
)
'''),
        );
        expect(
          output,
          contains(r'''
check_forbidden_native_symbols(
    name = "check_dylib_symbols",
    library_target = ":copy_dylib",
    deps = [":copy_dylib"],
)
'''),
        );
      },
    );

    test('copy_tree copies the package directory itself, or a directorySources directory as its filegroup', () {
      // build/dart/BUILD.gn's shape (the prebuilt SDK into dart-sdk/) beside
      // the iOS scenario app's (the package's own directory, with an
      // exclusion).
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/ct/BUILD.gn': r'''
copy_tree("dart_sdk") {
  source = "//flutter/prebuilts/linux-x64/dart-sdk"
  dest = "$root_out_dir/dart-sdk"
}
copy_tree("copy_project") {
  source = "."
  dest = "$root_out_dir/project"
  exclude = "*.*framework"
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/ct/BUILD.gn', templates: <String>{'copy_tree'}),
        gnPackage: '//flutter/ct',
        tree: tree,
      );
      expect(
        output,
        contains(r'''
gn_copy_tree(
    name = "dart_sdk",
    srcs = ["//engine/src/flutter/build/bazel/dart_wrap:prebuilt_dart_sdk"],
    dest = "$root_out_dir/dart-sdk",
    source = "",
)

gn_copy_tree(
    name = "copy_project",
    dest = "$root_out_dir/project",
    exclude = "*.*framework",
    source = ".",
)
'''),
      );
    });

    test(
      'native_activity_apk is the macro over the invocation deps, its inner targets expected',
      () {
        // impeller/toolkit/android's shape: the suite as an APK, under
        // is_android.
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/apk/BUILD.gn': r'''
source_set("unittests_lib") {
  testonly = true
  sources = [ "a_unittests.cc" ]
}
native_activity_apk("apk_unittests") {
  apk_name = "impeller_apk_unittests"
  testonly = true
  deps = [
    ":unittests_lib",
    "//flutter/testing/android/native_activity:gtest_activity",
  ]
}
''',
          'flutter/apk/a_unittests.cc': '',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/apk/BUILD.gn', templates: <String>{'native_activity_apk'}),
          gnPackage: '//flutter/apk',
          tree: tree,
        );
        expect(
          output,
          contains('load("//build_defs/android:native_activity_apk.bzl", "native_activity_apk")'),
        );
        expect(
          output,
          contains(r'''
native_activity_apk(
    name = "apk_unittests",
    testonly = True,
    apk_name = "impeller_apk_unittests",
    deps = [
        ":unittests_lib",
        "//engine/src/flutter/testing/android/native_activity:gtest_activity",
    ],
)
'''),
        );
      },
    );

    test('a copy in a wasm toolchain whose source is not an output of its module is an error', () {
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/ck/BUILD.gn': r'''
template("skw_toolchain") {
  wasm_toolchain(target_name) {
    extra_toolchain_args = {
      wasm_use_workers = true
    }
  }
}
skw_toolchain("skw") {
}
copy("skw_group") {
  public_deps = [ "//flutter/skwasm(:skw)" ]
  sources = [ "$root_out_dir/skw/other.js" ]
  outputs = [ "$root_out_dir/flutter_web_sdk/canvaskit/{{source_file_part}}" ]
}
''',
      });
      expect(
        () => emitBuildFile(
          evaluateIn(
            tree,
            '//flutter/ck/BUILD.gn',
            templates: <String>{'wasm_lib', 'wasm_toolchain'},
          ),
          gnPackage: '//flutter/ck',
          tree: tree,
        ),
        throwsA(
          isA<GnError>().having(
            (GnError e) => e.message,
            'message',
            contains('is not an output of //flutter/skwasm in toolchain :skw'),
          ),
        ),
      );
    });

    test("the VM service isolate's files go beside the executables that start it", () async {
      // vmServiceBinaries: runtime_unittests (a test of the service isolate)
      // and flutter_tester. The engine looks for the isolate's kernel, or in
      // profile its AOT snapshot, next to the running executable, where GN's
      // root group lays them; each package gets a copy
      // (flutter_vm_service_files) and the executables list it as data.
      final GnFileEvaluation suite = await evaluate('''
executable("runtime_unittests") {
  testonly = true
  sources = [ "runtime_unittests.cc" ]
}
executable("other_unittests") {
  testonly = true
  sources = [ "other_unittests.cc" ]
}
''');
      final String runtime = emitBuildFile(suite, gnPackage: '//flutter/runtime');
      expect(runtime, contains('"flutter_vm_service_files"'));
      expect('flutter_vm_service_files('.allMatches(runtime).length, 1);
      expect(
        runtime,
        contains('''
flutter_vm_service_files(
    name = "vm_service_files",
)
'''),
      );
      expect(
        runtime,
        contains('''
    data = [
        ":gpu_test_backends",
        ":vm_service_files",
    ],
'''),
      );
      expect(':vm_service_files"'.allMatches(runtime).length, 1);
      // The same file elsewhere names no such executable.
      expect(
        emitBuildFile(suite, gnPackage: '//flutter/example'),
        isNot(contains('vm_service_files')),
      );
      final GnFileEvaluation tester = await evaluate('''
executable("flutter_tester") {
  sources = [ "tester_main.cc" ]
}
''');
      expect(
        emitBuildFile(tester, gnPackage: '//flutter/shell/testing'),
        contains('    data = [":vm_service_files"],\n'),
      );
    });

    test("ICU's data file goes beside the Windows suites that look for it there", () async {
      // icuDataBinaries: the accessibility suite, whose text range provider
      // test reads icudtl.dat from the directory of its executable, and the
      // Windows shell's, whose engines are given the relative path. GN's
      // copy_icudata lays the file next to every executable; each package
      // gets a copy (flutter_icu_data_file) and the suites list it as data.
      final GnFileEvaluation suite = await evaluate('''
executable("accessibility_unittests") {
  testonly = true
  sources = [ "accessibility_unittests.cc" ]
}
executable("other_unittests") {
  testonly = true
  sources = [ "other_unittests.cc" ]
}
''');
      final String accessibility = emitBuildFile(
        suite,
        gnPackage: '//flutter/third_party/accessibility',
      );
      expect(accessibility, contains('"flutter_icu_data_file"'));
      expect('flutter_icu_data_file('.allMatches(accessibility).length, 1);
      expect(
        accessibility,
        contains('''
flutter_icu_data_file(
    name = "icu_data_file",
)
'''),
      );
      expect(accessibility, contains('    data = [":icu_data_file"],\n'));
      expect(':icu_data_file"'.allMatches(accessibility).length, 1);
      // The same file elsewhere names no such executable.
      expect(
        emitBuildFile(suite, gnPackage: '//flutter/example'),
        isNot(contains('icu_data_file')),
      );
    });

    test("the Windows shell's suite runs under GN's name, its fixtures named", () async {
      // testRuns: two of the suite's tests expect the executable to be
      // called flutter_windows_unittests.exe, where the binary of a suite
      // run through gtest-parallel is <name>_binary; the shell resolves a
      // relative assets path against the executable's directory, so the
      // fixtures are named in the environment for the runner's wrapper to
      // make absolute; and the runner has a limit of its own inside the
      // test's.
      final GnFileEvaluation suite = await evaluate('''
executable("flutter_windows_unittests") {
  testonly = true
  sources = [ "flutter_windows_unittests.cc" ]
}
''');
      final String shell = emitBuildFile(suite, gnPackage: '//flutter/shell/platform/windows');
      expect(shell, contains('flutter_cc_test(\n    name = "flutter_windows_unittests",\n'));
      expect(shell, contains('    executable_name = "flutter_windows_unittests",\n'));
      expect(
        shell,
        contains(
          '    env = {"FLUTTER_TEST_FIXTURES_DIR": '
          '"engine/src/flutter/shell/platform/windows/assets"},\n',
        ),
      );
      expect(shell, contains('    runner_args = ["--timeout=240"],\n'));
      expect(shell, contains('    data = [":icu_data_file"],\n'));
      // The same target in another package is a suite like any other.
      final String other = emitBuildFile(suite, gnPackage: '//flutter/example');
      expect(other, isNot(contains('executable_name')));
      expect(other, isNot(contains('FLUTTER_TEST_FIXTURES_DIR')));
      expect(other, isNot(contains('runner_args')));
    });

    test('a source that turns the VM service on belongs to an executable of vmServiceBinaries', () {
      // The engine looks for the service isolate's kernel next to the running
      // executable. GN lays it there for every test at once (the root group
      // and //flutter:unittests); here only the executables of
      // vmServiceBinaries get it. A source that sets enable_vm_service is
      // how a suite comes to need it, so every such source of the converted
      // packages' directories is named here with its executable, and one
      // more fails this test until its executable is in the list.
      const starters = <String, String>{
        'runtime/dart_isolate_unittests.cc': '//flutter/runtime:runtime_unittests',
        'runtime/dart_lifecycle_unittests.cc': '//flutter/runtime:runtime_unittests',
        'third_party/tonic/tests/dart_message_handler_unittest.cc':
            '//flutter/third_party/tonic/tests:tonic_unittests',
      };
      // Fuchsia's runner turns it on for the components it runs: no host's executable.
      const elsewhere = <String>{'shell/platform/fuchsia/flutter/component_v2.cc'};
      final String engine = p.normalize(p.join(Directory.current.path, '..', '..'));
      final turnsOn = RegExp(r'enable_vm_service\s*=\s*true');
      final found = <String>{};
      final visited = <String>{};
      void scan(Directory directory) {
        if (!visited.add(directory.path)) {
          return;
        }
        for (final FileSystemEntity entity in directory.listSync(followLinks: false)) {
          final String name = p.basename(entity.path);
          if (entity is Directory) {
            // The dependencies' checkouts, the prebuilt tools and a build's
            // output are not the engine's sources; a package of the
            // repository's own under third_party is scanned as a package.
            if (!const <String>{'third_party', 'prebuilts', 'buildtools', 'out'}.contains(name) &&
                !name.startsWith('.')) {
              scan(entity);
            }
          } else if (entity is File &&
              (name.endsWith('.cc') || name.endsWith('.mm')) &&
              entity.readAsStringSync(encoding: latin1).contains(turnsOn)) {
            found.add(p.posix.joinAll(p.split(p.relative(entity.path, from: engine))));
          }
        }
      }

      for (final ConvertedFile file in convertedFiles) {
        if (!file.gnPackage.startsWith('//flutter')) {
          continue;
        }
        final directory = Directory(
          p.normalize(p.join(engine, '..', file.gnPackage.substring('//'.length))),
        );
        if (directory.existsSync()) {
          scan(directory);
        }
      }
      expect(
        found.difference(elsewhere),
        starters.keys.toSet(),
        reason:
            'a source that sets enable_vm_service starts the service isolate: name it here with '
            'its executable, and the executable in vmServiceBinaries (bazel_mapping.dart)',
      );
      expect(vmServiceBinaries, containsAll(starters.values.toSet()));
      // Each is a source of the executable it is named with.
      for (final MapEntry<String, String> starter in starters.entries) {
        final String label = starter.value;
        final String package = label.substring('//flutter/'.length, label.indexOf(':'));
        final String gn = File(p.join(engine, package, 'BUILD.gn')).readAsStringSync();
        final int start = gn.indexOf('executable("${label.substring(label.indexOf(':') + 1)}")');
        expect(start, isNonNegative, reason: label);
        final int end = gn.indexOf('\n}', start);
        expect(
          gn.substring(start, end),
          contains('"${p.posix.relative(starter.key, from: package)}"'),
          reason: '${starter.key} in $label',
        );
      }
    });

    test('a source that runs engines with the settings of a command line is accounted for', () {
      // The other way to the service isolate: settings taken from a command
      // line (shell/common/switches.cc's SettingsFromCommandLine) have the VM
      // service on unless the line says --disable-vm-service, and the embedder
      // API takes an engine's settings so. A suite whose tests run engines
      // through a shell built on that API starts the isolate without a source
      // that sets enable_vm_service -- the macOS shell's did, and in profile
      // aborted for want of the isolate's AOT snapshot beside it. So every
      // source that takes settings from a command line or runs an engine
      // through the embedder API is named here, with the executable of
      // vmServiceBinaries its engines run in, or with none and why; one more
      // fails this test until it is named.
      const launchers = <String, String?>{
        // Examples, not tests.
        'examples/glfw/FlutterEmbedderGLFW.cc': null,
        'examples/glfw_drm/FlutterEmbedderGLFW.cc': null,
        'examples/vulkan_glfw/src/main.cc': null,
        // Tests of the parsing: no engine runs with what they parse.
        'shell/common/shell_unittests.cc': null,
        'shell/common/switches_unittests.cc': null,
        // The definition.
        'shell/common/switches.cc': null,
        // Android's and iOS's shells run on a device or in a simulator's app,
        // not in a host's executable.
        'shell/platform/android/flutter_main.cc': null,
        'shell/platform/darwin/ios/framework/Source/FlutterDartProject.mm': null,
        'shell/platform/darwin/macos/framework/Source/FlutterEngine.mm':
            '//flutter/shell/platform/darwin/macos:flutter_desktop_darwin_unittests',
        // The API itself, and its suites' builder, which passes
        // --disable-vm-service (checked below).
        'shell/platform/embedder/embedder.cc': null,
        'shell/platform/embedder/tests/embedder_config_builder.cc': null,
        // flutter_glfw_unittests has one source, system_utils_test.cc, which
        // runs no engine (checked below).
        'shell/platform/glfw/flutter_glfw.cc': null,
        // flutter_linux_unittests links a mock of the API, mock_engine.cc
        // (checked below), not the engine.
        'shell/platform/linux/fl_engine.cc': null,
        'shell/platform/linux/testing/mock_engine.cc': null,
        // Not converted: a Windows host builds with GN.
        'shell/platform/windows/flutter_windows_engine.cc': null,
        'shell/testing/tester_main.cc': '//flutter/shell/testing:flutter_tester',
      };
      final String engine = p.normalize(p.join(Directory.current.path, '..', '..'));
      final launches = RegExp(
        r'\bSettingsFromCommandLine\(|\bFlutterEngineRun\(|\bFlutterEngineInitialize\(|'
        r'[eE]mbedder_?(api|API)_?\.(Initialize|Run)\(',
      );
      final found = <String>{};
      void scan(Directory directory) {
        for (final FileSystemEntity entity in directory.listSync(followLinks: false)) {
          final String name = p.basename(entity.path);
          if (entity is Directory) {
            // As above: not the dependencies' checkouts, the prebuilt tools
            // or a build's output.
            if (!const <String>{'third_party', 'prebuilts', 'buildtools', 'out'}.contains(name) &&
                !name.startsWith('.')) {
              scan(entity);
            }
          } else if (entity is File &&
              (name.endsWith('.cc') || name.endsWith('.mm')) &&
              entity.readAsStringSync(encoding: latin1).contains(launches)) {
            found.add(p.posix.joinAll(p.split(p.relative(entity.path, from: engine))));
          }
        }
      }

      // //flutter is converted, so its whole directory is the scope.
      expect(convertedFiles.map((ConvertedFile file) => file.gnPackage), contains('//flutter'));
      scan(Directory(engine));
      expect(
        found,
        launchers.keys.toSet(),
        reason:
            'a source that takes settings from a command line or runs an engine through the '
            'embedder API may start the service isolate: name it here with its executable, and '
            'the executable in vmServiceBinaries (bazel_mapping.dart), or with none and why',
      );
      expect(vmServiceBinaries, containsAll(launchers.values.nonNulls.toSet()));
      // Each is a source of the package of the executable it is named with
      // (flutter_tester is an instance of a template of its file).
      for (final MapEntry<String, String?> launcher in launchers.entries) {
        final String? label = launcher.value;
        if (label == null) {
          continue;
        }
        final String package = label.substring('//flutter/'.length, label.indexOf(':'));
        final String gn = File(p.join(engine, package, 'BUILD.gn')).readAsStringSync();
        expect(gn, contains('("${label.substring(label.indexOf(':') + 1)}") {'), reason: label);
        expect(
          gn,
          contains('"${p.posix.relative(launcher.key, from: package)}"'),
          reason: '${launcher.key} in //flutter/$package',
        );
      }
      // What the reasons above rest on.
      String source(String file) => File(p.join(engine, file)).readAsStringSync();
      expect(
        source('shell/platform/embedder/tests/embedder_config_builder.cc'),
        contains('AddCommandLineArgument("--disable-vm-service")'),
      );
      final String glfw = source('shell/platform/glfw/BUILD.gn');
      final int glfwTests = glfw.indexOf('executable("flutter_glfw_unittests")');
      expect(glfwTests, isNonNegative);
      expect(
        glfw.substring(glfwTests, glfw.indexOf('\n}', glfwTests)),
        contains('sources = [ "system_utils_test.cc" ]'),
      );
      expect(source('shell/platform/glfw/system_utils_test.cc'), isNot(contains('FlutterDesktop')));
      expect(source('shell/platform/linux/BUILD.gn'), contains('"testing/mock_engine.cc"'));
    });

    test('a suite run_tests.py puts through gtest-parallel becomes a flutter_cc_test', () async {
      // ui_unittests (gtestParallelSuites, with testRuns' runnerArgs and
      // env): the macro that runs the binary through the runner, with
      // run_tests.py's --timeout=90 for the runner, its extra_env (the
      // Vulkan loader's driver: SwiftShader's manifest) and the GPU
      // backends beside the binary.
      final GnFileEvaluation evaluation = await evaluate('''
executable("ui_unittests") {
  testonly = true
  sources = [ "ui_unittests.cc" ]
  deps = [ "//flutter/testing" ]
}
''');
      final String output = emitBuildFile(evaluation, gnPackage: '//flutter/lib/ui');
      expect(
        output,
        contains(
          'load("//build_defs/testing:testing.bzl", "flutter_cc_test", "flutter_gpu_test_backends")',
        ),
      );
      expect(
        output,
        contains('''
flutter_cc_test(
    name = "ui_unittests",
    size = "medium",
    srcs = ["ui_unittests.cc"],
    copts = CHROMIUM_CODE_COPTS,
    data = [":gpu_test_backends"],
    env = {"VK_DRIVER_FILES": "engine/src/flutter/lib/ui/vk_swiftshader_icd.json"},
    local_defines = FLUTTER_LOCAL_DEFINES,
    runner_args = ["--timeout=90"],
    deps = [
        "//engine/src:include_root",
        "//engine/src/flutter/testing",
    ],
)
'''),
      );
      expect(output, isNot(contains('\ncc_test(')));
      // The GTK shell's suite: a display test, under the runner.
      final GnFileEvaluation gtk = await evaluate('''
executable("flutter_linux_unittests") {
  testonly = true
  sources = [ "test.cc" ]
}
''');
      final String gtkOutput = emitBuildFile(gtk, gnPackage: '//flutter/shell/platform/linux');
      expect(gtkOutput, contains('flutter_display_test(\n    name = "flutter_linux_unittests",'));
      expect(gtkOutput, contains('    gtest_parallel = True,\n'));
      expect(gtkOutput, contains('    session_bus = True,\n'));
      expect(gtkOutput, contains('    env = {"G_DEBUG": "fatal-criticals"},\n'));
    });

    test('a benchmark run_tests.py runs is a manual cc_test; the others stay binaries', () async {
      // fml_benchmarks (benchmarkRuns): run_engine_benchmarks' ICU argument
      // and its file, tagged out of wildcard runs.
      final GnFileEvaluation evaluation = await evaluate('''
executable("fml_benchmarks") {
  testonly = true
  sources = [ "message_loop_task_queues_benchmark.cc" ]
  deps = [ "//flutter/benchmarking" ]
}
''');
      final String output = emitBuildFile(evaluation, gnPackage: '//flutter/fml');
      expect(
        output,
        contains('''
cc_test(
    name = "fml_benchmarks",
    size = "medium",
    srcs = ["message_loop_task_queues_benchmark.cc"],
    args = ["--icu-data-file-path=../+synced_deps+icu/common/icudtl.dat"],
    copts = CHROMIUM_CODE_COPTS,
    data = ["@icu//:icudata"],
    local_defines = FLUTTER_LOCAL_DEFINES,
    tags = [
        "benchmark",
        "manual",
    ],
    deps = [
        "//engine/src:include_root",
        "//engine/src/flutter/benchmarking",
    ],
)
'''),
      );
      // A testonly executable named neither *tests nor in benchmarkRuns.
      final GnFileEvaluation binary = await evaluate('''
executable("display_list_region_benchmarks") {
  testonly = true
  sources = [ "benchmarking/dl_region_benchmarks.cc" ]
}
''');
      final String binaryOutput = emitBuildFile(binary, gnPackage: '//flutter/display_list');
      expect(binaryOutput, contains('cc_binary(\n    name = "display_list_region_benchmarks",'));
      expect(binaryOutput, isNot(contains('tags')));
    });

    test('a testonly executable named *testrunner is a cc_test', () async {
      // licenses_cpp_testrunner: the gtest executable a builder runs from the
      // build directory rather than through run_tests.py.
      final GnFileEvaluation evaluation = await evaluate('''
executable("licenses_cpp_testrunner") {
  testonly = true
  sources = [ "src/catalog_unittests.cc" ]
  deps = [ "//flutter/third_party/googletest:gtest_main" ]
}

executable("runner") {
  sources = [ "src/main.cc" ]
}
''');
      final String output = emitBuildFile(evaluation, gnPackage: '//flutter/tools/licenses_cpp');
      expect(
        output,
        contains('cc_test(\n    name = "licenses_cpp_testrunner",\n    size = "large",'),
      );
      expect(output, contains('cc_binary(\n    name = "runner",'));
    });

    test('all_dependent_configs cross private deps; engine code gets FLUTTER_COPTS', () async {
      final String output = await convert('''
config("vulkan_public") {
  defines = [ "SK_VULKAN" ]
}

source_set("vulkan") {
  sources = [ "vk.cc" ]
  all_dependent_configs = [ ":vulkan_public" ]
}

source_set("gpu") {
  sources = [ "gpu.cc" ]
  deps = [ ":vulkan" ]
}

source_set("skia") {
  sources = [ "skia.cc" ]
  deps = [ ":gpu" ]
}

source_set("engine") {
  sources = [ "engine.cc" ]
  deps = [ "//flutter/fml" ]
}

source_set("engine_too") {
  sources = [ "engine_too.cc" ]
  public_configs = [ "//flutter:config" ]
}
''');
      // GN applies vulkan_public to gpu and skia although they reach vulkan
      // through private deps.
      expect(
        output,
        contains('''
cc_library(
    name = "gpu",
    srcs = ["gpu.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        ":vulkan",
        ":vulkan_public",
        "//engine/src:include_root",
    ],
    alwayslink = True,
)
'''),
      );
      expect(
        output,
        contains('''
cc_library(
    name = "skia",
    srcs = ["skia.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        ":gpu",
        ":vulkan_public",
        "//engine/src:include_root",
    ],
    alwayslink = True,
)
'''),
      );
      // //flutter:config listed; a dependency on a file the converter cannot
      // read (no tree here) hands nothing.
      expect(
        output,
        contains('name = "engine",\n    srcs = ["engine.cc"],\n    copts = CHROMIUM_CODE_COPTS,'),
      );
      expect(
        output,
        contains('name = "engine_too",\n    srcs = ["engine_too.cc"],\n    copts = FLUTTER_COPTS,'),
      );
    });

    test("//flutter:config reaches a target as GN applies it: a dependency's public config, "
        'forwarded along public_deps only', () {
      // fml exports the config; impeller/geometry lists it privately (dl_path
      // depends on it and GN compiles dl_path without -Wunreachable-code);
      // compiler_lib hands fml's on through its public_deps (impellerc gets
      // it over a plain deps edge); a private deps edge forwards nothing.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/fml/BUILD.gn': '''
source_set("fml") {
  sources = [ "fml.cc" ]
  public_configs = [ "//flutter:config" ]
}
''',
        'flutter/impeller/geometry/BUILD.gn': '''
source_set("geometry") {
  sources = [ "geometry.cc" ]
  configs += [ "//flutter:config" ]
}
''',
        'flutter/impeller/compiler/BUILD.gn': '''
source_set("compiler_lib") {
  sources = [ "compiler.cc" ]
  public_deps = [ "//flutter/fml" ]
}
''',
        'flutter/example/BUILD.gn': '''
source_set("through_public") {
  sources = [ "through_public.cc" ]
  public_deps = [ "//flutter/fml" ]
}

source_set("through_private") {
  sources = [ "through_private.cc" ]
  deps = [ "//flutter/fml" ]
}

source_set("on_fml") {
  sources = [ "on_fml.cc" ]
  deps = [ "//flutter/fml" ]
}

source_set("on_geometry") {
  sources = [ "on_geometry.cc" ]
  deps = [ "//flutter/impeller/geometry" ]
}

source_set("on_compiler_lib") {
  sources = [ "on_compiler_lib.cc" ]
  deps = [ "//flutter/impeller/compiler:compiler_lib" ]
}

source_set("on_through_public") {
  sources = [ "on_through_public.cc" ]
  deps = [ ":through_public" ]
}

source_set("on_through_private") {
  sources = [ "on_through_private.cc" ]
  deps = [ ":through_private" ]
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/example/BUILD.gn'),
        gnPackage: '//flutter/example',
        tree: tree,
        forwardedFlags: DependencyResolver(tree: tree, assumptions: linuxHostAssumptions()),
      );
      String coptsOf(String name) {
        final RegExpMatch? match = RegExp(
          'name = "$name",\\n    srcs = \\["$name.cc"\\],\\n    copts = ([A-Z_]+),',
        ).firstMatch(output);
        return match?.group(1) ?? 'not found';
      }

      expect(coptsOf('on_fml'), 'FLUTTER_COPTS');
      expect(coptsOf('through_public'), 'FLUTTER_COPTS');
      expect(coptsOf('through_private'), 'FLUTTER_COPTS');
      expect(coptsOf('on_compiler_lib'), 'FLUTTER_COPTS');
      expect(coptsOf('on_through_public'), 'FLUTTER_COPTS');
      expect(coptsOf('on_geometry'), 'CHROMIUM_CODE_COPTS');
      expect(coptsOf('on_through_private'), 'CHROMIUM_CODE_COPTS');
    });

    test('hands the flags of a public config to the owner and its dependents', () async {
      // wuffs: the engine's GN turns warnings off for whoever includes it.
      const layout = OutputLayout.repository(
        '@wuffs',
        repositoryGnRoot: '//flutter/third_party/wuffs',
      );
      const wuffsGn = '''
config("wuffs_public") {
  include_dirs = [ "release/c" ]
  cflags = []
  if (is_clang) {
    cflags += [
      "-Wno-unused-function",
      "-Wno-c++11-narrowing",
    ]
  }
}

config("quiet") {
  cflags = [ "-w" ]
  cflags_c = [ "-std=c99" ]
}

source_set("wuffs") {
  public_configs = [ ":wuffs_public" ]
  configs += [ ":quiet" ]
  sources = [ "release/c/wuffs-v0.3.c" ]
}
''';
      final String wuffs = await convert(
        wuffsGn,
        gnPackage: '//flutter/third_party/wuffs',
        layout: layout,
      );
      // The owner compiles with the flags of both configs (-std= aside); the
      // public config is still a dependency for its include directory.
      expect(
        wuffs,
        contains('''
cc_library(
    name = "wuffs",
    srcs = ["release/c/wuffs-v0.3.c"],
    copts = CHROMIUM_CODE_COPTS + [
        "-Wno-unused-function",  # is_clang
        "-Wno-c++11-narrowing",  # is_clang
        "-w",
    ],
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [":wuffs_public"],
    alwayslink = True,
)
'''),
      );
      expect(
        wuffs,
        contains('cc_library(\n    name = "wuffs_public",\n    includes = ["release/c"],\n)'),
      );
      expect(wuffs, contains('cc_library(\n    name = "quiet",\n)'));

      // A dependent gets them from wuffs's own GN file, read from the tree
      // (dependency_resolver.dart).
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/wuffs/BUILD.gn': wuffsGn,
        'flutter/example/BUILD.gn': '''
source_set("gif_codec") {
  sources = [ "gif.cc" ]
  deps = [ "//flutter/third_party/wuffs" ]
}
''',
      });
      final String user = emitBuildFile(
        evaluateIn(tree, '//flutter/example/BUILD.gn'),
        gnPackage: '//flutter/example',
        tree: tree,
      );
      expect(
        user,
        contains('''
    copts = CHROMIUM_CODE_COPTS + [
        "-Wno-unused-function",  # from //flutter/third_party/wuffs
        "-Wno-c++11-narrowing",  # from //flutter/third_party/wuffs
    ],
'''),
      );
      expect(user, contains('        "@wuffs",\n    ],'));
      // Without a tree to read wuffs's file from, nothing says what it
      // hands on.
      expect(
        await convert('''
source_set("gif_codec") {
  sources = [ "gif.cc" ]
  deps = [ "//flutter/third_party/wuffs" ]
}
'''),
        contains('copts = CHROMIUM_CODE_COPTS,'),
      );

      // A config with flags that nothing in the file lists is an error.
      await expectLater(
        convert('''
config("unused") {
  cflags = [ "-Wall" ]
}
'''),
        throwsGnError(line: 2, message: 'cannot be propagated by Bazel'),
      );
    });

    test('hands the flags on along public_deps chains, under their conditions', () async {
      // flutter_vma: GN applies the Vulkan headers' and the allocator's
      // suppressions to whoever depends on flutter_vma, since it lists both
      // in public_deps, and so on down the chain; each hop is read from the
      // dependency's file.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/vulkan-deps/vulkan-headers/src/BUILD.gn': '''
config("vulkan_headers_config") {
  include_dirs = [ "include" ]
  if (is_clang) {
    cflags = [ "-Wno-redundant-parens" ]
  }
}

source_set("vulkan_headers") {
  public_configs = [ ":vulkan_headers_config" ]
}
''',
        'flutter/third_party/vulkan_memory_allocator/BUILD.gn': '''
config("vulkan_memory_allocator_config") {
  include_dirs = [ "include" ]
  cflags_cc = [ "-Wno-unused-private-field" ]
}

source_set("vulkan_memory_allocator") {
  public_configs = [ ":vulkan_memory_allocator_config" ]
}
''',
        'flutter/flutter_vma/BUILD.gn': '''
source_set("flutter_vma") {
  sources = [ "flutter_vma.cc" ]
  public_deps = [
    "//flutter/third_party/vulkan-deps/vulkan-headers/src:vulkan_headers",
    "//flutter/third_party/vulkan_memory_allocator",
  ]
  public_configs = [ "//flutter:config" ]
}
''',
        'flutter/vulkan/BUILD.gn': '''
source_set("vulkan") {
  sources = [ "vulkan.cc" ]
  deps = [ "//flutter/flutter_vma" ]
}

group("forwarding") {
  public_deps = [ "//flutter/flutter_vma" ]
}

group("private") {
  deps = [ "//flutter/flutter_vma" ]
}

source_set("in_release") {
  sources = [ "r.cc" ]
  public_deps = []
  if (flutter_runtime_mode == "release") {
    public_deps += [ "//flutter/flutter_vma" ]
  }
}
''',
        'flutter/shell/BUILD.gn': '''
source_set("through_group") {
  sources = [ "g.cc" ]
  deps = [ "//flutter/vulkan:forwarding" ]
}

source_set("stopped") {
  sources = [ "s.cc" ]
  deps = [ "//flutter/vulkan:private" ]
}

source_set("maybe") {
  sources = [ "m.cc" ]
  deps = [ "//flutter/vulkan:in_release" ]
}
''',
      });
      String convertIn(String package) {
        return emitBuildFile(evaluateIn(tree, '$package/BUILD.gn'), gnPackage: package, tree: tree);
      }

      // The owner compiles with what its public_deps hand it (the headers'
      // flag, under is_clang, which the host assumptions settle), each flag
      // in the attribute of its GN variable: the allocator's is a cflags_cc,
      // which GN gives C++ compiles alone.
      expect(
        convertIn('//flutter/flutter_vma'),
        contains('''
    copts = FLUTTER_COPTS + [
        "-Wno-redundant-parens",  # from //flutter/third_party/vulkan-deps/vulkan-headers/src:vulkan_headers
    ],
    cxxopts = [
        "-Wno-unused-private-field",  # from //flutter/third_party/vulkan_memory_allocator
    ],
'''),
      );
      // A dependent, two hops down.
      final String vulkan = convertIn('//flutter/vulkan');
      expect(
        vulkan,
        contains('''
    name = "vulkan",
    srcs = ["vulkan.cc"],
    copts = FLUTTER_COPTS + [
        "-Wno-redundant-parens",  # from //flutter/flutter_vma
    ],
    cxxopts = [
        "-Wno-unused-private-field",  # from //flutter/flutter_vma
    ],
'''),
      );
      // A group hands on what its public_deps hand it, and keeps what its
      // private deps hand it to itself; a conditional public dependency
      // hands on under its condition, which the dependent's copts take as
      // a select().
      final String shell = convertIn('//flutter/shell');
      expect(
        shell,
        contains('''
    name = "through_group",
    srcs = ["g.cc"],
    copts = FLUTTER_COPTS + [
        "-Wno-redundant-parens",  # from //flutter/vulkan:forwarding
    ],
    cxxopts = [
        "-Wno-unused-private-field",  # from //flutter/vulkan:forwarding
    ],
'''),
      );
      expect(
        shell,
        contains('    name = "stopped",\n    srcs = ["s.cc"],\n    copts = CHROMIUM_CODE_COPTS,\n'),
      );
      expect(
        shell,
        contains('''
    name = "maybe",
    srcs = ["m.cc"],
    copts = FLUTTER_COPTS + select({
        "//engine/src/flutter/common:runtime_mode_release": [
            "-Wno-redundant-parens",  # from //flutter/vulkan:in_release
        ],
        "//conditions:default": [],
    }),
    cxxopts = select({
        "//engine/src/flutter/common:runtime_mode_release": [
            "-Wno-unused-private-field",  # from //flutter/vulkan:in_release
        ],
        "//conditions:default": [],
    }),
'''),
      );
      // The owner of a conditional public dependency takes it under the
      // condition too.
      expect(
        vulkan,
        contains('''
    name = "in_release",
    srcs = ["r.cc"],
    copts = FLUTTER_COPTS + select({
        "//engine/src/flutter/common:runtime_mode_release": [
            "-Wno-redundant-parens",  # from //flutter/flutter_vma
        ],
        "//conditions:default": [],
    }),
    cxxopts = select({
        "//engine/src/flutter/common:runtime_mode_release": [
            "-Wno-unused-private-field",  # from //flutter/flutter_vma
        ],
        "//conditions:default": [],
    }),
'''),
      );
    });

    test("a dependency's flags follow the target's configs', each by its GN variable", () {
      // ANGLE's shape: a config of the target turns a warning on, and the
      // public config of a dependency turns it off for whoever includes its
      // headers. GN's command line has the dependency's flags last, so off
      // it is. The dependency's cflags_c and cflags_cc reach the C and the
      // C++ compiles alone, as GN's tools read them (the Impeller SDK's C
      // examples took the Vulkan allocator's cflags_cc until they did).
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/headers/BUILD.gn': '''
config("headers_config") {
  cflags = [ "-Wno-redundant-parens" ]
  cflags_c = [ "-Wno-c-only" ]
  cflags_cc = [ "-Wno-cxx-only" ]
}

source_set("headers") {
  public_configs = [ ":headers_config" ]
}
''',
        'flutter/user/BUILD.gn': '''
config("extra_warnings") {
  cflags = [ "-Wredundant-parens" ]
  cflags_cc = [ "-Wcxx-only" ]
}

source_set("user") {
  sources = [
    "u.c",
    "u.cc",
  ]
  configs += [ ":extra_warnings" ]
  deps = [ "//flutter/third_party/headers" ]
}
''',
      });
      final String user = emitBuildFile(
        evaluateIn(tree, '//flutter/user/BUILD.gn'),
        gnPackage: '//flutter/user',
        tree: tree,
      );
      expect(
        user,
        contains('''
    copts = CHROMIUM_CODE_COPTS + [
        "-Wredundant-parens",
        "-Wno-redundant-parens",  # from //flutter/third_party/headers
    ],
'''),
      );
      expect(
        user,
        contains('''
    conlyopts = [
        "-Wno-c-only",  # from //flutter/third_party/headers
    ],
'''),
      );
      expect(
        user,
        contains('''
    cxxopts = [
        "-Wcxx-only",
        "-Wno-cxx-only",  # from //flutter/third_party/headers
    ],
'''),
      );
    });

    test('derives the flags once per dependency file and reads the placeholder idiom', () async {
      // One resolver serves a run; a dependency whose file is absent, or
      // which GN defines twice (the real target under a condition, an empty
      // group otherwise), hands what the real target does.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/quiet/BUILD.gn': '''
config("quiet_public") {
  cflags = [ "-Wno-shadow" ]
}

if (is_linux) {
  source_set("quiet") {
    sources = [ "q.cc" ]
    public_configs = [ ":quiet_public" ]
  }
} else {
  group("quiet") {
  }
}
''',
        'flutter/a/BUILD.gn': '''
source_set("a") {
  sources = [ "a.cc" ]
  deps = [
    "//flutter/third_party/quiet",
    "//flutter/nowhere:nothing",
  ]
}
''',
        'flutter/b/BUILD.gn': '''
source_set("b") {
  sources = [ "b.cc" ]
  deps = [ "//flutter/third_party/quiet" ]
}
''',
      });
      final resolver = DependencyResolver(tree: tree, assumptions: linuxHostAssumptions());
      for (final package in <String>['//flutter/a', '//flutter/b']) {
        expect(
          emitBuildFile(
            evaluateIn(tree, '$package/BUILD.gn'),
            gnPackage: package,
            tree: tree,
            forwardedFlags: resolver,
          ),
          contains('"-Wno-shadow",  # from //flutter/third_party/quiet'),
        );
      }
      expect(resolver.flagsOf('//flutter/third_party/quiet:quiet'), <ForwardedFlag>[
        (condition: Condition.always, flag: const GnStringValue('-Wno-shadow'), variable: 'cflags'),
      ]);
      expect(resolver.flagsOf('//flutter/nowhere:nothing'), isEmpty);
      expect(DependencyResolver.none().flagsOf('//flutter/third_party/quiet:quiet'), isEmpty);
    });

    test('a dependency file outside the import policy says nothing; one the converter '
        'cannot evaluate is an error', () {
      // The Dart runtime's and abseil's files import outside the policy:
      // they hand nothing, as far as the converter can tell. A file within
      // the policy that fails to evaluate is the converter's own failure,
      // which must not pass as "no flags" (glslang's -Wno-conversion once
      // went missing that way).
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/foreign/BUILD.gn': '''
import("//somewhere/else.gni")
source_set("foreign") {
  sources = [ "f.cc" ]
}
''',
        'flutter/third_party/broken/BUILD.gn': '''
if (current_toolchain == unknown_toolchain) {
  source_set("broken") {
    sources = [ "b.cc" ]
  }
}
''',
      });
      final resolver = DependencyResolver(tree: tree, assumptions: linuxHostAssumptions());
      expect(resolver.flagsOf('//flutter/third_party/foreign:foreign'), isEmpty);
      expect(
        () => resolver.flagsOf('//flutter/third_party/broken:broken'),
        throwsGnError(line: 1, message: 'needs both values to be known'),
      );
    });

    test('zip_bundle: entries by destination, sources resolved to their producers', () async {
      // font_subset's shape: the executable's output_name, a copy into the
      // build root, a shared library, a source file, an entry under the
      // runtime mode, and the block's helpers.
      final String output = await convert(
        r'''
import("//flutter/build/zip_bundle.gni")

executable("_tool") {
  output_name = "tool"
  sources = [ "a.cc" ]
}

shared_library("engine_library") {
  output_name = "engine"
  sources = [ "b.cc" ]
}

copy("copy_headers") {
  sources = [ "embedder.h" ]
  outputs = [ "$root_out_dir/flutter_embedder.h" ]
}

zip_bundle("bundle") {
  if (is_mac) {
    output = "darwin-${target_cpu}/tool.zip"
  } else {
    output = "${full_target_platform_name}/tool.zip"
  }
  tool_bin = "tool"
  if (is_win) {
    tool_bin = "${tool_bin}.exe"
  }
  deps = [ ":_tool", ":engine_library", ":copy_headers" ]
  files = [
    {
      source = "$root_build_dir/$tool_bin"
      destination = tool_bin
    },
    {
      source = "README.md"
      destination = "docs/README.md"
    },
    {
      source = "$root_out_dir/flutter_embedder.h"
      destination = "flutter_embedder.h"
    },
  ]
  if (host_os == "linux") {
    files += [
      {
        source = "$root_out_dir/libengine.so"
        destination = "libengine.so"
      },
    ]
  }
  if (flutter_runtime_mode == "release") {
    files += [
      {
        source = "$root_build_dir/tool"
        destination = "extra/tool"
      },
    ]
  }
}
''',
        templates: <String>{'zip_bundle'},
      );
      expect(
        output,
        contains('''
zip_bundle(
    name = "bundle",
    files = {
        "tool": ":_tool",
        "docs/README.md": "README.md",
        "flutter_embedder.h": ":copy_headers",
        "libengine.so": ":engine_library",
    } | select({
        "//engine/src/flutter/common:runtime_mode_release": {"extra/tool": ":_tool"},
        "//conditions:default": {},
    }),
    output = "linux-x64/tool.zip",
    sources = {
        "tool": "tool",
        "flutter_embedder.h": "flutter_embedder.h",
        "libengine.so": "libengine.so",
    } | select({
        "//engine/src/flutter/common:runtime_mode_release": {"extra/tool": "tool"},
        "//conditions:default": {},
    }),
    deps = [
        ":_tool",
        ":copy_headers",
        ":engine_library",
    ],
)
'''),
      );
      // The copy into the build root converts; as it renames its file, the
      // Bazel file bears the layout's name.
      expect(
        output,
        contains(
          'gn_copy(\n    name = "copy_headers",\n    srcs = ["embedder.h"],\n'
          '    outs = ["flutter_embedder.h"],\n    outputs = ["\$root_out_dir/flutter_embedder.h"],\n)\n',
        ),
      );
      expect(output, isNot(contains('tool_bin')));
      // A copy into the build root that keeps its file's name lets the file
      // travel as it is.
      expect(
        await convert(r'''
copy("copy_icu") {
  sources = [ "data/icudtl.dat" ]
  outputs = [ "$root_out_dir/icudtl.dat" ]
}
'''),
        contains(
          'gn_copy(\n    name = "copy_icu",\n    srcs = ["data/icudtl.dat"],\n'
          '    outputs = ["\$root_out_dir/icudtl.dat"],\n)\n',
        ),
      );
      // An entry nothing produces.
      await expectLater(
        convert(
          r'''
import("//flutter/build/zip_bundle.gni")

zip_bundle("bundle") {
  output = "x.zip"
  files = [
    {
      source = "$root_build_dir/nothing"
      destination = "nothing"
    },
  ]
}
''',
          templates: <String>{'zip_bundle'},
        ),
        throwsGnError(
          line: 5,
          message:
              r'no target of this file or of the deps of bundle produces $root_out_dir/nothing',
        ),
      );
      // An argument the mapping lacks, as opposed to a helper the block reads.
      await expectLater(
        convert(
          '''
import("//flutter/build/zip_bundle.gni")

zip_bundle("bundle") {
  output = "x.zip"
  files = []
  strip = true
}
''',
          templates: <String>{'zip_bundle'},
        ),
        throwsGnError(
          line: 6,
          message: 'argument strip is not handled by the zip_bundle macro mapping',
        ),
      );
    });

    test(
      'a framework bundle: the copies into it, package_framework.py, the archive over it',
      () async {
        // The embedder's FlutterEmbedder.framework: the shared library copied
        // under Versions/A (its build-directory path resolving to the target
        // that links it), the symlinks made by package_framework.py -- the
        // action known by its script, the rule declaring the links from its
        // arguments -- and the archive whose entries are the bundle directory
        // (every file placed under it) and the top-level links.
        final String output = await convert(
          r'''
import("//flutter/build/zip_bundle.gni")

shared_library("engine_library") {
  output_name = "engine"
  sources = [ "b.cc" ]
}

_framework_dir = "$root_out_dir/Engine.framework"

copy("copy_dylib") {
  sources = [ "$root_out_dir/libengine.dylib" ]
  outputs = [ "$_framework_dir/Versions/A/Engine" ]
  deps = [ ":engine_library" ]
}

copy("copy_headers") {
  sources = [ "embedder.h" ]
  outputs = [ "$_framework_dir/Versions/A/Headers/Engine.h" ]
}

action("generate_symlinks") {
  script = "//build/config/mac/package_framework.py"
  outputs = [
    "$root_build_dir/Engine.stamp",
    _framework_dir,
    "$_framework_dir/Headers",
  ]
  args = [
    "--framework",
    "Engine.framework",
    "--version",
    "A",
    "--contents",
    "Engine",
    "Headers",
    "--stamp",
    "Engine.stamp",
  ]
  deps = [ ":copy_dylib", ":copy_headers" ]
}

zip_bundle("framework_archive") {
  deps = [ ":generate_symlinks" ]
  output = "darwin-x64/Engine.framework.zip"
  files = [
    {
      source = _framework_dir
      destination = "Engine.framework"
    },
    {
      source = "$_framework_dir/Headers"
      destination = "Engine.framework/Headers"
    },
  ]
}

action("engine_xcframework") {
  script = "//flutter/sky/tools/create_xcframework.py"
  outputs = [ "$root_out_dir/Engine.xcframework" ]
  args = [
    "--frameworks",
    rebase_path(_framework_dir),
    "--name",
    "Engine",
    "--location",
    rebase_path(root_out_dir),
  ]
  deps = [ ":generate_symlinks" ]
}
''',
          templates: <String>{'zip_bundle'},
        );
        expect(
          output,
          contains('load("//build_defs/dist:framework.bzl", "framework_symlinks", "xcframework")'),
        );
        expect(
          output,
          contains('''
framework_symlinks(
    name = "generate_symlinks",
    args = [
        "--framework",
        "Engine.framework",
        "--version",
        "A",
        "--contents",
        "Engine",
        "Headers",
        "--stamp",
        "Engine.stamp",
    ],
    deps = [
        ":copy_dylib",
        ":copy_headers",
    ],
)
'''),
        );
        expect(
          output,
          contains(r'''
gn_copy(
    name = "copy_dylib",
    srcs = [":engine_library"],
    outs = ["Engine.framework/Versions/A/Engine"],
    outputs = ["$root_out_dir/Engine.framework/Versions/A/Engine"],
    deps = [":engine_library"],
)
'''),
        );
        expect(
          output,
          contains('''
zip_bundle(
    name = "framework_archive",
    files = {
        "Engine.framework": ":generate_symlinks",
        "Engine.framework/Headers": ":generate_symlinks",
    },
    output = "darwin-x64/Engine.framework.zip",
    sources = {
        "Engine.framework": "Engine.framework",
        "Engine.framework/Headers": "Engine.framework/Headers",
    },
    deps = [":generate_symlinks"],
)
'''),
        );
        expect(output, isNot(contains('package_framework.py')));
        // The xcframework over the bundle: the rule reads GN's arguments
        // with the bundle and the location as path tokens.
        expect(
          output,
          contains(r'''
xcframework(
    name = "engine_xcframework",
    args = [
        "--frameworks",
        "$(built Engine.framework)",
        "--name",
        "Engine",
        "--location",
        "$(built .)",
    ],
    deps = [":generate_symlinks"],
)
'''),
        );
      },
    );

    test("a target reached on one platform alone: the manifest's targetConditions", () async {
      // shell/platform/common's accessibility bridge: defined outright, but
      // only the macOS and Windows shells name it and only they compile it.
      // Evaluated as if inside `if (is_mac)`: incompatible elsewhere, and
      // what its block lists under is_mac is unconditional within it.
      final String output = await convert(
        r'''
source_set("bridge") {
  sources = [ "bridge.cc" ]
  if (is_mac) {
    sources += [ "bridge_mac.cc" ]
  }
  if (is_linux) {
    sources += [ "bridge_linux.cc" ]
  }
}

source_set("plain") {
  sources = [ "plain.cc" ]
}
''',
        assumptions: generationAssumptions(),
        targetConditions: <String, Condition>{'bridge': const ConditionVariable('is_mac')},
      );
      expect(
        output,
        contains('''
cc_library(
    name = "bridge",
    srcs = [
        "bridge.cc",
        "bridge_mac.cc",  # is_mac
    ],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
    deps = ["//engine/src:include_root"],
    alwayslink = True,
)
'''),
      );
      expect(output, isNot(contains('bridge_linux.cc')));
      expect(
        output,
        contains('''
cc_library(
    name = "plain",
    srcs = ["plain.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = ["//engine/src:include_root"],
    alwayslink = True,
)
'''),
      );
    });

    test('a target reached on two platforms: a targetConditions of two variables', () async {
      // The bridge with the Windows port's reach: the manifest says
      // `is_mac || is_win`, read as a file's condition is
      // (ConvertedFile.targetConditionsRead, the reading every user of the
      // manifest takes). Compatible with both; each platform's own files
      // under its key; what neither platform has, nowhere.
      final String output = await convert(
        r'''
source_set("bridge") {
  sources = [ "bridge.cc" ]
  if (is_mac) {
    sources += [ "bridge_mac.cc" ]
  }
  if (is_win) {
    sources += [ "bridge_win.cc" ]
  }
  if (is_linux) {
    sources += [ "bridge_linux.cc" ]
  }
}
''',
        assumptions: generationAssumptions().without(const <String>{'is_win'}),
        targetConditions: const ConvertedFile(
          '//flutter/shell/platform/common',
          targetConditions: <String, String>{'bridge': 'is_mac || is_win'},
        ).targetConditionsRead,
      );
      expect(
        output,
        contains('''
    target_compatible_with = select({
        "@platforms//os:macos": [],
        "@platforms//os:windows": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
'''),
      );
      expect(output, contains('"bridge_mac.cc",  # is_mac'));
      expect(output, contains('"bridge_win.cc",  # is_win'));
      expect(output, isNot(contains('bridge_linux.cc')));
    });

    test(
      'zip_bundle_from_file over a directory of the build directory is a build_directory_tree',
      () async {
        // The web SDK's archive (web_sdk/BUILD.gn): every entry is a source
        // under one directory of the build directory at its path below it,
        // `rebase_path(source, "$root_build_dir/<dir>")` -- a target's outputs
        // and literal paths alike -- so the archive is one tree over the
        // bundle's deps, which place their files there (BuildDirectoryInfo).
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/wsdk/BUILD.gn': r'''
import("//flutter/build/zip_bundle.gni")

copy("lib") {
  sources = [ "ui.dart" ]
  outputs = [ "$root_out_dir/flutter_web_sdk/lib/{{source_file_part}}" ]
}

copy("kernel") {
  sources = [ "platform.dill" ]
  outputs = [ "$root_out_dir/flutter_web_sdk/kernel/{{source_file_part}}" ]
}

zip_bundle_from_file("sdk_archive") {
  output = "flutter-web-sdk.zip"
  deps = [ ":kernel", ":lib" ]
  sources = get_target_outputs(":kernel")
  sources += [ "$root_out_dir/flutter_web_sdk/lib/ui.dart" ]
  if (is_wasm) {
    sources += [ "$root_out_dir/flutter_web_sdk/canvaskit/skwasm.wasm" ]
  }
  tmp_files = []
  foreach(source, sources) {
    tmp_files += [
      {
        source = rebase_path(source)
        destination = rebase_path(source, "$root_build_dir/flutter_web_sdk")
      },
    ]
  }
  files = tmp_files
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/wsdk/BUILD.gn', templates: <String>{'zip_bundle_from_file'}),
          gnPackage: '//flutter/wsdk',
          tree: tree,
        );
        expect(
          output,
          contains('''
build_directory_tree(
    name = "sdk_archive_tree",
    srcs = [
        ":kernel",
        ":lib",
    ],
    under = "flutter_web_sdk",
)

zip_bundle_from_file(
    name = "sdk_archive",
    output = "flutter-web-sdk.zip",
    trees = [":sdk_archive_tree"],
    deps = [
        ":kernel",
        ":lib",
    ],
)
'''),
        );
        // An entry at the build directory's root is not under a directory:
        // the plain bundle shape, entry by entry (a `rebase_path()` around
        // a source is the path itself).
        final String mixed = await convert(
          r'''
import("//flutter/build/zip_bundle.gni")

copy("lib") {
  sources = [ "ui.dart" ]
  outputs = [ "$root_out_dir/flutter_web_sdk/lib/ui.dart" ]
}

copy("version") {
  sources = [ "version" ]
  outputs = [ "$root_out_dir/version" ]
}

zip_bundle_from_file("mixed") {
  output = "mixed.zip"
  deps = [
    ":lib",
    ":version",
  ]
  files = [
    {
      source = rebase_path("$root_build_dir/flutter_web_sdk/lib/ui.dart")
      destination = "lib/ui.dart"
    },
    {
      source = rebase_path("$root_build_dir/version")
      destination = "version"
    },
  ]
}
''',
          templates: <String>{'zip_bundle_from_file'},
        );
        expect(mixed, isNot(contains('build_directory_tree')));
        expect(
          mixed,
          contains('''
    files = {
        "lib/ui.dart": ":lib",
        "version": ":version",
    },
'''),
        );
      },
    );

    test("zip_bundle: an entry produced by another file's target, through the resolver", () {
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/build/zip_bundle.gni': '',
        'flutter/compiler/BUILD.gn': '''
executable("impellerc") {
  sources = [ "c.cc" ]
}
''',
        'flutter/sdk/BUILD.gn': r'''
import("//flutter/build/zip_bundle.gni")

zip_bundle("sdk") {
  output = "sdk.zip"
  deps = [ "//flutter/compiler:impellerc" ]
  files = [
    {
      source = "$root_build_dir/impellerc"
      destination = "bin/impellerc"
    },
  ]
}
''',
      });
      final resolver = DependencyResolver(tree: tree, assumptions: linuxHostAssumptions());
      expect(
        emitBuildFile(
          evaluateIn(tree, '//flutter/sdk/BUILD.gn', templates: <String>{'zip_bundle'}),
          gnPackage: '//flutter/sdk',
          tree: tree,
          forwardedFlags: resolver,
        ),
        contains('files = {"bin/impellerc": "//engine/src/flutter/compiler:impellerc"}'),
      );
      expect(resolver.targetOf('//flutter/compiler:impellerc')?.rule, 'executable');
      expect(resolver.targetOf('//flutter/compiler:nothing'), isNull);
      expect(resolver.targetOf('//flutter/nowhere:nothing'), isNull);
    });

    test("zip_bundle: a Windows host's archive names what a DLL's link leaves beside it, and "
        'a header that a copy lays at the build root under its own name', () async {
      // build/archives' windows_flutter, under `host_os == "win"` (a cased
      // value for that file: windowsHostOsCases). GN's link leaves the
      // import library and the PDB beside flutter_windows.dll, named after
      // it; each is a target of that name, which flutter_shared_library
      // declares. The public headers are laid at the build root by one copy
      // whose output is a pattern; each is its source.
      String gn(String product) =>
          '''
import("//flutter/build/zip_bundle.gni")

copy("publish_headers") {
  sources = [
    "public/flutter_export.h",
    "public/flutter_messenger.h",
  ]
  outputs = [ "\$root_out_dir/{{source_file_part}}" ]
}

shared_library("flutter_windows") {
  sources = [ "w.cc" ]
}

if (host_os == "win") {
  zip_bundle("windows_flutter") {
    output = "windows/flutter.zip"
    deps = [
      ":flutter_windows",
      ":publish_headers",
    ]
    files = [
      {
        source = "\$root_out_dir/flutter_messenger.h"
        destination = "flutter_messenger.h"
      },
      {
        source = "\$root_out_dir/flutter_windows.dll"
        destination = "flutter_windows.dll"
      },
      {
        source = "\$root_out_dir/flutter_windows.dll.lib"
        destination = "flutter_windows.dll.lib"
      },
      {
        source = "\$root_out_dir/flutter_windows.dll.$product"
        destination = "flutter_windows.dll.$product"
      },
    ]
  }
}
''';
      Future<String> converted(String product, Map<String, GnValue> hostCases) => convert(
        gn(product),
        assumptions: Assumptions(hostCases),
        templates: <String>{'zip_bundle'},
      );
      final String output = await converted('pdb', windowsHostOsCases);
      expect(
        output,
        contains('''
zip_bundle(
    name = "windows_flutter",
    files = {
        "flutter_messenger.h": ":public/flutter_messenger.h",
        "flutter_windows.dll": ":flutter_windows",
        "flutter_windows.dll.lib": ":flutter_windows.dll.lib",
        "flutter_windows.dll.pdb": ":flutter_windows.dll.pdb",
    },
    output = "windows/flutter.zip",
    sources = {
        "flutter_messenger.h": "flutter_messenger.h",
        "flutter_windows.dll": "flutter_windows.dll",
        "flutter_windows.dll.lib": "flutter_windows.dll.lib",
        "flutter_windows.dll.pdb": "flutter_windows.dll.pdb",
    },
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_win": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
'''),
      );
      // The link leaves nothing else there that an archive may name: the
      // export file GN's tool lists beside the two is no target.
      await expectLater(
        converted('exp', windowsHostOsCases),
        throwsGnError(line: 22, message: r'produces $root_out_dir/flutter_windows.dll.exp'),
      );
      // Where a Windows machine is no host of the build (the Linux and Mac
      // hosts' cases alone), the branch is not there.
      expect(await converted('pdb', hostOsCases), isNot(contains('windows_flutter')));
    });

    test('zip_bundle: entries listed by loops, each header at its path below a directory', () {
      // The C++ client wrapper's archive: loops over lists that a .gni of
      // the core wrapper's has, the headers there by their absolute paths.
      // rebase_path(header, "//the/wrapper's/directory") is a header's
      // place in the archive: its path from that directory.
      String gn(String directory) =>
          '''
import("//flutter/build/zip_bundle.gni")
import("//flutter/common/wrapper/files.gni")

_wrapper_includes = [ "include/flutter/w.h" ]

zip_bundle("archive") {
  output = "wrapper.zip"
  tmp_files = []
  foreach(source_file, core_sources) {
    tmp_files += [
      {
        source = "//flutter/common/wrapper/\$source_file"
        destination = "cpp_client_wrapper/\$source_file"
      },
    ]
  }
  headers = core_includes + core_internal_headers
  foreach(header, headers) {
    rebased_path = rebase_path(header, "$directory")
    tmp_files += [
      {
        source = header
        destination = "cpp_client_wrapper/\$rebased_path"
      },
    ]
  }
  foreach(header, _wrapper_includes) {
    rebased_path = rebase_path("//flutter/windows/wrapper/\$header",
                               "//flutter/windows/wrapper/")
    tmp_files += [
      {
        source = header
        destination = "cpp_client_wrapper/\$rebased_path"
      },
    ]
  }
  files = tmp_files
}

source_set("listed") {
  sources = rebase_path([
                          "include/flutter/w.h",
                          "//flutter/windows/wrapper/w.cc",
                        ],
                        "//flutter/windows/wrapper")
}
''';
      GnSourceTree tree(String directory) => sourceTree(<String, String>{
        'flutter/build/zip_bundle.gni': '',
        'flutter/common/wrapper/files.gni': '''
core_sources = [ "core.cc" ]
core_includes = get_path_info([
                                "include/flutter/a.h",
                                "include/flutter/b.h",
                              ],
                              "abspath")
core_internal_headers = get_path_info([ "impl.h" ], "abspath")
''',
        'flutter/common/wrapper/BUILD.gn': '',
        'flutter/common/wrapper/core.cc': '',
        'flutter/common/wrapper/impl.h': '',
        'flutter/common/wrapper/include/flutter/a.h': '',
        'flutter/common/wrapper/include/flutter/b.h': '',
        'flutter/windows/wrapper/BUILD.gn': gn(directory),
        'flutter/windows/wrapper/w.cc': '',
        'flutter/windows/wrapper/include/flutter/w.h': '',
      });
      GnFileEvaluation evaluated(GnSourceTree tree) => evaluateIn(
        tree,
        '//flutter/windows/wrapper/BUILD.gn',
        templates: <String>{'zip_bundle'},
        importPolicy: const ImportPolicy(
          evaluatedPrefixes: <String>{'//flutter/common/'},
          known: <String>{'//flutter/build/zip_bundle.gni'},
        ),
      );
      final GnSourceTree wrapper = tree('//flutter/common/wrapper');
      final GnFileEvaluation evaluation = evaluated(wrapper);
      expect(
        emitBuildFile(
          evaluation,
          gnPackage: '//flutter/windows/wrapper',
          // The core wrapper's files are another package's.
          layout: const OutputLayout.main(
            packages: <String>{
              'engine/src/flutter/common/wrapper',
              'engine/src/flutter/windows/wrapper',
            },
          ),
          tree: wrapper,
          forwardedFlags: DependencyResolver(tree: wrapper, assumptions: linuxHostAssumptions()),
        ),
        contains('''
zip_bundle(
    name = "archive",
    files = {
        "cpp_client_wrapper/core.cc": "//engine/src/flutter/common/wrapper:core.cc",
        "cpp_client_wrapper/include/flutter/a.h": "//engine/src/flutter/common/wrapper:include/flutter/a.h",
        "cpp_client_wrapper/include/flutter/b.h": "//engine/src/flutter/common/wrapper:include/flutter/b.h",
        "cpp_client_wrapper/impl.h": "//engine/src/flutter/common/wrapper:impl.h",
        "cpp_client_wrapper/include/flutter/w.h": "include/flutter/w.h",
    },
    output = "wrapper.zip",
'''),
      );
      // A list of files, one written from this file's directory: each
      // one's path from the directory.
      expect(
        strings(
          evaluation.targets.singleWhere((GnTarget target) => target.name == 'listed'),
          'sources',
        ),
        <String>['include/flutter/w.h', 'w.cc'],
      );
      // A directory the headers are not below: GN spells such a path
      // through `..`; here it stays unknown, and an entry cannot be at it.
      expect(
        () => evaluated(tree('//flutter/common/other')),
        throwsGnError(line: 23, message: r'string expansion of $rebased_path is not supported'),
      );
    });

    test('zip_bundle: a complete static library under obj, by the name its platform '
        'gives it', () async {
      // The Impeller SDK's archive packs the static library from where
      // GN's tool leaves a complete one: obj/<the file's directory>, named
      // libimpeller.a, or impeller.lib on Windows, whose tools put nothing
      // before a library's name. Either file is the library's target.
      String gn(String windowsName) =>
          '''
import("//flutter/build/zip_bundle.gni")

source_set("objects") {
  sources = [ "a.cc" ]
}

static_library("static_library") {
  complete_static_lib = true
  output_name = "impeller"
  deps = [ ":objects" ]
}

zip_bundle("sdk") {
  output = "sdk.zip"
  deps = [ ":static_library" ]
  files = []
  if (is_win) {
    files += [
      {
        source = "\$root_build_dir/obj/flutter/example/$windowsName"
        destination = "lib/impeller.lib"
      },
    ]
  } else {
    files += [
      {
        source = "\$root_build_dir/obj/flutter/example/libimpeller.a"
        destination = "lib/libimpeller.a"
      },
    ]
  }
}
''';
      final open = Assumptions(const <String, GnValue>{
        'is_android': GnBoolValue(false),
        'is_fuchsia': GnBoolValue(false),
        'is_ios': GnBoolValue(false),
        'is_mac': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      Future<String> converted(String windowsName) =>
          convert(gn(windowsName), assumptions: open, templates: <String>{'zip_bundle'});
      expect(
        await converted('impeller.lib'),
        contains(
          '    files = select({\n'
          '        "@platforms//os:windows": {"lib/impeller.lib": ":static_library"},\n'
          '        "//conditions:default": {"lib/libimpeller.a": ":static_library"},\n'
          '    }),\n',
        ),
      );
      // Not under the name another platform's tools would give it.
      await expectLater(
        converted('libimpeller.lib'),
        throwsGnError(
          line: 18,
          message: r'produces $root_out_dir/obj/flutter/example/libimpeller.lib',
        ),
      );
    });

    test('zip_bundle: conditional destinations and names, a directory, a group', () {
      // build/archives' shapes: the patched SDK's layout by mode, the
      // artifacts' prefix with the mode's name, a directory source, a
      // source produced behind a group, an output of a hand-written tree.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/build/zip_bundle.gni': '',
        'flutter/shell/testing/BUILD.gn': '''
group("testing") {
  public_deps = [ ":flutter_tester" ]
}

executable("flutter_tester") {
  sources = [ "t.cc" ]
}
''',
        'flutter/build/archives/BUILD.gn': r'''
import("//flutter/build/zip_bundle.gni")

zip_bundle("flutter_patched_sdk") {
  file_suffix = ""
  path_prefix = "flutter_patched_sdk/"
  if (flutter_runtime_mode == "release") {
    file_suffix = "_product"
    path_prefix = "flutter_patched_sdk_product/"
  }
  output = "flutter_patched_sdk${file_suffix}.zip"
  files = [
    {
      source = "$root_out_dir/flutter_patched_sdk/platform_strong.dill"
      destination = "${path_prefix}platform_strong.dill"
    },
  ]
}

zip_bundle("artifacts") {
  deps = [ "//flutter/shell/testing" ]
  if (flutter_runtime_mode != "debug") {
    prefix = "$full_target_platform_name-$flutter_runtime_mode"
  } else {
    prefix = "$full_target_platform_name"
  }
  output = "$prefix/artifacts.zip"
  files = [
    {
      source = "$root_out_dir/flutter_tester"
      destination = "flutter_tester"
    },
  ]
  if (flutter_runtime_mode == "debug") {
    files += [
      {
        source = "//flutter/impeller/compiler/shader_lib"
        destination = "shader_lib"
      },
    ]
  }
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/build/archives/BUILD.gn', templates: <String>{'zip_bundle'}),
        gnPackage: '//flutter/build/archives',
        tree: tree,
        forwardedFlags: DependencyResolver(tree: tree, assumptions: linuxHostAssumptions()),
      );
      expect(
        output,
        contains('''
zip_bundle(
    name = "flutter_patched_sdk",
    files = select({
        "//engine/src/flutter/common:runtime_mode_release": {"flutter_patched_sdk_product/platform_strong.dill": "//engine/src/flutter/lib/snapshot:flutter_patched_sdk/platform_strong.dill"},
        "//conditions:default": {"flutter_patched_sdk/platform_strong.dill": "//engine/src/flutter/lib/snapshot:flutter_patched_sdk/platform_strong.dill"},
    }),
    output = select({
        "//engine/src/flutter/common:runtime_mode_release": "flutter_patched_sdk_product.zip",
        "//conditions:default": "flutter_patched_sdk.zip",
    }),
    sources = select({
        "//engine/src/flutter/common:runtime_mode_release": {"flutter_patched_sdk_product/platform_strong.dill": "flutter_patched_sdk/platform_strong.dill"},
        "//conditions:default": {"flutter_patched_sdk/platform_strong.dill": "flutter_patched_sdk/platform_strong.dill"},
    }),
)
'''),
      );
      expect(
        output,
        contains('''
zip_tree(
    name = "artifacts_shader_lib",
    srcs = ["//engine/src/flutter/impeller/compiler/shader_lib:all_files"],
    destination = "shader_lib",
    root = "engine/src/flutter/impeller/compiler/shader_lib",
)

zip_bundle(
    name = "artifacts",
    files = {"flutter_tester": "//engine/src/flutter/shell/testing:flutter_tester"},
    output = select({
        "//engine/src/flutter/common:runtime_mode_profile": "linux-x64-profile/artifacts.zip",
        "//engine/src/flutter/common:runtime_mode_release": "linux-x64-release/artifacts.zip",
        "//engine/src/flutter/common:runtime_mode_jit_release": "linux-x64-jit_release/artifacts.zip",
        "//engine/src/flutter/common:runtime_mode_debug": "linux-x64/artifacts.zip",
        "//conditions:default": None,
    }),
    sources = {"flutter_tester": "flutter_tester"},
    trees = select({
        "//engine/src/flutter/common:runtime_mode_debug": [":artifacts_shader_lib"],
        "//conditions:default": [],
    }),
    deps = ["//engine/src/flutter/shell/testing"],
)
'''),
      );
    });

    test('zip_bundle: every output of a copy at its build-directory path is a tree', () {
      // The GTK bundle's idiom: foreach over get_target_outputs() of the
      // headers' copy, each at rebase_path(source, root_build_dir), ahead of
      // the library and gen_snapshot; the loop variable is a helper.
      const gtk = r'''
import("//flutter/build/zip_bundle.gni")

_public_headers = [
  "public/flutter_linux/fl_view.h",
  "public/flutter_linux/flutter_linux.h",
]

shared_library("flutter_linux_gtk") {
  sources = [ "fl_view.cc" ]
}

copy("publish_headers_linux") {
  sources = _public_headers
  outputs = [ "$root_out_dir/flutter_linux/{{source_file_part}}" ]
}

zip_bundle("flutter_gtk") {
  prefix = "$full_target_platform_name-$flutter_runtime_mode/"
  output = "${prefix}${full_target_platform_name}-flutter-gtk.zip"
  deps = [
    ":flutter_linux_gtk",
    ":publish_headers_linux",
    "$dart_src/runtime/bin:gen_snapshot",
  ]
  sources = get_target_outputs(":publish_headers_linux")
  tmp_files = []
  foreach(source, sources) {
    tmp_files += [
      {
        source = source
        destination = rebase_path(source, "$root_build_dir")
      },
    ]
  }
  tmp_files += [
    {
      source = "$root_build_dir/libflutter_${host_os}_gtk.so"
      destination = "libflutter_${host_os}_gtk.so"
    },
    {
      source = "$root_build_dir/gen_snapshot"
      destination = "gen_snapshot"
    },
  ]
  files = tmp_files
}
''';
      // get_target_outputs() reads the copy through the source tree.
      String convertGtk(String gn) {
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/build/zip_bundle.gni': '',
          'flutter/shell/platform/linux/BUILD.gn': gn,
        });
        return emitBuildFile(
          evaluateIn(
            tree,
            '//flutter/shell/platform/linux/BUILD.gn',
            templates: <String>{'zip_bundle'},
          ),
          gnPackage: '//flutter/shell/platform/linux',
          tree: tree,
          forwardedFlags: DependencyResolver(tree: tree, assumptions: linuxHostAssumptions()),
        );
      }

      final String output = convertGtk(gtk);
      expect(
        output,
        contains('''
zip_tree(
    name = "flutter_gtk_publish_headers_linux",
    srcs = [":publish_headers_linux"],
    destination = "",
    root = "engine/src/flutter/shell/platform/linux/public",
)

zip_bundle(
    name = "flutter_gtk",
    files = {
        "libflutter_linux_gtk.so": ":flutter_linux_gtk",
        "gen_snapshot": "//engine/src/flutter/build/bazel/dart_wrap:gen_snapshot",
    },
    output = select({
        "//engine/src/flutter/common:runtime_mode_debug": "linux-x64-debug/linux-x64-flutter-gtk.zip",
        "//engine/src/flutter/common:runtime_mode_profile": "linux-x64-profile/linux-x64-flutter-gtk.zip",
        "//engine/src/flutter/common:runtime_mode_release": "linux-x64-release/linux-x64-flutter-gtk.zip",
        "//engine/src/flutter/common:runtime_mode_jit_release": "linux-x64-jit_release/linux-x64-flutter-gtk.zip",
        "//conditions:default": None,
    }),
    sources = {
        "libflutter_linux_gtk.so": "libflutter_linux_gtk.so",
        "gen_snapshot": "gen_snapshot",
    },
    trees = [":flutter_gtk_publish_headers_linux"],
    deps = [
        ":flutter_linux_gtk",
        ":publish_headers_linux",
        "//engine/src/flutter/build/bazel/dart_wrap:gen_snapshot",
    ],
)
'''),
      );
      expect(output, isNot(contains('tmp_files')));
      // The shapes a tree cannot say: a destination other than the
      // build-directory path, a copy whose outputs are not
      // `$root_out_dir/<dir>/{{source_file_part}}`, a source outside `<dir>`,
      // sources under different roots.
      void Function() variant(String from, String to) {
        expect(gtk, contains(from));
        return () => convertGtk(gtk.replaceFirst(from, to));
      }

      expect(
        variant(r'destination = rebase_path(source, "$root_build_dir")', 'destination = "x.h"'),
        throwsGnError(
          line: 45,
          message: "an entry over a target's outputs must place each at its build-directory path",
        ),
      );
      expect(
        variant(
          r'outputs = [ "$root_out_dir/flutter_linux/{{source_file_part}}" ]',
          r'outputs = [ "$root_out_dir/{{source_file_part}}" ]',
        ),
        throwsGnError(
          line: 45,
          message:
              r'the outputs of //flutter/shell/platform/linux:publish_headers_linux are not '
              r'`$root_out_dir/<dir>/{{source_file_part}}` over its sources',
        ),
      );
      expect(
        variant('"public/flutter_linux/fl_view.h"', '"fl_view.h"'),
        throwsGnError(
          line: 45,
          message:
              'fl_view.h of //flutter/shell/platform/linux:publish_headers_linux does not lie '
              'under a `flutter_linux` directory, as its output does',
        ),
      );
      expect(
        variant('"public/flutter_linux/fl_view.h"', '"other/flutter_linux/fl_view.h"'),
        throwsGnError(
          line: 45,
          message:
              'the sources of //flutter/shell/platform/linux:publish_headers_linux lie under '
              'different roots: engine/src/flutter/shell/platform/linux/other, '
              'engine/src/flutter/shell/platform/linux/public',
        ),
      );
    });

    test('a string expanding a conditional variable has a value per case', () async {
      final GnFileEvaluation evaluation = await evaluate(r'''
executable("tool") {
  suffix = ""
  if (flutter_runtime_mode == "release") {
    suffix = "_product"
  }
  output_name = "tool${suffix}"
  sources = [ "a.cc" ]
}
''');
      final GnTarget target = evaluation.targets.single;
      expect(
        target.variables['output_name']!.cases(target.location).map((GnScalarCase c) => '$c'),
        <String>[
          '[flutter_runtime_mode != "release"] "tool"',
          '[flutter_runtime_mode == "release"] "tool_product"',
        ],
      );
      // Two conditional variables in one string: a value per combination
      // of their cases, each under the conjunction; a combination that
      // cannot hold (`a` set in the release branch, `b` not) is left out.
      final GnFileEvaluation two = await evaluate(r'''
executable("tool") {
  a = ""
  b = ""
  if (flutter_runtime_mode == "release") {
    a = "x"
    b = "y"
  }
  output_name = "tool$a$b"
  sources = [ "a.cc" ]
}
''');
      final GnTarget tool = two.targets.single;
      expect(
        tool.variables['output_name']!.cases(tool.location).map((GnScalarCase c) => '$c'),
        <String>[
          '[flutter_runtime_mode != "release"] "tool"',
          '[flutter_runtime_mode == "release"] "toolxy"',
        ],
      );
    });

    test('a helper variable of a target block is ignored', () async {
      // The embedder's flutter_engine group.
      final String output = await convert('''
group("flutter_engine") {
  deps = []
  build_embedder_api = current_toolchain == host_toolchain || is_win
  if (build_embedder_api) {
    deps += [ ":a" ]
  }
}
''');
      expect(output, contains('deps = [\n        ":a",  # build_embedder_api\n    ],'));
      expect(output, isNot(contains('build_embedder_api =')));
    });

    test('a tree the checkout lacks: a path in it that is not found stops the conversion', () {
      // A checkout without `gclient sync` has no //third_party/zlib, and the
      // fetch-time conversion says which trees it lacks (--absent-tree). A
      // file looked for in one and not found is not "no such file", which a
      // dependency resolver takes for a file that says nothing: the
      // conversion would differ, silently, from a synced checkout's.
      final Directory root = Directory.systemTemp.createTempSync('gn_to_bazel_absent');
      addTearDown(() => root.deleteSync(recursive: true));
      void write(String path, String content) {
        File(p.join(root.path, path))
          ..createSync(recursive: true)
          ..writeAsStringSync(content);
      }

      write('.gn', 'buildconfig = "//BUILDCONFIG.gn"\nsecondary_source = "//secondary/"\n');
      write('third_party/deps/present/src/BUILD.gn', '');
      write('secondary/third_party/standin/BUILD.gn', '');
      final tree = GnSourceTree(
        root.path,
        gnBinary: gnBinary,
        absentTrees: const <String>[
          '//third_party/zlib',
          '//third_party/deps',
          '//third_party/standin',
        ],
      );
      expect(
        () => tree.resolve('//third_party/zlib/BUILD.gn'),
        throwsA(
          isA<AbsentTreeError>()
              .having((AbsentTreeError e) => e.tree, 'tree', '//third_party/zlib')
              .having((AbsentTreeError e) => e.path, 'path', '//third_party/zlib/BUILD.gn')
              .having(
                (AbsentTreeError e) => '$e',
                'message',
                startsWith('[absent-tree: //third_party/zlib] '),
              ),
        ),
      );
      // A tree nested in an absent one, itself present: its files are found,
      expect(
        tree.resolve('//third_party/deps/present/src/BUILD.gn'),
        endsWithPath('present/src/BUILD.gn'),
      );
      // a directory of it is there (no file, and not missing),
      expect(tree.resolve('//third_party/deps/present/src'), endsWithPath('present/src'));
      // and a file missing beside it is the absent tree's.
      expect(
        () => tree.resolve('//third_party/deps/other/BUILD.gn'),
        throwsA(isA<AbsentTreeError>()),
      );
      // The secondary source root stands in before a tree is missed.
      expect(
        tree.resolve('//third_party/standin/BUILD.gn'),
        endsWithPath('secondary/third_party/standin/BUILD.gn'),
      );
      // A file missing anywhere else is just missing,
      expect(tree.resolve('//flutter/none/BUILD.gn'), endsWithPath('flutter/none/BUILD.gn'));
      // as every missing file is where no tree is named absent.
      expect(
        GnSourceTree(root.path, gnBinary: gnBinary).resolve('//third_party/zlib/BUILD.gn'),
        endsWithPath('third_party/zlib/BUILD.gn'),
      );

      // The dependency resolver, which reads a dependency's file to learn
      // what it hands its dependents and takes a missing file for a
      // dependency that hands nothing, does not get to.
      final resolver = DependencyResolver(tree: tree, assumptions: linuxHostAssumptions());
      expect(() => resolver.targetOf('//third_party/zlib:zlib'), throwsA(isA<AbsentTreeError>()));
      expect(resolver.targetOf('//flutter/none:none'), isNull);
    });

    test('a GN path keeps the case of the file it is read off, on a Windows host too', () {
      // On a Windows host one directory can be spelled in any case, and
      // `path.canonicalize` answers that by lowercasing all of it. GN's
      // paths are told apart by their case, and so is everything keyed by
      // them: a fetch of @angle on such a host read
      // src/libANGLE/renderer/vulkan as `.../libangle/...`, found no entry
      // of the manifest for it and converted the file without what the
      // entry says. The tree reads a path in the case it is given.
      final tree = GnSourceTree('C:/b/Engine/src', gnBinary: 'gn', pathContext: p.windows);
      expect(tree.root, r'C:\b\Engine\src');
      expect(
        tree.gnPath(
          'C:/b/Engine/src/flutter/third_party/angle/src/libANGLE/renderer/vulkan/BUILD.gn',
        ),
        '//flutter/third_party/angle/src/libANGLE/renderer/vulkan/BUILD.gn',
      );
      // The root spelled in another case is the same directory there; what
      // lies under it keeps its own spelling.
      final String gl = tree.gnDirectory(
        r'c:\b\engine\SRC\flutter\third_party\angle\src\libANGLE\renderer\gl\BUILD.gn',
      );
      expect(gl, '//flutter/third_party/angle/src/libANGLE/renderer/gl');
      // Which is the name the manifest knows the file by, and the
      // lowercased one is not.
      expect(manifestEntry(gl), isNotNull);
      expect(manifestEntry(gl.toLowerCase()), isNull);
      // A file outside the root is still outside it.
      expect(() => tree.gnPath(r'C:\b\Other\src\BUILD.gn'), throwsA(isA<GnError>()));

      // The spelling itself: absolute, without `.` and `..`, the host's
      // separators, no letter changed -- where canonicalize changes them.
      expect(
        sourcePath('C:/b/Engine/src/../Out/./x.gn', context: p.windows),
        r'C:\b\Engine\Out\x.gn',
      );
      expect(p.windows.canonicalize('C:/b/Engine/Out/x.gn'), r'c:\b\engine\out\x.gn');
      expect(sourcePath('/b/Engine/src/../Out/./x.gn', context: p.posix), '/b/Engine/Out/x.gn');
      // Without a context, the host's: a relative path is under the
      // working directory.
      expect(sourcePath('x.gn'), p.join(p.current, 'x.gn'));
    });

    test('secondary source root: a BUILD.gn stands in for another directory', () {
      // wuffs: its BUILD.gn lives in //flutter/build/secondary.
      final GnSourceTree tree = sourceTree(<String, String>{
        '.gn':
            'buildconfig = "//BUILDCONFIG.gn"\nsecondary_source = "//flutter/build/secondary/"\n',
        'lib/lists.gni': 'lib_sources = [ "a.c" ]\n',
        'flutter/build/secondary/flutter/third_party/wuffs/BUILD.gn': '''
import("//lib/lists.gni")
import("//flutter/build/secondary/flutter/third_party/wuffs/more.gni")

config("wuffs_config") {
  include_dirs = [
    "release/c",
    "//flutter/build/secondary/flutter/third_party/wuffs/config",
  ]
  cflags = [
    "-Wno-unused-function",
    "-Wno-c++11-narrowing",
  ]
}

source_set("wuffs") {
  sources = lib_sources + more_sources
  public_configs = [ ":wuffs_config" ]
}
''',
        'flutter/build/secondary/flutter/third_party/wuffs/more.gni': 'more_sources = [ "b.c" ]\n',
      });
      expect(tree.secondarySource, '//flutter/build/secondary');
      final String file = tree.resolve('//flutter/third_party/wuffs/BUILD.gn');
      expect(file, endsWithPath('flutter/build/secondary/flutter/third_party/wuffs/BUILD.gn'));
      expect(tree.gnDirectory(file), '//flutter/third_party/wuffs');
      final GnFileEvaluation evaluation = evaluateIn(
        tree,
        '//flutter/third_party/wuffs/BUILD.gn',
        importPolicy: const ImportPolicy(
          evaluatedPrefixes: <String>{'//lib/', '//flutter/build/secondary/'},
        ),
      );
      expect(strings(evaluation.targets[1], 'sources'), <String>['a.c', 'b.c']);
      // Files beside the secondary BUILD.gn are mirrored into the repository.
      final String output = emitBuildFile(
        evaluation,
        gnPackage: '//flutter/third_party/wuffs',
        layout: OutputLayout.repository(
          '@wuffs',
          repositoryGnRoot: '//flutter/third_party/wuffs',
          secondarySource: tree.secondarySource,
        ),
      );
      // In GN's order -- the compiler's search order -- which buildifier
      // would reverse, so the list says not to.
      expect(
        output,
        contains(
          'includes = [\n        # do not sort\n        "release/c",\n        "config",\n    ],',
        ),
      );
    });

    test(
      "include_dirs keep GN's order, marked for buildifier when it is not buildifier's",
      () async {
        // freetype2: the directory with Flutter's public-macros.h (which hides
        // the API) ahead of the stock headers; sorted, the stock file wins.
        final String overriding = await convert('''
config("freetype_config") {
  include_dirs = [
    "include/freetype-flutter-config",
    "include",
  ]
}
''');
        expect(
          overriding,
          contains(
            'includes = [\n        # do not sort\n        "include/freetype-flutter-config",\n        "include",\n    ],',
          ),
        );
        // Already in buildifier's order: no mark.
        final String sorted = await convert('''
config("c") {
  include_dirs = [
    "include",
    "include/private",
  ]
}
''');
        expect(
          sorted,
          contains('includes = [\n        "include",\n        "include/private",\n    ],'),
        );
        expect(sorted, isNot(contains('do not sort')));
      },
    );

    test("an executable's include_dirs ride a helper library", () async {
      final String output = await convert('''
executable("tool") {
  sources = [ "tool.cc" ]
  include_dirs = [ "grpc" ]
}
''');
      expect(
        output,
        contains('''
cc_library(
    name = "tool_include_dirs",
    includes = ["grpc"],
)

cc_binary(
    name = "tool",
    srcs = ["tool.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        ":tool_include_dirs",
        "//engine/src:include_root",
    ],
)
'''),
      );
    });

    test('copy() becomes a gn_copy that records the destination', () async {
      expect(
        await convert(r'''
copy("shaders") {
  sources = [
    "a.glsl",
    "b.glsl",
  ]
  outputs = [ "$root_out_dir/shader_lib/{{source_file_part}}" ]
}
'''),
        contains(r'''
load("//build_defs/gn:gn_action.bzl", "gn_copy")

package(default_visibility = ["//visibility:public"])

gn_copy(
    name = "shaders",
    srcs = [
        "a.glsl",
        "b.glsl",
    ],
    outputs = ["$root_out_dir/shader_lib/{{source_file_part}}"],
)
'''),
      );
    });

    test('a copy relocating its sources under the gen dir produces them; a test reads them '
        'as data; a config local; a header-only library keeps its link flags', () async {
      // The GTK shell: the compiled GSettings schemas are copied to
      // assets/<name>/gschemas.compiled (GN's {{source_name_part}}), the
      // suite depends on the copy and reads the file at run time, the
      // disable_warnings config computes its flags in a local that GN's
      // unused-variable rule accepts because the block reads it, and
      // flutter_linux (no sources) lists the epoxy config, whose -lepoxy
      // the shared library's link needs.
      final String output = await convert(r'''
config("epoxy") {
  libs = [ "epoxy" ]
}

config("disable_warnings") {
  warning_flags = [ "-Wno-deprecated-volatile" ]
  cflags = warning_flags
  cflags_cc = warning_flags
}

source_set("sources") {
  sources = [ "a.cc" ]
  configs += [ ":disable_warnings" ]
}

source_set("shell") {
  configs += [ ":epoxy" ]
  public_deps = [ ":sources" ]
}

copy("gschemas") {
  testonly = true
  sources = [ "testing/gschemas/ubuntu-20.04.compiled" ]
  outputs = [ "$root_gen_dir/flutter/example/assets/{{source_name_part}}/gschemas.compiled" ]
}

executable("shell_unittests") {
  testonly = true
  sources = [ "a_test.cc" ]
  deps = [
    ":gschemas",
    ":sources",
  ]
}
''');
      expect(
        output,
        contains(
          'gn_copy(\n    name = "gschemas",\n    testonly = True,\n'
          '    srcs = ["testing/gschemas/ubuntu-20.04.compiled"],\n'
          '    outs = ["assets/ubuntu-20.04/gschemas.compiled"],\n'
          '    outputs = ["\$root_gen_dir/flutter/example/assets/{{source_name_part}}/gschemas.compiled"],\n)\n',
        ),
      );
      expect(output, contains('    data = [":gschemas"],\n'));
      expect(
        output,
        contains('    deps = [\n        ":sources",\n        "//engine/src:include_root",\n'),
      );
      // The local is nothing of the config's own; the flags are inlined in
      // the target that lists it.
      expect(output, contains('cc_library(\n    name = "disable_warnings",\n)\n'));
      expect(output, contains('    cxxopts = ["-Wno-deprecated-volatile"],\n'));
      // The header-only shell keeps the epoxy config's library (inlined, as
      // a private config of this file is) for the links that reach it.
      expect(
        output,
        contains(
          'cc_library(\n    name = "shell",\n    linkopts = ["-lepoxy"],\n'
          '    deps = [":sources"],\n)\n',
        ),
      );
    });

    test('a dependency on a snapshot template of the same file is data', () async {
      // //flutter/testing's fixture_test: in the profile mode its public_deps
      // name the VM service's AOT snapshot, whose ELF the fixtures load at
      // run time; the macro's target is files, not a library. (GN's
      // $target_gen_dir spelled out: the harness has no source tree.)
      final String output = await convert(
        r'''
dart_snapshot_kernel("vmservice_kernel") {
  dart_main = "fixtures/empty.dart"
  dart_kernel = "$root_gen_dir/flutter/example/assets/vmservice_kernel.bin"
}

dart_snapshot_aot("vmservice_snapshot") {
  dart_kernel = "$root_gen_dir/flutter/example/assets/vmservice_kernel.bin"
  dart_elf_filename = "libvmservice_snapshot.so"
  deps = [ ":vmservice_kernel" ]
}

source_set("fixture_test") {
  testonly = true
  sources = [ "fixture_test.cc" ]
  public_deps = [ "//flutter/common" ]
  if (flutter_runtime_mode == "profile") {
    public_deps += [ ":vmservice_snapshot" ]
  }
}
''',
        templates: <String>{'dart_snapshot_kernel', 'dart_snapshot_aot'},
      );
      expect(
        output,
        contains(
          'flutter_dart_snapshot_aot(\n    name = "vmservice_snapshot",\n'
          '    dart_elf_filename = "libvmservice_snapshot.so",\n'
          '    dart_kernel = "assets/vmservice_kernel.bin",\n'
          '    deps = [":vmservice_kernel"],\n)\n',
        ),
      );
      expect(
        output,
        contains(
          '    data = select({\n'
          '        "//engine/src/flutter/common:runtime_mode_profile": [\n'
          '            ":vmservice_snapshot",  # flutter_runtime_mode == "profile"\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(
        output,
        contains(
          '    deps = [\n        "//engine/src:include_root",\n        "//engine/src/flutter/common",\n    ],\n',
        ),
      );
    });

    test('a template invocation maps its files, labels, configs and scalars', () async {
      // The flatbuffers template's public config carries two generated
      // include directories: the package's own (the `includes` of the
      // config's library span the output tree too) and //flutter's, which
      // is the target whose `includes` already name that directory.
      final String output = await convert(
        r'''
config("schema_config") {
  include_dirs = [
    "$root_gen_dir/flutter",
    "$root_gen_dir/flutter/example",
    "include",
  ]
}

source_set("other") {
  sources = [ "other.cc" ]
}

flatbuffers("schema") {
  testonly = true
  flatbuffers = [ "schema.fbs" ]
  public_configs = [ ":schema_config" ]
  public_deps = [ "//flutter/third_party/flatbuffers" ]
  deps = [ ":other" ]
}
''',
        templates: <String>{'flatbuffers'},
      );
      expect(
        output,
        contains('''
load("@rules_cc//cc:defs.bzl", "cc_library")
load("//build_defs/cc:copts.bzl", "CHROMIUM_CODE_COPTS", "FLUTTER_LOCAL_DEFINES")
load("//build_defs/flatbuffers:flatbuffers.bzl", "flatbuffers")
'''),
      );
      expect(
        output,
        contains('''
cc_library(
    name = "schema_config",
    includes = [
        ".",
        "include",
    ],
    deps = ["//engine/src/flutter:config"],
)
'''),
      );
      expect(
        output,
        contains('''
flatbuffers(
    name = "schema",
    testonly = True,
    flatbuffers = ["schema.fbs"],
    deps = [
        ":other",
        ":schema_config",
        "@flatbuffers",
    ],
)
'''),
      );
      await expectLater(
        convert(
          '''
flatbuffers("schema") {
  flatbuffers = [ "schema.fbs" ]
  public_configs = [ "//build/config:mystery" ]
}
''',
          templates: <String>{'flatbuffers'},
        ),
        throwsGnError(line: 3, message: 'no Bazel dependency mapping for a flatbuffers macro'),
      );
    });

    test('an impeller_shaders invocation becomes the macro call', () async {
      // GN's `name` is the library name; a condition the assumptions decide
      // folds (is_linux), one they refute vanishes (metal_version under
      // is_mac).
      final String output = await convert(
        '''
impeller_shaders("entity_shaders") {
  name = "entity"
  if (is_linux) {
    vulkan_language_version = 130
  }
  if (is_mac && !is_ios) {
    metal_version = "2.3"
  }
  use_half_textures = true
  shaders = [
    "shaders/solid_fill.vert",
    "shaders/blending/advanced_blend.frag",
  ]
}
''',
        templates: <String>{'impeller_shaders'},
      );
      expect(
        output,
        contains('''
load("//build_defs/impeller:shaders.bzl", "impeller_shaders")

package(default_visibility = ["//visibility:public"])

impeller_shaders(
    name = "entity_shaders",
    library_name = "entity",
    shaders = [
        "shaders/solid_fill.vert",
        "shaders/blending/advanced_blend.frag",
    ],
    use_half_textures = True,
    vulkan_language_version = 130,
)
'''),
      );
      expect(
        templateMappings['impeller_shaders']!.innerTargetsOf('entity_shaders'),
        containsAll(<String>[
          'vk_entity_shaders',
          'impellerc_gles3_entity_shaders',
          'reflect_reflect_gles_entity_shaders',
        ]),
      );
    });

    test('a file of another package is labelled through it', () async {
      // The layout knows the main repository's packages; a fixture under
      // //flutter/txt is //engine/src/flutter/txt's file.
      const layout = OutputLayout.main(
        packages: <String>{'engine/src/flutter/txt', 'engine/src/flutter/example'},
      );
      expect(
        await convert('''
test_fixtures("fixtures") {
  fixtures = [
    "//flutter/txt/third_party/fonts/Roboto-Regular.ttf",
    "data/local.txt",
  ]
}
''', layout: layout),
        contains('''
flutter_test_fixtures(
    name = "fixtures",
    fixtures = [
        "data/local.txt",
        "//engine/src/flutter/txt:third_party/fonts/Roboto-Regular.ttf",
    ],
)
'''),
      );
      await expectLater(
        convert('''
test_fixtures("fixtures") {
  fixtures = [ "//flutter/elsewhere/font.ttf" ]
}
''', layout: layout),
        throwsGnError(line: 2, message: 'outside the package of the generated file'),
      );
    });

    test(
      "a file of the machine under host_os == \"mac\" is a host file under the host's setting",
      () async {
        // txt's and impeller/fixtures' test_fixtures copy a Mac's emoji font
        // by its absolute path under `host_os == "mac"`. With host_os a cased
        // value (the manifest's hostOsCases for those files), the comparison
        // is the host's setting and the file is @host_files' (a repository
        // of the machine's files GN names, present where they exist); any
        // other absolute path is an error. In the generation's own scope
        // host_os is a string and the branch folds away.
        const gn = '''
test_fixtures("fixtures") {
  fixtures = [ "data/local.txt" ]
  if (host_os == "mac") {
    fixtures += [ "/System/Library/Fonts/Apple Color Emoji.ttc" ]
  }
}
''';
        expect(
          await convert(gn, assumptions: Assumptions(hostOsCases)),
          contains('''
flutter_test_fixtures(
    name = "fixtures",
    fixtures = ["data/local.txt"] + select({
        "//engine/src/flutter/build/bazel:host_os_is_mac": [
            "@host_files//:System/Library/Fonts/Apple Color Emoji.ttc",  # host_os == "mac"
        ],
        "//conditions:default": [],
    }),
)
'''),
        );
        expect(
          await convert(
            gn,
            assumptions: Assumptions(const <String, GnValue>{'host_os': GnStringValue('linux')}),
          ),
          contains('''
flutter_test_fixtures(
    name = "fixtures",
    fixtures = ["data/local.txt"],
)
'''),
        );
        await expectLater(
          convert('''
test_fixtures("fixtures") {
  fixtures = [ "/Library/Fonts/Other.ttf" ]
}
'''),
          throwsGnError(line: 2, message: 'not among the host files'),
        );
      },
    );

    test('a relative path with .. resolves as GN resolves it', () async {
      // tonic's suite lists ../file_loader/file_loader_unittests.cc, a file
      // of the parent package; a Dart entry point is a single file.
      const layout = OutputLayout.main(
        packages: <String>{'engine/src/flutter', 'engine/src/flutter/example'},
      );
      final String output = await convert('''
test_fixtures("fixtures") {
  dart_main = "fixtures/main.dart"
  use_target_as_artifact_prefix = true
}
executable("example_unittests") {
  testonly = true
  sources = [
    "../file_loader/file_loader_unittests.cc",
    "sub/../local_unittest.cc",
  ]
}
''', layout: layout);
      expect(
        output,
        contains('''
flutter_test_fixtures(
    name = "fixtures",
    dart_main = "fixtures/main.dart",
    use_target_as_artifact_prefix = True,
)
'''),
      );
      expect(
        output,
        contains('''
    srcs = [
        "local_unittest.cc",
        "//engine/src/flutter:file_loader/file_loader_unittests.cc",
    ],
'''),
      );
      await expectLater(
        convert('''
source_set("x") {
  sources = [ "../../../../escape.cc" ]
}
'''),
        throwsGnError(line: 2, message: 'leaves the source root'),
      );
    });

    test("test_fixtures' dest names the package whose assets receive the files", () async {
      // lib/ui's shader fixtures: `dest = "$root_gen_dir/flutter/lib/ui"`,
      // the generated twin of a package the layout knows.
      const layout = OutputLayout.main(
        packages: <String>{'engine/src/flutter/lib/ui', 'engine/src/flutter/lib/ui/shaders'},
      );
      expect(
        await convert(
          r'''
impellerc("stages") {
  shaders = [ "a.frag" ]
  shader_target_flags = [ "--sksl" ]
  intermediates_subdir = "iplr"
  sl_file_extension = "iplr"
  iplr = true
}
test_fixtures("fixtures") {
  deps = [ ":stages" ]
  fixtures = get_target_outputs("//flutter/lib/ui/shaders:stages")
  dest = "$root_gen_dir/flutter/lib/ui"
}
''',
          gnPackage: '//flutter/lib/ui/shaders',
          layout: layout,
          templates: <String>{'test_fixtures', 'impellerc'},
        ),
        contains('''
flutter_test_fixtures(
    name = "fixtures",
    dest = "//engine/src/flutter/lib/ui",
    fixtures_targets = {":stages": []},
    deps = [":stages"],
)
'''),
      );
      await expectLater(
        convert(
          r'''
test_fixtures("fixtures") {
  fixtures = [ "a.png" ]
  dest = "$root_gen_dir/flutter/lib/ui/nowhere"
}
''',
          gnPackage: '//flutter/lib/ui/shaders',
          layout: layout,
        ),
        throwsGnError(line: 3, message: 'not a package the layout knows'),
      );
    });

    test('a copy() that renames its file produces the copy under the new name', () async {
      // general_shaders' no_uniforms_alt: a literal output (no {{source...}}
      // expansion) under the target_gen_dir is the point of the copy.
      expect(
        await convert(r'''
copy("alt") {
  sources = [ "$root_gen_dir/flutter/example/iplr/a.frag.iplr" ]
  outputs = [ "$root_gen_dir/flutter/example/iplr/alt.frag.iplr" ]
  deps = [ ":compile" ]
}
'''),
        contains(r'''
gn_copy(
    name = "alt",
    srcs = ["iplr/a.frag.iplr"],
    outs = ["iplr/alt.frag.iplr"],
    outputs = ["$root_gen_dir/flutter/example/iplr/alt.frag.iplr"],
    deps = [":compile"],
)
'''),
      );
    });

    test('a private config of another file is an implementation dependency', () async {
      // `../skia:skia_private` names a sibling directory's config; as a
      // private config its library applies to this target's compiles only.
      // The implicit name of a directory label is the directory's.
      expect(absoluteGnLabel('../../:x', package: '//a/b/c'), '//a:x');
      expect(absoluteGnLabel('../base', package: '//a/b', implicitName: true), '//a/base:base');
      expect(absoluteGnLabel(':x', package: '//a/b'), '//a/b:x');
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  configs += [ "../skia:skia_private" ]
  public_configs = [ "//flutter/impeller:impeller_public_config" ]
}

source_set("headers") {
  sources = [ "b.h" ]
  configs += [ "../skia:skia_private" ]
}
''');
      expect(
        output,
        contains('''
    implementation_deps = ["@skia//:skia_private"],
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        "//engine/src:include_root",
        "//engine/src/flutter/impeller:impeller_public_config",
    ],
    alwayslink = True,
)
'''),
      );
      // A header-only library compiles nothing for the config's defines to
      // apply to; the config stays for its link flags (implementation_deps
      // carries those on to the binaries), which reach dependents' links
      // in GN whether or not the target compiles.
      expect(
        output,
        contains(
          'cc_library(\n    name = "headers",\n    hdrs = ["b.h"],\n'
          '    implementation_deps = ["@skia//:skia_private"],\n)\n',
        ),
      );
    });

    test('output_name on a source_set is ignored; an import inside a target', () async {
      expect(
        await convert('''
source_set("x") {
  output_name = "libx"
  sources = [ "a.cc" ]
}
'''),
        contains('name = "x"'),
      );
      // GN brings a .gni's variables into the block's scope; a file already
      // imported at file level changes nothing, any other is refused.
      final GnSourceTree tree = sourceTree(<String, String>{
        'lib/lists.gni': 'example_sources = [ "a.cc" ]\n',
        'lib/other.gni': 'other_sources = [ "b.cc" ]\n',
        'pkg/BUILD.gn': '''
import("//lib/lists.gni")

source_set("x") {
  import("//lib/lists.gni")
  sources = example_sources
}
''',
        'bad/BUILD.gn': '''
source_set("x") {
  import("//lib/other.gni")
  sources = other_sources
}
''',
      });
      final GnFileEvaluation evaluation = evaluateIn(tree, '//pkg/BUILD.gn');
      expect(strings(evaluation.targets.single, 'sources'), <String>['a.cc']);
      expect(
        () => evaluateIn(tree, '//bad/BUILD.gn'),
        throwsGnError(line: 2, message: 'import of //lib/other.gni inside a target'),
      );
    });

    test('generated and foreign include directories', () async {
      // The root of the generated tree is the engine's include root; a
      // directory of another repository comes with the dependency on it.
      expect(
        await convert(r'''
source_set("x") {
  sources = [ "a.cc" ]
  include_dirs = [
    "$root_gen_dir",
    "//flutter/third_party/vulkan-deps/spirv-cross/src/",
  ]
  deps = [ "//third_party/spirv_cross_flutter" ]
}
'''),
        contains('''
# include_dirs: @spirv-cross// comes with the dependency on @spirv-cross.
cc_library(
    name = "x",
    srcs = ["a.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    deps = [
        "//engine/src:include_root",
        "@spirv-cross//:spirv_cross_flutter",
    ],
    alwayslink = True,
)
'''),
      );
      // Another package's generated directory has no target to stand for
      // it.
      await expectLater(
        convert(r'''
source_set("x") {
  sources = [ "a.cc" ]
  include_dirs = [ "$root_gen_dir/flutter/elsewhere" ]
}
'''),
        throwsGnError(line: 3, message: 'outside the package of the generated file'),
      );
    });

    test('rejects what it cannot express', () async {
      // Flags and defines on a header-only target apply to nothing, in GN as
      // here.
      expect(
        await convert('''
source_set("headers") {
  sources = [ "a.h" ]
  defines = [ "UNUSED" ]
  cflags = [ "-Wall" ]
}
'''),
        contains('cc_library(\n    name = "headers",\n    hdrs = ["a.h"],\n)\n'),
      );
      await expectLater(
        convert('''
source_set("x") {
  sources = [ "a.cc" ]
  deps = [ "//third_party/somewhere:else" ]
}
'''),
        throwsGnError(line: 3, message: 'no Bazel home for label //third_party/somewhere:else'),
      );
      await expectLater(
        convert('''
source_set("x") {
  sources = [ "a.cc" ]
  configs += [ "//build/config:mystery" ]
}
'''),
        throwsGnError(line: 3, message: 'config //build/config:mystery has no Bazel mapping'),
      );
      await expectLater(
        convert('''
action_foreach("x") {
  script = "x.py"
  sources = [ "a.txt" ]
  outputs = [ "x.h" ]
}
'''),
        throwsGnError(line: 1, message: 'action_foreach() is not converted yet'),
      );
    });

    test(
      "a shared_library is a flutter_shared_library under GN's name, named by its output",
      () async {
        // The macro (build_defs/cc/shared_library.bzl) declares the
        // platform's file -- lib<output_name>.so off the Apple platforms,
        // lib<output_name>.dylib on them -- and GN's name as an alias.
        final String output = await convert('''
shared_library("x_shared") {
  output_name = "x"
  sources = [ "a.cc" ]
  deps = [ ":y" ]
}
source_set("y") {
  sources = [ "y.cc" ]
}
''');
        expect(
          output,
          contains('''
flutter_shared_library(
    name = "x_shared",
    srcs = ["a.cc"],
    copts = CHROMIUM_CODE_COPTS,
    local_defines = FLUTTER_LOCAL_DEFINES,
    output_name = "x",
    deps = [
        ":y",
        "//engine/src:include_root",
        "//engine/src/flutter/build/bazel/toolchains:cxx_runtime",
    ],
)
'''),
        );
        expect(
          output,
          contains('load("//build_defs/cc:shared_library.bzl", "flutter_shared_library")'),
        );
        expect(output, isNot(contains('alias(')));
        // Without output_name the target's own name is the library's.
        expect(
          await convert('''
shared_library("z") {
  sources = [ "a.cc" ]
}
'''),
          contains(
            '    name = "z",\n    srcs = ["a.cc"],\n    copts = CHROMIUM_CODE_COPTS,\n    local_defines = FLUTTER_LOCAL_DEFINES,\n    output_name = "z",\n',
          ),
        );
        // A library named like the shared library's output would declare the
        // same libw.so; it gives the implicit output up.
        final String clash = await convert('''
source_set("w") {
  sources = [ "w.cc" ]
}
shared_library("w_shared") {
  output_name = "w"
  sources = [ "a.cc" ]
  deps = [ ":w" ]
}
''');
        expect(clash, contains('    name = "w",\n    srcs = ["w.cc"],\n'));
        expect(clash, contains('    linkstatic = True,\n'));
        expect(clash, contains('    name = "w_shared",\n'));
      },
    );

    test(
      r'an ldflags entry naming a source file becomes $(execpath) with a linker input',
      () async {
        // The embedder's shared library and its version script.
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/example/exports.lst': '',
          'flutter/example/BUILD.gn': r'''
shared_library("x") {
  sources = [ "a.cc" ]
  ldflags = [ "-Wl,--version-script=" + rebase_path("exports.lst", root_build_dir) ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          tree: tree,
        );
        expect(output, contains('    additional_linker_inputs = [":exports.lst"],\n'));
        expect(
          output,
          contains('    linkopts = ["-Wl,--version-script=\$(execpath :exports.lst)"],\n'),
        );
      },
    );

    test(
      'a linker input of another package: `inputs`, and a path that is an ldflags entry of its own',
      () async {
        // The iOS and the macOS frameworks' dylibs and the list of symbols
        // they do not export, a file of darwin/common: `inputs` names it, and
        // ldflags hands it to the linker as an entry of its own.
        const layout = OutputLayout.main(
          packages: <String>{'engine/src/flutter/common', 'engine/src/flutter/example'},
        );
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/common/unexported.sym': '',
          'flutter/example/BUILD.gn': r'''
shared_library("x") {
  sources = [ "a.cc" ]
  inputs = [ "//flutter/common/unexported.sym" ]
  ldflags = [
    "-Wl,-install_name,@rpath/X.framework/X",
    "-Xlinker",
    "-unexported_symbols_list",
    "-Xlinker",
    rebase_path(inputs[0], root_build_dir),
  ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          layout: layout,
          tree: tree,
        );
        // Once, though `inputs` and the flag both name the file. The label is
        // the other package's, which has to export the file (its appendix in
        // the manifest).
        expect(
          output,
          contains(
            '    additional_linker_inputs = ["//engine/src/flutter/common:unexported.sym"],\n',
          ),
        );
        expect(
          output,
          contains(r'''
    linkopts = [
        "-Wl,-install_name,@rpath/X.framework/X",
        "-Xlinker",
        "-unexported_symbols_list",
        "-Xlinker",
        "$(execpath //engine/src/flutter/common:unexported.sym)",
    ],
'''),
        );
      },
    );

    test(
      "a config's locals carry nothing; a define names a generated file by its run-time path",
      () async {
        // The embedder's embedder_jit_snapshot_setup: four paths computed in
        // `_`-prefixed locals from get_label_info(..., "target_gen_dir"), which
        // the test joins with GetSourcePath() (Bazel's: engine/src/).
        final GnSourceTree tree = sourceTree(<String, String>{
          'flutter/example/BUILD.gn': r'''
config("jit") {
  _label = "//flutter/lib/snapshot:vm_isolate_snapshot.bin"
  _dir = get_label_info(_label, "target_gen_dir")
  _data = "${_dir}/isolate_snapshot.bin"
  defines = [ "TEST_DATA=\"${_data}\"" ]
}

executable("x_unittests") {
  testonly = true
  sources = [ "a.cc" ]
  configs += [ ":jit" ]
}
''',
        });
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          tree: tree,
        );
        expect(
          output,
          contains(r'''
cc_library(
    name = "jit",
    defines = ["TEST_DATA=\\\"flutter/lib/snapshot/isolate_snapshot.bin\\\""],
)
'''),
        );
        expect(
          output,
          contains(
            r'    local_defines = FLUTTER_LOCAL_DEFINES + ["TEST_DATA=\\\"flutter/lib/snapshot/isolate_snapshot.bin\\\""],'
            '\n',
          ),
        );
        expect(output, isNot(contains('_dir')));
      },
    );
  });

  group('third-party GN of its own (SwiftShader, the Vulkan loader)', () {
    test(
      "a shared library's name loses GN's lib prefix; a Linux extension is the macro's",
      () async {
        // GN prepends `lib` to a shared library's output_name unless it is
        // there already (SwiftShader's libvk_swiftshader); the macro adds it
        // itself. The Khronos loader is libvulkan.so.1 on Linux.
        final String output = await convert('''
shared_library("swiftshader_libvulkan") {
  output_name = "libvk_swiftshader"
  sources = [ "a.cc" ]
}
shared_library("libvulkan") {
  output_name = "vulkan"
  if (is_linux) {
    output_extension = "so.1"
  }
  sources = [ "loader.c" ]
}
''', assumptions: generationAssumptions());
        expect(output, contains('    output_name = "vk_swiftshader",\n'));
        expect(output, contains('    linux_output_extension = "so.1",\n'));
        expect(output, contains('    output_name = "vulkan",\n'));
        // Any other shape of extension has no rendering.
        await expectLater(
          convert('''
shared_library("x") {
  output_extension = "so.2"
  sources = [ "a.cc" ]
}
''', assumptions: generationAssumptions()),
          throwsGnError(
            line: 2,
            message: 'output_extension of the shared library x is converted when it is one string under is_linux',
          ),
        );
      },
    );

    test("a shared library the build's own targets link names its install name", () async {
      // GN's mac toolchain gives a dylib no install name, so it is the path
      // the link wrote (./libvulkan.dylib): found by a test started in GN's
      // build directory, and by no Bazel test. The manifest's installNames
      // gives the Khronos loader `@rpath/libvulkan.dylib` (a Mac's ANGLE
      // links it directly), which the macro passes the dylib's link.
      const gn = '''
shared_library("libvulkan") {
  output_name = "vulkan"
  sources = [ "loader.c" ]
}
source_set("other") {
  sources = [ "a.cc" ]
}
''';
      final String output = await convert(
        gn,
        assumptions: generationAssumptions(),
        installNames: <String, String>{'libvulkan': '@rpath/libvulkan.dylib'},
      );
      expect(output, contains('    apple_install_name = "@rpath/libvulkan.dylib",\n'));
      // Nothing without the manifest's word.
      expect(
        await convert(gn, assumptions: generationAssumptions()),
        isNot(contains('apple_install_name')),
      );
      // The name must be a shared library of the file.
      await expectLater(
        convert(
          gn,
          assumptions: generationAssumptions(),
          installNames: <String, String>{'other': '@rpath/libother.dylib'},
        ),
        throwsGnError(line: 0, message: 'installNames names other'),
      );
    });

    test(
      "a shared library BUILDCONFIG.gn compiles without Windows' ThinLTO has the feature off",
      () {
        // BUILDCONFIG.gn's shared_library template takes the ThinLTO config
        // off the Khronos loader, by its label; a target may take it off
        // itself. Either is the Windows toolchain's feature turned off for the
        // target, and for no other.
        final GnSourceTree tree = sourceTree(<String, String>{
          'BUILDCONFIG.gn': thinLtoBuildconfig,
          'flutter/loader/BUILD.gn': '''
shared_library("libvulkan") {
  sources = [ "loader.c" ]
}
shared_library("other") {
  sources = [ "other.c" ]
}
source_set("removes") {
  sources = [ "a.cc" ]
  configs -= [ "//build/config/compiler:win_thin_lto" ]
}
source_set("plain") {
  sources = [ "b.cc" ]
}
''',
        });
        expect(tree.buildconfig, '//BUILDCONFIG.gn');
        final String output = emitBuildFile(
          evaluateIn(tree, '//flutter/loader/BUILD.gn', assumptions: generationAssumptions()),
          gnPackage: '//flutter/loader',
          tree: tree,
        );
        // A rule of the output, from its name to its last attribute.
        String rule(String name) {
          final int start = output.indexOf('    name = "$name",\n');
          expect(start, isNonNegative, reason: name);
          return output.substring(start, output.indexOf('\n)\n', start) + 1);
        }

        expect(
          rule('libvulkan'),
          contains('''
    features = [
        "-win_thin_lto",  # BUILDCONFIG.gn: configs -= //build/config/compiler:win_thin_lto
    ],
'''),
        );
        expect(
          rule('removes'),
          contains('''
    features = [
        "-win_thin_lto",  # configs -= //build/config/compiler:win_thin_lto
    ],
'''),
        );
        expect(rule('other'), isNot(contains('features')));
        expect(rule('plain'), isNot(contains('features')));
        // BUILDCONFIG.gn is among the files read: the conversion's depfile
        // names it, and a change of it converts again.
        expect(tree.loadedFiles, contains(endsWithPath('BUILDCONFIG.gn')));

        // A tree whose `.gn` names a file that is not there (the trees of
        // these tests): no library has the feature off.
        final GnSourceTree without = sourceTree(<String, String>{
          'flutter/loader/BUILD.gn': '''
shared_library("libvulkan") {
  sources = [ "loader.c" ]
}
''',
        });
        expect(
          emitBuildFile(
            evaluateIn(without, '//flutter/loader/BUILD.gn', assumptions: generationAssumptions()),
            gnPackage: '//flutter/loader',
            tree: without,
          ),
          isNot(contains('features')),
        );
      },
    );

    test("a compiled target's data_deps are its data", () async {
      // ANGLE's libEGL opens libGLESv2 by name at run time; GN's data_deps
      // place it beside libEGL in the build directory. Bazel's word for a
      // file a binary needs at run time is `data`, which the library's rule
      // (a cc_binary) takes.
      final String output = await convert('''
shared_library("libEGL") {
  sources = [ "egl.cc" ]
  data_deps = [ ":libGLESv2" ]
}
shared_library("libGLESv2") {
  sources = [ "gles.cc" ]
}
''', assumptions: generationAssumptions());
      expect(output, contains('    data = [":libGLESv2"],\n'));
      // On a library that is linked, what its users read at run time
      // (//flutter/testing:fixture_test and the VM service's AOT snapshot
      // in the profile mode): the library's `data`, with it wherever its
      // runfiles go.
      final String library = await convert(r'''
source_set("x") {
  sources = [ "a.cc" ]
  if (flutter_runtime_mode == "profile") {
    data_deps = [ ":y" ]
  }
}
copy("y") {
  sources = [ "y.txt" ]
  outputs = [ "$root_out_dir/y.txt" ]
}
''');
      expect(
        library,
        contains(
          '    data = select({\n'
          '        "//engine/src/flutter/common:runtime_mode_profile": [\n'
          '            ":y",  # flutter_runtime_mode == "profile"\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      // What a template forwards to a linked target stays unread, as the
      // template's other bookkeeping does: ANGLE's templates hand every
      // target of a sanitized build the symbolizer, which has no Bazel
      // home.
      final String forwarded = await convert('''
template("lib") {
  source_set(target_name) {
    forward_variables_from(invoker, "*")
  }
}
lib("x") {
  sources = [ "a.cc" ]
  data_deps = [ "//build/config/clang:llvm-symbolizer_data" ]
}
''');
      expect(forwarded, contains('    srcs = ["a.cc"],\n'));
      expect(forwarded, isNot(contains('data = ')));
    });

    test('a group that a compiled target depends on links its shared library through '
        'the import', () async {
      // On a Mac ANGLE reaches the Vulkan loader through two groups, one
      // with the loader's shared library in `public_deps` and one in
      // `deps`, which its Vulkan backend lists. GN links the library into
      // whatever depends on such a group, so the group's cc_library names
      // the library's import, as a compiled target does -- also where the
      // compiled target reaches the group through another group. A group
      // nothing compiled depends on is a set of things to build (the
      // embedder's `flutter_engine` over its dylib, from which the installs
      // take the file): the library itself.
      final String output = await convert('''
shared_library("libvulkan") {
  output_name = "vulkan"
  sources = [ "loader.c" ]
}
group("loader") {
  public_deps = [ ":libvulkan" ]
}
group("entry_points") {
  deps = [ ":libvulkan" ]
}
group("vulkan") {
  public_deps = [ ":loader" ]
}
source_set("backend") {
  sources = [ "backend.cc" ]
  deps = [
    ":entry_points",
    ":vulkan",
  ]
}
group("to_build") {
  deps = [ ":libvulkan" ]
}
group("all") {
  deps = [ ":to_build" ]
}
''', assumptions: generationAssumptions());
      expect('    deps = [":libvulkan_import"],\n'.allMatches(output), hasLength(2));
      expect('    deps = [":libvulkan"],\n'.allMatches(output), hasLength(1));
    });

    test('a shared library the tables give another target for takes no import', () {
      // A Mac's golden suite lists ANGLE's shared libraries, which its
      // playground opens by name: the tables name gl_wrap's facade for
      // them, a library that carries the files at run time. That target is
      // the dependency as it is; the import is for a shared library named
      // by its own label.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/angle/BUILD.gn': '''
shared_library("libEGL") {
  sources = [ "egl.cc" ]
}
shared_library("other") {
  sources = [ "other.cc" ]
}
''',
        'flutter/example/a.cc': '',
        'flutter/example/BUILD.gn': '''
source_set("suite") {
  sources = [ "a.cc" ]
  deps = [
    "//flutter/third_party/angle:libEGL",
    "//flutter/third_party/angle:other",
  ]
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/example/BUILD.gn'),
        gnPackage: '//flutter/example',
        tree: tree,
      );
      expect(
        output,
        contains('"//engine/src/flutter/build/bazel/gl_wrap:angle_shared_libraries",'),
      );
      expect(output, isNot(contains('angle_shared_libraries_import')));
      expect(output, contains('"@angle//:other_import",'));
    });

    test('an include directory outside the package needs a library that carries it', () async {
      // Bazel's `includes` is package-relative: a directory of another
      // package is a dependency on the library the table names for it, and
      // an error without one (the path would come out as a label).
      final String output = await convert('''
source_set("x") {
  include_dirs = [ "//flutter/third_party/angle/include", "include" ]
  sources = [ "a.cc" ]
}
''');
      expect(output, contains('    includes = ["include"],\n'));
      expect(output, contains('"@angle//:headers"'));
      await expectLater(
        convert('''
source_set("x") {
  include_dirs = [ "../other/include" ]
  sources = [ "a.cc" ]
}
'''),
        throwsGnError(
          line: 2,
          message: '../other/include is outside the package of the generated file',
        ),
      );
      // In a repository of several packages the path of a neighbour's
      // directory is a label (SwiftShader's Reactor names LLVM's include
      // roots): no directory for `includes`.
      const layout = OutputLayout.repository(
        '@example',
        repositoryGnRoot: '//flutter/third_party/example',
        packages: <String>{'', 'src/a', 'third_party/b'},
      );
      await expectLater(
        convert(
          '''
source_set("x") {
  include_dirs = [ "../../third_party/b/include" ]
  sources = [ "a.cc" ]
}
''',
          gnPackage: '//flutter/third_party/example/src/a',
          layout: layout,
        ),
        throwsGnError(
          line: 2,
          message:
              'include directory ../../third_party/b/include is in another package of the '
              'repository (//third_party/b:include)',
        ),
      );
    });

    test('a runtime mode there is none of is never the mode', () async {
      // //flutter/BUILD.gn: `flutter_runtime_mode == "debug" ||
      // flutter_runtime_mode == "debug_unopt"`. The argument's values are
      // debug, profile, release and jit_release.
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (flutter_runtime_mode == "debug" || flutter_runtime_mode == "debug_unopt") {
    sources += [ "debug.cc" ]
  }
  if (flutter_runtime_mode == "debug_unopt") {
    sources += [ "never.cc" ]
  }
  if (flutter_runtime_mode != "debug_unopt") {
    sources += [ "always.cc" ]
  }
}
''');
      expect(
        output,
        contains(
          '    srcs = [\n'
          '        "a.cc",\n'
          '        "always.cc",  # flutter_runtime_mode != "debug_unopt"\n'
          '    ] + select({\n'
          '        "//engine/src/flutter/common:runtime_mode_debug": [\n',
        ),
      );
      expect(output, isNot(contains('never.cc')));
    });

    test('a file read for its labels alone may define a name by two rules', () async {
      // shell/vmservice, a hand-written package: vmservice_snapshot_dill is
      // the frontend server's own compile in the AOT modes and a copy of the
      // snapshot's kernel otherwise. No one Bazel rule says both, so a
      // converted file stops there; the dependency resolver, which reads
      // such a file for its targets' names and kinds, keeps both.
      final GnBlock file = await parse('''
if (flutter_runtime_mode == "profile" || flutter_runtime_mode == "release") {
  flutter_frontend_server("dill") {
    main_dart = "main.dart"
    kernel_output = "x.dill"
    extra_args = [ "--no-link-platform" ]
  }
} else {
  copy("dill") {
    sources = [ "kernel_blob.bin" ]
    outputs = [ "x.dill" ]
  }
}
''');
      GnFileEvaluation read({required bool unlikeDefinitions}) => evaluateGnFile(
        file,
        assumptions: linuxHostAssumptions(),
        templates: templateMappings.keys.toSet(),
        externalVariables: knownExternalVariables,
        booleanVariables: knownBooleanVariables,
        unlikeDefinitions: unlikeDefinitions,
      );
      expect(
        () => read(unlikeDefinitions: false),
        throwsGnError(line: 8, message: 'target dill is defined more than once'),
      );
      expect(
        read(unlikeDefinitions: true).targets.map((GnTarget t) => '${t.rule} ${t.name}'),
        <String>['flutter_frontend_server dill', 'copy dill'],
      );
    });

    test('comparisons decided whatever the build is for', () async {
      // SwiftShader's GN: a CPU no build is for, a variable against itself,
      // and "is the ARC config among the target's default configs?".
      final String output = await convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (current_cpu == "mips64el") {
    sources += [ "mips.cc" ]
  }
  if (current_cpu != "loong64") {
    sources += [ "b.cc" ]
  }
  if (current_cpu != current_cpu) {
    sources += [ "cross.cc" ]
  }
  if (filter_include(configs, [ "//build/config/compiler:enable_arc" ]) != []) {
    sources += [ "arc.cc" ]
  }
  if (filter_include(configs, [ "//build/config/compiler:enable_arc" ]) == []) {
    sources += [ "c.cc" ]
  }
}
''', assumptions: generationAssumptions());
      expect(
        output,
        contains(
          '    srcs = [\n'
          '        "a.cc",\n'
          '        "b.cc",  # current_cpu != "loong64"\n'
          '        "c.cc",  # filter_include(configs, [ "//build/config/compiler:enable_arc" ]) == []\n'
          '    ],\n',
        ),
      );
      // One of BUILDCONFIG.gn's own configs would need the list modeled.
      await expectLater(
        convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (filter_include(configs, [ "//build/config/compiler:no_rtti" ]) != []) {
    sources += [ "rtti.cc" ]
  }
}
''', assumptions: generationAssumptions()),
        throwsGnError(line: 3, message: 'filter_include() of the default configs'),
      );
      // Windows' ThinLTO config is one of them.
      await expectLater(
        convert('''
source_set("x") {
  sources = [ "a.cc" ]
  if (filter_include(configs, [ "//build/config/compiler:win_thin_lto" ]) != []) {
    sources += [ "lto.cc" ]
  }
}
''', assumptions: generationAssumptions()),
        throwsGnError(line: 3, message: 'filter_include() of the default configs'),
      );
    });

    test("a debug build's optimized third-party code: configs swapped under is_debug", () async {
      // swiftshader.gni: `if (is_debug) { configs -= default_optimization;
      // configs += optimize }` -- the flags of the config added, under the
      // condition, on the compile and (for a target that links) the link.
      final String output = await convert('''
source_set("lib") {
  if (is_debug) {
    configs -= [ "//build/config/compiler:default_optimization" ]
    configs += [ "//build/config/compiler:optimize" ]
  }
  sources = [ "a.cc" ]
}
shared_library("so") {
  if (is_debug) {
    configs -= [ "//build/config/compiler:default_optimization" ]
    configs += [ "//build/config/compiler:optimize" ]
  }
  sources = [ "b.cc" ]
}
''', assumptions: generationAssumptions());
      // The compile flags on both, under `is_debug && (is_linux || is_mac)`.
      expect(
        '''
        ":when_is_debug_and_is_linux_or_is_mac": [
            "-O2",  # from //build/config/compiler:optimize
            "-fno-ident",  # from //build/config/compiler:optimize
            "-fdata-sections",  # from //build/config/compiler:optimize
            "-ffunction-sections",  # from //build/config/compiler:optimize
        ],
'''
            .allMatches(output),
        hasLength(2),
      );
      // The link flags on the shared library alone; --as-needed in a group of
      // its own, under `!is_asan` as well (common_optimize_on_ldflags leaves
      // it out under a sanitizer), after the other two as GN orders them.
      expect(
        '''
    linkopts = select({
        ":when_is_debug_and_is_linux": [
            "-Wl,-O2",  # from //build/config/compiler:optimize
            "-Wl,--gc-sections",  # from //build/config/compiler:optimize
        ],
        "//conditions:default": [],
    }) + select({
        ":when_is_debug_and_is_linux_and_not_is_asan": [
            "-Wl,--as-needed",  # from //build/config/compiler:optimize
        ],
        "//conditions:default": [],
    }) + select({
'''
            .allMatches(output),
        hasLength(1),
      );
      expect(
        output,
        contains(
          '    name = "when_is_debug_and_is_linux_and_not_is_asan",\n'
          '    match_all = [\n'
          '        "//engine/src/flutter/build/bazel:unoptimized",\n'
          '        "@platforms//os:linux",\n'
          '        "//engine/src/flutter/build/bazel:asan_disabled",\n'
          '    ],\n',
        ),
      );
      expect(
        '"-Wl,-dead_strip",  # from //build/config/compiler:optimize'.allMatches(output),
        hasLength(1),
      );
      // A file the Windows port has not reached is read with is_win false:
      // none of the config's flags for Windows.
      expect(output, isNot(contains('"/O1"')));
      expect(output, isNot(contains('/OPT:REF')));
    });

    test(
      "a debug build's optimized third-party code on Windows: clang-cl's flags, /OPT:REF",
      () async {
        // The same swap in a file of the Windows port (SwiftShader's): GN's
        // config has `/O1` and the flags it names with it on the compile
        // there, after the mode's `/Od`, and `/OPT:REF` on the link. A
        // Windows build without them compiles the driver unoptimized and
        // links a DLL twice the size of GN's.
        const from = '# from //build/config/compiler:optimize';
        final String output = await convert('''
source_set("lib") {
  if (is_debug) {
    configs -= [ "//build/config/compiler:default_optimization" ]
    configs += [ "//build/config/compiler:optimize" ]
  }
  sources = [ "a.cc" ]
}
shared_library("so") {
  if (is_debug) {
    configs -= [ "//build/config/compiler:default_optimization" ]
    configs += [ "//build/config/compiler:optimize" ]
  }
  sources = [ "b.cc" ]
}
''', assumptions: generationAssumptions().without(const <String>{'is_win'}));
        // The compile flags on both, in GN's order, under `is_debug && is_win`.
        expect(
          '''
        ":when_is_debug_and_is_win": [
            "/O1",  $from
            "/Ob2",  $from
            "/Oy-",  $from
            "/Gw",  $from
            "/Oi",  $from
        ],
'''
              .allMatches(output),
          hasLength(2),
        );
        // The link flag on the shared library alone.
        expect(
          '''
        ":when_is_debug_and_is_win": [
            "/OPT:REF",  $from
        ],
'''
              .allMatches(output),
          hasLength(1),
        );
        expect(
          output,
          contains(
            '    name = "when_is_debug_and_is_win",\n'
            '    match_all = [\n'
            '        "//engine/src/flutter/build/bazel:unoptimized",\n'
            '        "@platforms//os:windows",\n'
            '    ],\n',
          ),
        );
        // The other hosts' flags stand beside them, as before.
        expect('"-ffunction-sections",  $from'.allMatches(output), hasLength(2));
        expect('"-Wl,--gc-sections",  $from'.allMatches(output), hasLength(1));
      },
    );

    test("SwiftShader's config: its define on Windows, with its flags", () async {
      // The tree's root config, which every SwiftShader target lists
      // through the tree's templates and the engine's test utilities list
      // privately. The tables carry it: -Wno-shadow everywhere, -Os in an
      // optimized build off Windows, and on Windows the define GN has there
      // (`_ENABLE_EXTENDED_ALIGNED_STORAGE`), as a flag of the compile.
      const gn = '''
source_set("vulkan") {
  sources = [ "test_vulkan_context.cc" ]
  configs += [ "//flutter/third_party/swiftshader:swiftshader_config" ]
}
''';
      const from = '# from //flutter/third_party/swiftshader:swiftshader_config';
      final String reached = await convert(
        gn,
        assumptions: generationAssumptions().without(const <String>{'is_win'}),
      );
      expect(reached, contains('        "-Wno-shadow",  $from\n'));
      expect(
        reached,
        contains(
          ' + select({\n'
          '        "@platforms//os:windows": [\n'
          '            "-D_ENABLE_EXTENDED_ALIGNED_STORAGE",  $from\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    })',
        ),
      );
      expect('"-Os",  $from'.allMatches(reached), hasLength(1));
      // A file the Windows port has not reached: the flags, and no define.
      final String before = await convert(gn, assumptions: generationAssumptions());
      expect(before, contains('        "-Wno-shadow",  $from\n'));
      expect('"-Os",  $from'.allMatches(before), hasLength(1));
      expect(before, isNot(contains('_ENABLE_EXTENDED_ALIGNED_STORAGE')));
    });

    test("the Dart runtime's config has clang-cl's flags for a Windows target", () async {
      // runtime/BUILD.gn's dart_config, which //flutter/lib/io lists
      // privately: GNU-style flags off Windows, the optimization flags in
      // clang-cl's spelling on it. The tables have both
      // (ConfigDependency.windowsCopts), each for its side of is_win.
      const gn = '''
source_set("io") {
  sources = [ "dart_io.cc" ]
  configs += [ "//flutter/third_party/dart/runtime:dart_config" ]
}
''';
      const from = '# from //flutter/third_party/dart/runtime:dart_config';
      final String reached = await convert(
        gn,
        assumptions: generationAssumptions().without(const <String>{'is_win'}),
      );
      expect(
        reached,
        contains(
          '    }) + select({\n'
          '        "@platforms//os:windows": [\n'
          '            "/O2",  $from\n'
          '            "/Ob2",  $from\n'
          '            "/Oy-",  $from\n'
          '            "/Oi",  $from\n'
          '            "/Gw",  $from\n'
          '        ],\n'
          '        "//conditions:default": [],\n'
          '    }),\n',
        ),
      );
      expect(
        reached,
        contains(
          ' + select({\n'
          '        "@platforms//os:windows": [],\n'
          '        "//conditions:default": [\n'
          '            "-Wno-unused-parameter",  $from\n',
        ),
      );
      expect('"-fno-rtti",  $from'.allMatches(reached), hasLength(1));
      // A file the Windows port has not reached is read with is_win false:
      // the flags off Windows as they are, and none of the others.
      final String before = await convert(gn, assumptions: generationAssumptions());
      expect(before, contains('"-fno-rtti",  $from\n'));
      expect(before, contains('"-O2",  $from\n'));
      expect(before, isNot(contains('"/O2"')));
      expect(before, isNot(contains('@platforms//os:windows')));
    });

    test('a config of a sibling directory, named relative to this one', () {
      // SwiftShader's WSI: `configs = [ "../Vulkan:swiftshader_libvulkan_private_config" ]`,
      // a config of another file, which is read like one named absolutely.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/b/BUILD.gn': '''
config("b_private_config") {
  defines = [ "B_IMPLEMENTATION=1" ]
}
''',
        'flutter/a/BUILD.gn': '''
source_set("x") {
  configs += [ "../b:b_private_config" ]
  sources = [ "a.cc" ]
}
source_set("y") {
  configs += [ "//flutter/b:b_private_config" ]
  sources = [ "b.cc" ]
}
''',
      });
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/a/BUILD.gn'),
        gnPackage: '//flutter/a',
        tree: tree,
        forwardedFlags: DependencyResolver(tree: tree, assumptions: linuxHostAssumptions()),
      );
      expect(
        'implementation_deps = ["//engine/src/flutter/b:b_private_config"]'.allMatches(output),
        hasLength(2),
      );
    });
  });

  group('third-party GN behind templates of its own (ANGLE)', () {
    /// The items of [target]'s `configs` by the operator that put them there.
    Map<String, List<String>> configsByOperator(GnTarget target) {
      final result = <String, List<String>>{};
      for (final GnAssignment assignment in target.variables['configs']!.assignments) {
        result.putIfAbsent(assignment.op, () => <String>[]).addAll(<String>[
          for (final GnValue item in assignment.items) (item as GnStringValue).value,
        ]);
      }
      return result;
    }

    test("set_defaults() gives a file's own templates what their invocations start with", () {
      // angle.gni: an angle_source_set starts with the common configs and a
      // list of default configs to take off, which the template applies;
      // its tests start with the common ones less some (a list `-`).
      final GnSourceTree tree = sourceTree(<String, String>{
        'lib/templates.gni': '''
_common = [
  "//lib:internal",
  "//lib:warnings",
]
set_defaults("my_source_set") {
  configs = _common
  suppressed_configs = [ "//build/config/compiler:chromium_code" ]
}
set_defaults("my_test") {
  configs = _common - [ "//lib:warnings" ]
}
template("my_source_set") {
  source_set(target_name) {
    forward_variables_from(invoker,
                           "*",
                           [
                             "configs",
                             "suppressed_configs",
                           ])
    configs += invoker.configs
    configs -= invoker.suppressed_configs
  }
}
template("my_test") {
  executable(target_name) {
    forward_variables_from(invoker, "*", [ "configs" ])
    configs += invoker.configs
  }
}
''',
        'a/BUILD.gn': '''
import("//lib/templates.gni")

my_source_set("x") {
  sources = [ "a.cc" ]
  configs += [ "//lib:extra" ]
}

my_source_set("y") {
  sources = [ "b.cc" ]
}

my_test("t") {
  sources = [ "t.cc" ]
}
''',
      });
      final GnFileEvaluation evaluation = evaluateIn(tree, '//a/BUILD.gn');
      expect(evaluation.targets.map((GnTarget t) => t.name), <String>['x', 'y', 't']);
      expect(configsByOperator(evaluation.targets[0]), <String, List<String>>{
        '+=': <String>['//lib:internal', '//lib:warnings', '//lib:extra'],
        '-=': <String>['//build/config/compiler:chromium_code'],
      });
      // The defaults are each invocation's own copy.
      expect(configsByOperator(evaluation.targets[1]), <String, List<String>>{
        '+=': <String>['//lib:internal', '//lib:warnings'],
        '-=': <String>['//build/config/compiler:chromium_code'],
      });
      expect(configsByOperator(evaluation.targets[2]), <String, List<String>>{
        '+=': <String>['//lib:internal'],
      });
      expect(evaluation.targets[0].variables.containsKey('suppressed_configs'), isFalse);
    });

    test('a list less the items of another holds them, or is an error', () async {
      await expectLater(
        evaluate('''
_all = [
  "a.cc",
  "b.cc",
]
source_set("x") {
  sources = _all - [ "c.cc" ]
}
'''),
        throwsGnError(line: 6, message: 'which the list does not hold unconditionally'),
      );
    });

    test('target(type, name) invokes a template; a scope member in a string; a string '
        'and an integer', () {
      // ANGLE's libEGL_template is `target(invoker.target_type, target_name)`
      // over its own angle_static_library; its file names and labels are
      // made of the invoker's strings ("${invoker.output_name}_autogen.def"),
      // and a define of a number. Its import of
      // `//build_overrides//vulkan_headers.gni` has a doubled separator.
      final GnSourceTree tree = sourceTree(<String, String>{
        'lib/templates.gni': r'''
template("my_library") {
  source_set(target_name) {
    forward_variables_from(invoker, "*")
  }
}
template("my_libraries") {
  target(invoker.target_type, "${target_name}_${invoker.suffix}") {
    sources = [ "${invoker.directory}/a.cc" ]
    defines = [ "MODE=" + invoker.mode ]
  }
}
''',
        'a/BUILD.gn': '''
import("//lib//templates.gni")

my_libraries("x") {
  target_type = "my_library"
  suffix = "static"
  directory = "src"
  mode = 2
}
''',
      });
      final GnFileEvaluation evaluation = evaluateIn(tree, '//a/BUILD.gn');
      final GnTarget target = evaluation.targets.single;
      expect(target.name, 'x_static');
      expect(target.rule, 'source_set');
      expect(strings(target, 'sources'), <String>['src/a.cc']);
      expect(strings(target, 'defines'), <String>['MODE=2']);
    });

    test('rebase_path(files, base, from) is the files as paths under the base', () {
      // ANGLE's program version hashes every source that shapes a program
      // binary: each backend's own list, written relative to the backend's
      // directory, rebased to the root, where the action that reads them is
      // -- from a .gni, whose directory a relative `from` is relative to.
      final GnSourceTree tree = sourceTree(<String, String>{
        'lib/src/sources.gni': '''
_backend_sources = [
  "Context.cpp",
  "linux/Display.cpp",
]
hashed_sources = rebase_path(_backend_sources, "//lib", "backend/")
''',
        'lib/BUILD.gn': '''
import("//lib/src/sources.gni")

source_set("x") {
  sources = hashed_sources
}
''',
        'lib/src/outside.gni': '''
outside_sources = rebase_path([ "../../../other/a.cc" ], "//lib", "backend/")
''',
        'lib/outside/BUILD.gn': '''
import("//lib/src/outside.gni")

source_set("x") {
  sources = outside_sources
}
''',
      });
      final GnFileEvaluation evaluation = evaluateIn(tree, '//lib/BUILD.gn');
      expect(strings(evaluation.targets.single, 'sources'), <String>[
        'src/backend/Context.cpp',
        'src/backend/linux/Display.cpp',
      ]);
      expect(
        () => evaluateIn(tree, '//lib/outside/BUILD.gn'),
        throwsGnError(line: 1, message: '//other/a.cc is not below it'),
      );
    });

    test('rebase_path(files, base, from): a directory written in the branch that reads it, '
        'a generated file among the files', () {
      // ANGLE's Metal backend joins the hashed sources under
      // `if (angle_enable_metal)`, its directory a variable of that branch
      // (one case, under the branch's condition: the string the cases agree
      // on), and its list holds the header its shaders are compiled into
      // (`$root_gen_dir/angle/...`): no file below the base, and the same
      // file from wherever it is named, so it stays what it is.
      final GnSourceTree tree = sourceTree(<String, String>{
        'lib/src/sources.gni': r'''
_backend_sources = [
  "Context.mm",
  "$root_gen_dir/lib/shaders.h",
]
hashed_sources = [ "src/common.cpp" ]
if (is_mac) {
  _backend_dir = "backend/"
  hashed_sources += rebase_path(_backend_sources, "//lib", _backend_dir)
}
''',
        'lib/BUILD.gn': '''
import("//lib/src/sources.gni")

source_set("x") {
  sources = hashed_sources
}
''',
      });
      final GnFileEvaluation evaluation = evaluateIn(
        tree,
        '//lib/BUILD.gn',
        assumptions: generationAssumptions(),
      );
      expect(
        evaluation.targets.single.variables['sources']!.liveItems.map(
          (GnListItem item) => '${item.condition}: ${item.value}',
        ),
        <String>[
          'true: "src/common.cpp"',
          'is_mac: "src/backend/Context.mm"',
          'is_mac: "$genDirRoot/lib/shaders.h"',
        ],
      );
    });

    test('filter_include() of the configs sees what the block added', () async {
      // angle.gni's "is the ARC config there?" comes after the template
      // appended the invocation's configs.
      final GnFileEvaluation evaluation = await evaluate('''
source_set("x") {
  sources = [ "a.cc" ]
  configs += [ ":mine" ]
  if (filter_include(configs, [ "//build/config/compiler:enable_arc" ]) != []) {
    sources += [ "arc.mm" ]
  }
  if (filter_include(configs, [ ":mine" ]) != []) {
    sources += [ "mine.cc" ]
  }
}
''');
      expect(strings(evaluation.targets.single, 'sources'), <String>['a.cc', 'mine.cc']);
      // Asking for a config the block took off again would need the list
      // modeled.
      await expectLater(
        evaluate('''
source_set("x") {
  sources = [ "a.cc" ]
  configs += [ ":mine" ]
  configs -= [ ":mine" ]
  if (filter_include(configs, [ ":mine" ]) != []) {
    sources += [ "mine.cc" ]
  }
}
'''),
        throwsGnError(line: 5, message: 'which the target removed, is not supported'),
      );
    });

    test('write_file() is the generation log or an error', () async {
      final GnFileEvaluation evaluation = await evaluate(r'''
write_file("$root_build_dir/gn_logs.txt", [ "Generated." ])

source_set("x") {
  sources = [ "a.cc" ]
}
''');
      expect(evaluation.targets.single.name, 'x');
      await expectLater(
        evaluate(r'''
write_file("$root_build_dir/list.txt", [ "a.cc" ])

source_set("x") {
  sources = [ "a.cc" ]
}
'''),
        throwsGnError(line: 1, message: 'write_file() of'),
      );
    });

    test("a label of the file's own package written in full is the local one", () async {
      // ANGLE's root file names its own configs and targets through
      // `angle_root + ":name"`: local ones all the same -- a private config
      // inlined, a sibling by its short label.
      final String output = await convert('''
config("internal") {
  defines = [ "INTERNAL" ]
}

source_set("other") {
  sources = [ "b.cc" ]
}

source_set("lib") {
  sources = [ "a.cc" ]
  configs += [ "//flutter/example:internal" ]
  deps = [ "//flutter/example:other" ]
}
''');
      expect(output, contains('    local_defines = FLUTTER_LOCAL_DEFINES + ["INTERNAL"],\n'));
      expect(output, contains('        ":other",\n'));
      expect(output, isNot(contains('//engine/src/flutter/example:')));
    });

    test("an action's header is its public dependent's own, with the action's public config; "
        'a response file; a generated directory with a home', () {
      // ANGLE's version headers: actions that write under
      // `$root_gen_dir/angle` (a directory `angle` of the repository's
      // generated tree here: genDirHomes), with the include directory as
      // their public config; the library that publishes them
      // (`public_deps`); and the list of sources one of them hashes, too
      // long for a command line (`response_file_contents`).
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/angle/src/version.py': '',
        'flutter/third_party/angle/src/a.cpp': '',
        'flutter/third_party/angle/src/b.h': '',
        'flutter/third_party/angle/BUILD.gn': r'''
config("version_config") {
  include_dirs = [ "$root_gen_dir/angle" ]
}

action("version_id") {
  script = "src/version.py"
  _header = "$root_gen_dir/angle/Version.h"
  outputs = [ _header ]
  _hashed = [
    "src/a.cpp",
    "src/b.h",
  ]
  inputs = _hashed
  response_file_contents = rebase_path(_hashed, root_build_dir)
  args = [
    rebase_path(_header, root_build_dir),
    "{{response_file_name}}",
  ]
  public_configs = [ ":version_config" ]
}

source_set("version") {
  sources = [ "src/version.h" ]
  public_deps = [ ":version_id" ]
}

source_set("uses_privately") {
  sources = [ "src/a.cpp" ]
  deps = [ ":version_id" ]
}
''',
      });
      const layout = OutputLayout.repository(
        '@angle',
        repositoryGnRoot: '//flutter/third_party/angle',
      );
      final String output = emitBuildFile(
        evaluateIn(tree, '//flutter/third_party/angle/BUILD.gn'),
        gnPackage: '//flutter/third_party/angle',
        layout: layout,
        tree: tree,
      );
      expect(output, contains('    includes = ["angle"],\n'));
      expect(
        output,
        contains(r'''
gn_action(
    name = "version_id",
    args = [
        "$(gen angle/Version.h)",
        "{{response_file_name}}",
    ],
    inputs = [
        "src/a.cpp",
        "src/b.h",
    ],
    outputs = ["angle/Version.h"],
    response_file_contents = [
        "$(execpath :src/a.cpp)",
        "$(execpath :src/b.h)",
    ],
    script = "src/version.py",
)
'''),
      );
      // Published by the library that depends on it publicly; a source of
      // the one that depends on it privately. The config reaches both.
      expect(
        output,
        contains('    hdrs = [\n        "src/version.h",\n        ":version_id",\n    ],\n'),
      );
      expect(
        output,
        contains('    srcs = [\n        "src/a.cpp",\n        ":version_id",\n    ],\n'),
      );
      expect('    deps = [":version_config"],\n'.allMatches(output), hasLength(2));
    });

    test("a generated directory's home is each package's own; "
        "an action's generated input is the action that writes it", () {
      // ANGLE's Metal backend compiles its shaders in three actions of its
      // own package, each reading the file the one before wrote under
      // `$root_gen_dir/angle` -- which an action of that package can only
      // write within the package: a directory `angle` of the package's own
      // generated tree (genDirHomes). gn_action declares its outputs by
      // path, so the file a later action lists among its sources is the
      // action that writes it, and so is the header the backend lists among
      // its own. The root file's action that hashes the
      // sources lists the header the last of them writes (genDirFileOwners
      // names its package): the action again, by the dependency GN has on
      // it, and in the response file the path of that package's home.
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/third_party/angle/src/version.py': '',
        'flutter/third_party/angle/src/common.cpp': '',
        'flutter/third_party/angle/src/libANGLE/renderer/metal/wrapper.py': '',
        'flutter/third_party/angle/src/libANGLE/renderer/metal/embed.py': '',
        'flutter/third_party/angle/src/libANGLE/renderer/metal/shaders.metal': '',
        'flutter/third_party/angle/src/libANGLE/renderer/metal/Context.mm': '',
        'flutter/third_party/angle/src/libANGLE/renderer/metal/backend.cc': '',
        'flutter/third_party/angle/src/libANGLE/renderer/metal/BUILD.gn': r'''
_air = "$root_gen_dir/angle/shaders.air"
_library = "$root_gen_dir/angle/shaders.metallib"
_header = "$root_gen_dir/angle/mtl_internal_shaders_metallib.h"

config("shaders_config") {
  include_dirs = [ "$root_gen_dir/angle" ]
}

action("to_air") {
  script = "wrapper.py"
  sources = [ "shaders.metal" ]
  outputs = [ _air ]
  args = [
    "metal",
    rebase_path("shaders.metal", root_build_dir),
    "-o",
    rebase_path(_air, root_build_dir),
  ]
}

action("to_library") {
  script = "wrapper.py"
  sources = [ _air ]
  outputs = [ _library ]
  deps = [ ":to_air" ]
  args = [
    "metallib",
    rebase_path(_air, root_build_dir),
    "-o",
    rebase_path(_library, root_build_dir),
  ]
}

action("shaders") {
  script = "embed.py"
  sources = [ _library ]
  outputs = [ _header ]
  deps = [ ":to_library" ]
  args = [
    rebase_path(_library, root_build_dir),
    rebase_path(_header, root_build_dir),
  ]
  public_configs = [ ":shaders_config" ]
}

source_set("backend") {
  sources = [
    "backend.cc",
    _header,
  ]
  deps = [ ":shaders" ]
}
''',
        'flutter/third_party/angle/src/hashed.gni': r'''
_metal_sources = [
  "Context.mm",
  "$root_gen_dir/angle/mtl_internal_shaders_metallib.h",
]
hashed_sources = [ "src/common.cpp" ]
hashed_deps = []
if (is_mac) {
  _metal_dir = "libANGLE/renderer/metal/"
  hashed_sources +=
      rebase_path(_metal_sources, "//flutter/third_party/angle", _metal_dir)
  hashed_deps += [ "src/libANGLE/renderer/metal:shaders" ]
}
''',
        'flutter/third_party/angle/BUILD.gn': r'''
import("src/hashed.gni")

action("program_version") {
  script = "src/version.py"
  _header = "$root_gen_dir/angle/ProgramVersion.h"
  outputs = [ _header ]
  inputs = hashed_sources
  deps = hashed_deps
  response_file_contents = rebase_path(hashed_sources, root_build_dir)
  args = [
    rebase_path(_header, root_build_dir),
    "{{response_file_name}}",
  ]
}
''',
      });
      const metalPackage = '//flutter/third_party/angle/src/libANGLE/renderer/metal';
      const layout = OutputLayout.repository(
        '@angle',
        repositoryGnRoot: '//flutter/third_party/angle',
        packages: <String>{'', 'src/libANGLE/renderer/metal'},
      );
      final String metal = emitBuildFile(
        evaluateIn(tree, '$metalPackage/BUILD.gn'),
        gnPackage: metalPackage,
        layout: layout,
        tree: tree,
      );
      // The directory, the outputs and the paths the scripts are given: the
      // package's own `angle`.
      expect(metal, contains('    includes = ["angle"],\n'));
      expect(metal, contains('    outputs = ["angle/shaders.air"],\n'));
      expect(metal, contains('    outputs = ["angle/shaders.metallib"],\n'));
      expect(metal, contains('    outputs = ["angle/mtl_internal_shaders_metallib.h"],\n'));
      expect(metal, contains(r'"$(gen src/libANGLE/renderer/metal/angle/shaders.air)"'));
      // The file the action before wrote: that action.
      expect(metal, contains('    srcs = [":to_air"],\n'));
      expect(metal, contains('    srcs = [":to_library"],\n'));
      expect(metal, isNot(contains('"angle/shaders.air",')));
      // The header among the backend's sources: the action again, which the
      // dependency on it names already. No rule declares the file's label.
      expect(metal, contains('    srcs = [\n        "backend.cc",\n        ":shaders",\n    ],\n'));
      expect(metal, isNot(contains('":angle/mtl_internal_shaders_metallib.h"')));

      final String root = emitBuildFile(
        evaluateIn(
          tree,
          '//flutter/third_party/angle/BUILD.gn',
          assumptions: generationAssumptions(),
          importPolicy: const ImportPolicy(
            evaluatedPrefixes: <String>{'//flutter/third_party/angle/'},
          ),
        ),
        gnPackage: '//flutter/third_party/angle',
        layout: layout,
        tree: tree,
      );
      // The root file's own output stays in the root's `angle`.
      expect(root, contains('    outputs = ["angle/ProgramVersion.h"],\n'));
      final String inputs = root.substring(
        root.indexOf('    inputs = '),
        root.indexOf('    outputs = '),
      );
      expect(inputs, contains('"src/common.cpp"'));
      expect(inputs, contains('"//src/libANGLE/renderer/metal:Context.mm"'));
      expect(inputs, contains('"//src/libANGLE/renderer/metal:shaders"'));
      expect(inputs, isNot(contains('mtl_internal_shaders_metallib.h')));
      expect(
        root,
        contains(r'"$(gen src/libANGLE/renderer/metal/angle/mtl_internal_shaders_metallib.h)"'),
      );
    });

    test("an action's public config of another file is not converted", () {
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/example/gen.py': '',
        'flutter/example/BUILD.gn': r'''
action("gen") {
  script = "gen.py"
  outputs = [ "$target_gen_dir/gen.h" ]
  public_configs = [ "//flutter/other:config" ]
}

source_set("lib") {
  sources = [ "a.cc" ]
  deps = [ ":gen" ]
}
''',
      });
      expect(
        () => emitBuildFile(
          evaluateIn(tree, '//flutter/example/BUILD.gn'),
          gnPackage: '//flutter/example',
          tree: tree,
        ),
        throwsGnError(line: 4, message: 'a public config of the action gen is converted when'),
      );
    });

    test("a linking group's data_deps are dropped by the manifest's word alone", () async {
      // ANGLE's groups over the Vulkan loader name it as data: run-time
      // files, which a library of dependencies has no words for and the
      // suites get another way.
      const gn = '''
source_set("lib") {
  sources = [ "a.cc" ]
}

group("loader") {
  public_deps = [ ":lib" ]
  data_deps = [ "//flutter/other:libvulkan" ]
}
''';
      final String output = await convert(
        gn,
        uncarriedDataDeps: <String, String>{'loader': 'a suite places the loader itself'},
      );
      expect(
        output,
        contains(
          "# GN's data_deps are not carried (//flutter/other:libvulkan): a suite places the "
          'loader itself.\n',
        ),
      );
      expect(output, isNot(contains('libvulkan"')));
      await expectLater(
        convert(gn),
        throwsGnError(line: 7, message: 'variable data_deps of group loader is not converted yet'),
      );
      await expectLater(
        convert(gn, uncarriedDataDeps: <String, String>{'lib': 'not a group'}),
        throwsGnError(line: 0, message: 'uncarriedDataDeps names lib, which is not a group'),
      );
    });

    test('optimize_max in an optimized build; default configs taken off', () async {
      // angle.gni: `if (!is_debug) { configs -= default_optimization;
      // configs += optimize_max }`, and two of BUILDCONFIG.gn's configs
      // taken off every target (the source root as an include directory;
      // the Chromium plugin's checks), which add no flag here to take back.
      final String output = await convert('''
source_set("lib") {
  configs -= [
    "//build/config/compiler:default_include_dirs",
    "//build/config/clang:find_bad_constructs",
  ]
  if (!is_debug) {
    configs -= [ "//build/config/compiler:default_optimization" ]
    configs += [ "//build/config/compiler:optimize_max" ]
  }
  sources = [ "a.cc" ]
}
shared_library("so") {
  if (!is_debug) {
    configs -= [ "//build/config/compiler:default_optimization" ]
    configs += [ "//build/config/compiler:optimize_max" ]
  }
  sources = [ "b.cc" ]
}
''', assumptions: generationAssumptions());
      expect(output, contains('"-O2",  # from //build/config/compiler:optimize_max\n'));
      expect(output, contains('"//engine/src/flutter/build/bazel:optimized"'));
      expect(output, isNot(contains('default_include_dirs')));
      expect(output, isNot(contains('find_bad_constructs')));
      // The link of a target that links: :optimize's flags, --as-needed
      // without a sanitizer alone.
      expect(
        '''
    linkopts = select({
        ":when_not_is_debug_and_is_linux": [
            "-Wl,-O2",  # from //build/config/compiler:optimize_max
            "-Wl,--gc-sections",  # from //build/config/compiler:optimize_max
        ],
        "//conditions:default": [],
    }) + select({
        ":when_not_is_debug_and_is_linux_and_not_is_asan": [
            "-Wl,--as-needed",  # from //build/config/compiler:optimize_max
        ],
        "//conditions:default": [],
    }) + select({
'''
            .allMatches(output),
        hasLength(1),
      );
    });

    test("optimize_max on Windows: /O2 with :optimize's other flags, and the link's", () async {
      // The copy of the config has a branch for each host that builds ANGLE;
      // Windows' is /O2 (speed, where :optimize's /O1 is size) with the
      // inlining, the frame pointers and the data COMDATs, and /OPT:REF on
      // the link of what links.
      final String output = await convert(
        '''
source_set("lib") {
  if (!is_debug) {
    configs -= [ "//build/config/compiler:default_optimization" ]
    configs += [ "//build/config/compiler:optimize_max" ]
  }
  sources = [ "a.cc" ]
}
shared_library("so") {
  if (!is_debug) {
    configs -= [ "//build/config/compiler:default_optimization" ]
    configs += [ "//build/config/compiler:optimize_max" ]
  }
  sources = [ "b.cc" ]
}
''',
        assumptions: Assumptions(const <String, GnValue>{
          'is_android': GnBoolValue(false),
          'is_fuchsia': GnBoolValue(false),
          'is_ios': GnBoolValue(false),
          'is_mac': GnBoolValue(false),
          'is_qnx': GnBoolValue(false),
        }),
      );
      expect(
        '''
        ":when_not_is_debug_and_is_win": [
            "/O2",  # from //build/config/compiler:optimize_max
            "/Ob2",  # from //build/config/compiler:optimize_max
            "/Oy-",  # from //build/config/compiler:optimize_max
            "/Gw",  # from //build/config/compiler:optimize_max
        ],
'''
            .allMatches(output),
        hasLength(2),
      );
      expect(
        '''
        ":when_not_is_debug_and_is_win": [
            "/OPT:REF",  # from //build/config/compiler:optimize_max
        ],
'''
            .allMatches(output),
        hasLength(1),
      );
    });

    test("a define under another OS's negation keeps GN's place in a one-OS target", () async {
      // ANGLE's shared libEGL, a Mac's alone, has `EGLAPI=...` under
      // `!is_win` between defines it has everywhere. Within the target the
      // condition says nothing: the define is unconditional there, in the
      // place GN gave it and not behind the others (a command line in
      // another order is another action).
      final String output = await convert(
        '''
config("internal") {
  defines = [ "FROM_CONFIG" ]
}
shared_library("egl") {
  sources = [ "a.cc" ]
  configs += [ ":internal" ]
  defines = [ "FIRST" ]
  if (!is_win) {
    defines += [ "SECOND" ]
  }
  defines += [ "THIRD" ]
}
''',
        assumptions: Assumptions(const <String, GnValue>{
          'is_android': GnBoolValue(false),
          'is_fuchsia': GnBoolValue(false),
          'is_ios': GnBoolValue(false),
          'is_qnx': GnBoolValue(false),
        }),
        targetConditions: const <String, Condition>{'egl': ConditionVariable('is_mac')},
      );
      final int first = output.indexOf('"FIRST"');
      final int second = output.indexOf('"SECOND",  # !is_win');
      final int third = output.indexOf('"THIRD"');
      expect(first, greaterThan(0));
      expect(second, greaterThan(first));
      expect(third, greaterThan(second));
      expect(output, isNot(contains('select({\n        "@platforms//os:windows"')));
    });
  });

  group('builders', () {
    test('buildifierLabel writes a label as buildifier would', () {
      // The name is dropped when it repeats the package's last segment, the
      // repository's name for a root package; nothing else changes.
      expect(
        buildifierLabel('//engine/src/flutter/testing/dart:dart'),
        '//engine/src/flutter/testing/dart',
      );
      expect(
        buildifierLabel('//engine/src/flutter/testing/dart:other'),
        '//engine/src/flutter/testing/dart:other',
      );
      expect(
        buildifierLabel('//engine/src/flutter/testing/dart'),
        '//engine/src/flutter/testing/dart',
      );
      expect(buildifierLabel('@icu//:icu'), '@icu');
      expect(buildifierLabel('@icu//:data'), '@icu//:data');
      expect(buildifierLabel('//:flutter'), '//:flutter');
      expect(buildifierLabel(':dart'), ':dart');
    });

    // Builder files of the shapes ci/builders/linux_*.json has: a build
    // whose flags all map, one with a flag the Bazel build cannot express,
    // one of another platform, and ninja targets in each of GN's spellings.
    Map<String, BuilderConfig> configs(Map<String, String> files) {
      final Directory root = Directory.systemTemp.createTempSync('gn_to_bazel_builders');
      addTearDown(() => root.deleteSync(recursive: true));
      for (final MapEntry<String, String> file in files.entries) {
        File(p.join(root.path, file.key))
          ..createSync(recursive: true)
          ..writeAsStringSync(file.value);
      }
      final loader = BuildConfigLoader(buildConfigsDir: root);
      final Map<String, BuilderConfig> loaded = loader.configs;
      expect(loader.errors, isEmpty);
      return loaded;
    }

    String build(
      String name,
      String gn,
      List<String> ninja, {
      List<String> archives = const <String>[],
      String tests = '',
    }) {
      return '''
{
  "name": "$name",
  "gn": [${gn.split(' ').where((String s) => s.isNotEmpty).map((String s) => '"$s"').join(', ')}],
  "ninja": {"config": "$name", "targets": [${ninja.map((String s) => '"$s"').join(', ')}]},
  "archives": [${archives.isEmpty ? '' : '{"name": "$name", "base_path": "out/$name/zip_archives/", "type": "gcs", "include_paths": [${archives.map((String s) => '"$s"').join(', ')}], "realm": "production"}'}],
  "tests": [$tests],
  "drone_dimensions": ["os=Linux"],
  "gclient_variables": {}
}''';
    }

    String runTests(String name, String types) {
      return '{"name": "$name", "language": "python3", "script": "flutter/testing/run_tests.py", '
          '"parameters": ["--variant", "x", "--type", "$types"], "contexts": []}';
    }

    test('maps flags to configurations and ninja targets to install targets', () {
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'linux_host_engine.json':
            '''
{"builds": [
  ${build('ci/host_debug', '--target-dir ci/host_debug --runtime-mode debug --prebuilt-dart-sdk --no-lto --rbe --no-goma', <String>['flutter/build/archives:artifacts', 'flutter/tools/font_subset', 'sky_engine', 'flutter', 'flutter:unittests'], archives: <String>['out/ci/host_debug/zip_archives/linux-x64/artifacts.zip'])},
  ${build('ci/host_release', '--target-dir ci/host_release --runtime-mode=release --prebuilt-dart-sdk --no-lto', <String>['flutter/build/archives:flutter_patched_sdk'])},
  ${build('ci/host_debug_test', '--target-dir ci/host_debug_test --runtime-mode debug --prebuilt-dart-sdk --no-lto', <String>['flutter:unittests'], tests: '${runTests('Host Tests', 'dart,dart-host,engine,impeller-golden')}, {"name": "Lint", "language": "bash", "script": "flutter/ci/lint.sh", "parameters": [], "contexts": []}, {"name": "Tests of tools/gn", "language": "python3", "script": "flutter/tools/gn_test.py", "parameters": [], "contexts": []}, {"name": "Tests of the rules", "language": "python3", "script": "flutter/build/bazel/bazel_ci.py", "parameters": ["test", "//build_defs:tests"], "contexts": []}')},
  ${build('ci/host_debug_unopt', '--runtime-mode debug --unoptimized --asan --dart-debug', <String>['flutter/tools/font_subset', 'flutter/fml:fml_unittests'])},
  ${build('ci/host_profile_lto', '--runtime-mode profile --prebuilt-dart-sdk', <String>['flutter/tools/font_subset'])},
  ${build('ci/host_release_thin_lto', '--runtime-mode release --prebuilt-dart-sdk --thin-lto', <String>['flutter/tools/font_subset'])},
  ${build('ci/host_release_thin_no_lto', '--runtime-mode release --prebuilt-dart-sdk --thin-lto --no-lto', <String>['flutter/tools/font_subset'])},
  ${build('ci/android_debug', '--android --no-lto', <String>['flutter'])},
  ${build('ci/android_debug_x86', '--android --android-cpu=x86 --no-lto', <String>['flutter'])},
  ${build('ci/android_debug_arm64', '--target-dir ci/android_debug_arm64 --android --android-cpu=arm64 --no-lto --rbe --no-goma', <String>['flutter', 'flutter/shell/platform/android:abi_jars', 'flutter/shell/platform/embedder:embedder-archive'], archives: <String>['out/ci/android_debug_arm64/zip_archives/android-arm64/symbols.zip'])},
  ${build('ci/host_release_licenses', '--target-dir ci/host_release_licenses --runtime-mode release --no-lto --rbe --no-goma --enable-minimal-linux', <String>['flutter/tools/licenses_cpp', 'flutter/tools/licenses_cpp:licenses_cpp_testrunner'], tests: '{"name": "Run license_cpp unittests", "script": "out/ci/host_release_licenses/licenses_cpp_testrunner"}, {"name": "Run another runner", "script": "out/ci/host_release_licenses/other_testrunner"}')}
]}''',
        'mac_host_engine.json':
            '{"builds": [${build('ci/mac_host', '--runtime-mode debug --no-lto', <String>['flutter'])}]}',
        // Linux arm64: --target-os=linux --linux-cpu=arm64 is the arm64
        // platform (a Linux toolchain: --no-lto as the host's); another
        // --target-os is out of scope.
        'linux_arm_host_engine.json':
            '''
{"builds": [
  ${build('ci/linux_debug_arm64', '--target-dir ci/linux_debug_arm64 --runtime-mode debug --target-os=linux --linux-cpu=arm64 --prebuilt-dart-sdk --no-lto --rbe --no-goma', <String>['flutter/build/archives:artifacts'], archives: <String>['out/ci/linux_debug_arm64/zip_archives/linux-arm64/artifacts.zip'])},
  ${build('ci/fuchsia_debug_x64', '--target-os=fuchsia --fuchsia-cpu=x64 --runtime-mode debug --no-lto', <String>['flutter/shell/platform/fuchsia:fuchsia'])}
]}''',
        // The web: --web is the wasm platform, whose optimized build links
        // with LTO as GN's does (so --no-lto is what it cannot express);
        // --thin-lto is nothing there, as tools/gn reads it for no web build.
        'linux_web_engine_build.json':
            '''
{"builds": [
  ${build('ci/wasm_release', '--web --runtime-mode=release --no-rbe --no-goma', <String>['flutter/web_sdk:flutter_web_sdk_archive'], archives: <String>['out/wasm_release/zip_archives/flutter-web-sdk.zip'])},
  ${build('ci/wasm_profile', '--web --runtime-mode=profile --no-lto', <String>['flutter/web_sdk:flutter_web_sdk_archive'])},
  ${build('ci/wasm_release_thin_lto', '--web --runtime-mode=release --thin-lto', <String>['flutter/web_sdk:flutter_web_sdk_archive'])}
]}''',
        // The developer's configurations: linux/wasm_release sets what
        // ci/wasm_release sets (one configuration); linux/host_debug's
        // --no-stripped (the stripped setting off) parts it from
        // ci/host_debug's; macos/host_debug is the Mac's, after the Linux
        // builds, and keeps its OS beside Linux's host_debug.
        'local_engine.json':
            '''
{"builds": [
  ${build('linux/host_debug', '--runtime-mode debug --no-stripped --no-lto --rbe --no-goma', <String>[])},
  ${build('linux/host_debug_unopt', '--runtime-mode debug --unopt --no-stripped --no-lto', <String>[])},
  ${build('linux/wasm_release', '--web --runtime-mode=release --no-rbe --no-goma', <String>['flutter/web_sdk:flutter_web_sdk_archive'])},
  ${build('linux/wasm_debug_unopt', '--web --runtime-mode=debug --unoptimized --no-rbe --no-goma', <String>['flutter/web_sdk:flutter_web_sdk_archive'])},
  ${build('linux/android_debug_arm64', '--runtime-mode debug --android --android-cpu=arm64 --no-stripped --no-lto --rbe --no-goma', <String>[])},
  ${build('macos/host_debug', '--runtime-mode debug --no-stripped --no-lto --xcode-symlinks', <String>[])}
]}''',
      });
      final List<BuilderBuild> builds = builderBuilds(loaded);
      // CI's host_debug_unopt sets flags the developer's does not (asan, a
      // Debug VM): the developer's keeps the bare name, CI's its prefix.
      expect(builds.map((BuilderBuild b) => b.configName), <String>[
        'linux_debug_arm64',
        'ci_host_debug',
        'host_release',
        'host_debug_test',
        'ci_host_debug_unopt',
        'host_profile_lto',
        'host_release_thin_lto',
        'host_release_thin_no_lto',
        'android_debug',
        'android_debug_x86',
        'android_debug_arm64',
        'host_release_licenses',
        'wasm_release',
        'wasm_profile',
        'wasm_release_thin_lto',
        'host_debug',
        'host_debug_unopt',
        'wasm_release',
        'wasm_debug_unopt',
        'android_debug_arm64',
        'mac_host',
        'mac_host_debug',
      ]);
      expect(
        configsBazelrc(builds),
        contains('''
# linux_arm_host_engine.json: ci/linux_debug_arm64
#   --target-dir ci/linux_debug_arm64 --runtime-mode debug --target-os=linux --linux-cpu=arm64 --prebuilt-dart-sdk --no-lto --rbe --no-goma
build:linux_debug_arm64 --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:linux_arm64_debug

# linux_host_engine.json: ci/host_debug
#   --target-dir ci/host_debug --runtime-mode debug --prebuilt-dart-sdk --no-lto --rbe --no-goma
build:ci_host_debug --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_debug

# linux_host_engine.json: ci/host_release
#   --target-dir ci/host_release --runtime-mode=release --prebuilt-dart-sdk --no-lto
build:host_release --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_release

# linux_host_engine.json: ci/host_debug_test
#   --target-dir ci/host_debug_test --runtime-mode debug --prebuilt-dart-sdk --no-lto
build:host_debug_test --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_debug

# linux_host_engine.json: ci/host_debug_unopt
#   --runtime-mode debug --unoptimized --asan --dart-debug
build:ci_host_debug_unopt --compilation_mode=dbg --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_debug --//engine/src/flutter/build/bazel:asan --test_timeout=240,1200,3600,14400 --//engine/src/flutter/build/bazel/dart_wrap:dart_debug

# linux_host_engine.json: ci/host_profile_lto
#   --runtime-mode profile --prebuilt-dart-sdk
build:host_profile_lto --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=profile --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_profile --//engine/src/flutter/build/bazel:lto

# linux_host_engine.json: ci/host_release_thin_lto
#   --runtime-mode release --prebuilt-dart-sdk --thin-lto
build:host_release_thin_lto --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_release --//engine/src/flutter/build/bazel:lto --//engine/src/flutter/build/bazel:thin_lto

# linux_host_engine.json: ci/host_release_thin_no_lto
#   --runtime-mode release --prebuilt-dart-sdk --thin-lto --no-lto
build:host_release_thin_no_lto --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_release

# linux_host_engine.json: ci/android_debug
#   --android --no-lto
build:android_debug --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:android_arm_debug --//engine/src/flutter/build/bazel:stripped=false

# linux_host_engine.json: ci/android_debug_x86
#   --android --android-cpu=x86 --no-lto
# No configuration: the Bazel build cannot express
#   --android-cpu=x86 (the Bazel build has Android arm and arm64 and riscv64 and x64 platforms only)

# linux_host_engine.json: ci/android_debug_arm64
#   --target-dir ci/android_debug_arm64 --android --android-cpu=arm64 --no-lto --rbe --no-goma
build:android_debug_arm64 --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:android_arm64_debug --//engine/src/flutter/build/bazel:stripped=false

# linux_host_engine.json: ci/host_release_licenses
#   --target-dir ci/host_release_licenses --runtime-mode release --no-lto --rbe --no-goma --enable-minimal-linux
build:host_release_licenses --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_release

# linux_web_engine_build.json: ci/wasm_release
#   --web --runtime-mode=release --no-rbe --no-goma
build:wasm_release --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains/emscripten:wasm32_emscripten_release

# linux_web_engine_build.json: ci/wasm_profile
#   --web --runtime-mode=profile --no-lto
# No configuration: the Bazel build cannot express
#   --no-lto (the wasm platform links the optimized build with LTO)

# linux_web_engine_build.json: ci/wasm_release_thin_lto
#   --web --runtime-mode=release --thin-lto
build:wasm_release_thin_lto --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains/emscripten:wasm32_emscripten_release

# local_engine.json: linux/host_debug
#   --runtime-mode debug --no-stripped --no-lto --rbe --no-goma
build:host_debug --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_debug --//engine/src/flutter/build/bazel:stripped=false

# local_engine.json: linux/host_debug_unopt
#   --runtime-mode debug --unopt --no-stripped --no-lto
build:host_debug_unopt --compilation_mode=dbg --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_debug --//engine/src/flutter/build/bazel:stripped=false

# local_engine.json: linux/wasm_release
#   --web --runtime-mode=release --no-rbe --no-goma
# The same configuration as linux_web_engine_build.json's ci/wasm_release, above.

# local_engine.json: linux/wasm_debug_unopt
#   --web --runtime-mode=debug --unoptimized --no-rbe --no-goma
build:wasm_debug_unopt --compilation_mode=dbg --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains/emscripten:wasm32_emscripten_debug

# local_engine.json: linux/android_debug_arm64
#   --runtime-mode debug --android --android-cpu=arm64 --no-stripped --no-lto --rbe --no-goma
# The same configuration as linux_host_engine.json's ci/android_debug_arm64, above.

# mac_host_engine.json: ci/mac_host
#   --runtime-mode debug --no-lto
build:mac_host --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:macos_x64_debug

# local_engine.json: macos/host_debug
#   --runtime-mode debug --no-stripped --no-lto --xcode-symlinks
build:mac_host_debug --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:macos_x64_debug --//engine/src/flutter/build/bazel:stripped=false
'''),
      );
      // Two builds of one name with different flags cannot share it.
      expect(
        () => configsBazelrc(
          builderBuilds(
            configs(<String, String>{
              'linux_a.json':
                  '{"builds": [${build('ci/host_x', '--runtime-mode debug --no-lto', <String>[])}]}',
              'linux_b.json':
                  '{"builds": [${build('ci/host_x', '--runtime-mode release --no-lto', <String>[])}]}',
            }),
          ),
        ),
        throwsA(
          isA<FormatException>().having(
            (FormatException e) => e.message,
            'message',
            contains('would both be --config=host_x with different flags'),
          ),
        ),
      );
      // What builderBuilds leaves out is named, with its reason, so that the
      // generated file accounts for every build of the Linux files: the
      // fixture's Fuchsia build, and a test-only build with no gn step.
      final Map<String, BuilderConfig> withTestOnly = configs(<String, String>{
        'linux_arm_host_engine.json':
            '{"builds": [${build('ci/fuchsia_debug_x64', '--target-os=fuchsia --fuchsia-cpu=x64 --runtime-mode debug --no-lto', <String>['flutter/shell/platform/fuchsia:fuchsia'])}]}',
        // linux_web_engine_test.json's bundles: a generator task, no gn step.
        'linux_web_engine_test.json':
            '{"builds": [{"name": "web_tests/test_bundles/fallbacks", '
            '"drone_dimensions": ["os=Linux"], "generators": {"tasks": [{"name": "compile bundle", '
            '"parameters": ["test", "--compile", "--bundle=fallbacks"], '
            '"scripts": ["flutter/lib/web_ui/dev/felt"]}]}, "tests": []}]}',
      });
      final List<LeftOutBuild> leftOut = leftOutBuilds(withTestOnly);
      expect(leftOut, <LeftOutBuild>[
        (
          file: 'linux_arm_host_engine.json',
          name: 'ci/fuchsia_debug_x64',
          reason: 'a platform the Bazel build has none for yet (--target-os=fuchsia)',
        ),
        (
          file: 'linux_web_engine_test.json',
          name: 'web_tests/test_bundles/fallbacks',
          reason: 'no tools/gn step: not a build',
        ),
      ]);
      expect(
        configsBazelrc(builderBuilds(withTestOnly), leftOut: leftOut),
        endsWith('''
# Not configurations: the builds of these files that are not builds of this
# scope -- another platform's, or a test-only build with no tools/gn step.
# Every other build of the Linux, Mac and Windows builder files is above.
#   linux_arm_host_engine.json: ci/fuchsia_debug_x64 -- a platform the Bazel build has none for yet (--target-os=fuchsia)
#   linux_web_engine_test.json: web_tests/test_bundles/fallbacks -- no tools/gn step: not a build
'''),
      );
      expect(configsBazelrc(builds), isNot(contains('Not configurations')));
      final String buildFile = buildersBuildFile(
        builds,
        <String, Set<String>>{
          '//flutter/build/archives': <String>{'artifacts', 'flutter_patched_sdk'},
          '//flutter/tools/font_subset': <String>{'font_subset'},
          '//flutter/sky/packages/sky_engine': <String>{'sky_engine'},
          // sky/dist's action of the same bare name, in a file GN reads
          // under is_android: a host build's `sky_engine` is still the
          // package's, unique among the targets that exist for it.
          '//flutter/sky/dist': <String>{'sky_engine', 'zip'},
          '//flutter/impeller/compiler/shader_lib/flutter': <String>{'flutter'},
          '//flutter/tools/licenses_cpp': <String>{'licenses_cpp', 'license_file_compare'},
          '//flutter/web_sdk': <String>{'flutter_web_sdk_archive'},
          '//flutter/shell/platform/embedder': <String>{'embedder-archive'},
        },
        convertedTests: <String, Set<String>>{
          '//flutter/fml': <String>{'fml_unittests'},
          '//flutter/txt': <String>{'txt_unittests'},
          '//flutter/tools/licenses_cpp': <String>{'licenses_cpp_testrunner'},
        },
        packageConditions: <String, String?>{'//flutter/sky/dist': 'is_android'},
      );
      // `flutter` is the directory //flutter (not converted), not the
      // shader_lib target of that name; `flutter:unittests` is not converted.
      expect(
        buildFile,
        contains('''
# linux_host_engine.json: ci/host_debug
#   bazel run --config=ci_host_debug :ci_host_debug
# Not built, no Bazel counterpart yet: flutter, flutter:unittests.
install(
    name = "ci_host_debug",
    testonly = True,
    contents = [
        "//engine/src/flutter/build/archives:artifacts",
        "//engine/src/flutter/sky/packages/sky_engine:sky_engine",
        "//engine/src/flutter/tools/font_subset:font_subset",
    ],
    directory = "ci/host_debug",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_linux": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );
      // fileHolds: a file read under is_android exists for the Android
      // builds and no other; an unconditional file for every build.
      final BuilderBuild androidBuild = builds.firstWhere(
        (BuilderBuild b) => b.name == 'ci/android_debug_arm64',
      );
      final BuilderBuild hostBuild = builds.firstWhere(
        (BuilderBuild b) => b.name == 'ci/host_debug',
      );
      expect(fileHolds('is_android', androidBuild), isTrue);
      expect(fileHolds('is_android', hostBuild), isFalse);
      expect(fileHolds(null, hostBuild), isTrue);
      expect(fileHolds('is_linux', hostBuild), isTrue);
      expect(fileHolds('is_linux', androidBuild), isFalse);
      // The Android build: the root group and the Java half's targets have
      // no counterpart yet; the embedder archive installs.
      expect(
        buildFile,
        contains('''
# linux_host_engine.json: ci/android_debug_arm64
#   bazel run --config=android_debug_arm64 :android_debug_arm64
# Not built, no Bazel counterpart yet: flutter, flutter/shell/platform/android:abi_jars.
install(
    name = "android_debug_arm64",
    testonly = True,
    contents = ["//engine/src/flutter/shell/platform/embedder:embedder-archive"],
    directory = "ci/android_debug_arm64",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_linux": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );
      // The web build installs into the directory tools/gn names for its
      // flags (out/wasm_release: the install rule's variant under the wasm
      // platform), having no --target-dir.
      expect(
        buildFile,
        contains('''
# linux_web_engine_build.json: ci/wasm_release
#   bazel run --config=wasm_release :wasm_release
install(
    name = "wasm_release",
    testonly = True,
    contents = ["//engine/src/flutter/web_sdk:flutter_web_sdk_archive"],
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_linux": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

# linux_web_engine_build.json: ci/wasm_profile
#   no configuration (configs.bazelrc); the flags would be:
#   --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=profile --platforms=//engine/src/flutter/build/bazel/toolchains/emscripten:wasm32_emscripten_profile
install(
    name = "wasm_profile",
'''),
      );
      // The developer's linux/wasm_release builds what CI's ci/wasm_release
      // builds under the same name: one install.
      expect(
        buildFile,
        contains('''
# local_engine.json: linux/wasm_release
#   bazel run --config=wasm_release :wasm_release
# The same install as linux_web_engine_build.json's ci/wasm_release, above.
'''),
      );
      expect(
        buildFile,
        contains('''
# linux_host_engine.json: ci/host_debug_unopt
#   bazel run --config=ci_host_debug_unopt :ci_host_debug_unopt
# Tests, run by `bazel test` rather than installed: flutter/fml:fml_unittests.
install(
    name = "ci_host_debug_unopt",
    testonly = True,
    contents = ["//engine/src/flutter/tools/font_subset:font_subset"],
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_linux": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );
      // An Android build without a platform keeps its install (built with the
      // flags of the nearest configuration, as any build without one).
      expect(
        buildFile,
        contains('''
# linux_host_engine.json: ci/android_debug_x86
#   no configuration (configs.bazelrc); the flags would be:
#   --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_debug --//engine/src/flutter/build/bazel:stripped=false
# Not built, no Bazel counterpart yet: flutter.
# Nothing to install.
'''),
      );
      // The Mac's build is an install of its own (the macOS platform); the
      // Fuchsia build is out of scope.
      expect(
        buildFile,
        contains('''
# mac_host_engine.json: ci/mac_host
#   bazel run --config=mac_host :mac_host
# Not built, no Bazel counterpart yet: flutter.
# Nothing to install.
'''),
      );
      expect(buildFile, isNot(contains('fuchsia_debug_x64')));
      expect(
        buildFile,
        contains('''
# linux_arm_host_engine.json: ci/linux_debug_arm64
#   bazel run --config=linux_debug_arm64 :linux_debug_arm64
install(
    name = "linux_debug_arm64",
    testonly = True,
    contents = ["//engine/src/flutter/build/archives:artifacts"],
    directory = "ci/linux_debug_arm64",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_linux": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );
      expect(
        buildFile,
        contains(
          '# local_engine.json: linux/host_debug\n'
          "#   ninja's default target, everything: "
          'bazel build --config=host_debug //engine/src/flutter:local_engine\n',
        ),
      );
      // The tests: the suites of the run_tests.py types, the `engine` type's
      // executables among the converted tests, the rest on record.
      expect(
        buildFile,
        contains(
          '''
# linux_host_engine.json: ci/host_debug_test
#   bazel run --config=host_debug_test :host_debug_test
# Not built, no Bazel counterpart yet: flutter:unittests.
# Nothing to install.

# ci/host_debug_test's tests: run_tests.py --type dart,dart-host,engine,impeller-golden.
# Not run, no Bazel test yet: assets_unittests (engine), client_wrapper_glfw_unittests (engine), ''',
        ),
      );
      // A step that runs a script of the checkout with a Bazel test of its
      // own (checkoutScriptTests) joins the suite, and so do the labels of a
      // step that is a run of Bazel tests (bazelCiTestLabels); a step that
      // is neither is on record.
      expect(
        buildFile,
        contains(
          'flutter_linux_unittests (engine).\n'
          "# ci/host_debug_test's steps that run a script of the checkout, as Bazel tests: "
          '//engine/src/flutter:gn_test, //build_defs:tests.\n'
          '# Other steps, scripts of the checkout: Lint.\n',
        ),
      );
      // The impeller-golden type is the golden suite (runTestsTypeSuites).
      expect(
        buildFile,
        contains('''
test_suite(
    name = "host_debug_test_tests",
    tags = ["manual"],
    tests = [
        "//build_defs:tests",
        "//engine/src/flutter:dart_host_tests",
        "//engine/src/flutter:gn_test",
        "//engine/src/flutter/fml:fml_unittests",
        "//engine/src/flutter/impeller/golden_tests:impeller_golden_tests",
        "//engine/src/flutter/testing/dart",
        "//engine/src/flutter/testing/dart/vm_service",
        "//engine/src/flutter/testing/smoke_test_failure",
        "//engine/src/flutter/txt:txt_unittests",
    ],
)
'''),
      );
      // A step that runs a test executable from the build directory
      // (out/<dir>/<name>) is that executable's Bazel test in the suite; one
      // with no Bazel test is on record. The directory spelling of the ninja
      // target is the target of the directory's name.
      expect(
        buildFile,
        contains('''
# linux_host_engine.json: ci/host_release_licenses
#   bazel run --config=host_release_licenses :host_release_licenses
# Tests, run by `bazel test` rather than installed: flutter/tools/licenses_cpp:licenses_cpp_testrunner.
install(
    name = "host_release_licenses",
    testonly = True,
    contents = ["//engine/src/flutter/tools/licenses_cpp:licenses_cpp"],
    directory = "ci/host_release_licenses",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_linux": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)

# ci/host_release_licenses's tests run from the build directory: licenses_cpp_testrunner, other_testrunner.
# Not run, no Bazel test yet: other_testrunner (run from the build directory).
test_suite(
    name = "host_release_licenses_tests",
    tags = ["manual"],
    tests = ["//engine/src/flutter/tools/licenses_cpp:licenses_cpp_testrunner"],
)
'''),
      );
    });

    test("builds.json lists each build as tools/gn --bazel reads it; a Bazel variant's builds are checked", () {
      // linux_unopt.json's shape: a test build, the licenses build with a
      // test executable step; and linux_unopt_bazel.json, its Bazel variant
      // (the same flags plus --bazel, --no-rbe for --rbe), with a build that
      // mirrors nothing and one that mirrors a build without a configuration.
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'linux_unopt.json':
            '''
{"builds": [
  ${build('ci/host_debug_unopt', '--target-dir ci/host_debug_unopt --runtime-mode debug --unoptimized --asan --dart-debug --rbe --no-goma', <String>['flutter/tools/font_subset', 'flutter/fml:fml_unittests'], tests: runTests('Host Tests', 'dart,engine'))},
  ${build('ci/host_release_licenses', '--target-dir ci/host_release_licenses --runtime-mode release --no-lto --rbe --no-goma', <String>['flutter/tools/licenses_cpp', 'flutter/tools/licenses_cpp:licenses_cpp_testrunner'], tests: '{"name": "Run license_cpp unittests", "script": "out/ci/host_release_licenses/licenses_cpp_testrunner"}')},
  ${build('ci/host_fancy', '--target-dir ci/host_fancy --runtime-mode release --fancy', <String>['flutter/tools/licenses_cpp'])}
]}''',
        'linux_unopt_bazel.json':
            '''
{"builds": [
  ${build('ci/host_debug_unopt', '--target-dir ci/host_debug_unopt --runtime-mode debug --unoptimized --asan --dart-debug --no-rbe --no-goma --bazel', <String>['flutter/tools/font_subset', 'flutter/fml:fml_unittests'], tests: runTests('Host Tests', 'dart,engine'))},
  ${build('ci/host_release_licenses', '--target-dir ci/host_release_licenses --runtime-mode release --no-rbe --no-goma --bazel', <String>['flutter/tools/licenses_cpp'])},
  ${build('ci/host_fancy', '--target-dir ci/host_fancy --runtime-mode release --fancy --bazel', <String>['flutter/tools/licenses_cpp'])},
  ${build('ci/host_other', '--target-dir ci/host_other --runtime-mode release --no-lto', <String>['flutter/tools/licenses_cpp'])}
]}''',
      });
      final List<BuilderBuild> builds = builderBuilds(loaded);
      // The variant's builds are not builds of their own.
      expect(builds.map((BuilderBuild b) => b.file).toSet(), <String>{'linux_unopt.json'});
      const noBuild =
          "linux_unopt_bazel.json's ci/host_release_licenses is no build of "
          'linux_unopt.json: its flags are `--target-dir ci/host_release_licenses --runtime-mode release`';
      const noConfiguration =
          "linux_unopt_bazel.json's ci/host_fancy mirrors linux_unopt.json's "
          "ci/host_fancy, which has no Bazel configuration (--fancy (not in the converter's table of "
          'tools/gn flags))';
      const noBazel = "linux_unopt_bazel.json's ci/host_other lacks --bazel";
      const noBuildEither =
          "linux_unopt_bazel.json's ci/host_other is no build of "
          'linux_unopt.json: its flags are `--target-dir ci/host_other --runtime-mode release --no-lto`';
      expect(bazelVariantErrors(loaded, builds), <String>[
        noBuild,
        noConfiguration,
        noBazel,
        noBuildEither,
      ]);
      final table = jsonDecode(
        buildersJson(
          builds,
          <String, Set<String>>{
            '//flutter/tools/font_subset': <String>{'font_subset'},
            '//flutter/tools/licenses_cpp': <String>{'licenses_cpp'},
          },
          convertedTests: <String, Set<String>>{
            '//flutter/fml': <String>{'fml_unittests'},
            '//flutter/tools/licenses_cpp': <String>{'licenses_cpp_testrunner'},
          },
        ),
      ) as Map<String, Object?>;
      final linux = (table['builds']! as Map<String, Object?>)['linux']! as List<Object?>;
      expect(linux.map((Object? b) => (b! as Map<String, Object?>)['name']), <String>[
        'ci/host_debug_unopt',
        'ci/host_release_licenses',
        'ci/host_fancy',
      ]);
      final unopt = linux[0]! as Map<String, Object?>;
      // No local_engine.json in the fixture: the name needs no ci_ prefix.
      expect(unopt['config'], 'host_debug_unopt');
      expect(unopt['install'], '//engine/src/flutter/ci/builders:host_debug_unopt');
      expect(unopt['build_directory'], 'ci/host_debug_unopt');
      expect(unopt['gn'], contains('--rbe'));
      expect(unopt['ninja_targets'], <String>[
        'flutter/tools/font_subset',
        'flutter/fml:fml_unittests',
      ]);
      expect(unopt['ninja_targets_tested'], <String>['flutter/fml:fml_unittests']);
      final tests = unopt['tests']! as Map<String, Object?>;
      expect(tests['suite'], '//engine/src/flutter/ci/builders:host_debug_unopt_tests');
      expect((tests['types']! as Map<String, Object?>)['dart'], runTestsTypeSuites['dart']);
      expect((tests['types']! as Map<String, Object?>)['engine'], <String>[
        '//engine/src/flutter/fml:fml_unittests',
      ]);
      expect(tests['missing'], isNot(isEmpty)); // the engine executables the fixture lacks
      final licenses = linux[1]! as Map<String, Object?>;
      expect((licenses['tests']! as Map<String, Object?>)['binaries'], <String>[
        '//engine/src/flutter/tools/licenses_cpp:licenses_cpp_testrunner',
      ]);
      final fancy = linux[2]! as Map<String, Object?>;
      expect(fancy['config'], isNull);
      expect(fancy['install'], isNull);
      expect(fancy['unsupported'], <String>[
        "--fancy (not in the converter's table of tools/gn flags)",
      ]);
    });

    test("a builder file's own builds may carry --bazel; each needs a configuration and an install", () {
      // linux_host_engine.json as a Linux builder that builds with Bazel in
      // place: --bazel is a flag of where the build runs, like --no-rbe, so
      // the configuration is the one the other flags name; a build with a
      // flag the converter has no setting for fails the check -- what
      // tools/gn --bazel would refuse on the bot. A build with no ninja
      // targets (ninja's default, everything) gets an install of everything
      // (build_defs/dist/everything.bzl), as the Mac's test and simulator
      // builds need; one still under GN (ci/host_gn) has it too.
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'linux_host_engine.json':
            '''
{"builds": [
  ${build('ci/host_debug', '--target-dir ci/host_debug --runtime-mode debug --no-lto --no-rbe --no-goma --bazel', <String>['flutter/tools/font_subset'])},
  ${build('ci/host_fancy', '--target-dir ci/host_fancy --runtime-mode release --fancy --no-rbe --bazel', <String>['flutter/tools/font_subset'])},
  ${build('ci/host_default', '--target-dir ci/host_default --runtime-mode release --no-rbe --bazel', <String>[])},
  ${build('ci/host_licenses', '--target-dir ci/host_licenses --runtime-mode release --no-rbe --no-goma --bazel', <String>['flutter/tools/licenses_cpp', 'flutter/tools/licenses_cpp:licenses_cpp_testrunner'], tests: runTests('Run license_cpp unittests', 'binaries'))},
  ${build('ci/host_licenses_direct', '--target-dir ci/host_licenses_direct --runtime-mode release --no-lto --no-rbe --no-goma --bazel', <String>['flutter/tools/licenses_cpp', 'flutter/tools/licenses_cpp:licenses_cpp_testrunner'], tests: '{"name": "Run license_cpp unittests", "script": "out/ci/host_licenses_direct/licenses_cpp_testrunner"}')},
  ${build('ci/host_gn', '--target-dir ci/host_gn --runtime-mode release --rbe --no-goma', <String>[])}
]}''',
      });
      final List<BuilderBuild> builds = builderBuilds(loaded);
      final BuilderBuild debug = builds.singleWhere((BuilderBuild b) => b.name == 'ci/host_debug');
      expect(debug.unsupported, isEmpty);
      expect(debug.bazelFlags, <String>[
        '--compilation_mode=opt',
        '--//engine/src/flutter/common:runtime_mode=debug',
        '--platforms=//engine/src/flutter/build/bazel/toolchains:linux_x64_debug',
      ]);
      const noConfiguration =
          "linux_host_engine.json's ci/host_fancy carries --bazel but has no Bazel configuration "
          "(--fancy (not in the converter's table of tools/gn flags))";
      // A step that runs the test executable straight from the build
      // directory (the GN form of the licenses build): the recipe runs
      // that path as it is, and the install lays no test -- the Mac
      // licenses drone failed so, 11-04. The step has to be run_tests.py's
      // binaries type.
      const runFromDirectory =
          "linux_host_engine.json's ci/host_licenses_direct carries --bazel but a step of it runs "
          'licenses_cpp_testrunner from the build directory, which the install does not lay '
          '(`bazel test` runs the tests): run the step as `flutter/testing/run_tests.py '
          '--variant ci/host_licenses_direct --type binaries`';
      expect(bazelBuildErrors(builds), <String>[noConfiguration, runFromDirectory]);
      expect(bazelVariantErrors(loaded, builds), isEmpty);
      final BuilderBuild everything = builds.singleWhere(
        (BuilderBuild b) => b.name == 'ci/host_default',
      );
      expect(everything.isEverythingInstalled, isTrue);
      expect(
        builds.singleWhere((BuilderBuild b) => b.name == 'ci/host_gn').isEverythingInstalled,
        isTrue,
        reason: 'a build still under GN has its install of everything too, to be tried',
      );
      // `run_tests.py --type binaries` names the test executables among the
      // build's ninja targets, as the executable step of the GN form did.
      final table = jsonDecode(
        buildersJson(
          builds,
          <String, Set<String>>{
            '//flutter/tools/font_subset': <String>{'font_subset'},
            '//flutter/tools/licenses_cpp': <String>{'licenses_cpp'},
          },
          convertedTests: <String, Set<String>>{
            '//flutter/tools/licenses_cpp': <String>{'licenses_cpp_testrunner'},
          },
        ),
      ) as Map<String, Object?>;
      final linux = (table['builds']! as Map<String, Object?>)['linux']! as List<Object?>;
      final licenses =
          linux.singleWhere(
                (Object? b) => (b! as Map<String, Object?>)['name'] == 'ci/host_licenses',
              )!
              as Map<String, Object?>;
      expect(licenses['ninja_targets_tested'], <String>[
        'flutter/tools/licenses_cpp:licenses_cpp_testrunner',
      ]);
      final tests = licenses['tests']! as Map<String, Object?>;
      expect(tests['binaries'], <String>[
        '//engine/src/flutter/tools/licenses_cpp:licenses_cpp_testrunner',
      ]);
      expect(tests['types'], isEmpty);
      expect(tests['missing'], isEmpty);
      expect(tests['suite'], '//engine/src/flutter/ci/builders:host_licenses_tests');
      final defaultBuild =
          linux.singleWhere(
                (Object? b) => (b! as Map<String, Object?>)['name'] == 'ci/host_default',
              )!
              as Map<String, Object?>;
      expect(defaultBuild['install'], '//engine/src/flutter/ci/builders:host_default');
      expect(defaultBuild['ninja_targets'], isEmpty);
      final gnBuild =
          linux.singleWhere((Object? b) => (b! as Map<String, Object?>)['name'] == 'ci/host_gn')!
              as Map<String, Object?>;
      expect(gnBuild['install'], '//engine/src/flutter/ci/builders:host_gn');
    });

    test('a CI build of everything has its install under GN and under Bazel alike', () {
      // The install is what `tools/gn --bazel` will run for the build, so
      // a build whose file still gives it to GN has it too, and a machine
      // can try it first (the Windows probe lays the test builder's). Not
      // a build that names a target, nor one with no configuration, nor a
      // developer's (local_engine.json), which the tool reads through the
      // local engine's manifest.
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'linux_host_engine.json':
            '''
{"builds": [
  ${build('ci/host_default', '--target-dir ci/host_default --runtime-mode release --no-rbe --bazel', <String>[])},
  ${build('ci/host_gn', '--target-dir ci/host_gn --runtime-mode release --rbe --no-goma', <String>[])},
  ${build('ci/host_fancy_gn', '--target-dir ci/host_fancy_gn --runtime-mode release --fancy --rbe', <String>[])},
  ${build('ci/host_tools', '--target-dir ci/host_tools --runtime-mode release --rbe', <String>['flutter/tools/font_subset'])}
]}''',
        'local_engine.json':
            '''
{"builds": [
  ${build('linux/host_release', '--runtime-mode release --no-stripped --rbe --no-goma', <String>[])}
]}''',
      });
      final List<BuilderBuild> builds = builderBuilds(loaded);
      bool installed(String name) =>
          builds.singleWhere((BuilderBuild b) => b.name == name).isEverythingInstalled;
      expect(installed('ci/host_default'), isTrue);
      expect(installed('ci/host_gn'), isTrue);
      expect(installed('ci/host_fancy_gn'), isFalse, reason: 'no configuration');
      expect(installed('ci/host_tools'), isFalse, reason: 'it names a target');
      expect(installed('linux/host_release'), isFalse, reason: "a developer's build");
    });

    test('a standalone builder file is one build, read as a builder file of that build', () {
      // ci/builders/standalone/*.json: the engine_v2/builder recipe's form,
      // the file one build (the Mac test builds since #195868). The loader
      // reads it as a builder file with no builds; withStandaloneBuilds
      // reads the build out of it, under the loader's key, so that the
      // host's prefix and the build's --bazel checks apply as to any other.
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'mac_host_engine.json':
            '''
{"builds": [
  ${build('ci/host_debug', '--target-dir ci/host_debug --runtime-mode debug --no-lto --no-rbe --no-goma --xcode-symlinks --bazel', <String>['flutter/tools/font_subset'])}
]}''',
        'standalone/mac_host_debug_unopt_arm64.json': build(
          'ci/host_debug_unopt_arm64',
          '--target-dir ci/host_debug_unopt_arm64 --runtime-mode debug --unoptimized --no-lto --prebuilt-dart-sdk --mac-cpu arm64 --no-rbe --no-goma --xcode-symlinks --bazel',
          <String>[],
          tests: runTests('Host Tests for host_debug_unopt_arm64', 'dart,engine'),
        ),
        'standalone/linux_notes.json': '{"_comment": "nothing of a build"}',
      });
      expect(loaded['mac_host_debug_unopt_arm64']!.builds, isEmpty);
      final Map<String, BuilderConfig> withBuilds = withStandaloneBuilds(
        loaded,
        (String path) => jsonDecode(File(path).readAsStringSync()) as Map<String, Object?>,
      );
      expect(withBuilds.keys, unorderedEquals(loaded.keys));
      expect(withBuilds['mac_host_engine'], same(loaded['mac_host_engine']));
      expect(withBuilds['linux_notes'], same(loaded['linux_notes']));
      final BuilderConfig standalone = withBuilds['mac_host_debug_unopt_arm64']!;
      expect(standalone.path, endsWithPath('standalone/mac_host_debug_unopt_arm64.json'));
      expect(standalone.builds.map((Build b) => b.name), <String>['ci/host_debug_unopt_arm64']);
      final List<BuilderBuild> builds = builderBuilds(withBuilds);
      final BuilderBuild unopt = builds.singleWhere(
        (BuilderBuild b) => b.name == 'ci/host_debug_unopt_arm64',
      );
      expect(unopt.file, 'mac_host_debug_unopt_arm64.json');
      expect(unopt.host, BuilderHost.mac);
      expect(unopt.isEverythingInstalled, isTrue);
      expect(unopt.testTypes, <String>['dart', 'engine']);
      expect(bazelBuildErrors(builds), isEmpty);
    });

    test('a step that runs Bazel tests is its labels', () {
      // `bazel_ci.py test [options] <labels>`: the labels, whatever
      // options stand before or between them.
      expect(bazelCiTestLabels(bazelCiScript, <String>['test', '//build_defs:tests']), <String>[
        '//build_defs:tests',
      ]);
      expect(
        bazelCiTestLabels(bazelCiScript, <String>[
          'test',
          '--rbe',
          '--prebuilt-engine=web',
          '//engine/src/flutter/lib/web_ui:firefox_tests',
          '--keep_going',
          '//build_defs:tests',
        ]),
        <String>['//engine/src/flutter/lib/web_ui:firefox_tests', '//build_defs:tests'],
      );
      // Not the module's other command, not a run without a label, and not
      // another script with the same words.
      expect(bazelCiTestLabels(bazelCiScript, <String>['install', 'out/ci/host_debug']), isNull);
      expect(bazelCiTestLabels(bazelCiScript, <String>['test', '--rbe']), isNull);
      expect(bazelCiTestLabels(bazelCiScript, <String>[]), isNull);
      expect(
        bazelCiTestLabels('flutter/testing/run_tests.py', <String>['test', '//build_defs:tests']),
        isNull,
      );
      // The builder file that has such a step names the module by this path.
      final String builder = File(
        p.join(Directory.current.path, '..', '..', 'ci', 'builders', 'linux_unopt.json'),
      ).readAsStringSync();
      expect(builder, contains('"script": "$bazelCiScript"'));
    });

    test('a BUILD.bazel file names its tests by their rules', () {
      expect(
        bazelTestNames('''
load("//build_defs/testing:testing.bzl", "flutter_cc_test")

cc_test(
    name = "smoke_test",
    srcs = ["smoke_test.cc"],
)

flutter_cc_test(
    # A comment before the name.
    name = "fml_unittests",
)

cc_binary(
    name = "impellerc",
)

zip_bundle(
    name = "artifacts",
)

test_suite(
    name = "tests",
    tests = [":smoke_test"],
)

install_test_suite(name = "install_test")

checkout_script_test(
    name = "font_subset_test",
)

filegroup(
    name = "not_a_test",
    srcs = ["x_test.cc"],
)
'''),
        <String>{'smoke_test', 'fml_unittests', 'tests', 'install_test', 'font_subset_test'},
      );
      expect(bazelTestNames(''), isEmpty);
      // The checkout's own: the suite of the rules' tests, which builders'
      // steps name.
      final String rules = File(
        p.join(Directory.current.path, '..', '..', '..', '..', '..', 'build_defs', 'BUILD.bazel'),
      ).readAsStringSync();
      expect(bazelTestNames(rules), contains('tests'));
    });

    test('a step that runs Bazel tests builds what is no test too: its suite has the tests', () {
      const step =
          '{"name": "Bazel: tests and builds", "language": "python3", '
          '"script": "flutter/build/bazel/bazel_ci.py", "parameters": ["test", "--rbe", '
          '"//build_defs:tests", "//engine/src/flutter/fml:fml_unittests", '
          '"//engine/src/flutter/build/archives:artifacts", "//engine/src/flutter/tools/path_ops", '
          '"//engine/src/flutter/testing/smoke_test"], '
          '"contexts": []}';
      final List<BuilderBuild> builds = builderBuilds(
        configs(<String, String>{
          'windows_unopt.json':
              '{"builds": [${build(r'ci\\host_debug_unopt', '--target-dir ci/host_debug_unopt --runtime-mode debug --unoptimized --rbe', <String>[], tests: step)}]}',
        }),
      );
      const labels = <String>[
        '//build_defs:tests',
        '//engine/src/flutter/fml:fml_unittests',
        '//engine/src/flutter/build/archives:artifacts',
        '//engine/src/flutter/tools/path_ops',
        '//engine/src/flutter/testing/smoke_test',
      ];
      expect(builds.single.scriptTests, labels);
      expect(builds.single.stepLabels, labels);
      // What each package declares as tests. A label without a name is its
      // package's target of the directory's name (the last two: a library
      // and a test); a package that is not listed declares no test.
      const bazelTests = <String, Set<String>>{
        '//build_defs': <String>{'tests'},
        '//engine/src/flutter/fml': <String>{'fml_unittests'},
        '//engine/src/flutter/build/archives': <String>{'another_test'},
        '//engine/src/flutter/testing/smoke_test': <String>{'smoke_test'},
      };
      const noTargets = <String, Set<String>>{};
      expect(
        buildersBuildFile(builds, noTargets, bazelTests: bazelTests),
        contains(r'''
# ci\host_debug_unopt's steps that run a script of the checkout, as Bazel tests: //build_defs:tests, //engine/src/flutter/fml:fml_unittests, //engine/src/flutter/testing/smoke_test.
# Built by a step that runs Bazel tests, and no tests: //engine/src/flutter/build/archives:artifacts, //engine/src/flutter/tools/path_ops.
test_suite(
    name = "host_debug_unopt_tests",
    tags = ["manual"],
    tests = [
        "//build_defs:tests",
        "//engine/src/flutter/fml:fml_unittests",
        "//engine/src/flutter/testing/smoke_test",
    ],
)
'''),
      );
      Map<String, Object?> testsOf(String json) {
        final builds =
            (jsonDecode(json) as Map<String, Object?>)['builds']! as Map<String, Object?>;
        final build = (builds['windows']! as List<Object?>).single! as Map<String, Object?>;
        return build['tests']! as Map<String, Object?>;
      }

      final Map<String, Object?> tests = testsOf(
        buildersJson(builds, noTargets, bazelTests: bazelTests),
      );
      expect(tests['scripts'], <String>[labels[0], labels[1], labels[4]]);
      expect(tests['suite'], '//engine/src/flutter/ci/builders:host_debug_unopt_tests');
      // Where no package declares a test, the step builds and runs nothing:
      // no suite.
      final String nothing = buildersBuildFile(builds, noTargets, bazelTests: noTargets);
      expect(nothing, contains('# Built by a step that runs Bazel tests, and no tests: '));
      expect(nothing, contains('# Nothing to run.'));
      expect(nothing, isNot(contains('test_suite(')));
      expect(testsOf(buildersJson(builds, noTargets, bazelTests: noTargets))['suite'], isNull);
      // Without any knowledge of the packages every label is taken for a
      // test.
      final String unknowing = buildersBuildFile(builds, noTargets);
      expect(unknowing, contains('        "//engine/src/flutter/build/archives:artifacts",\n'));
      expect(unknowing, isNot(contains('Built by a step')));
      expect(testsOf(buildersJson(builds, noTargets))['scripts'], labels);
    });

    test('the engine type names executables run_tests.py runs', () {
      // One direction: every name of the tables is one the script runs.
      // The next test has the other.
      final String script = readText(
        p.join(Directory.current.path, '..', '..', 'testing', 'run_tests.py'),
      );
      // A call may break after its parenthesis (ui_unittests', which has
      // an extra_env).
      for (final String name in runTestsEngineSuites) {
        expect(script, contains(RegExp("make_test\\(\\s*'${RegExp.escape(name)}'")), reason: name);
      }
      for (final String name in runTestsEngineSuitesMac) {
        expect(script, contains("'$name'"), reason: name);
      }
      // The Mac's list has the Objective-C and Darwin suites and not the
      // Linux ones.
      expect(runTestsEngineSuitesMac, contains('flutter_desktop_darwin_unittests'));
      expect(runTestsEngineSuitesMac, isNot(contains('flutter_linux_unittests')));
      expect(runTestsEngineSuitesMac, isNot(contains('txt_unittests')));
      // A Windows host's has the Windows shell's and neither the suites of
      // every host but Windows nor Linux's.
      for (final String name in runTestsEngineSuitesWindows) {
        expect(script, contains(RegExp("make_test\\(\\s*'${RegExp.escape(name)}'")), reason: name);
      }
      expect(runTestsEngineSuitesWindows, contains('flutter_windows_unittests'));
      expect(runTestsEngineSuitesWindows, isNot(contains('shell_unittests')));
      expect(runTestsEngineSuitesWindows, isNot(contains('txt_unittests')));
    });

    test("a Windows host's engine list is the script's, in the script's order", () {
      // run_cc_tests builds its list in order: the common one, then by
      // host. On a Windows host: the common list, the `if is_windows():`
      // additions, and of the Linux-or-not pair the `else:` branch.
      final String script = readText(
        p.join(Directory.current.path, '..', '..', 'testing', 'run_tests.py'),
      );
      List<String> made(String block) =>
          RegExp(r"make_test\(\s*'(\w+)'")
              .allMatches(block)
              .map((RegExpMatch m) => m.group(1)!)
              .toList();
      String between(String start, String end) {
        final int from = script.indexOf(start);
        expect(from, isNonNegative, reason: start);
        final int to = script.indexOf(end, from + start.length);
        expect(to, isNonNegative, reason: end);
        return script.substring(from, to);
      }

      final List<String> common = made(between('  unittests = [\n', '\n  if not is_windows():\n'));
      final List<String> windows = made(
        between('\n  if is_windows():\n    unittests += [\n', '\n  # These unit-tests'),
      );
      final List<String> notLinux = made(
        between('\n  else:\n    flow_flags = ', '\n  build_name = '),
      );
      expect(common, hasLength(20));
      expect(windows, hasLength(3));
      expect(notLinux, <String>['flow_unittests']);
      expect(runTestsEngineSuitesWindows, <String>[...common, ...windows, ...notLinux]);
      // The common list is the head of every host's.
      expect(runTestsEngineSuites.take(common.length), common);
      expect(runTestsEngineSuitesMac.take(common.length), common);
    });

    test("a Windows build's engine type is its suite and its table's", () {
      final String step = runTests('Host Tests for host_debug_test', 'engine');
      final List<BuilderBuild> builds = builderBuilds(
        configs(<String, String>{
          'windows_host_engine_test.json':
              '{"builds": [${build(r'ci\\host_debug_test', '--target-dir ci/host_debug_test --runtime-mode debug --no-lto --rbe', <String>['flutter:unittests'], tests: step)}]}',
        }),
      );
      expect(builds.single.host, BuilderHost.windows);
      expect(builds.single.testTypes, <String>['engine']);
      const converted = <String, Set<String>>{
        '//flutter': <String>{'unittests'},
      };
      // Three of the list are converted here: one of the common list, the
      // Windows shell's, and flow_unittests; txt_unittests is Linux's.
      const convertedTests = <String, Set<String>>{
        '//flutter/fml': <String>{'fml_unittests'},
        '//flutter/shell/platform/windows': <String>{'flutter_windows_unittests'},
        '//flutter/flow': <String>{'flow_unittests'},
        '//flutter/txt': <String>{'txt_unittests'},
      };
      final String buildFile = buildersBuildFile(builds, converted, convertedTests: convertedTests);
      expect(
        buildFile,
        contains(r'''
# ci\host_debug_test's tests: run_tests.py --type engine.
# Not run, no Bazel test yet: assets_unittests (engine), '''),
      );
      expect(buildFile, isNot(contains("no list of a Windows host's suites")));
      expect(buildFile, isNot(contains('txt_unittests')));
      expect(buildFile, isNot(contains('shell_unittests (engine)')));
      // A build whose name no other host has keeps it: no `windows_` before
      // the suite's.
      expect(
        buildFile,
        contains('''
test_suite(
    name = "host_debug_test_tests",
    tags = ["manual"],
    tests = [
        "//engine/src/flutter/flow:flow_unittests",
        "//engine/src/flutter/fml:fml_unittests",
        "//engine/src/flutter/shell/platform/windows:flutter_windows_unittests",
    ],
)
'''),
      );
      final builds2 =
          (jsonDecode(buildersJson(builds, converted, convertedTests: convertedTests))
                  as Map<String, Object?>)['builds']!
              as Map<String, Object?>;
      final tests =
          ((builds2['windows']! as List<Object?>).single! as Map<String, Object?>)['tests']!
              as Map<String, Object?>;
      expect(tests['suite'], '//engine/src/flutter/ci/builders:host_debug_test_tests');
      // The table keeps the script's order.
      expect((tests['types']! as Map<String, Object?>)['engine'], <String>[
        '//engine/src/flutter/fml:fml_unittests',
        '//engine/src/flutter/shell/platform/windows:flutter_windows_unittests',
        '//engine/src/flutter/flow:flow_unittests',
      ]);
      expect((tests['missing']! as List<Object?>).first, 'assets_unittests (engine)');
      expect(tests['missing'], hasLength(21));
    });

    test(
      "every suite of run_tests.py's run_cc_tests is in the tables, and goes through the runner",
      () {
        // The other direction: a suite the script gains (gpu_unittests,
        // flutter/flutter#197187) fails here until the tables have it, where
        // before nothing said that it ran under GN and not under Bazel.
        final String script = File(
          p.join(Directory.current.path, '..', '..', 'testing', 'run_tests.py'),
        ).readAsStringSync();
        final Set<String> made = RegExp(r"make_test\(\s*'(\w+)'")
            .allMatches(script)
            .map((RegExpMatch m) => m.group(1)!)
            .toSet();
        expect(made, hasLength(greaterThan(30)));
        // Suites of the script's Windows branch alone are a Windows host's
        // table's: the Windows client wrapper's and the Windows shell's.
        expect(
          made.difference(<String>{...runTestsEngineSuites, ...runTestsEngineSuitesMac}),
          <String>{'client_wrapper_windows_unittests', 'flutter_windows_unittests'},
        );
        expect(
          made.difference(<String>{
            ...runTestsEngineSuites,
            ...runTestsEngineSuitesMac,
            ...runTestsEngineSuitesWindows,
          }),
          isEmpty,
          reason: 'run_tests.py makes tests of suites no table names',
        );
        // The script puts every one of them through gtest-parallel
        // (make_test's default flags are repeat_flags), and so do the Bazel
        // tests, but for the Swift Testing binary, in which the runner finds
        // no test to run ([gtestParallelSuites]).
        final Set<String> throughTheRunner = gtestParallelSuites
            .map((String label) => label.split(':').last)
            .toSet();
        expect(made.difference(throughTheRunner), <String>{'framework_common_swift_unittests'});
      },
    );

    test("the environment run_tests.py's run_cc_tests gives a suite is the test's env", () {
      // make_test's extra_env: the GTK shell's G_DEBUG and, since the
      // regression test for flutter/flutter#198669, ui_unittests'
      // VK_DRIVER_FILES. A suite the script gives a variable fails here
      // until testRuns names it, where before nothing said so until the
      // suite ran without it. (What the script sets for every executable
      // -- the build directory on the library path -- is the rules' and the
      // wrappers' to mirror, not this table's alone.)
      const script = '''
  unittests = [
      make_test('tonic_unittests'),
      make_test(
          'ui_unittests',
          flags=repeat_flags + ['--timeout=90'],
          # Points the Vulkan loader at the locally built SwiftShader ICD.
          extra_env={'VK_DRIVER_FILES': os.path.join(build_dir, 'vk_swiftshader_icd.json')},
      ),
      make_test('two_unittests', extra_env={'A': '1', 'B': os.path.join(a, 'b')}),
      make_test('impeller_unittests', flags=flags, extra_env=extra_env),
  ]
''';
      expect(makeTestExtraEnv(script), <String, Set<String>>{
        'ui_unittests': <String>{'VK_DRIVER_FILES'},
        'two_unittests': <String>{'A', 'B'},
      });
      final Map<String, Set<String>> given = makeTestExtraEnv(
        File(p.join(Directory.current.path, '..', '..', 'testing', 'run_tests.py'))
            .readAsStringSync(),
      );
      expect(given.keys, containsAll(<String>['flutter_linux_unittests', 'ui_unittests']));
      for (final MapEntry<String, Set<String>> suite in given.entries) {
        final runs = <TestRun>[
          for (final MapEntry<String, TestRun> run in testRuns.entries)
            if (run.key.endsWith(':${suite.key}')) run.value,
        ];
        expect(runs, hasLength(1), reason: suite.key);
        // At least the script's: the table may give a suite more than the
        // script's extra_env does.
        expect(runs.single.env.keys, containsAll(suite.value), reason: suite.key);
      }
    });

    test(
      "run_tests.py's Vulkan synchronization validation list is read into impeller's appendix",
      () {
        // The parser: one quoted string per line, comments and commented-out
        // entries skipped, order kept; an unclosed or non-string list refused.
        const script = '''
# A list.
VULKAN_SYNC_VALIDATION_TESTS = [
    # Blits.
    'Play/BlitPassTest.CanResizeTextures/Vulkan',
    ## TODO: barrier.
    # 'Play/RendererTest.CanBlitTextureToBuffer/Vulkan',
    'Compute/ComputeTest.MultiStageInputAndOutput/Vulkan',  # compute
    'Play/TypographerTest.GlyphAtlasTextureWillGrowTilMaxTextureSize/Vulkan'
]

OTHER = [
    42,
]
''';
        expect(vulkanSyncValidationTests(script), <String>[
          'Play/BlitPassTest.CanResizeTextures/Vulkan',
          'Compute/ComputeTest.MultiStageInputAndOutput/Vulkan',
          'Play/TypographerTest.GlyphAtlasTextureWillGrowTilMaxTextureSize/Vulkan',
        ]);
        expect(() => runTestsStringList(script, 'OTHER'), throwsFormatException);
        expect(() => runTestsStringList(script, 'MISSING'), throwsFormatException);
        expect(() => runTestsStringList("X = [\n  'a',\n", 'X'), throwsFormatException);
        // The appendix, from a tree whose run_tests.py is the script above.
        final Directory root = Directory.systemTemp.createTempSync('run_tests_lists');
        addTearDown(() => root.deleteSync(recursive: true));
        File(p.join(root.path, '.gn'))
            .writeAsStringSync('buildconfig = "//build/config/BUILDCONFIG.gn"\n');
        File(p.join(root.path, runTestsScript))
          ..createSync(recursive: true)
          ..writeAsStringSync(script);
        final String appendix = impellerAppendix(GnSourceTree(root.path, gnBinary: 'gn'));
        expect(
          appendix,
          startsWith('load("//build_defs/testing:testing.bzl", "flutter_display_test_variant")\n'),
        );
        expect(appendix, contains('name = "impeller_vulkan_sync_validation_unittests",'));
        expect(
          appendix,
          contains(
            '"--gtest_filter=Play/BlitPassTest.CanResizeTextures/Vulkan:'
            'Compute/ComputeTest.MultiStageInputAndOutput/Vulkan:'
            'Play/TypographerTest.GlyphAtlasTextureWillGrowTilMaxTextureSize/Vulkan",',
          ),
        );
        // Through the runner, as the script runs them: the list is the
        // runner's filter, --repeat=1 takes back the wrapper's repeat (the
        // script passes none here), and the binary's switch follows `--`.
        expect(appendix, contains('    args = ["--enable_vulkan_sync_validation"],\n'));
        expect(appendix, contains('    gtest_parallel = True,\n'));
        expect(
          appendix,
          contains('    runner_args = [\n        "--repeat=1",\n        "--gtest_filter='),
        );
        // That `--` is the launcher's (testing.bzl): among the binary's own
        // arguments it would end the options before the switch.
        expect(appendix, isNot(contains('"--",')));
        expect(appendix, contains('test = ":impeller_unittests",'));
        // The checkout's own script has the list, and the type names the variant.
        final String real = File(
          p.join(Directory.current.path, '..', '..', 'testing', 'run_tests.py'),
        ).readAsStringSync();
        expect(vulkanSyncValidationTests(real), isNotEmpty);
        expect(real, contains("if 'impeller-vulkan-sync-validation' in types:"));
        expect(runTestsTypeSuites['impeller-vulkan-sync-validation'], <String>[
          '//engine/src/flutter/impeller:impeller_vulkan_sync_validation_unittests',
        ]);
      },
    );

    test('--enable-embedder-api on a step: the test of the other scheme, or no suite', () {
      // mac_ios_debug_unopt_sim_arm64.json's build and its twin whose two
      // steps pass --enable-embedder-api (#198099): run_tests.py and
      // run_ios_tests.sh run another scheme of the Xcode project for it,
      // and each has a Bazel test of that scheme. A step with the flag whose
      // types are not all run so (dart) is in no suite, and its build cannot
      // carry --bazel.
      String steps(String name, {required bool embedderApi, String types = 'objc'}) {
        final unit = embedderApi ? ', "--enable-embedder-api"' : '';
        final scenario = embedderApi ? '"--enable-embedder-api", ' : '';
        return '{"name": "Tests for $name", "language": "python3", '
            '"script": "flutter/testing/run_tests.py", "parameters": ["--variant", "ci/$name", '
            '"--type", "$types", "--ios-variant", "ci/$name"$unit]}, '
            '{"name": "Scenario App Integration Tests", '
            '"script": "flutter/testing/ios_scenario_app/run_ios_tests.sh", '
            '"parameters": [$scenario"ci/$name"]}';
      }

      const flags =
          '--ios --runtime-mode debug --simulator --unoptimized --no-lto --simulator-cpu arm64';
      const ninja = <String>[
        'flutter/testing/ios_scenario_app',
        'flutter/shell/platform/darwin/ios:ios_test_flutter',
      ];
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'mac_ios_engine.json':
            '''
{"builds": [
  ${build('ci/ios_debug_unopt_sim_arm64', '$flags --target-dir ci/ios_debug_unopt_sim_arm64 --bazel', ninja, tests: steps('ios_debug_unopt_sim_arm64', embedderApi: false))},
  ${build('ci/ios_debug_unopt_sim_arm64_embedder_api', '$flags --target-dir ci/ios_debug_unopt_sim_arm64_embedder_api --bazel', ninja, tests: steps('ios_debug_unopt_sim_arm64_embedder_api', embedderApi: true))},
  ${build('ci/ios_debug_unopt_sim_arm64_dart', '$flags --target-dir ci/ios_debug_unopt_sim_arm64_dart --bazel', ninja, tests: steps('ios_debug_unopt_sim_arm64_dart', embedderApi: true, types: 'objc,dart'))}
]}''',
      });
      final List<BuilderBuild> builds = builderBuilds(loaded);
      final BuilderBuild plain = builds.singleWhere(
        (BuilderBuild b) => b.name == 'ci/ios_debug_unopt_sim_arm64',
      );
      final BuilderBuild embedder = builds.singleWhere(
        (BuilderBuild b) => b.name == 'ci/ios_debug_unopt_sim_arm64_embedder_api',
      );
      final BuilderBuild dart = builds.singleWhere(
        (BuilderBuild b) => b.name == 'ci/ios_debug_unopt_sim_arm64_dart',
      );
      expect(plain.testTypes, <String>['objc']);
      expect(plain.embedderApiTypes, isEmpty);
      expect(plain.scriptTests, <String>[
        '//engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests',
      ]);
      expect(embedder.testTypes, isEmpty);
      expect(embedder.embedderApiTypes, <String>['objc']);
      expect(embedder.scriptTests, <String>[
        '//engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests_embedder_api',
      ]);
      expect(embedder.embedderApiTests, isEmpty);
      // The flag is the steps', not the build's: the build is its twin's
      // configuration under its own name.
      expect(embedder.unsupported, isEmpty);
      expect(embedder.bazelFlags, plain.bazelFlags);
      // A step whose types are not all run with the flag is no type's.
      expect(dart.testTypes, isEmpty);
      expect(dart.embedderApiTypes, isEmpty);
      expect(dart.embedderApiTests, <String>['Tests for ios_debug_unopt_sim_arm64_dart']);
      const converted = <String, Set<String>>{
        '//flutter/testing/ios_scenario_app': <String>{'ios_scenario_app'},
        '//flutter/shell/platform/darwin/ios': <String>{'ios_test_flutter'},
      };
      final String buildFile = buildersBuildFile(builds, converted);
      expect(
        buildFile,
        contains('''

# ci/ios_debug_unopt_sim_arm64's tests: run_tests.py --type objc.
# ci/ios_debug_unopt_sim_arm64's steps that run a script of the checkout, as Bazel tests: //engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests.
test_suite(
    name = "ios_debug_unopt_sim_arm64_tests",
    tags = ["manual"],
    tests = [
        "//engine/src/flutter/testing/ios:ios_unit_tests",
        "//engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests",
    ],
)
'''),
      );
      // The twin's suite: the two tests of the other schemes.
      expect(
        buildFile,
        contains('''

# ci/ios_debug_unopt_sim_arm64_embedder_api's tests with the iOS embedder API: run_tests.py --type objc --enable-embedder-api.
# ci/ios_debug_unopt_sim_arm64_embedder_api's steps that run a script of the checkout, as Bazel tests: //engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests_embedder_api.
test_suite(
    name = "ios_debug_unopt_sim_arm64_embedder_api_tests",
    tags = ["manual"],
    tests = [
        "//engine/src/flutter/testing/ios:ios_unit_tests_embedder_api",
        "//engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests_embedder_api",
    ],
)
'''),
      );
      // The third build's run_tests.py step is named as not run; its
      // scenario step has its test.
      expect(
        buildFile,
        contains('''

# Not run, no Bazel test yet: Tests for ios_debug_unopt_sim_arm64_dart (--enable-embedder-api).
# ci/ios_debug_unopt_sim_arm64_dart's steps that run a script of the checkout, as Bazel tests: //engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests_embedder_api.
test_suite(
    name = "ios_debug_unopt_sim_arm64_dart_tests",
    tags = ["manual"],
    tests = ["//engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests_embedder_api"],
)
'''),
      );
      final table = jsonDecode(buildersJson(builds, converted)) as Map<String, Object?>;
      final mac = (table['builds']! as Map<String, Object?>)['mac']! as List<Object?>;
      Map<String, Object?> testsOf(String name) {
        final entry =
            mac.singleWhere((Object? b) => (b! as Map<String, Object?>)['name'] == name)!
                as Map<String, Object?>;
        return entry['tests']! as Map<String, Object?>;
      }

      final Map<String, Object?> tests = testsOf('ci/ios_debug_unopt_sim_arm64_embedder_api');
      expect(
        tests['suite'],
        '//engine/src/flutter/ci/builders:ios_debug_unopt_sim_arm64_embedder_api_tests',
      );
      expect(tests['types'], isEmpty);
      expect(tests['embedder_api_types'], <String, Object?>{
        'objc': <String>['//engine/src/flutter/testing/ios:ios_unit_tests_embedder_api'],
      });
      expect(tests['scripts'], <String>[
        '//engine/src/flutter/testing/ios_scenario_app:ios_scenario_tests_embedder_api',
      ]);
      expect(tests['missing'], isEmpty);
      // A build without such a step has no such key.
      expect(testsOf('ci/ios_debug_unopt_sim_arm64').containsKey('embedder_api_types'), isFalse);
      expect(testsOf('ci/ios_debug_unopt_sim_arm64_dart')['missing'], <String>[
        'Tests for ios_debug_unopt_sim_arm64_dart (--enable-embedder-api)',
      ]);
      // With --bazel, a step with the flag that no Bazel test runs is an
      // error of the builder files; the twin's two steps are none.
      const withBazel =
          "mac_ios_engine.json's ci/ios_debug_unopt_sim_arm64_dart carries --bazel but its steps "
          'Tests for ios_debug_unopt_sim_arm64_dart ask for the iOS embedder API '
          '(--enable-embedder-api) where no Bazel test runs with it';
      expect(bazelBuildErrors(builds), <String>[withBazel]);
    });

    test("the Mac's builds: a platform each, their names kept or prefixed", () {
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'linux_host_engine.json':
            '''
{"builds": [
  ${build('ci/host_debug', '--target-dir ci/host_debug --runtime-mode debug --no-lto', <String>['flutter/build/archives:artifacts'])},
  ${build('ci/android_profile', '--target-dir ci/android_profile --runtime-mode profile --android', <String>['default'])}
]}''',
        'linux_web_engine_build.json':
            '{"builds": [${build('ci/wasm_release', '--web --runtime-mode=release --no-rbe --no-goma', <String>['flutter/web_sdk:flutter_web_sdk_archive'])}]}',
        // The Mac's: its host_debug is an x64 build (tools/gn's --mac-cpu
        // default) and builds other targets than Linux's, so it keeps its
        // OS; --mac --mac-cpu arm64 and a host build with --mac-cpu arm64
        // are the arm64 platform; the Android AOT build from a Mac makes
        // the Mac's gen_snapshot, so it keeps its OS too, though its flags
        // are Linux's.
        'mac_host_engine.json':
            '''
{"builds": [
  ${build('ci/host_debug', '--target-dir ci/host_debug --runtime-mode debug --no-lto --xcode-symlinks', <String>['flutter/build/archives:artifacts', 'flutter/shell/platform/darwin/macos:zip_macos_flutter_framework'])},
  ${build('ci/mac_debug_arm64', '--target-dir ci/mac_debug_arm64 --mac --mac-cpu arm64 --runtime-mode debug --no-lto --xcode-symlinks', <String>['flutter/build/archives:artifacts'])},
  ${build('ci/host_debug_unopt_arm64', '--target-dir ci/host_debug_unopt_arm64 --runtime-mode debug --unoptimized --no-lto --mac-cpu arm64 --xcode-symlinks', <String>[], tests: runTests('Host Tests', 'dart,engine'))}
]}''',
        'mac_android_aot_engine.json':
            '{"builds": [${build('ci/android_profile', '--target-dir ci/android_profile --runtime-mode profile --android --xcode-symlinks', <String>['flutter/lib/snapshot', 'flutter/shell/platform/android:gen_snapshot'])}]}',
        // iOS: --ios a device, --simulator the simulator of
        // --simulator-cpu (x64 unless given); --darwin-extension-safe is
        // the same build under another name.
        'mac_ios_engine.json':
            '''
{"builds": [
  ${build('ci/ios_debug_sim_extension_safe', '--ios --runtime-mode debug --simulator --simulator-cpu=arm64 --no-lto --darwin-extension-safe', <String>[], tests: runTests('Tests for ios_debug_sim_extension_safe', 'objc'))},
  ${build('ci/ios_release', '--target-dir ci/ios_release --ios --runtime-mode release --xcode-symlinks', <String>['flutter/lib/snapshot:generate_snapshot_bins', 'flutter/shell/platform/darwin/ios:flutter_framework'])}
]}''',
        // The developer's: the web build from either host is one build;
        // macos/host_debug (--no-stripped) is the Mac's developer build,
        // from which CI's mac_host_debug differs, so CI's keeps its ci/.
        'local_engine.json':
            '''
{"builds": [
  ${build('linux/wasm_release', '--web --runtime-mode=release --no-rbe --no-goma', <String>['flutter/web_sdk:flutter_web_sdk_archive'])},
  ${build('macos/wasm_release', '--web --runtime-mode=release --no-rbe --no-goma', <String>['flutter/web_sdk:flutter_web_sdk_archive'])},
  ${build('macos/host_debug', '--runtime-mode debug --no-stripped --no-lto --xcode-symlinks', <String>[])}
]}''',
      });
      final List<BuilderBuild> builds = builderBuilds(loaded);
      expect(builds.map((BuilderBuild b) => '${b.name} ${b.configName}'), <String>[
        'ci/host_debug host_debug',
        'ci/android_profile android_profile',
        'ci/wasm_release wasm_release',
        'linux/wasm_release wasm_release',
        'ci/android_profile mac_android_profile',
        'ci/host_debug ci_mac_host_debug',
        'ci/mac_debug_arm64 mac_debug_arm64',
        'ci/host_debug_unopt_arm64 host_debug_unopt_arm64',
        'ci/ios_debug_sim_extension_safe ios_debug_sim_extension_safe',
        'ci/ios_release ios_release',
        'macos/wasm_release wasm_release',
        'macos/host_debug mac_host_debug',
      ]);
      final String bazelrc = configsBazelrc(builds, leftOut: leftOutBuilds(loaded));
      expect(
        bazelrc,
        contains('''
# mac_android_aot_engine.json: ci/android_profile
#   --target-dir ci/android_profile --runtime-mode profile --android --xcode-symlinks
build:mac_android_profile --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=profile --platforms=//engine/src/flutter/build/bazel/toolchains:android_arm_profile --//engine/src/flutter/build/bazel:lto --//engine/src/flutter/build/bazel:stripped=false

# mac_host_engine.json: ci/host_debug
#   --target-dir ci/host_debug --runtime-mode debug --no-lto --xcode-symlinks
build:ci_mac_host_debug --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:macos_x64_debug

# mac_host_engine.json: ci/mac_debug_arm64
#   --target-dir ci/mac_debug_arm64 --mac --mac-cpu arm64 --runtime-mode debug --no-lto --xcode-symlinks
build:mac_debug_arm64 --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:macos_arm64_debug

# mac_host_engine.json: ci/host_debug_unopt_arm64
#   --target-dir ci/host_debug_unopt_arm64 --runtime-mode debug --unoptimized --no-lto --mac-cpu arm64 --xcode-symlinks
build:host_debug_unopt_arm64 --compilation_mode=dbg --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:macos_arm64_debug

# mac_ios_engine.json: ci/ios_debug_sim_extension_safe
#   --ios --runtime-mode debug --simulator --simulator-cpu=arm64 --no-lto --darwin-extension-safe
build:ios_debug_sim_extension_safe --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:ios_sim_arm64_debug

# mac_ios_engine.json: ci/ios_release
#   --target-dir ci/ios_release --ios --runtime-mode release --xcode-symlinks
build:ios_release --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains:ios_arm64_release --//engine/src/flutter/build/bazel:lto --apple_generate_dsym

# local_engine.json: macos/wasm_release
#   --web --runtime-mode=release --no-rbe --no-goma
# The same configuration as linux_web_engine_build.json's ci/wasm_release, above.

# local_engine.json: macos/host_debug
#   --runtime-mode debug --no-stripped --no-lto --xcode-symlinks
build:mac_host_debug --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:macos_x64_debug --//engine/src/flutter/build/bazel:stripped=false
'''),
      );
      // fileHolds: a file read under is_mac exists for the Mac's builds, a
      // Linux one not.
      final BuilderBuild macBuild = builds.firstWhere(
        (BuilderBuild b) => b.configName == 'mac_debug_arm64',
      );
      final BuilderBuild linuxBuild = builds.firstWhere(
        (BuilderBuild b) => b.configName == 'host_debug',
      );
      expect(fileHolds('is_mac', macBuild), isTrue);
      expect(fileHolds('is_linux', macBuild), isFalse);
      expect(fileHolds('is_mac', linuxBuild), isFalse);
      expect(fileHolds('is_linux', linuxBuild), isTrue);
      // The installs: the Mac's host_debug under its own name, the darwin
      // framework listed until it converts; the suite of the arm64 host
      // build runs the Mac's engine list (the Darwin suites among them,
      // txt_unittests not).
      final String buildFile = buildersBuildFile(
        builds,
        <String, Set<String>>{
          '//flutter/build/archives': <String>{'artifacts'},
          '//flutter/web_sdk': <String>{'flutter_web_sdk_archive'},
        },
        convertedTests: <String, Set<String>>{
          '//flutter/fml': <String>{'fml_unittests'},
          '//flutter/txt': <String>{'txt_unittests'},
          '//flutter/shell/platform/darwin/macos': <String>{'flutter_desktop_darwin_unittests'},
        },
      );
      expect(
        buildFile,
        contains('''
# mac_host_engine.json: ci/host_debug
#   bazel run --config=ci_mac_host_debug :ci_mac_host_debug
# Not built, no Bazel counterpart yet: flutter/shell/platform/darwin/macos:zip_macos_flutter_framework.
install(
    name = "ci_mac_host_debug",
    testonly = True,
    contents = ["//engine/src/flutter/build/archives:artifacts"],
    directory = "ci/host_debug",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_mac": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );
      expect(
        buildFile,
        contains('''
# ci/host_debug_unopt_arm64's tests: run_tests.py --type dart,engine.
# Not run, no Bazel test yet: assets_unittests (engine), '''),
      );
      expect(
        buildFile,
        contains('''
test_suite(
    name = "host_debug_unopt_arm64_tests",
    tags = ["manual"],
    tests = [
        "//engine/src/flutter/fml:fml_unittests",
        "//engine/src/flutter/shell/platform/darwin/macos:flutter_desktop_darwin_unittests",
        "//engine/src/flutter/testing/dart",
        "//engine/src/flutter/testing/dart/vm_service",
        "//engine/src/flutter/testing/smoke_test_failure",
    ],
)
'''),
      );
      expect(buildFile, isNot(contains('txt_unittests (engine)')));
      // The objc type: the iOS embedding's XCTest run (testing/ios).
      expect(
        buildFile,
        contains('''
# ci/ios_debug_sim_extension_safe's tests: run_tests.py --type objc.
test_suite(
    name = "ios_debug_sim_extension_safe_tests",
    tags = ["manual"],
    tests = ["//engine/src/flutter/testing/ios:ios_unit_tests"],
)
'''),
      );
    });

    test('a Windows machine is the third host: its own builds are configured, x64 and arm64', () {
      // The files of ci/builders that a Windows machine builds from: names
      // with a backslash, the CPU by --windows-cpu, the Android builders'
      // host tools; and the developer's windows/ builds.
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'linux_host_engine.json':
            '{"builds": [${build('ci/host_debug', '--target-dir ci/host_debug --runtime-mode debug --no-lto --rbe', <String>['flutter/build/archives:artifacts'])}]}',
        'windows_host_engine.json':
            '''
{"builds": [
  ${build(r'ci\\host_debug', '--target-dir ci/host_debug --runtime-mode debug --no-lto --rbe', <String>['flutter/build/archives:artifacts', 'flutter/tools/font_subset'])},
  ${build(r'ci\\host_release', '--target-dir ci/host_release --runtime-mode release --thin-lto --rbe', <String>['flutter/build/archives:artifacts'])}
]}''',
        'windows_arm_host_engine.json':
            '''
{"builds": [
  ${build(r'ci\\host_debug_arm64', '--target-dir ci/host_debug_arm64 --runtime-mode debug --no-lto --windows-cpu arm64 --rbe', <String>['flutter/build/archives:artifacts'])},
  ${build(r'ci\\host_debug_x86', '--target-dir ci/host_debug_x86 --runtime-mode debug --no-lto --windows-cpu x86 --rbe', <String>['flutter/build/archives:artifacts'])}
]}''',
        'windows_android_aot_engine.json':
            '{"builds": [${build(r'ci\\android_release', '--target-dir ci/android_release --runtime-mode release --android --rbe', <String>['flutter'])}]}',
        'local_engine.json':
            '''
{"builds": [
  ${build('windows/host_debug', '--runtime-mode debug --no-stripped --no-lto --rbe', <String>[])},
  ${build('windows/host_release', '--runtime-mode release --no-stripped --no-lto --rbe', <String>[])}
]}''',
      });
      expect(BuilderBuild.bareName(r'ci\host_debug'), 'host_debug');
      expect(BuilderBuild.bareName('windows/host_debug'), 'host_debug');
      final List<BuilderBuild> builds = builderBuilds(loaded);
      // A Windows build with a Linux build's name keeps its OS; CI's build
      // with LTO has the developer's name and other flags, and keeps its ci.
      expect(builds.map((BuilderBuild b) => '${b.host.name} ${b.name} ${b.configName}'), <String>[
        'linux ci/host_debug host_debug',
        r'windows ci\android_release android_release',
        r'windows ci\host_debug_arm64 host_debug_arm64',
        r'windows ci\host_debug_x86 host_debug_x86',
        r'windows ci\host_debug windows_host_debug',
        r'windows ci\host_release ci_host_release',
        'windows windows/host_debug windows_host_debug',
        'windows windows/host_release host_release',
      ]);
      BuilderBuild named(String name) => builds.firstWhere((BuilderBuild b) => b.name == name);
      // The machine's own x64 build: the Windows platform of the mode.
      expect(named(r'ci\host_debug').unsupported, isEmpty);
      expect(named(r'ci\host_debug').bazelFlags, <String>[
        '--compilation_mode=opt',
        '--//engine/src/flutter/common:runtime_mode=debug',
        '--platforms=//engine/src/flutter/build/bazel/toolchains:windows_x64_debug',
      ]);
      // --no-stripped is nothing for a Windows target: the developer's build
      // is CI's.
      expect(named('windows/host_debug').bazelFlags, named(r'ci\host_debug').bazelFlags);
      // CI's release build, with ThinLTO: the mode's platform and the
      // build's two LTO settings, which the Windows toolchain reads.
      expect(named(r'ci\host_release').unsupported, isEmpty);
      expect(named(r'ci\host_release').bazelFlags, <String>[
        '--compilation_mode=opt',
        '--//engine/src/flutter/common:runtime_mode=release',
        '--platforms=//engine/src/flutter/build/bazel/toolchains:windows_x64_release',
        '--//engine/src/flutter/build/bazel:lto',
        '--//engine/src/flutter/build/bazel:thin_lto',
      ]);
      // The arm64 build an x64 machine makes: the arm64 Windows platform of
      // the mode.
      expect(named(r'ci\host_debug_arm64').unsupported, isEmpty);
      expect(named(r'ci\host_debug_arm64').bazelFlags, <String>[
        '--compilation_mode=opt',
        '--//engine/src/flutter/common:runtime_mode=debug',
        '--platforms=//engine/src/flutter/build/bazel/toolchains:windows_arm64_debug',
      ]);
      // What has no configuration, each with its reason: a CPU the Bazel
      // build has no Windows platform of, and another platform's build on a
      // Windows machine.
      expect(named(r'ci\host_debug_x86').unsupported, <String>[
        '--windows-cpu=x86 (the Bazel build has Windows x64 and arm64 platforms only)',
      ]);
      const androidRefusal =
          '--android (a Windows machine builds its own platform under Bazel, and of an Android '
          "build the host's gen_snapshot alone)";
      expect(named(r'ci\android_release').unsupported, <String>[androidRefusal]);
      expect(named('windows/host_release').unsupported, isEmpty);

      final String bazelrc = configsBazelrc(builds, leftOut: leftOutBuilds(loaded));
      expect(
        bazelrc,
        contains(r'''
# windows_host_engine.json: ci\host_debug
#   --target-dir ci/host_debug --runtime-mode debug --no-lto --rbe
build:windows_host_debug --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:windows_x64_debug
'''),
      );
      expect(
        bazelrc,
        contains(r'''
# local_engine.json: windows/host_debug
#   --runtime-mode debug --no-stripped --no-lto --rbe
# The same configuration as windows_host_engine.json's ci\host_debug, above.
'''),
      );
      expect(
        bazelrc,
        contains(r'''
# windows_arm_host_engine.json: ci\host_debug_arm64
#   --target-dir ci/host_debug_arm64 --runtime-mode debug --no-lto --windows-cpu arm64 --rbe
build:host_debug_arm64 --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug --platforms=//engine/src/flutter/build/bazel/toolchains:windows_arm64_debug
'''),
      );
      expect(
        bazelrc,
        contains(r'''
# windows_arm_host_engine.json: ci\host_debug_x86
#   --target-dir ci/host_debug_x86 --runtime-mode debug --no-lto --windows-cpu x86 --rbe
# No configuration: the Bazel build cannot express
#   --windows-cpu=x86 (the Bazel build has Windows x64 and arm64 platforms only)
'''),
      );
      expect(
        bazelrc,
        contains(r'''
# windows_host_engine.json: ci\host_release
#   --target-dir ci/host_release --runtime-mode release --thin-lto --rbe
build:ci_host_release --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains:windows_x64_release --//engine/src/flutter/build/bazel:lto --//engine/src/flutter/build/bazel:thin_lto
'''),
      );
      expect(bazelrc, isNot(contains('build:android_release')));

      // fileHolds: a file GN reads under is_win exists for the machine's own
      // builds; they are no Linux builds.
      expect(fileHolds('is_win', named(r'ci\host_debug')), isTrue);
      expect(fileHolds('is_linux', named(r'ci\host_debug')), isFalse);
      expect(fileHolds('is_win', named(r'ci\host_debug_arm64')), isTrue);
      expect(fileHolds('is_linux', named(r'ci\host_debug_arm64')), isFalse);
      expect(fileHolds('is_win', named('ci/host_debug')), isFalse);
      expect(fileHolds('is_linux', named('ci/host_debug')), isTrue);

      // The install is the machine's alone.
      final converted = <String, Set<String>>{
        '//flutter/build/archives': <String>{'artifacts', 'archive_win_gen_snapshot'},
        '//flutter/tools/font_subset': <String>{'font_subset'},
      };
      final String buildFile = buildersBuildFile(builds, converted);
      expect(
        buildFile,
        contains(r'''
# windows_host_engine.json: ci\host_debug
#   bazel run --config=windows_host_debug :windows_host_debug
install(
    name = "windows_host_debug",
    testonly = True,
    contents = [
        "//engine/src/flutter/build/archives:artifacts",
        "//engine/src/flutter/tools/font_subset:font_subset",
    ],
    directory = "ci/host_debug",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_win": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );
      // The arm64 build: an install of its own, on the same machine.
      expect(
        buildFile,
        contains(r'''
# windows_arm_host_engine.json: ci\host_debug_arm64
#   bazel run --config=host_debug_arm64 :host_debug_arm64
install(
    name = "host_debug_arm64",
    testonly = True,
    contents = ["//engine/src/flutter/build/archives:artifacts"],
    directory = "ci/host_debug_arm64",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_win": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );
      // The build without a configuration is listed with what its flags
      // would be.
      expect(
        buildFile,
        contains(r'''
# windows_arm_host_engine.json: ci\host_debug_x86
#   no configuration (configs.bazelrc); the flags would be:
#   --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=debug
'''),
      );
      // CI's release build, into its own directory under its own name.
      expect(
        buildFile,
        contains(r'''
# windows_host_engine.json: ci\host_release
#   bazel run --config=ci_host_release :ci_host_release
install(
    name = "ci_host_release",
    testonly = True,
    contents = ["//engine/src/flutter/build/archives:artifacts"],
    directory = "ci/host_release",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_win": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );

      // The table tools/gn --bazel reads has the machine's builds under
      // their own key; a build without a configuration is listed with why.
      final table =
          (jsonDecode(buildersJson(builds, converted)) as Map<String, Object?>)['builds']!
              as Map<String, Object?>;
      expect(table.keys, <String>['linux', 'mac', 'windows']);
      final List<Map<String, Object?>> windows = (table['windows']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(windows.map((Map<String, Object?> b) => b['name']), <String>[
        r'ci\android_release',
        r'ci\host_debug_arm64',
        r'ci\host_debug_x86',
        r'ci\host_debug',
        r'ci\host_release',
        'windows/host_debug',
        'windows/host_release',
      ]);
      final Map<String, Object?> hostDebug = windows[3];
      expect(hostDebug['config'], 'windows_host_debug');
      expect(hostDebug['install'], '//engine/src/flutter/ci/builders:windows_host_debug');
      expect(hostDebug['build_directory'], 'ci/host_debug');
      final Map<String, Object?> hostRelease = windows[4];
      expect(hostRelease['config'], 'ci_host_release');
      expect(hostRelease['unsupported'], isEmpty);
      expect(hostRelease['install'], '//engine/src/flutter/ci/builders:ci_host_release');
      expect(hostRelease['build_directory'], 'ci/host_release');
      final Map<String, Object?> hostDebugArm64 = windows[1];
      expect(hostDebugArm64['config'], 'host_debug_arm64');
      expect(hostDebugArm64['unsupported'], isEmpty);
      expect(hostDebugArm64['install'], '//engine/src/flutter/ci/builders:host_debug_arm64');
      expect(hostDebugArm64['build_directory'], 'ci/host_debug_arm64');
      final Map<String, Object?> hostDebugX86 = windows[2];
      expect(hostDebugX86['config'], isNull);
      expect(hostDebugX86['unsupported'], <String>[
        '--windows-cpu=x86 (the Bazel build has Windows x64 and arm64 platforms only)',
      ]);
      expect(hostDebugX86['install'], isNull);
      expect(table['mac']! as List<Object?>, isEmpty);
    });

    test("of an Android build a Windows machine builds the host's gen_snapshot alone", () {
      // The Android builders' Windows builds: one ninja target each, the
      // archive of the gen_snapshot.exe an application is compiled with on
      // a Windows machine. The program is the host's and takes nothing of
      // the Android toolchain, so such a build has the Android platform of
      // its CPU and mode for a configuration, as the Linux build of the
      // name has; an Android build there with another target beside it, or
      // with ninja's default, has none.
      const archive = 'flutter/build/archives:archive_win_gen_snapshot';
      final Map<String, BuilderConfig> loaded = configs(<String, String>{
        'linux_android_aot_engine.json':
            '{"builds": [${build('ci/android_release', '--target-dir ci/android_release --runtime-mode release --android --rbe', <String>['flutter/build/archives:artifacts'])}]}',
        'windows_android_aot_engine.json':
            '''
{"builds": [
  ${build(r'ci\\android_profile_arm64', '--target-dir ci/android_profile_arm64 --runtime-mode profile --android --android-cpu=arm64 --rbe', <String>[archive])},
  ${build(r'ci\\android_release', '--target-dir ci/android_release --runtime-mode release --android --rbe', <String>[archive])},
  ${build(r'ci\\android_release_x64', '--target-dir ci/android_release_x64 --runtime-mode release --android --android-cpu=x64 --rbe', <String>[archive, 'flutter'])}
]}''',
        'local_engine.json':
            '{"builds": [${build('windows/android_debug_unopt', '--runtime-mode debug --android --unoptimized --no-lto --rbe', <String>[])}]}',
      });
      final List<BuilderBuild> builds = builderBuilds(loaded);
      BuilderBuild named(String name) =>
          builds.firstWhere((BuilderBuild b) => b.name == name && b.host == BuilderHost.windows);
      // 32-bit arm, tools/gn's default CPU: the arm platform of the mode
      // and the flags of a build with LTO, as the Linux build has them. A
      // Linux build has the name, so the Windows build keeps its OS.
      expect(named(r'ci\android_release').unsupported, isEmpty);
      expect(named(r'ci\android_release').bazelFlags, <String>[
        '--compilation_mode=opt',
        '--//engine/src/flutter/common:runtime_mode=release',
        '--platforms=//engine/src/flutter/build/bazel/toolchains:android_arm_release',
        '--//engine/src/flutter/build/bazel:lto',
        '--//engine/src/flutter/build/bazel:stripped=false',
      ]);
      expect(
        named(r'ci\android_release').bazelFlags,
        builds.firstWhere((BuilderBuild b) => b.name == 'ci/android_release').bazelFlags,
      );
      expect(named(r'ci\android_release').configName, 'windows_android_release');
      // arm64: its platform; no other build has the name.
      expect(named(r'ci\android_profile_arm64').unsupported, isEmpty);
      expect(
        named(r'ci\android_profile_arm64').bazelFlags,
        contains('--platforms=//engine/src/flutter/build/bazel/toolchains:android_arm64_profile'),
      );
      expect(named(r'ci\android_profile_arm64').configName, 'android_profile_arm64');
      // Another target beside the archive, and ninja's default: the engine
      // for Android, which a Windows machine does not build.
      const refusal =
          '--android (a Windows machine builds its own platform under Bazel, and of an Android '
          "build the host's gen_snapshot alone)";
      expect(named(r'ci\android_release_x64').unsupported, <String>[refusal]);
      expect(named('windows/android_debug_unopt').unsupported, contains(refusal));

      final String bazelrc = configsBazelrc(builds, leftOut: leftOutBuilds(loaded));
      expect(
        bazelrc,
        contains(r'''
# windows_android_aot_engine.json: ci\android_release
#   --target-dir ci/android_release --runtime-mode release --android --rbe
build:windows_android_release --compilation_mode=opt --//engine/src/flutter/common:runtime_mode=release --platforms=//engine/src/flutter/build/bazel/toolchains:android_arm_release --//engine/src/flutter/build/bazel:lto --//engine/src/flutter/build/bazel:stripped=false
'''),
      );
      expect(bazelrc, isNot(contains('build:android_release_x64')));

      // The install: the archive, into the build's directory, on a Windows
      // machine alone.
      final converted = <String, Set<String>>{
        '//flutter/build/archives': <String>{'artifacts', 'archive_win_gen_snapshot'},
      };
      final String buildFile = buildersBuildFile(builds, converted);
      expect(
        buildFile,
        contains(r'''
# windows_android_aot_engine.json: ci\android_release
#   bazel run --config=windows_android_release :windows_android_release
install(
    name = "windows_android_release",
    testonly = True,
    contents = ["//engine/src/flutter/build/archives:archive_win_gen_snapshot"],
    directory = "ci/android_release",
    target_compatible_with = select({
        "//engine/src/flutter/build/bazel:host_os_is_win": [],
        "//conditions:default": ["@platforms//:incompatible"],
    }),
)
'''),
      );

      // The table tools/gn --bazel reads: the build with its configuration
      // and its install; the one with another target with neither.
      final table =
          (jsonDecode(buildersJson(builds, converted)) as Map<String, Object?>)['builds']!
              as Map<String, Object?>;
      final List<Map<String, Object?>> windows = (table['windows']! as List<Object?>)
          .cast<Map<String, Object?>>();
      Map<String, Object?> entry(String name) =>
          windows.firstWhere((Map<String, Object?> b) => b['name'] == name);
      expect(entry(r'ci\android_release')['config'], 'windows_android_release');
      expect(entry(r'ci\android_release')['unsupported'], isEmpty);
      expect(
        entry(r'ci\android_release')['install'],
        '//engine/src/flutter/ci/builders:windows_android_release',
      );
      expect(entry(r'ci\android_release')['build_directory'], 'ci/android_release');
      expect(entry(r'ci\android_release')['ninja_targets'], <String>[archive]);
      expect(entry(r'ci\android_release_x64')['config'], isNull);
      expect(entry(r'ci\android_release_x64')['unsupported'], <String>[refusal]);
      expect(entry(r'ci\android_release_x64')['install'], isNull);
    });
  });

  group('mirrored lists', () {
    test('agreeing lists pass; a test added to GN alone is reported', () {
      final GnSourceTree tree = sourceTree(<String, String>{
        'flutter/testing/dart/BUILD.gn': r'''
tests = [
  "a_test.dart",
  "b_test.dart",
]
foreach(test, tests) {
  flutter_frontend_server("compile_$test") {
    main_dart = test
  }
}
''',
        'flutter/testing/dart/BUILD.bazel': '''
flutter_dart_tests(
    name = "dart",
    tests = [
        "a_test.dart",  # a comment
        "b_test.dart",
    ],
    vm_service = False,
)
''',
      });
      const lists = <String, MirroredList>{'//flutter/testing/dart': MirroredList('tests')};
      expect(mirroredListMismatches(tree, lists), isEmpty);
      File(
        p.join(tree.root, 'flutter/testing/dart/BUILD.gn'),
      ).writeAsStringSync('tests = [\n  "a_test.dart",\n  "b_test.dart",\n  "c_test.dart",\n]\n');
      final reloaded = GnSourceTree(tree.root, gnBinary: gnBinary);
      final List<String> messages = mirroredListMismatches(reloaded, lists);
      expect(messages, hasLength(1));
      expect(messages.single, contains('missing c_test.dart'));
      expect(messages.single, contains('hand-written'));
    });

    test('the Starlark list is read strictly', () {
      expect(bazelListAttribute('x(\n    tests = ["a.dart", "b.dart"],\n)\n', 'tests'), <String>[
        'a.dart',
        'b.dart',
      ]);
      expect(
        bazelListAttribute('tests = [\n    "a.dart",\n]\ntests = ["b.dart"]\n', 'tests'),
        isNull,
      );
      expect(bazelListAttribute('tests = ["a.dart"] + more\n', 'tests'), <String>['a.dart']);
      expect(bazelListAttribute('tests = [name + ".dart"]\n', 'tests'), isNull);
      expect(bazelListAttribute('srcs = ["a.dart"]\n', 'tests'), isNull);
    });
  });

  group("BUILDCONFIG.gn's Windows ThinLTO config", () {
    Set<String> optOuts(String buildconfig) {
      final GnSourceTree tree = sourceTree(<String, String>{'BUILDCONFIG.gn': buildconfig});
      return windowsThinLtoOptOuts(tree.load(tree.resolve(tree.buildconfig!)));
    }

    Matcher stops(String message) =>
        throwsA(isA<GnError>().having((GnError e) => e.message, 'message', contains(message)));

    // The removal as the file has it, for the other shapes to replace.
    const removal = '''
      if (_label == "//flutter/loader:libvulkan") {
        configs -= [ _win_thin_lto_config ]
      }
''';

    test('the shared libraries the template names are read', () {
      expect(thinLtoBuildconfig, contains(removal));
      expect(optOuts(thinLtoBuildconfig), <String>{'//flutter/loader:libvulkan'});
      // Several: in one comparison, and in comparisons of their own.
      expect(
        optOuts(
          thinLtoBuildconfig.replaceFirst(removal, '''
      if (_label == "//a:b" || _label == "//c:d") {
        configs -= [ _win_thin_lto_config ]
      }
      if (_label == "//e:f") {
        configs -= [ _win_thin_lto_config ]
      }
'''),
        ),
        <String>{'//a:b', '//c:d', '//e:f'},
      );
      // None: the template without a removal; a file without the config.
      expect(optOuts(thinLtoBuildconfig.replaceFirst(removal, '')), isEmpty);
      expect(optOuts('is_win = current_os == "win"\n'), isEmpty);
    });

    test("the engine's own file names the Khronos loader", () {
      // The package lives at engine/src/flutter/tools/gn_to_bazel.
      final tree = GnSourceTree(
        p.join(Directory.current.path, '..', '..', '..'),
        gnBinary: gnBinary,
      );
      expect(tree.buildconfig, '//build/config/BUILDCONFIG.gn');
      expect(windowsThinLtoOptOuts(tree.load(tree.resolve(tree.buildconfig!))), <String>{
        '//flutter/third_party/vulkan-deps/vulkan-loader/src:libvulkan',
      });
    });

    test('any other use of the config stops the conversion', () {
      const unread = 'in a way the converter does not read';
      String replaced(String from, String to) {
        expect(thinLtoBuildconfig, contains(from));
        return thinLtoBuildconfig.replaceFirst(from, to);
      }

      // Another kind of target built without: a template for it, a template
      // of another name over shared libraries, or the shared_library
      // template declaring another kind.
      expect(
        () => optOuts(
          replaced('template("shared_library")', 'template("executable")').replaceFirst(
            'target("shared_library", target_name)',
            'target("executable", target_name)',
          ),
        ),
        stops(unread),
      );
      expect(
        () => optOuts(replaced('template("shared_library")', 'template("plugin_library")')),
        stops(unread),
      );
      expect(
        () => optOuts(
          replaced(
            'target("shared_library", target_name)',
            'target("loadable_module", target_name)',
          ),
        ),
        stops(unread),
      );
      // Every shared library built without.
      expect(
        () => optOuts(replaced(removal, '      configs -= [ _win_thin_lto_config ]\n')),
        stops(unread),
      );
      // A label that is not the target's own.
      expect(
        () => optOuts(replaced('"label_no_toolchain"', '"label_with_toolchain"')),
        stops(unread),
      );
      // A condition on anything but the label being one of some.
      expect(
        () => optOuts(
          replaced(
            '_label == "//flutter/loader:libvulkan"',
            '_label != "//flutter/loader:libvulkan"',
          ),
        ),
        stops(unread),
      );
      expect(
        () => optOuts(
          replaced(
            '_label == "//flutter/loader:libvulkan"',
            '_label == "//flutter/loader:libvulkan" && is_official_build',
          ),
        ),
        stops(unread),
      );
      // A branch for the libraries not named.
      expect(
        () => optOuts(
          replaced(removal, '''
      if (_label == "//flutter/loader:libvulkan") {
        configs -= [ _win_thin_lto_config ]
      } else {
        configs += [ "//build/config/compiler:optimize" ]
      }
'''),
        ),
        stops(unread),
      );
      // The config a default under another condition (the first of the
      // file's two).
      expect(
        () => optOuts(replaced('if (_use_win_thin_lto_config) {', 'if (is_win) {')),
        stops(unread),
      );
      // The config somewhere else: in another list, in a string.
      expect(
        () => optOuts('${thinLtoBuildconfig}_executable_configs = [ _win_thin_lto_config ]\n'),
        stops(unread),
      );
      expect(
        () => optOuts('${thinLtoBuildconfig}print("\$_win_thin_lto_config")\n'),
        stops(unread),
      );
      // Another config under the name; another condition for listing it.
      expect(
        () => optOuts(
          replaced('"//build/config/compiler:win_thin_lto"', '"//build/config/compiler:thin_lto"'),
        ),
        stops('is not //build/config/compiler:win_thin_lto'),
      );
      expect(
        () =>
            optOuts(replaced('is_win && !is_debug', 'is_win && !is_debug && target_cpu == "x64"')),
        stops('is not `is_win && !is_debug`'),
      );
    });
  });

  group('the Windows port', () {
    test('reads is_win as a condition in the files it has reached, as false elsewhere', () {
      final Assumptions generation = generationAssumptions();
      expect(generation['is_win'], const GnBoolValue(false));
      for (final gnPackage in <String>[
        ...windowsPort,
        ...windowsPortTrees,
        // A tree enters whole: a directory under its root.
        '${windowsPortTrees.first}/src',
      ]) {
        final Assumptions reached = fileAssumptions(
          generation,
          gnPackage,
          manifestEntry(gnPackage),
        );
        expect(reached['is_win'], isNull, reason: gnPackage);
        expect(
          reached.apply(const ConditionVariable('is_win')),
          const ConditionVariable('is_win'),
          reason: gnPackage,
        );
        // The platforms no port has reached stay ruled out.
        expect(reached['is_fuchsia'], const GnBoolValue(false), reason: gnPackage);
      }
      // A file the port has not reached: the Android embedding's, which no
      // Windows build takes.
      const elsewhere = '//flutter/shell/platform/android';
      expect(inWindowsPort(elsewhere), isFalse);
      // A directory whose name a tree's begins is none of the tree's.
      expect(inWindowsPort('${windowsPortTrees.first}_other'), isFalse);
      final Assumptions deferred = fileAssumptions(generation, elsewhere, manifestEntry(elsewhere));
      expect(deferred.apply(const ConditionVariable('is_win')), Condition.never);
    });

    test('ANGLE has no OpenGL backend on a Mac, nor where Windows is built for arm64', () {
      // angle.gni's angle_enable_gl as ANGLE's files are given it
      // (angleHosts): tools/gn's `false` on a Mac, and angle.gni's own
      // is_win_arm64, `is_win && target_cpu == "arm64"`.
      final Condition enabled = (angleHosts['angle_enable_gl']! as GnConditionValue).condition;
      expect(enabled.gnSource, '!is_mac && (!is_win || target_cpu != "arm64")');
      // A Linux host's build has the backend, whatever it is built for.
      expect(linuxHostAssumptions().apply(enabled), Condition.always);
    });

    test('leaves a file its own assumptions, on top', () {
      const file = ConvertedFile(
        '//flutter/fml',
        assume: <String, GnValue>{'glfw_vulkan_library': GnStringValue('')},
      );
      final Assumptions assumptions = fileAssumptions(
        generationAssumptions(),
        file.gnPackage,
        file,
      );
      expect(assumptions['is_win'], isNull);
      expect(assumptions['glfw_vulkan_library'], const GnStringValue(''));
      // A file that fixes is_win itself (ANGLE's hosts would) keeps its word.
      const fixed = ConvertedFile(
        '//flutter/fml',
        assume: <String, GnValue>{'is_win': GnBoolValue(false)},
      );
      expect(
        fileAssumptions(generationAssumptions(), fixed.gnPackage, fixed)['is_win'],
        const GnBoolValue(false),
      );
    });

    test('names generated files only', () {
      expect(convertedFiles.map((ConvertedFile file) => file.gnPackage), containsAll(windowsPort));
    });

    test("has reached the root file: its unittests group is GN's on a Windows host", () {
      // flutter:unittests is the ninja target of the Windows test builder's
      // build. GN's group has, on a Windows host, the Windows shell's and
      // the accessibility library's suites and Impeller's, and none of the
      // Android embedding's. The generated file is the converter's own
      // (the round trip below); here, which branch names what.
      expect(inWindowsPort('//flutter'), isTrue);
      final String file = readText(p.join(Directory.current.path, '..', '..', 'BUILD.bazel'));
      final int start = file.indexOf('    name = "unittests",\n');
      expect(start, isNonNegative);
      final String unittests = file.substring(start, file.indexOf('\n)\n', start));
      String branch(String key) {
        final int from = unittests.indexOf('        "$key": [\n');
        expect(from, isNonNegative, reason: key);
        return unittests.substring(from, unittests.indexOf('        ],\n', from));
      }

      const shell = '//engine/src/flutter/shell/platform/windows';
      expect(
        branch(':when_enable_unittests_and_is_win'),
        allOf(
          contains('"$shell:flutter_windows_unittests"'),
          contains('"$shell/client_wrapper:client_wrapper_windows_unittests"'),
        ),
      );
      expect(
        branch(':when_enable_unittests_and_is_mac_or_is_win'),
        contains('"//engine/src/flutter/third_party/accessibility:accessibility_unittests"'),
      );
      expect(
        branch(':when_enable_unittests_and_is_mac_or_is_linux_or_is_win'),
        allOf(
          contains('"//engine/src/flutter/impeller:impeller_unittests"'),
          contains('"//engine/src/flutter/impeller:impeller_dart_unittests"'),
        ),
      );
      // The Android embedding's host tests are every host's but Windows'.
      expect(
        branch(':when_enable_unittests_and_not_is_win'),
        contains('"//engine/src/flutter/shell/platform/android/jni:jni_unittests"'),
      );
      expect(
        branch('//engine/src/flutter/testing:unittests_enabled'),
        isNot(contains('/shell/platform/android/')),
      );
    });

    test("has reached GLFW: a Windows host's library has the Win32 backend", () async {
      // The shape of the tree's library (build/secondary's BUILD.gn): the
      // common sources call the host's threads, timer and modules, which
      // each host's branch brings with its window system's backend.
      const package = '//flutter/third_party/glfw';
      expect(inWindowsPort(package), isTrue);
      final String output = await convert(
        '''
source_set("glfw") {
  sources = [ "src/init.c" ]
  if (is_win) {
    sources += [
      "src/win32_init.c",
      "src/win32_thread.c",
    ]
    libs = [ "Gdi32.lib" ]
    defines = [ "_GLFW_WIN32" ]
  } else if (is_linux) {
    sources += [
      "src/posix_thread.c",
      "src/x11_init.c",
    ]
    defines = [ "_GLFW_X11" ]
  }
}
''',
        gnPackage: package,
        assumptions: fileAssumptions(generationAssumptions(), package, manifestEntry(package)),
      );
      final int windows = output.indexOf('src/win32_thread.c"');
      final int linux = output.indexOf('src/posix_thread.c"');
      expect(windows, isNonNegative, reason: output);
      expect(linux, isNonNegative, reason: output);
      // Each under its own host's key of one select().
      String keyBefore(int at) {
        final String before = output.substring(0, at);
        final int key = before.lastIndexOf('"@platforms//os:');
        return before.substring(key, before.indexOf('"', key + 1) + 1);
      }

      expect(keyBefore(windows), '"@platforms//os:windows"');
      expect(keyBefore(linux), '"@platforms//os:linux"');
      expect(output, contains('_GLFW_WIN32'));
      expect(output, contains('Gdi32.lib'));
      // Read as a file the port has not reached, the library has no Windows
      // branch at all: what a Windows host got until the tree entered.
      final String deferred = await convert(
        '''
source_set("glfw") {
  sources = [ "src/init.c" ]
  if (is_win) {
    sources += [ "src/win32_thread.c" ]
  } else if (is_linux) {
    sources += [ "src/posix_thread.c" ]
  }
}
''',
        gnPackage: package,
        assumptions: generationAssumptions(),
      );
      expect(deferred, isNot(contains('win32_thread.c')));
      expect(deferred, contains('posix_thread.c'));
    });

    test('names as trees none that has a generated file checked in', () {
      for (final String root in windowsPortTrees) {
        expect(
          convertedFiles
              .map((ConvertedFile file) => file.gnPackage)
              .where((String gnPackage) => gnPackage == root || gnPackage.startsWith('$root/')),
          isEmpty,
          reason: root,
        );
      }
    });

    test('Assumptions.without drops what it is told to and no build invariant', () {
      final assumptions = Assumptions(const <String, GnValue>{
        'is_win': GnBoolValue(false),
        'is_qnx': GnBoolValue(false),
      });
      final Assumptions open = assumptions.without(const <String>{'is_win', 'is_clang'});
      expect(open['is_win'], isNull);
      expect(open['is_qnx'], const GnBoolValue(false));
      expect(open['is_clang'], const GnBoolValue(true));
      expect(assumptions.without(const <String>{'is_fuchsia'}), same(assumptions));
    });
  });

  group('round trip', () {
    // The checked-in files the converter generates (see the manifest); a
    // difference means the GN file changed without regenerating, or the
    // converter did.
    for (final ConvertedFile file in convertedFiles) {
      test(file.gnPackage, () async {
        // The package lives at engine/src/flutter/tools/gn_to_bazel.
        final String directory = p.join(
          Directory.current.path,
          '..',
          '..',
          '..',
          file.gnPackage.substring(2),
        );
        final tree = GnSourceTree(
          p.join(Directory.current.path, '..', '..', '..'),
          gnBinary: gnBinary,
        );
        final GnFileEvaluation evaluation = evaluateGnFile(
          tree.load(p.join(directory, 'BUILD.gn')),
          assumptions: fileAssumptions(generationAssumptions(), file.gnPackage, file),
          templates: templateMappings.keys.toSet(),
          externalVariables: knownExternalVariables,
          booleanVariables: knownBooleanVariables,
          skipTargets: file.skip.keys.toSet(),
          tree: tree,
          importPolicy: engineImportPolicy,
          condition: file.fileCondition,
          targetConditions: file.targetConditionsRead,
        );
        final String output = emitBuildFile(
          evaluation,
          gnPackage: file.gnPackage,
          skipTargets: file.skip.keys.toSet(),
          appendix: file.appendix ?? file.appendixFrom?.call(tree),
          layout: mainRepositoryLayout,
          implicitDeps: file.implicitDeps,
          tree: tree,
          // What dependencies hand this file's targets is read as the
          // converter's run reads it: each dependency's file under the
          // generation's assumptions and its own, not under this file's (a
          // file the Windows port has reached does not open is_win in
          // ANGLE's).
          forwardedFlags: DependencyResolver(tree: tree, assumptions: generationAssumptions()),
          unconvertedDeps: file.unconvertedDeps,
          filesGroups: file.filesGroups,
          linkedStaticLibraries: file.linkedStaticLibraries,
          extraSources: file.extraSources,
          extraSourcesWhen: file.extraSourcesWhen,
        );
        expect(output, File(p.join(directory, 'BUILD.bazel')).readAsStringSync());
        // Every skip in the manifest names a target that exists.
        expect(evaluation.skipped, unorderedEquals(file.skip.keys));
      });
    }
  });
}
