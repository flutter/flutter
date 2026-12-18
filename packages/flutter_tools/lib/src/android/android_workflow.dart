// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:flutter_tools_core/flutter_tools_core.dart';
import 'package:process/process.dart';

import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/user_messages.dart';
import '../base/version.dart';
import '../convert.dart';
import '../doctor_validator.dart';
import '../features.dart';
import 'android_cli.dart';
import 'android_sdk.dart';
import 'gradle_utils.dart' as gradle_utils;
import 'java.dart';

enum LicensesAccepted { none, some, all, unknown }

class AndroidWorkflow implements Workflow {
  AndroidWorkflow({required this._androidSdkBuilder, required this._featureFlags});

  final AndroidSdk? Function() _androidSdkBuilder;
  late final AndroidSdk? _androidSdk = _androidSdkBuilder();
  final FeatureFlags _featureFlags;

  @override
  bool get appliesToHostPlatform => _featureFlags.isAndroidEnabled;

  @override
  bool get canListDevices =>
      appliesToHostPlatform && _androidSdk != null && _androidSdk.adbPath != null;

  @override
  bool get canLaunchDevices =>
      appliesToHostPlatform &&
      _androidSdk != null &&
      _androidSdk.adbPath != null &&
      _androidSdk.validateSdkWellFormed().isEmpty;

  @override
  bool get canListEmulators => canListDevices && _androidSdk?.emulatorPath != null;
}

Future<String?> getEmulatorVersion(AndroidSdk androidSdk, ProcessManager processManager) async {
  try {
    if (!processManager.canRun(androidSdk.emulatorPath)) {
      return null;
    }

    final ProcessResult result = await processManager.run(<Object>[
      androidSdk.emulatorPath!,
      '-version',
    ]);

    if (result.exitCode != 0) {
      return null;
    }

    final String output = result.stdout.toString().trim();

    final String versionLine = output
        .split('\n')
        .firstWhere((String line) => line.contains('Android emulator version'), orElse: () => '');

    if (versionLine.isNotEmpty) {
      final regex = RegExp(r'Android emulator version\s+(.*)');
      final Match? match = regex.firstMatch(versionLine);
      if (match != null && match.groupCount >= 1) {
        return match.group(1)?.trim();
      } else {
        return null;
      }
    } else {
      return null;
    }
  } on Exception catch (_) {
    return null;
  } on Error catch (_) {
    return null;
  }
}

/// A validator that checks if the Android SDK and Java SDK are available and
/// installed correctly.
///
/// Android development requires the Android SDK, and at least one Java SDK. While
/// newer Java compilers can be used to compile the Java application code, the SDK
/// tools themselves required JDK 1.8. This older JDK is normally bundled with
/// Android Studio.
class AndroidValidator extends DoctorValidator {
  AndroidValidator({
    required this._java,
    required this._androidSdk,
    required this._logger,
    required this._platform,
    required this._userMessages,
    required this._processManager,
    required this._osUtils,
  }) : super('Android toolchain - develop for Android devices');

  final Java? _java;
  final AndroidSdk? _androidSdk;
  final Logger _logger;
  final Platform _platform;
  final UserMessages _userMessages;
  final ProcessManager _processManager;
  final OperatingSystemUtils _osUtils;

  @override
  String get slowWarning => '${_task ?? 'This'} is taking a long time...';
  String? _task;

  String androidCantRunJavaBinary(String javaBinary) =>
      'Cannot execute $javaBinary to determine the version';

  String get androidUnknownJavaVersion => 'Could not determine java version';

  String androidJavaVersion(String javaVersion) => 'Java version $javaVersion';
  String androidJavaMinimumVersion(String javaVersion) =>
      'Java version $javaVersion is older than the minimum recommended version of ${gradle_utils.warnJavaMinVersionAndroid}';

  String get _androidMissingJdk =>
      'No Java Development Kit (JDK) found; You must have the environment '
      'variable JAVA_HOME set and the java binary in your PATH. '
      'You can download the JDK from https://www.oracle.com/technetwork/java/javase/downloads/.';

