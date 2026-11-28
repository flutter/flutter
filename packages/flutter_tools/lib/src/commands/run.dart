// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:process/process.dart';
import 'package:unified_analytics/unified_analytics.dart' as unified_analytics;
import 'package:vm_service/vm_service.dart';

import '../android/android_device.dart';
import '../android/android_engine_cli_flags.dart';
import '../android/android_workflow.dart';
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
import '../base/signals.dart';
import '../base/terminal.dart';
import '../base/time.dart';
import '../build_info.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../cache.dart';
import '../compile.dart' show ResidentCompilerFactory;
import '../context/android_context.dart';
import '../context/apple_context.dart';
import '../context/tool_context.dart';
import '../device.dart';
import '../features.dart';
import '../hook_runner.dart' show FlutterHookRunner;
import '../ios/devices.dart';
import '../project.dart';
import '../resident_runner.dart';
import '../run_cold.dart';
import '../run_hot.dart';
import '../runner/flutter_command.dart';
import '../tracing.dart';
import '../version.dart';
import '../web/compile.dart';
import '../web/devfs_config.dart';
import '../web/web_debug_config.dart';
import '../web/web_options.dart';
import '../web/web_runner.dart';
import '../windows/visual_studio.dart';
import 'daemon.dart';

/// Transitional bridge adapting [ToolContext] to [WebRunnerContext].
class _RunWebRunnerContext implements WebRunnerContext {
  _RunWebRunnerContext({
    required this.analytics,
    required this.applicationPackageFactory,
    required this.assetBundleFactory,
    required this.buildSystem,
    required this.buildTargets,
    required this.featureFlags,
    required this.toolContext,
  });

  @override
  final unified_analytics.Analytics analytics;
  @override
  final ApplicationPackageFactory applicationPackageFactory;
  @override
  final AssetBundleFactory assetBundleFactory;
  @override
  final BuildSystem buildSystem;
  @override
  final BuildTargets buildTargets;
  @override
  final FeatureFlags featureFlags;
  final ToolContext toolContext;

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
  SystemClock get systemClock => toolContext.systemClock;
  @override
  AnsiTerminal get terminal => toolContext.terminal;
  @override
  VisualStudio get visualStudio => VisualStudio(context: toolContext);
}

/// Shared logic between `flutter run` and `flutter drive` commands.
abstract class RunCommandBase extends FlutterCommand with DeviceBasedDevelopmentArtifacts {
  RunCommandBase({
    required this.assetBundleFactory,
    required this.buildSystem,
    required this.buildTargets,
    required super.toolContext,
    required super.verboseHelp,
    super.applicationPackages,
    super.outputPreferences,
    super.deviceManager,
  }) {
    registerOptionBundles(const <OptionBundle>[
      BuildModeOptionsBundle(defaultToRelease: false),
      VmServicePortOptionsBundle(),
      DeviceDiscoveryOptionsBundle(includeDeviceUser: true),
      DdsAndDevToolsOptionsBundle(),
      AndroidGradleOptionsBundle(),
      EngineRenderingFlagsBundle(includeTestFlag: true),
      WebServerOptionsBundle(),
    ]);
    CommonOptions.nativeNullAssertions.addTo(argParser, hide: !verboseHelp);
    argParser.addDescriptors(<OptionDescriptor<Object?>>[
      CommonOptions.dartDefines,
      CommonOptions.dartDefineFromFile,
      WebOptions.webDefines,
      BuildInfoOptions.flavor,
      WebOptions.webResourcesCdn,
      CommonOptions.useApplicationBinary,
      WebOptions.deprecatedJsInterop,
      CommonOptions.target,
      CommonOptions.pub,
      BuildInfoOptions.trackWidgetCreation,
      CommonOptions.fatalWarnings,
      DebuggingOptionDescriptors.adbLogFiltering,
      DebuggingOptionDescriptors.traceStartup,
      DebuggingOptionDescriptors.cacheStartupProfile,
      DebuggingOptionDescriptors.verboseSystemLogs,
      DebuggingOptionDescriptors.purgePersistentCache,
      DebuggingOptionDescriptors.route,
      DebuggingOptionDescriptors.vmserviceOutFile,
      DebuggingOptionDescriptors.disableServiceAuthCodes,
      DebuggingOptionDescriptors.disableServiceOriginCheck,
      _startPaused,
      DebuggingOptionDescriptors.dartFlags,
      DebuggingOptionDescriptors.endlessTraceBuffer,
      DebuggingOptionDescriptors.traceSystrace,
      DebuggingOptionDescriptors.traceToFile,
      DebuggingOptionDescriptors.profileMicrotasks,
      DebuggingOptionDescriptors.traceSkia,
      DebuggingOptionDescriptors.traceAllowlist,
      DebuggingOptionDescriptors.traceSkiaAllowlist,
      DebuggingOptionDescriptors.enableDartProfiling,
      DebuggingOptionDescriptors.profileStartup,
      DebuggingOptionDescriptors.enableSoftwareRendering,
      DebuggingOptionDescriptors.skiaDeterministicRendering,
      DebuggingOptionDescriptors.dartEntrypointArgs,
      DebuggingOptionDescriptors.uninstallFirst,
      WebOptions.wasm,
      DebuggingOptionDescriptors.iosProfileDebugger,
    ], verboseHelp: verboseHelp);
  }

