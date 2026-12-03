// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' hide Platform;

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_builder.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_studio.dart';
import 'package:flutter_tools/src/android/application_package.dart';
import 'package:flutter_tools/src/android/gradle.dart';
import 'package:flutter_tools/src/android/gradle_errors.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart' as file_system;
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../integration.shard/test_utils.dart';
import 'common.dart';
import 'fake_process_manager.dart';
import 'fakes.dart' show FakeBotDetector, FakeGradleUtils, FakeOperatingSystemUtils;

/// Strict test implementation of [AndroidGradleBuilderContext].
///
/// Also satisfies [AndroidApkContext], [AndroidSdkContext], and
/// [GradleErrorHandlerContext] so tests can share one context across Gradle
/// builder, error handler, APK, and SDK setups.
class TestAndroidGradleBuilderContext
    implements AndroidApkContext, AndroidGradleBuilderContext, AndroidSdkContext {
  TestAndroidGradleBuilderContext({
    Analytics? analytics,
    AndroidSdk? androidSdk,
    AndroidSdkLocator? androidSdkLocator,
    AndroidStudio? androidStudio,
    AndroidStudioLocator? androidStudioLocator,
    this._artifacts,
    BotDetector? botDetector,
    this._cache,
    Config? config,
    file_system.FileSystem? fs,
    this._fileSystemUtils,
    this._gradleUtils,
    Java? java,
    JavaLocator? javaLocator,
    Logger? logger,
    this._os,
    Platform? platform,
    ProcessManager? processManager,
    this._processUtils,
  }) : assert(
         androidSdk == null || androidSdkLocator == null,
         'Cannot provide both androidSdk and androidSdkLocator.',
       ),
       assert(
         androidStudio == null || androidStudioLocator == null,
         'Cannot provide both androidStudio and androidStudioLocator.',
       ),
       assert(java == null || javaLocator == null, 'Cannot provide both java and javaLocator.'),
       analytics = analytics ?? const NoOpAnalytics(),
       androidSdkLocator = androidSdkLocator ?? AndroidSdkLocator.fixed(androidSdk),
       androidStudioLocator = androidStudioLocator ?? AndroidStudioLocator.fixed(androidStudio),
       botDetector = botDetector ?? const FakeBotDetector(false),
       config = config ?? Config.test(),
       fs = fs ?? MemoryFileSystem.test(),
       javaLocator = javaLocator ?? JavaLocator.fixed(java),
       logger = logger ?? BufferLogger.test(),
       platform = platform ?? FakePlatform(),
       processManager = processManager ?? FakeProcessManager.any();

  @override
  final Analytics analytics;

  @override
  final AndroidSdkLocator androidSdkLocator;

  @override
  final AndroidStudioLocator androidStudioLocator;

  final Artifacts? _artifacts;

  @override
  late final Artifacts artifacts = _artifacts ?? Artifacts.test(fileSystem: fs);

  @override
  final BotDetector botDetector;

  final Cache? _cache;

  @override
  late final Cache cache = _cache ?? Cache.test(fileSystem: fs, processManager: processManager);

  @override
  final Config config;

  @override
  final file_system.FileSystem fs;

  final file_system.FileSystemUtils? _fileSystemUtils;

  @override
  late final file_system.FileSystemUtils fileSystemUtils =
      _fileSystemUtils ?? file_system.FileSystemUtils(fileSystem: fs, platform: platform);

  final GradleUtils? _gradleUtils;

  @override
  late final GradleUtils gradleUtils = _gradleUtils ?? FakeGradleUtils();

  @override
  final JavaLocator javaLocator;

  @override
  final Logger logger;

  final OperatingSystemUtils? _os;

  @override
  late final OperatingSystemUtils os = _os ?? FakeOperatingSystemUtils();

  @override
  final Platform platform;

  @override
  final ProcessManager processManager;

  final ProcessUtils? _processUtils;

  @override
  late final ProcessUtils processUtils =
      _processUtils ?? ProcessUtils(processManager: processManager, logger: logger);
}

/// A fake implementation of [AndroidBuilder].
class FakeAndroidBuilder implements AndroidBuilder {
  @override
  Future<void> buildAar({
    required FlutterProject project,
    required Set<AndroidBuildInfo> androidBuildInfo,
    required String target,
    required Future<void> Function(FlutterProject, {required bool releaseMode}) generateTooling,
    String? outputDirectoryPath,
    required String buildNumber,
  }) async {}

  @override
  Future<void> buildApk({
    required FlutterProject project,
    required AndroidBuildInfo androidBuildInfo,
    required String target,
    bool configOnly = false,
  }) async {}

  @override
  Future<void> buildAab({
    required FlutterProject project,
    required AndroidBuildInfo androidBuildInfo,
    required String target,
    bool validateDeferredComponents = true,
    bool deferredComponentsEnabled = false,
    bool configOnly = false,
  }) async {}

  @override
  Future<List<String>> getBuildVariants({required FlutterProject project}) async =>
      const <String>[];

  @override
  Future<String> outputsAppLinkSettings(
    String buildVariant, {
    required FlutterProject project,
  }) async => '/';
}

