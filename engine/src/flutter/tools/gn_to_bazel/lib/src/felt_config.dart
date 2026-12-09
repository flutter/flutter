// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// felt's configuration (lib/web_ui/test/felt_config.yaml) and the test fonts
/// of its copy step (lib/web_ui/dev/steps/copy_artifacts_step.dart) as a
/// Starlark table, for lib/web_ui/BUILD.bazel's one `web_ui_tests` call
/// (build_defs/web/web_ui_tests.bzl).
///
/// felt_config.yaml is the web team's source of truth for the web engine's
/// unit tests: the compile configurations (compiler and renderer), the test
/// sets (a directory of test files each), the test bundles (a test set
/// compiled under one or more compile configurations), the run
/// configurations (a browser with its flags and variant) and the test suites
/// (a bundle run under a run configuration). Bazel cannot read YAML, so the
/// converter writes the same tables into `felt_config.bzl` beside the BUILD
/// file -- the names and the references among them, which is all the macro
/// needs; a run configuration's flags and variant stay felt's own, read from
/// the YAML by suite name at run time -- and `--check` holds the two files
/// together.
///
/// The fonts the tests load are no part of the YAML: felt's copy step has
/// them in a table of its own, with the FontManifest.json entry it writes
/// for each, and the build lays the same fonts and the same manifest
/// (web_ui_test_artifacts). [FeltTestFont.parseCopyStep] reads that method
/// into the table's `test_fonts`, so that a font felt adds or replaces is
/// a rerun of the converter here, and one it describes in a way this does
/// not read is an error rather than a manifest that differs from felt's.
library;

import 'package:yaml/yaml.dart';

/// felt_config.yaml, parsed as felt's own dev/felt_config.dart parses it
/// (the same required fields and references).
final class FeltConfig {
  FeltConfig._({
    required this.compileConfigs,
    required this.testSets,
    required this.testBundles,
    required this.runConfigs,
    required this.testSuites,
    required this.testFonts,
  });

  /// Parses the text of felt_config.yaml. Throws a [FormatException] on a
  /// missing field or a dangling reference, naming the entry. [testFonts]
  /// are the copy step's ([FeltTestFont.parseCopyStep]).
  factory FeltConfig.parse(String yaml, {List<FeltTestFont> testFonts = const <FeltTestFont>[]}) {
    final Object? document = loadYaml(yaml);
    if (document is! YamlMap) {
      throw const FormatException('felt_config.yaml is not a mapping');
    }
    final compileConfigs = <String, FeltCompileConfig>{};
    for (final YamlMap node in _list(document, 'compile-configs')) {
      final String name = _string(node, 'name', 'a compile config');
      _unique(compileConfigs, name, 'compile config');
      compileConfigs[name] = FeltCompileConfig(
        compiler: _string(node, 'compiler', 'compile config $name'),
        renderer: _string(node, 'renderer', 'compile config $name'),
      );
    }
    final testSets = <String, String>{};
    for (final YamlMap node in _list(document, 'test-sets')) {
      final String name = _string(node, 'name', 'a test set');
      _unique(testSets, name, 'test set');
      testSets[name] = _string(node, 'directory', 'test set $name');
    }
    final testBundles = <String, FeltTestBundle>{};
    for (final YamlMap node in _list(document, 'test-bundles')) {
      final String name = _string(node, 'name', 'a test bundle');
      _unique(testBundles, name, 'test bundle');
      final String testSet = _string(node, 'test-set', 'test bundle $name');
      if (!testSets.containsKey(testSet)) {
        throw FormatException('test bundle $name names an unknown test set: $testSet');
      }
      final Object? configs = node['compile-configs'];
      final List<String> compileConfigs = switch (configs) {
        final String one => <String>[one],
        final YamlList many => many.cast<String>().toList(),
        _ => throw FormatException('test bundle $name has no compile-configs'),
      };
      testBundles[name] = FeltTestBundle(testSet: testSet, compileConfigs: compileConfigs);
    }
    final runConfigs = <String, String>{};
    for (final YamlMap node in _list(document, 'run-configs')) {
      final String name = _string(node, 'name', 'a run config');
      _unique(runConfigs, name, 'run config');
      runConfigs[name] = _string(node, 'browser', 'run config $name');
    }
    final testSuites = <String, FeltTestSuite>{};
    for (final YamlMap node in _list(document, 'test-suites')) {
      final String name = _string(node, 'name', 'a test suite');
      _unique(testSuites, name, 'test suite');
      final String bundle = _string(node, 'test-bundle', 'test suite $name');
      if (!testBundles.containsKey(bundle)) {
        throw FormatException('test suite $name names an unknown test bundle: $bundle');
      }
      final String runConfig = _string(node, 'run-config', 'test suite $name');
      if (!runConfigs.containsKey(runConfig)) {
        throw FormatException('test suite $name names an unknown run config: $runConfig');
      }
      final Object? deps = node['artifact-deps'];
      // felt_config.dart: `enable-ci`, true unless the suite says otherwise;
      // felt's generate_builder_json.dart leaves a suite that opts out off
      // the CI builders (it stays runnable by name).
      final Object? enableCi = node['enable-ci'];
      if (enableCi != null && enableCi is! bool) {
        throw FormatException('test suite $name has a non-boolean enable-ci: $enableCi');
      }
      testSuites[name] = FeltTestSuite(
        testBundle: bundle,
        runConfig: runConfig,
        artifactDeps: deps is YamlList ? deps.cast<String>().toList() : const <String>[],
        enableCi: enableCi as bool? ?? true,
      );
    }
    for (final MapEntry<String, FeltTestBundle> bundle in testBundles.entries) {
      for (final String config in bundle.value.compileConfigs) {
        if (!compileConfigs.containsKey(config)) {
          throw FormatException(
            'test bundle ${bundle.key} names an unknown compile config: $config',
          );
        }
      }
    }
    return FeltConfig._(
      compileConfigs: compileConfigs,
      testSets: testSets,
      testBundles: testBundles,
      runConfigs: runConfigs,
      testSuites: testSuites,
      testFonts: testFonts,
    );
  }

