// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:args/command_runner.dart';
import 'package:fake_async/fake_async.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_cli.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/android/java.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/doctor.dart';
import 'package:flutter_tools/src/context/android_context.dart';
import 'package:flutter_tools/src/custom_devices/custom_device_workflow.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/doctor_validator.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/web/workflow.dart';
import 'package:flutter_tools/src/windows/windows_workflow.dart';
import 'package:flutter_tools_core/flutter_tools_core.dart' hide Category;
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';
import '../../src/throwing_file_system.dart';

void main() {
  late BufferLogger logger;
  late FakeProcessManager fakeProcessManager;
  late MemoryFileSystem fs;

  setUpAll(() {
    Cache.disableLocking();
  });

  setUp(() {
    logger = BufferLogger.test();
    fakeProcessManager = FakeProcessManager.empty();
    fs = MemoryFileSystem.test();
  });

  group('doctor', () {
    group('device validator', () {
      test('no devices', () async {
        final deviceManager = FakeDeviceManager();
        final deviceValidator = DeviceValidator(deviceManager: deviceManager);
        final ValidationResult result = await deviceValidator.validate();
        expect(result.type, ValidationType.notAvailable);
        expect(result.messages, const <ValidationMessage>[
          ValidationMessage.hint('No devices available'),
        ]);
        expect(result.statusInfo, isNull);
      });

      test('diagnostic message', () async {
        final deviceManager = FakeDeviceManager()..diagnostics = <String>['Device locked'];

        final deviceValidator = DeviceValidator(deviceManager: deviceManager);
        final ValidationResult result = await deviceValidator.validate();
        expect(result.type, ValidationType.notAvailable);
        expect(result.messages, const <ValidationMessage>[ValidationMessage.hint('Device locked')]);
        expect(result.statusInfo, isNull);
      });

      test('diagnostic message and devices', () async {
        final device = FakeDevice();
        final deviceManager = FakeDeviceManager()
          ..devices = <Device>[device]
          ..diagnostics = <String>['Device locked'];

        final deviceValidator = DeviceValidator(deviceManager: deviceManager);
        final ValidationResult result = await deviceValidator.validate();
        expect(result.type, ValidationType.success);
        expect(result.messages, const <ValidationMessage>[
          ValidationMessage('name (mobile) • device-id • android • 1.2.3'),
          ValidationMessage.hint('Device locked'),
        ]);
        expect(result.statusInfo, '1 available');
      });
    });
  });

  group('doctor with overridden validators', () {
    test('validate non-verbose output format for run without issues', () async {
      final doctor = Doctor(
        analytics: const NoOpAnalytics(),
        cache: Cache.test(processManager: fakeProcessManager),
        logger: logger,
        clock: const SystemClock(),
        validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
      );
      expect(await doctor.diagnose(verbose: false), isTrue);
      expect(
        logger.statusText,
        equals(
          'Doctor summary (to see all details, run flutter doctor -v):\n'
          '[✓] Passing Validator (with statusInfo)\n'
          '[✓] Another Passing Validator (with statusInfo)\n'
          '[✓] Providing validators is fun (with statusInfo)\n'
          '\n'
          '• No issues found!\n',
        ),
      );
    });
  });

  group('doctor with fake validators', () {
    test('validate non-verbose output format for run without issues', () async {
      expect(await FakeQuietDoctor(logger).diagnose(verbose: false), isTrue);
      expect(
        logger.statusText,
        equals(
          'Doctor summary (to see all details, run flutter doctor -v):\n'
          '[✓] Passing Validator (with statusInfo)\n'
          '[✓] Another Passing Validator (with statusInfo)\n'
          '[✓] Validators are fun (with statusInfo)\n'
          '[✓] Four score and seven validators ago (with statusInfo)\n'
          '\n'
          '• No issues found!\n',
        ),
      );
    });

    test('validate non-verbose output format for run with crash', () async {
      expect(await FakeCrashingDoctor(logger).diagnose(verbose: false), isFalse);
      expect(
        logger.statusText,
        equals(
          'Doctor summary (to see all details, run flutter doctor -v):\n'
          '[✓] Passing Validator (with statusInfo)\n'
          '[✓] Another Passing Validator (with statusInfo)\n'
          '[☠] Crashing validator (the doctor check crashed)\n'
          '    ✗ Due to an error, the doctor check did not complete. If the error message below is not helpful, '
          'please let us know about this issue at https://github.com/flutter/flutter/issues\n'
          '    ✗ Bad state: fatal error\n'
          '[✓] Validators are fun (with statusInfo)\n'
          '[✓] Four score and seven validators ago (with statusInfo)\n'
          '\n'
          '! Doctor found issues in 1 category.\n',
        ),
      );
    });

    test('validate verbose output format contains trace for run with crash', () async {
      expect(await FakeCrashingDoctor(logger).diagnose(), isFalse);
      expect(logger.statusText, contains('#0      CrashingValidator.validate'));
    });

    test('validate tool exit when exceeding timeout', () async {
      FakeAsync().run<void>((FakeAsync time) {
        final Doctor doctor = FakeAsyncStuckDoctor(logger);
        doctor.diagnose(verbose: false);
        time.elapse(const Duration(minutes: 5));
        time.flushMicrotasks();
      });

      expect(
        logger.statusText,
        contains('Stuck validator that never completes exceeded maximum allowed duration of '),
      );
      expect(logger.statusText, contains('https://github.com/flutter/flutter/issues'));
    });

    test('validate non-verbose output format for run with an async crash', () async {
      final completer = Completer<void>();
      await FakeAsync().run((FakeAsync time) {
        unawaited(
          FakeAsyncCrashingDoctor(time, logger).diagnose(verbose: false).then((bool r) {
            expect(r, isFalse);
            completer.complete();
          }),
        );
        time.elapse(const Duration(seconds: 1));
        time.flushMicrotasks();
        return completer.future;
      });
      expect(
        logger.statusText,
        equals(
          'Doctor summary (to see all details, run flutter doctor -v):\n'
          '[✓] Passing Validator (with statusInfo)\n'
          '[✓] Another Passing Validator (with statusInfo)\n'
          '[☠] Async crashing validator (the doctor check crashed)\n'
          '    ✗ Due to an error, the doctor check did not complete. If the error message below is not helpful, '
          'please let us know about this issue at https://github.com/flutter/flutter/issues\n'
          '    ✗ Bad state: fatal error\n'
          '[✓] Validators are fun (with statusInfo)\n'
          '[✓] Four score and seven validators ago (with statusInfo)\n'
          '\n'
          '! Doctor found issues in 1 category.\n',
        ),
      );
    });

    test('validate non-verbose output format when only one category fails', () async {
      expect(await FakeSinglePassingDoctor(logger).diagnose(verbose: false), isTrue);
      expect(
        logger.statusText,
        equals(
          'Doctor summary (to see all details, run flutter doctor -v):\n'
          '[!] Partial Validator with only a Hint\n'
          '    ! There is a hint here\n'
          '\n'
          '! Doctor found issues in 1 category.\n',
        ),
      );
    });

    test('validate non-verbose output format for a passing run', () async {
      expect(await FakePassingDoctor(logger).diagnose(verbose: false), isTrue);
      expect(
        logger.statusText,
        equals(
          'Doctor summary (to see all details, run flutter doctor -v):\n'
          '[✓] Passing Validator (with statusInfo)\n'
          '[!] Partial Validator with only a Hint\n'
          '    ! There is a hint here\n'
          '[!] Partial Validator with Errors\n'
          '    ✗ An error message indicating partial installation\n'
          '    ! Maybe a hint will help the user\n'
          '[✓] Another Passing Validator (with statusInfo)\n'
          '\n'
          '! Doctor found issues in 2 categories.\n',
        ),
      );
    });

    test('validate non-verbose output format', () async {
      expect(await FakeDoctor(logger).diagnose(verbose: false), isFalse);
      expect(
        logger.statusText,
        equals(
          'Doctor summary (to see all details, run flutter doctor -v):\n'
          '[✓] Passing Validator (with statusInfo)\n'
          '[✗] Missing Validator\n'
          '    ✗ A useful error message\n'
          '    ! A hint message\n'
          '[!] Not Available Validator\n'
          '    ✗ A useful error message\n'
          '    ! A hint message\n'
          '[!] Partial Validator with only a Hint\n'
          '    ! There is a hint here\n'
          '[!] Partial Validator with Errors\n'
          '    ✗ An error message indicating partial installation\n'
          '    ! Maybe a hint will help the user\n'
          '\n'
          '! Doctor found issues in 4 categories.\n',
        ),
      );
    });

    test('validate verbose output format', () async {
      expect(await FakeDoctor(logger).diagnose(), isFalse);
      expect(
        logger.statusText,
        equals(
          '[✓] Passing Validator (with statusInfo) [0ms]\n'
          '    • A helpful message\n'
          '    • A second, somewhat longer helpful message\n'
          '\n'
          '[✗] Missing Validator [0ms]\n'
          '    ✗ A useful error message\n'
          '    • A message that is not an error\n'
          '    ! A hint message\n'
          '\n'
          '[!] Not Available Validator [0ms]\n'
          '    ✗ A useful error message\n'
          '    • A message that is not an error\n'
          '    ! A hint message\n'
          '\n'
          '[!] Partial Validator with only a Hint [0ms]\n'
          '    ! There is a hint here\n'
          '    • But there is no error\n'
          '\n'
          '[!] Partial Validator with Errors [0ms]\n'
          '    ✗ An error message indicating partial installation\n'
          '    ! Maybe a hint will help the user\n'
          '    • An extra message with some verbose details\n'
          '\n'
          '! Doctor found issues in 4 categories.\n',
        ),
      );
    });

    test('validate PII can be hidden', () async {
      expect(await FakePiiDoctor(logger).diagnose(showPii: false), isTrue);
      expect(
        logger.statusText,
        equals(
          '[✓] PII Validator [0ms]\n'
          '    • Does not contain PII\n'
          '\n'
          '• No issues found!\n',
        ),
      );
      logger.clear();
      // PII shown.
      expect(await FakePiiDoctor(logger).diagnose(), isTrue);
      expect(
        logger.statusText,
        equals(
          '[✓] PII Validator [0ms]\n'
          '    • Contains PII path/to/username\n'
          '\n'
          '• No issues found!\n',
        ),
      );
    });

    test(
      'redacts paths and exception text from AndroidLicenseValidator Android CLI messages',
      () async {
        fs.file('/Users/secret_user/sdk/licenses/android-sdk-license')
          ..createSync(recursive: true)
          ..writeAsStringSync('hash');
        final throwingFs = ThrowingFileSystem(
          fs,
          throwOnOpen: <String>{'/Users/secret_user/sdk/licenses/android-sdk-license'},
          errorMessage: 'SECRET_OS_REASON',
        );
        final pm = FakeProcessManager.any();

        Future<String> runRedacted(_LicenseFakeAndroidSdk sdk) async {
          logger.clear();
          final validator = AndroidLicenseValidator(
            java: FakeJava(),
            androidSdk: sdk,
            processManager: pm,
            platform: FakePlatform(),
            stdio: FakeStdio(),
            logger: logger,
            userMessages: UserMessages(),
          );
          await _SingleValidatorDoctor(logger, validator).diagnose(showPii: false);
          return logger.statusText;
        }

        // Unreadable.
        final String unreadableOut = await runRedacted(
          _LicenseFakeAndroidSdk(
            directory: throwingFs.directory('/Users/secret_user/sdk'),
            tool: const AndroidCliTool(AndroidCli('/Users/secret_user/bin/android')),
          ),
        );
        expect(unreadableOut, isNot(contains('secret_user')));
        expect(unreadableOut, isNot(contains('SECRET_OS_REASON')));
        expect(unreadableOut, contains('Unable to read Android SDK license file.'));

        // Invalid layout.
        fs.file('/Users/secret_user/bad/licenses').createSync(recursive: true);
        final String invalidOut = await runRedacted(
          _LicenseFakeAndroidSdk(
            directory: fs.directory('/Users/secret_user/bad'),
            tool: const AndroidCliTool(AndroidCli('/Users/secret_user/bin/android')),
          ),
        );
        expect(invalidOut, isNot(contains('secret_user')));
        expect(invalidOut, contains('unexpected file type'));

        // UnusableAndroidCliTool.
        final String unusableOut = await runRedacted(
          _LicenseFakeAndroidSdk(
            directory: fs.directory('/Users/secret_user/sdk'),
            tool: const UnusableAndroidCliTool(
              '/Users/secret_user/sdk/cmdline-tools/23/bin/android',
              AndroidCliUnusableReason.notExecutable,
            ),
          ),
        );
        expect(unusableOut, isNot(contains('secret_user')));
        expect(unusableOut, contains('not executable'));
        expect(unusableOut, isNot(contains('cmdline-tools, but')));

        final String incompleteOut = await runRedacted(
          _LicenseFakeAndroidSdk(
            directory: fs.directory('/Users/secret_user/sdk'),
            tool: const UnusableAndroidCliTool(
              '/Users/secret_user/sdk/cmdline-tools/23',
              AndroidCliUnusableReason.incompleteInstallation,
            ),
          ),
        );
        expect(incompleteOut, isNot(contains('secret_user')));
        expect(incompleteOut, contains('incomplete'));
      },
    );
  });

  group('doctor diagnosis wrapper', () {
    late FakeAnalytics analytics;
    late BufferLogger logger;

    setUp(() {
      analytics = getInitializedFakeAnalyticsInstance(
        fs: fs,
        fakeFlutterVersion: FakeFlutterVersion(),
      );
      logger = BufferLogger.test(verbose: true);
    });

    test('PII separated, events only sent once', () async {
      final fakeDate = DateTime(1995, 3, 3);
      final systemClock = SystemClock.fixed(fakeDate);

      final Doctor fakeDoctor = FakePiiDoctor(logger, analytics: analytics, clock: systemClock);
      final doctorText = DoctorText(logger, doctor: fakeDoctor);
      const expectedPiiText =
          '[✓] PII Validator [0ms]\n'
          '    • Contains PII path/to/username\n'
          '\n'
          '• No issues found!\n';
      const expectedPiiStrippedText =
          '[✓] PII Validator [0ms]\n'
          '    • Does not contain PII\n'
          '\n'
          '• No issues found!\n';

      // Run each multiple times to make sure the logger buffer is being cleared,
      // and that events are only sent once.
      expect(await doctorText.text, expectedPiiText);
      expect(await doctorText.text, expectedPiiText);

      expect(await doctorText.piiStrippedText, expectedPiiStrippedText);
      expect(await doctorText.piiStrippedText, expectedPiiStrippedText);

      // Only one event sent.
      expect(analytics.sentEvents, <Event>[
        Event.doctorValidatorResult(
          validatorName: 'PII Validator',
          result: 'installed',
          partOfGroupedValidator: false,
          doctorInvocationId: systemClock.now().millisecondsSinceEpoch,
        ),
      ]);
    });

    test('without PII has same text and PII-stripped text', () async {
      final Doctor fakeDoctor = FakePassingDoctor(logger);
      final doctorText = DoctorText(logger, doctor: fakeDoctor);
      final String piiText = await doctorText.text;
      expect(piiText, isNotEmpty);
      expect(piiText, await doctorText.piiStrippedText);
    });
  });

  test('validate non-verbose output wrapping', () async {
    final wrapLogger = BufferLogger.test(
      outputPreferences: OutputPreferences(wrapText: true, wrapColumn: 30),
    );
    expect(await FakeDoctor(wrapLogger).diagnose(verbose: false), isFalse);
    expect(
      wrapLogger.statusText,
      equals(
        'Doctor summary (to see all\n'
        'details, run flutter doctor\n'
        '-v):\n'
        '[✓] Passing Validator (with\n'
        '    statusInfo)\n'
        '[✗] Missing Validator\n'
        '    ✗ A useful error message\n'
        '    ! A hint message\n'
        '[!] Not Available Validator\n'
        '    ✗ A useful error message\n'
        '    ! A hint message\n'
        '[!] Partial Validator with\n'
        '    only a Hint\n'
        '    ! There is a hint here\n'
        '[!] Partial Validator with\n'
        '    Errors\n'
        '    ✗ An error message\n'
        '      indicating partial\n'
        '      installation\n'
        '    ! Maybe a hint will help\n'
        '      the user\n'
        '\n'
        '! Doctor found issues in 4\n'
        '  categories.\n',
      ),
    );
  });

  test('validate verbose output wrapping', () async {
    final wrapLogger = BufferLogger.test(
      outputPreferences: OutputPreferences(wrapText: true, wrapColumn: 30),
    );
    expect(await FakeDoctor(wrapLogger).diagnose(), isFalse);
    expect(
      wrapLogger.statusText,
      equals(
        '[✓] Passing Validator (with\n'
        '    statusInfo) [0ms]\n'
        '    • A helpful message\n'
        '    • A second, somewhat\n'
        '      longer helpful message\n'
        '\n'
        '[✗] Missing Validator [0ms]\n'
        '    ✗ A useful error message\n'
        '    • A message that is not an\n'
        '      error\n'
        '    ! A hint message\n'
        '\n'
        '[!] Not Available Validator\n'
        '    [0ms]\n'
        '    ✗ A useful error message\n'
        '    • A message that is not an\n'
        '      error\n'
        '    ! A hint message\n'
        '\n'
        '[!] Partial Validator with\n'
        '    only a Hint [0ms]\n'
        '    ! There is a hint here\n'
        '    • But there is no error\n'
        '\n'
        '[!] Partial Validator with\n'
        '    Errors [0ms]\n'
        '    ✗ An error message\n'
        '      indicating partial\n'
        '      installation\n'
        '    ! Maybe a hint will help\n'
        '      the user\n'
        '    • An extra message with\n'
        '      some verbose details\n'
        '\n'
        '! Doctor found issues in 4\n'
        '  categories.\n',
      ),
    );
  });

  group('doctor with grouped validators', () {
    test('validate diagnose combines validator output', () async {
      expect(await FakeGroupedDoctor(logger).diagnose(), isTrue);
      expect(
        logger.statusText,
        equals(
          '[✓] Category 1 [0ms]\n'
          '    • A helpful message\n'
          '    • A helpful message\n'
          '\n'
          '[!] Category 2 [0ms]\n'
          '    • A helpful message\n'
          '    ✗ A useful error message\n'
          '\n'
          '! Doctor found issues in 1 category.\n',
        ),
      );
    });

    test('validate merging assigns statusInfo and title', () async {
      // There are two subvalidators. Only the second contains statusInfo.
      expect(await FakeGroupedDoctorWithStatus(logger).diagnose(), isTrue);
      expect(
        logger.statusText,
        equals(
          '[✓] First validator title (A status message) [0ms]\n'
          '    • A helpful message\n'
          '    • A different message\n'
          '\n'
          '• No issues found!\n',
        ),
      );
    });
  });

  group('grouped validator merging results', () {
    final installed = PassingGroupedValidator('Category');
    final partial = PartialGroupedValidator('Category');
    final missing = MissingGroupedValidator('Category');

    test('validate installed + installed = installed', () async {
      expect(await FakeSmallGroupDoctor(logger, installed, installed).diagnose(), isTrue);
      expect(logger.statusText, startsWith('[✓]'));
    });

    test('validate installed + partial = partial', () async {
      expect(await FakeSmallGroupDoctor(logger, installed, partial).diagnose(), isTrue);
      expect(logger.statusText, startsWith('[!]'));
    });

    test('validate installed + missing = partial', () async {
      expect(await FakeSmallGroupDoctor(logger, installed, missing).diagnose(), isTrue);
      expect(logger.statusText, startsWith('[!]'));
    });

    test('validate partial + installed = partial', () async {
      expect(await FakeSmallGroupDoctor(logger, partial, installed).diagnose(), isTrue);
      expect(logger.statusText, startsWith('[!]'));
    });

    test('validate partial + partial = partial', () async {
      expect(await FakeSmallGroupDoctor(logger, partial, partial).diagnose(), isTrue);
      expect(logger.statusText, startsWith('[!]'));
    });

    test('validate partial + missing = partial', () async {
      expect(await FakeSmallGroupDoctor(logger, partial, missing).diagnose(), isTrue);
      expect(logger.statusText, startsWith('[!]'));
    });

    test('validate missing + installed = partial', () async {
      expect(await FakeSmallGroupDoctor(logger, missing, installed).diagnose(), isTrue);
      expect(logger.statusText, startsWith('[!]'));
    });

    test('validate missing + partial = partial', () async {
      expect(await FakeSmallGroupDoctor(logger, missing, partial).diagnose(), isTrue);
      expect(logger.statusText, startsWith('[!]'));
    });

    test('validate missing + missing = missing', () async {
      expect(await FakeSmallGroupDoctor(logger, missing, missing).diagnose(), isFalse);
      expect(logger.statusText, startsWith('[✗]'));
    });
  });

  test('WebWorkflow is a part of validator workflows if enabled', () async {
    final featureFlags = TestFeatureFlags(isWebEnabled: true);
    final platform = FakePlatform();
    final List<Workflow> workflows = DoctorValidatorsProvider.create(
      androidContext: FakeAndroidContext(),
      androidWorkflow: AndroidWorkflow(androidSdkBuilder: () => null, featureFlags: featureFlags),
      appleContext: FakeAppleContext(),
      featureFlags: featureFlags,
      toolContext: FakeToolContext(
        cache: Cache.test(processManager: fakeProcessManager),
        fs: fs,
        platform: platform,
        processManager: fakeProcessManager,
      ),
      webContext: FakeWebContext(
        webWorkflow: WebWorkflow(featureFlags: featureFlags, platform: platform),
      ),
      windowsWorkflow: WindowsWorkflow(featureFlags: featureFlags, platform: platform),
    ).workflows;
    expect(workflows, contains(isA<WebWorkflow>()));
  });

  test('CustomDevicesWorkflow is a part of validator workflows if enabled', () async {
    final featureFlags = TestFeatureFlags(areCustomDevicesEnabled: true);
    final platform = FakePlatform();
    final List<Workflow> workflows = DoctorValidatorsProvider.create(
      androidContext: FakeAndroidContext(),
      androidWorkflow: AndroidWorkflow(androidSdkBuilder: () => null, featureFlags: featureFlags),
      appleContext: FakeAppleContext(),
      featureFlags: featureFlags,
      toolContext: FakeToolContext(
        cache: Cache.test(processManager: fakeProcessManager),
        fs: fs,
        platform: platform,
        processManager: fakeProcessManager,
      ),
      webContext: FakeWebContext(),
      windowsWorkflow: WindowsWorkflow(featureFlags: featureFlags, platform: platform),
    ).workflows;
    expect(workflows, contains(isA<CustomDeviceWorkflow>()));
  });

  group('FlutterValidator', () {
    late FakeFlutterVersion initialVersion;
    late FakeFlutterVersion secondVersion;
    late TestFeatureFlags featureFlags;

    setUp(() {
      secondVersion = FakeFlutterVersion(frameworkRevisionShort: '222');
      initialVersion = FakeFlutterVersion(
        frameworkRevisionShort: '111',
        nextFlutterVersion: secondVersion,
      );
      featureFlags = TestFeatureFlags();
    });

    test('FlutterValidator fetches tags and gets fresh version', () async {
      final Directory devtoolsDir = fs.directory(
        '/path/to/flutter/bin/cache/dart-sdk/bin/resources/devtools',
      )..createSync(recursive: true);
      fs.directory('/path/to/flutter/bin/cache/artifacts').createSync(recursive: true);
      devtoolsDir.childFile('version.json').writeAsStringSync('{"version": "123"}');
      final platform = FakePlatform();
      final List<DoctorValidator> validators = DoctorValidatorsProvider.create(
        androidContext: FakeAndroidContext(),
        androidWorkflow: AndroidWorkflow(androidSdkBuilder: () => null, featureFlags: featureFlags),
        appleContext: FakeAppleContext(),
        featureFlags: featureFlags,
        toolContext: FakeToolContext(
          cache: Cache.test(
            rootOverride: fs.directory('/path/to/flutter'),
            fileSystem: fs,
            processManager: fakeProcessManager,
          ),
          flutterVersion: initialVersion,
          fs: fs,
          platform: platform,
          processManager: fakeProcessManager,
        ),
        webContext: FakeWebContext(),
        windowsWorkflow: WindowsWorkflow(featureFlags: featureFlags, platform: platform),
      ).validators;
      final FlutterValidator flutterValidator = validators.whereType<FlutterValidator>().first;
      final ValidationResult result = await flutterValidator.validate();
      expect(
        result.messages.map((ValidationMessage msg) => msg.message),
        contains(contains('Framework revision 222')),
      );
    });
  });

  group('Doctor events with unified_analytics', () {
    late FakeAnalytics fakeAnalytics;
    final fakeFlutterVersion = FakeFlutterVersion();
    final fakeDate = DateTime(1995, 3, 3);
    final fakeSystemClock = SystemClock.fixed(fakeDate);

    setUp(() {
      fakeAnalytics = getInitializedFakeAnalyticsInstance(
        fakeFlutterVersion: fakeFlutterVersion,
        fs: fs,
      );
    });

    test('ensure fake is being used and initialized', () {
      expect(fakeAnalytics.sentEvents.length, 0);
      expect(fakeAnalytics.okToSend, true);
    });

    test('contains installed', () async {
      final doctor = Doctor(
        cache: Cache.test(processManager: fakeProcessManager),
        logger: logger,
        clock: fakeSystemClock,
        analytics: fakeAnalytics,
        validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
      );
      await doctor.diagnose(verbose: false);

      expect(fakeAnalytics.sentEvents.length, 3);

      // The event that should have been fired off during the doctor invocation
      final eventToFind = Event.doctorValidatorResult(
        validatorName: 'Passing Validator',
        result: 'installed',
        partOfGroupedValidator: false,
        doctorInvocationId: DateTime(1995, 3, 3).millisecondsSinceEpoch,
        statusInfo: 'with statusInfo',
      );
      expect(fakeAnalytics.sentEvents, contains(eventToFind));
    });

    test('contains installed and partial', () async {
      await FakePassingDoctor(
        logger,
        analytics: fakeAnalytics,
        clock: fakeSystemClock,
      ).diagnose(verbose: false);

      expect(fakeAnalytics.sentEvents, hasLength(4));
      expect(
        fakeAnalytics.sentEvents,
        unorderedEquals(<Event>[
          Event.doctorValidatorResult(
            validatorName: 'Passing Validator',
            result: 'installed',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
            statusInfo: 'with statusInfo',
          ),
          Event.doctorValidatorResult(
            validatorName: 'Partial Validator with only a Hint',
            result: 'partial',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
          Event.doctorValidatorResult(
            validatorName: 'Partial Validator with Errors',
            result: 'partial',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
          Event.doctorValidatorResult(
            validatorName: 'Another Passing Validator',
            result: 'installed',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
            statusInfo: 'with statusInfo',
          ),
        ]),
      );
    });

    test('contains installed, missing and partial', () async {
      await FakeDoctor(
        logger,
        analytics: fakeAnalytics,
        clock: fakeSystemClock,
      ).diagnose(verbose: false);

      expect(fakeAnalytics.sentEvents, hasLength(5));
      expect(
        fakeAnalytics.sentEvents,
        unorderedEquals(<Event>[
          Event.doctorValidatorResult(
            validatorName: 'Passing Validator',
            result: 'installed',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
            statusInfo: 'with statusInfo',
          ),
          Event.doctorValidatorResult(
            validatorName: 'Missing Validator',
            result: 'missing',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
          Event.doctorValidatorResult(
            validatorName: 'Not Available Validator',
            result: 'notAvailable',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
          Event.doctorValidatorResult(
            validatorName: 'Partial Validator with only a Hint',
            result: 'partial',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
          Event.doctorValidatorResult(
            validatorName: 'Partial Validator with Errors',
            result: 'partial',
            partOfGroupedValidator: false,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
        ]),
      );
    });

    test('events for grouped validators are properly decomposed', () async {
      await FakeGroupedDoctor(
        logger,
        analytics: fakeAnalytics,
        clock: fakeSystemClock,
      ).diagnose(verbose: false);

      expect(fakeAnalytics.sentEvents, hasLength(4));
      expect(
        fakeAnalytics.sentEvents,
        unorderedEquals(<Event>[
          Event.doctorValidatorResult(
            validatorName: 'Category 1',
            result: 'installed',
            partOfGroupedValidator: true,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
          Event.doctorValidatorResult(
            validatorName: 'Category 1',
            result: 'installed',
            partOfGroupedValidator: true,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
          Event.doctorValidatorResult(
            validatorName: 'Category 2',
            result: 'installed',
            partOfGroupedValidator: true,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
          Event.doctorValidatorResult(
            validatorName: 'Category 2',
            result: 'missing',
            partOfGroupedValidator: true,
            doctorInvocationId: fakeDate.millisecondsSinceEpoch,
          ),
        ]),
      );
    });

    test('grouped validator subresult and subvalidators different lengths', () async {
      final fakeDoctor = FakeGroupedDoctorWithCrash(
        logger,
        analytics: fakeAnalytics,
        clock: fakeSystemClock,
      );
      await fakeDoctor.diagnose(verbose: false);

      expect(fakeDoctor.validators, hasLength(1));
      expect(fakeDoctor.validators.first.runtimeType == FakeGroupedValidatorWithCrash, true);
      expect(fakeAnalytics.sentEvents, hasLength(0));

      // Attempt to send a random event to ensure that the
      // analytics package is still working, despite not sending
      // above (as expected)
      final testEvent = Event.analyticsCollectionEnabled(status: true);
      fakeAnalytics.send(testEvent);
      expect(fakeAnalytics.sentEvents, hasLength(1));
      expect(fakeAnalytics.sentEvents, contains(testEvent));
    });

    test('sending events can be skipped', () async {
      await FakePassingDoctor(
        logger,
        analytics: fakeAnalytics,
      ).diagnose(verbose: false, sendEvent: false);
      expect(fakeAnalytics.sentEvents, isEmpty);
    });
  });

  group('DoctorCommand', () {
    test('executes diagnose via injected Doctor', () async {
      final fakeDoctor = FakeDiagnoseDoctor();
      final fakeToolContext = FakeToolContext();
      final commandContext = _TestDoctorCommandContext(
        androidContext: FakeAndroidContext(),
        doctor: fakeDoctor,
        toolContext: fakeToolContext,
      );
      final command = DoctorCommand(context: commandContext);
      expect(command.context, same(commandContext));

      final CommandRunner<void> runner = createTestCommandRunner(command);
      await runner.run(<String>['doctor']);

      expect(fakeDoctor.diagnoseCalled, isTrue);
      expect(fakeDoctor.verbosePassed, isFalse);
    });

    test('passes verbose flag to doctor.diagnose', () async {
      final fakeDoctor = FakeDiagnoseDoctor();
      final fakeToolContext = FakeToolContext();
      final command = DoctorCommand(
        context: _TestDoctorCommandContext(
          androidContext: FakeAndroidContext(),
          toolContext: fakeToolContext,
          doctor: fakeDoctor,
        ),
        verbose: true,
      );

      final CommandRunner<void> runner = createTestCommandRunner(command);
      await runner.run(<String>['doctor']);

      expect(fakeDoctor.diagnoseCalled, isTrue);
      expect(fakeDoctor.verbosePassed, isTrue);
    });

    test('passes --android-licenses to doctor.diagnose', () async {
      final fakeDoctor = FakeDiagnoseDoctor();
      final fakeToolContext = FakeToolContext();
      final command = DoctorCommand(
        context: _TestDoctorCommandContext(
          androidContext: FakeAndroidContext(),
          doctor: fakeDoctor,
          toolContext: fakeToolContext,
        ),
      );

      final CommandRunner<void> runner = createTestCommandRunner(command);
      await runner.run(<String>['doctor', '--android-licenses']);

      expect(fakeDoctor.diagnoseCalled, isTrue);
      expect(fakeDoctor.androidLicensesPassed, isTrue);
      expect(fakeDoctor.androidLicenseValidatorPassed, isA<AndroidLicenseValidator>());
    });

    test('doctor --android-licenses propagates ToolExit with null exitCode, distinct from warning on false', () async {
      fs.directory('/sdk/licenses').createSync(recursive: true);
      final sdk = _LicenseFakeAndroidSdk(
        directory: fs.directory('/sdk'),
        tool: const AndroidCliTool(AndroidCli('/opt/android')),
      );
      final realDoctor = _SingleValidatorDoctor(logger, PassingValidator('Unused'));
      final throwingCommand = _CapturingDoctorCommand(
        context: _TestDoctorCommandContext(
          androidContext: FakeAndroidContext(androidSdk: sdk),
          doctor: realDoctor,
          toolContext: FakeToolContext(fs: fs, logger: logger, processManager: fakeProcessManager),
        ),
      );
      await expectLater(
        createTestCommandRunner(throwingCommand).run(<String>['doctor', '--android-licenses']),
        throwsA(isA<ToolExit>().having((ToolExit e) => e.exitCode, 'exitCode', isNull)),
      );

      // When runLicenseManager returns false (no Android SDK), DoctorCommand returns ExitStatus.warning.
      final warningCommand = _CapturingDoctorCommand(
        context: _TestDoctorCommandContext(
          androidContext: FakeAndroidContext(),
          doctor: realDoctor,
          toolContext: FakeToolContext(fs: fs, logger: logger, processManager: fakeProcessManager),
        ),
      );
      await createTestCommandRunner(warningCommand).run(<String>['doctor', '--android-licenses']);
      expect(warningCommand.lastResult?.exitStatus, ExitStatus.warning);
    });

    test(
      'lazily constructs AndroidLicenseValidator from AndroidContext only for --android-licenses',
      () async {
        var sdkEvaluations = 0;
        var javaEvaluations = 0;
        final androidContext = AndroidContext(
          androidSdkBuilder: () {
            sdkEvaluations++;
            return FakeAndroidSdk();
          },
          androidStudioBuilder: () => null,
          gradleUtilsBuilder: FakeGradleUtils.new,
          javaBuilder: () {
            javaEvaluations++;
            return FakeJava();
          },
        );
        final fakeDoctor = FakeDiagnoseDoctor();
        final fakeToolContext = FakeToolContext();
        final command = DoctorCommand(
          context: _TestDoctorCommandContext(
            androidContext: androidContext,
            doctor: fakeDoctor,
            toolContext: fakeToolContext,
          ),
        );
        final CommandRunner<void> runner = createTestCommandRunner(command);

        await runner.run(<String>['doctor']);
        expect(sdkEvaluations, 0);
        expect(javaEvaluations, 0);
        expect(fakeDoctor.androidLicenseValidatorPassed, isNull);

        await runner.run(<String>['doctor', '--android-licenses']);
        expect(sdkEvaluations, 1);
        expect(javaEvaluations, 1);
        expect(fakeDoctor.androidLicenseValidatorPassed, isA<AndroidLicenseValidator>());
      },
    );

    test('checks remote artifacts when flag provided', () async {
      final fakeDoctor = FakeDiagnoseDoctor();
      final fakeToolContext = FakeToolContext();
      final command = DoctorCommand(
        context: _TestDoctorCommandContext(
          androidContext: FakeAndroidContext(),
          doctor: fakeDoctor,
          toolContext: fakeToolContext,
        ),
      );

      final CommandRunner<void> runner = createTestCommandRunner(command);
      await runner.run(<String>['doctor', '--check-for-remote-artifacts=1234567890abcdef']);

      expect(fakeDoctor.checkRemoteArtifactsRevision, '1234567890abcdef');
    });

    test('throws ToolExit on missing remote artifacts', () async {
      final fakeDoctor = FakeDiagnoseDoctor(checkRemoteArtifactsResult: true);
      final fakeToolContext = FakeToolContext();
      final command = DoctorCommand(
        context: _TestDoctorCommandContext(
          androidContext: FakeAndroidContext(),
          doctor: fakeDoctor,
          toolContext: fakeToolContext,
        ),
      );

      final CommandRunner<void> runner = createTestCommandRunner(command);
      await expectLater(
        runner.run(<String>['doctor', '--check-for-remote-artifacts=1234567890abcdef']),
        throwsToolExit(message: 'Artifacts for engine 1234567890abcdef are missing'),
      );
    });

    test(
      'Doctor.startValidatorTasks populates ValidatorTask.executionTime on completion',
      () async {
        final passingStopwatch = FakeStopwatch()..elapsed = const Duration(milliseconds: 42);
        final doctor = FakeCrashingDoctor(
          logger,
          stopwatchFactory: FakeStopwatchFactory(
            stopwatches: <String, Stopwatch>{'Passing Validator': passingStopwatch},
          ),
        );

        final List<ValidatorTask> tasks = await doctor.startValidatorTasks();
        await tasks[0].result;
        expect(passingStopwatch.isRunning, isFalse);
        expect(tasks[0].executionTime, const Duration(milliseconds: 42));

        await tasks[2].result;
        expect(tasks[2].executionTime, isNull);

        await doctor.diagnose(startedValidatorTasks: tasks, sendEvent: false);
        expect(logger.statusText, contains('[✓] Passing Validator (with statusInfo) [42ms]\n'));
        expect(logger.statusText, contains('[☠] Crashing validator (the doctor check crashed)\n'));
      },
    );

    test('Doctor.startValidatorTasks cancels timer and stops stopwatch on error and timeout', () {
      FakeAsync().run((FakeAsync fakeAsync) {
        final crashingStopwatch = FakeStopwatch()..elapsed = const Duration(milliseconds: 17);
        final crashingDoctor = FakeCrashingDoctor(
          logger,
          stopwatchFactory: FakeStopwatchFactory(
            stopwatches: <String, Stopwatch>{'Crashing validator': crashingStopwatch},
          ),
        );

        late List<ValidatorTask> crashingTasks;
        unawaited(
          crashingDoctor.startValidatorTasks().then(
            (List<ValidatorTask> result) => crashingTasks = result,
          ),
        );
        fakeAsync.flushMicrotasks();

        expect(crashingStopwatch.isRunning, isFalse);
        expect(crashingTasks[2].executionTime, isNull);
        expect(fakeAsync.pendingTimers, isEmpty);

        final stuckStopwatch = FakeStopwatch();
        final stuckDoctor = FakeAsyncStuckDoctor(
          logger,
          stopwatchFactory: FakeStopwatchFactory(
            stopwatches: <String, Stopwatch>{
              'Stuck validator that never completes': stuckStopwatch,
            },
          ),
        );

        late List<ValidatorTask> stuckTasks;
        unawaited(
          stuckDoctor.startValidatorTasks().then(
            (List<ValidatorTask> result) => stuckTasks = result,
          ),
        );
        fakeAsync.flushMicrotasks();
        expect(stuckStopwatch.isRunning, isTrue);
        expect(fakeAsync.pendingTimers, hasLength(1));

        fakeAsync.elapse(Doctor.doctorDuration);
        fakeAsync.flushMicrotasks();
        expect(stuckStopwatch.isRunning, isFalse);
        expect(stuckTasks[2].executionTime, isNull);
        expect(fakeAsync.pendingTimers, isEmpty);
      });
    });

    test(
      'GroupedValidator delegates sub-validator crashes to subValidator.createCrashResult',
      () async {
        final grouped = GroupedValidator(<DoctorValidator>[
          PassingValidator('First'),
          _CustomCrashMessageValidator(),
        ]);
        final ValidationResult merged = await grouped.validate();
        expect(merged.type, ValidationType.partial);
        expect(
          merged.messages.map((ValidationMessage m) => m.message),
          contains('Custom crash attribution: Exception: sub-validator failed'),
        );
        expect(
          merged.messages.map((ValidationMessage m) => m.message),
          everyElement(isNot(contains('flutter/flutter/issues'))),
        );
      },
    );
  });
}

class _CustomCrashMessageValidator extends DoctorValidator {
  _CustomCrashMessageValidator() : super('Custom Crash');

  @override
  Future<ValidationResult> validateImpl() async {
    throw Exception('sub-validator failed');
  }

  @override
  ValidationResult createCrashResult(Object error, [StackTrace? stackTrace]) {
    return ValidationResult(ValidationType.crash, <ValidationMessage>[
      ValidationMessage.error('Custom crash attribution: $error'),
    ], statusInfo: 'the doctor check crashed');
  }
}

class PassingValidator extends DoctorValidator {
  PassingValidator(super.title);

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[
      ValidationMessage('A helpful message'),
      ValidationMessage('A second, somewhat longer helpful message'),
    ];
    return ValidationResult(ValidationType.success, messages, statusInfo: 'with statusInfo');
  }
}

class PiiValidator extends DoctorValidator {
  PiiValidator() : super('PII Validator');

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[
      ValidationMessage(
        'Contains PII path/to/username',
        piiStrippedMessage: 'Does not contain PII',
      ),
    ];
    return ValidationResult(ValidationType.success, messages);
  }
}

class MissingValidator extends DoctorValidator {
  MissingValidator() : super('Missing Validator');

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[
      ValidationMessage.error('A useful error message'),
      ValidationMessage('A message that is not an error'),
      ValidationMessage.hint('A hint message'),
    ];
    return ValidationResult(ValidationType.missing, messages);
  }
}

class NotAvailableValidator extends DoctorValidator {
  NotAvailableValidator() : super('Not Available Validator');

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[
      ValidationMessage.error('A useful error message'),
      ValidationMessage('A message that is not an error'),
      ValidationMessage.hint('A hint message'),
    ];
    return ValidationResult(ValidationType.notAvailable, messages);
  }
}

class StuckValidator extends DoctorValidator {
  StuckValidator() : super('Stuck validator that never completes');

  @override
  Future<ValidationResult> validateImpl() {
    final completer = Completer<ValidationResult>();

    // This future will never complete
    return completer.future;
  }
}

class PartialValidatorWithErrors extends DoctorValidator {
  PartialValidatorWithErrors() : super('Partial Validator with Errors');

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[
      ValidationMessage.error('An error message indicating partial installation'),
      ValidationMessage.hint('Maybe a hint will help the user'),
      ValidationMessage('An extra message with some verbose details'),
    ];
    return ValidationResult(ValidationType.partial, messages);
  }
}

class PartialValidatorWithHintsOnly extends DoctorValidator {
  PartialValidatorWithHintsOnly() : super('Partial Validator with only a Hint');

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[
      ValidationMessage.hint('There is a hint here'),
      ValidationMessage('But there is no error'),
    ];
    return ValidationResult(ValidationType.partial, messages);
  }
}

class CrashingValidator extends DoctorValidator {
  CrashingValidator() : super('Crashing validator');

  @override
  Future<ValidationResult> validateImpl() async {
    throw StateError('fatal error');
  }
}

class AsyncCrashingValidator extends DoctorValidator {
  AsyncCrashingValidator(this._time) : super('Async crashing validator');

  final FakeAsync _time;

  @override
  Future<ValidationResult> validateImpl() {
    const delay = Duration(seconds: 1);
    final result = Future<ValidationResult>.delayed(delay, () => throw StateError('fatal error'));
    _time.elapse(const Duration(seconds: 1));
    _time.flushMicrotasks();
    return result;
  }
}

/// A doctor that fails with a missing [ValidationResult].
class FakeDoctor extends Doctor {
  FakeDoctor(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[
    PassingValidator('Passing Validator'),
    MissingValidator(),
    NotAvailableValidator(),
    PartialValidatorWithHintsOnly(),
    PartialValidatorWithErrors(),
  ];
}

/// A doctor that should pass, but still has issues in some categories.
class FakePassingDoctor extends Doctor {
  FakePassingDoctor(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[
    PassingValidator('Passing Validator'),
    PartialValidatorWithHintsOnly(),
    PartialValidatorWithErrors(),
    PassingValidator('Another Passing Validator'),
  ];
}

/// A doctor that should pass, but still has 1 issue to test the singular of
/// categories.
class FakeSinglePassingDoctor extends Doctor {
  FakeSinglePassingDoctor(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[PartialValidatorWithHintsOnly()];
}

/// A doctor that passes and has no issues anywhere.
class FakeQuietDoctor extends Doctor {
  FakeQuietDoctor(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[
    PassingValidator('Passing Validator'),
    PassingValidator('Another Passing Validator'),
    PassingValidator('Validators are fun'),
    PassingValidator('Four score and seven validators ago'),
  ];
}

/// A doctor that passes and contains PII that can be hidden.
class FakePiiDoctor extends Doctor {
  FakePiiDoctor(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[PiiValidator()];
}

/// A doctor with a validator that throws an exception.
class FakeCrashingDoctor extends Doctor {
  FakeCrashingDoctor(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
    StopwatchFactory? stopwatchFactory,
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: stopwatchFactory ?? FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[
    PassingValidator('Passing Validator'),
    PassingValidator('Another Passing Validator'),
    CrashingValidator(),
    PassingValidator('Validators are fun'),
    PassingValidator('Four score and seven validators ago'),
  ];
}

/// A doctor with a validator that will never finish.
class FakeAsyncStuckDoctor extends Doctor {
  FakeAsyncStuckDoctor(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
    StopwatchFactory? stopwatchFactory,
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: stopwatchFactory ?? FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[
    PassingValidator('Passing Validator'),
    PassingValidator('Another Passing Validator'),
    StuckValidator(),
    PassingValidator('Validators are fun'),
    PassingValidator('Four score and seven validators ago'),
  ];
}

/// A doctor with a validator that throws an exception.
class FakeAsyncCrashingDoctor extends Doctor {
  FakeAsyncCrashingDoctor(
    this._time,
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  final FakeAsync _time;

  @override
  late final validators = <DoctorValidator>[
    PassingValidator('Passing Validator'),
    PassingValidator('Another Passing Validator'),
    AsyncCrashingValidator(_time),
    PassingValidator('Validators are fun'),
    PassingValidator('Four score and seven validators ago'),
  ];
}

/// A DoctorValidatorsProvider that overrides the default validators without
/// overriding the doctor.
class FakeDoctorValidatorsProvider implements DoctorValidatorsProvider {
  @override
  List<DoctorValidator> get validators => <DoctorValidator>[
    PassingValidator('Passing Validator'),
    PassingValidator('Another Passing Validator'),
    PassingValidator('Providing validators is fun'),
  ];

  @override
  List<Workflow> get workflows => <Workflow>[];
}

class PassingGroupedValidator extends DoctorValidator {
  PassingGroupedValidator(super.title);

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[ValidationMessage('A helpful message')];
    return ValidationResult(ValidationType.success, messages);
  }
}

class MissingGroupedValidator extends DoctorValidator {
  MissingGroupedValidator(super.title);

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[ValidationMessage.error('A useful error message')];
    return ValidationResult(ValidationType.missing, messages);
  }
}

class PartialGroupedValidator extends DoctorValidator {
  PartialGroupedValidator(super.title);

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[
      ValidationMessage.error('An error message for partial installation'),
    ];
    return ValidationResult(ValidationType.partial, messages);
  }
}

class PassingGroupedValidatorWithStatus extends DoctorValidator {
  PassingGroupedValidatorWithStatus(super.title);

  @override
  Future<ValidationResult> validateImpl() async {
    const messages = <ValidationMessage>[ValidationMessage('A different message')];
    return ValidationResult(ValidationType.success, messages, statusInfo: 'A status message');
  }
}

/// A doctor that has two groups of two validators each.
class FakeGroupedDoctor extends Doctor {
  FakeGroupedDoctor(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[
    GroupedValidator(<DoctorValidator>[
      PassingGroupedValidator('Category 1'),
      PassingGroupedValidator('Category 1'),
    ]),
    GroupedValidator(<DoctorValidator>[
      PassingGroupedValidator('Category 2'),
      MissingGroupedValidator('Category 2'),
    ]),
  ];
}

/// Fake grouped doctor that is intended to be used with [FakeGroupedValidatorWithCrash].
class FakeGroupedDoctorWithCrash extends Doctor {
  FakeGroupedDoctorWithCrash(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[
    FakeGroupedValidatorWithCrash(<DoctorValidator>[
      PassingGroupedValidator('Category 1'),
      PassingGroupedValidator('Category 1'),
    ]),
  ];
}

/// This extended grouped validator will have a list of sub validators
/// provided in the constructor, but it will have no [subResults] in the
/// list which simulates what happens if a validator crashes.
///
/// Usually, the grouped validators have 2 lists, a [subValidators] and
/// a [subResults] list, and if nothing crashes, those 2 lists will have the
/// same length. This fake is simulating what happens when the validators
/// crash and results in no results getting returned.
class FakeGroupedValidatorWithCrash extends GroupedValidator {
  FakeGroupedValidatorWithCrash(super.subValidators);

  @override
  List<ValidationResult> get subResults => <ValidationResult>[];
}

class FakeGroupedDoctorWithStatus extends Doctor {
  FakeGroupedDoctorWithStatus(
    Logger logger, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  late final validators = <DoctorValidator>[
    GroupedValidator(<DoctorValidator>[
      PassingGroupedValidator('First validator title'),
      PassingGroupedValidatorWithStatus('Second validator title'),
    ]),
  ];
}

/// A doctor that takes any two validators. Used to check behavior when
/// merging ValidationTypes (installed, missing, partial).
class FakeSmallGroupDoctor extends Doctor {
  FakeSmallGroupDoctor(
    Logger logger,
    DoctorValidator val1,
    DoctorValidator val2, {
    super.analytics = const NoOpAnalytics(),
    super.clock = const SystemClock(),
  }) : validators = <DoctorValidator>[
         GroupedValidator(<DoctorValidator>[val1, val2]),
       ],
       super(
         cache: Cache.test(processManager: FakeProcessManager.any()),
         logger: logger,
         stopwatchFactory: FakeStopwatchFactory(),
         validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
       );

  @override
  final List<DoctorValidator> validators;
}

class FakeDeviceManager extends Fake implements DeviceManager {
  List<String> diagnostics = <String>[];
  List<Device> devices = <Device>[];

  @override
  Future<List<Device>> getAllDevices({DeviceDiscoveryFilter? filter}) async => devices;

  @override
  Future<List<Device>> refreshAllDevices({
    Duration? timeout,
    DeviceDiscoveryFilter? filter,
  }) async => devices;

  @override
  Future<List<String>> getDeviceDiagnostics() async => diagnostics;
}

class FakeDevice extends Fake implements Device {
  @override
  String get name => 'name';

  @override
  String get displayName => name;

  @override
  String get id => 'device-id';

  @override
  Category get category => Category.mobile;

  @override
  Future<bool> isSupported() async => true;

  @override
  Future<bool> get isLocalEmulator async => false;

  @override
  Future<String> get targetPlatformDisplayName async => 'android';

  @override
  Future<String> get sdkNameAndVersion async => '1.2.3';

  @override
  Future<TargetPlatform> get targetPlatform => Future<TargetPlatform>.value(TargetPlatform.android);
}

class FakeDiagnoseDoctor extends Fake implements Doctor {
  FakeDiagnoseDoctor({this.diagnoseResult = true, this.checkRemoteArtifactsResult = false});

  final bool diagnoseResult;
  final bool checkRemoteArtifactsResult;
  bool diagnoseCalled = false;
  bool? verbosePassed;
  bool? androidLicensesPassed;
  AndroidLicenseValidator? androidLicenseValidatorPassed;
  String? checkRemoteArtifactsRevision;

  @override
  Future<bool> diagnose({
    bool androidLicenses = false,
    bool verbose = true,
    AndroidLicenseValidator? androidLicenseValidator,
    ExtensionManager? extensionManager,
    bool showPii = true,
    List<ValidatorTask>? startedValidatorTasks,
    bool sendEvent = true,
  }) async {
    diagnoseCalled = true;
    verbosePassed = verbose;
    androidLicensesPassed = androidLicenses;
    androidLicenseValidatorPassed = androidLicenseValidator;
    return diagnoseResult;
  }

  @override
  Future<bool> checkRemoteArtifacts(String engineRevision) async {
    checkRemoteArtifactsRevision = engineRevision;
    return checkRemoteArtifactsResult;
  }
}

DoctorValidatorsProvider _fakeValidatorsProviderBuilder({ExtensionManager? extensionManager}) =>
    FakeDoctorValidatorsProvider();

class _TestDoctorCommandContext extends TestFlutterCommandContext implements DoctorCommandContext {
  _TestDoctorCommandContext({required this.doctor, super.androidContext, super.toolContext});

  @override
  late final AndroidSdkLocator androidSdkLocator = AndroidSdkLocator(
    () => androidContext.androidSdk,
  );

  @override
  final Doctor doctor;

  @override
  late final ExtensionManager extensionManager = FakeExtensionManager();

  @override
  late final JavaLocator javaLocator = JavaLocator(() => androidContext.java);

  @override
  ProcessManager get processManager => toolContext.processManager;
}

final class _SingleValidatorDoctor extends Doctor {
  _SingleValidatorDoctor(Logger logger, this._validator)
    : super(
        analytics: const NoOpAnalytics(),
        cache: Cache.test(processManager: FakeProcessManager.any()),
        clock: const SystemClock(),
        logger: logger,
        stopwatchFactory: FakeStopwatchFactory(),
        validatorsProviderBuilder: _fakeValidatorsProviderBuilder,
      );

  final DoctorValidator _validator;

  @override
  late final validators = <DoctorValidator>[_validator];
}

final class _CapturingDoctorCommand extends DoctorCommand {
  _CapturingDoctorCommand({required super.context});

  FlutterCommandResult? lastResult;

  @override
  Future<FlutterCommandResult> runCommand() async {
    final FlutterCommandResult result = await super.runCommand();
    lastResult = result;
    return result;
  }
}

final class _LicenseFakeAndroidSdkVersion extends Fake implements AndroidSdkVersion {
  @override
  String get buildToolsVersionName => '35.0.0';
}

final class _LicenseFakeAndroidSdk extends Fake implements AndroidSdk {
  _LicenseFakeAndroidSdk({required this.directory, this.tool});

  @override
  final Directory directory;

  final AndroidSdkTool? tool;

  @override
  AndroidSdkVersion? get latestVersion => _LicenseFakeAndroidSdkVersion();

  @override
  List<String> validateSdkWellFormed() => const <String>[];

  @override
  AndroidSdkTool? resolveSdkTool() => tool;
}
