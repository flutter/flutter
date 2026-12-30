// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:meta/meta.dart';
import 'package:package_config/package_config_types.dart';
import 'package:process/process.dart';

import '../artifacts.dart';
import '../base/config.dart';
import '../base/error_handling_io.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/platform.dart';
import '../base/process.dart';
import '../base/template.dart';
import '../build_info.dart';
import '../bundle.dart';
import '../cache.dart';
import '../compile.dart';
import '../dart/language_version.dart';
import '../flutter_plugins.dart';
import '../project.dart';
import 'test_time_recorder.dart';

/// Dependencies required by [TestCompiler].
abstract interface class TestCompilerContext
    implements
        ArtifactsProvider,
        CacheProvider,
        ConfigProvider,
        FileSystemProvider,
        LoggerProvider,
        PlatformProvider,
        ProcessManagerProvider,
        ShutdownHooksProvider,
        TemplateRendererProvider {}

/// A request to the [TestCompiler] for recompilation.
final class _CompilationRequest {
  _CompilationRequest(this.mainUri);

  /// The entrypoint (containing `main()`) to the Dart program being compiled.
  final Uri mainUri;

  /// Invoked when compilation is completed with the compilation output path.
  Future<TestCompilerResult> get result => _result.future;
  final _result = Completer<TestCompilerResult>();
}

/// The result of [TestCompiler.compile].
@immutable
sealed class TestCompilerResult {
  const TestCompilerResult({required this.mainUri});

  /// The program that was or was attempted to be compiled.
  final Uri mainUri;
}

/// A successful run of [TestCompiler.compile].
final class TestCompilerComplete extends TestCompilerResult {
  const TestCompilerComplete({required this.outputPath, required super.mainUri});

  /// Output path of the compiled program.
  final String outputPath;

  @override
  bool operator ==(Object other) {
    if (other is! TestCompilerComplete) {
      return false;
    }
    return mainUri == other.mainUri && outputPath == other.outputPath;
  }

  @override
  int get hashCode => Object.hash(mainUri, outputPath);

  @override
  String toString() {
    return 'TestCompilerComplete(mainUri: $mainUri, outputPath: $outputPath)';
  }
}

/// A failed run of [TestCompiler.compile].
final class TestCompilerFailure extends TestCompilerResult {
  const TestCompilerFailure({required this.error, required super.mainUri});

  /// Error message that occurred failing compilation.
  final String error;

  @override
  bool operator ==(Object other) {
    if (other is! TestCompilerFailure) {
      return false;
    }
    return mainUri == other.mainUri && error == other.error;
  }

  @override
  int get hashCode => Object.hash(mainUri, error);

  @override
  String toString() {
    return 'TestCompilerComplete(mainUri: $mainUri, error: $error)';
  }
}

/// A frontend_server wrapper for the flutter test runner.
///
/// This class is a wrapper around compiler that allows multiple isolates to
/// enqueue compilation requests, but ensures only one compilation at a time.
class TestCompiler {
  /// Creates a new [TestCompiler] which acts as a frontend_server proxy.
  ///
  /// [BuildInfo.trackWidgetCreation] configures whether
  /// the kernel transform is applied to the output.
  /// This also changes the output file to include a '.track` extension.
  ///
  /// [flutterProject] is the project for which we are running tests.
  ///
  /// If [precompiledDillPath] is passed, it will be used to initialize the
  /// compiler.
  ///
  /// If [testTimeRecorder] is passed, times will be recorded in it.
  TestCompiler(
    BuildInfo buildInfo,
    this.flutterProject, {
    required this._context,
    String? precompiledDillPath,
    this.testTimeRecorder,
  }) : testFilePath =
           precompiledDillPath ?? _computeTestFilePath(_context, flutterProject, buildInfo),
       shouldCopyDillFile = precompiledDillPath == null {
    this.buildInfo = buildInfo.copyWith(initializeFromDill: testFilePath);
    final TestCompilerContext(:FileSystem fs, :Logger logger) = _context;
    // Compiler maintains and updates single incremental dill file.
    // Incremental compilation requests done for each test move that file away
    // for independent execution.
    final Directory outputDillDirectory = fs.systemTempDirectory.createTempSync(
      'flutter_test_compiler.',
    );
    outputDill = outputDillDirectory.childFile('output.dill');
    logger.printTrace(
      'Compiler will use the following file as its incremental dill file: ${outputDill.path}',
    );
    logger.printTrace('Listening to compiler controller...');
    compilerController.stream.listen(
      _onCompilationRequest,
      onDone: () {
        logger.printTrace('Deleting ${outputDillDirectory.path}...');
        outputDillDirectory.deleteSync(recursive: true);
      },
    );
  }

