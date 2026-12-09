// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:process/process.dart';

import '../base/file_system.dart';
import '../base/platform.dart';

/// Resolves the browser executable path for the current host [Platform].
typedef BrowserFinder = String Function(Platform, FileSystem, ProcessManager);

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
  Future<WebTestBrowser> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
  });
}
