// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:args/args.dart';

import '../base/common.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/terminal.dart';
import '../base/utils.dart';
import '../doctor.dart';
import '../doctor_validator.dart';
import '../emulator.dart';
import '../runner/flutter_command.dart';

const _platformOption = 'platform';

/// Dependencies required by [EmulatorsCommand].
abstract interface class EmulatorsCommandContext
    implements DoctorProvider, EmulatorManagerProvider, FlutterCommandContext, TerminalProvider {}

/// The `flutter emulators` command, which lists, launches, and creates emulators.
class EmulatorsCommand extends FlutterCommand<EmulatorsCommandContext> {
  EmulatorsCommand({required super.context, super.verboseHelp}) {
    argParser.addOption('launch', help: 'The full or partial ID of the emulator to launch.');
    argParser.addFlag(
      'cold',
      help:
          'Used with the "--launch" flag to cold boot the emulator instance '
          '(Android and supported tool extensions).',
      negatable: false,
    );
    argParser.addFlag(
      'create',
      help: 'Creates a new emulator (for example, an Android AVD or a tool extension emulator).',
      negatable: false,
    );
    argParser.addOption(
      'name',
      help: 'Used with the "--create" flag. Specifies a name for the emulator being created.',
    );
    argParser.addOption(
      _platformOption,
      help:
          'Used with the "--create" flag. Specifies the target platform for the emulator being '
          'created (for example, "android" or a tool extension platform identifier).',
    );
  }

  @override
  final name = 'emulators';

  @override
  final description = 'List, launch and create emulators.';

  @override
  final String category = FlutterCommandCategory.tools;

  @override
  final aliases = <String>['emulator'];

  @override
  Future<FlutterCommandResult> runCommand() async {
    final Platform platform = context.platform;
    final ArgResults argumentResults = argResults!;

    if (argumentResults.wasParsed(_platformOption) && !argumentResults.wasParsed('create')) {
      throwToolExit('The "--$_platformOption" option can only be used with "--create".');
    }

    final bool hasBuiltInEmulatorSources = context.doctor.workflows.any(
      (Workflow w) => w.canListEmulators,
    );
    if (!hasBuiltInEmulatorSources &&
        !await context.emulatorManager.hasExtensionEmulatorSources()) {
      throwToolExit(
        'Unable to find any emulator sources. Please ensure you have some\n'
        'Android AVD images ${platform.isMacOS ? 'or an iOS Simulator ' : ''}available.',
        exitCode: 1,
      );
    }
    if (argumentResults.wasParsed('launch')) {
      final bool coldBoot = argumentResults.wasParsed('cold');
      await _launchEmulator(stringArg('launch')!, coldBoot: coldBoot);
    } else if (argumentResults.wasParsed('create')) {
      await _createEmulator(
        name: stringArg('name'),
        platform: stringArg(_platformOption),
        hasBuiltInEmulatorSources: hasBuiltInEmulatorSources,
      );
    } else {
      final String? searchText = argumentResults.rest.firstOrNull;
      await _listEmulators(searchText);
    }

    return FlutterCommandResult.success();
  }

  Future<void> _launchEmulator(String id, {required bool coldBoot}) async {
    final Logger logger = context.logger;
    final List<Emulator> emulators = await context.emulatorManager.getEmulatorsMatching(id);

    if (emulators.isEmpty) {
      logger.printStatus("No emulator found that matches '$id'.");
    } else if (emulators.length > 1) {
      _printEmulatorList(emulators, "More than one emulator matches '$id':");
    } else {
      await emulators.first.launch(coldBoot: coldBoot);
    }
  }

