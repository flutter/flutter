// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/file_system.dart';
import '../base/fingerprint.dart';
import '../base/logger.dart';
import '../base/template.dart';
import '../build_info.dart';
import '../cache.dart';
import '../context/tool_context.dart';
import '../darwin/darwin.dart';
import '../features.dart';
import '../flutter_plugins.dart';
import '../plugins.dart';
import '../project.dart';
import 'cocoapods.dart';
import 'swift_package_manager.dart';

/// For a given build, determines whether dependencies have changed since the
/// last call to processPods, then calls processPods with that information.
Future<void> processPodsIfNeeded(
  XcodeBasedProject xcodeProject,
  String buildDirectory,
  BuildMode buildMode, {
  required CocoaPods? cocoaPods,
  required FeatureFlags featureFlags,
  required TemplateRenderer templateRenderer,
  required ToolContext toolContext,
  bool forceCocoaPodsOnly = false,
  bool forceSwiftPM = false,
}) async {
  final ToolContext(:Cache cache, :FileSystem fs, :Logger logger) = toolContext;
  final FlutterProject project = xcodeProject.parent;

  // When using Swift Package Manager, the Podfile may not exist so if there
  // isn't a Podfile, skip processing pods.
  if (xcodeProject.usesSwiftPackageManager &&
      !xcodeProject.podfile.existsSync() &&
      !forceCocoaPodsOnly) {
    return;
  }
  // Ensure that the plugin list is up to date, since hasPlugins relies on it.
  await refreshPluginsList(
    project,
    cocoaPods: cocoaPods,
    featureFlags: featureFlags,
    toolContext: toolContext,
    iosPlatform: project.ios.existsSync(),
    macOSPlatform: project.macos.existsSync(),
    forceCocoaPodsOnly: forceCocoaPodsOnly,
    forceSwiftPM: forceSwiftPM,
  );

  final FlutterDarwinPlatform platform = xcodeProject is IosProject
      ? FlutterDarwinPlatform.ios
      : FlutterDarwinPlatform.macos;

  // Pods do not need to be processed if there are no plugins unless the project is an ephemeral
  // module with an existing Podfile. The ephemeral module handles the Flutter framework dependency
  // as a pod and therefore must be processed even if there are no plugins.
  final bool isIosEphemeralModuleWithPodfile =
      platform == .ios && project.ios.isEphemeralModule && xcodeProject.podfile.existsSync();
  final bool needsPodsSetup = hasPlugins(project) || isIosEphemeralModuleWithPodfile;
  if (!needsPodsSetup) {
    return;
  }

  // If forcing the use of only CocoaPods (this is used for "flutter build ios/macos-framework",
  // which do not support SwiftPM), but the project is using SwiftPM, print a warning that
  // CocoaPods will be used.
  if (forceCocoaPodsOnly && xcodeProject.usesSwiftPackageManager) {
    logger.printWarning(
      'Swift Package Manager does not support this command. '
      'CocoaPods will be used instead.\n'
      'Please migrate to "flutter build swift-package --platform ${platform.name}" instead.\n'
      'For more information, see: https://docs.flutter.dev/add-to-app/${platform.name}/project-setup',
    );

    // If CocoaPods has been deintegrated, add it back.
    if (!xcodeProject.podfile.existsSync()) {
      await cocoaPods?.setupPodfile(xcodeProject);
    }

    // Generate an empty Swift Package Manager manifest to invalidate fingerprinter
    final swiftPackageManager = SwiftPackageManager(
      templateRenderer: templateRenderer,
      toolContext: toolContext,
    );

    await swiftPackageManager.generatePluginsSwiftPackage(
      const <Plugin>[],
      platform,
      xcodeProject,
      flutterAsADependency: false,
    );
  }

  // If the Xcode project, Podfile, generated plugin Swift Package, or podhelper
  // have changed since last run, pods should be updated.
  final fingerprinter = Fingerprinter(
    fingerprintPath: fs.path.join(buildDirectory, 'pod_inputs.fingerprint'),
    paths: <String>[
      xcodeProject.xcodeProjectInfoFile.path,
      xcodeProject.podfile.path,
      if (xcodeProject.flutterPluginSwiftPackageManifest.existsSync())
        xcodeProject.flutterPluginSwiftPackageManifest.path,
      fs.path.join(cache.flutterRoot, 'packages', 'flutter_tools', 'bin', 'podhelper.rb'),
    ],
    fileSystem: fs,
    logger: logger,
  );

  final bool didPodInstall =
      await cocoaPods?.processPods(
        xcodeProject: xcodeProject,
        buildMode: buildMode,
        dependenciesChanged: !fingerprinter.doesFingerprintMatch(),
      ) ??
      false;
  if (didPodInstall) {
    fingerprinter.writeFingerprint();
  }
}
