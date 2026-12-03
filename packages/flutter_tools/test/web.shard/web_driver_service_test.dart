// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/base/common.dart';
import 'package:flutter_tools/src/drive/drive_service.dart';
import 'package:flutter_tools/src/drive/web_driver_service.dart';
import 'package:package_config/package_config_types.dart';

import '../src/common.dart';
import '../src/fake_web_devfs.dart';

void main() {
  test(
    'WebDriverService catches SocketExceptions cleanly and includes link to documentation',
    () async {
      final service = WebDriverService(context: TestWebDriverServiceContext(), dartSdkPath: 'dart');
      const link = 'https://flutter.dev/to/integration-test-on-web';
      try {
        await service.startTest(
          'foo.test',
          DriveTestSpecification(
            packageConfig: PackageConfig(<Package>[Package('test', Uri.base)]),
            driverPort: 1,
            headless: true,
            browserName: 'chrome',
          ),
        );
        fail('WebDriverService did not throw as expected.');
      } on ToolExit catch (error) {
        expect(error.message, isNot(contains('SocketException')));
        expect(error.message, contains(link));
      }
    },
  );
}
