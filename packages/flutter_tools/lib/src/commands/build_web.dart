// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../artifacts.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/process.dart';
import '../base/terminal.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../isolated/build_targets.dart';
import '../runner/flutter_command.dart';
import '../web/compile.dart';
import '../web/content_hash.dart';
import '../web/web_constants.dart';
import '../web/web_options.dart';
import '../web/web_resources.dart';
import '../web_template.dart';
import 'build.dart';

/// Dependencies required by [BuildWebCommand].
abstract interface class BuildWebCommandContext
    implements
        ArtifactsProvider,
        BuildSystemProvider,
        BuildTargetsProvider,
        ProcessManagerProvider,
        PubAndToolingCommandContext,
        TerminalProvider {}

class BuildWebCommand extends BuildSubCommand<BuildWebCommandContext> {
  BuildWebCommand({required super.context, required super.verboseHelp}) {
    registerOptionBundles(const <OptionBundle>[
      CommonBuildOptionsBundle(),
      BuildModeOptionsBundle(),
      DartCompileOptionsBundle(),
      WebOptionsBundle(),
    ]);
  }

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => const <DevelopmentArtifact>{
    DevelopmentArtifact.web,
  };

  @override
  final name = 'web';

  @override
  bool get hidden => !context.featureFlags.isWebEnabled;

  @override
  final description = 'Build a web application bundle.';

