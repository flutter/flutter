// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:collection';

import 'package:async/async.dart';
import 'package:meta/meta.dart';
import 'package:process/process.dart';

import '../base/common.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/utils.dart';
import 'web_browser.dart';

/// An environment variable used to override the location of Mozilla Firefox.
const kFirefoxEnvironment = 'FIREFOX_EXECUTABLE';

/// The expected Firefox executable name on Linux.
const kLinuxFirefoxExecutable = 'firefox';

/// The expected Firefox executable path on macOS.
const kMacOSFirefoxExecutable = '/Applications/Firefox.app/Contents/MacOS/firefox';

/// The expected Firefox executable path suffix on Windows.
const kWindowsFirefoxExecutable = r'Mozilla Firefox\firefox.exe';

const _kXvfbExecutable = 'Xvfb';
const _kXvfbStartTimeout = Duration(seconds: 10);

bool _hasDimensionFlag(List<String> flags, String dimension) {
  return flags.any(
    (String flag) =>
        flag == '-$dimension' ||
        flag == '--$dimension' ||
        flag.startsWith('-$dimension=') ||
        flag.startsWith('--$dimension='),
  );
}

/// Builds Firefox `user.js` preferences for isolated automated test runs.
String _buildFirefoxUserPrefs({required bool enableLinuxContainerWorkarounds}) {
  final buffer = StringBuffer('''
user_pref("browser.shell.checkDefaultBrowser", false);
user_pref("dom.disable_open_during_load", false);
user_pref("dom.max_script_run_time", 0);
user_pref("trailhead.firstrun.branches", "nofirstrun-empty");
user_pref("browser.aboutwelcome.enabled", false);
user_pref("datareporting.policy.dataSubmissionPolicyBypassNotification", true);
user_pref("webgl.force-enabled", true);
user_pref("webgl.disabled", false);
user_pref("webgl.forbid-software", false);
user_pref("webgl.disable-fail-if-major-performance-caveat", true);
user_pref("intl.accept_languages", "en-US, en");
user_pref("network.proxy.no_proxies_on", "localhost, 127.0.0.1, ::1");
user_pref("toolkit.shutdown.fastShutdownStage", 3);
''');
  if (enableLinuxContainerWorkarounds) {
    // Headless Linux runs on CI bots or without an existing DISPLAY (including
    // local SSH sessions and GPU-less containers where we auto-start Xvfb)
    // require software WebRender and disabled content, GPU, RDD, and socket
    // sandboxes (paired with the MOZ_DISABLE_*_SANDBOX env vars below) to
    // initialize Mesa llvmpipe (swrast) in headless mode.
    buffer.write('''
user_pref("gfx.webrender.software", true);
user_pref("security.sandbox.content.level", 0);
''');
  }
  return buffer.toString();
}

void _deleteProfileDirectory(Directory profileDir, Logger logger) {
  ErrorHandlingFileSystem.deleteIfExistsOrLog(
    profileDir,
    recursive: true,
    logger: logger,
    description: 'temporary Firefox profile directory',
  );
}

/// Find the Firefox executable on the current platform.
///
/// Does not verify whether the executable exists.
String findFirefoxExecutable(
  Platform platform,
  FileSystem fileSystem,
  ProcessManager processManager,
) {
  if (platform.environment.containsKey(kFirefoxEnvironment)) {
    return platform.environment[kFirefoxEnvironment]!;
  }
  if (platform.isLinux) {
    return kLinuxFirefoxExecutable;
  }
  if (platform.isMacOS) {
    return kMacOSFirefoxExecutable;
  }
  if (platform.isWindows) {
    final windowsPrefixes = <String>[
      ?platform.environment['LOCALAPPDATA'],
      ?platform.environment['PROGRAMFILES'],
      ?platform.environment['PROGRAMFILES(X86)'],
    ];
    final String windowsPrefix = windowsPrefixes.firstWhere((String prefix) {
      final String path = fileSystem.path.join(prefix, kWindowsFirefoxExecutable);
      return fileSystem.file(path).existsSync();
    }, orElse: () => '.');
    return fileSystem.path.join(windowsPrefix, kWindowsFirefoxExecutable);
  }
  throwToolExit('Platform ${platform.operatingSystem} is not supported.');
}

class _XvfbSession {
  _XvfbSession({
    required this.display,
    required this.process,
    required this._logger,
    required this._stdoutSubscription,
    required this._stderrSubscription,
  });

