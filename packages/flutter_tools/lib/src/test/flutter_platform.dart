// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:package_config/package_config.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:test_core/src/platform.dart'; // ignore: implementation_imports
import 'package:vm_service/vm_service.dart';

import '../application_package.dart';
import '../base/async_guard.dart';
import '../base/common.dart';
import '../base/file_system.dart';
import '../base/io.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/template.dart';
import '../build_info.dart';
import '../compile.dart';
import '../context/tool_context.dart';
import '../convert.dart';
import '../dart/language_version.dart';
import '../device.dart';
import '../native_assets.dart';
import '../project.dart';
import '../version.dart';
import '../vmservice.dart';
import 'flutter_tester_device.dart';
import 'font_config_manager.dart';
import 'integration_test_device.dart';
import 'test_compiler.dart';
import 'test_config.dart';
import 'test_device.dart';
import 'test_golden_comparator.dart';
import 'test_time_recorder.dart';
import 'test_wrapper.dart';
import 'watcher.dart';

/// The build subdirectory holding compiled assets for `flutter test`.
const kUnitTestAssetsDirectory = 'unit_test_assets';

/// Returns the most specific workspace project in [project] (including
/// [project] itself and nested workspace members) whose directory contains
/// [testPath], or [project] if no workspace member matches.
FlutterProject resolveTestProject(FlutterProject project, String testPath) {
  final FileSystem fs = project.directory.fileSystem;
  final String target = fs.path.canonicalize(testPath);
  FlutterProject? best;
  String? bestDir;
  for (final FlutterProject member in project.workspaceProjects) {
    final String dir = fs.path.canonicalize(member.directory.path);
    // Prefer the deeper nested member when workspace entries overlap
    // (for example, `child` and `child/example`).
    if (fs.path.isWithin(dir, target) && (bestDir == null || fs.path.isWithin(bestDir, dir))) {
      best = member;
      bestDir = dir;
    }
  }
  return best == null ? project : resolveTestProject(best, testPath);
}

/// The address at which our WebSocket server resides and at which the sky_shell
/// processes will host the VmService server.
final _kHosts = <InternetAddressType, InternetAddress>{
  InternetAddressType.IPv4: InternetAddress.loopbackIPv4,
  InternetAddressType.IPv6: InternetAddress.loopbackIPv6,
};

typedef PlatformPluginRegistration = void Function(FlutterPlatform platform);

/// Configure the `test` package to work with Flutter.
///
/// On systems where each [FlutterPlatform] is only used to run one test suite
/// (that is, one Dart file with a `*_test.dart` file name and a single `void
/// main()`), you can set a VM Service port explicitly.
FlutterPlatform installHook({
  required BuildInfo buildInfo,
  required DebuggingOptions debuggingOptions,
  required String flutterTesterBinPath,
  required TemplateRenderer templateRenderer,
  required ToolContext toolContext,
  ApplicationPackageFactory? applicationPackageFactory,
  bool enableVmService = false,
  FlutterProject? flutterProject,
  String? icudtlPath,
  Device? integrationTestDevice,
  String? integrationTestUserIdentifier,
  bool machine = false,
  TestCompilerNativeAssetsBuilder? nativeAssetsBuilder,
  PlatformPluginRegistration? platformPluginRegistration,
  Map<String, String>? precompiledDillFiles,
  String? precompiledDillPath,
  Uri? projectRootDirectory,
  InternetAddressType serverType = .IPv4,
  String? testAssetDirectory,
  TestTimeRecorder? testTimeRecorder,
  TestWrapper testWrapper = const TestWrapper(),
  bool updateGoldens = false,
  TestWatcher? watcher,
}) {
  assert(
    enableVmService ||
        (!debuggingOptions.startPaused && debuggingOptions.hostVmServicePort == null),
  );

  // registerPlatformPlugin can be injected for testing since it's not very mock-friendly.
  platformPluginRegistration ??= (FlutterPlatform platform) {
    testWrapper.registerPlatformPlugin(<Runtime>[Runtime.vm], () {
      return platform;
    });
  };
  final platformInstance = FlutterPlatform(
    buildInfo: buildInfo,
    debuggingOptions: debuggingOptions,
    flutterTesterBinPath: flutterTesterBinPath,
    templateRenderer: templateRenderer,
    toolContext: toolContext,
    applicationPackageFactory: applicationPackageFactory,
    enableVmService: enableVmService,
    flutterProject: flutterProject,
    host: _kHosts[serverType],
    icudtlPath: icudtlPath,
    integrationTestDevice: integrationTestDevice,
    integrationTestUserIdentifier: integrationTestUserIdentifier,
    machine: machine,
    nativeAssetsBuilder: nativeAssetsBuilder,
    precompiledDillFiles: precompiledDillFiles,
    precompiledDillPath: precompiledDillPath,
    projectRootDirectory: projectRootDirectory,
    testAssetDirectory: testAssetDirectory,
    testTimeRecorder: testTimeRecorder,
    updateGoldens: updateGoldens,
    watcher: watcher,
  );
  platformPluginRegistration(platformInstance);
  return platformInstance;
}

