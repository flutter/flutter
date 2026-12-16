// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools_core/flutter_tools_core.dart' show ExtensionShaderTarget;
import 'package:pool/pool.dart';

import '../../artifacts.dart';
import '../../asset.dart';
import '../../base/common.dart';
import '../../base/file_system.dart';
import '../../build_info.dart';
import '../../dart/package_map.dart';
import '../../devfs.dart';
import '../../flutter_manifest.dart';
import '../../isolated/native_assets/dart_hook_result.dart';
import '../../project.dart';
import '../build_system.dart';
import '../depfile.dart';
import '../exceptions.dart';
import '../tools/asset_transformer.dart';
import '../tools/shader_compiler.dart';
import 'common.dart';
import 'icon_tree_shaker.dart';
import 'native_assets.dart';

TargetPlatform _resolveCopyAssetsTargetPlatform(Environment environment) {
  final String? targetPlatformDefine = environment.defines[kTargetPlatform];
  if (targetPlatformDefine != null && targetPlatformDefine.isNotEmpty) {
    try {
      return TargetPlatform.fromName(targetPlatformDefine);
    } on Exception {
      // Fall through to kExtensionTargetOs or TargetPlatform.unsupported for
      // custom extension target platform names.
    }
  }
  final String? extensionTargetOs = environment.defines[kExtensionTargetOs];
  if (extensionTargetOs != null && extensionTargetOs.isNotEmpty) {
    return switch (extensionTargetOs) {
      'android' => TargetPlatform.android,
      'fuchsia' => TargetPlatform.fuchsia_arm64,
      'ios' => TargetPlatform.ios,
      'linux' => TargetPlatform.linux_x64,
      'macos' => TargetPlatform.darwin,
      'tester' || 'flutter-tester' => TargetPlatform.tester,
      'web' => TargetPlatform.web_javascript,
      'windows' => TargetPlatform.windows_x64,
      _ => TargetPlatform.unsupported,
    };
  }
  if (targetPlatformDefine != null && targetPlatformDefine.isNotEmpty) {
    return TargetPlatform.unsupported;
  }
  return TargetPlatform.android;
}

