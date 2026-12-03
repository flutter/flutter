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
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/context/apple_context.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/context/tool_dependencies.dart';
import 'package:flutter_tools/src/context/web_context.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/flutter_device_manager.dart';
import 'package:flutter_tools/src/ios/ios_workflow.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/simulators.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/cocoapods_validator.dart';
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

      expect(dependencies.toolContext, isNotNull);
      expect(dependencies.appleContext, isNotNull);
      expect(dependencies.androidContext, isNotNull);
      expect(dependencies.webContext, isNotNull);

      // Verify that core overrides were correctly propagated
      fs.file('/test_override.txt').writeAsStringSync('propagated');
      expect(
        dependencies.toolContext.fs.file('/test_override.txt').readAsStringSync(),
        'propagated',
      );

      expect(dependencies.toolContext.logger, same(logger));
      expect(dependencies.toolContext.platform, same(platform));
      expect(dependencies.toolContext.processManager, isA<ErrorHandlingProcessManager>());

      // Verify that other platform-independent dependencies are constructed
      expect(dependencies.analytics, isNotNull);
      expect(dependencies.toolContext.botDetector, isNotNull);
      expect(dependencies.buildSystem, isNotNull);
      expect(dependencies.buildTargets, isA<NoOpBuildTargets>());
      expect(dependencies.crashReporter, isNotNull);
      expect(dependencies.deviceManager, isA<FlutterDeviceManager>());
      expect(dependencies.doctor, isNotNull);
      expect(dependencies.emulatorManager, isNotNull);
      expect(dependencies.featureFlags, isNotNull);
      expect(dependencies.toolContext.cache, isNotNull);
      expect(dependencies.toolContext.config, isNotNull);
      expect(dependencies.toolContext.git, isNotNull);
      expect(dependencies.toolContext.processUtils, isNotNull);
      expect(dependencies.toolContext.projectFactory, isNotNull);
      expect(dependencies.toolContext.shutdownHooks, isNotNull);
      expect(dependencies.toolContext.stdio, isNotNull);
      expect(dependencies.toolContext.systemClock, isNotNull);
      expect(dependencies.toolContext.terminal, isNotNull);
      expect(dependencies.toolContext.userMessages, isNotNull);

      // Verify AppleContext
      final AppleContext(
        cocoaPods: CocoaPods cocoaPods,
        cocoapodsValidator: CocoaPodsValidator cocoapodsValidator,
        iosSimulatorUtils: IOSSimulatorUtils iosSimulatorUtils,
        iosWorkflow: IOSWorkflow iosWorkflow,
        plistParser: PlistParser plistParser,
        xcdevice: XCDevice xcdevice,
        xcode: Xcode xcode,
        xcodeProjectInterpreter: XcodeProjectInterpreter xcodeProjectInterpreter,
      ) = dependencies.appleContext;

      expect(cocoaPods, isNotNull);
      expect(cocoapodsValidator, isNotNull);
      expect(iosSimulatorUtils, isNotNull);
      expect(iosWorkflow, isNotNull);
      expect(plistParser, isNotNull);
      expect(xcdevice, isNotNull);
      expect(xcode, isNotNull);
      expect(xcodeProjectInterpreter, isNotNull);

      // Verify AndroidContext
      expect(dependencies.androidContext.gradleUtils, isNotNull);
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

      final XCDevice xcdevice1 = dependencies.appleContext.xcdevice;
      expect(shutdownHooks.registeredHooks, hasLength(hooksAfterBootstrap + 1));

      final XCDevice xcdevice2 = dependencies.appleContext.xcdevice;
      expect(xcdevice1, same(xcdevice2));
      expect(shutdownHooks.registeredHooks, hasLength(hooksAfterBootstrap + 1));

      final Xcode xcode1 = dependencies.appleContext.xcode;
      final Xcode xcode2 = dependencies.appleContext.xcode;
      expect(xcode1, same(xcode2));

      final CocoaPods pods1 = dependencies.appleContext.cocoaPods;
      final CocoaPods pods2 = dependencies.appleContext.cocoaPods;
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

      expect(dependencies.androidContext.androidSdk, same(mockSdk));
      expect(dependencies.androidContext.androidStudio, same(mockStudio));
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

      final AppleContext(
        cocoaPods: CocoaPods cocoaPods,
        cocoapodsValidator: CocoaPodsValidator cocoapodsValidator,
        iosSimulatorUtils: IOSSimulatorUtils iosSimulatorUtils,
        iosWorkflow: IOSWorkflow iosWorkflow,
        plistParser: PlistParser plistParser,
        xcdevice: XCDevice xcdevice,
        xcode: Xcode xcode,
        xcodeProjectInterpreter: XcodeProjectInterpreter xcodeProjectInterpreter,
      ) = dependencies.appleContext;

      expect(cocoaPods, same(mockCocoaPods));
      expect(cocoapodsValidator, same(mockCocoaPodsValidator));
      expect(iosSimulatorUtils, same(mockIOSSimulatorUtils));
      expect(iosWorkflow, same(mockIOSWorkflow));
      expect(plistParser, same(mockPlistParser));
      expect(xcdevice, same(mockXCDevice));
      expect(xcode, same(mockXcode));
      expect(xcodeProjectInterpreter, same(mockXcodeProjectInterpreter));
    });

    test('resolves DeferredArtifacts to local engine artifacts', () async {
      final ToolDependencies dependencies = await ToolDependencies.bootstrap(
        fs: fs,
        logger: logger,
        platform: platform,
        processManager: processManager,
        templateRenderer: FakeTemplateRenderer(),
      );

      if (dependencies.toolContext.artifacts case final DeferredArtifacts artifacts) {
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
        fail('Expected dependencies.toolContext.artifacts to be DeferredArtifacts');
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
      expect(dependencies.androidContext.androidSdk, isNotNull);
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
      final Java? java = dependencies.androidContext.java;
      final AndroidStudio? studio = dependencies.androidContext.androidStudio;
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

      expect(dependencies.androidContext.java, same(mockJava));
      expect(dependencies.androidContext.gradleUtils, same(mockGradle));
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

        final PreRunValidator preRunValidator = dependencies.toolContext.preRunValidator;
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

      expect(dependencies.toolContext.preRunValidator, isNot(isA<NoOpPreRunValidator>()));
    });
  });

  group('AndroidContext', () {
    test(
      'evaluates androidSdk, androidStudio, gradleUtils, and java lazily and memoizes results',
      () {
        var sdkEvaluations = 0;
        var studioEvaluations = 0;
        var gradleEvaluations = 0;
        var javaEvaluations = 0;

        final mockSdk = FakeAndroidSdk();
        final mockStudio = FakeAndroidStudio();
        final mockGradle = FakeGradleUtils();
        final mockJava = FakeJava();

        final context = AndroidContext(
          androidSdkBuilder: () {
            sdkEvaluations++;
            return mockSdk;
          },
          androidStudioBuilder: () {
            studioEvaluations++;
            return mockStudio;
          },
          gradleUtilsBuilder: () {
            gradleEvaluations++;
            return mockGradle;
          },
          javaBuilder: () {
            javaEvaluations++;
            return mockJava;
          },
        );

        // No factory has been invoked upon instantiation.
        expect(sdkEvaluations, 0);
        expect(studioEvaluations, 0);
        expect(gradleEvaluations, 0);
        expect(javaEvaluations, 0);

        // Accessing androidSdk multiple times evaluates factory exactly once.
        expect(context.androidSdk, same(mockSdk));
        expect(context.androidSdk, same(mockSdk));
        expect(sdkEvaluations, 1);
        expect(studioEvaluations, 0);
        expect(gradleEvaluations, 0);
        expect(javaEvaluations, 0);

        // Accessing androidStudio multiple times evaluates factory exactly once.
        expect(context.androidStudio, same(mockStudio));
        expect(context.androidStudio, same(mockStudio));
        expect(studioEvaluations, 1);
        expect(gradleEvaluations, 0);
        expect(javaEvaluations, 0);

        // Accessing gradleUtils multiple times evaluates factory exactly once.
        expect(context.gradleUtils, same(mockGradle));
        expect(context.gradleUtils, same(mockGradle));
        expect(gradleEvaluations, 1);
        expect(javaEvaluations, 0);

        // Accessing java multiple times evaluates factory exactly once.
        expect(context.java, same(mockJava));
        expect(context.java, same(mockJava));
        expect(javaEvaluations, 1);
      },
    );

    test('memoizes null results without re-invoking factory closures', () {
      var sdkEvaluations = 0;
      var studioEvaluations = 0;
      var javaEvaluations = 0;

      final context = AndroidContext(
        androidSdkBuilder: () {
          sdkEvaluations++;
          return null;
        },
        androidStudioBuilder: () {
          studioEvaluations++;
          return null;
        },
        gradleUtilsBuilder: FakeGradleUtils.new,
        javaBuilder: () {
          javaEvaluations++;
          return null;
        },
      );

      expect(context.androidSdk, isNull);
      expect(context.androidSdk, isNull);
      expect(sdkEvaluations, 1);

      expect(context.androidStudio, isNull);
      expect(context.androidStudio, isNull);
      expect(studioEvaluations, 1);

      expect(context.java, isNull);
      expect(context.java, isNull);
      expect(javaEvaluations, 1);
    });
  });

  group('AppleContext', () {
    test('evaluates all dependencies lazily and memoizes results', () {
      var cocoaPodsEvaluations = 0;
      var cocoapodsValidatorEvaluations = 0;
      var iosSimulatorUtilsEvaluations = 0;
      var iosWorkflowEvaluations = 0;
      var plistParserEvaluations = 0;
      var xcdeviceEvaluations = 0;
      var xcodeEvaluations = 0;
      var xcodeProjectInterpreterEvaluations = 0;

      final mockCocoaPods = FakeCocoaPods();
      final mockCocoaPodsValidator = FakeCocoaPodsValidator();
      final mockIOSSimulatorUtils = FakeIOSSimulatorUtils();
      final mockIOSWorkflow = FakeIOSWorkflow();
      final mockPlistParser = FakePlistParser();
      final mockXCDevice = FakeXCDevice();
      final mockXcode = FakeXcode();
      final mockXcodeProjectInterpreter = FakeXcodeProjectInterpreter();

      final context = AppleContext(
        cocoaPodsBuilder: () {
          cocoaPodsEvaluations++;
          return mockCocoaPods;
        },
        cocoapodsValidatorBuilder: () {
          cocoapodsValidatorEvaluations++;
          return mockCocoaPodsValidator;
        },
        iosSimulatorUtilsBuilder: () {
          iosSimulatorUtilsEvaluations++;
          return mockIOSSimulatorUtils;
        },
        iosWorkflowBuilder: () {
          iosWorkflowEvaluations++;
          return mockIOSWorkflow;
        },
        plistParserBuilder: () {
          plistParserEvaluations++;
          return mockPlistParser;
        },
        xcdeviceBuilder: () {
          xcdeviceEvaluations++;
          return mockXCDevice;
        },
        xcodeBuilder: () {
          xcodeEvaluations++;
          return mockXcode;
        },
        xcodeProjectInterpreterBuilder: () {
          xcodeProjectInterpreterEvaluations++;
          return mockXcodeProjectInterpreter;
        },
      );

      // No builder has been invoked upon instantiation.
      expect(cocoaPodsEvaluations, 0);
      expect(cocoapodsValidatorEvaluations, 0);
      expect(iosSimulatorUtilsEvaluations, 0);
      expect(iosWorkflowEvaluations, 0);
      expect(plistParserEvaluations, 0);
      expect(xcdeviceEvaluations, 0);
      expect(xcodeEvaluations, 0);
      expect(xcodeProjectInterpreterEvaluations, 0);

      // Accessing properties multiple times evaluates builder exactly once.
      expect(context.cocoaPods, same(mockCocoaPods));
      expect(context.cocoaPods, same(mockCocoaPods));
      expect(cocoaPodsEvaluations, 1);

      expect(context.cocoapodsValidator, same(mockCocoaPodsValidator));
      expect(context.cocoapodsValidator, same(mockCocoaPodsValidator));
      expect(cocoapodsValidatorEvaluations, 1);

      expect(context.iosSimulatorUtils, same(mockIOSSimulatorUtils));
      expect(context.iosSimulatorUtils, same(mockIOSSimulatorUtils));
      expect(iosSimulatorUtilsEvaluations, 1);

      expect(context.iosWorkflow, same(mockIOSWorkflow));
      expect(context.iosWorkflow, same(mockIOSWorkflow));
      expect(iosWorkflowEvaluations, 1);

      expect(context.plistParser, same(mockPlistParser));
      expect(context.plistParser, same(mockPlistParser));
      expect(plistParserEvaluations, 1);

      expect(context.xcdevice, same(mockXCDevice));
      expect(context.xcdevice, same(mockXCDevice));
      expect(xcdeviceEvaluations, 1);

      expect(context.xcode, same(mockXcode));
      expect(context.xcode, same(mockXcode));
      expect(xcodeEvaluations, 1);

      expect(context.xcodeProjectInterpreter, same(mockXcodeProjectInterpreter));
      expect(context.xcodeProjectInterpreter, same(mockXcodeProjectInterpreter));
      expect(xcodeProjectInterpreterEvaluations, 1);
    });
  });

  group('WebContext', () {
    test('lazily evaluates and memoizes builders', () {
      var chromiumLauncherEvaluations = 0;
      var webWorkflowEvaluations = 0;
      final fakeLauncher = FakeChromiumLauncher();
      final fakeWorkflow = FakeWebWorkflow();

      final webContext = WebContext(
        chromiumLauncherBuilder: () {
          chromiumLauncherEvaluations++;
          return fakeLauncher;
        },
        webWorkflowBuilder: () {
          webWorkflowEvaluations++;
          return fakeWorkflow;
        },
      );

      expect(chromiumLauncherEvaluations, 0);
      expect(webWorkflowEvaluations, 0);

      expect(webContext.chromiumLauncher, same(fakeLauncher));
      expect(webContext.chromiumLauncher, same(fakeLauncher));
      expect(chromiumLauncherEvaluations, 1);

      expect(webContext.webWorkflow, same(fakeWorkflow));
      expect(webContext.webWorkflow, same(fakeWorkflow));
      expect(webWorkflowEvaluations, 1);
    });

    test('ToolDependencies.bootstrap asserts if both webContext and webFlutterDeviceBuilder are provided', () async {
      await expectLater(
        () => ToolDependencies.bootstrap(
          templateRenderer: FakeTemplateRenderer(),
          webContext: FakeWebContext(),
          webFlutterDeviceBuilder: (
            Device device, {
            required Object buildInfo,
            required Object developmentShaderCompiler,
            required Object flutterProject,
            required Object? generator,
            required Object targetPlatform,
            required ToolContext toolContext,
            Map<String, Object?> platformArgs = const <String, Object?>{},
            Object? urlTunneller,
            String? userIdentifier,
            Object? webConfig,
          }) => throw UnimplementedError(),
        ),
        throwsAssertionError,
      );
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

      // Verify legacy context wrappers return the same cached instances.
      expect(deps.androidContext.androidSdk, same(deps.androidSdkLocator.androidSdk));
      expect(deps.androidContext.androidStudio, same(deps.androidStudioLocator.androidStudio));
      expect(deps.androidContext.gradleUtils, same(deps.gradleUtils));
      expect(deps.androidContext.java, same(deps.javaLocator.java));
      expect(deps.appleContext.cocoaPods, same(deps.cocoaPods));
      expect(deps.appleContext.cocoapodsValidator, same(deps.cocoapodsValidator));
      expect(deps.appleContext.iosSimulatorUtils, same(deps.iosSimulatorUtils));
      expect(deps.appleContext.iosWorkflow, same(deps.iosWorkflow));
      expect(deps.appleContext.plistParser, same(deps.plistParser));
      expect(deps.appleContext.xcdevice, same(deps.xcdevice));
      expect(deps.appleContext.xcode, same(deps.xcode));
      expect(deps.appleContext.xcodeProjectInterpreter, same(deps.xcodeProjectInterpreter));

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
      var sdkEvaluations = 0;
      var cocoaPodsEvaluations = 0;

      final base = ToolDependencies(
        analytics: const NoOpAnalytics(),
        androidBuilder: FakeToolDependencies().androidBuilder,
        androidContext: AndroidContext(
          androidSdkBuilder: () {
            sdkEvaluations++;
            return FakeAndroidSdk();
          },
          androidStudioBuilder: () => null,
          gradleUtilsBuilder: FakeGradleUtils.new,
          javaBuilder: () => null,
        ),
        androidWorkflow: FakeToolDependencies().androidWorkflow,
        appleContext: AppleContext(
          cocoaPodsBuilder: () {
            cocoaPodsEvaluations++;
            return FakeCocoaPods();
          },
          cocoapodsValidatorBuilder: FakeCocoaPodsValidator.new,
          iosSimulatorUtilsBuilder: FakeIOSSimulatorUtils.new,
          iosWorkflowBuilder: FakeIOSWorkflow.new,
          plistParserBuilder: FakePlistParser.new,
          xcdeviceBuilder: FakeXCDevice.new,
          xcodeBuilder: FakeXcode.new,
          xcodeProjectInterpreterBuilder: FakeXcodeProjectInterpreter.new,
        ),
        applicationPackageFactory: FakeToolDependencies().applicationPackageFactory,
        assetBundleFactory: FakeToolDependencies().assetBundleFactory,
        buildSystem: FakeBuildSystem(),
        buildTargets: FakeBuildTargets(),
        crashReporter: FakeCrashReporter(),
        deviceManager: FakeDeviceManager(),
        devtoolsLauncher: FakeDevtoolsLauncher(),
        doctor: FakeDoctor(),
        emulatorManager: FakeEmulatorManager(),
        extensionBuildManager: FakeToolDependencies().extensionBuildManager,
        extensionCleanManager: FakeToolDependencies().extensionCleanManager,
        extensionManager: FakeExtensionManager(),
        featureFlags: TestFeatureFlags(),
        macOSWorkflow: FakeToolDependencies().macOSWorkflow,
        mdnsVmServiceDiscovery: FakeToolDependencies().mdnsVmServiceDiscovery,
        pub: FakeToolDependencies().pub,
        templatePathProvider: FakeToolDependencies().templatePathProvider,
        templateRenderer: FakeTemplateRenderer(),
        toolContext: FakeToolContext(fs: fs, platform: platform),
        webContext: FakeWebContext(),
        windowsWorkflow: FakeToolDependencies().windowsWorkflow,
      );

      final overrideFs = MemoryFileSystem.test();
      final wrapped = _FsOverrideToolDependencies(base, fsOverride: overrideFs);
      final execDeps = ExecutableToolDependencies(base);

      expect(execDeps, isA<RunToolContext>());
      expect(sdkEvaluations, 0);
      expect(cocoaPodsEvaluations, 0);

      expect(wrapped.fs, same(overrideFs));
      overrideFs.directory('/work/override_check_01').createSync(recursive: true);
      final Directory uniqueDir = wrapped.fileSystemUtils.getUniqueDirectory(
        overrideFs.directory('/work'),
        'override_check',
      );
      expect(uniqueDir.fileSystem, same(overrideFs));
      expect(uniqueDir.basename, 'override_check_02');

      expect(wrapped.androidSdkLocator, same(base.androidSdkLocator));
      expect(wrapped.androidSdkLocator.androidSdk, same(base.androidSdkLocator.androidSdk));
      expect(sdkEvaluations, 1);
      expect(execDeps.cocoaPods, same(base.cocoaPods));
      expect(cocoaPodsEvaluations, 1);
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
      expect(base.toolContext.fs, same(base.fs));
      expect(base.toolContext.logger, same(base.logger));
      expect(base.toolContext.cache, same(base.cache));
      expect(base.toolContext.signals, same(base.signals));
      expect(
        () => base.toolContext.processManager.runSync(<String>['echo', 'hi']),
        throwsA(isA<TestFailure>()),
      );

      final pubCtx = TestPubAndToolingCommandContext.from(base);
      expect(pubCtx.fs, same(base.fs));
      expect(pubCtx.logger, same(base.logger));
      expect(pubCtx.appleContext.cocoaPods, same(pubCtx.cocoaPods));
      expect(pubCtx.androidContext.gradleUtils, same(pubCtx.gradleUtils));

      final devicesCtx = TestTargetDevicesCommandContext.from(base);
      expect(devicesCtx.fs, same(base.fs));
      expect(devicesCtx.deviceManager, isNotNull);
      expect(devicesCtx.doctor, isNotNull);

      final bothCtx = TestPubAndTargetDevicesCommandContext.from(pubCtx);
      expect(bothCtx.cocoaPods, same(pubCtx.cocoaPods));
      expect(bothCtx.pub, same(pubCtx.pub));

      final runnerCtx = TestFlutterCommandRunnerContext.from(devicesCtx);
      expect(runnerCtx.deviceManager, same(devicesCtx.deviceManager));
      expect(runnerCtx.doctor, same(devicesCtx.doctor));
      expect(runnerCtx.toolContext.artifacts, same(runnerCtx.artifacts));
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
