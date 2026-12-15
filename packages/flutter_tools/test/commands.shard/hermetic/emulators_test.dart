// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/commands/emulators.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/doctor_validator.dart';
import 'package:flutter_tools/src/emulator.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/contexts.dart';
import '../../src/fakes.dart';
import '../../src/test_flutter_command_runner.dart';

void main() {
  setUpAll(() {
    Cache.disableLocking();
  });

  group('EmulatorsCommand', () {
    late BufferLogger logger;
    late FakePlatform platform;
    late _FakeDoctor doctor;

    setUp(() {
      logger = BufferLogger.test();
      platform = FakePlatform();
      doctor = _FakeDoctor();
    });

    group('doctor validation', () {
      test('throws ToolExit if no emulator sources are available on non-macOS', () async {
        final doctor = _FakeDoctor(canListEmulators: false);
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: FakeEmulatorManager(),
            logger: logger,
            platform: platform,
          ),
        );

        await expectLater(
          () => createTestCommandRunner(command).run(<String>['emulators']),
          throwsToolExit(
            message:
                'Unable to find any emulator sources. Please ensure you have some\n'
                'Android AVD images available.',
          ),
        );
      });

      test('throws ToolExit if no emulator sources are available on macOS', () async {
        final macOSPlatform = FakePlatform(operatingSystem: 'macos');
        final doctor = _FakeDoctor(canListEmulators: false);
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: FakeEmulatorManager(),
            logger: logger,
            platform: macOSPlatform,
          ),
        );

        await expectLater(
          () => createTestCommandRunner(command).run(<String>['emulators']),
          throwsToolExit(
            message:
                'Unable to find any emulator sources. Please ensure you have some\n'
                'Android AVD images or an iOS Simulator available.',
          ),
        );
      });

      test('proceeds when doctor reports canListEmulators is true', () async {
        final doctor = _FakeDoctor();
        final emulatorManager = FakeEmulatorManager();
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators']);
        expect(logger.statusText, contains('No emulators available.'));
      });

      test(
        'proceeds when built-in workflows cannot list emulators but extension sources exist',
        () async {
          final doctor = _FakeDoctor(canListEmulators: false);
          final emulatorManager = FakeEmulatorManager(
            extensionEmulatorSources: true,
            emulators: const <_FakeEmulator>[_FakeEmulator('custom_1', 'Custom Sim', 'Acme')],
          );
          final command = EmulatorsCommand(
            context: _TestEmulatorsCommandContext(
              doctor: doctor,
              emulatorManager: emulatorManager,
              logger: logger,
              platform: platform,
            ),
          );

          await createTestCommandRunner(command).run(<String>['emulators']);
          expect(logger.statusText, contains('1 available emulator:'));
          expect(logger.statusText, contains('Custom Sim'));
        },
      );
    });

    group('list emulators', () {
      test('shows message when no emulators available', () async {
        final emulatorManager = FakeEmulatorManager();
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators']);

        expect(logger.statusText, contains('No emulators available.'));
        expect(
          logger.statusText,
          contains("To create a new emulator, run 'flutter emulators --create [--name xyz]'."),
        );
        expect(
          logger.statusText,
          contains('https://developer.android.com/studio/run/managing-avds'),
        );
      });

      test('lists available emulators with header', () async {
        const emulators = <_FakeEmulator>[
          _FakeEmulator('nexus_5', 'Nexus 5', 'Google'),
          _FakeEmulator('pixel_6', 'Pixel 6', 'Google'),
        ];
        final emulatorManager = FakeEmulatorManager(emulators: emulators);
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators']);

        expect(logger.statusText, contains('2 available emulators:'));
        expect(logger.statusText, contains('Nexus 5'));
        expect(logger.statusText, contains('Pixel 6'));
        expect(
          logger.statusText,
          contains("To run an emulator, run 'flutter emulators --launch <emulator id>'."),
        );
        expect(
          logger.statusText,
          contains("To create a new emulator, run 'flutter emulators --create [--name xyz]'."),
        );
      });

      test('filters emulators by search query', () async {
        const emulators = <_FakeEmulator>[
          _FakeEmulator('nexus_5', 'Nexus 5', 'Google'),
          _FakeEmulator('pixel_6', 'Pixel 6', 'Google'),
        ];
        final emulatorManager = FakeEmulatorManager(emulators: emulators);
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators', 'pixel']);

        expect(logger.statusText, contains('1 available emulator:'));
        expect(logger.statusText, contains('Pixel 6'));
        expect(logger.statusText, isNot(contains('Nexus 5')));
      });
    });

    group('launch emulator', () {
      test('prints error when no matching emulator is found', () async {
        final emulatorManager = FakeEmulatorManager();
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators', '--launch', 'pixel']);

        expect(logger.statusText, contains("No emulator found that matches 'pixel'."));
      });

      test('prints list when multiple emulators match', () async {
        const emulators = <_FakeEmulator>[
          _FakeEmulator('pixel_6', 'Pixel 6', 'Google'),
          _FakeEmulator('pixel_7', 'Pixel 7', 'Google'),
        ];
        final emulatorManager = FakeEmulatorManager(emulators: emulators);
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators', '--launch', 'pixel']);

        expect(logger.statusText, contains("More than one emulator matches 'pixel':"));
        expect(logger.statusText, contains('Pixel 6'));
        expect(logger.statusText, contains('Pixel 7'));
      });

      test('launches emulator when exactly one match found (warm boot)', () async {
        var launchCount = 0;
        bool? lastColdBoot;
        final emulator = _FakeEmulator(
          'pixel_6',
          'Pixel 6',
          'Google',
          onLaunch: (bool coldBoot) {
            launchCount++;
            lastColdBoot = coldBoot;
          },
        );
        final emulatorManager = FakeEmulatorManager(emulators: <_FakeEmulator>[emulator]);
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators', '--launch', 'pixel_6']);

        expect(launchCount, 1);
        expect(lastColdBoot, isFalse);
      });

      test('launches emulator with cold boot when --cold is specified', () async {
        var launchCount = 0;
        bool? lastColdBoot;
        final emulator = _FakeEmulator(
          'pixel_6',
          'Pixel 6',
          'Google',
          onLaunch: (bool coldBoot) {
            launchCount++;
            lastColdBoot = coldBoot;
          },
        );
        final emulatorManager = FakeEmulatorManager(emulators: <_FakeEmulator>[emulator]);
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command)
            .run(<String>['emulators', '--launch', 'pixel_6', '--cold']);

        expect(launchCount, 1);
        expect(lastColdBoot, isTrue);
      });
    });

    group('create emulator', () {
      test('creates emulator successfully without name', () async {
        final emulatorManager = FakeEmulatorManager(
          createResult: CreateEmulatorResult('flutter_emulator', success: true),
        );
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators', '--create']);

        expect(logger.statusText, contains("Emulator 'flutter_emulator' created successfully."));
        expect(emulatorManager.lastCreatedName, isNull);
      });

      test('creates emulator successfully with custom name', () async {
        final emulatorManager = FakeEmulatorManager(
          createResult: CreateEmulatorResult('my_custom_emulator', success: true),
        );
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command)
            .run(<String>['emulators', '--create', '--name', 'my_custom_emulator']);

        expect(logger.statusText, contains("Emulator 'my_custom_emulator' created successfully."));
        expect(emulatorManager.lastCreatedName, 'my_custom_emulator');
      });

      test('prints error and additional info when creation fails', () async {
        final emulatorManager = FakeEmulatorManager(
          createResult: CreateEmulatorResult(
            'existing_emulator',
            success: false,
            error: 'AVD already exists',
          ),
        );
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctor,
            emulatorManager: emulatorManager,
            logger: logger,
            platform: platform,
          ),
        );

        await createTestCommandRunner(command).run(<String>['emulators', '--create']);

        expect(emulatorManager.lastCreatedPlatform, EmulatorManager.androidPlatform);
        expect(logger.statusText, contains("Failed to create emulator 'existing_emulator'."));
        expect(logger.statusText, contains('AVD already exists'));
        expect(
          logger.statusText,
          contains('https://developer.android.com/studio/run/managing-avds'),
        );
      });

      Future<void> runEmulators(
        List<String> args, {
        _FakeDoctor? doctorOverride,
        FakeEmulatorManager? emulatorManager,
        FakeTerminal? terminal,
      }) {
        final command = EmulatorsCommand(
          context: _TestEmulatorsCommandContext(
            doctor: doctorOverride ?? doctor,
            emulatorManager: emulatorManager ?? FakeEmulatorManager(),
            logger: logger,
            platform: platform,
            terminal: terminal,
          ),
        );
        return createTestCommandRunner(command).run(<String>['emulators', ...args]);
      }

      test('validates --platform usage and rejects empty or unknown platforms', () async {
        await expectLater(
          () => runEmulators(<String>['--platform', 'custom_os']),
          throwsToolExit(message: 'The "--platform" option can only be used with "--create".'),
        );
        await expectLater(
          () => runEmulators(<String>['--create', '--platform', '']),
          throwsToolExit(message: 'The "--platform" option must not be empty.'),
        );

        final withPlatforms = FakeEmulatorManager(
          availableCreatePlatforms: const <String>['android', 'custom_os'],
        );
        await expectLater(
          () => runEmulators(<String>[
            '--create',
            '--platform',
            'unknown_os',
          ], emulatorManager: withPlatforms),
          throwsToolExit(
            message:
                'Unknown emulator creation platform "unknown_os". '
                'Available platforms: android, custom_os.',
          ),
        );
        expect(withPlatforms.lastCreatedPlatform, isNull);

        final withoutPlatforms = FakeEmulatorManager(extensionEmulatorSources: true);
        await expectLater(
          () => runEmulators(
            <String>['--create'],
            doctorOverride: _FakeDoctor(canListEmulators: false),
            emulatorManager: withoutPlatforms,
          ),
          throwsToolExit(message: 'No emulator creation platforms are available.'),
        );
        await expectLater(
          () => runEmulators(<String>[
            '--create',
            '--platform',
            'unknown_os',
          ], emulatorManager: withoutPlatforms),
          throwsToolExit(
            message:
                'Unknown emulator creation platform "unknown_os". '
                'No emulator creation platforms are available.',
          ),
        );
        expect(withoutPlatforms.lastCreatedPlatform, isNull);
      });

      test('selects single available extension platform without prompting', () async {
        final emulatorManager = FakeEmulatorManager(
          availableCreatePlatforms: const <String>['custom_os'],
          createResult: CreateEmulatorResult('custom_sim_1', success: true),
          extensionEmulatorSources: true,
        );
        await runEmulators(
          <String>['--create'],
          doctorOverride: _FakeDoctor(canListEmulators: false),
          emulatorManager: emulatorManager,
        );

        expect(emulatorManager.lastCreatedPlatform, 'custom_os');
        expect(logger.statusText, contains("Emulator 'custom_sim_1' created successfully."));
      });

      test('omits Android links when extension emulator creation fails', () async {
        final emulatorManager = FakeEmulatorManager(
          availableCreatePlatforms: const <String>['custom_os'],
          createResult: CreateEmulatorResult('', success: false, error: 'Custom SDK missing'),
        );
        await runEmulators(<String>[
          '--create',
          '--platform',
          'custom_os',
        ], emulatorManager: emulatorManager);

        expect(logger.statusText, contains('Failed to create emulator.'));
        expect(logger.statusText, contains('Custom SDK missing'));
        expect(
          logger.statusText,
          isNot(contains('https://developer.android.com/studio/run/managing-avds')),
        );
      });

      test('routes directly to --platform when multiple platforms exist', () async {
        final emulatorManager = FakeEmulatorManager(
          availableCreatePlatforms: const <String>['android', 'custom_os'],
          createResult: CreateEmulatorResult('sim_1', success: true),
        );
        await runEmulators(<String>[
          '--create',
          '--platform',
          'custom_os',
          '--name',
          'sim_1',
        ], emulatorManager: emulatorManager);

        expect(emulatorManager.lastCreatedPlatform, 'custom_os');
        expect(emulatorManager.lastCreatedName, 'sim_1');
        expect(logger.statusText, contains("Emulator 'sim_1' created successfully."));
      });

      test(
        'disambiguates multiple platforms across non-interactive and interactive terminals',
        () async {
          final emulatorManager = FakeEmulatorManager(
            availableCreatePlatforms: const <String>['android', 'custom_os'],
            createResult: CreateEmulatorResult('custom_sim_2', success: true),
          );

          await expectLater(
            () => runEmulators(
              <String>['--create'],
              emulatorManager: emulatorManager,
              terminal: _TestPromptTerminal(stdinHasTerminal: false),
            ),
            throwsToolExit(
              message:
                  'Multiple emulator creation platforms are available (android, custom_os). '
                  'Specify one using "--platform <platform>".',
            ),
          );

          await expectLater(
            () => runEmulators(
              <String>['--create'],
              emulatorManager: emulatorManager,
              terminal: _TestPromptTerminal(stdinHasTerminal: true, nextChoice: 'q'),
            ),
            throwsToolExit(),
          );
          expect(emulatorManager.lastCreatedPlatform, isNull);

          logger.clear();
          final interactiveTerminal = _TestPromptTerminal(stdinHasTerminal: true, nextChoice: '2');
          await runEmulators(
            <String>['--create'],
            emulatorManager: emulatorManager,
            terminal: interactiveTerminal,
          );

          expect(interactiveTerminal.usesTerminalUi, isTrue);
          expect(emulatorManager.lastCreatedPlatform, 'custom_os');
          expect(logger.statusText, contains('[1]: android'));
          expect(logger.statusText, contains('[2]: custom_os'));
          expect(
            logger.statusText,
            contains('To skip this prompt in the future, pass "--platform custom_os".'),
          );
          expect(logger.statusText, contains("Emulator 'custom_sim_2' created successfully."));
        },
      );
    });
  });
}