/// Generates the bootstrap entry point script that will be used to launch an
/// individual test file.
///
/// The [testUrl] argument specifies the path to the test file that is being
/// launched.
///
/// The [host] argument specifies the address at which the test harness is
/// running.
///
/// If [testConfigFile] is specified, it must follow the conventions of test
/// configuration files as outlined in the `flutter_test` library. By default,
/// the test file will be launched directly.
///
/// The [packageConfigUri] argument specifies the package config location for
/// the test file being launched. This is expected to be a file URI.
///
/// The [updateGoldens] argument will set the `autoUpdateGoldens` global
/// variable in the `flutter_test` package before invoking the test.
///
/// The [integrationTest] argument can be specified to generate the bootstrap
/// for integration tests.
///
// This API is used by the Fuchsia source tree, do not add new
// required or position parameters.
String generateTestBootstrap({
  required Uri testUrl,
  required InternetAddress host,
  File? testConfigFile,
  Uri? packageConfigUri,
  bool updateGoldens = false,
  String languageVersionHeader = '',
  bool flutterTestDep = true,
  bool integrationTest = false,
}) {
  final websocketUrl = host.type == InternetAddressType.IPv4
      ? 'ws://${host.address}'
      : 'ws://[${host.address}]';

  final buffer = StringBuffer();
  buffer.write('''
$languageVersionHeader
import 'dart:async';
import 'dart:convert';  // flutter_ignore: dart_convert_import
import 'dart:io';  // flutter_ignore: dart_io_import
import 'dart:isolate';
''');
  if (flutterTestDep) {
    buffer.write('''
import 'package:flutter_test/flutter_test.dart';
''');
  }
  if (integrationTest) {
    buffer.write('''
import 'package:integration_test/integration_test.dart';
import 'dart:developer' as developer;
''');
  }
  buffer.write('''
import 'package:test_api/backend.dart';
import 'package:stream_channel/stream_channel.dart';
import 'package:stack_trace/stack_trace.dart';

import '$testUrl' as test;
''');
  if (testConfigFile != null) {
    buffer.write('''
import '${Uri.file(testConfigFile.path)}' as test_config;
''');
  }

  // IMPORTANT: DO NOT RENAME, REMOVE, OR MODIFY THE
  // 'const packageConfigLocation' VARIABLE.
  // Dash tooling like Dart DevTools performs an evaluation on this variable at
  // runtime to get the package config location for Flutter test targets.
  buffer.write('''

const packageConfigLocation = '$packageConfigUri';
''');
  buffer.write('''

/// Returns a serialized test suite.
StreamChannel<dynamic> serializeSuite(Function getMain()) {
  return RemoteListener.start(getMain);
}

Future<void> _testMain() async {
''');
  if (integrationTest) {
    buffer.write('''
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
''');
  }
  // Don't propagate the return value of `test.main` here. If the `main`
  // function on users` test is annotated with `@doNotStore`, it will cause an
  // analyzer error otherwise.
  buffer.write('''
  await Future(test.main);
}

/// Capture any top-level errors (mostly lazy syntax errors, since other are
/// caught below) and report them to the parent isolate.
void catchIsolateErrors() {
  final ReceivePort errorPort = ReceivePort();
  // Treat errors non-fatal because otherwise they'll be double-printed.
  Isolate.current.setErrorsFatal(false);
  Isolate.current.addErrorListener(errorPort.sendPort);
  errorPort.listen((dynamic message) {
    // Masquerade as an IsolateSpawnException because that's what this would
    // be if the error had been detected statically.
    final IsolateSpawnException error = IsolateSpawnException(
        message[0] as String);
    final Trace stackTrace = message[1] == null ?
        Trace(const <Frame>[]) : Trace.parse(message[1] as String);
    Zone.current.handleUncaughtError(error, stackTrace);
  });
}

void main() {
  final String serverPort = Platform.environment['SERVER_PORT'] ?? '';
  final String server = '$websocketUrl:\$serverPort';
  StreamChannel<dynamic> testChannel = serializeSuite(() {
    catchIsolateErrors();
''');
  if (flutterTestDep) {
    buffer.write('''
    goldenFileComparator = LocalFileComparator(Uri.parse('$testUrl'));
    autoUpdateGoldenFiles = $updateGoldens;
''');
  }
  if (integrationTest) {
    buffer.write('''
    VmServiceProxyGoldenFileComparator.useIfRunningOnDevice();
''');
  }
  if (testConfigFile != null) {
    buffer.write('''
    return () => test_config.testExecutable(_testMain);
''');
  } else {
    buffer.write('''
    return _testMain;
''');
  }
  buffer.write('''
  });
''');
  if (integrationTest) {
    buffer.write('''
  final callback = (method, params) async {
    testChannel.sink.add(json.decode(params['$kIntegrationTestData'] as String));

    // Result is ignored but null is not accepted here.
    return developer.ServiceExtensionResponse.result('{}');
  };

  developer.registerExtension('$kIntegrationTestMethod', callback);

  testChannel.stream.listen((x) {
    developer.postEvent(
      '$kIntegrationTestExtension',
      {'$kIntegrationTestData': json.encode(x)},
    );
  });
  ''');
  } else {
    buffer.write('''
  WebSocket.connect(server).then((WebSocket socket) {
    socket.map((dynamic message) {
      // We're only communicating with string encoded JSON.
      return json.decode(message as String);
    }).pipe(testChannel.sink);
    socket.addStream(testChannel.stream.map(json.encode));
  });
''');
  }
  buffer.write('''
}
  ''');
  return buffer.toString();
}

