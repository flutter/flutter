// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:meta/meta.dart';

import '../base/logger.dart';
import '../runner/flutter_command.dart';

/// Base class for `flutter build` subcommands.
abstract class BuildSubCommand<C extends FlutterCommandContext> extends FlutterCommand<C> {
  BuildSubCommand({
    Logger? logger,
    required super.verboseHelp,
    super.outputPreferences,
    super.context,
    super.toolContext,
  }) : _explicitLogger = logger {
    requiresPubspecYaml();
    CommonOptions.fatalWarnings.addTo(argParser, verboseHelp: verboseHelp);
  }

  final Logger? _explicitLogger;

  @protected
  Logger get logger => _explicitLogger ?? context.logger;

  /// Whether this command is supported and should be shown.
  bool get supported => true;
}
