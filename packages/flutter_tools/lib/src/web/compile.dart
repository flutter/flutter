// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../artifacts.dart';
import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/project_migrator.dart';
import '../base/terminal.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../cache.dart';
import '../compile.dart' show kDdcCanaryFeatures;
import '../features.dart';
import '../flutter_plugins.dart';
import '../platform_plugins.dart';
import '../plugins.dart';
import '../project.dart';
import '../reporting/analytics_provider.dart';
import '../version.dart';
import 'compiler_config.dart';
import 'content_hash.dart';
import 'migrations/scrub_generated_plugin_registrant.dart';

export 'compiler_config.dart';

/// Dependencies required by [WebBuilder].
abstract interface class WebCompileContext
    implements
        AnalyticsProvider,
        ArtifactsProvider,
        BuildSystemProvider,
        BuildTargetsProvider,
        CacheProvider,
        ConfigProvider,
        FeatureFlagsProvider,
        FileSystemProvider,
        FlutterProjectFactoryProvider,
        FlutterVersionProvider,
        LoggerProvider,
        PlatformProvider,
        ProcessManagerProvider,
        TerminalProvider {}

/// Whether the application has web plugins.
const kHasWebPlugins = 'HasWebPlugins';

/// Base href to set in index.html in flutter build command
const kBaseHref = 'baseHref';

/// Static assets url to set in index.html in flutter build command
const kStaticAssetsUrl = 'staticAssetsUrl';

/// The content-hashed base URL for the build's self-hosted CanvasKit assets.
const kLocalCanvasKitBaseUrl = 'localCanvasKitBaseUrl';

/// Prefix for web-define variables stored in [Environment.defines].
const kWebDefinePrefix = 'webDefine:';

class WebBuilder {
  WebBuilder({required this._context});

  final WebCompileContext _context;

  /// Builds the web application using the specified compiler configurations
  /// and generates the necessary web assets in the output directory.
  Future<void> buildWeb(
    FlutterProject flutterProject,
    String target,
    BuildInfo buildInfo, {
    required List<WebCompilerConfig> compilerConfigs,
    String? baseHref,
    String? staticAssetsUrl,
    String? outputDirectoryPath,
    Map<String, String> webDefines = const <String, String>{},
  }) async {
    final WebCompileContext(
      :Analytics analytics,
      :Artifacts artifacts,
      :BuildSystem buildSystem,
      :BuildTargets buildTargets,
      :Cache cache,
      :Config config,
      :FeatureFlags featureFlags,
      :FlutterVersion flutterVersion,
      fs: FileSystem fileSystem,
      :Logger logger,
      :Platform platform,
      :ProcessManager processManager,
      :FlutterProjectFactory projectFactory,
      :Terminal terminal,
    ) = _context;
    final bool hasWebPlugins = (await findPlugins(
      flutterProject,
      logger: logger,
    )).any((Plugin p) => p.platforms.containsKey(WebPlugin.kConfigKey));
    final Directory outputDirectory = outputDirectoryPath == null
        ? fileSystem.directory(
            fileSystem.path.join(
              flutterProject.directory.path,
              getWebBuildDirectory(config: config, fileSystem: fileSystem),
            ),
          )
        : fileSystem.directory(outputDirectoryPath);
    outputDirectory.createSync(recursive: true);

    // The migrators to apply to a Web project.
    final migrators = <ProjectMigrator>[ScrubGeneratedPluginRegistrant(flutterProject.web, logger)];

    final migration = ProjectMigration(migrators);
    await migration.run();

    final String buildSettingsString = _buildEventAnalyticsSettings(configs: compilerConfigs);
    final Status status = logger.startProgress('Compiling $target for the Web...');
    final sw = Stopwatch()..start();
    try {
      final String? localCanvasKitBaseUrl =
          buildInfo.useLocalCanvasKit &&
              compilerConfigs.any((WebCompilerConfig config) => config.webContentHash)
          ? computeCanvasKitContentBaseUrl(
              fileSystem
                  .directory(artifacts.getHostArtifact(HostArtifact.flutterWebSdk))
                  .childDirectory('canvaskit'),
            )
          : null;
      final BuildResult result = await buildSystem.build(
        buildTargets.webServiceWorker(
          fileSystem,
          compilerConfigs,
          analytics,
          artifacts,
          engineRevision: flutterVersion.engineRevision,
        ),
        Environment(
          projectDir: flutterProject.directory,
          outputDir: outputDirectory,
          buildDir: flutterProject.directory
              .childDirectory('.dart_tool')
              .childDirectory('flutter_build'),
          defines: <String, String>{
            kTargetFile: target,
            kHasWebPlugins: hasWebPlugins.toString(),
            kBaseHref: ?baseHref,
            kStaticAssetsUrl: ?staticAssetsUrl,
            kLocalCanvasKitBaseUrl: ?localCanvasKitBaseUrl,
            ...buildInfo.toBuildSystemEnvironment(),
            for (final MapEntry(:key, :value) in webDefines.entries) '$kWebDefinePrefix$key': value,
          },
          packageConfigPath: buildInfo.packageConfigPath,
          artifacts: artifacts,
          fileSystem: fileSystem,
          logger: logger,
          processManager: processManager,
          platform: platform,
          analytics: analytics,
          androidSdkBuilder: null,
          featureFlags: featureFlags,
          projectFactory: projectFactory,
          visualStudio: null,
          xcode: null,
          cacheDir: cache.getRoot(),
          engineVersion: artifacts.usesLocalArtifacts ? null : flutterVersion.engineRevision,
          flutterRootDir: fileSystem.directory(cache.flutterRoot),
          // Web uses a different Dart plugin registry.
          // https://github.com/flutter/flutter/issues/80406
          generateDartPluginRegistry: false,
        ),
      );
      if (!result.success) {
        for (final ExceptionMeasurement measurement in result.exceptions.values) {
          logger.printError(
            'Target ${measurement.target} failed: ${measurement.exception}',
            stackTrace: (measurement.fatal && measurement.exception is! ToolExit)
                ? measurement.stackTrace
                : null,
          );
        }
        _sendFailedBuildAnalytics(
          compilerConfigs: compilerConfigs,
          exceptions: result.exceptions,
          settings: buildSettingsString,
        );
        throwToolExit('Failed to compile application for the Web.');
      }
    } on Exception catch (err) {
      throwToolExit(err.toString());
    } finally {
      status.stop();
    }

    // We don't print a size because the output directory can contain
    // optional files not needed by the user.
    logger.printStatus(
      '${terminal.successMark} '
      'Built ${fileSystem.path.relative(outputDirectory.path)}',
      color: TerminalColor.green,
    );

    analytics.send(
      Event.flutterBuildInfo(label: 'web-compile', buildType: 'web', settings: buildSettingsString),
    );

    final Duration elapsedDuration = sw.elapsed;
    final variableName = compilerConfigs.length > 1 ? 'dual-compile' : 'dart2js';
    analytics.send(
      Event.timing(
        workflow: 'build',
        variableName: variableName,
        elapsedMilliseconds: elapsedDuration.inMilliseconds,
      ),
    );
  }

