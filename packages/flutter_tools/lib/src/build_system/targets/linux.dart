// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../../artifacts.dart';
import '../../base/file_system.dart';
import '../../base/logger.dart';
import '../../build_info.dart';
import '../../convert.dart';
import '../../devfs.dart';
import '../../isolated/native_assets/dart_hook_result.dart';
import '../../project.dart';
import '../build_system.dart';
import '../depfile.dart';
import '../exceptions.dart';
import 'assets.dart';
import 'common.dart';
import 'desktop.dart';
import 'icon_tree_shaker.dart';
import 'native_assets.dart';

const _kLinuxGtk3Artifact = 'libflutter_linux_gtk.so';
const _kLinuxGtk4Artifact = 'libflutter_linux_gtk4.so';

/// Select the artifact to unpack based on the project's GTK variant.
/// Defaults to gtk3 for compatibility.
String _linuxArtifactForGtkVariant(String? gtkVariant) {
  switch (gtkVariant) {
    case 'gtk3':
      return _kLinuxGtk3Artifact;
    case 'gtk4':
      return _kLinuxGtk4Artifact;
    default:
      return _kLinuxGtk3Artifact;
  }
}

const _kLinuxDepfile = 'linux_engine_sources.d';

/// Copies the Linux desktop embedding files to the copy directory.
class UnpackLinux extends Target {
  const UnpackLinux(this.targetPlatform);

  final TargetPlatform targetPlatform;

  @override
  String get name => 'unpack_linux';

  @override
  List<Source> get inputs => const <Source>[
    Source.pattern('{FLUTTER_ROOT}/packages/flutter_tools/lib/src/build_system/targets/linux.dart'),
  ];

  @override
  List<Source> get outputs => const <Source>[];

  @override
  List<String> get depfiles => const <String>[_kLinuxDepfile];

  @override
  List<Target> get dependencies => <Target>[];

  @override
  Future<void> build(Environment environment) async {
    final String? buildModeEnvironment = environment.defines[kBuildMode];
    if (buildModeEnvironment == null) {
      throw MissingDefineException(kBuildMode, name);
    }
    final buildMode = BuildMode.fromCliName(buildModeEnvironment);
    final String engineSourcePath = environment.artifacts.getArtifactPath(
      Artifact.linuxDesktopPath,
      mode: buildMode,
      platform: targetPlatform,
    );
    final String headersPath = environment.artifacts.getArtifactPath(
      Artifact.linuxHeaders,
      mode: buildMode,
      platform: targetPlatform,
    );
    final Directory outputDirectory = environment.fileSystem.directory(
      environment.fileSystem.path.join(
        environment.projectDir.path,
        'linux',
        'flutter',
        'ephemeral',
      ),
    );
    // Determine which artifact(s) to unpack based on the project's GTK variant.
    final String? linuxGtkVariant = environment.defines['FLUTTER_LINUX_GTK'];

    final Depfile depfile = unpackDesktopArtifacts(
      fileSystem: environment.fileSystem,
      engineSourcePath: engineSourcePath,
      outputDirectory: outputDirectory,
      artifacts: <String>[
        _linuxArtifactForGtkVariant(linuxGtkVariant),
        if (buildMode == BuildMode.profile) 'libvmservice_snapshot.so',
      ],
      clientSourcePaths: <String>[headersPath],
      icuDataPath: environment.artifacts.getArtifactPath(
        Artifact.icuData,
        platform: targetPlatform,
      ),
    );
    environment.depFileService.writeToFile(depfile, environment.buildDir.childFile(_kLinuxDepfile));
  }
}

/// Creates a bundle for the Linux desktop target.
abstract class BundleLinuxAssets extends Target {
  const BundleLinuxAssets(this.targetPlatform);

  final TargetPlatform targetPlatform;

  @override
  List<Target> get dependencies => <Target>[
    const LinkHooks(),
    const KernelSnapshot(),
    const InstallCodeAssets(),
    UnpackLinux(targetPlatform),
  ];

  @override
  List<Source> get inputs => const <Source>[
    Source.pattern('{FLUTTER_ROOT}/packages/flutter_tools/lib/src/build_system/targets/linux.dart'),
    Source.pattern('{PROJECT_DIR}/pubspec.yaml'),
    Source.pattern('{BUILD_DIR}/${LinkHooks.resultFilename}'),
    ...IconTreeShaker.inputs,
  ];

  @override
  List<String> get depfiles => const <String>['flutter_assets.d'];