  late final _startPaused = FlagOptionDescriptor(
    name: 'start-paused',
    defaultsTo: startPausedDefault,
    help: 'Start in a paused mode and wait for a debugger to connect.',
  );

  final AssetBundleFactory assetBundleFactory;
  final BuildSystem buildSystem;
  final BuildTargets buildTargets;

  FeatureFlags get _featureFlags => runner!.featureFlags;

  bool get traceStartup => getValue(DebuggingOptionDescriptors.traceStartup);
  bool get traceSystrace => getValue(DebuggingOptionDescriptors.traceSystrace);
  bool get enableDartProfiling => getValue(DebuggingOptionDescriptors.enableDartProfiling);
  bool get purgePersistentCache => getValue(DebuggingOptionDescriptors.purgePersistentCache);
  bool get disableServiceAuthCodes => getValue(DebuggingOptionDescriptors.disableServiceAuthCodes);
  bool get disableServiceOriginCheck =>
      getValue(DebuggingOptionDescriptors.disableServiceOriginCheck);
  bool get cacheStartupProfile => getValue(DebuggingOptionDescriptors.cacheStartupProfile);
  bool get runningWithPrebuiltApplication => prebuiltApplicationBinaryPath != null;
  String? get prebuiltApplicationBinaryPath => getValue(CommonOptions.useApplicationBinary);
  bool get trackWidgetCreation => getValue(BuildInfoOptions.trackWidgetCreation);
  ImpellerStatus get enableImpeller =>
      ImpellerStatus.fromBool(getValue(DebuggingOptionDescriptors.enableImpeller));
  bool get enableFlutterGpu => getValue(DebuggingOptionDescriptors.enableFlutterGpu) ?? false;
  bool get enableVulkanValidation => getValue(DebuggingOptionDescriptors.enableVulkanValidation);
  bool get uninstallFirst => getValue(DebuggingOptionDescriptors.uninstallFirst);
  bool get enableEmbedderApi => getValue(DebuggingOptionDescriptors.enableEmbedderApi);
  bool get testFlag => getValue(DebuggingOptionDescriptors.testFlag);

  @override
  bool get refreshWirelessDevices => true;

  /// Whether to start the application paused by default.
  bool get startPausedDefault;

  String? get route => getValue(DebuggingOptionDescriptors.route);

  String? get traceAllowlist => getValue(DebuggingOptionDescriptors.traceAllowlist);

  bool get useWasm => getValue(WebOptions.wasm);

  // Keep in sync with the [TestCommand.webRenderer] getter.
  WebRendererMode get webRenderer {
    final List<String> dartDefines = extractDartDefines(
      defineConfigJsonMap: extractDartDefineConfigJsonMap(),
    );
    return WebRendererMode.fromDartDefines(dartDefines, useWasm: useWasm);
  }

