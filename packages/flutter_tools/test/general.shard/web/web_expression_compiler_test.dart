// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:dwds/dwds.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/isolated/web_expression_compiler.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';

void main() {
  late FileSystem fileSystem;

  setUp(() {
    fileSystem = MemoryFileSystem.test();
  });

  test('WebExpressionCompiler handles successful expression compilation', () async {
    fileSystem.file('compilerOutput').writeAsStringSync('a');
    final ResidentCompiler residentCompiler = FakeResidentCompiler(
      const CompilerOutput('compilerOutput', 0, <Uri>[]),
    );
    final ExpressionCompiler expressionCompiler = WebExpressionCompiler(
      residentCompiler,
      fileSystem: fileSystem,
    );

    final ExpressionCompilationResult result = await expressionCompiler.compileExpressionToJs(
      '',
      '',
      '',
      1,
      1,
      <String, String>{},
      <String, String>{},
      '',
      '',
    );

    expectResult(result, false, 'a');
  });

  test('WebExpressionCompiler handles compilation error', () async {
    fileSystem.file('compilerOutput').writeAsStringSync('Error: a');
    final ResidentCompiler residentCompiler = FakeResidentCompiler(
      const CompilerOutput('compilerOutput', 1, <Uri>[]),
    );
    final ExpressionCompiler expressionCompiler = WebExpressionCompiler(
      residentCompiler,
      fileSystem: fileSystem,
    );

    final ExpressionCompilationResult result = await expressionCompiler.compileExpressionToJs(
      '',
      '',
      '',
      1,
      1,
      <String, String>{},
      <String, String>{},
      '',
      '',
    );

    expectResult(result, true, 'Error: a');
  });

  test('WebExpressionCompiler handles internal error', () async {
    final ResidentCompiler residentCompiler = FakeResidentCompiler(null);
    final ExpressionCompiler expressionCompiler = WebExpressionCompiler(
      residentCompiler,
      fileSystem: fileSystem,
    );

    final ExpressionCompilationResult result = await expressionCompiler.compileExpressionToJs(
      '',
      '',
      '',
      1,
      1,
      <String, String>{},
      <String, String>{},
      '',
      'a',
    );

    expectResult(result, true, "InternalError: frontend server failed to compile 'a'");
  });

  // Regression test for https://github.com/Dart-Code/Dart-Code/issues/6507.
  //
  // frontend_server reuses the same output file path across expression
  // compilations. When a second concurrent request runs, it can overwrite that
  // file before WebExpressionCompiler resumes from await. Verify that
  // WebExpressionCompiler decodes CompilerOutput.expressionData (which
  // StdoutHandler reads synchronously before advancing the request queue)
  // instead of re-reading the potentially overwritten file from disk.
  test('WebExpressionCompiler prefers expressionData over outputFilename', () async {
    fileSystem.file('compilerOutput').writeAsStringSync('overwritten by concurrent request');
    final ResidentCompiler residentCompiler = FakeResidentCompiler(
      CompilerOutput(
        'compilerOutput',
        0,
        const <Uri>[],
        expressionData: Uint8List.fromList(utf8.encode('a')),
      ),
    );
    final ExpressionCompiler expressionCompiler = WebExpressionCompiler(
      residentCompiler,
      fileSystem: fileSystem,
    );

    final ExpressionCompilationResult result = await expressionCompiler.compileExpressionToJs(
      '',
      '',
      '',
      1,
      1,
      <String, String>{},
      <String, String>{},
      '',
      '',
    );

    expectResult(result, false, 'a');
  });
}

void expectResult(ExpressionCompilationResult result, bool isError, String value) {
  expect(
    result,
    const TypeMatcher<ExpressionCompilationResult>()
        .having((ExpressionCompilationResult instance) => instance.isError, 'isError', isError)
        .having((ExpressionCompilationResult instance) => instance.result, 'result', value),
  );
}

class FakeResidentCompiler extends Fake implements ResidentCompiler {
  FakeResidentCompiler(this.output);

  final CompilerOutput? output;

  @override
  Future<CompilerOutput?> compileExpressionToJs(
    String libraryUri,
    String scriptUri,
    int line,
    int column,
    Map<String, String> jsModules,
    Map<String, String> jsFrameValues,
    String moduleName,
    String expression,
  ) async {
    return output;
  }
}
