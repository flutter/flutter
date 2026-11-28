// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/targets/common.dart';
import 'package:flutter_tools/src/build_system/targets/linux.dart';
import 'package:standard_message_codec/standard_message_codec.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart';
import '../../../src/fakes.dart';
import '../../../src/package_config.dart';

void main() {
  test('Copies files to correct cache directory, excluding unrelated code on a x64 host', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final artifacts = Artifacts.test();
    setUpCacheDirectory(fileSystem, artifacts);

    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kBuildMode: 'debug'},
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
    );
    testEnvironment.buildDir.createSync(recursive: true);

    await const UnpackLinux(TargetPlatform.linux_x64).build(testEnvironment);

    // GTK3 remains the default for compatibility.
    expect(fileSystem.file('linux/flutter/ephemeral/libflutter_linux_gtk.so'), exists);
    expect(fileSystem.file('linux/flutter/ephemeral/libflutter_linux_gtk4.so'), isNot(exists));
    expect(fileSystem.file('linux/flutter/ephemeral/unrelated-stuff'), isNot(exists));

    // Check if the target files are copied correctly.
    final String headersPathForX64 = artifacts.getArtifactPath(
      Artifact.linuxHeaders,
      platform: TargetPlatform.linux_x64,
      mode: BuildMode.debug,
    );
    final String headersPathForArm64 = artifacts.getArtifactPath(
      Artifact.linuxHeaders,
      platform: TargetPlatform.linux_arm64,
      mode: BuildMode.debug,
    );
    expect(fileSystem.file('linux/flutter/ephemeral/$headersPathForX64/foo.h'), exists);
    expect(fileSystem.file('linux/flutter/ephemeral/$headersPathForArm64/foo.h'), isNot(exists));

    final String icuDataPathForX64 = artifacts.getArtifactPath(
      Artifact.icuData,
      platform: TargetPlatform.linux_x64,
    );
    final String icuDataPathForArm64 = artifacts.getArtifactPath(
      Artifact.icuData,
      platform: TargetPlatform.linux_arm64,
    );
    expect(fileSystem.file('linux/flutter/ephemeral/$icuDataPathForX64'), exists);
    expect(fileSystem.file('linux/flutter/ephemeral/$icuDataPathForArm64'), isNot(exists));
  });

  test('Copies gtk4 library when FLUTTER_LINUX_GTK=gtk4 is set', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final artifacts = Artifacts.test();
    setUpCacheDirectory(fileSystem, artifacts);

    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kBuildMode: 'debug', 'FLUTTER_LINUX_GTK': 'gtk4'},
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
    );
    testEnvironment.buildDir.createSync(recursive: true);

    await const UnpackLinux(TargetPlatform.linux_x64).build(testEnvironment);

    expect(fileSystem.file('linux/flutter/ephemeral/libflutter_linux_gtk4.so'), exists);
    expect(fileSystem.file('linux/flutter/ephemeral/libflutter_linux_gtk.so'), isNot(exists));
  });

  test('Copies gtk3 library when FLUTTER_LINUX_GTK=gtk3 is set', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final artifacts = Artifacts.test();
    setUpCacheDirectory(fileSystem, artifacts);

    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kBuildMode: 'debug', 'FLUTTER_LINUX_GTK': 'gtk3'},
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
    );
    testEnvironment.buildDir.createSync(recursive: true);

    await const UnpackLinux(TargetPlatform.linux_x64).build(testEnvironment);

    expect(fileSystem.file('linux/flutter/ephemeral/libflutter_linux_gtk.so'), exists);
    expect(fileSystem.file('linux/flutter/ephemeral/libflutter_linux_gtk4.so'), isNot(exists));
  });

  // This test is basically the same logic as the above test.
  // The difference is the target CPU architecture.
  test(
    'Copies files to correct cache directory, excluding unrelated code on a arm64 host',
    () async {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final artifacts = Artifacts.test();
      setUpCacheDirectory(fileSystem, artifacts);

      final testEnvironment = Environment.test(
        fileSystem.currentDirectory,
        defines: <String, String>{kBuildMode: 'debug'},
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        processManager: FakeProcessManager.any(),
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
      );
      testEnvironment.buildDir.createSync(recursive: true);

      await const UnpackLinux(TargetPlatform.linux_arm64).build(testEnvironment);

      // GTK3 remains the default for compatibility.
      expect(fileSystem.file('linux/flutter/ephemeral/libflutter_linux_gtk.so'), exists);
      expect(fileSystem.file('linux/flutter/ephemeral/libflutter_linux_gtk4.so'), isNot(exists));
      expect(fileSystem.file('linux/flutter/ephemeral/unrelated-stuff'), isNot(exists));

      // Check if the target files are copied correctly.
      final String headersPathForX64 = artifacts.getArtifactPath(
        Artifact.linuxHeaders,
        platform: TargetPlatform.linux_x64,
        mode: BuildMode.debug,
      );
      final String headersPathForArm64 = artifacts.getArtifactPath(
        Artifact.linuxHeaders,
        platform: TargetPlatform.linux_arm64,
        mode: BuildMode.debug,
      );
      expect(fileSystem.file('linux/flutter/ephemeral/$headersPathForX64/foo.h'), isNot(exists));
      expect(fileSystem.file('linux/flutter/ephemeral/$headersPathForArm64/foo.h'), exists);

      final String icuDataPathForX64 = artifacts.getArtifactPath(
        Artifact.icuData,
        platform: TargetPlatform.linux_x64,
      );
      final String icuDataPathForArm64 = artifacts.getArtifactPath(
        Artifact.icuData,
        platform: TargetPlatform.linux_arm64,
      );
      expect(fileSystem.file('linux/flutter/ephemeral/$icuDataPathForX64'), isNot(exists));
      expect(fileSystem.file('linux/flutter/ephemeral/$icuDataPathForArm64'), exists);
    },
  );

  for (final gtk in <String>['gtk3', 'gtk4']) {
    test('UnpackLinux copies the $gtk engine and VM service snapshot in profile mode', () async {
      final FileSystem fileSystem = MemoryFileSystem.test();
      final artifacts = Artifacts.test();
      setUpCacheDirectory(fileSystem, artifacts, mode: BuildMode.profile);

      final String desktopPathForX64 = artifacts.getArtifactPath(
        Artifact.linuxDesktopPath,
        platform: TargetPlatform.linux_x64,
        mode: BuildMode.profile,
      );
      fileSystem.file('$desktopPathForX64/libvmservice_snapshot.so').createSync(recursive: true);

      final testEnvironment = Environment.test(
        fileSystem.currentDirectory,
        defines: <String, String>{kBuildMode: 'profile', 'FLUTTER_LINUX_GTK': gtk},
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        processManager: FakeProcessManager.any(),
        fileSystem: fileSystem,
        logger: BufferLogger.test(),
      );
      testEnvironment.buildDir.createSync(recursive: true);

      await const UnpackLinux(TargetPlatform.linux_x64).build(testEnvironment);

      final library = gtk == 'gtk4' ? 'libflutter_linux_gtk4.so' : 'libflutter_linux_gtk.so';
      expect(fileSystem.file('linux/flutter/ephemeral/$library'), exists);
      expect(fileSystem.file('linux/flutter/ephemeral/libvmservice_snapshot.so'), exists);
    });
  }

  // Only required for the test below that still depends on the context.
  late FileSystem fileSystem;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
  });

  test('DebugBundleLinuxAssets copies artifacts to out directory', () async {
    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kBuildMode: 'debug', kBuildName: '2.0.0', kBuildNumber: '22'},
      artifacts: Artifacts.test(),
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
      engineVersion: '2',
    );

    testEnvironment.buildDir.createSync(recursive: true);

    // Create input files.
    testEnvironment.buildDir.childFile('app.dill').createSync();
    testEnvironment.buildDir.childFile('native_assets.json').createSync();
    fileSystem
        .file(
          testEnvironment.artifacts.getArtifactPath(
            Artifact.vmserviceKernelDill,
            mode: BuildMode.debug,
          ),
        )
        .createSync();

    await const DebugBundleLinuxAssets(TargetPlatform.linux_x64).build(testEnvironment);

    final Directory output = testEnvironment.outputDir.childDirectory('flutter_assets');

    expect(output.childFile('kernel_blob.bin'), exists);
    expect(output.childFile('vmservice_snapshot.dill'), exists);
    expect(output.childFile('version.json'), exists);
    final String versionFile = output.childFile('version.json').readAsStringSync();
    expect(versionFile, contains('"version":"2.0.0"'));
    expect(versionFile, contains('"build_number":"22"'));

    // No bundled fonts
    expect(output.childFile('FontManifest.json'), isNot(exists));
  });

  test('DebugBundleLinuxAssets bundles assets for the selected flavor', () async {
    final environment = Environment.test(
      fileSystem.currentDirectory,
      artifacts: Artifacts.test(),
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
      defines: <String, String>{kBuildMode: 'debug', kFlavor: 'strawberry'},
      engineVersion: '2',
    );

    environment.buildDir.childFile('app.dill').createSync(recursive: true);
    environment.buildDir.childFile('native_assets.json').createSync(recursive: true);
    fileSystem
        .file(
          environment.artifacts.getArtifactPath(
            Artifact.vmserviceKernelDill,
            mode: BuildMode.debug,
          ),
        )
        .createSync();

    fileSystem.file('pubspec.yaml')
      ..createSync()
      ..writeAsStringSync('''
name: example
flutter:
  assets:
    - assets/common/
    - path: assets/vanilla/
      flavors:
        - vanilla
    - path: assets/strawberry/
      flavors:
        - strawberry
''');

    fileSystem.file('assets/common/image.png').createSync(recursive: true);
    fileSystem.file('assets/vanilla/ice-cream.png').createSync(recursive: true);
    fileSystem.file('assets/strawberry/ice-cream.png').createSync(recursive: true);
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'example');

    await const DebugBundleLinuxAssets(TargetPlatform.linux_x64).build(environment);

    final Uint8List assetManifestData = environment.outputDir
        .childDirectory('flutter_assets')
        .childFile('AssetManifest.bin')
        .readAsBytesSync();
    final assetManifest = const StandardMessageCodec().decodeMessage(
      ByteData.sublistView(assetManifestData),
    ) as Map<Object?, Object?>;

    expect(assetManifest.containsKey('assets/common/image.png'), isTrue);
    expect(assetManifest.containsKey('assets/strawberry/ice-cream.png'), isTrue);
    expect(assetManifest.containsKey('assets/vanilla/ice-cream.png'), isFalse);
  });

  test("DebugBundleLinuxAssets' name depends on target platforms", () async {
    expect(
      const DebugBundleLinuxAssets(TargetPlatform.linux_x64).name,
      'debug_bundle_linux-x64_assets',
    );
    expect(
      const DebugBundleLinuxAssets(TargetPlatform.linux_arm64).name,
      'debug_bundle_linux-arm64_assets',
    );
  });

  test('ProfileBundleLinuxAssets copies artifacts to out directory', () async {
    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kBuildMode: 'profile'},
      artifacts: Artifacts.test(),
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
    );

    testEnvironment.buildDir.createSync(recursive: true);

    // Create input files.
    testEnvironment.buildDir.childFile('app.so').createSync();
    testEnvironment.buildDir.childFile('native_assets.json').createSync();

    await const LinuxAotBundle(AotSnapshotProfile(TargetPlatform.linux_x64)).build(testEnvironment);
    await const ProfileBundleLinuxAssets(TargetPlatform.linux_x64).build(testEnvironment);
    final Directory libDir = testEnvironment.outputDir.childDirectory('lib');
    final Directory assetsDir = testEnvironment.outputDir.childDirectory('flutter_assets');

    expect(libDir.childFile('libapp.so'), exists);
    expect(assetsDir.childFile('version.json'), exists);
    // No bundled fonts
    expect(assetsDir.childFile('FontManifest.json'), isNot(exists));
  });

  test("ProfileBundleLinuxAssets' name depends on target platforms", () async {
    expect(
      const ProfileBundleLinuxAssets(TargetPlatform.linux_x64).name,
      'profile_bundle_linux-x64_assets',
    );
    expect(
      const ProfileBundleLinuxAssets(TargetPlatform.linux_arm64).name,
      'profile_bundle_linux-arm64_assets',
    );
  });

  test('ReleaseBundleLinuxAssets copies artifacts to out directory', () async {
    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kBuildMode: 'release'},
      artifacts: Artifacts.test(),
      featureFlags: TestFeatureFlags(),
      processManager: FakeProcessManager.any(),
      fileSystem: fileSystem,
      logger: BufferLogger.test(),
    );

    testEnvironment.buildDir.createSync(recursive: true);

    // Create input files.
    testEnvironment.buildDir.childFile('app.so').createSync();
    testEnvironment.buildDir.childFile('native_assets.json').createSync();

    await const LinuxAotBundle(AotSnapshotRelease(TargetPlatform.linux_x64)).build(testEnvironment);
    await const ReleaseBundleLinuxAssets(TargetPlatform.linux_x64).build(testEnvironment);
    final Directory libDir = testEnvironment.outputDir.childDirectory('lib');
    final Directory assetsDir = testEnvironment.outputDir.childDirectory('flutter_assets');

    expect(libDir.childFile('libapp.so'), exists);
    expect(assetsDir.childFile('version.json'), exists);
    // No bundled fonts
    expect(assetsDir.childFile('FontManifest.json'), isNot(exists));
  });

  test("ReleaseBundleLinuxAssets' name depends on target platforms", () async {
    expect(
      const ReleaseBundleLinuxAssets(TargetPlatform.linux_x64).name,
      'release_bundle_linux-x64_assets',
    );
    expect(
      const ReleaseBundleLinuxAssets(TargetPlatform.linux_arm64).name,
      'release_bundle_linux-arm64_assets',
    );
  });
}

