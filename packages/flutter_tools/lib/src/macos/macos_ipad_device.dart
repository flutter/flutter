// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io' as io show ProcessSignal; // flutter_ignore: dart_io_import;

import 'package:process/process.dart';

import '../application_package.dart';
import '../base/common.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/os.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/template.dart';
import '../base/utils.dart';
import '../build_info.dart';
import '../context/apple_context.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../darwin/darwin.dart';
import '../desktop_device.dart';
import '../devfs.dart';
import '../device.dart';
import '../device_vm_service_discovery_for_attach.dart';
import '../features.dart';
import '../ios/application_package.dart';
import '../ios/ios_workflow.dart';
import '../ios/mac.dart';
import '../ios/plist_parser.dart';
import '../mdns_discovery.dart';
import '../project.dart';
import '../reporting/analytics_provider.dart';

/// Dependencies required by [MacOSDesignedForIPadDevice].
abstract interface class MacOSDesignedForIPadDeviceContext
    implements
        AnalyticsProvider,
        AppleContextProvider,
        ApplicationPackageFactoryProvider,
        DesktopDeviceContext,
        FeatureFlagsProvider,
        MDnsVmServiceDiscoveryProvider,
        TemplateRendererProvider,
        // TODO(chingjun): Drop ToolContextProvider once buildXcodeProject takes a narrow context.
        ToolContextProvider {}

/// Dependencies required by [MacOSDesignedForIPadDevices].
abstract interface class MacOSDesignedForIPadDevicesContext
    implements IOSWorkflowProvider, MacOSDesignedForIPadDeviceContext, PlatformProvider {}

/// Represents an ARM macOS target that can run iPad apps.
///
/// The app is built for iOS, but runs as a process on the host.
///
/// https://developer.apple.com/documentation/apple-silicon/running-your-ios-apps-on-macos
class MacOSDesignedForIPadDevice extends DesktopDevice<MacOSDesignedForIPadDeviceContext> {
  MacOSDesignedForIPadDevice({required super.context})
    : super('mac-designed-for-ipad', platformType: PlatformType.ios, ephemeral: false);

  /// The `xcodebuild` run destination that Xcode shows as "My Mac (Designed for iPad)".
  static const _xcodeDestination = 'platform=macOS,arch=arm64,variant=Designed for iPad';

  /// How often to check whether the launched app is running.
  static const _launchPollInterval = Duration(milliseconds: 100);

  /// The Launch Services error when an app with the same bundle identifier is running.
  static const _alreadyRunningError = '-10670';

  /// How long to keep reading the log after the app exits.
  static const _logGracePeriod = Duration(milliseconds: 250);

  @override
  String get name => 'Mac Designed for iPad';

  @override
  Future<TargetPlatform> get targetPlatform async => TargetPlatform.ios;

  // "Designed for iPad" apps are only supported on Apple Silicon Macs.
  @override
  Future<CpuArch> get cpuArch async => CpuArch.arm64;

  @override
  Future<bool> isSupported() async => context.os.hostPlatform == HostPlatform.darwin_arm64;

  @override
  bool get supportsFlavors => true;

  @override
  bool isSupportedForProject(FlutterProject flutterProject) {
    return flutterProject.ios.existsSync() && context.os.hostPlatform == HostPlatform.darwin_arm64;
  }

  @override
  String? executablePathForDevice(ApplicationPackage package, BuildInfo buildInfo) => null;

  @override
  VMServiceDiscoveryForAttach getVMServiceDiscoveryForAttach({
    String? appId,
    String? fuchsiaModule,
    int? filterDevicePort,
    int? expectedHostPort,
    required bool ipv6,
    required Logger logger,
  }) {
    final mdnsVMServiceDiscoveryForAttach = MdnsVMServiceDiscoveryForAttach(
      device: this,
      mdnsVmServiceDiscovery: context.mdnsVmServiceDiscovery,
      appId: appId,
      deviceVmservicePort: filterDevicePort,
      hostVmservicePort: expectedHostPort,
      // Do not throw on error since DelegateVMServiceDiscoveryForAttach falls
      // back to log-based protocol discovery.
      throwOnError: false,
      useDeviceIPAsHost: false,
      usesIpv6: ipv6,
    );

    return DelegateVMServiceDiscoveryForAttach(<VMServiceDiscoveryForAttach>[
      mdnsVMServiceDiscoveryForAttach,
      super.getVMServiceDiscoveryForAttach(
        appId: appId,
        fuchsiaModule: fuchsiaModule,
        filterDevicePort: filterDevicePort,
        expectedHostPort: expectedHostPort,
        ipv6: ipv6,
        logger: logger,
      ),
    ]);
  }

