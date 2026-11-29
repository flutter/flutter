// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/application_package.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/ios/application_package.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/contexts.dart' show TestFlutterCommandContext;
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';
import '../src/package_config.dart';

void main() {
  group('Apk with partial Android SDK works', () {
    late FakeAndroidSdk sdk;
    late FakeProcessManager fakeProcessManager;
    late MemoryFileSystem fs;
    late Cache cache;

    setUp(() async {
      sdk = FakeAndroidSdk();
      fakeProcessManager = FakeProcessManager.empty();
      fs = MemoryFileSystem.test();
      cache = Cache.test(flutterRoot: '../..', processManager: FakeProcessManager.any());
      sdk.licensesAvailable = true;
      final FlutterProject project = FlutterProject.fromDirectoryTest(fs.currentDirectory);
      fs
          .file(
            project.android.hostAppGradleRoot
                .childFile(const LocalPlatform().isWindows ? 'gradlew.bat' : 'gradlew')
                .path,
          )
          .createSync(recursive: true);
    });

    test('does not throw and exception when build info is null', () async {
      const aaptPath = 'aaptPath';
      final File apkFile = fs.file('app.apk');
      final sdkVersion = FakeAndroidSdkVersion();
      sdkVersion.aaptPath = aaptPath;
      sdk.latestVersion = sdkVersion;
      sdk.platformToolsAvailable = true;
      sdk.licensesAvailable = false;

      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[aaptPath, 'dump', 'xmltree', apkFile.path, 'AndroidManifest.xml'],
          stdout: _aaptDataWithDefaultEnabledAndMainLauncherActivity,
        ),
      );

      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[
            aaptPath,
            'dump',
            'xmltree',
            fs.path.join('module_project', 'build', 'host', 'outputs', 'apk', 'app.apk'),
            'AndroidManifest.xml',
          ],
          stdout: _aaptDataWithDefaultEnabledAndMainLauncherActivity,
        ),
      );

      await FlutterApplicationPackageFactory(
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: _applicationPackageFactoryContext(
          androidSdk: sdk,
          cache: cache,
          fs: fs,
          processManager: fakeProcessManager,
        ),
      ).getPackageForPlatform(TargetPlatform.android_arm, applicationBinary: apkFile);
      final logger = BufferLogger.test();
      final FlutterProject project = await aModuleProject(fs: fs, logger: logger);
      project.android.hostAppGradleRoot.childFile('build.gradle').createSync(recursive: true);
      final File appGradle = project.android.hostAppGradleRoot.childFile(
        fs.path.join('app', 'build.gradle'),
      );
      appGradle.createSync(recursive: true);
      appGradle.writeAsStringSync("def flutterPluginVersion = 'managed'");
      final File apkDebugFile = project.directory
          .childDirectory('build')
          .childDirectory('host')
          .childDirectory('outputs')
          .childDirectory('apk')
          .childFile('app.apk');
      apkDebugFile.createSync(recursive: true);
      final AndroidApk? androidApk = await AndroidApk.fromAndroidProject(
        project.android,
        context: TestFlutterCommandContext(
          androidSdk: sdk,
          config: Config.test(),
          fs: fs,
          logger: logger,
          processManager: fakeProcessManager,
          processUtils: ProcessUtils(processManager: fakeProcessManager, logger: logger),
          userMessages: UserMessages(),
        ),
      );
      expect(androidApk, isNotNull);
    });

    test('correct debug filename in module projects', () async {
      const aaptPath = 'aaptPath';
      final File apkFile = fs.file('app-debug.apk');
      final sdkVersion = FakeAndroidSdkVersion();
      sdkVersion.aaptPath = aaptPath;
      sdk.latestVersion = sdkVersion;
      sdk.platformToolsAvailable = true;
      sdk.licensesAvailable = false;

      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[aaptPath, 'dump', 'xmltree', apkFile.path, 'AndroidManifest.xml'],
          stdout: _aaptDataWithDefaultEnabledAndMainLauncherActivity,
        ),
      );

      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[
            aaptPath,
            'dump',
            'xmltree',
            fs.path.join(
              'module_project',
              'build',
              'host',
              'outputs',
              'apk',
              'debug',
              'app-debug.apk',
            ),
            'AndroidManifest.xml',
          ],
          stdout: _aaptDataWithDefaultEnabledAndMainLauncherActivity,
        ),
      );

      await FlutterApplicationPackageFactory(
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: _applicationPackageFactoryContext(
          androidSdk: sdk,
          cache: cache,
          fs: fs,
          processManager: fakeProcessManager,
        ),
      ).getPackageForPlatform(TargetPlatform.android_arm, applicationBinary: apkFile);
      final logger = BufferLogger.test();
      final FlutterProject project = await aModuleProject(fs: fs, logger: logger);
      project.android.hostAppGradleRoot.childFile('build.gradle').createSync(recursive: true);
      final File appGradle = project.android.hostAppGradleRoot.childFile(
        fs.path.join('app', 'build.gradle'),
      );
      appGradle.createSync(recursive: true);
      appGradle.writeAsStringSync("def flutterPluginVersion = 'managed'");
      final File apkDebugFile = project.directory
          .childDirectory('build')
          .childDirectory('host')
          .childDirectory('outputs')
          .childDirectory('apk')
          .childDirectory('debug')
          .childFile('app-debug.apk');
      apkDebugFile.createSync(recursive: true);
      final AndroidApk? androidApk = await AndroidApk.fromAndroidProject(
        project.android,
        buildInfo: const BuildInfo(
          BuildMode.debug,
          null,
          treeShakeIcons: false,
          packageConfigPath: '.dart_tool/package_config.json',
        ),
        context: TestFlutterCommandContext(
          androidSdk: sdk,
          config: Config.test(),
          fs: fs,
          logger: logger,
          processManager: fakeProcessManager,
          processUtils: ProcessUtils(processManager: fakeProcessManager, logger: logger),
          userMessages: UserMessages(),
        ),
      );
      expect(androidApk, isNotNull);
    });

    test('AndroidApk.fromAndroidProject parses manifest with activity-alias', () async {
      final logger = BufferLogger.test();
      final FlutterProject project = await aModuleProject(fs: fs, logger: logger);
      project.android.hostAppGradleRoot.childFile('build.gradle').createSync(recursive: true);
      final File appGradle = project.android.hostAppGradleRoot.childFile(
        fs.path.join('app', 'build.gradle'),
      );
      appGradle.createSync(recursive: true);
      appGradle.writeAsStringSync("def flutterPluginVersion = 'managed'");

      // Create AndroidManifest.xml with activity-alias
      final File manifestFile = project.android.appManifestFile;
      manifestFile.createSync(recursive: true);
      manifestFile.writeAsStringSync('''
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
          package="io.flutter.examples.hello_world">
    <application android:name="io.flutter.app.FlutterApplication">
        <activity android:name=".MainActivity" android:enabled="true">
        </activity>
        <activity-alias
            android:name=".LauncherAlias"
            android:targetActivity=".MainActivity">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity-alias>
    </application>
</manifest>
''');

      final AndroidApk? androidApk = await AndroidApk.fromAndroidProject(
        project.android,
        buildInfo: const BuildInfo(
          BuildMode.debug,
          null,
          treeShakeIcons: false,
          packageConfigPath: '.dart_tool/package_config.json',
        ),
        context: TestFlutterCommandContext(
          androidSdk: sdk,
          config: Config.test(),
          fs: fs,
          logger: logger,
          processManager: fakeProcessManager,
          processUtils: ProcessUtils(processManager: fakeProcessManager, logger: logger),
          userMessages: UserMessages(),
        ),
      );

      expect(androidApk, isNotNull);
      expect(androidApk!.id, 'io.flutter.examples.hello_world');
      expect(androidApk.launchActivity, 'io.flutter.examples.hello_world/.LauncherAlias');
    });

    test(
      'AndroidApk.fromAndroidProject returns null if launch activity has no android:name',
      () async {
        final logger = BufferLogger.test();
        final FlutterProject project = await aModuleProject(fs: fs, logger: logger);
        project.android.hostAppGradleRoot.childFile('build.gradle').createSync(recursive: true);
        final File appGradle = project.android.hostAppGradleRoot.childFile(
          fs.path.join('app', 'build.gradle'),
        );
        appGradle.createSync(recursive: true);
        appGradle.writeAsStringSync("def flutterPluginVersion = 'managed'");

        // Create AndroidManifest.xml with launcher but missing name
        final File manifestFile = project.android.appManifestFile;
        manifestFile.createSync(recursive: true);
        manifestFile.writeAsStringSync('''
<?xml version="1.0" encoding="utf-8"?>
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
          package="io.flutter.examples.hello_world">
    <application android:name="io.flutter.app.FlutterApplication">
        <activity android:enabled="true">
            <intent-filter>
                <action android:name="android.intent.action.MAIN" />
                <category android:name="android.intent.category.LAUNCHER" />
            </intent-filter>
        </activity>
    </application>
</manifest>
''');

        final AndroidApk? androidApk = await AndroidApk.fromAndroidProject(
          project.android,
          buildInfo: const BuildInfo(
            BuildMode.debug,
            null,
            treeShakeIcons: false,
            packageConfigPath: '.dart_tool/package_config.json',
          ),
          context: TestFlutterCommandContext(
            androidSdk: sdk,
            config: Config.test(),
            fs: fs,
            logger: logger,
            processManager: fakeProcessManager,
            processUtils: ProcessUtils(processManager: fakeProcessManager, logger: logger),
            userMessages: UserMessages(),
          ),
        );

        expect(androidApk, isNull);
      },
    );

    test('Licenses not available, platform and buildtools available, apk exists', () async {
      const aaptPath = 'aaptPath';
      final File apkFile = fs.file('app-debug.apk');
      final sdkVersion = FakeAndroidSdkVersion();
      sdkVersion.aaptPath = aaptPath;
      sdk.latestVersion = sdkVersion;
      sdk.platformToolsAvailable = true;
      sdk.licensesAvailable = false;

      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[aaptPath, 'dump', 'xmltree', apkFile.path, 'AndroidManifest.xml'],
          stdout: _aaptDataWithDefaultEnabledAndMainLauncherActivity,
        ),
      );

      final ApplicationPackage applicationPackage = (await FlutterApplicationPackageFactory(
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: _applicationPackageFactoryContext(
          androidSdk: sdk,
          cache: cache,
          fs: fs,
          processManager: fakeProcessManager,
        ),
      ).getPackageForPlatform(TargetPlatform.android_arm, applicationBinary: apkFile))!;
      expect(applicationPackage.name, 'app-debug.apk');
      expect(applicationPackage, isA<PrebuiltApplicationPackage>());
      expect(
        (applicationPackage as PrebuiltApplicationPackage).applicationPackage.path,
        apkFile.path,
      );
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });

    test('Licenses available, build tools not, apk exists', () async {
      sdk.latestVersion = null;
      final FlutterProject project = FlutterProject.fromDirectoryTest(fs.currentDirectory);
      project.android.hostAppGradleRoot
          .childFile('gradle.properties')
          .writeAsStringSync('irrelevant');

      final Directory gradleWrapperDir = cache.getArtifactDirectory('gradle_wrapper');

      gradleWrapperDir.fileSystem
          .directory(gradleWrapperDir.childDirectory('gradle').childDirectory('wrapper'))
          .createSync(recursive: true);
      gradleWrapperDir.childFile('gradlew').writeAsStringSync('irrelevant');
      gradleWrapperDir.childFile('gradlew.bat').writeAsStringSync('irrelevant');

      await FlutterApplicationPackageFactory(
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: _applicationPackageFactoryContext(
          androidSdk: sdk,
          cache: cache,
          fs: fs,
          processManager: fakeProcessManager,
        ),
      ).getPackageForPlatform(
        TargetPlatform.android_arm,
        applicationBinary: fs.file('app-debug.apk'),
      );
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });

    test('Licenses available, build tools available, does not call gradle dependencies', () async {
      final AndroidSdkVersion sdkVersion = FakeAndroidSdkVersion();
      sdk.latestVersion = sdkVersion;

      await FlutterApplicationPackageFactory(
        plistParserBuilder: FakePlistParser.new,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: _applicationPackageFactoryContext(
          androidSdk: sdk,
          cache: cache,
          fs: fs,
          processManager: fakeProcessManager,
        ),
      ).getPackageForPlatform(TargetPlatform.android_arm);
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });

    test('returns null when failed to extract manifest', () async {
      final Logger logger = BufferLogger.test();
      final AndroidApk? androidApk = AndroidApk.fromApk(
        fs.file(''),
        context: TestFlutterCommandContext(
          androidSdk: sdk,
          logger: logger,
          processManager: fakeProcessManager,
          processUtils: ProcessUtils(processManager: fakeProcessManager, logger: logger),
        ),
      );

      expect(androidApk, isNull);
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });

    test('falls back to source AndroidManifest.xml when fromApk fails', () async {
      const aaptPath = 'aaptPath';
      final sdkVersion = FakeAndroidSdkVersion();
      sdkVersion.aaptPath = aaptPath;
      sdk.latestVersion = sdkVersion;
      sdk.platformToolsAvailable = true;
      sdk.licensesAvailable = false;

      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[
            aaptPath,
            'dump',
            'xmltree',
            fs.path.join('module_project', 'build', 'host', 'outputs', 'apk', 'app.apk'),
            'AndroidManifest.xml',
          ],
          exception: const ProcessException('aapt', <String>[]),
        ),
      );

      final logger = BufferLogger.test();
      final FlutterProject project = await aModuleProject(fs: fs, logger: logger);
      project.android.hostAppGradleRoot.childFile('build.gradle').createSync(recursive: true);
      final File appGradle = project.android.hostAppGradleRoot.childFile(
        fs.path.join('app', 'build.gradle'),
      );
      appGradle.createSync(recursive: true);
      appGradle.writeAsStringSync("def flutterPluginVersion = 'managed'");
      final File apkDebugFile = project.directory
          .childDirectory('build')
          .childDirectory('host')
          .childDirectory('outputs')
          .childDirectory('apk')
          .childFile('app.apk');
      apkDebugFile.createSync(recursive: true);

      final File sourceManifest = project.android.appManifestFile;
      sourceManifest.createSync(recursive: true);
      sourceManifest.writeAsStringSync('''
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="io.flutter.examples.hello_world">
    <application android:label="hello_world">
        <activity android:name="MainActivity">
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
    </application>
</manifest>
''');

      final AndroidApk? androidApk = await AndroidApk.fromAndroidProject(
        project.android,
        context: TestFlutterCommandContext(
          androidSdk: sdk,
          config: Config.test(),
          fs: fs,
          logger: logger,
          processManager: fakeProcessManager,
          processUtils: ProcessUtils(processManager: fakeProcessManager, logger: logger),
          userMessages: UserMessages(),
        ),
      );
      expect(androidApk, isNotNull);
      expect(androidApk!.id, 'io.flutter.examples.hello_world');
      expect(androidApk.launchActivity, 'io.flutter.examples.hello_world/MainActivity');
      expect(
        logger.warningText,
        contains('Failed to extract manifest from APK: falling back to source AndroidManifest.xml'),
      );
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });

    test('falls back to source AndroidManifest.xml when fromApk returns garbage', () async {
      const aaptPath = 'aaptPath';
      final sdkVersion = FakeAndroidSdkVersion();
      sdkVersion.aaptPath = aaptPath;
      sdk.latestVersion = sdkVersion;
      sdk.platformToolsAvailable = true;
      sdk.licensesAvailable = false;

      fakeProcessManager.addCommand(
        FakeCommand(
          command: <String>[
            aaptPath,
            'dump',
            'xmltree',
            fs.path.join('module_project', 'build', 'host', 'outputs', 'apk', 'app.apk'),
            'AndroidManifest.xml',
          ],
          stdout: 'this is garbage and not xml at all',
        ),
      );

      final logger = BufferLogger.test();
      final FlutterProject project = await aModuleProject(fs: fs, logger: logger);
      project.android.hostAppGradleRoot.childFile('build.gradle').createSync(recursive: true);
      final File appGradle = project.android.hostAppGradleRoot.childFile(
        fs.path.join('app', 'build.gradle'),
      );
      appGradle.createSync(recursive: true);
      appGradle.writeAsStringSync("def flutterPluginVersion = 'managed'");
      final File apkDebugFile = project.directory
          .childDirectory('build')
          .childDirectory('host')
          .childDirectory('outputs')
          .childDirectory('apk')
          .childFile('app.apk');
      apkDebugFile.createSync(recursive: true);

      final File sourceManifest = project.android.appManifestFile;
      sourceManifest.createSync(recursive: true);
      sourceManifest.writeAsStringSync('''
<manifest xmlns:android="http://schemas.android.com/apk/res/android"
    package="io.flutter.examples.hello_world">
    <application android:label="hello_world">
        <activity android:name="MainActivity">
            <intent-filter>
                <action android:name="android.intent.action.MAIN"/>
                <category android:name="android.intent.category.LAUNCHER"/>
            </intent-filter>
        </activity>
    </application>
</manifest>
''');

      final AndroidApk? androidApk = await AndroidApk.fromAndroidProject(
        project.android,
        context: TestFlutterCommandContext(
          androidSdk: sdk,
          config: Config.test(),
          fs: fs,
          logger: logger,
          processManager: fakeProcessManager,
          processUtils: ProcessUtils(processManager: fakeProcessManager, logger: logger),
          userMessages: UserMessages(),
        ),
      );
      expect(androidApk, isNotNull);
      expect(androidApk!.id, 'io.flutter.examples.hello_world');
      expect(androidApk.launchActivity, 'io.flutter.examples.hello_world/MainActivity');
      expect(
        logger.warningText,
        contains('Failed to extract manifest from APK: falling back to source AndroidManifest.xml'),
      );
      expect(logger.errorText, contains('Failed to parse manifest from APK'));
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });
  });

  group('ApkManifestData', () {
    test('Parses manifest with an Activity that has enabled set to true, action set to android.intent.action.MAIN and category set to android.intent.category.LAUNCHER', () {
      final ApkManifestData data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithExplicitEnabledAndMainLauncherActivity,
        BufferLogger.test(),
      )!;

      expect(data, isNotNull);
      expect(data.packageName, 'io.flutter.examples.hello_world');
      expect(data.launchableActivityName, 'io.flutter.examples.hello_world.MainActivity2');
    });

    test('Parses manifest with an Activity that has no value for its enabled field, action set to android.intent.action.MAIN and category set to android.intent.category.LAUNCHER', () {
      final ApkManifestData data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithDefaultEnabledAndMainLauncherActivity,
        BufferLogger.test(),
      )!;

      expect(data, isNotNull);
      expect(data.packageName, 'io.flutter.examples.hello_world');
      expect(data.launchableActivityName, 'io.flutter.examples.hello_world.MainActivity2');
    });

    test('Parses manifest with a dist namespace', () {
      final ApkManifestData data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithDistNamespace,
        BufferLogger.test(),
      )!;

      expect(data, isNotNull);
      expect(data.packageName, 'io.flutter.examples.hello_world');
      expect(data.launchableActivityName, 'io.flutter.examples.hello_world.MainActivity');
    });

    test('Error when parsing manifest with no Activity that has enabled set to true nor has no value for its enabled field', () {
      final logger = BufferLogger.test();
      final ApkManifestData? data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithNoEnabledActivity,
        logger,
      );

      expect(data, isNull);
      expect(
        logger.errorText,
        'Error running io.flutter.examples.hello_world. Default activity not found\n',
      );
    });

    test('Error when parsing manifest with no Activity that has action set to android.intent.action.MAIN', () {
      final logger = BufferLogger.test();
      final ApkManifestData? data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithNoMainActivity,
        logger,
      );

      expect(data, isNull);
      expect(
        logger.errorText,
        'Error running io.flutter.examples.hello_world. Default activity not found\n',
      );
    });

    test('Error when parsing manifest with no Activity that has category set to android.intent.category.LAUNCHER', () {
      final logger = BufferLogger.test();
      final ApkManifestData? data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithNoLauncherActivity,
        logger,
      );

      expect(data, isNull);
      expect(
        logger.errorText,
        'Error running io.flutter.examples.hello_world. Default activity not found\n',
      );
    });

    test('Parsing manifest with Activity that has multiple category, android.intent.category.LAUNCHER and android.intent.category.DEFAULT', () {
      final ApkManifestData data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithLauncherAndDefaultActivity,
        BufferLogger.test(),
      )!;

      expect(data, isNotNull);
      expect(data.packageName, 'io.flutter.examples.hello_world');
      expect(data.launchableActivityName, 'io.flutter.examples.hello_world.MainActivity');
    });

    test('Parses manifest with an ActivityAlias as the main launcher activity', () {
      final ApkManifestData data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithActivityAlias,
        BufferLogger.test(),
      )!;

      expect(data, isNotNull);
      expect(data.packageName, 'io.flutter.examples.hello_world');
      expect(data.launchableActivityName, 'io.flutter.examples.hello_world.LauncherAlias');
    });

    test('Parses manifest with missing application tag', () async {
      final ApkManifestData? data = ApkManifestData.parseFromXmlDump(
        _aaptDataWithoutApplication,
        BufferLogger.test(),
      );

      expect(data, isNull);
    });
  });

  group('PrebuiltIOSApp', () {
    late MemoryFileSystem fileSystem;
    late BufferLogger logger;
    late FakeOperatingSystemUtils os;
    late FakePlistParser testPlistParser;
    late TestFlutterCommandContext toolContext;

    setUp(() {
      fileSystem = MemoryFileSystem.test();
      logger = BufferLogger.test();
      os = FakeOperatingSystemUtils();
      testPlistParser = FakePlistParser();
      toolContext = TestFlutterCommandContext(
        config: Config.test(),
        fs: fileSystem,
        logger: logger,
        os: os,
        platform: FakePlatform(operatingSystem: 'macos'),
      );
    });

    test('Error on non-existing file', () {
      final iosApp = IOSApp.fromPrebuiltApp(
        fileSystem.file('not_existing.ipa'),
        plistParser: testPlistParser,
        context: toolContext,
      ) as PrebuiltIOSApp?;
      expect(iosApp, isNull);
      expect(
        logger.errorText,
        'File "not_existing.ipa" does not exist. Use an app bundle or an ipa.\n',
      );
    });

    test('Error on non-app-bundle folder', () {
      fileSystem.directory('regular_folder').createSync();
      final iosApp = IOSApp.fromPrebuiltApp(
        fileSystem.file('regular_folder'),
        plistParser: testPlistParser,
        context: toolContext,
      ) as PrebuiltIOSApp?;
      expect(iosApp, isNull);
      expect(logger.errorText, 'Folder "regular_folder" is not an app bundle.\n');
    });

    test('Error on no info.plist', () {
      fileSystem.directory('bundle.app').createSync();
      final iosApp = IOSApp.fromPrebuiltApp(
        fileSystem.file('bundle.app'),
        plistParser: testPlistParser,
        context: toolContext,
      ) as PrebuiltIOSApp?;
      expect(iosApp, isNull);
      expect(logger.errorText, 'Invalid prebuilt iOS app. Does not contain Info.plist.\n');
    });

    test('Error on bad info.plist', () {
      fileSystem.directory('bundle.app').createSync();
      fileSystem.file('bundle.app/Info.plist').createSync();
      final iosApp = IOSApp.fromPrebuiltApp(
        fileSystem.file('bundle.app'),
        plistParser: testPlistParser,
        context: toolContext,
      ) as PrebuiltIOSApp?;
      expect(iosApp, isNull);
      expect(
        logger.errorText,
        contains('Invalid prebuilt iOS app. Info.plist does not contain bundle identifier\n'),
      );
    });

    test('Success with app bundle', () {
      fileSystem.directory('bundle.app').createSync();
      fileSystem.file('bundle.app/Info.plist').createSync();
      testPlistParser.setProperty('CFBundleIdentifier', 'fooBundleId');
      final iosApp =
          IOSApp.fromPrebuiltApp(
                fileSystem.file('bundle.app'),
                plistParser: testPlistParser,
                context: toolContext,
              )!
              as PrebuiltIOSApp;
      expect(logger.errorText, isEmpty);
      expect(iosApp.uncompressedBundle.path, 'bundle.app');
      expect(iosApp.id, 'fooBundleId');
      expect(iosApp.bundleName, 'bundle.app');
      expect(iosApp.applicationPackage.path, fileSystem.directory('bundle.app').path);
    });

    test('Bad ipa zip-file, no payload dir', () {
      fileSystem.file('app.ipa').createSync();
      final iosApp = IOSApp.fromPrebuiltApp(
        fileSystem.file('app.ipa'),
        plistParser: testPlistParser,
        context: toolContext,
      ) as PrebuiltIOSApp?;
      expect(iosApp, isNull);
      expect(
        logger.errorText,
        'Invalid prebuilt iOS ipa. Does not contain a "Payload" directory.\n',
      );
    });

    test('Bad ipa zip-file, two app bundles', () {
      fileSystem.file('app.ipa').createSync();
      os.onUnzip = (File zipFile, Directory targetDirectory) {
        if (zipFile.path != 'app.ipa') {
          return;
        }
        final String bundlePath1 = fileSystem.path.join(
          targetDirectory.path,
          'Payload',
          'bundle1.app',
        );
        final String bundlePath2 = fileSystem.path.join(
          targetDirectory.path,
          'Payload',
          'bundle2.app',
        );
        fileSystem.directory(bundlePath1).createSync(recursive: true);
        fileSystem.directory(bundlePath2).createSync(recursive: true);
      };
      final iosApp = IOSApp.fromPrebuiltApp(
        fileSystem.file('app.ipa'),
        plistParser: testPlistParser,
        context: toolContext,
      ) as PrebuiltIOSApp?;
      expect(iosApp, isNull);
      expect(logger.errorText, 'Invalid prebuilt iOS ipa. Does not contain a single app bundle.\n');
    });

    test('Success with ipa', () {
      fileSystem.file('app.ipa').createSync();
      os.onUnzip = (File zipFile, Directory targetDirectory) {
        if (zipFile.path != 'app.ipa') {
          return;
        }
        final Directory bundleAppDir = fileSystem.directory(
          fileSystem.path.join(targetDirectory.path, 'Payload', 'bundle.app'),
        );
        bundleAppDir.createSync(recursive: true);
        testPlistParser.setProperty('CFBundleIdentifier', 'fooBundleId');
        fileSystem.file(fileSystem.path.join(bundleAppDir.path, 'Info.plist')).createSync();
      };
      final iosApp =
          IOSApp.fromPrebuiltApp(
                fileSystem.file('app.ipa'),
                plistParser: testPlistParser,
                context: toolContext,
              )!
              as PrebuiltIOSApp;
      expect(logger.errorText, isEmpty);
      expect(iosApp.uncompressedBundle.path, endsWith('bundle.app'));
      expect(iosApp.id, 'fooBundleId');
      expect(iosApp.bundleName, 'bundle.app');
      expect(iosApp.applicationPackage.path, fileSystem.file('app.ipa').path);
    });

    test('returns null when there is no ios or .ios directory', () async {
      fileSystem.file('pubspec.yaml').createSync();
      final iosApp = await IOSApp.fromIosProject(
        FlutterProject.fromDirectoryTest(fileSystem.currentDirectory).ios,
        null,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: toolContext,
      ) as BuildableIOSApp?;

      expect(iosApp, null);
    });

    test('returns null when there is no Runner.xcodeproj', () async {
      fileSystem.file('pubspec.yaml').createSync();
      fileSystem.file('ios/FooBar.xcodeproj').createSync(recursive: true);
      final iosApp = await IOSApp.fromIosProject(
        FlutterProject.fromDirectoryTest(fileSystem.currentDirectory).ios,
        null,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: toolContext,
      ) as BuildableIOSApp?;

      expect(iosApp, null);
      expect(logger.errorText, contains('Expected ios/Runner.xcodeproj but this file is missing.'));
    });

    test('returns null when there is no Runner.xcodeproj/project.pbxproj', () async {
      fileSystem.file('pubspec.yaml').createSync();
      fileSystem.directory('ios/Runner.xcodeproj').createSync(recursive: true);
      final iosApp = await IOSApp.fromIosProject(
        FlutterProject.fromDirectoryTest(fileSystem.currentDirectory).ios,
        null,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: toolContext,
      ) as BuildableIOSApp?;

      expect(iosApp, null);
      expect(
        logger.errorText,
        contains('Expected ios/Runner.xcodeproj/project.pbxproj but this file is missing.'),
      );
    });

    test('returns null when there with no product identifier', () async {
      fileSystem.file('pubspec.yaml').createSync();
      final Directory project = fileSystem.directory('ios/Runner.xcodeproj')
        ..createSync(recursive: true);
      project.childFile('project.pbxproj').createSync();
      final iosApp = await IOSApp.fromIosProject(
        FlutterProject.fromDirectoryTest(fileSystem.currentDirectory).ios,
        null,
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: toolContext,
      ) as BuildableIOSApp?;

      expect(iosApp, null);
      expect(logger.errorText, isEmpty);
    });

    test('handles project paths with periods in app name', () async {
      final iosApp = BuildableIOSApp(
        IosProject.fromFlutter(FlutterProject.fromDirectoryTest(fileSystem.currentDirectory)),
        'com.foo.bar',
        'Name.With.Dots',
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: toolContext,
      );
      expect(iosApp.name, 'Name.With.Dots');
      expect(iosApp.archiveBundleOutputPath, 'build/ios/archive/Name.With.Dots.xcarchive');
      expect(iosApp.deviceBundlePath, 'build/ios/iphoneos/Name.With.Dots.app');
      expect(iosApp.simulatorBundlePath, 'build/ios/iphonesimulator/Name.With.Dots.app');
      expect(
        iosApp.builtInfoPlistPathAfterArchive,
        'build/ios/archive/Name.With.Dots.xcarchive/Products/Applications/Name.With.Dots.app/Info.plist',
      );
    });

    test('returns project app icon dirname', () async {
      final iosApp = BuildableIOSApp(
        IosProject.fromFlutter(FlutterProject.fromDirectoryTest(fileSystem.currentDirectory)),
        'com.foo.bar',
        'Runner',
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: toolContext,
      );
      final String iconDirSuffix = fileSystem.path.join(
        'Runner',
        'Assets.xcassets',
        'AppIcon.appiconset',
      );
      expect(iosApp.projectAppIconDirName, fileSystem.path.join('ios', iconDirSuffix));
    });

    test('returns template app icon dirname for Contents.json', () async {
      final iosApp = BuildableIOSApp(
        IosProject.fromFlutter(
          FlutterProject.fromDirectory(fileSystem.currentDirectory, logger: logger),
        ),
        'com.foo.bar',
        'Runner',
        templatePathProvider: TemplatePathProvider(flutterRoot: getFlutterRoot()),
        context: toolContext,
      );
      final String iconDirSuffix = fileSystem.path.join(
        'Runner',
        'Assets.xcassets',
        'AppIcon.appiconset',
      );
      expect(
        iosApp.templateAppIconDirNameForContentsJson,
        fileSystem.path.join(
          getFlutterRoot(),
          'packages',
          'flutter_tools',
          'templates',
          'app',
          'ios.tmpl',
          iconDirSuffix,
        ),
      );
    });

    test('returns template app icon dirname for images', () async {
      final String toolsDir = fileSystem.path.join(getFlutterRoot(), 'packages', 'flutter_tools');
      final String packageConfigPath = fileSystem.path.join(
        toolsDir,
        '.dart_tool',
        'package_config.json',
      );
      fileSystem.file(packageConfigPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('''
{
  "configVersion": 2,
  "packages": [
    {
      "name": "flutter_template_images",
      "rootUri": "/flutter_template_images",
      "packageUri": "lib/",
      "languageVersion": "2.12"
    }
  ]
}
''');
      final iosApp = BuildableIOSApp(
        IosProject.fromFlutter(
          FlutterProject.fromDirectory(fileSystem.currentDirectory, logger: logger),
        ),
        'com.foo.bar',
        'Runner',
        templatePathProvider: TemplatePathProvider(flutterRoot: getFlutterRoot()),
        context: toolContext,
      );
      final String iconDirSuffix = fileSystem.path.join(
        'Runner',
        'Assets.xcassets',
        'AppIcon.appiconset',
      );
      expect(
        await iosApp.templateAppIconDirNameForImages,
        fileSystem.path.absolute(
          'flutter_template_images',
          'templates',
          'app',
          'ios.tmpl',
          iconDirSuffix,
        ),
      );
    });

    test('returns project launch image dirname', () async {
      final iosApp = BuildableIOSApp(
        IosProject.fromFlutter(FlutterProject.fromDirectoryTest(fileSystem.currentDirectory)),
        'com.foo.bar',
        'Runner',
        templatePathProvider: const TemplatePathProvider(flutterRoot: ''),
        context: toolContext,
      );
      final String launchImageDirSuffix = fileSystem.path.join(
        'Runner',
        'Assets.xcassets',
        'LaunchImage.imageset',
      );
      expect(iosApp.projectLaunchImageDirName, fileSystem.path.join('ios', launchImageDirSuffix));
    });

    test('returns template launch image dirname for Contents.json', () async {
      final iosApp = BuildableIOSApp(
        IosProject.fromFlutter(
          FlutterProject.fromDirectory(fileSystem.currentDirectory, logger: logger),
        ),
        'com.foo.bar',
        'Runner',
        templatePathProvider: TemplatePathProvider(flutterRoot: getFlutterRoot()),
        context: toolContext,
      );
      final String launchImageDirSuffix = fileSystem.path.join(
        'Runner',
        'Assets.xcassets',
        'LaunchImage.imageset',
      );
      expect(
        iosApp.templateLaunchImageDirNameForContentsJson,
        fileSystem.path.join(
          getFlutterRoot(),
          'packages',
          'flutter_tools',
          'templates',
          'app',
          'ios.tmpl',
          launchImageDirSuffix,
        ),
      );
    });

    test('returns template launch image dirname for images', () async {
      final String toolsDir = fileSystem.path.join(getFlutterRoot(), 'packages', 'flutter_tools');
      final String packageConfigPath = fileSystem.path.join(
        toolsDir,
        '.dart_tool',
        'package_config.json',
      );
      fileSystem.file(packageConfigPath)
        ..createSync(recursive: true)
        ..writeAsStringSync('''
{
  "configVersion": 2,
  "packages": [
    {
      "name": "flutter_template_images",
      "rootUri": "/flutter_template_images",
      "packageUri": "lib/",
      "languageVersion": "2.12"
    }
  ]
}
''');
      final iosApp = BuildableIOSApp(
        IosProject.fromFlutter(
          FlutterProject.fromDirectory(fileSystem.currentDirectory, logger: logger),
        ),
        'com.foo.bar',
        'Runner',
        templatePathProvider: TemplatePathProvider(flutterRoot: getFlutterRoot()),
        context: toolContext,
      );
      final String launchImageDirSuffix = fileSystem.path.join(
        'Runner',
        'Assets.xcassets',
        'LaunchImage.imageset',
      );
      expect(
        await iosApp.templateLaunchImageDirNameForImages,
        fileSystem.path.absolute(
          'flutter_template_images',
          'templates',
          'app',
          'ios.tmpl',
          launchImageDirSuffix,
        ),
      );
    });
  });
}

