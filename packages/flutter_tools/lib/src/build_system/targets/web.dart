// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../artifacts.dart';
import '../../base/common.dart';
import '../../base/error_handling_io.dart';
import '../../base/file_system.dart';
import '../../base/logger.dart';
import '../../base/process.dart';
import '../../base/template.dart';
import '../../build_info.dart';
import '../../convert.dart';
import '../../dart/language_version.dart';
import '../../dart/package_map.dart';
import '../../flutter_plugins.dart';
import '../../isolated/mustache_template.dart';
import '../../isolated/native_assets/dart_hook_result.dart';
import '../../project.dart';
import '../../web/bootstrap.dart';
import '../../web/compile.dart';
import '../../web/content_hash.dart';
import '../../web/file_generators/flutter_service_worker_js.dart';
import '../../web/file_generators/main_dart.dart' as main_dart;
import '../../web/web_constants.dart';
import '../../web/web_resources.dart';
import '../../web_template.dart';
import '../build_system.dart';
import '../depfile.dart';
import '../exceptions.dart';
import 'assets.dart';
import 'common.dart';
import 'localizations.dart';
import 'native_assets.dart';

const String _kBundledFallbackRobotoFamily = 'Roboto';
const String _kBundledFallbackRobotoFilename = 'Roboto-VariableFont_wdth,wght.ttf';
const String _kBundledFallbackRobotoAsset = 'fonts/fallback/$_kBundledFallbackRobotoFilename';
const String _kFontManifestJsonFile = 'FontManifest.json';
const String _kLegacyWebDeprecationWarning =
    'dart:html, dart:js, and legacy JS interop libraries are deprecated and planned for removal '
    'from the Dart SDK in a future release. Migrate your project to '
    'package:web and dart:js_interop.';

/// Generates an entry point for a web target.
// Keep this in sync with isolated/web_flutter_device.dart
class WebEntrypointTarget extends Target {
  const WebEntrypointTarget({this.templateRenderer = const MustacheTemplateRenderer()});

  final TemplateRenderer templateRenderer;

  @override
  String get name => 'web_entrypoint';

  @override
  List<Target> get dependencies => const <Target>[];

  @override
  List<Source> get inputs => const <Source>[
    Source.pattern('{FLUTTER_ROOT}/packages/flutter_tools/lib/src/build_system/targets/web.dart'),
    Source.pattern('{WORKSPACE_DIR}/.dart_tool/package_config.json'),
    Source.pattern('{PROJECT_DIR}/pubspec.yaml'),
    Source.pattern('{PROJECT_DIR}/.flutter-plugins-dependencies', optional: true),
  ];

  @override
  List<Source> get outputs => const <Source>[
    Source.pattern('{BUILD_DIR}/main.dart'),
    Source.pattern('{BUILD_DIR}/web_plugin_registrant.dart'),
  ];

  @override
  Future<void> build(Environment environment) async {
    final String? targetFile = environment.defines[kTargetFile];
    final Uri importUri = environment.fileSystem.file(targetFile).absolute.uri;
    final File packageConfigFile = findPackageConfigFileOrDefault(environment.projectDir);

    final PackageConfig packageConfig = await loadPackageConfigWithLogging(
      packageConfigFile,
      logger: environment.logger,
    );
    final FlutterProject flutterProject = FlutterProject.current(
      environment.fileSystem,
      logger: environment.logger,
    );
    final LanguageVersion languageVersion = determineLanguageVersion(
      environment.fileSystem.file(targetFile),
      packageConfig[flutterProject.manifest.appName],
      environment.flutterRootDir.path,
    );

    // Use the PackageConfig to find the correct package-scheme import path
    // for the user application. If the application has a mix of package-scheme
    // and relative imports for a library, then importing the entrypoint as a
    // file-scheme will cause said library to be recognized as two distinct
    // libraries. This can cause surprising behavior as types from that library
    // will be considered distinct from each other.
    //
    // By construction, this will only be null if the package_config.json file
    // does not have an entry for the user's application or if the main file is
    // outside of the lib/ directory.
    final String importedEntrypoint =
        packageConfig.toPackageUriForWorkspace(importUri)?.toString() ?? importUri.toString();

    await injectBuildTimePluginFilesForWebPlatform(
      flutterProject,
      destination: environment.buildDir,
      logger: environment.logger,
      templateRenderer: templateRenderer,
    );
    // The below works because `injectBuildTimePluginFiles` is configured to write
    // the web_plugin_registrant.dart file alongside the generated main.dart
    const generatedImport = 'web_plugin_registrant.dart';

    final String contents = main_dart.generateMainDartFile(
      importedEntrypoint,
      languageVersion: languageVersion,
      pluginRegistrantEntrypoint: generatedImport,
    );

    environment.buildDir.childFile('main.dart').writeAsStringSync(contents);
  }
}

@visibleForTesting
String hashAndRenameWebOutput({required File file, File? sourceMapFile}) =>
    _hashAndRenameWebOutput(file: file, sourceMapFile: sourceMapFile);

String _hashAndRenameWebOutput({required File file, File? sourceMapFile}) {
  if (!file.existsSync()) {
    return file.basename;
  }

  // Hash and rename the source map first so its hashed filename can be
  // written into the JS/MJS `sourceMappingURL` comment before hashing the
  // code file itself. This ensures the code file's final on-disk bytes match
  // the content hash in its filename. A `.wasm` binary embeds its map name in
  // a binary custom section that cannot be rewritten here, so its map keeps
  // the unhashed name.
  final isWasm = file.fileSystem.path.extension(file.path) == '.wasm';
  if (sourceMapFile != null && sourceMapFile.existsSync() && !isWasm) {
    final String oldMapBasename = sourceMapFile.basename;
    final String mapHash = computeShortContentHash(sourceMapFile.readAsBytesSync());
    final String newMapBasename = computeHashedBasename(oldMapBasename, mapHash, file.fileSystem);
    sourceMapFile.renameSync(sourceMapFile.parent.childFile(newMapBasename).path);

    final String content = file.readAsStringSync();
    final mapDirectiveRegex = RegExp(
      r'//[#@]\s*sourceMappingURL=' + RegExp.escape(oldMapBasename) + r'(?=\s*$)',
      multiLine: true,
    );
    if (mapDirectiveRegex.hasMatch(content)) {
      file.writeAsStringSync(
        content.replaceFirst(mapDirectiveRegex, '//# sourceMappingURL=$newMapBasename'),
      );
    }
  }

  final String contentHash = computeShortContentHash(file.readAsBytesSync());
  final String newBasename = computeHashedBasename(file.basename, contentHash, file.fileSystem);
  file.renameSync(file.parent.childFile(newBasename).path);
  return newBasename;
}

final RegExp _lowerHexRegex = RegExp(r'^[a-f0-9]+$');
final RegExp _jsPartPrefixRegex = RegExp(r'^js_[0-9]');
final RegExp _wasmModulePrefixRegex = RegExp(r'^dart_module[0-9]');

enum _WebCompiler { js, wasm }

/// Classifies compiled web entrypoint, source-map, dump-info, and deferred
/// module filenames produced by `dart2js` and `dart2wasm`.
@visibleForTesting
enum WebCompiledArtifact {
  mainJs(_WebCompiler.js),
  mainJsMap(_WebCompiler.js),
  jsDumpInfo(_WebCompiler.js),
  jsPart(_WebCompiler.js),
  jsPartMap(_WebCompiler.js),
  mainWasm(_WebCompiler.wasm),
  mainWasmMap(_WebCompiler.wasm),
  mainMjs(_WebCompiler.wasm),
  wasmModule(_WebCompiler.wasm),
  wasmModuleMap(_WebCompiler.wasm);

  const WebCompiledArtifact(this._compiler);

  final _WebCompiler _compiler;

  bool get isJsArtifact => _compiler == _WebCompiler.js;

  bool get isWasmArtifact => _compiler == _WebCompiler.wasm;

  /// Parses [basename] into a [WebCompiledArtifact], or returns `null` if
  /// [basename] is not a compiled web entrypoint or module artifact.
  static WebCompiledArtifact? tryParse(String basename) {
    if (!basename.startsWith('main.')) {
      return null;
    }
    return switch (basename.split('.')) {
      ['main', 'dart', 'js'] => mainJs,
      ['main', 'dart', final String h, 'js'] when _lowerHexRegex.hasMatch(h) => mainJs,
      ['main', 'dart', 'js', 'map'] => mainJsMap,
      ['main', 'dart', final String h, 'js', 'map'] when _lowerHexRegex.hasMatch(h) => mainJsMap,
      ['main', 'dart', 'js', 'info', 'json'] => jsDumpInfo,
      ['main', 'dart', final String p, ..., 'part', 'js'] when _jsPartPrefixRegex.hasMatch(p) =>
        jsPart,
      ['main', 'dart', final String p, ..., 'part', 'js', 'map']
          when _jsPartPrefixRegex.hasMatch(p) =>
        jsPartMap,
      ['main', 'dart', 'wasm'] => mainWasm,
      ['main', 'dart', final String h, 'wasm'] when _lowerHexRegex.hasMatch(h) => mainWasm,
      ['main', 'dart', 'wasm', 'map'] => mainWasmMap,
      ['main', 'dart', 'mjs'] => mainMjs,
      ['main', 'dart', final String h, 'mjs'] when _lowerHexRegex.hasMatch(h) => mainMjs,
      ['main', final String m, ..., 'wasm'] when _wasmModulePrefixRegex.hasMatch(m) => wasmModule,
      ['main', final String m, ..., 'wasm', 'map'] when _wasmModulePrefixRegex.hasMatch(m) =>
        wasmModuleMap,
      _ => null,
    };
  }
}

abstract class Dart2WebTarget extends Target {
  const Dart2WebTarget({required this.engineRevision});

