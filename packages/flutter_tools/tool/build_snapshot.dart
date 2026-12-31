// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
import 'package:code_assets/code_assets.dart';
import 'package:file/local.dart';
import 'package:hooks/hooks.dart';
import 'package:hooks_runner/hooks_runner.dart';
import 'package:logging/logging.dart';
import 'package:package_config/package_config.dart';
import 'package:path/path.dart' as path;

const String _nativeAssetsDirName = 'flutter_tools_native_assets';

/// Builds the `flutter_tools` app-jit snapshot, running Dart build hooks and
/// embedding any native code assets so `flutter_tools` can depend on packages
/// using native assets.
Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption('snapshot', mandatory: true)
    ..addOption('script', mandatory: true)
    ..addOption('packages', mandatory: true)
    ..addOption('dart', mandatory: true)
    ..addOption('root-package', defaultsTo: 'flutter_tools')
    ..addFlag('no-enable-mirrors');

  final int separatorIndex = arguments.indexOf('--');
  final List<String> ownArgs = separatorIndex == -1
      ? arguments
      : arguments.sublist(0, separatorIndex);
  final List<String> toolArgs = separatorIndex == -1
      ? const <String>[]
      : arguments.sublist(separatorIndex + 1).where((String arg) => arg.isNotEmpty).toList();

  final ArgResults results = parser.parse(ownArgs);
  final String snapshotPath = path.canonicalize(results.option('snapshot')!);
  final String scriptPath = path.canonicalize(results.option('script')!);
  final String packagesPath = path.canonicalize(results.option('packages')!);
  final String dartPath = path.canonicalize(results.option('dart')!);
  final String rootPackage = results.option('root-package')!;
  final bool noEnableMirrors = results.flag('no-enable-mirrors');

  final packagesUri = Uri.file(packagesPath);
  final PackageConfig packageConfig = await loadPackageConfigUri(packagesUri);
  const fileSystem = LocalFileSystem();
  final packageLayout = PackageLayout.fromPackageConfig(
    fileSystem,
    packageConfig,
    packagesUri,
    rootPackage,
    includeDevDependencies: false,
  );

  final logger = Logger('')
    ..level = Level.WARNING
    ..onRecord.listen((LogRecord record) {
      stderr.writeln(record.message);
    });

  final buildRunner = NativeAssetsBuildRunner(
    logger: logger,
    dartExecutable: Uri.file(dartPath),
    fileSystem: fileSystem,
    packageLayout: packageLayout,
  );

  final List<String> hookPackages = await buildRunner.packagesWithBuildHooks();
  if (hookPackages.isEmpty) {
    final int exitCodeValue = await _createAppJitSnapshot(
      dartPath: dartPath,
      snapshotPath: snapshotPath,
      packagesPath: packagesPath,
      entryPointPath: scriptPath,
      noEnableMirrors: noEnableMirrors,
      toolArgs: toolArgs,
    );
    exit(exitCodeValue);
  }

  final OS targetOS = OS.current;
  final Architecture targetArchitecture = Architecture.current;
  final Result<BuildResult, HooksRunnerFailure> buildResult = await buildRunner.build(
    linkingEnabled: false,
    extensions: <ProtocolExtension>[
      CodeAssetExtension(
        targetOS: targetOS,
        targetArchitecture: targetArchitecture,
        linkModePreference: LinkModePreference.dynamic,
        macOS: targetOS == OS.macOS ? MacOSCodeConfig(deploymentVersion: AppleVersion(13)) : null,
      ),
    ],
  );

  if (buildResult.isFailure) {
    stderr.writeln(
      'Error: Building native assets for $rootPackage failed: '
      '${buildResult.failure}',
    );
    exit(1);
  }

  final List<CodeAsset> codeAssets = buildResult.success.encodedAssets
      .where((EncodedAsset asset) => asset.isCodeAsset)
      .map(CodeAsset.fromEncoded)
      .toList();

  if (codeAssets.isEmpty) {
    final int exitCodeValue = await _createAppJitSnapshot(
      dartPath: dartPath,
      snapshotPath: snapshotPath,
      packagesPath: packagesPath,
      entryPointPath: scriptPath,
      noEnableMirrors: noEnableMirrors,
      toolArgs: toolArgs,
    );
    exit(exitCodeValue);
  }

  final String snapshotDir = path.dirname(snapshotPath);
  final assetsDir = Directory(path.join(snapshotDir, _nativeAssetsDirName));
  final assetEntries = <String, List<String>>{};

  for (final asset in codeAssets) {
    switch (asset.linkMode) {
      case DynamicLoadingBundled():
        assetsDir.createSync(recursive: true);
        final Uri sourceUri = asset.file!;
        final String fileName = path.basename(sourceUri.toFilePath());
        final String destPath = path.join(assetsDir.path, fileName);
        final sourceFile = File.fromUri(sourceUri);
        final destFile = File(destPath);
        final bool needsCopy =
            !destFile.existsSync() ||
            destFile.lengthSync() != sourceFile.lengthSync() ||
            destFile.lastModifiedSync().isBefore(sourceFile.lastModifiedSync());
        if (needsCopy) {
          final stagedFile = File('$destPath.$pid.tmp');
          sourceFile.copySync(stagedFile.path);
          if (targetOS == OS.macOS) {
            await _rewriteMacOSInstallNameAndSign(stagedFile.path, fileName);
          }
          try {
            stagedFile.renameSync(destPath);
          } on FileSystemException {
            // On Windows, a running flutter process may hold a handle to the
            // old DLL during `flutter upgrade`; move the old file aside first.
            final backupPath = '$destPath.$pid.old';
            if (destFile.existsSync()) {
              destFile.renameSync(backupPath);
            }
            stagedFile.renameSync(destPath);
          }
        }
        assetEntries[asset.id] = <String>['relative', '$_nativeAssetsDirName/$fileName'];
      case DynamicLoadingSystem(:final Uri uri):
        assetEntries[asset.id] = <String>['system', uri.toFilePath()];
      case LookupInExecutable():
        assetEntries[asset.id] = <String>['executable'];
      case LookupInProcess():
        assetEntries[asset.id] = <String>['process'];
      default:
        stderr.writeln('Error: Unsupported link mode ${asset.linkMode} for ${asset.id}');
        exit(1);
    }
  }

  final Directory tempDir = Directory.systemTemp.createTempSync('flutter_tools_snapshot_');
  // Keep the concatenated dill next to snapshotPath so relative native asset
  // paths resolve identically during the app-jit training run and at runtime.
  final concatenatedDill = File(path.join(snapshotDir, '.flutter_tools_with_assets.$pid.dill'));
  try {
    final targetKey = '${targetOS.name}_${targetArchitecture.name}';
    final nativeAssetsYaml = File(path.join(tempDir.path, 'native_assets.yaml'));
    nativeAssetsYaml.writeAsStringSync(
      jsonEncode(<String, Object>{
        'format-version': <int>[1, 0, 0],
        'native-assets': <String, Object>{targetKey: assetEntries},
      }),
    );

    final String appDillPath = path.join(tempDir.path, 'flutter_tools.dill');
    final compileArgs = <String>[
      'compile',
      'kernel',
      '--verbosity=error',
      '--packages=$packagesPath',
      for (final String arg in toolArgs)
        if (arg.startsWith('-D')) arg,
      '-o',
      appDillPath,
      scriptPath,
    ];
    final ProcessResult kernelResult = await Process.run(dartPath, compileArgs);
    if (kernelResult.exitCode != 0) {
      stderr.write(kernelResult.stdout);
      stderr.write(kernelResult.stderr);
      exit(kernelResult.exitCode);
    }

    final String dartBinDir = path.dirname(dartPath);
    final String dartAotRuntime = path.join(
      dartBinDir,
      Platform.isWindows ? 'dartaotruntime.exe' : 'dartaotruntime',
    );
    final String frontendServerSnapshot = path.join(
      dartBinDir,
      'snapshots',
      'frontend_server_aot.dart.snapshot',
    );
    final String nativeAssetsDillPath = path.join(tempDir.path, 'native_assets.dill');
    final ProcessResult assetsDillResult = await Process.run(dartAotRuntime, <String>[
      frontendServerSnapshot,
      '--native-assets-only',
      '--native-assets=${nativeAssetsYaml.path}',
      '--output-dill=$nativeAssetsDillPath',
    ]);
    if (assetsDillResult.exitCode != 0) {
      stderr.write(assetsDillResult.stdout);
      stderr.write(assetsDillResult.stderr);
      exit(assetsDillResult.exitCode);
    }

    final IOSink sink = concatenatedDill.openWrite();
    try {
      await sink.addStream(File(appDillPath).openRead());
      await sink.addStream(File(nativeAssetsDillPath).openRead());
    } finally {
      await sink.close();
    }

    final int exitCodeValue = await _createAppJitSnapshot(
      dartPath: dartPath,
      snapshotPath: snapshotPath,
      packagesPath: packagesPath,
      entryPointPath: concatenatedDill.path,
      noEnableMirrors: noEnableMirrors,
      toolArgs: toolArgs,
    );
    exit(exitCodeValue);
  } finally {
    if (concatenatedDill.existsSync()) {
      concatenatedDill.deleteSync();
    }
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  }
}

