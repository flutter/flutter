// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io;

import 'package:collection/collection.dart';
import 'package:engine_build_configs/engine_build_configs.dart';
import 'package:meta/meta.dart';
import 'package:path/path.dart' as p;

import 'environment.dart';
import 'label.dart';
import 'logger.dart';

/// Validates the list of builds.
/// Calls assert.
void debugCheckBuilds(List<Build> builds) {
  final names = <String>{};

  for (final build in builds) {
    assert(!names.contains(build.name), 'More than one build has the name ${build.name}');
    names.add(build.name);
  }
}

String _ciPrefix(Environment env) => 'ci${env.platform.pathSeparator}';
String _osPrefix(Environment env) => '${env.platform.operatingSystem}/';
const String _webTestsPrefix = 'web_tests/';

bool _doNotMangle(Environment env, String name) {
  return name.startsWith(_ciPrefix(env)) || name.startsWith(_webTestsPrefix);
}

/// Transform the name of a build into the name presented and accepted by the
/// CLI
///
/// If a name starts with '$OS/', it is a local development build, and the
/// mangled name has the '$OS/' part stripped off, where $OS is the value of
/// `platform.operatingSystem` in the passed-in `environment`.
///
/// If the name does not start with '$OS/', then it must start with 'ci/',
/// 'ci\', or 'web_tests/' in which case the name is returned unchanged.
///
/// Examples:
///   macos/host_debug -> host_debug
///   ci/ios_release -> ci/ios_release
///   ci\host_profile -> ci\host_profile
///   web_tests/artifacts -> web_tests/artifacts
String mangleConfigName(Environment env, String name) {
  final String osPrefix = _osPrefix(env);
  if (name.startsWith(osPrefix)) {
    return name.substring(osPrefix.length);
  }
  if (_doNotMangle(env, name)) {
    return name;
  }
  throw ArgumentError.value(
    name,
    'name',
    'Expected to start with a valid platform name (i.e. $osPrefix) or "ci/"',
  );
}

/// Transform the mangled (CLI) name of a build into its true name in the build
/// config json file.
///
/// This does the reverse of [mangleConfigName] taking the operating system
/// name from `environment`.
///
/// Examples:
///   host_debug -> macos/host_debug
///   ci/ios_release -> ci/ios_release
///   ci\host_profile -> ci\host_profile
///   web_tests/artifacts -> web_tests/artifacts
String demangleConfigName(Environment env, String name) {
  return _doNotMangle(env, name) ? name : '${_osPrefix(env)}$name';
}

const String _targetPatternHelp =
    'Target patterns are GN labels relative to the engine "src" directory, for example:\n'
    '  //flutter/fml:fml_unittests  (a single target)\n'
    '  //flutter/fml:all            (all targets in //flutter/fml)\n'
    '  //flutter/fml/...            (all targets in //flutter/fml and its subdirectories)';

/// Parses each of [patterns] (command-line arguments) as a [TargetPattern].
///
/// If any pattern is malformed, logs an error that explains the expected
/// format, including a suggested correction when one can be inferred, and
/// returns `null`.
List<TargetPattern>? parseTargetPatterns(Environment environment, Iterable<String> patterns) {
  final result = <TargetPattern>[];
  for (final pattern in patterns) {
    try {
      result.add(TargetPattern.parse(pattern));
    } on FormatException catch (e) {
      final String? suggestion = suggestTargetPattern(environment, pattern);
      environment.logger.error(
        'Invalid target pattern "$pattern": ${e.message}\n'
        '${suggestion != null ? 'Did you mean "$suggestion"?\n' : ''}'
        '\n'
        '$_targetPatternHelp',
      );
      return null;
    }
  }
  return result;
}

/// Suggests a valid target pattern for a malformed [pattern], or `null`.
///
/// Handles the common mistake of passing a file system path instead of a GN
/// label, i.e. a path relative to the engine's `src` or `src/flutter`
/// directory (`flutter/fml`, `fml:fml_unittests`), or an absolute path within
/// the engine's `src` directory.
String? suggestTargetPattern(Environment environment, String pattern) {
  if (pattern.startsWith('//')) {
    return null;
  }

  final (package: String dir, :String target, :bool recursive) = splitPathPattern(pattern);
  final String srcPath = environment.engine.srcDir.path;
  final String package;
  if (p.isAbsolute(dir)) {
    final String normalized = p.normalize(dir);
    if (!p.isWithin(srcPath, normalized) || !io.Directory(normalized).existsSync()) {
      return null;
    }
    package = p.relative(normalized, from: srcPath);
  } else {
    final String? found = <String>[p.normalize(dir), p.normalize(p.join('flutter', dir))]
        .where((String c) => c != '.' && !c.startsWith('..'))
        .firstWhereOrNull((String c) => io.Directory(p.join(srcPath, c)).existsSync());
    if (found == null) {
      return null;
    }
    package = found;
  }

  final suggestion = '//${p.split(package).join('/')}${recursive ? '/...' : ''}$target';
  try {
    TargetPattern.parse(suggestion);
  } on FormatException {
    return null;
  }
  return suggestion;
}