  final String engineRevision;

  WebCompilerConfig get compilerConfig;

  Map<String, Object?> get buildConfig;
  Map<String, Object?> getBuildConfig(Environment environment) => buildConfig;
  Iterable<File> buildFiles(Environment environment);
  Iterable<String> get buildPatternStems;

  List<String> computeDartDefines(Environment environment) {
    final List<String> dartDefines = compilerConfig.renderer.updateDartDefines(
      decodeDartDefines(environment.defines, kDartDefines),
    );
    if (environment.defines[kUseLocalCanvasKitFlag] != 'true') {
      final bool canvasKitUrlAlreadySet = dartDefines.any(
        (String define) => define.startsWith('FLUTTER_WEB_CANVASKIT_URL='),
      );
      if (!canvasKitUrlAlreadySet) {
        dartDefines.add(
          'FLUTTER_WEB_CANVASKIT_URL=https://www.gstatic.com/flutter-canvaskit/$engineRevision/',
        );
      }
    }
    return dartDefines;
  }

  @override
  List<Target> get dependencies => const <Target>[
    WebEntrypointTarget(),
    GenerateLocalizationsTarget(),
  ];

  @override
  List<Source> get inputs => <Source>[
    const Source.hostArtifact(HostArtifact.flutterWebSdk),
    const Source.artifact(Artifact.engineDartBinary),
    const Source.pattern('{BUILD_DIR}/main.dart'),
    const Source.pattern('{WORKSPACE_DIR}/.dart_tool/package_config.json'),
  ];

  @protected
  String? get recordedUsesFileName => null;

  @override
  List<Source> get outputs => <Source>[
    for (final String stem in buildPatternStems) Source.pattern('{BUILD_DIR}/$stem'),
    Source.fromEnvironment(
      (Environment environment) => <Source>[
        if (environment.featureFlags.isRecordUseEnabled)
          if (recordedUsesFileName case final String fileName)
            Source.pattern('{BUILD_DIR}/$fileName'),
      ],
    ),
  ];

  @override
  String get buildKey => compilerConfig.buildKey;

  String _resolveHashedBasename(Directory dir, WebCompiledArtifact artifact, String defaultName) {
    if (!dir.existsSync()) {
      return defaultName;
    }
    final List<File> candidates = dir
        .listSync()
        .whereType<File>()
        .where((File f) => WebCompiledArtifact.tryParse(f.basename) == artifact)
        .toList();
    if (candidates.isEmpty) {
      return defaultName;
    }
    final List<File> hashedCandidates = candidates
        .where((File f) => f.basename != defaultName)
        .toList();
    final targetCandidates = hashedCandidates.isNotEmpty ? hashedCandidates : candidates;
    if (targetCandidates.length == 1) {
      return targetCandidates.first.basename;
    }
    targetCandidates.sort((File a, File b) => b.lastModifiedSync().compareTo(a.lastModifiedSync()));
    return targetCandidates.first.basename;
  }

  void _cleanStaleBuildOutputs(Directory dir, bool Function(WebCompiledArtifact) shouldDelete) {
    if (!dir.existsSync()) {
      return;
    }
    for (final File file in dir.listSync().whereType<File>()) {
      if (WebCompiledArtifact.tryParse(file.basename) case final WebCompiledArtifact artifact
          when shouldDelete(artifact)) {
        file.deleteSync();
      }
    }
  }

  void _checkNoDeferredParts(Directory dir, WebCompiledArtifact deferredArtifact) {
    final bool hasDeferredParts = dir.listSync().whereType<File>().any(
      (File file) => WebCompiledArtifact.tryParse(file.basename) == deferredArtifact,
    );
    if (hasDeferredParts) {
      throwToolExit(
        '"--web-content-hash" does not yet support deferred imports: '
        'deferred part files keep unhashed names and can be served stale '
        'from the browser cache alongside a new entrypoint. Remove the '
        'deferred imports or build without "--web-content-hash".',
      );
    }
  }
}

/// Compiles a web entry point with dart2js.
class Dart2JSTarget extends Dart2WebTarget {
  Dart2JSTarget(this.compilerConfig, {required super.engineRevision});

  @override
  final JsCompilerConfig compilerConfig;

  @override
  String get name => 'dart2js';

  @override
  List<String> get depfiles => const <String>['dart2js.d'];

  @override
  Future<void> build(Environment environment) async {
    final String? buildModeEnvironment = environment.defines[kBuildMode];
    if (buildModeEnvironment == null) {
      throw MissingDefineException(kBuildMode, name);
    }
    final buildMode = BuildMode.fromCliName(buildModeEnvironment);

    // Delete previously compiled JS entrypoints, source maps, dump-info, and
    // deferred part files so stale outputs from prior builds do not remain in
    // buildDir or match wildcard output patterns.
    _cleanStaleBuildOutputs(environment.buildDir, (WebCompiledArtifact a) => a.isJsArtifact);
    final Artifacts artifacts = environment.artifacts;
    final String platformBinariesPath = artifacts
        .getHostArtifact(HostArtifact.webPlatformKernelFolder)
        .path;
    final sharedCommandOptions = <String>[
      artifacts.getArtifactPath(Artifact.engineDartBinary, platform: TargetPlatform.web_javascript),
      'compile',
      'js',
      '--platform-binaries=$platformBinariesPath',
      '--invoker=flutter_tool',
      ...decodeCommaSeparated(environment.defines, kExtraFrontEndOptions),
      if (buildMode == BuildMode.profile)
        '-Ddart.vm.profile=true'
      else if (buildMode == BuildMode.release)
        '-Ddart.vm.product=true',
      for (final String dartDefine in computeDartDefines(environment)) '-D$dartDefine',
      if (environment.featureFlags.isRecordUseEnabled) '--write-resources',
    ];

    // NOTE: most args should be populated in [toSharedCommandOptions].
    final cfeCompilationArgs = <String>[
      ...sharedCommandOptions,
      ...compilerConfig.toSharedCommandOptions(buildMode),
      '-o',
      environment.buildDir.childFile('app.dill').path,
      '--packages=${findPackageConfigFileOrDefault(environment.projectDir).path}',
      '--cfe-only',
      environment.buildDir.childFile('main.dart').path, // dartfile
    ];

    final processUtils = ProcessUtils(
      logger: environment.logger,
      processManager: environment.processManager,
    );

    // Run the dart2js compilation in two stages, so that icon tree shaking can
    // parse the kernel file for web builds.
    await _runDart2js(processUtils, environment.logger, cfeCompilationArgs);

    final File outputJSFile = environment.buildDir.childFile('main.dart.js');

    await _runDart2js(processUtils, environment.logger, <String>[
      ...sharedCommandOptions,
      ...compilerConfig.toCommandOptions(buildMode),
      '-o',
      outputJSFile.path,
      environment.buildDir.childFile('app.dill').path, // dartfile
    ]);

    final File resourcesFile = environment.buildDir.childFile('main.dart.js.resources.json');
    final File recordedUsesFile = environment.buildDir.childFile(LinkHooks.recordedUsesJsFileName);
    if (resourcesFile.existsSync()) {
      resourcesFile.renameSync(recordedUsesFile.path);
    } else if (environment.featureFlags.isRecordUseEnabled) {
      recordedUsesFile.writeAsStringSync(KernelSnapshot.recordedUsesEmptyContent);
    }
    final File dart2jsDeps = environment.buildDir.childFile('app.dill.deps');
    if (!dart2jsDeps.existsSync()) {
      environment.logger.printWarning(
        'Warning: dart2js did not produce expected deps list at '
        '${dart2jsDeps.path}',
      );
      return;
    }
    var finalOutputFile = outputJSFile;
    if (compilerConfig.webContentHash) {
      _checkNoDeferredParts(environment.buildDir, WebCompiledArtifact.jsPart);
      final String newBasename = _hashAndRenameWebOutput(
        file: outputJSFile,
        sourceMapFile: compilerConfig.sourceMaps
            ? environment.buildDir.childFile('main.dart.js.map')
            : null,
      );
      finalOutputFile = environment.buildDir.childFile(newBasename);
    }
    final DepfileService depFileService = environment.depFileService;
    final Depfile depFile = depFileService.parseDart2js(
      environment.buildDir.childFile('app.dill.deps'),
      finalOutputFile,
    );
    depFileService.writeToFile(depFile, environment.buildDir.childFile('dart2js.d'));
  }

  /// Runs one phase of the dart2js compilation with [args].
  ///
  /// dart2js reports its diagnostics, such as compile errors and the import
  /// paths that reach deprecated JS interop libraries, on stdout. If the
  /// compilation fails, that output is shown to the user before failing the
  /// target.
  static Future<void> _runDart2js(
    ProcessUtils processUtils,
    Logger logger,
    List<String> args,
  ) async {
    final RunResult result = await processUtils.run(args, encoding: utf8);
    if (result.exitCode == 0) {
      return;
    }
    _printCompilerOutput(logger, result);
    throwToolExit('Failed to compile application for the Web.');
  }

  /// Prints the stdout and stderr of [result] as errors.
  ///
  /// dart2js writes its diagnostics to stdout, but they are surfaced on the
  /// tool's stderr, consistent with frontend server (DDC) diagnostics.
  static void _printCompilerOutput(Logger logger, RunResult result) {
    for (final output in <String>[result.stdout, result.stderr]) {
      final String trimmed = output.trimRight();
      if (trimmed.isNotEmpty) {
        logger.printError(trimmed);
      }
    }
  }

  @override
  Map<String, Object?> get buildConfig => <String, Object?>{
    'compileTarget': 'dart2js',
    'renderer': compilerConfig.renderer.name,
    'mainJsPath': 'main.dart.js',
  };

