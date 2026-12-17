// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/application_package.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/test/flutter_web_platform.dart';
import 'package:flutter_tools/src/test/integration_test_device.dart';
import 'package:flutter_tools/src/test/test_compiler.dart';
import 'package:flutter_tools/src/version.dart';

import 'fake_process_manager.dart';
import 'fakes.dart';

/// Shared strict test context for [TestCompiler].
class TestCompilerTestContext implements TestCompilerContext {
  TestCompilerTestContext({
    required this.fs,
    Artifacts? artifacts,
    Cache? cache,
    Config? config,
    Logger? logger,
    Platform? platform,
    ProcessManager? processManager,
    ShutdownHooks? shutdownHooks,
    TemplateRenderer? templateRenderer,
  }) : artifacts = artifacts ?? FakeArtifacts(),
       cache = cache ?? Cache.test(fileSystem: fs, processManager: FakeProcessManager.any()),
       config = config ?? Config.test(),
       logger = logger ?? BufferLogger.test(),
       platform = platform ?? FakePlatform(),
       processManager = processManager ?? FakeProcessManager.any(),
       shutdownHooks = shutdownHooks ?? FakeShutdownHooks(),
       templateRenderer = templateRenderer ?? const MustacheTemplateRenderer();

  @override
  final Artifacts artifacts;

  @override
  final Cache cache;

  @override
  final Config config;

  @override
  final FileSystem fs;

  @override
  final Logger logger;

  @override
  final Platform platform;

  @override
  final ProcessManager processManager;

  @override
  final ShutdownHooks shutdownHooks;

  @override
  final TemplateRenderer templateRenderer;
}

/// Shared strict test context for [FlutterWebPlatform].
class TestFlutterWebPlatformContext implements FlutterWebPlatformContext {
  const TestFlutterWebPlatformContext({required this.toolContext});

  @override
  final ToolContext toolContext;

  @override
  Artifacts get artifacts => toolContext.artifacts;

  @override
  BotDetector get botDetector => toolContext.botDetector;

  @override
  Cache get cache => toolContext.cache;

  @override
  Config get config => toolContext.config;

  @override
  FileSystem get fs => toolContext.fs;

  @override
  Logger get logger => toolContext.logger;

  @override
  Platform get platform => toolContext.platform;

  @override
  ProcessManager get processManager => toolContext.processManager;

  @override
  ShutdownHooks get shutdownHooks => toolContext.shutdownHooks;

  @override
  SystemClock get systemClock => toolContext.systemClock;

  @override
  TemplateRenderer get templateRenderer => const MustacheTemplateRenderer();
}

/// Shared strict test context for [IntegrationTestTestDevice].
class TestIntegrationTestDeviceContext implements IntegrationTestTestDeviceContext {
  TestIntegrationTestDeviceContext({
    required this.applicationPackageFactory,
    Artifacts? artifacts,
    FlutterVersion? flutterVersion,
    Logger? logger,
  }) : artifacts = artifacts ?? Artifacts.test(),
       flutterVersion = flutterVersion ?? FakeFlutterVersion(),
       logger = logger ?? BufferLogger.test();

  @override
  final ApplicationPackageFactory applicationPackageFactory;

  @override
  final Artifacts artifacts;

  @override
  final FlutterVersion flutterVersion;

  @override
  final Logger logger;
}