typedef Finalizer = Future<void> Function();

/// The flutter test platform used to integrate with package:test.
class FlutterPlatform extends PlatformPlugin {
  FlutterPlatform({
    required this.buildInfo,
    required this.debuggingOptions,
    required this.flutterTesterBinPath,
    required this._templateRenderer,
    required this._toolContext,
    this._applicationPackageFactory,
    this.enableVmService,
    this.flutterProject,
    this.host,
    this.icudtlPath,
    this.integrationTestDevice,
    this.integrationTestUserIdentifier,
    this.machine,
    this.nativeAssetsBuilder,
    this.precompiledDillFiles,
    this.precompiledDillPath,
    this.projectRootDirectory,
    this.testAssetDirectory,
    this.testTimeRecorder,
    this.updateGoldens,
    @visibleForTesting this._vmServiceConnector = connectToVmService,
    this.watcher,
  }) {
    _testGoldenComparator = TestGoldenComparator(
      compilerFactory: () =>
          compiler ??
          TestCompiler(
            buildInfo,
            flutterProject,
            templateRenderer: _templateRenderer,
            toolContext: _toolContext,
            testTimeRecorder: testTimeRecorder,
          ),
      flutterTesterBinPath: flutterTesterBinPath,
      toolContext: _toolContext,
    );
  }

  final ApplicationPackageFactory? _applicationPackageFactory;
  final TemplateRenderer _templateRenderer;
  final ToolContext _toolContext;
  final VMServiceConnector _vmServiceConnector;

  final String flutterTesterBinPath;
  final DebuggingOptions debuggingOptions;
  final TestWatcher? watcher;
  final bool? enableVmService;
  final bool? machine;
  final InternetAddress? host;
  final String? precompiledDillPath;
  final Map<String, String>? precompiledDillFiles;
  final bool? updateGoldens;
  final String? testAssetDirectory;
  final Uri? projectRootDirectory;
  final FlutterProject? flutterProject;
  final String? icudtlPath;
  final TestTimeRecorder? testTimeRecorder;
  final TestCompilerNativeAssetsBuilder? nativeAssetsBuilder;
  final BuildInfo buildInfo;

  /// The device to run the test on for Integration Tests.
  ///
  /// If this is null, the test will run as a regular test with the Flutter
  /// Tester; otherwise it will run as a Integration Test on this device.
  final Device? integrationTestDevice;
  bool get _isIntegrationTest => integrationTestDevice != null;
  late final TestGoldenComparator _testGoldenComparator;

  final String? integrationTestUserIdentifier;

  late final _fontConfigManager = FontConfigManager(toolContext: _toolContext);

