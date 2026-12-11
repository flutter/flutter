// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:convert';
import 'dart:io';

const _flutterOwner = 'flutter';
const _flutterRepo = 'flutter';
const _originRemote = 'origin';
const _upstreamRemote = 'upstream';
const _forkRemote = 'fork';
const _fetchSuffix = '(fetch)';
const _pushSuffix = '(push)';
const _gitHubHosts = <String>{'github.com', 'ssh.github.com'};
const _gitSuffix = '.git';

final _whitespacePattern = RegExp(r'\s+');

/// Extracts `<owner>` and `<repo>` from a GitHub HTTPS or SSH remote [url].
({String owner, String repo})? _parseGitHubRepo(String url) {
  // Normalize SCP-style SSH URLs (e.g. `git@github.com:owner/repo.git`) so
  // `Uri.tryParse` handles HTTPS and SSH remotes uniformly.
  var normalized = url;
  if (!url.contains('://')) {
    final int colon = url.indexOf(':');
    if (colon <= 0 || url.substring(0, colon).contains('/')) {
      return null;
    }
    normalized = 'ssh://${url.replaceFirst(':', '/')}';
  }

  final Uri? uri = Uri.tryParse(normalized);
  if (uri == null || !_gitHubHosts.contains(uri.host)) {
    return null;
  }

  final List<String> segments = uri.pathSegments.where((String s) => s.isNotEmpty).toList();
  if (segments.length != 2) {
    return null;
  }

  final String owner = segments[0];
  String repo = segments[1];
  if (repo.toLowerCase().endsWith(_gitSuffix)) {
    repo = repo.substring(0, repo.length - _gitSuffix.length);
  }
  return repo.isEmpty ? null : (owner: owner, repo: repo);
}

/// Picks the first remote in [preferred] present in [candidates], or the first
/// candidate if none of the preferred names match.
String? _pickPreferredRemote(Iterable<String> candidates, List<String> preferred) {
  for (final name in preferred) {
    if (candidates.contains(name)) {
      return name;
    }
  }
  return candidates.firstOrNull;
}

/// A pushable GitHub fork remote (`<owner>/flutter`) and its local git remote name.
typedef ForkRemote = ({String name, String owner});

/// The remotes used to cherry-pick: `upstream` fetches from `flutter/flutter`,
/// and `fork` pushes to the authenticated user's fork (or `null` when no
/// matching push remote is configured).
typedef GitRemotes = ({String upstream, ForkRemote? fork});

/// Resolves [GitRemotes] from `git remote -v` output for the GitHub user [login].
///
/// For `upstream`, inspects fetchable `flutter/flutter` remotes and prefers
/// `upstream`, then `origin`, then the first match (or `origin` if none match).
///
/// For `fork`, inspects pushable `<login>/flutter` remotes and prefers `fork`,
/// then `origin`, then the first match. Returns `null` for `fork` when no
/// matching push remote exists.
GitRemotes parseRemotes(String remoteOutput, {required String login}) {
  final String normalizedLogin = login.trim().toLowerCase();
  final upstreams = <String>{};
  final userForks = <String, String>{};

  for (final String line in LineSplitter.split(remoteOutput)) {
    final List<String> parts = line.trim().split(_whitespacePattern);
    if (parts.length < 2) {
      continue;
    }

    final String name = parts[0];
    final String url = parts[1];
    final String? direction = parts.length >= 3 ? parts.last : null;

    final ({String owner, String repo})? parsed = _parseGitHubRepo(url);
    if (parsed == null || parsed.repo.toLowerCase() != _flutterRepo) {
      continue;
    }

    final String ownerLower = parsed.owner.toLowerCase();
    final isFetch = direction != _pushSuffix;
    final isPush = direction != _fetchSuffix;

    if (ownerLower == _flutterOwner && isFetch) {
      upstreams.add(name);
    } else if (ownerLower == normalizedLogin && isPush) {
      userForks.putIfAbsent(name, () => parsed.owner);
    }
  }

  final String upstream =
      _pickPreferredRemote(upstreams, const <String>[_upstreamRemote, _originRemote]) ??
      _originRemote;
  final String? forkName = _pickPreferredRemote(userForks.keys, const <String>[
    _forkRemote,
    _originRemote,
  ]);
  final ForkRemote? fork = forkName == null ? null : (name: forkName, owner: userForks[forkName]!);

  return (upstream: upstream, fork: fork);
}