void setUpCacheDirectory(
  FileSystem fileSystem,
  Artifacts artifacts, {
  BuildMode mode = BuildMode.debug,
}) {
  final String desktopPathForX64 = artifacts.getArtifactPath(
    Artifact.linuxDesktopPath,
    platform: TargetPlatform.linux_x64,
    mode: mode,
  );
  final String desktopPathForArm64 = artifacts.getArtifactPath(
    Artifact.linuxDesktopPath,
    platform: TargetPlatform.linux_arm64,
    mode: mode,
  );
  fileSystem.file('$desktopPathForX64/unrelated-stuff').createSync(recursive: true);
  fileSystem.file('$desktopPathForX64/libflutter_linux_gtk.so').createSync(recursive: true);
  fileSystem.file('$desktopPathForX64/libflutter_linux_gtk4.so').createSync(recursive: true);
  fileSystem.file('$desktopPathForArm64/unrelated-stuff').createSync(recursive: true);
  fileSystem.file('$desktopPathForArm64/libflutter_linux_gtk.so').createSync(recursive: true);
  fileSystem.file('$desktopPathForArm64/libflutter_linux_gtk4.so').createSync(recursive: true);

  final String headersPathForX64 = artifacts.getArtifactPath(
    Artifact.linuxHeaders,
    platform: TargetPlatform.linux_x64,
    mode: mode,
  );
  final String headersPathForArm64 = artifacts.getArtifactPath(
    Artifact.linuxHeaders,
    platform: TargetPlatform.linux_arm64,
    mode: mode,
  );
  fileSystem.file('$headersPathForX64/foo.h').createSync(recursive: true);
  fileSystem.file('$headersPathForArm64/foo.h').createSync(recursive: true);

  fileSystem
      .file(artifacts.getArtifactPath(Artifact.icuData, platform: TargetPlatform.linux_x64))
      .createSync();
  fileSystem
      .file(artifacts.getArtifactPath(Artifact.icuData, platform: TargetPlatform.linux_arm64))
      .createSync();

  fileSystem
      .file('packages/flutter_tools/lib/src/build_system/targets/linux.dart')
      .createSync(recursive: true);
}