  /// The test compiler produces dill files for each test main.
  ///
  /// To speed up compilation, each compile is initialized from an existing
  /// dill file from previous runs, if possible.
  TestCompiler? compiler;

  // Each time loadChannel() is called, we spin up a local WebSocket server,
  // then spin up the engine in a subprocess. We pass the engine a Dart file
  // that connects to our WebSocket server, then we proxy JSON messages from
  // the test harness to the engine and back again. If at any time the engine
  // crashes, we inject an error into that stream. When the process closes,
  // we clean everything up.

  var _testCount = 0;

  @override
  Future<RunnerSuite> load(
    String path,
    SuitePlatform platform,
    SuiteConfiguration suiteConfig,
    Object message,
  ) async {
    // loadChannel may throw an exception. That's fine; it will cause the
    // LoadSuite to emit an error, which will be presented to the user.
    // Except for the Declarer error, which is a specific test incompatibility
    // error we need to catch.
    final StreamChannel<dynamic> channel = loadChannel(path, platform);
    final RunnerSuiteController controller = deserializeSuite(
      path,
      platform,
      suiteConfig,
      const PluginEnvironment(),
      channel,
      message,
    );
    return controller.suite;
  }

  /// Used as an implementation detail for [load]ing a test suite.
  @visibleForTesting
  StreamChannel<Object?> loadChannel(String path, SuitePlatform platform) {
    if (_testCount > 0) {
      // Fail if there will be a port conflict.
      if (debuggingOptions.hostVmServicePort != null) {
        throwToolExit(
          'installHook() was called with a VM Service port or debugger mode enabled, but then more than one test suite was run.',
        );
      }
      // Fail if we're passing in a precompiled entry-point.
      if (precompiledDillPath != null) {
        throwToolExit(
          'installHook() was called with a precompiled test entry-point, but then more than one test suite was run.',
        );
      }
    }

    final int ourTestCount = _testCount;
    _testCount += 1;
    final localController = StreamController<dynamic>();
    final remoteController = StreamController<dynamic>();
    final testCompleteCompleter = Completer<_AsyncError?>();
    final remoteSink = _FlutterPlatformStreamSinkWrapper<dynamic>(
      remoteController.sink,
      testCompleteCompleter.future,
    );
    final localChannel = StreamChannel<dynamic>.withGuarantees(
      remoteController.stream,
      localController.sink,
    );
    final remoteChannel = StreamChannel<dynamic>.withGuarantees(localController.stream, remoteSink);
    testCompleteCompleter.complete(_startTest(path, localChannel, ourTestCount));
    return remoteChannel;
  }

  Future<String> _compileExpressionService(
    String isolateId,
    String expression,
    List<String> definitions,
    List<String> definitionTypes,
    List<String> typeDefinitions,
    List<String> typeBounds,
    List<String> typeDefaults,
    String libraryUri,
    String? klass,
    String? method,
    bool isStatic,
  ) async {
    if (compiler == null || compiler!.compiler == null) {
      throw Exception('Compiler is not set up properly to compile $expression');
    }
    final CompilerOutput? compilerOutput = await compiler!.compiler!.compileExpression(
      expression,
      definitions,
      definitionTypes,
      typeDefinitions,
      typeBounds,
      typeDefaults,
      libraryUri,
      klass,
      method,
      isStatic,
    );
    if (compilerOutput != null) {
      if (compilerOutput.errorCount == 0 && compilerOutput.expressionData != null) {
        return base64.encode(compilerOutput.expressionData!);
      } else if (compilerOutput.errorCount > 0 && compilerOutput.errorMessage != null) {
        throw VmServiceExpressionCompilationException(compilerOutput.errorMessage!);
      }
    }
    throw Exception('Failed to compile $expression');
  }

