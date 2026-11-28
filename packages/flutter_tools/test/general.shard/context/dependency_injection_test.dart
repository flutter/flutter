// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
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
import 'package:flutter_tools/src/context/context_core.dart';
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

class FakeVisualStudio extends Fake implements VisualStudio {}

/// Dependencies required by [_SampleConsumer].
abstract interface class _SampleNarrowContext implements FileSystemProvider, LoggerProvider {}

/// Concrete test implementation of [_SampleNarrowContext].
class _TestSampleContext({
  @override required final FileSystem fs,
  @override required final Logger logger,
}) implements _SampleNarrowContext;

class _SampleConsumer with HasContext<_SampleNarrowContext> {
  _SampleConsumer({required this.context});

  @override
  final _SampleNarrowContext context;
}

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

    test('successfully bootstraps all contexts with core overrides', () async {
      // Set up mock Android SDK directory to verify eager location works with overridden FS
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

      // Verify Apple dependencies
      expect(dependencies.cocoaPods, isNotNull);
      expect(dependencies.cocoapodsValidator, isNotNull);
      expect(dependencies.iosSimulatorUtils, isNotNull);
      expect(dependencies.iosWorkflow, isNotNull);
      expect(dependencies.plistParser, isNotNull);
      expect(dependencies.xcdevice, isNotNull);
      expect(dependencies.xcode, isNotNull);
      expect(dependencies.xcodeProjectInterpreter, isNotNull);

      // Verify Android dependencies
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

      expect(dependencies.androidSdk, same(mockSdk));
      expect(dependencies.androidStudio, same(mockStudio));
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
      expect(dependencies.androidSdk, isNotNull);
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
      final Java? java = dependencies.java;
      final AndroidStudio? studio = dependencies.androidStudio;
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

      expect(dependencies.java, same(mockJava));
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

    test('exposes lazy memoized VisualStudio and respects visualStudio override', () async {
      final ToolDependencies defaultDeps = await ToolDependencies.bootstrap(
        analytics: const NoOpAnalytics(),
        flutterVersion: _StubFlutterVersion(),
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      final VisualStudio vs1 = defaultDeps.visualStudio;
      final VisualStudio vs2 = defaultDeps.visualStudio;
      expect(vs1, same(vs2));

      final fakeVisualStudio = FakeVisualStudio();
      final ToolDependencies overrideDeps = await ToolDependencies.bootstrap(
        analytics: const NoOpAnalytics(),
        flutterVersion: _StubFlutterVersion(),
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
        visualStudio: fakeVisualStudio,
      );
      expect(overrideDeps.visualStudio, same(fakeVisualStudio));
    });

    test('copyWith replaces fs and logger and recomputes fileSystemUtils', () async {
      final ToolDependencies original = await ToolDependencies.bootstrap(
        analytics: const NoOpAnalytics(),
        flutterVersion: _StubFlutterVersion(),
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      final swappedFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      swappedFs.directory(r'C:\dir').createSync(recursive: true);
      swappedFs.file(r'C:\swapped.txt').writeAsStringSync('new-fs');
      final swappedLogger = BufferLogger.test();

      final ToolDependencies copy = original.copyWith(fs: swappedFs, logger: swappedLogger);

      expect(copy.fs, same(swappedFs));
      expect(copy.logger, same(swappedLogger));
      expect(
        copy.fileSystemUtils.getUniqueDirectory(swappedFs.directory(r'C:\dir'), 'sub').path,
        r'C:\dir\sub_01',
      );

      // Original remains unchanged.
      expect(original.logger, same(logger));
      expect(original.fs.file('/swapped.txt').existsSync(), isFalse);
      expect(copy.fs.file(r'C:\swapped.txt').readAsStringSync(), 'new-fs');
    });

    test('implements composable *Provider interfaces usable via HasContext', () async {
      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        analytics: const NoOpAnalytics(),
        flutterVersion: _StubFlutterVersion(),
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      final FileSystemProvider fsProvider = dependencies;
      final LoggerProvider loggerProvider = dependencies;
      final VisualStudioProvider vsProvider = dependencies;
      expect(fsProvider.fs, same(dependencies.fs));
      expect(loggerProvider.logger, same(dependencies.logger));
      expect(vsProvider.visualStudio, same(dependencies.visualStudio));

      final consumer = _SampleConsumer(
        context: _TestSampleContext(fs: dependencies.fs, logger: dependencies.logger),
      );
      expect(consumer.fs, same(dependencies.fs));
      expect(consumer.logger, same(dependencies.logger));
    });
  });
}