  /// Returns false if we cannot determine the Java version or if the version
  /// is older that the minimum allowed version.
  Future<bool> _checkJavaVersion(List<ValidationMessage> messages) async {
    _task = 'Checking Java status';
    try {
      if (_java?.binaryPath == null) {
        messages.add(ValidationMessage.error(_androidMissingJdk));
        return false;
      }
      messages.add(
        ValidationMessage(_androidJdkLocationMessage(_java!.binaryPath, _java.javaSource)),
      );
      if (!_java.canRun()) {
        messages.add(ValidationMessage.error(androidCantRunJavaBinary(_java.binaryPath)));
        return false;
      }
      Version? javaVersion;
      try {
        javaVersion = _java.version;
      } on Exception catch (error) {
        _logger.printTrace(error.toString());
      }
      if (javaVersion == null) {
        // Could not determine the java version.
        messages.add(ValidationMessage.error(androidUnknownJavaVersion));
        return false;
      }
      // Should this be modified to be evaluated based on gradle version used?
      if (javaVersion < gradle_utils.errorJavaMinVersionAndroid) {
        messages.add(ValidationMessage.error(androidJavaMinimumVersion(javaVersion.toString())));
        return false;
      }
      if (javaVersion < gradle_utils.warnJavaMinVersionAndroid) {
        messages.add(ValidationMessage.hint(androidJavaMinimumVersion(javaVersion.toString())));
        return true;
      }
      messages.add(ValidationMessage(androidJavaVersion(javaVersion.toString())));
      return true;
    } finally {
      _task = null;
    }
  }

  String _androidSdkLocation(String directory) => 'Android SDK at $directory';

  String _androidSdkPlatformToolsVersion(String platform, String tools) =>
      'Platform $platform, build-tools $tools';

  @override
  Future<ValidationResult> validateImpl() async {
    final messages = <ValidationMessage>[];
    final AndroidSdk? androidSdk = _androidSdk;
    if (androidSdk == null) {
      // No Android SDK found.
      if (_platform.environment.containsKey(kAndroidHome)) {
        final String androidHomeDir = _platform.environment[kAndroidHome]!;
        messages.add(
          ValidationMessage.error(_userMessages.androidBadSdkDir(kAndroidHome, androidHomeDir)),
        );
      } else {
        // Instruct user to set [kAndroidSdkRoot] and not deprecated [kAndroidHome]
        // See https://github.com/flutter/flutter/issues/39301
        messages.add(
          ValidationMessage.error(_userMessages.androidMissingSdkInstructions(_platform)),
        );
      }
      return ValidationResult(ValidationType.missing, messages);
    }

    messages.add(ValidationMessage(_androidSdkLocation(androidSdk.directory.path)));
    messages.add(
      ValidationMessage(
        'Emulator version ${await getEmulatorVersion(androidSdk, _processManager) ?? 'unknown'}',
      ),
    );

    _task = 'Validating Android SDK command line tools are available';
    if (!androidSdk.cmdlineToolsAvailable) {
      messages.add(
        const ValidationMessage.error(
          'cmdline-tools component is missing.\n'
          'Try installing or updating Android Studio.\n'
          'Alternatively, download the tools from https://developer.android.com/studio#command-line-tools-only '
          'and make sure to set the ANDROID_HOME environment variable.\n'
          'See https://developer.android.com/studio/command-line for more details.',
        ),
      );
      return ValidationResult(ValidationType.missing, messages);
    }

    _task = 'Validating Android SDK licenses';
    if (androidSdk.licensesAvailable && !androidSdk.platformToolsAvailable) {
      messages.add(ValidationMessage.hint(_userMessages.androidSdkLicenseOnly(kAndroidHome)));
      return ValidationResult(ValidationType.partial, messages);
    }

    String? sdkVersionText;
    final AndroidSdkVersion? androidSdkLatestVersion = androidSdk.latestVersion;
    if (androidSdkLatestVersion != null) {
      if (androidSdkLatestVersion.sdkLevel < gradle_utils.compileSdkVersionInt ||
          androidSdkLatestVersion.buildToolsVersion < gradle_utils.minBuildToolsVersion) {
        messages.add(
          ValidationMessage.error(
            _userMessages.androidSdkBuildToolsOutdated(
              gradle_utils.compileSdkVersionInt,
              gradle_utils.minBuildToolsVersion.toString(),
              _platform,
            ),
          ),
        );
        return ValidationResult(ValidationType.missing, messages);
      }
      sdkVersionText = _userMessages.androidStatusInfo(
        androidSdkLatestVersion.buildToolsVersionName,
      );

      messages.add(
        ValidationMessage(
          _androidSdkPlatformToolsVersion(
            androidSdkLatestVersion.platformName,
            androidSdkLatestVersion.buildToolsVersionName,
          ),
        ),
      );
    } else {
      messages.add(ValidationMessage.error(_userMessages.androidMissingSdkInstructions(_platform)));
    }

    if (_platform.environment.containsKey(kAndroidHome)) {
      final String androidHomeDir = _platform.environment[kAndroidHome]!;
      messages.add(ValidationMessage('$kAndroidHome = $androidHomeDir'));
    }
    if (_platform.environment.containsKey(kAndroidSdkRoot)) {
      final String androidSdkRoot = _platform.environment[kAndroidSdkRoot]!;
      messages.add(ValidationMessage('$kAndroidSdkRoot = $androidSdkRoot'));
    }

    _task = 'Validating Android SDK';
    final List<String> validationResult = androidSdk.validateSdkWellFormed();

    if (validationResult.isNotEmpty) {
      // Android SDK is not functional.
      messages.addAll(
        validationResult.map<ValidationMessage>((String message) {
          return ValidationMessage.error(message);
        }),
      );
      messages.add(ValidationMessage(_userMessages.androidSdkInstallHelp(_platform)));
      return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
    }

    _task = 'Checking for multiple ADB binaries';
    final List<File> adbCandidates = _osUtils.whichAll('adb');
    final String? sdkAdbPath = androidSdk.adbPath;
    final uniqueAdbPaths = <String>{};

    void addAdbPath(String path, FileSystem fs) {
      try {
        uniqueAdbPaths.add(fs.file(path).resolveSymbolicLinksSync());
      } on Exception catch (_) {
        uniqueAdbPaths.add(path);
      }
    }

    if (sdkAdbPath != null) {
      addAdbPath(sdkAdbPath, androidSdk.directory.fileSystem);
    }
    for (final adbFile in adbCandidates) {
      addAdbPath(adbFile.path, adbFile.fileSystem);
    }

    if (uniqueAdbPaths.length > 1) {
      final warningMessage = StringBuffer(
        'Multiple adb binaries found. This can cause conflicts '
        'and device detection issues:\n',
      );
      for (final adbPath in uniqueAdbPaths) {
        warningMessage.write('  - $adbPath\n');
      }
      messages.add(ValidationMessage.hint(warningMessage.toString().trim()));
    }

    _task = 'Finding Java binary';

    // Check JDK version.
    if (!await _checkJavaVersion(messages)) {
      return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
    }

    // Success.
    return ValidationResult(ValidationType.success, messages, statusInfo: sdkVersionText);
  }
}