/// A helper function to copy an asset bundle into an [environment]'s output
/// directory.
///
/// Throws [Exception] if [AssetBundle.build] returns a non-zero exit code.
///
/// [additionalContent] may contain additional DevFS entries that will be
/// included in the final bundle, but not the AssetManifest.bin file.
///
/// Returns a [Depfile] containing all assets used in the build.
Future<Depfile> copyAssets(
  Environment environment,
  Directory outputDirectory, {
  required DartHooksResult dartHookResult,
  Map<String, DevFSContent> additionalContent = const <String, DevFSContent>{},
  required TargetPlatform targetPlatform,
  required BuildMode buildMode,
  List<File> additionalInputs = const <File>[],
  List<String>? recordedUsesFileNames,
  String? flavor,
  Set<ExtensionShaderTarget>? shaderTargets,
}) async {
  final String? extensionTargetOs = environment.defines[kExtensionTargetOs];
  final Set<ExtensionShaderTarget>? resolvedShaderTargets =
      shaderTargets ??
      parseExtensionShaderTargets(environment.defines[kExtensionShaderTargets]) ??
      (extensionTargetOs != null && extensionTargetOs.isNotEmpty
          ? defaultExtensionShaderTargetsForOs(extensionTargetOs)
          : null);
  final File pubspecFile = environment.projectDir.childFile('pubspec.yaml');
  final FlutterProject flutterProject;
  try {
    flutterProject = environment.projectFactory.fromDirectory(environment.projectDir);
  } on Exception catch (e) {
    environment.logger.printStatus('Error detected in pubspec.yaml:', emphasis: true);
    environment.logger.printError('$e');
    throw Exception('Failed to bundle asset files.');
  }
  // Only the default asset bundle style is supported in assemble.
  final AssetBundle assetBundle = AssetBundleFactory.defaultInstance(
    logger: environment.logger,
    fileSystem: environment.fileSystem,
    flutterRoot: environment.flutterRootDir.path,
    platform: environment.platform,
    splitDeferredAssets: buildMode != BuildMode.debug && buildMode != BuildMode.jitRelease,
  ).createBundle();
  final int resultCode = switch (assetBundle) {
    final ManifestAssetBundle manifestBundle => await manifestBundle.build(
      flutterHookResult: dartHookResult.asFlutterResult,
      flutterProject: flutterProject,
      manifestPath: pubspecFile.path,
      packageConfigPath: findPackageConfigFileOrDefault(environment.projectDir).path,
      deferredComponentsEnabled: environment.defines[kDeferredComponents] == 'true',
      targetPlatform: targetPlatform,
      flavor: flavor,
    ),
    _ => await assetBundle.build(
      flutterHookResult: dartHookResult.asFlutterResult,
      manifestPath: pubspecFile.path,
      packageConfigPath: findPackageConfigFileOrDefault(environment.projectDir).path,
      deferredComponentsEnabled: environment.defines[kDeferredComponents] == 'true',
      targetPlatform: targetPlatform,
      flavor: flavor,
    ),
  };
  if (resultCode != 0) {
    throw Exception('Failed to bundle asset files.');
  }
  final copyFilesPool = Pool(kMaxOpenFiles);
  final transformPool = Pool(
    (environment.platform.numberOfProcessors ~/ 2).clamp(1, kMaxOpenFiles),
  );
  final inputs = <File>[
    // An asset manifest with no assets would have zero inputs if not
    // for this pubspec file.
    pubspecFile,
    ...additionalInputs,
    // ManifestAssetBundle records pubspec.yaml paths for packages in
    // package_config.json even when no pubspec.yaml exists on disk, and
    // missing files in a depfile force CopyAssets to rerun on every build.
    for (final File file in assetBundle.inputFiles)
      if (file.existsSync()) file,
  ];
  final outputs = <File>[];

  final iconTreeShaker = IconTreeShaker(
    environment,
    assetBundle.entries[kFontManifestJson]?.content as DevFSStringContent?,
    processManager: environment.processManager,
    logger: environment.logger,
    fileSystem: environment.fileSystem,
    artifacts: environment.artifacts,
    targetPlatform: targetPlatform,
    recordedUsesFileNames: recordedUsesFileNames,
  );
  final shaderCompiler = ShaderCompiler(
    processManager: environment.processManager,
    logger: environment.logger,
    fileSystem: environment.fileSystem,
    artifacts: environment.artifacts,
    platform: environment.platform,
  );
  final assetTransformer = AssetTransformer(
    processManager: environment.processManager,
    fileSystem: environment.fileSystem,
    dartBinaryPath: environment.artifacts.getArtifactPath(Artifact.engineDartBinary),
    buildMode: buildMode,
  );

  final assetEntries = <String, AssetBundleEntry>{
    ...assetBundle.entries,
    ...additionalContent.map((String key, DevFSContent value) {
      return MapEntry<String, AssetBundleEntry>(
        key,
        AssetBundleEntry(
          value,
          kind: AssetKind.regular,
          transformers: const <AssetTransformerEntry>[],
        ),
      );
    }),
  };

  // Suppress IconTreeShaker summary messages
  final quiet = environment.defines[kBuildSwiftPackage] == 'true';

  await Future.wait<void>(
    assetEntries.entries.map<Future<void>>((MapEntry<String, AssetBundleEntry> entry) async {
      final PoolResource copyResource = await copyFilesPool.request();
      PoolResource? transformResource;

      try {
        // This will result in strange looking files, for example files with `/`
        // on Windows or files that end up getting URI encoded such as `#.ext`
        // to `%23.ext`. However, we have to keep it this way since the
        // platform channels in the framework will URI encode these values,
        // and the native APIs will look for files this way.
        final File file = environment.fileSystem.file(
          environment.fileSystem.path.join(outputDirectory.path, entry.key),
        );
        outputs.add(file);
        file.parent.createSync(recursive: true);
        final DevFSContent content = entry.value.content;
        if (content is DevFSFileContent && content.file is File) {
          inputs.add(content.file as File);
          var doCopy = true;
          switch (entry.value.kind) {
            case AssetKind.regular:
              if (entry.value.transformers.isNotEmpty) {
                transformResource = await transformPool.request();
                final AssetTransformationResult result = await assetTransformer.transformAsset(
                  asset: content.file as File,
                  outputPath: file.path,
                  workingDirectory: environment.projectDir.path,
                  transformerEntries: entry.value.transformers,
                  logger: environment.logger,
                );
                doCopy = false;
                if (result.failure != null) {
                  throwToolExit(
                    'User-defined transformation of asset "${entry.key}" failed.\n'
                    '${result.failure!.message}',
                  );
                }
                inputs.addAll(result.dependencies);
              }
            case AssetKind.font:
              doCopy = !await iconTreeShaker.subsetFont(
                input: content.file as File,
                outputPath: file.path,
                relativePath: entry.key,
                quiet: quiet,
              );
            case AssetKind.shader:
              var inputToCompiler = content.file as File;
              if (entry.value.transformers.isNotEmpty) {
                transformResource = await transformPool.request();
                final transformedShaderSourcePath = '${file.path}.transformed';
                final AssetTransformationResult result = await assetTransformer.transformAsset(
                  asset: inputToCompiler,
                  outputPath: transformedShaderSourcePath,
                  workingDirectory: environment.projectDir.path,
                  transformerEntries: entry.value.transformers,
                  logger: environment.logger,
                );
                if (result.failure != null) {
                  throwToolExit(
                    'User-defined transformation of shader "${entry.key}" failed.\n'
                    '${result.failure!.message}',
                  );
                }
                inputs.addAll(result.dependencies);
                inputToCompiler = environment.fileSystem.file(transformedShaderSourcePath);
              }

              try {
                doCopy = !await shaderCompiler.compileShader(
                  input: inputToCompiler,
                  outputPath: file.path,
                  targetPlatform: targetPlatform,
                  shaderTargets: resolvedShaderTargets,
                );
              } on ShaderCompilerException catch (e) {
                final String? stderr = e.stderr?.trim();
                final String message = stderr != null && stderr.isNotEmpty
                    ? '${e.message}\n$stderr'
                    : e.message;
                throwToolExit(message);
              }
          }
          if (doCopy) {
            await (content.file as File).copy(file.path);
          }
        } else {
          await file.writeAsBytes(await entry.value.content.contentsAsBytes());
        }
      } finally {
        copyResource.release();
        transformResource?.release();
      }
    }),
  );

  // Copy deferred components assets only for release or profile builds.
  // The assets are included in assetBundle.entries as a normal asset when
  // building as debug.
  if (environment.defines[kDeferredComponents] == 'true') {
    await Future.wait<void>(
      assetBundle.deferredComponentsEntries.entries.map<Future<void>>((
        MapEntry<String, Map<String, AssetBundleEntry>> componentEntries,
      ) async {
        final Directory componentOutputDir = flutterProject.buildDirectory
            .childDirectory(componentEntries.key)
            .childDirectory('intermediates')
            .childDirectory('flutter');
        await Future.wait<void>(
          componentEntries.value.entries.map<Future<void>>((
            MapEntry<String, AssetBundleEntry> entry,
          ) async {
            final PoolResource resource = await copyFilesPool.request();
            try {
              // This will result in strange looking files, for example files with `/`
              // on Windows or files that end up getting URI encoded such as `#.ext`
              // to `%23.ext`. However, we have to keep it this way since the
              // platform channels in the framework will URI encode these values,
              // and the native APIs will look for files this way.

              // If deferred components are disabled, then copy assets to regular location.
              final File file = environment.defines[kDeferredComponents] == 'true'
                  ? environment.fileSystem.file(
                      environment.fileSystem.path.join(
                        componentOutputDir.path,
                        buildMode.cliName,
                        'deferred_assets',
                        'flutter_assets',
                        entry.key,
                      ),
                    )
                  : environment.fileSystem.file(
                      environment.fileSystem.path.join(outputDirectory.path, entry.key),
                    );
              outputs.add(file);
              file.parent.createSync(recursive: true);
              final DevFSContent content = entry.value.content;
              if (content is DevFSFileContent && content.file is File) {
                inputs.add(content.file as File);
                if (!await iconTreeShaker.subsetFont(
                  input: content.file as File,
                  outputPath: file.path,
                  relativePath: entry.key,
                  quiet: quiet,
                )) {
                  await (content.file as File).copy(file.path);
                }
              } else {
                await file.writeAsBytes(await entry.value.contentsAsBytes());
              }
            } finally {
              resource.release();
            }
          }),
        );
      }),
    );
  }
  final seenInputPaths = <String>{};
  final depfileInputs = <File>[
    for (final File file in inputs.followedBy(assetBundle.additionalDependencies))
      if (seenInputPaths.add(environment.fileSystem.path.canonicalize(file.path))) file,
  ];
  return Depfile(depfileInputs, outputs);
}