  /// The compile configurations by name.
  final Map<String, FeltCompileConfig> compileConfigs;

  /// The test sets: name to directory under lib/web_ui/test.
  final Map<String, String> testSets;

  /// The test bundles by name.
  final Map<String, FeltTestBundle> testBundles;

  /// The run configurations: name to browser.
  final Map<String, String> runConfigs;

  /// The test suites by name.
  final Map<String, FeltTestSuite> testSuites;

  /// The test fonts of felt's copy step, in its FontManifest.json's order.
  final List<FeltTestFont> testFonts;

  /// The Starlark file: `FELT_CONFIG`, a dict of the six tables, keys
  /// sorted (buildifier's order for the file's literals).
  String toStarlark() {
    final out = StringBuffer()
      ..writeln('# GENERATED by tools/gn_to_bazel from lib/web_ui/test/felt_config.yaml and')
      ..writeln(
        '# dev/steps/copy_artifacts_step.dart; do not edit. Run `dart bin/gn_to_bazel.dart`',
      )
      ..writeln('# in tools/gn_to_bazel after changing either; `--check` compares.')
      ..writeln()
      ..writeln("\"\"\"felt's configuration (test/felt_config.yaml) as a Starlark table.")
      ..writeln()
      ..writeln('The names and the references among them, which is what the `web_ui_tests`')
      ..writeln('macro (build_defs/web/web_ui_tests.bzl) needs to declare one test per test')
      ..writeln("file and suite; a run configuration's browser flags and variant stay felt's")
      ..writeln('own, read from the YAML by suite name when the test runs. `test_fonts` is')
      ..writeln("the table of felt's copy step (copyTestFonts): the fonts the tests load, in")
      ..writeln("the order of its FontManifest.json, with what the manifest says of a font's")
      ..writeln('file besides its place.')
      ..writeln('"""')
      ..writeln()
      ..writeln('FELT_CONFIG = {')
      ..writeln('    "compile_configs": {');
    for (final String name in compileConfigs.keys.toList()..sort()) {
      final FeltCompileConfig config = compileConfigs[name]!;
      out.writeln(
        '        "$name": {"compiler": "${config.compiler}", "renderer": "${config.renderer}"},',
      );
    }
    out
      ..writeln('    },')
      ..writeln('    "run_configs": {');
    for (final String name in runConfigs.keys.toList()..sort()) {
      out.writeln('        "$name": {"browser": "${runConfigs[name]}"},');
    }
    out
      ..writeln('    },')
      ..writeln('    "test_bundles": {');
    for (final String name in testBundles.keys.toList()..sort()) {
      final FeltTestBundle bundle = testBundles[name]!;
      out
        ..writeln('        "$name": {')
        ..writeln('            "compile_configs": [${_quoted(bundle.compileConfigs)}],')
        ..writeln('            "test_set": "${bundle.testSet}",')
        ..writeln('        },');
    }
    out.writeln('    },');
    if (testFonts.isEmpty) {
      out.writeln('    "test_fonts": [],');
    } else {
      out.writeln('    "test_fonts": [');
      for (final FeltTestFont font in testFonts) {
        // Only a font the manifest says more of carries the key.
        final String pairs = (font.descriptors.keys.toList()..sort())
            .map((String key) => '${_literal(key)}: ${_literal(font.descriptors[key]!)}')
            .join(', ');
        final descriptors = pairs.isEmpty ? '' : '"descriptors": {$pairs}, ';
        out.writeln(
          '        {$descriptors"family": ${_literal(font.family)}, '
          '"file": ${_literal(font.file)}},',
        );
      }
      out.writeln('    ],');
    }
    out.writeln('    "test_sets": {');
    for (final String name in testSets.keys.toList()..sort()) {
      out.writeln('        "$name": "${testSets[name]}",');
    }
    out
      ..writeln('    },')
      ..writeln('    "test_suites": {');
    for (final String name in testSuites.keys.toList()..sort()) {
      final FeltTestSuite suite = testSuites[name]!;
      out
        ..writeln('        "$name": {')
        ..writeln('            "artifact_deps": [${_quoted(suite.artifactDeps)}],');
      if (!suite.enableCi) {
        // Only the suites that opt out carry the key, as in the YAML.
        out.writeln('            "enable_ci": False,');
      }
      out
        ..writeln('            "run_config": "${suite.runConfig}",')
        ..writeln('            "test_bundle": "${suite.testBundle}",')
        ..writeln('        },');
    }
    out
      ..writeln('    },')
      ..writeln('}');
    return out.toString();
  }