/// A helper class to orchestrate the Flutter cherry-pick (CP) process.
class CherryPickHelper {
  /// Creates a new [CherryPickHelper] instance.
  CherryPickHelper({required this.pr, required this.channel, required this.repoPath});

  /// The original PR number on the master branch.
  final int pr;

  /// The target channel for the cherry-pick (either 'stable' or 'beta').
  final String channel;

  /// The path to the local Flutter repository.
  final String repoPath;

  /// Detailed data about the original PR, fetched from GitHub.
  Map<String, Object?>? originalPrData;

  /// Helper to execute shell commands in the Flutter repository directory.
  ///
  /// Throws an error and exits with code 1 if the command fails, unless
  /// [allowFailure] is set to true.
  Future<ProcessResult> runCmd(List<String> cmd, {bool allowFailure = false}) async {
    final ProcessResult result = await Process.run(
      cmd[0],
      cmd.sublist(1),
      workingDirectory: repoPath,
    );
    if (result.exitCode != 0 && !allowFailure) {
      _error('Command failed: ${cmd.join(' ')}');
      _error('Stdout: ${result.stdout}');
      _error('Stderr: ${result.stderr}');
      exit(1);
    }
    return result;
  }

  /// Fetches the details of the original PR from GitHub using `gh`.
  ///
  /// Verifies that the PR is in the `MERGED` state.
  Future<Map<String, Object?>> getOriginalPrDetails() async {
    _info('Fetching details for original PR #$pr...');
    final ProcessResult result = await runCmd([
      'gh',
      'pr',
      'view',
      pr.toString(),
      '--json',
      'title,body,mergeCommit,state,url,author,reviews',
    ]);

    final Object? decoded = jsonDecode(result.stdout as String);
    if (decoded case final Map<String, Object?> prMap) {
      originalPrData = prMap;
      if (prMap['state'] != 'MERGED') {
        _error('Error: PR #$pr is not merged (State: ${prMap['state']}).');
        exit(1);
      }
      return prMap;
    } else {
      _error('Error: Failed to parse PR details as a JSON map.');
      exit(1);
    }
  }

  /// Adds the cherry-pick label (`cp: stable` or `cp: beta`) to the original PR.
  Future<void> addLabel() async {
    final String label = switch (channel) {
      'stable' => 'cp: stable',
      'beta' => 'cp: beta',
      _ => throw ArgumentError('Invalid channel "$channel". Must be "stable" or "beta".'),
    };
    _info('Adding "$label" label to PR #$pr...');
    await runCmd([
      'gh',
      'api',
      '-X',
      'POST',
      'repos/flutter/flutter/issues/$pr/labels',
      '-F',
      'labels[]=$label',
    ]);
  }

  /// Whether the original PR's merge commit contains the `cp-trigger.yml`
  /// workflow.
  ///
  /// Adding a `cp:` label runs `cp-trigger.yml` from the PR's merge commit, so
  /// for PRs merged before that workflow existed, adding the label does nothing.
  Future<bool> hasCpTrigger() async {
    final String sha = switch (originalPrData) {
      {'mergeCommit': {'oid': final String oid}} => oid,
      _ => throw StateError('Could not find merge commit SHA in PR data'),
    };
    final ProcessResult result = await runCmd([
      'gh',
      'api',
      'repos/flutter/flutter/contents/.github/workflows/cp-trigger.yml?ref=$sha',
      '--silent',
    ], allowFailure: true);
    return result.exitCode == 0;
  }

  /// Runs the `easy-cp.yml` workflow directly via `workflow_dispatch`.
  ///
  /// This is the fallback for PRs merged before `cp-trigger.yml` existed.
  /// Requires write access to flutter/flutter.
  Future<void> dispatchWorkflow() async {
    _info('Running easy-cp.yml for PR #$pr to $channel via workflow_dispatch...');
    await runCmd([
      'gh',
      'workflow',
      'run',
      'easy-cp.yml',
      '-R',
      'flutter/flutter',
      '-f',
      'pr_number=$pr',
      '-f',
      'channel=$channel',
    ]);
  }