  @override
  Future<FlutterCommandResult> runCommand() async {
    if (!context.featureFlags.isWebEnabled) {
      throwToolExit(
        '"build web" is not currently supported. To enable, run "flutter config --enable-web".',
      );
    }

    if (getValue(WebOptions.pwaStrategy) != null) {
      throwToolExit(
        'The "--${WebOptions.pwaStrategy.name}" option has been removed because '
        'Flutter no longer generates or registers an offline caching service worker.\n'
        'Remove "--${WebOptions.pwaStrategy.name}" from your build command. '
        'See https://github.com/flutter/flutter/issues/156910 for more details.',
      );
    }

    final String? optimizationLevelArg = getValue(WebOptions.optimizationLevel);
    final int? optimizationLevel = optimizationLevelArg != null
        ? int.parse(optimizationLevelArg)
        : null;

    final String? dart2jsOptimizationLevelValue = getValue(WebOptions.dart2jsOptimization);
    final int? jsOptimizationLevel = dart2jsOptimizationLevelValue != null
        ? int.parse(dart2jsOptimizationLevelValue.substring(1))
        : optimizationLevel;

    final List<String> dartDefines = extractDartDefines(
      defineConfigJsonMap: extractDartDefineConfigJsonMap(),
    );
    final bool useWasm = getValue(WebOptions.wasm);
    // See also: RunCommandBase.webRenderer and TestCommand.webRenderer.
    final webRenderer = WebRendererMode.fromDartDefines(dartDefines, useWasm: useWasm);

    final bool sourceMaps = getValue(WebOptions.sourceMaps);
    final bool webContentHash = getValue(WebOptions.webContentHash);
    if (webContentHash && getValue(WebOptions.enableWasmDeferredLoading)) {
      throwToolExit(
        '"--web-content-hash" does not yet support deferred loading: deferred '
        'module files keep unhashed names and can be served stale from the '
        'browser cache alongside a new entrypoint. Build without '
        '"--enable-wasm-deferred-loading" or without "--web-content-hash".',
      );
    }
    final bool? minifyJs = getValue(WebOptions.minifyJs);
    final bool? minifyWasm = getValue(WebOptions.minifyWasm);
    final bool? deprecatedJsInterop = getValue(WebOptions.deprecatedJsInterop);

    final List<WebCompilerConfig> compilerConfigs;

    if (useWasm) {
      if (webRenderer != WebRendererMode.getDefault(useWasm: true)) {
        throwToolExit(
          'Do not attempt to set a web renderer when using "--${FlutterOptions.kWebWasmFlag}"',
        );
      }
      logger.printBox(title: 'New feature', '''
  WebAssembly compilation is new. Understand the details before deploying to production.
  $kWasmMoreInfo''');

      compilerConfigs = <WebCompilerConfig>[
        WasmCompilerConfig(
          optimizationLevel: optimizationLevel,
          stripWasm: getValue(WebOptions.stripWasm),
          sourceMaps: sourceMaps,
          webContentHash: webContentHash,
          minify: minifyWasm,
          enableWasmDeferredLoading: getValue(WebOptions.enableWasmDeferredLoading),
        ),
        JsCompilerConfig(
          csp: getValue(WebOptions.csp),
          dumpInfo: getValue(WebOptions.dumpInfo),
          minify: minifyJs,
          nativeNullAssertions: getValue(CommonOptions.nativeNullAssertions),
          useFrequencyBasedMinification: !getValue(WebOptions.noFrequencyBasedMinification),
          optimizationLevel: jsOptimizationLevel,
          sourceMaps: sourceMaps,
          webContentHash: webContentHash,
          deprecatedJsInterop: deprecatedJsInterop,
        ),
      ];
    } else {
      compilerConfigs = <WebCompilerConfig>[
        JsCompilerConfig(
          csp: getValue(WebOptions.csp),
          dumpInfo: getValue(WebOptions.dumpInfo),
          minify: minifyJs,
          nativeNullAssertions: getValue(CommonOptions.nativeNullAssertions),
          useFrequencyBasedMinification: !getValue(WebOptions.noFrequencyBasedMinification),
          optimizationLevel: jsOptimizationLevel,
          sourceMaps: sourceMaps,
          webContentHash: webContentHash,
          deprecatedJsInterop: deprecatedJsInterop,
          renderer: webRenderer,
        ),

        if (getValue(WebOptions.wasmDryRun))
          WasmCompilerConfig(
            optimizationLevel: optimizationLevel,
            stripWasm: getValue(WebOptions.stripWasm),
            sourceMaps: sourceMaps,
            webContentHash: webContentHash,
            minify: minifyWasm,
            enableWasmDeferredLoading: getValue(WebOptions.enableWasmDeferredLoading),
            dryRun: true,
            // dart2js already reports deprecated JS interop imports as errors.
            omitDeprecatedJsInteropFindings: deprecatedJsInterop == false,
          ),
      ];
    }

    final BuildInfo buildInfo = await getBuildInfo();
    final String? baseHref = getValue(WebOptions.baseHref);
    final String? staticAssetsUrl = getValue(WebOptions.staticAssetsUrl);
    if (baseHref != null && !(baseHref.startsWith('/') && baseHref.endsWith('/'))) {
      throwToolExit(
        'Received a --base-href value of "$baseHref"\n'
        '--base-href should start and end with /',
      );
    }
    if (staticAssetsUrl != null && !staticAssetsUrl.endsWith('/')) {
      throwToolExit(
        'Received a --static-assets-url value of "$staticAssetsUrl"\n'
        '--static-assets-url should end with /',
      );
    }
    if (!project.web.existsSync()) {
      throwToolExit(
        'This project is not configured for the web.\n'
        'To configure this project for the web, run flutter create . --platforms web',
      );
    }
    final File? indexHtmlFile = resolveWebResourceFile(
      webDirectory: project.web.directory,
      relativePath: 'index.html',
      flavor: buildInfo.flavor,
    );
    if (indexHtmlFile != null) {
      final String indexHtmlPath = context.fs.path.relative(
        indexHtmlFile.path,
        from: project.directory.path,
      );
      final String indexHtmlContent = indexHtmlFile.readAsStringSync();
      if (!indexHtmlContent.contains(kBaseHrefPlaceholder) && baseHref != null) {
        throwToolExit(
          "Couldn't find the placeholder for base href. "
          'Please add `<base href="$kBaseHrefPlaceholder">` to $indexHtmlPath',
        );
      }
      if (webContentHash) {
        final File? bootstrapJsFile = resolveWebResourceFile(
          webDirectory: project.web.directory,
          relativePath: 'flutter_bootstrap.js',
          flavor: buildInfo.flavor,
        );
        _validateIndexHtmlForContentHash(indexHtmlFile, bootstrapJsFile: bootstrapJsFile);
      }
    }
    final String? outputDirectoryPath = getValue(CommonOptions.outputDir);

    final Map<String, String> webDefines = extractWebDefines();

    final webBuilder = WebBuilder(
      analytics: analytics,
      buildSystem: context.buildSystem,
      buildTargets: const BuildTargetsImpl(),
      featureFlags: context.featureFlags,
      toolContext: context.toolContext,
    );
    await webBuilder.buildWeb(
      project,
      targetFile,
      buildInfo,
      compilerConfigs: compilerConfigs,
      baseHref: baseHref,
      staticAssetsUrl: staticAssetsUrl,
      outputDirectoryPath: outputDirectoryPath,
      webDefines: webDefines,
    );
    if (webContentHash) {
      logger.printStatus(
        '\nServing tip: Configure your web host to serve "index.html" and "flutter_bootstrap.js"\n'
        'with "Cache-Control: no-cache" (or revalidation) so browser clients immediately pick up new deployments.\n'
        'Hashed files ("main.dart.<hash>.*" and everything under "assets/") can be served with long-term immutable caching (e.g. "Cache-Control: max-age=31536000, immutable").\n'
        'Other files, including everything under "canvaskit/", are not content-hashed and should not be served with "immutable" caching.\n'
        'See https://docs.flutter.dev/deployment/web#web-content-hashing for caching guidance.',
      );
      _warnOnUnhashedWebAssets(project.web.directory.childDirectory('assets'));
    }
    return FlutterCommandResult.success();
  }

