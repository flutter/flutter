// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:io';

import 'package:test/test.dart';

import '../../../.agents/skills/flutter-cherry-pick/scripts/flutter_cp.dart';

void main() {
  group('parseRemotes', () {
    test('prefers user fork remote over collaborator remotes sorted after fork', () {
      const remoteOutput = '''
flutteractionsbot\thttps://github.com/flutteractionsbot/flutter.git (fetch)
flutteractionsbot\thttps://github.com/flutteractionsbot/flutter.git (push)
fork\tgit@github.com:bkonyi/flutter.git (fetch)
fork\tgit@github.com:bkonyi/flutter.git (push)
origin\tgit@github.com:flutter/flutter.git (fetch)
origin\tgit@github.com:flutter/flutter.git (push)
upstream\tgit@github.com:flutter/flutter.git (fetch)
upstream\tgit@github.com:flutter/flutter.git (push)
vonarian\tgit@github.com:Vonarian/flutter.git (fetch)
vonarian\tgit@github.com:Vonarian/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'bkonyi'), (
        upstream: 'upstream',
        fork: (name: 'fork', owner: 'bkonyi'),
      ));
    });

    test('selects origin when origin is user fork and upstream is flutter/flutter', () {
      const remoteOutput = '''
origin\tgit@github.com:alice/flutter.git (fetch)
origin\tgit@github.com:alice/flutter.git (push)
upstream\thttps://github.com/flutter/flutter.git (fetch)
upstream\thttps://github.com/flutter/flutter.git (push)
zoe\tgit@github.com:zoe/flutter.git (fetch)
zoe\tgit@github.com:zoe/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'Alice'), (
        upstream: 'upstream',
        fork: (name: 'origin', owner: 'alice'),
      ));
    });

    test('matches custom fork remote name using login', () {
      const remoteOutput = '''
aardvark\tgit@github.com:other/flutter.git (fetch)
aardvark\tgit@github.com:other/flutter.git (push)
myremote\tgit@github.com:bkonyi/flutter.git (fetch)
myremote\tgit@github.com:bkonyi/flutter.git (push)
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\thttps://github.com/flutter/flutter.git (push)
zebra\tgit@github.com:other2/flutter.git (fetch)
zebra\tgit@github.com:other2/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'bkonyi'), (
        upstream: 'origin',
        fork: (name: 'myremote', owner: 'bkonyi'),
      ));
    });

    test('returns null fork when no remote matches login', () {
      const remoteOutput = '''
origin\tgit@github.com:flutter/flutter.git (fetch)
origin\tgit@github.com:flutter/flutter.git (push)
vonarian\tgit@github.com:Vonarian/flutter.git (fetch)
vonarian\tgit@github.com:Vonarian/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'bkonyi'), (upstream: 'origin', fork: null));
    });

    test('returns null fork for renamed forks and custom SSH host aliases', () {
      const remoteOutput = '''
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\thttps://github.com/flutter/flutter.git (push)
renamed\tgit@github.com:bkonyi/flutter-fork.git (fetch)
renamed\tgit@github.com:bkonyi/flutter-fork.git (push)
work\tgit@github-work:bkonyi/flutter.git (fetch)
work\tgit@github-work:bkonyi/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'bkonyi'), (upstream: 'origin', fork: null));
    });

    test('ignores non-flutter repositories and non-GitHub remotes', () {
      const remoteOutput = '''
aempty\thttps://github.com/bkonyi/.git (fetch)
aempty\thttps://github.com/bkonyi/.git (push)
alocal\t/tmp/github.com/bkonyi/flutter.git (fetch)
alocal\t/tmp/github.com/bkonyi/flutter.git (push)
alookalike\tgit@notgithub.com:bkonyi/flutter.git (fetch)
alookalike\tgit@notgithub.com:bkonyi/flutter.git (push)
anested\thttps://github.com/bkonyi/extra/flutter.git (fetch)
anested\thttps://github.com/bkonyi/extra/flutter.git (push)
engine\tgit@github.com:bkonyi/engine.git (fetch)
engine\tgit@github.com:bkonyi/engine.git (push)
fork\thttps://notgithub.com/bkonyi/flutter.git (fetch)
fork\thttps://notgithub.com/bkonyi/flutter.git (push)
goog\thttps://flutter.googlesource.com/mirrors/flutter (fetch)
goog\thttps://flutter.googlesource.com/mirrors/flutter (push)
myfork\tgit@github.com:bkonyi/flutter.git (fetch)
myfork\tgit@github.com:bkonyi/flutter.git (push)
origin\tgit@github.com:flutter/flutter.git (fetch)
origin\tgit@github.com:flutter/flutter.git (push)
upstream\thttps://github.com/flutter/extra/flutter.git (fetch)
upstream\thttps://github.com/flutter/extra/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'bkonyi'), (
        upstream: 'origin',
        fork: (name: 'myfork', owner: 'bkonyi'),
      ));
    });

    test('supports ssh.github.com URLs with explicit port', () {
      const remoteOutput = '''
origin\tssh://git@ssh.github.com:443/bkonyi/flutter.git (fetch)
origin\tssh://git@ssh.github.com:443/bkonyi/flutter.git (push)
upstream\tssh://git@ssh.github.com:443/flutter/flutter.git (fetch)
upstream\tssh://git@ssh.github.com:443/flutter/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'bkonyi'), (
        upstream: 'upstream',
        fork: (name: 'origin', owner: 'bkonyi'),
      ));
    });

    test('prefers upstream over origin regardless of remote ordering', () {
      const remoteOutput = '''
upstream\thttps://github.com/flutter/flutter/ (fetch)
upstream\thttps://github.com/flutter/flutter/ (push)
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\thttps://github.com/flutter/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'bkonyi'), (upstream: 'upstream', fork: null));
    });

    test('supports single remote fetching upstream and pushing to user fork', () {
      const remoteOutput = '''
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\tgit@github.com:bkonyi/flutter.git (push)
''';

      expect(parseRemotes(remoteOutput, login: 'bkonyi'), (
        upstream: 'origin',
        fork: (name: 'origin', owner: 'bkonyi'),
      ));
    });

    test('ignores no_push push URLs on upstream and fork remotes', () {
      const withFallbackFork = '''
fork\tgit@github.com:bkonyi/flutter.git (fetch)
fork\tno_push (push)
myfork\tgit@github.com:bkonyi/flutter.git (fetch)
myfork\tgit@github.com:bkonyi/flutter.git (push)
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\tno_push (push)
''';

      expect(parseRemotes(withFallbackFork, login: 'bkonyi'), (
        upstream: 'origin',
        fork: (name: 'myfork', owner: 'bkonyi'),
      ));

      const onlyNoPushFork = '''
fork\tgit@github.com:bkonyi/flutter.git (fetch)
fork\tno_push (push)
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\tno_push (push)
''';

      expect(parseRemotes(onlyNoPushFork, login: 'bkonyi'), (upstream: 'origin', fork: null));
    });
  });

  group('CherryPickHelper.detectRemotes', () {
    test('resolves remotes from gh api user login and caches result', () async {
      const remoteOutput = '''
aardvark\tgit@github.com:other/flutter.git (fetch)
aardvark\tgit@github.com:other/flutter.git (push)
myremote\tgit@github.com:bkonyi/flutter.git (fetch)
myremote\tgit@github.com:bkonyi/flutter.git (push)
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\thttps://github.com/flutter/flutter.git (push)
''';

      final helper = _FakeCherryPickHelper(remoteOutput: remoteOutput, ghUserLogin: 'bkonyi\n');
      expect(await helper.detectRemotes(), (
        upstream: 'origin',
        fork: (name: 'myremote', owner: 'bkonyi'),
      ));
      expect(await helper.detectRemotes(), (
        upstream: 'origin',
        fork: (name: 'myremote', owner: 'bkonyi'),
      ));
      expect(helper.recordedCommands, hasLength(2));
    });
  });

  group('CherryPickHelper manual CP fork requirement', () {
    const upstreamOnlyRemotes = '''
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\thttps://github.com/flutter/flutter.git (push)
''';

    test(
      'pushAndCreatePr passes --head when single remote fetches upstream and pushes to user fork',
      () async {
        const remoteOutput = '''
origin\thttps://github.com/flutter/flutter.git (fetch)
origin\tgit@github.com:bkonyi/flutter.git (push)
''';

        final helper = _FakeCherryPickHelper(remoteOutput: remoteOutput, ghUserLogin: 'bkonyi\n')
          ..originalPrData = <String, Object?>{'title': 'Fix widget crash'};

        expect(await helper.pushAndCreatePr('flutter-3.41-candidate.0'), 99999);
        expect(
          helper.recordedCommands,
          containsAllInOrder(<Object>[
            <String>['git', 'push', '-u', 'origin', 'HEAD', '--force'],
            containsAllInOrder(<String>[
              'gh',
              'pr',
              'create',
              '--head',
              'bkonyi:cherry-pick-12345-to-stable',
            ]),
          ]),
        );
      },
    );

    test('pushAndCreatePr fails fast without pushing when no user fork remote exists', () async {
      final helper = _FakeCherryPickHelper(
        remoteOutput: upstreamOnlyRemotes,
        ghUserLogin: 'bkonyi\n',
      )..originalPrData = <String, Object?>{'title': 'Fix widget crash'};

      await expectLater(
        () => helper.pushAndCreatePr('flutter-3.41-candidate.0'),
        throwsA(
          isA<StateError>().having(
            (StateError e) => e.message,
            'message',
            allOf(contains('bkonyi/flutter'), contains('git remote add')),
          ),
        ),
      );
      expect(helper.recordedCommands, <List<String>>[
        <String>['git', 'remote', '-v'],
        <String>['gh', 'api', 'user', '--jq', '.login'],
      ]);
    });

    test('startManualCp fails fast before fetching or checking out when no fork exists', () async {
      final helper = _FakeCherryPickHelper(
        remoteOutput: upstreamOnlyRemotes,
        ghUserLogin: 'bkonyi\n',
      );

      await expectLater(
        () => helper.startManualCp('flutter-3.41-candidate.0'),
        throwsA(isA<StateError>()),
      );
      expect(helper.recordedCommands, <List<String>>[
        <String>['git', 'remote', '-v'],
        <String>['gh', 'api', 'user', '--jq', '.login'],
      ]);
    });

    test('continueManualCp fails fast before continuing cherry-pick when no fork exists', () async {
      final helper = _FakeCherryPickHelper(
        remoteOutput: upstreamOnlyRemotes,
        ghUserLogin: 'bkonyi\n',
      );

      await expectLater(
        () => helper.continueManualCp('flutter-3.41-candidate.0'),
        throwsA(isA<StateError>()),
      );
      expect(helper.recordedCommands, <List<String>>[
        <String>['git', 'remote', '-v'],
        <String>['gh', 'api', 'user', '--jq', '.login'],
      ]);
    });
  });
}

