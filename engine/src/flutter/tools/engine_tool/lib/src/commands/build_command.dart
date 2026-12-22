// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:engine_build_configs/engine_build_configs.dart';

import '../build_plan.dart';
import '../build_utils.dart';
import '../gn.dart';
import '../label.dart';
import 'command.dart';

/// The root 'build' command.
final class BuildCommand extends CommandBase {
  /// Constructs the 'build' command.
  BuildCommand({
    required super.environment,
    required Map<String, BuilderConfig> configs,
    super.help = false,
    super.usageLineLength,
  }) {
    builds = BuildPlan.configureArgParser(argParser, environment, configs: configs, help: help);
  }

  /// List of compatible builds.
  late final List<Build> builds;

  @override
  String get name => 'build';

  @override
  String get description => '''
Builds the engine
et build //flutter/fml/...             # Build all targets in `//flutter/fml` and its subdirectories.
et build //flutter/fml:all             # Build all targets in `//flutter/fml`.
et build //flutter/fml:fml_benchmarks  # Build a specific target in `//flutter/fml`.
''';

  @override
  Future<int> run() async {
    final plan = BuildPlan.fromArgResults(argResults!, environment, builds: builds);

    final List<String> commandLineTargets = argResults!.rest;
    final List<TargetPattern>? patterns = parseTargetPatterns(environment, commandLineTargets);
    if (patterns == null) {
      return 1;
    }
    if (patterns.isNotEmpty &&
        !await ensureBuildDir(environment, plan.build, enableRbe: plan.useRbe)) {
      return 1;
    }

    // Builds only accept labels as arguments, so convert patterns to labels.
    // TODO(matanlurey): Can be optimized in cases where wildcards are not used.
    final gn = Gn.fromEnvironment(environment);
    final allTargets = <Label>{};
    for (final TargetPattern target in patterns) {
      final List<BuildTarget> targets = await gn.desc('out/${plan.build.ninja.config}', target);
      allTargets.addAll(targets.map((target) => target.label));
    }

    // Warn that we've discarded some targets.
    // Other warnings should have been emitted above, so if this ends up being
    // unneccesarily noisy, we can remove it or limit it to verbose mode.
    if (allTargets.length < commandLineTargets.length) {
      // Report which targets were not found.
      final Iterable<String> notFound = commandLineTargets.where(
        (target) => !allTargets.contains(Label.parse(target)),
      );
      environment.logger.warning(
        'One or more targets specified did not match any build targets:\n\n'
        '${notFound.join('\n')}',
      );
    }

    return runBuild(
      environment,
      plan.build,
      concurrency: plan.concurrency ?? 0,
      extraGnArgs: plan.toGnArgs(),
      targets: allTargets.toList(),
      enableRbe: plan.useRbe,
      rbeConfig: plan.toRbeConfig(),
    );
  }
}