  @override
  Future<void> build(Environment environment) async {
    final String? buildModeEnvironment = environment.defines[kBuildMode];
    if (buildModeEnvironment == null) {
      throw MissingDefineException(kBuildMode, 'bundle_linux_assets');
    }
    final buildMode = BuildMode.fromCliName(buildModeEnvironment);
    final Directory outputDirectory = environment.outputDir.childDirectory('flutter_assets');
    if (!outputDirectory.existsSync()) {
      outputDirectory.createSync();
    }

    // Only copy the kernel blob and vmservice in debug mode.
    if (buildMode == BuildMode.debug) {
      environment.buildDir
          .childFile('app.dill')
          .copySync(outputDirectory.childFile('kernel_blob.bin').path);

      final String vmserviceDill = environment.artifacts.getArtifactPath(
        Artifact.vmserviceKernelDill,
        mode: BuildMode.debug,
      );
      environment.fileSystem
          .file(vmserviceDill)
          .copySync(outputDirectory.childFile('vmservice_snapshot.dill').path);
    }
    final String versionInfo = getVersionInfo(
      environment.defines,
      fileSystem: environment.fileSystem,
      logger: environment.logger,
    );
    final DartHooksResult dartHookResult = await LinkHooks.loadHookResult(environment);
    final Depfile depfile = await copyAssets(
      environment,
      outputDirectory,
      dartHookResult: dartHookResult,
      targetPlatform: targetPlatform,
      buildMode: buildMode,
      flavor: environment.defines[kFlavor],
      additionalContent: <String, DevFSContent>{
        'version.json': DevFSStringContent(versionInfo),
        'NativeAssetsManifest.json': DevFSFileContent(
          environment.buildDir.childFile('native_assets.json'),
        ),
      },
    );
    environment.depFileService.writeToFile(
      depfile,
      environment.buildDir.childFile('flutter_assets.d'),
    );
  }

  /// Return json encoded string that contains data about version for package_info
  String getVersionInfo(
    Map<String, String> defines, {
    required FileSystem fileSystem,
    required Logger logger,
  }) {
    final versionInfo = jsonDecode(
      FlutterProject.current(fileSystem, logger: logger).getVersionInfo(),
    ) as Map<String, Object?>;

    if (defines.containsKey(kBuildNumber)) {
      versionInfo['build_number'] = defines[kBuildNumber];
    }

    if (defines.containsKey(kBuildName)) {
      versionInfo['version'] = defines[kBuildName];
    }

    return jsonEncode(versionInfo);
  }
}

/// A wrapper for AOT compilation that copies app.so into the output directory.
class LinuxAotBundle extends Target {
  /// Create a [LinuxAotBundle] wrapper for [aotTarget].
  const LinuxAotBundle(this.aotTarget);

  /// The [AotSnapshotBase] subclass that produces the app.so.
  final AotSnapshotBase aotTarget;

  @override
  String get name => 'linux_aot_bundle';

  @override
  List<Source> get inputs => const <Source>[Source.pattern('{BUILD_DIR}/app.so')];

  @override
  List<Source> get outputs => const <Source>[Source.pattern('{OUTPUT_DIR}/lib/libapp.so')];

  @override
  List<Target> get dependencies => <Target>[aotTarget];

  @override
  Future<void> build(Environment environment) async {
    final File outputFile = environment.buildDir.childFile('app.so');
    final Directory outputDirectory = environment.outputDir.childDirectory('lib');
    if (!outputDirectory.existsSync()) {
      outputDirectory.createSync(recursive: true);
    }
    outputFile.copySync(outputDirectory.childFile('libapp.so').path);
  }
}

class DebugBundleLinuxAssets extends BundleLinuxAssets {
  const DebugBundleLinuxAssets(super.targetPlatform);

  @override
  String get name => 'debug_bundle_${targetPlatform.getName()}_assets';

  @override
  List<Source> get inputs => <Source>[
    const Source.pattern('{BUILD_DIR}/app.dill'),
    const Source.artifact(Artifact.vmserviceKernelDill, mode: BuildMode.debug),
  ];

  @override
  List<Source> get outputs => <Source>[
    const Source.pattern('{OUTPUT_DIR}/flutter_assets/kernel_blob.bin'),
    const Source.pattern('{OUTPUT_DIR}/flutter_assets/vmservice_snapshot.dill'),
  ];
}

class ProfileBundleLinuxAssets extends BundleLinuxAssets {
  const ProfileBundleLinuxAssets(super.targetPlatform);

  @override
  String get name => 'profile_bundle_${targetPlatform.getName()}_assets';

  @override
  List<Source> get outputs => const <Source>[];

  @override
  List<Target> get dependencies => <Target>[
    ...super.dependencies,
    LinuxAotBundle(AotSnapshotProfile(targetPlatform)),
  ];
}

class ReleaseBundleLinuxAssets extends BundleLinuxAssets {
  const ReleaseBundleLinuxAssets(super.targetPlatform);

  @override
  String get name => 'release_bundle_${targetPlatform.getName()}_assets';

  @override
  List<Source> get outputs => const <Source>[];

  @override
  List<Target> get dependencies => <Target>[
    ...super.dependencies,
    LinuxAotBundle(AotSnapshotRelease(targetPlatform)),
  ];
}
