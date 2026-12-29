// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../android/android_device.dart';
import '../application_package.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../device.dart';
import '../experimental/extension_device_manager.dart';
import '../runner/flutter_command.dart';

/// Dependencies required by [InstallCommand].
abstract interface class InstallCommandContext
    implements ApplicationPackageFactoryProvider, TargetDevicesCommandContext {}

class InstallCommand extends FlutterCommand<InstallCommandContext>
    with
        TargetDevicesCommandMixin<InstallCommandContext>,
        DeviceBasedDevelopmentArtifacts<InstallCommandContext> {
  InstallCommand({required super.context, required super.verboseHelp}) {
    requiresPubspecYaml();
    registerOptionBundles(const <OptionBundle>[
      BuildModeOptionsBundle(),
      DeviceDiscoveryOptionsBundle(includeDeviceUser: true),
    ]);
    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      CommonOptions.useApplicationBinary,
      BuildInfoOptions.flavor,
    ], verboseHelp: verboseHelp);
    argParser.addFlag(
      'uninstall-only',
      help: 'Uninstall the app if already on the device. Skip install.',
    );
  }

  Logger get _logger => context.logger;

  @override
  final name = 'install';

  @override
  final description = 'Install a Flutter app on an attached device.';

  @override
  final String category = FlutterCommandCategory.tools;

  @override
  bool get refreshWirelessDevices => true;

  Device? device;

  bool get uninstallOnly => boolArg('uninstall-only');
  String? get userIdentifier => stringArg(FlutterOptions.kDeviceUser);

  String? get _applicationBinaryPath => stringArg(FlutterOptions.kUseApplicationBinary);
  File? get _applicationBinary =>
      _applicationBinaryPath == null ? null : context.fs.file(_applicationBinaryPath);

  @override
  Future<void> validateCommand() async {
    await super.validateCommand();
    final Device? targetDevice = await findTargetDevice();
    device = targetDevice;
    if (targetDevice == null) {
      throwToolExit('No target device found');
    }
    if (targetDevice is ExtensionBackedDevice && !targetDevice.supportsInstall) {
      throwToolExit('flutter install is not supported on ${targetDevice.displayName}');
    }
    if (userIdentifier != null && targetDevice is! AndroidDevice) {
      throwToolExit('--${FlutterOptions.kDeviceUser} is only supported for Android');
    }
    if (_applicationBinaryPath case final String binaryPath) {
      final FileSystem fs = context.fs;
      final bool exists = targetDevice is ExtensionBackedDevice
          ? fs.isFileSync(binaryPath) || fs.isDirectorySync(binaryPath)
          : _applicationBinary!.existsSync();
      if (!exists) {
        throwToolExit('Prebuilt binary $binaryPath does not exist');
      }
    }
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final Device targetDevice = device!;
    final ApplicationPackage? package = await context.applicationPackageFactory.getPackageForDevice(
      targetDevice,
      applicationBinary: _applicationBinary,
      buildInfo: await getBuildInfo(),
    );
    if (package == null) {
      throwToolExit('Could not find or build package');
    }

    if (uninstallOnly) {
      await _uninstallApp(package, targetDevice);
    } else {
      await _installApp(package, targetDevice);
    }
    return FlutterCommandResult.success();
  }

  Future<void> _uninstallApp(ApplicationPackage package, Device device) async {
    if (await device.isAppInstalled(package, userIdentifier: userIdentifier)) {
      _logger.printStatus('Uninstalling $package from $device...');
      if (!await device.uninstallApp(package, userIdentifier: userIdentifier)) {
        _logger.printError('Uninstalling old version failed');
      }
    } else {
      _logger.printStatus('$package not found on $device, skipping uninstall');
    }
  }

  Future<void> _installApp(ApplicationPackage package, Device device) async {
    _logger.printStatus('Installing $package to $device...');

    if (!await installApp(device, package, logger: _logger, userIdentifier: userIdentifier)) {
      throwToolExit('Install failed');
    }
  }
}

/// Installs [package] to [device].
///
/// When [uninstall] is true and the package is already present on the device,
/// it uninstalls the existing version before installing.
///
/// Returns true if installation succeeded, or false otherwise.
Future<bool> installApp(
  Device device,
  ApplicationPackage package, {
  required Logger logger,
  bool uninstall = true,
  String? userIdentifier,
}) async {
  // Verify the bundle exists on disk before uninstalling any already-installed version.
  if (device is ExtensionBackedDevice &&
      device.supportsInstall &&
      device.installBundleUri(package) == null) {
    return false;
  }
  try {
    if (uninstall && await device.isAppInstalled(package, userIdentifier: userIdentifier)) {
      logger.printStatus('Uninstalling old version...');
      if (!await device.uninstallApp(package, userIdentifier: userIdentifier)) {
        logger.printWarning('Warning: uninstalling old version failed');
      }
    }
  } on ProcessException catch (e) {
    logger.printError('Error accessing device ${device.id}:\n${e.message}');
  }

  return device.installApp(package, userIdentifier: userIdentifier);
}
