// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_cli.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart' as gradle_utils;
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/base/version.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/throwing_file_system.dart';

void main() {
  late FakeAndroidSdk sdk;
  late Logger logger;
  late MemoryFileSystem fileSystem;
  late FakeProcessManager processManager;
  late FakeStdio stdio;

  setUp(() {
    sdk = FakeAndroidSdk();
    fileSystem = MemoryFileSystem.test();
    fileSystem.directory('/home/me').createSync(recursive: true);
    logger = BufferLogger.test();
    processManager = FakeProcessManager.empty();
    stdio = FakeStdio();
  });

  test('AndroidWorkflow handles a null AndroidSDK', () {
    final androidWorkflow = AndroidWorkflow(
      featureFlags: TestFeatureFlags(),
      androidSdkBuilder: () => null,
    );

    expect(androidWorkflow.canLaunchDevices, false);
    expect(androidWorkflow.canListDevices, false);
    expect(androidWorkflow.canListEmulators, false);
  });

  test('AndroidWorkflow handles a null adb', () {
    final androidSdk = FakeAndroidSdk();
    androidSdk.adbPath = null;
    final androidWorkflow = AndroidWorkflow(
      featureFlags: TestFeatureFlags(),
      androidSdkBuilder: () => androidSdk,
    );

    expect(androidWorkflow.canLaunchDevices, false);
    expect(androidWorkflow.canListDevices, false);
    expect(androidWorkflow.canListEmulators, false);
  });

  // Android SDK is actually supported on Linux Arm64 hosts.
  test('Support for Android SDK on Linux Arm Hosts', () {
    final androidSdk = FakeAndroidSdk();
    androidSdk.adbPath = null;
    final androidWorkflow = AndroidWorkflow(
      featureFlags: TestFeatureFlags(),
      androidSdkBuilder: () => androidSdk,
    );

    expect(androidWorkflow.appliesToHostPlatform, isTrue);
    expect(androidWorkflow.canLaunchDevices, isFalse);
    expect(androidWorkflow.canListDevices, isFalse);
    expect(androidWorkflow.canListEmulators, isFalse);
  });

  test('AndroidWorkflow is disabled if feature is disabled', () {
    final androidSdk = FakeAndroidSdk();
    androidSdk.adbPath = 'path/to/adb';
    final androidWorkflow = AndroidWorkflow(
      featureFlags: TestFeatureFlags(isAndroidEnabled: false),
      androidSdkBuilder: () => androidSdk,
    );

    expect(androidWorkflow.appliesToHostPlatform, false);
    expect(androidWorkflow.canLaunchDevices, false);
    expect(androidWorkflow.canListDevices, false);
    expect(androidWorkflow.canListEmulators, false);
  });

  test('AndroidWorkflow cannot list emulators if emulatorPath is null', () {
    final androidSdk = FakeAndroidSdk();
    androidSdk.adbPath = 'path/to/adb';
    final androidWorkflow = AndroidWorkflow(
      featureFlags: TestFeatureFlags(),
      androidSdkBuilder: () => androidSdk,
    );

    expect(androidWorkflow.appliesToHostPlatform, true);
    expect(androidWorkflow.canLaunchDevices, true);
    expect(androidWorkflow.canListDevices, true);
    expect(androidWorkflow.canListEmulators, false);
  });

  test('AndroidWorkflow can list emulators', () {
    final androidSdk = FakeAndroidSdk();
    androidSdk.adbPath = 'path/to/adb';
    androidSdk.emulatorPath = 'path/to/emulator';
    final androidWorkflow = AndroidWorkflow(
      featureFlags: TestFeatureFlags(),
      androidSdkBuilder: () => androidSdk,
    );

    expect(androidWorkflow.appliesToHostPlatform, true);
    expect(androidWorkflow.canLaunchDevices, true);
    expect(androidWorkflow.canListDevices, true);
    expect(androidWorkflow.canListEmulators, true);
  });

  test('licensesAccepted returns LicensesAccepted.unknown if cannot find sdkmanager', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    processManager.excludedExecutables.add('/foo/bar/sdkmanager');
    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted licenseStatus = await licenseValidator.licensesAccepted;

    expect(licenseStatus, LicensesAccepted.unknown);
  });

  test('licensesAccepted returns LicensesAccepted.unknown if cannot run sdkmanager', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    processManager.excludedExecutables.add('/foo/bar/sdkmanager');
    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted licenseStatus = await licenseValidator.licensesAccepted;

    expect(licenseStatus, LicensesAccepted.unknown);
  });

  test('licensesAccepted returns LicensesAccepted.unknown if cannot write to sdkmanager', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    processManager.addCommand(
      FakeCommand(
        command: <String>[sdk.sdkManagerPath!, '--licenses'],
        stdin: IOSink(ClosedStdinController()),
      ),
    );
    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted licenseStatus = await licenseValidator.licensesAccepted;

    expect(licenseStatus, LicensesAccepted.unknown);
    expect(processManager, hasNoRemainingExpectations);
  });

  test('licensesAccepted handles garbage/no output', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    processManager.addCommand(
      const FakeCommand(
        command: <String>['/foo/bar/sdkmanager', '--licenses'],
        stdout: 'asdasassad',
      ),
    );
    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted result = await licenseValidator.licensesAccepted;

    expect(result, LicensesAccepted.unknown);
  });

  test('licensesAccepted works for all licenses accepted', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    const output = '''
[=======================================] 100% Computing updates...
All SDK package licenses accepted.
''';
    processManager.addCommand(
      const FakeCommand(command: <String>['/foo/bar/sdkmanager', '--licenses'], stdout: output),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted result = await licenseValidator.licensesAccepted;

    expect(result, LicensesAccepted.all);
  });

  test('licensesAccepted sets environment for finding java', () async {
    final Java java = FakeJava();
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    processManager.addCommand(
      FakeCommand(
        command: <String>[sdk.sdkManagerPath!, '--licenses'],
        stdout: 'All SDK package licenses accepted.',
        environment: <String, String>{
          'JAVA_HOME': java.javaHome!,
          'PATH': fileSystem.path.join(java.javaHome!, 'bin'),
        },
      ),
    );
    final licenseValidator = AndroidLicenseValidator(
      java: java,
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted licenseStatus = await licenseValidator.licensesAccepted;

    expect(licenseStatus, LicensesAccepted.all);
  });

  test('licensesAccepted works for some licenses accepted', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    const output = '''
[=======================================] 100% Computing updates...
2 of 5 SDK package licenses not accepted.
Review licenses that have not been accepted (y/N)?
''';
    processManager.addCommand(
      const FakeCommand(command: <String>['/foo/bar/sdkmanager', '--licenses'], stdout: output),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted result = await licenseValidator.licensesAccepted;

    expect(result, LicensesAccepted.some);
  });

  test('licensesAccepted works for no licenses accepted', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    const output = '''
[=======================================] 100% Computing updates...
5 of 5 SDK package licenses not accepted.
Review licenses that have not been accepted (y/N)?
''';
    processManager.addCommand(
      const FakeCommand(command: <String>['/foo/bar/sdkmanager', '--licenses'], stdout: output),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted result = await licenseValidator.licensesAccepted;

    expect(result, LicensesAccepted.none);
  });

  test('licensesAccepted falls back to the licenses directory when sdkmanager output is unparseable (new Android CLI, licenses present)', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    sdk.licensesAvailable = true;
    sdk.directory = fileSystem.directory('/sdk')..createSync(recursive: true);
    fileSystem.directory('/sdk/licenses').createSync(recursive: true);
    fileSystem
        .file('/sdk/licenses/android-sdk-license')
        .writeAsStringSync('24333f8a63b6825ea9c5514f83c2829b004d1fee\n');

    // Real output from Android cmdline-tools 23.0's `sdkmanager --licenses`.
    // See https://github.com/flutter/flutter/issues/191487.
    const output = '''
WARNING: The SDK Manager CLI tool (sdkmanager) is deprecated. Android CLI will be used instead.
The 'android' binary can also be found in the cmdline-tools directory, and 'android sdk' is the replacement for 'sdkmanager'.
To learn more about the Android CLI and how to use it, see the documentation (https://d.android.com/tools/agents/android-cli)
Warning: The --licenses option is no longer needed.
''';
    processManager.addCommand(
      const FakeCommand(command: <String>['/foo/bar/sdkmanager', '--licenses'], stdout: output),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted result = await licenseValidator.licensesAccepted;

    expect(result, LicensesAccepted.all);
  });

  test('licensesAccepted falls back to none when sdkmanager output is unparseable and no licenses are present (new Android CLI, licenses missing)', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    sdk.licensesAvailable = false;
    sdk.directory = fileSystem.directory('/sdk')..createSync(recursive: true);

    const output = '''
WARNING: The SDK Manager CLI tool (sdkmanager) is deprecated. Android CLI will be used instead.
The 'android' binary can also be found in the cmdline-tools directory, and 'android sdk' is the replacement for 'sdkmanager'.
To learn more about the Android CLI and how to use it, see the documentation (https://d.android.com/tools/agents/android-cli)
Warning: The --licenses option is no longer needed.
''';
    processManager.addCommand(
      const FakeCommand(command: <String>['/foo/bar/sdkmanager', '--licenses'], stdout: output),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted result = await licenseValidator.licensesAccepted;

    expect(result, LicensesAccepted.none);
  });

  test('licensesAccepted returns unknown when the licenses directory cannot be listed (new Android CLI)', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    sdk.licensesAvailable = true;
    fileSystem.directory('/sdk/licenses').createSync(recursive: true);
    sdk.directory = ThrowingFileSystem(
      fileSystem,
      throwOnList: <String>{'/sdk/licenses'},
    ).directory('/sdk');

    const output = '''
WARNING: The SDK Manager CLI tool (sdkmanager) is deprecated. Android CLI will be used instead.
The 'android' binary can also be found in the cmdline-tools directory, and 'android sdk' is the replacement for 'sdkmanager'.
To learn more about the Android CLI and how to use it, see the documentation (https://d.android.com/tools/agents/android-cli)
Warning: The --licenses option is no longer needed.
''';
    processManager.addCommand(
      const FakeCommand(command: <String>['/foo/bar/sdkmanager', '--licenses'], stdout: output),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );
    final LicensesAccepted result = await licenseValidator.licensesAccepted;

    expect(result, LicensesAccepted.unknown);
  });

  test('runLicenseManager succeeds for version >= 26', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    sdk.sdkManagerVersion = '26.0.0';
    processManager.addCommand(
      FakeCommand(
        command: const <String>['/foo/bar/sdkmanager', '--licenses'],
        stdin: IgnoringStdin(),
      ),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );

    expect(await licenseValidator.runLicenseManager(), isTrue);
  });

  test('runLicenseManager errors when sdkmanager is not found', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    processManager.excludedExecutables.add('/foo/bar/sdkmanager');

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );

    expect(licenseValidator.runLicenseManager(), throwsToolExit());
  });

  test('runLicenseManager handles broken pipe without ArgumentError', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    const exceptionMessage = 'Write failed (OS Error: Broken pipe, errno = 32), port = 0';
    const exception = SocketException(exceptionMessage);
    // By using a `Socket` generic parameter, the stdin.addStream will return a `Future<Socket>`
    // We are testing that our error handling properly handles futures of this type
    final fakeStdin = ThrowingStdin<Socket>(exception);
    final licenseCommand = FakeCommand(
      command: <String>[sdk.sdkManagerPath!, '--licenses'],
      stdin: fakeStdin,
    );
    processManager.addCommand(licenseCommand);
    final logger = BufferLogger.test();

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: logger,
      userMessages: UserMessages(),
    );

    await licenseValidator.runLicenseManager();
    expect(logger.traceText, contains(exceptionMessage));
    expect(processManager, hasNoRemainingExpectations);
  });

  test('runLicenseManager errors when sdkmanager fails to run', () async {
    sdk.sdkManagerPath = '/foo/bar/sdkmanager';
    processManager.excludedExecutables.add('/foo/bar/sdkmanager');

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: BufferLogger.test(),
      userMessages: UserMessages(),
    );

    expect(licenseValidator.runLicenseManager(), throwsToolExit());
  });

  test('runLicenseManager errors when sdkmanager exits non-zero', () async {
    const sdkManagerPath = '/foo/bar/sdkmanager';
    sdk.sdkManagerPath = sdkManagerPath;
    final logger = BufferLogger.test();
    processManager.addCommand(
      FakeCommand(
        command: const <String>[sdkManagerPath, '--licenses'],
        exitCode: 1,
        stderr: 'sdkmanager crash',
        stdin: IgnoringStdin(),
      ),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: logger,
      userMessages: UserMessages(),
    );

    await expectLater(
      licenseValidator.runLicenseManager(),
      throwsToolExit(
        message:
            'Android sdkmanager tool was found, but failed to run ($sdkManagerPath): "exited code 1"',
      ),
    );
    expect(processManager, hasNoRemainingExpectations);
    expect(logger.traceText, isEmpty);
    expect(stdio.writtenToStdout, isEmpty);
    expect(stdio.writtenToStderr, contains('sdkmanager crash'));
  });

  test('includes emulator version', () async {
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = false
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..emulatorPath = 'path/to/emulator';
    processManager.addCommand(
      FakeCommand(
        command: <String>[sdk.emulatorPath!, '-version'],
        stdout: 'INFO    | Android emulator version 35.2.10.0 (build_id 12414864) (CL:N/A)',
      ),
    );
    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform()..environment = <String, String>{'HOME': '/home/me'},
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();

    expect(validationResult.type, ValidationType.partial);
    expect(validationResult.messages.length > 2, isTrue);
    final ValidationMessage sdkMessage = validationResult.messages[1];
    expect(sdkMessage.type, ValidationMessageType.information);
    expect(sdkMessage.message, 'Emulator version 35.2.10.0 (build_id 12414864) (CL:N/A)');
  });

  test('includes emulator version - no emulator path', () async {
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = false
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..emulatorPath = null;
    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform()..environment = <String, String>{'HOME': '/home/me'},
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();

    expect(validationResult.type, ValidationType.partial);
    expect(validationResult.messages.length > 2, isTrue);
    final ValidationMessage sdkMessage = validationResult.messages[1];
    expect(sdkMessage.type, ValidationMessageType.information);
    expect(sdkMessage.message, 'Emulator version unknown');
  });

  test('detects license-only SDK installation with cmdline-tools', () async {
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = false
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..emulatorPath = 'path/to/emulator';
    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform()..environment = <String, String>{'HOME': '/home/me'},
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();

    expect(validationResult.type, ValidationType.partial);

    final ValidationMessage sdkMessage = validationResult.messages.first;
    expect(sdkMessage.type, ValidationMessageType.information);
    expect(sdkMessage.message, 'Android SDK at /foo/bar');

    final ValidationMessage licenseMessage = validationResult.messages.last;
    expect(licenseMessage.type, ValidationMessageType.hint);
    expect(licenseMessage.message, UserMessages().androidSdkLicenseOnly(kAndroidHome));
  });

  test('detects minimum required SDK and buildtools', () async {
    final sdkVersion = FakeAndroidSdkVersion()
      ..sdkLevel = 28
      ..buildToolsVersion = Version(26, 0, 3);

    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = true
      // Test with invalid SDK and build tools
      ..directory = fileSystem.directory('/foo/bar')
      ..sdkManagerPath = '/foo/bar/sdkmanager'
      ..latestVersion = sdkVersion
      ..emulatorPath = 'path/to/emulator';

    final String errorMessage = UserMessages().androidSdkBuildToolsOutdated(
      gradle_utils.compileSdkVersionInt,
      gradle_utils.minBuildToolsVersion.toString(),
      FakePlatform(),
    );

    final androidValidator = AndroidValidator(
      java: null,
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform()..environment = <String, String>{'HOME': '/home/me'},
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    );

    // Invalid sdk and tools.
    ValidationResult validationResult = await androidValidator.validate();
    expect(validationResult.type, ValidationType.missing);
    expect(errorMessage, validationResult.messages.last.message);

    // Test with valid SDK but invalid build tools
    sdkVersion.sdkLevel = gradle_utils.compileSdkVersionInt;
    sdkVersion.buildToolsVersion = Version(28, 0, 2);

    validationResult = await androidValidator.validate();
    expect(validationResult.type, ValidationType.missing);
    expect(validationResult.messages.last.message, errorMessage);

    // Test with valid SDK and valid build tools
    // Will still be partial because AndroidSdk.findJavaBinary is static :(
    sdkVersion.sdkLevel = gradle_utils.compileSdkVersionInt;
    sdkVersion.buildToolsVersion = gradle_utils.minBuildToolsVersion;

    validationResult = await androidValidator.validate();
    expect(validationResult.type, ValidationType.partial); // No Java binary
    expect(
      validationResult.messages.any((ValidationMessage message) => message.message == errorMessage),
      isFalse,
    );
  });

  test('detects missing cmdline tools', () async {
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = false
      ..directory = fileSystem.directory('/foo/bar')
      ..emulatorPath = 'path/to/emulator';

    final androidValidator = AndroidValidator(
      java: FakeJava(),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform()..environment = <String, String>{'HOME': '/home/me'},
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    );

    final ValidationResult validationResult = await androidValidator.validate();
    expect(validationResult.type, ValidationType.missing);

    final ValidationMessage sdkMessage = validationResult.messages.first;
    expect(sdkMessage.type, ValidationMessageType.information);
    expect(sdkMessage.message, 'Android SDK at /foo/bar');

    final ValidationMessage cmdlineMessage = validationResult.messages.last;
    expect(cmdlineMessage.type, ValidationMessageType.error);
    expect(
      cmdlineMessage.message,
      'cmdline-tools component is missing.\n'
      'Try installing or updating Android Studio.\n'
      'Alternatively, download the tools from https://developer.android.com/studio#command-line-tools-only and make sure to set the ANDROID_HOME environment variable.\n'
      'See https://developer.android.com/studio/command-line for more details.',
    );
  });

  // Warning test not available when minimum and error are aligned.
  test('detects minimum required java version', () async {
    // Test with older version of JDK
    final Platform platform = FakePlatform()
      ..environment = <String, String>{
        'HOME': '/home/me',
        Java.javaHomeEnvironmentVariable: 'home/java',
        'PATH': '',
      };
    final sdkVersion = FakeAndroidSdkVersion()
      ..sdkLevel = gradle_utils.compileSdkVersionInt
      ..buildToolsVersion = gradle_utils.minBuildToolsVersion;

    // Mock a pass through scenario to reach _checkJavaVersion()
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..sdkManagerPath = '/foo/bar/sdkmanager'
      ..emulatorPath = 'path/to/emulator';
    sdk.latestVersion = sdkVersion;

    const javaVersionText = 'openjdk version "1.7.0_212"';
    final String errorMessage = UserMessages().androidJavaMinimumVersion(javaVersionText);

    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(version: const Version.withText(1, 7, 0, javaVersionText)),
      androidSdk: sdk,
      logger: logger,
      platform: platform,
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();
    expect(validationResult.type, ValidationType.partial);
    expect(validationResult.messages.last.message, errorMessage);
    expect(
      validationResult.messages.any(
        (ValidationMessage message) => message.message.contains('Unable to locate Android SDK'),
      ),
      false,
    );
  });

  test('Mentions `flutter config --android-sdk if user has no AndroidSdk`', () async {
    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(),
      androidSdk: null,
      logger: logger,
      platform: FakePlatform()
        ..environment = <String, String>{
          'HOME': '/home/me',
          Java.javaHomeEnvironmentVariable: 'home/java',
        },
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();

    expect(
      validationResult.messages.any(
        (ValidationMessage message) => message.message.contains('flutter config --android-sdk'),
      ),
      true,
    );
  });

  test('Asks user to upgrade Android Studio when it is too far behind the Android SDK', () async {
    const sdkManagerPath = '/foo/bar/sdkmanager';
    sdk.sdkManagerPath = sdkManagerPath;
    final logger = BufferLogger.test();
    processManager.addCommand(
      FakeCommand(
        command: const <String>[sdkManagerPath, '--licenses'],
        exitCode: 1,
        stderr: '''
Error: LinkageError occurred while loading main class com.android.sdklib.tool.sdkmanager.SdkManagerCli
        java.lang.UnsupportedClassVersionError: com/android/sdklib/tool/sdkmanager/SdkManagerCli has been compiled by a more recent version of the Java Runtime (class file version 61.0), this version of the Java Runtime only recognizes class file versions up to 55.0
Android sdkmanager tool was found, but failed to run
''',
        stdin: IgnoringStdin(),
      ),
    );

    final licenseValidator = AndroidLicenseValidator(
      java: FakeJava(),
      androidSdk: sdk,
      processManager: processManager,
      platform: FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
      stdio: stdio,
      logger: logger,
      userMessages: UserMessages(),
    );

    await expectLater(
      licenseValidator.runLicenseManager(),
      throwsToolExit(
        message: RegExp(
          '.*consider updating your installation of Android studio. Alternatively, you.*',
        ),
      ),
    );
    expect(processManager, hasNoRemainingExpectations);
    expect(stdio.stderr.getAndClear(), contains('UnsupportedClassVersionError'));
  });

  test('Mentions that JDK is provided by latest Android Studio Installation', () async {
    // Mock a pass through scenario to reach _checkJavaVersion()
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..sdkManagerPath = '/foo/bar/sdkmanager'
      ..emulatorPath = 'path/to/emulator';

    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform(),
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();

    expect(
      validationResult.messages.any(
        (ValidationMessage message) => message.message.contains(
          'This is the JDK bundled with the latest Android Studio installation on this machine.',
        ),
      ),
      true,
    );
    expect(
      validationResult.messages.any(
        (ValidationMessage message) => message.message.contains(
          'To manually set the JDK path, use: `flutter config --jdk-dir="path/to/jdk"`.',
        ),
      ),
      true,
    );
  });

  test("Mentions that JDK is provided by user's JAVA_HOME environment variable", () async {
    // Mock a pass through scenario to reach _checkJavaVersion()
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..sdkManagerPath = '/foo/bar/sdkmanager'
      ..emulatorPath = 'path/to/emulator';

    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(javaSource: JavaSource.javaHome),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform(),
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();

    expect(
      validationResult.messages.any(
        (ValidationMessage message) => message.message.contains(
          'This JDK is specified by the JAVA_HOME environment variable.',
        ),
      ),
      true,
    );
    expect(
      validationResult.messages.any(
        (ValidationMessage message) => message.message.contains(
          'To manually set the JDK path, use: `flutter config --jdk-dir="path/to/jdk"`',
        ),
      ),
      true,
    );
  });

  test('Mentions that path to Java binary is obtained from PATH', () async {
    // Mock a pass through scenario to reach _checkJavaVersion()
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..sdkManagerPath = '/foo/bar/sdkmanager'
      ..emulatorPath = 'path/to/emulator';

    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(javaSource: JavaSource.path),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform(),
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();

    expect(
      validationResult.messages.any(
        (ValidationMessage message) =>
            message.message.contains('This JDK was found in the system PATH.'),
      ),
      true,
    );
    expect(
      validationResult.messages.any(
        (ValidationMessage message) => message.message.contains(
          'To manually set the JDK path, use: `flutter config --jdk-dir="path/to/jdk"`.',
        ),
      ),
      true,
    );
  });

  test('Mentions that JDK is provided by Flutter config', () async {
    // Mock a pass through scenario to reach _checkJavaVersion()
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..sdkManagerPath = '/foo/bar/sdkmanager'
      ..emulatorPath = 'path/to/emulator';

    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(javaSource: JavaSource.flutterConfig),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform(),
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: FakeOperatingSystemUtils(),
    ).validate();

    expect(
      validationResult.messages.any(
        (ValidationMessage message) =>
            message.message.contains('This JDK is specified in your Flutter configuration.'),
      ),
      true,
    );
    expect(
      validationResult.messages.any(
        (ValidationMessage message) => message.message.contains(
          'To change the current JDK, run: `flutter config --jdk-dir="path/to/jdk"`.',
        ),
      ),
      true,
    );
  });

  test('AndroidValidator warns when multiple adb binaries are found', () async {
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..emulatorPath = 'path/to/emulator'
      ..latestVersion = (FakeAndroidSdkVersion()
        ..sdkLevel = gradle_utils.compileSdkVersionInt
        ..buildToolsVersion = gradle_utils.minBuildToolsVersion)
      ..adbPath = '/foo/bar/platform-tools/adb';

    final File adb1 = fileSystem.file('/foo/bar/platform-tools/adb')..createSync(recursive: true);
    final File adb2 = fileSystem.file('/usr/bin/adb')..createSync(recursive: true);

    final osUtils = ConflictFakeOperatingSystemUtils(<File>[adb1, adb2]);

    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform(),
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: osUtils,
    ).validate();

    expect(
      validationResult.messages.any(
        (ValidationMessage message) =>
            message.type == ValidationMessageType.hint &&
            message.message.contains('Multiple adb binaries found') &&
            message.message.contains('/foo/bar/platform-tools/adb') &&
            message.message.contains('/usr/bin/adb'),
      ),
      true,
    );
  });

  test('AndroidValidator does not warn when only one adb binary is found', () async {
    sdk
      ..licensesAvailable = true
      ..platformToolsAvailable = true
      ..cmdlineToolsAvailable = true
      ..directory = fileSystem.directory('/foo/bar')
      ..emulatorPath = 'path/to/emulator'
      ..latestVersion = (FakeAndroidSdkVersion()
        ..sdkLevel = gradle_utils.compileSdkVersionInt
        ..buildToolsVersion = gradle_utils.minBuildToolsVersion)
      ..adbPath = '/foo/bar/platform-tools/adb';

    final File adb1 = fileSystem.file('/foo/bar/platform-tools/adb')..createSync(recursive: true);

    final osUtils = ConflictFakeOperatingSystemUtils(<File>[adb1]);

    final ValidationResult validationResult = await AndroidValidator(
      java: FakeJava(),
      androidSdk: sdk,
      logger: logger,
      platform: FakePlatform(),
      userMessages: UserMessages(),
      processManager: processManager,
      osUtils: osUtils,
    ).validate();

    expect(
      validationResult.messages.any(
        (ValidationMessage message) =>
            message.type == ValidationMessageType.hint &&
            message.message.contains('Multiple adb binaries found'),
      ),
      false,
    );
  });

  group('AndroidLicenseValidator with Android CLI', () {
    AndroidLicenseValidator makeValidator({
      FakePlatform? platform,
      BufferLogger? customLogger,
      ProcessManager? pm,
      Java? java,
    }) {
      return AndroidLicenseValidator(
        java: java,
        androidSdk: sdk,
        processManager: pm ?? processManager,
        platform: platform ?? FakePlatform(environment: <String, String>{'HOME': '/home/me'}),
        stdio: stdio,
        logger: customLogger ?? logger,
        userMessages: UserMessages(),
      );
    }

    test('licensesAccepted checks disk without spawning processes', () async {
      sdk
        ..directory = fileSystem.directory('/sdk')
        ..androidCliPath = '/sdk/cmdline-tools/latest/bin/android';
      fileSystem.directory('/sdk/licenses').createSync(recursive: true);

      // Missing base license (even with preview license present).
      fileSystem.file('/sdk/licenses/android-sdk-preview-license').writeAsStringSync('preview');
      expect(await makeValidator().licensesAccepted, LicensesAccepted.none);

      // Present base license.
      fileSystem.file('/sdk/licenses/android-sdk-license').writeAsStringSync('hash\n');
      expect(await makeValidator().licensesAccepted, LicensesAccepted.all);

      // Unreadable base license.
      final wrappedFs = ThrowingFileSystem(
        fileSystem,
        throwOnOpen: <String>{'/sdk/licenses/android-sdk-license'},
      );
      sdk.directory = wrappedFs.directory('/sdk');
      expect(await makeValidator().licensesAccepted, LicensesAccepted.unknown);

      // Invalid layout (licenses is a file).
      fileSystem.file('/bad-sdk/licenses').createSync(recursive: true);
      sdk.directory = fileSystem.directory('/bad-sdk');
      expect(await makeValidator().licensesAccepted, LicensesAccepted.unknown);
    });

    test('validateImpl preserves statusInfo and provides path-free piiStrippedMessage', () async {
      sdk
        ..directory = fileSystem.directory('/Users/secret/sdk')
        ..androidCliPath = '/Users/secret/sdk/cmdline-tools/latest/bin/android'
        ..latestVersion = (FakeAndroidSdkVersion()..buildToolsVersionName = '35.0.0');
      fileSystem.directory('/Users/secret/sdk/licenses').createSync(recursive: true);

      Future<ValidationResult> runValidate() {
        final java = FakeJava();
        processManager.addCommand(
          FakeCommand(command: <String>[java.binaryPath, '-version'], stderr: 'openjdk 17'),
        );
        return makeValidator(java: java).validateImpl();
      }

      // Missing.
      final ValidationResult missing = await runValidate();
      expect(missing.type, ValidationType.partial);
      expect(missing.statusInfo, contains('35.0.0'));
      expect(missing.messages.single.message, isNot(contains('/Users/secret')));
      expect(missing.messages.single.message, contains('flutter doctor --android-licenses'));

      // Present.
      fileSystem.file('/Users/secret/sdk/licenses/android-sdk-license').writeAsStringSync('hash');
      final ValidationResult present = await runValidate();
      expect(present.type, ValidationType.success);
      expect(present.statusInfo, contains('35.0.0'));
      expect(present.messages.single.message, contains('base license file found'));

      // Unreadable.
      sdk.directory = ThrowingFileSystem(
        fileSystem,
        throwOnOpen: <String>{'/Users/secret/sdk/licenses/android-sdk-license'},
        errorMessage: 'SECRET_ERR',
      ).directory('/Users/secret/sdk');
      final ValidationResult unreadable = await runValidate();
      expect(unreadable.type, ValidationType.partial);
      expect(unreadable.statusInfo, contains('35.0.0'));
      expect(unreadable.messages.single.message, contains('SECRET_ERR'));
      expect(unreadable.messages.single.piiStrippedMessage, isNot(contains('secret')));
      expect(unreadable.messages.single.piiStrippedMessage, isNot(contains('SECRET_ERR')));

      // Invalid layout.
      fileSystem.file('/Users/secret/bad/licenses').createSync(recursive: true);
      sdk.directory = fileSystem.directory('/Users/secret/bad');
      final ValidationResult invalid = await runValidate();
      expect(invalid.type, ValidationType.partial);
      expect(invalid.messages.single.piiStrippedMessage, isNot(contains('secret')));
    });

    test(
      'runLicenseManager present succeeds with java null and prints unwrapped command',
      () async {
        final narrowLogger = BufferLogger.test(
          outputPreferences: OutputPreferences(wrapText: true, wrapColumn: 40),
        );
        const longSdk = '/Users/example/very long directory name/android sdk';
        const longCli = '$longSdk/cmdline-tools/latest/bin/android';
        fileSystem.file('$longSdk/licenses/android-sdk-license')
          ..createSync(recursive: true)
          ..writeAsStringSync('hash');
        sdk
          ..directory = fileSystem.directory(longSdk)
          ..androidCliPath = longCli;

        expect(await makeValidator(customLogger: narrowLogger).runLicenseManager(), isTrue);
        expect(
          narrowLogger.statusText.replaceAll('\n', ' '),
          contains('outdated SDK dependencies'),
        );
        expect(
          narrowLogger.statusText,
          contains("'$longCli' '--sdk=$longSdk' sdk install platform-tools"),
        );
      },
    );

    test(
      'runLicenseManager present omits example with no dangling colon when sdkRoot is unresolvable',
      () async {
        final buf = BufferLogger.test();
        fileSystem.directory('/real/nested/licenses').createSync(recursive: true);
        fileSystem.file('/real/licenses/android-sdk-license')
          ..createSync(recursive: true)
          ..writeAsStringSync('hash');
        final throwingFs = ThrowingFileSystem(
          fileSystem,
          throwOnResolveLinks: <String>{'/real/nested/..'},
        );
        sdk
          ..directory = throwingFs.directory('/real/nested/..')
          ..androidCliPath = '/opt/android';

        expect(await makeValidator(customLogger: buf).runLicenseManager(), isTrue);
        expect(buf.statusText, contains('could not be resolved to render a sample command'));
        expect(buf.statusText, isNot(contains('sdk install platform-tools')));
        expect(buf.statusText, isNot(contains('Android CLI:')));
      },
    );

    test('runLicenseManager missing logs unwrapped PowerShell command on Windows and throws short ToolExit', () async {
      final winFs = MemoryFileSystem.test(style: FileSystemStyle.windows);
      const sdkRoot = r'C:\Very Long Path\Android SDK';
      const cliPath = r'C:\Very Long Path\My Tools\android.exe';
      winFs.directory(sdkRoot).createSync(recursive: true);
      final narrowLogger = BufferLogger.test(
        outputPreferences: OutputPreferences(wrapText: true, wrapColumn: 40),
      );
      sdk
        ..directory = winFs.directory(sdkRoot)
        ..androidCliPath = cliPath;

      await expectLater(
        makeValidator(
          platform: FakePlatform(operatingSystem: 'windows'),
          customLogger: narrowLogger,
        ).runLicenseManager(),
        throwsA(
          isA<ToolExit>()
              .having((ToolExit e) => e.exitCode, 'exitCode', isNull)
              .having(
                (ToolExit e) => e.message,
                'message',
                'Android SDK base license file is missing or empty.',
              ),
        ),
      );
      expect(narrowLogger.errorText, contains('# PowerShell:'));
      expect(
        narrowLogger.errorText,
        contains("& '$cliPath' '--sdk=$sdkRoot' sdk install platform-tools"),
      );
    });

    test(
      'runLicenseManager throws ToolExit on unreadable, invalidLayout, and unresolvable missing',
      () async {
        final buf = BufferLogger.test();
        fileSystem.file('/sdk/licenses/android-sdk-license')
          ..createSync(recursive: true)
          ..writeAsStringSync('hash');
        sdk
          ..androidCliPath = '/opt/android'
          ..directory = ThrowingFileSystem(
            fileSystem,
            throwOnOpen: <String>{'/sdk/licenses/android-sdk-license'},
          ).directory('/sdk');
        await expectLater(
          makeValidator(customLogger: buf).runLicenseManager(),
          throwsToolExit(message: 'Unable to read Android SDK license file.'),
        );
        expect(buf.errorText, contains('permissions'));
        expect(buf.errorText, isNot(contains('Reinstall')));

        buf.clear();
        fileSystem.file('/bad/licenses').createSync(recursive: true);
        sdk.directory = fileSystem.directory('/bad');
        await expectLater(
          makeValidator(customLogger: buf).runLicenseManager(),
          throwsToolExit(message: 'Android SDK licenses path has an invalid file layout.'),
        );

        fileSystem.directory('/alias').createSync();
        fileSystem.link('/alias/broken').createSync('/nope');
        sdk.directory = fileSystem.directory('/alias/broken/..');
        await expectLater(
          makeValidator(customLogger: buf).runLicenseManager(),
          throwsToolExit(message: 'Unable to resolve the Android SDK directory path.'),
        );
      },
    );

    test('handles UnusableAndroidCliTool and excludedExecutables on androidCliPath', () async {
      final buf = BufferLogger.test();
      sdk
        ..directory = fileSystem.directory('/sdk')
        ..latestVersion = (FakeAndroidSdkVersion()..buildToolsVersionName = '35.0.0')
        ..unusableAndroidCliTool = const UnusableAndroidCliTool(
          '/Users/secret/sdk/cmdline-tools/23/bin/android',
          AndroidCliUnusableReason.notExecutable,
        );
      expect(await makeValidator().licensesAccepted, LicensesAccepted.unknown);
      final java = FakeJava();
      processManager.addCommand(
        FakeCommand(command: <String>[java.binaryPath, '-version'], stderr: 'openjdk 17'),
      );
      final ValidationResult v1 = await makeValidator(java: java).validateImpl();
      expect(v1.type, ValidationType.partial);
      expect(v1.messages.single.piiStrippedMessage, isNot(contains('secret')));
      await expectLater(
        makeValidator(customLogger: buf).runLicenseManager(),
        throwsToolExit(message: 'Android CLI is not usable.'),
      );

      sdk.unusableAndroidCliTool = const UnusableAndroidCliTool(
        '/Users/secret/sdk/cmdline-tools/23',
        AndroidCliUnusableReason.incompleteInstallation,
      );
      expect(await makeValidator().licensesAccepted, LicensesAccepted.unknown);
      processManager.addCommand(
        FakeCommand(command: <String>[java.binaryPath, '-version'], stderr: 'openjdk 17'),
      );
      final ValidationResult v2 = await makeValidator(java: java).validateImpl();
      expect(v2.type, ValidationType.partial);
      expect(v2.messages.single.piiStrippedMessage, isNot(contains('secret')));
      expect(v2.messages.single.piiStrippedMessage, contains('incomplete'));
      await expectLater(
        makeValidator(customLogger: buf).runLicenseManager(),
        throwsToolExit(message: 'Android CLI is not usable.'),
      );

      sdk
        ..unusableAndroidCliTool = null
        ..androidCliPath = '/Users/secret/bin/android';
      processManager.excludedExecutables.add('/Users/secret/bin/android');
      expect(await makeValidator().licensesAccepted, LicensesAccepted.unknown);
      await expectLater(
        makeValidator(customLogger: buf).runLicenseManager(),
        throwsToolExit(message: 'Android CLI is not usable.'),
      );
    });

    test('throws updated message when neither Android CLI nor sdkmanager is found', () async {
      expect(await makeValidator().licensesAccepted, LicensesAccepted.unknown);
      await expectLater(
        makeValidator().runLicenseManager(),
        throwsToolExit(message: 'Neither the Android CLI nor Android sdkmanager was found.'),
      );
    });
  });

  group('AndroidLicenseValidator legacy sdkmanager fallback', () {
    test('JDK mismatch with java null emits generic error without crashing', () async {
      sdk.sdkManagerPath = '/foo/bar/sdkmanager';
      processManager.addCommand(
        FakeCommand(
          command: const <String>['/foo/bar/sdkmanager', '--licenses'],
          exitCode: 1,
          stderr:
              'java.lang.UnsupportedClassVersionError: SdkManagerCli '
              'has been compiled by a more recent version of the Java Runtime',
          stdin: IgnoringStdin(),
        ),
      );
      final validator = AndroidLicenseValidator(
        java: null,
        androidSdk: sdk,
        processManager: processManager,
        platform: FakePlatform(),
        stdio: stdio,
        logger: logger,
        userMessages: UserMessages(),
      );
      await expectLater(
        validator.runLicenseManager(),
        throwsToolExit(
          message: 'Android sdkmanager tool was found, but failed to run (/foo/bar/sdkmanager): "exited code 1"',
        ),
      );
    });

    for (final onStderr in const <bool>[false, true]) {
      test(
        'detects split unterminated shim warning on ${onStderr ? 'stderr' : 'stdout'} after exit and forwards prompts immediately',
        () async {
          final stdoutCtrl = StreamController<List<int>>();
          final stderrCtrl = StreamController<List<int>>();
          final exitCodeCompleter = Completer<int>();
          final pm = _SingleProcessManager(
            _ControlledProcess(stdoutCtrl.stream, stderrCtrl.stream, exitCodeCompleter.future),
          );
          final buf = BufferLogger.test();
          sdk
            ..directory = fileSystem.directory('/sdk')
            ..sdkManagerPath = '/sdk/cmdline-tools/latest/bin/sdkmanager';
          final validator = AndroidLicenseValidator(
            java: FakeJava(),
            androidSdk: sdk,
            processManager: pm,
            platform: FakePlatform(),
            stdio: stdio,
            logger: buf,
            userMessages: UserMessages(),
          );

          final Future<bool> runFuture = validator.runLicenseManager();
          await pumpEventQueue();

          // Unterminated prompt is forwarded immediately before newline or exit.
          stdoutCtrl.add(utf8.encode('Accept? (y/N): '));
          await pumpEventQueue();
          expect(stdio.writtenToStdout.join(), contains('Accept? (y/N): '));

          // Exit completes before final split warning chunks arrive (no trailing newline),
          // including a multibyte UTF-8 sequence split across chunk boundaries.
          exitCodeCompleter.complete(0);
          final target = onStderr ? stderrCtrl : stdoutCtrl;
          target.add(<int>[...utf8.encode('Note '), 0xC3]);
          await pumpEventQueue();
          target.add(<int>[0xA9, ...utf8.encode('\nWarning: The --licenses option ')]);
          await pumpEventQueue();
          target.add(utf8.encode('is no longer needed.'));

          final Future<void> expectation = expectLater(
            runFuture,
            throwsToolExit(message: 'Android SDK base license file is missing or empty.'),
          );
          await stdoutCtrl.close();
          await stderrCtrl.close();
          await expectation;

          final String echoed = utf8.decode(
            (onStderr ? stdio.stderr.writes : stdio.stdout.writes)
                .expand((List<int> chunk) => chunk)
                .toList(),
          );
          expect(echoed, contains('Note é'));
          expect(buf.errorText, contains('Android Studio'));
          expect(buf.errorText, isNot(contains('android sdk install')));
        },
      );
    }

    test('does not match shim warning split across stdout and stderr', () async {
      sdk
        ..directory = fileSystem.directory('/sdk')
        ..sdkManagerPath = '/sdk/cmdline-tools/latest/bin/sdkmanager';
      processManager.addCommand(
        FakeCommand(
          command: const <String>['/sdk/cmdline-tools/latest/bin/sdkmanager', '--licenses'],
          stdout: '--licenses option ',
          stderr: 'is no longer needed',
          stdin: IgnoringStdin(),
        ),
      );
      final validator = AndroidLicenseValidator(
        java: FakeJava(),
        androidSdk: sdk,
        processManager: processManager,
        platform: FakePlatform(),
        stdio: stdio,
        logger: logger,
        userMessages: UserMessages(),
      );
      expect(await validator.runLicenseManager(), isTrue);
    });

    test('returns true on exit 0 with shim warning when base license is present', () async {
      fileSystem.file('/sdk/licenses/android-sdk-license')
        ..createSync(recursive: true)
        ..writeAsStringSync('hash');
      sdk
        ..directory = fileSystem.directory('/sdk')
        ..sdkManagerPath = '/sdk/cmdline-tools/latest/bin/sdkmanager';
      processManager.addCommand(
        FakeCommand(
          command: const <String>['/sdk/cmdline-tools/latest/bin/sdkmanager', '--licenses'],
          stdout: 'Warning: The --licenses option is no longer needed.\n',
          stdin: IgnoringStdin(),
        ),
      );
      final validator = AndroidLicenseValidator(
        java: FakeJava(),
        androidSdk: sdk,
        processManager: processManager,
        platform: FakePlatform(),
        stdio: stdio,
        logger: logger,
        userMessages: UserMessages(),
      );
      expect(await validator.runLicenseManager(), isTrue);
    });

    test('shim warning-only fallback rejects preview-only license in both licensesAccepted and runLicenseManager', () async {
      fileSystem.file('/sdk/licenses/android-sdk-preview-license')
        ..createSync(recursive: true)
        ..writeAsStringSync('preview-hash\n');
      sdk
        ..directory = fileSystem.directory('/sdk')
        ..licensesAvailable = true
        ..sdkManagerPath = '/sdk/cmdline-tools/latest/bin/sdkmanager';
      processManager.addCommands(<FakeCommand>[
        const FakeCommand(
          command: <String>['/sdk/cmdline-tools/latest/bin/sdkmanager', '--licenses'],
          stdout: 'Warning: The --licenses option is no longer needed.\n',
        ),
        FakeCommand(
          command: const <String>['/sdk/cmdline-tools/latest/bin/sdkmanager', '--licenses'],
          stdout: 'Warning: The --licenses option is no longer needed.\n',
          stdin: IgnoringStdin(),
        ),
      ]);
      final validator = AndroidLicenseValidator(
        java: FakeJava(),
        androidSdk: sdk,
        processManager: processManager,
        platform: FakePlatform(),
        stdio: stdio,
        logger: logger,
        userMessages: UserMessages(),
      );
      expect(await validator.licensesAccepted, LicensesAccepted.none);
      await expectLater(
        validator.runLicenseManager(),
        throwsToolExit(message: 'Android SDK base license file is missing or empty.'),
      );
    });

    test(
      'throws ToolExit when stdout emits a stream error with exit 0 and missing base license',
      () async {
        sdk
          ..directory = fileSystem.directory('/sdk')
          ..sdkManagerPath = '/sdk/cmdline-tools/latest/bin/sdkmanager';
        final stdoutCtrl = StreamController<List<int>>();
        final stderrCtrl = StreamController<List<int>>();
        final pm = _SingleProcessManager(
          _ControlledProcess(stdoutCtrl.stream, stderrCtrl.stream, Future<int>.value(0)),
        );
        final validator = AndroidLicenseValidator(
          java: FakeJava(),
          androidSdk: sdk,
          processManager: pm,
          platform: FakePlatform(),
          stdio: stdio,
          logger: logger,
          userMessages: UserMessages(),
        );
        final Future<bool> runFuture = validator.runLicenseManager();
        final Future<void> expectation = expectLater(
          runFuture,
          throwsToolExit(message: 'Unable to read all output from Android sdkmanager'),
        );
        await pumpEventQueue();
        stdoutCtrl.addError(const FileSystemException('read failed'));
        await stdoutCtrl.close();
        await stderrCtrl.close();
        await expectation;
      },
    );

    test(
      'throws ToolExit on incomplete stream scan with exit 0 and missing base license',
      () async {
        sdk
          ..directory = fileSystem.directory('/sdk')
          ..sdkManagerPath = '/sdk/cmdline-tools/latest/bin/sdkmanager';
        final stdoutCtrl = StreamController<List<int>>();
        final stderrCtrl = StreamController<List<int>>();
        final pm = _SingleProcessManager(
          _ControlledProcess(stdoutCtrl.stream, stderrCtrl.stream, Future<int>.value(0)),
        );
        final validator = AndroidLicenseValidator(
          java: FakeJava(),
          androidSdk: sdk,
          processManager: pm,
          platform: FakePlatform(),
          stdio: _FailingStdoutStdio(),
          logger: logger,
          userMessages: UserMessages(),
        );
        unawaited(stdoutCtrl.close());
        unawaited(stderrCtrl.close());
        await expectLater(
          validator.runLicenseManager(),
          throwsToolExit(message: 'Unable to read all output from Android sdkmanager'),
        );
      },
    );
  });
}