/// A subvalidator that checks if the licenses within the detected Android
/// SDK have been accepted.
class AndroidLicenseValidator extends DoctorValidator {
  AndroidLicenseValidator({
    required this._java,
    required this._androidSdk,
    required this._platform,
    required this._processManager,
    required this._logger,
    required this._stdio,
    required this._userMessages,
  }) : super('Android license subvalidator');

  final Java? _java;
  final AndroidSdk? _androidSdk;
  final Stdio _stdio;
  final Platform _platform;
  final ProcessManager _processManager;
  final Logger _logger;
  final UserMessages _userMessages;

  @override
  String get slowWarning => 'Checking Android licenses is taking an unexpectedly long time...';

  String get _androidLicensesAll => 'All Android licenses accepted.';

  String get _androidLicensesSome =>
      'Some Android licenses not accepted. To resolve this, run: flutter doctor --android-licenses';

  String get _androidLicensesNone =>
      'Android licenses not accepted. To resolve this, run: flutter doctor --android-licenses';

  String get _androidSdkShort => 'Unable to locate Android SDK.';

  static const String _androidCliPresentDoctorMessage =
      'Android SDK base license file found (Android CLI accepts licenses automatically when installing packages).';

  static const String _androidCliMissingDoctorMessage =
      'Android SDK base license file (licenses/android-sdk-license) is missing or empty.\n'
      'The Android CLI does not have a `--licenses` command; it accepts licenses automatically '
      'when installing a package. Accept licenses in Android Studio, or run '
      '`flutter doctor --android-licenses` to view the exact Android CLI install command.';

  static const String _androidCliUnreadablePiiStrippedMessage =
      'Unable to read Android SDK license file. Check directory and file permissions and try again.';

  static const String _androidCliInvalidLayoutPiiStrippedMessage =
      'Android SDK licenses directory or base license file has an unexpected file type. '
      'Remove or fix the conflicting path and try again.';

  String _androidCliUnreadableMessage(AndroidSdk androidSdk, String? error) {
    final String licensesPath = androidSdk.directory.childDirectory('licenses').path;
    final suffix = error != null && error.isNotEmpty ? ': $error' : '.';
    return 'Unable to read Android SDK license file under "$licensesPath"$suffix\n'
        'Check directory and file permissions and try again.';
  }

