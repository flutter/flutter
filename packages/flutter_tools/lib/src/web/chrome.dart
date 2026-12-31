// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:collection';

import 'package:collection/collection.dart';
import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:webkit_inspection_protocol/webkit_inspection_protocol.dart' hide StackTrace;

import '../base/async_guard.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/utils.dart';
import 'chrome_constants.dart';

export 'chrome_constants.dart';

/// An environment variable used to override the location of Google Chrome.
const kChromeEnvironment = 'CHROME_EXECUTABLE';

/// An environment variable used to override the location of Microsoft Edge.
const kEdgeEnvironment = 'EDGE_ENVIRONMENT';

/// The expected executable name on linux.
const kLinuxExecutable = 'google-chrome';

/// Chromium executable names on linux, used in this order when
/// [kLinuxExecutable] cannot be run.
const kLinuxChromiumExecutables = <String>['chromium', 'chromium-browser'];

/// The expected executable name on macOS.
const kMacOSExecutable = '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome';

/// The expected Chrome executable name on Windows.
const kWindowsExecutable = r'Google\Chrome\Application\chrome.exe';

/// The expected Edge executable name on Windows.
const kWindowsEdgeExecutable = r'Microsoft\Edge\Application\msedge.exe';

/// Used by [ChromiumLauncher] to detect a glibc bug and retry launching the
/// browser.
///
/// Once every few thousands of launches we hit this glibc bug:
///
/// https://sourceware.org/bugzilla/show_bug.cgi?id=19329.
///
/// When this happens Chrome spits out something like the following then exits with code 127:
///
///     Inconsistency detected by ld.so: ../elf/dl-tls.c: 493: _dl_allocate_tls_init: Assertion `listp->slotinfo[cnt].gen <= GL(dl_tls_generation)' failed!
const _kGlibcError = 'Inconsistency detected by ld.so';

/// Printed by Chromium to stderr when it fails to bind the remote debugging
/// port (e.g. because the port is already taken on both IPv4 and IPv6
/// loopback). Chromium keeps running after this, so it never prints
/// "DevTools listening" and never exits on its own.
///
/// See: https://github.com/flutter/flutter/issues/192013
const _kDevToolsServerFailure = 'Cannot start http server for devtools';

/// How long to wait for Chromium to print "DevTools listening" before giving
/// up on the current launch attempt.
///
/// This is a backstop for failure modes that keep Chromium alive without ever
/// reporting that DevTools is listening. Known failure modes (e.g.
/// [_kDevToolsServerFailure]) are detected eagerly without waiting this long.
@visibleForTesting
const kDevToolsListeningTimeout = Duration(seconds: 30);

/// How long to wait for each step of the graceful shutdown of Chromium before
/// giving up on a clean shutdown and escalating to SIGTERM/SIGKILL.
///
/// The `Browser.close` reply is raced against the process exit, so a Chrome
/// that already exited returns immediately; this timeout covers a Chrome that
/// is alive but never answers. Chrome can block at any step of the shutdown,
/// so without a bound [Chromium.close] would hang forever.
///
/// See: https://github.com/flutter/flutter/issues/196191
@visibleForTesting
const kBrowserCloseTimeout = Duration(seconds: 5);

/// Filters out non-fatal D-Bus connection error messages emitted by Chromium.
///
/// Headless Linux Chrome attempts to query Linux D-Bus desktop services (such as
/// system theme, desktop notifications, and keyrings) when `DBUS_SESSION_BUS_ADDRESS`
/// is missing or disabled. Chromium logs non-fatal fallback notices to stderr via
/// `LOG(ERROR)` in `dbus/bus.cc` (see
/// https://chromium.googlesource.com/chromium/src/+/refs/heads/main/dbus/bus.cc#405)
/// and `dbus/object_proxy.cc`.
///
/// We filter out these benign D-Bus lines to prevent stderr log noise in CI,
/// following the industry standard pattern used by open source projects to filter
/// E2E test logs (e.g. https://github.com/kitelev/exocortex/blob/4290cdade669034e5f71c892fb3e1908c5a2fe12/packages/obsidian-plugin/docker-entrypoint-e2e.sh#L48-L49).
bool _isDbusError(String line) {
  return line.contains('ERROR:dbus/bus.cc') ||
      line.contains('ERROR:dbus/object_proxy.cc') ||
      line.contains('Failed to connect to the bus') ||
      line.contains('org.freedesktop.DBus');
}