  /// Create a debugging options instance for the current `run` or `drive` invocation.
  @visibleForTesting
  @protected
  Future<DebuggingOptions> createDebuggingOptions({WebDevServerConfig? webDevServerConfig}) async {
    final BuildInfo buildInfo = await getBuildInfo();
    final int? webBrowserDebugPort = _featureFlags.isWebEnabled
        ? getValue(WebOptions.webBrowserDebugPort)
        : null;
    final List<String> webBrowserFlags = _featureFlags.isWebEnabled
        ? getValue(WebOptions.webBrowserFlags)
        : const <String>[];

    final bool? webCrossOriginIsolation = wasParsed(WebOptions.crossOriginIsolation)
        ? getValue(WebOptions.crossOriginIsolation)
        : null;
    final bool? iosProfileDebugger = wasParsed(DebuggingOptionDescriptors.iosProfileDebugger)
        ? getValue(DebuggingOptionDescriptors.iosProfileDebugger)
        : null;

    final webConfig = WebDebugConfig(
      enableExposeUrl: _featureFlags.isWebEnabled && getValue(WebOptions.webAllowExposeUrl),
      useSseForDebugProxy:
          _featureFlags.isWebEnabled && getValue(WebOptions.webServerDebugProtocol) == 'sse',
      useSseForDebugBackend:
          _featureFlags.isWebEnabled && getValue(WebOptions.webServerDebugBackendProtocol) == 'sse',
      useSseForInjectedClient:
          _featureFlags.isWebEnabled &&
          getValue(WebOptions.webServerDebugInjectedClientProtocol) == 'sse',
      runHeadless: _featureFlags.isWebEnabled && getValue(WebOptions.webRunHeadless),
      browserDebugPort: webBrowserDebugPort,
      browserFlags: webBrowserFlags,
      enableExpressionEvaluation:
          !buildInfo.mode.isRelease &&
          _featureFlags.isWebEnabled &&
          getValue(WebOptions.webEnableExpressionEvaluation),
      launchUrl: !buildInfo.mode.isRelease && _featureFlags.isWebEnabled
          ? getValue(WebOptions.webLaunchUrl)
          : null,
      crossOriginIsolation: webCrossOriginIsolation,
      nativeNullAssertions:
          !buildInfo.mode.isRelease && getValue(CommonOptions.nativeNullAssertions),
      renderer: webRenderer,
      useWasm: useWasm,
      devServerConfig: webDevServerConfig,
      webDefines: extractWebDefines(),
    );

    if (buildInfo.mode.isRelease) {
      return DebuggingOptions.disabled(
        buildInfo,
        dartEntrypointArgs: getValue(DebuggingOptionDescriptors.dartEntrypointArgs),
        platformOptions: <PlatformDebuggingOptions>[webConfig],
        enableImpeller: enableImpeller,
        enableFlutterGpu: enableFlutterGpu,
        enableVulkanValidation: enableVulkanValidation,
        uninstallFirst: uninstallFirst,
        enableDartProfiling: enableDartProfiling,
        enableEmbedderApi: enableEmbedderApi,
        usingCISystem: usingCISystem,
        debugLogsDirectoryPath: debugLogsDirectoryPath,
        enableHcpp: explicitEnableHcpp,
        testFlag: testFlag,
        iosProfileDebugger: iosProfileDebugger,
        traceSystrace: traceSystrace,
      );
    } else {
      return DebuggingOptions.enabled(
        buildInfo,
        startPaused: getValue(_startPaused),
        disableServiceAuthCodes: disableServiceAuthCodes,
        disableServiceOriginCheck: disableServiceOriginCheck,
        cacheStartupProfile: cacheStartupProfile,
        enableDds: enableDds,
        adbLogFiltering:
            hasOption(DebuggingOptionDescriptors.adbLogFiltering) &&
            getValue(DebuggingOptionDescriptors.adbLogFiltering),
        dartEntrypointArgs: getValue(DebuggingOptionDescriptors.dartEntrypointArgs),
        dartFlags: getValue(DebuggingOptionDescriptors.dartFlags) ?? '',
        useTestFonts:
            hasOption(DebuggingOptionDescriptors.useTestFonts) &&
            getValue(DebuggingOptionDescriptors.useTestFonts),
        enableSoftwareRendering:
            hasOption(DebuggingOptionDescriptors.enableSoftwareRendering) &&
            getValue(DebuggingOptionDescriptors.enableSoftwareRendering),
        skiaDeterministicRendering:
            hasOption(DebuggingOptionDescriptors.skiaDeterministicRendering) &&
            getValue(DebuggingOptionDescriptors.skiaDeterministicRendering),
        traceSkia: getValue(DebuggingOptionDescriptors.traceSkia),
        traceAllowlist: traceAllowlist,
        traceSkiaAllowlist: getValue(DebuggingOptionDescriptors.traceSkiaAllowlist),
        traceSystrace: traceSystrace,
        traceToFile: getValue(DebuggingOptionDescriptors.traceToFile),
        endlessTraceBuffer: getValue(DebuggingOptionDescriptors.endlessTraceBuffer),
        profileMicrotasks: getValue(DebuggingOptionDescriptors.profileMicrotasks),
        purgePersistentCache: purgePersistentCache,
        deviceVmServicePort: deviceVmservicePort,
        hostVmServicePort: hostVmservicePort,
        disablePortPublication: await disablePortPublication,
        ddsPort: ddsPort,
        devToolsServerAddress: devToolsServerAddress,
        verboseSystemLogs: getValue(DebuggingOptionDescriptors.verboseSystemLogs),
        platformOptions: <PlatformDebuggingOptions>[webConfig],
        vmserviceOutFile: getValue(DebuggingOptionDescriptors.vmserviceOutFile),
        enableImpeller: enableImpeller,
        enableFlutterGpu: enableFlutterGpu,
        enableVulkanValidation: enableVulkanValidation,
        uninstallFirst: uninstallFirst,
        enableDartProfiling: enableDartProfiling,
        profileStartup: getValue(DebuggingOptionDescriptors.profileStartup),
        enableEmbedderApi: enableEmbedderApi,
        usingCISystem: usingCISystem,
        debugLogsDirectoryPath: debugLogsDirectoryPath,
        enableDevTools: getValue(DebuggingOptionDescriptors.enableDevTools),
        ipv6: getValue(DebuggingOptionDescriptors.ipv6),
        printDtd: getValue(CommonOptions.printDtd),
        enableHcpp: explicitEnableHcpp,
        testFlag: testFlag,
        iosProfileDebugger: iosProfileDebugger,
      );
    }
  }