/// Copy the assets defined in the flutter manifest into a build directory.
class CopyAssets extends Target {
  const CopyAssets();

  @override
  String get name => 'copy_assets';

  @override
  List<Target> get dependencies => const <Target>[LinkHooks(), KernelSnapshot()];

  @override
  List<Source> get inputs => const <Source>[
    Source.pattern(
      '{FLUTTER_ROOT}/packages/flutter_tools/lib/src/build_system/targets/assets.dart',
    ),
    Source.pattern('{BUILD_DIR}/${LinkHooks.resultFilename}'),
    ...IconTreeShaker.inputs,
    ...ShaderCompiler.inputs,
  ];

  @override
  List<Source> get outputs => const <Source>[];

  @override
  List<String> get depfiles => const <String>['flutter_assets.d'];

  @override
  Future<void> build(Environment environment, {TargetPlatform? targetPlatform}) async {
    final String? buildModeEnvironment = environment.defines[kBuildMode];
    if (buildModeEnvironment == null) {
      throw MissingDefineException(kBuildMode, name);
    }
    final buildMode = BuildMode.fromCliName(buildModeEnvironment);
    final Directory output = environment.buildDir.childDirectory('flutter_assets');
    output.createSync(recursive: true);
    final DartHooksResult dartHookResult = await LinkHooks.loadHookResult(environment);
    final TargetPlatform resolvedTargetPlatform =
        targetPlatform ?? _resolveCopyAssetsTargetPlatform(environment);
    final Depfile depfile = await copyAssets(
      environment,
      output,
      dartHookResult: dartHookResult,
      targetPlatform: resolvedTargetPlatform,
      buildMode: buildMode,
      flavor: environment.defines[kFlavor],
    );
    environment.depFileService.writeToFile(
      depfile,
      environment.buildDir.childFile('flutter_assets.d'),
    );
  }
}