typedef BrowserFinder = String Function(Platform, FileSystem, ProcessManager);

/// Find the chrome executable on the current platform.
///
/// On linux, returns the first of [kLinuxExecutable] and
/// [kLinuxChromiumExecutables] that [ProcessManager.canRun] accepts, or
/// [kLinuxExecutable] if none of them can be run. On other platforms, does not
/// verify whether the executable exists.
String findChromeExecutable(
  Platform platform,
  FileSystem fileSystem,
  ProcessManager processManager,
) {
  if (platform.environment.containsKey(kChromeEnvironment)) {
    return platform.environment[kChromeEnvironment]!;
  }
  if (platform.isLinux) {
    for (final executable in <String>[kLinuxExecutable, ...kLinuxChromiumExecutables]) {
      if (processManager.canRun(executable)) {
        return executable;
      }
    }
    return kLinuxExecutable;
  }
  if (platform.isMacOS) {
    return kMacOSExecutable;
  }
  if (platform.isWindows) {
    /// The possible locations where the chrome executable can be located on windows.
    final kWindowsPrefixes = <String>[
      if (platform.environment.containsKey('LOCALAPPDATA')) platform.environment['LOCALAPPDATA']!,
      if (platform.environment.containsKey('PROGRAMFILES')) platform.environment['PROGRAMFILES']!,
      if (platform.environment.containsKey('PROGRAMFILES(X86)'))
        platform.environment['PROGRAMFILES(X86)']!,
    ];
    final String windowsPrefix = kWindowsPrefixes.firstWhere((String prefix) {
      final String path = fileSystem.path.join(prefix, kWindowsExecutable);
      return fileSystem.file(path).existsSync();
    }, orElse: () => '.');
    return fileSystem.path.join(windowsPrefix, kWindowsExecutable);
  }
  throwToolExit('Platform ${platform.operatingSystem} is not supported.');
}

/// Find the Microsoft Edge executable on the current platform.
///
/// Does not verify whether the executable exists.
String findEdgeExecutable(Platform platform, FileSystem fileSystem, ProcessManager processManager) {
  if (platform.environment.containsKey(kEdgeEnvironment)) {
    return platform.environment[kEdgeEnvironment]!;
  }
  if (platform.isWindows) {
    /// The possible locations where the Edge executable can be located on windows.
    final kWindowsPrefixes = <String>[
      if (platform.environment.containsKey('LOCALAPPDATA')) platform.environment['LOCALAPPDATA']!,
      if (platform.environment.containsKey('PROGRAMFILES')) platform.environment['PROGRAMFILES']!,
      if (platform.environment.containsKey('PROGRAMFILES(X86)'))
        platform.environment['PROGRAMFILES(X86)']!,
    ];
    final String windowsPrefix = kWindowsPrefixes.firstWhere((String prefix) {
      final String path = fileSystem.path.join(prefix, kWindowsEdgeExecutable);
      return fileSystem.file(path).existsSync();
    }, orElse: () => '.');
    return fileSystem.path.join(windowsPrefix, kWindowsEdgeExecutable);
  }
  // Not yet supported for macOS and Linux.
  return '';
}

/// A launcher for Chromium browsers with devtools configured.
class ChromiumLauncher {
  ChromiumLauncher({
    required this._fileSystem,
    required this._platform,
    required this._processManager,
    required this._operatingSystemUtils,
    required this._browserFinder,
    required this._logger,
  });

  final FileSystem _fileSystem;
  final Platform _platform;
  final ProcessManager _processManager;
  final OperatingSystemUtils _operatingSystemUtils;
  final BrowserFinder _browserFinder;
  final Logger _logger;

  bool get _isMacosArm => _operatingSystemUtils.hostPlatform == HostPlatform.darwin_arm64;

  bool get hasChromeInstance => currentCompleter.isCompleted;

  @visibleForTesting
  Completer<Chromium> currentCompleter = Completer<Chromium>();