  Future<WebDevServerConfig> webDevServerConfigCore() async {
    final ToolContext(:FileSystem fs, :Logger logger) = toolContext;
    final WebDevServerConfig fileConfig = await WebDevServerConfig.loadFromFile(
      fileSystem: fs,
      logger: logger,
    );

    final int? webPort = getValue(WebOptions.webPort);

    // Determine HTTPS config with CLI > file precedence
    final HttpsConfig? httpsConfig = HttpsConfig.parse(
      getValue(WebOptions.webTlsCertPath) ?? fileConfig.https?.certPath,
      getValue(WebOptions.webTlsCertKeyPath) ?? fileConfig.https?.certKeyPath,
    );

    final String? baseHref = getValue(WebOptions.baseHref) ?? fileConfig.baseHref;
    if (baseHref != null && !(baseHref.startsWith('/') && baseHref.endsWith('/'))) {
      throwToolExit(
        'Received a --base-href value of "$baseHref"\n'
        '--base-href should start and end with /',
      );
    }

    final WebDevServerConfig webDevServerConfig = fileConfig.copyWith(
      host: getValue(WebOptions.webHostname),
      port: webPort,
      https: httpsConfig,
      headers: extractWebHeaders(),
      baseHref: baseHref,
    );
    return webDevServerConfig;
  }

  @protected
  void validatePrebuiltAndroidApplicationFlags() {
    // First, verify the build mode.
    if (getBuildMode() != BuildMode.release) {
      return;
    }

    // Then, verify an Android prebuilt application is being run.
    final String? applicationBinary = hasOption(CommonOptions.useApplicationBinary)
        ? getValue(CommonOptions.useApplicationBinary)
        : null;
    if (applicationBinary != null && applicationBinary.toLowerCase().endsWith('.apk')) {
      final Iterable<String> intentFlags = AndroidEngineCliFlags.allFlags.where(
        (String flag) => argParser.options.containsKey(flag) && argResults?.wasParsed(flag) == true,
      );

      if (intentFlags.isNotEmpty) {
        throwToolExit(
          'Running a prebuilt APK with --${FlutterOptions.kUseApplicationBinary} in release mode with flags used to configure the Flutter Android engine '
          '(${intentFlags.map((String flag) => '--$flag').join(', ')}) is no longer supported. Define the required flags via the Android manifest instead. See '
          'https://docs.flutter.dev/release/breaking-changes/restrict-command-line-flags-prebuilt-android-release-binaries for more details.',
        );
      }
    }
  }
}

class RunCommand extends RunCommandBase {
  RunCommand({
    required this.appleContext,
    required super.assetBundleFactory,
    required super.buildSystem,
    required super.buildTargets,
    required this._devtoolsLauncher,
    required super.toolContext,
    this._androidContext,
    this._androidWorkflow,
    super.applicationPackages,
    this.deviceManager,
    this._flutterHookRunner,
    this._webRunnerFactory,
    super.verboseHelp = false,
  }) : super(deviceManager: deviceManager) {
    requiresPubspecYaml();
    registerOptionBundles(const <OptionBundle>[
      FilesystemOptionsBundle(),
      ResidentCompilerOptionsBundle(
        includeFrontendServerStarterPath: true,
        includeExtraDartFlags: true,
      ),
    ]);
    argParser.addDescriptors(const <OptionDescriptor<Object?>>[
      CommonOptions.enableExperiment,
      DebuggingOptionDescriptors.publishPort,
      BuildInfoOptions.ignoreDeprecation,
      CommonOptions.machine,
      DebuggingOptionDescriptors.useTestFonts,
      _awaitFirstFrameWhenTracing,
      DebuggingOptionDescriptors.build,
      DebuggingOptionDescriptors.projectRoot,
      _hot,
      _resident,
      DebuggingOptionDescriptors.pidFile,
      DebuggingOptionDescriptors.reportReady,
      _benchmark,
    ], verboseHelp: verboseHelp);
  }

  static const _awaitFirstFrameWhenTracing = FlagOptionDescriptor(
    name: 'await-first-frame-when-tracing',
    defaultsTo: true,
    help:
        'Whether to wait for the first frame when tracing startup ("--trace-startup"), '
        'or just dump the trace as soon as the application is running. The first frame '
        'is detected by looking for a Timeline event with the name '
        '"${Tracing.firstUsefulFrameEventName}". '
        "By default, the widgets library's binding takes care of sending this event.",
  );