  String _androidCliInvalidLayoutMessage(AndroidSdk androidSdk, String? error) {
    final String licensesPath = androidSdk.directory.childDirectory('licenses').path;
    final String detail = error != null && error.isNotEmpty
        ? error
        : 'Unexpected file type under "$licensesPath".';
    return 'Android SDK licenses path has an invalid file layout: $detail\n'
        'Remove or fix the conflicting path and try again.';
  }

  String _androidCliUnusableMessage(String path, AndroidCliUnusableReason reason) {
    return switch (reason) {
      AndroidCliUnusableReason.notExecutable =>
        'Android CLI was found at "$path", but is not executable.\n'
            'Check its file permissions or reinstall the Android SDK command-line tools.',
      AndroidCliUnusableReason.incompleteInstallation =>
        'Android SDK command-line tools at "$path" appear to be incomplete '
            '(missing a runnable Android CLI executable).\n'
            'Reinstall the Android SDK command-line tools.',
    };
  }

  String _androidCliUnusablePiiStrippedMessage(AndroidCliUnusableReason reason) {
    return switch (reason) {
      AndroidCliUnusableReason.notExecutable =>
        'Android CLI was found, but is not executable. '
            'Check file permissions or reinstall the Android SDK command-line tools.',
      AndroidCliUnusableReason.incompleteInstallation =>
        'Android SDK command-line tools appear to be incomplete '
            '(missing a runnable Android CLI executable). '
            'Reinstall the Android SDK command-line tools.',
    };
  }

  AndroidSdkTool? _resolveRunnableSdkTool(AndroidSdk sdk) => switch (sdk.resolveSdkTool()) {
    AndroidCliTool(:final AndroidCli cli)
        when !AndroidCli.canRunSafely(_processManager, cli.executablePath, logger: _logger) =>
      UnusableAndroidCliTool(cli.executablePath, AndroidCliUnusableReason.notExecutable),
    LegacySdkManagerTool(:final String path)
        when !AndroidCli.canRunSafely(_processManager, path, logger: _logger) =>
      null,
    final AndroidSdkTool? tool => tool,
  };

  _LegacySdkManagerLicenseBackend _createLegacyBackend(AndroidSdk sdk, String sdkManagerPath) {
    return _LegacySdkManagerLicenseBackend(
      sdkManagerPath: sdkManagerPath,
      androidSdk: sdk,
      java: _java,
      logger: _logger,
      platform: _platform,
      processManager: _processManager,
      stdio: _stdio,
      userMessages: _userMessages,
    );
  }

  void _printInstallExample(AndroidCli cli, String sdkRoot, {required bool isError}) {
    final void Function(String message, {bool? wrap}) emit = isError
        ? (String message, {bool? wrap}) => _logger.printError(message, wrap: wrap)
        : (String message, {bool? wrap}) => _logger.printStatus(message, wrap: wrap);
    if (_platform.isWindows) {
      emit('  # PowerShell:');
    }
    emit('  ${cli.formatInstallExample(sdkRoot: sdkRoot, platform: _platform)}', wrap: false);
  }

