// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'asset.dart' show FlutterHookResult;
import 'base/logger.dart' show Logger;
import 'build_info.dart' show TargetPlatform;
import 'build_system/build_system.dart' show Environment;
import 'context/context_core.dart';

/// Interface for running build and link hooks during a Flutter build/run/test
/// without requiring `isolated/` imports.
abstract interface class FlutterHookRunner {
  Future<FlutterHookResult> runHooks({
    required TargetPlatform targetPlatform,
    required Environment environment,
    Logger? logger,
  });
}

/// Provides access to [FlutterHookRunner].
abstract interface class FlutterHookRunnerProvider {
  FlutterHookRunner? get flutterHookRunner;
}

/// Convenience getter for [FlutterHookRunner] on [HasContext] classes.
extension FlutterHookRunnerContextGetter on HasContext<FlutterHookRunnerProvider> {
  FlutterHookRunner? get flutterHookRunner => context.flutterHookRunner;
}
