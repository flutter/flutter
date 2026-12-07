// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:flutter_tools_extension/flutter_tools_extension.dart';
import 'package:meta/meta.dart';

/// Process runner callback used by [CustomLinuxBuildTarget] to invoke build tools.
typedef LinuxBuildProcessRunner = Future<int> Function(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
  String? workingDirectory,
});

/// Platform-specific [ExtensionArtifact] constants contributed by the Linux extension.
abstract final class LinuxArtifacts {
  /// The directory containing the C++ header files (`flutter_linux`) for the
  /// Flutter Linux embedding, needed to compile the native runner.
  static const ExtensionArtifact linuxHeaders = ExtensionArtifact('linuxHeaders');

  /// The directory containing ephemeral Linux desktop engine libraries (e.g.
  /// `libflutter_linux_gtk.so`) and assets needed to build and run Linux applications.
  static const ExtensionArtifact linuxDesktopPath = ExtensionArtifact('linuxDesktopPath');
}

const String _kLinuxX64Platform = 'linux-x64';
const String _kCustomLinuxOutputSubdir = 'linux_extension/x64';
const String _kBundleDir = 'bundle';
const String _kFlutterAssets = 'flutter_assets';
const String _kLibFlutterLinuxGtk = 'libflutter_linux_gtk.so';
const String _kIcuData = 'icudtl.dat';
const String _kKernelBlob = 'kernel_blob.bin';
const String _kAppDill = 'app.dill';
const String _kGeneratedConfigCmake = 'generated_config.cmake';

/// Top-level Linux build target contributed by the prototype extension.
final class CustomLinuxBuildTarget extends BuildTarget {
  const CustomLinuxBuildTarget({@visibleForTesting this._processRunner = _runProcess})
    : super(
        description: 'A custom Linux build target from prototype extension.',
        outputDir:
            '${BuiltInPlaceholders.outputDir}/$_kCustomLinuxOutputSubdir/${BuiltInPlaceholders.buildMode}',
        targetPlatforms: const <String>{_kLinuxX64Platform},
      );

  final LinuxBuildProcessRunner _processRunner;

  /// Custom build flag to write a build metadata marker file in the output directory.
  static const String bundleMetadataFlag = 'bundle-metadata';

  /// Custom build option to specify a custom bundle label in the metadata marker file.
  static const String bundleLabelOption = 'bundle-label';

  /// Marker filename written when [bundleMetadataFlag] is enabled.
  static const String bundleMetadataFileName = 'build_metadata.txt';

  @override
  String get name => LinuxBuildService.customLinuxBuildTargetName;

  @override
  Set<ExtensionArtifact> get artifacts => const <ExtensionArtifact>{
    LinuxArtifacts.linuxHeaders,
    LinuxArtifacts.linuxDesktopPath,
    BuiltInArtifacts.icuData,
  };

  @override
  List<ExtensionFlag> get flags => const <ExtensionFlag>[
    ExtensionFlag(
      help: 'Whether to write a build metadata file to the output directory.',
      name: bundleMetadataFlag,
    ),
  ];

  @override
  List<ExtensionOption> get options => const <ExtensionOption>[
    ExtensionOption(
      help: 'Optional label written to the build metadata file.',
      name: bundleLabelOption,
      valueHelp: 'label',
    ),
  ];

