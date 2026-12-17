// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io' as io show Directory, File, Link;

import 'package:file/memory.dart';
import 'package:file_testing/file_testing.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/test/test_compiler.dart';
import 'package:flutter_tools/src/test/test_time_recorder.dart';
import 'package:package_config/package_config_types.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';
import '../../src/logging_logger.dart';
import '../../src/package_config.dart';

final debugBuild = BuildInfo(
  BuildMode.debug,
  '',
  treeShakeIcons: false,
  packageConfig: PackageConfig(<Package>[Package('test_api', Uri.parse('file:///test_api/'))]),
  packageConfigPath: '.dart_tool/package_config.json',
);

void main() {
  late FakeResidentCompiler residentCompiler;
  late FileSystem fileSystem;
  late LoggingLogger logger;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    fileSystem.file('pubspec.yaml')
      ..createSync()
      ..writeAsStringSync('''
name: foo
''');
    fileSystem.file('test/foo.dart').createSync(recursive: true);
    writePackageConfigFiles(mainLibName: 'foo', directory: fileSystem.currentDirectory);
    residentCompiler = FakeResidentCompiler(fileSystem);
    logger = LoggingLogger();
  });

  test('TestCompiler reports a dill file when compile is successful', () async {
    residentCompiler.compilerOutput = const CompilerOutput('abc.dill', 0, <Uri>[]);
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
    );

    final Uri input = Uri.parse('test/foo.dart');
    expect(
      await testCompiler.compile(input),
      TestCompilerComplete(outputPath: 'test/foo.dart.dill', mainUri: input),
    );
  });

  test(
    'TestCompiler does not try to cache the dill file when precompiled dill is passed',
    () async {
      residentCompiler.compilerOutput = const CompilerOutput('abc.dill', 0, <Uri>[]);
      final testCompiler = FakeTestCompiler(
        debugBuild,
        FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
        residentCompiler,
        precompiledDillPath: 'precompiled.dill',
      );

      final Uri input = Uri.parse('test/foo.dart');
      expect(
        await testCompiler.compile(input),
        TestCompilerComplete(outputPath: 'abc.dill', mainUri: input),
      );
    },
  );

  test('TestCompiler reports an error when a compile fails', () async {
    residentCompiler.compilerOutput = const CompilerOutput(
      'abc.dill',
      1,
      <Uri>[],
      errorMessage: 'A big bad happened',
    );
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
    );

    final Uri input = Uri.parse('test/foo.dart');
    expect(
      await testCompiler.compile(input),
      TestCompilerFailure(error: 'A big bad happened', mainUri: input),
    );
    expect(residentCompiler.didShutdown, true);
  });

  test('TestCompiler reports an error when the compiler produces no output', () async {
    residentCompiler.compilerOutput = null;
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
    );

    final Uri input = Uri.parse('test/foo.dart');
    expect(
      await testCompiler.compile(input),
      TestCompilerFailure(error: 'Unknown Error', mainUri: input),
    );
    expect(residentCompiler.didShutdown, true);
  });

  test('TestCompiler reports an error and keeps compiling when a compile step throws', () async {
    residentCompiler.compilerOutput = const CompilerOutput('abc.dill', 0, <Uri>[]);
    // A directory where the compiled test should be copied makes the copy
    // throw, like a full disk does.
    fileSystem.directory('test/foo.dart.dill').createSync(recursive: true);
    fileSystem.file('test/bar.dart').createSync(recursive: true);
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
    );

    final Uri foo = Uri.parse('test/foo.dart');
    final Uri bar = Uri.parse('test/bar.dart');
    final Future<TestCompilerResult> fooResult = testCompiler.compile(foo);
    final Future<TestCompilerResult> barResult = testCompiler.compile(bar);

    expect(
      await fooResult,
      isA<TestCompilerFailure>()
          .having((TestCompilerFailure failure) => failure.mainUri, 'mainUri', foo)
          .having(
            (TestCompilerFailure failure) => failure.error,
            'error',
            contains('FileSystemException'),
          ),
    );
    expect(residentCompiler.didShutdown, true);
    expect(await barResult, TestCompilerComplete(outputPath: 'test/bar.dart.dill', mainUri: bar));
  });

  test('TestCompiler keeps compiling when shutting down the compiler throws', () async {
    residentCompiler.compilerOutput = const CompilerOutput('abc.dill', 0, <Uri>[]);
    residentCompiler.shutdownError = Exception('shutdown failed');
    // Fail the first compile, which shuts the compiler down.
    fileSystem.directory('test/foo.dart.dill').createSync(recursive: true);
    fileSystem.file('test/bar.dart').createSync(recursive: true);
    final testLogger = BufferLogger.test();
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
      logger: testLogger,
    );

    final Uri foo = Uri.parse('test/foo.dart');
    final Uri bar = Uri.parse('test/bar.dart');
    final Future<TestCompilerResult> fooResult = testCompiler.compile(foo);
    final Future<TestCompilerResult> barResult = testCompiler.compile(bar);

    expect(await fooResult, isA<TestCompilerFailure>());
    expect(residentCompiler.didShutdown, true);
    expect(await barResult, TestCompilerComplete(outputPath: 'test/bar.dart.dill', mainUri: bar));
    expect(testCompiler.createCompilerCalls, 2);
    expect(
      testLogger.traceText,
      contains('Failed to shut down compiler: Exception: shutdown failed'),
    );
  });

  test('TestCompiler records test timings before reporting a failed compile', () async {
    residentCompiler.compilerOutput = const CompilerOutput(
      'abc.dill',
      1,
      <Uri>[],
      errorMessage: 'A big bad happened',
    );
    final testTimeRecorder = TestTimeRecorder(logger);
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
      testTimeRecorder: testTimeRecorder,
    );

    final Uri input = Uri.parse('test/foo.dart');
    expect(
      await testCompiler.compile(input),
      TestCompilerFailure(error: 'A big bad happened', mainUri: input),
    );
    // The compile phase is already stopped, so this doesn't hit its assert.
    testTimeRecorder.print();

    final List<String> logPhaseMessages = logger.messages
        .where((String m) => m.startsWith('Runtime for phase '))
        .toList();
    expect(logPhaseMessages, hasLength(TestTimePhases.values.length));
  });

  test('TestCompiler records test timings when provided TestTimeRecorder', () async {
    residentCompiler.compilerOutput = const CompilerOutput('abc.dill', 0, <Uri>[]);
    final testTimeRecorder = TestTimeRecorder(logger);
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
      testTimeRecorder: testTimeRecorder,
    );

    final Uri input = Uri.parse('test/foo.dart');
    expect(
      await testCompiler.compile(Uri.parse('test/foo.dart')),
      TestCompilerComplete(outputPath: 'test/foo.dart.dill', mainUri: input),
    );
    testTimeRecorder.print();

    // Expect one message for each phase.
    final List<String> logPhaseMessages = logger.messages
        .where((String m) => m.startsWith('Runtime for phase '))
        .toList();
    expect(logPhaseMessages, hasLength(TestTimePhases.values.length));

    // As the compile method adds a job to a queue etc we expect at
    // least one phase to take a non-zero amount of time.
    final List<String> logPhaseMessagesNonZero = logPhaseMessages
        .where((String m) => !m.contains(Duration.zero.toString()))
        .toList();
    expect(logPhaseMessagesNonZero, isNotEmpty);
  });

  test('TestCompiler disposing test compiler shuts down backing compiler', () async {
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
    );
    testCompiler.compiler = residentCompiler;

    expect(testCompiler.compilerController.isClosed, false);

    await testCompiler.dispose();

    expect(testCompiler.compilerController.isClosed, true);
    expect(residentCompiler.didShutdown, true);
  });

  test('TestCompiler updates dart_plugin_registrant.dart', () async {
    final Directory fakeDartPlugin = fileSystem.directory('a_plugin');
    fileSystem.file('pubspec.yaml').writeAsStringSync('''
name: foo
dependencies:
  flutter:
    sdk: flutter
  a_plugin: 1.0.0
''');
    writePackageConfigFiles(
      directory: fileSystem.currentDirectory,
      mainLibName: 'foo',
      packages: <String, String>{'a_plugin': '/a_plugin'},
    );
    fakeDartPlugin.childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: a_plugin
flutter:
  plugin:
    implements: a
    platforms:
      linux:
        dartPluginClass: APlugin
environment:
  sdk: ^3.7.0-0
  flutter: ">=2.5.0"
''');

    residentCompiler.compilerOutput = const CompilerOutput('abc.dill', 0, <Uri>[]);
    final testCompiler = FakeTestCompiler(
      debugBuild,
      FlutterProject.fromDirectoryTest(fileSystem.currentDirectory),
      residentCompiler,
    );

    await testCompiler.compile(Uri.parse('test/foo.dart'));

    final File generatedMain = fileSystem
        .directory('.dart_tool')
        .childDirectory('flutter_build')
        .childFile('dart_plugin_registrant.dart');

    expect(generatedMain, exists);
    expect(generatedMain.readAsStringSync(), contains('APlugin.registerWith();'));
  });

  test('TestCompiler reuses the generated dart_plugin_registrant across compilations', () async {
    final Directory fakeDartPlugin = fileSystem.directory('a_plugin');
    fileSystem.file('pubspec.yaml').writeAsStringSync('''
name: foo
dependencies:
  flutter:
    sdk: flutter
  a_plugin: 1.0.0
''');
    writePackageConfigFiles(
      directory: fileSystem.currentDirectory,
      mainLibName: 'foo',
      packages: <String, String>{'a_plugin': '/a_plugin'},
    );
    fakeDartPlugin.childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: a_plugin
flutter:
  plugin:
    implements: a
    platforms:
      linux:
        dartPluginClass: APlugin
environment:
  sdk: ^3.7.0-0
  flutter: ">=2.5.0"
''');

    residentCompiler.compilerOutput = const CompilerOutput('abc.dill', 0, <Uri>[]);
    final FlutterProject flutterProject = FlutterProject.fromDirectoryTest(
      fileSystem.currentDirectory,
    );
    final testCompiler = FakeTestCompiler(debugBuild, flutterProject, residentCompiler);

    await testCompiler.compile(Uri.parse('test/foo_test.dart'));
    await testCompiler.compile(Uri.parse('test/bar_test.dart'));

    final Uri registrantUri = flutterProject.dartPluginRegistrant.absolute.uri;
    expect(residentCompiler.invalidatedFilesPerCall, hasLength(2));
    expect(
      residentCompiler.invalidatedFilesPerCall[0],
      contains(registrantUri),
      reason: 'first compile generates the registrant and invalidates it',
    );
    expect(
      residentCompiler.invalidatedFilesPerCall[1],
      isNot(contains(registrantUri)),
      reason: 'subsequent compile reuses the cached registrant',
    );
  });

  test('TestCompiler regenerates the registrant when language version changes', () async {
    final Directory fakeDartPlugin = fileSystem.directory('a_plugin');
    fileSystem.file('pubspec.yaml').writeAsStringSync('''
name: foo
dependencies:
  flutter:
    sdk: flutter
  a_plugin: 1.0.0
''');
    writePackageConfigFiles(
      directory: fileSystem.currentDirectory,
      mainLibName: 'foo',
      packages: <String, String>{'a_plugin': '/a_plugin'},
    );
    fakeDartPlugin.childFile('pubspec.yaml')
      ..createSync(recursive: true)
      ..writeAsStringSync('''
name: a_plugin
flutter:
  plugin:
    implements: a
    platforms:
      linux:
        dartPluginClass: APlugin
environment:
  sdk: ^3.7.0-0
  flutter: ">=2.5.0"
''');

    // Two test files with explicit, different language version directives.
    fileSystem.file('test/old_test.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('// @dart = 3.0\nvoid main() {}\n');
    fileSystem.file('test/new_test.dart')
      ..createSync(recursive: true)
      ..writeAsStringSync('// @dart = 3.5\nvoid main() {}\n');

    residentCompiler.compilerOutput = const CompilerOutput('abc.dill', 0, <Uri>[]);
    final FlutterProject flutterProject = FlutterProject.fromDirectoryTest(
      fileSystem.currentDirectory,
    );
    final testCompiler = FakeTestCompiler(debugBuild, flutterProject, residentCompiler);

    await testCompiler.compile(Uri.parse('test/old_test.dart'));
    await testCompiler.compile(Uri.parse('test/new_test.dart'));

    final Uri registrantUri = flutterProject.dartPluginRegistrant.absolute.uri;
    expect(residentCompiler.invalidatedFilesPerCall, hasLength(2));
    expect(
      residentCompiler.invalidatedFilesPerCall[0],
      contains(registrantUri),
      reason: 'first compile generates the registrant for @dart = 3.0',
    );
    expect(
      residentCompiler.invalidatedFilesPerCall[1],
      contains(registrantUri),
      reason: 'language version changed to 3.5, registrant must be regenerated',
    );
  });

  group('moving compiled dill', () {
    // POSIX EXDEV (errno 18): Invalid cross-device link.
    const exdev = 18;
    // POSIX ENOSPC (errno 28): No space left on device.
    const enospc = 28;

    ({ErrorHandlingFileSystem fs, FakeTestCompiler testCompiler, List<String> copiedPaths})
    createTestCompiler({
      required Map<Uri, List<int>> dillBytesByUri,
      FileExceptionHandler? exceptionHandler,
      bool expectOutputMissingBeforeCompile = false,
      void Function(File source, String newPath)? onRename,
      Platform? platform,
    }) {
      platform ??= FakePlatform();
      final copiedPaths = <String>[];
      final memoryFs = MemoryFileSystem.test(
        style: platform.isWindows ? FileSystemStyle.windows : FileSystemStyle.posix,
        opHandle: (String path, FileSystemOp op) {
          if (op == FileSystemOp.copy) {
            copiedPaths.add(path);
          }
          exceptionHandler?.opHandle(path, op);
        },
      );
      final renameFs = _RenameInterceptingFileSystem(memoryFs, onRename: onRename);
      final errorHandlingFs = ErrorHandlingFileSystem(delegate: renameFs, platform: platform);
      errorHandlingFs.file('pubspec.yaml')
        ..createSync()
        ..writeAsStringSync('name: foo\n');
      for (final Uri uri in dillBytesByUri.keys) {
        errorHandlingFs.file(uri).createSync(recursive: true);
      }
      writePackageConfigFiles(mainLibName: 'foo', directory: errorHandlingFs.currentDirectory);

      final compiler = FakeResidentCompiler(errorHandlingFs)
        ..onRecompile = (Uri mainUri, String outputPath) {
          final File outputFile = errorHandlingFs.file(outputPath);
          if (expectOutputMissingBeforeCompile) {
            expect(outputFile, isNot(exists));
          }
          outputFile
            ..createSync(recursive: true)
            ..writeAsBytesSync(dillBytesByUri[mainUri]!);
          return CompilerOutput(outputPath, 0, const <Uri>[]);
        };
      final toolContext = FakeToolContext(
        fs: errorHandlingFs,
        logger: BufferLogger.test(),
        platform: platform,
        processManager: FakeProcessManager.empty(),
      );
      final FlutterProject project = toolContext.projectFactory.fromDirectory(
        errorHandlingFs.currentDirectory,
      );
      return (
        fs: errorHandlingFs,
        testCompiler: FakeTestCompiler(debugBuild, project, compiler, toolContext: toolContext),
        copiedPaths: copiedPaths,
      );
    }

    test('moves compiled dill instead of copying and updates test_cache before moving', () async {
      const firstBytes = <int>[1, 2, 3];
      const secondBytes = <int>[1, 2, 3, 4, 5, 6];
      const thirdBytes = <int>[9, 9];
      final Uri firstUri = Uri.parse('test/first_test.dart');
      final Uri secondUri = Uri.parse('test/second_test.dart');
      final Uri thirdUri = Uri.parse('test/third_test.dart');
      final renamedPairs = <(String, String)>[];

      final (
        :ErrorHandlingFileSystem fs,
        :FakeTestCompiler testCompiler,
        :List<String> copiedPaths,
      ) = createTestCompiler(
        dillBytesByUri: <Uri, List<int>>{
          firstUri: firstBytes,
          secondUri: secondBytes,
          thirdUri: thirdBytes,
        },
        expectOutputMissingBeforeCompile: true,
        onRename: (File source, String newPath) => renamedPairs.add((source.path, newPath)),
      );

      expect(
        await testCompiler.compile(firstUri),
        TestCompilerComplete(outputPath: 'test/first_test.dart.dill', mainUri: firstUri),
      );
      final File testCache = fs.file(testCompiler.testFilePath);
      expect(testCache.readAsBytesSync(), firstBytes);
      expect(fs.file('test/first_test.dart.dill').readAsBytesSync(), firstBytes);
      expect(testCompiler.outputDill, isNot(exists));

      expect(
        await testCompiler.compile(secondUri),
        TestCompilerComplete(outputPath: 'test/second_test.dart.dill', mainUri: secondUri),
      );
      expect(testCache.readAsBytesSync(), secondBytes);
      expect(fs.file('test/second_test.dart.dill').readAsBytesSync(), secondBytes);
      expect(testCompiler.outputDill, isNot(exists));

      expect(
        await testCompiler.compile(thirdUri),
        TestCompilerComplete(outputPath: 'test/third_test.dart.dill', mainUri: thirdUri),
      );
      expect(testCache.readAsBytesSync(), secondBytes);
      expect(fs.file('test/third_test.dart.dill').readAsBytesSync(), thirdBytes);
      expect(testCompiler.outputDill, isNot(exists));

      expect(renamedPairs, <(String, String)>[
        (testCompiler.outputDill.path, 'test/first_test.dart.dill'),
        (testCompiler.outputDill.path, 'test/second_test.dart.dill'),
        (testCompiler.outputDill.path, 'test/third_test.dart.dill'),
      ]);
      // Only the two test_cache updates copied outputDill; none of the per-test
      // dill outputs were copied.
      expect(copiedPaths, <String>[testCompiler.outputDill.path, testCompiler.outputDill.path]);
    });

    test('falls back to copying dill when cross-volume rename fails with EXDEV', () async {
      const compiledBytes = <int>[4, 5, 6, 7];
      final Uri input = Uri.parse('test/foo.dart');
      final (
        :ErrorHandlingFileSystem fs,
        :FakeTestCompiler testCompiler,
        :List<String> copiedPaths,
      ) = createTestCompiler(
        dillBytesByUri: <Uri, List<int>>{input: compiledBytes},
        onRename: (File source, String newPath) {
          throw FileSystemException(
            'Cannot rename file',
            source.path,
            const OSError('Invalid cross-device link', exdev),
          );
        },
      );

      expect(
        await testCompiler.compile(input),
        TestCompilerComplete(outputPath: 'test/foo.dart.dill', mainUri: input),
      );
      expect(fs.file('test/foo.dart.dill').readAsBytesSync(), compiledBytes);
      expect(fs.file(testCompiler.testFilePath).readAsBytesSync(), compiledBytes);
      expect(testCompiler.outputDill, exists);
      expect(copiedPaths, <String>[testCompiler.outputDill.path, testCompiler.outputDill.path]);
    });

    test(
      'falls back immediately to copying dill on Windows sharing violation without retry delay',
      () async {
        final List<Duration>? previousBackoffs = overrideWindowsRetryBackoffs;
        overrideWindowsRetryBackoffs = const <Duration>[
          Duration.zero,
          Duration.zero,
          Duration.zero,
        ];
        addTearDown(() => overrideWindowsRetryBackoffs = previousBackoffs);

        const compiledBytes = <int>[8, 9, 10];
        final Uri input = Uri.parse('test/foo.dart');
        var renameAttempts = 0;
        final (
          :ErrorHandlingFileSystem fs,
          :FakeTestCompiler testCompiler,
          :List<String> copiedPaths,
        ) = createTestCompiler(
          dillBytesByUri: <Uri, List<int>>{input: compiledBytes},
          onRename: (File source, String newPath) {
            renameAttempts++;
            throw FileSystemException(
              'Cannot rename file',
              source.path,
              const OSError('Sharing violation', kSystemCodeSharingViolation),
            );
          },
          platform: FakePlatform(operatingSystem: 'windows'),
        );

        expect(
          await testCompiler.compile(input),
          TestCompilerComplete(outputPath: r'test\foo.dart.dill', mainUri: input),
        );
        expect(renameAttempts, 1);
        expect(fs.file(r'test\foo.dart.dill').readAsBytesSync(), compiledBytes);
        expect(copiedPaths, <String>[testCompiler.outputDill.path, testCompiler.outputDill.path]);
      },
    );

    test('reports ErrorHandlingFileSystem ToolExit when both rename and copy fail', () async {
      const compiledBytes = <int>[1, 2];
      final Uri input = Uri.parse('test/foo.dart');
      final exceptionHandler = FileExceptionHandler();
      final (:FakeTestCompiler testCompiler, fs: _, copiedPaths: _) = createTestCompiler(
        dillBytesByUri: <Uri, List<int>>{input: compiledBytes},
        exceptionHandler: exceptionHandler,
        onRename: (File source, String newPath) {
          // Fail the fallback copy after test_cache has already been copied.
          exceptionHandler
            ..addError(
              source,
              FileSystemOp.copy,
              FileSystemException(
                'Cannot copy file',
                source.path,
                const OSError('No space left on device', enospc),
              ),
            )
            ..addError(
              source.fileSystem.file(newPath),
              FileSystemOp.create,
              FileSystemException(
                'Cannot create file',
                newPath,
                const OSError('No space left on device', enospc),
              ),
            );
          throw FileSystemException(
            'Cannot rename file',
            source.path,
            const OSError('No space left on device', enospc),
          );
        },
      );

      expect(
        await testCompiler.compile(input),
        isA<TestCompilerFailure>()
            .having((TestCompilerFailure f) => f.mainUri, 'mainUri', input)
            .having(
              (TestCompilerFailure f) => f.error,
              'error',
              contains('The target device is full'),
            ),
      );
    });
  });
}

