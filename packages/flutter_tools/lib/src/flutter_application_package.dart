// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'android/android_sdk.dart';
import 'android/application_package.dart';
import 'application_package.dart';
import 'base/file_system.dart';
import 'build_info.dart';
import 'context/tool_context.dart';
import 'ios/application_package.dart';
import 'linux/application_package.dart';
import 'macos/application_package.dart';
import 'project.dart';
import 'tester/flutter_tester.dart';
import 'web/web_device.dart';
import 'windows/application_package.dart';

/// Dependencies required by [FlutterApplicationPackageFactory].
abstract interface class FlutterApplicationPackageFactoryContext
    implements
        AndroidSdkProvider,
        BuildableIOSAppContext,
        BuildableMacOSAppContext,
        FlutterProjectFactoryProvider,
        ToolContextProvider {}

/// A package factory that supports all Flutter target platforms.
class FlutterApplicationPackageFactory extends ApplicationPackageFactory {
  FlutterApplicationPackageFactory({required this._context});

  final FlutterApplicationPackageFactoryContext _context;

  FlutterProject _currentProject() {
    return _context.projectFactory.fromDirectory(_context.fs.currentDirectory);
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
            androidSdk: _context.androidSdk,
            buildInfo: buildInfo,
            toolContext: _context.toolContext,
          );
        }
        return AndroidApk.fromApk(
          applicationBinary,
          androidSdk: _context.androidSdk!,
          toolContext: _context.toolContext,
        );
      case .ios:
        return applicationBinary == null
            ? await IOSApp.fromIosProject(_currentProject().ios, buildInfo, context: _context)
            : IOSApp.fromPrebuiltApp(
                applicationBinary,
                fileSystem: _context.fs,
                logger: _context.logger,
                operatingSystemUtils: _context.os,
                plistParser: _context.plistParser,
              );
      case .tester:
        return FlutterTesterApp.fromCurrentDirectory(_context.fs);
      case .macos:
        return applicationBinary == null
            ? MacOSApp.fromMacOSProject(_currentProject().macos, context: _context)
            : MacOSApp.fromPrebuiltApp(
                applicationBinary,
                fileSystem: _context.fs,
                logger: _context.logger,
                operatingSystemUtils: _context.os,
                plistParser: _context.plistParser,
              );
      case .web:
        final FlutterProject currentProject = _currentProject();
        if (!currentProject.web.existsSync()) {
          return null;
        }
        return WebApplicationPackage(currentProject);
      case .linux:
        return applicationBinary == null
            ? LinuxApp.fromLinuxProject(
                _currentProject().linux,
                config: _context.config,
                fileSystem: _context.fs,
                operatingSystemUtils: _context.os,
                platform: _context.platform,
              )
            : LinuxApp.fromPrebuiltApp(applicationBinary);
      case .windows:
        return applicationBinary == null
            ? WindowsApp.fromWindowsProject(
                _currentProject().windows,
                config: _context.config,
                fileSystem: _context.fs,
              )
            : WindowsApp.fromPrebuiltApp(
                applicationBinary,
                fileSystem: _context.fs,
                logger: _context.logger,
                operatingSystemUtils: _context.os,
              );
      case .fuchsia || .unsupported:
        TargetPlatform.throwUnsupportedTarget();
    }
  }
}
