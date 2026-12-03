// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'android/application_package.dart';
import 'application_package.dart';
import 'base/file_system.dart';
import 'build_info.dart';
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
        AndroidApkContext,
        BuildDirectoryContext,
        FileSystemProvider,
        FlutterProjectFactoryProvider,
        IOSAppContext,
        MacOSAppContext,
        WindowsAppContext {}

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
            buildInfo: buildInfo,
            context: _context,
          );
        }
        return AndroidApk.fromApk(
          applicationBinary,
          androidSdk: _context.androidSdkLocator.androidSdk!,
          context: _context,
        );
      case .ios:
        return applicationBinary == null
            ? await IOSApp.fromIosProject(_currentProject().ios, buildInfo, context: _context)
            : IOSApp.fromPrebuiltApp(applicationBinary, context: _context);
      case .tester:
        return FlutterTesterApp.fromCurrentDirectory(_context.fs);
      case .macos:
        return applicationBinary == null
            ? MacOSApp.fromMacOSProject(_currentProject().macos, context: _context)
            : MacOSApp.fromPrebuiltApp(applicationBinary, context: _context);
      case .web:
        final FlutterProject currentProject = _currentProject();
        if (!currentProject.web.existsSync()) {
          return null;
        }
        return WebApplicationPackage(currentProject);
      case .linux:
        return applicationBinary == null
            ? LinuxApp.fromLinuxProject(_currentProject().linux, context: _context)
            : LinuxApp.fromPrebuiltApp(applicationBinary);
      case .windows:
        return applicationBinary == null
            ? WindowsApp.fromWindowsProject(_currentProject().windows, context: _context)
            : WindowsApp.fromPrebuiltApp(applicationBinary, context: _context);
      case .fuchsia || .unsupported:
        TargetPlatform.throwUnsupportedTarget();
    }
  }
}