  static String _computeTestFilePath(
    TestCompilerContext context,
    FlutterProject? flutterProject,
    BuildInfo buildInfo,
  ) {
    final TestCompilerContext(:Config config, :FileSystem fs) = context;
    return fs.path.join(
      flutterProject!.directory.path,
      getBuildDirectory(config, fs),
      'test_cache',
      getDefaultCachedKernelPath(
        config: config,
        fileSystem: fs,
        trackWidgetCreation: buildInfo.trackWidgetCreation,
        dartDefines: buildInfo.dartDefines,
        targetModel: TargetModel.flutter,
        extraFrontEndOptions: buildInfo.extraFrontEndOptions,
      ),
    );
  }

  final compilerController = StreamController<_CompilationRequest>();
  final compilationQueue = <_CompilationRequest>[];
  final FlutterProject? flutterProject;
  late final BuildInfo buildInfo;
  final String testFilePath;
  final bool shouldCopyDillFile;
  final TestTimeRecorder? testTimeRecorder;
  final ResidentCompilerFactory residentCompilerFactory = const ResidentCompilerFactory();

  final TestCompilerContext _context;

  ResidentCompiler? compiler;
  late File outputDill;

  /// The language version the plugin registrant was last generated for, or
  /// `null` if it hasn't been generated yet. The plugin set is stable for the
  /// lifetime of a single `flutter test` run, so the registrant only needs to
  /// be regenerated when the language version of the entrypoint changes (e.g.
  /// when test files come from packages with different `// @dart =` versions).
  LanguageVersion? _registrantLanguageVersion;

  /// Compiles the Dart program (an entrypoint containing `main()`).
  Future<TestCompilerResult> compile(Uri dartEntrypointPath) {
    if (compilerController.isClosed) {
      throw StateError('TestCompiler is already disposed.');
    }
    final request = _CompilationRequest(dartEntrypointPath);
    compilerController.add(request);
    return request.result;
  }

  Future<void> _shutdown() async {
    // Clear [compiler] before awaiting, so that a shutdown that throws doesn't
    // leave it set for the next compilation. It is null if this instance is
    // shut down before the lazily-created compiler has been created.
    final ResidentCompiler? activeCompiler = compiler;
    compiler = null;
    await activeCompiler?.shutdown();
  }

  Future<void> dispose() async {
    await compilerController.close();
    await _shutdown();
  }

  /// Create the resident compiler used to compile the test.
  @visibleForTesting
  Future<ResidentCompiler?> createCompiler() async {
    final TestCompilerContext(
      :Artifacts artifacts,
      :Config config,
      :FileSystem fs,
      :Logger logger,
      :Platform platform,
      :ProcessManager processManager,
      :ShutdownHooks shutdownHooks,
    ) = _context;
    final ResidentCompiler residentCompiler = residentCompilerFactory.create(
      artifacts: artifacts,
      logger: logger,
      processManager: processManager,
      buildInfo: buildInfo,
      platform: platform,
      testCompilation: true,
      fileSystem: fs,
      shutdownHooks: shutdownHooks,
      config: config,
      targetPlatform: .tester,
    );
    return residentCompiler;
  }

