// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/commands/generate.dart';
import 'package:flutter_tools/src/runner/flutter_command.dart';

import '../../src/common.dart';
import '../../src/contexts.dart' show TestFlutterCommandContext;

void main() {
  late BufferLogger logger;
  late TestFlutterCommandContext context;

  setUp(() {
    logger = BufferLogger.test();
    context = TestFlutterCommandContext(logger: logger);
  });

  test('generate command prints deprecation error and returns fail', () async {
    final command = GenerateCommand(context: context);
    final FlutterCommandResult result = await command.runCommand();
    expect(result.exitStatus, ExitStatus.fail);
    expect(
      logger.errorText,
      contains('"flutter generate" is deprecated, use "dart run build_runner" instead.'),
    );
  });

  test('generate command is hidden', () {
    final command = GenerateCommand(context: context);
    expect(command.hidden, isTrue);
  });
}
