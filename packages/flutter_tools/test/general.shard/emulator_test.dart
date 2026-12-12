// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/android_workflow.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/emulator.dart';
import 'package:flutter_tools/src/ios/ios_emulators.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';

const emulator1 = FakeEmulator('Nexus_5', 'Nexus 5', 'Google');
const emulator2 = FakeEmulator('Nexus_5X_API_27_x86', 'Nexus 5X', 'Google');
const emulator3 = FakeEmulator('iOS Simulator', 'iOS Simulator', 'Apple');
const emulators = <Emulator>[emulator1, emulator2, emulator3];

// We have to send a command that fails in order to get the list of valid
// system images paths. This is an example of the output to use in the fake.
const fakeCreateFailureOutput =
    'Error: Package path (-k) not specified. Valid system image paths are:\n'
    'system-images;android-27;google_apis;x86\n'
    'system-images;android-P;google_apis;x86\n'
    'system-images;android-27;google_apis_playstore;x86_64\n'
    'null\n'; // Yep, these really end with null (on dantup's machine at least)

const kListEmulatorsCommand = FakeCommand(
  command: <String>['avdmanager', 'create', 'avd', '-n', 'temp'],
  stderr: fakeCreateFailureOutput,
  exitCode: 1,
);

void main() {
  late FakeProcessManager fakeProcessManager;
  late FakeAndroidSdk sdk;
  late FileSystem fileSystem;
  late Xcode xcode;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    fakeProcessManager = FakeProcessManager.empty();
    sdk = FakeAndroidSdk();
    xcode = Xcode.test(
      toolContext: FakeToolContext.macosHost(processManager: fakeProcessManager, fs: fileSystem),
    );

    sdk
      ..avdManagerPath = 'avdmanager'
      ..emulatorPath = 'emulator'
      ..adbPath = 'adb';
  });

  group('EmulatorManager', () {
    test('getEmulators', () async {
      // Test that EmulatorManager.getEmulators() doesn't throw.
      final emulatorManager = EmulatorManager(
        javaBuilder: FakeJava.new,
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: FakeProcessManager.list(<FakeCommand>[
            const FakeCommand(
              command: <String>['emulator', '-list-avds'],
              stdout: 'existing-avd-1',
            ),
          ]),
        ),
        xcode: xcode,
        androidSdkBuilder: () => sdk,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
      );

      await expectLater(() async => emulatorManager.getAllAvailableEmulators(), returnsNormally);
    });

    test('getEmulators ignores info and warning messages in android emulator output', () async {
      final emulatorManager = EmulatorManager(
        javaBuilder: FakeJava.new,
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: FakeProcessManager.list(<FakeCommand>[
            const FakeCommand(
              command: <String>['emulator', '-list-avds'],
              stdout:
                  'INFO    | Storing crashdata in: /tmp/some.db, detection is enabled for process: 95538\n'
                  'WARNING | Crash annotation is very large (16415), only 16384 bytes will be recorded, 31 bytes are lost.\n'
                  'Emulator_API_33\n'
                  'pixel-4.api-30',
            ),
          ]),
        ),
        xcode: xcode,
        androidSdkBuilder: () => sdk,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
      );

      final List<Emulator> emulators = await emulatorManager.getAllAvailableEmulators();
      expect(emulators, hasLength(2));
      expect(emulators.first.id, 'Emulator_API_33');
      expect(emulators.last.id, 'pixel-4.api-30');
    });

    test('printEmulators prints the emulators information with header', () {
      final logger = BufferLogger.test();
      Emulator.printEmulators(emulators, logger);

      expect(logger.statusText, '''
Id                  • Name          • Manufacturer • Platform

Nexus_5             • Nexus 5       • Google       • android
Nexus_5X_API_27_x86 • Nexus 5X      • Google       • android
iOS Simulator       • iOS Simulator • Apple        • android
''');
    });

    test('getEmulators with no Android SDK', () async {
      // Test that EmulatorManager.getEmulators() doesn't throw when there's no Android SDK.
      final emulatorManager = EmulatorManager(
        javaBuilder: FakeJava.new,
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: FakeProcessManager.list(<FakeCommand>[
            const FakeCommand(
              command: <String>['emulator', '-list-avds'],
              stdout: 'existing-avd-1',
            ),
          ]),
        ),
        xcode: xcode,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
      );

      await expectLater(() async => emulatorManager.getAllAvailableEmulators(), returnsNormally);
    });

    test('getEmulatorsById', () async {
      final testEmulatorManager = TestEmulatorManager(
        emulators,
        javaBuilder: FakeJava.new,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: fileSystem,
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: fakeProcessManager,
        ),
        xcode: xcode,
      );

      expect(await testEmulatorManager.getEmulatorsMatching('Nexus_5'), <Emulator>[emulator1]);
      expect(await testEmulatorManager.getEmulatorsMatching('Nexus_5X'), <Emulator>[emulator2]);
      expect(await testEmulatorManager.getEmulatorsMatching('Nexus_5X_API_27_x86'), <Emulator>[
        emulator2,
      ]);
      expect(await testEmulatorManager.getEmulatorsMatching('Nexus'), <Emulator>[
        emulator1,
        emulator2,
      ]);
      expect(await testEmulatorManager.getEmulatorsMatching('iOS Simulator'), <Emulator>[
        emulator3,
      ]);
      expect(await testEmulatorManager.getEmulatorsMatching('ios'), <Emulator>[emulator3]);
    });

    test('create emulator with a missing avdmanager does not crash.', () async {
      sdk.avdManagerPath = null;
      final emulatorManager = EmulatorManager(
        javaBuilder: FakeJava.new,
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: FakeProcessManager.list(<FakeCommand>[
            const FakeCommand(
              command: <String>['emulator', '-list-avds'],
              stdout: 'existing-avd-1',
            ),
          ]),
        ),
        xcode: xcode,
        androidSdkBuilder: () => sdk,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
      );
      final CreateEmulatorResult result = await emulatorManager.createEmulator();

      expect(result.success, false);
      expect(result.error, contains('avdmanager is missing from the Android SDK'));
    });

    group('Android system image selection', () {
      const newerX86 = 'system-images;android-35;google_apis_playstore;x86';
      const x64 = 'system-images;android-34;google_apis_playstore;x86_64';
      const arm64 = 'system-images;android-34;google_apis_playstore;arm64-v8a';

      Future<CreateEmulatorResult> createWithImages(
        List<String> images, {
        required HostPlatform host,
        String? expectedImage,
      }) async {
        fakeProcessManager.addCommands(<FakeCommand>[
          const FakeCommand(
            command: <String>['avdmanager', 'list', 'device', '-c'],
            stdout: 'pixel\r\n',
          ),
          FakeCommand(
            command: const <String>['avdmanager', 'create', 'avd', '-n', 'temp'],
            stderr: "${images.join('\r\n')}\r\n",
            exitCode: 1,
          ),
          if (expectedImage != null)
            FakeCommand(
              command: <String>[
                'avdmanager',
                'create',
                'avd',
                '-n',
                'test',
                '-k',
                expectedImage,
                '-d',
                'pixel',
              ],
            ),
        ]);
        final manager = EmulatorManager(
          androidSdkBuilder: () => sdk,
          androidWorkflow: AndroidWorkflow(
            androidSdkBuilder: () => sdk,
            featureFlags: TestFeatureFlags(),
          ),
          iosWorkflow: null,
          javaBuilder: FakeJava.new,
          toolContext: FakeToolContext(
            fs: fileSystem,
            logger: BufferLogger.test(),
            os: FakeOperatingSystemUtils(hostPlatform: host),
            platform: FakePlatform(),
            processManager: fakeProcessManager,
          ),
          xcode: xcode,
        );
        final CreateEmulatorResult result = await manager.createEmulator(name: 'test');
        expect(fakeProcessManager, hasNoRemainingExpectations);
        return result;
      }

      test('skips an API level with only 32-bit x86 images', () async {
        final CreateEmulatorResult result = await createWithImages(
          <String>[newerX86, x64],
          host: HostPlatform.linux_x64,
          expectedImage: x64,
        );
        expect(result.success, isTrue);
      });

      test('reports an error when only 32-bit x86 is installed', () async {
        final CreateEmulatorResult result = await createWithImages(<String>[
          newerX86,
        ], host: HostPlatform.linux_x64);
        expect(result.success, isFalse);
        expect(result.error, contains('google_apis_playstore;x86_64'));
      });

      for (final (host, preferred, other) in [
        (HostPlatform.linux_x64, x64, arm64),
        (HostPlatform.darwin_arm64, arm64, x64),
      ]) {
        test('prefers the native system image on ${host.cliName}', () async {
          final CreateEmulatorResult result = await createWithImages(
            <String>[other, preferred],
            host: host,
            expectedImage: preferred,
          );
          expect(result.success, isTrue);
        });
      }

      test('prefers a newer supported API over the host ABI', () async {
        const newerArm64 = 'system-images;android-35;google_apis_playstore;arm64-v8a';
        final CreateEmulatorResult result = await createWithImages(
          <String>[x64, newerArm64],
          host: HostPlatform.linux_x64,
          expectedImage: newerArm64,
        );
        expect(result.success, isTrue);
      });
    });

    test('create emulator with an empty name does not fail', () async {
      final emulatorManager = EmulatorManager(
        javaBuilder: FakeJava.new,
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: FakeProcessManager.list(<FakeCommand>[
            const FakeCommand(
              command: <String>['emulator', '-list-avds'],
              stdout: 'existing-avd-1',
            ),
            const FakeCommand(
              command: <String>['avdmanager', 'list', 'device', '-c'],
              stdout: 'test\ntest2\npixel\npixel-xl\n',
            ),
            kListEmulatorsCommand,
            const FakeCommand(
              command: <String>[
                'avdmanager',
                'create',
                'avd',
                '-n',
                'flutter_emulator',
                '-k',
                'system-images;android-27;google_apis_playstore;x86_64',
                '-d',
                'pixel',
              ],
            ),
          ]),
        ),
        xcode: xcode,
        androidSdkBuilder: () => sdk,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
      );
      final CreateEmulatorResult result = await emulatorManager.createEmulator();

      expect(result.success, true);
    });

    test('create emulator with a unique name does not throw', () async {
      final emulatorManager = EmulatorManager(
        javaBuilder: FakeJava.new,
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: FakeProcessManager.list(<FakeCommand>[
            const FakeCommand(
              command: <String>['avdmanager', 'list', 'device', '-c'],
              stdout: 'test\ntest2\npixel\npixel-xl\n',
            ),
            kListEmulatorsCommand,
            const FakeCommand(
              command: <String>[
                'avdmanager',
                'create',
                'avd',
                // The specified name is given with the -n flag.
                '-n',
                'test',
                '-k',
                'system-images;android-27;google_apis_playstore;x86_64',
                '-d',
                'pixel',
              ],
            ),
          ]),
        ),
        xcode: xcode,
        androidSdkBuilder: () => sdk,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
      );
      final CreateEmulatorResult result = await emulatorManager.createEmulator(name: 'test');

      expect(result.success, true);
    });

    test('create emulator with an existing name errors', () async {
      final emulatorManager = EmulatorManager(
        javaBuilder: FakeJava.new,
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: FakeProcessManager.list(<FakeCommand>[
            const FakeCommand(
              command: <String>['avdmanager', 'list', 'device', '-c'],
              stdout: 'test\ntest2\npixel\npixel-xl\n',
            ),
            kListEmulatorsCommand,
            const FakeCommand(
              command: <String>[
                'avdmanager',
                'create',
                'avd',
                '-n',
                'existing-avd-1',
                '-k',
                'system-images;android-27;google_apis_playstore;x86_64',
                '-d',
                'pixel',
              ],
              exitCode: 1,
              stderr:
                  "Error: Android Virtual Device 'existing-avd-1' already exists.\n"
                  'Use --force if you want to replace it.',
            ),
          ]),
        ),
        xcode: xcode,
        androidSdkBuilder: () => sdk,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
      );
      final CreateEmulatorResult result = await emulatorManager.createEmulator(
        name: 'existing-avd-1',
      );

      expect(result.success, false);
    });

    test('create emulator without a name but when default exists adds a suffix', () async {
      final emulatorManager = EmulatorManager(
        javaBuilder: FakeJava.new,
        iosWorkflow: FakeIOSWorkflow(),
        toolContext: FakeToolContext(
          fs: MemoryFileSystem.test(),
          logger: BufferLogger.test(),
          platform: FakePlatform(),
          processManager: FakeProcessManager.list(<FakeCommand>[
            const FakeCommand(
              command: <String>['emulator', '-list-avds'],
              stdout: 'existing-avd-1\nflutter_emulator',
            ),
            const FakeCommand(
              command: <String>['avdmanager', 'list', 'device', '-c'],
              stdout: 'test\ntest2\npixel\npixel-xl\n',
            ),
            kListEmulatorsCommand,
            const FakeCommand(
              command: <String>[
                'avdmanager',
                'create',
                'avd',
                // a "_2" suffix is added to disambiguate from the existing emulator.
                '-n',
                'flutter_emulator_2',
                '-k',
                'system-images;android-27;google_apis_playstore;x86_64',
                '-d',
                'pixel',
              ],
            ),
          ]),
        ),
        xcode: xcode,
        androidSdkBuilder: () => sdk,
        androidWorkflow: AndroidWorkflow(
          androidSdkBuilder: () => sdk,
          featureFlags: TestFeatureFlags(),
        ),
      );
      final CreateEmulatorResult result = await emulatorManager.createEmulator();

      expect(result.success, true);
      expect(result.emulatorName, 'flutter_emulator_2');
    });
  });

  group('ios_emulators', () {
    test('runs correct launch commands', () async {
      fileSystem
          .directory('/fake/Xcode.app/Contents/Developer/Applications/Simulator.app')
          .createSync(recursive: true);
      fakeProcessManager.addCommands(<FakeCommand>[
        const FakeCommand(
          command: <String>['/usr/bin/xcode-select', '--print-path'],
          stdout: '/fake/Xcode.app/Contents/Developer',
        ),
        const FakeCommand(
          command: <String>[
            'open',
            '-n',
            '-a',
            '/fake/Xcode.app/Contents/Developer/Applications/Simulator.app',
          ],
        ),
        const FakeCommand(
          command: <String>[
            'open',
            '-a',
            '/fake/Xcode.app/Contents/Developer/Applications/Simulator.app',
          ],
        ),
      ]);

      final logger = BufferLogger.test();
      final Emulator emulator = IOSEmulator(
        'ios',
        xcode: xcode,
        toolContext: FakeToolContext(logger: logger, processManager: fakeProcessManager),
      );
      await emulator.launch();
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });
  });
}

class TestEmulatorManager extends EmulatorManager {
  TestEmulatorManager(
    this.allEmulators, {
    required super.androidWorkflow,
    required super.iosWorkflow,
    required super.javaBuilder,
    required super.toolContext,
    required super.xcode,
  });

  final List<Emulator> allEmulators;

  @override
  Future<List<Emulator>> getAllAvailableEmulators() {
    return Future<List<Emulator>>.value(allEmulators);
  }
}

class FakeEmulator extends Emulator {
  const FakeEmulator(String id, this.name, this.manufacturer) : super(id, true);

  @override
  final String name;

  @override
  final String manufacturer;

  @override
  Category get category => Category.mobile;

  @override
  PlatformType get platformType => PlatformType.android;

  @override
  Future<void> launch({bool coldBoot = false}) {
    throw UnimplementedError('Not implemented in Mock');
  }
}

class FakeAndroidSdk extends Fake implements AndroidSdk {
  @override
  String? avdManagerPath;

  @override
  String? emulatorPath;

  @override
  String? adbPath;

  @override
  String? getAvdManagerPath() => avdManagerPath;

  @override
  String getAvdPath() => 'avd';
}