class _RenameInterceptingFileSystem extends ForwardingFileSystem {
  _RenameInterceptingFileSystem(super.delegate, {this.onRename});

  final void Function(File source, String newPath)? onRename;

  @override
  File file(Object? path) =>
      _RenameInterceptingFile(delegate: delegate.file(path), fileSystem: this, onRename: onRename);
}

class _RenameInterceptingFile extends ForwardingFileSystemEntity<File, io.File>
    with ForwardingFile {
  _RenameInterceptingFile({required this.delegate, required this.fileSystem, this.onRename});

  @override
  final io.File delegate;

  @override
  final FileSystem fileSystem;

  final void Function(File source, String newPath)? onRename;

  @override
  File wrapFile(io.File delegate) =>
      _RenameInterceptingFile(delegate: delegate, fileSystem: fileSystem, onRename: onRename);

  @override
  Directory wrapDirectory(io.Directory delegate) => fileSystem.directory(delegate.path);

  @override
  Link wrapLink(io.Link delegate) => fileSystem.link(delegate.path);

  @override
  Future<File> rename(String newPath) async {
    onRename?.call(this, newPath);
    return wrapFile(await delegate.rename(newPath));
  }
}

class FakeTestCompiler extends TestCompiler {
  FakeTestCompiler(
    super.buildInfo,
    super.flutterProject,
    this.residentCompiler, {
    Artifacts? artifacts,
    Config? config,
    FileSystem? fileSystem,
    Logger? logger,
    Platform? platform,
    super.precompiledDillPath,
    ProcessManager? processManager,
    ShutdownHooks? shutdownHooks,
    super.templateRenderer = const MustacheTemplateRenderer(),
    super.testTimeRecorder,
    ToolContext? toolContext,
  }) : super(
         toolContext:
             toolContext ??
             FakeToolContext(
               artifacts: artifacts ?? FakeArtifacts(),
               config: config ?? Config.test(),
               fs: fileSystem ?? (flutterProject?.directory.fileSystem ?? MemoryFileSystem.test()),
               logger: logger ?? BufferLogger.test(),
               platform: platform ?? FakePlatform(),
               processManager: processManager ?? FakeProcessManager.any(),
               shutdownHooks: shutdownHooks ?? FakeShutdownHooks(),
             ),
       );