  @override
  Future<ExtensionBuildResult> build(ExtensionBuildContext context) async {
    final projectDir = Directory.fromUri(context.projectRoot);
    final outputDir = Directory.fromUri(context.outputDir);
    final cmakeFile = File('${projectDir.path}/linux/CMakeLists.txt');
    if (!cmakeFile.existsSync()) {
      throw ToolExtensionException('Missing linux/CMakeLists.txt in ${projectDir.path}.');
    }

    final String flutterRoot = Directory.fromUri(context.flutterRoot).path;

    final String? unpackError = _unpackArtifacts(
      projectRoot: projectDir.path,
      resolvedArtifacts: context.resolvedArtifacts,
    );
    if (unpackError != null) {
      throw ToolExtensionException(unpackError);
    }

    final ephemeralDir = Directory('${projectDir.path}/linux/flutter/ephemeral');
    if (!ephemeralDir.existsSync()) {
      ephemeralDir.createSync(recursive: true);
    }
    final generatedConfigFile = File('${ephemeralDir.path}/$_kGeneratedConfigCmake');
    await generatedConfigFile.writeAsString('''
# Generated code do not commit.
file(TO_CMAKE_PATH "$flutterRoot" FLUTTER_ROOT)
file(TO_CMAKE_PATH "${projectDir.path}" PROJECT_DIR)

set(FLUTTER_VERSION "1.0.0" PARENT_SCOPE)
set(FLUTTER_VERSION_MAJOR 1 PARENT_SCOPE)
set(FLUTTER_VERSION_MINOR 0 PARENT_SCOPE)
set(FLUTTER_VERSION_PATCH 0 PARENT_SCOPE)
set(FLUTTER_VERSION_BUILD 0 PARENT_SCOPE)

# Environment variables to pass to tool_backend.sh
list(APPEND FLUTTER_TOOL_ENVIRONMENT
  "FLUTTER_ROOT=$flutterRoot"
  "PROJECT_DIR=${projectDir.path}"
  "FLUTTER_TARGET=${context.mainPath}"
  "BUILD_MODE=${context.buildMode.cliName}"
)
''');

    if (!outputDir.existsSync()) {
      outputDir.createSync(recursive: true);
    }

    if (context.buildFlags[bundleMetadataFlag] ?? false) {
      final metadataFile = File.fromUri(outputDir.uri.resolve(bundleMetadataFileName));
      await metadataFile.writeAsString(
        'label=${context.buildOptions[bundleLabelOption] ?? ''}\n'
        'flavor=${context.flavor ?? ''}\n'
        'buildMode=${context.buildMode.cliName}\n'
        'targetPlatform=${context.targetPlatform ?? _kLinuxX64Platform}\n',
      );
    }

    // TODO(bkonyi): Route extension build output through the host logger.
    stdout.writeln('Running cmake...');
    final int cmakeExitCode = await _processRunner(
      'cmake',
      <String>[
        '-G',
        'Ninja',
        '-DCMAKE_BUILD_TYPE=${context.buildMode.uppercaseName}',
        '-DFLUTTER_TARGET_PLATFORM=${context.targetPlatform ?? _kLinuxX64Platform}',
        '${projectDir.path}/linux',
      ],
      workingDirectory: outputDir.path,
      environment: const <String, String>{'CC': 'clang', 'CXX': 'clang++'},
    );
    if (cmakeExitCode != 0) {
      throw ToolExtensionException('cmake failed with exit code $cmakeExitCode.');
    }

    // TODO(bkonyi): Route extension build output through the host logger.
    stdout.writeln('Running ninja...');
    final int ninjaExitCode = await _processRunner('ninja', <String>[
      '-C',
      outputDir.path,
      'install',
    ]);
    if (ninjaExitCode != 0) {
      throw ToolExtensionException('ninja failed with exit code $ninjaExitCode.');
    }

    final String? appName = getLinuxCmakeBinaryName(projectDir.uri);
    if (appName == null) {
      throw const ToolExtensionException('Could not find BINARY_NAME in linux/CMakeLists.txt.');
    }
    final bundleDir = Directory('${outputDir.path}/$_kBundleDir');
    return ExtensionBuildResult(
      bundleDirectoryUri: bundleDir.absolute.uri,
      executableUri: customLinuxBundleExecutableUri(
        binaryName: appName,
        outputDir: outputDir.absolute.uri,
      ),
    );
  }
}

/// Assemble-only Linux debug bundle target contributed by the prototype extension.
final class CustomLinuxAssembleOnlyDebug extends AssembleTarget {
  const CustomLinuxAssembleOnlyDebug()
    : super(
        description: 'A custom Linux assemble-only debug target.',
        targetPlatform: _kLinuxX64Platform,
      );

  @override
  String get name => 'custom-linux-assemble-only-debug';

  @override
  List<String> get dependencies => const <String>[
    BuiltInTargets.copyAssets,
    BuiltInTargets.kernelSnapshot,
  ];

  // TODO(bkonyi): Add BuiltInOutputs constants for the outputs of BuiltInTargets.copyAssets and BuiltInTargets.kernelSnapshot.
  @override
  List<ExtensionSource> get inputs => <ExtensionSource>[
    ExtensionSource.pattern('${BuiltInPlaceholders.buildDir}/$_kAppDill'),
    const ExtensionSource.artifact(LinuxArtifacts.linuxHeaders),
    const ExtensionSource.artifact(LinuxArtifacts.linuxDesktopPath),
    const ExtensionSource.artifact(BuiltInArtifacts.icuData),
    ExtensionSource.pattern('${BuiltInPlaceholders.projectDir}/pubspec.yaml'),
  ];