  /// The processes that must not outlive the launched app or the tool.
  final _helperProcesses = <Process>{};

  void _stopHelperProcesses([Set<Process>? processes]) {
    for (final process in Set<Process>.of(processes ?? _helperProcesses)) {
      process.kill();
      _helperProcesses.remove(process);
    }
  }

  var _registeredShutdownHook = false;

  @override
  Future<void> dispose() async {
    await super.dispose();
    // The app is still running if the tool detached from it.
    _stopHelperProcesses();
  }

  @override
  DevFSWriter? createDevFSWriter(ApplicationPackage? app, String? userIdentifier) {
    // iOS apps are sandboxed, so other processes cannot write to their containers. Returning null
    // uses the VM service HTTP DevFS writer, so the app writes into its own container.
    return null;
  }

  @override
  Future<void> buildForDevice({
    String? mainPath,
    required BuildInfo buildInfo,
    bool usingCISystem = false,
  }) async {
    final ToolContext toolContext = context.toolContext;
    final AppleContext appleContext = context.appleContext;
    final ApplicationPackage? package = await context.applicationPackageFactory.getPackageForDevice(
      this,
      buildInfo: buildInfo,
    );
    if (package is! BuildableIOSApp) {
      throwToolExit('Could not find an iOS app to build for $name.');
    }
    final XcodeBuildResult result = await buildXcodeProject(
      analytics: context.analytics,
      app: package,
      buildInfo: buildInfo,
      cocoaPods: appleContext.cocoaPods,
      featureFlags: context.featureFlags,
      plistParser: appleContext.plistParser,
      templateRenderer: context.templateRenderer,
      toolContext: toolContext,
      xcode: appleContext.xcode,
      xcodeProjectInterpreter: appleContext.xcodeProjectInterpreter,
      targetOverride: mainPath,
      activeArch: await cpuArch,
      destination: _xcodeDestination,
    );
    if (!result.success) {
      await diagnoseXcodeBuildFailure(
        result,
        analytics: context.analytics,
        fileSystem: context.fs,
        logger: context.logger,
        platform: FlutterDarwinPlatform.ios,
        processUtils: toolContext.processUtils,
        project: package.project.parent,
        xcode: appleContext.xcode,
        device: this,
      );
      throwToolExit('Could not build the application for $name.');
    }
  }

  @override
  Future<Process?> launchApp(
    covariant IOSApp package, {
    required DebuggingOptions debuggingOptions,
    required Map<String, Object?> platformArgs,
    String? route,
  }) async {
    final MacOSDesignedForIPadDeviceContext(
      :FileSystem fs,
      :Logger logger,
      :ProcessManager processManager,
    ) = context;
    final PlistParser plistParser = context.appleContext.plistParser;

    final Directory bundle = fs.directory(package.deviceBundlePath);
    final String infoPlist = bundle.childFile('Info.plist').path;
    final String? bundleId = plistParser.getValueFromFile<String>(
      infoPlist,
      PlistParser.kCFBundleIdentifierKey,
    );
    final String? executable = plistParser.getValueFromFile<String>(
      infoPlist,
      PlistParser.kCFBundleExecutableKey,
    );
    if (bundleId == null || executable == null) {
      logger.printError('Could not find a valid iOS app at ${bundle.path}.');
      return null;
    }

    // For example "Runner.app/Runner".
    final executablePath = '${bundle.basename}/$executable';

    // macOS only allows a single instance of an iOS app.
    if (await _findProcessId(executablePath, bundleId) case final int processId) {
      logger.printError(
        '$bundleId is already running on this Mac (process $processId). Quit it and try again.',
      );
      return null;
    }

    final Directory wrapper = await _wrapBundle(bundle);

    if (!_registeredShutdownHook) {
      _registeredShutdownHook = true;
      context.toolContext.shutdownHooks.addShutdownHook(_stopHelperProcesses);
    }
    Process? launched;
    try {
      launched = await _openAndWaitForProcess(
        wrapper,
        bundleId: bundleId,
        executablePath: executablePath,
        isDebug: debuggingOptions.buildInfo.isDebug,
        launchArguments: debuggingOptions.getIOSLaunchArguments(
          // Like the simulator, the app runs on the host: there is no port forwarding, and
          // arguments are not parsed by a shell.
          EnvironmentType.simulator,
          route,
          platformArgs,
        ),
      );
      return launched;
    } finally {
      if (launched == null) {
        _stopHelperProcesses();
      }
    }
  }