  TestDevice _createTestDevice(int ourTestCount, String testPath) {
    if (_isIntegrationTest) {
      return IntegrationTestTestDevice(
        applicationPackageFactory: _applicationPackageFactory!,
        id: ourTestCount,
        device: integrationTestDevice!,
        debuggingOptions: debuggingOptions,
        userIdentifier: integrationTestUserIdentifier,
        compileExpression: _compileExpressionService,
        toolContext: _toolContext,
        vmServiceConnector: _vmServiceConnector,
      );
    }
    // Resolve the test's enclosing workspace member once so each test gets
    // its own member asset bundle (when assets are enabled) and its own
    // `APP_NAME` (used by `package:flutter_test` to strip `packages/<name>/`
    // when a package loads its own assets).
    final FlutterProject? testProject = flutterProject == null
        ? null
        : resolveTestProject(flutterProject!, testPath);
    final String? resolvedTestAssetDirectory =
        testAssetDirectory != null && testProject != null && testProject != flutterProject
        ? testProject.buildDirectory.childDirectory(kUnitTestAssetsDirectory).path
        : testAssetDirectory;
    return FlutterTesterTestDevice(
      id: ourTestCount,
      toolContext: _toolContext,
      flutterTesterBinPath: flutterTesterBinPath,
      enableVmService: enableVmService!,
      machine: machine,
      debuggingOptions: debuggingOptions,
      host: host,
      testAssetDirectory: resolvedTestAssetDirectory,
      flutterProject: flutterProject,
      icudtlPath: icudtlPath,
      compileExpression: _compileExpressionService,
      fontConfigManager: _fontConfigManager,
      nativeAssetsBuilder: nativeAssetsBuilder,
      appName: testProject?.manifest.appName,
    );
  }

  void _handleStartedDevice({required Uri? uri, required int testCount, required String testPath}) {
    final Logger logger = _toolContext.logger;
    if (uri != null) {
      logger.printTrace('test $testCount: VM Service uri is available at $uri');
      if (_isIntegrationTest) {
        _listenToVmServiceForGoldens(uri: uri, testPath: testPath);
      }
    } else {
      logger.printTrace('test $testCount: VM Service uri is not available');
    }
    watcher?.handleStartedDevice(uri);
  }

  static const _kEventName = 'integration_test.VmServiceProxyGoldenFileComparator';
  static const _kExtension = 'ext.$_kEventName';

  Future<void> _listenToVmServiceForGoldens({required Uri uri, required String testPath}) async {
    final ToolContext(:FlutterVersion flutterVersion, :Logger logger, :Platform platform) =
        _toolContext;
    final goldensBaseUri = Uri.file(testPath, windows: platform.isWindows);
    final FlutterVmService vmService = await _vmServiceConnector(
      uri,
      flutterVersion: flutterVersion,
      logger: logger,
    );
    final IsolateRef testAppIsolate = await vmService.findExtensionIsolate(_kExtension);
    await vmService.service.streamListen(_kEventName);
    vmService.service.onEvent(_kEventName).listen((Event e) async {
      if (!const <String>['compare', 'update'].contains(e.extensionKind)) {
        throw StateError('Unexpected command: "${e.extensionKind}".');
      }

      final Map<String, Object?>? data = e.extensionData?.data;
      if (data == null) {
        throw StateError('Expected VM service data, but got null.');
      }
      final id = data['id']! as int;
      final Uri relativePath = Uri.parse(data['path']! as String);
      final Uint8List bytes = base64.decode(data['bytes']! as String);

      final Map<String, Object?> args;
      if (e.extensionKind == 'update') {
        switch (await _testGoldenComparator.update(goldensBaseUri, bytes, relativePath)) {
          case TestGoldenUpdateDone():
            args = <String, Object?>{'result': true};
          case TestGoldenUpdateError(error: final String error):
            args = <String, Object?>{'error': error};
        }
      } else {
        switch (await _testGoldenComparator.compare(goldensBaseUri, bytes, relativePath)) {
          case TestGoldenComparisonDone(matched: final bool matched):
            args = <String, Object?>{'result': matched};
          case TestGoldenComparisonError(error: final String error):
            args = <String, Object?>{'error': error};
        }
      }

      await vmService.callMethodWrapper(
        _kExtension,
        isolateId: testAppIsolate.id,
        args: <String, Object?>{'id': id, ...args},
      );
    });
  }