const _aaptDataWithExplicitEnabledAndMainLauncherActivity = '''
N: android=http://schemas.android.com/apk/res/android
  E: manifest (line=7)
    A: android:versionCode(0x0101021b)=(type 0x10)0x1
    A: android:versionName(0x0101021c)="0.0.1" (Raw: "0.0.1")
    A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
    E: uses-sdk (line=12)
      A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
      A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1b
    E: uses-permission (line=21)
      A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
    E: application (line=29)
      A: android:label(0x01010001)="hello_world" (Raw: "hello_world")
      A: android:icon(0x01010002)=@0x7f010000
      A: android:name(0x01010003)="io.flutter.app.FlutterApplication" (Raw: "io.flutter.app.FlutterApplication")
      A: android:debuggable(0x0101000f)=(type 0x12)0xffffffff
      E: activity (line=34)
        A: android:theme(0x01010000)=@0x1030009
        A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
        A: android:enabled(0x0101000e)=(type 0x12)0x0
        A: android:launchMode(0x0101001d)=(type 0x10)0x1
        A: android:configChanges(0x0101001f)=(type 0x11)0x400035b4
        A: android:windowSoftInputMode(0x0101022b)=(type 0x11)0x10
        A: android:hardwareAccelerated(0x010102d3)=(type 0x12)0xffffffff
        E: intent-filter (line=42)
          E: action (line=43)
            A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")
          E: category (line=45)
            A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")
      E: activity (line=48)
        A: android:theme(0x01010000)=@0x1030009
        A: android:label(0x01010001)="app2" (Raw: "app2")
        A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity2" (Raw: "io.flutter.examples.hello_world.MainActivity2")
        A: android:enabled(0x0101000e)=(type 0x12)0xffffffff
        E: intent-filter (line=53)
          E: action (line=54)
            A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")
          E: category (line=56)
            A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")''';

