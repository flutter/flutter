// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/async_guard.dart';
import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:package_config/package_config.dart';
import 'package:test/fake.dart';

import '../src/common.dart';
import '../src/fake_process_manager.dart';
import '../src/fakes.dart';

void main() {
  late ResidentCompiler generator;
  late ResidentCompiler generatorWithScheme;
  late ResidentCompiler generatorWithPlatformDillAndLibrariesSpec;
  late MemoryIOSink frontendServerStdIn;
  late BufferLogger testLogger;
  late StdoutHandler generatorStdoutHandler;
  late StdoutHandler generatorWithSchemeStdoutHandler;
  late FakeProcessManager fakeProcessManager;

  const expectedCachePath = 'build/98469b79d3a7ca103e61af5819c93b8c.cache.dill.track.dill';

  const frontendServerCommand = <String>[
    'Artifact.engineDartAotRuntime',
    'Artifact.frontendServerSnapshotForEngineDartSdk',
    '--sdk-root',
    'sdkroot/',
    '--incremental',
    '--target=flutter',
    '--experimental-emit-debug-metadata',
    '--output-dill',
    '/build/',
    '--packages',
    '.dart_tool/package_config.json',
    '-Ddart.vm.profile=false',
    '-Ddart.vm.product=false',
    '--enable-asserts',
    '--track-creation-locations',
  ];

  setUp(() {
    testLogger = BufferLogger.test();
    frontendServerStdIn = MemoryIOSink();

    fakeProcessManager = FakeProcessManager.empty();
    generatorStdoutHandler = StdoutHandler(logger: testLogger, fileSystem: MemoryFileSystem.test());
    generatorWithSchemeStdoutHandler = StdoutHandler(
      logger: testLogger,
      fileSystem: MemoryFileSystem.test(),
    );
    generator = DefaultResidentCompiler(
      'sdkroot',
      buildInfo: BuildInfo.debug,
      logger: testLogger,
      processManager: fakeProcessManager,
      artifacts: Artifacts.test(),
      platform: FakePlatform(),
      fileSystem: MemoryFileSystem.test(),
      stdoutHandler: generatorStdoutHandler,
      shutdownHooks: FakeShutdownHooks(),
      config: Config.test(),
    );
    generatorWithScheme = DefaultResidentCompiler(
      'sdkroot',
      buildInfo: BuildInfo.debug.copyWith(
        fileSystemRoots: <String>['/foo/bar/fizz'],
        fileSystemScheme: 'scheme',
      ),
      logger: testLogger,
      processManager: fakeProcessManager,
      artifacts: Artifacts.test(),
      platform: FakePlatform(),
      fileSystem: MemoryFileSystem.test(),
      stdoutHandler: generatorWithSchemeStdoutHandler,
      shutdownHooks: FakeShutdownHooks(),
      config: Config.test(),
    );
    generatorWithPlatformDillAndLibrariesSpec = DefaultResidentCompiler(
      'sdkroot',
      buildInfo: BuildInfo.debug,
      logger: testLogger,
      processManager: fakeProcessManager,
      artifacts: Artifacts.test(),
      platform: FakePlatform(),
      fileSystem: MemoryFileSystem.test(),
      stdoutHandler: generatorStdoutHandler,
      platformDill: '/foo/platform.dill',
      librariesSpec: '/bar/libraries.json',
      shutdownHooks: FakeShutdownHooks(),
      config: Config.test(),
    );
  });

  test('incremental compile single dart compile', () async {
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
      ),
    );

    final CompilerOutput? output = await generator.recompile(
      Uri.parse('/path/to/main.dart'),
      null /* invalidatedFiles */,
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile /path/to/main.dart\n');
    expect(testLogger.errorText, equals('line1\nline2\n'));
    expect(output?.outputFilename, equals('/path/to/main.dart.dill'));
    expect(fakeProcessManager, hasNoRemainingExpectations);
  });

  test('incremental compile exits the tool with cache deletion advice when dartaotruntime cannot run', () async {
    // Regression test for https://github.com/flutter/flutter/issues/193518.
    final fileSystem = MemoryFileSystem.test();
    final generatorWithMissingRuntime = DefaultResidentCompiler(
      'sdkroot',
      buildInfo: BuildInfo.debug,
      logger: testLogger,
      processManager: fakeProcessManager..excludedExecutables.add('Artifact.engineDartAotRuntime'),
      artifacts: FakeArtifacts(fileSystem: fileSystem, sdkPath: '/bin/cache/dart-sdk'),
      platform: FakePlatform(),
      fileSystem: fileSystem,
      stdoutHandler: generatorStdoutHandler,
      shutdownHooks: FakeShutdownHooks(),
      config: Config.test(),
    );

    await expectLater(
      asyncGuard(
        () => generatorWithMissingRuntime.recompile(
          Uri.parse('/path/to/main.dart'),
          null,
          outputPath: '/build/',
          packageConfig: PackageConfig.empty,
          fs: fileSystem,
          projectRootPath: '',
        ),
      ),
      throwsToolExit(
        message:
            'Unable to find dartaotruntime binary at Artifact.engineDartAotRuntime.\n'
            'The Dart SDK cache appears to be incomplete or corrupted (often caused '
            'by antivirus software quarantining files).\n'
            'Please delete /bin/cache and re-run your command '
            'to re-download the Dart SDK. '
            'If this issue persists, add your Flutter SDK directory to your antivirus exclusions.',
      ),
    );
    expect(fakeProcessManager, hasNoRemainingExpectations);
  });

  test('incremental compile runs the frontend server from source with the Dart binary '
      'when frontendServerStarterPath is provided', () async {
    // The starter script is run with dart, so dartaotruntime is not required.
    fakeProcessManager.excludedExecutables.add('Artifact.engineDartAotRuntime');
    fakeProcessManager.addCommand(
      FakeCommand(
        command: <String>[
          'Artifact.engineDartBinary',
          '/path/to/frontend_server_starter.dart',
          ...frontendServerCommand.skip(2),
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
      ),
    );
    final generatorWithStarter = DefaultResidentCompiler(
      'sdkroot',
      buildInfo: const BuildInfo(
        BuildMode.debug,
        null,
        trackWidgetCreation: true,
        treeShakeIcons: false,
        packageConfigPath: '.dart_tool/package_config.json',
        frontendServerStarterPath: '/path/to/frontend_server_starter.dart',
      ),
      logger: testLogger,
      processManager: fakeProcessManager,
      artifacts: Artifacts.test(),
      platform: FakePlatform(),
      fileSystem: MemoryFileSystem.test(),
      stdoutHandler: generatorStdoutHandler,
      shutdownHooks: FakeShutdownHooks(),
      config: Config.test(),
    );

    final CompilerOutput? output = await generatorWithStarter.recompile(
      Uri.parse('/path/to/main.dart'),
      null,
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem.test(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile /path/to/main.dart\n');
    expect(output?.outputFilename, equals('/path/to/main.dart.dill'));
    expect(fakeProcessManager, hasNoRemainingExpectations);
  });

  test('incremental compile sends correct package URI for pub workspace member package located under root lib/', () async {
    final packageConfig = PackageConfig(<Package>[
      Package(
        'root',
        Uri.parse('file:///workspace/'),
        packageUriRoot: Uri.parse('file:///workspace/lib/'),
      ),
      Package(
        'member',
        Uri.parse('file:///workspace/lib/member/'),
        packageUriRoot: Uri.parse('file:///workspace/lib/member/lib/'),
      ),
    ]);

    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
      ),
    );

    await generator.recompile(
      Uri.parse('file:///workspace/lib/main.dart'),
      null,
      outputPath: '/build/',
      packageConfig: packageConfig,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile package:root/main.dart\n');

    await _accept(generator, frontendServerStdIn, '');
    await _reject(generatorStdoutHandler, generator, frontendServerStdIn, '', '');

    await _recompile(
      generatorStdoutHandler,
      generator,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
      mainUri: Uri.parse('file:///workspace/lib/main.dart'),
      expectedMainUri: 'package:root/main.dart',
      updatedUris: <Uri>[Uri.parse('file:///workspace/lib/member/lib/foo.dart')],
      expectedUpdatedUris: <String>['package:member/foo.dart'],
      packageConfig: packageConfig,
    );
  });

  test('incremental compile single dart compile with filesystem scheme', () async {
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--filesystem-root',
          '/foo/bar/fizz',
          '--filesystem-scheme',
          'scheme',
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
      ),
    );

    final CompilerOutput? output = await generatorWithScheme.recompile(
      Uri.parse('file:///foo/bar/fizz/main.dart'),
      null /* invalidatedFiles */,
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile scheme:///main.dart\n');
    expect(testLogger.errorText, equals('line1\nline2\n'));
    expect(output?.outputFilename, equals('/path/to/main.dart.dill'));
    expect(fakeProcessManager, hasNoRemainingExpectations);
  });

  test('DDC compile forwards compiler diagnostics to stderr', () async {
    final ddcGenerator = DefaultResidentCompiler(
      'sdkroot',
      buildInfo: BuildInfo.debug,
      logger: testLogger,
      processManager: fakeProcessManager,
      artifacts: Artifacts.test(),
      platform: FakePlatform(),
      fileSystem: MemoryFileSystem.test(),
      shutdownHooks: FakeShutdownHooks(),
      config: Config.test(),
      targetModel: TargetModel.dartdevc,
    );
    const webDartRuntime = 'Artifact.engineDartAotRuntime.TargetPlatform.web_javascript';
    const webFrontendServer =
        'Artifact.frontendServerSnapshotForEngineDartSdk'
        '.TargetPlatform.web_javascript';
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          webDartRuntime,
          webFrontendServer,
          '--sdk-root',
          'sdkroot/',
          '--incremental',
          '--target=dartdevc',
          '--experimental-emit-debug-metadata',
          '--output-dill',
          '/build/',
          '--packages',
          '.dart_tool/package_config.json',
          '-Ddart.vm.profile=false',
          '-Ddart.vm.product=false',
          '--enable-asserts',
          '--track-creation-locations',
          '--initialize-from-dill',
          'build/471e67e273aac2e3e05542afef95ef7f.cache.dill.track.dill',
          '--verbosity=error',
        ],
        stdout: 'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 2',
        stderr: 'compiler stderr',
        stdin: frontendServerStdIn,
      ),
    );

    await ddcGenerator.recompile(
      Uri.parse('/path/to/main.dart'),
      null /* invalidatedFiles */,
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );

    expect(testLogger.statusText, isEmpty);
    // The stdout and stderr streams are read independently, so their relative
    // order is not guaranteed.
    expect(testLogger.errorText, contains('line1\nline2\n'));
    expect(testLogger.errorText, contains('compiler stderr\n'));
    expect(fakeProcessManager, hasNoRemainingExpectations);
  });

  test('incremental compile single dart compile abnormally terminates', () async {
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdin: frontendServerStdIn,
      ),
    );

    expect(
      asyncGuard(
        () => generator.recompile(
          Uri.parse('/path/to/main.dart'),
          null,
          /* invalidatedFiles */
          outputPath: '/build/',
          packageConfig: PackageConfig.empty,
          fs: MemoryFileSystem(),
          projectRootPath: '',
        ),
      ),
      throwsToolExit(),
    );
  });

  test('incremental compile single dart compile abnormally terminates via exitCode', () async {
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdin: frontendServerStdIn,
        exitCode: 1,
      ),
    );

    expect(
      asyncGuard(
        () => generator.recompile(
          Uri.parse('/path/to/main.dart'),
          null,
          /* invalidatedFiles */
          outputPath: '/build/',
          packageConfig: PackageConfig.empty,
          fs: MemoryFileSystem(),
          projectRootPath: '',
        ),
      ),
      throwsToolExit(message: 'The Dart compiler exited unexpectedly.'),
    );
  });

  // Regression test for https://github.com/flutter/flutter/issues/197236.
  for (final nativeAssetsYaml in <Uri?>[null, Uri.parse('file:///build/native_assets.yaml')]) {
    test('incremental compile does not crash when writing to the stdin of an exited frontend server'
        '${nativeAssetsYaml != null ? ' with native assets' : ''}', () async {
      // Collect every uncaught error, not only the first one. The stdin sink
      // is created in this zone so that its write errors are reported here.
      final errors = <Object>[];
      final compileDone = Completer<void>();
      unawaited(
        runZonedGuarded(() async {
          fakeProcessManager.addCommand(
            FakeCommand(
              command: <String>[
                ...frontendServerCommand,
                '--initialize-from-dill',
                expectedCachePath,
                if (nativeAssetsYaml != null) ...<String>[
                  '--native-assets',
                  nativeAssetsYaml.toString(),
                ],
                '--verbosity=error',
              ],
              stdin: IOSink(ClosedStdinController()),
              exitCode: 1,
            ),
          );
          try {
            await generator.recompile(
              Uri.parse('/path/to/main.dart'),
              null,
              /* invalidatedFiles */
              outputPath: '/build/',
              packageConfig: PackageConfig.empty,
              fs: MemoryFileSystem.test(),
              projectRootPath: '',
              nativeAssetsYaml: nativeAssetsYaml,
            );
          } finally {
            compileDone.complete();
          }
        }, (Object error, StackTrace stackTrace) => errors.add(error)),
      );
      await compileDone.future;
      await pumpEventQueue();

      expect(errors, isNot(contains(isA<SocketException>())));
      expect(errors, isNot(contains(isA<StateError>())));
      expect(
        errors,
        contains(
          isA<ToolExit>().having(
            (ToolExit e) => e.message,
            'message',
            'The Dart compiler exited unexpectedly.',
          ),
        ),
      );
      // Only the first write is attempted, and it is not logged as sent.
      expect(
        'Failed to write to the frontend server: SocketException'.allMatches(testLogger.traceText),
        hasLength(1),
      );
      expect(testLogger.traceText, isNot(contains('<- native-assets')));
      expect(testLogger.traceText, isNot(contains('<- compile')));
      expect(fakeProcessManager, hasNoRemainingExpectations);
    });
  }

  // Follow-up to https://github.com/flutter/flutter/pull/197454.
  test('resident compiler does not crash when stdin breaks after startup', () async {
    final errors = <Object>[];
    final exitCompleter = Completer<void>();
    final writesDone = Completer<void>();
    final stdinController = _SwitchableStdinController();
    unawaited(
      runZonedGuarded(() async {
        fakeProcessManager.addCommand(
          FakeCommand(
            command: const <String>[
              ...frontendServerCommand,
              '--initialize-from-dill',
              expectedCachePath,
              '--verbosity=error',
            ],
            stdout: 'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0',
            stdin: IOSink(stdinController),
            exitCode: 1,
            completer: exitCompleter,
          ),
        );
        try {
          await generator.recompile(
            Uri.parse('/path/to/main.dart'),
            null,
            outputPath: '/build/',
            packageConfig: PackageConfig.empty,
            fs: MemoryFileSystem.test(),
            projectRootPath: '',
          );
          testLogger.clear();
          stdinController.fail = true;
          generator.accept();
          unawaited(
            generator.recompile(
              Uri.parse('/path/to/main.dart'),
              <Uri>[Uri.parse('/path/to/main.dart')],
              outputPath: '/build/',
              packageConfig: PackageConfig.empty,
              fs: MemoryFileSystem.test(),
              projectRootPath: '',
            ),
          );
        } finally {
          writesDone.complete();
        }
      }, (Object error, StackTrace stackTrace) => errors.add(error)),
    );
    await writesDone.future;
    await pumpEventQueue();

    expect(errors, isEmpty);
    expect(
      'Failed to write to the frontend server: SocketException'.allMatches(testLogger.traceText),
      hasLength(1),
    );

    exitCompleter.complete();
    await pumpEventQueue();
    expect(
      errors,
      contains(
        isA<ToolExit>().having(
          (ToolExit e) => e.message,
          'message',
          'The Dart compiler exited unexpectedly.',
        ),
      ),
    );
    expect(fakeProcessManager, hasNoRemainingExpectations);
  });

  test('incremental compile and recompile', () async {
    final completer = Completer<void>();
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline0\nline1\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
        completer: completer,
      ),
    );

    await generator.recompile(
      Uri.parse('/path/to/main.dart'),
      null,
      /* invalidatedFiles */
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      projectRootPath: '',
      fs: MemoryFileSystem(),
    );
    expect(frontendServerStdIn.getAndClear(), 'compile /path/to/main.dart\n');

    // No accept or reject commands should be issued until we
    // send recompile request.
    await _accept(generator, frontendServerStdIn, '');
    await _reject(generatorStdoutHandler, generator, frontendServerStdIn, '', '');

    await _recompile(
      generatorStdoutHandler,
      generator,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
    );

    await _accept(generator, frontendServerStdIn, r'^accept\n$');

    await _recompile(
      generatorStdoutHandler,
      generator,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
    );
    // No sources returned from reject command.
    await _reject(
      generatorStdoutHandler,
      generator,
      frontendServerStdIn,
      'result abc\nabc\n',
      r'^reject\n$',
    );
    completer.complete();
    expect(frontendServerStdIn.getAndClear(), isEmpty);
    expect(
      testLogger.errorText,
      equals(
        'line0\nline1\n'
        'line1\nline2\n'
        'line1\nline2\n',
      ),
    );
  });

  test('incremental compile and recompile with filesystem scheme', () async {
    final completer = Completer<void>();
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--filesystem-root',
          '/foo/bar/fizz',
          '--filesystem-scheme',
          'scheme',
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline0\nline1\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
        completer: completer,
      ),
    );
    await generatorWithScheme.recompile(
      Uri.parse('file:///foo/bar/fizz/main.dart'),
      null,
      /* invalidatedFiles */
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile scheme:///main.dart\n');

    // No accept or reject commands should be issued until we
    // send recompile request.
    await _accept(generatorWithScheme, frontendServerStdIn, '');
    await _reject(
      generatorWithSchemeStdoutHandler,
      generatorWithScheme,
      frontendServerStdIn,
      '',
      '',
    );

    await _recompile(
      generatorWithSchemeStdoutHandler,
      generatorWithScheme,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
      mainUri: Uri.parse('file:///foo/bar/fizz/main.dart'),
      expectedMainUri: 'scheme:///main.dart',
    );

    await _accept(generatorWithScheme, frontendServerStdIn, r'^accept\n$');

    await _recompile(
      generatorWithSchemeStdoutHandler,
      generatorWithScheme,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
      mainUri: Uri.parse('file:///foo/bar/fizz/main.dart'),
      expectedMainUri: 'scheme:///main.dart',
    );
    // No sources returned from reject command.
    await _reject(
      generatorWithSchemeStdoutHandler,
      generatorWithScheme,
      frontendServerStdIn,
      'result abc\nabc\n',
      r'^reject\n$',
    );
    completer.complete();
    expect(frontendServerStdIn.getAndClear(), isEmpty);
    expect(
      testLogger.errorText,
      equals(
        'line0\nline1\n'
        'line1\nline2\n'
        'line1\nline2\n',
      ),
    );
  });

  test('incremental compile and recompile non-entrypoint file with filesystem scheme', () async {
    final Uri mainUri = Uri.parse('file:///foo/bar/fizz/main.dart');
    const expectedMainUri = 'scheme:///main.dart';
    final updatedUris = <Uri>[mainUri, Uri.parse('file:///foo/bar/fizz/other.dart')];
    const expectedUpdatedUris = <String>[expectedMainUri, 'scheme:///other.dart'];

    final completer = Completer<void>();
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--filesystem-root',
          '/foo/bar/fizz',
          '--filesystem-scheme',
          'scheme',
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline0\nline1\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
        completer: completer,
      ),
    );
    await generatorWithScheme.recompile(
      Uri.parse('file:///foo/bar/fizz/main.dart'),
      null,
      /* invalidatedFiles */
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile scheme:///main.dart\n');

    // No accept or reject commands should be issued until we
    // send recompile request.
    await _accept(generatorWithScheme, frontendServerStdIn, '');
    await _reject(
      generatorWithSchemeStdoutHandler,
      generatorWithScheme,
      frontendServerStdIn,
      '',
      '',
    );

    await _recompile(
      generatorWithSchemeStdoutHandler,
      generatorWithScheme,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
      mainUri: mainUri,
      expectedMainUri: expectedMainUri,
      updatedUris: updatedUris,
      expectedUpdatedUris: expectedUpdatedUris,
    );

    await _accept(generatorWithScheme, frontendServerStdIn, r'^accept\n$');

    await _recompile(
      generatorWithSchemeStdoutHandler,
      generatorWithScheme,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
      mainUri: mainUri,
      expectedMainUri: expectedMainUri,
      updatedUris: updatedUris,
      expectedUpdatedUris: expectedUpdatedUris,
    );
    // No sources returned from reject command.
    await _reject(
      generatorWithSchemeStdoutHandler,
      generatorWithScheme,
      frontendServerStdIn,
      'result abc\nabc\n',
      r'^reject\n$',
    );
    completer.complete();
    expect(frontendServerStdIn.getAndClear(), isEmpty);
    expect(
      testLogger.errorText,
      equals(
        'line0\nline1\n'
        'line1\nline2\n'
        'line1\nline2\n',
      ),
    );
  });

  test('incremental compile can suppress errors', () async {
    final completer = Completer<void>();
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline0\nline1\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
        completer: completer,
      ),
    );

    await generator.recompile(
      Uri.parse('/path/to/main.dart'),
      <Uri>[],
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile /path/to/main.dart\n');

    await _recompile(
      generatorStdoutHandler,
      generator,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
    );

    await _accept(generator, frontendServerStdIn, r'^accept\n$');

    await _recompile(
      generatorStdoutHandler,
      generator,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
      suppressErrors: true,
    );

    completer.complete();
    expect(frontendServerStdIn.getAndClear(), isEmpty);

    // Compiler message is not printed with suppressErrors: true above.
    expect(testLogger.errorText, isNot(equals('line1\nline2\n')));
    expect(testLogger.traceText, contains('line1\nline2\n'));
  });

  test('incremental compile and recompile twice', () async {
    final completer = Completer<void>();
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--initialize-from-dill',
          expectedCachePath,
          '--verbosity=error',
        ],
        stdout: 'result abc\nline0\nline1\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
        completer: completer,
      ),
    );
    await generator.recompile(
      Uri.parse('/path/to/main.dart'),
      null /* invalidatedFiles */,
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile /path/to/main.dart\n');

    await _recompile(
      generatorStdoutHandler,
      generator,
      frontendServerStdIn,
      'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0\n',
    );
    await _recompile(
      generatorStdoutHandler,
      generator,
      frontendServerStdIn,
      'result abc\nline2\nline3\nabc\nabc /path/to/main.dart.dill 0\n',
    );

    completer.complete();
    expect(frontendServerStdIn.getAndClear(), isEmpty);
    expect(
      testLogger.errorText,
      equals(
        'line0\nline1\n'
        'line1\nline2\n'
        'line2\nline3\n',
      ),
    );
  });

  test('incremental compile with dartPluginRegistrant', () async {
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--filesystem-root',
          '/foo/bar/fizz',
          '--filesystem-scheme',
          'scheme',
          '--initialize-from-dill',
          expectedCachePath,
          '--source',
          'some/dir/plugin_registrant.dart',
          '--source',
          'package:flutter/src/dart_plugin_registrant.dart',
          '-Dflutter.dart_plugin_registrant=some/dir/plugin_registrant.dart',
          '--verbosity=error',
        ],
        stdout: 'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
      ),
    );

    final fs = MemoryFileSystem();
    final File dartPluginRegistrant = fs.file('some/dir/plugin_registrant.dart')
      ..createSync(recursive: true);
    final CompilerOutput? output = await generatorWithScheme.recompile(
      Uri.parse('file:///foo/bar/fizz/main.dart'),
      null /* invalidatedFiles */,
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: fs,
      projectRootPath: '',
      checkDartPluginRegistry: true,
      dartPluginRegistrant: dartPluginRegistrant,
    );
    expect(frontendServerStdIn.getAndClear(), 'compile scheme:///main.dart\n');
    expect(testLogger.errorText, equals('line1\nline2\n'));
    expect(output?.outputFilename, equals('/path/to/main.dart.dill'));
    expect(fakeProcessManager, hasNoRemainingExpectations);
  });

  test('compile does not pass libraries-spec when using a platform dill', () async {
    fakeProcessManager.addCommand(
      FakeCommand(
        command: const <String>[
          ...frontendServerCommand,
          '--initialize-from-dill',
          expectedCachePath,
          '--platform',
          '/foo/platform.dill',
          '--verbosity=error',
        ],
        stdout: 'result abc\nline1\nline2\nabc\nabc /path/to/main.dart.dill 0',
        stdin: frontendServerStdIn,
      ),
    );

    final CompilerOutput? output = await generatorWithPlatformDillAndLibrariesSpec.recompile(
      Uri.parse('/path/to/main.dart'),
      null /* invalidatedFiles */,
      outputPath: '/build/',
      packageConfig: PackageConfig.empty,
      fs: MemoryFileSystem(),
      projectRootPath: '',
    );
    expect(frontendServerStdIn.getAndClear(), 'compile /path/to/main.dart\n');
    expect(testLogger.errorText, equals('line1\nline2\n'));
    expect(output?.outputFilename, equals('/path/to/main.dart.dill'));
    expect(fakeProcessManager, hasNoRemainingExpectations);
  });
}