  static String _quoted(List<String> values) => values.map((String v) => '"$v"').join(', ');

  /// A Starlark string literal.
  static String _literal(String value) =>
      '"${value.replaceAll(r'\', r'\\').replaceAll('"', r'\"')}"';

  static Iterable<YamlMap> _list(YamlMap document, String key) {
    final Object? value = document[key];
    if (value is! YamlList) {
      throw FormatException('felt_config.yaml has no $key list');
    }
    return value.map((Object? node) {
      if (node is! YamlMap) {
        throw FormatException('an entry of $key is not a mapping: $node');
      }
      return node;
    });
  }

  static String _string(YamlMap node, String key, String what) {
    final Object? value = node[key];
    if (value is! String) {
      throw FormatException('$what has no $key');
    }
    return value;
  }

  static void _unique(Map<String, Object?> seen, String name, String what) {
    if (seen.containsKey(name)) {
      throw FormatException('duplicate $what name: $name');
    }
  }
}

/// A compile configuration: the compiler (dart2js, dart2wasm) and the
/// renderer (canvaskit, skwasm).
final class FeltCompileConfig {
  const FeltCompileConfig({required this.compiler, required this.renderer});

  final String compiler;
  final String renderer;
}

/// A test bundle: a test set compiled under its compile configurations.
final class FeltTestBundle {
  const FeltTestBundle({required this.testSet, required this.compileConfigs});

  final String testSet;
  final List<String> compileConfigs;
}

/// A test suite: a bundle run under a run configuration, with the artifacts
/// it needs (felt's artifact-deps: canvaskit, canvaskit_chromium, skwasm, ...)
/// and whether CI runs it (`enable-ci`, true unless the suite says otherwise).
final class FeltTestSuite {
  const FeltTestSuite({
    required this.testBundle,
    required this.runConfig,
    required this.artifactDeps,
    this.enableCi = true,
  });

  final String testBundle;
  final String runConfig;
  final List<String> artifactDeps;
  final bool enableCi;
}

/// One of felt's test fonts: the family its FontManifest.json gives the
/// font, the font's file in txt/third_party/fonts, and what the manifest
/// says of the file besides its place (a variable font's `weight` range).
final class FeltTestFont {
  const FeltTestFont({
    required this.family,
    required this.file,
    this.descriptors = const <String, String>{},
  });

  final String family;
  final String file;
  final Map<String, String> descriptors;

  /// The test fonts of felt's copy step, from the source of
  /// dev/steps/copy_artifacts_step.dart: `copyTestFonts`' table of families
  /// and files, and the entry it writes into FontManifest.json for each, in
  /// the table's order.
  ///
  /// The method is read as text, so it is read strictly. What the build
  /// repeats of it -- where the fonts come from, where they and the manifest
  /// go, the shape of an entry -- must be there as this knows it. A method
  /// written another way is a [FormatException] that says what was not
  /// found, and web_ui_test_artifacts (build_defs/web/web_ui_tests.bzl) is
  /// looked at before the table is trusted again. Type annotations and
  /// trailing commas may come and go.
  static List<FeltTestFont> parseCopyStep(String source) {
    final String method = _method(source, 'copyTestFonts');
    final RegExpMatch? table = _table.firstMatch(method);
    if (table == null) {
      throw const FormatException('copyTestFonts has no table of families and files (testFonts)');
    }
    for (final (String what, RegExp pattern) in _repeated) {
      if (!pattern.hasMatch(method)) {
        throw FormatException('copyTestFonts no longer $what');
      }
    }
    final RegExpMatch? entry = _entry.firstMatch(method);
    if (entry == null) {
      throw const FormatException(
        'copyTestFonts no longer writes one FontManifest.json entry a font the way the converter '
        'reads it',
      );
    }
    if (_manifest.allMatches(method).length != 3) {
      throw const FormatException(
        'copyTestFonts touches fontManifest elsewhere than where it is made, filled and written',
      );
    }
    final descriptors = <String, Map<String, String>>{};
    for (final RegExpMatch match in _descriptor.allMatches(entry.group(1)!)) {
      descriptors.putIfAbsent(match.group(1)!, () => <String, String>{})[match.group(2)!] = match
          .group(3)!;
    }
    final fonts = <FeltTestFont>[
      for (final RegExpMatch match in _font.allMatches(table.group(1)!))
        FeltTestFont(
          family: match.group(1)!,
          file: match.group(2)!,
          descriptors: descriptors.remove(match.group(1)) ?? const <String, String>{},
        ),
    ];
    if (descriptors.isNotEmpty) {
      throw FormatException(
        'copyTestFonts describes a family its table does not have: ${descriptors.keys.join(', ')}',
      );
    }
    return fonts;
  }