  @override
  Map<String, Object?> getBuildConfig(Environment environment) {
    final String mainJsPath = compilerConfig.webContentHash
        ? _resolveHashedBasename(environment.buildDir, WebCompiledArtifact.mainJs, 'main.dart.js')
        : 'main.dart.js';
    return <String, Object?>{
      'compileTarget': 'dart2js',
      'renderer': compilerConfig.renderer.name,
      'mainJsPath': mainJsPath,
    };
  }

  @override
  Iterable<File> buildFiles(Environment environment) {
    final String mainJsName =
        (getBuildConfig(environment)['mainJsPath'] as String?) ?? 'main.dart.js';
    final String? mainJsMapName = !compilerConfig.sourceMaps
        ? null
        : compilerConfig.webContentHash
        ? _resolveHashedBasename(
            environment.buildDir,
            WebCompiledArtifact.mainJsMap,
            'main.dart.js.map',
          )
        : '$mainJsName.map';
    return environment.buildDir.listSync(recursive: true).whereType<File>().where((File file) {
      if (file.basename == mainJsName ||
          (mainJsMapName != null && file.basename == mainJsMapName)) {
        return true;
      }
      return switch (WebCompiledArtifact.tryParse(file.basename)) {
        WebCompiledArtifact.jsPart => true,
        WebCompiledArtifact.jsPartMap => compilerConfig.sourceMaps,
        WebCompiledArtifact.jsDumpInfo => compilerConfig.dumpInfo,
        _ => false,
      };
    });
  }

  @override
  String get recordedUsesFileName => LinkHooks.recordedUsesJsFileName;

  @override
  ResolvedFiles resolveOutputs(Environment environment) {
    final ResolvedFiles resolved = super.resolveOutputs(environment);
    // `{BUILD_DIR}/main.dart.*.js` matches `Dart2WasmTarget`'s `main.dart.support.js`;
    // exclude it so `dart2js` never claims or deletes wasm support output.
    Dart2WasmTarget.removeBuildSupportJs(resolved.sources, environment);
    return resolved;
  }

  @override
  Iterable<String> get buildPatternStems => <String>[
    if (compilerConfig.webContentHash) 'main.dart.*.js' else 'main.dart.js',
    'main.dart.js_*.part.js',
    if (compilerConfig.sourceMaps) ...<String>[
      if (compilerConfig.webContentHash) 'main.dart.*.js.map' else 'main.dart.js.map',
      'main.dart.js_*.part.js.map',
    ],
    if (compilerConfig.dumpInfo) 'main.dart.js.info.json',
  ];
}

/// The classification of a wasm dry-run compile, derived from the compiler's
/// exit code and output in [Dart2WasmTarget._classifyDryRunResult].
///
/// dart2wasm exits with code 254 when dry-run analysis completes with issues;
/// any other non-zero exit code is unexpected.
enum _DryRunOutcome {
  /// The compiler exited with an unexpected exit code (anything other than 0
  /// or 254), e.g. an internal compiler error.
  crash,

  /// The compiler exited with code 0: the app is wasm-compatible.
  success,

  /// The compiler exited with code 254 and wrote to stderr: compilation
  /// failed for reasons other than dry-run findings (e.g. invalid Dart code
  /// that does not compile for any web target).
  failure,

  /// The compiler exited with code 254 and wrote only to stdout: the
  /// expected dry-run report of wasm-incompatible API usages, one finding
  /// per line, e.g.:
  ///
  ///     package:bar/some/path.dart 120:5 - dart:js unsupported (1)
  findings,

  /// The compiler exited with code 254 but produced no output at all.
  unknown,
}

/// Compiles a web entry point with dart2wasm.
class Dart2WasmTarget extends Dart2WebTarget {
  Dart2WasmTarget(this.compilerConfig, this._analytics, {required super.engineRevision});

  static const String supportJsFileName = 'main.dart.support.js';

  static void removeBuildSupportJs(List<File> files, Environment environment) {
    final String supportJsPath = environment.fileSystem.path.join(
      environment.buildDir.resolveSymbolicLinksSync(),
      supportJsFileName,
    );
    files.removeWhere((File file) => environment.fileSystem.path.equals(file.path, supportJsPath));
  }

  @override
  final WasmCompilerConfig compilerConfig;

  final Analytics _analytics;

  /// List the preconfigured build options for a given build mode.
  List<String> buildModeOptions(BuildMode mode, List<String> dartDefines) => switch (mode) {
    BuildMode.debug => <String>[
      // These checks allow the CLI to override the value of this define for unit
      // testing the framework.
      if (!dartDefines.any((String define) => define.startsWith('dart.vm.profile')))
        '-Ddart.vm.profile=false',
      if (!dartDefines.any((String define) => define.startsWith('dart.vm.product')))
        '-Ddart.vm.product=false',
    ],
    BuildMode.profile => <String>[
      // These checks allow the CLI to override the value of this define for
      // benchmarks with most timeline traces disabled.
      if (!dartDefines.any((String define) => define.startsWith('dart.vm.profile')))
        '-Ddart.vm.profile=true',
      if (!dartDefines.any((String define) => define.startsWith('dart.vm.product')))
        '-Ddart.vm.product=false',
      '--extra-compiler-option=--delete-tostring-package-uri=dart:ui',
      '--extra-compiler-option=--delete-tostring-package-uri=package:flutter',
    ],
    BuildMode.release => <String>[
      '-Ddart.vm.profile=false',
      '-Ddart.vm.product=true',
      '--extra-compiler-option=--delete-tostring-package-uri=dart:ui',
      '--extra-compiler-option=--delete-tostring-package-uri=package:flutter',
    ],
    _ => throw Exception('Unknown BuildMode: $mode'),
  };

  @override
  Future<void> build(Environment environment) async {
    final String? buildModeEnvironment = environment.defines[kBuildMode];
    if (buildModeEnvironment == null) {
      throw MissingDefineException(kBuildMode, name);
    }
    final buildMode = BuildMode.fromCliName(buildModeEnvironment);

    _cleanStaleBuildOutputs(environment.buildDir, (WebCompiledArtifact a) => a.isWasmArtifact);
    final Artifacts artifacts = environment.artifacts;
    final File outputWasmFile = environment.buildDir.childFile('main.dart.wasm');
    final File depFile = environment.buildDir.childFile('dart2wasm.d');
    if (compilerConfig.dryRun && depFile.existsSync()) {
      depFile.deleteSync();
    }
    final String platformBinariesPath = artifacts
        .getHostArtifact(HostArtifact.webPlatformKernelFolder)
        .path;
    final String platformFilePath = environment.fileSystem.path.join(
      platformBinariesPath,
      'dart2wasm_platform.dill',
    );
    final List<String> dartDefines = computeDartDefines(environment);

    final compilationArgs = <String>[
      artifacts.getArtifactPath(Artifact.engineDartBinary, platform: TargetPlatform.web_javascript),
      'compile',
      'wasm',
      '--packages=${findPackageConfigFileOrDefault(environment.projectDir).path}',
      '--extra-compiler-option=--platform=$platformFilePath',
      ...buildModeOptions(buildMode, dartDefines),
      if (compilerConfig.renderer == WebRendererMode.skwasm) ...<String>[
        '--extra-compiler-option=--import-shared-memory',
        '--extra-compiler-option=--shared-memory-max-pages=32768',
      ],
      ...decodeCommaSeparated(environment.defines, kExtraFrontEndOptions),
      for (final String dartDefine in dartDefines) '-D$dartDefine',
      '--extra-compiler-option=--depfile=${depFile.path}',
      if (environment.featureFlags.isRecordUseEnabled)
        '--recorded-uses=${environment.buildDir.childFile(LinkHooks.recordedUsesWasmFileName).path}',
      ...compilerConfig.toCommandOptions(buildMode),
      '-o',
      outputWasmFile.path,
      environment.buildDir.childFile('main.dart').path, // dartfile
    ];

    final processUtils = ProcessUtils(
      logger: environment.logger,
      processManager: environment.processManager,
    );

    final RunResult runResult = await processUtils.run(compilationArgs);
    if (compilerConfig.dryRun) {
      await _handleDryRunResult(environment, runResult);
    } else if (runResult.exitCode != 0) {
      environment.logger.printStatus(runResult.stdout);
      environment.logger.printError(runResult.stderr);
      _checkForLegacyWebImports(environment, runResult.stdout, runResult.stderr);
      throwToolExit('Failed to compile application for the Web.');
    } else if (compilerConfig.webContentHash) {
      _checkNoDeferredParts(environment.buildDir, WebCompiledArtifact.wasmModule);
      final String newWasmBasename = _hashAndRenameWebOutput(file: outputWasmFile);
      final String newMjsBasename = _hashAndRenameWebOutput(
        file: environment.buildDir.childFile('main.dart.mjs'),
      );
      _rewriteDepfileOutputs(environment, depFile, <String, String>{
        'main.dart.wasm': newWasmBasename,
        'main.dart.mjs': newMjsBasename,
      });
    }
    final File recordedUsesFile = environment.buildDir.childFile(
      LinkHooks.recordedUsesWasmFileName,
    );
    if (environment.featureFlags.isRecordUseEnabled &&
        !compilerConfig.dryRun &&
        !recordedUsesFile.existsSync()) {
      recordedUsesFile.writeAsStringSync(KernelSnapshot.recordedUsesEmptyContent);
    }
  }

  void _rewriteDepfileOutputs(Environment env, File depFile, Map<String, String> renamedBasenames) {
    if (!depFile.existsSync()) {
      return;
    }
    final Depfile parsed = env.depFileService.parse(depFile);
    final List<File> newOutputs = parsed.outputs.map((File f) {
      final String? renamed = renamedBasenames[f.basename];
      return renamed != null ? f.parent.childFile(renamed) : f;
    }).toList();
    final updatedDepfile = Depfile(parsed.inputs, newOutputs);
    env.depFileService.writeToFile(updatedDepfile, depFile);
  }