  // Handle a compilation request.
  Future<void> _onCompilationRequest(_CompilationRequest request) async {
    final bool isEmpty = compilationQueue.isEmpty;
    compilationQueue.add(request);
    // Only trigger processing if queue was empty - i.e. no other requests
    // are currently being processed. This effectively enforces "one
    // compilation request at a time".
    if (!isEmpty) {
      return;
    }
    final TestCompilerContext(
      :Cache cache,
      :FileSystem fs,
      :Logger logger,
      :Platform platform,
      :TemplateRenderer templateRenderer,
    ) = _context;
    while (compilationQueue.isNotEmpty) {
      final _CompilationRequest request = compilationQueue.first;
      logger.printTrace('Compiling ${request.mainUri}');
      final compilerTime = Stopwatch()..start();
      final Stopwatch? testTimeRecorderStopwatch = testTimeRecorder?.start(TestTimePhases.Compile);
      TestCompilerResult result;
      try {
        var firstCompile = false;
        if (compiler == null) {
          compiler = await createCompiler();
          firstCompile = true;
        }

        final invalidatedRegistrantFiles = <Uri>[];
        if (flutterProject != null) {
          final File mainFile = fs.file(request.mainUri);
          final LanguageVersion languageVersion = determineLanguageVersion(
            mainFile,
            buildInfo.packageConfig.packageOf(request.mainUri),
            cache.flutterRoot,
          );
          if (languageVersion != _registrantLanguageVersion) {
            // (Re)generate the registrant. The output is keyed only on the plugin
            // set (stable for one `flutter test` run) and the entrypoint's
            // language version, so we can skip this work when the language
            // version matches the previous compilation.
            await generateMainDartWithPluginRegistrant(
              flutterProject!,
              buildInfo.packageConfig,
              mainFile,
              flutterRoot: cache.flutterRoot,
              logger: logger,
              templateRenderer: templateRenderer,
            );
            invalidatedRegistrantFiles.add(flutterProject!.dartPluginRegistrant.absolute.uri);
            _registrantLanguageVersion = languageVersion;
          }
        }

        final CompilerOutput? compilerOutput = await compiler!.recompile(
          request.mainUri,
          <Uri>[request.mainUri, ...invalidatedRegistrantFiles],
          outputPath: outputDill.path,
          packageConfig: buildInfo.packageConfig,
          projectRootPath: flutterProject?.directory.absolute.path,
          checkDartPluginRegistry: true,
          fs: fs,
        );

        // In case compiler didn't produce output or reported compilation
        // errors, pass [null] upwards to the consumer and shutdown the
        // compiler to avoid reusing compiler that might have gotten into
        // a weird state.
        if (compilerOutput == null || compilerOutput.errorCount > 0) {
          result = TestCompilerFailure(
            error: compilerOutput?.errorMessage ?? 'Unknown Error',
            mainUri: request.mainUri,
          );
        } else {
          final String outputPath = compilerOutput.outputFilename;
          if (shouldCopyDillFile) {
            final File outputFile = fs.file(outputPath);
            final File testCache = fs.file(testFilePath);
            if (firstCompile ||
                !testCache.existsSync() ||
                (testCache.lengthSync() < outputFile.lengthSync())) {
              // The idea is to keep the cache file up-to-date and include as
              // much as possible in an effort to re-use as many packages as
              // possible.
              if (!testCache.parent.existsSync()) {
                testCache.parent.createSync(recursive: true);
              }
              await outputFile.copy(testFilePath);
            }
            final String path = request.mainUri.toFilePath(windows: platform.isWindows);
            final dillPath = '$path.dill';
            String kernelReadyToRunPath;
            try {
              // Bypass ErrorHandlingFile.rename's ToolExit conversion (EXDEV)
              // and Windows retry backoff on the optimistic rename; fall back
              // to copy (leaving outputFile to be overwritten on the next
              // compile and deleted with outputDillDirectory on dispose).
              kernelReadyToRunPath = outputFile is ErrorHandlingFile
                  ? (await outputFile.delegate.rename(dillPath)).path
                  : (await outputFile.rename(dillPath)).path;
            } on FileSystemException {
              kernelReadyToRunPath = (await outputFile.copy(dillPath)).path;
            }
            result = TestCompilerComplete(
              outputPath: kernelReadyToRunPath,
              mainUri: request.mainUri,
            );
          } else {
            result = TestCompilerComplete(outputPath: outputPath, mainUri: request.mainUri);
          }
          compiler!.accept();
          compiler!.reset();
        }
      } on Object catch (error, stackTrace) {
        // Fail this request and keep going: otherwise this test and every
        // test queued behind it waits forever for its compilation result.
        logger.printTrace('Compilation failed for ${request.mainUri}: $error\n$stackTrace');
        result = TestCompilerFailure(error: error.toString(), mainUri: request.mainUri);
      }
      if (result is TestCompilerFailure) {
        try {
          await _shutdown();
        } on Object catch (error, stackTrace) {
          logger.printTrace('Failed to shut down compiler: $error\n$stackTrace');
        }
      }
      // Only remove now when we finished processing the element
      compilationQueue.removeAt(0);
      logger.printTrace('Compiling ${request.mainUri} took ${compilerTime.elapsedMilliseconds}ms');
      testTimeRecorder?.stop(TestTimePhases.Compile, testTimeRecorderStopwatch!);
      request._result.complete(result);
    }
  }
}
