// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'android/application_package.dart';
import 'application_package.dart';
import 'base/file_system.dart';
import 'build_info.dart';
import 'context/context_core.dart';
import 'ios/application_package.dart';
import 'ios/plist_parser.dart';
import 'linux/application_package.dart';
import 'macos/application_package.dart';
import 'project.dart';
import 'template.dart';
import 'tester/flutter_tester.dart';
import 'web/web_device.dart';
import 'windows/application_package.dart';

/// Dependencies required by [FlutterApplicationPackageFactory].
abstract interface class FlutterApplicationPackageFactoryContext
    implements
        AndroidApkContext,
        BuildDirectoryContext,
        FileSystemProvider,
        FlutterProjectFactoryProvider,
        IOSAppContext,
        MacOSAppContext,
        WindowsAppContext {}

/// A package factory that supports all Flutter target platforms.
class FlutterApplicationPackageFactory extends ApplicationPackageFactory
    with HasContext<FlutterApplicationPackageFactoryContext> {
  FlutterApplicationPackageFactory({
    required this.context,
    required this._plistParserBuilder,
    required this._templatePathProvider,
  });

  @override
  final FlutterApplicationPackageFactoryContext context;
  final PlistParser Function() _plistParserBuilder;
  final TemplatePathProvider _templatePathProvider;

  late final PlistParser _plistParser = _plistParserBuilder();

  FlutterProject _currentProject() {
    return projectFactory.fromDirectory(fs.currentDirectory);
  }

  @override
  Future<ApplicationPackage?> getPackageForPlatform(
    TargetPlatform platform, {
    BuildInfo? buildInfo,
    File? applicationBinary,
  }) async {
    switch (platform.os) {
      case .android:
        if (applicationBinary == null) {
          return AndroidApk.fromAndroidProject(
            _currentProject().android,
            buildInfo: buildInfo,
            context: context,
          );
        }
        return AndroidApk.fromApk(applicationBinary, context: context);
      case .ios:
        return applicationBinary == null
            ? await IOSApp.fromIosProject(
                _currentProject().ios,
                buildInfo,
                templatePathProvider: _templatePathProvider,
                context: context,
              )
            : IOSApp.fromPrebuiltApp(
                applicationBinary,
                plistParser: _plistParser,
                context: context,
              );
      case .tester:
        return FlutterTesterApp.fromCurrentDirectory(fs);
      case .macos:
        return applicationBinary == null
            ? MacOSApp.fromMacOSProject(
                _currentProject().macos,
                plistParser: _plistParser,
                context: context,
              )
            : MacOSApp.fromPrebuiltApp(
                applicationBinary,
                plistParser: _plistParser,
                context: context,
              );
      case .web:
        final FlutterProject currentProject = _currentProject();
        if (!currentProject.web.existsSync()) {
          return null;
        }
        return WebApplicationPackage(currentProject);
      case .linux:
        return applicationBinary == null
            ? LinuxApp.fromLinuxProject(_currentProject().linux, context: context)
            : LinuxApp.fromPrebuiltApp(applicationBinary);
      case .windows:
        return applicationBinary == null
            ? WindowsApp.fromWindowsProject(_currentProject().windows, context: context)
            : WindowsApp.fromPrebuiltApp(applicationBinary, context: context);
      case .fuchsia || .unsupported:
        TargetPlatform.throwUnsupportedTarget();
    }
  }
}
