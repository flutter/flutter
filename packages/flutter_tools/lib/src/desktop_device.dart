// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:process/process.dart';

import 'application_package.dart';
import 'base/bot_detector.dart';
import 'base/file_system.dart';
import 'base/io.dart';
import 'base/logger.dart';
import 'base/os.dart';
import 'base/process.dart';
import 'base/utils.dart';
import 'build_info.dart';
import 'devfs.dart';
import 'device.dart';
import 'device_port_forwarder.dart';
import 'macos/macos_device.dart';
import 'protocol_discovery.dart';
import 'vmservice.dart';

/// Dependencies required by [DesktopDevice].
abstract interface class DesktopDeviceContext
    implements
        BotDetectorProvider,
        FileSystemProvider,
        LoggerProvider,
        OperatingSystemUtilsProvider,
        ProcessManagerProvider {}

/// A partial implementation of Device for desktop-class devices to inherit
/// from, containing implementations that are common to all desktop devices.
abstract class DesktopDevice<C extends DesktopDeviceContext> extends Device {
  DesktopDevice(
    super.id, {
    required PlatformType super.platformType,
    required super.ephemeral,
    required this.context,
  }) : super(category: Category.desktop, logger: context.logger);

  @protected
  final C context;

  /// How long [dispose] waits for tracked processes to report their exit, since a
  /// crashed app's exit can arrive after the VM service disconnect that
  /// triggered [dispose].
  @visibleForTesting
  static const kExitReportGracePeriod = Duration(milliseconds: 500);

  final _runningProcesses = <Process>{};
  final _pendingExitChecks = <Future<void>>{};
  final _deviceLogReader = DesktopLogReader();

  @override
  DevFSWriter? createDevFSWriter(ApplicationPackage? app, String? userIdentifier) {
    return LocalDevFSWriter(fileSystem: context.fs);
  }

  // Since the host and target devices are the same, no work needs to be done
  // to install the application.
  @override
  Future<bool> isAppInstalled(ApplicationPackage app, {String? userIdentifier}) async => true;

  // Since the host and target devices are the same, no work needs to be done
  // to install the application.
  @override
  Future<bool> isLatestBuildInstalled(ApplicationPackage app) async => true;

  // Since the host and target devices are the same, no work needs to be done
  // to install the application.
  @override
  Future<bool> installApp(ApplicationPackage app, {String? userIdentifier}) async => true;

  // Since the host and target devices are the same, no work needs to be done
  // to uninstall the application.
  @override
  Future<bool> uninstallApp(ApplicationPackage app, {String? userIdentifier}) async => true;

  @override
  Future<bool> get isLocalEmulator async => false;

  @override
  Future<String?> get emulatorId async => null;

  @override
  DevicePortForwarder get portForwarder => const NoOpDevicePortForwarder();

  @override
  Future<String> get sdkNameAndVersion async => context.os.name;

  @override
  bool supportsRuntimeMode(BuildMode buildMode) => buildMode != BuildMode.jitRelease;

  @override
  DeviceLogReader getLogReader({ApplicationPackage? app, bool includePastLogs = false}) {
    assert(!includePastLogs, 'Past log reading not supported on desktop.');
    return _deviceLogReader;
  }

  @override
  void clearLogs() {}