  @override
  String get name => 'dart2wasm';

  @override
  List<String> get depfiles => const <String>['dart2wasm.d'];

  @override
  Map<String, Object?> get buildConfig => compilerConfig.dryRun
      ? const <String, Object?>{}
      : <String, Object?>{
          'compileTarget': 'dart2wasm',
          'renderer': compilerConfig.renderer.name,
          'mainWasmPath': 'main.dart.wasm',
          'jsSupportRuntimePath': 'main.dart.mjs',
        };

  @override
  Map<String, Object?> getBuildConfig(Environment environment) {
    if (compilerConfig.dryRun) {
      return const <String, Object?>{};
    }
    final String mainWasmPath = compilerConfig.webContentHash
        ? _resolveHashedBasename(
            environment.buildDir,
            WebCompiledArtifact.mainWasm,
            'main.dart.wasm',
          )
        : 'main.dart.wasm';
    final String jsSupportRuntimePath = compilerConfig.webContentHash
        ? _resolveHashedBasename(environment.buildDir, WebCompiledArtifact.mainMjs, 'main.dart.mjs')
        : 'main.dart.mjs';
    return <String, Object?>{
      'compileTarget': 'dart2wasm',
      'renderer': compilerConfig.renderer.name,
      'mainWasmPath': mainWasmPath,
      'jsSupportRuntimePath': jsSupportRuntimePath,
    };
  }

  @override
  Iterable<File> buildFiles(Environment environment) {
    if (compilerConfig.dryRun) {
      return const <File>[];
    }
    final Map<String, Object?> config = getBuildConfig(environment);
    final String mainWasmName = (config['mainWasmPath'] as String?) ?? 'main.dart.wasm';
    final String jsSupportName = (config['jsSupportRuntimePath'] as String?) ?? 'main.dart.mjs';

    return environment.buildDir.listSync(recursive: true).whereType<File>().where((File file) {
      if (file.basename == mainWasmName || file.basename == jsSupportName) {
        return true;
      }
      if (compilerConfig.sourceMaps && file.basename == 'main.dart.wasm.map') {
        return true;
      }
      return switch (WebCompiledArtifact.tryParse(file.basename)) {
        WebCompiledArtifact.wasmModule => true,
        WebCompiledArtifact.wasmModuleMap => compilerConfig.sourceMaps,
        _ => false,
      };
    });
  }

  @override
  String? get recordedUsesFileName =>
      compilerConfig.dryRun ? null : LinkHooks.recordedUsesWasmFileName;

  @override
  List<Source> get outputs => <Source>[
    ...super.outputs,
    if (!compilerConfig.dryRun)
      const Source.pattern('{BUILD_DIR}/$supportJsFileName', optional: true),
  ];

  @override
  Iterable<String> get buildPatternStems => compilerConfig.dryRun
      ? const <String>[]
      : <String>[
          if (compilerConfig.webContentHash) 'main.dart.*.wasm' else 'main.dart.wasm',
          'main.dart_module*.wasm',
          if (compilerConfig.webContentHash) 'main.dart.*.mjs' else 'main.dart.mjs',
          if (compilerConfig.sourceMaps) ...<String>[
            'main.dart.wasm.map',
            'main.dart_module*.wasm.map',
          ],
        ];

  @visibleForTesting
  Random? dryRunRandom;

  /// Logs the outcome of a dry-run compile to the user and reports it to
  /// analytics, including per-error-code package findings when the dry run
  /// produced them.
  Future<void> _handleDryRunResult(Environment environment, RunResult runResult) async {
    final int exitCode = runResult.exitCode;
    final String stdout = runResult.stdout;
    final String stderr = runResult.stderr;

    final _DryRunOutcome outcome = _classifyDryRunResult(
      exitCode: exitCode,
      stdout: stdout,
      stderr: stderr,
    );
    _logDryRunResult(
      environment: environment,
      outcome: outcome,
      exitCode: exitCode,
      stdout: stdout,
      stderr: stderr,
    );

    final Map<String, String> findingsInfo;
    if (outcome == _DryRunOutcome.findings) {
      final Map<String, String>? findings = await _collectFindingsInfo(
        environment: environment,
        stdout: stdout,
        exitCode: exitCode,
        result: outcome.name,
      );
      if (findings == null) {
        return;
      }
      findingsInfo = findings;
    } else {
      findingsInfo = const <String, String>{};
    }

    _analytics.send(
      Event.flutterWasmDryRunPackage(
        result: outcome.name,
        exitCode: exitCode,
        findingsInfo: findingsInfo,
      ),
    );
  }

  /// Classifies the dry-run compile result into a [_DryRunOutcome]; see the
  /// enum values for the classification rules.
  static _DryRunOutcome _classifyDryRunResult({
    required int exitCode,
    required String stdout,
    required String stderr,
  }) {
    if (exitCode != 0 && exitCode != 254) {
      return _DryRunOutcome.crash;
    }
    if (exitCode == 0) {
      return _DryRunOutcome.success;
    }
    if (stderr.isNotEmpty) {
      return _DryRunOutcome.failure;
    }
    if (stdout.isNotEmpty) {
      return _DryRunOutcome.findings;
    }
    return _DryRunOutcome.unknown;
  }

  /// Logs the warnings for a dry-run compile with the given [outcome].
  ///
  /// When [WasmCompilerConfig.omitDeprecatedJsInteropFindings] is set, the
  /// findings already reported by dart2js are left out, and nothing is logged
  /// if no other findings remain.
  void _logDryRunResult({
    required Environment environment,
    required _DryRunOutcome outcome,
    required int exitCode,
    required String stdout,
    required String stderr,
  }) {
    final String displayedStdout =
        outcome == _DryRunOutcome.findings && compilerConfig.omitDeprecatedJsInteropFindings
        ? _removeDeprecatedJsInteropFindings(stdout)
        : stdout;
    if (outcome == _DryRunOutcome.findings && displayedStdout.isEmpty) {
      return;
    }
    final Logger logger = environment.logger;
    switch (outcome) {
      case _DryRunOutcome.crash:
        logger.printWarning('Unexpected wasm dry run failure ($exitCode):');
        _printDryRunStreams(logger, stdout: stdout, stderr: stderr);
      case _DryRunOutcome.success:
        logger.printWarning(
          'Wasm dry run succeeded. Consider building and testing your application with the '
          '`--wasm` flag. See docs for more info: '
          'https://docs.flutter.dev/platform-integration/web/wasm',
        );
      case _DryRunOutcome.failure:
        logger.printWarning('Wasm dry run failed:');
        _printDryRunStreams(logger, stdout: stdout, stderr: stderr);
      case _DryRunOutcome.findings:
        logger.printWarning('Wasm dry run findings:');
        logger.printWarning(displayedStdout);
        final deprecationWarning = _hasDeprecatedJsInteropFindings(displayedStdout)
            ? '$_kLegacyWebDeprecationWarning\n'
            : '';
        logger.printWarning(
          'Consider addressing these issues to enable wasm builds. '
          '$deprecationWarning'
          'See docs for more info: '
          'https://docs.flutter.dev/platform-integration/web/wasm\n',
        );
      case _DryRunOutcome.unknown:
        break;
    }
    _checkForLegacyWebImports(environment, displayedStdout, stderr);
    logger.printWarning('Use --no-wasm-dry-run to disable these warnings.');
  }

  /// Prints the non-empty [stdout] and [stderr] of a dry run as labeled
  /// warnings.
  static void _printDryRunStreams(Logger logger, {required String stdout, required String stderr}) {
    if (stdout.isNotEmpty) {
      logger.printWarning('stdout:');
      logger.printWarning(stdout);
    }
    if (stderr.isNotEmpty) {
      logger.printWarning('stderr:');
      logger.printWarning(stderr);
    }
  }

  /// Builds the per-error-code analytics payload for a dry run that produced
  /// findings, mapping each error code (keyed as `E<code>`) to a formatted,
  /// truncated summary of the pub-hosted packages it was found in.
  ///
  /// Returns null if the project's package config could not be loaded; in
  /// that case an error event is sent to analytics instead.
  Future<Map<String, String>?> _collectFindingsInfo({
    required Environment environment,
    required String stdout,
    required int exitCode,
    required String result,
  }) async {
    final Map<String, Set<Uri>> errorCodeToImportUris = _parseWasmFindings(stdout);

    final PackageConfig packageConfigPackages;
    try {
      packageConfigPackages = await loadPackageConfigWithLogging(
        findPackageConfigFileOrDefault(environment.projectDir),
        logger: environment.logger,
      );
    } on ToolExit {
      _analytics.send(
        Event.flutterWasmDryRunPackage(
          result: result,
          exitCode: exitCode,
          findingsInfo: {
            'error': 'packageConfigNotLoaded',
            'findings': errorCodeToImportUris.keys.join(','),
          },
        ),
      );
      return null;
    }

    final (:Map<String, String> hosted, :Set<String> private) = _categorizePackages(
      packageConfigPackages,
    );
    final findingsInfo = <String, String>{};
    for (final MapEntry(key: errorCode, value: uris) in errorCodeToImportUris.entries) {
      findingsInfo['E$errorCode'] = _formatFindingsBuffer(
        uris: uris,
        hostedPackages: hosted,
        privatePackages: private,
        random: dryRunRandom,
      );
    }
    return findingsInfo;
  }

  /// Matches the trailing error code of a dry-run finding line, e.g. the
  /// `(1)` in:
  ///
  ///     package:bar/some/path.dart 120:5 - dart:js unsupported (1)
  static final RegExp _wasmErrorCodePattern = RegExp(r'\(([0-9]+)\)\s*$');

