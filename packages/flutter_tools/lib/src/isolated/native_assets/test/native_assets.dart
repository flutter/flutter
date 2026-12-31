// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Logic for native assets shared between all host OSes.

import 'package:code_assets/code_assets.dart' show OS;
import 'package:package_config/package_config_types.dart';
import 'package:process/process.dart';

import '../../../base/config.dart';
import '../../../base/file_system.dart';
import '../../../base/logger.dart';
import '../../../base/platform.dart';
import '../../../build_info.dart';
import '../../../cache.dart';
import '../../../features.dart';
import '../../../native_assets.dart';
import '../../../project.dart';
import '../dart_hook_result.dart';
import '../native_assets.dart';

const _nativeAssetsJsonFileName = 'flutter_test_native_assets.json';
const _pubspecYamlFileName = 'pubspec.yaml';

/// Builds native assets for `flutter test` targets on the host platform.
class TestCompilerNativeAssetsBuilderImpl implements TestCompilerNativeAssetsBuilder {
  const TestCompilerNativeAssetsBuilderImpl();

  @override
  Future<Uri?> build(
    BuildInfo buildInfo, {
    required TestCompilerNativeAssetsContext context,
  }) async => (await buildWithHookResult(buildInfo, context: context)).nativeAssetsManifest;

  @override
  Future<TestCompilerNativeAssetsBuildResult> buildWithHookResult(
    BuildInfo buildInfo, {
    required TestCompilerNativeAssetsContext context,
  }) => testCompilerBuildNativeAssets(buildInfo, context: context);

  @override
  String windowsBuildDirectory(FlutterProject project, {required Config config}) {
    final String buildDir = getBuildDirectory(config, project.directory.fileSystem);
    return project.directory.uri.resolve('$buildDir/native_assets/windows/').toFilePath();
  }
}

/// Builds native assets for `flutter test` execution using [buildInfo].
///
/// Resolves the target package name for the current project and executes build
/// and install hooks for the host test platform ([TargetPlatform.tester]),
/// writing the generated manifest to
/// `build/native_assets/flutter_test_native_assets.json`.
///
/// Returns the [TestCompilerNativeAssetsBuildResult] containing the [Uri] to the
/// generated `flutter_test_native_assets.json` file and hook output, or `null`
/// fields if native assets are disabled, unsupported on the host OS, or no
/// package can be resolved.
Future<TestCompilerNativeAssetsBuildResult> testCompilerBuildNativeAssets(
  BuildInfo buildInfo, {
  required TestCompilerNativeAssetsContext context,
}) async {
  final BuildInfo(
    :bool buildNativeAssets,
    :BuildMode mode,
    :PackageConfig packageConfig,
    :String packageConfigPath,
  ) = buildInfo;
  if (!buildNativeAssets) {
    return (nativeAssetsManifest: null, flutterHookResult: null);
  }
  final TestCompilerNativeAssetsContext(
    :Cache cache,
    :Config config,
    :FeatureFlags featureFlags,
    fs: FileSystem fileSystem,
    :Logger logger,
    :Platform platform,
    :ProcessManager processManager,
    :FlutterProjectFactory projectFactory,
  ) = context;
  final FlutterProject project = projectFactory.fromDirectory(fileSystem.currentDirectory);
  final Uri projectUri = project.directory.uri;
  final String? runPackageName = findRunPackageName(
    fileSystem: project.directory.fileSystem,
    packageConfig: packageConfig,
    projectUri: projectUri,
    manifestAppName: project.manifest.appName,
  );
  if (runPackageName == null) {
    logger.printWarning(
      'Could not determine run package name for native assets testing '
      '(projectUri: $projectUri, packageConfigPath: $packageConfigPath).',
    );
    return (nativeAssetsManifest: null, flutterHookResult: null);
  }
  final String pubspecPath = Uri.file(packageConfigPath)
      .resolve('../$_pubspecYamlFileName')
      .toFilePath();
  final FlutterNativeAssetsBuildRunner buildRunner = FlutterNativeAssetsBuildRunnerImpl(
    packageConfigPath,
    packageConfig,
    fileSystem,
    logger,
    platform,
    processManager,
    runPackageName,
    pubspecPath,
    flutterRoot: cache.flutterRoot,
    includeDevDependencies: true,
  );

  if (!platform.isMacOS && !platform.isLinux && !platform.isWindows) {
    await ensureNoNativeAssetsOrOsIsSupported(
      projectUri,
      platform.operatingSystem,
      fileSystem,
      buildRunner,
      logger: logger,
    );
    return (nativeAssetsManifest: null, flutterHookResult: null);
  }

  // Only `flutter test` uses the
  // `build/native_assets/flutter_test_native_assets.json` file which uses
  // absolute paths to the shared libraries.
  final OS targetOS = getNativeOSFromTargetPlatform(TargetPlatform.tester);
  final String buildDir = getBuildDirectory(config, fileSystem);
  final String osName = targetOS.name;
  final Uri nativeAssetsDirUri = projectUri.resolve('$buildDir/native_assets/');
  final Uri buildUri = nativeAssetsDirUri.resolve('$osName/');
  final Uri nativeAssetsFileUri = nativeAssetsDirUri.resolve(_nativeAssetsJsonFileName);

  final environmentDefines = <String, String>{kBuildMode: mode.cliName};

  // First perform the dart build.
  final DartHooksResult dartHookResult = await runFlutterSpecificHooks(
    environmentDefines: environmentDefines,
    buildRunner: buildRunner,
    targetPlatform: TargetPlatform.tester,
    projectUri: projectUri,
    fileSystem: fileSystem,
    featureFlags: featureFlags,
    logger: logger,
    buildCodeAssets: const BuildCodeAssetsOptions(
      // We're in tests, so there is no app build directory
      appBuildDirectory: null,
    ),
    buildDataAssets: true,
    recordedUsesFile: null,
    visualStudio: platform.isWindows ? context.visualStudio : null,
  );

  // Then "install" the code assets so they can be used at runtime.
  await installCodeAssets(
    dartHookResult: dartHookResult,
    environmentDefines: environmentDefines,
    targetPlatform: TargetPlatform.tester,
    projectUri: projectUri,
    fileSystem: fileSystem,
    logger: logger,
    processManager: processManager,
    nativeAssetsFileUri: nativeAssetsFileUri,
    targetUri: buildUri,
  );
  assert(fileSystem.file(nativeAssetsFileUri).existsSync());

  return (
    nativeAssetsManifest: nativeAssetsFileUri,
    flutterHookResult: dartHookResult.asFlutterResult,
  );
}