  Future<Process?> _openAndWaitForProcess(
    Directory wrapper, {
    required String bundleId,
    required String executablePath,
    required bool isDebug,
    required List<String> launchArguments,
  }) async {
    final MacOSDesignedForIPadDeviceContext(:Logger logger, :ProcessManager processManager) =
        context;

    // Start listening before launching the app, otherwise the Dart VM service URL can be missed.
    final _UnifiedLog? log = await _startLog(executablePath);
    if (log == null) {
      return null;
    }

    // JIT is only permitted once a debugger has attached to the process.
    _LaunchDebugger? debugger;
    if (isDebug) {
      debugger = await _startDebugger(context.fs.path.basename(executablePath));
      if (debugger == null) {
        return null;
      }
    }

    // iOS apps are killed by macOS unless they are launched through Launch Services.
    final Process open = await processManager.start(<String>[
      'open',
      '--new',
      '--wait-apps',
      wrapper.path,
      '--args',
      ...launchArguments,
    ]);
    // Another launch may have started by the time that this app has exited.
    final launchHelpers = Set<Process>.of(_helperProcesses);
    var exited = false;
    final Future<int> exitCode = open.exitCode.then((int exitCode) async {
      exited = true;
      // Allow the last messages of the app to arrive, such as the reason for a crash.
      await Future<void>.delayed(_logGracePeriod);
      _stopHelperProcesses(launchHelpers);
      return exitCode;
    });
    final Future<String> openErrors = utf8.decodeStream(open.stderr);

    int? processId;
    while (processId == null && !exited) {
      processId = await _findProcessId(executablePath, bundleId);
      if (processId == null) {
        await Future.any(<Future<void>>[open.exitCode, Future<void>.delayed(_launchPollInterval)]);
      }
    }
    if (processId == null) {
      final String errors = await openErrors;
      logger.printError('Could not launch ${wrapper.path}. $errors');
      if (errors.contains(_alreadyRunningError)) {
        logger.printError(
          'Another app with the bundle identifier $bundleId is running, such as the macOS version '
          'of this app. Quit it and try again.',
        );
      }
      return null;
    }

    if (debugger != null) {
      // Debuggers attach by name, so another app that launched at the same time could be attached
      // to instead. This app then exits on its own, because it is not allowed to JIT.
      await Future.any(<Future<void>>[debugger.done, open.exitCode]);
      if (!debugger.output.toString().contains('Process $processId stopped')) {
        logger.printError('Could not attach a debugger to $bundleId:\n${debugger.output}');
        processManager.killPid(processId);
        return null;
      }
    }
    return _DesignedForIPadProcess(
      open: open,
      processManager: processManager,
      exitCode: exitCode,
      pid: processId,
      stdout: log.messages(processId),
    );
  }

  /// Copies the iOS app [bundle] into the wrapper that macOS requires to launch it.
  ///
  /// This is the same layout that Xcode creates:
  ///
  ///     Runner.app
  ///     ├── WrappedBundle -> Wrapper/Runner.app
  ///     └── Wrapper
  ///         └── Runner.app
  Future<Directory> _wrapBundle(Directory bundle) async {
    final ToolContext toolContext = context.toolContext;
    final FileSystem fs = context.fs;
    final Directory wrapper = fs
        .directory(getIosBuildDirectory(config: toolContext.config, fileSystem: fs))
        .childDirectory(id)
        .childDirectory(bundle.basename)
        .absolute;
    // macOS prevents other processes from modifying an app that has been launched, so the wrapper
    // from a previous run cannot be updated in place.
    ErrorHandlingFileSystem.deleteIfExists(wrapper, recursive: true);
    final Directory contents = wrapper.childDirectory('Wrapper')..createSync(recursive: true);
    await toolContext.processUtils.run(<String>[
      'rsync',
      '-8', // Avoid mangling filenames with encodings that do not match the current locale.
      '-a',
      bundle.path,
      contents.path,
    ], throwOnError: true);
    wrapper.childLink('WrappedBundle').createSync(fs.path.join('Wrapper', bundle.basename));
    return wrapper;
  }