  /// The dry-run error codes for imports of the deprecated JS interop
  /// libraries, which dart2js reports as errors with
  /// `--no-deprecated-js-interop`.
  ///
  /// These match `_DryRunErrorCode` in dart2wasm's `dry_run.dart`:
  /// `noDartHtml` (0, which also covers `dart:indexed_db`, `dart:svg`,
  /// `dart:web_audio` and `dart:web_gl`), `noDartJs` (1), `noPackageJs` (14)
  /// and `noDartJsUtil` (15).
  static const _deprecatedJsInteropErrorCodes = <String>{'0', '1', '14', '15'};

  /// Returns the trailing error code of a dry-run finding [line], or null if
  /// [line] is not a finding.
  static String? _findingErrorCode(String line) => _wasmErrorCodePattern.firstMatch(line)?.group(1);

  /// Parses the dry-run findings printed to [stdout], one finding per line
  /// in the form `<uri> <location> - <message> (<errorCode>)`, e.g.:
  ///
  ///     package:bar/some/path.dart 120:5 - dart:js unsupported (1)
  ///
  /// Returns a map from error code (`'1'` above) to the set of URIs that
  /// triggered it (`package:bar/some/path.dart` above). Lines without a
  /// trailing error code are ignored.
  static Map<String, Set<Uri>> _parseWasmFindings(String stdout) {
    final errorCodeToImportUris = <String, Set<Uri>>{};
    for (final String line in stdout.split('\n')) {
      final String? errorCode = _findingErrorCode(line);
      if (errorCode != null) {
        final Uri uri = Uri.parse(line.split(' ')[0]);
        (errorCodeToImportUris[errorCode] ??= {}).add(uri);
      }
    }
    return errorCodeToImportUris;
  }

  /// Removes the findings for deprecated JS interop imports from the dry-run
  /// [stdout].
  ///
  /// Returns an empty string if no other findings remain.
  static String _removeDeprecatedJsInteropFindings(String stdout) {
    final List<String> remainingLines = stdout
        .split('\n')
        .where((String line) => !_isDeprecatedJsInteropFinding(line))
        .toList();
    final bool hasRemainingFindings = remainingLines.any(
      (String line) => _findingErrorCode(line) != null,
    );
    return hasRemainingFindings ? remainingLines.join('\n') : '';
  }

  /// Whether the dry-run [stdout] contains a finding for a deprecated JS
  /// interop import.
  static bool _hasDeprecatedJsInteropFindings(String stdout) =>
      stdout.split('\n').any(_isDeprecatedJsInteropFinding);

  /// Whether [line] is a dry-run finding for a deprecated JS interop import.
  static bool _isDeprecatedJsInteropFinding(String line) =>
      _deprecatedJsInteropErrorCodes.contains(_findingErrorCode(line));

  /// Splits the packages in the project's package config into pub-hosted
  /// packages (mapped to their resolved version, which is safe to report to
  /// analytics) and private packages (path/git dependencies and the like,
  /// whose names must not be reported).
  static ({Map<String, String> hosted, Set<String> private}) _categorizePackages(
    PackageConfig packageConfigPackages,
  ) {
    final hostedPackages = <String, String>{};
    final privatePackages = <String>{};
    for (final Package package in packageConfigPackages.packages) {
      final String packageName = package.name;
      if (package.root.pathSegments.where((String s) => s.isNotEmpty).toList()
          case [..., 'hosted', _, final packageFolder]
          when packageFolder.startsWith('$packageName-')) {
        // Hosted package directories in .pub-cache follow '<packageName>-<version>'.
        // Substring past the package name and hyphen to extract the version.
        hostedPackages[packageName] = packageFolder.substring(packageName.length + 1);
      } else {
        privatePackages.add(packageName);
      }
    }
    return (hosted: hostedPackages, private: privatePackages);
  }

  /// Formats the [uris] associated with a single error code into the
  /// analytics value string: an optional leading hint (`-h` if the host app
  /// itself had findings, `-p` if a private package did, `-hp` for both)
  /// followed by a truncated, comma-separated list of `name:version` entries
  /// for the affected pub-hosted packages.
  static String _formatFindingsBuffer({
    required Set<Uri> uris,
    required Map<String, String> hostedPackages,
    required Set<String> privatePackages,
    Random? random,
  }) {
    // Shuffle the URIs so that, when the analytics buffer is truncated to
    // [_truncateAnalyticsBuffer]'s character limit below, the reported
    // packages are a random sample rather than always the first few in
    // iteration order.
    final urisList = <Uri>[...uris]..shuffle(random);
    final (:Set<String> hostedFindings, :bool hostApp, :bool privatePackage) = _classifyUris(
      urisList,
      hostedPackages,
      privatePackages,
    );
    final String hpHint = switch ((hostApp, privatePackage)) {
      (true, true) => '-hp',
      (true, false) => '-h',
      (false, true) => '-p',
      (false, false) => '',
    };
    return _truncateAnalyticsBuffer(hpHint, hostedFindings);
  }

  /// Buckets the [uris] from a set of findings by where they came from:
  /// `name:version` strings for each affected pub-hosted package
  /// (`hostedFindings`), whether any URI belonged to a private package
  /// (`privatePackage`), and whether any URI came from outside a package
  /// entirely, i.e. from the host app itself (`hostApp`).
  ///
  /// Only pub-hosted package names are collected; private package names and
  /// host app paths are reduced to booleans so nothing identifying is
  /// reported to analytics.
  static ({Set<String> hostedFindings, bool hostApp, bool privatePackage}) _classifyUris(
    Iterable<Uri> uris,
    Map<String, String> hostedPackages,
    Set<String> privatePackages,
  ) {
    final hostedFindings = <String>{};
    var hostApp = false;
    var privatePackage = false;
    for (final uri in uris) {
      if (uri.scheme == 'package' && uri.pathSegments.isNotEmpty) {
        final String packageName = uri.pathSegments.first;
        if (hostedPackages.containsKey(packageName)) {
          hostedFindings.add('$packageName:${hostedPackages[packageName]}');
          continue;
        }
        if (privatePackages.contains(packageName)) {
          privatePackage = true;
          continue;
        }
      }
      hostApp = true;
    }
    return (hostedFindings: hostedFindings, hostApp: hostApp, privatePackage: privatePackage);
  }

  /// Joins [prefix] and as many comma-separated [findings] as fit within
  /// [maxLength] characters, silently dropping the rest.
  static String _truncateAnalyticsBuffer(
    String prefix,
    Iterable<String> findings, {
    int maxLength = 100,
  }) {
    final findingsBuffer = StringBuffer(prefix);
    for (final finding in findings) {
      // Try to fit as many findings as we can into the character limit imposed
      // by google analytics.
      final pendingString = '${findingsBuffer.isNotEmpty ? ',' : ''}$finding';
      if (findingsBuffer.length + pendingString.length <= maxLength) {
        findingsBuffer.write(pendingString);
      }
    }
    return findingsBuffer.toString();
  }

  static final RegExp _kLegacyImportErrorPattern = RegExp(
    "(?:Dart library|The unavailable library) '(${kLegacyWebLibraries.join('|')})'|"
    '(${kLegacyWebLibraries.join('|')}) unsupported',
  );

  void _checkForLegacyWebImports(Environment environment, String stdout, String stderr) {
    if (_kLegacyImportErrorPattern.hasMatch(stdout) ||
        _kLegacyImportErrorPattern.hasMatch(stderr)) {
      environment.logger.printStatus(
        'Note: WebAssembly compilation failed due to legacy web imports.\n'
        '$_kLegacyWebDeprecationWarning\n'
        '$kWasmErrorsMoreInfo',
      );
    }
  }
}

/// Files under `web/` that are processed by [WebTemplatedFiles] instead of
/// being copied verbatim.
const _kTemplatedWebResources = <String>{'index.html', 'flutter_bootstrap.js'};

/// Creates a [Source] for [file], which is expected to be inside the project.
Source _createWebResourceSource(Environment environment, File file) {
  final FileSystem fileSystem = environment.fileSystem;
  final String relativePath = fileSystem.path
      .relative(file.path, from: environment.resolvedProjectDir.path)
      .replaceAll(fileSystem.path.separator, '/');
  return Source.pattern('{PROJECT_DIR}/$relativePath', optional: true);
}

/// Resolves the web resources to copy verbatim for the selected flavor.
List<WebResource> _resolveWebResourcesToCopy(Environment environment) {
  final List<WebResource> resources = resolveWebResources(
    webDirectory: environment.resolvedProjectDir.childDirectory('web'),
    flavor: environment.defines[kFlavor],
  );
  return <WebResource>[
    for (final resource in resources)
      if (!_kTemplatedWebResources.contains(resource.relativePath)) resource,
  ];
}

/// Unpacks the dart2js or dart2wasm compilation and resources to a given
/// output directory.
class WebReleaseBundle extends Target {
  WebReleaseBundle(
    List<WebCompilerConfig> configs,
    Analytics analytics, {
    required String engineRevision,
  }) : this._(
         compileTargets: configs
             .map(
               (WebCompilerConfig config) => switch (config) {
                 WasmCompilerConfig() => Dart2WasmTarget(
                   config,
                   analytics,
                   engineRevision: engineRevision,
                 ),
                 JsCompilerConfig() => Dart2JSTarget(config, engineRevision: engineRevision),
               },
             )
             .toList(),
         engineRevision: engineRevision,
       );

  WebReleaseBundle._({required this.compileTargets, required String engineRevision})
    : templatedFilesTarget = WebTemplatedFiles(
        compileTargets.map((Dart2WebTarget target) => target.buildConfig).toList(),
        compileTargets: compileTargets,
        engineRevision: engineRevision,
      );

