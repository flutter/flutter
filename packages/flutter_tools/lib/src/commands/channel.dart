// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import '../base/common.dart';
import '../base/logger.dart';
import '../base/process.dart';
import '../cache.dart';
import '../git.dart';
import '../runner/flutter_command.dart';
import '../runner/flutter_command_runner.dart';
import '../version.dart';

import 'upgrade.dart' show precacheArtifacts;

/// Dependencies required by [ChannelCommand].
abstract interface class ChannelCommandContext
    implements FlutterCommandContext, GitProvider, ProcessUtilsProvider {}

class ChannelCommand extends FlutterCommand<ChannelCommandContext> {
  ChannelCommand({required super.context, super.verboseHelp = false}) {
    argParser.addFlag(
      'all',
      abbr: 'a',
      help: 'Include all the available branches (including local branches) when listing channels.',
      hide: !verboseHelp,
    );
    argParser.addFlag(
      'cache-artifacts',
      help:
          'After switching channels, download all required binary artifacts. '
          'This is the equivalent of running "flutter precache" with the "--all-platforms" flag.',
      defaultsTo: true,
    );
    argParser.addFlag(
      'force',
      abbr: 'f',
      help: 'Force switch channels, potentially discarding local changes.',
      negatable: false,
    );
  }

  @override
  String get name => 'channel';

  @override
  String get description =>
      'List or switch Flutter channels.\n'
      '\n'
      'Common commands:\n'
      '\n'
      ' flutter channel\n'
      '   List Flutter channels.\n'
      '\n'
      ' flutter channel main\n'
      "   Switch to Flutter's main channel.";

  @override
  String get category => FlutterCommandCategory.sdk;

  @override
  String get invocation => '${runner?.executableName} $name [<channel-name>]';

  @override
  Future<Set<DevelopmentArtifact>> get requiredArtifacts async => const <DevelopmentArtifact>{};

  @override
  Future<FlutterCommandResult> runCommand() async {
    final List<String> rest = argResults?.rest ?? <String>[];
    switch (rest.length) {
      case 0:
        await _listChannels(
          showAll: boolArg('all'),
          verbose: globalResults?[FlutterGlobalOptions.kVerboseFlag] == true,
        );
        return FlutterCommandResult.success();
      case 1:
        await _switchChannel(rest[0]);
        return FlutterCommandResult.success();
      default:
        throwToolExit('Too many arguments.\n$usage');
    }
  }

  Future<void> _listChannels({required bool showAll, required bool verbose}) async {
    final ChannelCommandContext(
      :Cache cache,
      :FlutterVersion flutterVersion,
      :Git git,
      :Logger logger,
    ) = context;

    // Beware: currentBranch could contain PII. See getBranchName().
    final String currentChannel = flutterVersion.channel; // limited to known branch names
    assert(
      kOfficialChannels.contains(currentChannel) ||
          kObsoleteBranches.containsKey(currentChannel) ||
          currentChannel == kUserBranch,
      'potential PII leak in channel name: "$currentChannel"',
    );
    final String currentBranch = flutterVersion.getBranchName();
    final seenUnofficialChannels = <String>{};
    final rawOutput = <String>[];

    logger.printStatus('Flutter channels:');
    final int result = await git.stream(
      <String>['branch', '-r'],
      workingDirectory: cache.flutterRoot,
      mapFunction: (String line) {
        rawOutput.add(line);
        return null;
      },
    );
    if (result != 0) {
      final details = verbose ? '\n${rawOutput.join('\n')}' : '';
      throwToolExit('List channels failed: $result$details', exitCode: result);
    }

    final availableChannels = <String>{};

    for (final line in rawOutput) {
      final List<String> split = line.split('/');
      if (split.length != 2) {
        // We don't know how to parse this line, skip it.
        continue;
      }
      final String branch = split[1];
      if (kOfficialChannels.contains(branch)) {
        availableChannels.add(branch);
      } else if (showAll) {
        seenUnofficialChannels.add(branch);
      }
    }

    var currentChannelIsOfficial = false;

    // print all available official channels in sorted manner
    for (final String channel in kOfficialChannels) {
      // only print non-missing channels
      if (availableChannels.contains(channel)) {
        var currentIndicator = ' ';
        if (channel == currentChannel) {
          currentIndicator = '*';
          currentChannelIsOfficial = true;
        }
        logger.printStatus('$currentIndicator $channel (${kChannelDescriptions[channel]})');
      }
    }

    // print all remaining channels if showAll is true
    if (showAll) {
      for (final branch in seenUnofficialChannels) {
        if (currentBranch == branch) {
          logger.printStatus('* $branch');
        } else if (!branch.startsWith('HEAD ')) {
          logger.printStatus('  $branch');
        }
      }
    } else if (!currentChannelIsOfficial) {
      logger.printStatus('* $currentBranch');
    }

    if (!currentChannelIsOfficial) {
      assert(
        currentChannel == kUserBranch,
        'Current channel is "$currentChannel", which is not an official branch. (Current branch is "$currentBranch".)',
      );
      logger.printStatus('');
      logger.printStatus('Currently not on an official channel.');
    }
  }