  @override
  Future<ValidationResult> validateImpl() async {
    final messages = <ValidationMessage>[];

    // Match pre-existing early termination behavior
    if (_androidSdk == null ||
        _androidSdk.latestVersion == null ||
        _androidSdk.validateSdkWellFormed().isNotEmpty ||
        !await _checkJavaVersionNoOutput()) {
      return ValidationResult(ValidationType.missing, messages);
    }

    final String sdkVersionText = _userMessages.androidStatusInfo(
      _androidSdk.latestVersion!.buildToolsVersionName,
    );

    // Check for licenses.
    switch (_resolveRunnableSdkTool(_androidSdk)) {
      case AndroidCliTool():
        final ({AndroidBaseLicenseStatus status, String? error}) result =
            AndroidCli.checkBaseLicense(_androidSdk.directory, logger: _logger);
        switch (result.status) {
          case AndroidBaseLicenseStatus.present:
            messages.add(const ValidationMessage(_androidCliPresentDoctorMessage));
            return ValidationResult(ValidationType.success, messages, statusInfo: sdkVersionText);
          case AndroidBaseLicenseStatus.missing:
            messages.add(const ValidationMessage.error(_androidCliMissingDoctorMessage));
            return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
          case AndroidBaseLicenseStatus.unreadable:
            messages.add(
              ValidationMessage.error(
                _androidCliUnreadableMessage(_androidSdk, result.error),
                piiStrippedMessage: _androidCliUnreadablePiiStrippedMessage,
              ),
            );
            return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
          case AndroidBaseLicenseStatus.invalidLayout:
            messages.add(
              ValidationMessage.error(
                _androidCliInvalidLayoutMessage(_androidSdk, result.error),
                piiStrippedMessage: _androidCliInvalidLayoutPiiStrippedMessage,
              ),
            );
            return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
        }
      case UnusableAndroidCliTool(:final String path, :final AndroidCliUnusableReason reason):
        messages.add(
          ValidationMessage.error(
            _androidCliUnusableMessage(path, reason),
            piiStrippedMessage: _androidCliUnusablePiiStrippedMessage(reason),
          ),
        );
        return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
      case LegacySdkManagerTool(:final String path):
        switch (await _createLegacyBackend(_androidSdk, path).checkAccepted()) {
          case LicensesAccepted.all:
            messages.add(ValidationMessage(_androidLicensesAll));
            return ValidationResult(ValidationType.success, messages, statusInfo: sdkVersionText);
          case LicensesAccepted.some:
            messages.add(ValidationMessage.hint(_androidLicensesSome));
            return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
          case LicensesAccepted.none:
            messages.add(ValidationMessage.error(_androidLicensesNone));
            return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
          case LicensesAccepted.unknown:
            messages.add(ValidationMessage.error(_userMessages.androidLicensesUnknown(_platform)));
            return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
        }
      case null:
        messages.add(ValidationMessage.error(_userMessages.androidLicensesUnknown(_platform)));
        return ValidationResult(ValidationType.partial, messages, statusInfo: sdkVersionText);
    }
  }

  Future<bool> _checkJavaVersionNoOutput() async {
    final String? javaBinary = _java?.binaryPath;

    if (javaBinary == null) {
      return false;
    }
    if (!_processManager.canRun(javaBinary)) {
      return false;
    }
    String? javaVersion;
    try {
      final ProcessResult result = await _processManager.run(<String>[javaBinary, '-version']);
      if (result.exitCode == 0) {
        final List<String> versionLines = (result.stderr as String).split('\n');
        javaVersion = versionLines.length >= 2 ? versionLines[1] : versionLines[0];
      }
    } on Exception catch (error) {
      _logger.printTrace(error.toString());
    }
    if (javaVersion == null) {
      // Could not determine the java version.
      return false;
    }
    return true;
  }

  Future<LicensesAccepted> get licensesAccepted async {
    final AndroidSdk? androidSdk = _androidSdk;
    if (androidSdk == null) {
      return LicensesAccepted.unknown;
    }
    return switch (_resolveRunnableSdkTool(androidSdk)) {
      AndroidCliTool() => _baseLicenseStatusToAccepted(
        AndroidCli.checkBaseLicense(androidSdk.directory, logger: _logger).status,
      ),
      LegacySdkManagerTool(:final String path) => _createLegacyBackend(
        androidSdk,
        path,
      ).checkAccepted(),
      UnusableAndroidCliTool() || null => LicensesAccepted.unknown,
    };
  }