  final List<Dart2WebTarget> compileTargets;
  final WebTemplatedFiles templatedFilesTarget;

  @override
  String get name => 'web_release_bundle';

  List<String> get _recordedUsesFileNames => <String>[
    for (final Dart2WebTarget target in compileTargets) ?target.recordedUsesFileName,
  ];

  @override
  String get buildKey => _recordedUsesFileNames.join(',');

  @override
  List<Target> get dependencies => <Target>[
    ...compileTargets,
    templatedFilesTarget,
    LinkHooks(
      platform: HookPlatform.web,
      extraDependencies: compileTargets,
      recordedUsesFileNames: _recordedUsesFileNames,
    ),
  ];

  Iterable<String> get buildPatternStems =>
      compileTargets.expand((Dart2WebTarget target) => target.buildPatternStems);

  bool get _hasWebContentHash =>
      compileTargets.any((Dart2WebTarget t) => t.compilerConfig.webContentHash);

  @override
  List<Source> get inputs => <Source>[
    const Source.pattern('{PROJECT_DIR}/pubspec.yaml'),
    const Source.pattern('{BUILD_DIR}/${LinkHooks.resultFilename}'),
    for (final String file in buildPatternStems) Source.pattern('{BUILD_DIR}/$file'),
    Source.fromEnvironment(
      (Environment environment) => <Source>[
        if (environment.featureFlags.isRecordUseEnabled)
          for (final String filename in _recordedUsesFileNames)
            Source.pattern('{BUILD_DIR}/$filename'),
        // Copied resources are inputs, so edits to them rebuild the bundle.
        for (final resource in _resolveWebResourcesToCopy(environment))
          _createWebResourceSource(environment, resource.file),
      ],
    ),
    if (_hasWebContentHash) ...<Source>[
      const Source.pattern('{OUTPUT_DIR}/index.html', optional: true),
      const Source.pattern('{OUTPUT_DIR}/flutter_bootstrap.js', optional: true),
    ],
  ];

  @override
  ResolvedFiles resolveInputs(Environment environment) {
    final ResolvedFiles resolved = super.resolveInputs(environment);
    Dart2WasmTarget.removeBuildSupportJs(resolved.sources, environment);
    return resolved;
  }

  @override
  List<Source> get outputs => <Source>[
    for (final String file in buildPatternStems) Source.pattern('{OUTPUT_DIR}/$file'),
    if (_hasWebContentHash) ...<Source>[
      const Source.pattern('{OUTPUT_DIR}/index.html', optional: true),
      const Source.pattern('{OUTPUT_DIR}/flutter_bootstrap.js'),
    ],
  ];

  @override
  List<String> get depfiles => const <String>['flutter_assets.d', 'web_resources.d'];

  @override
  Future<void> build(Environment environment) async {
    final FileSystem fileSystem = environment.fileSystem;
    environment.outputDir.createSync(recursive: true);
    final Directory outputDir = environment.resolvedOutputDir;
    final List<WebResource> resources = _resolveWebResourcesToCopy(environment);
    _removeStaleWebResources(environment, outputDir, resources);
    final compiledFiles = <File>[
      for (final Dart2WebTarget target in compileTargets) ...target.buildFiles(environment),
    ];

    // Entrypoint filenames change when compiling with content hashes or when
    // toggling between build modes, and glob-based [outputs] patterns match
    // previous builds' files too. Delete outdated entrypoints before copying
    // the current ones so that build/web does not accumulate dead files or
    // pollute the service worker cache.
    final currentBasenames = <String>{for (final File file in compiledFiles) file.basename};
    for (final File file in outputDir.listSync().whereType<File>()) {
      if (WebCompiledArtifact.tryParse(file.basename) != null &&
          !currentBasenames.contains(file.basename)) {
        file.deleteSync();
      }
    }

    for (final outputFile in compiledFiles) {
      outputFile.copySync(outputDir.childFile(fileSystem.path.basename(outputFile.path)).path);
    }

    final String? buildModeEnvironment = environment.defines[kBuildMode];
    if (buildModeEnvironment == null) {
      throw MissingDefineException(kBuildMode, name);
    }
    final buildMode = BuildMode.fromCliName(buildModeEnvironment);

    createVersionFile(environment, environment.defines);
    final Directory assetsDirectory = outputDir.childDirectory('assets');
    if (assetsDirectory.existsSync()) {
      assetsDirectory.deleteSync(recursive: true);
    }
    assetsDirectory.createSync(recursive: true);

    final DartHooksResult dartHookResult = await LinkHooks.loadHookResult(environment);
    final Depfile depfile = await copyAssets(
      environment,
      assetsDirectory,
      dartHookResult: dartHookResult,
      targetPlatform: TargetPlatform.web_javascript,
      flavor: environment.defines[kFlavor],
      buildMode: buildMode,
      recordedUsesFileNames: _recordedUsesFileNames,
    );
    final Depfile bundledDepfile = _bundleLocalRobotoFallback(environment, depfile);
    final DepfileService depfileService = environment.depFileService;

    final bool webContentHash = compileTargets.any(
      (Dart2WebTarget t) => t.compilerConfig.webContentHash,
    );
    if (webContentHash) {
      final WebAssetHashResult hashResult = hashWebAssets(assetsDirectory);
      final Map<String, File> renamedOutputs = hashResult.renamedFiles;
      final List<File> updatedOutputs = bundledDepfile.outputs.map((File f) {
        final String normalizedPath = environment.fileSystem.path.normalize(f.path);
        return renamedOutputs[normalizedPath] ?? renamedOutputs[f.path] ?? f;
      }).toList();
      depfileService.writeToFile(
        Depfile(bundledDepfile.inputs, updatedOutputs),
        environment.buildDir.childFile('flutter_assets.d'),
      );
      injectManifestBuildConfig(outputDir, hashResult);
    } else {
      depfileService.writeToFile(
        bundledDepfile,
        environment.buildDir.childFile('flutter_assets.d'),
      );
    }

    _copyWebResources(environment, assetsDirectory, resources);
  }

  /// Copies web resources and records their inputs and outputs, even for an empty bundle.
  void _copyWebResources(
    Environment environment,
    Directory assetsDirectory,
    List<WebResource> resources,
  ) {
    if (resources.isNotEmpty) {
      _checkForAssetCollisions(environment, assetsDirectory, resources);
    }

    final inputs = <File>[];
    final outputs = <File>[];
    final Directory outputDir = environment.resolvedOutputDir;
    for (final resource in resources) {
      final File output = environment.fileSystem.file(resource.outputPath(outputDir));
      output.parent.createSync(recursive: true);
      resource.file.copySync(output.path);
      inputs.add(resource.file);
      outputs.add(output);
    }
    environment.depFileService.writeToFile(
      Depfile(inputs, outputs),
      environment.buildDir.childFile('web_resources.d'),
      writeEmpty: true,
    );
  }

  /// Report all generated assets that would be overwritten before copying any files.
  void _checkForAssetCollisions(
    Environment environment,
    Directory assetsDirectory,
    List<WebResource> resources,
  ) {
    final FileSystem fileSystem = environment.fileSystem;
    final Directory outputDir = environment.resolvedOutputDir;
    final String Function(String) normalizeKey =
        (environment.platform.isWindows || environment.platform.isMacOS)
        ? (String path) => path.toLowerCase()
        : (String path) => path;

    final generatedAssets = <String, String>{};
    for (final File asset in assetsDirectory.listSync(recursive: true).whereType<File>()) {
      final String relativePath = fileSystem.path.relative(asset.path, from: outputDir.path);
      final String resourcePath = relativePath.replaceAll(fileSystem.path.separator, '/');
      generatedAssets[normalizeKey(resourcePath)] = relativePath;
    }

    final collisions = <String>[];
    for (final resource in resources) {
      final String? generatedAsset = generatedAssets[normalizeKey(resource.relativePath)];
      if (generatedAsset != null) {
        final String sourcePath = fileSystem.path.relative(
          resource.file.path,
          from: environment.resolvedProjectDir.path,
        );
        collisions.add('  $sourcePath -> $generatedAsset');
      }
    }
    if (collisions.isNotEmpty) {
      collisions.sort();
      throwToolExit(
        'Web resources would overwrite generated Flutter assets:\n'
        '${collisions.join('\n')}\n'
        'Rename or remove these files in web/ and rebuild.',
      );
    }
  }

  /// Removes obsolete resources before the precache manifest is generated.
  ///
  /// Shared-output cleanup runs after the final target, which is too late to
  /// keep stale resources out of the manifest.
  void _removeStaleWebResources(
    Environment environment,
    Directory outputDir,
    List<WebResource> resources,
  ) {
    final FileSystem fileSystem = environment.fileSystem;
    final File lastBuildIdFile = outputDir.childFile('.last_build_id');
    final String lastBuildId = lastBuildIdFile.existsSync()
        ? lastBuildIdFile.readAsStringSync().trim()
        : '';
    final Directory previousBuildDir = lastBuildId.isNotEmpty
        ? environment.buildDir.parent.childDirectory(lastBuildId)
        : environment.buildDir;
    final File previousResourcesFile = previousBuildDir.childFile('web_resources.d');
    if (!previousResourcesFile.existsSync()) {
      return;
    }

    final currentResourcePaths = <String>{};
    for (final resource in resources) {
      final String outputPath = resource.outputPath(outputDir);
      currentResourcePaths.add(fileSystem.path.canonicalize(outputPath));
    }

    final String canonicalOutputDir = fileSystem.path.canonicalize(outputDir.path);
    final Depfile previousResources = environment.depFileService.parse(previousResourcesFile);
    for (final File previousOutput in previousResources.outputs) {
      final String previousPath = fileSystem.path.canonicalize(previousOutput.path);
      final bool insideOutputDir = fileSystem.path.isWithin(canonicalOutputDir, previousPath);
      final bool stillInUse = currentResourcePaths.contains(previousPath);
      if (!insideOutputDir || stillInUse) {
        continue;
      }
      if (!previousOutput.existsSync()) {
        continue;
      }

      ErrorHandlingFileSystem.deleteIfExists(previousOutput);
      _removeEmptyParentDirectories(previousOutput.parent, canonicalOutputDir);
    }
  }