  /// Whether we can locate the chrome executable.
  bool canFindExecutable() {
    final String chrome = _browserFinder(_platform, _fileSystem, _processManager);
    try {
      return _processManager.canRun(chrome);
    } on ArgumentError {
      return false;
    }
  }

  /// The executable this launcher will use.
  String findExecutable() => _browserFinder(_platform, _fileSystem, _processManager);

  /// Creates a user data directory for Chrome based on provided flags or creates a temporary one.
  ///
  /// This method handles the creation of Chrome's user data directory in two ways:
  /// 1. If webBrowserFlags contains a --user-data-dir flag, it uses that directory
  /// 2. Otherwise, it creates a temporary directory in the system's temp location
  ///
  /// The user data directory is where Chrome stores user preferences, cookies,
  /// and other session data. Using a temporary directory ensures a clean state
  /// for each launch, while allowing custom directories through flags for
  /// persistent configurations.
  Directory _createUserDataDirectory(List<String> webBrowserFlags) {
    if (webBrowserFlags.isNotEmpty) {
      final String? userDataDirFlag = webBrowserFlags.firstWhereOrNull(
        (String flag) => flag.startsWith('--user-data-dir='),
      );

      if (userDataDirFlag != null) {
        final Directory userDataDir = _fileSystem.directory(userDataDirFlag.split('=')[1]);
        webBrowserFlags.remove(userDataDirFlag);
        return userDataDir;
      }
    }
    // WARNING: `flutter test --platform chrome` depends on this directory being
    // new for every launch. The test server in `FlutterWebPlatform` sends
    // `Cache-Control: max-age` with no validator (`ETag` or `Last-Modified`),
    // so Chrome serves cached test assets without asking the server. A fresh
    // directory means an empty HTTP cache, which limits that to one invocation.
    //
    // If this directory (or its `Cache` and `Code Cache` subdirectories) is
    // ever reused across invocations, a later run that binds the same port can
    // load stale compiled test code from an earlier run. Before reusing it,
    // either add a per-invocation validator to those responses or put a
    // per-invocation token in the asset URLs.
    return _fileSystem.systemTempDirectory.createTempSync('flutter_tools_chrome_device.');
  }