/// Splits [pattern], a target pattern written as a file system path, into its
/// directory, its `:target` suffix (or `''`), and whether it ends in `...`.
///
/// A Windows drive prefix (e.g. `C:\`) is not mistaken for the `:` that
/// separates the target name, and both `/...` and `\...` are recognized.
@visibleForTesting
({String package, String target, bool recursive}) splitPathPattern(
  String pattern, {
  p.Context? context,
}) {
  context ??= p.context;
  final int colon = pattern.indexOf(':', context.rootPrefix(pattern).length);
  String package = colon == -1 ? pattern : pattern.substring(0, colon);
  final String target = colon == -1 ? '' : pattern.substring(colon);
  final bool recursive = package == '...' || package.endsWith('/...') || package.endsWith(r'\...');
  if (recursive) {
    package = package.substring(0, package.length - 3);
  }
  return (package: package, target: target, recursive: recursive);
}

/// Build the build target in the environment.
Future<int> runBuild(
  Environment environment,
  Build build, {
  required bool enableRbe,
  List<String> extraGnArgs = const <String>[],
  List<Label> targets = const <Label>[],
  int concurrency = 0,
  RbeConfig rbeConfig = const RbeConfig(),
}) async {
  final gnArgs = <String>[if (!enableRbe) '--no-rbe', ...extraGnArgs];

  // TODO(loic-sharma): Fetch dependencies if needed.
  final buildRunner = BuildRunner(
    platform: environment.platform,
    processRunner: environment.processRunner,
    abi: environment.abi,
    engineSrcDir: environment.engine.srcDir,
    build: build,
    rbeConfig: rbeConfig,
    concurrency: concurrency,
    extraGnArgs: gnArgs,
    runTests: false,
    extraNinjaArgs: <String>[
      ...targets.map((Label label) => label.toNinjaLabel()),
      // If the environment is verbose, pass the verbose flag to ninja.
      if (environment.verbose) '--verbose',
    ],
  );

  Spinner? spinner;
  void handler(RunnerEvent event) {
    switch (event) {
      case RunnerStart():
        environment.logger.info('$event: ${event.command.join(' ')}');
        environment.logger.status('$event     ', newline: false);
        spinner = environment.logger.startSpinner();
      case RunnerProgress(done: true):
        spinner?.finish();
        spinner = null;
        environment.logger.clearLine();
        environment.logger.status(event);
      case RunnerProgress(done: false):
        {
          spinner?.finish();
          spinner = null;
          final percent = '${event.percent.toStringAsFixed(1)}%';
          final fraction = '(${event.completed}/${event.total})';
          final prefix = '[${event.name}] $percent $fraction ';
          final String what = event.what;
          environment.logger.clearLine();
          environment.logger.status('$prefix$what', newline: false, fit: true);
        }
      default:
        spinner?.finish();
        spinner = null;
        environment.logger.status(event);
    }
  }

  final bool buildResult = await buildRunner.run(handler);
  return buildResult ? 0 : 1;
}

/// Run a [build]'s GN step if the output directory is missing.
Future<bool> ensureBuildDir(
  Environment environment,
  Build build, {
  List<String> extraGnArgs = const <String>[],
  required bool enableRbe,
}) async {
  // TODO(matanlurey): https://github.com/flutter/flutter/issues/148442.
  final buildDir = io.Directory(p.join(environment.engine.outDir.path, build.ninja.config));
  if (buildDir.existsSync()) {
    return true;
  }

  final bool built = await _runGn(
    environment,
    build,
    extraGnArgs: extraGnArgs,
    enableRbe: enableRbe,
  );
  if (built && !buildDir.existsSync()) {
    environment.logger.error(
      'The specified build did not produce the expected output directory: '
      '${buildDir.path}',
    );
    return false;
  }
  return built;
}

Future<bool> _runGn(
  Environment environment,
  Build build, {
  List<String> extraGnArgs = const <String>[],
  required bool enableRbe,
}) async {
  final gnArgs = <String>[if (!enableRbe) '--no-rbe', ...extraGnArgs];

  final buildRunner = BuildRunner(
    platform: environment.platform,
    processRunner: environment.processRunner,
    abi: environment.abi,
    engineSrcDir: environment.engine.srcDir,
    build: build,
    extraGnArgs: gnArgs,
    runNinja: false,
    runGenerators: false,
    runTests: false,
  );

  return buildRunner.run((RunnerEvent event) {
    switch (event) {
      case RunnerResult(ok: false):
        environment.logger.error(event);
      default:
    }
  });
}