  Future<_AsyncError?> _startTest(
    String testPath,
    StreamChannel<dynamic> testHarnessChannel,
    int ourTestCount,
  ) async {
    final ToolContext(:FileSystem fs, :Logger logger, :ShutdownHooks shutdownHooks) = _toolContext;
    logger.printTrace('test $ourTestCount: starting test $testPath');

    _AsyncError? outOfBandError; // error that we couldn't send to the harness that we need to send via our future

    // Will be run in reverse order.
    final finalizers = <Finalizer>[];
    var ranFinalizers = false;
    var controllerSinkClosed = false;
    Future<void> finalize() async {
      if (ranFinalizers) {
        return;
      }
      ranFinalizers = true;
      logger.printTrace('test $ourTestCount: cleaning up...');
      for (final Finalizer finalizer in finalizers.reversed) {
        try {
          await finalizer();
        } on Exception catch (error, stack) {
          logger.printTrace(
            'test $ourTestCount: error while cleaning up; ${controllerSinkClosed ? "reporting to console" : "sending to test framework"}',
          );
          if (!controllerSinkClosed) {
            testHarnessChannel.sink.addError(error, stack);
          } else {
            logger.printError(
              'unhandled error during finalization of test:\n$testPath\n$error\n$stack',
            );
            outOfBandError ??= _AsyncError(error, stack);
          }
        }
      }
    }

    // If the flutter CLI is forcibly terminated, cleanup processes.
    shutdownHooks.addShutdownHook(finalize);

    try {
      // Callback can't throw since it's just setting a variable.
      unawaited(
        testHarnessChannel.sink.done.whenComplete(() {
          controllerSinkClosed = true;
        }),
      );

      void initializeExpressionCompiler(String path) {
        // When start paused is specified, it means that the user is likely
        // running this with a debugger attached. Initialize the resident
        // compiler in this case.
        if (debuggingOptions.startPaused) {
          compiler ??= TestCompiler(
            debuggingOptions.buildInfo,
            flutterProject,
            templateRenderer: _templateRenderer,
            toolContext: _toolContext,
            precompiledDillPath: precompiledDillPath,
            testTimeRecorder: testTimeRecorder,
          );
          final Uri uri = fs.file(path).uri;
          // Trigger a compilation to initialize the resident compiler.
          unawaited(compiler!.compile(uri));
        }
      }

      // If a kernel file is given, then use that to launch the test.
      // If mapping is provided, look kernel file from mapping.
      // If all fails, create a "listener" dart that invokes actual test.
      String? mainDart;
      if (precompiledDillPath != null) {
        mainDart = precompiledDillPath;
        initializeExpressionCompiler(testPath);
      } else if (precompiledDillFiles != null) {
        mainDart = precompiledDillFiles![testPath];
      } else {
        mainDart = _createListenerDart(finalizers, ourTestCount, testPath);

        // Integration test device takes care of the compilation.
        if (integrationTestDevice == null) {
          // Lazily instantiate compiler so it is built only if it is actually used.
          compiler ??= TestCompiler(
            debuggingOptions.buildInfo,
            flutterProject,
            templateRenderer: _templateRenderer,
            toolContext: _toolContext,
            testTimeRecorder: testTimeRecorder,
          );
          switch (await compiler!.compile(fs.file(mainDart).uri)) {
            case TestCompilerComplete(:final String outputPath):
              mainDart = outputPath;
            case TestCompilerFailure(:final String? error):
              testHarnessChannel.sink.addError(
                'Compilation failed for testPath=$testPath: $error.',
              );
              return null;
          }
        } else {
          // For integration tests, we may still need to set up expression compilation service.
          initializeExpressionCompiler(mainDart);
        }
      }

      logger.printTrace('test $ourTestCount: starting test device');
      final TestDevice testDevice = _createTestDevice(ourTestCount, testPath);
      final Stopwatch? testTimeRecorderStopwatch = testTimeRecorder?.start(TestTimePhases.Run);
      final remoteChannelCompleter = Completer<StreamChannel<String>>();
      unawaited(
        asyncGuard(
          () async {
            final StreamChannel<String> channel = await testDevice.start(mainDart!);
            remoteChannelCompleter.complete(channel);
          },
          onError: (Object err, StackTrace stackTrace) {
            remoteChannelCompleter.completeError(err, stackTrace);
          },
        ),
      );
      finalizers.add(() async {
        logger.printTrace('test $ourTestCount: ensuring test device is terminated.');
        await testDevice.kill();
      });

      // At this point, these things can happen:
      // A. The test device could crash, in which case [testDevice.finished]
      // will complete.
      // B. The test device could connect to us, in which case
      // [remoteChannelFuture] will complete.
      logger.printTrace('test $ourTestCount: awaiting connection to test device');
      await Future.any<void>(<Future<void>>[
        testDevice.finished,
        () async {
          final [Object? first, Object? _] = await Future.wait<Object?>(
            <Future<Object?>>[
              // This future may depend on [_handleStartedDevice] having been called
              remoteChannelCompleter.future,
              testDevice.vmServiceUri.then<void>((Uri? processVmServiceUri) {
                _handleStartedDevice(
                  uri: processVmServiceUri,
                  testCount: ourTestCount,
                  testPath: testPath,
                );
              }),
            ],
            // If [remoteChannelCompleter.future] errors, we may never get the
            // VM service URI, so erroring eagerly is necessary to avoid a
            // deadlock.
            eagerError: true,
          );
          final remoteChannel = first! as StreamChannel<String>;

          logger.printTrace(
            'test $ourTestCount: connected to test device, now awaiting test result',
          );

          await pipeHarnessToRemote(
            id: ourTestCount,
            harnessChannel: testHarnessChannel,
            remoteChannel: remoteChannel,
            logger: logger,
          );

          logger.printTrace('test $ourTestCount: finished');
          testTimeRecorder?.stop(TestTimePhases.Run, testTimeRecorderStopwatch!);
          final Stopwatch? watchTestTimeRecorderStopwatch = testTimeRecorder?.start(
            TestTimePhases.WatcherFinishedTest,
          );
          await watcher?.handleFinishedTest(testDevice);
          testTimeRecorder?.stop(
            TestTimePhases.WatcherFinishedTest,
            watchTestTimeRecorderStopwatch!,
          );
        }(),
      ]);
    } on Exception catch (error, stackTrace) {
      Object reportedError = error;
      var reportedStackTrace = stackTrace;
      if (error is TestDeviceException) {
        reportedError = error.message;
        reportedStackTrace = error.stackTrace;
      }

      logger.printTrace(
        'test $ourTestCount: error caught during test; ${controllerSinkClosed ? "reporting to console" : "sending to test framework"}',
      );
      if (!controllerSinkClosed) {
        testHarnessChannel.sink.addError(reportedError, reportedStackTrace);
      } else {
        logger.printError(
          'unhandled error during test:\n$testPath\n$reportedError\n$reportedStackTrace',
        );
        outOfBandError ??= _AsyncError(reportedError, reportedStackTrace);
      }
    } finally {
      await finalize();
      if (!controllerSinkClosed) {
        // Waiting below with await.
        unawaited(testHarnessChannel.sink.close());
        logger.printTrace('test $ourTestCount: waiting for controller sink to close');
        await testHarnessChannel.sink.done;
      }
    }
    assert(controllerSinkClosed);
    if (outOfBandError != null) {
      logger.printTrace('test $ourTestCount: finished with out-of-band failure');
    } else {
      logger.printTrace('test $ourTestCount: finished');
    }
    return outOfBandError;
  }

