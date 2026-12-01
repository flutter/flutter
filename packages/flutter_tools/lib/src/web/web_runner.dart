// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../artifacts.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/net.dart';
import '../base/platform.dart';
import '../base/time.dart';
import '../cache.dart';
import '../context/context_core.dart';
import '../devfs.dart';
import '../device.dart';
import '../hook_runner.dart';
import '../project.dart';
import '../resident_runner.dart';
import '../version.dart';
import 'compile.dart';

/// Dependencies required by the web asset server.
abstract interface class WebAssetServerContext
    implements
        ArtifactsProvider,
        CacheProvider,
        ConfigProvider,
        FileSystemProvider,
        FlutterVersionProvider,
        LoggerProvider,
        PlatformProvider {}

/// Dependencies required by web [DevFS] implementations.
abstract interface class WebDevFSContext implements DevFSContext, WebAssetServerContext {}

/// Dependencies required by [WebRunnerFactory.createWebRunner] and web
/// [ResidentRunner] implementations.
abstract interface class WebRunnerContext
    implements
        FlutterHookRunnerProvider,
        ResidentRunnerContext,
        SystemClockProvider,
        WebCompileContext,
        WebDevFSContext {}

// Hack to hide web imports for google3.
abstract class WebRunnerFactory {
  const WebRunnerFactory();

  /// Create a [ResidentRunner] for the web.
  ResidentRunner createWebRunner(
    FlutterDevice device, {
    required WebRunnerContext context,
    required DebuggingOptions debuggingOptions,
    required FlutterProject flutterProject,
    required bool stayResident,
    bool machine = false,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    String? target,
    UrlTunneller? urlTunneller,
  });
}

/// Provides access to [WebRunnerFactory].
abstract interface class WebRunnerFactoryProvider {
  WebRunnerFactory? get webRunnerFactory;
}

/// Convenience getter for [WebRunnerFactory] on [HasContext] classes.
extension WebRunnerFactoryContextGetter on HasContext<WebRunnerFactoryProvider> {
  WebRunnerFactory? get webRunnerFactory => context.webRunnerFactory;
}
