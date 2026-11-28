// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:package_config/package_config_types.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart';

import '../android/android_device.dart';
import '../application_package.dart';
import '../artifacts.dart';
import '../asset.dart';
import '../base/common.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/signals.dart';
import '../base/terminal.dart';
import '../base/time.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../cache.dart';
import '../context/tool_context.dart';
import '../dart/package_map.dart';
import '../device.dart';
import '../drive/drive_service.dart';
import '../drive/import_validator.dart';
import '../drive/web_driver_service.dart' show Browser;
import '../features.dart';
import '../hook_runner.dart' show FlutterHookRunner;
import '../ios/devices.dart';
import '../project.dart';
import '../resident_runner.dart';
import '../runner/flutter_command.dart';
import '../version.dart';
import '../web/devfs_config.dart';
import '../web/web_device.dart';
import '../web/web_options.dart';
import '../web/web_runner.dart';
import '../windows/visual_studio.dart';
import 'run.dart';

/// Transitional bridge adapting [ToolContext] to [DriverServiceContext].
class _DriveServiceContext implements DriverServiceContext {
  _DriveServiceContext({
    required this.analytics,
    required this.applicationPackageFactory,
    required this.assetBundleFactory,
    required this.buildSystem,
    required this.buildTargets,
    required this.devtoolsLauncher,
    required this.featureFlags,
    required this.flutterHookRunner,
    required this.toolContext,
    required this.webRunnerFactory,
  });

  @override
  final Analytics analytics;
  @override
  final ApplicationPackageFactory applicationPackageFactory;
  @override
  final AssetBundleFactory assetBundleFactory;
  @override
  final BuildSystem buildSystem;
  @override
  final BuildTargets buildTargets;
  @override
  final DevtoolsLauncher devtoolsLauncher;
  @override
  final FeatureFlags featureFlags;
  @override
  final FlutterHookRunner? flutterHookRunner;
  final ToolContext toolContext;
  @override
  final WebRunnerFactory? webRunnerFactory;

  @override
  Artifacts get artifacts => toolContext.artifacts;
  @override
  Cache get cache => toolContext.cache;
  @override
  Config get config => toolContext.config;
  @override
  FileSystem get fs => toolContext.fs;
  @override
  FlutterProjectFactory get projectFactory => toolContext.projectFactory;
  @override
  FlutterVersion get flutterVersion => toolContext.flutterVersion;
  @override
  Logger get logger => toolContext.logger;
  @override
  OperatingSystemUtils get os => toolContext.os;
  @override
  OutputPreferences get outputPreferences => toolContext.outputPreferences;
  @override
  Platform get platform => toolContext.platform;
  @override
  ProcessManager get processManager => toolContext.processManager;
  @override
  ProcessUtils get processUtils => toolContext.processUtils;
  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;
  @override
  SystemClock get systemClock => toolContext.systemClock;
  @override
  AnsiTerminal get terminal => toolContext.terminal;
  @override
  VisualStudio get visualStudio => VisualStudio(context: toolContext);
}