  @override
  Future<LaunchResult> startApp(
    ApplicationPackage package, {
    String? mainPath,
    String? route,
    required DebuggingOptions debuggingOptions,
    Map<String, Object?> platformArgs = const <String, Object>{},
    bool prebuiltApplication = false,
    String? userIdentifier,
  }) async {
    final DesktopDeviceContext(:BotDetector botDetector, :Logger logger) = context;
    if (!prebuiltApplication) {
      await buildForDevice(
        buildInfo: debuggingOptions.buildInfo,
        mainPath: mainPath,
        usingCISystem: debuggingOptions.usingCISystem,
      );
    }

    final BuildInfo buildInfo = debuggingOptions.buildInfo;
    final Process? process = await launchApp(
      package,
      debuggingOptions: debuggingOptions,
      platformArgs: platformArgs,
      route: route,
    );
    if (process == null) {
      return LaunchResult.failed();
    }
    _runningProcesses.add(process);
    final Future<void> exitFuture = process.exitCode.then((int exitCode) async {
      _runningProcesses.remove(process);
      final Future<void> exitCheck = onProcessExited(process, exitCode);
      _pendingExitChecks.add(exitCheck);
      try {
        await exitCheck;
      } finally {
        _pendingExitChecks.remove(exitCheck);
      }
    });

    _deviceLogReader.listenToProcessOutput(process);
    if (debuggingOptions.buildInfo.isRelease) {
      return LaunchResult.succeeded();
    }
    final vmServiceDiscovery = ProtocolDiscovery.vmService(
      SingleLaunchLogReader(_deviceLogReader.logLines, exitFuture),
      devicePort: debuggingOptions.deviceVmServicePort,
      hostPort: debuggingOptions.hostVmServicePort,
      ipv6: debuggingOptions.ipv6,
      logger: logger,
    );
    try {
      Timer? timer;
      if (this is MacOSDevice) {
        if (botDetector.isRunningOnBot) {
          const defaultTimeout = 5;
          timer = Timer(const Duration(minutes: defaultTimeout), () {
            // As of macOS 14, if sandboxing is enabled and the app is not codesigned,
            // a dialog will prompt the user to allow the app to run. This will
            // cause tests in CI to hang. In CI, we workaround this by setting
            // the CODE_SIGN_ENTITLEMENTS build setting to a version with
            // sandboxing disabled.
            final String sandboxingMessage;
            if (debuggingOptions.usingCISystem) {
              sandboxingMessage =
                  'Ensure sandboxing is disabled by checking '
                  'the set CODE_SIGN_ENTITLEMENTS.';
            } else {
              sandboxingMessage =
                  'Consider codesigning your app or disabling '
                  'sandboxing. Flutter will attempt to disable sandboxing if '
                  'the `--ci` flag is provided.';
            }
            logger.printError(
              'The Dart VM Service was not discovered after $defaultTimeout '
              'minutes. If the app has sandboxing enabled and is not '
              'codesigned or codesigning changed, this may be caused by a '
              'system prompt asking for access. $sandboxingMessage\n'
              'See https://developer.apple.com/documentation/security/app_sandbox/accessing_files_from_the_macos_app_sandbox '
              'for more information.',
            );
          });
        }
      }

      final Uri? vmServiceUri = await vmServiceDiscovery.uri;
      if (vmServiceUri != null) {
        timer?.cancel();
        onAttached(package, buildInfo, process);
        return LaunchResult.succeeded(vmServiceUri: vmServiceUri);
      }
      logger.printError(
        'Error waiting for a debug connection: '
        'The log reader stopped unexpectedly, or never started.',
      );
    } on Exception catch (error) {
      logger.printError('Error waiting for a debug connection: $error');
    } finally {
      await vmServiceDiscovery.cancel();
    }
    return LaunchResult.failed();
  }

  @override
  Future<bool> stopApp(ApplicationPackage? app, {String? userIdentifier}) async {
    final ProcessManager processManager = context.processManager;
    var succeeded = true;
    // Walk a copy of _runningProcesses, since the exit handler removes from the
    // set.
    for (final process in Set<Process>.of(_runningProcesses)) {
      succeeded &= processManager.killPid(process.pid);
    }
    return succeeded;
  }

  @override
  Future<void> dispose() async {
    if (_runningProcesses.isNotEmpty) {
      await Future.wait(<Future<int>>[
        for (final Process process in _runningProcesses) process.exitCode,
      ]).timeout(kExitReportGracePeriod, onTimeout: () => const <int>[]);
    }
    while (_pendingExitChecks.isNotEmpty) {
      await Future.wait<void>(_pendingExitChecks);
    }
    await portForwarder.dispose();
  }

  /// Launches [package] and returns its process, or null if it could not be
  /// launched.
  ///
  /// [Process.pid] of the returned process is used to stop the app, and its
  /// output is searched for the Dart VM service URL.
  @protected
  Future<Process?> launchApp(
    ApplicationPackage package, {
    required DebuggingOptions debuggingOptions,
    required Map<String, Object?> platformArgs,
    String? route,
  }) async {
    final DesktopDeviceContext(:Logger logger, :ProcessManager processManager) = context;
    // Ensure that the executable is locatable.
    final bool traceStartup = platformArgs['trace-startup'] as bool? ?? false;
    final String? executable = executablePathForDevice(package, debuggingOptions.buildInfo);
    if (executable == null) {
      logger.printError('Unable to find executable to run');
      return null;
    }

    final command = <String>[executable, ...debuggingOptions.dartEntrypointArgs];
    try {
      return await processManager.start(
        command,
        environment: _computeEnvironment(debuggingOptions, traceStartup, route),
      );
    } on ProcessException catch (e) {
      logger.printError('Unable to start executable "${command.join(' ')}": $e');
      rethrow;
    }
  }

  /// Builds the current project for this device, with the given options.
  Future<void> buildForDevice({
    required BuildInfo buildInfo,
    String? mainPath,
    bool usingCISystem = false,
  });

  /// Returns the path to the executable to run for [package] on this device for
  /// the given [BuildInfo.mode].
  String? executablePathForDevice(ApplicationPackage package, BuildInfo buildInfo);

  /// Called after a process is attached, allowing any device-specific extra
  /// steps to be run.
  void onAttached(ApplicationPackage package, BuildInfo buildInfo, Process process) {}