class ConflictFakeOperatingSystemUtils extends FakeOperatingSystemUtils {
  ConflictFakeOperatingSystemUtils(this.adbPaths);
  final List<File> adbPaths;

  @override
  List<File> whichAll(String execName) => execName == 'adb' ? adbPaths : <File>[];
}

class FakeAndroidSdk extends Fake implements AndroidSdk {
  @override
  String? sdkManagerPath;

  String? androidCliPath;

  UnusableAndroidCliTool? unusableAndroidCliTool;

  @override
  AndroidSdkTool? resolveSdkTool() {
    if (androidCliPath != null) {
      return AndroidCliTool(AndroidCli(androidCliPath!));
    }
    if (sdkManagerPath != null) {
      return LegacySdkManagerTool(sdkManagerPath!);
    }
    return unusableAndroidCliTool;
  }

  @override
  String? sdkManagerVersion;

  @override
  String? adbPath;

  @override
  bool licensesAvailable = false;

  @override
  bool platformToolsAvailable = false;

  @override
  bool cmdlineToolsAvailable = false;

  @override
  Directory directory = MemoryFileSystem.test().directory('/foo/bar');

  @override
  AndroidSdkVersion? latestVersion;

  @override
  String? emulatorPath;

  @override
  List<String> validateSdkWellFormed() => <String>[];
}