/// Runs integration (a.k.a. end-to-end) tests.
///
/// An integration test is a program that runs in a separate process from your
/// Flutter application. It connects to the application and acts like a user,
/// performing taps, scrolls, reading out widget properties and verifying their
/// correctness.
///
/// This command takes a target Flutter application that you would like to test
/// as the `--target` option (defaults to `lib/main.dart`). It then looks for a
/// corresponding test file within the `test_driver` directory. The test file is
/// expected to have the same name but contain the `_test.dart` suffix. The
/// `_test.dart` file would generally be a Dart program that uses
/// `package:flutter_driver` and exercises your application. Most commonly it
/// is a test written using `package:test`, but you are free to use something
/// else.
///
/// The app and the test are launched simultaneously. Once the test completes
/// the application is stopped and the command exits. If all these steps are
/// successful the exit code will be `0`. Otherwise, you will see a non-zero
/// exit code.
class DriveCommand extends RunCommandBase {
  DriveCommand({
    required super.assetBundleFactory,
    required super.buildSystem,
    required super.buildTargets,
    required this._devtoolsLauncher,
    required super.toolContext,
    super.applicationPackages,
    this._flutterHookRunner,
    @visibleForTesting this._flutterDriverFactory,
    @visibleForTesting
    this.signalsToHandle = const <ProcessSignal>{ProcessSignal.sigint, ProcessSignal.sigterm},
    super.verboseHelp = false,
    this._webRunnerFactory,
  }) {
    requiresPubspecYaml();

    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      CommonOptions.enableExperiment,
      // By default, the drive app should not publish the VM service port over mDNS
      // to prevent a local network permission dialog on iOS 14+,
      // which cannot be accepted or dismissed in a CI environment.
      _publishPort,
      _keepAppRunning,
      _useExistingApp,
      _driver,
      DebuggingOptionDescriptors.build,
      _screenshot,
      _driverPort,
      _headless,
      _browserName,
      _browserDimension,
      _androidEmulator,
      _chromeBinary,
      _testArguments,
      _profileMemory,
      _timeout,
    ], verboseHelp: verboseHelp);
  }

  static const _publishPort = FlagOptionDescriptor(
    name: 'publish-port',
    verboseOnly: true,
    help: DebuggingOptionDescriptors.publishPortHelp,
  );

  static const _kKeepAppRunning = 'keep-app-running';
  static const _kUseExistingApp = 'use-existing-app';

  static const _keepAppRunning = FlagOptionDescriptor(
    name: _kKeepAppRunning,
    help:
        'Will keep the Flutter application running when done testing.\n'
        'By default, "flutter drive" stops the application after tests are finished, '
        'and "--$_kKeepAppRunning" overrides this. On the other hand, if "--use-existing-app" '
        'is specified, then "flutter drive" instead defaults to leaving the application '
        'running, and "--no-$_kKeepAppRunning" overrides it.',
  );

  static const _useExistingApp = StringOptionDescriptor(
    name: _kUseExistingApp,
    help:
        'Connect to an already running instance via the given Dart VM Service URL. '
        'If this option is given, the application will not be automatically started, '
        'and it will only be stopped if "--no-$_kKeepAppRunning" is explicitly set.',
    valueHelp: 'url',
  );

  static const _driver = StringOptionDescriptor(
    name: 'driver',
    help:
        'The test file to run on the host (as opposed to the target file to run on '
        'the device).\n'
        'By default, this file has the same base name as the target file, but in the '
        '"test_driver/" directory instead, and with "_test" inserted just before the '
        'extension, so e.g. if the target is "lib/main.dart", the driver will be '
        '"test_driver/main_test.dart".',
    valueHelp: 'path',
  );

  static const _screenshot = StringOptionDescriptor(
    name: 'screenshot',
    valueHelp: 'path/to/directory',
    help: 'Directory location to write screenshots on test failure.',
  );

  static const _driverPort = IntOptionDescriptor(
    name: 'driver-port',
    defaultsTo: 4444,
    help: 'The port where Webdriver server is launched at.',
    valueHelp: '4444',
  );

  static const _headless = FlagOptionDescriptor(
    name: 'headless',
    defaultsTo: true,
    help: 'Whether the driver browser is going to be launched in headless mode.',
  );

  static const _browserName = DefaultedEnumOptionDescriptor<Browser>(
    name: 'browser-name',
    defaultsTo: Browser.chrome,
    values: Browser.values,
    help: 'Name of the browser where tests will be executed.',
  );

  static const _browserDimension = DefaultedStringOptionDescriptor(
    name: 'browser-dimension',
    defaultsTo: '1600x1024',
    help:
        'The dimension of the browser when running a Flutter Web test. '
        'Format is "width x height[@dpr]" where dpr is optional device pixel ratio. '
        'This will affect screenshot dimensions and all offset-related actions.',
    valueHelp: '1600x1024[@1]',
  );

  static const _androidEmulator = FlagOptionDescriptor(
    name: 'android-emulator',
    defaultsTo: true,
    help:
        'Whether to perform Flutter Driver testing using an Android Emulator. '
        'Works only if "browser-name" is set to "android-chrome".',
  );

  static const _chromeBinary = StringOptionDescriptor(
    name: 'chrome-binary',
    help:
        'Location of the Chrome binary. '
        'Works only if "browser-name" is set to "chrome".',
  );

  static const _testArguments = MultiOptionDescriptor(
    name: 'test-arguments',
    help:
        'Additional arguments to pass to the Dart VM running The test script.\n\n'
        'This can be used to opt-in to use "dart test" as a runner for the test script, '
        'which allows, among other things, changing the reporter. For example, to opt-in '
        'to the "expanded" reporter, pass both "test" and "--reporter=expanded".\n\n'
        'Please leave feedback at <https://github.com/flutter/flutter/issues/152409>.',
  );

  static const _profileMemory = StringOptionDescriptor(
    name: 'profile-memory',
    help:
        'Launch devtools and profile application memory, writing '
        'The output data to the file path provided to this argument as JSON.',
    valueHelp: 'profile_memory.json',
  );

  static const _timeout = StringOptionDescriptor(
    name: 'timeout',
    help:
        'Timeout the test after the given number of seconds. If the '
        '"--screenshot" option is provided, a screenshot will be taken '
        'before exiting. Defaults to no timeout.',
    valueHelp: '360',
  );

  /// The [ProcessSignal]s that will lead to a screenshot being taken (if the option is provided).
  final Set<ProcessSignal> signalsToHandle;

  // `pub` must always be run due to the test script running from source,
  // even if an application binary is used. Default to true unless the user explicitly
  // specified not to.
  @override
  bool get shouldRunPub {
    if (wasParsed(CommonOptions.pub) && !getValue(CommonOptions.pub)) {
      return false;
    }
    return true;
  }

  final DevtoolsLauncher _devtoolsLauncher;
  FlutterDriverFactory? _flutterDriverFactory;
  final FlutterHookRunner? _flutterHookRunner;
  final WebRunnerFactory? _webRunnerFactory;

  Timer? timeoutTimer;
  Map<ProcessSignal, Object>? screenshotTokens;

  @override
  final name = 'drive';

  @override
  final description =
      'Builds and installs the app, and runs a Dart program that connects to '
      'the app, often to run externally facing integration tests, such as with '
      'package:test and package:flutter_driver.\n'
      '\n'
      'Usage: flutter drive --target <lib/main.dart> --driver <test_driver/main_test.dart>.';

  @override
  String get category => FlutterCommandCategory.project;

  @override
  final aliases = <String>['driver'];

  String? get userIdentifier => getValue(CommonOptions.deviceUser);

  String? get screenshot => getValue(_screenshot);

  @override
  bool get startPausedDefault => true;

  @override
  bool get cachePubGet => false;

  String? get applicationBinaryPath => getValue(CommonOptions.useApplicationBinary);

  Future<Device?> get targetedDevice async {
    return findTargetDevice(
      includeDevicesUnsupportedByProject:
          applicationBinaryPath != null || getValue(_useExistingApp) != null,
    );
  }

  // Wireless iOS devices need `publish-port` to be enabled because it requires mDNS.
  // If the flag wasn't provided as an actual argument and it's a wireless device,
  // change it to be enabled.
  @override
  Future<bool> get disablePortPublication async {
    final Device? device = await targetedDevice;
    final bool isWirelessIOSDevice = device is IOSDevice && device.isWirelesslyConnected;
    if (isWirelessIOSDevice && argResults != null && !wasParsed(_publishPort)) {
      toolContext.logger.printTrace(
        'A wireless iOS device is being used. Changing `publish-port` to be enabled.',
      );
      return false;
    }
    return !getValue(_publishPort);
  }

  @override
  Future<void> validateCommand() async {
    // For Android prebuilt applications run in release mode, validate that engine configuration flags
    // are not passed.
    validatePrebuiltAndroidApplicationFlags();

    final ToolContext(:FileSystem fs, :Logger logger) = toolContext;
    if (userIdentifier != null) {
      final Device? device = await findTargetDevice();
      if (device is! AndroidDevice) {
        throwToolExit('--${FlutterOptions.kDeviceUser} is only supported for Android');
      }
    }

    // Ensure host-side flutter_driver test scripts do not import device-side
    // libraries (e.g. dart:ui, package:flutter, package:flutter_test).
    final String? testFile = _getTestFile();
    if (testFile != null && fs.isFileSync(testFile)) {
      final File packageConfigFile = findPackageConfigFileOrDefault(fs.currentDirectory);
      if (packageConfigFile.existsSync()) {
        final PackageConfig packageConfig = await loadPackageConfigWithLogging(
          packageConfigFile,
          logger: logger,
          throwOnError: false,
        );
        final validator = DriverTestImportValidator(
          fileSystem: fs,
          logger: logger,
          packageConfig: packageConfig,
          projectRootPath: fs.currentDirectory.path,
        );
        final List<String> errors = validator.validate(fs.file(testFile));
        if (errors.isNotEmpty) {
          final buffer = StringBuffer();
          buffer.writeln('flutter_driver test "$testFile" has invalid imports:');
          for (final error in errors) {
            buffer.writeln('  $error');
          }
          buffer.writeln(
            'flutter_driver tests run on the host VM and cannot import libraries that '
            'depend on dart:ui (like package:flutter or package:flutter_test).',
          );
          throwToolExit(buffer.toString());
        }
      }
    }

    return super.validateCommand();
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(:FileSystem fs, :Logger logger) = toolContext;
    final String? testFile = _getTestFile();
    if (testFile == null) {
      throwToolExit(null);
    }
    if (await fs.type(testFile) != FileSystemEntityType.file) {
      // A very common source of error is holding "flutter drive" wrong,
      // and providing the "test_driver/foo_test.dart" as the target, when
      // the intention was to provide "lib/foo.dart".
      if (fs.path.isWithin('test_driver', targetFile)) {
        logger.printError(
          'The file path passed to --target should be an app entrypoint that '
          'contains a "main()". Did you mean "flutter drive --driver $targetFile"?',
        );
      }
      throwToolExit('Test file not found: $testFile');
    }
    final Device? device = await targetedDevice;
    if (device == null) {
      throwToolExit(null);
    }
    if (screenshot != null && !device.supportsScreenshot) {
      logger.printError('Screenshot not supported for ${device.displayName}.');
    }

    final WebDevServerConfig? webDevServerConfig =
        // TODO(kevmoo): Not sure why we're not just checking `WebDevice` here
        (device is WebServerDevice || device is ChromiumDevice)
        ? await webDevServerConfigCore()
        : null;

    final web = webDevServerConfig != null;

    _flutterDriverFactory ??= FlutterDriverFactory(
      context: _DriveServiceContext(
        analytics: analytics,
        applicationPackageFactory: applicationPackages,
        assetBundleFactory: assetBundleFactory,
        buildSystem: buildSystem,
        buildTargets: buildTargets,
        devtoolsLauncher: _devtoolsLauncher,
        featureFlags: runner!.featureFlags,
        flutterHookRunner: _flutterHookRunner,
        toolContext: toolContext,
        webRunnerFactory: _webRunnerFactory,
      ),
      dartSdkPath: toolContext.artifacts.getArtifactPath(.engineDartBinary),
    );
    final File packageConfigFile = findPackageConfigFileOrDefault(fs.currentDirectory);

    final PackageConfig packageConfig = await loadPackageConfigWithLogging(
      packageConfigFile,
      logger: logger,
      throwOnError: false,
    );
    final DriverService driverService = _flutterDriverFactory!.createDriverService(web);
    final BuildInfo buildInfo = await getBuildInfo();
    final DebuggingOptions debuggingOptions = await createDebuggingOptions(
      webDevServerConfig: webDevServerConfig,
    );
    final File? applicationBinary = applicationBinaryPath == null
        ? null
        : fs.file(applicationBinaryPath);

    var screenshotTaken = false;
    try {
      final String? useExistingApp = getValue(_useExistingApp);
      if (useExistingApp == null) {
        await driverService.start(
          buildInfo,
          device,
          debuggingOptions,
          applicationBinary: applicationBinary,
          route: route,
          userIdentifier: userIdentifier,
          mainPath: targetFile,
          platformArgs: <String, Object>{
            if (traceStartup) 'trace-startup': traceStartup,
            if (web) 'no-launch-chrome': true,
          },
        );
      } else {
        final Uri? uri = Uri.tryParse(useExistingApp);
        if (uri == null) {
          throwToolExit('Invalid VM Service URI: $useExistingApp');
        }
        await driverService.reuseApplication(uri, device, debuggingOptions);
      }

      final driveSpec = DriveTestSpecification(
        arguments: getValue(_testArguments),
        packageConfig: packageConfig,
        chromeBinary: getValue(_chromeBinary),
        headless: getValue(_headless),
        webBrowserFlags: getValue(WebOptions.webBrowserFlags),
        browserDimension: DriveTestSpecification.parseBrowserDimension(getValue(_browserDimension)),
        browserName: getValue(_browserName).cliName,
        driverPort: getValue(_driverPort),
        androidEmulator: getValue(_androidEmulator),
        profileMemory: getValue(_profileMemory),
      );

      final Future<int> testResultFuture = driverService.startTest(testFile, driveSpec);

      if (screenshot != null) {
        // If the test is sent a signal or times out, take a screenshot
        _registerScreenshotCallbacks(device, fs.directory(screenshot));
      }

      final int testResult = await testResultFuture;

      if (timeoutTimer != null) {
        timeoutTimer!.cancel();
      }
      _unregisterScreenshotCallbacks();

      if (testResult != 0 && screenshot != null) {
        // Take a screenshot while the app is still running.
        await _takeScreenshot(device, fs.directory(screenshot));
        screenshotTaken = true;
      }

      if (_keepAppRunningWhenComplete) {
        logger.printStatus('Leaving the application running.');
      } else {
        await driverService.stop(userIdentifier: userIdentifier);
      }
      if (testResult != 0) {
        throwToolExit(null);
      }
    } on Exception {
      // On exceptions, including ToolExit, take a screenshot on the device
      // unless a screenshot was already taken on test failure.
      if (!screenshotTaken && screenshot != null) {
        await _takeScreenshot(device, fs.directory(screenshot));
      }
      rethrow;
    }

    return FlutterCommandResult.success();
  }

  /// Whether, based on the arguments passed, the app should be stopped upon
  /// completion.
  ///
  /// Interprets the results of `--keep-app-running` and `--use-existing-app`.
  bool get _keepAppRunningWhenComplete {
    if (getValue(_keepAppRunning)) {
      // --keep-app-running
      return true;
    } else if (wasParsed(_keepAppRunning)) {
      // --no-keep-app-running
      return false;
    } else {
      // Default --keep-app-running to whether --use-existing-app was used.
      return wasParsed(_useExistingApp);
    }
  }

  int? get _timeoutSeconds {
    final String? timeoutString = getValue(_timeout);
    if (timeoutString == null) {
      return null;
    }
    final int? timeoutSeconds = int.tryParse(timeoutString);
    if (timeoutSeconds == null || timeoutSeconds <= 0) {
      throwToolExit(
        'Invalid value "$timeoutString" provided to the option --timeout: '
        'expected a positive integer representing seconds.',
      );
    }
    return timeoutSeconds;
  }

  void _registerScreenshotCallbacks(Device device, Directory screenshotDir) {
    final ToolContext(:Logger logger, :Signals signals) = toolContext;
    logger.printTrace('Registering signal handlers...');
    final tokens = <ProcessSignal, Object>{};
    for (final ProcessSignal signal in signalsToHandle) {
      tokens[signal] = signals.addHandler(signal, (ProcessSignal signal) {
        _unregisterScreenshotCallbacks();
        logger.printError('Caught $signal');
        return _takeScreenshot(device, screenshotDir);
      });
    }
    screenshotTokens = tokens;

    final int? timeoutSeconds = _timeoutSeconds;
    if (timeoutSeconds != null) {
      timeoutTimer = Timer(Duration(seconds: timeoutSeconds), () {
        _unregisterScreenshotCallbacks();
        _takeScreenshot(device, screenshotDir);
        throwToolExit('Timed out after $timeoutSeconds seconds');
      });
    }
  }

  void _unregisterScreenshotCallbacks() {
    if (screenshotTokens != null) {
      final ToolContext(:Logger logger, :Signals signals) = toolContext;
      logger.printTrace('Unregistering signal handlers...');
      for (final MapEntry<ProcessSignal, Object> entry in screenshotTokens!.entries) {
        signals.removeHandler(entry.key, entry.value);
      }
    }
    timeoutTimer?.cancel();
  }

  String? _getTestFile() {
    final ToolContext(:FileSystem fs, :Logger logger) = toolContext;
    final String? driver = getValue(_driver);
    if (driver != null) {
      return driver;
    }

    // If the --driver argument wasn't provided, then derive the value from
    // the target file.
    String appFile = fs.path.normalize(targetFile);

    // This command extends `flutter run` and therefore CWD == package dir
    final String packageDir = fs.currentDirectory.path;

    // Make appFile path relative to package directory because we are looking
    // for the corresponding test file relative to it.
    if (!fs.path.isRelative(appFile)) {
      if (!fs.path.isWithin(packageDir, appFile)) {
        logger.printError('Application file $appFile is outside the package directory $packageDir');
        return null;
      }

      appFile = fs.path.relative(appFile, from: packageDir);
    }

    final List<String> parts = fs.path.split(appFile);

    if (parts.length < 2) {
      logger.printError(
        'Application file $appFile must reside in one of the sub-directories '
        'of the package structure, not in the root directory.',
      );
      return null;
    }

    // Look for the test file inside `test_driver/` matching the sub-path, e.g.
    // if the application is `lib/foo/bar.dart`, the test file is expected to
    // be `test_driver/foo/bar_test.dart`.
    final String pathWithNoExtension = fs.path.withoutExtension(
      fs.path.joinAll(<String>[packageDir, 'test_driver', ...parts.skip(1)]),
    );
    return '${pathWithNoExtension}_test${fs.path.extension(appFile)}';
  }

  Future<void> _takeScreenshot(Device device, Directory outputDirectory) async {
    if (!device.supportsScreenshot) {
      return;
    }
    final ToolContext(:FileSystemUtils fileSystemUtils, :Logger logger) = toolContext;
    try {
      outputDirectory.createSync(recursive: true);
      final File outputFile = fileSystemUtils.getUniqueFile(outputDirectory, 'drive', 'png');
      await device.takeScreenshot(outputFile);
      logger.printStatus('Screenshot written to ${outputFile.path}');
    } on Exception catch (error) {
      logger.printError('Error taking screenshot: $error');
    }
  }
}