  /// Run the Android SDK manager tool in order to accept SDK licenses, or
  /// report license status and recovery commands when using the Android CLI.
  Future<bool> runLicenseManager() async {
    final AndroidSdk? androidSdk = _androidSdk;
    if (androidSdk == null) {
      _logger.printStatus(_androidSdkShort);
      return false;
    }

    switch (_resolveRunnableSdkTool(androidSdk)) {
      case AndroidCliTool(:final AndroidCli cli):
        final ({AndroidBaseLicenseStatus status, String? error}) result =
            AndroidCli.checkBaseLicense(androidSdk.directory, logger: _logger);
        switch (result.status) {
          case AndroidBaseLicenseStatus.present:
            final String? sdkRoot = AndroidCli.tryNormalizeExistingSdkRoot(
              androidSdk.directory,
              logger: _logger,
            );
            const baseMessage =
                'Found the Android SDK base license file (licenses/android-sdk-license).\n'
                'The Android CLI accepts SDK licenses automatically when installing packages, '
                'so no separate `--licenses` step is needed.\n\n'
                'Flutter cannot verify from disk alone that every package license hash is '
                'current. If Gradle reports an unaccepted license for a specific component '
                "(such as a preview or add-on package), install it via Android Studio's SDK "
                'Manager or the Android CLI';
            if (sdkRoot != null) {
              _logger.printStatus(
                '$baseMessage (replace `platform-tools` with the missing component; running this '
                'may install or upgrade that package and outdated SDK dependencies):',
              );
              _printInstallExample(cli, sdkRoot, isError: false);
            } else {
              _logger.printStatus(
                '$baseMessage.\n'
                '(The SDK directory path could not be resolved to render a sample command.)',
              );
            }
            return true;
          case AndroidBaseLicenseStatus.missing:
            final String? sdkRoot = AndroidCli.tryNormalizeExistingSdkRoot(
              androidSdk.directory,
              logger: _logger,
            );
            if (sdkRoot == null) {
              throwToolExit(
                'Unable to resolve the Android SDK directory path. '
                'Check symbolic links in the SDK path and try again.',
              );
            }
            final shellHint = _platform.isWindows ? ' (PowerShell)' : '';
            _logger.printError(
              'Android SDK base license file (licenses/android-sdk-license) is missing or empty.\n'
              'The Android CLI does not have a `--licenses` command; it accepts SDK licenses '
              'automatically when installing a package.\n\n'
              "Accept licenses in Android Studio's SDK Manager, or install a package with the "
              'Android CLI$shellHint (running this may install or upgrade the named package and '
              'outdated SDK dependencies; replace `platform-tools` with the required component '
              'if needed):',
            );
            _printInstallExample(cli, sdkRoot, isError: true);
            throwToolExit('Android SDK base license file is missing or empty.');
          case AndroidBaseLicenseStatus.unreadable:
            _logger.printError(_androidCliUnreadableMessage(androidSdk, result.error));
            throwToolExit('Unable to read Android SDK license file.');
          case AndroidBaseLicenseStatus.invalidLayout:
            _logger.printError(_androidCliInvalidLayoutMessage(androidSdk, result.error));
            throwToolExit('Android SDK licenses path has an invalid file layout.');
        }
      case UnusableAndroidCliTool(:final String path, :final AndroidCliUnusableReason reason):
        _logger.printError(_androidCliUnusableMessage(path, reason));
        throwToolExit('Android CLI is not usable.');
      case LegacySdkManagerTool(:final String path):
        return _createLegacyBackend(androidSdk, path).runLicenseManager();
      case null:
        throwToolExit(
          'Neither the Android CLI nor Android sdkmanager was found. Update to the latest '
          'Android SDK and ensure that the cmdline-tools are installed to resolve this.',
        );
    }
  }
}

LicensesAccepted _baseLicenseStatusToAccepted(AndroidBaseLicenseStatus status) => switch (status) {
  AndroidBaseLicenseStatus.present => LicensesAccepted.all,
  AndroidBaseLicenseStatus.missing => LicensesAccepted.none,
  AndroidBaseLicenseStatus.unreadable ||
  AndroidBaseLicenseStatus.invalidLayout => LicensesAccepted.unknown,
};

// Legacy cmdline-tools < 23 sdkmanager license parsing.
// Remove everything below through the end of `_LegacySdkManagerLicenseBackend`
// (stopping before `_androidJdkLocationMessage`) once the minimum supported
// cmdline-tools version is >= 23.
final _licenseCounts = RegExp(r'(\d+) of (\d+) SDK package licenses? not accepted.');
final _licenseNotAccepted = RegExp(r'licenses? not accepted', caseSensitive: false);
final _licenseAccepted = RegExp(r'All SDK package licenses accepted.');
final _licensesNoLongerNeeded = RegExp(
  r'--licenses option is no longer needed',
  caseSensitive: false,
);

final class _LineCallbackSink implements Sink<String> {
  _LineCallbackSink(this._onLine);

  final void Function(String line) _onLine;

  @override
  void add(String data) => _onLine(data);

  @override
  void close() {}
}

final class _LegacySdkManagerLicenseBackend {
  _LegacySdkManagerLicenseBackend({
    required this._sdkManagerPath,
    required this._androidSdk,
    required this._java,
    required this._logger,
    required this._platform,
    required this._processManager,
    required this._stdio,
    required this._userMessages,
  });

  final String _sdkManagerPath;
  final AndroidSdk _androidSdk;
  final Java? _java;
  final Logger _logger;
  final Platform _platform;
  final ProcessManager _processManager;
  final Stdio _stdio;
  final UserMessages _userMessages;