  /// Launch a Chromium browser to a particular `host` page.
  ///
  /// [headless] defaults to false, and controls whether we open a headless or
  /// a "headful" browser.
  ///
  /// [debugPort] is Chrome's debugging protocol port. If null, a random free
  /// port is picked automatically.
  ///
  /// [skipCheck] does not attempt to make a devtools connection before returning.
  ///
  /// [webBrowserFlags] add arbitrary browser flags.
  ///
  /// [webBrowserDefaultFlags] controls Flutter's convenience browser launch flags.
  /// Essential flags (`--user-data-dir`, `--remote-debugging-port`) are always applied.
  ///
  /// [webBrowserOmitFlags] omits specific Flutter default flags by switch name.
  Future<Chromium> launch(
    String url, {
    bool headless = false,
    int? debugPort,
    bool skipCheck = false,
    Directory? cacheDir,
    List<String> webBrowserFlags = const <String>[],
    bool webBrowserDefaultFlags = true,
    List<String> webBrowserOmitFlags = const <String>[],
  }) async {
    if (currentCompleter.isCompleted) {
      throwToolExit('Only one instance of chrome can be started.');
    }

    if (_logger.isVerbose) {
      _logger.printTrace(
        'Launching Chromium (url = $url, headless = $headless, skipCheck = $skipCheck, debugPort = $debugPort)',
      );
    }

    final String chromeExecutable = _browserFinder(_platform, _fileSystem, _processManager);

    if (_logger.isVerbose) {
      _logger.printTrace('Will use Chromium executable at $chromeExecutable');

      if (!_platform.isWindows) {
        // The "--version" argument is not supported on Windows.
        final ProcessResult versionResult = await _processManager.run(<String>[
          chromeExecutable,
          '--version',
        ]);
        _logger.printTrace('Using ${versionResult.stdout}');
      }
    }

    final Directory userDataDir = _createUserDataDirectory(webBrowserFlags);

    if (cacheDir != null) {
      // Seed data dir with previous state.
      _restoreUserSessionInformation(cacheDir, userDataDir);
    }

    List<String> buildArgs(int port) => <String>[
      chromeExecutable,
      // Using a tmp directory ensures that a new instance of chrome launches
      // allowing for the remote debug port to be enabled.
      '--user-data-dir=${userDataDir.path}',
      '--remote-debugging-port=$port',
      ..._resolveDefaultBrowserFlags(
        webBrowserDefaultFlags: webBrowserDefaultFlags,
        webBrowserOmitFlags: webBrowserOmitFlags,
        webBrowserFlags: webBrowserFlags,
      ),

      // SwiftShader support on ARM macs is disabled until they upgrade to a newer
      // version of LLVM, see https://issuetracker.google.com/issues/165000222. In
      // headless Chrome, the default is to use SwiftShader as a software renderer
      // for WebGL contexts. In order to work around this limitation, we can force
      // GPU rendering with this flag.
      if (_isMacosArm && headless) '--use-angle=metal',

      // TODO(kevmoo): Refactor Chrome argument construction to share code across spawning locations.
      if (headless) ...<String>[
        '--no-sandbox',
        '--headless',
        // Only supply default 1024x1024 window size if caller has not specified a custom --window-size.
        if (!webBrowserFlags.any((String flag) => flag.startsWith('--window-size=')))
          '--window-size=1024,1024',
        if (_platform.isLinux) ...<String>[
          '--use-gl=angle',
          '--use-angle=swiftshader',
          '--enable-unsafe-swiftshader',
          '--disable-gpu-sandbox',
        ],
      ],
      ...webBrowserFlags,
      url,
    ];

    final _SpawnResult(:Process process, :int port, :String host, :Iterable<String> logBuffer) =
        await _spawnChromiumProcess(buildArgs, debugPort);

    // When the process exits, copy the user settings back to the provided data-dir.
    if (cacheDir != null) {
      unawaited(
        process.exitCode.whenComplete(() {
          _cacheUserSessionInformation(userDataDir, cacheDir);
          // cleanup temp dir
          try {
            userDataDir.deleteSync(recursive: true);
          } on FileSystemException {
            // ignore
          }
        }),
      );
    }
    final connectionHost = host.contains(':') && !host.startsWith('[') ? '[$host]' : host;
    return connect(
      Chromium(
        port,
        ChromeConnection(connectionHost, port),
        url: url,
        process: process,
        chromiumLauncher: this,
        logger: _logger,
        logBuffer: logBuffer,
      ),
      skipCheck,
    );
  }

  /// Flutter convenience flags passed to Chrome unless the user opts out.
  List<String> get _flutterDefaultBrowserFlags => <String>[
    // When the DevTools has focus we don't want to slow down the application.
    '--disable-background-timer-throttling',
    '--disable-renderer-backgrounding',
    '--disable-background-networking',
    '--disable-sync',
    '--disable-client-side-phishing-detection',
    '--disable-notifications',
    ...kGcmDisabledFlags,
    // Since we are using a temp profile, disable features that slow the
    // Chrome launch.
    '--disable-extensions',
    '--disable-popup-blocking',
    '--bwsi',
    '--no-first-run',
    '--no-default-browser-check',
    '--disable-default-apps',
    '--disable-translate',
    '--password-store=basic',
    if (_platform.isMacOS) '--use-mock-keychain',

    // Remove the search engine choice screen. It's irrelevant for app
    // debugging purposes.
    // See: https://github.com/flutter/flutter/issues/153928
    '--disable-search-engine-choice-screen',
  ];

  /// Returns the switch name of a Chrome flag, including the leading `--`.
  String _chromeFlagName(String flag) {
    var normalized = flag;
    if (!normalized.startsWith('--')) {
      normalized = '--$normalized';
    }
    final int separator = normalized.indexOf('=');
    return separator == -1 ? normalized : normalized.substring(0, separator);
  }

