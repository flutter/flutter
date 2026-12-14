// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// The shards under Bazel.
//
// `dart dev/bots/test.dart --bazel` -- or a SHARD or SUBSHARD name with a
// `_bazel` suffix, `SHARD=framework_tests SUBSHARD=widgets_bazel`, which is
// how a .ci.yaml target opts in without a change to the flutter_drone
// recipe, which passes the names through as they are -- runs the
// framework_tests and tool shards' tests that have Bazel targets with
//
//   bazelisk test --config=prebuilt_engine <targets>
//
// from the repository root: the tests compiled and run by the repository's
// Bazel rules (build_defs/dart) against the prebuilt engine the flutter tool
// laid in bin/cache -- the same flutter_tester, Dart SDK and platform kernels
// `flutter test` runs them with (build_defs/repositories/flutter_bin_cache.bzl,
// which checks the cache's stamps against bin/cache/engine.stamp and says to
// run `flutter precache` when they differ) -- so that no engine checkout or
// build is needed. The test files of a shard that have no Bazel target (a
// BUILD file's exclusions: tests of the repository's own scripts, a
// browser's) run through `flutter test` and `dart test` as they do without
// --bazel (a remainder of nothing but files the host skips whole is no
// failure: `allowNoTests`), so that a shard covers the same files either
// way; the steps that are not a package's tests (the test harness checks,
// `dart fix` goldens, Gradle unit tests, app builds) run as before as well.
// One `bazelisk test` runs a shard's targets; numbered subshards slice the
// same file lists as without --bazel.
//
// Bazel's state goes where engine/src/flutter/build/bazel/bazel_ci.py keeps
// it for this checkout (.bazel_ci/ for a developer, the task's temporary
// directory on a bot, BAZEL_CI_HOME overriding both); bazelisk is the one on
// PATH, the engine checkout's (DEPS' download_bazelisk) or a download of the
// release DEPS pins. See engine/src/flutter/build/bazel/README.md.

import 'dart:ffi' show Abi;
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as path;

import 'luci_resultdb.dart';
import 'run_command.dart';
import 'tool_subsharding.dart';
import 'utils.dart';

/// The bazelisk release [findBazelisk] downloads when the host has none: the
/// version DEPS pins for the engine's builders (third_party/bazelisk).
const String kBazeliskVersion = '1.30.0';

/// The SHA-256 digests of the release's binaries, by host.
const Map<Abi, String> _bazeliskDigests = <Abi, String>{
  Abi.linuxX64: 'a248ae2b2b62b5baebb748f6fba7203bff1a27e5d01b55399a8406744cb539e8',
  Abi.linuxArm64: 'b2bcc040c213b44586b121bda6d983c35df121b917c3a7a66fb16f2fa0df1a4f',
  Abi.macosX64: 'a0e6468b0c6b812f782d8cbfb05824121f6980c0bd70aaa1774fb8272bb7b2ad',
  Abi.macosArm64: '555d2ff912ccd336d0060bdb5251ef2f62629c6f8fbadb59005a45d5625793ec',
};

/// The release asset for a host, as GitHub names it.
String bazeliskAssetName(Abi abi) {
  return switch (abi) {
    Abi.linuxX64 => 'bazelisk-linux-amd64',
    Abi.linuxArm64 => 'bazelisk-linux-arm64',
    Abi.macosX64 => 'bazelisk-darwin-amd64',
    Abi.macosArm64 => 'bazelisk-darwin-arm64',
    _ => throw UnsupportedError('No bazelisk release is pinned for $abi.'),
  };
}

/// Where Bazel keeps this checkout's state: the output root and bazelisk's
/// download of Bazel.
///
/// What bazel_ci.py (engine/src/flutter/build/bazel) chooses, so that the
/// two share a server and its caches: the checkout's `.bazel_ci/`, which git
/// ignores, for a developer; on a bot the task's temporary directory
/// (TMPDIR, which swarming removes with the task -- the recipe clobbers the
/// checkout before every build, and an output root under it made that take
/// an hour); BAZEL_CI_HOME overrides both. On a bot the TMPDIR of the
/// actions Bazel runs there is under it too ([bazelEnvironment]).
String bazelHome() {
  final String? override = Platform.environment['BAZEL_CI_HOME'];
  if (override != null && override.isNotEmpty) {
    return override;
  }
  if (isLuci) {
    final String? luciContext = Platform.environment['LUCI_CONTEXT'];
    final String taskTemporaryDirectory =
        Platform.environment['TMPDIR'] ??
        (luciContext == null
            ? Directory.systemTemp.path
            : path.dirname(path.absolute(luciContext)));
    return path.join(taskTemporaryDirectory, 'bazel_ci');
  }
  return path.join(flutterRoot, '.bazel_ci');
}

/// The build setting that names the Gradle home the tests that build for
/// Android share (build_defs/android/build_tools.bzl).
const String kBazelGradleHomeFlag = '//build_defs/android:gradle_home';

/// The Gradle home the tests of a shard share ([BazelShard.shareGradleHome]):
/// `gradle/` under [bazelHome], beside Bazel's own state and as long-lived.
String bazelGradleHome() => path.join(bazelHome(), 'gradle');

/// Bazel's startup options: the output root under [bazelHome]; on a bot a
/// server that exits five minutes after its last command (the recipe's
/// process cleanup does not know it, and it would idle into the next task).
List<String> bazelStartupOptions() {
  return <String>[
    '--output_user_root=${path.join(bazelHome(), 'output')}',
    if (isLuci) '--max_idle_secs=300',
  ];
}

/// The directory under a bot's [bazelHome] that is TMPDIR for the Bazel
/// commands, and through them for the actions Bazel runs on the bot
/// ([bazelEnvironment]). bazel_ci.py's BOT_ACTIONS_TMP.
const String kBazelBotActionsTmp = 'tmp';

/// The environment variables the Bazel commands set, as bazel_ci.py's
/// bazel_environment has them: bazelisk's download of Bazel under [home]
/// ([bazelHome] by default), and on a bot ([onBot]; [isLuci] by default)
/// TMPDIR as well -- a directory under [home], beside the output root, in
/// place of the task's temporary directory, which holds the output root.
///
/// Bazel hands its own TMPDIR to the actions it runs on the machine, and
/// its sandbox makes that directory writable for them: with the task's,
/// every test of a shard could write into the output root -- into the
/// repositories Bazel fetched, which are other tests' inputs. Off a bot the
/// output root is under the checkout, where the sandbox lets nothing write.
/// What such a write cost the engine's builders, whose tests run on other
/// machines and are sent their inputs, is told at bazel_environment.
Map<String, String> bazelEnvironment({bool? onBot, String? home}) {
  onBot ??= isLuci;
  home ??= bazelHome();
  return <String, String>{
    'BAZELISK_HOME': path.join(home, 'bazelisk'),
    if (onBot) 'TMPDIR': path.join(home, kBazelBotActionsTmp),
  };
}

