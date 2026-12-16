// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/exceptions.dart';
import 'package:flutter_tools/src/build_system/targets/common.dart';
import 'package:flutter_tools/src/build_system/targets/ios.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:test/fake.dart';

import '../../../src/common.dart';
import '../../../src/fake_process_manager.dart';
import '../../../src/fakes.dart';
import '../../../src/package_config.dart';

const kBoundaryKey = '4d2d9609-c662-4571-afde-31410f96caa6';
const kElfAot = '--snapshot_kind=app-aot-elf';
const kMachoDylibAot = '--snapshot_kind=app-aot-macho-dylib';

void main() {
  late FakeProcessManager processManager;
  late Environment androidEnvironment;
  late Environment iosEnvironment;
  late Artifacts artifacts;
  late FileSystem fileSystem;
  late Logger logger;

  setUp(() {
    processManager = FakeProcessManager.empty();
    logger = BufferLogger.test();
    artifacts = Artifacts.test();
    fileSystem = MemoryFileSystem.test();
    androidEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{
        kBuildMode: BuildMode.profile.cliName,
        kTargetPlatform: TargetPlatform.android_arm.getName(),
      },
      inputs: <String, String>{},
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: processManager,
      fileSystem: fileSystem,
      logger: logger,
    );
    androidEnvironment.buildDir.createSync(recursive: true);
    iosEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{
        kBuildMode: BuildMode.profile.cliName,
        kTargetPlatform: TargetPlatform.ios.getName(),
      },
      inputs: <String, String>{},
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      processManager: processManager,
      fileSystem: fileSystem,
      logger: logger,
      projectFactory: FlutterProjectFactory(
        config: Config.test(directory: fileSystem.currentDirectory, logger: logger),
        fileSystem: fileSystem,
        logger: logger,
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(
          schemes: <String>['Runner', 'chocolate'],
        ),
      ),
      xcode: Xcode.test(
        toolContext: FakeToolContext.macosHost(
          fs: fileSystem,
          logger: logger,
          processManager: processManager,
        ),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      ),
    );
    iosEnvironment.buildDir.createSync(recursive: true);
  });

  test('KernelSnapshot throws error if missing build mode', () async {
    androidEnvironment.defines.remove(kBuildMode);
    expect(
      const KernelSnapshot().build(androidEnvironment),
      throwsA(isA<MissingDefineException>()),
    );
  });

  test('KernelSnapshot handles null result from kernel compilation', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final String build = androidEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.android_arm,
      mode: BuildMode.profile,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          ...buildModeOptions(BuildMode.profile, <String>[]),
          '--track-creation-locations',
          '--aot',
          '--tfa',
          '--target-os',
          'android',
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--verbosity=error',
          '--recorded-uses=$build/recorded_uses.json',
          'file:///lib/main.dart',
        ],
        exitCode: 1,
      ),
    ]);

    await expectLater(() => const KernelSnapshot().build(androidEnvironment), throwsException);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot does use track widget creation on profile builds', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final String build = androidEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.android_arm,
      mode: BuildMode.profile,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          ...buildModeOptions(BuildMode.profile, <String>[]),
          '--track-creation-locations',
          '--aot',
          '--tfa',
          '--target-os',
          'android',
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--verbosity=error',
          '--recorded-uses=$build/recorded_uses.json',
          'file:///lib/main.dart',
        ],
        stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
        onRun: (_) {
          fileSystem.file('$build/recorded_uses.json').createSync();
        },
      ),
    ]);

    await const KernelSnapshot().build(androidEnvironment);

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot correctly handles an empty string in ExtraFrontEndOptions', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final String build = androidEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.android_arm,
      mode: BuildMode.profile,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          ...buildModeOptions(BuildMode.profile, <String>[]),
          '--track-creation-locations',
          '--aot',
          '--tfa',
          '--target-os',
          'android',
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--verbosity=error',
          '--recorded-uses=$build/recorded_uses.json',
          'file:///lib/main.dart',
        ],
        stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
        onRun: (_) {
          fileSystem.file('$build/recorded_uses.json').createSync();
        },
      ),
    ]);

    await const KernelSnapshot().build(androidEnvironment..defines[kExtraFrontEndOptions] = '');

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot correctly forwards FrontendServerStarterPath', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final String build = androidEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.android_arm,
      mode: BuildMode.profile,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartBinary),
          'path/to/frontend_server_starter.dart',
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          ...buildModeOptions(BuildMode.profile, <String>[]),
          '--track-creation-locations',
          '--aot',
          '--tfa',
          '--target-os',
          'android',
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--verbosity=error',
          '--recorded-uses=$build/recorded_uses.json',
          'file:///lib/main.dart',
        ],
        stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
        onRun: (_) {
          fileSystem.file('$build/recorded_uses.json').createSync();
        },
      ),
    ]);

    await const KernelSnapshot().build(
      androidEnvironment
        ..defines[kFrontendServerStarterPath] = 'path/to/frontend_server_starter.dart',
    );

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot correctly forwards ExtraFrontEndOptions', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final String build = androidEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.android_arm,
      mode: BuildMode.profile,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          ...buildModeOptions(BuildMode.profile, <String>[]),
          '--track-creation-locations',
          '--aot',
          '--tfa',
          '--target-os',
          'android',
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--verbosity=error',
          'foo',
          'bar',
          '--recorded-uses=$build/recorded_uses.json',
          'file:///lib/main.dart',
        ],
        stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
        onRun: (_) {
          fileSystem.file('$build/recorded_uses.json').createSync();
        },
      ),
    ]);

    await const KernelSnapshot().build(
      androidEnvironment..defines[kExtraFrontEndOptions] = 'foo,bar',
    );

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot can disable track-widget-creation on debug builds', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');

    final String build = androidEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.android_arm,
      mode: BuildMode.debug,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          ...buildModeOptions(BuildMode.debug, <String>[]),
          '--no-link-platform',
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--incremental',
          '--initialize-from-dill',
          '$build/app.dill',
          '--verbosity=error',
          'file:///lib/main.dart',
        ],
        stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
      ),
    ]);

    await const KernelSnapshot().build(
      androidEnvironment
        ..defines[kBuildMode] = BuildMode.debug.cliName
        ..defines[kTrackWidgetCreation] = 'false',
    );

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot forces platform linking on debug for darwin target platforms', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final String build = androidEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.darwin,
      mode: BuildMode.debug,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          ...buildModeOptions(BuildMode.debug, <String>[]),
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--incremental',
          '--initialize-from-dill',
          '$build/app.dill',
          '--verbosity=error',
          'file:///lib/main.dart',
        ],
        stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
      ),
    ]);

    await const KernelSnapshot().build(
      androidEnvironment
        ..defines[kTargetPlatform] = TargetPlatform.darwin.getName()
        ..defines[kBuildMode] = BuildMode.debug.cliName
        ..defines[kTrackWidgetCreation] = 'false',
    );

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot sets flavor in dartDefines if found in environment variable for non ios/darwin app', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final String build = androidEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.android,
      mode: BuildMode.debug,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          '-D$kAppFlavor=strawberry',
          ...buildModeOptions(BuildMode.debug, <String>[]),
          '--no-link-platform',
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--incremental',
          '--initialize-from-dill',
          '$build/app.dill',
          '--verbosity=error',
          'file:///lib/main.dart',
        ],
        stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
      ),
    ]);
  });

  test(
    'KernelSnapshot sets flavor in dartDefines from Xcode build configuration if ios app',
    () async {
      fileSystem.file('.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
      final String build = iosEnvironment.buildDir.path;
      final String flutterPatchedSdkPath = artifacts.getArtifactPath(
        Artifact.flutterPatchedSdkPath,
        platform: TargetPlatform.ios,
        mode: BuildMode.debug,
      );
      fileSystem.directory('/ios/Runner.xcodeproj').createSync(recursive: true);
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
            artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
            '--sdk-root',
            '$flutterPatchedSdkPath/',
            '--target=flutter',
            '--no-print-incremental-dependencies',
            '-D$kAppFlavor=chocolate',
            ...buildModeOptions(BuildMode.debug, <String>[]),
            '--no-link-platform',
            '--packages',
            '/.dart_tool/package_config.json',
            '--output-dill',
            '$build/app.dill',
            '--depfile',
            '$build/kernel_snapshot_program.d',
            '--incremental',
            '--initialize-from-dill',
            '$build/app.dill',
            '--verbosity=error',
            'file:///lib/main.dart',
          ],
          stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
        ),
      ]);

      await const KernelSnapshot().build(
        iosEnvironment
          ..defines[kTargetPlatform] = TargetPlatform.ios.getName()
          ..defines[kBuildMode] = BuildMode.debug.cliName
          ..defines[kFlavor] = 'strawberry'
          ..defines[kXcodeConfiguration] = 'Debug-chocolate'
          ..defines[kTrackWidgetCreation] = 'false',
      );

      expect(processManager, hasNoRemainingExpectations);
    },
  );

  test(
    'KernelSnapshot sets flavor in dartDefines from Xcode build configuration if macos app',
    () async {
      fileSystem.file('.dart_tool/package_config.json')
        ..createSync(recursive: true)
        ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
      final String build = iosEnvironment.buildDir.path;
      final String flutterPatchedSdkPath = artifacts.getArtifactPath(
        Artifact.flutterPatchedSdkPath,
        platform: TargetPlatform.darwin,
        mode: BuildMode.debug,
      );
      fileSystem.directory('/macos/Runner.xcodeproj').createSync(recursive: true);
      processManager.addCommands(<FakeCommand>[
        FakeCommand(
          command: <String>[
            artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
            artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
            '--sdk-root',
            '$flutterPatchedSdkPath/',
            '--target=flutter',
            '--no-print-incremental-dependencies',
            '-D$kAppFlavor=chocolate',
            ...buildModeOptions(BuildMode.debug, <String>[]),
            '--packages',
            '/.dart_tool/package_config.json',
            '--output-dill',
            '$build/app.dill',
            '--depfile',
            '$build/kernel_snapshot_program.d',
            '--incremental',
            '--initialize-from-dill',
            '$build/app.dill',
            '--verbosity=error',
            'file:///lib/main.dart',
          ],
          stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
        ),
      ]);

      await const KernelSnapshot().build(
        iosEnvironment
          ..defines[kTargetPlatform] = TargetPlatform.darwin.getName()
          ..defines[kBuildMode] = BuildMode.debug.cliName
          ..defines[kFlavor] = 'strawberry'
          ..defines[kXcodeConfiguration] = 'Debug-chocolate'
          ..defines[kTrackWidgetCreation] = 'false',
      );

      expect(processManager, hasNoRemainingExpectations);
    },
  );

  test('KernelSnapshot does not add kAppFlavor twice to Dart defines', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final String build = iosEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.darwin,
      mode: BuildMode.debug,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          '-D$kAppFlavor=strawberry',
          ...buildModeOptions(BuildMode.debug, <String>[]),
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--incremental',
          '--initialize-from-dill',
          '$build/app.dill',
          '--verbosity=error',
          'file:///lib/main.dart',
        ],
        stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $build/app.dill 0\n',
      ),
    ]);

    await const KernelSnapshot().build(
      iosEnvironment
        ..defines[kTargetPlatform] = TargetPlatform.darwin.getName()
        ..defines[kBuildMode] = BuildMode.debug.cliName
        ..defines[kDartDefines] = base64Encode(utf8.encode('FLUTTER_APP_FLAVOR=vanilla'))
        ..defines[kFlavor] = 'strawberry'
        ..defines[kTrackWidgetCreation] = 'false',
    );

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot does use track widget creation on debug builds', () async {
    fileSystem.file('.dart_tool/package_config.json')
      ..createSync(recursive: true)
      ..writeAsStringSync('{"configVersion": 2, "packages":[]}');
    final testEnvironment = Environment.test(
      fileSystem.currentDirectory,
      defines: <String, String>{
        kBuildMode: BuildMode.debug.cliName,
        kTargetPlatform: TargetPlatform.android_arm.getName(),
      },
      processManager: processManager,
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      fileSystem: fileSystem,
      logger: logger,
    );
    testEnvironment.buildDir.createSync(recursive: true);
    final String build = testEnvironment.buildDir.path;
    final String flutterPatchedSdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      platform: TargetPlatform.android_arm,
      mode: BuildMode.debug,
    );
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
          artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
          '--sdk-root',
          '$flutterPatchedSdkPath/',
          '--target=flutter',
          '--no-print-incremental-dependencies',
          ...buildModeOptions(BuildMode.debug, <String>[]),
          '--track-creation-locations',
          '--no-link-platform',
          '--packages',
          '/.dart_tool/package_config.json',
          '--output-dill',
          '$build/app.dill',
          '--depfile',
          '$build/kernel_snapshot_program.d',
          '--incremental',
          '--initialize-from-dill',
          '$build/app.dill',
          '--verbosity=error',
          'file:///lib/main.dart',
        ],
        stdout:
            'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey /build/653e11a8e6908714056a57cd6b4f602a/app.dill 0\n',
      ),
    ]);

    await const KernelSnapshot().build(testEnvironment);

    expect(processManager, hasNoRemainingExpectations);
  });

  test('AotElfProfile Produces correct output directory', () async {
    final String build = androidEnvironment.buildDir.path;
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(
            Artifact.genSnapshot,
            platform: TargetPlatform.android_arm,
            mode: BuildMode.profile,
          ),
          '--deterministic',
          kElfAot,
          '--elf=$build/app.so',
          '--no-use-integer-division',
          '$build/app.dill',
        ],
      ),
    ]);
    androidEnvironment.buildDir.childFile('app.dill').createSync(recursive: true);
    androidEnvironment.buildDir.childFile('native_assets.json').createSync();

    await const AotElfProfile(TargetPlatform.android_arm).build(androidEnvironment);

    expect(processManager, hasNoRemainingExpectations);
  });

  test('AotElfRelease configures gen_snapshot with code size directory', () async {
    androidEnvironment.defines[kCodeSizeDirectory] = 'code_size_1';
    final String build = androidEnvironment.buildDir.path;
    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(
            Artifact.genSnapshot,
            platform: TargetPlatform.android_arm,
            mode: BuildMode.profile,
          ),
          '--deterministic',
          '--write-v8-snapshot-profile-to=code_size_1/snapshot.android-arm.json',
          '--trace-precompiler-to=code_size_1/trace.android-arm.json',
          kElfAot,
          '--elf=$build/app.so',
          '--no-use-integer-division',
          '$build/app.dill',
        ],
      ),
    ]);
    androidEnvironment.buildDir.childFile('app.dill').createSync(recursive: true);
    androidEnvironment.buildDir.childFile('native_assets.json').createSync();

    await const AotElfRelease(TargetPlatform.android_arm).build(androidEnvironment);

    expect(processManager, hasNoRemainingExpectations);
  });

  test('AotElfProfile throws error if missing build mode', () async {
    androidEnvironment.defines.remove(kBuildMode);

    expect(
      const AotElfProfile(TargetPlatform.android_arm).build(androidEnvironment),
      throwsA(isA<MissingDefineException>()),
    );
  });

  test('AotElfProfile throws error if missing target platform', () async {
    androidEnvironment.defines.remove(kTargetPlatform);

    expect(
      const AotElfProfile(TargetPlatform.android_arm).build(androidEnvironment),
      throwsA(isA<MissingDefineException>()),
    );
  });

  test('AotAssemblyProfile throws error if missing build mode', () async {
    iosEnvironment.defines.remove(kBuildMode);

    expect(
      const AotAssemblyProfile().build(iosEnvironment),
      throwsA(isA<MissingDefineException>()),
    );
  });

  test('AotAssemblyProfile throws error if missing target platform', () async {
    iosEnvironment.defines.remove(kTargetPlatform);

    expect(
      const AotAssemblyProfile().build(iosEnvironment),
      throwsA(isA<MissingDefineException>()),
    );
  });

  test('AotAssemblyProfile throws error if built for non-iOS platform', () async {
    expect(const AotAssemblyProfile().build(androidEnvironment), throwsException);
  });

  test('AotAssemblyRelease configures gen_snapshot with code size directory', () async {
    iosEnvironment.defines[kCodeSizeDirectory] = 'code_size_1';
    iosEnvironment.defines[kIosArchs] = 'arm64';
    iosEnvironment.defines[kSdkRoot] = 'path/to/iPhoneOS.sdk';
    final String build = iosEnvironment.buildDir.path;
    processManager.addCommands(<FakeCommand>[
      const FakeCommand(
        command: <String>['xcrun', '--sdk', 'path/to/iPhoneOS.sdk', '--show-sdk-version'],
        stdout: '15.0',
      ),
      FakeCommand(
        command: <String>[
          // This path is not known by the cache due to the iOS gen_snapshot split.
          'Artifact.genSnapshotArm64.TargetPlatform.ios.profile',
          '--deterministic',
          '--write-v8-snapshot-profile-to=code_size_1/snapshot.arm64.json',
          '--trace-precompiler-to=code_size_1/trace.arm64.json',
          kMachoDylibAot,
          '--macho=$build/arm64/App.framework/App',
          '--macho-object=$build/arm64/app.o',
          '--macho-min-os-version=15.0',
          '--macho-sdk-version=15.0',
          '--macho-rpath=@executable_path/Frameworks,@loader_path/Frameworks',
          '--macho-install-name=@rpath/App.framework/App',
          '$build/app.dill',
        ],
      ),
      FakeCommand(
        command: <String>[
          'xcrun',
          'dsymutil',
          '-o',
          '$build/arm64/App.framework.dSYM',
          '$build/arm64/App.framework/App',
        ],
      ),
      FakeCommand(
        command: <String>[
          'xcrun',
          'strip',
          '-x',
          '$build/arm64/App.framework/App',
          '-o',
          '$build/arm64/App.framework/App',
        ],
      ),
      FakeCommand(
        command: <String>[
          'lipo',
          '$build/arm64/App.framework/App',
          '-create',
          '-output',
          '$build/App.framework/App',
        ],
      ),
    ]);

    await const AotAssemblyProfile().build(iosEnvironment);

    expect(processManager, hasNoRemainingExpectations);
  });

  test('kExtraGenSnapshotOptions passes values to gen_snapshot', () async {
    androidEnvironment.defines[kExtraGenSnapshotOptions] = 'foo,bar,baz=2';
    androidEnvironment.defines[kBuildMode] = BuildMode.profile.cliName;
    final String build = androidEnvironment.buildDir.path;

    processManager.addCommands(<FakeCommand>[
      FakeCommand(
        command: <String>[
          artifacts.getArtifactPath(
            Artifact.genSnapshot,
            platform: TargetPlatform.android_arm,
            mode: BuildMode.profile,
          ),
          '--deterministic',
          'foo',
          'bar',
          'baz=2',
          kElfAot,
          '--elf=$build/app.so',
          '--no-use-integer-division',
          '$build/app.dill',
        ],
      ),
    ]);

    await const AotElfRelease(TargetPlatform.android_arm).build(androidEnvironment);

    expect(processManager, hasNoRemainingExpectations);
  });

  test('CopyFlutterBundle copies vmservice_snapshot.dill in debug mode', () async {
    final environment = Environment.test(
      fileSystem.currentDirectory,
      outputDir: fileSystem.directory('out')..createSync(),
      defines: <String, String>{kBuildMode: BuildMode.debug.cliName},
      processManager: processManager,
      artifacts: artifacts,
      featureFlags: TestFeatureFlags(),
      fileSystem: fileSystem,
      logger: logger,
    );
    environment.buildDir.createSync(recursive: true);
    environment.buildDir.childFile('app.dill').createSync();
    environment.buildDir.childFile('native_assets.json').createSync();
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.vmSnapshotData, mode: BuildMode.debug))
        .createSync(recursive: true);
    fileSystem
        .file(artifacts.getArtifactPath(Artifact.isolateSnapshotData, mode: BuildMode.debug))
        .createSync(recursive: true);
    fileSystem.file(artifacts.getArtifactPath(Artifact.vmserviceKernelDill, mode: BuildMode.debug))
      ..createSync(recursive: true)
      ..writeAsStringSync('vmservice dill');

    await const CopyFlutterBundle().build(environment);

    expect(
      environment.outputDir.childFile('vmservice_snapshot.dill').readAsStringSync(),
      'vmservice dill',
    );
  });

  test('KernelSnapshot forwards supported kExtensionTargetOs and omits unsupported ones', () async {
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'app');
    final String sdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      mode: BuildMode.release,
    );
    final cases = <(String dirName, String targetOs, List<String> targetOsArgs)>[
      ('linux', 'linux', const <String>['--target-os', 'linux']),
      ('custom_os', 'custom_os', const <String>[]),
    ];

    for (final (String dirName, String targetOs, List<String> targetOsArgs) in cases) {
      final env = Environment.test(
        fileSystem.currentDirectory,
        artifacts: artifacts,
        buildDir: fileSystem.directory('/.dart_tool/flutter_build/$dirName'),
        defines: <String, String>{
          kBuildMode: BuildMode.release.cliName,
          kTargetPlatform: 'custom-embedder-arm64',
          kExtensionTargetOs: targetOs,
        },
        featureFlags: TestFeatureFlags(),
        fileSystem: fileSystem,
        logger: logger,
        processManager: processManager,
      )..buildDir.createSync(recursive: true);
      final String buildDir = env.buildDir.path;
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
            artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
            '--sdk-root',
            '$sdkPath/',
            '--target=flutter',
            '--no-print-incremental-dependencies',
            ...buildModeOptions(BuildMode.release, <String>[]),
            '--aot',
            '--tfa',
            ...targetOsArgs,
            '--packages',
            '/.dart_tool/package_config.json',
            '--output-dill',
            '$buildDir/app.dill',
            '--depfile',
            '$buildDir/kernel_snapshot_program.d',
            '--verbosity=error',
            '--recorded-uses=$buildDir/recorded_uses.json',
            'package:app/main.dart',
          ],
          stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $buildDir/app.dill 0\n',
          onRun: (_) {
            fileSystem.file('$buildDir/recorded_uses.json').createSync();
          },
        ),
      );
      await const KernelSnapshot().build(env);
    }

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot links platform kernel in debug mode based on kExtensionTargetOs', () async {
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'app');
    final String sdkPath = artifacts.getArtifactPath(
      Artifact.flutterPatchedSdkPath,
      mode: BuildMode.debug,
    );
    final cases = <(String targetOs, bool linkPlatform)>[('custom_os', true), ('android', false)];

    for (final (String targetOs, bool linkPlatform) in cases) {
      final env = Environment.test(
        fileSystem.currentDirectory,
        artifacts: artifacts,
        buildDir: fileSystem.directory('/.dart_tool/flutter_build/${targetOs}_debug'),
        defines: <String, String>{
          kBuildMode: BuildMode.debug.cliName,
          kTargetPlatform: 'custom-embedder-arm64',
          kExtensionTargetOs: targetOs,
        },
        featureFlags: TestFeatureFlags(),
        fileSystem: fileSystem,
        logger: logger,
        processManager: processManager,
      )..buildDir.createSync(recursive: true);
      final String buildDir = env.buildDir.path;
      processManager.addCommand(
        FakeCommand(
          command: <String>[
            artifacts.getArtifactPath(Artifact.engineDartAotRuntime),
            artifacts.getArtifactPath(Artifact.frontendServerSnapshotForEngineDartSdk),
            '--sdk-root',
            '$sdkPath/',
            '--target=flutter',
            '--no-print-incremental-dependencies',
            ...buildModeOptions(BuildMode.debug, <String>[]),
            '--track-creation-locations',
            if (!linkPlatform) '--no-link-platform',
            '--packages',
            '/.dart_tool/package_config.json',
            '--output-dill',
            '$buildDir/app.dill',
            '--depfile',
            '$buildDir/kernel_snapshot_program.d',
            '--incremental',
            '--initialize-from-dill',
            '$buildDir/app.dill',
            '--verbosity=error',
            'package:app/main.dart',
          ],
          stdout: 'result $kBoundaryKey\n$kBoundaryKey\n$kBoundaryKey $buildDir/app.dill 0\n',
        ),
      );
      await const KernelSnapshot().build(env);
    }

    expect(processManager, hasNoRemainingExpectations);
  });

  test('KernelSnapshot throws on unknown TargetPlatform without extension defines', () async {
    final env = Environment.test(
      fileSystem.currentDirectory,
      artifacts: artifacts,
      defines: <String, String>{
        kBuildMode: BuildMode.release.cliName,
        kTargetPlatform: 'unknown-platform',
      },
      featureFlags: TestFeatureFlags(),
      fileSystem: fileSystem,
      logger: logger,
      processManager: processManager,
    )..buildDir.createSync(recursive: true);

    await expectLater(() => const KernelSnapshot().build(env), throwsException);
  });
}

class FakeXcodeProjectInterpreter extends Fake implements XcodeProjectInterpreter {
  FakeXcodeProjectInterpreter({this.isInstalled = true, this.schemes = const <String>['Runner']});

  @override
  final bool isInstalled;

  List<String> schemes;

  @override
  List<String> xcrunCommand() => <String>['xcrun'];

  @override
  Future<XcodeProjectInfo?> getInfo(
    XcodeBasedProject xcodeProject, {
    required Directory buildDirectory,
    String? projectFilename,
  }) async {
    return XcodeProjectInfo(<String>[], <String>[], schemes, BufferLogger.test());
  }
}