  Future<void> _switchChannel(String branchName) async {
    final ChannelCommandContext(
      :Cache cache,
      :FlutterVersion flutterVersion,
      :Git git,
      :Logger logger,
    ) = context;

    logger.printStatus("Switching to flutter channel '$branchName'...");
    if (kObsoleteBranches.containsKey(branchName)) {
      final String alternative = kObsoleteBranches[branchName]!;
      logger.printStatus(
        "This channel is obsolete. Consider switching to the '$alternative' channel instead.",
      );
    } else if (!kOfficialChannels.contains(branchName)) {
      logger.printStatus(
        'This is not an official channel. For a list of available channels, try "flutter channel".',
      );
    }
    await _checkout(
      branchName,
      git: git,
      cache: cache,
      flutterVersion: flutterVersion,
      force: boolArg('force'),
    );
    if (boolArg('cache-artifacts')) {
      await precacheArtifacts(
        fs: context.fs,
        logger: logger,
        platform: context.platform,
        processUtils: context.processUtils,
        workingDirectory: cache.flutterRoot,
      );
    }
    logger.printStatus("Successfully switched to flutter channel '$branchName'.");
    logger.printStatus(
      "To ensure that you're on the latest build from this channel, run 'flutter upgrade'",
    );
  }

  static Future<void> upgradeChannel(
    FlutterVersion currentVersion, {
    required Cache cache,
    required Git git,
    required Logger logger,
  }) async {
    final String channel = currentVersion.channel;
    if (kObsoleteBranches.containsKey(channel)) {
      final String alternative = kObsoleteBranches[channel]!;
      logger.printStatus("Transitioning from '$channel' to '$alternative'...");
      return _checkout(alternative, git: git, cache: cache, flutterVersion: currentVersion);
    }
  }

  static Future<void> _checkout(
    String branchName, {
    required Cache cache,
    required FlutterVersion flutterVersion,
    required Git git,
    bool force = false,
  }) async {
    final String flutterRoot = cache.flutterRoot;
    // Get latest refs from upstream.
    RunResult runResult = await git.run(<String>['fetch'], workingDirectory: flutterRoot);

    if (runResult.processResult.exitCode == 0) {
      runResult = await git.run(<String>[
        'show-ref',
        '--verify',
        '--quiet',
        'refs/heads/$branchName',
      ], workingDirectory: flutterRoot);
      if (runResult.processResult.exitCode == 0) {
        // branch already exists, try just switching to it
        runResult = await git.run(<String>[
          'checkout',
          if (force) '-f',
          branchName,
          '--',
        ], workingDirectory: flutterRoot);
      } else {
        // branch does not exist, we have to create it
        runResult = await git.run(<String>[
          'checkout',
          if (force) '-f',
          '--track',
          '-b',
          branchName,
          'origin/$branchName',
        ], workingDirectory: flutterRoot);
      }
    }
    if (runResult.processResult.exitCode != 0) {
      throwToolExit(
        'Switching channels failed\n$runResult.',
        exitCode: runResult.processResult.exitCode,
      );
    } else {
      // Delete the cached version file so subsequent tool invocations regenerate
      // it with the new channel, even when the target branch points at the same
      // commit as the previous branch.
      flutterVersion.deleteVersionFile();
      // Remove the version check stamp, since it could contain out-of-date
      // information that pertains to the previous channel.
      await FlutterVersion.resetFlutterVersionFreshnessCheck(cache);
    }
  }
}
