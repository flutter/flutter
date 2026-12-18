// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:math' as math;

import 'package:file/file.dart';
import 'package:meta/meta.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:webdriver/async_io.dart' as async_io;

import '../application_package.dart';
import '../asset.dart';
import '../base/common.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/utils.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../device.dart';
import '../features.dart' show FeatureFlags;
import '../hook_runner.dart' show FlutterHookRunner;
import '../project.dart';
import '../resident_runner.dart';
import '../run_cold.dart';
import '../run_hot.dart';
import '../web/chrome_constants.dart';
import '../web/web_debug_config.dart';
import 'drive_service.dart';

/// An implementation of the driver service for web debug and release applications.
class WebDriverService extends DriverService {
  WebDriverService({
    required this._analytics,
    required this._applicationPackageFactory,
    required this._assetBundleFactory,
    required this.buildSystem,
    required this.buildTargets,
    required this._dartSdkPath,
    required this._featureFlags,
    required super.toolContext,
    @visibleForTesting this._debugConnectionTimeout = const Duration(seconds: 30),
    this._flutterHookRunner,
  });

  final Analytics _analytics;
  final ApplicationPackageFactory _applicationPackageFactory;
  final AssetBundleFactory _assetBundleFactory;
  final BuildSystem buildSystem;
  final BuildTargets buildTargets;
  final String _dartSdkPath;
  final Duration _debugConnectionTimeout;
  final FeatureFlags _featureFlags;
  final FlutterHookRunner? _flutterHookRunner;

  late ResidentRunner _residentRunner;
  late final Completer<DebugConnectionInfo> _connectionInfoCompleter;
  late final Future<void> _runComplete;
  Uri? _webUri;

  @visibleForTesting
  Uri? get webUri => _webUri;

  /// The result of [ResidentRunner.run].
  ///
  /// This is expected to stay `null` throughout the test, as the application
  /// must be running until [stop] is called. If it becomes non-null, it likely
  /// indicates a bug.
  int? _runResult;

  @override
  Future<void> start(
    BuildInfo buildInfo,
    Device device,
    DebuggingOptions debuggingOptions, {
    File? applicationBinary,
    String? route,
    String? userIdentifier,
    String? mainPath,
    Map<String, Object> platformArgs = const <String, Object>{},
  }) async {
    final ToolContext(:FileSystem fs, :FlutterProjectFactory projectFactory) = toolContext;
    final FlutterProject flutterProject = projectFactory.fromDirectory(fs.currentDirectory);
    final resolvedDebuggingOptions = buildInfo.isRelease
        ? DebuggingOptions.disabled(
            buildInfo,
            platformOptions: <PlatformDebuggingOptions>[debuggingOptions.webConfig],
          )
        : DebuggingOptions.enabled(
            buildInfo,
            disablePortPublication: debuggingOptions.disablePortPublication,
            platformOptions: <PlatformDebuggingOptions>[debuggingOptions.webConfig],
          );
    final FlutterDevice flutterDevice = await device.createFlutterDevice(
      buildInfo: buildInfo,
      debuggingOptions: resolvedDebuggingOptions,
      flutterProject: flutterProject,
      platformArgs: platformArgs,
      toolContext: toolContext,
      userIdentifier: userIdentifier,
    );
    final String target = mainPath ?? fs.path.join('lib', 'main.dart');
    if (flutterDevice.usesHotRunner(hotMode: true)) {
      _residentRunner = HotRunner(
        <FlutterDevice>[flutterDevice],
        analytics: _analytics,
        applicationPackageFactory: _applicationPackageFactory,
        assetBundleFactory: _assetBundleFactory,
        buildSystem: buildSystem,
        buildTargets: buildTargets,
        dartBuilder: _flutterHookRunner,
        debuggingOptions: resolvedDebuggingOptions,
        featureFlags: _featureFlags,
        target: target,
        toolContext: toolContext,
        xcode: null,
      );
    } else {
      _residentRunner = ColdRunner(
        <FlutterDevice>[flutterDevice],
        analytics: _analytics,
        applicationPackageFactory: _applicationPackageFactory,
        assetBundleFactory: _assetBundleFactory,
        buildSystem: buildSystem,
        buildTargets: buildTargets,
        dartBuilder: _flutterHookRunner,
        debuggingOptions: resolvedDebuggingOptions,
        featureFlags: _featureFlags,
        target: target,
        toolContext: toolContext,
        xcode: null,
      );
    }
    final appStartedCompleter = Completer<void>.sync();
    _connectionInfoCompleter = Completer<DebugConnectionInfo>();
    final Future<int?> runFuture = _residentRunner.run(
      appStartedCompleter: appStartedCompleter,
      connectionInfoCompleter: _connectionInfoCompleter,
      route: route,
    );

    _runComplete = runFuture.then<void>((int? result) {
      _runResult = result;
    });

    var isAppStarted = false;
    await Future.any(<Future<void>>[
      _runComplete,
      appStartedCompleter.future.then<void>((_) {
        isAppStarted = true;
      }),
    ]);

    if (_runResult != null) {
      throwToolExit(
        'Application exited before the test started. Check web driver logs '
        'for possible application-side errors.',
      );
    }

    if (!isAppStarted) {
      throwToolExit('Failed to start application');
    }

    if (_residentRunner.uri == null) {
      throwToolExit('Unable to connect to the app. URL not available.');
    }

    if (debuggingOptions.webConfig.launchUrl case final String launchUrl) {
      // It should throw an error if the provided url is invalid so no tryParse
      _webUri = Uri.parse(launchUrl);
    } else {
      _webUri = _residentRunner.uri;
    }
  }

