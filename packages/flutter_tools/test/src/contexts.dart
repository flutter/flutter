// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/memory.dart';
import 'package:flutter_tools/runner.dart';
import 'package:flutter_tools/src/android/android_sdk.dart';
import 'package:flutter_tools/src/android/gradle_utils.dart';
import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/signals.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/terminal.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/dart/pub.dart';
import 'package:flutter_tools/src/device.dart';
import 'package:flutter_tools/src/devtools_launcher.dart';
import 'package:flutter_tools/src/doctor.dart';
import 'package:flutter_tools/src/experimental/extension_manager.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/flutter_application_package.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/pre_run_validator.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/reporting/crash_reporting.dart';
import 'package:flutter_tools/src/resident_runner.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';
import 'package:flutter_tools/src/runner/flutter_command_runner.dart';
import 'package:flutter_tools/src/runner/local_engine.dart';
import 'package:flutter_tools/src/template.dart';
import 'package:flutter_tools/src/version.dart';
import 'package:unified_analytics/unified_analytics.dart';

import 'fake_process_manager.dart';
import 'fakes.dart';
import 'throwing_pub.dart';

/// Concrete test implementation of [FlutterCommandContext] with lazy,
/// cross-wired defaults for unit and hermetic command tests.
///
/// Intentionally does not `extend Fake` so additions to [FlutterCommandContext]
/// fail loudly at compile time.
class TestFlutterCommandContext
    implements FlutterApplicationPackageFactoryContext, FlutterCommandContext {
  TestFlutterCommandContext({
    FlutterCommandContext? base,
    Analytics? analytics,
    AndroidSdk? androidSdk,
    ApplicationPackageFactory? applicationPackageFactory,
    this._artifacts,
    Cache? cache,
    CocoaPods? cocoaPods,
    Config? config,
    DeviceManager? deviceManager,
    Doctor? doctor,
    FeatureFlags? featureFlags,
    FileSystemUtils? fileSystemUtils,
    FlutterVersion? flutterVersion,
    FileSystem? fs,
    GradleUtils? gradleUtils,
    Logger? logger,
    OperatingSystemUtils? os,
    OutputPreferences? outputPreferences,
    Platform? platform,
    PlistParser? plistParser,
    PreRunValidator? preRunValidator,
    ProcessInfo? processInfo,
    ProcessManager? processManager,
    ProcessUtils? processUtils,
    FlutterProjectFactory? projectFactory,
    Pub? pub,
    Signals? signals,
    Stdio? stdio,
    SystemClock? systemClock,
    TemplatePathProvider? templatePathProvider,
    TemplateRenderer? templateRenderer,
    AnsiTerminal? terminal,
    UserMessages? userMessages,
  }) : _base = base is TestFlutterCommandContext ? base._base : base,
       _directBase = base,
       _fsOverridden = fs != null,
       _hasExplicitArtifacts =
           _artifacts != null || (base is TestFlutterCommandContext && base._hasExplicitArtifacts),
       _analytics = analytics ?? (base is TestFlutterCommandContext ? base._analytics : null),
       _androidSdk = androidSdk ?? (base is TestFlutterCommandContext ? base._androidSdk : null),
       _applicationPackageFactory =
           applicationPackageFactory ??
           (base is TestFlutterCommandContext ? base._applicationPackageFactory : null),
       _cache = cache ?? (base is TestFlutterCommandContext ? base._cache : null),
       _cocoaPods = cocoaPods ?? (base is TestFlutterCommandContext ? base._cocoaPods : null),
       _config = config ?? (base is TestFlutterCommandContext ? base._config : null),
       _deviceManager =
           deviceManager ?? (base is TestFlutterCommandContext ? base._deviceManager : null),
       _doctor = doctor ?? (base is TestFlutterCommandContext ? base._doctor : null),
       _featureFlags =
           featureFlags ?? (base is TestFlutterCommandContext ? base._featureFlags : null),
       _fileSystemUtils =
           fileSystemUtils ?? (base is TestFlutterCommandContext ? base._fileSystemUtils : null),
       _flutterVersion =
           flutterVersion ?? (base is TestFlutterCommandContext ? base._flutterVersion : null),
       _fs = fs ?? (base is TestFlutterCommandContext ? base._fs : null),
       _gradleUtils = gradleUtils ?? (base is TestFlutterCommandContext ? base._gradleUtils : null),
       _logger = logger ?? (base is TestFlutterCommandContext ? base._logger : null),
       _os = os ?? (base is TestFlutterCommandContext ? base._os : null),
       _outputPreferences =
           outputPreferences ??
           (base is TestFlutterCommandContext ? base._outputPreferences : null),
       _platform = platform ?? (base is TestFlutterCommandContext ? base._platform : null),
       _plistParser = plistParser ?? (base is TestFlutterCommandContext ? base._plistParser : null),
       _preRunValidator =
           preRunValidator ?? (base is TestFlutterCommandContext ? base._preRunValidator : null),
       _processInfo = processInfo ?? (base is TestFlutterCommandContext ? base._processInfo : null),
       _processManager =
           processManager ?? (base is TestFlutterCommandContext ? base._processManager : null),
       _processUtils =
           processUtils ?? (base is TestFlutterCommandContext ? base._processUtils : null),
       _projectFactory =
           projectFactory ?? (base is TestFlutterCommandContext ? base._projectFactory : null),
       _pub = pub ?? (base is TestFlutterCommandContext ? base._pub : null),
       _signals = signals ?? (base is TestFlutterCommandContext ? base._signals : null),
       _stdio = stdio ?? (base is TestFlutterCommandContext ? base._stdio : null),
       _systemClock = systemClock ?? (base is TestFlutterCommandContext ? base._systemClock : null),
       _templatePathProvider =
           templatePathProvider ??
           (base is TestFlutterCommandContext ? base._templatePathProvider : null),
       _templateRenderer =
           templateRenderer ?? (base is TestFlutterCommandContext ? base._templateRenderer : null),
       _terminal = terminal ?? (base is TestFlutterCommandContext ? base._terminal : null),
       _userMessages =
           userMessages ?? (base is TestFlutterCommandContext ? base._userMessages : null);

  final FlutterCommandContext? _base;
  final FlutterCommandContext? _directBase;
  final bool _fsOverridden;
  final bool _hasExplicitArtifacts;
  final Analytics? _analytics;
  final AndroidSdk? _androidSdk;
  final ApplicationPackageFactory? _applicationPackageFactory;
  final Artifacts? _artifacts;
  final Cache? _cache;
  final CocoaPods? _cocoaPods;
  final Config? _config;
  final DeviceManager? _deviceManager;
  final Doctor? _doctor;
  final FeatureFlags? _featureFlags;
  final FileSystemUtils? _fileSystemUtils;
  final FlutterVersion? _flutterVersion;
  final FileSystem? _fs;
  final GradleUtils? _gradleUtils;
  final Logger? _logger;
  final OperatingSystemUtils? _os;
  final OutputPreferences? _outputPreferences;
  final Platform? _platform;
  final PlistParser? _plistParser;
  final PreRunValidator? _preRunValidator;
  final ProcessInfo? _processInfo;
  final ProcessManager? _processManager;
  final ProcessUtils? _processUtils;
  final FlutterProjectFactory? _projectFactory;
  final Pub? _pub;
  final Signals? _signals;
  final Stdio? _stdio;
  final SystemClock? _systemClock;
  final TemplatePathProvider? _templatePathProvider;
  final TemplateRenderer? _templateRenderer;
  final AnsiTerminal? _terminal;
  final UserMessages? _userMessages;

  @override
  late final Analytics analytics = _analytics ?? _base?.analytics ?? const NoOpAnalytics();

  @override
  AndroidSdk? get androidSdk => _androidSdk;

  @override
  late final ApplicationPackageFactory applicationPackageFactory =
      _applicationPackageFactory ??
      _base?.applicationPackageFactory ??
      FlutterApplicationPackageFactory(
        plistParserBuilder: () => plistParser,
        templatePathProvider: templatePathProvider,
        context: this,
      );

  @override
  late final Artifacts artifacts = switch (_artifacts) {
    final DeferredArtifacts deferredArtifacts => deferredArtifacts,
    final Artifacts providedArtifacts => DeferredArtifacts(providedArtifacts),
    null =>
      (!_fsOverridden
              ? _directBase?.artifacts
              : (_directBase is TestFlutterCommandContext && _directBase._hasExplicitArtifacts
                    ? _directBase.artifacts
                    : null)) ??
          _base?.artifacts ??
          DeferredArtifacts(FakeArtifacts(fileSystem: fs)),
  };

  @override
  late final Cache cache = _cache ?? _base?.cache ?? FakeCache(fileSystem: fs);

  @override
  late final CocoaPods cocoaPods = _cocoaPods ?? _base?.cocoaPods ?? FakeCocoaPods();

  @override
  late final Config config = _config ?? _base?.config ?? FakeConfig();

  @override
  late final DeviceManager deviceManager =
      _deviceManager ?? _base?.deviceManager ?? FakeDeviceManager();

  @override
  late final Doctor doctor = _doctor ?? _base?.doctor ?? FakeDoctor();

  @override
  late final FeatureFlags featureFlags = _featureFlags ?? _base?.featureFlags ?? TestFeatureFlags();

  @override
  late final FileSystemUtils fileSystemUtils =
      _fileSystemUtils ??
      _base?.fileSystemUtils ??
      FileSystemUtils(fileSystem: fs, platform: platform);

  @override
  late final FlutterVersion flutterVersion =
      _flutterVersion ?? _base?.flutterVersion ?? FakeFlutterVersion();

  @override
  late final FileSystem fs = _fs ?? _directBase?.fs ?? _base?.fs ?? MemoryFileSystem.test();

  @override
  late final GradleUtils gradleUtils = _gradleUtils ?? _base?.gradleUtils ?? FakeGradleUtils();

  @override
  late final Logger logger = _logger ?? _directBase?.logger ?? _base?.logger ?? BufferLogger.test();

  @override
  late final OperatingSystemUtils os = _os ?? _base?.os ?? FakeOperatingSystemUtils();

  @override
  late final OutputPreferences outputPreferences =
      _outputPreferences ?? _base?.outputPreferences ?? OutputPreferences.test();

  @override
  late final Platform platform = _platform ?? _base?.platform ?? FakePlatform();

  @override
  late final PlistParser plistParser = _plistParser ?? _base?.plistParser ?? FakePlistParser();

  @override
  late final PreRunValidator preRunValidator =
      _preRunValidator ?? _base?.preRunValidator ?? const NoOpPreRunValidator();

  @override
  late final ProcessInfo processInfo = _processInfo ?? _base?.processInfo ?? ProcessInfo.test(fs);

  @override
  late final ProcessManager processManager =
      _processManager ?? _base?.processManager ?? FakeProcessManager.any();

  @override
  late final ProcessUtils processUtils =
      _processUtils ??
      _base?.processUtils ??
      ProcessUtils(processManager: processManager, logger: logger);

  @override
  late final FlutterProjectFactory projectFactory =
      _projectFactory ??
      _base?.projectFactory ??
      FlutterProjectFactory(
        config: config,
        featureFlags: TestFeatureFlags(),
        fileSystem: fs,
        logger: logger,
        plistParser: FakePlistParser(),
        xcode: FakeXcode(),
        xcodeProjectInterpreter: FakeXcodeProjectInterpreter(),
      );

  @override
  late final Pub pub = _pub ?? _base?.pub ?? const ThrowingPub();

  @override
  late final Signals signals = _signals ?? _base?.signals ?? Signals.test();

  @override
  late final Stdio stdio = _stdio ?? _base?.stdio ?? FakeStdio();

  @override
  late final SystemClock systemClock = _systemClock ?? _base?.systemClock ?? const SystemClock();

  @override
  late final TemplatePathProvider templatePathProvider =
      _templatePathProvider ??
      _base?.templatePathProvider ??
      TemplatePathProvider(flutterRoot: cache.flutterRoot);

  @override
  late final TemplateRenderer templateRenderer =
      _templateRenderer ?? _base?.templateRenderer ?? const MustacheTemplateRenderer();

  @override
  late final AnsiTerminal terminal =
      _terminal ?? _base?.terminal ?? AnsiTerminal(stdio: stdio, platform: platform);

  @override
  late final UserMessages userMessages = _userMessages ?? _base?.userMessages ?? UserMessages();

  /// Returns a copy with [fs] and/or [logger] replaced.
  TestFlutterCommandContext copyWith({FileSystem? fs, Logger? logger}) {
    return TestFlutterCommandContext(base: this, fs: fs ?? this.fs, logger: logger ?? this.logger);
  }
}

