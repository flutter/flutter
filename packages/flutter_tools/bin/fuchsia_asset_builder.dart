// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart';
import 'package:flutter_tools/src/asset.dart' hide defaultManifestPath;
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/exit.dart';
import 'package:flutter_tools/src/base/file_system.dart' as libfs;
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/depfile.dart';
import 'package:flutter_tools/src/bundle.dart';
import 'package:flutter_tools/src/bundle_builder.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/context/tool_dependencies.dart';
import 'package:flutter_tools/src/dart/package_map.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:unified_analytics/unified_analytics.dart';

const _kOptionPackages = 'packages';
const _kOptionAsset = 'asset-dir';
const _kOptionManifest = 'manifest';
const _kOptionAssetManifestOut = 'asset-manifest-out';
const _kOptionComponentName = 'component-name';
const _kOptionDepfile = 'depfile';
const _kRequiredOptions = <String>[
  _kOptionPackages,
  _kOptionAsset,
  _kOptionAssetManifestOut,
  _kOptionComponentName,
];

/// Dependencies required by the Fuchsia asset builder.
abstract interface class FuchsiaAssetBuilderContext
    implements libfs.FileSystemProvider, LoggerProvider, ToolContextProvider {}

/// Entry-point dependency wrapper exposing [ToolDependencies] as a
/// [FuchsiaAssetBuilderContext].
class _FuchsiaAssetBuilderDependencies extends ToolDependencies
    implements FuchsiaAssetBuilderContext {
  _FuchsiaAssetBuilderDependencies(super.other) : super.from();
}

Future<void> main(List<String> args) async {
  final ToolDependencies toolDeps = await ToolDependencies.bootstrap(
    analytics: const NoOpAnalytics(),
    templateRenderer: const MustacheTemplateRenderer(),
  );
  await run(args, context: _FuchsiaAssetBuilderDependencies(toolDeps));
}

Future<void> writeAssetFile(libfs.File outputFile, AssetBundleEntry asset) async {
  outputFile.createSync(recursive: true);
  final List<int> data = await asset.contentsAsBytes();
  outputFile.writeAsBytesSync(data);
}

Future<void> run(List<String> args, {required FuchsiaAssetBuilderContext context}) async {
  final FuchsiaAssetBuilderContext(:libfs.FileSystem fs, :Logger logger) = context;
  final parser = ArgParser()
    ..addOption(_kOptionPackages, help: 'The .dart_tool/package_config file')
    ..addOption(_kOptionAsset, help: 'The directory where to put temporary files')
    ..addOption(_kOptionManifest, help: 'The manifest file')
    ..addOption(_kOptionAssetManifestOut)
    ..addOption(_kOptionComponentName)
    ..addOption(_kOptionDepfile);
  final ArgResults argResults = parser.parse(args);
  if (_kRequiredOptions.any((String option) => !argResults.options.contains(option))) {
    logger.printError('Missing option! All options must be specified.');
    exit(1);
  }
  final assetDir = argResults[_kOptionAsset] as String;
  final AssetBundle? assets = await buildAssets(
    manifestPath: argResults[_kOptionManifest] as String? ?? defaultManifestPath,
    packageConfigPath:
        argResults[_kOptionPackages] as String? ??
        findPackageConfigFileOrDefault(fs.currentDirectory).path,
    targetPlatform: TargetPlatform.fuchsia_arm64, // This is not arch specific.
    toolContext: context.toolContext,
  );

  if (assets == null) {
    throwToolExit('Unable to find assets.', exitCode: 1);
  }

  final calls = <Future<void>>[];
  assets.entries.forEach((String fileName, AssetBundleEntry entry) {
    final libfs.File outputFile = fs.file(fs.path.join(assetDir, fileName));
    calls.add(writeAssetFile(outputFile, entry));
  });
  await Future.wait<void>(calls);

  final outputMan = argResults[_kOptionAssetManifestOut] as String;
  await writeFuchsiaManifest(
    assets,
    argResults[_kOptionAsset] as String,
    outputMan,
    argResults[_kOptionComponentName] as String,
    fs: fs,
  );

  final depfilePath = argResults[_kOptionDepfile] as String?;
  if (depfilePath != null) {
    await writeDepfile(assets, outputMan, depfilePath, fs: fs, logger: logger);
  }
}

Future<void> writeDepfile(
  AssetBundle assets,
  String outputManifest,
  String depfilePath, {
  required libfs.FileSystem fs,
  required Logger logger,
}) async {
  final depfileContent = Depfile(assets.inputFiles, <libfs.File>[fs.file(outputManifest)]);
  final depfileService = DepfileService(fileSystem: fs, logger: logger);

  final libfs.File depfile = fs.file(depfilePath);
  await depfile.create(recursive: true);
  depfileService.writeToFile(depfileContent, depfile);
}

Future<void> writeFuchsiaManifest(
  AssetBundle assets,
  String outputBase,
  String fileDest,
  String componentName, {
  required libfs.FileSystem fs,
}) async {
  final libfs.File destFile = fs.file(fileDest);
  await destFile.create(recursive: true);
  final libfs.IOSink outFile = destFile.openWrite();

  for (final String path in assets.entries.keys) {
    outFile.write('data/$componentName/$path=$outputBase/$path\n');
  }
  await outFile.flush();
  await outFile.close();
}