  @override
  Future<int> startTest(String testFile, DriveTestSpecification spec) async {
    final ToolContext(:Logger logger, :Platform platform, :ProcessUtils processUtils) = toolContext;
    late async_io.WebDriver webDriver;
    final Browser browser = Browser.fromCliName(spec.browserName);
    final isAndroidChrome = browser == Browser.androidChrome;
    final List<String>? browserDimension = spec.browserDimension;
    late int width;
    late int height;
    Map<String, Object?>? mobileEmulation;

    // Do not resize Android Chrome browser.
    // For PC Chrome use mobileEmulation if dpr is provided.
    if (!isAndroidChrome && browserDimension != null) {
      try {
        final int len = browserDimension.length;
        if (len != 2 && len != 3) {
          throw const FormatException();
        }
        width = int.parse(browserDimension[0]);
        height = int.parse(browserDimension[1]);
        if (len == 3) {
          mobileEmulation = <String, Object?>{
            'deviceMetrics': <String, Object?>{
              'width': width,
              'height': height,
              'pixelRatio': double.parse(browserDimension[2]),
            },
            'userAgent':
                'Mozilla/5.0 (Linux; Android 15) AppleWebKit/537.36 (KHTML, '
                'like Gecko) Chrome/131.0.6778.200 Mobile Safari/537.36',
          };
        }
      } on FormatException {
        throwToolExit('Browser dimension is invalid. Try --browser-dimension=1600x1024[@1]');
      }
    }

    try {
      webDriver = await async_io.createDriver(
        uri: Uri.parse('http://localhost:${spec.driverPort}/'),
        desired: getDesiredCapabilities(
          browser,
          spec.headless,
          platform: platform,
          webBrowserFlags: spec.webBrowserFlags,
          chromeBinary: spec.chromeBinary,
          mobileEmulation: mobileEmulation,
        ),
      );
    } on SocketException catch (error) {
      logger.printTrace('$error');
      throwToolExit(
        'Unable to start a WebDriver session for web testing.\n'
        'Make sure you have the correct WebDriver server (e.g. chromedriver) running at ${spec.driverPort}.\n'
        'For instructions on how to obtain and run a WebDriver server, see:\n'
        'https://flutter.dev/to/integration-test-on-web\n',
      );
    } on async_io.WebDriverException catch (error) {
      // The WebDriver server is reachable, but it could not create a browser
      // session. This typically happens when the browser fails to launch, when
      // the browser and WebDriver server versions do not match, or when the
      // session request times out.
      throwToolExit(
        'Unable to start a WebDriver session for web testing.\n'
        'The WebDriver server running at ${spec.driverPort} could not create a browser session:\n'
        '$error\n'
        'Make sure the WebDriver server matches --browser-name=${spec.browserName}, '
        'the browser is installed, and its version is compatible with the WebDriver server '
        '(e.g. chromedriver must match the installed Chrome version).\n'
        'For instructions on how to obtain and run a WebDriver server, see:\n'
        'https://flutter.dev/to/integration-test-on-web\n',
      );
    }

    try {
      if (!isAndroidChrome && browserDimension != null) {
        final async_io.Window window = await webDriver.window;
        await window.setLocation(const math.Point<int>(0, 0));
        await window.setSize(math.Rectangle<int>(0, 0, width, height));
      }

      Uri? vmServiceUri;
      if (_residentRunner.supportsServiceProtocol) {
        if (!_connectionInfoCompleter.isCompleted) {
          // DWDS creates the debug service only after a browser loads the web app.
          // Navigate before starting the driver process so VM_SERVICE_URL is available
          // in the driver script's environment.
          final Uri targetUri = isAndroidChrome && spec.androidEmulator!
              ? _webUri!.replace(host: '10.0.2.2')
              : _webUri!;
          // `FlutterDriver.connect()` reloads, so `main()` runs twice.
          await webDriver.get(targetUri.toString());
        }
        final Status status = logger.startProgress('Waiting for connection from debug service...');
        try {
          final DebugConnectionInfo connectionInfo = await Future.any(<Future<DebugConnectionInfo>>[
            _connectionInfoCompleter.future,
            _runComplete.then(
              (_) => throwToolExit(
                'Application exited before the test started. Check web driver logs '
                'for possible application-side errors.',
              ),
            ),
          ]).timeout(_debugConnectionTimeout);
          vmServiceUri = connectionInfo.wsUri;
        } on TimeoutException {
          logger.printWarning(
            'Timed out waiting for connection from web debug service. '
            'Proceeding without VM_SERVICE_URL.',
          );
        } finally {
          status.stop();
        }
      }

      final environment = <String, String>{
        ...platform.environment,
        'FLUTTER_WEB_URL': _webUri.toString(),
        ..._additionalDriverEnvironment(webDriver, spec.browserName, spec.androidEmulator),
      };
      if (vmServiceUri != null) {
        environment['VM_SERVICE_URL'] = vmServiceUri.toString();
      } else {
        environment.remove('VM_SERVICE_URL');
      }

      return await processUtils.stream(<String>[
        _dartSdkPath,
        ...spec.arguments,
        testFile,
      ], environment: environment);
    } finally {
      await webDriver.quit();
    }
  }