  /// Warns when `web/assets/` contains files.
  ///
  /// Files under `web/` are copied verbatim into the output directory after
  /// `build/web/assets/` is content-hashed, so files in `web/assets/` keep
  /// their original names next to hashed files that are safe to serve with
  /// `immutable` caching.
  void _warnOnUnhashedWebAssets(Directory webAssetsDir) {
    if (!webAssetsDir.existsSync()) {
      return;
    }
    final List<String> relativePaths =
        webAssetsDir
            .listSync(recursive: true)
            .whereType<File>()
            .map(
              (File file) =>
                  webAssetsDir.fileSystem.path.relative(file.path, from: webAssetsDir.path),
            )
            .toList()
          ..sort();
    if (relativePaths.isEmpty) {
      return;
    }
    const maxListed = 5;
    final String listed = relativePaths.take(maxListed).map((String p) => '  $p').join('\n');
    final more = relativePaths.length > maxListed
        ? '\n  ...and ${relativePaths.length - maxListed} more'
        : '';
    logger.printWarning(
      '\nFound ${relativePaths.length} file(s) in "web/assets/":\n'
      '$listed$more\n'
      'With "--web-content-hash", these are copied into "build/web/assets/" without a content hash, '
      'next to hashed files that are safe to serve with "immutable" caching. '
      '"web/assets/" is not the Flutter asset directory: declare app assets in pubspec.yaml '
      'so they are hashed, or move hand-authored web files to another folder under "web/" '
      '(for example, "web/static/") and update any references to them.',
    );
  }

  void _validateIndexHtmlForContentHash(File indexHtmlFile, {File? bootstrapJsFile}) {
    final String indexHtmlPath = context.fs.path.relative(
      indexHtmlFile.path,
      from: context.fs.currentDirectory.path,
    );
    final String indexHtmlContent = indexHtmlFile.readAsStringSync();
    final String uncommentedContent = stripHtmlAndJsComments(indexHtmlContent);
    if (uncommentedContent.contains('main.dart.js') ||
        uncommentedContent.contains('loadEntrypoint')) {
      throwToolExit(
        'Cannot build with "--web-content-hash" because $indexHtmlPath contains '
        'direct references to "main.dart.js" or the deprecated "FlutterLoader.loadEntrypoint" API.\n'
        'Modern Flutter Web applications use the templated "flutter_bootstrap.js" loader script '
        'which automatically resolves content-hashed entrypoints. '
        'Please update $indexHtmlPath or run "flutter create . --platforms web" to migrate.',
      );
    }
    if (!uncommentedContent.contains('flutter_bootstrap.js') &&
        !uncommentedContent.contains('{{flutter_bootstrap_js}}') &&
        !uncommentedContent.contains('{{flutter_build_config}}')) {
      throwToolExit(
        'Cannot build with "--web-content-hash" because $indexHtmlPath does not '
        'reference "flutter_bootstrap.js", "{{flutter_bootstrap_js}}", or "{{flutter_build_config}}".\n'
        'Modern Flutter Web applications use the templated "flutter_bootstrap.js" loader script '
        'which automatically resolves content-hashed entrypoints. '
        'Please update $indexHtmlPath or run "flutter create . --platforms web" to migrate.',
      );
    }
    if (bootstrapJsFile != null) {
      final String bootstrapJsPath = context.fs.path.relative(
        bootstrapJsFile.path,
        from: context.fs.currentDirectory.path,
      );
      final String bootstrapContent = bootstrapJsFile.readAsStringSync();
      final String uncommentedBootstrap = stripHtmlAndJsComments(bootstrapContent);
      if (uncommentedBootstrap.contains('main.dart.js') ||
          uncommentedBootstrap.contains('loadEntrypoint')) {
        throwToolExit(
          'Cannot build with "--web-content-hash" because $bootstrapJsPath contains '
          'direct references to "main.dart.js" or the deprecated "FlutterLoader.loadEntrypoint" API.\n'
          'Please update $bootstrapJsPath to use "{{flutter_build_config}}" and '
          '"_flutter.loader.load()".',
        );
      }
      if (!uncommentedBootstrap.contains('{{flutter_build_config}}')) {
        throwToolExit(
          'Cannot build with "--web-content-hash" because $bootstrapJsPath does not '
          'contain the "{{flutter_build_config}}" placeholder required to inject content-hashed '
          'entrypoint and manifest filenames.',
        );
      }
    }
  }
}
