// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:unified_analytics/unified_analytics.dart';

import '../application_package.dart';
import '../artifacts.dart';
import '../asset.dart';
import '../base/config.dart';
import '../base/file_system.dart';
import '../base/logger.dart';
import '../base/net.dart';
import '../base/platform.dart';
import '../build_system/build_system.dart';
import '../build_system/build_targets.dart';
import '../cache.dart';
import '../context/tool_context.dart';
import '../device.dart';
import '../features.dart' show FeatureFlags;
import '../hook_runner.dart';
import '../project.dart';
import '../resident_runner.dart';
import '../version.dart';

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

// Hack to hide web imports for google3.
abstract class WebRunnerFactory {
  const WebRunnerFactory();

  /// Create a [ResidentRunner] for the web.
  ResidentRunner createWebRunner(
    FlutterDevice device, {
    required Analytics analytics,
    required ApplicationPackageFactory applicationPackageFactory,
    required AssetBundleFactory assetBundleFactory,
    required BuildSystem buildSystem,
    required BuildTargets buildTargets,
    required DebuggingOptions debuggingOptions,
    required FeatureFlags featureFlags,
    required FlutterProject flutterProject,
    required bool stayResident,
    required ToolContext toolContext,
    FlutterHookRunner? flutterHookRunner,
    bool machine = false,
    Map<String, Object?> platformArgs = const <String, Object?>{},
    String? target,
    UrlTunneller? urlTunneller,
  });
}
