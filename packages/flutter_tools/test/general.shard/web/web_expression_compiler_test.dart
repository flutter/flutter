// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:typed_data';

import 'package:dwds/dwds.dart';
import 'package:flutter_tools/src/compile.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/isolated/web_expression_compiler.dart';
import 'package:test/fake.dart';

import '../../src/common.dart';

void main() {
  test('WebExpressionCompiler handles successful expression compilation', () async {
    final ResidentCompiler residentCompiler = FakeResidentCompiler(
      CompilerOutput(
        'compilerOutput',
        0,
        const <Uri>[],
        expressionData: Uint8List.fromList(utf8.encode('a')),
      ),
    );
    final ExpressionCompiler expressionCompiler = WebExpressionCompiler(residentCompiler);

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
    final ResidentCompiler residentCompiler = FakeResidentCompiler(
      CompilerOutput(
        'compilerOutput',
        1,
        const <Uri>[],
        expressionData: Uint8List.fromList(utf8.encode('Error: a')),
      ),
    );
    final ExpressionCompiler expressionCompiler = WebExpressionCompiler(residentCompiler);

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
    final ExpressionCompiler expressionCompiler = WebExpressionCompiler(residentCompiler);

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

  test('WebExpressionCompiler handles missing expressionData as internal error', () async {
    final ResidentCompiler residentCompiler = FakeResidentCompiler(
      const CompilerOutput('compilerOutput', 0, <Uri>[]),
    );
    final ExpressionCompiler expressionCompiler = WebExpressionCompiler(residentCompiler);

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