/// [bazelEnvironment] for a command about to start: a TMPDIR among the
/// variables (a bot's) is made first, since Bazel does not make the
/// directory it hands its local actions. A dry run starts no command and
/// makes nothing.
Map<String, String> bazelCommandEnvironment({bool? onBot, String? home}) {
  final Map<String, String> environment = bazelEnvironment(onBot: onBot, home: home);
  final String? tmp = environment['TMPDIR'];
  if (tmp != null && !dryRun) {
    Directory(tmp).createSync(recursive: true);
  }
  return environment;
}

/// The pull request whose presubmit this is, when the run can send images to
/// Flutter Gold: a swarming task with `goldctl`, a `GOLD_TRYJOB` that names
/// the pull request (`refs/pull/<number>/head`), and the main branch as its
/// base -- the conditions under which flutter_goldens uploads from
/// `flutter test` (FlutterPreSubmitFileComparator.isForEnvironment). Null
/// anywhere else.
String? goldTryjobChangelist([Map<String, String>? environment]) {
  environment ??= Platform.environment;
  if (!environment.containsKey('SWARMING_TASK_ID') || !environment.containsKey('GOLDCTL')) {
    return null;
  }
  final String? branch = environment['GIT_BRANCH'];
  if (branch != 'main' && branch != 'master') {
    return null;
  }
  return RegExp(r'^refs/pull/(\d+)/head$').firstMatch(environment['GOLD_TRYJOB'] ?? '')?.group(1);
}

/// `bazelisk test`'s options: the prebuilt engine; every target built and
/// run whatever fails, failures' output only; the targets of another host
/// skipped rather than refused (the tool's apple shard is declared on every
/// host); the bots' .bazelrc config, remote execution, sandbox location and
/// caches.
///
/// The golden comparisons (`//build_defs/dart:golden_comparisons`): a test
/// compares its images with those Flutter Gold accepts. They are on off a
/// bot, where an image that is none of them fails its test
/// (`//build_defs/dart:golden_mismatch`, `fail` by default), and in a pull
/// request's presubmit that can reach Gold ([goldTryjobChangelist]). There
/// the expectations are the pull request's (FLUTTER_GOLD_CHANGELIST,
/// build_defs/repositories/gold.bzl), such an image passes its test
/// (`golden_mismatch=pass`) and is sent to Gold afterwards
/// ([BazelShard.run]), and the verdict is Gold's check on the pull request,
/// as with `flutter test`. Any other bot compares nothing: post-submit's
/// part is to send every image to Gold, which the Bazel shards do not do
/// yet.
List<String> bazelTestOptions() {
  final String? changelist = isLuci ? goldTryjobChangelist() : null;
  return <String>[
    if (isLuci) '--config=ci',
    if (isLuci && changelist == null) '--no//build_defs/dart:golden_comparisons',
    if (changelist != null) ...<String>[
      '--repo_env=FLUTTER_GOLD_CHANGELIST=$changelist',
      '--//build_defs/dart:golden_mismatch=pass',
    ],
    '--config=prebuilt_engine',
    '--keep_going',
    '--test_output=errors',
    '--skip_incompatible_explicit_targets',
    ...bazelRbeOptions(),
    ..._botSandboxOptions(),
    ...bazelBotCacheOptions(),
  ];
}

/// Whether a Linux bot's shard builds on RBE when nothing says otherwise:
/// the default [bazelRbeOptions] applies under `--bazel-rbe`,
/// `--no-bazel-rbe` and [kBazelRbeEnvironmentVariable].
const bool kBazelRbeOnBots = true;

/// The environment variable that turns remote execution off for a run on a
/// bot: `FLUTTER_BAZEL_RBE=0`. (The engine's builds follow their flags alone:
/// bazel_ci.py's rbe_flag.)
const String kBazelRbeEnvironmentVariable = 'FLUTTER_BAZEL_RBE';

bool? _bazelRbe;

/// `--bazel-rbe`: the shard builds on RBE, bot or not (a developer needs
/// `gcloud auth application-default login` for the instance; a Linux host
/// either way).
void enableBazelRbe() {
  _bazelRbe = true;
}

/// `--no-bazel-rbe`: the shard builds on this machine alone.
void disableBazelRbe() {
  _bazelRbe = false;
}

/// `--config=rbe` on a Linux host: the root .bazelrc's remote execution on
/// Flutter's RBE instance, what bazel_ci.py's rbe_options gives a Linux
/// bot's engine builds. A shard's kernel compiles -- one per test file,
/// against the prebuilt platform -- run on the workers, 200 at a time, and
/// stay in the instance's cache for every later build of the same inputs
/// (a retry, a rebase that touches nothing of theirs); so do the headless
/// tests, the framework's under flutter_tester, the pure-Dart packages' and
/// the tool's unit tests (its general shard and the hermetic half of its
/// commands shard, but for the four files their suites name), of which the
/// bot then downloads the logs and the results, not the kernels. The tests
/// tagged no-remote-exec stay on the bot (dart_test.bzl, flutter_test.bzl:
/// those that may reach the network, drive a browser or a display, or run
/// a tool of the host -- the tool's other shards), and a dart_test's
/// compile stays with it, the tag being the target's: those shards compile
/// their tests' kernels on the bot.
/// Never on another host: the workers are Linux x64. Otherwise as the flags
/// say ([rbe]: `--bazel-rbe` / `--no-bazel-rbe`), else on a bot unless
/// [kBazelRbeEnvironmentVariable] says `0` -- [kBazelRbeOnBots] -- and never
/// for a developer unasked, whose `gcloud` credentials the config would need.
List<String> bazelRbeOptions({
  bool? onBot,
  bool? onLinux,
  Map<String, String>? environment,
  bool? rbe,
}) {
  onBot ??= isLuci;
  onLinux ??= Platform.isLinux;
  environment ??= Platform.environment;
  rbe ??= _bazelRbe;
  if (!onLinux) {
    return const <String>[];
  }
  rbe ??=
      onBot &&
      kBazelRbeOnBots &&
      !const <String>{'0', 'false', 'no'}.contains(environment[kBazelRbeEnvironmentVariable]);
  return rbe ? const <String>['--config=rbe'] : const <String>[];
}

/// `--sandbox_base=/dev/shm` on a bot with a tmpfs of 16 GB or more there
/// (bazel_ci.py's bot_sandbox_options): the trees the sandboxes lay cost a
/// bot's network disk minutes to remove.
List<String> _botSandboxOptions() {
  if (!isLuci || !Platform.isLinux) {
    return const <String>[];
  }
  const base = '/dev/shm';
  if (!Directory(base).existsSync()) {
    return const <String>[];
  }
  final ProcessResult df = Process.runSync('df', <String>['-k', '--output=size', base]);
  if (df.exitCode != 0) {
    return const <String>[];
  }
  final int? kilobytes = int.tryParse((df.stdout as String).trim().split('\n').last.trim());
  if (kilobytes == null || kilobytes < 16 * 1024 * 1024) {
    return const <String>[];
  }
  return const <String>['--sandbox_base=$base'];
}