  static const _hot = FlagOptionDescriptor(
    name: 'hot',
    defaultsTo: kHotReloadDefault,
    help: 'Run with support for hot reloading. Only available for debug mode. Not available with "--trace-startup".',
  );

  static const _resident = FlagOptionDescriptor(
    name: 'resident',
    defaultsTo: true,
    verboseOnly: true,
    help: 'Stay resident after launching the application. Not available with "--trace-startup".',
  );

  static const _benchmark = FlagOptionDescriptor(
    name: 'benchmark',
    negatable: false,
    verboseOnly: true,
    help:
        'Enable a benchmarking mode. This will run the given application, '
        'measure the startup time and the app restart time, write the '
        'results out to "refresh_benchmark.json", and exit. This flag is '
        'intended for use in generating automated flutter benchmarks.',
  );

  final AndroidContext? _androidContext;
  final AndroidWorkflow? _androidWorkflow;
  final AppleContext appleContext;
  final DeviceManager? deviceManager;
  final DevtoolsLauncher _devtoolsLauncher;
  final FlutterHookRunner? _flutterHookRunner;
  final WebRunnerFactory? _webRunnerFactory;

  @override
  final name = 'run';

  @override
  DeprecationBehavior get deprecationBehavior => getValue(BuildInfoOptions.ignoreDeprecation)
      ? DeprecationBehavior.ignore
      : _deviceDeprecationBehavior;
  DeprecationBehavior _deviceDeprecationBehavior = DeprecationBehavior.none;

  @override
  final description = 'Run your Flutter app on an attached device.';

  @override
  String get category => FlutterCommandCategory.project;

  List<Device>? devices;
  Future<WebDevServerConfig?> getWebDevServerConfig() async {
    // Only support "web mode" with a single web device due to resident runner
    // refactoring required otherwise.

    if (_featureFlags.isWebEnabled &&
        devices != null &&
        devices!.length == 1 &&
        await devices!.single.targetPlatform == TargetPlatform.web_javascript) {
      final WebDevServerConfig webDevServerConfig = await webDevServerConfigCore();
      return webDevServerConfig;
    }
    return null;
  }

  String? get userIdentifier => getValue(CommonOptions.deviceUser);

  @override
  bool get startPausedDefault => false;

  @override
  Future<String?> get usagePath async {
    final String? command = await super.usagePath;

    if (devices == null) {
      return command;
    }
    if (devices!.length > 1) {
      return '$command/all';
    }
    return '$command/${(await devices![0].targetPlatform).getName()}';
  }

  @override
  Future<unified_analytics.Event> unifiedAnalyticsUsageValues(String commandPath) async {
    final AnalyticsUsageValuesRecord record = await _sharedAnalyticsUsageValues;

    return unified_analytics.Event.commandUsageValues(
      workflow: commandPath,
      commandHasTerminal: hasTerminal,
      runIsEmulator: record.runIsEmulator,
      runTargetName: record.runTargetName,
      runTargetOsVersion: record.runTargetOsVersion,
      runModeName: record.runModeName,
      runProjectModule: record.runProjectModule,
      runProjectHostLanguage: record.runProjectHostLanguage,
      runAndroidEmbeddingVersion: record.runAndroidEmbeddingVersion,
      runEnableImpeller: record.runEnableImpeller,
      runIOSInterfaceType: record.runIOSInterfaceType,
      runIsTest: record.runIsTest,
      runEnableHcpp: record.runEnableHcpp,
    );
  }