  /// Called after a process exits, allowing any device-specific extra
  /// steps (such as crash diagnostics) to be run.
  ///
  /// Both [dispose] and debug/profile startup failure handling in [startApp]
  /// await the returned future, so overrides should bound any asynchronous
  /// work with a short timeout.
  @protected
  Future<void> onProcessExited(Process process, int exitCode) async {}

  /// Computes a set of environment variables used to pass debugging information
  /// to the engine without interfering with application level command line
  /// arguments.
  ///
  /// The format of the environment variables is:
  ///   * `FLUTTER_ENGINE_SWITCHES` to the number of switches.
  ///   * `FLUTTER_ENGINE_SWITCH_<N>` (indexing from 1) to the individual switches.
  Map<String, String> _computeEnvironment(
    DebuggingOptions debuggingOptions,
    bool traceStartup,
    String? route,
  ) {
    final List<String> switches = debuggingOptions.computeFlutterEngineSwitches(
      route: route,
      traceStartup: traceStartup,
    );
    return <String, String>{
      for (var i = 0; i < switches.length; i++) 'FLUTTER_ENGINE_SWITCH_${i + 1}': switches[i],
      'FLUTTER_ENGINE_SWITCHES': switches.length.toString(),
    };
  }
}

/// A log reader for desktop applications that delegates to a [Process] stdout
/// and stderr streams.
///
/// A single instance of this reader is kept for the lifetime of a
/// [DesktopDevice], returned by [DesktopDevice.getLogReader], so that
/// external callers (e.g. `flutter drive`, `flutter logs`) can subscribe to
/// [logLines] once and keep receiving output across multiple `startApp`
/// launches on the same device. Because of that, [logLines] is never closed
/// when a given `process` exits: `Device.dispose()` (and therefore
/// [dispose]) is called far more often than "the device is really done" —
/// e.g. once per test file for desktop integration tests — so this reader
/// deliberately has nothing for [dispose] to do, exactly like the upstream
/// implementation this is based on. (Mirrors
/// `CustomDeviceLogReader.listenToProcessOutput`, though that reader's
/// [dispose] closes it — its callers dispose it at true end-of-life only.)
///
/// This reader is intentionally *not* used for a single launch's VM Service
/// discovery — see [SingleLaunchLogReader] for that.
class DesktopLogReader extends DeviceLogReader {
  final _inputController = StreamController<List<int>>.broadcast();

  /// Adds the stdout and stderr streams of the provided [process] to [logLines].
  void listenToProcessOutput(Process process) {
    process.stdout.listen(_inputController.add, onError: _inputController.addError);
    process.stderr.listen(_inputController.add, onError: _inputController.addError);
  }

  @override
  Stream<String> get logLines {
    return _inputController.stream.transform(utf8LineDecoder);
  }

  @override
  String get name => 'desktop';

  @override
  Future<void> dispose() async {
    // Nothing to dispose.
  }

  @override
  Future<void> provideVmService(FlutterVmService connectedVmService) async {}
}

/// A [DeviceLogReader] that mirrors `source` but closes [logLines] as soon
/// as `scope` completes.
///
/// [ProtocolDiscovery] relies on [logLines] reaching "done" to detect that a
/// launched process exited without ever exposing a VM Service, so it can
/// give up instead of waiting forever. The device-scoped [DesktopLogReader]
/// returned by `getLogReader()` can't provide that signal — it must survive
/// across relaunches — so a fresh, throwaway [SingleLaunchLogReader] is
/// created for each [DesktopDevice.startApp] call instead, scoped to that
/// single launch via `scope` (in [DesktopDevice.startApp], the future that
/// completes after `process.exitCode` and [DesktopDevice.onProcessExited]).
/// This mirrors how `AndroidDevice.startApp` avoids reusing its cached
/// `getLogReader()` singleton for the same reason, constructing a fresh
/// `AdbLogReader` for VM Service discovery on each launch.
class SingleLaunchLogReader extends DeviceLogReader {
  SingleLaunchLogReader(Stream<String> source, Future<void> scope) {
    _subscription = source.listen(_controller.add, onError: _controller.addError);
    // Ignore how `scope` completed — only that it did — so an error from it
    // (e.g. an unexpected failure reading `process.exitCode`) can't escape
    // as an unhandled Future error.
    scope.then<void>((_) {}, onError: (Object _, StackTrace _) {}).whenComplete(() {
      unawaited(_subscription.cancel());
      unawaited(_controller.close());
    });
  }

  final _controller = StreamController<String>.broadcast();
  late final StreamSubscription<String> _subscription;

  @override
  Stream<String> get logLines => _controller.stream;

  @override
  String get name => 'desktop (single launch)';

  @override
  Future<void> dispose() async {
    await _subscription.cancel();
    await _controller.close();
  }

  @override
  Future<void> provideVmService(FlutterVmService connectedVmService) async {}
}