/// What a bot's Bazel commands say about the two caches the root .bazelrc
/// keeps in the home directory. A bot's home outlives its tasks -- a Mac
/// bot's for years -- and nothing there bounds either cache: Bazel collects
/// them in a server that has idled for five minutes, and a bot's exits after
/// five idle minutes or with its task. So a shard on a bot has no disk cache
/// ([build]: only a command that builds takes the option). A shard is one
/// build, which nothing reads a cache for again; on a Mac, where the kernels
/// are compiled on the bot, the cache would only take a second copy of each.
/// (An engine build keeps one in its task's directory, for the test steps
/// that follow its install: bazel_ci.py's bot_cache_options.) The repo
/// contents cache is off, for the query and `bazel info` too: the query is a
/// shard's first command and fetches repositories of its own. The repository
/// cache stays in the home directory: downloads by their sha256, checked
/// when read. Nothing off a bot ([onBot]), where the home directory's caches
/// are the developer's.
List<String> bazelBotCacheOptions({bool? onBot, bool build = true}) {
  onBot ??= isLuci;
  if (!onBot) {
    return const <String>[];
  }
  return <String>[if (build) '--disk_cache=', '--repo_contents_cache='];
}

/// bazelisk: what BAZELISK names, else the one on PATH, else the engine
/// checkout's (third_party/bazelisk, DEPS' download_bazelisk), else a
/// download of release [kBazeliskVersion] under [bazelHome], checked against
/// its digest. Null, an error reported, when there is none to be had.
Future<String?> findBazelisk() async {
  if (dryRun) {
    return 'bazelisk';
  }
  final String? named = Platform.environment['BAZELISK'];
  if (named != null && named.isNotEmpty) {
    return named;
  }
  final executable = 'bazelisk$exe';
  final String searchPath = Platform.environment['PATH'] ?? '';
  for (final String directory in searchPath.split(Platform.isWindows ? ';' : ':')) {
    if (directory.isNotEmpty && File(path.join(directory, executable)).existsSync()) {
      return path.join(directory, executable);
    }
  }
  final String synced = path.join(
    flutterRoot,
    'engine',
    'src',
    'flutter',
    'third_party',
    'bazelisk',
    executable,
  );
  if (File(synced).existsSync()) {
    return synced;
  }
  return _downloadBazelisk();
}

/// The pauses between the attempts at a download a shard cannot do without
/// (bazelisk itself, and Bazel through it): three attempts in all.
const List<Duration> kBazelDownloadPauses = <Duration>[Duration(seconds: 5), Duration(seconds: 20)];

/// Runs [attempt] until it says true: once, and once more after each of
/// [pauses]. Whether an attempt did. [onRetry] hears of each failure that
/// another attempt follows, with how many have failed and the pause before
/// the next; [sleep] is the wait, a test's to replace.
Future<bool> retried(
  Future<bool> Function() attempt, {
  required List<Duration> pauses,
  void Function(int failures, Duration pause)? onRetry,
  Future<void> Function(Duration pause) sleep = Future<void>.delayed,
}) async {
  for (var failures = 0; ; failures += 1) {
    if (await attempt()) {
      return true;
    }
    if (failures >= pauses.length) {
      return false;
    }
    onRetry?.call(failures + 1, pauses[failures]);
    await sleep(pauses[failures]);
  }
}

/// Has [bazelisk] fetch the Bazel that .bazelversion names, if it has not
/// yet: `bazelisk --version`, which needs the binary and nothing else.
/// bazelisk downloads Bazel at its first command, once, and a connection
/// that is reset while the file comes fails that command -- on a bot, whose
/// task starts with no Bazel, the whole shard (a presubmit's Linux
/// build_tests_1_5 ended so, three minutes in: "could not download Bazel ...
/// connection reset by peer"). So the download is asked for here, up to three
/// times ([kBazelDownloadPauses]); the commands after it find the binary.
/// False, an error reported, when none got it.
Future<bool> ensureBazel(String bazelisk) async {
  ProcessResult? last;
  final bool got = await retried(
    () async {
      last = await Process.run(
        bazelisk,
        const <String>['--version'],
        workingDirectory: flutterRoot,
        environment: bazelCommandEnvironment(),
      );
      return last!.exitCode == 0;
    },
    pauses: kBazelDownloadPauses,
    onRetry: (int failures, Duration pause) {
      printProgress(
        '${yellow}bazelisk did not get Bazel (attempt $failures): '
        '${_lastLine('${last!.stderr}')}; again in ${pause.inSeconds} s$reset',
      );
    },
  );
  if (!got) {
    foundError(<String>[
      '${red}bazelisk could not get Bazel in ${kBazelDownloadPauses.length + 1} attempts.$reset',
      '${last?.stderr}'.trim(),
    ]);
  }
  return got;
}

String _lastLine(String text) {
  final List<String> lines = text.trim().split('\n');
  return lines.isEmpty ? '' : lines.last.trim();
}

Future<String?> _downloadBazelisk() async {
  final abi = Abi.current();
  final String? digest = _bazeliskDigests[abi];
  if (digest == null) {
    foundError(<String>[
      '${red}No bazelisk for this host ($abi).$reset',
      'Install bazelisk (https://github.com/bazelbuild/bazelisk#installation) or name one in BAZELISK.',
    ]);
    return null;
  }
  final file = File(path.join(bazelHome(), 'bazelisk', 'bazelisk-$kBazeliskVersion$exe'));
  if (file.existsSync() && sha256.convert(file.readAsBytesSync()).toString() == digest) {
    return file.path;
  }
  final url = Uri.https(
    'github.com',
    '/bazelbuild/bazelisk/releases/download/v$kBazeliskVersion/${bazeliskAssetName(abi)}',
  );
  printProgress('Downloading bazelisk $kBazeliskVersion from $url');
  final client = HttpClient();
  Uint8List? bytes;
  var problem = '';
  try {
    // A connection that fails while the file comes is tried again, as
    // [ensureBazel] has bazelisk's own download tried again.
    await retried(
      () async {
        try {
          final HttpClientRequest request = await client.getUrl(url);
          final HttpClientResponse response = await request.close();
          if (response.statusCode != HttpStatus.ok) {
            await response.drain<void>();
            problem = 'HTTP ${response.statusCode}';
            return false;
          }
          final builder = BytesBuilder(copy: false);
          await response.forEach(builder.add);
          bytes = builder.takeBytes();
          return true;
        } on IOException catch (error) {
          problem = '$error';
          return false;
        }
      },
      pauses: kBazelDownloadPauses,
      onRetry: (int failures, Duration pause) {
        printProgress(
          '${yellow}Downloading $url failed (attempt $failures): $problem; '
          'again in ${pause.inSeconds} s$reset',
        );
      },
    );
  } finally {
    client.close();
  }
  final downloaded = bytes;
  if (downloaded == null) {
    foundError(<String>[
      '${red}Downloading $url failed: $problem.$reset',
      'Install bazelisk (https://github.com/bazelbuild/bazelisk#installation) or name one in BAZELISK.',
    ]);
    return null;
  }
  final actual = sha256.convert(downloaded).toString();
  if (actual != digest) {
    foundError(<String>[
      '${red}The download of $url has SHA-256 $actual, not the pinned $digest.$reset',
    ]);
    return null;
  }
  file.parent.createSync(recursive: true);
  final partial = File('${file.path}.part');
  partial.writeAsBytesSync(downloaded, flush: true);
  if (!Platform.isWindows) {
    final ProcessResult chmod = Process.runSync('chmod', <String>['+x', partial.path]);
    if (chmod.exitCode != 0) {
      foundError(<String>['${red}chmod +x ${partial.path} failed: ${chmod.stderr}$reset']);
      return null;
    }
  }
  partial.renameSync(file.path);
  return file.path;
}