Future<void> _recompile(
  StdoutHandler stdoutHandler,
  ResidentCompiler generator,
  MemoryIOSink frontendServerStdIn,
  String mockCompilerOutput, {
  bool suppressErrors = false,
  Uri? mainUri,
  String expectedMainUri = '/path/to/main.dart',
  List<Uri>? updatedUris,
  List<String>? expectedUpdatedUris,
  PackageConfig? packageConfig,
}) async {
  mainUri ??= Uri.parse('/path/to/main.dart');
  updatedUris ??= <Uri>[mainUri];
  expectedUpdatedUris ??= <String>[expectedMainUri];

  final Future<CompilerOutput?> recompileFuture = generator.recompile(
    mainUri,
    updatedUris,
    outputPath: '/build/',
    packageConfig: packageConfig ?? PackageConfig.empty,
    suppressErrors: suppressErrors,
    fs: MemoryFileSystem(),
    projectRootPath: '',
  );

  // Put content into the output stream after generator.recompile gets
  // going few lines below, resets completer.
  scheduleMicrotask(() {
    LineSplitter.split(mockCompilerOutput).forEach(stdoutHandler.handler);
  });
  final CompilerOutput? output = await recompileFuture;
  expect(output?.outputFilename, equals('/path/to/main.dart.dill'));
  final String commands = frontendServerStdIn.getAndClear();
  final whitespace = RegExp(r'\s+');
  final List<String> parts = commands.split(whitespace);

  // Test that uuid matches at beginning and end.
  expect(parts[2], equals(parts[3 + updatedUris.length]));
  expect(parts[1], equals(expectedMainUri));
  for (var i = 0; i < expectedUpdatedUris.length; i++) {
    expect(parts[3 + i], equals(expectedUpdatedUris[i]));
  }
}