class FakeAndroidSdkVersion extends Fake implements AndroidSdkVersion {
  @override
  int sdkLevel = 0;

  @override
  Version buildToolsVersion = Version(0, 0, 0);

  @override
  String buildToolsVersionName = '';

  @override
  String get platformName => '';
}

class ThrowingStdin<T> extends Fake implements IOSink {
  ThrowingStdin(this.exception);

  final Exception exception;

  @override
  Future<dynamic> addStream(Stream<List<int>> stream) {
    return Future<T>.error(exception);
  }

  @override
  Future<void> close() async {}
}

class IgnoringStdin extends Fake implements IOSink {
  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    final completer = Completer<void>();
    stream.listen(
      (_) {},
      onDone: completer.complete,
      onError: (Object _) => completer.complete(),
      cancelOnError: true,
    );
    await completer.future;
  }

  @override
  Future<void> close() async {}

  @override
  Future<void> flush() async {}

  @override
  Future<void> get done async {}
}

final class _SingleProcessManager extends Fake implements ProcessManager {
  _SingleProcessManager(this._process);

  final Process _process;

  @override
  bool canRun(dynamic executable, {String? workingDirectory}) => true;

  @override
  Future<Process> start(
    List<Object> command, {
    String? workingDirectory,
    Map<String, String>? environment,
    bool includeParentEnvironment = true,
    bool runInShell = false,
    ProcessStartMode mode = ProcessStartMode.normal,
  }) async => _process;
}

final class _ControlledProcess extends Fake implements Process {
  _ControlledProcess(this.stdout, this.stderr, this.exitCode);

  @override
  final Stream<List<int>> stdout;

  @override
  final Stream<List<int>> stderr;

  @override
  final Future<int> exitCode;

  @override
  final IOSink stdin = IgnoringStdin();
}

final class _FailingStdoutStdio extends FakeStdio {
  @override
  Future<void> addStdoutStream(Stream<List<int>> stream) async {
    throw const FileSystemException('broken stdout');
  }
}