  /// Builds the Flutter default flags after applying omit and user overrides.
  List<String> _resolveDefaultBrowserFlags({
    required bool webBrowserDefaultFlags,
    required List<String> webBrowserOmitFlags,
    required List<String> webBrowserFlags,
  }) {
    if (!webBrowserDefaultFlags) {
      return const <String>[];
    }
    // Omit by switch name so `--password-store` matches `--password-store=basic`.
    final omitted = <String>{for (final String flag in webBrowserOmitFlags) _chromeFlagName(flag)};
    // A user flag with the same switch replaces the Flutter default.
    final userFlagNames = <String>{
      for (final String flag in webBrowserFlags) _chromeFlagName(flag),
    };
    return <String>[
      for (final String flag in _flutterDefaultBrowserFlags)
        if (!omitted.contains(_chromeFlagName(flag)) &&
            !userFlagNames.contains(_chromeFlagName(flag)))
          flag,
    ];
  }

  /// Spawns Chromium, retrying on known failures.
  ///
  /// If [debugPort] is null, `--remote-debugging-port=0` is passed so Chromium
  /// binds to an ephemeral port allocated atomically by the OS kernel, avoiding
  /// TOCTOU race conditions.
  Future<_SpawnResult> _spawnChromiumProcess(
    List<String> Function(int port) buildArgs,
    int? debugPort,
  ) async {
    // Keep attempting to launch the browser until one of:
    // - Chrome launched successfully, in which case we just return from the loop.
    // - The tool reached the maximum retry count, in which case we throw ToolExit.
    const kMaxRetries = 3;
    var retry = 0;
    while (true) {
      final int requestedPort = debugPort ?? 0;
      final List<String> args = buildArgs(requestedPort);
      final Process process = await _processManager.start(args);
      final logBuffer = ListQueue<String>(200);

      void addLog(String type, String line) {
        _logger.printTrace('[CHROME]: $line');
        final logLine = '[$type]: $line';
        logBuffer.add(logLine);
        if (logBuffer.length > 200) {
          logBuffer.removeFirst();
        }
      }

      final StreamSubscription<String> stdoutSub = process.stdout.transform(utf8LineDecoder).listen(
        (String line) {
          addLog('CHROME STDOUT', line);
        },
      );

      final devToolsListening = Completer<({String host, int port})>();
      var hitGlibcBug = false;
      var shouldRetry = false;

      final StreamSubscription<String>
      stderrSub = process.stderr.transform(utf8LineDecoder).listen((String line) {
        if (_isDbusError(line)) {
          return;
        }
        addLog('CHROME STDERR', line);
        if (line.contains(_kGlibcError)) {
          hitGlibcBug = true;
          shouldRetry = true;
        }
        if (line.startsWith('DevTools listening')) {
          if (!devToolsListening.isCompleted) {
            final RegExpMatch? devToolsMatch = RegExp(r'DevTools listening on (ws://[^\s]+)')
                .firstMatch(line);
            if (devToolsMatch != null) {
              final Uri devToolsUri = Uri.parse(devToolsMatch.group(1)!);
              devToolsListening.complete((host: devToolsUri.host, port: devToolsUri.port));
            } else if (requestedPort != 0) {
              devToolsListening.complete((host: 'localhost', port: requestedPort));
            } else {
              devToolsListening.completeError(
                Exception(
                  'Chrome reported "DevTools listening" but failed to provide WebSocket URL: $line',
                ),
              );
            }
          }
        }
        // Chromium stays alive after failing to bind the debugging port, so
        // neither "DevTools listening" nor process exit will ever unblock us.
        if (line.contains(_kDevToolsServerFailure)) {
          if (!devToolsListening.isCompleted) {
            devToolsListening.completeError(
              Exception(
                requestedPort == 0
                    ? 'Chrome failed to start the DevTools server.'
                    : 'Chrome failed to start the DevTools server on port $requestedPort.',
              ),
            );
          }
        }
      });

      // Handle premature process exit.
      unawaited(
        process.exitCode.then((int code) {
          if (!devToolsListening.isCompleted) {
            devToolsListening.completeError(
              Exception('Chrome process exited with code $code before DevTools listening.'),
            );
          }
        }),
      );

      ({String host, int port})? boundAddress;
      try {
        boundAddress = await devToolsListening.future.timeout(
          kDevToolsListeningTimeout,
          onTimeout: () => throw Exception(
            'Chrome did not report "DevTools listening" within '
            '${kDevToolsListeningTimeout.inSeconds} seconds.',
          ),
        );
      } on Object catch (error) {
        if (retry >= kMaxRetries) {
          logBuffer.forEach(_logger.printError);
          _logger.printError(
            'Failed to launch browser after $kMaxRetries tries. Command used to launch it: ${args.join(' ')}',
          );
          // The process may still be alive (e.g. DevTools server failure or
          // timeout). Don't leave it behind.
          process.kill();
          throwToolExit(
            'Failed to launch browser. Make sure you are using an up-to-date '
            'Chrome or Edge. Otherwise, consider using -d web-server instead '
            'and filing an issue at https://github.com/flutter/flutter/issues\n'
            'Error: $error',
          );
        }
        shouldRetry = true;
      }

      if (!hitGlibcBug && !shouldRetry && boundAddress != null) {
        final (:String host, :int port) = boundAddress;
        return _SpawnResult(process, port, host, logBuffer);
      }

      retry += 1;

      // Clean up subscriptions. Not awaited: nothing depends on the pipes being
      // fully torn down before the next attempt, and cancelling a completed
      // subscription can return a root-zone future.
      unawaited(stdoutSub.cancel());
      unawaited(stderrSub.cancel());

      // Terminate the failed browser process so it releases its debugging port
      // and profile lock before the next attempt starts.
      process.kill();
      await process.exitCode.timeout(
        const Duration(seconds: 2),
        onTimeout: () {
          ProcessSignal.sigkill.kill(process);
          return 137;
        },
      );
    }
  }