class _FakeCherryPickHelper extends CherryPickHelper {
  _FakeCherryPickHelper({required this.ghUserLogin, required this.remoteOutput})
    : super(pr: 12345, channel: 'stable', repoPath: '.');

  final String ghUserLogin;
  final String remoteOutput;
  final recordedCommands = <List<String>>[];

  @override
  Future<ProcessResult> runCmd(List<String> cmd, {bool allowFailure = false}) async {
    recordedCommands.add(cmd);
    if (cmd case ['git', 'remote', '-v']) {
      return ProcessResult(0, 0, remoteOutput, '');
    }
    if (cmd case ['gh', 'api', 'user', '--jq', '.login']) {
      return ProcessResult(0, 0, ghUserLogin, '');
    }
    if (cmd case ['git', 'push', ...]) {
      return ProcessResult(0, 0, '', '');
    }
    if (cmd case ['gh', 'pr', 'create', ...]) {
      return ProcessResult(0, 0, 'https://github.com/flutter/flutter/pull/99999\n', '');
    }
    if (cmd case [
      'gh',
      'api',
      'repos/flutter/flutter/contents/.github/PR_TEMPLATE/PULL_REQUEST_CP_TEMPLATE.md',
      ...,
    ]) {
      return ProcessResult(0, 0, 'Cherry-pick of #<ORIGINAL_PR_NUMBER>', '');
    }
    if (cmd case ['gh', 'api', '-X', 'POST', ...]) {
      return ProcessResult(0, 0, '', '');
    }
    throw UnsupportedError('Unexpected command: $cmd');
  }
}