const _aaptDataWithDefaultEnabledAndMainLauncherActivity = '''
N: android=http://schemas.android.com/apk/res/android
  E: manifest (line=7)
    A: android:versionCode(0x0101021b)=(type 0x10)0x1
    A: android:versionName(0x0101021c)="0.0.1" (Raw: "0.0.1")
    A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
    E: uses-sdk (line=12)
      A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
      A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1b
    E: uses-permission (line=21)
      A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
    E: application (line=29)
      A: android:label(0x01010001)="hello_world" (Raw: "hello_world")
      A: android:icon(0x01010002)=@0x7f010000
      A: android:name(0x01010003)="io.flutter.app.FlutterApplication" (Raw: "io.flutter.app.FlutterApplication")
      A: android:debuggable(0x0101000f)=(type 0x12)0xffffffff
      E: activity (line=34)
        A: android:theme(0x01010000)=@0x1030009
        A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
        A: android:enabled(0x0101000e)=(type 0x12)0x0
        A: android:launchMode(0x0101001d)=(type 0x10)0x1
        A: android:configChanges(0x0101001f)=(type 0x11)0x400035b4
        A: android:windowSoftInputMode(0x0101022b)=(type 0x11)0x10
        A: android:hardwareAccelerated(0x010102d3)=(type 0x12)0xffffffff
        E: intent-filter (line=42)
          E: action (line=43)
            A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")
          E: category (line=45)
            A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")
      E: activity (line=48)
        A: android:theme(0x01010000)=@0x1030009
        A: android:label(0x01010001)="app2" (Raw: "app2")
        A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity2" (Raw: "io.flutter.examples.hello_world.MainActivity2")
        E: intent-filter (line=53)
          E: action (line=54)
            A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")
          E: category (line=56)
            A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")''';