  Future<LicensesAccepted> checkAccepted() async {
    LicensesAccepted? status;
    var sawNewCliLicensesMessage = false;

    void handleLine(String line) {
      if (_licenseCounts.hasMatch(line)) {
        final Match? match = _licenseCounts.firstMatch(line);
        if (match?.group(1) != match?.group(2)) {
          status = LicensesAccepted.some;
        } else {
          status = LicensesAccepted.none;
        }
      } else if (_licenseNotAccepted.hasMatch(line)) {
        // The _licenseNotAccepted pattern is trying to match the same line as
        // _licenseCounts, but is more general. In case the format changes, a
        // more general match may keep doctor mostly working.
        status = LicensesAccepted.none;
      } else if (_licenseAccepted.hasMatch(line)) {
        status ??= LicensesAccepted.all;
      } else if (_licensesNoLongerNeeded.hasMatch(line)) {
        sawNewCliLicensesMessage = true;
      }
    }

    try {
      final Process process = await _processManager.start(<String>[
        _sdkManagerPath,
        '--licenses',
      ], environment: _java?.environment);
      await ProcessUtils.writelnToStdinUnsafe(stdin: process.stdin, line: 'n');
      // We expect logcat streams to occasionally contain invalid utf-8,
      // see: https://github.com/flutter/flutter/pull/8864.
      final Future<void> output = process.stdout
          .transform<String>(const Utf8Decoder(reportErrors: false))
          .transform<String>(const LineSplitter())
          .listen(handleLine)
          .asFuture<void>();
      final Future<void> errors = process.stderr
          .transform<String>(const Utf8Decoder(reportErrors: false))
          .transform<String>(const LineSplitter())
          .listen(handleLine)
          .asFuture<void>();
      await Future.wait<void>(<Future<void>>[output, errors]);
      if (status != null) {
        return status!;
      }
      if (sawNewCliLicensesMessage) {
        return _baseLicenseStatusToAccepted(
          AndroidCli.checkBaseLicense(_androidSdk.directory, logger: _logger).status,
        );
      }
      return LicensesAccepted.unknown;
    } on IOException catch (e) {
      _logger.printTrace('Failed to run Android sdk manager: $e');
      return LicensesAccepted.unknown;
    }
  }

  Future<bool> runLicenseManager() async {
    try {
      final Process process = await _processManager.start(<String>[
        _sdkManagerPath,
        '--licenses',
      ], environment: _java?.environment);

      // The real stdin will never finish streaming. Pipe until the child process
      // finishes.
      unawaited(
        process.stdin
            .addStream(_stdio.stdin)
            // If the process exits unexpectedly with an error, that will be
            // handled by the caller.
            .then(
              (Object? socket) => socket,
              onError: (dynamic err, StackTrace stack) {
                _logger.printTrace('Echoing stdin to the licenses subprocess failed:');
                _logger.printTrace('$err\n$stack');
              },
            ),
      );

      final stderrLines = <String>[];
      var sawShimLicensesMessage = false;
      var outputScanIncomplete = false;

      void handleLine(String line, {required bool isStderr}) {
        if (isStderr) {
          stderrLines.add(line);
        }
        if (_licensesNoLongerNeeded.hasMatch(line)) {
          sawShimLicensesMessage = true;
        }
      }

      Stream<List<int>> teeStream(Stream<List<int>> source, {required bool isStderr}) {
        final Sink<List<int>> byteSink = const Utf8Decoder(reportErrors: false)
            .startChunkedConversion(
              const LineSplitter().startChunkedConversion(
                _LineCallbackSink((String line) => handleLine(line, isStderr: isStderr)),
              ),
            );
        var byteSinkClosed = false;
        void closeByteSink() {
          if (!byteSinkClosed) {
            byteSinkClosed = true;
            byteSink.close();
          }
        }

        return source.transform(
          StreamTransformer<List<int>, List<int>>.fromHandlers(
            handleData: (List<int> data, EventSink<List<int>> sink) {
              // Forward raw chunks immediately so unterminated prompts remain visible.
              sink.add(data);
              if (!byteSinkClosed) {
                byteSink.add(data);
              }
            },
            handleError: (Object error, StackTrace stackTrace, EventSink<List<int>> sink) {
              closeByteSink();
              sink.addError(error, stackTrace);
            },
            handleDone: (EventSink<List<int>> sink) {
              try {
                closeByteSink();
              } finally {
                sink.close();
              }
            },
          ),
        );
      }

      // Wait for stdout and stderr to be fully processed, because process.exitCode
      // may complete first.
      try {
        await Future.wait<void>(<Future<void>>[
          _stdio.addStdoutStream(teeStream(process.stdout, isStderr: false)),
          _stdio.addStderrStream(teeStream(process.stderr, isStderr: true)),
        ]);
      } on Exception catch (err, stack) {
        outputScanIncomplete = true;
        _logger.printTrace('Echoing stdout or stderr from the license subprocess failed:');
        _logger.printTrace('$err\n$stack');
      }

      final int exitCode = await process.exitCode;
      if (exitCode != 0) {
        throwToolExit(_messageForSdkManagerError(stderrLines, exitCode));
      }
      if (sawShimLicensesMessage) {
        final ({AndroidBaseLicenseStatus status, String? error}) result =
            AndroidCli.checkBaseLicense(_androidSdk.directory, logger: _logger);
        switch (result.status) {
          case AndroidBaseLicenseStatus.present:
            return true;
          case AndroidBaseLicenseStatus.missing:
            _logger.printError(
              'The Android sdkmanager shim no longer manages SDK licenses, and the base '
              'license file (licenses/android-sdk-license) is missing or empty.\n'
              'Reinstall or repair the Android SDK command-line tools, or accept licenses '
              "in Android Studio's SDK Manager.",
            );
            throwToolExit('Android SDK base license file is missing or empty.');
          case AndroidBaseLicenseStatus.unreadable:
            final suffix = result.error != null && result.error!.isNotEmpty
                ? ': ${result.error}'
                : '.';
            _logger.printError(
              'Unable to read Android SDK license file under '
              '"${_androidSdk.directory.childDirectory('licenses').path}"$suffix\n'
              'Check directory and file permissions and try again.',
            );
            throwToolExit('Unable to read Android SDK license file.');
          case AndroidBaseLicenseStatus.invalidLayout:
            _logger.printError(
              'Android SDK licenses path has an invalid file layout: '
              '${result.error ?? 'Unexpected file type.'}\n'
              'Remove or fix the conflicting path and try again.',
            );
            throwToolExit('Android SDK licenses path has an invalid file layout.');
        }
      }
      if (outputScanIncomplete &&
          AndroidCli.checkBaseLicense(_androidSdk.directory, logger: _logger).status !=
              AndroidBaseLicenseStatus.present) {
        throwToolExit(
          'Unable to read all output from Android sdkmanager, and no readable base license '
          'file (licenses/android-sdk-license) was found.',
        );
      }
      return true;
    } on ProcessException catch (e) {
      throwToolExit(
        _userMessages.androidCannotRunSdkManager(_sdkManagerPath, e.toString(), _platform),
      );
    }
  }