Future<void> _accept(
  ResidentCompiler generator,
  MemoryIOSink frontendServerStdIn,
  String expected,
) async {
  generator.accept();
  final String commands = frontendServerStdIn.getAndClear();
  final re = RegExp(expected);
  expect(commands, matches(re));
}

Future<void> _reject(
  StdoutHandler stdoutHandler,
  ResidentCompiler generator,
  MemoryIOSink frontendServerStdIn,
  String mockCompilerOutput,
  String expected,
) async {
  // Put content into the output stream after generator.recompile gets
  // going few lines below, resets completer.
  final Future<CompilerOutput?> rejectFuture = generator.reject();
  scheduleMicrotask(() {
    LineSplitter.split(mockCompilerOutput).forEach(stdoutHandler.handler);
  });
  final CompilerOutput? output = await rejectFuture;
  expect(output, isNull);

  final String commands = frontendServerStdIn.getAndClear();
  final re = RegExp(expected);
  expect(commands, matches(re));
}

class _SwitchableStdinController extends Fake implements StreamSink<List<int>> {
  final _closed = ClosedStdinController();
  bool fail = false;

  @override
  Future<Object?> addStream(Stream<List<int>> stream) =>
      fail ? _closed.addStream(stream) : stream.drain<void>();

  @override
  Future<Object?> close() async => null;
}