const _aaptDataWithNoEnabledActivity = '''
N: android=http://schemas.android.com/apk/res/android
  E: manifest (line=7)
    A: android:versionCode(0x0101021b)=(type 0x10)0x1
    A: android:versionName(0x0101021c)="0.0.1" (Raw: "0.0.1")
    A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
    E: uses-sdk (line=12)
      A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
      A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1b
    E: uses-permission (line=21)
      A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
    E: application (line=29)
      A: android:label(0x01010001)="hello_world" (Raw: "hello_world")
      A: android:icon(0x01010002)=@0x7f010000
      A: android:name(0x01010003)="io.flutter.app.FlutterApplication" (Raw: "io.flutter.app.FlutterApplication")
      A: android:debuggable(0x0101000f)=(type 0x12)0xffffffff
      E: activity (line=34)
        A: android:theme(0x01010000)=@0x1030009
        A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
        A: android:enabled(0x0101000e)=(type 0x12)0x0
        A: android:launchMode(0x0101001d)=(type 0x10)0x1
        A: android:configChanges(0x0101001f)=(type 0x11)0x400035b4
        A: android:windowSoftInputMode(0x0101022b)=(type 0x11)0x10
        A: android:hardwareAccelerated(0x010102d3)=(type 0x12)0xffffffff
        E: intent-filter (line=42)
          E: action (line=43)
            A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")
          E: category (line=45)
            A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")''';