  /// Returns the process id of the running iOS app with [bundleId], if any.
  ///
  /// The macOS app of a Flutter project usually has the same bundle identifier as the iOS app, so
  /// apps are matched on the path of an executable inside of a wrapper.
  Future<int?> _findProcessId(String executablePath, String bundleId) async {
    final MacOSDesignedForIPadDeviceContext(:FileSystem fs, :AppleContext appleContext) = context;
    final RunResult result = await context.toolContext.processUtils.run(<String>[
      'ps',
      '-axwwo',
      'pid=,comm=',
    ]);
    final processPattern = RegExp(
      r'^\s*(\d+)\s+(/.*/Wrapper/' + RegExp.escape(executablePath) + r')$',
      multiLine: true,
    );
    // macOS runs a relocated copy of the wrapper, so its path is not known in advance.
    for (final Match match in processPattern.allMatches(result.stdout)) {
      final String infoPlist = fs.path.join(fs.path.dirname(match.group(2)!), 'Info.plist');
      final String? runningBundleId = appleContext.plistParser.getValueFromFile<String>(
        infoPlist,
        PlistParser.kCFBundleIdentifierKey,
      );
      if (runningBundleId == bundleId) {
        return int.parse(match.group(1)!);
      }
    }
    return null;
  }

  /// Starts listening to the messages that the app at [executablePath] and the Flutter engine
  /// write to the macOS unified log.
  ///
  /// Completes when messages of newly launched processes will be received, or with null if the log
  /// is not available.
  Future<_UnifiedLog?> _startLog(String executablePath) async {
    final MacOSDesignedForIPadDeviceContext(:Logger logger, :ProcessManager processManager) =
        context;
    final String escapedPath = _escapeQuoted(executablePath);
    final predicate =
        'processImagePath ENDSWITH "/$escapedPath" AND '
        // Either from Flutter or Swift (maybe assertion or fatal error) or from the app itself.
        '(senderImagePath ENDSWITH "/Flutter" OR '
        'senderImagePath ENDSWITH "/libswiftCore.dylib" OR '
        'processImageUUID == senderImageUUID)';
    final Process process = await processManager.start(<String>[
      '/usr/bin/log',
      'stream',
      '--style',
      'ndjson',
      '--predicate',
      predicate,
    ]);
    _helperProcesses.add(process);
    final log = _UnifiedLog(process, logger);
    final Future<String> errors = utf8.decodeStream(process.stderr);
    if (!await log.ready) {
      logger.printError('Could not read the macOS unified log. ${await errors}');
      return null;
    }
    return log;
  }

  /// Starts LLDB, which attaches to the next process named [executable] and then detaches.
  ///
  /// A process that has been debugged is allowed to JIT, even after the debugger has detached.
  ///
  /// Completes when LLDB is ready for the app to be launched, or with null if it failed to start.
  Future<_LaunchDebugger?> _startDebugger(String executable) async {
    final MacOSDesignedForIPadDeviceContext(:Logger logger, :ProcessManager processManager) =
        context;
    final String escapedName = _escapeQuoted(executable);
    final attachCommand = 'process attach --name "$escapedName" --waitfor';
    final Process process = await processManager.start(<String>[
      ...context.appleContext.xcode.xcrunCommand(),
      'lldb',
      '--no-lldbinit',
      '--batch',
      '--one-line',
      attachCommand,
      '--one-line',
      'detach',
    ]);
    _helperProcesses.add(process);
    final debugger = _LaunchDebugger(process, attachCommand, logger);
    if (!await debugger.ready) {
      logger.printError('Could not start LLDB, which debug mode requires:\n${debugger.output}');
      return null;
    }
    return debugger;
  }
}

/// Escapes [value] for use inside of double quotes.
String _escapeQuoted(String value) =>
    value.replaceAllMapped(RegExp(r'["\\]'), (Match match) => '\\${match[0]}');

