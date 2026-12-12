// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:test_api/backend.dart' show Compiler, Runtime, SuitePlatform;
import 'package:test_api/src/backend/operating_system.dart' // ignore: implementation_imports
    show OperatingSystem;
import 'package:test_core/src/executable.dart' as test; // ignore: implementation_imports
import 'package:test_core/src/platform.dart' // ignore: implementation_imports
    as hack
    show registerPlatformPlugin;
import 'package:test_core/src/platform.dart'; // ignore: implementation_imports
import 'package:test_core/src/runner/parse_metadata.dart'; // ignore: implementation_imports

import '../base/file_system.dart';
import '../base/platform.dart';

export 'package:test_api/backend.dart' show Compiler, Runtime, SuitePlatform;
export 'package:test_core/src/platform.dart' show PlatformPlugin;

/// Builds the [SuitePlatform] used to evaluate `@TestOn` selectors for a web
/// test run from the injected host [platform].
SuitePlatform webSuitePlatform(
  Runtime runtime, {
  required Platform platform,
  required bool useWasm,
}) {
  return SuitePlatform(
    runtime,
    compiler: useWasm && runtime.supportedCompilers.contains(Compiler.dart2wasm)
        ? Compiler.dart2wasm
        : runtime.defaultCompiler,
    os: OperatingSystem.findByIoName(platform.operatingSystem),
    inGoogle: platform.version.contains('(google3)'),
  );
}

/// Returns whether the `@TestOn` selector in [testFile] matches [suitePlatform].
///
/// Used before `WebTestCompiler` compiles all test files into a single web
/// entrypoint so VM-only test suites (for example `@TestOn('!browser')` suites
/// using 64-bit integer literals or host-only imports) are excluded from web
/// compilation while `package:test` still evaluates `@TestOn` and excludes
/// non-matching suites.
bool matchesWebSuitePlatform(File testFile, SuitePlatform suitePlatform) {
  if (!testFile.existsSync()) {
    return true;
  }
  try {
    final String contents = testFile.readAsStringSync();
    if (!contents.contains('TestOn')) {
      return true;
    }
    return parseMetadata(testFile.path, contents, <String>{
      suitePlatform.runtime.identifier,
    }).testOn.evaluate(suitePlatform);
  } on Object {
    // Defer syntax or metadata errors to package:test's Loader so they are
    // reported as standard LoadExceptions.
    return true;
  }
}

abstract class TestWrapper {
  const factory TestWrapper() = _DefaultTestWrapper;

  Future<void> main(List<String> args);
  void registerPlatformPlugin(
    Iterable<Runtime> runtimes,
    FutureOr<PlatformPlugin> Function() platforms,
  );
}

class _DefaultTestWrapper implements TestWrapper {
  const _DefaultTestWrapper();

  @override
  Future<void> main(List<String> args) async {
    await test.main(args);
  }

  @override
  void registerPlatformPlugin(
    Iterable<Runtime> runtimes,
    FutureOr<PlatformPlugin> Function() platforms,
  ) {
    hack.registerPlatformPlugin(runtimes, platforms);
  }
}
