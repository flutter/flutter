// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';

import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';

/// Resolves the browser executable path for the current host [Platform].
typedef BrowserFinder = String Function(Platform, FileSystem, ProcessManager);

/// Default timeout for each stage of [terminateProcess].
const kBrowserProcessCloseTimeout = Duration(seconds: 5);

/// Shorter per-stage timeout for [terminateProcess] on launch-cancellation
/// paths and ephemeral helper processes (such as Xvfb).
const kCancelProcessCloseTimeout = Duration(seconds: 1);

/// Terminates [process] by sending `SIGTERM` (after [initialGracePeriod] if it
/// has not already exited) and escalating to `SIGKILL` if it does not exit
/// within [timeout].
///
/// When [warnOnTimeout] is `true`, logs warnings to [logger] if `SIGTERM` or
/// `SIGKILL` times out, appending [sigkillTimeoutWarningSuffix] to the final
/// `SIGKILL` timeout warning.
Future<void> terminateProcess(
  Process process, {
  required Logger logger,
  required String name,
  Duration timeout = kBrowserProcessCloseTimeout,
  Duration initialGracePeriod = Duration.zero,
  bool warnOnTimeout = true,
  String sigkillTimeoutWarningSuffix = '',
}) async {
  await process.exitCode.timeout(
    initialGracePeriod,
    onTimeout: () {
      ProcessSignal.sigterm.kill(process);
      return 0;
    },
  );
  await process.exitCode.timeout(
    timeout,
    onTimeout: () {
      if (warnOnTimeout) {
        logger.printWarning(
          'Failed to exit $name (pid: ${process.pid}) using SIGTERM. Will try '
          'sending SIGKILL instead.',
        );
      }
      ProcessSignal.sigkill.kill(process);
      return process.exitCode.timeout(
        timeout,
        onTimeout: () async {
          if (warnOnTimeout) {
            logger.printWarning(
              'Failed to exit $name (pid: ${process.pid}) using SIGKILL. Giving '
              'up. Will continue, assuming $name has exited successfully'
              '$sigkillTimeoutWarningSuffix.',
            );
          }
          return 0;
        },
      );
    },
  );
}

/// An active web browser instance launched to execute `flutter test` web suites.
abstract interface class WebTestBrowser {
  /// Display name of the browser for diagnostic logging (e.g. `'Chrome'`, `'Firefox'`).
  String get name;

  /// Operating system process ID of the browser or driver process, if available.
  int? get pid;

  /// Completes with the process exit code when the browser terminates.
  Future<int> get onExit;

  /// URL of the remote debugger endpoint, if supported by this browser.
  Uri? get remoteDebuggerUrl;

  /// Terminates the browser and cleans up any temporary profile resources.
  Future<void> close();
}

/// Launches a [WebTestBrowser] navigated to a test host URL.
abstract interface class WebTestBrowserLauncher {
  /// Launches a browser instance navigated to [url].
  ///
  /// When provided, if [cancel] completes before the browser finishes starting,
  /// the launcher aborts startup, cleans up any spawned processes or temporary
  /// resources, and completes with a [StateError].
  Future<WebTestBrowser> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
    Future<void>? cancel,
  });
}