/// The test files under [root]'s [directory] (`test` by default), as paths
/// relative to [root], sorted: what `flutter test` and `dart test` run in
/// [root] (every `*_test.dart` beneath it).
List<String> testFilesUnder(String root, [String directory = 'test']) {
  final tests = Directory(path.join(root, directory));
  if (!tests.existsSync()) {
    return const <String>[];
  }
  return tests
      .listSync(recursive: true)
      .whereType<File>()
      .map<String>((File file) => path.relative(file.path, from: root))
      .where((String file) => path.basename(file).endsWith('_test.dart'))
      .toList()
    ..sort();
}

/// The Bazel target of the test file [file] (a path relative to the
/// repository root, or absolute) under the test suites of the package
/// [package] (`packages/flutter_tools`): `//<package>:<name>`, the name the
/// file's path relative to the package's directory, `.dart` dropped and
/// slashes to underscores (build_defs/dart/dart_test.bzl's dart_tests,
/// flutter_test.bzl's flutter_tests, which declare one target per file).
String bazelTestTarget(String package, String file) {
  final String packageDirectory = bazelPackageDirectory(package);
  final String absolute = path.join(flutterRoot, file);
  if (!path.isWithin(packageDirectory, absolute)) {
    throw ArgumentError('$file is not under //$package.');
  }
  final String relative = path.posix.joinAll(
    path.split(path.relative(absolute, from: packageDirectory)),
  );
  if (!relative.endsWith('.dart')) {
    throw ArgumentError('$file is not a Dart file.');
  }
  return '//$package:${relative.substring(0, relative.length - '.dart'.length).replaceAll('/', '_')}';
}

/// The directory of the Bazel package [package] (`packages/flutter_tools`)
/// under [root] (the repository root, [flutterRoot]), in the host's
/// separators: a label's segments are always slash-separated.
String bazelPackageDirectory(String package, {String? root}) {
  return path.joinAll(<String>[root ?? flutterRoot, ...path.posix.split(package)]);
}

/// The package of a target label: `//packages/flutter_tools:general_shard` is
/// `packages/flutter_tools`'s.
String bazelPackageOf(String label) {
  if (!label.startsWith('//') || !label.contains(':')) {
    throw ArgumentError('$label is not an absolute label.');
  }
  return label.substring(2, label.indexOf(':'));
}

/// Whether the tests [targets] stand under Bazel for a step that is not a
/// package's tests ([BazelShard.coverStep]): the step has tests, and
/// [available], the suite's tests by label, has every one of them. With one
/// missing the whole step runs as without --bazel, not the rest of it: the
/// step's command builds for every platform in one go. [available] is null
/// when nothing was queried (a dry run), which takes the suite to have them
/// all.
bool bazelCoversStep(List<String> targets, Set<String>? available) {
  return targets.isNotEmpty && (available == null || targets.every(available.contains));
}

/// A numbered subshard's part of a suite whose tests are batches of files
/// (the framework's tests in a browser,
/// `//packages/flutter/test:web_canvaskit_tests`): every [total]th of
/// [tests] in the order of their labels, from the [index]th (1 to [total]).
///
/// Without --bazel such a shard takes its slice of the files. The batches
/// are fixed in the BUILD files, so a subshard takes whole batches, and
/// striding through the sorted labels gives each subshard batches of every
/// large directory rather than one directory's all.
List<String> bazelSuiteSlice(Iterable<String> tests, {required int index, required int total}) {
  if (total < 1 || index < 1 || index > total) {
    throw ArgumentError('$index is not a subshard of $total.');
  }
  final List<String> sorted = tests.toList()..sort();
  return <String>[for (var i = index - 1; i < sorted.length; i += total) sorted[i]];
}

/// What a shard runs of a suite whose tests are parts of the shard itself
/// ([BazelShard.addParts]): the tests [select] takes of [tests], which it is
/// given in the order of their labels.
///
/// The long-running web shard's parts are numbered in their names with as
/// many digits each (`web_long_running_07`), so that order is the parts'
/// own, and a numbered subshard's contiguous share of them
/// ([selectIndexOfTotalSubshard]) is the share of the shard's runs it takes
/// without --bazel, where a part is a run.
List<String> bazelSuiteParts(
  Iterable<String> tests,
  List<String> Function(List<String> parts) select,
) {
  return select(tests.toList()..sort());
}

/// The test files of [files] that no batch of a suite names, in the order
/// of [files]: [files] are a step's own list, paths relative to
/// [packageDirectory] (the project's, by its repository path:
/// `packages/flutter`), and [batchFiles] the labels of the files the
/// suite's batches run (`//packages/flutter/test/material:cupertino/x_test.dart`;
/// a `bazelisk query` of the batches' `data`).
///
/// A batch's files are a glob of its directory's BUILD file, so a new test
/// file of a directory is in a batch at once. The files of a new directory
/// are in none until the directory has a BUILD file and the suites name it:
/// those run as they do without --bazel ([BazelShard.addBatches]).
List<String> bazelFilesWithoutBatch(
  Iterable<String> files,
  Iterable<String> batchFiles, {
  required String packageDirectory,
}) {
  final batched = <String>{
    for (final String label in batchFiles)
      if (label.startsWith('//') && label.contains(':'))
        path.posix.join(
          label.substring(2, label.indexOf(':')),
          label.substring(label.indexOf(':') + 1),
        ),
  };
  final List<String> package = path.split(packageDirectory);
  return <String>[
    for (final String file in files)
      if (!batched.contains(path.posix.joinAll(<String>[...package, ...path.split(file)]))) file,
  ];
}

/// The test [labels] by what their golden images are sent to Flutter Gold
/// with: each environment of [environments] (a test's, by its label; none
/// for a test that is not there) with its labels in order, the groups in
/// the order of their first label.
///
/// The images of the framework's tests in a browser go up with the browser
/// and the renderer among their keys, which flutter_goldens' client reads
/// from its environment (FLUTTER_TEST_BROWSER, FLUTTER_WEB_RENDERER) as it
/// does in the process `flutter test` starts for a comparison; the VM
/// tests' go up without.
List<(Map<String, String>, List<String>)> bazelGoldenImageGroups(
  Iterable<String> labels,
  Map<String, Map<String, String>> environments,
) {
  final groups = <String, (Map<String, String>, List<String>)>{};
  for (final String label in labels.toList()..sort()) {
    final Map<String, String> environment = environments[label] ?? const <String, String>{};
    final String key = (<String>[
      for (final MapEntry<String, String> entry in environment.entries)
        '${entry.key}=${entry.value}',
    ]..sort()).join('\n');
    groups.putIfAbsent(key, () => (environment, <String>[])).$2.add(label);
  }
  return groups.values.toList();
}