  /// Stops at the first non-empty directory or the build output directory.
  void _removeEmptyParentDirectories(Directory directory, String canonicalOutputDir) {
    final FileSystem fileSystem = directory.fileSystem;
    while (directory.existsSync()) {
      final String directoryPath = fileSystem.path.canonicalize(directory.path);
      final bool insideOutputDir = fileSystem.path.isWithin(canonicalOutputDir, directoryPath);
      if (!insideOutputDir) {
        return;
      }
      if (directory.listSync().isNotEmpty) {
        return;
      }
      ErrorHandlingFileSystem.deleteIfExists(directory);
      directory = directory.parent;
    }
  }

  /// Create version.json file that contains data about version for package_info
  void createVersionFile(Environment environment, Map<String, String> defines) {
    final versionInfo = jsonDecode(
      FlutterProject.current(environment.fileSystem, logger: environment.logger).getVersionInfo(),
    ) as Map<String, Object?>;

    if (defines.containsKey(kBuildNumber)) {
      versionInfo['build_number'] = defines[kBuildNumber];
    }

    if (defines.containsKey(kBuildName)) {
      versionInfo['version'] = defines[kBuildName];
    }

    environment.resolvedOutputDir
        .childFile('version.json')
        .writeAsStringSync(jsonEncode(versionInfo));
  }

  Depfile _bundleLocalRobotoFallback(Environment environment, Depfile depfile) {
    if (environment.defines[kUseLocalCanvasKitFlag] != 'true') {
      return depfile;
    }

    final Directory assetsDirectory = environment.resolvedOutputDir.childDirectory('assets');
    final File fontManifestFile = assetsDirectory.childFile(_kFontManifestJsonFile);
    final manifestJson = fontManifestFile.existsSync()
        ? (jsonDecode(fontManifestFile.readAsStringSync()) as List<Object?>)
        : <Object?>[];

    final bool hasRobotoFamily = manifestJson.any((Object? entry) {
      return entry is Map<String, Object?> && entry['family'] == _kBundledFallbackRobotoFamily;
    });
    if (hasRobotoFamily) {
      return depfile;
    }

    final File sourceRobotoFont = environment.fileSystem.file(
      environment.fileSystem.path.join(
        environment.flutterRootDir.path,
        'engine',
        'src',
        'flutter',
        'txt',
        'third_party',
        'fonts',
        _kBundledFallbackRobotoFilename,
      ),
    );
    if (!sourceRobotoFont.existsSync()) {
      throwToolExit('Failed to find the bundled Roboto font at ${sourceRobotoFont.path}.');
    }

    manifestJson.add(<String, Object>{
      'family': _kBundledFallbackRobotoFamily,
      'fonts': <Map<String, String>>[
        <String, String>{
          'asset': _kBundledFallbackRobotoAsset,
          // Expose the variable weight range for browser FontFace descriptors
          // (WebFontCollection); EngineFontCollection reads `fvar` directly.
          'weight': '100 900',
        },
      ],
    });
    fontManifestFile.parent.createSync(recursive: true);
    fontManifestFile.writeAsStringSync(jsonEncode(manifestJson));

    final File bundledRobotoFont = assetsDirectory.childFile(_kBundledFallbackRobotoAsset);
    bundledRobotoFont.parent.createSync(recursive: true);
    sourceRobotoFont.copySync(bundledRobotoFont.path);

    return Depfile(
      <File>[...depfile.inputs, sourceRobotoFont],
      <File>[...depfile.outputs, fontManifestFile, bundledRobotoFont],
    );
  }
}

class WebTemplatedFiles extends Target {
  WebTemplatedFiles(this.buildDescriptions, {this.compileTargets, required this.engineRevision});

  final List<Map<String, Object?>> buildDescriptions;
  final List<Dart2WebTarget>? compileTargets;
  final String engineRevision;

  @override
  String get buildKey => compileTargets != null
      ? jsonEncode(compileTargets!.map((Dart2WebTarget target) => target.buildKey).toList())
      : jsonEncode(buildDescriptions);

  void _emitWebTemplateWarning(
    Environment environment,
    String filePath,
    WebTemplateWarning warning,
  ) {
    environment.logger.printWarning(
      'Warning: In $filePath:${warning.lineNumber}: ${warning.warningText}',
    );
  }

  void _scanDirectoryForWasmHashes(
    Directory directory,
    Map<String, String> wasmHashes, {
    bool skipCanvasKit = false,
  }) {
    if (!directory.existsSync()) {
      return;
    }
    for (final File file in directory.listSync(recursive: true).whereType<File>()) {
      if (directory.fileSystem.path.extension(file.path) != '.wasm') {
        continue;
      }
      final List<String> segments = directory.fileSystem.path.split(
        directory.fileSystem.path.relative(file.path, from: directory.path),
      );
      if (skipCanvasKit && segments.first == 'canvaskit') {
        continue;
      }
      wasmHashes[segments.join('/')] = crypto.sha256.convert(file.readAsBytesSync()).toString();
    }
  }

  Map<String, String> _computeWasmHashes(Environment environment) {
    // Calculate SHA-256 hashes for WASM assets to support Cross-Origin Storage
    // (https://wicg.github.io/cross-origin-storage/). This assumes that the files will exist in
    // the output directory at this point.
    final wasmHashes = <String, String>{};
    final String canvasKitPath = environment.artifacts
        .getHostArtifact(HostArtifact.flutterWebSdk)
        .path;
    final Directory canvasKitDirectory = environment.fileSystem.directory(
      environment.fileSystem.path.join(canvasKitPath, 'canvaskit'),
    );
    _scanDirectoryForWasmHashes(canvasKitDirectory, wasmHashes);

    if (compileTargets != null) {
      for (final Dart2WebTarget target in compileTargets!) {
        for (final File file in target.buildFiles(environment)) {
          // CanvasKit WASM assets (canvaskit.wasm, skwasm.wasm) are already
          // scanned and hashed separately from the SDK host artifacts above.
          // Scope the exclusion check to the relative build directory path so
          // parent directory names (e.g. /work/canvaskit/app) do not falsely match.
          final String relativePath = environment.fileSystem.path.relative(
            file.path,
            from: environment.buildDir.path,
          );
          if (environment.fileSystem.path.extension(file.path) == '.wasm' &&
              !environment.fileSystem.path.split(relativePath).contains('canvaskit') &&
              file.existsSync()) {
            wasmHashes[file.basename] = crypto.sha256.convert(file.readAsBytesSync()).toString();
          }
        }
      }
    } else {
      _scanDirectoryForWasmHashes(environment.outputDir, wasmHashes, skipCanvasKit: true);
    }
    return wasmHashes;
  }

  String buildConfigString(Environment environment) {
    final List<Map<String, Object?>> descriptions = compileTargets != null
        ? compileTargets!
              .map((Dart2WebTarget target) => target.getBuildConfig(environment))
              .toList()
        : buildDescriptions;
    final buildConfig = <String, Object>{
      'engineRevision': engineRevision,
      'wasmHashes': _computeWasmHashes(environment),
      'builds': descriptions,
      if (environment.defines[kUseLocalCanvasKitFlag] == 'true') 'useLocalCanvasKit': true,
    };
    final bool hasWasmBuild = descriptions.any(
      (Map<String, Object?> description) => description['compileTarget'] == 'dart2wasm',
    );
    final File supportJsFile = environment.buildDir.childFile(Dart2WasmTarget.supportJsFileName);
    final String? supportJs = hasWasmBuild && supportJsFile.existsSync()
        ? supportJsFile.readAsStringSync().trim()
        : null;
    final supportsDart2WasmLine = (supportJs != null && supportJs.isNotEmpty)
        ? '_flutter.supportsDart2Wasm = $supportJs;\n'
        : '';
    return '''
if (!window._flutter) {
  window._flutter = {};
}
_flutter.buildConfig = ${jsonEncode(buildConfig)};
$supportsDart2WasmLine''';
  }