const _aaptDataWithNoMainActivity = '''
N: android=http://schemas.android.com/apk/res/android
  E: manifest (line=7)
    A: android:versionCode(0x0101021b)=(type 0x10)0x1
    A: android:versionName(0x0101021c)="0.0.1" (Raw: "0.0.1")
    A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
    E: uses-sdk (line=12)
      A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
      A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1b
    E: uses-permission (line=21)
      A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
    E: application (line=29)
      A: android:label(0x01010001)="hello_world" (Raw: "hello_world")
      A: android:icon(0x01010002)=@0x7f010000
      A: android:name(0x01010003)="io.flutter.app.FlutterApplication" (Raw: "io.flutter.app.FlutterApplication")
      A: android:debuggable(0x0101000f)=(type 0x12)0xffffffff
      E: activity (line=34)
        A: android:theme(0x01010000)=@0x1030009
        A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
        A: android:enabled(0x0101000e)=(type 0x12)0xffffffff
        A: android:launchMode(0x0101001d)=(type 0x10)0x1
        A: android:configChanges(0x0101001f)=(type 0x11)0x400035b4
        A: android:windowSoftInputMode(0x0101022b)=(type 0x11)0x10
        A: android:hardwareAccelerated(0x010102d3)=(type 0x12)0xffffffff
        E: intent-filter (line=42)
          E: category (line=43)
            A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")''';