  @override
  List<ExtensionSource> get outputs => <ExtensionSource>[
    ExtensionSource.pattern(
      '${BuiltInPlaceholders.outputDir}/bundle/data/$_kFlutterAssets/$_kKernelBlob',
    ),
    ExtensionSource.pattern('${BuiltInPlaceholders.outputDir}/bundle/lib/$_kLibFlutterLinuxGtk'),
    ExtensionSource.pattern('${BuiltInPlaceholders.outputDir}/bundle/data/$_kIcuData'),
  ];

  @override
  Future<void> build(ExtensionAssembleContext context) async {
    final outputDir = Directory.fromUri(context.outputDir);
    final buildDir = Directory.fromUri(context.buildDir);

    // 1. Copy assets from buildDir if present
    // TODO(bkonyi): Support depfiles on AssembleTarget so copied asset outputs are tracked.
    final srcAssets = Directory('${buildDir.path}/$_kFlutterAssets');
    final destAssets = Directory('${outputDir.path}/bundle/data/$_kFlutterAssets');
    if (srcAssets.existsSync()) {
      _copyDirectory(srcAssets, destAssets);
    }

    // 2. Copy libflutter_linux_gtk.so
    // TODO(bkonyi): Move engine artifact bundling into a separate assemble target.
    final String? desktopPath = context.resolvedArtifacts[LinuxArtifacts.linuxDesktopPath.name];
    if (desktopPath == null) {
      throw const ToolExtensionException('Missing linuxDesktopPath artifact.');
    }
    final srcLib = File('$desktopPath/$_kLibFlutterLinuxGtk');
    if (!srcLib.existsSync()) {
      throw ToolExtensionException('Missing $_kLibFlutterLinuxGtk at ${srcLib.path}.');
    }
    _copyFile(srcLib, File('${outputDir.path}/bundle/lib/$_kLibFlutterLinuxGtk'));

    // 3. Copy icudtl.dat
    final String? icuDataPath = context.resolvedArtifacts[BuiltInArtifacts.icuData.name];
    if (icuDataPath == null) {
      throw const ToolExtensionException('Missing icuData artifact.');
    }
    final srcIcu = File(icuDataPath);
    if (!srcIcu.existsSync()) {
      throw ToolExtensionException('Missing $_kIcuData at ${srcIcu.path}.');
    }
    _copyFile(srcIcu, File('${outputDir.path}/bundle/data/$_kIcuData'));

    // 4. Copy application binary
    final srcApp = File('${buildDir.path}/$_kAppDill');
    if (!srcApp.existsSync()) {
      throw ToolExtensionException('Missing $_kAppDill at ${srcApp.path}.');
    }
    _copyFile(srcApp, File('${outputDir.path}/bundle/data/$_kFlutterAssets/$_kKernelBlob'));
  }
}

/// Parses `BINARY_NAME` from `<projectDirUri>/linux/CMakeLists.txt`, or returns
/// `null` if the file or declaration is absent.
String? getLinuxCmakeBinaryName(Uri projectDirUri) {
  final cmakeFile = File.fromUri(projectDirUri.resolve('linux/CMakeLists.txt'));
  if (!cmakeFile.existsSync()) {
    return null;
  }
  final nameSetPattern = RegExp(r'^\s*set\(BINARY_NAME\s*"(.*)"\s*\)\s*$');
  for (final String line in cmakeFile.readAsLinesSync()) {
    final RegExpMatch? match = nameSetPattern.firstMatch(line);
    if (match != null) {
      final String name = match.group(1)!.trim();
      if (name.isNotEmpty) {
        return name;
      }
    }
  }
  return null;
}

/// Resolves the Linux executable `file:` [Uri] inside a build [outputDir] for
/// [binaryName].
Uri customLinuxBundleExecutableUri({required String binaryName, required Uri outputDir}) {
  final Uri normalizedOutputDir = outputDir.path.endsWith('/')
      ? outputDir
      : outputDir.replace(path: '${outputDir.path}/');
  return normalizedOutputDir.resolveUri(Uri(pathSegments: <String>[_kBundleDir, binaryName]));
}

