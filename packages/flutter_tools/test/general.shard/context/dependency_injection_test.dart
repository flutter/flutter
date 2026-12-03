// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/executable.dart';
import 'package:flutter_tools/runner.dart' show RunToolContext;
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/context/tool_dependencies.dart';
import 'package:flutter_tools/src/flutter_device_manager.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcdevice.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/pre_run_validator.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

class FakeAndroidSdk extends Fake implements AndroidSdk {
  @override
  String? get adbPath => null;
}

class FakeAndroidStudio extends Fake implements AndroidStudio {
  @override
  String? get javaPath => null;
}

class FakeBuildTargets extends Fake implements BuildTargets {}

class FakeGradleUtils extends Fake implements GradleUtils {}

class FakeJava extends Fake implements Java {}

class _StubFlutterVersion extends Fake implements FlutterVersion {
  @override
  String get channel => 'master';
}

void main() {
  group('ToolDependencies.bootstrap', () {
    late MemoryFileSystem fs;
    late BufferLogger logger;
    late FakePlatform platform;
    late FakeProcessManager processManager;

    setUp(() {
      fs = MemoryFileSystem.test();
      logger = BufferLogger.test();
      platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': '/flutter', 'HOME': '/home/user'},
      );
      processManager = FakeProcessManager.any();

      // Create flutter root directory and pubspec.yaml to avoid exceptions during bootstrapping
      fs.directory('/flutter/packages/flutter_tools').createSync(recursive: true);
      fs.file('/pubspec.yaml').createSync();
    });

    test('successfully bootstraps all dependencies with core overrides', () async {
      // Set up mock Android SDK directory to verify location works with overridden FS
      fs.directory('/home/user/Android/Sdk/licenses').createSync(recursive: true);

      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      // Verify that core overrides were correctly propagated
      fs.file('/test_override.txt').writeAsStringSync('propagated');
      expect(dependencies.fs.file('/test_override.txt').readAsStringSync(), 'propagated');

      expect(dependencies.logger, same(logger));
      expect(dependencies.platform, same(platform));
      expect(dependencies.processManager, isA<ErrorHandlingProcessManager>());

      // Verify that other platform-independent dependencies are constructed
      expect(dependencies.analytics, isNotNull);
      expect(dependencies.botDetector, isNotNull);
      expect(dependencies.buildSystem, isNotNull);
      expect(dependencies.buildTargets, isA<NoOpBuildTargets>());
      expect(dependencies.crashReporter, isNotNull);
      expect(dependencies.deviceManager, isA<FlutterDeviceManager>());
      expect(dependencies.doctor, isNotNull);
      expect(dependencies.emulatorManager, isNotNull);
      expect(dependencies.featureFlags, isNotNull);
      expect(dependencies.cache, isNotNull);
      expect(dependencies.config, isNotNull);
      expect(dependencies.git, isNotNull);
      expect(dependencies.processUtils, isNotNull);
      expect(dependencies.projectFactory, isNotNull);
      expect(dependencies.shutdownHooks, isNotNull);
      expect(dependencies.stdio, isNotNull);
      expect(dependencies.systemClock, isNotNull);
      expect(dependencies.terminal, isNotNull);
      expect(dependencies.userMessages, isNotNull);

      // Verify Apple services
      expect(dependencies.cocoaPods, isNotNull);
      expect(dependencies.cocoapodsValidator, isNotNull);
      expect(dependencies.iosSimulatorUtils, isNotNull);
      expect(dependencies.iosWorkflow, isNotNull);
      expect(dependencies.plistParser, isNotNull);
      expect(dependencies.xcdevice, isNotNull);
      expect(dependencies.xcode, isNotNull);
      expect(dependencies.xcodeProjectInterpreter, isNotNull);

      // Verify Android services
      expect(dependencies.gradleUtils, isNotNull);
    });

    test('defers XCDevice construction until accessed and memoizes across reads', () async {
      final shutdownHooks = ShutdownHooks();
      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        shutdownHooks: shutdownHooks,
        templateRenderer: FakeTemplateRenderer(),
      );

      final int hooksAfterBootstrap = shutdownHooks.registeredHooks.length;

      final XCDevice xcdevice1 = dependencies.xcdevice;
      expect(shutdownHooks.registeredHooks, hasLength(hooksAfterBootstrap + 1));

      final XCDevice xcdevice2 = dependencies.xcdevice;
      expect(xcdevice1, same(xcdevice2));
      expect(shutdownHooks.registeredHooks, hasLength(hooksAfterBootstrap + 1));

      final Xcode xcode1 = dependencies.xcode;
      final Xcode xcode2 = dependencies.xcode;
      expect(xcode1, same(xcode2));

      final CocoaPods pods1 = dependencies.cocoaPods;
      final CocoaPods pods2 = dependencies.cocoaPods;
      expect(pods1, same(pods2));
    });

    test('respects explicit overrides for Android SDK and Studio', () async {
      final mockSdk = FakeAndroidSdk();
      final mockStudio = FakeAndroidStudio();

      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        androidSdk: mockSdk,
        androidStudio: mockStudio,
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      expect(dependencies.androidSdkLocator.androidSdk, same(mockSdk));
      expect(dependencies.androidStudioLocator.androidStudio, same(mockStudio));
    });

    test('respects explicit overrides for BuildTargets', () async {
      final mockBuildTargets = FakeBuildTargets();

      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        buildTargets: mockBuildTargets,
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      expect(dependencies.buildTargets, same(mockBuildTargets));
    });

    test('respects explicit overrides for DeviceManager', () async {
      final mockDeviceManager = FakeDeviceManager();

      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        deviceManager: mockDeviceManager,
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      expect(dependencies.deviceManager, same(mockDeviceManager));
    });

    test('respects explicit overrides for FeatureFlags', () async {
      final mockFeatureFlags = TestFeatureFlags();

      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        featureFlags: mockFeatureFlags,
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      expect(dependencies.featureFlags, same(mockFeatureFlags));
    });

    test('respects explicit overrides for Apple dependencies', () async {
      final mockCocoaPods = FakeCocoaPods();
      final mockCocoaPodsValidator = FakeCocoaPodsValidator();
      final mockIOSSimulatorUtils = FakeIOSSimulatorUtils();
      final mockIOSWorkflow = FakeIOSWorkflow();
      final mockPlistParser = FakePlistParser();
      final mockXCDevice = FakeXCDevice();
      final mockXcode = FakeXcode();
      final mockXcodeProjectInterpreter = FakeXcodeProjectInterpreter();

      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        cocoaPods: mockCocoaPods,
        cocoapodsValidator: mockCocoaPodsValidator,
        fs: fs,
        iosSimulatorUtils: mockIOSSimulatorUtils,
        iosWorkflow: mockIOSWorkflow,
        logger: logger,
        platform: platform,
        plistParser: mockPlistParser,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
        xcdevice: mockXCDevice,
        xcode: mockXcode,
        xcodeProjectInterpreter: mockXcodeProjectInterpreter,
      );

      expect(dependencies.cocoaPods, same(mockCocoaPods));
      expect(dependencies.cocoapodsValidator, same(mockCocoaPodsValidator));
      expect(dependencies.iosSimulatorUtils, same(mockIOSSimulatorUtils));
      expect(dependencies.iosWorkflow, same(mockIOSWorkflow));
      expect(dependencies.plistParser, same(mockPlistParser));
      expect(dependencies.xcdevice, same(mockXCDevice));
      expect(dependencies.xcode, same(mockXcode));
      expect(dependencies.xcodeProjectInterpreter, same(mockXcodeProjectInterpreter));
    });

    test('resolves DeferredArtifacts to local engine artifacts', () async {
      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      if (dependencies.artifacts case final DeferredArtifacts artifacts) {
        expect(artifacts.usesLocalArtifacts, isFalse);

        final localArtifacts = Artifacts.testLocalEngine(
          localEngine: 'out/host_debug',
          localEngineHost: 'out/host_debug',
        );
        artifacts.resolve(localArtifacts);

        expect(artifacts.usesLocalArtifacts, isTrue);
        expect(artifacts.localEngineInfo, isNotNull);
        expect(artifacts.localEngineInfo?.localTargetName, 'host_debug');
      } else {
        fail('Expected dependencies.artifacts to be DeferredArtifacts');
      }
    });

    test('does not eagerly evaluate AndroidStudio, Java, or AndroidSdk during bootstrap, Doctor creation, or EmulatorManager queries', () async {
      // A discoverable Android Studio install. Evaluating AndroidStudio runs
      // its bundled `java -version`, and evaluating Java either goes through
      // AndroidStudio or falls back to `which java`, so evaluating either one
      // makes a process call that strictProcessManager rejects.
      const studioInstallPath = '/opt/android-studio';
      final String studioJava = fs.path.join(studioInstallPath, 'jbr', 'bin', 'java');
      fs.directory(fs.path.join(studioInstallPath, 'jbr', 'bin')).createSync(recursive: true);

      final strictProcessManager = FakeProcessManager.empty();
      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        analytics: const NoOpAnalytics(),
        flutterVersion: _StubFlutterVersion(),
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: strictProcessManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      expect(dependencies.doctor, isNotNull);
      expect(strictProcessManager, hasNoRemainingExpectations);

      // Creating the SDK directory after bootstrap proves AndroidSdk was not
      // evaluated during ToolDependencies.bootstrap (otherwise locateAndroidSdk
      // would have fallen back to `which -a aapt` on strictProcessManager).
      fs.directory('/home/user/Android/Sdk/licenses').createSync(recursive: true);

      // Querying emulator discoverers evaluates AndroidSdk lazily and does not
      // trigger Java or AndroidStudio evaluation.
      await dependencies.emulatorManager.getAllAvailableEmulators();
      expect(dependencies.androidSdkLocator.androidSdk, isNotNull);
      expect(strictProcessManager, hasNoRemainingExpectations);

      // Building Doctor validators evaluates Java through the shared
      // AndroidStudio instance, running the bundled `java -version` once across
      // Doctor, Java, and AndroidStudio lookups.
      fs.directory('/flutter/bin/cache/artifacts').createSync(recursive: true);
      strictProcessManager.addCommand(
        FakeCommand(
          command: <String>[studioJava, '-version'],
          stderr: 'openjdk version "17.0.8"\nOpenJDK Runtime Environment',
        ),
      );
      expect(dependencies.doctor.validators, isNotEmpty);
      final Java? java = dependencies.javaLocator.java;
      final AndroidStudio? studio = dependencies.androidStudioLocator.androidStudio;
      expect(strictProcessManager, hasNoRemainingExpectations);
      expect(studio?.directory, studioInstallPath);
      expect(java?.javaSource, JavaSource.androidStudio);
      expect(java?.javaHome, studio?.javaPath);
    });

    test('respects explicit overrides for Java and GradleUtils', () async {
      final mockJava = FakeJava();
      final mockGradle = FakeGradleUtils();

      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        analytics: const NoOpAnalytics(),
        flutterVersion: _StubFlutterVersion(),
        fs: fs,
        gradleUtils: mockGradle,
        java: mockJava,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      expect(dependencies.javaLocator.java, same(mockJava));
      expect(dependencies.gradleUtils, same(mockGradle));
    });

    test(
      'does not eagerly evaluate FlutterVersion.channel or enable PreRunValidator by default',
      () async {
        final emptyFs = MemoryFileSystem.test();
        final ToolDependencies dependencies = await ToolDependencies.bootstrap(
          analytics: const NoOpAnalytics(),
          flutterVersion: _StubFlutterVersion(),
          fs: emptyFs,
          logger: logger,
          platform: FakePlatform(
            environment: <String, String>{'FLUTTER_ROOT': '/missing_sdk', 'HOME': '/home/user'},
          ),
          processManager: processManager,
          templateRenderer: FakeTemplateRenderer(),
        );

        final PreRunValidator preRunValidator = dependencies.preRunValidator;
        expect(preRunValidator, isA<NoOpPreRunValidator>());
        preRunValidator.validate();
      },
    );

    test('constructs PreRunValidator when enablePreRunValidator is true', () async {
      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        analytics: const NoOpAnalytics(),
        enablePreRunValidator: true,
        flutterVersion: _StubFlutterVersion(),
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      expect(dependencies.preRunValidator, isNot(isA<NoOpPreRunValidator>()));
    });
  });

  group('ToolDependencies providers and ToolDependencies.from', () {
    late MemoryFileSystem fs;
    late BufferLogger logger;
    late FakePlatform platform;
    late FakeProcessManager processManager;

    setUp(() {
      fs = MemoryFileSystem.test();
      logger = BufferLogger.test();
      platform = FakePlatform(
        environment: <String, String>{'FLUTTER_ROOT': '/flutter', 'HOME': '/home/user'},
      );
      processManager = FakeProcessManager.any();
      fs.directory('/flutter/packages/flutter_tools').createSync(recursive: true);
      fs.file('/pubspec.yaml').createSync();
    });

    test('smoke test reads every lazy and eager provider on bootstrap without cycles', () async {
      final ToolDependencies deps = await ToolDependencies.bootstrap(
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      // Read every lazy service getter to detect any LateInitializationError cycles.
      expect(deps.androidBuilder, isNotNull);
      expect(() => deps.androidSdkLocator.androidSdk, returnsNormally);
      expect(() => deps.androidStudioLocator.androidStudio, returnsNormally);
      expect(deps.applicationPackageFactory, isNotNull);
      expect(deps.cocoaPods, isNotNull);
      expect(deps.cocoapodsValidator, isNotNull);
      expect(deps.deviceManager, isNotNull);
      expect(deps.doctor, isNotNull);
      expect(deps.emulatorManager, isNotNull);
      expect(deps.gradleUtils, isNotNull);
      expect(deps.iosSimulatorUtils, isNotNull);
      expect(deps.iosWorkflow, isNotNull);
      expect(() => deps.javaLocator.java, returnsNormally);
      expect(deps.plistParser, isNotNull);
      expect(deps.pub, isNotNull);
      expect(deps.visualStudio, isNotNull);
      expect(deps.xcdevice, isNotNull);
      expect(deps.xcode, isNotNull);
      expect(deps.xcodeProjectInterpreter, isNotNull);

      // Verify optional providers remain nullable without silent NoOp defaults.
      expect(deps.flutterHookRunner, isNull);
      expect(deps.nativeAssetsBuilder, isNull);
      expect(deps.webRunnerFactory, isNull);
    });

    test('visualStudio returns a fresh instance per call unless overridden', () async {
      final ToolDependencies deps = await ToolDependencies.bootstrap(
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      final VisualStudio first = deps.visualStudio;
      final VisualStudio second = deps.visualStudio;
      expect(identical(first, second), isFalse);

      final override = _FakeVisualStudio();
      final ToolDependencies overriddenDeps = await ToolDependencies.bootstrap(
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
        visualStudio: override,
      );
      expect(overriddenDeps.visualStudio, same(override));
    });

    test('ToolDependencies.from preserves laziness and propagates fs override', () async {
      final shutdownHooks = ShutdownHooks();
      final strictProcessManager = FakeProcessManager.empty();

      final ToolDependencies base = await ToolDependencies.bootstrap(
        analytics: const NoOpAnalytics(),
        flutterVersion: _StubFlutterVersion(),
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: strictProcessManager,
        shutdownHooks: shutdownHooks,
        templateRenderer: FakeTemplateRenderer(),
      );

      final int hooksAfterBootstrap = shutdownHooks.registeredHooks.length;
      final overrideFs = MemoryFileSystem.test();
      final wrapped = _FsOverrideToolDependencies(base, fsOverride: overrideFs);
      final execDeps = ExecutableToolDependencies(base);

      expect(execDeps, isA<RunToolContext>());
      expect(shutdownHooks.registeredHooks, hasLength(hooksAfterBootstrap));
      expect(strictProcessManager, hasNoRemainingExpectations);

      expect(wrapped.fs, same(overrideFs));
      overrideFs.directory('/work/override_check_01').createSync(recursive: true);
      final Directory uniqueDir = wrapped.fileSystemUtils.getUniqueDirectory(
        overrideFs.directory('/work'),
        'override_check',
      );
      expect(uniqueDir.fileSystem, same(overrideFs));
      expect(uniqueDir.basename, 'override_check_02');

      // Creating the SDK directory after ToolDependencies.from proves androidSdk
      // was not evaluated eagerly by ToolDependencies.from.
      fs.directory('/home/user/Android/Sdk/licenses').createSync(recursive: true);
      expect(wrapped.androidSdkLocator, same(base.androidSdkLocator));
      expect(wrapped.androidSdkLocator.androidSdk, same(base.androidSdkLocator.androidSdk));
      expect(wrapped.androidSdkLocator.androidSdk, isNotNull);

      // Reading xcdevice through execDeps triggers the lazy builder exactly once
      // and shares the cached instance with base.
      expect(execDeps.xcdevice, same(base.xcdevice));
      expect(shutdownHooks.registeredHooks, hasLength(hooksAfterBootstrap + 1));
    });

    test('AndroidSdkLocator, AndroidStudioLocator, and JavaLocator support lazy memoization and fixed values', () {
      var sdkCalls = 0;
      final fakeSdk = FakeAndroidSdk();
      final lazySdk = AndroidSdkLocator(() {
        sdkCalls++;
        return fakeSdk;
      });
      expect(sdkCalls, 0);
      expect(lazySdk.androidSdk, same(fakeSdk));
      expect(lazySdk.androidSdk, same(fakeSdk));
      expect(sdkCalls, 1);
      expect(const AndroidSdkLocator.fixed(null).androidSdk, isNull);
      expect(AndroidSdkLocator.fixed(fakeSdk).androidSdk, same(fakeSdk));

      var studioCalls = 0;
      final fakeStudio = FakeAndroidStudio();
      final lazyStudio = AndroidStudioLocator(() {
        studioCalls++;
        return fakeStudio;
      });
      expect(studioCalls, 0);
      expect(lazyStudio.androidStudio, same(fakeStudio));
      expect(lazyStudio.androidStudio, same(fakeStudio));
      expect(studioCalls, 1);
      expect(const AndroidStudioLocator.fixed(null).androidStudio, isNull);
      expect(AndroidStudioLocator.fixed(fakeStudio).androidStudio, same(fakeStudio));

      var javaCalls = 0;
      final fakeJava = FakeJava();
      final lazyJava = JavaLocator(() {
        javaCalls++;
        return fakeJava;
      });
      expect(javaCalls, 0);
      expect(lazyJava.java, same(fakeJava));
      expect(lazyJava.java, same(fakeJava));
      expect(javaCalls, 1);
      expect(const JavaLocator.fixed(null).java, isNull);
      expect(JavaLocator.fixed(fakeJava).java, same(fakeJava));
    });
  });

  group('TestFlutterCommandContext bases', () {
    test('provides hermetic base defaults and shares instances across from()', () {
      final base = TestFlutterCommandContext();
      expect(base.signals, isA<FakeSignals>());
      expect(base.fs, isNotNull);
      expect(base.logger, isNotNull);
      expect(base.cache, isNotNull);

      final pubCtx = TestPubAndToolingCommandContext.from(base);
      expect(pubCtx.fs, same(base.fs));
      expect(pubCtx.logger, same(base.logger));
      expect(pubCtx.cocoaPods, isNotNull);
      expect(pubCtx.gradleUtils, isNotNull);

      final devicesCtx = TestTargetDevicesCommandContext.from(base);
      expect(devicesCtx.fs, same(base.fs));
      expect(devicesCtx.deviceManager, isNotNull);
      expect(devicesCtx.doctor, isNotNull);
      expect(devicesCtx.terminal, isNotNull);

      final bothCtx = TestPubAndTargetDevicesCommandContext.from(pubCtx);
      expect(bothCtx.cocoaPods, same(pubCtx.cocoaPods));
      expect(bothCtx.pub, same(pubCtx.pub));
      expect(bothCtx.terminal, same(pubCtx.terminal));

      final runnerCtx = TestFlutterCommandRunnerContext.from(devicesCtx);
      expect(runnerCtx.deviceManager, same(devicesCtx.deviceManager));
      expect(runnerCtx.artifacts, isNotNull);
    });
  });
}

class _FakeVisualStudio extends Fake implements VisualStudio {}

class _FsOverrideToolDependencies extends ToolDependencies {
  _FsOverrideToolDependencies(super.other, {required this._fsOverride}) : super.from();

  final FileSystem _fsOverride;

  @override
  FileSystem get fs => _fsOverride;
}