  /// Starts the automated cherry-pick, by adding the `cp:` label or, for PRs
  /// merged before `cp-trigger.yml` existed, by dispatching `easy-cp.yml`.
  Future<void> triggerAutomatedCp() async {
    if (await hasCpTrigger()) {
      await addLabel();
    } else {
      _info('PR #$pr was merged before cp-trigger.yml existed; adding a label would do nothing.');
      await dispatchWorkflow();
    }
  }

  Future<GitRemotes>? _remotesFuture;
  late final String _gitHubLogin;

  /// Detects the upstream and fork remotes.
  Future<GitRemotes> detectRemotes() => _remotesFuture ??= _detectRemotes();

  Future<GitRemotes> _detectRemotes() async {
    final ProcessResult remoteResult = await runCmd(['git', 'remote', '-v']);
    final ProcessResult userResult = await runCmd(['gh', 'api', 'user', '--jq', '.login']);
    final String login = (userResult.stdout as String).trim();
    _gitHubLogin = login;
    return parseRemotes(remoteResult.stdout as String, login: login);
  }

  Future<ForkRemote> _requireForkRemote() async {
    final GitRemotes remotes = await detectRemotes();
    final ForkRemote? fork = remotes.fork;
    if (fork == null) {
      final expectedRepo = '$_gitHubLogin/$_flutterRepo';
      throw StateError(
        'No push remote found for "$expectedRepo". '
        'Add a push remote for your fork '
        '(for example: `git remote add fork git@github.com:$expectedRepo.git`) '
        'and try again.',
      );
    }
    return fork;
  }

  /// Dynamically retrieves the release candidate branch name for the target channel.
  ///
  /// Reads the version file `bin/internal/release-candidate-branch.version` from
  /// the remote branch (or falls back to local branch).
  Future<String> getCandidateBranch() async {
    final GitRemotes remotes = await detectRemotes();
    final String upstream = remotes.upstream;
    _info('Locating candidate branch for $channel using remote $upstream...');
    ProcessResult result = await runCmd([
      'git',
      'show',
      '$upstream/$channel:bin/internal/release-candidate-branch.version',
    ], allowFailure: true);
    if (result.exitCode != 0) {
      _error(
        'Warning: Could not read candidate branch from $upstream/$channel. Trying to read locally...',
      );
      result = await runCmd([
        'git',
        'show',
        '$channel:bin/internal/release-candidate-branch.version',
      ], allowFailure: true);
      if (result.exitCode != 0) {
        _error('Error: Failed to locate candidate branch version file.');
        exit(1);
      }
    }
    final String branch = (result.stdout as String).trim();
    _info('Found candidate branch: $branch');
    return branch;
  }

  /// Polls GitHub for the automatically generated cherry-pick PR.
  ///
  /// Looks for an open PR targeting [candidateBranch] that references
  /// the original PR number or title in its title.
  Future<int?> pollForPr(String candidateBranch) async {
    _info('Polling for automated cherry-pick PR targeting $candidateBranch...');
    // The automated cherry-pick runs as two chained workflows (cp-trigger.yml,
    // then easy-cp.yml), which usually takes 1-2 minutes.
    const attempts = 12;
    for (var i = 0; i < attempts; i++) {
      await Future<void>.delayed(const Duration(seconds: 15));
      _info('Polling attempt ${i + 1}/$attempts...');
      final ProcessResult result = await runCmd([
        'gh',
        'pr',
        'list',
        '--state',
        'open',
        '--base',
        candidateBranch,
        '--json',
        'number,title,headRefName,createdAt',
      ]);

      final Object? decoded = jsonDecode(result.stdout as String);
      if (decoded case final List<Object?> prs) {
        for (final prData in prs) {
          if (prData case {'number': final int number, 'title': final String title}) {
            final originalTitle = originalPrData?['title'] as String?;
            if (title.contains(pr.toString()) ||
                (originalTitle != null && title.contains(originalTitle))) {
              return number;
            }
          }
        }
      }
    }
    return null;
  }

