// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';

import '../android/android_sdk.dart';
import '../android/android_workflow.dart';
import '../android/java.dart';
import '../base/common.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/user_messages.dart';
import '../doctor.dart';
import '../experimental/extension_manager.dart';
import '../runner/flutter_command.dart';

/// Dependencies required by [DoctorCommand].
abstract interface class DoctorCommandContext
    implements
        AndroidSdkLocatorProvider,
        DoctorProvider,
        ExtensionManagerProvider,
        FlutterCommandContext,
        JavaLocatorProvider,
        ProcessManagerProvider {}

/// The `flutter doctor` command, which displays diagnostic information about the
/// installed developer environment and tooling.
class DoctorCommand extends FlutterCommand<DoctorCommandContext> {
  DoctorCommand({required super.context, this.verbose = false}) {
    argParser.addFlag(
      'android-licenses',
      negatable: false,
      help:
          'Check or accept Android SDK licenses (runs sdkmanager on cmdline-tools '
          '< 23; Android CLI accepts licenses when installing packages).',
    );
    argParser.addOption(
      'check-for-remote-artifacts',
      hide: !verbose,
      help:
          'Used to determine if Flutter engine artifacts for all platforms '
          'are available for download.',
      valueHelp: 'engine revision git hash',
    );
  }

  final bool verbose;

  @override
  final name = 'doctor';

  @override
  final description = 'Show information about the installed tooling.';

  @override
  final String category = FlutterCommandCategory.sdk;

  @override
  Future<FlutterCommandResult> runCommand() async {
    if (argResults?.wasParsed('check-for-remote-artifacts') ?? false) {
      final String engineRevision = stringArg('check-for-remote-artifacts')!;
      if (engineRevision.startsWith(RegExp(r'[a-f0-9]{1,40}'))) {
        final bool success = await context.doctor.checkRemoteArtifacts(engineRevision);
        if (success) {
          throwToolExit(
            'Artifacts for engine $engineRevision are missing or are '
            'not yet available.',
            exitCode: 1,
          );
        }
      } else {
        throwToolExit(
          'Remote artifact revision $engineRevision is not a valid '
          'git hash.',
        );
      }
    }
    final bool androidLicenses = boolArg('android-licenses');
    AndroidLicenseValidator? androidLicenseValidator;
    if (androidLicenses) {
      final DoctorCommandContext(
        :AndroidSdkLocator androidSdkLocator,
        :JavaLocator javaLocator,
        :Logger logger,
        :Platform platform,
        :ProcessManager processManager,
        :Stdio stdio,
        :UserMessages userMessages,
      ) = context;
      androidLicenseValidator = AndroidLicenseValidator(
        androidSdk: androidSdkLocator.androidSdk,
        java: javaLocator.java,
        logger: logger,
        platform: platform,
        processManager: processManager,
        stdio: stdio,
        userMessages: userMessages,
      );
    }
    final bool success = await context.doctor.diagnose(
      androidLicenses: androidLicenses,
      verbose: verbose,
      androidLicenseValidator: androidLicenseValidator,
      extensionManager: context.extensionManager,
    );
    return FlutterCommandResult(success ? ExitStatus.success : ExitStatus.warning);
  }
}