  void _sendFailedBuildAnalytics({
    required List<WebCompilerConfig> compilerConfigs,
    required Map<String, ExceptionMeasurement> exceptions,
    required String settings,
  }) {
    final bool hasDeprecatedJsInteropFlag = compilerConfigs.any(
      (WebCompilerConfig config) =>
          config is JsCompilerConfig && config.deprecatedJsInterop != null,
    );
    if (!hasDeprecatedJsInteropFlag) {
      return;
    }
    final List<String> failedTargets = <String>{
      for (final ExceptionMeasurement measurement in exceptions.values) measurement.target,
    }.toList()..sort();
    final rawError = failedTargets.isEmpty
        ? 'web-compile-failure'
        : '${failedTargets.join(',')}-failure';
    final error = rawError.length > 100 ? '${rawError.substring(0, 92)}...-fail' : rawError;
    _context.analytics.send(
      Event.flutterBuildInfo(
        label: 'web-compile',
        buildType: 'web',
        settings: settings,
        error: error,
      ),
    );
  }
}

/// Web rendering backend mode.
enum WebRendererMode {
  /// Always uses canvaskit.
  canvaskit,

  /// Always use skwasm.
  skwasm;

  factory WebRendererMode.fromDartDefines(Iterable<String> defines, {required bool useWasm}) {
    if (defines.contains('FLUTTER_WEB_USE_SKIA=false') &&
        defines.contains('FLUTTER_WEB_USE_SKWASM=true')) {
      return skwasm;
    } else if (defines.contains('FLUTTER_WEB_USE_SKIA=true') &&
        defines.contains('FLUTTER_WEB_USE_SKWASM=false')) {
      return canvaskit;
    }
    return getDefault(useWasm: useWasm);
  }

  static WebRendererMode getDefault({required bool useWasm}) {
    return useWasm ? defaultForWasm : defaultForJs;
  }

  static const WebRendererMode defaultForJs = WebRendererMode.canvaskit;
  static const WebRendererMode defaultForWasm = WebRendererMode.skwasm;