  late final Future<AnalyticsUsageValuesRecord> _sharedAnalyticsUsageValues = (() async {
    String deviceType, deviceOsVersion;
    bool isEmulator;
    var anyAndroidDevices = false;
    var anyIOSDevices = false;
    var anyWirelessIOSDevices = false;

    if (devices == null || devices!.isEmpty) {
      deviceType = 'none';
      deviceOsVersion = 'none';
      isEmulator = false;
    } else if (devices!.length == 1) {
      final Device device = devices![0];
      final TargetPlatform platform = await device.targetPlatform;
      anyAndroidDevices = platform == TargetPlatform.android;
      anyIOSDevices = platform == TargetPlatform.ios;
      if (device is IOSDevice && device.isWirelesslyConnected) {
        anyWirelessIOSDevices = true;
      }
      deviceType = platform.getName();
      deviceOsVersion = await device.sdkNameAndVersion;
      isEmulator = await device.isLocalEmulator;
    } else {
      deviceType = 'multiple';
      deviceOsVersion = 'multiple';
      isEmulator = false;
      for (final Device device in devices!) {
        final TargetPlatform platform = await device.targetPlatform;
        anyAndroidDevices = anyAndroidDevices || (platform == TargetPlatform.android);
        anyIOSDevices = anyIOSDevices || (platform == TargetPlatform.ios);
        if (device is IOSDevice && device.isWirelesslyConnected) {
          anyWirelessIOSDevices = true;
        }
        if (anyAndroidDevices && anyIOSDevices) {
          break;
        }
      }
    }

    String? iOSInterfaceType;
    if (anyIOSDevices) {
      iOSInterfaceType = anyWirelessIOSDevices ? 'wireless' : 'usb';
    }

    String? androidEmbeddingVersion;
    final hostLanguage = <String>[];
    final FileSystem fs = toolContext.fs;
    if (anyAndroidDevices) {
      final AndroidProject androidProject = project.android;
      if (androidProject.existsSync()) {
        hostLanguage.add(androidProject.isKotlin ? 'kotlin' : 'java');
        androidEmbeddingVersion = androidProject.getEmbeddingVersion().toString().split('.').last;
      }
    }
    if (anyIOSDevices) {
      final IosProject iosProject = project.ios;
      if (iosProject.exists) {
        final Iterable<File> swiftFiles = iosProject.hostAppRoot
            .listSync(recursive: true, followLinks: false)
            .whereType<File>()
            .where((File file) => fs.path.extension(file.path) == '.swift');
        hostLanguage.add(swiftFiles.isNotEmpty ? 'swift' : 'objc');
      }
    }

    final BuildInfo buildInfo = await getBuildInfo();
    final String modeName = buildInfo.modeName;
    return (
      runIsEmulator: isEmulator,
      runTargetName: deviceType,
      runTargetOsVersion: deviceOsVersion,
      runModeName: modeName,
      runProjectModule: project.isModule,
      runProjectHostLanguage: hostLanguage.join(','),
      runAndroidEmbeddingVersion: androidEmbeddingVersion,
      runEnableImpeller: enableImpeller.asBool,
      runIOSInterfaceType: iOSInterfaceType,
      runIsTest: targetFile.endsWith('_test.dart'),
      // Best-effort estimate from the main manifest; does not account for build-type
      // or flavor overlay manifests (e.g. EnableHcpp set only in src/debug/).
      runEnableHcpp: anyAndroidDevices && project.android.existsSync()
          ? (explicitEnableHcpp ?? project.android.computeHcppEnabled(ifAbsent: enableHcpp))
          : null,
    );
  })();

  @override
  bool get shouldRunPub {
    // If we are running with a prebuilt application, do not run pub.
    if (runningWithPrebuiltApplication) {
      return false;
    }

    return super.shouldRunPub;
  }

  bool shouldUseHotMode(BuildInfo buildInfo) {
    final bool hotArg = getValue(_hot);
    final bool shouldUseHotMode = hotArg && !traceStartup;
    return buildInfo.isDebug && shouldUseHotMode;
  }

  bool get stayResident => getValue(_resident);
  bool get awaitFirstFrameWhenTracing => getValue(_awaitFirstFrameWhenTracing);

  /// Factory used to construct the resident compiler for each target device.
  @protected
  ResidentCompilerFactory get residentCompilerFactory => const ResidentCompilerFactory();

  @override
  Future<void> validateCommand() async {
    if (runningWithPrebuiltApplication) {
      // For Android prebuilt applications run in release mode, validate that engine configuration flags
      // are not passed.
      validatePrebuiltAndroidApplicationFlags();
    } else {
      await super.validateCommand();
    }

    devices = await findAllTargetDevices();
    if (devices == null) {
      throwToolExit(null);
    }
    final WebDevServerConfig? webDevServerConfig = await getWebDevServerConfig();
    final webMode = webDevServerConfig != null;
    if ((deviceManager?.hasSpecifiedAllDevices ?? false) && runningWithPrebuiltApplication) {
      throwToolExit(
        'Using "-d all" with "--${FlutterOptions.kUseApplicationBinary}" is not supported',
      );
    }

    if (userIdentifier != null &&
        devices!.every((Device device) => device.platformType != PlatformType.android)) {
      throwToolExit(
        '--${FlutterOptions.kDeviceUser} is only supported for Android. At least one Android device is required.',
      );
    }

    if (devices!.any((Device device) => device is AndroidDevice)) {
      _deviceDeprecationBehavior = DeprecationBehavior.exit;
    }

    if (useWasm && !webMode) {
      throwToolExit('--wasm is only supported on the web platform');
    }

    if (webRenderer == WebRendererMode.skwasm && !useWasm) {
      throwToolExit('Skwasm renderer requires --wasm');
    }

    final Logger logger = toolContext.logger;
    final String? flavor = getValue(BuildInfoOptions.flavor);
    final bool flavorsSupportedOnEveryDevice = devices!.every(
      (Device device) => device.supportsFlavors,
    );
    if (flavor != null && !flavorsSupportedOnEveryDevice) {
      logger.printWarning(
        '--flavor is only supported for Android, Linux, macOS, iOS, and Windows devices. '
        'Flavor-related features may not function properly and could '
        'behave differently in a future release.',
      );
    }

    if (wasParsed(DebuggingOptionDescriptors.build)) {
      if (getValue(DebuggingOptionDescriptors.build)) {
        logger.printWarning(
          'The "--build" flag is deprecated and will be removed in a future release. '
          'Building is the default behavior, so this flag can be safely removed.',
        );
      } else {
        logger.printWarning(
          'The "--no-build" flag is deprecated and will be removed in a future release. '
          'To use a prebuilt application, pass "--${FlutterOptions.kUseApplicationBinary}".',
        );
      }
    }
  }