  // This is a directory which Chrome uses to store cookies, preferences and
  // other session data.
  String get _chromeDefaultPath => _fileSystem.path.join('Default');

  // This is a JSON file which contains configuration from the browser session,
  // such as window position. It is located under the Chrome data-dir folder.
  String get _preferencesPath => _fileSystem.path.join('Default', 'preferences');

  /// Copy Chrome user information from a Chrome session into a per-project
  /// cache.
  ///
  /// More detailed docs of the Chrome user preferences store exists here:
  /// https://www.chromium.org/developers/design-documents/preferences.
  ///
  /// This intentionally skips the Cache, Code Cache, and GPUCache directories.
  /// While we're not sure exactly what is in them, this constitutes nearly 1 GB
  /// of data for a fresh flutter run and adds significant overhead to all startups.
  /// For workflows that may require this data, using the start-paused flag and
  /// dart debug extension with a user controlled browser profile will lead to a
  /// better experience.
  void _cacheUserSessionInformation(Directory userDataDir, Directory cacheDir) {
    final Directory targetChromeDefault = _fileSystem.directory(
      _fileSystem.path.join(cacheDir.path, _chromeDefaultPath),
    );
    final Directory sourceChromeDefault = _fileSystem.directory(
      _fileSystem.path.join(userDataDir.path, _chromeDefaultPath),
    );
    if (sourceChromeDefault.existsSync()) {
      targetChromeDefault.createSync(recursive: true);
      try {
        copyDirectory(
          sourceChromeDefault,
          targetChromeDefault,
          shouldCopyDirectory: _isNotCacheDirectory,
        );
      } on FileSystemException catch (err) {
        // This is a best-effort update. Display the message in case the failure is relevant.
        // one possible example is a file lock due to multiple running chrome instances.
        _logger.printError('Failed to save Chrome preferences: $err');
      }
    }

    final File targetPreferencesFile = _fileSystem.file(
      _fileSystem.path.join(cacheDir.path, _preferencesPath),
    );
    final File sourcePreferencesFile = _fileSystem.file(
      _fileSystem.path.join(userDataDir.path, _preferencesPath),
    );

    if (sourcePreferencesFile.existsSync()) {
      targetPreferencesFile.parent.createSync(recursive: true);
      // If the file contains a crash string, remove it to hide the popup on next run.
      final String contents = sourcePreferencesFile.readAsStringSync();
      targetPreferencesFile.writeAsStringSync(
        contents.replaceFirst('"exit_type":"Crashed"', '"exit_type":"Normal"'),
      );
    }
  }