const _aaptDataWithNoLauncherActivity = '''
N: android=http://schemas.android.com/apk/res/android
  E: manifest (line=7)
    A: android:versionCode(0x0101021b)=(type 0x10)0x1
    A: android:versionName(0x0101021c)="0.0.1" (Raw: "0.0.1")
    A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
    E: uses-sdk (line=12)
      A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
      A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1b
    E: uses-permission (line=21)
      A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
    E: application (line=29)
      A: android:label(0x01010001)="hello_world" (Raw: "hello_world")
      A: android:icon(0x01010002)=@0x7f010000
      A: android:name(0x01010003)="io.flutter.app.FlutterApplication" (Raw: "io.flutter.app.FlutterApplication")
      A: android:debuggable(0x0101000f)=(type 0x12)0xffffffff
      E: activity (line=34)
        A: android:theme(0x01010000)=@0x1030009
        A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
        A: android:enabled(0x0101000e)=(type 0x12)0xffffffff
        A: android:launchMode(0x0101001d)=(type 0x10)0x1
        A: android:configChanges(0x0101001f)=(type 0x11)0x400035b4
        A: android:windowSoftInputMode(0x0101022b)=(type 0x11)0x10
        A: android:hardwareAccelerated(0x010102d3)=(type 0x12)0xffffffff
        E: intent-filter (line=42)
          E: action (line=43)
            A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")''';