/// A step's test files under some suites of one package, and what runs the
/// files the suites have no target for.
class _CoveredFiles {
  _CoveredFiles(this.suites, this.root, this.files, this.whole, this.orElse)
    : package = bazelPackageOf(suites.first) {
    for (final String suite in suites) {
      if (bazelPackageOf(suite) != package) {
        throw ArgumentError('${suites.join(', ')} are not all of one package.');
      }
    }
  }

  final List<String> suites;
  final String package;
  final String root;
  final List<String> files;
  final bool whole;
  final Future<void> Function(List<String> files) orElse;

  String target(String file) => bazelTestTarget(package, path.join(root, file));
}

/// A step that is not a package's tests (a project's builds), the tests of
/// a suite that stand for it, and what runs it when the suite lacks one.
class _CoveredStep {
  _CoveredStep(this.suite, this.targets, this.orElse);

  final String suite;
  final List<String> targets;
  final Future<void> Function() orElse;
}

/// A suite of batches and what a shard runs of it ([BazelShard.addBatches]).
class _BatchSuite {
  _BatchSuite(
    this.suite,
    this.packageDirectory,
    this.files,
    this.subshard,
    this.goldenEnvironment,
    this.orElse,
  );

  final String suite;
  final String packageDirectory;
  final List<String> files;
  final (int, int)? subshard;
  final Map<String, String> goldenEnvironment;
  final Future<void> Function(List<String> files) orElse;
}

/// A suite of parts and what takes a shard's share of them
/// ([BazelShard.addParts]).
class _PartSuite {
  _PartSuite(this.suite, this.select);

  final String suite;
  final List<String> Function(List<String> parts) select;
}

/// A shard's tests under Bazel: the suites and test files it runs in one
/// `bazelisk test`, and the test files that have no Bazel target, which run
/// as they do without --bazel.
/// What the tool's tests read from the host besides the SDK facsimile
/// ([BazelShard.passEnvironment]): the Java and the Android SDK the project
/// validator checks (analyze_suggestions_integration_test's General Info) --
/// and the ones two shards build with, whose builders have a JDK and an SDK
/// of their own (android_java17_tool_integration_tests,
/// android_preview_tool_integration_tests). The tool's unit tests that run
/// on a remote worker get the names as well; nothing is at those paths
/// there, and the tests, which run against fakes, pass with them.
const List<String> bazelToolEnvironment = <String>['JAVA_HOME', 'ANDROID_HOME', 'ANDROID_SDK_ROOT'];

class BazelShard {
  final List<String> _suites = <String>[];
  final List<_BatchSuite> _batches = <_BatchSuite>[];
  final List<_PartSuite> _parts = <_PartSuite>[];
  final List<_CoveredFiles> _covered = <_CoveredFiles>[];
  final List<_CoveredStep> _steps = <_CoveredStep>[];
  final List<String> _environment = <String>[];
  bool _sharedGradleHome = false;

  /// Environment variables of this process the tests see (`--test_env`,
  /// those that are set): what the step's tests read from the host under
  /// `dart test`. The tool's integration tests check the project's Java and
  /// Gradle through JAVA_HOME and the Android SDK through ANDROID_HOME,
  /// which Bazel's test environment does not carry otherwise.
  void passEnvironment(List<String> names) {
    _environment.addAll(names.where(Platform.environment.containsKey));
  }

  /// The shard's tests that build for Android share one Gradle home,
  /// [bazelGradleHome] ([kBazelGradleHomeFlag]; the directory is outside the
  /// tests' sandboxes, so `--sandbox_writable_path` names it too). Without
  /// this each test has an empty Gradle home of its own, and its first build
  /// fetches Gradle's distribution and the libraries and compiles the build
  /// scripts again -- which the steps of a shard without --bazel pay once,
  /// in the machine's `~/.gradle`. On a bot the directory goes with the
  /// task, as [bazelHome] does. Its name is in those tests' launchers, and
  /// so in what Bazel keys their results by: the same name in every task of
  /// a bot (the task's temporary directory is at one path on all of them),
  /// so a result can still be taken from another task's. The shard's other
  /// tests are as they were.
  void shareGradleHome() {
    _sharedGradleHome = true;
  }

  /// Suites that run whole, having no `flutter test` or `dart test` step to
  /// split against: a second build of files another step covers
  /// (widgets_without_creation_locations, the Impeller variants).
  void addSuites(List<String> suites) {
    _suites.addAll(suites);
  }

  /// [suite] is a suite of batches: tests that each run several of the test
  /// [files] a step runs without --bazel, which are paths relative to
  /// [packageDirectory] (the project's, by its repository path) -- the
  /// framework's tests in a browser,
  /// `//packages/flutter/test:web_canvaskit_tests`. Every batch runs, or a
  /// numbered [subshard]'s part of them (its index and the total:
  /// [bazelSuiteSlice]). The files no batch names
  /// ([bazelFilesWithoutBatch]: a test directory the suite does not know
  /// yet) run through [orElse], the step's own command -- a numbered
  /// subshard's part of them, shared out as the batches are -- so the shard
  /// runs the same files either way. Bazel's answers decide both, so a dry
  /// run, which asks nothing, names the suite whole.
  ///
  /// [goldenEnvironment] is what the golden images of the batches are sent
  /// to Flutter Gold with besides the run's own environment
  /// ([bazelGoldenImageGroups]).
  void addBatches(
    String suite, {
    required String packageDirectory,
    required List<String> files,
    required Future<void> Function(List<String> files) orElse,
    (int, int)? subshard,
    Map<String, String> goldenEnvironment = const <String, String>{},
  }) {
    _batches.add(_BatchSuite(suite, packageDirectory, files, subshard, goldenEnvironment, orElse));
  }

  /// [suite] is a suite of parts: tests that are each a part of what the
  /// shard runs without --bazel, and none a test file's -- the long-running
  /// web shard, `//packages/flutter_tools:web_long_running_shard`, whose
  /// tests are this script itself run for one numbered subshard of the
  /// shard each. The shard runs the parts [select] takes of them
  /// ([bazelSuiteParts]): every one, or a numbered subshard's. Bazel's
  /// answer decides, so a dry run, which asks nothing, names the suite
  /// whole. The parts report nothing to ResultDB, as the shard's runs do
  /// not.
  void addParts(String suite, {required List<String> Function(List<String> parts) select}) {
    _parts.add(_PartSuite(suite, select));
  }