  /// Restore Chrome user information from a per-project cache into Chrome's
  /// user data directory.
  void _restoreUserSessionInformation(Directory cacheDir, Directory userDataDir) {
    final Directory sourceChromeDefault = _fileSystem.directory(
      _fileSystem.path.join(cacheDir.path, _chromeDefaultPath),
    );
    final Directory targetChromeDefault = _fileSystem.directory(
      _fileSystem.path.join(userDataDir.path, _chromeDefaultPath),
    );
    try {
      if (sourceChromeDefault.existsSync()) {
        targetChromeDefault.createSync(recursive: true);
        copyDirectory(
          sourceChromeDefault,
          targetChromeDefault,
          shouldCopyDirectory: _isNotCacheDirectory,
        );
      }
    } on FileSystemException catch (err) {
      _logger.printError('Failed to restore Chrome preferences: $err');
    }
  }

  // Cache, Code Cache, and GPUCache are nearly 1GB of data.
  //
  // Skipping `Cache` and `Code Cache` also keeps Chrome's HTTP cache from
  // outliving a launch, which `flutter test --platform chrome` depends on. See
  // the warning in [_createUserDataDirectory].
  bool _isNotCacheDirectory(Directory directory) {
    return !directory.path.endsWith('Cache') &&
        !directory.path.endsWith('Code Cache') &&
        !directory.path.endsWith('GPUCache');
  }

  /// Connect to the [chrome] instance, testing the connection if
  /// [skipCheck] is set to false.
  @visibleForTesting
  Future<Chromium> connect(Chromium chrome, bool skipCheck) async {
    // The connection is lazy. Try a simple call to make sure the provided
    // connection is valid.
    if (!skipCheck) {
      try {
        await chrome._validateChromeConnection();
      } on Exception catch (error, stackTrace) {
        _logger.printError('$error', stackTrace: stackTrace);
        await chrome.close();
        throwToolExit('Unable to connect to Chrome debug port: ${chrome.debugPort}\n $error');
      }
    }
    currentCompleter.complete(chrome);
    return chrome;
  }

  Future<Chromium> get connectedInstance => currentCompleter.future;
}

/// A class for managing an instance of a Chromium browser.
class Chromium {
  Chromium(
    this.debugPort,
    this.chromeConnection, {
    this.url,
    required this._process,
    required this._chromiumLauncher,
    required this._logger,
    this._logBuffer = const <String>[],
  }) {
    unawaited(
      _process.exitCode.then((int code) {
        if (!_didClose && code != 0) {
          _logger.printError(
            'Chrome process PID $pid exited unexpectedly with code $code.\n'
            'Last 200 lines of Chrome output:\n'
            '${_logBuffer.join('\n')}',
          );
        }
      }),
    );
  }

  final String? url;
  final int debugPort;
  final Process _process;
  final ChromeConnection chromeConnection;
  final ChromiumLauncher _chromiumLauncher;
  final Logger _logger;
  final Iterable<String> _logBuffer;
  var _hasValidChromeConnection = false;
  var _didClose = false;

  /// Resolves to browser's main process' exit code, when the browser exits.
  Future<int> get onExit async => _process.exitCode;

  /// The main Chromium process that represents this instance of Chromium.
  ///
  /// Killing this process should result in the browser exiting.
  @visibleForTesting
  Process get process => _process;

  /// The process ID of this Chromium instance.
  int get pid => _process.pid;