const _aaptDataWithLauncherAndDefaultActivity = '''
N: android=http://schemas.android.com/apk/res/android
  N: dist=http://schemas.android.com/apk/distribution
    E: manifest (line=7)
      A: android:versionCode(0x0101021b)=(type 0x10)0x1
      A: android:versionName(0x0101021c)="1.0" (Raw: "1.0")
      A: android:compileSdkVersion(0x01010572)=(type 0x10)0x1c
      A: android:compileSdkVersionCodename(0x01010573)="9" (Raw: "9")
      A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
      A: platformBuildVersionCode=(type 0x10)0x1
      A: platformBuildVersionName=(type 0x4)0x3f800000
      E: uses-sdk (line=13)
        A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
        A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1c
      E: dist:module (line=17)
        A: dist:instant=(type 0x12)0xffffffff
      E: uses-permission (line=24)
        A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
      E: application (line=32)
        A: android:label(0x01010001)="hello_world" (Raw: "hello_world")
        A: android:icon(0x01010002)=@0x7f010000
        A: android:name(0x01010003)="io.flutter.app.FlutterApplication" (Raw: "io.flutter.app.FlutterApplication")
        E: activity (line=36)
          A: android:theme(0x01010000)=@0x01030009
          A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
          A: android:launchMode(0x0101001d)=(type 0x10)0x1
          A: android:configChanges(0x0101001f)=(type 0x11)0x400037b4
          A: android:windowSoftInputMode(0x0101022b)=(type 0x11)0x10
          A: android:hardwareAccelerated(0x010102d3)=(type 0x12)0xffffffff
          E: intent-filter (line=43)
            E: action (line=44)
              A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")
            E: category (line=46)
              A: android:name(0x01010003)="android.intent.category.DEFAULT" (Raw: "android.intent.category.DEFAULT")
            E: category (line=47)
              A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")
''';