  @override
  Future<void> stop({String? userIdentifier}) async {
    final appDidFinishPrematurely = _runResult != null;
    await _residentRunner.exitApp();
    await _runComplete;

    if (appDidFinishPrematurely) {
      throwToolExit(
        'Application exited before the test finished. Check web driver logs '
        'for possible application-side errors.',
      );
    }
  }

  Map<String, String> _additionalDriverEnvironment(
    async_io.WebDriver webDriver,
    String? browserName,
    bool? androidEmulator,
  ) {
    return <String, String>{
      'DRIVER_SESSION_ID': webDriver.id,
      'DRIVER_SESSION_URI': webDriver.uri.toString(),
      'DRIVER_SESSION_SPEC': webDriver.spec.toString(),
      'DRIVER_SESSION_CAPABILITIES': json.encode(webDriver.capabilities),
      'SUPPORT_TIMELINE_ACTION': (Browser.fromCliName(browserName) == Browser.chrome).toString(),
      'FLUTTER_WEB_TEST': 'true',
      'ANDROID_CHROME_ON_EMULATOR':
          (Browser.fromCliName(browserName) == Browser.androidChrome && androidEmulator!)
              .toString(),
    };
  }

  @override
  Future<void> reuseApplication(
    Uri vmServiceUri,
    Device device,
    DebuggingOptions debuggingOptions,
  ) async {
    throwToolExit('--use-existing-app is not supported with flutter web driver');
  }
}

/// A list of supported browsers.
enum Browser implements CliEnum {
  /// Chrome on Android: https://developer.chrome.com/docs/multidevice/android/
  androidChrome,

  /// Chrome: https://www.google.com/chrome/
  chrome,

  /// Edge: https://www.microsoft.com/edge
  edge,

  /// Firefox: https://www.mozilla.org/en-US/firefox/
  firefox,