  /// Gets the first Chrome tab in order to verify that the connection to
  /// the Chrome debug protocol is working properly.
  ///
  /// Retries getting tabs from Chrome for a few seconds and retries finding
  /// the tab a few times. This reduces flakes caused by Chrome not returning
  /// correct output if the call was too close to the start.
  //
  // TODO(ianh): remove the timeouts here, they violate our style guide.
  // (We should just keep waiting forever, and print a warning when it's
  // taking too long.)
  Future<void> _validateChromeConnection() async {
    const retryFor = Duration(seconds: 2);
    const attempts = 5;

    for (var i = 1; i <= attempts; i++) {
      try {
        final List<ChromeTab> tabs = await chromeConnection
            .getTabs(retryFor: retryFor)
            .timeout(const Duration(seconds: 20));

        if (tabs.isNotEmpty) {
          _hasValidChromeConnection = true;
          return;
        }
        if (i == attempts) {
          return;
        }
      } on ConnectionException catch (_) {
        if (i == attempts) {
          rethrow;
        }
      } on IOException {
        if (i == attempts) {
          rethrow;
        }
      } on TimeoutException {
        if (i == attempts) {
          rethrow;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
  }

  /// Closes all connections to the browser and asks the browser to exit.
  Future<void> close() async {
    _didClose = true;
    if (_logger.isVerbose) {
      _logger.printTrace('Shutting down Chromium.');
    }
    if (_chromiumLauncher.hasChromeInstance) {
      _chromiumLauncher.currentCompleter = Completer<Chromium>();
    }

    // Send a command to shut down the browser cleanly.
    Duration sigtermDelay = Duration.zero;
    if (_hasValidChromeConnection) {
      try {
        final ChromeTab? tab = await getChromeTabGuarded(
          chromeConnection,
          (_) => true,
          retryFor: const Duration(seconds: 1),
        ).timeout(kBrowserCloseTimeout);
        if (tab != null) {
          final WipConnection wipConnection = await tab.connect().timeout(kBrowserCloseTimeout);
          // Chrome may exit before its reply arrives, so race the reply
          // against process exit to avoid waiting out the timeout.
          await Future.any<void>(<Future<void>>[
            wipConnection.sendCommand('Browser.close'),
            _process.exitCode,
          ]).timeout(kBrowserCloseTimeout);
          await wipConnection.close();
          sigtermDelay = const Duration(seconds: 1);
        }
      } on TimeoutException {
        _logger.printTrace(
          'Chrome did not complete a graceful shutdown within '
          '${kBrowserCloseTimeout.inSeconds}s. Falling back to SIGTERM.',
        );
      } on IOException catch (_) {
        // Chrome is not responding to the debug protocol and probably has
        // already been closed.
      } on Object catch (_) {}
    }
    chromeConnection.close();
    _hasValidChromeConnection = false;

    // If the browser close command did not shut down the process, then try to
    // exit Chromium using SIGTERM.
    await _process.exitCode.timeout(
      sigtermDelay,
      onTimeout: () {
        ProcessSignal.sigterm.kill(_process);
        return 0;
      },
    );
    // If the process still has not ended, then use SIGKILL. Wait up to 5
    // seconds for Chromium to exit before falling back to SIGKILL and then to
    // a warning message.
    await _process.exitCode.timeout(
      const Duration(seconds: 5),
      onTimeout: () {
        _logger.printWarning(
          'Failed to exit Chromium (pid: ${_process.pid}) using SIGTERM. Will try '
          'sending SIGKILL instead.',
        );
        ProcessSignal.sigkill.kill(_process);
        return _process.exitCode.timeout(
          const Duration(seconds: 5),
          onTimeout: () async {
            _logger.printWarning(
              'Failed to exit Chromium (pid: ${_process.pid}) using SIGKILL. Giving '
              'up. Will continue, assuming Chromium has exited successfully, but '
              'it is possible that this left a dangling Chromium process running '
              'on the system.',
            );
            return 0;
          },
        );
      },
    );
  }
}

/// Wrapper for [ChromeConnection.getTab] that will catch any [IOException] or
/// [StateError], delegate it to the [onIoError] callback, and return null.
///
/// This is useful for callers who are want to retrieve a [ChromeTab], but
/// are okay with the operation failing (e.g. due to an network IO issue or
/// the Chrome process no longer existing).
Future<ChromeTab?> getChromeTabGuarded(
  ChromeConnection chromeConnection,
  bool Function(ChromeTab tab) accept, {
  Duration? retryFor,
  void Function(Object error, StackTrace stackTrace)? onIoError,
}) async {
  try {
    return await asyncGuard(() => chromeConnection.getTab(accept, retryFor: retryFor));
  } on IOException catch (error, stackTrace) {
    if (onIoError != null) {
      onIoError(error, stackTrace);
    }
    return null;
    // The underlying HttpClient will throw a StateError when it tries to
    // perform a request despite the connection already being closed.
  } on StateError catch (error, stackTrace) {
    if (onIoError != null) {
      onIoError(error, stackTrace);
    }
    return null;
  }
}

class _SpawnResult {
  _SpawnResult(this.process, this.port, this.host, this.logBuffer);
  final Process process;
  final int port;
  final String host;
  final Iterable<String> logBuffer;
}