/// Resolves the expected Linux executable `file:` [Uri] under [buildDirectory]
/// for [buildMode] and [binaryName].
Uri customLinuxExecutableUri({
  required String binaryName,
  required Uri buildDirectory,
  required BuildMode buildMode,
}) {
  return customLinuxBundleExecutableUri(
    binaryName: binaryName,
    outputDir: buildDirectory.resolve('$_kCustomLinuxOutputSubdir/${buildMode.cliName}/'),
  );
}

/// Prototype Linux [BuildService] implementation.
final class LinuxBuildService extends BuildService {
  /// Target name for the prototype Linux build target.
  static const String customLinuxBuildTargetName = 'custom-linux-build';

  @override
  List<BuildTarget> get buildTargets => const <BuildTarget>[CustomLinuxBuildTarget()];

  @override
  List<AssembleTarget> get assembleTargets => const <AssembleTarget>[
    CustomLinuxAssembleOnlyDebug(),
  ];
}

Future<int> _runProcess(
  String executable,
  List<String> arguments, {
  Map<String, String>? environment,
  String? workingDirectory,
}) async {
  final Process process = await Process.start(
    executable,
    arguments,
    environment: environment,
    workingDirectory: workingDirectory,
  );
  final (int exitCode, _, _) = await (
    process.exitCode,
    process.stdout.listen(stdout.add).asFuture<void>(),
    process.stderr.listen(stderr.add).asFuture<void>(),
  ).wait;
  return exitCode;
}

void _copyDirectory(Directory source, Directory destination) {
  if (!destination.existsSync()) {
    destination.createSync(recursive: true);
  }
  for (final FileSystemEntity entity in source.listSync(followLinks: false)) {
    final String name = entity.uri.pathSegments.lastWhere((String e) => e.isNotEmpty);
    if (entity is Directory) {
      _copyDirectory(entity, Directory('${destination.path}/$name'));
    } else if (entity is File) {
      entity.copySync('${destination.path}/$name');
    } else if (entity is Link) {
      final destPath = '${destination.path}/$name';
      if (FileSystemEntity.typeSync(destPath, followLinks: false) !=
          FileSystemEntityType.notFound) {
        Link(destPath).deleteSync();
      }
      Link(destPath).createSync(entity.targetSync());
    }
  }
}

void _copyFile(File source, File destination) {
  if (!destination.parent.existsSync()) {
    destination.parent.createSync(recursive: true);
  }
  source.copySync(destination.path);
}

// TODO(bkonyi): Move unpacking engine artifacts into linux/flutter/ephemeral to an assemble target.
String? _unpackArtifacts({
  required String projectRoot,
  required Map<String, String> resolvedArtifacts,
}) {
  final ephemeralDir = Directory('$projectRoot/linux/flutter/ephemeral');
  if (!ephemeralDir.existsSync()) {
    ephemeralDir.createSync(recursive: true);
  }

  // 1. Unpack linuxDesktopPath (copy libflutter_linux_gtk.so)
  final String? desktopPath = resolvedArtifacts[LinuxArtifacts.linuxDesktopPath.name];
  if (desktopPath == null) {
    return 'Missing ${LinuxArtifacts.linuxDesktopPath.name} artifact.';
  }
  final srcLib = File('$desktopPath/$_kLibFlutterLinuxGtk');
  if (!srcLib.existsSync()) {
    return 'Missing $_kLibFlutterLinuxGtk at ${srcLib.path}.';
  }
  _copyFile(srcLib, File('${ephemeralDir.path}/$_kLibFlutterLinuxGtk'));

  // 2. Unpack linuxHeaders (copy flutter_linux directory contents)
  final String? headersPath = resolvedArtifacts[LinuxArtifacts.linuxHeaders.name];
  if (headersPath == null) {
    return 'Missing ${LinuxArtifacts.linuxHeaders.name} artifact.';
  }
  final srcHeadersDir = Directory(headersPath);
  if (srcHeadersDir.existsSync()) {
    _copyDirectory(srcHeadersDir, Directory('${ephemeralDir.path}/flutter_linux'));
  }

  // 3. Unpack icuData (copy icudtl.dat)
  final String? icuDataPath = resolvedArtifacts[BuiltInArtifacts.icuData.name];
  if (icuDataPath == null) {
    return 'Missing ${BuiltInArtifacts.icuData.name} artifact.';
  }
  final srcIcu = File(icuDataPath);
  if (!srcIcu.existsSync()) {
    return 'Missing $_kIcuData at ${srcIcu.path}.';
  }
  _copyFile(srcIcu, File('${ephemeralDir.path}/$_kIcuData'));
  return null;
}