  /// Initiates the manual cherry-pick fallback process.
  ///
  /// Checks out a new local branch from the target [candidateBranch] and
  /// attempts to cherry-pick the original merge commit. If conflicts occur,
  /// it prints the conflicted files and exits with code 2.
  Future<int> startManualCp(String candidateBranch) async {
    final GitRemotes remotes = await detectRemotes();
    await _requireForkRemote();
    final String upstream = remotes.upstream;
    _info('Starting manual cherry-pick fallback...');
    await runCmd(['git', 'fetch', upstream, candidateBranch]);

    final branchName = 'cherry-pick-$pr-to-$channel';
    _info('Creating local branch $branchName from $upstream/$candidateBranch...');
    await runCmd(['git', 'checkout', '-B', branchName, '$upstream/$candidateBranch']);

    final String sha = switch (originalPrData) {
      {'mergeCommit': {'oid': final String oid}} => oid,
      _ => throw StateError('Could not find merge commit SHA in PR data'),
    };

    _info('Attempting to cherry-pick commit $sha...');
    final ProcessResult result = await runCmd(['git', 'cherry-pick', sha], allowFailure: true);

    if (result.exitCode == 0) {
      _info('Cherry-pick succeeded without conflicts.');
      return pushAndCreatePr(candidateBranch);
    } else {
      _error('Cherry-pick encountered conflicts!');
      _error(result.stderr);

      final ProcessResult statusResult = await runCmd(['git', 'status', '--porcelain']);
      final statusOutput = statusResult.stdout as String;
      final conflictedFiles = <String>[];

      for (final String line in statusOutput.split('\n')) {
        if (line.length > 3) {
          final String status = line.substring(0, 2);
          final bool isConflicted = status.contains('U') || status == 'AA' || status == 'DD';
          if (isConflicted) {
            conflictedFiles.add(line.substring(3).trim());
          }
        }
      }

      _info('\n=== CONFLICTED FILES ===');
      conflictedFiles.forEach(_info);
      _info('========================\n');
      _info('Please resolve these conflicts in your editor, then run the continue action.');
      exit(2);
    }
  }

  /// Continues the manual cherry-pick after conflicts have been resolved by the user.
  Future<int> continueManualCp(String candidateBranch) async {
    await _requireForkRemote();
    _info('Continuing manual cherry-pick...');
    final ProcessResult statusResult = await runCmd(['git', 'status', '--porcelain']);
    final statusOutput = statusResult.stdout as String;
    if (statusOutput.contains('UU') || statusOutput.startsWith('U')) {
      _error('Error: There are still unresolved conflicts.');
      exit(1);
    }

    try {
      final ProcessResult result = await Process.run(
        'git',
        ['cherry-pick', '--continue'],
        workingDirectory: repoPath,
        environment: <String, String>{'GIT_EDITOR': 'true'},
      );
      if (result.exitCode != 0) {
        _error('Failed to continue cherry-pick.');
        _error('Stdout: ${result.stdout}');
        _error('Stderr: ${result.stderr}');
        exit(1);
      }
    } catch (e) {
      _error('Failed to continue cherry-pick: $e');
      exit(1);
    }

    return pushAndCreatePr(candidateBranch);
  }

  static const Set<String> _knownBotLogins = <String>{
    'auto-submit',
    'flutteractionsbot',
    'fluttergithubbot',
  };

  static bool _isBotLogin(String login, {Object? isBotFlag}) {
    if (isBotFlag == true) {
      return true;
    }
    final String lower = login.toLowerCase();
    return lower.isEmpty ||
        lower.endsWith('[bot]') ||
        lower.endsWith('-autoroll') ||
        lower.endsWith('-bot') ||
        lower.endsWith('-agent') ||
        _knownBotLogins.contains(lower);
  }