/// Concrete test implementation of [FlutterCommandRunnerContext].
class TestFlutterCommandRunnerContext extends TestFlutterCommandContext
    implements FlutterCommandRunnerContext {
  TestFlutterCommandRunnerContext({
    super.base,
    super.analytics,
    super.applicationPackageFactory,
    super.artifacts,
    super.cache,
    super.cocoaPods,
    super.config,
    super.deviceManager,
    super.doctor,
    super.featureFlags,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.gradleUtils,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.plistParser,
    super.preRunValidator,
    super.processInfo,
    super.processManager,
    super.processUtils,
    super.projectFactory,
    super.pub,
    super.signals,
    super.stdio,
    super.systemClock,
    super.templatePathProvider,
    super.templateRenderer,
    super.terminal,
    super.userMessages,
    this._botDetector,
    this._devtoolsLauncher,
    this._extensionManager,
    this._localEngineLocator,
    this._shutdownHooks,
  }) : _runnerBase = base;

  final FlutterCommandContext? _runnerBase;
  final BotDetector? _botDetector;
  final DevtoolsLauncher? _devtoolsLauncher;
  final ExtensionManager? _extensionManager;
  final LocalEngineLocator? _localEngineLocator;
  final ShutdownHooks? _shutdownHooks;

  @override
  late final BotDetector botDetector =
      _botDetector ??
      switch (_runnerBase) {
        final BotDetectorProvider provider => provider.botDetector,
        _ => const FakeBotDetector(false),
      };

  @override
  late final DevtoolsLauncher devtoolsLauncher =
      _devtoolsLauncher ??
      switch (_runnerBase) {
        final DevtoolsLauncherProvider provider => provider.devtoolsLauncher,
        _ => FakeDevtoolsLauncher(),
      };

  @override
  late final ExtensionManager extensionManager =
      _extensionManager ??
      switch (_runnerBase) {
        final ExtensionManagerProvider provider => provider.extensionManager,
        _ => FakeExtensionManager(),
      };

  @override
  late final LocalEngineLocator localEngineLocator =
      _localEngineLocator ??
      switch (_runnerBase) {
        final LocalEngineLocatorProvider provider => provider.localEngineLocator,
        _ => LocalEngineLocator(
          fileSystem: fs,
          flutterRoot: cache.flutterRoot,
          logger: logger,
          platform: platform,
          userMessages: userMessages,
        ),
      };

  @override
  late final ShutdownHooks shutdownHooks =
      _shutdownHooks ??
      switch (_runnerBase) {
        final ShutdownHooksProvider provider => provider.shutdownHooks,
        _ => ShutdownHooks(),
      };
}

