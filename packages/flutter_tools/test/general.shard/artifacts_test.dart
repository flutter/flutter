// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';

void main() {
  group('CachedArtifacts', () {
    late CachedArtifacts artifacts;
    late Cache cache;
    late FileSystem fileSystem;
    late Platform platform;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      final Directory cacheRoot = fileSystem.directory('root')..createSync();
      platform = FakePlatform();
      cache = Cache(
        rootOverride: cacheRoot,
        fileSystem: fileSystem,
        isLocalEngineBuilder: () => false,
        platform: platform,
        logger: BufferLogger.test(),
        osUtils: FakeOperatingSystemUtils(),
        artifacts: <ArtifactSet>[],
      );
      artifacts = CachedArtifacts(
        fileSystem: fileSystem,
        cache: cache,
        platform: platform,
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );
    });

    test('skyEnginePath lookups do not create bin/cache/pkg', () {
      final Directory pkgDir = fileSystem.directory(
        fileSystem.path.join('root', 'bin', 'cache', 'pkg'),
      );

      expect(
        artifacts.getHostArtifact(HostArtifact.skyEnginePath).path,
        fileSystem.path.join(pkgDir.path, 'sky_engine'),
      );
      expect(
        artifacts.getArtifactPath(Artifact.skyEnginePath, platform: TargetPlatform.linux_x64),
        fileSystem.path.join(pkgDir.path, 'sky_engine'),
      );
      expect(pkgDir.existsSync(), isFalse);
    });

    test('getArtifactPath', () {
      final String xcframeworkPath = artifacts.getArtifactPath(
        Artifact.flutterXcframework,
        platform: TargetPlatform.ios,
        mode: BuildMode.release,
      );
      expect(
        xcframeworkPath,
        fileSystem.path.join(
          'root',
          'bin',
          'cache',
          'artifacts',
          'engine',
          'ios-release',
          'Flutter.xcframework',
        ),
      );
      expect(
        () => artifacts.getArtifactPath(
          Artifact.flutterFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
          environmentType: EnvironmentType.simulator,
        ),
        throwsToolExit(message: 'No xcframework found at $xcframeworkPath.'),
      );
      fileSystem.directory(xcframeworkPath).createSync(recursive: true);
      expect(
        () => artifacts.getArtifactPath(
          Artifact.flutterFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
          environmentType: EnvironmentType.simulator,
        ),
        throwsToolExit(message: 'No iOS frameworks found in $xcframeworkPath'),
      );

      fileSystem
          .directory(xcframeworkPath)
          .childDirectory('ios-arm64_x86_64-simulator')
          .childDirectory('Flutter.framework')
          .createSync(recursive: true);
      fileSystem
          .directory(xcframeworkPath)
          .childDirectory('ios-arm64')
          .childDirectory('Flutter.framework')
          .createSync(recursive: true);

      expect(
        artifacts.getArtifactPath(
          Artifact.flutterFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
          environmentType: EnvironmentType.simulator,
        ),
        fileSystem.path.join(xcframeworkPath, 'ios-arm64_x86_64-simulator', 'Flutter.framework'),
      );
      final String actualReleaseFrameworkArtifact = artifacts.getArtifactPath(
        Artifact.flutterFramework,
        platform: TargetPlatform.ios,
        mode: BuildMode.release,
        environmentType: EnvironmentType.physical,
      );
      final String expectedArm64ReleaseFrameworkArtifact = fileSystem.path.join(
        xcframeworkPath,
        'ios-arm64',
        'Flutter.framework',
      );
      expect(actualReleaseFrameworkArtifact, expectedArm64ReleaseFrameworkArtifact);
      expect(
        artifacts.getArtifactPath(
          Artifact.flutterXcframework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
        ),
        fileSystem.path.join(
          'root',
          'bin',
          'cache',
          'artifacts',
          'engine',
          'ios-release',
          'Flutter.xcframework',
        ),
      );
      expect(
        artifacts.getArtifactPath(Artifact.flutterTester),
        fileSystem.path.join(
          'root',
          'bin',
          'cache',
          'artifacts',
          'engine',
          'linux-x64',
          'flutter_tester',
        ),
      );
      expect(
        artifacts.getArtifactPath(Artifact.flutterTester, platform: TargetPlatform.linux_arm64),
        fileSystem.path.join(
          'root',
          'bin',
          'cache',
          'artifacts',
          'engine',
          'linux-arm64',
          'flutter_tester',
        ),
      );
      expect(
        artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
        fileSystem.path.join(
          'root',
          'bin',
          'cache',
          'dart-sdk',
          'bin',
          'snapshots',
          'frontend_server_aot.dart.snapshot',
        ),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.vmserviceFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.profile,
        ),
        fileSystem.path.join(
          'root',
          'bin',
          'cache',
          'artifacts',
          'engine',
          'ios-profile',
          'VMService.framework',
        ),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.vmserviceFramework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.profile,
        ),
        fileSystem.path.join(
          'root',
          'bin',
          'cache',
          'artifacts',
          'engine',
          'darwin-x64-profile',
          'VMService.framework',
        ),
      );
    });

    test('getArtifactPath for Swift package checksum artifacts', () {
      final String engineCachePath = fileSystem.path.join(
        'root',
        'bin',
        'cache',
        'artifacts',
        'engine',
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.iosFrameworkArchiveChecksum,
          platform: TargetPlatform.ios,
          mode: BuildMode.debug,
        ),
        fileSystem.path.join(engineCachePath, 'ios', 'artifacts.zip.checksum.json'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.iosFrameworkArchiveChecksum,
          platform: TargetPlatform.ios,
          mode: BuildMode.profile,
        ),
        fileSystem.path.join(engineCachePath, 'ios-profile', 'artifacts.zip.checksum.json'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.iosFrameworkArchiveChecksum,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
        ),
        fileSystem.path.join(engineCachePath, 'ios-release', 'artifacts.zip.checksum.json'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.macOSFrameworkArchiveChecksum,
          platform: TargetPlatform.darwin,
          mode: BuildMode.debug,
        ),
        fileSystem.path.join(engineCachePath, 'darwin-x64', 'framework.zip.checksum.json'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.macOSFrameworkArchiveChecksum,
          platform: TargetPlatform.darwin,
          mode: BuildMode.profile,
        ),
        fileSystem.path.join(engineCachePath, 'darwin-x64-profile', 'framework.zip.checksum.json'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.macOSFrameworkArchiveChecksum,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        fileSystem.path.join(engineCachePath, 'darwin-x64-release', 'framework.zip.checksum.json'),
      );
    });

    test('getArtifactPath for FlutterMacOS.framework and FlutterMacOS.xcframework', () {
      final String xcframeworkPath = fileSystem.path.join(
        'root',
        'bin',
        'cache',
        'artifacts',
        'engine',
        'darwin-x64-release',
        'FlutterMacOS.xcframework',
      );
      final String xcframeworkPathWithUnsetPlatform = fileSystem.path.join(
        'root',
        'bin',
        'cache',
        'artifacts',
        'engine',
        'linux-x64-release',
        'FlutterMacOS.xcframework',
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.flutterMacOSXcframework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        xcframeworkPath,
      );
      expect(
        artifacts.getArtifactPath(Artifact.flutterMacOSXcframework, mode: BuildMode.release),
        xcframeworkPathWithUnsetPlatform,
      );
      expect(
        () => artifacts.getArtifactPath(
          Artifact.flutterMacOSFramework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        throwsToolExit(message: 'No xcframework found at $xcframeworkPath.'),
      );
      expect(
        () => artifacts.getArtifactPath(Artifact.flutterMacOSFramework, mode: BuildMode.release),
        throwsToolExit(message: 'No xcframework found at $xcframeworkPathWithUnsetPlatform.'),
      );
      fileSystem.directory(xcframeworkPath).createSync(recursive: true);
      expect(
        () => artifacts.getArtifactPath(
          Artifact.flutterMacOSFramework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        throwsToolExit(message: 'No macOS frameworks found in $xcframeworkPath'),
      );
      fileSystem
          .directory(xcframeworkPath)
          .childDirectory('macos-arm64_x86_64')
          .childDirectory('FlutterMacOS.framework')
          .createSync(recursive: true);
      expect(
        artifacts.getArtifactPath(
          Artifact.flutterMacOSFramework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        fileSystem.path.join(xcframeworkPath, 'macos-arm64_x86_64', 'FlutterMacOS.framework'),
      );
    });

    test('Precompiled web DDC stable SDK artifact paths are correct', () {
      expect(
        artifacts.getHostArtifact(HostArtifact.webPrecompiledDDCStableSdk).path,
        'root/bin/cache/flutter_web_sdk/kernel/ddc/stable/dart_sdk.js',
      );
      expect(
        artifacts.getHostArtifact(HostArtifact.webPrecompiledDDCStableSdkSourcemaps).path,
        'root/bin/cache/flutter_web_sdk/kernel/ddc/stable/dart_sdk.js.map',
      );
    });

    test('Precompiled web DDC canary SDK artifact paths are correct', () {
      expect(
        artifacts.getHostArtifact(HostArtifact.webPrecompiledDDCCanarySdk).path,
        'root/bin/cache/flutter_web_sdk/kernel/ddc/canary/dart_sdk.js',
      );
      expect(
        artifacts.getHostArtifact(HostArtifact.webPrecompiledDDCCanarySdkSourcemaps).path,
        'root/bin/cache/flutter_web_sdk/kernel/ddc/canary/dart_sdk.js.map',
      );
    });

    test('getEngineType', () {
      expect(artifacts.getEngineType(TargetPlatform.android_arm, BuildMode.debug), 'android-arm');
      expect(artifacts.getEngineType(TargetPlatform.ios, BuildMode.release), 'ios-release');
      expect(artifacts.getEngineType(TargetPlatform.darwin), 'darwin-x64');
    });

    test('CachedLocalWebSdkArtifacts wrapping a versioned engine sets usesLocalArtifacts', () {
      final webArtifacts = CachedLocalWebSdkArtifacts(
        parent: artifacts,
        webSdkPath: fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'wasm_release'),
        fileSystem: fileSystem,
        platform: platform,
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );
      expect(webArtifacts.usesLocalArtifacts, true);
    });
  });

  group('LocalEngineArtifacts', () {
    late Artifacts artifacts;
    late Cache cache;
    late FileSystem fileSystem;
    late Platform platform;
    late FakeProcessManager processManager;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      final Directory cacheRoot = fileSystem.directory('root')..createSync();
      platform = FakePlatform();
      cache = Cache(
        rootOverride: cacheRoot,
        fileSystem: fileSystem,
        isLocalEngineBuilder: () => false,
        platform: platform,
        logger: BufferLogger.test(),
        osUtils: FakeOperatingSystemUtils(),
        artifacts: <ArtifactSet>[],
      );
      processManager = FakeProcessManager.any();
      artifacts = CachedLocalWebSdkArtifacts(
        parent: CachedLocalEngineArtifacts(
          fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'host_debug_unopt'),
          engineOutPath: fileSystem.path.join(
            fileSystem.currentDirectory.path,
            'out',
            'android_debug_unopt',
          ),
          toolContext: FakeToolContext(
            cache: cache,
            fs: fileSystem,
            os: FakeOperatingSystemUtils(),
            platform: platform,
            processManager: processManager,
          ),
        ),
        webSdkPath: fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'wasm_release'),
        fileSystem: fileSystem,
        platform: platform,
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );
    });

    test('getArtifactPath for FlutterMacOS.framework and FlutterMacOS.xcframework', () {
      final String xcframeworkPath = fileSystem.path.join(
        '/out',
        'android_debug_unopt',
        'FlutterMacOS.xcframework',
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.flutterMacOSXcframework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        xcframeworkPath,
      );
      expect(
        artifacts.getArtifactPath(Artifact.flutterMacOSXcframework, mode: BuildMode.release),
        xcframeworkPath,
      );
      expect(
        () => artifacts.getArtifactPath(
          Artifact.flutterMacOSFramework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        throwsToolExit(
          message: 'No xcframework found at /out/android_debug_unopt/FlutterMacOS.xcframework',
        ),
      );
      expect(
        () => artifacts.getArtifactPath(Artifact.flutterMacOSFramework, mode: BuildMode.release),
        throwsToolExit(
          message: 'No xcframework found at /out/android_debug_unopt/FlutterMacOS.xcframework',
        ),
      );
      fileSystem.directory(xcframeworkPath).createSync(recursive: true);
      expect(
        () => artifacts.getArtifactPath(
          Artifact.flutterMacOSFramework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        throwsToolExit(
          message: 'No macOS frameworks found in /out/android_debug_unopt/FlutterMacOS.xcframework',
        ),
      );
      expect(
        () => artifacts.getArtifactPath(Artifact.flutterMacOSFramework, mode: BuildMode.release),
        throwsToolExit(
          message: 'No macOS frameworks found in /out/android_debug_unopt/FlutterMacOS.xcframework',
        ),
      );

      fileSystem
          .directory(xcframeworkPath)
          .childDirectory('macos-arm64_x86_64')
          .childDirectory('FlutterMacOS.framework')
          .createSync(recursive: true);

      expect(
        artifacts.getArtifactPath(
          Artifact.flutterMacOSFramework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.release,
        ),
        fileSystem.path.join(xcframeworkPath, 'macos-arm64_x86_64', 'FlutterMacOS.framework'),
      );
      expect(
        artifacts.getArtifactPath(Artifact.flutterMacOSFramework, mode: BuildMode.release),
        fileSystem.path.join(xcframeworkPath, 'macos-arm64_x86_64', 'FlutterMacOS.framework'),
      );
    });

    test('getArtifactPath', () {
      final String xcframeworkPath = artifacts.getArtifactPath(
        Artifact.flutterXcframework,
        platform: TargetPlatform.ios,
        mode: BuildMode.release,
      );
      expect(
        xcframeworkPath,
        fileSystem.path.join('/out', 'android_debug_unopt', 'Flutter.xcframework'),
      );
      expect(
        () => artifacts.getArtifactPath(
          Artifact.flutterFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
          environmentType: EnvironmentType.simulator,
        ),
        throwsToolExit(
          message: 'No xcframework found at /out/android_debug_unopt/Flutter.xcframework',
        ),
      );
      fileSystem.directory(xcframeworkPath).createSync(recursive: true);
      expect(
        () => artifacts.getArtifactPath(
          Artifact.flutterFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
          environmentType: EnvironmentType.simulator,
        ),
        throwsToolExit(
          message: 'No iOS frameworks found in /out/android_debug_unopt/Flutter.xcframework',
        ),
      );

      fileSystem
          .directory(xcframeworkPath)
          .childDirectory('ios-arm64_x86_64-simulator')
          .childDirectory('Flutter.framework')
          .createSync(recursive: true);
      fileSystem
          .directory(xcframeworkPath)
          .childDirectory('ios-arm64')
          .childDirectory('Flutter.framework')
          .createSync(recursive: true);
      fileSystem
          .directory('out')
          .childDirectory('host_debug_unopt')
          .childDirectory('dart-sdk')
          .childDirectory('bin')
          .createSync(recursive: true);

      expect(
        artifacts.getArtifactPath(
          Artifact.flutterFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
          environmentType: EnvironmentType.simulator,
        ),
        fileSystem.path.join(xcframeworkPath, 'ios-arm64_x86_64-simulator', 'Flutter.framework'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.flutterFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
          environmentType: EnvironmentType.physical,
        ),
        fileSystem.path.join(xcframeworkPath, 'ios-arm64', 'Flutter.framework'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.flutterXcframework,
          platform: TargetPlatform.ios,
          mode: BuildMode.release,
        ),
        fileSystem.path.join('/out', 'android_debug_unopt', 'Flutter.xcframework'),
      );
      expect(
        artifacts.getArtifactPath(Artifact.flutterTester),
        fileSystem.path.join('/out', 'host_debug_unopt', 'flutter_tester'),
      );
      expect(
        artifacts.getArtifactPath(Artifact.engineDartSdkPath),
        fileSystem.path.join('/out', 'host_debug_unopt', 'dart-sdk'),
      );
      expect(
        artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
        fileSystem.path.join(
          '/out',
          'host_debug_unopt',
          'dart-sdk',
          'bin',
          'snapshots',
          'frontend_server_aot.dart.snapshot',
        ),
      );

      fileSystem
          .file(fileSystem.path.join('/out', 'host_debug_unopt', 'impellerc'))
          .createSync(recursive: true);
      fileSystem
          .file(fileSystem.path.join('/out', 'host_debug_unopt', 'libtessellator.so'))
          .createSync(recursive: true);

      expect(
        artifacts.getHostArtifact(HostArtifact.impellerc).path,
        fileSystem.path.join('/out', 'host_debug_unopt', 'impellerc'),
      );
      expect(
        artifacts.getHostArtifact(HostArtifact.libtessellator).path,
        fileSystem.path.join('/out', 'host_debug_unopt', 'libtessellator.so'),
      );

      processManager.excludedExecutables.add('/out/android_debug_unopt/./gen_snapshot');
      expect(
        artifacts.getArtifactPath(Artifact.genSnapshot),
        fileSystem.path.join('/out', 'android_debug_unopt', 'universal', 'gen_snapshot'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.vmserviceFramework,
          platform: TargetPlatform.ios,
          mode: BuildMode.profile,
        ),
        fileSystem.path.join('/out', 'android_debug_unopt', 'VMService.framework'),
      );
      expect(
        artifacts.getArtifactPath(
          Artifact.vmserviceFramework,
          platform: TargetPlatform.darwin,
          mode: BuildMode.profile,
        ),
        fileSystem.path.join('/out', 'android_debug_unopt', 'VMService.framework'),
      );
    });

    test(
      'falls back to bundled impeller artifacts if the files do not exist in the local engine',
      () {
        expect(
          artifacts.getHostArtifact(HostArtifact.impellerc).path,
          fileSystem.path.join(
            'root',
            'bin',
            'cache',
            'artifacts',
            'engine',
            'linux-x64',
            'impellerc',
          ),
        );
        expect(
          artifacts.getHostArtifact(HostArtifact.libtessellator).path,
          fileSystem.path.join(
            'root',
            'bin',
            'cache',
            'artifacts',
            'engine',
            'linux-x64',
            'libtessellator.so',
          ),
        );
      },
    );

    test('uses prebuilt dart sdk for web platform', () {
      final webArtifacts = CachedLocalWebSdkArtifacts(
        parent: CachedArtifacts(
          fileSystem: fileSystem,
          cache: cache,
          platform: platform,
          operatingSystemUtils: FakeOperatingSystemUtils(),
        ),
        webSdkPath: fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'wasm_release'),
        fileSystem: fileSystem,
        platform: platform,
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );

      final failureMessage =
          'Unable to find a prebuilt dart sdk at:'
          ' "${fileSystem.path.join('/flutter', 'prebuilts', 'linux-x64', 'dart-sdk')}"';

      expect(
        () => webArtifacts.getArtifactPath(
          Artifact.frontendServerSnapshotForEngineDartSdk,
          platform: TargetPlatform.web_javascript,
        ),
        throwsToolExit(message: failureMessage),
      );
      expect(
        () => webArtifacts.getArtifactPath(
          Artifact.engineDartSdkPath,
          platform: TargetPlatform.web_javascript,
        ),
        throwsToolExit(message: failureMessage),
      );
      expect(
        () => webArtifacts.getArtifactPath(
          Artifact.engineDartBinary,
          platform: TargetPlatform.web_javascript,
        ),
        throwsToolExit(message: failureMessage),
      );

      fileSystem
          .directory('flutter')
          .childDirectory('prebuilts')
          .childDirectory('linux-x64')
          .childDirectory('dart-sdk')
          .childDirectory('bin')
          .createSync(recursive: true);

      expect(
        webArtifacts.getArtifactPath(
          Artifact.frontendServerSnapshotForEngineDartSdk,
          platform: TargetPlatform.web_javascript,
        ),
        fileSystem.path.join(
          '/flutter',
          'prebuilts',
          'linux-x64',
          'dart-sdk',
          'bin',
          'snapshots',
          'frontend_server_aot.dart.snapshot',
        ),
      );
      expect(
        webArtifacts.getArtifactPath(
          Artifact.engineDartSdkPath,
          platform: TargetPlatform.web_javascript,
        ),
        fileSystem.path.join('/flutter', 'prebuilts', 'linux-x64', 'dart-sdk'),
      );
      expect(
        webArtifacts.getArtifactPath(
          Artifact.engineDartBinary,
          platform: TargetPlatform.web_javascript,
        ),
        fileSystem.path.join('/flutter', 'prebuilts', 'linux-x64', 'dart-sdk', 'bin', 'dart'),
      );
      expect(
        webArtifacts.getArtifactPath(
          Artifact.engineDartAotRuntime,
          platform: TargetPlatform.web_javascript,
        ),
        fileSystem.path.join(
          '/flutter',
          'prebuilts',
          'linux-x64',
          'dart-sdk',
          'bin',
          'dartaotruntime',
        ),
      );
    });

    test('uses local dart sdk for web platform wrapping a local engine', () {
      final failureMessage =
          'Unable to find a built dart sdk at:'
          ' "${fileSystem.path.join('/out', 'host_debug_unopt', 'dart-sdk')}"'
          ' or a prebuilt dart sdk at:'
          ' "${fileSystem.path.join('/flutter', 'prebuilts', 'linux-x64', 'dart-sdk')}"';

      expect(
        () => artifacts.getArtifactPath(
          Artifact.engineDartSdkPath,
          platform: TargetPlatform.web_javascript,
        ),
        throwsToolExit(message: failureMessage),
      );

      fileSystem
          .directory('out')
          .childDirectory('host_debug_unopt')
          .childDirectory('dart-sdk')
          .childDirectory('bin')
          .createSync(recursive: true);

      expect(
        artifacts.getArtifactPath(
          Artifact.engineDartSdkPath,
          platform: TargetPlatform.web_javascript,
        ),
        fileSystem.path.join('/out', 'host_debug_unopt', 'dart-sdk'),
      );
    });

    test('getEngineType', () {
      expect(
        artifacts.getEngineType(TargetPlatform.android_arm, BuildMode.debug),
        'android_debug_unopt',
      );
      expect(artifacts.getEngineType(TargetPlatform.ios, BuildMode.release), 'android_debug_unopt');
      expect(artifacts.getEngineType(TargetPlatform.darwin), 'android_debug_unopt');
    });

    test('Looks up dart.exe on windows platforms', () async {
      artifacts = CachedLocalWebSdkArtifacts(
        parent: CachedLocalEngineArtifacts(
          fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'host_debug_unopt'),
          engineOutPath: fileSystem.path.join(
            fileSystem.currentDirectory.path,
            'out',
            'android_debug_unopt',
          ),
          toolContext: FakeToolContext(
            cache: cache,
            fs: fileSystem,
            os: FakeOperatingSystemUtils(),
            platform: FakePlatform(operatingSystem: 'windows'),
            processManager: FakeProcessManager.any(),
          ),
        ),
        webSdkPath: fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'wasm_release'),
        fileSystem: fileSystem,
        platform: FakePlatform(operatingSystem: 'windows'),
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );

      fileSystem
          .directory('out')
          .childDirectory('host_debug_unopt')
          .childDirectory('dart-sdk')
          .childDirectory('bin')
          .createSync(recursive: true);

      expect(
        artifacts.getArtifactPath(Artifact.engineDartBinary),
        fileSystem.path.join('/out', 'host_debug_unopt', 'dart-sdk', 'bin', 'dart.exe'),
      );
    });

    test('Looks up dart on linux platforms', () async {
      fileSystem
          .directory('/out')
          .childDirectory('host_debug_unopt')
          .childDirectory('dart-sdk')
          .childDirectory('bin')
          .createSync(recursive: true);

      expect(
        artifacts.getArtifactPath(Artifact.engineDartBinary),
        fileSystem.path.join('/out', 'host_debug_unopt', 'dart-sdk', 'bin', 'dart'),
      );
    });

    test('Finds dart-sdk in windows prebuilts for web platform', () async {
      artifacts = CachedLocalWebSdkArtifacts(
        parent: CachedLocalEngineArtifacts(
          fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'host_debug_unopt'),
          engineOutPath: fileSystem.path.join(
            fileSystem.currentDirectory.path,
            'out',
            'android_debug_unopt',
          ),
          toolContext: FakeToolContext(
            cache: cache,
            fs: fileSystem,
            os: FakeOperatingSystemUtils(),
            platform: FakePlatform(operatingSystem: 'windows'),
            processManager: FakeProcessManager.any(),
          ),
        ),
        webSdkPath: fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'wasm_release'),
        fileSystem: fileSystem,
        platform: FakePlatform(operatingSystem: 'windows'),
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );

      fileSystem
          .directory('/flutter')
          .childDirectory('prebuilts')
          .childDirectory('windows-x64')
          .childDirectory('dart-sdk')
          .childDirectory('bin')
          .createSync(recursive: true);

      expect(
        artifacts.getArtifactPath(
          Artifact.engineDartBinary,
          platform: TargetPlatform.web_javascript,
        ),
        fileSystem.path.join('/flutter', 'prebuilts', 'windows-x64', 'dart-sdk', 'bin', 'dart.exe'),
      );
    });

    test('Finds dart-sdk in macos prebuilts for web platform', () async {
      artifacts = CachedLocalWebSdkArtifacts(
        parent: CachedLocalEngineArtifacts(
          fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'host_debug_unopt'),
          engineOutPath: fileSystem.path.join(
            fileSystem.currentDirectory.path,
            'out',
            'android_debug_unopt',
          ),
          toolContext: FakeToolContext(
            cache: cache,
            fs: fileSystem,
            os: FakeOperatingSystemUtils(),
            platform: FakePlatform(operatingSystem: 'macos'),
            processManager: FakeProcessManager.any(),
          ),
        ),
        webSdkPath: fileSystem.path.join(fileSystem.currentDirectory.path, 'out', 'wasm_release'),
        fileSystem: fileSystem,
        platform: FakePlatform(operatingSystem: 'macos'),
        operatingSystemUtils: FakeOperatingSystemUtils(),
      );

      fileSystem
          .directory('/flutter')
          .childDirectory('prebuilts')
          .childDirectory('macos-x64')
          .childDirectory('dart-sdk')
          .childDirectory('bin')
          .createSync(recursive: true);

      expect(
        artifacts.getArtifactPath(
          Artifact.engineDartBinary,
          platform: TargetPlatform.web_javascript,
        ),
        fileSystem.path.join('/flutter', 'prebuilts', 'macos-x64', 'dart-sdk', 'bin', 'dart'),
      );
    });
  });

  group('LocalEngineInfo', () {
    late FileSystem fileSystem;
    late LocalEngineInfo localEngineInfo;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
    });

    test('determines the target device name from the path', () {
      localEngineInfo = LocalEngineInfo(
        targetOutPath: fileSystem.path.join(
          fileSystem.currentDirectory.path,
          'out',
          'android_debug_unopt',
        ),
        hostOutPath: fileSystem.path.join(
          fileSystem.currentDirectory.path,
          'out',
          'host_debug_unopt',
        ),
        fileSystem: fileSystem,
      );

      expect(localEngineInfo.localTargetName, 'android_debug_unopt');
    });

    test('determines the target device name from the path when using a custom engine path', () {
      localEngineInfo = LocalEngineInfo(
        targetOutPath: fileSystem.path.join(
          fileSystem.currentDirectory.path,
          'out',
          'android_debug_unopt',
        ),
        hostOutPath: fileSystem.path.join(
          fileSystem.currentDirectory.path,
          'out',
          'host_debug_unopt',
        ),
        fileSystem: fileSystem,
      );

      expect(localEngineInfo.localHostName, 'host_debug_unopt');
    });

    test('determines engine names using the file system path style', () {
      final windowsFileSystem = MemoryFileSystem.test(style: FileSystemStyle.windows);
      final localArtifacts = Artifacts.testLocalEngine(
        localEngine: windowsFileSystem.path.join(
          windowsFileSystem.currentDirectory.path,
          'out',
          'android_debug_unopt',
        ),
        localEngineHost: windowsFileSystem.path.join(
          windowsFileSystem.currentDirectory.path,
          'out',
          'host_debug_unopt',
        ),
        fileSystem: windowsFileSystem,
      );

      expect(localArtifacts.localEngineInfo?.localTargetName, 'android_debug_unopt');
      expect(localArtifacts.localEngineInfo?.localHostName, 'host_debug_unopt');
    });

    test('Artifacts.getLocalEngine constructs local engine artifacts', () {
      final String targetEngine = fileSystem.path.join(
        fileSystem.currentDirectory.path,
        'out',
        'android_debug_unopt',
      );
      final String hostEngine = fileSystem.path.join(
        fileSystem.currentDirectory.path,
        'out',
        'host_debug_unopt',
      );
      final String webSdk = fileSystem.path.join(
        fileSystem.currentDirectory.path,
        'out',
        'wasm_release',
      );
      final Artifacts localArtifacts = Artifacts.getLocalEngine(
        EngineBuildPaths(targetEngine: targetEngine, hostEngine: hostEngine, webSdk: webSdk),
        toolContext: FakeToolContext(fs: fileSystem),
      );

      expect(localArtifacts.usesLocalArtifacts, isTrue);
      expect(localArtifacts.localEngineInfo?.localTargetName, 'android_debug_unopt');
      expect(localArtifacts.localEngineInfo?.localHostName, 'host_debug_unopt');
      expect(
        localArtifacts.getArtifactPath(Artifact.icuData, platform: TargetPlatform.android_arm64),
        fileSystem.path.join(targetEngine, 'icudtl.dat'),
      );
    });
  });

  group('DeferredArtifacts', () {
    late Artifacts cached;
    late Artifacts localEngine;

    setUp(() {
      final fileSystem = MemoryFileSystem.test();
      cached = Artifacts.test(fileSystem: fileSystem);
      localEngine = Artifacts.testLocalEngine(
        localEngine: '/out/host_debug',
        localEngineHost: '/out/host_debug',
        fileSystem: fileSystem,
      );
    });

    test('builds against the artifacts it was given', () {
      final artifacts = DeferredArtifacts(cached);

      expect(artifacts.usesLocalArtifacts, isFalse);
      expect(
        artifacts.getArtifactPath(Artifact.flutterTester),
        cached.getArtifactPath(Artifact.flutterTester),
      );
    });

    test('builds against the artifacts it is resolved to', () {
      final artifacts = DeferredArtifacts(cached);

      artifacts.resolve(localEngine);

      expect(artifacts.usesLocalArtifacts, isTrue);
      expect(artifacts.localEngineInfo?.targetOutPath, '/out/host_debug');
      expect(
        artifacts.getArtifactPath(Artifact.flutterTester),
        localEngine.getArtifactPath(Artifact.flutterTester),
      );
    });

    test('cannot be resolved twice', () {
      final artifacts = DeferredArtifacts(cached);

      artifacts.resolve(localEngine);

      expect(() => artifacts.resolve(localEngine), throwsAssertionError);
    });
  });
}