  /// [suites] (test_suite labels of one package, `//dev/bots:tests`) cover
  /// the test [files] a step runs without --bazel: paths relative to [root],
  /// or absolute. The files the suites have a target for ([bazelTestTarget])
  /// run under Bazel; the rest run through [orElse], as they were given.
  /// With [whole], [files] are every test file the suites could have (a
  /// directory's, not a numbered subshard's slice of it), and the suites
  /// stand for them when all are covered.
  void cover(
    List<String> suites, {
    required String root,
    required List<String> files,
    required Future<void> Function(List<String> files) orElse,
    bool whole = true,
  }) {
    _covered.add(_CoveredFiles(suites, root, files, whole, orElse));
  }

  /// [targets], tests of [suite] (`//packages/flutter_tools:build_shard`),
  /// stand for a step that is not a package's tests and runs without
  /// --bazel as [orElse] (the builds of a project through the tool). They
  /// run under Bazel when the suite has every one of them
  /// ([bazelCoversStep]); else, and for a
  /// step with no test at all (a project that builds for no platform of
  /// this host), [orElse] runs, as it would have. The steps' tests report
  /// nothing to ResultDB, as the steps do not.
  void coverStep(String suite, List<String> targets, {required Future<void> Function() orElse}) {
    _steps.add(_CoveredStep(suite, targets, orElse));
  }

  /// Runs the shard: one `bazelisk query` for the suites' tests, the steps
  /// of the files without one, one `bazelisk test` of the rest, the results
  /// to ResultDB, and in a pull request's presubmit the golden images the
  /// run failed to Flutter Gold.
  Future<void> run() async {
    // test.dart passes --local-engine* through to `flutter test`.
    if (flutterTestArgs.any((String argument) => argument.startsWith('--local-engine'))) {
      foundError(<String>[
        '$red--bazel runs the tests on the prebuilt engine in bin/cache: it cannot take --local-engine.$reset',
      ]);
      return;
    }
    if (Platform.environment['REDUCED_TEST_SET'] == 'True') {
      print(
        '${yellow}REDUCED_TEST_SET is set, but Bazel runs every test of a target: the whole set runs.$reset',
      );
    }
    final String? bazelisk = await findBazelisk();
    if (bazelisk == null) {
      return;
    }
    if (!dryRun && !await ensureBazel(bazelisk)) {
      return;
    }
    final targets = <String>[..._suites];
    // The test targets the run covers, for the results afterwards: the whole
    // suites' tests, and the covered files' targets.
    final ran = <String>{};
    if (_suites.isNotEmpty && !dryRun) {
      final Set<String>? tests = await _queryTests(bazelisk, _suites);
      if (tests == null) {
        return;
      }
      ran.addAll(tests);
    }
    // What each test's golden images go to Gold with, for the batches that
    // say so: by the test's label.
    final goldenEnvironments = <String, Map<String, String>>{};
    for (final _BatchSuite batches in _batches) {
      if (dryRun) {
        targets.add(batches.suite);
        continue;
      }
      final Set<String>? tests = await _queryTests(bazelisk, <String>[batches.suite]);
      if (tests == null) {
        return;
      }
      final Set<String>? batchFiles = await _query(
        bazelisk,
        'labels(data, tests(${batches.suite}))',
      );
      if (batchFiles == null) {
        return;
      }
      final List<String> without = bazelFilesWithoutBatch(
        batches.files,
        batchFiles,
        packageDirectory: batches.packageDirectory,
      );
      List<String> part = tests.toList()..sort();
      var remainder = without;
      if (batches.subshard case (final int index, final int total)) {
        part = bazelSuiteSlice(tests, index: index, total: total);
        remainder = bazelSuiteSlice(without, index: index, total: total);
        printProgress(
          '${green}Subshard $index of $total runs ${part.length} of the '
          '${tests.length} tests of ${batches.suite}$reset',
        );
      }
      targets.addAll(part);
      ran.addAll(part);
      if (batches.goldenEnvironment.isNotEmpty) {
        for (final test in part) {
          goldenEnvironments[test] = batches.goldenEnvironment;
        }
      }
      if (without.isNotEmpty) {
        printProgress(
          '$yellow${without.length} of ${batches.files.length} test files are in no batch of '
          '${batches.suite} and run as without --bazel; ${remainder.length} of them here:$reset\n'
          '  ${remainder.join('\n  ')}',
        );
        if (remainder.isNotEmpty) {
          await batches.orElse(remainder);
        }
      }
    }
    for (final _PartSuite parts in _parts) {
      if (dryRun) {
        targets.add(parts.suite);
        continue;
      }
      final Set<String>? tests = await _queryTests(bazelisk, <String>[parts.suite]);
      if (tests == null) {
        return;
      }
      targets.addAll(bazelSuiteParts(tests, parts.select));
    }
    if (_covered.isNotEmpty) {
      Set<String>? available;
      if (!dryRun) {
        available = await _queryTests(bazelisk, <String>[
          for (final _CoveredFiles covered in _covered) ...covered.suites,
        ]);
        if (available == null) {
          return;
        }
      }
      for (final _CoveredFiles covered in _covered) {
        final under = <String>[];
        final remainder = <String>[];
        for (final String file in covered.files) {
          final String target = covered.target(file);
          if (available == null || available.contains(target)) {
            under.add(target);
          } else {
            remainder.add(file);
          }
        }
        ran.addAll(under);
        if (remainder.isEmpty && covered.whole) {
          targets.addAll(covered.suites);
        } else {
          targets.addAll(under);
        }
        if (remainder.isNotEmpty) {
          printProgress(
            '$yellow${remainder.length} of ${covered.files.length} test files of ${covered.suites.join(', ')} '
            'have no Bazel target and run as without --bazel:$reset\n  ${remainder.join('\n  ')}',
          );
          await covered.orElse(remainder);
        }
      }
    }
    if (_steps.isNotEmpty) {
      Set<String>? available;
      if (!dryRun) {
        available = await _queryTests(
          bazelisk,
          <String>{for (final _CoveredStep step in _steps) step.suite}.toList(),
        );
        if (available == null) {
          return;
        }
      }
      for (final _CoveredStep step in _steps) {
        if (bazelCoversStep(step.targets, available)) {
          targets.addAll(step.targets);
          continue;
        }
        if (step.targets.isNotEmpty) {
          printProgress(
            '$yellow${step.suite} lacks ${step.targets.where((String target) => !available!.contains(target)).join(', ')}: '
            'the step runs as without --bazel.$reset',
          );
        }
        await step.orElse();
      }
    }
    if (targets.isEmpty) {
      return;
    }
    printProgress('${green}Running ${targets.length} Bazel targets$reset');
    final String gradleHome = bazelGradleHome();
    if (_sharedGradleHome && !dryRun) {
      // A path Bazel is to make writable in the sandboxes must exist.
      Directory(gradleHome).createSync(recursive: true);
    }
    await runCommand(
      bazelisk,
      <String>[
        ...bazelStartupOptions(),
        'test',
        ...bazelTestOptions(),
        for (final String name in _environment) '--test_env=$name',
        if (_sharedGradleHome) ...<String>[
          '--$kBazelGradleHomeFlag=$gradleHome',
          '--sandbox_writable_path=$gradleHome',
        ],
        '--',
        ...targets,
      ],
      workingDirectory: flutterRoot,
      environment: bazelCommandEnvironment(),
    );
    if (!dryRun) {
      await _reportToResultDb(bazelisk, ran);
      await _sendGoldenImages(bazelisk, ran, goldenEnvironments);
    }
  }

