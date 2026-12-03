// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/command_runner.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/bundle.dart';
import 'package:flutter_tools/src/bundle_builder.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/build_bundle.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/package_config.dart';
import '../../src/test_build_system.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  Cache.disableLocking();
  late MemoryFileSystem fileSystem;
  late FakeBundleBuilder fakeBundleBuilder;
  late FakeAnalytics fakeAnalytics;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    fileSystem.directory('/flutter/bin/cache').createSync(recursive: true);
    fakeBundleBuilder = FakeBundleBuilder();
    fakeAnalytics = getInitializedFakeAnalyticsInstance(
      fs: fileSystem,
      fakeFlutterVersion: FakeFlutterVersion(),
    );
  });

  void setUpMockProjectFiles({bool isModule = false}) {
    fileSystem
        .file('pubspec.yaml')
        .writeAsStringSync(
          isModule
              ? '''
name: my_app
flutter:
  module:
    androidPackage: com.example.my_app
'''
              : '''
name: my_app
flutter:
  uses-material-design: true
''',
        );
    writePackageConfigFiles(directory: fileSystem.currentDirectory, mainLibName: 'my_app');
    fileSystem.file(fileSystem.path.join('lib', 'main.dart')).createSync(recursive: true);
  }

  BuildBundleCommand createBuildBundleCommand({
    Analytics? analytics,
    AndroidContext? androidContext,
    BuildSystem? buildSystem,
    BundleBuilder? bundleBuilder,
    FeatureFlags? featureFlags,
    BufferLogger? logger,
    Platform? platform,
    ProcessManager? processManager,
    bool verboseHelp = false,
  }) {
    final BufferLogger resolvedLogger = logger ?? BufferLogger.test();
    final ToolContext toolContext = FakeToolContext(
      cache: Cache.test(
        rootOverride: fileSystem.directory('/flutter'),
        logger: resolvedLogger,
        processManager: processManager ?? FakeProcessManager.any(),
      ),
      fs: fileSystem,
      logger: resolvedLogger,
      platform: platform ?? FakePlatform(environment: <String, String>{'FLUTTER_ROOT': '/flutter'}),
      processManager: processManager ?? FakeProcessManager.any(),
      projectFactory: FlutterProjectFactory(
        fileSystem: fileSystem,
        logger: resolvedLogger,
        config: FakeConfig(),
      ),
    );
    return BuildBundleCommand(
      context: _TestBuildBundleCommandContext(
        analytics: fakeAnalytics,
        androidContext: androidContext ?? FakeAndroidContext(),
        buildSystem: buildSystem ?? TestBuildSystem.all(BuildResult(success: true)),
        featureFlags: featureFlags ?? TestFeatureFlags(),
        toolContext: toolContext,
      ),
      verboseHelp: verboseHelp,
      bundleBuilder: bundleBuilder ?? fakeBundleBuilder,
    );
  }

  Future<BuildBundleCommand> runCommandIn(
    String projectPath, {
    List<String>? arguments,
    BuildBundleCommand? command,
  }) async {
    final BuildBundleCommand effectiveCommand = command ?? createBuildBundleCommand();
    final CommandRunner<void> runner = createTestCommandRunner(
      effectiveCommand,
      fakeAnalytics,
      effectiveCommand.context.toolContext,
      effectiveCommand.featureFlags,
    );
    await runner.run(<String>[
      'bundle',
      ...?arguments,
      '--target=$projectPath/lib/main.dart',
      '--no-pub',
    ]);
    return effectiveCommand;
  }

  test('bundle getUsage indicate that project is a module', () async {
    setUpMockProjectFiles(isModule: true);

    await runCommandIn(fileSystem.currentDirectory.path);

    expect(
      fakeAnalytics.sentEvents,
      contains(
        Event.commandUsageValues(
          workflow: 'bundle',
          commandHasTerminal: false,
          buildBundleTargetPlatform: 'android-arm',
          buildBundleIsModule: true,
        ),
      ),
    );
  });

  test('bundle getUsage indicate that project is not a module', () async {
    setUpMockProjectFiles();

    await runCommandIn(fileSystem.currentDirectory.path);

    expect(
      fakeAnalytics.sentEvents,
      contains(
        Event.commandUsageValues(
          workflow: 'bundle',
          commandHasTerminal: false,
          buildBundleTargetPlatform: 'android-arm',
          buildBundleIsModule: false,
        ),
      ),
    );
  });

  test('bundle getUsage indicate the target platform', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = await runCommandIn(fileSystem.currentDirectory.path);

    expect(
      (await command.unifiedAnalyticsUsageValues('bundle')).eventData['buildBundleTargetPlatform'],
      'android-arm',
    );
  });

  test('bundle fails to build for Windows if feature is disabled', () async {
    setUpMockProjectFiles();
    final BuildBundleCommand command = createBuildBundleCommand(featureFlags: TestFeatureFlags());
    final CommandRunner<void> runner = createTestCommandRunner(command);

    expect(
      () => runner.run(<String>['bundle', '--no-pub', '--target-platform=windows-x64']),
      throwsToolExit(message: 'Windows is not a supported target platform.'),
    );
  });

  test('bundle fails to build for Linux if feature is disabled', () async {
    setUpMockProjectFiles();
    final BuildBundleCommand command = createBuildBundleCommand(featureFlags: TestFeatureFlags());
    final CommandRunner<void> runner = createTestCommandRunner(command);

    expect(
      () => runner.run(<String>['bundle', '--no-pub', '--target-platform=linux-x64']),
      throwsToolExit(message: 'Linux is not a supported target platform.'),
    );
  });

  test('bundle fails to build for macOS if feature is disabled', () async {
    setUpMockProjectFiles();
    final BuildBundleCommand command = createBuildBundleCommand(featureFlags: TestFeatureFlags());
    final CommandRunner<void> runner = createTestCommandRunner(command);

    expect(
      () => runner.run(<String>['bundle', '--no-pub', '--target-platform=darwin']),
      throwsToolExit(message: 'macOS is not a supported target platform.'),
    );
  });

  test('bundle --tree-shake-icons fails', () async {
    setUpMockProjectFiles();
    final BuildBundleCommand command = createBuildBundleCommand();
    final CommandRunner<void> runner = createTestCommandRunner(command);

    expect(
      () => runner.run(<String>['bundle', '--no-pub', '--release', '--tree-shake-icons']),
      throwsToolExit(message: 'tree-shake-icons'),
    );
  });

  test('bundle can build for Windows if feature is enabled', () async {
    setUpMockProjectFiles();
    final BuildBundleCommand command = createBuildBundleCommand(
      featureFlags: TestFeatureFlags(isWindowsEnabled: true),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>['bundle', '--no-pub', '--target-platform=windows-x64']);
  });

  test('bundle can build for Linux if feature is enabled', () async {
    setUpMockProjectFiles();
    final BuildBundleCommand command = createBuildBundleCommand(
      featureFlags: TestFeatureFlags(isLinuxEnabled: true),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>['bundle', '--no-pub', '--target-platform=linux-x64']);
  });

  test('bundle can build for macOS if feature is enabled', () async {
    setUpMockProjectFiles();
    final BuildBundleCommand command = createBuildBundleCommand(
      featureFlags: TestFeatureFlags(isMacOSEnabled: true),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>['bundle', '--no-pub', '--target-platform=darwin']);
  });

  test('passes track widget creation through', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = createBuildBundleCommand(
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.defines, <String, String>{
          kBuildMode: 'debug',
          kTargetPlatform: 'android-arm',
          kTargetFile: fileSystem.path.join('lib', 'main.dart'),
          kDartDefines: 'RkxVVFRFUl9WRVJTSU9OPTAuMC4w,RkxVVFRFUl9DSEFOTkVMPW1hc3Rlcg==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049MTExMTE=,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049YWJjZGU=,RkxVVFRFUl9EQVJUX1ZFUlNJT049MTI=',
          kTrackWidgetCreation: 'true',
          kFileSystemScheme: 'org-dartlang-root',
          kIconTreeShakerFlag: 'false',
          kDeferredComponents: 'false',
          kDartObfuscation: 'false',
        });
      }),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>[
      'bundle',
      '--no-pub',
      '--debug',
      '--target-platform=android-arm',
      '--track-widget-creation',
    ]);
  });

  test('passes dart-define through', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = createBuildBundleCommand(
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.defines, <String, String>{
          kBuildMode: 'debug',
          kTargetPlatform: 'android-arm',
          kTargetFile: fileSystem.path.join('lib', 'main.dart'),
          kTrackWidgetCreation: 'true',
          kFileSystemScheme: 'org-dartlang-root',
          kDartDefines: 'Zm9vPWJhcg==,RkxVVFRFUl9WRVJTSU9OPTAuMC4w,RkxVVFRFUl9DSEFOTkVMPW1hc3Rlcg==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049MTExMTE=,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049YWJjZGU=,RkxVVFRFUl9EQVJUX1ZFUlNJT049MTI=',
          kIconTreeShakerFlag: 'false',
          kDeferredComponents: 'false',
          kDartObfuscation: 'false',
        });
      }),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>[
      'bundle',
      '--no-pub',
      '--debug',
      '--target-platform=android-arm',
      '--dart-define=foo=bar',
    ]);
  });

  test('passes filesystem-scheme through', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = createBuildBundleCommand(
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.defines, <String, String>{
          kBuildMode: 'debug',
          kTargetPlatform: 'android-arm',
          kTargetFile: fileSystem.path.join('lib', 'main.dart'),
          kDartDefines: 'RkxVVFRFUl9WRVJTSU9OPTAuMC4w,RkxVVFRFUl9DSEFOTkVMPW1hc3Rlcg==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049MTExMTE=,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049YWJjZGU=,RkxVVFRFUl9EQVJUX1ZFUlNJT049MTI=',
          kTrackWidgetCreation: 'true',
          kFileSystemScheme: 'org-dartlang-root2',
          kIconTreeShakerFlag: 'false',
          kDeferredComponents: 'false',
          kDartObfuscation: 'false',
        });
      }),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>[
      'bundle',
      '--no-pub',
      '--debug',
      '--target-platform=android-arm',
      '--filesystem-scheme=org-dartlang-root2',
    ]);
  });

  test('passes filesystem-roots through', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = createBuildBundleCommand(
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.defines, <String, String>{
          kBuildMode: 'debug',
          kTargetPlatform: 'android-arm',
          kTargetFile: fileSystem.path.join('lib', 'main.dart'),
          kDartDefines: 'RkxVVFRFUl9WRVJTSU9OPTAuMC4w,RkxVVFRFUl9DSEFOTkVMPW1hc3Rlcg==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049MTExMTE=,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049YWJjZGU=,RkxVVFRFUl9EQVJUX1ZFUlNJT049MTI=',
          kTrackWidgetCreation: 'true',
          kFileSystemScheme: 'org-dartlang-root',
          kFileSystemRoots: 'test1,test2',
          kIconTreeShakerFlag: 'false',
          kDeferredComponents: 'false',
          kDartObfuscation: 'false',
        });
      }),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>[
      'bundle',
      '--no-pub',
      '--debug',
      '--target-platform=android-arm',
      '--filesystem-root=test1,test2',
    ]);
  });

  test('passes extra frontend-options through', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = createBuildBundleCommand(
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.defines, <String, String>{
          kBuildMode: 'debug',
          kTargetPlatform: 'android-arm',
          kTargetFile: fileSystem.path.join('lib', 'main.dart'),
          kDartDefines: 'RkxVVFRFUl9WRVJTSU9OPTAuMC4w,RkxVVFRFUl9DSEFOTkVMPW1hc3Rlcg==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049MTExMTE=,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049YWJjZGU=,RkxVVFRFUl9EQVJUX1ZFUlNJT049MTI=',
          kTrackWidgetCreation: 'true',
          kFileSystemScheme: 'org-dartlang-root',
          kExtraFrontEndOptions: '--testflag,--testflag2',
          kIconTreeShakerFlag: 'false',
          kDeferredComponents: 'false',
          kDartObfuscation: 'false',
        });
      }),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>[
      'bundle',
      '--no-pub',
      '--debug',
      '--target-platform=android-arm',
      '--extra-front-end-options=--testflag,--testflag2',
    ]);
  });

  test('passes extra gen_snapshot-options through', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = createBuildBundleCommand(
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.defines, <String, String>{
          kBuildMode: 'debug',
          kTargetPlatform: 'android-arm',
          kTargetFile: fileSystem.path.join('lib', 'main.dart'),
          kDartDefines: 'RkxVVFRFUl9WRVJTSU9OPTAuMC4w,RkxVVFRFUl9DSEFOTkVMPW1hc3Rlcg==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049MTExMTE=,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049YWJjZGU=,RkxVVFRFUl9EQVJUX1ZFUlNJT049MTI=',
          kTrackWidgetCreation: 'true',
          kFileSystemScheme: 'org-dartlang-root',
          kExtraGenSnapshotOptions: '--testflag,--testflag2',
          kIconTreeShakerFlag: 'false',
          kDeferredComponents: 'false',
          kDartObfuscation: 'false',
        });
      }),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>[
      'bundle',
      '--no-pub',
      '--debug',
      '--target-platform=android-arm',
      '--extra-gen-snapshot-options=--testflag,--testflag2',
    ]);
  });

  test('passes profile options through', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = createBuildBundleCommand(
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.defines, <String, String>{
          kBuildMode: 'profile',
          kTargetPlatform: 'android-arm',
          kTargetFile: fileSystem.path.join('lib', 'main.dart'),
          kDartDefines: 'Zm9vPWJhcg==,RkxVVFRFUl9WRVJTSU9OPTAuMC4w,RkxVVFRFUl9DSEFOTkVMPW1hc3Rlcg==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049MTExMTE=,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049YWJjZGU=,RkxVVFRFUl9EQVJUX1ZFUlNJT049MTI=',
          kTrackWidgetCreation: 'true',
          kFileSystemScheme: 'org-dartlang-root',
          kFileSystemRoots: 'test1,test2',
          kExtraGenSnapshotOptions: '--testflag,--testflag2',
          kExtraFrontEndOptions: '--testflagFront,--testflagFront2',
          kIconTreeShakerFlag: 'false',
          kDeferredComponents: 'false',
          kDartObfuscation: 'false',
        });
      }),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>[
      'bundle',
      '--no-pub',
      '--profile',
      '--dart-define=foo=bar',
      '--target-platform=android-arm',
      '--track-widget-creation',
      '--filesystem-scheme=org-dartlang-root',
      '--filesystem-root=test1,test2',
      '--extra-gen-snapshot-options=--testflag,--testflag2',
      '--extra-front-end-options=--testflagFront,--testflagFront2',
    ]);
  });

  test('passes release options through', () async {
    setUpMockProjectFiles();

    final BuildBundleCommand command = createBuildBundleCommand(
      buildSystem: TestBuildSystem.all(BuildResult(success: true), (
        Target target,
        Environment environment,
      ) {
        expect(environment.defines, <String, String>{
          kBuildMode: 'release',
          kTargetPlatform: 'android-arm',
          kTargetFile: fileSystem.path.join('lib', 'main.dart'),
          kDartDefines: 'Zm9vPWJhcg==,RkxVVFRFUl9WRVJTSU9OPTAuMC4w,RkxVVFRFUl9DSEFOTkVMPW1hc3Rlcg==,RkxVVFRFUl9HSVRfVVJMPWh0dHBzOi8vZ2l0aHViLmNvbS9mbHV0dGVyL2ZsdXR0ZXIuZ2l0,RkxVVFRFUl9GUkFNRVdPUktfUkVWSVNJT049MTExMTE=,RkxVVFRFUl9FTkdJTkVfUkVWSVNJT049YWJjZGU=,RkxVVFRFUl9EQVJUX1ZFUlNJT049MTI=',
          kTrackWidgetCreation: 'true',
          kFileSystemScheme: 'org-dartlang-root',
          kFileSystemRoots: 'test1,test2',
          kExtraGenSnapshotOptions: '--testflag,--testflag2',
          kExtraFrontEndOptions: '--testflagFront,--testflagFront2',
          kIconTreeShakerFlag: 'false',
          kDeferredComponents: 'false',
          kDartObfuscation: 'false',
        });
      }),
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>[
      'bundle',
      '--no-pub',
      '--release',
      '--dart-define=foo=bar',
      '--target-platform=android-arm',
      '--track-widget-creation',
      '--filesystem-scheme=org-dartlang-root',
      '--filesystem-root=test1,test2',
      '--extra-gen-snapshot-options=--testflag,--testflag2',
      '--extra-front-end-options=--testflagFront,--testflagFront2',
    ]);
  });

  test('forwards AndroidContext.androidSdk lazily to Environment', () async {
    setUpMockProjectFiles();

    final fakeAndroidSdk = FakeAndroidSdk();
    var sdkEvaluations = 0;
    final androidContext = AndroidContext(
      androidSdkBuilder: () {
        sdkEvaluations++;
        return fakeAndroidSdk;
      },
      androidStudioBuilder: () => null,
      gradleUtilsBuilder: FakeGradleUtils.new,
      javaBuilder: () => null,
    );
    final logger = BufferLogger.test();
    AndroidSdk? capturedAndroidSdk;
    var evaluatedBeforeEnvironmentAccess = true;
    final buildSystem = TestBuildSystem.all(BuildResult(success: true), (
      Target target,
      Environment environment,
    ) {
      evaluatedBeforeEnvironmentAccess = sdkEvaluations > 0;
      capturedAndroidSdk = environment.androidSdk;
    });
    final command = BuildBundleCommand(
      context: _TestBuildBundleCommandContext(
        androidContext: androidContext,
        buildSystem: buildSystem,
        featureFlags: TestFeatureFlags(),
        toolContext: FakeToolContext(
          cache: Cache.test(
            rootOverride: fileSystem.directory('/flutter'),
            logger: logger,
            processManager: FakeProcessManager.any(),
          ),
          fs: fileSystem,
          logger: logger,
          platform: FakePlatform(environment: <String, String>{'FLUTTER_ROOT': '/flutter'}),
          processManager: FakeProcessManager.any(),
          projectFactory: FlutterProjectFactory(
            fileSystem: fileSystem,
            logger: logger,
            config: FakeConfig(),
          ),
        ),
      ),
      verboseHelp: false,
    );
    final CommandRunner<void> runner = createTestCommandRunner(command);

    await runner.run(<String>['bundle', '--no-pub', '--target-platform=android-arm']);

    expect(evaluatedBeforeEnvironmentAccess, isFalse);
    expect(sdkEvaluations, 1);
    expect(capturedAndroidSdk, same(fakeAndroidSdk));
  });
}

class _TestBuildBundleCommandContext extends TestPubAndToolingCommandContext
    implements BuildBundleCommandContext {
  _TestBuildBundleCommandContext({
    required this.buildSystem,
    super.analytics,
    super.androidContext,
    super.featureFlags,
    super.toolContext,
  });

  @override
  AndroidSdk? get androidSdk => androidContext.androidSdk;

  @override
  Artifacts get artifacts => toolContext.artifacts;

  @override
  final BuildSystem buildSystem;

  @override
  BuildTargets get buildTargets => const BuildTargetsImpl();

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  VisualStudio get visualStudio => VisualStudio(toolContext: toolContext);
}

class FakeBundleBuilder extends Fake implements BundleBuilder {
  @override
  Future<void> build({
    required TargetPlatform platform,
    required BuildInfo buildInfo,
    FlutterProject? project,
    String? mainPath,
    String manifestPath = defaultManifestPath,
    String? applicationKernelFilePath,
    String? depfilePath,
    String? assetDirPath,
    bool buildNativeAssets = true,
    BuildSystem? buildSystem,
  }) async {}
}
