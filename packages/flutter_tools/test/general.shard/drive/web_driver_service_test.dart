// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/net.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/tools/shader_compiler.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/devfs.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/drive/web_driver_service.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/run_cold.dart';
import 'package:flutter_tools/src/run_hot.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/vmservice.dart';
import 'package:flutter_tools/src/web/chrome_constants.dart';
import 'package:flutter_tools/src/web/devfs_config.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/web/web_device.dart';
import 'package:package_config/package_config.dart';
import 'package:test/fake.dart';
import 'package:unified_analytics/unified_analytics.dart';
import 'package:webdriver/sync_io.dart' as sync_io;

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/test_build_system.dart';

final kChromeArgs = <String>[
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
  if (io.Platform.isMacOS) '--use-mock-keychain',
  '--disable-search-engine-choice-screen',
];

void main() {
  test('getDesiredCapabilities Chrome with headless on', () {
    final expected = <String, dynamic>{
      'acceptInsecureCerts': true,
      'browserName': 'chrome',
      'goog:loggingPrefs': <String, String>{
        sync_io.LogType.browser: 'INFO',
        sync_io.LogType.performance: 'ALL',
      },
      'goog:chromeOptions': <String, dynamic>{
        'w3c': true,
        'args': <String>[
          ...kChromeArgs,
          '--headless',
          if (io.Platform.isLinux) ...<String>[
            '--use-gl=angle',
            '--use-angle=swiftshader',
            '--enable-unsafe-swiftshader',
            '--disable-gpu-sandbox',
          ],
        ],
        'perfLoggingPrefs': <String, String>{
          'traceCategories':
              'devtools.timeline,'
              'v8,blink.console,benchmark,blink,'
              'blink.user_timing',
        },
      },
    };

    expect(getDesiredCapabilities(Browser.chrome, true, platform: const LocalPlatform()), expected);
  });

  test('getDesiredCapabilities Chrome with headless off', () {
    const chromeBinary = 'random-binary';
    final expected = <String, dynamic>{
      'acceptInsecureCerts': true,
      'browserName': 'chrome',
      'goog:loggingPrefs': <String, String>{
        sync_io.LogType.browser: 'INFO',
        sync_io.LogType.performance: 'ALL',
      },
      'goog:chromeOptions': <String, dynamic>{
        'binary': chromeBinary,
        'w3c': true,
        'args': kChromeArgs,
        'perfLoggingPrefs': <String, String>{
          'traceCategories':
              'devtools.timeline,'
              'v8,blink.console,benchmark,blink,'
              'blink.user_timing',
        },
      },
    };

    expect(
      getDesiredCapabilities(
        Browser.chrome,
        false,
        platform: const LocalPlatform(),
        chromeBinary: chromeBinary,
      ),
      expected,
    );
  });

  test('getDesiredCapabilities Chrome with browser flags', () {
    const webBrowserFlags = <String>[
      '--autoplay-policy=no-user-gesture-required',
      '--incognito',
      '--auto-select-desktop-capture-source="Entire screen"',
    ];
    final expected = <String, dynamic>{
      'acceptInsecureCerts': true,
      'browserName': 'chrome',
      'goog:loggingPrefs': <String, String>{
        sync_io.LogType.browser: 'INFO',
        sync_io.LogType.performance: 'ALL',
      },
      'goog:chromeOptions': <String, dynamic>{
        'w3c': true,
        'args': <String>[
          ...kChromeArgs,
          '--autoplay-policy=no-user-gesture-required',
          '--incognito',
          '--auto-select-desktop-capture-source="Entire screen"',
        ],
        'perfLoggingPrefs': <String, String>{
          'traceCategories':
              'devtools.timeline,'
              'v8,blink.console,benchmark,blink,'
              'blink.user_timing',
        },
      },
    };

    expect(
      getDesiredCapabilities(
        Browser.chrome,
        false,
        platform: const LocalPlatform(),
        webBrowserFlags: webBrowserFlags,
      ),
      expected,
    );
  });

  test('getDesiredCapabilities Firefox with headless on', () {
    final expected = <String, dynamic>{
      'acceptInsecureCerts': true,
      'browserName': 'firefox',
      'moz:firefoxOptions': <String, dynamic>{
        'args': <String>['-headless'],
        'prefs': <String, dynamic>{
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
    };

    expect(
      getDesiredCapabilities(Browser.firefox, true, platform: const LocalPlatform()),
      expected,
    );
  });

  test('getDesiredCapabilities Firefox with headless off', () {
    final expected = <String, dynamic>{
      'acceptInsecureCerts': true,
      'browserName': 'firefox',
      'moz:firefoxOptions': <String, dynamic>{
        'args': <String>[],
        'prefs': <String, dynamic>{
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
    };

    expect(
      getDesiredCapabilities(Browser.firefox, false, platform: const LocalPlatform()),
      expected,
    );
  });

  test('getDesiredCapabilities Firefox with browser flags', () {
    const webBrowserFlags = <String>['-url=https://example.com', '-private'];
    final expected = <String, dynamic>{
      'acceptInsecureCerts': true,
      'browserName': 'firefox',
      'moz:firefoxOptions': <String, dynamic>{
        'args': <String>['-url=https://example.com', '-private'],
        'prefs': <String, dynamic>{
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
    };

    expect(
      getDesiredCapabilities(
        Browser.firefox,
        false,
        platform: const LocalPlatform(),
        webBrowserFlags: webBrowserFlags,
      ),
      expected,
    );
  });

  test('getDesiredCapabilities Edge', () {
    final expected = <String, dynamic>{'acceptInsecureCerts': true, 'browserName': 'edge'};

    expect(getDesiredCapabilities(Browser.edge, false, platform: const LocalPlatform()), expected);
  });

  test('getDesiredCapabilities macOS Safari', () {
    final expected = <String, dynamic>{'browserName': 'safari'};

    expect(
      getDesiredCapabilities(Browser.safari, false, platform: const LocalPlatform()),
      expected,
    );
  });

  test('getDesiredCapabilities iOS Safari', () {
    final expected = <String, dynamic>{
      'platformName': 'ios',
      'browserName': 'safari',
      'safari:useSimulator': true,
    };

    expect(
      getDesiredCapabilities(Browser.iosSafari, false, platform: const LocalPlatform()),
      expected,
    );
  });

  test('getDesiredCapabilities android chrome', () {
    const webBrowserFlags = <String>['--autoplay-policy=no-user-gesture-required', '--incognito'];
    final expected = <String, dynamic>{
      'browserName': 'chrome',
      'platformName': 'android',
      'goog:chromeOptions': <String, dynamic>{
        'androidPackage': 'com.android.chrome',
        'args': <String>[
          '--disable-fullscreen',
          '--autoplay-policy=no-user-gesture-required',
          '--incognito',
        ],
      },
    };

    expect(
      getDesiredCapabilities(
        Browser.androidChrome,
        false,
        platform: const LocalPlatform(),
        webBrowserFlags: webBrowserFlags,
      ),
      expected,
    );
  });

  test('WebDriverService starts and stops a debug hot app', () async {
    FakeWebDriverFlutterDevice? lastDevice;
    final WebDriverService service = setUpDriverService();
    final WebServerDevice device = _createWebServerDevice(
      onCreated: (FakeWebDriverFlutterDevice created) => lastDevice = created,
    );
    await service.start(
      BuildInfo.debug,
      device,
      DebuggingOptions.enabled(BuildInfo.debug, ipv6: true),
    );
    await service.stop();
    expect(lastDevice!.callLog, <String>[
      'runHot',
      'attachDeferredConnection',
      'exitApps',
      'dispose',
    ]);
  });

  test('WebDriverService starts and stops a cold app', () async {
    FakeWebDriverFlutterDevice? lastDevice;
    final WebDriverService service = setUpDriverService();
    final WebServerDevice device = _createWebServerDevice(
      onCreated: (FakeWebDriverFlutterDevice created) => lastDevice = created,
    );
    await service.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
    );
    await service.stop();
    expect(lastDevice!.callLog, <String>['runCold', 'exitApps', 'dispose']);
  });

  test('WebDriverService forwards platform args to web device builder', () async {
    FakeWebDriverFlutterDevice? lastDevice;
    final WebDriverService service = setUpDriverService();
    final WebServerDevice device = _createWebServerDevice(
      onCreated: (FakeWebDriverFlutterDevice created) => lastDevice = created,
    );
    await service.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
      platformArgs: <String, Object>{'no-launch-chrome': true},
    );
    await service.stop();
    expect(lastDevice!.platformArgs, <String, Object?>{'no-launch-chrome': true});
  });

  test('WebDriverService forwards web-defines to web device builder', () async {
    FakeWebDriverFlutterDevice? lastDevice;
    final WebDriverService service = setUpDriverService();
    final WebServerDevice device = _createWebServerDevice(
      onCreated: (FakeWebDriverFlutterDevice created) => lastDevice = created,
    );
    await service.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(
        BuildInfo.profile,
        platformOptions: const <PlatformDebuggingOptions>[
          WebDebugConfig(webDefines: <String, String>{'VERSION': 'v1.2.3'}),
        ],
        ipv6: true,
      ),
    );
    await service.stop();
    expect(lastDevice!.webConfig.webDefines, <String, String>{'VERSION': 'v1.2.3'});
  });

  test('WebDriverService can start an app with a launch url provided', () async {
    final WebDriverService service = setUpDriverService();
    final WebServerDevice device = _createWebServerDevice();
    const testUrl = 'http://localhost:1234/test';
    await service.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(
        BuildInfo.profile,
        platformOptions: const <PlatformDebuggingOptions>[WebDebugConfig(launchUrl: testUrl)],
        ipv6: true,
      ),
    );
    await service.stop();
    expect(service.webUri, Uri.parse(testUrl));
  });

  test('WebDriverService starts an app with provided web headers', () async {
    FakeWebDriverFlutterDevice? lastDevice;
    final WebDriverService service = setUpDriverService();
    final WebServerDevice device = _createWebServerDevice(
      onCreated: (FakeWebDriverFlutterDevice created) => lastDevice = created,
    );
    final webHeaders = <String, String>{'test-header': 'test-value'};
    final webDevServerConfig = WebDevServerConfig(headers: webHeaders);
    await service.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(
        BuildInfo.profile,
        platformOptions: <PlatformDebuggingOptions>[
          WebDebugConfig(devServerConfig: webDevServerConfig),
        ],
        ipv6: true,
      ),
    );
    await service.stop();
    expect(
      lastDevice!.lastDebuggingOptions?.webConfig.devServerConfig?.headers,
      equals(webHeaders),
    );
  });

  test('WebDriverService will throw when an invalid launch url is provided', () async {
    final WebDriverService service = setUpDriverService();
    final WebServerDevice device = _createWebServerDevice();
    const invalidTestUrl = '::INVALID_URL::';
    await expectLater(
      service.start(
        BuildInfo.profile,
        device,
        DebuggingOptions.enabled(
          BuildInfo.profile,
          platformOptions: const <PlatformDebuggingOptions>[
            WebDebugConfig(launchUrl: invalidTestUrl),
          ],
          ipv6: true,
        ),
      ),
      throwsA(isA<FormatException>()),
    );
  });

  test('WebDriverService forwards exception when run future fails before app starts', () async {
    final WebDriverService service = setUpDriverService();
    final WebServerDevice device = _createWebServerDevice(doResolveToError: true);
    await expectLater(
      service.start(
        BuildInfo.profile,
        device,
        DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
      ),
      throwsA('This is a test error'),
    );
  });

  test(
    'WebDriverService exits the tool when the WebDriver server cannot create a session',
    () async {
      // A fake WebDriver server that rejects every session request, the way
      // chromedriver does when it cannot launch the browser.
      final io.HttpServer driverServer = await io.HttpServer.bind(
        io.InternetAddress.loopbackIPv4,
        0,
      );
      addTearDown(() => driverServer.close(force: true));
      driverServer.listen((io.HttpRequest request) {
        request.response
          ..statusCode = io.HttpStatus.internalServerError
          ..headers.contentType = io.ContentType.json
          ..write(
            json.encode(<String, Object?>{
              'value': <String, Object?>{
                'error': 'session not created',
                'message': "session not created: DevToolsActivePort file doesn't exist",
                'stacktrace': '',
              },
            }),
          );
        unawaited(request.response.close());
      });

      final toolContext = FakeToolContext();
      final ToolContext(:FileSystem fs, :Logger logger, :Platform platform) = toolContext;
      final service = WebDriverService(
        analytics: const NoOpAnalytics(),
        applicationPackageFactory: FlutterApplicationPackageFactory(
          androidSdkBuilder: () => null,
          plistParserBuilder: FakePlistParser.new,
          templateLocator: const TemplateLocator(flutterRoot: ''),
          toolContext: toolContext,
        ),
        assetBundleFactory: AssetBundleFactory.defaultInstance(
          fileSystem: fs,
          flutterRoot: '',
          logger: logger,
          platform: platform,
        ),
        buildSystem: TestBuildSystem.all(BuildResult(success: true)),
        buildTargets: const BuildTargetsImpl(),
        dartSdkPath: 'dart',
        featureFlags: TestFeatureFlags(isWebEnabled: true),
        toolContext: toolContext,
      );
      await expectLater(
        service.startTest(
          'test_driver/app_test.dart',
          DriveTestSpecification(
            packageConfig: PackageConfig.empty,
            browserName: 'chrome',
            headless: true,
            driverPort: driverServer.port,
          ),
        ),
        throwsToolExit(message: "DevToolsActivePort file doesn't exist"),
      );
    },
  );

  test('WebDriverService sets VM_SERVICE_URL to debug service URI and FLUTTER_WEB_URL to web app URI in debug mode', () async {
    final List<String> navigatedUrls = await _runWebDrive(
      platformEnvironment: const <String, String>{'FOO': 'BAR'},
      vmServiceUrl: 'ws://127.0.0.1:54321/auth=/ws',
    );
    expect(navigatedUrls, <String>['http://localhost:12345']);
  });

  test('WebDriverService sets FLUTTER_WEB_URL and omits VM_SERVICE_URL when service protocol is unsupported', () async {
    final List<String> navigatedUrls = await _runWebDrive(
      platformEnvironment: const <String, String>{
        'FOO': 'BAR',
        'VM_SERVICE_URL': 'http://stale:9999/',
      },
      supportsServiceProtocol: false,
    );
    expect(navigatedUrls, isEmpty);
  });

  test(
    'WebDriverService rewrites localhost to 10.0.2.2 when navigating on Android emulator Chrome',
    () async {
      final List<String> navigatedUrls = await _runWebDrive(
        androidEmulator: true,
        browserName: 'android-chrome',
        vmServiceUrl: 'ws://127.0.0.1:54321/auth=/ws',
        webAppUrl: 'http://localhost:12345/app?x=1',
      );
      expect(navigatedUrls, <String>['http://10.0.2.2:12345/app?x=1']);
    },
  );

  test(
    'WebDriverService throws ToolExit if runner exits before debug connection completes',
    () async {
      FakeWebDriverFlutterDevice? lastDevice;
      final io.HttpServer driverServer = await _startFakeWebDriverServer(
        onNavigate: (String _) {
          unawaited(lastDevice!.exitEarly());
        },
      );
      addTearDown(() => driverServer.close(force: true));

      final processManager = FakeProcessManager.empty();
      final WebDriverService service = setUpDriverService(
        platform: FakePlatform(),
        processManager: processManager,
      );
      final WebServerDevice device = _createWebServerDevice(
        baseUri: Uri.parse('http://localhost:12345'),
        deferConnection: true,
        onCreated: (FakeWebDriverFlutterDevice created) => lastDevice = created,
      );
      await service.start(
        BuildInfo.debug,
        device,
        DebuggingOptions.enabled(BuildInfo.debug, ipv6: true),
      );
      await expectLater(
        service.startTest(
          'test_driver/app_test.dart',
          DriveTestSpecification(
            packageConfig: PackageConfig.empty,
            browserName: 'chrome',
            headless: true,
            driverPort: driverServer.port,
          ),
        ),
        throwsToolExit(message: 'Application exited before the test started'),
      );
      expect(processManager, hasNoRemainingExpectations);
    },
  );

  test('WebDriverService proceeds without VM_SERVICE_URL if debug connection times out', () async {
    final logger = BufferLogger.test();
    await _runWebDrive(debugConnectionTimeout: const Duration(milliseconds: 10), logger: logger);
    expect(logger.statusText, contains('Waiting for connection from debug service...'));
    expect(logger.warningText, contains('Timed out waiting for connection from web debug service'));
  });
}

Future<List<String>> _runWebDrive({
  bool androidEmulator = false,
  String browserName = 'chrome',
  Duration debugConnectionTimeout = const Duration(seconds: 30),
  Logger? logger,
  Map<String, String> platformEnvironment = const <String, String>{},
  bool supportsServiceProtocol = true,
  String? vmServiceUrl,
  String webAppUrl = 'http://localhost:12345',
}) async {
  FakeWebDriverFlutterDevice? lastDevice;
  final navigatedUrls = <String>[];
  final io.HttpServer driverServer = await _startFakeWebDriverServer(
    onNavigate: (String url) {
      navigatedUrls.add(url);
      if (vmServiceUrl != null) {
        lastDevice!.completeConnectionInfo(DebugConnectionInfo(wsUri: Uri.parse(vmServiceUrl)));
      }
    },
  );
  addTearDown(() => driverServer.close(force: true));

  final expectedEnvironment = <String, String>{
    ...platformEnvironment,
    'FLUTTER_WEB_URL': webAppUrl,
    'DRIVER_SESSION_ID': 'test-session-1',
    'DRIVER_SESSION_URI': 'http://localhost:${driverServer.port}/',
    'DRIVER_SESSION_SPEC': 'WebDriverSpec.W3c',
    'DRIVER_SESSION_CAPABILITIES': '{}',
    'SUPPORT_TIMELINE_ACTION': '${browserName == 'chrome'}',
    'FLUTTER_WEB_TEST': 'true',
    'ANDROID_CHROME_ON_EMULATOR': '${browserName == 'android-chrome' && androidEmulator}',
  };
  if (vmServiceUrl != null) {
    expectedEnvironment['VM_SERVICE_URL'] = vmServiceUrl;
  } else {
    expectedEnvironment.remove('VM_SERVICE_URL');
  }

  final processManager = FakeProcessManager.list(<FakeCommand>[
    FakeCommand(
      command: const <String>['dart', 'test_driver/app_test.dart'],
      environment: expectedEnvironment,
    ),
  ]);
  final WebDriverService service = setUpDriverService(
    debugConnectionTimeout: debugConnectionTimeout,
    logger: logger,
    platform: FakePlatform(environment: platformEnvironment),
    processManager: processManager,
  );
  final WebServerDevice device = _createWebServerDevice(
    baseUri: Uri.parse(webAppUrl),
    deferConnection: true,
    onCreated: (FakeWebDriverFlutterDevice created) => lastDevice = created,
  );
  final BuildInfo buildInfo = supportsServiceProtocol ? BuildInfo.debug : BuildInfo.release;
  final debuggingOptions = supportsServiceProtocol
      ? DebuggingOptions.enabled(buildInfo, ipv6: true)
      : DebuggingOptions.disabled(buildInfo);

  await service.start(buildInfo, device, debuggingOptions);
  final int exitCode = await service.startTest(
    'test_driver/app_test.dart',
    DriveTestSpecification(
      packageConfig: PackageConfig.empty,
      browserName: browserName,
      headless: browserName != 'android-chrome' ? true : null,
      androidEmulator: browserName == 'android-chrome' ? androidEmulator : null,
      driverPort: driverServer.port,
    ),
  );
  await service.stop();

  expect(exitCode, 0);
  expect(processManager, hasNoRemainingExpectations);
  return navigatedUrls;
}

Future<io.HttpServer> _startFakeWebDriverServer({void Function(String url)? onNavigate}) async {
  final io.HttpServer server = await io.HttpServer.bind(io.InternetAddress.loopbackIPv4, 0);
  server.listen((io.HttpRequest request) async {
    final String bodyText = await utf8.decoder.bind(request).join();
    final String path = request.uri.path;
    Object? value;
    if (request.method == 'POST' && path == '/session') {
      value = <String, Object?>{'sessionId': 'test-session-1', 'capabilities': <String, Object?>{}};
    } else if (request.method == 'GET' && path.endsWith('/window')) {
      value = 'window-1';
    } else if (request.method == 'POST' && path.endsWith('/url')) {
      final decoded = json.decode(bodyText) as Map<String, Object?>;
      onNavigate?.call(decoded['url']! as String);
    }
    request.response
      ..statusCode = io.HttpStatus.ok
      ..headers.contentType = io.ContentType.json
      ..write(json.encode(<String, Object?>{'value': value}));
    await request.response.close();
  });
  return server;
}

WebServerDevice _createWebServerDevice({
  Uri? baseUri,
  bool deferConnection = false,
  bool doResolveToError = false,
  void Function(FakeWebDriverFlutterDevice device)? onCreated,
}) {
  return WebServerDevice(
    logger: BufferLogger.test(),
    webFlutterDeviceBuilder:
        (
          Device device, {
          required BuildInfo buildInfo,
          required DevelopmentShaderCompiler developmentShaderCompiler,
          required FlutterProject flutterProject,
          required ResidentCompiler? generator,
          required TargetPlatform targetPlatform,
          required ToolContext toolContext,
          Map<String, Object?> platformArgs = const <String, Object?>{},
          UrlTunneller? urlTunneller,
          String? userIdentifier,
          WebDebugConfig webConfig = const WebDebugConfig(),
        }) {
          final created = FakeWebDriverFlutterDevice(
            device,
            baseUri: baseUri,
            buildInfo: buildInfo,
            deferConnection: deferConnection,
            developmentShaderCompiler: developmentShaderCompiler,
            doResolveToError: doResolveToError,
            platformArgs: platformArgs,
            targetPlatform: targetPlatform,
            toolContext: toolContext,
            webConfig: webConfig,
          );
          onCreated?.call(created);
          return created;
        },
  );
}

class FakeDriverDevFS extends Fake implements DevFS {
  FakeDriverDevFS({Uri? baseUri}) : baseUri = baseUri ?? Uri.parse('http://localhost:8080/');

  @override
  DateTime? lastCompiled;

  @override
  PackageConfig? lastPackageConfig;

  @override
  List<Uri> sources = const <Uri>[];

  @override
  final Uri baseUri;

  @override
  Future<void> destroy() async {}
}

class FakeWebDriverFlutterDevice extends FlutterDevice {
  FakeWebDriverFlutterDevice(
    super.device, {
    required super.buildInfo,
    required super.developmentShaderCompiler,
    required this.doResolveToError,
    required this.platformArgs,
    required super.targetPlatform,
    required super.toolContext,
    required this.webConfig,
    Uri? baseUri,
    this.deferConnection = false,
  }) : super(generator: null) {
    devFS = FakeDriverDevFS(baseUri: baseUri);
  }

  final bool deferConnection;
  final bool doResolveToError;
  final Map<String, Object?> platformArgs;
  final WebDebugConfig webConfig;
  final callLog = <String>[];
  DebuggingOptions? lastDebuggingOptions;
  HotRunner? _hotRunner;
  void Function(DebugConnectionInfo)? _onConnected;

  void completeConnectionInfo(DebugConnectionInfo info) {
    _onConnected?.call(info);
    _onConnected = null;
  }

  Future<void> exitEarly() async {
    await _hotRunner?.exitApp();
  }

  @override
  bool get defersServiceProtocolConnection => true;

  @override
  bool get supportsDebugRuntime => !webConfig.useWasm;

  @override
  bool get supportsProfileServiceProtocol => false;

  @override
  bool get usesSharedDartPluginRegistry => false;

  @override
  bool usesHotRunner({required bool hotMode}) => buildInfo.isDebug && !webConfig.useWasm;

  @override
  Future<UpdateFSReport> updateDevFS({
    required Uri mainUri,
    String? target,
    AssetBundle? bundle,
    bool bundleFirstUpload = false,
    bool bundleDirty = false,
    bool fullRestart = false,
    required String pathToReload,
    required String dillOutputPath,
    required List<Uri> invalidatedFiles,
    required PackageConfig packageConfig,
  }) async => UpdateFSReport(success: true);

  @override
  Future<int> runHot({required HotRunner hotRunner, String? route}) async {
    expect(hotRunner.stayResident, isTrue);
    callLog.add('runHot');
    lastDebuggingOptions = hotRunner.debuggingOptions;
    if (doResolveToError) {
      return Future<int>.error('This is a test error');
    }
    return 0;
  }

  @override
  void attachDeferredConnection({
    required HotRunner hotRunner,
    required void Function(DebugConnectionInfo) onConnected,
    required void Function() onDisconnected,
    ReloadSources? reloadSources,
  }) {
    callLog.add('attachDeferredConnection');
    _hotRunner = hotRunner;
    if (deferConnection) {
      _onConnected = onConnected;
    } else {
      onConnected(DebugConnectionInfo(wsUri: Uri.parse('ws://localhost:8080/ws')));
    }
  }

  @override
  Future<int> runCold({required ColdRunner coldRunner, String? route}) async {
    expect(coldRunner.stayResident, isTrue);
    callLog.add('runCold');
    lastDebuggingOptions = coldRunner.debuggingOptions;
    if (doResolveToError) {
      return Future<int>.error('This is a test error');
    }
    return 0;
  }

  @override
  Future<void> exitApps({Duration timeoutDelay = const Duration(seconds: 10)}) async {
    callLog.add('exitApps');
    await super.exitApps(timeoutDelay: timeoutDelay);
  }

  @override
  Future<void> dispose() async {
    callLog.add('dispose');
    await super.dispose();
  }
}

WebDriverService setUpDriverService({
  Duration debugConnectionTimeout = const Duration(seconds: 30),
  Logger? logger,
  Platform? platform,
  ProcessManager? processManager,
}) {
  final toolContext = FakeToolContext(
    logger: logger,
    platform: platform,
    processManager: processManager,
  );
  final ToolContext(:FileSystem fs, logger: Logger toolLogger, platform: Platform toolPlatform) =
      toolContext;
  return WebDriverService(
    analytics: const NoOpAnalytics(),
    applicationPackageFactory: FlutterApplicationPackageFactory(
      androidSdkBuilder: () => null,
      plistParserBuilder: FakePlistParser.new,
      templateLocator: const TemplateLocator(flutterRoot: ''),
      toolContext: toolContext,
    ),
    assetBundleFactory: AssetBundleFactory.defaultInstance(
      fileSystem: fs,
      flutterRoot: '',
      logger: toolLogger,
      platform: toolPlatform,
    ),
    buildSystem: TestBuildSystem.all(BuildResult(success: true)),
    buildTargets: const BuildTargetsImpl(),
    dartSdkPath: 'dart',
    debugConnectionTimeout: debugConnectionTimeout,
    featureFlags: TestFeatureFlags(isWebEnabled: true),
    toolContext: toolContext,
  );
}