class _TestPromptTerminal extends FakeTerminal {
  _TestPromptTerminal({required super.stdinHasTerminal, this.nextChoice = '1'});

  final String nextChoice;

  @override
  Future<String> promptForCharInput(
    List<String> acceptedCharacters, {
    required Logger logger,
    String? prompt,
    int? defaultChoiceIndex,
    bool displayAcceptedCharacters = true,
  }) async {
    expect(acceptedCharacters, contains(nextChoice));
    return nextChoice;
  }
}

class _TestEmulatorsCommandContext extends TestFlutterCommandContext
    implements EmulatorsCommandContext {
  _TestEmulatorsCommandContext({
    required this.doctor,
    required this.emulatorManager,
    super.logger,
    super.platform,
    AnsiTerminal? terminal,
  }) : terminal = terminal ?? FakeTerminal();

  @override
  final Doctor doctor;

  @override
  final EmulatorManager emulatorManager;

  @override
  final AnsiTerminal terminal;
}

class _FakeDoctor extends Fake implements Doctor {
  _FakeDoctor({this.canListEmulators = true});

  final bool canListEmulators;

  @override
  List<Workflow> get workflows => <Workflow>[_FakeWorkflow(canListEmulators: canListEmulators)];
}

class _FakeWorkflow extends Fake implements Workflow {
  _FakeWorkflow({this.canListEmulators = true});

  @override
  final bool canListEmulators;
}

class _FakeEmulator extends Emulator {
  const _FakeEmulator(String id, this.name, this.manufacturer, {this.onLaunch}) : super(id, true);

  @override
  final String name;

  @override
  final String manufacturer;

  @override
  Category get category => Category.mobile;

  @override
  PlatformType get platformType => PlatformType.android;

  final void Function(bool coldBoot)? onLaunch;

  @override
  Future<void> launch({bool coldBoot = false}) async {
    onLaunch?.call(coldBoot);
  }
}