  /// The images the golden comparisons of [labels] wrote out
  /// ([bazelGoldenImageDirectories]) to Flutter Gold, as results of the pull
  /// request's tryjob: the images Gold does not accept and those of tests
  /// Gold does not know, whose tests passed all the same
  /// ([bazelTestOptions]). Gold then shows them on the pull request's page
  /// with their differences, and its check on the pull request waits for
  /// their triage; a run after the triage fetches the pull request's
  /// expectations and has nothing to send. flutter_goldens' own client does
  /// the sending
  /// (packages/flutter_goldens/bin/upload_tryjob_images.dart), with the
  /// arguments and keys `flutter test` uploads with -- the tests of a
  /// browser's in a sending of their own, with the browser and the renderer
  /// in its environment ([environments], by label;
  /// [bazelGoldenImageGroups]). A no-op unless [goldTryjobChangelist].
  Future<void> _sendGoldenImages(
    String bazelisk,
    Set<String> labels,
    Map<String, Map<String, String>> environments,
  ) async {
    final String? changelist = goldTryjobChangelist();
    if (changelist == null) {
      return;
    }
    final String? testlogs = await _bazelInfo(bazelisk, 'bazel-testlogs');
    if (testlogs == null) {
      return;
    }
    var sent = false;
    for (final (Map<String, String> environment, List<String> group) in bazelGoldenImageGroups(
      labels,
      environments,
    )) {
      final directories = <String>[
        for (final String label in group)
          for (final Directory directory in bazelGoldenImageDirectories(testlogs, label))
            directory.path,
      ];
      if (directories.isEmpty) {
        continue;
      }
      sent = true;
      final String keys = <String>[
        for (final MapEntry<String, String> entry in environment.entries)
          '${entry.key}=${entry.value}',
      ].join(' ');
      printProgress(
        '${green}Sending the golden images of ${directories.length} test run(s) to Flutter Gold '
        '(pull request $changelist${keys.isEmpty ? '' : '; $keys'})$reset',
      );
      await runCommand(
        dart,
        <String>[
          path.join(flutterRoot, 'packages', 'flutter_goldens', 'bin', 'upload_tryjob_images.dart'),
          ...directories,
        ],
        workingDirectory: flutterRoot,
        environment: <String, String>{'FLUTTER_ROOT': flutterRoot, ...environment},
      );
    }
    if (!sent) {
      print('No golden image to send to Flutter Gold: no test left one.');
    }
  }

  /// The per-case results of [labels] to LUCI ResultDB, as `flutter test`'s
  /// and `dart test`'s go ([reportTestResultsToResultDb]): each test target
  /// wrote package:test's JSON reporter to its undeclared outputs
  /// (build_defs/dart/dart_test.bzl, flutter_test.bzl, and a
  /// flutter_tool_test whose `flutter test` names the file:
  /// `test.outputs/test_results.json` under bazel-testlogs), whatever its
  /// outcome and whether it ran or was cached. A no-op off LUCI.
  Future<void> _reportToResultDb(String bazelisk, Set<String> labels) async {
    final ResultDbRecorder? recorder = ResultDbRecorder.fromEnvironment();
    if (recorder == null) {
      print('ResultDB is not available; skipping test result reporting.');
      return;
    }
    try {
      final String? testlogs = await _bazelInfo(bazelisk, 'bazel-testlogs');
      if (testlogs == null) {
        return;
      }
      final BazelTestResults results = bazelTestResults(testlogs, labels);
      if (results.results.isNotEmpty) {
        await recorder.reportTestResults(results.results);
      }
      print(
        'Reported ${results.results.length} test result(s) of ${results.files} test target(s) to ResultDB'
        '${results.missing == 0 ? '' : ' (${results.missing} target(s) left no results)'}.',
      );
    } catch (error) {
      print('Failed to report test results to ResultDB: $error');
    } finally {
      recorder.close();
    }
  }

  /// `bazelisk info <key>`. Null, an error reported, when it fails.
  Future<String?> _bazelInfo(String bazelisk, String key) async {
    final CommandResult result = await runCommand(
      bazelisk,
      <String>[
        ...bazelStartupOptions(),
        'info',
        if (isLuci) '--config=ci',
        ...bazelBotCacheOptions(build: false),
        key,
      ],
      workingDirectory: flutterRoot,
      environment: bazelCommandEnvironment(),
      outputMode: OutputMode.capture,
    );
    if (result.exitCode != 0) {
      return null;
    }
    return result.flattenedStdout!.trim().split('\n').last.trim();
  }

  /// The tests of [suites], by label. Null, an error reported, when the
  /// query fails.
  Future<Set<String>?> _queryTests(String bazelisk, List<String> suites) {
    return _query(bazelisk, 'tests(set(${suites.join(' ')}))');
  }

  /// What `bazelisk query` finds for [expression], by label. Null, an error
  /// reported, when the query fails.
  Future<Set<String>?> _query(String bazelisk, String expression) async {
    final CommandResult result = await runCommand(
      bazelisk,
      <String>[
        ...bazelStartupOptions(),
        'query',
        if (isLuci) '--config=ci',
        ...bazelBotCacheOptions(build: false),
        '--output=label',
        expression,
      ],
      workingDirectory: flutterRoot,
      environment: bazelCommandEnvironment(),
      outputMode: OutputMode.capture,
    );
    if (result.exitCode != 0) {
      return null;
    }
    return <String>{
      for (final String line in result.flattenedStdout!.split('\n'))
        if (line.trim().startsWith('//') || line.trim().startsWith('@')) line.trim(),
    };
  }
}

/// What [bazelTestResults] read: the results, how many targets' files they
/// came from, and how many targets had none.
class BazelTestResults {
  BazelTestResults(this.results, this.files, this.missing);

  final List<LuciTestResult> results;
  final int files;
  final int missing;
}

/// The ResultDB results of the test targets [labels] from their JSON
/// reporter files under [testlogs] ([bazelTestResultsFiles]). A target
/// without one (not built, or incompatible and skipped) is counted and
/// passed over; a file that does not parse (a run cut short) is reported
/// and passed over. [root] is the repository root ([flutterRoot]).
BazelTestResults bazelTestResults(String testlogs, Set<String> labels, {String? root}) {
  root ??= flutterRoot;
  final results = <LuciTestResult>[];
  var files = 0;
  var missing = 0;
  for (final String label in labels.toList()..sort()) {
    final List<File> jsons = bazelTestResultsFiles(testlogs, label);
    if (jsons.isEmpty) {
      missing++;
      continue;
    }
    for (final json in jsons) {
      try {
        final parsed = TestFileReporterResults.fromFile(json);
        // The result ids are numbered per file; two targets of one file (a
        // test and its no-creation-locations build) would repeat them for
        // the same test id, as would a sharded target's shards, so each
        // file's are prefixed with its ordinal: unique within the one
        // request all of them go out in.
        results.addAll(<LuciTestResult>[
          for (final LuciTestResult result in convertToLuciTestResultsFormat(
            parsed,
            workingDirectory: bazelSuiteWorkingDirectory(label, parsed, root: root),
            rootDirectory: bazelSuiteRootDirectory(parsed, root: root),
          ))
            LuciTestResult(
              testId: result.testId,
              resultId: '$files-${result.resultId}',
              expected: result.expected,
              status: result.status,
              duration: result.duration,
            ),
        ]);
        files++;
      } on FormatException catch (error) {
        print('Could not read ${json.path} ($label): $error');
      }
    }
  }
  return BazelTestResults(results, files, missing);
}