Future<void> _rewriteMacOSInstallNameAndSign(String dylibPath, String fileName) async {
  final ProcessResult idResult = await Process.run('install_name_tool', <String>[
    '-id',
    '@rpath/$fileName',
    dylibPath,
  ]);
  if (idResult.exitCode != 0) {
    stderr.writeln('Error: install_name_tool failed for $dylibPath: ${idResult.stderr}');
    exit(idResult.exitCode);
  }
  final ProcessResult signResult = await Process.run('codesign', <String>[
    '--force',
    '--sign',
    '-',
    dylibPath,
  ]);
  if (signResult.exitCode != 0) {
    stderr.writeln('Error: codesign failed for $dylibPath: ${signResult.stderr}');
    exit(signResult.exitCode);
  }
}

Future<int> _createAppJitSnapshot({
  required String dartPath,
  required String snapshotPath,
  required String packagesPath,
  required String entryPointPath,
  required bool noEnableMirrors,
  required List<String> toolArgs,
}) async {
  final args = <String>[
    '--verbosity=error',
    ...toolArgs,
    '--snapshot=$snapshotPath',
    '--snapshot-kind=app-jit',
    '--packages=$packagesPath',
    if (noEnableMirrors) '--no-enable-mirrors',
    entryPointPath,
  ];
  final ProcessResult result = await Process.run(dartPath, args);
  if (result.exitCode != 0) {
    stderr.write(result.stdout);
    stderr.write(result.stderr);
  }
  return result.exitCode;
}