const _aaptDataWithDistNamespace = '''
N: android=http://schemas.android.com/apk/res/android
  N: dist=http://schemas.android.com/apk/distribution
    E: manifest (line=7)
      A: android:versionCode(0x0101021b)=(type 0x10)0x1
      A: android:versionName(0x0101021c)="1.0" (Raw: "1.0")
      A: android:compileSdkVersion(0x01010572)=(type 0x10)0x1c
      A: android:compileSdkVersionCodename(0x01010573)="9" (Raw: "9")
      A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
      A: platformBuildVersionCode=(type 0x10)0x1
      A: platformBuildVersionName=(type 0x4)0x3f800000
      E: uses-sdk (line=13)
        A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
        A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1c
      E: dist:module (line=17)
        A: dist:instant=(type 0x12)0xffffffff
      E: uses-permission (line=24)
        A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
      E: application (line=32)
        A: android:label(0x01010001)="hello_world" (Raw: "hello_world")
        A: android:icon(0x01010002)=@0x7f010000
        A: android:name(0x01010003)="io.flutter.app.FlutterApplication" (Raw: "io.flutter.app.FlutterApplication")
        E: activity (line=36)
          A: android:theme(0x01010000)=@0x01030009
          A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
          A: android:launchMode(0x0101001d)=(type 0x10)0x1
          A: android:configChanges(0x0101001f)=(type 0x11)0x400037b4
          A: android:windowSoftInputMode(0x0101022b)=(type 0x11)0x10
          A: android:hardwareAccelerated(0x010102d3)=(type 0x12)0xffffffff
          E: intent-filter (line=43)
            E: action (line=44)
              A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")
            E: category (line=46)
              A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")
''';

const _aaptDataWithoutApplication = '''
N: android=http://schemas.android.com/apk/res/android
  N: dist=http://schemas.android.com/apk/distribution
    E: manifest (line=7)
      A: android:versionCode(0x0101021b)=(type 0x10)0x1
      A: android:versionName(0x0101021c)="1.0" (Raw: "1.0")
      A: android:compileSdkVersion(0x01010572)=(type 0x10)0x1c
      A: android:compileSdkVersionCodename(0x01010573)="9" (Raw: "9")
      A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
      A: platformBuildVersionCode=(type 0x10)0x1
      A: platformBuildVersionName=(type 0x4)0x3f800000
      E: uses-sdk (line=13)
        A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
        A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1c
      E: dist:module (line=17)
        A: dist:instant=(type 0x12)0xffffffff
      E: uses-permission (line=24)
        A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
''';

class FakeOperatingSystemUtils extends Fake implements OperatingSystemUtils {
  void Function(File, Directory)? onUnzip;

  @override
  void unzip(File file, Directory targetDirectory) {
    onUnzip?.call(file, targetDirectory);
  }
}

class FakeAndroidSdk extends Fake implements AndroidSdk {
  @override
  late bool platformToolsAvailable;

  @override
  late bool licensesAvailable;

  @override
  AndroidSdkVersion? latestVersion;
}

class FakeAndroidSdkVersion extends Fake implements AndroidSdkVersion {
  @override
  late String aaptPath;
}

Future<FlutterProject> aModuleProject({required FileSystem fs, required Logger logger}) async {
  final Directory directory = fs.directory('module_project');
  writePackageConfigFiles(directory: directory, mainLibName: 'my_app');
  directory.childFile('pubspec.yaml').writeAsStringSync('''
name: my_module
flutter:
  module:
    androidPackage: com.example
''');
  return FlutterProject.fromDirectory(directory, logger: logger);
}

/// Concrete test implementation of [FlutterApplicationPackageFactoryContext].
class _TestFlutterApplicationPackageFactoryContext({
  @override required final AndroidSdk? androidSdk,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final ProcessUtils processUtils,
  @override required final FlutterProjectFactory projectFactory,
}) implements FlutterApplicationPackageFactoryContext;

FlutterApplicationPackageFactoryContext _applicationPackageFactoryContext({
  AndroidSdk? androidSdk,
  required Cache cache,
  required FileSystem fs,
  required ProcessManager processManager,
}) {
  final Logger logger = BufferLogger.test();
  final config = Config.test();
  return _TestFlutterApplicationPackageFactoryContext(
    androidSdk: androidSdk,
    cache: cache,
    config: config,
    fs: fs,
    logger: logger,
    os: FakeOperatingSystemUtils(),
    platform: FakePlatform(),
    processManager: processManager,
    processUtils: ProcessUtils(processManager: processManager, logger: logger),
    projectFactory: FlutterProjectFactory(fileSystem: fs, logger: logger, config: config),
  );
}

const String _aaptDataWithActivityAlias = '''
N: android=http://schemas.android.com/apk/res/android
  E: manifest (line=7)
    A: android:versionCode(0x0101021b)=(type 0x10)0x1
    A: android:versionName(0x0101021c)="0.0.1" (Raw: "0.0.1")
    A: package="io.flutter.examples.hello_world" (Raw: "io.flutter.examples.hello_world")
    E: uses-sdk (line=12)
      A: android:minSdkVersion(0x0101020c)=(type 0x10)0x10
      A: android:targetSdkVersion(0x01010270)=(type 0x10)0x1b
    E: uses-permission (line=21)
      A: android:name(0x01010003)="android.permission.INTERNET" (Raw: "android.permission.INTERNET")
    E: application (line=29)
      A: android:label(0x01010001)="hello_world" (Raw: "hello_world")
      A: android:icon(0x01010002)=@0x7f010000
      A: android:name(0x01010003)="io.flutter.app.FlutterApplication" (Raw: "io.flutter.app.FlutterApplication")
      A: android:debuggable(0x0101000f)=(type 0x12)0xffffffff
      E: activity (line=34)
        A: android:theme(0x01010000)=@0x1030009
        A: android:name(0x01010003)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
        A: android:enabled(0x0101000e)=(type 0x12)0xffffffff
        A: android:launchMode(0x0101001d)=(type 0x10)0x1
      E: activity-alias (line=38)
        A: android:name(0x01010003)="io.flutter.examples.hello_world.LauncherAlias" (Raw: "io.flutter.examples.hello_world.LauncherAlias")
        A: android:targetActivity(0x01010202)="io.flutter.examples.hello_world.MainActivity" (Raw: "io.flutter.examples.hello_world.MainActivity")
        E: intent-filter (line=42)
          E: action (line=43)
            A: android:name(0x01010003)="android.intent.action.MAIN" (Raw: "android.intent.action.MAIN")
          E: category (line=45)
            A: android:name(0x01010003)="android.intent.category.LAUNCHER" (Raw: "android.intent.category.LAUNCHER")''';