  /// Safari in iOS: https://www.apple.com/safari/
  iosSafari,

  /// Safari in macOS: https://www.apple.com/safari/
  safari;

  @override
  String get helpText => switch (this) {
    androidChrome => 'Chrome on Android (see also "--android-emulator").',
    chrome => 'Google Chrome on this computer (see also "--chrome-binary").',
    edge => 'Microsoft Edge on this computer (Windows only).',
    firefox => 'Mozilla Firefox on this computer.',
    iosSafari => 'Apple Safari on an iOS device.',
    safari => 'Apple Safari on this computer (macOS only).',
  };

  @override
  String get cliName => kebabCase(name);

  static Browser fromCliName(String? value) => values.singleWhere(
    (Browser element) => element.cliName == value,
    orElse: () => throw UnsupportedError('Browser $value not supported'),
  );
}

/// Returns desired capabilities for given [browser], [headless], [chromeBinary]
/// and [webBrowserFlags].
@visibleForTesting
Map<String, Object?> getDesiredCapabilities(
  Browser browser,
  bool? headless, {
  required Platform platform,
  String? chromeBinary,
  Map<String, Object?>? mobileEmulation,
  List<String> webBrowserFlags = const <String>[],
}) => switch (browser) {
  Browser.chrome => <String, Object?>{
    'acceptInsecureCerts': true,
    'browserName': 'chrome',
    'goog:loggingPrefs': <String, String>{
      async_io.LogType.browser: 'INFO',
      async_io.LogType.performance: 'ALL',
    },
    'goog:chromeOptions': <String, Object?>{
      'w3c': true,
      'args': <String>[
        '--bwsi',
        '--disable-background-timer-throttling',
        '--disable-renderer-backgrounding',
        '--disable-background-networking',
        '--disable-sync',
        '--disable-client-side-phishing-detection',
        '--disable-notifications',
        ...kGcmDisabledFlags,
        '--disable-default-apps',
        '--disable-extensions',
        '--disable-popup-blocking',
        '--disable-translate',
        '--no-default-browser-check',
        '--no-sandbox',
        '--no-first-run',
        '--password-store=basic',
        if (platform.isMacOS) '--use-mock-keychain',
        '--disable-search-engine-choice-screen',
        if (headless!) ...<String>[
          '--headless',
          if (platform.isLinux) ...<String>[
            '--use-gl=angle',
            '--use-angle=swiftshader',
            '--enable-unsafe-swiftshader',
            '--disable-gpu-sandbox',
          ],
        ],
        ...webBrowserFlags,
      ],
      'perfLoggingPrefs': <String, String>{
        'traceCategories':
            'devtools.timeline,'
            'v8,blink.console,benchmark,blink,'
            'blink.user_timing',
      },
      'binary': ?chromeBinary,
      'mobileEmulation': ?mobileEmulation,
    },
  },
  Browser.firefox => <String, Object?>{
    'acceptInsecureCerts': true,
    'browserName': 'firefox',
    'moz:firefoxOptions': <String, Object?>{
      'args': <String>[if (headless!) '-headless', ...webBrowserFlags],
      'prefs': <String, Object?>{
        'dom.file.createInChild': true,
        'dom.timeout.background_throttling_max_budget': -1,
        'media.autoplay.default': 0,
        'media.gmp-manager.url': '',
        'media.gmp-provider.enabled': false,
        'network.captive-portal-service.enabled': false,
        'security.insecure_field_warning.contextual.enabled': false,
        'test.currentTimeOffsetSeconds': 11491200,
      },
      'log': <String, String>{'level': 'trace'},
    },
  },
  Browser.edge => <String, Object?>{'acceptInsecureCerts': true, 'browserName': 'edge'},
  Browser.safari => <String, Object?>{'browserName': 'safari'},
  Browser.iosSafari => <String, Object?>{
    'platformName': 'ios',
    'browserName': 'safari',
    'safari:useSimulator': true,
  },
  Browser.androidChrome => <String, Object?>{
    'browserName': 'chrome',
    'platformName': 'android',
    'goog:chromeOptions': <String, Object?>{
      'androidPackage': 'com.android.chrome',
      'args': <String>['--disable-fullscreen', ...webBrowserFlags],
    },
  },
};