/// Concrete test implementation of [RunToolContext].
class TestRunToolContext extends TestFlutterCommandRunnerContext implements RunToolContext {
  TestRunToolContext({
    super.base,
    super.artifacts,
    super.cache,
    super.config,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.processManager,
    super.processUtils,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.terminal,
    super.userMessages,
    super.analytics,
    super.applicationPackageFactory,
    super.botDetector,
    super.cocoaPods,
    super.deviceManager,
    super.devtoolsLauncher,
    super.doctor,
    super.extensionManager,
    super.featureFlags,
    super.gradleUtils,
    super.localEngineLocator,
    super.plistParser,
    super.pub,
    super.shutdownHooks,
    super.templatePathProvider,
    super.templateRenderer,
    this._crashReporter,
  });

  final CrashReporter? _crashReporter;

  @override
  late final CrashReporter crashReporter = _crashReporter ?? FakeCrashReporter();
}

/// Concrete test implementation of [FlutterDeviceContext] with lazy defaults.
class TestFlutterDeviceContext extends TestFlutterCommandContext implements FlutterDeviceContext {
  TestFlutterDeviceContext({
    super.base,
    super.artifacts,
    super.cache,
    super.config,
    super.fileSystemUtils,
    super.flutterVersion,
    super.fs,
    super.logger,
    super.os,
    super.outputPreferences,
    super.platform,
    super.preRunValidator,
    super.processInfo,
    super.processManager,
    super.processUtils,
    super.projectFactory,
    super.signals,
    super.stdio,
    super.systemClock,
    super.terminal,
    super.userMessages,
    this._shutdownHooks,
  });

  final ShutdownHooks? _shutdownHooks;

  @override
  late final ShutdownHooks shutdownHooks = _shutdownHooks ?? ShutdownHooks();
}