  final String display;
  final Process process;
  final Logger _logger;
  final StreamSubscription<String> _stdoutSubscription;
  final StreamSubscription<String> _stderrSubscription;
  final _closeMemoizer = AsyncMemoizer<void>();

  Future<void> close() {
    return _closeMemoizer.runOnce(() async {
      try {
        await terminateProcess(
          process,
          logger: _logger,
          name: _kXvfbExecutable,
          timeout: kCancelProcessCloseTimeout,
          warnOnTimeout: false,
        );
      } finally {
        unawaited(_stdoutSubscription.cancel());
        unawaited(_stderrSubscription.cancel());
      }
    });
  }
}

/// A launcher for Mozilla Firefox with an isolated temporary profile.
class FirefoxLauncher implements WebTestBrowserLauncher {
  /// Creates a [FirefoxLauncher] using the given environment and process runner.
  FirefoxLauncher({
    required this._fileSystem,
    required this._platform,
    required this._processManager,
    required this._logger,
    this._browserFinder = findFirefoxExecutable,
    this._isRunningOnBot = false,
  });

  final FileSystem _fileSystem;
  final Platform _platform;
  final ProcessManager _processManager;
  final Logger _logger;
  final BrowserFinder _browserFinder;
  final bool _isRunningOnBot;

  bool _canRunExecutable(String executable) {
    try {
      return _processManager.canRun(executable);
    } on ArgumentError {
      return false;
    }
  }

  /// The executable this launcher will use.
  String findExecutable() => _browserFinder(_platform, _fileSystem, _processManager);

  Future<_XvfbSession> _startXvfb({Future<void>? cancel}) async {
    var canceled = false;
    if (cancel != null) {
      unawaited(
        cancel.then<void>((_) {
          canceled = true;
        }),
      );
      await Future<void>.value();
      if (canceled) {
        throw StateError('Firefox launch canceled before starting $_kXvfbExecutable.');
      }
    }
    if (!_canRunExecutable(_kXvfbExecutable)) {
      throwToolExit(
        'Headless Firefox on Linux requires an X display for WebGL2, but DISPLAY '
        'is unset and $_kXvfbExecutable could not be found. Install $_kXvfbExecutable '
        'or run under xvfb-run.',
      );
    }

    const xvfbArgs = <String>[
      _kXvfbExecutable,
      '-displayfd',
      '1',
      '-screen',
      '0',
      '1280x800x24',
      // Ephemeral Xvfb has no xauth cookie file, so disable X access control
      // for local connections while -nolisten tcp restricts access to the local
      // Unix socket only.
      '-ac',
      '-nolisten',
      'tcp',
    ];
    Process? process;
    StreamSubscription<String>? stdoutSubscription;
    StreamSubscription<String>? stderrSubscription;
    final stderrBuffer = StringBuffer();
    final displayCompleter = Completer<int>();
    displayCompleter.future.ignore();

    Future<void> cleanupFailedStart() async {
      if (process != null) {
        await terminateProcess(
          process,
          logger: _logger,
          name: _kXvfbExecutable,
          timeout: kCancelProcessCloseTimeout,
          warnOnTimeout: false,
        );
      }
      unawaited(stdoutSubscription?.cancel());
      unawaited(stderrSubscription?.cancel());
    }

    try {
      process = await _processManager.start(xvfbArgs);
      if (canceled) {
        throw StateError('Firefox launch canceled while starting $_kXvfbExecutable.');
      }
      stderrSubscription = process.stderr.transform(utf8AllowMalformedLineDecoder).listen((
        String line,
      ) {
        _logger.printTrace('[XVFB STDERR]: $line');
        if (!displayCompleter.isCompleted) {
          stderrBuffer.writeln(line);
        }
      });
      stdoutSubscription = process.stdout
          .transform(utf8AllowMalformedLineDecoder)
          .listen(
            (String line) {
              final String trimmed = line.trim();
              if (trimmed.isEmpty) {
                return;
              }
              final int? display = int.tryParse(trimmed);
              if (display != null && display >= 0) {
                if (!displayCompleter.isCompleted) {
                  displayCompleter.complete(display);
                }
              } else {
                _logger.printTrace('[XVFB STDOUT]: $line');
              }
            },
            onError: (Object error, StackTrace stackTrace) {
              if (!displayCompleter.isCompleted) {
                displayCompleter.completeError(error, stackTrace);
              }
            },
            onDone: () {
              if (!displayCompleter.isCompleted) {
                displayCompleter.completeError(
                  ProcessException(
                    _kXvfbExecutable,
                    xvfbArgs.sublist(1),
                    '$_kXvfbExecutable exited before reporting a display number.'
                    '${stderrBuffer.isEmpty ? '' : '\n$stderrBuffer'}',
                  ),
                );
              }
            },
          );
      if (cancel != null) {
        unawaited(
          cancel.then<void>((_) {
            if (!displayCompleter.isCompleted) {
              displayCompleter.completeError(
                StateError('Firefox launch canceled while starting $_kXvfbExecutable.'),
              );
            }
          }),
        );
      }
      final int displayNumber = await displayCompleter.future.timeout(_kXvfbStartTimeout);
      return _XvfbSession(
        display: ':$displayNumber',
        process: process,
        logger: _logger,
        stdoutSubscription: stdoutSubscription,
        stderrSubscription: stderrSubscription,
      );
    } on IOException catch (error) {
      await cleanupFailedStart();
      throwToolExit(
        'Failed to start $_kXvfbExecutable for headless Firefox (DISPLAY is unset): $error. '
        'Install $_kXvfbExecutable or run under xvfb-run.',
      );
    } on TimeoutException catch (error) {
      await cleanupFailedStart();
      throwToolExit(
        'Failed to start $_kXvfbExecutable for headless Firefox (DISPLAY is unset): $error. '
        'Install $_kXvfbExecutable or run under xvfb-run.',
      );
    } on Object {
      await cleanupFailedStart();
      rethrow;
    }
  }