  /// Returns [dartDefines] in a way usable from the CLI.
  ///
  /// This is used to start integration tests.
  Iterable<String> get toCliDartDefines =>
      dartDefines.map((String define) => '--dart-define=$define');

  Iterable<String> get dartDefines => switch (this) {
    canvaskit => const <String>{'FLUTTER_WEB_USE_SKIA=true', 'FLUTTER_WEB_USE_SKWASM=false'},
    skwasm => const <String>{'FLUTTER_WEB_USE_SKIA=false', 'FLUTTER_WEB_USE_SKWASM=true'},
  };

  /// Sets the dart defines for the currently selected WebRendererMode
  List<String> updateDartDefines(List<String> inputDefines) {
    final Set<String> dartDefinesSet = inputDefines.toSet();

    dartDefinesSet
      ..removeWhere((String d) {
        return d.startsWith('FLUTTER_WEB_USE_SKIA=') || d.startsWith('FLUTTER_WEB_USE_SKWASM=');
      })
      ..addAll(dartDefines);

    return dartDefinesSet.toList();
  }
}

/// The correct precompiled artifact to use for each build and render mode for stable DDC.
const kDDCStableSdkArtifactMap = <WebRendererMode, HostArtifact>{
  WebRendererMode.canvaskit: HostArtifact.webPrecompiledDDCStableSdk,
};

/// The correct source map artifact to use for each build and render mode for stable DDC.
const kDDCStableSdkSourcemapsArtifactMap = <WebRendererMode, HostArtifact>{
  WebRendererMode.canvaskit: HostArtifact.webPrecompiledDDCStableSdkSourcemaps,
};

/// The correct precompiled artifact to use for each build and render mode for canary DDC.
const kDDCCanarySdkArtifactMap = <WebRendererMode, HostArtifact>{
  WebRendererMode.canvaskit: HostArtifact.webPrecompiledDDCCanarySdk,
};

/// The correct source map artifact to use for each build and render mode for canary DDC.
const kDDCCanarySdkSourcemapsArtifactMap = <WebRendererMode, HostArtifact>{
  WebRendererMode.canvaskit: HostArtifact.webPrecompiledDDCCanarySdkSourcemaps,
};

/// The precompiled DDC SDK artifacts matching [kDdcCanaryFeatures].
const Map<WebRendererMode, HostArtifact> kDDCSdkArtifactMap = kDdcCanaryFeatures
    ? kDDCCanarySdkArtifactMap
    : kDDCStableSdkArtifactMap;

/// The precompiled DDC SDK source map artifacts matching [kDdcCanaryFeatures].
const Map<WebRendererMode, HostArtifact> kDDCSdkSourcemapsArtifactMap = kDdcCanaryFeatures
    ? kDDCCanarySdkSourcemapsArtifactMap
    : kDDCStableSdkSourcemapsArtifactMap;

String _buildEventAnalyticsSettings({required List<WebCompilerConfig> configs}) {
  final values = <String, Object>{};
  final renderers = <String>[];
  final targets = <String>[];
  for (final config in configs) {
    values.addAll(config.buildEventAnalyticsValues);
    renderers.add(config.renderer.name);
    targets.add(config.compileTarget.name);
  }
  values['web-renderer'] = renderers.join(',');
  values['web-target'] = targets.join(',');

  String formatValues(Map<String, Object> entries) {
    final List<String> sortedList =
        entries.entries.map((MapEntry<String, Object> e) => '${e.key}: ${e.value};').toList()
          ..sort();
    return sortedList.join(' ');
  }

  final String result = formatValues(values);
  // GA4 / package:unified_analytics enforces a 100-character limit on event
  // parameter values. Drop `optimizationLevel` if the combined settings
  // exceed the limit.
  if (result.length > 100 && values.remove('optimizationLevel') != null) {
    return formatValues(values);
  }
  return result;
}

/// Sends an [Event.flutterBuildInfo] event for a DDC web compilation when
/// `--[no-]deprecated-js-interop` (`[deprecatedJsInterop]`) was explicitly set.
void sendDdcCompileAnalytics({
  required bool? deprecatedJsInterop,
  required String command,
  required bool succeeded,
  required Analytics analytics,
}) {
  if (deprecatedJsInterop == null) {
    return;
  }
  analytics.send(
    Event.flutterBuildInfo(
      label: 'web-compile',
      buildType: 'web',
      command: command,
      settings: 'deprecatedJsInterop: $deprecatedJsInterop; web-compiler: ddc;',
      error: succeeded ? null : 'ddc-compile-failure',
    ),
  );
}