  // The patterns read the method as [_method] returns it: no comments, no
  // white space outside the string literals.

  // const testFonts = <String, String>{'Ahem': 'ahem.ttf', ...};
  static final _table = RegExp(
    r"consttestFonts=(?:<String,String>)?\{((?:'[^'\\$]*':'[^'\\$]*',?)+)\};",
  );
  static final _font = RegExp(r"'([^']*)':'([^']*)'");

  // for (final MapEntry<String, String> fontEntry in testFonts.entries) {
  //   final String family = fontEntry.key;
  //   final String fontFile = fontEntry.value;
  //   fontManifest.add(<String, dynamic>{
  //     'family': family,
  //     'fonts': <dynamic>[
  //       <String, String>{
  //         'asset': 'fonts/$fontFile',
  //         if (family == 'Roboto') 'weight': '100 900',
  //       },
  //     ],
  //   });
  static final _entry = RegExp(
    r'for\(final(?:MapEntry<String,String>)?fontEntryintestFonts\.entries\)\{'
    r'final(?:String)?family=fontEntry\.key;'
    r'final(?:String)?fontFile=fontEntry\.value;'
    r"fontManifest\.add\((?:<String,dynamic>)?\{'family':family,'fonts':(?:<dynamic>)?\["
    r"(?:<String,String>)?\{'asset':'fonts/\$fontFile',?"
    r"((?:if\(family=='[^'\\$]*'\)'[^'\\$]*':'[^'\\$]*',?)*)"
    r'\},?\],?\}\);',
  );
  static final _descriptor = RegExp(r"if\(family=='([^']*)'\)'([^']*)':'([^']*)'");

  // final fontManifest = <dynamic>[]; fontManifest.add(...); ...convert(fontManifest)
  static final _manifest = RegExp('fontManifest(?!File)');

  static final _repeated = <(String, RegExp)>[
    (
      'takes the fonts from txt/third_party/fonts',
      RegExp(
        r'fontsPath=pathlib\.join\(environment\.flutterDirectory\.path,'
        r"'txt','third_party','fonts',?\);",
      ),
    ),
    (
      "copies a font to the artifacts' assets/fonts under its own name",
      RegExp(r"pathlib\.join\(environment\.webTestsArtifactsDir\.path,'assets','fonts',fontFile\)"),
    ),
    (
      "writes the manifest to the artifacts' assets/FontManifest.json, indented by two spaces",
      RegExp(
        r"pathlib\.join\(environment\.webTestsArtifactsDir\.path,'assets','FontManifest\.json'\).*"
        r"JsonEncoder\.withIndent\('  '\)\.convert\(fontManifest\)",
      ),
    ),
  ];

  /// The body of the method [name] of [source], without its comments and
  /// without the white space outside its string literals.
  static String _method(String source, String name) {
    final RegExpMatch? head = RegExp('\\b$name\\(\\)\\s*async\\s*\\{').firstMatch(source);
    if (head == null) {
      throw FormatException('there is no method $name');
    }
    final out = StringBuffer();
    var depth = 1;
    String? quote;
    for (int i = head.end; i < source.length; i++) {
      final String c = source[i];
      if (quote != null) {
        out.write(c);
        if (c == r'\' && i + 1 < source.length) {
          out.write(source[++i]);
        } else if (c == quote) {
          quote = null;
        }
      } else if (c == "'" || c == '"') {
        quote = c;
        out.write(c);
      } else if (source.startsWith('//', i)) {
        final int end = source.indexOf('\n', i);
        i = end < 0 ? source.length : end;
      } else if (c == '}' && --depth == 0) {
        return out.toString();
      } else if (c.trim().isNotEmpty) {
        if (c == '{') {
          depth++;
        }
        out.write(c);
      }
    }
    throw FormatException('the method $name does not end');
  }
}