  static const _kListenerBuildDirectoryName = 'test';

  String _createListenerDart(List<Finalizer> finalizers, int ourTestCount, String testPath) {
    final ToolContext(:FileSystem fs, :Logger logger) = _toolContext;
    final Uri testUrl = fs.path.toUri(fs.path.absolute(testPath));
    // When running integration tests on a target device, the listener path is
    // supplied as TargetFile to the build system, which includes TargetFile in
    // the Environment.buildPrefix hash. Use a deterministic path inside the
    // project's build directory so subsequent test runs reuse the build cache.
    // Regular flutter_tester unit/widget tests do not use the build system and
    // must use an isolated temporary directory to avoid file lock collisions
    // across concurrent or nested test runs.
    final FlutterProject? project = flutterProject;
    if (_isIntegrationTest && project != null) {
      final File listenerFile =
          project.buildDirectory
              .childDirectory(_kListenerBuildDirectoryName)
              .childFile('listener_$ourTestCount.dart')
            ..createSync(recursive: true)
            ..writeAsStringSync(_generateTestMain(testUrl: testUrl));
      finalizers.add(() async {
        logger.printTrace('test $ourTestCount: deleting test listener file');
        // TestCompiler copies '<listener>.dill' beside the listener for --start-paused expression compilation.
        for (final file in <File>[listenerFile, fs.file('${listenerFile.path}.dill')]) {
          try {
            if (file.existsSync()) {
              file.deleteSync();
            }
          } on FileSystemException catch (error) {
            logger.printTrace('test $ourTestCount: failed to delete ${file.path}: $error');
          }
        }
      });
      return listenerFile.path;
    }

    // Prepare a temporary directory to store the Dart file that will talk to us.
    final Directory tempDir = fs.systemTempDirectory.createTempSync('flutter_test_listener.');
    finalizers.add(() async {
      logger.printTrace('test $ourTestCount: deleting temporary directory');
      tempDir.deleteSync(recursive: true);
    });

    // Prepare the Dart file that will talk to us and start the test.
    final File listenerFile = fs.file('${tempDir.path}/listener.dart');
    listenerFile.createSync();
    listenerFile.writeAsStringSync(_generateTestMain(testUrl: testUrl));
    return listenerFile.path;
  }

