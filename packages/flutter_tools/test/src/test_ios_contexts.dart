// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/os.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/user_messages.dart';
import 'package:flutter_tools/src/context/tool_context.dart';
import 'package:flutter_tools/src/features.dart';
import 'package:flutter_tools/src/ios/devices.dart';
import 'package:flutter_tools/src/ios/plist_parser.dart';
import 'package:flutter_tools/src/ios/xcodeproj.dart';
import 'package:flutter_tools/src/macos/cocoapods.dart';
import 'package:flutter_tools/src/macos/xcode.dart';
import 'package:flutter_tools/src/mdns_discovery.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:unified_analytics/unified_analytics.dart';

/// Shared strict test context for [IOSDevice].
class TestIOSDeviceContext implements IOSDeviceContext {
  TestIOSDeviceContext({
    required this.analytics,
    required this.cocoaPods,
    required this.featureFlags,
    required this.mdnsVmServiceDiscovery,
    required this.plistParser,
    required this.templateRenderer,
    required this.toolContext,
    required this.xcode,
    required this.xcodeProjectInterpreter,
  });

  @override
  final Analytics analytics;

  @override
  late final Artifacts artifacts = toolContext.artifacts;

  @override
  late final BotDetector botDetector = toolContext.botDetector;

  @override
  final CocoaPods cocoaPods;

  @override
  late final Config config = toolContext.config;

  @override
  final FeatureFlags featureFlags;

  @override
  late final FileSystem fs = toolContext.fs;

  @override
  late final Logger logger = toolContext.logger;

  @override
  final MDnsVmServiceDiscovery mdnsVmServiceDiscovery;

  @override
  late final OperatingSystemUtils os = toolContext.os;

  @override
  late final Platform platform = toolContext.platform;

  @override
  final PlistParser plistParser;

  @override
  late final ProcessUtils processUtils = toolContext.processUtils;

  @override
  late final FlutterProjectFactory projectFactory = toolContext.projectFactory;

  @override
  late final ShutdownHooks shutdownHooks = toolContext.shutdownHooks;

  @override
  final TemplateRenderer templateRenderer;

  @override
  final ToolContext toolContext;

  @override
  late final UserMessages userMessages = toolContext.userMessages;

  @override
  final Xcode xcode;

  @override
  final XcodeProjectInterpreter xcodeProjectInterpreter;
}
