// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:file/memory.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/asset.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/net.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/build_system/build_system.dart';
import 'package:flutter_tools/src/build_system/build_targets.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/drive/web_driver_service.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/hook_runner.dart';
import 'package:flutter_tools/src/isolated/build_targets.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:flutter_tools/src/web/chrome_constants.dart';
import 'package:flutter_tools/src/web/devfs_config.dart';
import 'package:flutter_tools/src/web/web_debug_config.dart';
import 'package:flutter_tools/src/web/web_runner.dart';
import 'package:flutter_tools/src/windows/visual_studio.dart';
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
  late FakeWebRunnerFactory fakeWebRunnerFactory;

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

  // TODO(bkonyi): Convert WebDriverService.start tests to plain `test` once
  // FlutterDevice.create no longer reads ambient residentCompilerFactory,
  // https://github.com/flutter/flutter/issues/47161.
  test('WebDriverService starts and stops an app', () async {
    final WebDriverService service = setUpDriverService(webRunnerFactory: FakeWebRunnerFactory());
    final device = FakeDevice();
    await service.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
    );
    await service.stop();
    expect(FakeResidentRunner.instance.callLog, <String>['run', 'exitApp', 'cleanupAtFinish']);
  });

  test('WebDriverService forwards platform args to the web runner', () async {
    fakeWebRunnerFactory = FakeWebRunnerFactory();
    final WebDriverService service = setUpDriverService(webRunnerFactory: fakeWebRunnerFactory);
    final device = FakeDevice();
    await service.start(
      BuildInfo.profile,
      device,
      DebuggingOptions.enabled(BuildInfo.profile, ipv6: true),
      platformArgs: <String, Object>{'no-launch-chrome': true},
    );
    await service.stop();
    expect(fakeWebRunnerFactory.lastPlatformArgs, <String, Object?>{'no-launch-chrome': true});
  });

  test('WebDriverService forwards web-defines to the web runner', () async {
    fakeWebRunnerFactory = FakeWebRunnerFactory();
    final WebDriverService service = setUpDriverService(webRunnerFactory: fakeWebRunnerFactory);
    final device = FakeDevice();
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
    expect(fakeWebRunnerFactory.lastWebDefines, <String, String>{'VERSION': 'v1.2.3'});
  });

  test('WebDriverService can start an app with a launch url provided', () async {
    final WebDriverService service = setUpDriverService(webRunnerFactory: FakeWebRunnerFactory());
    final device = FakeDevice();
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
    final WebDriverService service = setUpDriverService(webRunnerFactory: FakeWebRunnerFactory());
    final device = FakeDevice();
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
      FakeResidentRunner.instance.debuggingOptions.webConfig.devServerConfig?.headers,
      equals(webHeaders),
    );
  });

  test('WebDriverService will throw when an invalid launch url is provided', () async {
    final WebDriverService service = setUpDriverService(webRunnerFactory: FakeWebRunnerFactory());
    final device = FakeDevice();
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
    final WebDriverService service = setUpDriverService(
      webRunnerFactory: FakeWebRunnerFactory(doResolveToError: true),
    );
    final Device device = FakeDevice();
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

      final WebDriverService service = setUpDriverService();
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
}

class FakeWebRunnerFactory implements WebRunnerFactory {
  FakeWebRunnerFactory({this.doResolveToError = false});

  final bool doResolveToError;
  Map<String, Object?>? lastPlatformArgs;
  Map<String, String>? lastWebDefines;

  @override
  ResidentRunner createWebRunner(
    FlutterDevice device, {
    required WebRunnerContext context,
    required DebuggingOptions debuggingOptions,
    required FlutterProject flutterProject,
    required bool stayResident,
    bool machine = false,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    String? target,
    UrlTunneller? urlTunneller,
  }) {
    expect(stayResident, isTrue);
    lastPlatformArgs = platformArgs;
    lastWebDefines = debuggingOptions.webConfig.webDefines;
    return FakeResidentRunner(
      doResolveToError: doResolveToError,
      debuggingOptions: debuggingOptions,
    );
  }
}

class FakeResidentRunner extends Fake implements ResidentRunner {
  FakeResidentRunner({required this.doResolveToError, required this.debuggingOptions}) {
    instance = this;
  }

  static late FakeResidentRunner instance;

  final bool doResolveToError;
  @override
  final DebuggingOptions debuggingOptions;
  final _exitCompleter = Completer<int>();
  final callLog = <String>[];

  @override
  Uri get uri => Uri();

  @override
  Future<int> run({
    Completer<DebugConnectionInfo>? connectionInfoCompleter,
    Completer<void>? appStartedCompleter,
    bool enableDevTools = false,
    String? route,
  }) async {
    callLog.add('run');

    if (doResolveToError) {
      return Future<int>.error('This is a test error');
    }

    appStartedCompleter?.complete();
    // Emulate stayResident by completing after exitApp is called.
    return _exitCompleter.future;
  }

  @override
  Future<void> exitApp() async {
    callLog.add('exitApp');
    _exitCompleter.complete(0);
  }

  @override
  Future<void> cleanupAtFinish() async {
    callLog.add('cleanupAtFinish');
  }
}

WebDriverService setUpDriverService({WebRunnerFactory? webRunnerFactory}) {
  final FileSystem fs = MemoryFileSystem.test();
  final Logger logger = BufferLogger.test();
  final Platform platform = FakePlatform();
  final config = Config.test();
  final OperatingSystemUtils os = FakeOperatingSystemUtils();
  final ProcessManager processManager = FakeProcessManager.any();
  final processUtils = ProcessUtils(processManager: processManager, logger: logger);
  return WebDriverService(
    context: _TestWebDriverServiceContext(
      analytics: const NoOpAnalytics(),
      applicationPackageFactory: _FakeApplicationPackageFactory(),
      artifacts: Artifacts.test(),
      assetBundleFactory: AssetBundleFactory.defaultInstance(
        fileSystem: fs,
        flutterRoot: getFlutterRoot(),
        logger: logger,
        platform: platform,
      ),
      buildSystem: TestBuildSystem.all(BuildResult(success: true)),
      buildTargets: const BuildTargetsImpl(),
      cache: Cache.test(processManager: processManager),
      config: config,
      featureFlags: TestFeatureFlags(isWebEnabled: true),
      flutterHookRunner: null,
      fs: fs,
      projectFactory: FlutterProjectFactory(config: config, fileSystem: fs, logger: logger),
      flutterVersion: FakeFlutterVersion(),
      logger: logger,
      os: os,
      outputPreferences: OutputPreferences.test(),
      platform: platform,
      processManager: processManager,
      processUtils: processUtils,
      shutdownHooks: ShutdownHooks(),
      systemClock: const SystemClock(),
      terminal: AnsiTerminal(stdio: FakeStdio(), platform: platform),
      visualStudio: VisualStudio(
        context: _TestVisualStudioContext(
          fs: fs,
          logger: logger,
          os: os,
          platform: platform,
          processUtils: processUtils,
        ),
      ),
      webRunnerFactory: webRunnerFactory,
      xcode: FakeXcode(),
    ),
    dartSdkPath: 'dart',
  );
}

class _FakeApplicationPackageFactory extends Fake implements ApplicationPackageFactory {}

/// Concrete test implementation of [WebDriverServiceContext].
class _TestWebDriverServiceContext({
  @override required final Analytics analytics,
  @override required final ApplicationPackageFactory applicationPackageFactory,
  @override required final Artifacts artifacts,
  @override required final AssetBundleFactory assetBundleFactory,
  @override required final BuildSystem buildSystem,
  @override required final BuildTargets buildTargets,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FeatureFlags featureFlags,
  @override required final FlutterHookRunner? flutterHookRunner,
  @override required final FileSystem fs,
  @override required final FlutterProjectFactory projectFactory,
  @override required final FlutterVersion flutterVersion,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final OutputPreferences outputPreferences,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final ProcessUtils processUtils,
  @override required final ShutdownHooks shutdownHooks,
  @override required final SystemClock systemClock,
  @override required final AnsiTerminal terminal,
  @override required final VisualStudio visualStudio,
  @override required final WebRunnerFactory? webRunnerFactory,
  @override required final Xcode xcode,
}) implements WebDriverServiceContext;

/// Concrete test implementation of [VisualStudioContext].
class _TestVisualStudioContext({
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final OperatingSystemUtils os,
  @override required final Platform platform,
  @override required final ProcessUtils processUtils,
}) implements VisualStudioContext;

class FakeDevice extends Fake implements Device {
  @override
  final PlatformType platformType = PlatformType.web;

  @override
  Future<TargetPlatform> get targetPlatform async => TargetPlatform.android_arm;
}