  /// Requests reviews on [cpPr] from the original PR's author and approvers.
  ///
  /// Skips the current `gh` user, the [cpPr] author, and bot accounts. Sends
  /// one request per reviewer so failures (for example because an external PR
  /// author is not a repository collaborator) stay isolated and log their own
  /// warning.
  Future<void> requestReviewers(int cpPr) async {
    final ProcessResult userResult = await runCmd([
      'gh',
      'api',
      'user',
      '--jq',
      '.login',
    ], allowFailure: true);
    final ProcessResult cpAuthorResult = await runCmd([
      'gh',
      'pr',
      'view',
      cpPr.toString(),
      '-R',
      'flutter/flutter',
      '--json',
      'author',
      '--jq',
      '.author.login',
    ], allowFailure: true);
    final excludedLower = <String>{
      if (userResult.exitCode == 0) (userResult.stdout as String).trim().toLowerCase(),
      if (cpAuthorResult.exitCode == 0) (cpAuthorResult.stdout as String).trim().toLowerCase(),
    }..remove('');

    final reviewersByLower = <String, String>{};
    void addCandidate(String login, {Object? isBotFlag}) {
      if (_isBotLogin(login, isBotFlag: isBotFlag)) {
        return;
      }
      final String lower = login.toLowerCase();
      if (excludedLower.contains(lower)) {
        return;
      }
      reviewersByLower.putIfAbsent(lower, () => login);
    }

    if (originalPrData case {'author': final Map<Object?, Object?> authorMap}) {
      if (authorMap['login'] case final String author) {
        addCandidate(author, isBotFlag: authorMap['is_bot']);
      }
    }
    if (originalPrData case {'reviews': final List<Object?> reviews}) {
      for (final review in reviews) {
        if (review case {'state': 'APPROVED', 'author': final Map<Object?, Object?> authorMap}) {
          if (authorMap['login'] case final String reviewer) {
            addCandidate(reviewer, isBotFlag: authorMap['is_bot']);
          }
        }
      }
    }

    final List<String> reviewers = reviewersByLower.values.toList();
    if (reviewers.isEmpty) {
      _info('No reviewers to request on PR #$cpPr.');
      return;
    }
    _info('Requesting reviews on PR #$cpPr from ${reviewers.join(', ')}...');
    // One request each so failures stay isolated.
    for (final reviewer in reviewers) {
      final ProcessResult result = await _postReviewers(cpPr, <String>[reviewer]);
      if (result.exitCode != 0) {
        _warnFailedReviewers(cpPr, <String>[reviewer], result.stderr);
      }
    }
  }

  Future<ProcessResult> _postReviewers(int cpPr, List<String> reviewers) {
    return runCmd([
      'gh',
      'api',
      '-X',
      'POST',
      'repos/flutter/flutter/pulls/$cpPr/requested_reviewers',
      for (final String reviewer in reviewers) ...['-f', 'reviewers[]=$reviewer'],
    ], allowFailure: true);
  }

  void _warnFailedReviewers(int cpPr, List<String> failed, Object? stderrText) {
    _error(
      'WARNING: Could not request reviews from ${failed.join(', ')} on PR #$cpPr: '
      '${stderrText.toString().trim()}. Mention them on the PR instead.',
    );
  }

  /// Initial pull request body for a manual cherry-pick of [pr] to [channel].
  ///
  /// Pre-fills `.github/PR_TEMPLATE/PULL_REQUEST_CP_TEMPLATE.md` from `master`
  /// so automation does not close the PR for an empty description before
  /// Phase 4 fills it in.
  Future<String> initialPrBody() async {
    // Release branches can have an outdated template.
    final ProcessResult result = await runCmd([
      'gh',
      'api',
      'repos/flutter/flutter/contents/.github/PR_TEMPLATE/PULL_REQUEST_CP_TEMPLATE.md',
      '-H',
      'Accept: application/vnd.github.raw',
    ], allowFailure: true);
    if (result.exitCode != 0) {
      _error(
        'Warning: Could not fetch the cherry-pick template: ${result.stderr.toString().trim()}',
      );
      return 'Cherry-pick of #$pr to $channel.';
    }
    // The template's "created by automatic cherry pick workflow" line is false
    // for a manual cherry-pick.
    return const LineSplitter()
        .convert(result.stdout as String)
        .where((String line) => !line.contains('automatic cherry pick workflow'))
        .join('\n')
        .replaceAll('<ORIGINAL_PR_NUMBER>', '$pr');
  }