  String _messageForSdkManagerError(List<String> androidSdkStderr, int exitCode) {
    final bool failedDueToJdkIncompatibility = androidSdkStderr.join().contains(
      RegExp(
        r'java\.lang\.UnsupportedClassVersionError.*SdkManagerCli '
        r'has been compiled by a more recent version of the Java Runtime',
      ),
    );

    final String? javaBinaryPath = _java?.binaryPath;
    if (failedDueToJdkIncompatibility && javaBinaryPath != null) {
      return 'Android sdkmanager tool was found, but failed to run ($_sdkManagerPath): "exited code $exitCode".\n'
          'It appears the version of the Java binary used ($javaBinaryPath) is '
          'too out-of-date and is incompatible with the Android sdkmanager tool.\n'
          'If the Java binary came bundled with Android Studio, consider updating '
          'your installation of Android studio. Alternatively, you can uninstall '
          'the Android SDK command-line tools and install an earlier version. ';
    }

    return _userMessages.androidCannotRunSdkManager(
      _sdkManagerPath,
      'exited code $exitCode',
      _platform,
    );
  }
}

String _androidJdkLocationMessage(String location, JavaSource source) {
  final String setWithConfigBreadcrumb = switch (source) {
    JavaSource.androidStudio || JavaSource.path || JavaSource.javaHome =>
      'To manually set the JDK path, use: `flutter config --jdk-dir="path/to/jdk"`.',
    JavaSource.flutterConfig =>
      'To change the current JDK, run: `flutter config --jdk-dir="path/to/jdk"`.',
  };
  final String sourceMessagePart = switch (source) {
    JavaSource.androidStudio =>
      'This is the JDK bundled with the latest Android Studio installation on this machine.',
    JavaSource.javaHome => 'This JDK is specified by the JAVA_HOME environment variable.',
    JavaSource.path => 'This JDK was found in the system PATH.',
    JavaSource.flutterConfig => 'This JDK is specified in your Flutter configuration.',
  };

  return 'Java binary at: $location\n'
      '$sourceMessagePart\n'
      '$setWithConfigBreadcrumb';
}

/// Provides access to [AndroidWorkflow].
abstract interface class AndroidWorkflowProvider {
  AndroidWorkflow get androidWorkflow;
}