  @override
  Future<void> build(Environment environment) async {
    final Directory webResources = environment.resolvedProjectDir.childDirectory('web');
    final String? flavor = environment.defines[kFlavor];
    final File? inputFlutterBootstrapJs = resolveWebResourceFile(
      webDirectory: webResources,
      relativePath: 'flutter_bootstrap.js',
      flavor: flavor,
    );
    final templatedInputs = <File>[];
    final String inputBootstrapContent;
    if (inputFlutterBootstrapJs != null) {
      templatedInputs.add(inputFlutterBootstrapJs);
      inputBootstrapContent = await inputFlutterBootstrapJs.readAsString();
    } else {
      inputBootstrapContent = generateDefaultFlutterBootstrapScript();
    }
    final bootstrapTemplate = WebTemplate(inputBootstrapContent);
    for (final WebTemplateWarning warning in bootstrapTemplate.getWarnings()) {
      _emitWebTemplateWarning(environment, 'flutter_bootstrap.js', warning);
    }

    final FileSystem fileSystem = environment.fileSystem;
    final File flutterJsFile = fileSystem.file(
      fileSystem.path.join(
        environment.artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
        'flutter.js',
      ),
    );

    final String buildConfig = buildConfigString(environment);

    // Extract web-define variables from the environment. These are stored with
    // the [kWebDefinePrefix] prefix by [WebBuilder.buildWeb].
    final webDefines = <String, String>{
      for (final MapEntry(:key, :value) in environment.defines.entries)
        if (key.startsWith(kWebDefinePrefix)) key.substring(kWebDefinePrefix.length): value,
    };

    final String bootstrapContent = bootstrapTemplate.withSubstitutions(
      baseHref: '',
      flutterJsFile: flutterJsFile,
      buildConfig: buildConfig,
      logger: environment.logger,
      webDefines: webDefines,
    );

    await environment.outputDir.create(recursive: true);
    final Directory outputDir = environment.resolvedOutputDir;
    final File outputFlutterBootstrapJs = outputDir.childFile('flutter_bootstrap.js');
    await outputFlutterBootstrapJs.writeAsString(bootstrapContent);
    final templatedOutputs = <File>[outputFlutterBootstrapJs];

    final File? inputIndexHtml = resolveWebResourceFile(
      webDirectory: webResources,
      relativePath: 'index.html',
      flavor: flavor,
    );
    final File outputIndexHtml = outputDir.childFile('index.html');
    if (inputIndexHtml != null) {
      templatedInputs.add(inputIndexHtml);
      final indexHtmlTemplate = WebTemplate(inputIndexHtml.readAsStringSync());

      for (final WebTemplateWarning warning in indexHtmlTemplate.getWarnings()) {
        _emitWebTemplateWarning(environment, 'index.html', warning);
      }

      final String indexHtmlContent = indexHtmlTemplate.withSubstitutions(
        baseHref: environment.defines[kBaseHref] ?? '/',
        staticAssetsUrl: environment.defines[kStaticAssetsUrl] ?? '/',
        flutterJsFile: flutterJsFile,
        buildConfig: buildConfig,
        flutterBootstrapJs: bootstrapContent,
        logger: environment.logger,
        webDefines: webDefines,
      );
      await outputIndexHtml.writeAsString(indexHtmlContent);
      templatedOutputs.add(outputIndexHtml);
    } else if (outputIndexHtml.existsSync()) {
      outputIndexHtml.deleteSync();
    }

    await environment.buildDir.create(recursive: true);
    environment.depFileService.writeToFile(
      Depfile(templatedInputs, templatedOutputs),
      environment.buildDir.childFile('web_templated_files.d'),
    );
  }

  @override
  List<Target> get dependencies =>
      compileTargets != null ? <Target>[...compileTargets!] : <Target>[];

  @override
  List<String> get depfiles => const <String>['web_templated_files.d'];

  bool get _hasWasmBuild =>
      compileTargets?.any(
        (Dart2WebTarget target) => target is Dart2WasmTarget && !target.compilerConfig.dryRun,
      ) ??
      false;

  @override
  List<Source> get inputs => <Source>[
    const Source.hostArtifact(HostArtifact.flutterWebSdk),
    if (_hasWasmBuild)
      const Source.pattern('{BUILD_DIR}/${Dart2WasmTarget.supportJsFileName}', optional: true),
    if (compileTargets != null)
      for (final Dart2WebTarget target in compileTargets!)
        for (final String stem in target.buildPatternStems) Source.pattern('{BUILD_DIR}/$stem'),
    Source.fromEnvironment((Environment environment) {
      final Directory webDirectory = environment.resolvedProjectDir.childDirectory('web');
      final sources = <Source>[];
      for (final String name in _kTemplatedWebResources) {
        final File? template = resolveWebResourceFile(
          webDirectory: webDirectory,
          relativePath: name,
          flavor: environment.defines[kFlavor],
        );
        if (template != null) {
          sources.add(_createWebResourceSource(environment, template));
        }
      }
      return sources;
    }),
  ];

  @override
  ResolvedFiles resolveInputs(Environment environment) {
    final ResolvedFiles resolved = super.resolveInputs(environment);
    // `{BUILD_DIR}/main.dart.*.js` from `Dart2JSTarget` also matches a stale
    // `Dart2WasmTarget.supportJsFileName`; exclude it on non-Wasm builds.
    if (!_hasWasmBuild) {
      Dart2WasmTarget.removeBuildSupportJs(resolved.sources, environment);
    }
    return resolved;
  }

  @override
  String get name => 'web_templated_files';

  @override
  List<Source> get outputs => const <Source>[
    Source.pattern('{OUTPUT_DIR}/index.html', optional: true),
    Source.pattern('{OUTPUT_DIR}/flutter_bootstrap.js'),
  ];
}

/// Static assets provided by the Flutter SDK that do not change, such as
/// CanvasKit.
///
/// These assets can be cached until a new version of the flutter web sdk is
/// downloaded.
class WebBuiltInAssets extends Target {
  const WebBuiltInAssets(this.fileSystem, this.artifacts);

  final FileSystem fileSystem;
  final Artifacts artifacts;

  @override
  String get name => 'web_static_assets';

  @override
  List<Target> get dependencies => const <Target>[];

  @override
  List<String> get depfiles => const <String>[];

  @override
  List<Source> get inputs => const <Source>[Source.hostArtifact(HostArtifact.flutterWebSdk)];

  Directory get _canvasKitDirectory => fileSystem.directory(
    fileSystem.path.join(artifacts.getHostArtifact(HostArtifact.flutterWebSdk).path, 'canvaskit'),
  );

  List<File> get _canvasKitFiles =>
      _canvasKitDirectory.listSync(recursive: true).whereType<File>().toList();

  String _filePathRelativeToCanvasKitDirectory(File file) =>
      fileSystem.path.relative(file.path, from: _canvasKitDirectory.path);

  @override
  List<Source> get outputs => <Source>[
    const Source.pattern('{BUILD_DIR}/flutter.js'),
    const Source.pattern('{BUILD_DIR}/flutter.js.map'),
    for (final File file in _canvasKitFiles)
      Source.pattern('{BUILD_DIR}/canvaskit/${_filePathRelativeToCanvasKitDirectory(file)}'),
  ];

  @override
  Future<void> build(Environment environment) async {
    for (final File file in _canvasKitFiles) {
      final String relativePath = _filePathRelativeToCanvasKitDirectory(file);
      final String targetPath = fileSystem.path.join(
        environment.outputDir.path,
        'canvaskit',
        relativePath,
      );
      file.copySync(targetPath);
    }

    // Write the Flutter loader and its source map.
    final Directory flutterJsDirectory = fileSystem.directory(
      artifacts.getHostArtifact(HostArtifact.flutterJsDirectory).path,
    );
    for (final fileName in <String>['flutter.js', 'flutter.js.map']) {
      final File sourceFile = flutterJsDirectory.childFile(fileName);
      final File targetFile = environment.outputDir.childFile(fileName);
      sourceFile.copySync(targetFile.path);
    }
  }
}

/// Finalizes the web output directory, emits the self-unregistering
/// `flutter_service_worker.js` cleanup stub when the project does not provide
/// a custom `web/flutter_service_worker.js`, and generates
/// `precache_manifest.json` when `--web-content-hash` is enabled.
///
/// The [WebServiceWorker] class and `web_service_worker` target name are
/// preserved for `BuildTargets.webServiceWorker` compatibility.
class WebServiceWorker extends Target {
  const WebServiceWorker(
    this.fileSystem,
    this.compileConfigs,
    this.analytics,
    this.artifacts, {
    required this.engineRevision,
  });

  final FileSystem fileSystem;
  final List<WebCompilerConfig> compileConfigs;
  final Analytics analytics;
  final Artifacts artifacts;
  final String engineRevision;

  @override
  String get name => 'web_service_worker';

  @override
  List<Target> get dependencies => <Target>[
    WebReleaseBundle(compileConfigs, analytics, engineRevision: engineRevision),
    WebBuiltInAssets(fileSystem, artifacts),
  ];

  @override
  List<String> get depfiles => const <String>['service_worker.d'];

  @override
  List<Source> get inputs => const <Source>[];

  @override
  List<Source> get outputs => const <Source>[];

  @override
  Future<void> build(Environment environment) async {
    final Directory outputDir = environment.resolvedOutputDir;
    final List<File> contents = outputDir.existsSync()
        ? outputDir
              .listSync(recursive: true)
              .whereType<File>()
              .where(
                (File file) =>
                    !file.path.endsWith('flutter_service_worker.js') &&
                    !file.path.endsWith(kPrecacheManifestFile) &&
                    !environment.fileSystem.path.basename(file.path).startsWith('.'),
              )
              .toList()
        : <File>[];

    final bool webContentHash = compileConfigs.any(
      (WebCompilerConfig config) => config.webContentHash,
    );
    final File? precacheManifestFile = updatePrecacheManifest(
      outputDir,
      enabled: webContentHash,
      useLocalCanvasKit: environment.defines[kUseLocalCanvasKitFlag] == 'true',
    );
    final File? userServiceWorker = resolveWebResourceFile(
      webDirectory: environment.resolvedProjectDir.childDirectory('web'),
      relativePath: 'flutter_service_worker.js',
      flavor: environment.defines[kFlavor],
    );
    File? serviceWorkerFile;
    if (userServiceWorker == null) {
      serviceWorkerFile = outputDir.childFile('flutter_service_worker.js');
      final String fileGeneratorsPath = environment.artifacts.getArtifactPath(
        Artifact.flutterToolsFileGenerators,
      );
      final String serviceWorker = generateServiceWorker(
        fileGeneratorsPath,
        fileSystem: environment.fileSystem,
      );
      serviceWorkerFile.writeAsStringSync(serviceWorker);
    }
    final depfile = Depfile(
      <File>[...contents, ?userServiceWorker],
      <File>[?serviceWorkerFile, ?precacheManifestFile],
    );
    environment.depFileService.writeToFile(
      depfile,
      environment.buildDir.childFile('service_worker.d'),
      writeEmpty: true,
    );
  }
}
