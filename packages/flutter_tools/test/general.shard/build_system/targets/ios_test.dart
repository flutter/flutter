// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/exceptions.dart';
import 'package:flutter_tools/src/build_system/targets/ios.dart';
import 'package:flutter_tools/src/build_system/targets/native_assets.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart';
import '../../../src/fakes.dart';
import '../../../src/package_config.dart';

const _kSharedConfig = <String>[
  '-dynamiclib',
  '-miphoneos-version-min=15.0',
  '-Xlinker',
  '-rpath',
  '-Xlinker',
  '@executable_path/Frameworks',
  '-Xlinker',
  '-rpath',
  '-Xlinker',
  '@loader_path/Frameworks',
  '-fapplication-extension',
  '-install_name',
  '@rpath/App.framework/App',
  '-isysroot',
  'path/to/iPhoneOS.sdk',
];

FakeCommand createPlutilFakeCommand(File infoPlist, {void Function(List<String>)? onRun}) {
  return FakeCommand(
    command: <String>['plutil', '-replace', 'MinimumOSVersion', '-string', '15.0', infoPlist.path],
    onRun: onRun,
  );
}

void main() {
  late Environment environment;
  late MemoryFileSystem fileSystem;
  late FakeProcessManager processManager;
  late Artifacts artifacts;
  late BufferLogger logger;
  late FakeAnalytics fakeAnalytics;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    processManager = FakeProcessManager.empty();
    logger = BufferLogger.test();
    artifacts = Artifacts.test();
    fakeAnalytics = getInitializedFakeAnalyticsInstance(
      fs: fileSystem,
      fakeFlutterVersion: FakeFlutterVersion(),
    );
    environment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kTargetPlatform: 'ios'},
      inputs: <String, String>{},
      processManager: processManager,
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      logger: logger,
      fileSystem: fileSystem,
      engineVersion: '2',
      analytics: fakeAnalytics,
      projectFactory: FlutterProjectFactory(
        config: Config.test(directory: fileSystem.currentDirectory, logger: logger),
        fileSystem: fileSystem,
        logger: logger,
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(
          schemes: <String>['Runner', 'strawberry'],
        ),
      ),
      xcode: Xcode.test(
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: logger,
          platform: FakePlatform(operatingSystem: 'macos'),
          processManager: processManager,
        ),
      ),
    );
  });

  test('iOS AOT targets has analyticsName', () {
    expect(const AotAssemblyRelease().analyticsName, 'ios_aot');
    expect(const AotAssemblyProfile().analyticsName, 'ios_aot');
  });

  test('DebugUniversalFramework creates simulator binary', () async {
    environment.defines[kIosArchs] = 'x86_64';
    environment.defines[kSdkRoot] = 'path/to/iPhoneSimulator.sdk';
    final String appFrameworkPath = environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .path;
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          'xcrun',
          'clang',
          '-x',
          'c',
          '-arch',
          'x86_64',
          fileSystem.path.absolute(
            fileSystem.path.join('.tmp_rand0', 'flutter_tools_stub_source.rand0', 'debug_app.cc'),
          ),
          '-dynamiclib',
          '-miphonesimulator-version-min=15.0',
          '-Xlinker',
          '-rpath',
          '-Xlinker',
          '@executable_path/Frameworks',
          '-Xlinker',
          '-rpath',
          '-Xlinker',
          '@loader_path/Frameworks',
          '-fapplication-extension',
          '-install_name',
          '@rpath/App.framework/App',
          '-isysroot',
          'path/to/iPhoneSimulator.sdk',
          '-o',
          appFrameworkPath,
        ],
      ),
      FakeCommand(command: <String>['xattr', '-r', '-d', 'com.apple.FinderInfo', appFrameworkPath]),
      FakeCommand(command: <String>['xattr', '-r', '-d', 'com.apple.provenance', appFrameworkPath]),
      FakeCommand(
        command: <String>[
          'codesign',
          '--force',
          '--sign',
          '-',
          '--timestamp=none',
          appFrameworkPath,
        ],
      ),
    ]);

    await const DebugUniversalFramework().build(environment);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('DebugUniversalFramework creates expected binary with arm64 only arch', () async {
    environment.defines[kIosArchs] = 'arm64';
    environment.defines[kSdkRoot] = 'path/to/iPhoneOS.sdk';
    final String appFrameworkPath = environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .path;
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          'xcrun',
          'clang',
          '-x',
          'c',
          // iphone only gets 64 bit arch based on kIosArchs
          '-arch',
          'arm64',
          fileSystem.path.absolute(
            fileSystem.path.join('.tmp_rand0', 'flutter_tools_stub_source.rand0', 'debug_app.cc'),
          ),
          ..._kSharedConfig,
          '-o',
          appFrameworkPath,
        ],
      ),
      FakeCommand(command: <String>['xattr', '-r', '-d', 'com.apple.FinderInfo', appFrameworkPath]),
      FakeCommand(command: <String>['xattr', '-r', '-d', 'com.apple.provenance', appFrameworkPath]),
      FakeCommand(
        command: <String>[
          'codesign',
          '--force',
          '--sign',
          '-',
          '--timestamp=none',
          appFrameworkPath,
        ],
      ),
    ]);

    await const DebugUniversalFramework().build(environment);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('IosAssetBundle reports a missing app framework plist template', () async {
    environment.defines[kBuildMode] = 'release';
    fileSystem.file('pubspec.yaml').writeAsStringSync('name: my_app');
    environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .createSync(recursive: true);

    await expectLater(
      const ReleaseIosApplicationBundle().build(environment),
      throwsToolExit(message: fileSystem.path.join('ios', 'Flutter', 'AppFrameworkInfo.plist')),
    );
    expect(processManager, hasNoRemainingExpectations);
  });

  test('IosAssetBundle warns if plutil fails', () async {
    environment.defines[kBuildMode] = 'debug';
    environment.defines[kCodesignIdentity] = 'ABC123';

    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmSnapshotData, mode: BuildMode.debug))
        .createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.isolateSnapshotData, mode: BuildMode.debug))
        .createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmserviceKernelDill, mode: BuildMode.debug))
        .createSync();
    fileSystem.file('pubspec.yaml').writeAsStringSync('name: my_app');
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
    fileSystem
        .file(fileSystem.path.join('ios', 'Flutter', 'AppFrameworkInfo.plist'))
        .createSync(recursive: true);
    environment.buildDir.childFile('app.dill').createSync(recursive: true);
    environment.buildDir.childFile('native_assets.json').createSync();
    environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .createSync(recursive: true);

    final File infoPlist = environment.outputDir
        .childDirectory('App.framework')
        .childFile('Info.plist');
    final File frameworkBinary = environment.outputDir
        .childDirectory('App.framework')
        .childFile('App');

    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          'plutil',
          '-replace',
          'MinimumOSVersion',
          '-string',
          '15.0',
          infoPlist.path,
        ],
        exitCode: 1,
        stderr: 'plutil: error: invalid argument',
      ),

      FakeCommand(
        command: <String>['xattr', '-r', '-d', 'com.apple.FinderInfo', frameworkBinary.path],
      ),
      FakeCommand(
        command: <String>['xattr', '-r', '-d', 'com.apple.provenance', frameworkBinary.path],
      ),
      FakeCommand(
        command: <String>[
          'codesign',
          '--force',
          '--sign',
          'ABC123',
          '--timestamp=none',
          frameworkBinary.path,
        ],
      ),
    ]);

    await const DebugIosApplicationBundle().build(environment);

    expect(
      logger.errorText,
      contains(
        'warning: Failed to update MinimumOSVersion in ${infoPlist.path}. This may cause AppStore validation failures.',
      ),
    );
    expect(processManager, hasNoRemainingExpectations);
  });
  test('DebugIosApplicationBundle', () async {
    environment.defines[kBuildMode] = 'debug';
    environment.defines[kCodesignIdentity] = 'ABC123';
    // Precompiled dart data

    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmSnapshotData, mode: BuildMode.debug))
        .createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.isolateSnapshotData, mode: BuildMode.debug))
        .createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmserviceKernelDill, mode: BuildMode.debug))
        .createSync();
    // Project info
    fileSystem.file('pubspec.yaml').writeAsStringSync('name: my_app');
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
    // Plist file
    fileSystem
        .file(fileSystem.path.join('ios', 'Flutter', 'AppFrameworkInfo.plist'))
        .createSync(recursive: true);
    // App kernel
    environment.buildDir.childFile('app.dill').createSync(recursive: true);
    environment.buildDir.childFile('native_assets.json').createSync();
    // Stub framework
    environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .createSync(recursive: true);

    final Directory frameworkDirectory = environment.outputDir.childDirectory('App.framework');
    final File frameworkDirectoryBinary = frameworkDirectory.childFile('App');
    final File infoPlist = frameworkDirectory.childFile('Info.plist');
    processManager.addCommands(<FakeCommand>[
      createPlutilFakeCommand(infoPlist),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.FinderInfo',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.provenance',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>[
          'codesign',
          '--force',
          '--sign',
          'ABC123',
          '--timestamp=none',
          frameworkDirectoryBinary.path,
        ],
      ),
    ]);

    await const DebugIosApplicationBundle().build(environment);
    expect(processManager, hasNoRemainingExpectations);

    expect(frameworkDirectoryBinary, exists);
    expect(frameworkDirectory.childFile('Info.plist'), exists);

    final Directory assetDirectory = frameworkDirectory.childDirectory('flutter_assets');
    expect(assetDirectory.childFile('kernel_blob.bin'), exists);
    expect(assetDirectory.childFile('vm_snapshot_data'), exists);
    expect(assetDirectory.childFile('isolate_snapshot_data'), exists);
    expect(assetDirectory.childFile('vmservice_snapshot.dill'), exists);
  });

  test('DebugIosApplicationBundle with flavor', () async {
    environment.defines[kBuildMode] = 'debug';
    environment.defines[kCodesignIdentity] = 'ABC123';
    environment.defines[kFlavor] = 'vanilla';
    environment.defines[kXcodeConfiguration] = 'Debug-strawberry';
    fileSystem.directory('/ios/Runner.xcodeproj').createSync(recursive: true);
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
    // Precompiled dart data
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmSnapshotData, mode: BuildMode.debug))
        .createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.isolateSnapshotData, mode: BuildMode.debug))
        .createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmserviceKernelDill, mode: BuildMode.debug))
        .createSync();
    // Project info
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'example');
    // Plist file
    fileSystem
        .file(fileSystem.path.join('ios', 'Flutter', 'AppFrameworkInfo.plist'))
        .createSync(recursive: true);
    // App kernel
    environment.buildDir.childFile('app.dill').createSync(recursive: true);
    environment.buildDir.childFile('native_assets.json').createSync();
    // Stub framework
    environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .createSync(recursive: true);

    final Directory frameworkDirectory = environment.outputDir.childDirectory('App.framework');
    final File frameworkDirectoryBinary = frameworkDirectory.childFile('App');
    final File infoPlist = frameworkDirectory.childFile('Info.plist');
    processManager.addCommands(<FakeCommand>[
      createPlutilFakeCommand(infoPlist),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.FinderInfo',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.provenance',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>[
          'codesign',
          '--force',
          '--sign',
          'ABC123',
          '--timestamp=none',
          frameworkDirectoryBinary.path,
        ],
      ),
    ]);
    await const DebugIosApplicationBundle().build(environment);

    expect(
      fileSystem.file('${frameworkDirectory.path}/flutter_assets/assets/common/image.png'),
      exists,
    );
    expect(
      fileSystem.file('${frameworkDirectory.path}/flutter_assets/assets/vanilla/ice-cream.png'),
      isNot(exists),
    );
    expect(
      fileSystem.file('${frameworkDirectory.path}/flutter_assets/assets/strawberry/ice-cream.png'),
      exists,
    );
  });

  test('DebugIosApplicationBundle with impeller and shader compilation', () async {
    // Create impellerc to work around fallback detection logic.
    fileSystem.file(artifacts.getHostArtifact(HostArtifact.impellerc)).createSync(recursive: true);

    environment.defines[kBuildMode] = 'debug';
    environment.defines[kCodesignIdentity] = 'ABC123';
    // Precompiled dart data

    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmSnapshotData, mode: BuildMode.debug))
        .createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.isolateSnapshotData, mode: BuildMode.debug))
        .createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmserviceKernelDill, mode: BuildMode.debug))
        .createSync();
    // Project info
    fileSystem
        .file('pubspec.yaml')
        .writeAsStringSync('name: my_app\nflutter:\n  shaders:\n    - shader.glsl');
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
    // Plist file
    fileSystem
        .file(fileSystem.path.join('ios', 'Flutter', 'AppFrameworkInfo.plist'))
        .createSync(recursive: true);
    // Shader file
    fileSystem.file('shader.glsl').writeAsStringSync('test');
    // App kernel
    environment.buildDir.childFile('app.dill').createSync(recursive: true);
    environment.buildDir.childFile('native_assets.json').createSync();
    // Stub framework
    environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .createSync(recursive: true);

    final Directory frameworkDirectory = environment.outputDir.childDirectory('App.framework');
    final File frameworkDirectoryBinary = frameworkDirectory.childFile('App');
    final File infoPlist = frameworkDirectory.childFile('Info.plist');
    processManager.addCommands(<FakeCommand>[
      const FakeCommand(
        command: <String>[
          'HostArtifact.impellerc',
          '--runtime-stage-metal',
          '--iplr',
          '--sl=/App.framework/flutter_assets/shader.glsl',
          '--spirv=/App.framework/flutter_assets/shader.glsl.spirv',
          '--input=/shader.glsl',
          '--input-type=frag',
          '--include=/',
          '--include=/./shader_lib',
        ],
      ),
      createPlutilFakeCommand(infoPlist),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.FinderInfo',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.provenance',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>[
          'codesign',
          '--force',
          '--sign',
          'ABC123',
          '--timestamp=none',
          frameworkDirectoryBinary.path,
        ],
      ),
    ]);

    await const DebugIosApplicationBundle().build(environment);
    expect(processManager, hasNoRemainingExpectations);

    expect(frameworkDirectoryBinary, exists);
    expect(frameworkDirectory.childFile('Info.plist'), exists);

    final Directory assetDirectory = frameworkDirectory.childDirectory('flutter_assets');
    expect(assetDirectory.childFile('kernel_blob.bin'), exists);
    expect(assetDirectory.childFile('vm_snapshot_data'), exists);
    expect(assetDirectory.childFile('isolate_snapshot_data'), exists);
  });

  test('ReleaseIosApplicationBundle build', () async {
    environment.defines[kBuildMode] = 'release';
    environment.defines[kCodesignIdentity] = 'ABC123';
    environment.defines[kXcodeAction] = 'build';

    // Project info
    fileSystem.file('pubspec.yaml').writeAsStringSync('name: my_app');
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');

    final File template = fileSystem.file(
      fileSystem.path.join('ios', 'Flutter', 'AppFrameworkInfo.plist'),
    )..createSync(recursive: true);
    template.writeAsStringSync('template contents');

    // Real framework
    environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .createSync(recursive: true);
    environment.buildDir.childFile('native_assets.json').createSync();

    // Input dSYM
    environment.buildDir
        .childDirectory('App.framework.dSYM')
        .childDirectory('Contents')
        .childDirectory('Resources')
        .childDirectory('DWARF')
        .childFile('App')
        .createSync(recursive: true);

    final Directory frameworkDirectory = environment.outputDir.childDirectory('App.framework');
    final File frameworkDirectoryBinary = frameworkDirectory.childFile('App');
    final File infoPlist = frameworkDirectory.childFile('Info.plist');

    // Replacing a previous output must leave the link target untouched.
    final File previous = environment.buildDir.childFile('previous.plist')
      ..writeAsStringSync('old');
    frameworkDirectory.childLink('Info.plist').createSync(previous.path, recursive: true);
    processManager.addCommands(<FakeCommand>[
      createPlutilFakeCommand(
        infoPlist,
        onRun: (_) {
          expect(
            fileSystem.typeSync(infoPlist.path, followLinks: false),
            FileSystemEntityType.file,
          );
          expect(infoPlist.readAsBytesSync(), template.readAsBytesSync());
        },
      ),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.FinderInfo',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.provenance',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>['codesign', '--force', '--sign', 'ABC123', frameworkDirectoryBinary.path],
      ),
    ]);

    await const ReleaseIosApplicationBundle().build(environment);
    expect(processManager, hasNoRemainingExpectations);

    expect(frameworkDirectoryBinary, exists);
    expect(previous.readAsStringSync(), 'old');
    expect(
      environment.outputDir
          .childDirectory('App.framework.dSYM')
          .childDirectory('Contents')
          .childDirectory('Resources')
          .childDirectory('DWARF')
          .childFile('App'),
      exists,
    );

    final Directory assetDirectory = frameworkDirectory.childDirectory('flutter_assets');
    expect(assetDirectory.childFile('kernel_blob.bin'), isNot(exists));
    expect(assetDirectory.childFile('vm_snapshot_data'), isNot(exists));
    expect(assetDirectory.childFile('isolate_snapshot_data'), isNot(exists));
    expect(assetDirectory.childFile('vmservice_snapshot.dill'), isNot(exists));
    expect(fakeAnalytics.sentEvents, isEmpty);
  });

  test('ProfileIosApplicationBundle depends on UnpackIosVmService', () {
    expect(const ProfileIosApplicationBundle().dependencies, const <Target>[
      AotAssemblyProfile(),
      InstallCodeAssets(),
      UnpackIosVmService(),
    ]);
  });

  group('DebugIosApplicationBundle simulator VMService stub', () {
    const bundle = DebugIosApplicationBundle();

    Environment createEnv(Map<String, String> defines, {Directory? outputDir}) => Environment.test(
      fileSystem.currentDirectory,
      defines: defines,
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: processManager,
      logger: logger,
      fileSystem: fileSystem,
      outputDir: outputDir,
      xcode: environment.xcode,
    );

    List<FakeCommand> setUpProfileBundleFixtures(Environment testEnvironment) {
      fileSystem.file('pubspec.yaml').writeAsStringSync('name: my_app');
      writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
      fileSystem
          .file(fileSystem.path.join('ios', 'Flutter', 'AppFrameworkInfo.plist'))
          .createSync(recursive: true);
      testEnvironment.buildDir
          .childDirectory('App.framework')
          .childFile('App')
          .createSync(recursive: true);
      testEnvironment.buildDir.childFile('native_assets.json').createSync(recursive: true);

      final Directory appFrameworkDir = testEnvironment.outputDir.childDirectory('App.framework');
      final File appBinary = appFrameworkDir.childFile('App');
      return <FakeCommand>[
        createPlutilFakeCommand(appFrameworkDir.childFile('Info.plist')),
        FakeCommand(command: <String>['xattr', '-r', '-d', 'com.apple.FinderInfo', appBinary.path]),
        FakeCommand(command: <String>['xattr', '-r', '-d', 'com.apple.provenance', appBinary.path]),
        FakeCommand(
          command: <String>[
            'codesign',
            '--force',
            '--sign',
            'ABC123',
            '--timestamp=none',
            appBinary.path,
          ],
        ),
      ];
    }

    test('resolveOutputs includes VMService.framework only in profile SwiftPM builds', () {
      List<String> vmServiceOutputs(Environment env) => <String>[
        env.outputDir.childFile('VMService.framework/VMService').path,
        env.outputDir.childFile('VMService.framework/Info.plist').path,
      ];

      expect(
        bundle.resolveOutputs(environment).sources.map((File file) => file.path),
        isNot(anyElement(isIn(vmServiceOutputs(environment)))),
      );

      final Environment debugSwiftPmEnv = createEnv(<String, String>{
        kBuildMode: 'debug',
        kBuildSwiftPackage: 'true',
      });
      expect(
        bundle.resolveOutputs(debugSwiftPmEnv).sources.map((File file) => file.path),
        isNot(anyElement(isIn(vmServiceOutputs(debugSwiftPmEnv)))),
      );

      final Environment profileNonSwiftPmEnv = createEnv(<String, String>{kBuildMode: 'profile'});
      expect(
        bundle.resolveOutputs(profileNonSwiftPmEnv).sources.map((File file) => file.path),
        isNot(anyElement(isIn(vmServiceOutputs(profileNonSwiftPmEnv)))),
      );

      final Environment profileSwiftPmEnv = createEnv(<String, String>{
        kBuildMode: 'profile',
        kBuildSwiftPackage: 'true',
      });
      expect(
        bundle.resolveOutputs(profileSwiftPmEnv).sources.map((File file) => file.path),
        containsAll(vmServiceOutputs(profileSwiftPmEnv)),
      );
    });

    test('build creates simulator stub VMService.framework in profile SwiftPM builds', () async {
      final Directory outputDir = fileSystem.directory('output');
      final Directory vmServiceFrameworkDirectory = outputDir.childDirectory('VMService.framework');
      final File staleDeviceFile = vmServiceFrameworkDirectory.childFile('stale_device_file')
        ..createSync(recursive: true);
      final File vmServiceBinary = vmServiceFrameworkDirectory.childFile('VMService');
      final File vmServiceInfoPlist = vmServiceFrameworkDirectory.childFile('Info.plist');

      final Environment testEnvironment = createEnv(<String, String>{
        kBuildMode: 'profile',
        kBuildSwiftPackage: 'true',
        kSdkRoot: 'path/to/iPhoneSimulator.sdk',
        kIosArchs: 'x86_64 arm64',
        kCodesignIdentity: 'ABC123',
      }, outputDir: outputDir);

      processManager.addCommands(<FakeCommand>[
        ...setUpProfileBundleFixtures(testEnvironment),
        FakeCommand(
          command: <String>[
            'xcrun',
            'clang',
            '-x',
            'c',
            '-arch',
            'x86_64',
            '-arch',
            'arm64',
            fileSystem.path.join('/.tmp_rand0', 'flutter_tools_stub_source.rand0', 'debug_app.cc'),
            '-dynamiclib',
            '-miphonesimulator-version-min=15.0',
            '-Xlinker',
            '-rpath',
            '-Xlinker',
            '@executable_path/Frameworks',
            '-Xlinker',
            '-rpath',
            '-Xlinker',
            '@loader_path/Frameworks',
            '-fapplication-extension',
            '-install_name',
            '@rpath/VMService.framework/VMService',
            '-isysroot',
            'path/to/iPhoneSimulator.sdk',
            '-o',
            vmServiceBinary.path,
          ],
        ),
        FakeCommand(
          command: <String>['xattr', '-r', '-d', 'com.apple.FinderInfo', vmServiceBinary.path],
        ),
        FakeCommand(
          command: <String>['xattr', '-r', '-d', 'com.apple.provenance', vmServiceBinary.path],
        ),
        FakeCommand(
          command: <String>[
            'codesign',
            '--force',
            '--sign',
            'ABC123',
            '--timestamp=none',
            vmServiceBinary.path,
          ],
        ),
      ]);

      await bundle.build(testEnvironment);

      expect(processManager, hasNoRemainingExpectations);
      expect(staleDeviceFile, isNot(exists));
      expect(vmServiceBinary, exists);
      expect(vmServiceInfoPlist, exists);
      final String plistContents = vmServiceInfoPlist.readAsStringSync();
      expect(plistContents, contains('<string>io.flutter.flutter.vmservice</string>'));
      expect(plistContents, contains('<string>VMService</string>'));
      expect(plistContents, contains('<string>iPhoneSimulator</string>'));
      expect(plistContents, contains('<string>15.0</string>'));
      expect(plistContents, contains('<string>profile</string>'));
      expect(plistContents, isNot(contains('iPhoneOS')));
    });

    test('build skips VMService.framework in profile mode without kBuildSwiftPackage', () async {
      final Directory outputDir = fileSystem.directory('output');
      final Environment testEnvironment = createEnv(<String, String>{
        kBuildMode: 'profile',
        kSdkRoot: 'path/to/iPhoneSimulator.sdk',
        kIosArchs: 'x86_64 arm64',
        kCodesignIdentity: 'ABC123',
      }, outputDir: outputDir);

      processManager.addCommands(setUpProfileBundleFixtures(testEnvironment));

      await bundle.build(testEnvironment);

      expect(processManager, hasNoRemainingExpectations);
      expect(outputDir.childDirectory('VMService.framework'), isNot(exists));
    });
  });

  test('ReleaseIosApplicationBundle sends archive success event', () async {
    environment.defines[kBuildMode] = 'release';
    environment.defines[kXcodeAction] = 'install';

    fileSystem
        .file(fileSystem.path.join('ios', 'Flutter', 'AppFrameworkInfo.plist'))
        .createSync(recursive: true);

    environment.buildDir
        .childDirectory('App.framework')
        .childFile('App')
        .createSync(recursive: true);
    environment.buildDir.childFile('native_assets.json').createSync();

    final Directory frameworkDirectory = environment.outputDir.childDirectory('App.framework');
    final File frameworkDirectoryBinary = frameworkDirectory.childFile('App');
    final File infoPlist = frameworkDirectory.childFile('Info.plist');
    processManager.addCommands(<FakeCommand>[
      createPlutilFakeCommand(infoPlist),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.FinderInfo',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>[
          'xattr',
          '-r',
          '-d',
          'com.apple.provenance',
          frameworkDirectoryBinary.path,
        ],
      ),
      FakeCommand(
        command: <String>['codesign', '--force', '--sign', '-', frameworkDirectoryBinary.path],
      ),
    ]);

    await const ReleaseIosApplicationBundle().build(environment);
    expect(
      fakeAnalytics.sentEvents,
      contains(
        Event.appleUsageEvent(workflow: 'assemble', parameter: 'ios-archive', result: 'success'),
      ),
    );
  });

  test('ReleaseIosApplicationBundle sends archive fail event', () async {
    environment.defines[kBuildMode] = 'release';
    environment.defines[kXcodeAction] = 'install';

    // Throws because the project files are not set up.
    await expectLater(
      () => const ReleaseIosApplicationBundle().build(environment),
      throwsA(const TypeMatcher<FileSystemException>()),
    );
    expect(
      fakeAnalytics.sentEvents,
      contains(
        Event.appleUsageEvent(workflow: 'assemble', parameter: 'ios-archive', result: 'fail'),
      ),
    );
  });

  test('AotAssemblyRelease throws exception if asked to build for simulator', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final environment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{
        kTargetPlatform: 'ios',
        kSdkRoot: 'path/to/iPhoneSimulator.sdk',
        kBuildMode: 'release',
        kIosArchs: 'x86_64',
      },
      processManager: processManager,
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      logger: logger,
      fileSystem: fileSystem,
    );

    expect(
      const AotAssemblyRelease().build(environment),
      throwsA(
        isException.having(
          (Exception exception) => exception.toString(),
          'description',
          contains('release/profile builds are only supported for physical devices.'),
        ),
      ),
    );
    expect(processManager, hasNoRemainingExpectations);
  });

  test('iOS targets throw ToolExit if sdk root is unrecognized iOS SDK', () async {
    const unsupportedSdkRoot = 'path/to/XROS1.0.sdk';
    const expectedErrorMessage =
        'Unsupported iOS SDK root "$unsupportedSdkRoot". Expected an iPhoneOS or iPhoneSimulator SDK. '
        "Flutter only supports building the iOS Runner for iOS; check the target's Base SDK "
        '(SDKROOT) and Supported Destinations in Xcode.';
    final fileSystem = MemoryFileSystem.test();
    final environment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{
        kTargetPlatform: 'ios',
        kSdkRoot: unsupportedSdkRoot,
        kBuildMode: 'release',
        kIosArchs: 'arm64',
      },
      processManager: processManager,
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      logger: logger,
      fileSystem: fileSystem,
    );

    await expectLater(
      const AotAssemblyRelease().build(environment),
      throwsToolExit(message: expectedErrorMessage),
    );
    await expectLater(
      const DebugUniversalFramework().build(environment),
      throwsToolExit(message: expectedErrorMessage),
    );
    await expectLater(
      const DebugUnpackIOS().build(environment),
      throwsToolExit(message: expectedErrorMessage),
    );
    await expectLater(
      const DebugIosLLDBInit().build(environment),
      throwsToolExit(message: expectedErrorMessage),
    );
    expect(processManager, hasNoRemainingExpectations);
  });

  test('AotAssemblyRelease throws exception if sdk root is missing', () async {
    final FileSystem fileSystem = MemoryFileSystem.test();
    final environment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{kTargetPlatform: 'ios'},
      processManager: processManager,
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      logger: logger,
      fileSystem: fileSystem,
    );
    environment.defines[kBuildMode] = 'release';
    environment.defines[kIosArchs] = 'x86_64';

    expect(
      const AotAssemblyRelease().build(environment),
      throwsA(
        isException.having(
          (Exception exception) => exception.toString(),
          'description',
          contains('required define SdkRoot but it was not provided'),
        ),
      ),
    );
    expect(processManager, hasNoRemainingExpectations);
  });

  group('copies Flutter.framework', () {
    late Directory outputDir;
    late File binary;
    late FakeCommand copyPhysicalFrameworkCommand;
    late FakeCommand chmodPhysicalFrameworkCommand;
    late FakeCommand chmodSimulatorFrameworkCommand;
    late FakeCommand copyPhysicalFrameworkDsymCommand;
    late FakeCommand copyPhysicalFrameworkDsymCommandFailure;
    late FakeCommand lipoCommandNonFatResult;
    late FakeCommand lipoVerifyArm64Command;
    late FakeCommand xattrCommand;
    late FakeCommand adHocCodesignCommand;

    setUp(() {
      final FileSystem fileSystem = MemoryFileSystem.test();
      outputDir = fileSystem.directory('output');
      binary = outputDir.childDirectory('Flutter.framework').childFile('Flutter');

      copyPhysicalFrameworkCommand = FakeCommand(
        command: <String>[
          'rsync',
          '-av',
          '--delete',
          '--filter',
          '- .DS_Store/',
          '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
          'Artifact.flutterFramework.TargetPlatform.ios.debug.EnvironmentType.physical',
          outputDir.path,
        ],
      );

      chmodPhysicalFrameworkCommand = FakeCommand(
        command: <String>[
          'chmod',
          '-R',
          'u+w',
          outputDir
              .childDirectory(
                'Artifact.flutterFramework.TargetPlatform.ios.debug.EnvironmentType.physical',
              )
              .path,
        ],
      );

      copyPhysicalFrameworkDsymCommand = FakeCommand(
        command: <String>[
          'rsync',
          '-av',
          '--delete',
          '--filter',
          '- .DS_Store/',
          '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
          'Artifact.flutterFrameworkDsym.TargetPlatform.ios.debug.EnvironmentType.physical',
          outputDir.path,
        ],
      );

      copyPhysicalFrameworkDsymCommandFailure = FakeCommand(
        command: <String>[
          'rsync',
          '-av',
          '--delete',
          '--filter',
          '- .DS_Store/',
          '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
          'Artifact.flutterFrameworkDsym.TargetPlatform.ios.debug.EnvironmentType.physical',
          outputDir.path,
        ],
        exitCode: 1,
      );

      lipoCommandNonFatResult = FakeCommand(
        command: <String>['lipo', '-info', binary.path],
        stdout: 'Non-fat file:',
      );

      lipoVerifyArm64Command = FakeCommand(
        command: <String>['lipo', binary.path, '-verify_arch', 'arm64'],
      );

      xattrCommand = FakeCommand(
        command: <String>['xattr', '-r', '-d', 'com.apple.FinderInfo', binary.path],
      );

      adHocCodesignCommand = FakeCommand(
        command: <String>['codesign', '--force', '--sign', '-', '--timestamp=none', binary.path],
      );

      chmodSimulatorFrameworkCommand = FakeCommand(
        command: <String>[
          'chmod',
          '-R',
          'u+w',
          outputDir
              .childDirectory(
                'Artifact.flutterFramework.TargetPlatform.ios.debug.EnvironmentType.simulator',
              )
              .path,
        ],
      );
    });

    test('iphonesimulator', () async {
      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'x86_64', kSdkRoot: 'path/to/iPhoneSimulator.sdk'},
      );

      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            'rsync',
            '-av',
            '--delete',
            '--filter',
            '- .DS_Store/',
            '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
            'Artifact.flutterFramework.TargetPlatform.ios.debug.EnvironmentType.simulator',
            outputDir.path,
          ],
          onRun: (_) => binary.createSync(recursive: true),
        ),
        chmodSimulatorFrameworkCommand,
        lipoCommandNonFatResult,
        FakeCommand(command: <String>['lipo', binary.path, '-verify_arch', 'x86_64']),
        xattrCommand,
        adHocCodesignCommand,
      ]);
      await const DebugUnpackIOS().build(environment);

      expect(
        logger.traceText,
        contains('Skipping lipo for non-fat file output/Flutter.framework/Flutter'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('fails when frameworks missing', () async {
      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64', kSdkRoot: 'path/to/iPhoneOS.sdk'},
      );
      processManager.addCommand(copyPhysicalFrameworkCommand);
      processManager.addCommand(chmodPhysicalFrameworkCommand);
      await expectLater(
        const DebugUnpackIOS().build(environment),
        throwsA(
          isException.having(
            (Exception exception) => exception.toString(),
            'description',
            contains('Flutter.framework/Flutter does not exist, cannot thin'),
          ),
        ),
      );
    });

    test('fails when framework dSYM copy fails', () async {
      binary.createSync(recursive: true);
      final Directory dSYM = fileSystem.directory(
        artifacts.getArtifactPath(
          Artifact.flutterFrameworkDsym,
          platform: TargetPlatform.ios,
          mode: BuildMode.debug,
          environmentType: EnvironmentType.physical,
        ),
      );
      dSYM.createSync(recursive: true);

      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64', kSdkRoot: 'path/to/iPhoneOS.sdk'},
      );
      processManager.addCommands(<FakeCommand>[
        copyPhysicalFrameworkCommand,
        chmodPhysicalFrameworkCommand,
        copyPhysicalFrameworkDsymCommandFailure,
      ]);
      await expectLater(
        const DebugUnpackIOS().build(environment),
        throwsA(
          isException.having(
            (Exception exception) => exception.toString(),
            'description',
            contains('Failed to copy framework dSYM'),
          ),
        ),
      );
    });

    test('fails when requested archs missing from framework', () async {
      binary.createSync(recursive: true);

      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64 x86_64', kSdkRoot: 'path/to/iPhoneOS.sdk'},
      );

      processManager.addCommands(<FakeCommand>[
        copyPhysicalFrameworkCommand,
        chmodPhysicalFrameworkCommand,
        FakeCommand(
          command: <String>['lipo', '-info', binary.path],
          stdout: 'Architectures in the fat file:',
        ),
        FakeCommand(command: <String>['lipo', binary.path, '-verify_arch', 'arm64'], exitCode: 1),
      ]);

      await expectLater(
        const DebugUnpackIOS().build(environment),
        throwsA(
          isException.having(
            (Exception exception) => exception.toString(),
            'description',
            contains(
              'does not contain architecture "arm64" (expected "arm64 x86_64").\n\n'
              'lipo -info:\nArchitectures in the fat file:',
            ),
          ),
        ),
      );
    });

    test('fails when lipo extract fails', () async {
      binary.createSync(recursive: true);

      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64 x86_64', kSdkRoot: 'path/to/iPhoneOS.sdk'},
      );

      processManager.addCommands(<FakeCommand>[
        copyPhysicalFrameworkCommand,
        chmodPhysicalFrameworkCommand,
        FakeCommand(
          command: <String>['lipo', '-info', binary.path],
          stdout: 'Architectures in the fat file:',
        ),
        FakeCommand(command: <String>['lipo', binary.path, '-verify_arch', 'arm64']),
        FakeCommand(command: <String>['lipo', binary.path, '-verify_arch', 'x86_64']),
        FakeCommand(
          command: <String>[
            'lipo',
            '-output',
            binary.path,
            '-extract',
            'arm64',
            '-extract',
            'x86_64',
            binary.path,
          ],
          exitCode: 1,
          stderr: 'lipo error',
        ),
      ]);

      await expectLater(
        const DebugUnpackIOS().build(environment),
        throwsA(
          isException.having(
            (Exception exception) => exception.toString(),
            'description',
            contains(
              'Failed to extract architectures "arm64 x86_64" for output/Flutter.framework/Flutter.\n\n'
              'stderr:\n'
              'lipo error\n\n'
              'lipo -info:\nArchitectures in the fat file:',
            ),
          ),
        ),
      );
    });

    group('CheckForLaunchRootViewControllerAccessDeprecation', () {
      test('Swift Positive', () async {
        final File file = fileSystem.file('AppDelegate.swift');
        file.writeAsStringSync('''
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {

    let controller : FlutterViewController = window?.rootViewController as! FlutterViewController
  }
}
''');
        await checkForLaunchRootViewControllerAccessDeprecationSwift(logger, file);
        expect(
          logger.warningText,
          startsWith(
            'AppDelegate.swift:6: warning: Flutter deprecation: Accessing rootViewController',
          ),
        );
      });

      test('Swift Negative', () async {
        final File file = fileSystem.file('AppDelegate.swift');
        file.writeAsStringSync('''
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
  }

  func doIt() {
    let controller : FlutterViewController = window?.rootViewController as! FlutterViewController
  }
}
''');
        await checkForLaunchRootViewControllerAccessDeprecationSwift(logger, file);
        expect(logger.warningText, equals(''));
      });

      test('Objc Positive', () async {
        final File file = fileSystem.file('AppDelegate.m');
        file.writeAsStringSync('''
@implementation AppDelegate

- (BOOL)application:(UIApplication*)application
    didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
  FlutterViewController* controller =
      (FlutterViewController*)self.window.rootViewController;
}

@end
''');
        await checkForLaunchRootViewControllerAccessDeprecationObjc(logger, file);
        expect(
          logger.warningText,
          startsWith('AppDelegate.m:6: warning: Flutter deprecation: Accessing rootViewController'),
        );
      });

      test('Objc Negative', () async {
        final File file = fileSystem.file('AppDelegate.m');
        file.writeAsStringSync('''
@implementation AppDelegate

- (BOOL)application:(UIApplication*)application
    didFinishLaunchingWithOptions:(NSDictionary*)launchOptions {
}

- (void)doIt {
 FlutterViewController* controller =
      (FlutterViewController*)self.window.rootViewController;
}

@end
''');
        await checkForLaunchRootViewControllerAccessDeprecationObjc(logger, file);
        expect(logger.warningText, equals(''));
      });
    });

    test('skips thin framework', () async {
      binary.createSync(recursive: true);

      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64', kSdkRoot: 'path/to/iPhoneOS.sdk'},
      );

      processManager.addCommands(<FakeCommand>[
        copyPhysicalFrameworkCommand,
        chmodPhysicalFrameworkCommand,
        lipoCommandNonFatResult,
        lipoVerifyArm64Command,
        xattrCommand,
        adHocCodesignCommand,
      ]);
      await const DebugUnpackIOS().build(environment);

      expect(
        logger.traceText,
        contains('Skipping lipo for non-fat file output/Flutter.framework/Flutter'),
      );

      expect(processManager, hasNoRemainingExpectations);
    });

    test('thins fat framework', () async {
      binary.createSync(recursive: true);

      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64 x86_64', kSdkRoot: 'path/to/iPhoneOS.sdk'},
      );

      processManager.addCommands(<FakeCommand>[
        copyPhysicalFrameworkCommand,
        chmodPhysicalFrameworkCommand,
        FakeCommand(
          command: <String>['lipo', '-info', binary.path],
          stdout: 'Architectures in the fat file:',
        ),
        FakeCommand(command: <String>['lipo', binary.path, '-verify_arch', 'arm64']),
        FakeCommand(command: <String>['lipo', binary.path, '-verify_arch', 'x86_64']),
        FakeCommand(
          command: <String>[
            'lipo',
            '-output',
            binary.path,
            '-extract',
            'arm64',
            '-extract',
            'x86_64',
            binary.path,
          ],
        ),
        xattrCommand,
        adHocCodesignCommand,
      ]);

      await const DebugUnpackIOS().build(environment);
      expect(processManager, hasNoRemainingExpectations);
    });

    test('strips framework', () async {
      binary.createSync(recursive: true);

      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64', kSdkRoot: 'path/to/iPhoneOS.sdk'},
      );

      processManager.addCommands(<FakeCommand>[
        copyPhysicalFrameworkCommand,
        chmodPhysicalFrameworkCommand,
        lipoCommandNonFatResult,
        lipoVerifyArm64Command,
        xattrCommand,
        adHocCodesignCommand,
      ]);
      await const DebugUnpackIOS().build(environment);

      expect(processManager, hasNoRemainingExpectations);
    });

    test('fails when codesign fails', () async {
      binary.createSync(recursive: true);

      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{
          kIosArchs: 'arm64',
          kSdkRoot: 'path/to/iPhoneOS.sdk',
          kCodesignIdentity: 'ABC123',
        },
      );

      processManager.addCommands(<FakeCommand>[
        copyPhysicalFrameworkCommand,
        chmodPhysicalFrameworkCommand,
        lipoCommandNonFatResult,
        lipoVerifyArm64Command,
        xattrCommand,
        FakeCommand(
          command: <String>[
            'codesign',
            '--force',
            '--sign',
            'ABC123',
            '--timestamp=none',
            binary.path,
          ],
          exitCode: 1,
          stderr: 'codesign error',
          stdout: 'codesign info',
        ),
      ]);

      await expectLater(
        const DebugUnpackIOS().build(environment),
        throwsA(
          isException.having(
            (Exception exception) => exception.toString(),
            'description',
            contains(
              'Failed to codesign output/Flutter.framework/Flutter with identity ABC123.\ncodesign info\ncodesign error',
            ),
          ),
        ),
      );

      expect(processManager, hasNoRemainingExpectations);
    });

    test('codesigns framework', () async {
      binary.createSync(recursive: true);
      final Directory dSYM = fileSystem.directory(
        artifacts.getArtifactPath(
          Artifact.flutterFrameworkDsym,
          platform: TargetPlatform.ios,
          mode: BuildMode.debug,
          environmentType: EnvironmentType.physical,
        ),
      );
      dSYM.createSync(recursive: true);

      final environment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{
          kIosArchs: 'arm64',
          kSdkRoot: 'path/to/iPhoneOS.sdk',
          kCodesignIdentity: 'ABC123',
        },
      );

      processManager.addCommands(<FakeCommand>[
        copyPhysicalFrameworkCommand,
        chmodPhysicalFrameworkCommand,
        copyPhysicalFrameworkDsymCommand,
        lipoCommandNonFatResult,
        lipoVerifyArm64Command,
        xattrCommand,
        FakeCommand(
          command: <String>[
            'codesign',
            '--force',
            '--sign',
            'ABC123',
            '--timestamp=none',
            binary.path,
          ],
        ),
      ]);
      await const DebugUnpackIOS().build(environment);

      expect(processManager, hasNoRemainingExpectations);
    });
  });

  group('UnpackIosVmService', () {
    const target = UnpackIosVmService();
    const vmServiceArtifact = 'Artifact.vmserviceFramework.TargetPlatform.ios.profile';

    test('declares expected inputs, outputs, and does not skip SwiftPM', () async {
      expect(target.inputs, const <Source>[
        Source.artifact(Artifact.vmserviceFramework, platform: .ios, mode: .profile),
      ]);
      expect(
        target.resolveOutputs(environment).sources.map((File file) => file.path),
        containsAll(<String>[
          environment.outputDir.childFile('VMService.framework/VMService').path,
          environment.outputDir.childFile('VMService.framework/Info.plist').path,
        ]),
      );

      expect(await target.canSkip(environment), isFalse);

      final swiftPmEnvironment = Environment.test(
        fileSystem.currentDirectory,
        defines: <String, String>{kBuildMode: 'profile', kBuildSwiftPackage: 'true'},
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        processManager: processManager,
        logger: logger,
        fileSystem: fileSystem,
      );
      expect(await target.canSkip(swiftPmEnvironment), isFalse);
      expect(await const ProfileUnpackIOS().canSkip(swiftPmEnvironment), isTrue);
    });

    test('copies, updates permissions, skips lipo for single-arch, and codesigns', () async {
      final Directory outputDir = fileSystem.directory('output');
      final File vmServiceBinary = outputDir
          .childDirectory('VMService.framework')
          .childFile('VMService');
      final testEnvironment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64', kCodesignIdentity: 'ABC123'},
      );

      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            'rsync',
            '-av',
            '--delete',
            '--filter',
            '- .DS_Store/',
            '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
            vmServiceArtifact,
            outputDir.path,
          ],
          onRun: (_) => vmServiceBinary.createSync(recursive: true),
        ),
        FakeCommand(
          command: <String>['chmod', '-R', 'u+w', outputDir.childDirectory(vmServiceArtifact).path],
        ),
        FakeCommand(
          command: <String>['lipo', '-info', vmServiceBinary.path],
          stdout: 'Non-fat file:',
        ),
        FakeCommand(command: <String>['lipo', vmServiceBinary.path, '-verify_arch', 'arm64']),
        FakeCommand(
          command: <String>['xattr', '-r', '-d', 'com.apple.FinderInfo', vmServiceBinary.path],
        ),
        FakeCommand(
          command: <String>['xattr', '-r', '-d', 'com.apple.provenance', vmServiceBinary.path],
        ),
        FakeCommand(
          command: <String>[
            'codesign',
            '--force',
            '--sign',
            'ABC123',
            '--timestamp=none',
            vmServiceBinary.path,
          ],
        ),
      ]);

      await target.build(testEnvironment);

      expect(
        logger.traceText,
        contains('Skipping lipo for non-fat file output/VMService.framework/VMService'),
      );
      expect(processManager, hasNoRemainingExpectations);
    });

    test('copies, updates permissions, thins fat framework, and ad-hoc codesigns', () async {
      final Directory outputDir = fileSystem.directory('output');
      final File vmServiceBinary = outputDir
          .childDirectory('VMService.framework')
          .childFile('VMService');
      final testEnvironment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64'},
      );

      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            'rsync',
            '-av',
            '--delete',
            '--filter',
            '- .DS_Store/',
            '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
            vmServiceArtifact,
            outputDir.path,
          ],
          onRun: (_) => vmServiceBinary.createSync(recursive: true),
        ),
        FakeCommand(
          command: <String>['chmod', '-R', 'u+w', outputDir.childDirectory(vmServiceArtifact).path],
        ),
        FakeCommand(
          command: <String>['lipo', '-info', vmServiceBinary.path],
          stdout: 'Architectures in the fat file: arm64 x86_64',
        ),
        FakeCommand(command: <String>['lipo', vmServiceBinary.path, '-verify_arch', 'arm64']),
        FakeCommand(
          command: <String>[
            'lipo',
            '-output',
            vmServiceBinary.path,
            '-extract',
            'arm64',
            vmServiceBinary.path,
          ],
        ),
        FakeCommand(
          command: <String>['xattr', '-r', '-d', 'com.apple.FinderInfo', vmServiceBinary.path],
        ),
        FakeCommand(
          command: <String>['xattr', '-r', '-d', 'com.apple.provenance', vmServiceBinary.path],
        ),
        FakeCommand(
          command: <String>[
            'codesign',
            '--force',
            '--sign',
            '-',
            '--timestamp=none',
            vmServiceBinary.path,
          ],
        ),
      ]);

      await target.build(testEnvironment);

      expect(processManager, hasNoRemainingExpectations);
    });

    test('throws MissingDefineException when kIosArchs is missing', () async {
      final Directory outputDir = fileSystem.directory('output');
      final missingIosArchsEnv = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
      );
      await expectLater(
        target.build(missingIosArchsEnv),
        throwsA(
          isA<MissingDefineException>().having(
            (MissingDefineException e) => e.define,
            'define',
            kIosArchs,
          ),
        ),
      );
    });

    test('throws Exception when binary does not exist', () async {
      final Directory outputDir = fileSystem.directory('output');
      final testEnvironment = Environment.test(
        fileSystem.currentDirectory,
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: fileSystem,
        outputDir: outputDir,
        defines: <String, String>{kIosArchs: 'arm64'},
      );

      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            'rsync',
            '-av',
            '--delete',
            '--filter',
            '- .DS_Store/',
            '--chmod=Du=rwx,Dgo=rx,Fu=rw,Fgo=r',
            vmServiceArtifact,
            outputDir.path,
          ],
        ),
        FakeCommand(
          command: <String>['chmod', '-R', 'u+w', outputDir.childDirectory(vmServiceArtifact).path],
        ),
      ]);

      await expectLater(
        target.build(testEnvironment),
        throwsA(
          isException.having(
            (Exception exception) => exception.toString(),
            'description',
            contains('output/VMService.framework/VMService does not exist, cannot thin'),
          ),
        ),
      );
      expect(processManager, hasNoRemainingExpectations);
    });
  });

  group('DebugIosLLDBInit', () {
    late MemoryFileSystem testFileSystem;

    setUp(() {
      testFileSystem = MemoryFileSystem.test();
    });

    test('prints warning if missing LLDB Init File in all schemes', () async {
      const projectPath = 'path/to/project';
      testFileSystem.directory(projectPath).createSync(recursive: true);
      final Directory projectDirectory = testFileSystem.directory(projectPath);
      projectDirectory.childFile('pubspec.yaml').writeAsStringSync('''
flutter:
  module:
    iosBundleIdentifier: com.example.my_module
''');
      final testEnvironment = Environment.test(
        testFileSystem.currentDirectory,
        defines: <String, String>{kTargetPlatform: 'ios'},
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: testFileSystem,
        projectDir: projectDirectory,
      );
      testEnvironment.defines
        ..[kIosArchs] = 'arm64'
        ..[kSdkRoot] = 'path/to/iPhoneOS.sdk'
        ..[kBuildMode] = 'debug'
        ..[kSrcRoot] = projectPath
        ..[kTargetDeviceOSVersion] = '26.0.0';

      await const DebugIosLLDBInit().build(testEnvironment);

      expect(
        logger.errorText,
        contains('warning: Debugging Flutter on new iOS versions requires an LLDB Init File.'),
      );
    });

    test('skips if not a module', () async {
      const projectPath = 'path/to/project';
      testFileSystem.directory(projectPath).createSync(recursive: true);
      final Directory projectDirectory = testFileSystem.directory(projectPath);
      final testEnvironment = Environment.test(
        testFileSystem.currentDirectory,
        defines: <String, String>{kTargetPlatform: 'ios'},
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: testFileSystem,
        projectDir: projectDirectory,
      );
      testEnvironment.defines
        ..[kIosArchs] = 'arm64'
        ..[kSdkRoot] = 'path/to/iPhoneOS.sdk'
        ..[kBuildMode] = 'debug'
        ..[kSrcRoot] = projectPath
        ..[kTargetDeviceOSVersion] = '26.0.0';

      await const DebugIosLLDBInit().build(testEnvironment);

      expect(
        logger.errorText,
        isNot(
          contains('warning: Debugging Flutter on new iOS versions requires an LLDB Init File.'),
        ),
      );
    });

    test('skips if targetting simulator', () async {
      const projectPath = 'path/to/project';
      testFileSystem.directory(projectPath).createSync(recursive: true);
      final Directory projectDirectory = testFileSystem.directory(projectPath);
      projectDirectory.childFile('pubspec.yaml').writeAsStringSync('''
flutter:
  module:
    iosBundleIdentifier: com.example.my_module
''');
      final testEnvironment = Environment.test(
        testFileSystem.currentDirectory,
        defines: <String, String>{kTargetPlatform: 'ios'},
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: testFileSystem,
        projectDir: projectDirectory,
      );
      testEnvironment.defines
        ..[kIosArchs] = 'arm64'
        ..[kSdkRoot] = 'path/to/iPhoneSimulator.sdk'
        ..[kBuildMode] = 'debug'
        ..[kSrcRoot] = projectPath
        ..[kTargetDeviceOSVersion] = '26.0.0';

      await const DebugIosLLDBInit().build(testEnvironment);
      expect(
        logger.errorText,
        isNot(
          contains('warning: Debugging Flutter on new iOS versions requires an LLDB Init File.'),
        ),
      );
    });

    test('skips if iOS version is less than 26.0', () async {
      const projectPath = 'path/to/project';
      testFileSystem.directory(projectPath).createSync(recursive: true);
      final Directory projectDirectory = testFileSystem.directory(projectPath);
      projectDirectory.childFile('pubspec.yaml').writeAsStringSync('''
flutter:
  module:
    iosBundleIdentifier: com.example.my_module
''');
      final testEnvironment = Environment.test(
        testFileSystem.currentDirectory,
        defines: <String, String>{kTargetPlatform: 'ios'},
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: testFileSystem,
        projectDir: projectDirectory,
      );
      testEnvironment.defines
        ..[kIosArchs] = 'arm64'
        ..[kSdkRoot] = 'path/to/iPhoneOS.sdk'
        ..[kBuildMode] = 'debug'
        ..[kSrcRoot] = projectPath
        ..[kTargetDeviceOSVersion] = '18.3.1';

      await const DebugIosLLDBInit().build(testEnvironment);
      expect(
        logger.errorText,
        isNot(
          contains('warning: Debugging Flutter on new iOS versions requires an LLDB Init File.'),
        ),
      );
    });

    test('does not throw error if there is an LLDB Init File in any scheme', () async {
      const projectPath = 'path/to/project';
      testFileSystem.directory(projectPath).createSync(recursive: true);
      testFileSystem
          .directory(projectPath)
          .childDirectory('MyProject.xcodeproj')
          .childDirectory('xcshareddata')
          .childDirectory('xcschemes')
          .childFile('MyProject.xcscheme')
        ..createSync(recursive: true)
        ..writeAsStringSync(r'customLLDBInitFile = "some/path/.lldbinit"');
      final Directory projectDirectory = testFileSystem.directory(projectPath);
      projectDirectory.childFile('pubspec.yaml').writeAsStringSync('''
flutter:
  module:
    iosBundleIdentifier: com.example.my_module
''');
      final testEnvironment = Environment.test(
        testFileSystem.currentDirectory,
        defines: <String, String>{kTargetPlatform: 'ios'},
        processManager: processManager,
        artifacts: artifacts,
        featureFlags: TestFeatureFlags(),
        logger: logger,
        fileSystem: testFileSystem,
        projectDir: projectDirectory,
      );
      testEnvironment.defines
        ..[kIosArchs] = 'arm64'
        ..[kSdkRoot] = 'path/to/iPhoneOS.sdk'
        ..[kBuildMode] = 'debug'
        ..[kSrcRoot] = projectPath
        ..[kTargetDeviceOSVersion] = '26.0.0';

      await const DebugIosLLDBInit().build(testEnvironment);
    });
  });
}

class FakeXcodeProjectInterpreter extends Fake implements XcodeProjectInterpreter {
  FakeXcodeProjectInterpreter({
    this.isInstalled = true,
    this.version,
    this.schemes = const <String>['Runner'],
  });

  @override
  final bool isInstalled;

  @override
  final Version? version;

  List<String> schemes;

  @override
  Future<XcodeProjectInfo?> getInfo(
    XcodeBasedProject xcodeProject, {
    required Directory buildDirectory,
    String? projectFilename,
  }) async {
    return XcodeProjectInfo(<String>[], <String>[], schemes, BufferLogger.test());
  }
}