  final FakeResidentCompiler? residentCompiler;

  int createCompilerCalls = 0;

  @override
  Future<ResidentCompiler?> createCompiler() async {
    createCompilerCalls++;
    // Verify that the compiler was correctly initialized with the generated
    // dill for the test.
    expect(buildInfo.initializeFromDill, testFilePath);
    return residentCompiler;
  }
}

class FakeResidentCompiler extends Fake implements ResidentCompiler {
  FakeResidentCompiler(this.fileSystem);

  final FileSystem? fileSystem;

  CompilerOutput? compilerOutput;
  CompilerOutput? Function(Uri mainUri, String outputPath)? onRecompile;
  bool didShutdown = false;
  Exception? shutdownError;
  final invalidatedFilesPerCall = <List<Uri>>[];

  @override
  Future<CompilerOutput?> recompile(
    Uri mainUri,
    List<Uri>? invalidatedFiles, {
    String? outputPath,
    PackageConfig? packageConfig,
    String? projectRootPath,
    FileSystem? fs,
    bool suppressErrors = false,
    bool checkDartPluginRegistry = false,
    File? dartPluginRegistrant,
    Uri? nativeAssetsYaml,
    bool recompileRestart = false,
  }) async {
    invalidatedFilesPerCall.add(invalidatedFiles ?? <Uri>[]);
    if (onRecompile != null) {
      return onRecompile!(mainUri, outputPath!);
    }
    if (compilerOutput != null) {
      fileSystem!.file(compilerOutput!.outputFilename).createSync(recursive: true);
    }
    return compilerOutput;
  }

  @override
  void accept() {}

  @override
  void reset() {}

  @override
  Future<Object> shutdown() async {
    didShutdown = true;
    final Exception? error = shutdownError;
    if (error != null) {
      throw error;
    }
    return Object();
  }
}