  @visibleForTesting
  Future<ResidentRunner> createRunner({
    required bool hotMode,
    required List<FlutterDevice> flutterDevices,
    required String? applicationBinaryPath,
    required FlutterProject flutterProject,
  }) async {
    final FileSystem fs = toolContext.fs;

    final WebDevServerConfig? webDevServerConfig = await getWebDevServerConfig();
    final webMode = webDevServerConfig != null;
    final DebuggingOptions debuggingOptions = await createDebuggingOptions(
      webDevServerConfig: webDevServerConfig,
    );

    final runnerContext = _RunWebRunnerContext(
      analytics: analytics,
      applicationPackageFactory: applicationPackages,
      assetBundleFactory: assetBundleFactory,
      buildSystem: buildSystem,
      buildTargets: buildTargets,
      featureFlags: _featureFlags,
      toolContext: toolContext,
    );

    if (hotMode && !webMode) {
      return HotRunner(
        flutterDevices,
        context: runnerContext,
        target: targetFile,
        debuggingOptions: debuggingOptions,
        benchmarkMode: getValue(_benchmark),
        applicationBinary: applicationBinaryPath == null ? null : fs.file(applicationBinaryPath),
        projectRootPath: getValue(DebuggingOptionDescriptors.projectRoot),
        dillOutputPath: getValue(BuildInfoOptions.outputDill),
        stayResident: stayResident,
        nativeAssetsYamlFile: getValue(BuildInfoOptions.nativeAssetsYamlFile),
        dartBuilder: _flutterHookRunner,
        xcode: appleContext.xcode,
      );
    } else if (webMode) {
      return _webRunnerFactory!.createWebRunner(
        flutterDevices.single,
        context: runnerContext,
        target: targetFile,
        flutterProject: flutterProject,
        debuggingOptions: debuggingOptions,
        stayResident: stayResident,
        flutterHookRunner: _flutterHookRunner,
      );
    }
    return ColdRunner(
      flutterDevices,
      context: runnerContext,
      target: targetFile,
      debuggingOptions: debuggingOptions,
      traceStartup: traceStartup,
      awaitFirstFrameWhenTracing: awaitFirstFrameWhenTracing,
      applicationBinary: applicationBinaryPath == null ? null : fs.file(applicationBinaryPath),
      stayResident: stayResident,
      dartBuilder: _flutterHookRunner,
      xcode: appleContext.xcode,
    );
  }

  @visibleForTesting
  Daemon createMachineDaemon() {
    return Daemon.createMachineDaemon(
      analytics: analytics,
      applicationPackageFactory: applicationPackages,
      assetBundleFactory: assetBundleFactory,
      buildSystem: buildSystem,
      buildTargets: buildTargets,
      devtoolsLauncher: _devtoolsLauncher,
      featureFlags: _featureFlags,
      flutterHookRunner: _flutterHookRunner,
      toolContext: toolContext,
      webRunnerFactory: _webRunnerFactory,
      xcode: appleContext.xcode,
      androidSdk: _androidContext?.androidSdk,
      androidWorkflow: _androidWorkflow,
      deviceManager: deviceManager,
      java: _androidContext?.java,
    );
  }