  Future<void> _createEmulator({
    required bool hasBuiltInEmulatorSources,
    String? name,
    String? platform,
  }) async {
    final EmulatorsCommandContext(
      :EmulatorManager emulatorManager,
      :Logger logger,
      :AnsiTerminal terminal,
    ) = context;
    final String resolvedPlatform;
    if (platform != null) {
      if (platform.isEmpty) {
        throwToolExit('The "--$_platformOption" option must not be empty.');
      }
      if (platform != EmulatorManager.androidPlatform) {
        final List<String> availablePlatforms = await emulatorManager.getAvailableCreatePlatforms();
        if (!availablePlatforms.contains(platform)) {
          throwToolExit(EmulatorManager.unknownPlatformMessage(platform, availablePlatforms));
        }
      }
      resolvedPlatform = platform;
    } else {
      final List<String> availablePlatforms = await emulatorManager.getAvailableCreatePlatforms();
      switch (availablePlatforms) {
        case []:
          if (!hasBuiltInEmulatorSources) {
            throwToolExit('No emulator creation platforms are available.');
          }
          // Built-in Android omits itself from availablePlatforms when
          // avdmanager is missing (e.g. Android SDK without cmdline-tools).
          // Keep routing to Android when built-in workflows exist so users
          // without extensions still get the existing avdmanager error and
          // AVD setup links.
          resolvedPlatform = EmulatorManager.androidPlatform;
        case [final String singlePlatform]:
          resolvedPlatform = singlePlatform;
        default:
          if (!terminal.stdinHasTerminal) {
            throwToolExit(
              'Multiple emulator creation platforms are available '
              '(${availablePlatforms.join(', ')}). '
              'Specify one using "--$_platformOption <platform>".',
            );
          }
          resolvedPlatform = await _promptForPlatform(
            availablePlatforms,
            logger: logger,
            terminal: terminal,
          );
      }
    }

    final CreateEmulatorResult createResult = await emulatorManager.createEmulator(
      name: name,
      platform: resolvedPlatform,
    );

    if (createResult.success) {
      logger.printStatus("Emulator '${createResult.emulatorName}' created successfully.");
    } else {
      if (createResult.emulatorName.isEmpty) {
        logger.printStatus('Failed to create emulator.\n');
      } else {
        logger.printStatus("Failed to create emulator '${createResult.emulatorName}'.\n");
      }
      final String? error = createResult.error;
      if (error != null && error.trim().isNotEmpty) {
        logger.printStatus(error.trim());
      }
      if (resolvedPlatform == EmulatorManager.androidPlatform) {
        _printAdditionalInfo();
      }
    }
  }

  Future<String> _promptForPlatform(
    List<String> platforms, {
    required Logger logger,
    required AnsiTerminal terminal,
  }) async {
    logger.printStatus('Multiple emulator creation platforms are available:');
    final int? choice = await terminal.promptForNumberedChoice(logger: logger, options: platforms);
    if (choice == null) {
      throwToolExit('');
    }
    final String selected = platforms[choice];
    logger.printStatus('To skip this prompt in the future, pass "--$_platformOption $selected".');
    return selected;
  }

  Future<void> _listEmulators(String? searchText) async {
    final Logger logger = context.logger;
    final List<Emulator> emulators = searchText == null
        ? await context.emulatorManager.getAllAvailableEmulators()
        : await context.emulatorManager.getEmulatorsMatching(searchText);

    if (emulators.isEmpty) {
      logger.printStatus('No emulators available.');
      _printAdditionalInfo(showCreateInstruction: true);
    } else {
      _printEmulatorList(
        emulators,
        '${emulators.length} available ${pluralize('emulator', emulators.length)}:',
      );
    }
  }

  void _printEmulatorList(List<Emulator> emulators, String message) {
    final Logger logger = context.logger;
    logger.printStatus('$message\n');
    Emulator.printEmulators(emulators, logger);
    _printAdditionalInfo(showCreateInstruction: true, showRunInstruction: true);
  }

  void _printAdditionalInfo({bool showRunInstruction = false, bool showCreateInstruction = false}) {
    final Logger logger = context.logger;
    logger.printStatus('');
    if (showRunInstruction) {
      logger.printStatus("To run an emulator, run 'flutter emulators --launch <emulator id>'.");
    }
    if (showCreateInstruction) {
      logger.printStatus(
        "To create a new emulator, run 'flutter emulators --create [--name xyz]'.",
      );
    }

    if (showRunInstruction || showCreateInstruction) {
      logger.printStatus('');
    }
    // TODO(dantup): Update this link to flutter.dev if/when we have a better page.
    // That page can then link out to these places if required.
    logger.printStatus(
      'You can find more information on managing emulators at the links below:\n'
      '  https://developer.android.com/studio/run/managing-avds\n'
      '  https://developer.android.com/studio/command-line/avdmanager',
    );
  }
}