  /// Pushes the local cherry-pick branch and creates a pull request targeting [candidateBranch].
  Future<int> pushAndCreatePr(String candidateBranch) async {
    final ForkRemote fork = await _requireForkRemote();

    final branchName = 'cherry-pick-$pr-to-$channel';
    _info('Pushing branch $branchName to ${fork.name}...');
    await runCmd(['git', 'push', '-u', fork.name, 'HEAD', '--force']);

    final String originalTitle = originalPrData?['title'] as String? ?? '';
    final title = '[$channel] $originalTitle';
    final String body = await initialPrBody();
    _info('Creating pull request: $title...');

    final createCmd = <String>[
      'gh',
      'pr',
      'create',
      '--base',
      candidateBranch,
      '--head',
      '${fork.owner}:$branchName',
      '--title',
      title,
      '--body',
      body,
    ];

    final ProcessResult result = await runCmd(createCmd);

    final String prUrl = (result.stdout as String).trim();
    final String prNumberStr = prUrl.split('/').last;
    final int? prNumber = int.tryParse(prNumberStr);
    if (prNumber == null) {
      _error('Error: Could not parse PR number from URL: $prUrl');
      exit(1);
    }
    _info('Created PR #$prNumber: $prUrl');

    _info('Adding "cp: review" label to PR #$prNumber...');
    await runCmd([
      'gh',
      'api',
      '-X',
      'POST',
      'repos/flutter/flutter/issues/$prNumber/labels',
      '-F',
      'labels[]=cp: review',
    ]);

    return prNumber;
  }
}

void main(List<String> arguments) async {
  int? pr;
  String? channel;
  String? action;
  var repoPath = '.';

  for (var i = 0; i < arguments.length; i++) {
    final String arg = arguments[i];
    if (arg == '--pr' && i + 1 < arguments.length) {
      pr = int.tryParse(arguments[++i]);
    } else if (arg == '--channel' && i + 1 < arguments.length) {
      channel = arguments[++i];
    } else if (arg == '--action' && i + 1 < arguments.length) {
      action = arguments[++i];
    } else if (arg == '--repo-path' && i + 1 < arguments.length) {
      repoPath = arguments[++i];
    }
  }

  if (pr == null ||
      channel == null ||
      action == null ||
      (channel != 'stable' && channel != 'beta')) {
    _error(
      'Usage: dart flutter_cp.dart --pr <pr> --channel <stable|beta> --action <start|continue> [--repo-path <path>]',
    );
    exit(1);
  }

  try {
    final helper = CherryPickHelper(pr: pr, channel: channel, repoPath: repoPath);
    await helper.getOriginalPrDetails();
    final String candidateBranch = await helper.getCandidateBranch();

    if (action == 'start') {
      await helper.triggerAutomatedCp();
      // Wait a bit before polling to let GitHub Actions trigger
      await Future<void>.delayed(const Duration(seconds: 5));
      final int? cpPr = await helper.pollForPr(candidateBranch);
      if (cpPr != null) {
        await helper.requestReviewers(cpPr);
        _info('SUCCESS:AUTOMATED:$cpPr');
        exit(0);
      } else {
        _info('Automated cherry-pick did not create a PR. Falling back to manual...');
        final int manualPr = await helper.startManualCp(candidateBranch);
        await helper.requestReviewers(manualPr);
        _info('SUCCESS:MANUAL:$manualPr');
        exit(0);
      }
    } else if (action == 'continue') {
      final int manualPr = await helper.continueManualCp(candidateBranch);
      await helper.requestReviewers(manualPr);
      _info('SUCCESS:MANUAL:$manualPr');
      exit(0);
    }
  } on StateError catch (e) {
    _error('Error: ${e.message}');
    exit(1);
  }
}

void _info(Object? message) {
  stdout.writeln(message);
}

void _error(Object? message) {
  stderr.writeln(message);
}