  @override
  Future<FlutterCommandResult> runCommand() async {
    final ToolContext(
      :FileSystem fs,
      :Logger logger,
      :Signals signals,
      :SystemClock systemClock,
      :Terminal terminal,
    ) = toolContext;
    final ProcessInfo processInfo = this.processInfo;

    final BuildInfo buildInfo = await getBuildInfo();
    // Enable hot mode by default if `--no-hot` was not passed and we are in
    // debug mode.
    final bool hotMode = shouldUseHotMode(buildInfo);
    final String? applicationBinaryPath = prebuiltApplicationBinaryPath;
    final WebDevServerConfig? webDevServerConfig = await getWebDevServerConfig();

    if (outputMachineFormat) {
      if (devices!.length > 1) {
        throwToolExit('"--machine" does not support "-d all".');
      }
      final Daemon daemon = createMachineDaemon();
      late AppInstance app;

      final DebuggingOptions debuggingOptions = await createDebuggingOptions(
        webDevServerConfig: webDevServerConfig,
      );
      try {
        app = await daemon.appDomain.startApp(
          devices!.first,
          fs.currentDirectory.path,
          targetFile,
          route,
          debuggingOptions,
          hotMode,
          applicationBinary: applicationBinaryPath == null ? null : fs.file(applicationBinaryPath),
          trackWidgetCreation: trackWidgetCreation,
          projectRootPath: getValue(DebuggingOptionDescriptors.projectRoot),
          packagesFilePath: getValue(CommonOptions.packages),
          dillOutputPath: getValue(BuildInfoOptions.outputDill),
          userIdentifier: userIdentifier,
        );
      } on Exception catch (error) {
        throwToolExit(error.toString());
      }
      final DateTime appStartedTime = systemClock.now();
      final int result = await app.runner.waitForAppToFinish();
      if (result != 0) {
        throwToolExit(null, exitCode: result);
      }
      return FlutterCommandResult(
        ExitStatus.success,
        timingLabelParts: <String>['daemon'],
        endTimeOverride: appStartedTime,
      );
    }
    terminal.usesTerminalUi = true;

    final BuildMode buildMode = getBuildMode();
    for (final Device device in devices!) {
      if (!await device.supportsRuntimeMode(buildMode)) {
        throwToolExit(
          '${buildMode.uppercaseFriendlyName}'
          ' mode is not supported by ${device.displayName}.',
        );
      }
      if (hotMode) {
        if (!device.supportsHotReload) {
          throwToolExit(
            'Hot reload is not supported by ${device.displayName}. '
            'Run with "--no-hot".',
          );
        }
      }
    }

    final flutterDevices = <FlutterDevice>[
      for (final Device device in devices!)
        await FlutterDevice.create(
          device,
          buildInfo: buildInfo,
          context: toolContext,
          residentCompilerFactory: residentCompilerFactory,
          target: targetFile,
          userIdentifier: userIdentifier,
        ),
    ];

    final ResidentRunner runner = await createRunner(
      applicationBinaryPath: applicationBinaryPath,
      flutterDevices: flutterDevices,
      flutterProject: project,
      hotMode: hotMode,
    );

    DateTime? appStartedTime;
    // Sync completer so the completing agent attaching to the resident doesn't
    // need to know about analytics.
    //
    // Do not add more operations to the future.
    final appStartedTimeRecorder = Completer<void>.sync();

    TerminalHandler? handler;
    // This callback can't throw.
    unawaited(
      appStartedTimeRecorder.future.then<void>((_) {
        appStartedTime = systemClock.now();
        if (stayResident) {
          handler =
              TerminalHandler(
                  runner,
                  logger: logger,
                  terminal: terminal,
                  signals: signals,
                  processInfo: processInfo,
                  reportReady: getValue(DebuggingOptionDescriptors.reportReady),
                  pidFile: getValue(DebuggingOptionDescriptors.pidFile),
                )
                ..registerSignalHandlers()
                ..setupTerminal();
        }
      }),
    );
    try {
      final int result = await runner.run(
        appStartedCompleter: appStartedTimeRecorder,
        route: route,
      );
      handler?.stop();
      if (result != 0) {
        throwToolExit(null, exitCode: result);
      }
    } on RPCError catch (error) {
      if (error.code == RPCErrorKind.kServiceDisappeared.code ||
          error.code == RPCErrorKind.kConnectionDisposed.code ||
          error.message.contains('Service connection disposed')) {
        throwToolExit('Lost connection to device.');
      }
      rethrow;
    } finally {
      // However we exited from the runner, ensure the terminal has line mode
      // and echo mode enabled before we return the user to the shell.
      try {
        terminal.singleCharMode = false;
      } on StdinException {
        // Do nothing, if the STDIN handle is no longer available, there is nothing actionable for us to do at this point
      }
    }
    return FlutterCommandResult(
      ExitStatus.success,
      timingLabelParts: <String?>[
        if (hotMode) 'hot' else 'cold',
        getBuildMode().cliName,
        if (devices!.length == 1) (await devices![0].targetPlatform).getName() else 'multiple',
        if (devices!.length == 1 && await devices![0].isLocalEmulator) 'emulator' else null,
      ],
      endTimeOverride: appStartedTime,
    );
  }
}

/// Schema for the usage values to send for analytics reporting.
typedef AnalyticsUsageValuesRecord = ({
  String? runAndroidEmbeddingVersion,
  bool? runEnableImpeller,
  String? runIOSInterfaceType,
  bool runIsEmulator,
  bool runIsTest,
  String runModeName,
  String runProjectHostLanguage,
  bool runProjectModule,
  String runTargetName,
  String runTargetOsVersion,
  bool? runEnableHcpp,
});