  @override
  Future<Firefox> launch(
    String url, {
    bool headless = false,
    List<String> webBrowserFlags = const <String>[],
    Future<void>? cancel,
  }) async {
    var canceled = false;
    if (cancel != null) {
      unawaited(
        cancel.then<void>((_) {
          canceled = true;
        }),
      );
      await Future<void>.value();
      if (canceled) {
        throw StateError('Firefox launch canceled.');
      }
    }

    final String firefoxExecutable = findExecutable();
    if (_logger.isVerbose) {
      _logger.printTrace('Launching Firefox (url = $url, headless = $headless)');
      _logger.printTrace('Will use Firefox executable at $firefoxExecutable');
    }
    if (!_canRunExecutable(firefoxExecutable)) {
      throwToolExit(
        'Unable to locate a Firefox executable at "$firefoxExecutable". '
        'Install Firefox or set the $kFirefoxEnvironment environment variable.',
      );
    }

    final bool headlessLinux = headless && _platform.isLinux;
    _XvfbSession? xvfbSession;
    if (headlessLinux) {
      final String? existingDisplay = _platform.environment['DISPLAY'];
      if (existingDisplay == null || existingDisplay.isEmpty) {
        xvfbSession = await _startXvfb(cancel: cancel);
      }
    }

    final bool useLinuxContainerWorkarounds =
        headlessLinux && (_isRunningOnBot || xvfbSession != null);

    Directory? profileDir;
    Process? process;
    try {
      if (canceled) {
        throw StateError('Firefox launch canceled.');
      }
      // Create a fresh temporary profile directory per launch so cached test
      // assets (`Cache-Control: max-age`) never outlive a single invocation.
      profileDir = _fileSystem.systemTempDirectory.createTempSync('flutter_tools_firefox_profile.');
      profileDir
          .childFile('user.js')
          .writeAsStringSync(
            _buildFirefoxUserPrefs(enableLinuxContainerWorkarounds: useLinuxContainerWorkarounds),
          );

      final args = <String>[
        firefoxExecutable,
        '--profile',
        profileDir.path,
        if (headless) '--headless',
        if (!_hasDimensionFlag(webBrowserFlags, 'width')) ...<String>['-width', '800'],
        if (!_hasDimensionFlag(webBrowserFlags, 'height')) ...<String>['-height', '600'],
        '-no-remote',
        '-new-instance',
        ...webBrowserFlags,
        url,
      ];

      final environment = <String, String>{
        ..._platform.environment,
        if (xvfbSession != null) 'DISPLAY': xvfbSession.display,
        'MOZ_CRASHREPORTER_DISABLE': '1',
        if (!_platform.environment.containsKey('LANG')) 'LANG': 'en_US.UTF-8',
        if (headless) 'MOZ_HEADLESS': '1',
        if (useLinuxContainerWorkarounds) ...<String, String>{
          if (!_platform.environment.containsKey('LIBGL_ALWAYS_SOFTWARE'))
            'LIBGL_ALWAYS_SOFTWARE': '1',
          // Applied on headless Linux bots or when we auto-started Xvfb
          // (including local SSH sessions without DISPLAY) so software
          // WebRender / llvmpipe initializes across all child processes.
          'MOZ_DISABLE_CONTENT_SANDBOX': '1',
          'MOZ_DISABLE_GPU_SANDBOX': '1',
          'MOZ_DISABLE_RDD_SANDBOX': '1',
          'MOZ_DISABLE_SOCKET_PROCESS_SANDBOX': '1',
        },
      };

      process = await _processManager.start(args, environment: environment);
      if (canceled) {
        throw StateError('Firefox launch canceled.');
      }
    } on IOException catch (error) {
      await xvfbSession?.close();
      if (profileDir != null) {
        _deleteProfileDirectory(profileDir, _logger);
      }
      throwToolExit('Failed to launch Firefox at "$firefoxExecutable": $error');
    } on Object {
      await Future.wait<void>(<Future<void>>[
        if (process != null)
          terminateProcess(
            process,
            logger: _logger,
            name: 'Firefox',
            timeout: kCancelProcessCloseTimeout,
            warnOnTimeout: false,
          ),
        ?xvfbSession?.close(),
      ]);
      if (profileDir != null) {
        _deleteProfileDirectory(profileDir, _logger);
      }
      rethrow;
    }

    final firefox = Firefox(
      process: process,
      profileDirectory: profileDir,
      logger: _logger,
      onClose: xvfbSession?.close,
    );
    unawaited(
      process.exitCode.whenComplete(() async {
        await xvfbSession?.close();
        firefox._deleteProfileDirectoryOnce();
      }),
    );

    return firefox;
  }
}