/// The JSON reporter files of the test target [label] under [testlogs]
/// (`bazel info bazel-testlogs`): `<package>/<name>/test.outputs/test_results.json`,
/// or one per shard of a sharded target (`shard_count`),
/// `<package>/<name>/shard_<i>_of_<n>/test.outputs/test_results.json`, in
/// shard order -- of the largest `n` there, an earlier run's directories
/// of another count being left behind in a persistent output base. Only
/// the files that exist.
List<File> bazelTestResultsFiles(String testlogs, String label) {
  final String package = bazelPackageOf(label);
  final String name = label.substring(label.indexOf(':') + 1);
  final target = Directory(path.joinAll(<String>[testlogs, ...path.posix.split(package), name]));
  final whole = File(path.join(target.path, 'test.outputs', 'test_results.json'));
  if (whole.existsSync()) {
    return <File>[whole];
  }
  return <File>[
    for (final Directory shard in _bazelShardDirectories(target))
      if (File(path.join(shard.path, 'test.outputs', 'test_results.json')).existsSync())
        File(path.join(shard.path, 'test.outputs', 'test_results.json')),
  ];
}

/// The directories of golden images the test target [label] left under
/// [testlogs] (`bazel info bazel-testlogs`): `<package>/<name>/test.outputs/goldens`,
/// or one per shard of a sharded target, as [bazelTestResultsFiles] finds
/// the results. flutter_goldens' offline comparator writes there the images
/// that are none of those Flutter Gold accepts and those of tests Gold does
/// not know (FLUTTER_GOLD_FAILURES, build_defs/dart/flutter_test.bzl). Only
/// the directories that hold an image.
List<Directory> bazelGoldenImageDirectories(String testlogs, String label) {
  final String package = bazelPackageOf(label);
  final String name = label.substring(label.indexOf(':') + 1);
  final target = Directory(path.joinAll(<String>[testlogs, ...path.posix.split(package), name]));
  bool holdsImage(Directory directory) {
    return directory.existsSync() &&
        directory
            .listSync(recursive: true)
            .any((FileSystemEntity entity) => entity is File && entity.path.endsWith('.png'));
  }

  final whole = Directory(path.join(target.path, 'test.outputs', 'goldens'));
  if (holdsImage(whole)) {
    return <Directory>[whole];
  }
  return <Directory>[
    for (final Directory shard in _bazelShardDirectories(target))
      if (holdsImage(Directory(path.join(shard.path, 'test.outputs', 'goldens'))))
        Directory(path.join(shard.path, 'test.outputs', 'goldens')),
  ];
}

/// The `shard_<i>_of_<n>` directories of a sharded test target's directory
/// under bazel-testlogs, in shard order -- of the largest `n` there.
List<Directory> _bazelShardDirectories(Directory target) {
  if (!target.existsSync()) {
    return const <Directory>[];
  }
  final shard = RegExp(r'^shard_(\d+)_of_(\d+)$');
  final shards = <int, Map<int, Directory>>{};
  for (final FileSystemEntity entity in target.listSync()) {
    final RegExpMatch? match = shard.firstMatch(path.basename(entity.path));
    if (entity is Directory && match != null) {
      shards.putIfAbsent(
        int.parse(match.group(2)!),
        () => <int, Directory>{},
      )[int.parse(match.group(1)!)] = entity;
    }
  }
  if (shards.isEmpty) {
    return const <Directory>[];
  }
  final Map<int, Directory> latest = shards[shards.keys.reduce(math.max)]!;
  return <Directory>[for (final int index in latest.keys.toList()..sort()) latest[index]!];
}

/// The directory [parsed]'s suite paths are relative to: the test's package
/// directory when they resolve there (a dart_test's runner runs in it and
/// names its suite `test/<file>`), else the repository root (a flutter_test's
/// bootstrap names the suite by its repository path). Null for an absolute
/// path. [root] is the repository root ([flutterRoot]).
String? bazelSuiteWorkingDirectory(String label, TestFileReporterResults parsed, {String? root}) {
  root ??= flutterRoot;
  final String packageDirectory = bazelPackageDirectory(bazelPackageOf(label), root: root);
  for (final TestSpecs suite in parsed.allTestSpecs.values) {
    if (suite.path.isEmpty) {
      continue;
    }
    if (path.isAbsolute(suite.path)) {
      return null;
    }
    if (File(path.join(packageDirectory, suite.path)).existsSync()) {
      return packageDirectory;
    }
    return root;
  }
  return root;
}

/// The directory [parsed]'s absolute suite paths lie under, which comes off
/// them for the module's name: the root of the test's runfiles tree
/// (`<test>.runfiles/_main`, whose layout is the repository's) when the test
/// ran the tool in a project there -- a flutter_tool_test's `flutter test`
/// names its suites by absolute path, the sandbox's -- so that a result has
/// the repository path `flutter test` in the checkout gives it; else the
/// repository root [root] ([flutterRoot]).
String bazelSuiteRootDirectory(TestFileReporterResults parsed, {String? root}) {
  const runfilesRoot = '.runfiles/_main';
  for (final TestSpecs suite in parsed.allTestSpecs.values) {
    final int index = suite.path.indexOf('$runfilesRoot/');
    if (index != -1 && path.isAbsolute(suite.path)) {
      return suite.path.substring(0, index + runfilesRoot.length);
    }
  }
  return root ?? flutterRoot;
}

/// `flutter precache` of the artifact sets the tool's tests want from
/// bin/cache beyond the default ones -- the host desktop's profile and
/// release engines and the web SDK (flutter_bin_cache.bzl's optional sets)
/// -- which the tests' builds through the tool read from their facsimile of
/// the cache, the tool having no network inside the sandbox to fetch them.
/// With [android], Android's too (the gen_snapshots of each CPU and AOT
/// mode), for the tests that build for Android: those have the network, and
/// without the set in bin/cache each of them would fetch it for itself.
Future<void> precacheForBazelToolTests({bool android = false}) async {
  final String desktop = switch (Platform.operatingSystem) {
    'macos' => '--macos',
    'windows' => '--windows',
    _ => '--linux',
  };
  await runCommand(flutter, <String>[
    'precache',
    desktop,
    '--web',
    if (android) '--android',
  ], workingDirectory: flutterRoot);
}