/// Creates a [FlutterProject] in a directory named `flutter_project`
/// within [directoryOverride].
class FakeFlutterProjectFactory extends FlutterProjectFactory {
  FakeFlutterProjectFactory(
    this.directoryOverride, {
    Config? config,
    file_system.FileSystem? fileSystem,
    Logger? logger,
  }) : super(
         config: config ?? Config.test(),
         fileSystem:
             fileSystem ??
             (directoryOverride.fileSystem is ErrorHandlingFileSystem
                 ? directoryOverride.fileSystem
                 : ErrorHandlingFileSystem(
                     delegate: directoryOverride.fileSystem,
                     platform: const LocalPlatform(),
                   )),
         logger: logger ?? BufferLogger.test(),
       );

  final file_system.Directory directoryOverride;

  @override
  FlutterProject fromDirectory(Directory _) {
    projects.clear();
    return super.fromDirectory(directoryOverride.childDirectory('flutter_project'));
  }
}

// The following test outline shares a lot of similarities with the one in
// dev/devicelab/lib/framework/dependency_smoke_test_task_definition.dart
// When making changes here, consider making the corresponding changes to that
// file as well.

const gradleSettingsFileContent = r'''
pluginManagement {
    def flutterSdkPath = {
        def properties = new Properties()
        file("local.properties").withInputStream { properties.load(it) }
        def flutterSdkPath = properties.getProperty("flutter.sdk")
        assert flutterSdkPath != null, "flutter.sdk not set in local.properties"
        return flutterSdkPath
    }()

    includeBuild("$flutterSdkPath/packages/flutter_tools/gradle")

    repositories {
        google()
        mavenCentral()
        gradlePluginPortal()
    }
}

plugins {
    id "dev.flutter.flutter-plugin-loader" version "1.0.0"
    id "com.android.application" version "AGP_REPLACE_ME" apply false
    id "org.jetbrains.kotlin.android" version "KGP_REPLACE_ME" apply false
}

include ":app"

''';

const agpReplacementString = 'AGP_REPLACE_ME';
const kgpReplacementString = 'KGP_REPLACE_ME';

const gradleWrapperPropertiesFileContent = r'''
distributionBase=GRADLE_USER_HOME
distributionPath=wrapper/dists
zipStoreBase=GRADLE_USER_HOME
zipStorePath=wrapper/dists
distributionUrl=https\://services.gradle.org/distributions/gradle-GRADLE_REPLACE_ME-bin.zip

''';

const gradleReplacementString = 'GRADLE_REPLACE_ME';
const flutterCompileSdkString = 'flutter.compileSdkVersion';

class VersionTuple {
  VersionTuple({
    required this.agpVersion,
    required this.gradleVersion,
    required this.kotlinVersion,
    this.compileSdkVersion,
  });

  String agpVersion;
  String gradleVersion;
  String kotlinVersion;
  String? compileSdkVersion;

  @override
  String toString() {
    return '(AGP version: $agpVersion, Gradle version: $gradleVersion, Kotlin version: $kotlinVersion'
        '${(compileSdkVersion == null) ? '' : ', compileSdk version: $compileSdkVersion)'}';
  }
}

/// Creates a new Flutter project with the specified AGP, Gradle, and Kotlin
/// versions and then tries to call `flutter build apk`, returning the
/// ProcessResult.
Future<ProcessResult> buildFlutterApkWithSpecifiedDependencyVersions({
  required VersionTuple versions,
  required Directory tempDir,
  bool skipChecking = false,
}) async {
  // Create a new flutter project.
  final String flutterBin = fileSystem.path.join(getFlutterRoot(), 'bin', 'flutter');
  ProcessResult result = await processManager.run(<String>[
    flutterBin,
    'create',
    'dependency_checker_app',
    '--platforms=android',
  ], workingDirectory: tempDir.path);
  expect(result, const ProcessResultMatcher());

  final app = Directory(fileSystem.path.join(tempDir.path, 'dependency_checker_app'));

  if (versions.compileSdkVersion != null) {
    final appGradleBuild = File(
      fileSystem.path.join(app.path, 'android', 'app', 'build.gradle.kts'),
    );
    final String appBuildContent = appGradleBuild.readAsStringSync().replaceFirst(
      flutterCompileSdkString,
      versions.compileSdkVersion!,
    );
    appGradleBuild.writeAsStringSync(appBuildContent);
  }

  // Modify gradle version to passed in version.
  final gradleWrapperProperties = File(
    fileSystem.path.join(app.path, 'android', 'gradle', 'wrapper', 'gradle-wrapper.properties'),
  );
  final String propertyContent = gradleWrapperPropertiesFileContent.replaceFirst(
    gradleReplacementString,
    versions.gradleVersion,
  );
  await gradleWrapperProperties.writeAsString(propertyContent, flush: true);

  final gradleSettings = File(fileSystem.path.join(app.path, 'android', 'settings.gradle'));
  final String settingsContent = gradleSettingsFileContent
      .replaceFirst(agpReplacementString, versions.agpVersion)
      .replaceFirst(kgpReplacementString, versions.kotlinVersion);
  await gradleSettings.writeAsString(settingsContent, flush: true);

  // Ensure that gradle files exists from templates.
  result = await processManager.run(<String>[
    flutterBin,
    'build',
    'apk',
    '--debug',
    if (skipChecking) '--android-skip-build-dependency-validation',
  ], workingDirectory: app.path);
  return result;
}