/// Manages a running instance of Mozilla Firefox.
class Firefox implements WebTestBrowser {
  /// Creates a [Firefox] handle for an active browser process and its temporary
  /// profile directory.
  Firefox({
    required this._process,
    required this._profileDirectory,
    required this._logger,
    this._onClose,
  }) {
    void addLog(String type, String line) {
      _logger.printTrace('[FIREFOX]: $line');
      _logBuffer.add('[$type]: $line');
      if (_logBuffer.length > 200) {
        _logBuffer.removeFirst();
      }
    }

    _stdoutSubscription = _process.stdout
        .transform(utf8AllowMalformedLineDecoder)
        .listen((String line) => addLog('FIREFOX STDOUT', line));
    _stderrSubscription = _process.stderr
        .transform(utf8AllowMalformedLineDecoder)
        .listen((String line) => addLog('FIREFOX STDERR', line));

    unawaited(
      _process.exitCode.then((int code) {
        if (!_didClose && code != 0) {
          _logger.printError(
            'Firefox process PID $pid exited unexpectedly with code $code.\n'
            'Last 200 lines of Firefox output:\n'
            '${_logBuffer.join('\n')}',
          );
        }
      }),
    );
  }

  final Process _process;
  final Directory _profileDirectory;
  final Logger _logger;
  final Future<void> Function()? _onClose;
  final _logBuffer = ListQueue<String>(200);
  StreamSubscription<String>? _stdoutSubscription;
  StreamSubscription<String>? _stderrSubscription;
  final _closeMemoizer = AsyncMemoizer<void>();
  var _didClose = false;
  var _profileDeleted = false;

  @override
  String get name => 'Firefox';

  @override
  int get pid => _process.pid;

  @override
  Future<int> get onExit => _process.exitCode;

  @override
  Uri? get remoteDebuggerUrl => null;

  /// The isolated temporary profile directory created for this Firefox session.
  @visibleForTesting
  Directory get profileDirectory => _profileDirectory;

  void _deleteProfileDirectoryOnce() {
    if (_profileDeleted) {
      return;
    }
    _profileDeleted = true;
    _deleteProfileDirectory(_profileDirectory, _logger);
  }

  @override
  Future<void> close() {
    return _closeMemoizer.runOnce(() async {
      _didClose = true;
      if (_logger.isVerbose) {
        _logger.printTrace('Shutting down Firefox.');
      }

      try {
        await terminateProcess(_process, logger: _logger, name: 'Firefox');
      } finally {
        unawaited(_stdoutSubscription?.cancel());
        unawaited(_stderrSubscription?.cancel());
        await _onClose?.call();
        _deleteProfileDirectoryOnce();
      }
    });
  }
}
