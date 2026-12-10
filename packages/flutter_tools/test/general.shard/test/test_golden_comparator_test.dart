// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/error_handling_io.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/test/test_compiler.dart';
import 'package:flutter_tools/src/test/test_golden_comparator.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

void main() {
  final testUri1 = Uri(scheme: 'file', path: 'test_file_1');
  final testUri2 = Uri(scheme: 'file', path: 'test_file_2');
  final goldenKey1 = Uri(path: 'golden_key_1');
  final goldenKey2 = Uri(path: 'golden_key_2');
  final imageBytes = Uint8List.fromList(<int>[1, 2, 3, 4, 5]);

  late FileSystem fileSystem;
  late BufferLogger logger;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
    logger = BufferLogger.test();
  });

  FakeCommand fakeFluterTester(
    String pathToBinTool, {
    required String stdout,
    required Uri mainUri,
    Map<String, String>? environment,
    Completer<void>? waitUntil,
  }) {
    return FakeCommand(
      command: <String>[
        pathToBinTool,
        '--disable-vm-service',
        '--non-interactive',
        'path_to_compiler_output.dill',
      ],
      stdout: stdout,
      environment: environment,
      completer: waitUntil,
    );
  }

  test('should succeed when a golden-file comparison matched', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: true),
            mainUri: testUri1,
          ),
        ]),
      ),
    );

    final TestGoldenComparison result = await comparator.compare(testUri1, imageBytes, goldenKey1);
    expect(result, const TestGoldenComparisonDone(matched: true));
  });

  test('should succeed when a golden-file comparison does not match', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: false),
            mainUri: testUri1,
          ),
        ]),
      ),
    );

    final TestGoldenComparison result = await comparator.compare(testUri1, imageBytes, goldenKey1);
    expect(result, const TestGoldenComparisonDone(matched: false));
  });

  test('should return an error when a golden-file comparison errors', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: false, message: 'Did a bad'),
            mainUri: testUri1,
          ),
        ]),
      ),
    );

    final TestGoldenComparison result = await comparator.compare(testUri1, imageBytes, goldenKey1);
    expect(result, const TestGoldenComparisonError(error: 'Did a bad'));
  });

  test('should succeed when a golden-file update completes', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: true),
            mainUri: testUri1,
          ),
        ]),
      ),
    );

    final TestGoldenUpdate result = await comparator.update(testUri1, imageBytes, goldenKey1);
    expect(result, const TestGoldenUpdateDone());
  });

  test('should error when a golden-file update errors', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: false, message: 'Did a bad'),
            mainUri: testUri1,
          ),
        ]),
      ),
    );

    final TestGoldenUpdate result = await comparator.update(testUri1, imageBytes, goldenKey1);
    expect(result, const TestGoldenUpdateError(error: 'Did a bad'));
  });

  test('provides environment variables to the process', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: true),
            environment: <String, String>{'THE_ANSWER': '42'},
            mainUri: testUri1,
          ),
        ]),
      ),
      environment: <String, String>{'THE_ANSWER': '42'},
    );

    final TestGoldenUpdate result = await comparator.update(testUri1, imageBytes, goldenKey1);
    expect(result, const TestGoldenUpdateDone());
  });

  test('reuses the process for the same test file', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: <String>[
              _encodeStdout(success: false, message: '1 Did a bad'),
              _encodeStdout(success: false, message: '2 Did a bad'),
            ].join('\n'),
            mainUri: testUri1,
          ),
        ]),
      ),
    );

    final TestGoldenComparison result1 = await comparator.compare(testUri1, imageBytes, goldenKey1);
    expect(result1, const TestGoldenComparisonError(error: '1 Did a bad'));

    final TestGoldenComparison result2 = await comparator.compare(testUri1, imageBytes, goldenKey2);
    expect(result2, const TestGoldenComparisonError(error: '2 Did a bad'));
  });

  test('does not reuse the process for different test file', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: false, message: '1 Did a bad'),
            mainUri: testUri1,
          ),
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: false, message: '2 Did a bad'),
            mainUri: testUri2,
          ),
        ]),
      ),
    );

    final TestGoldenComparison result1 = await comparator.compare(testUri1, imageBytes, goldenKey1);
    expect(result1, const TestGoldenComparisonError(error: '1 Did a bad'));

    final TestGoldenComparison result2 = await comparator.compare(testUri2, imageBytes, goldenKey2);
    expect(result2, const TestGoldenComparisonError(error: '2 Did a bad'));
  });

  test('deletes the temporary directory when closed', () async {
    final comparator = TestGoldenComparator(
      compilerFactory: _FakeTestCompiler.new,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.empty(),
      ),
    );

    expect(fileSystem.systemTempDirectory.listSync(recursive: true), isNotEmpty);
    await comparator.close();
    expect(fileSystem.systemTempDirectory.listSync(recursive: true), isEmpty);
  });

  test('disposes the test compiler when closed after a comparison', () async {
    final testCompiler = _FakeTestCompiler();
    final comparator = TestGoldenComparator(
      compilerFactory: () => testCompiler,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: true),
            mainUri: testUri1,
          ),
        ]),
      ),
    );

    await comparator.compare(testUri1, imageBytes, goldenKey1);
    expect(testCompiler.disposed, false);
    await comparator.close();
    expect(testCompiler.disposed, true);
  });

  test('does not instantiate the test compiler when closed without comparisons', () async {
    var factoryCalls = 0;
    final comparator = TestGoldenComparator(
      compilerFactory: () {
        factoryCalls++;
        return _FakeTestCompiler();
      },
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.empty(),
      ),
    );

    await comparator.close();
    expect(factoryCalls, 0);
  });

  test('tolerates pre-deleted temp directory during concurrent shutdown', () async {
    var factoryCalls = 0;
    final comparator = TestGoldenComparator(
      compilerFactory: () {
        factoryCalls++;
        return _FakeTestCompiler();
      },
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: fileSystem,
        logger: logger,
        processManager: FakeProcessManager.empty(),
      ),
    );

    // Simulate LocalFileSystem.dispose() deleting systemTempDirectory concurrently.
    for (final FileSystemEntity entity in fileSystem.systemTempDirectory.listSync()) {
      entity.deleteSync(recursive: true);
    }

    await comparator.close();
    expect(factoryCalls, 0);
  });

  test('disposes compiler and swallows Windows ErrorHandlingFileSystem temp dir deletion errors on close', () async {
    overrideWindowsRetryBackoffs = const <Duration>[];
    addTearDown(() => overrideWindowsRetryBackoffs = null);

    final delegateFs = MemoryFileSystem.test(
      style: FileSystemStyle.windows,
      opHandle: (String context, FileSystemOp operation) {
        if (operation == FileSystemOp.delete && context.contains('flutter_web_platform.')) {
          throw FileSystemException(
            'Sharing violation',
            context,
            const OSError('Sharing violation', kSystemCodeSharingViolation),
          );
        }
      },
    );
    final windowsFs = ErrorHandlingFileSystem(
      delegate: delegateFs,
      platform: FakePlatform(operatingSystem: 'windows'),
    );
    final testCompiler = _FakeTestCompiler();
    final windowsTestUri = Uri.file(r'C:\test_file_1', windows: true);
    final comparator = TestGoldenComparator(
      compilerFactory: () => testCompiler,
      flutterTesterBinPath: 'flutter_tester',
      toolContext: FakeToolContext(
        fs: windowsFs,
        logger: logger,
        processManager: FakeProcessManager.list(<FakeCommand>[
          fakeFluterTester(
            'flutter_tester',
            stdout: _encodeStdout(success: true),
            mainUri: windowsTestUri,
          ),
        ]),
      ),
    );

    await comparator.compare(windowsTestUri, imageBytes, goldenKey1);
    await comparator.close();

    expect(testCompiler.disposed, isTrue);
    expect(logger.traceText, contains('Failed to delete temporary golden comparator directory'));
  });
}

String _encodeStdout({required bool success, String? message}) {
  return jsonEncode(<String, Object?>{'success': success, 'message': ?message});
}

final class _FakeTestCompiler extends Fake implements TestCompiler {
  bool disposed = false;

  @override
  Future<TestCompilerResult> compile(Uri mainDart) async {
    return TestCompilerComplete(outputPath: 'path_to_compiler_output.dill', mainUri: mainDart);
  }

  @override
  Future<void> dispose() async {
    disposed = true;
  }
}