/// An LLDB process that waits for an app to launch.
class _LaunchDebugger {
  _LaunchDebugger(this.process, String attachCommand, Logger logger) {
    void onLine(String line) {
      logger.printTrace('[lldb] $line');
      output.writeln(line);
      // LLDB echoes each command as it is run.
      if (line.contains(attachCommand) && !_ready.isCompleted) {
        _ready.complete(true);
      }
    }

    final Future<void> stdoutDone = process.stdout.transform(utf8LineDecoder).forEach(onLine);
    final Future<void> stderrDone = process.stderr.transform(utf8LineDecoder).forEach(onLine);
    done = Future.wait(<Future<void>>[stdoutDone, stderrDone]).then((_) {
      if (!_ready.isCompleted) {
        _ready.complete(false);
      }
    });
  }

  final Process process;
  final output = StringBuffer();
  final _ready = Completer<bool>();

  /// Whether LLDB started waiting for the app.
  Future<bool> get ready => _ready.future;

  /// Completes when all [output] has been received.
  late final Future<void> done;
}

/// The events of a `log stream` process.
class _UnifiedLog {
  _UnifiedLog(Process process, Logger logger) {
    process.stdout
        .transform(utf8LineDecoder)
        .listen(
          (String line) {
            // The first line is a "Filtering the log data using ..." header.
            if (!_ready.isCompleted) {
              _ready.complete(true);
            }
            if (!line.startsWith('{')) {
              return;
            }
            try {
              if (json.decode(line) case final Map<String, Object?> event) {
                _events.add(event);
              }
            } on FormatException {
              logger.printTrace('Unexpected output from log stream: $line');
            }
          },
          onDone: () {
            if (!_ready.isCompleted) {
              _ready.complete(false);
            }
            _events.close();
          },
        );
  }

  final _ready = Completer<bool>();

  // Not a broadcast stream, so events are buffered until the process id of the app is known.
  final _events = StreamController<Map<String, Object?>>();

  /// Whether messages of newly launched processes will be received.
  Future<bool> get ready => _ready.future;

  /// The messages logged by the process with [processId], as UTF-8 encoded lines.
  Stream<List<int>> messages(int processId) => _events.stream
      .where((Map<String, Object?> event) => event['processID'] == processId)
      .map((Map<String, Object?> event) => utf8.encode('${event['eventMessage']}\n'));
}

/// An iOS app that was launched by the `open` command.
class _DesignedForIPadProcess implements Process {
  _DesignedForIPadProcess({
    required this._open,
    required this._processManager,
    required this.exitCode,
    required this.pid,
    required this.stdout,
  });

  final Process _open;
  final ProcessManager _processManager;

  /// Completes when the app exits. The exit code of the app itself is not available.
  @override
  final Future<int> exitCode;

  @override
  final int pid;

  @override
  final Stream<List<int>> stdout;

  @override
  Stream<List<int>> get stderr => const Stream<List<int>>.empty();

  @override
  IOSink get stdin => _open.stdin;

  @override
  bool kill([io.ProcessSignal signal = io.ProcessSignal.sigterm]) =>
      _processManager.killPid(pid, signal);
}

class MacOSDesignedForIPadDevices extends PollingDeviceDiscovery {
  MacOSDesignedForIPadDevices({required this._context}) : super('Mac designed for iPad devices');

  final MacOSDesignedForIPadDevicesContext _context;

  @override
  bool get supportsPlatform => _context.platform.isMacOS;

  /// iOS (not desktop macOS) development is enabled, and the host is an ARM Mac.
  @override
  bool get canListAnything =>
      _context.os.hostPlatform == HostPlatform.darwin_arm64 &&
      // This does not check canListDevices because simctl is not needed to run on the host.
      _context.iosWorkflow.canLaunchDevices;

  @override
  Future<List<Device>> pollingGetDevices({
    Duration? timeout,
    bool forWirelessDiscovery = false,
  }) async {
    if (!canListAnything) {
      return const <Device>[];
    }
    return <Device>[MacOSDesignedForIPadDevice(context: _context)];
  }

  @override
  Future<List<String>> getDiagnostics() async => const <String>[];

  @override
  List<String> get wellKnownIds => const <String>['mac-designed-for-ipad'];
}