  String _generateTestMain({required Uri testUrl}) {
    assert(testUrl.scheme == 'file');
    final ToolContext(:FileSystem fs, :Logger logger) = _toolContext;
    final File file = fs.file(testUrl);
    final PackageConfig packageConfig = debuggingOptions.buildInfo.packageConfig;

    final LanguageVersion languageVersion = determineLanguageVersion(
      file,
      packageConfig[flutterProject!.manifest.appName],
      _toolContext.cache.flutterRoot,
    );
    return generateTestBootstrap(
      testUrl: testUrl,
      testConfigFile: findTestConfigFile(fs.file(testUrl), logger),
      // This MUST be a file URI.
      packageConfigUri: fs.path.toUri(buildInfo.packageConfigPath),
      host: host!,
      updateGoldens: updateGoldens!,
      flutterTestDep: packageConfig['flutter_test'] != null,
      languageVersionHeader: '// @dart=${languageVersion.major}.${languageVersion.minor}',
      integrationTest: _isIntegrationTest,
    );
  }

  @override
  Future<dynamic> close() async {
    if (compiler != null) {
      await compiler!.dispose();
      compiler = null;
    }
    await _fontConfigManager.dispose();
  }
}

// The [_shellProcessClosed] future can't have errors thrown on it because it
// crosses zones (it's fed in a zone created by the test package, but listened
// to by a parent zone, the same zone that calls [close] below).
//
// This is because Dart won't let errors that were fed into a Future in one zone
// propagate to listeners in another zone. (Specifically, the zone in which the
// future was completed with the error, and the zone in which the listener was
// registered, are what matters.)
//
// Because of this, the [_shellProcessClosed] future takes an [_AsyncError]
// object as a result. If it's null, it's as if it had completed correctly; if
// it's non-null, it contains the error and stack trace of the actual error, as
// if it had completed with that error.
class _FlutterPlatformStreamSinkWrapper<S> implements StreamSink<S> {
  _FlutterPlatformStreamSinkWrapper(this._parent, this._shellProcessClosed);

  final StreamSink<S> _parent;
  final Future<_AsyncError?> _shellProcessClosed;

  @override
  Future<void> get done => _done.future;
  final _done = Completer<void>();

  @override
  Future<dynamic> close() {
    Future.wait<dynamic>(<Future<dynamic>>[_parent.close(), _shellProcessClosed])
        .then<void>((List<dynamic> futureResults) {
          assert(futureResults.length == 2);
          assert(futureResults.first == null);
          final dynamic lastResult = futureResults.last;
          if (lastResult is _AsyncError) {
            _done.completeError(lastResult.error as Object, lastResult.stack);
          } else {
            assert(lastResult == null);
            _done.complete();
          }
        }, onError: _done.completeError);
    return done;
  }

  @override
  void add(S event) => _parent.add(event);
  @override
  void addError(Object errorEvent, [StackTrace? stackTrace]) =>
      _parent.addError(errorEvent, stackTrace);
  @override
  Future<dynamic> addStream(Stream<S> stream) => _parent.addStream(stream);
}

@immutable
class _AsyncError {
  const _AsyncError(this.error, this.stack);
  final dynamic error;
  final StackTrace stack;
}

/// Bridges the package:test harness and the remote device.
///
/// The returned future completes when either side is closed, which also
/// indicates when the tests have finished.
@visibleForTesting
Future<void> pipeHarnessToRemote({
  required StreamChannel<Object?> harnessChannel,
  required int id,
  required Logger logger,
  required StreamChannel<String> remoteChannel,
}) async {
  logger.printTrace('test $id: Waiting for test harness or tests to finish');

  await Future.any<void>(<Future<void>>[
    harnessChannel.stream.map<String>(json.encode).pipe(remoteChannel.sink).then<void>((
      void value,
    ) {
      logger.printTrace('test $id: Test process is no longer needed by test harness');
    }),
    remoteChannel.stream
        .map<Object?>(json.decode)
        .handleError((Object error) {
          final formatException = error as FormatException;
          logger.printWarning(
            'Received unexpected non-JSON output from test runner: ${formatException.source}',
          );
          logger.printTrace('test $id: JSON decoding failed: $formatException');
        }, test: (error) => error is FormatException)
        .pipe(harnessChannel.sink)
        .then<void>((void value) {
          logger.printTrace('test $id: Test harness is no longer needed by test process');
        }),
  ]);
}
