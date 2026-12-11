// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// Sends the screenshots that tests recorded to Skia Gold.
///
/// On a LUCI bot `felt test` sends each screenshot to Skia Gold at the
/// comparison that takes it. With `--record-screenshots=<directory>` it
/// writes the screenshot there instead, with the parameters of the
/// comparison (web_test_utils' `compareImage`); a test under Bazel does so
/// into its outputs (`--//build_defs/web:record_screenshots`), on a machine
/// that may have no network. This program sends them afterwards, from a LUCI
/// task that has `goldctl`, through the client and with the keys that felt's
/// run step gives a suite:
///
/// ```sh
/// dart dev/send_screenshots.dart --suites=<suites.json> --testlogs=<bazel-testlogs>
/// ```
///
/// - Post-submit, every screenshot is sent, and an image Skia Gold does not
///   accept fails the run, as it fails felt's.
/// - In a pull request's presubmit, a screenshot whose image Skia Gold
///   already accepts for its test is not sent: Gold would pass it, and has
///   nothing to show of it. An image is accepted when its digest is among
///   the positive ones of Gold's expectations for the test, the pull
///   request's own triage included. Every other screenshot is sent, and Gold
///   decides as it does for felt's: it compares within the comparison's
///   tolerance, and what it does not accept waits for triage on the pull
///   request. `--all` sends every screenshot there too. So does a run that
///   could not fetch the expectations.
///
/// Under Bazel: `bazel run //engine/src/flutter/lib/web_ui:send_screenshots
/// -- --testlogs=...` after the tests.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:args/args.dart';
import 'package:crypto/crypto.dart';
import 'package:image/image.dart';
import 'package:path/path.dart' as path;
import 'package:skia_gold_client/skia_gold_client.dart';

const String _goldHost = 'https://flutter-gold.skia.org';

/// The digest Skia Gold knows the image of [png] by: the MD5 of its pixels
/// as 8-bit RGBA, alpha not premultiplied, row by row -- what `goldctl`
/// computes of a file it is given.
///
/// Throws a [FormatException] if [png] is not a PNG image.
String goldDigest(Uint8List png) {
  final Image? decoded = decodePng(png);
  if (decoded == null) {
    throw const FormatException('Not a PNG image.');
  }
  final Image pixels = decoded.convert(format: Format.uint8, numChannels: 4, alpha: 255);
  return md5.convert(pixels.getBytes(order: ChannelOrder.rgba)).toString();
}

/// A screenshot as a test recorded it (web_test_utils' `screenshotRecord`).
final class RecordedScreenshot {
  /// Creates a [RecordedScreenshot] of [file] and what
  /// [SkiaGoldClient.addImg] takes with it.
  RecordedScreenshot({
    required this.file,
    required this.screenshotSize,
    required this.differentPixelsRate,
    required this.pixelColorDelta,
  });

  /// Reads the [record] a test wrote beside its screenshot.
  ///
  /// Throws a [FormatException] if it is not one, or if the screenshot it
  /// names is not there.
  factory RecordedScreenshot.read(io.File record) {
    final Object? decoded;
    try {
      decoded = json.decode(record.readAsStringSync());
    } on FormatException catch (error) {
      throw FormatException('${record.path} is not a screenshot record: ${error.message}');
    }
    if (decoded case {
      'name': final String name,
      'screenshotSize': final int screenshotSize,
      'differentPixelsRate': final num differentPixelsRate,
      'pixelColorDelta': final int pixelColorDelta,
    }) {
      final file = io.File(path.join(record.parent.path, name));
      if (!file.existsSync()) {
        throw FormatException('${record.path} names a screenshot that is not there: $name');
      }
      return RecordedScreenshot(
        file: file,
        screenshotSize: screenshotSize,
        differentPixelsRate: differentPixelsRate.toDouble(),
        pixelColorDelta: pixelColorDelta,
      );
    }
    throw FormatException('${record.path} is not a screenshot record.');
  }

  /// The screenshot.
  final io.File file;

  /// The number of its pixels.
  final int screenshotSize;

  /// The fraction of them that may differ from the golden's.
  final double differentPixelsRate;

  /// By how much a pixel's channels may differ in sum.
  final int pixelColorDelta;

  /// The screenshot's file name, which names its test in Skia Gold.
  String get name => path.basename(file.path);
}

/// The screenshots recorded under [directory]: the records in the
/// `test.outputs/screenshots` directories below it, in the order of their
/// paths.
///
/// [directory] is where Bazel keeps the logs of a suite's tests, or of
/// several suites'; a test's outputs are in `test.outputs` under the
/// test's own directory there.
List<RecordedScreenshot> recordedScreenshots(io.Directory directory) {
  if (!directory.existsSync()) {
    return const <RecordedScreenshot>[];
  }
  final records = <io.File>[
    for (final io.FileSystemEntity entity in directory.listSync(recursive: true))
      if (entity is io.File &&
          entity.path.endsWith('.json') &&
          path.basename(entity.parent.path) == 'screenshots' &&
          path.basename(entity.parent.parent.path) == 'test.outputs')
        entity,
  ]..sort((io.File a, io.File b) => a.path.compareTo(b.path));
  return <RecordedScreenshot>[
    for (final io.File record in records) RecordedScreenshot.read(record),
  ];
}

/// The digests Skia Gold accepts for each test, from the response of its
/// `/json/v2/expectations`: those triaged as positive.
///
/// Throws a [FormatException] if [expectations] is not such a response.
Map<String, Set<String>> positiveDigests(Object? expectations) {
  if (expectations case {'primary': final Map<String, Object?> primary}) {
    final positive = <String, Set<String>>{};
    for (final MapEntry<String, Object?> test in primary.entries) {
      if (test.value case final Map<String, Object?> digests) {
        positive[test.key] = <String>{
          for (final MapEntry<String, Object?> digest in digests.entries)
            if (digest.value == 'positive') digest.key,
        };
      }
    }
    return positive;
  }
  throw const FormatException("Not Skia Gold's expectations.");
}

/// Fetches what Skia Gold accepts ([positiveDigests]); with a [changelist],
/// a pull request's number, the triage done on that pull request included.
///
/// Returns null, with the reason on [log], if Gold does not answer.
Future<Map<String, Set<String>>?> fetchPositiveDigests(
  io.HttpClient client, {
  String? changelist,
  StringSink? log,
  Duration timeout = const Duration(seconds: 60),
}) async {
  final Uri url = Uri.parse(
    '$_goldHost/json/v2/expectations${changelist == null ? '' : '?issue=$changelist&crs=github'}',
  );
  try {
    final io.HttpClientRequest request = await client.getUrl(url).timeout(timeout);
    final io.HttpClientResponse response = await request.close().timeout(timeout);
    final String body = await utf8.decodeStream(response).timeout(timeout);
    if (response.statusCode != io.HttpStatus.ok) {
      log?.writeln('$url: HTTP ${response.statusCode}');
      return null;
    }
    return positiveDigests(json.decode(body));
  } on Exception catch (error) {
    log?.writeln('$url: $error');
    return null;
  }
}

/// The name of a set of Skia Gold keys: the keys' values in the keys'
/// order, a key that only says `true` by its own name.
String keySetName(Map<String, String> keys) {
  return <String>[
    for (final String key in keys.keys.toList()..sort())
      if (keys[key] == 'true') key.toLowerCase() else keys[key]!,
  ].join('-');
}

/// Makes the client that sends the screenshots of one set of [keys]; [lane]
/// tells the clients of one set apart.
typedef ClientFactory = SkiaGoldClient Function(String set, Map<String, String> keys, int lane);

/// What became of the screenshots [sendScreenshots] was given.
final class SendResult {
  /// The screenshots that were sent, or in a dry run would have been.
  int sent = 0;

  /// The screenshots that were not sent, Skia Gold accepting their images
  /// already.
  int accepted = 0;

  /// The screenshots that were not sent, or that Skia Gold refused, each
  /// with the reason.
  final List<String> failures = <String>[];
}

/// Sends the [screenshots] of each set of keys through clients of that set,
/// [lanes] of them at a time.
///
/// A screenshot whose image is among the [accepted] digests of its test is
/// not sent; a null [accepted] sends every one. In a [dryRun] nothing is
/// sent. Progress goes to [log].
Future<SendResult> sendScreenshots(
  Map<String, (Map<String, String>, List<RecordedScreenshot>)> screenshots, {
  required ClientFactory newClient,
  required Map<String, Set<String>>? accepted,
  required StringSink log,
  bool dryRun = false,
  int lanes = 4,
}) async {
  final result = SendResult();
  final sends = <Future<void>>[];
  for (final MapEntry<String, (Map<String, String>, List<RecordedScreenshot>)> entry
      in screenshots.entries) {
    final String set = entry.key;
    final (Map<String, String> keys, List<RecordedScreenshot> recorded) = entry.value;
    final toSend = <RecordedScreenshot>[];
    for (final screenshot in recorded) {
      final test = 'engine.${path.basenameWithoutExtension(screenshot.name)}';
      final Set<String>? digests = accepted?[test];
      if (digests != null && digests.contains(goldDigest(screenshot.file.readAsBytesSync()))) {
        result.accepted += 1;
      } else {
        toSend.add(screenshot);
      }
    }
    log.writeln(
      '$set: ${recorded.length} screenshot(s), ${toSend.length} to send'
      '${accepted == null ? '' : ', ${recorded.length - toSend.length} accepted already'}',
    );
    if (dryRun) {
      result.sent += toSend.length;
      for (final screenshot in toSend) {
        log.writeln('  would send ${screenshot.name}');
      }
      continue;
    }
    // A client sends one screenshot at a time: goldctl keeps what it has
    // sent in the client's directory. So a set's screenshots are dealt to
    // several clients.
    final int count = toSend.length < lanes ? toSend.length : lanes;
    for (var lane = 0; lane < count; lane += 1) {
      sends.add(() async {
        final SkiaGoldClient client = newClient(set, keys, lane);
        try {
          await client.auth();
        } on SkiaGoldProcessError catch (error) {
          result.failures.add('$set: $error');
          return;
        }
        for (var index = lane; index < toSend.length; index += count) {
          final RecordedScreenshot screenshot = toSend[index];
          try {
            await client.addImg(
              screenshot.name,
              screenshot.file,
              screenshotSize: screenshot.screenshotSize,
              differentPixelsRate: screenshot.differentPixelsRate,
              pixelColorDelta: screenshot.pixelColorDelta,
            );
            result.sent += 1;
          } on SkiaGoldProcessError catch (error) {
            result.failures.add('$set: ${screenshot.name}: $error');
          }
        }
      }());
    }
  }
  await Future.wait(sends);
  return result;
}

/// The pull request of a presubmit's `GOLD_TRYJOB` (`refs/pull/<number>/head`),
/// or null.
String? tryjobChangelist(Map<String, String> environment) {
  return RegExp(r'^refs/pull/(\d+)/head$').firstMatch(environment['GOLD_TRYJOB'] ?? '')?.group(1);
}

/// The engine's `.engine-release.version`, looked for in [directory] and in
/// the directories above it, as the Skia Gold client finds the engine from
/// where it runs; null if none of them has it.
io.File? releaseVersionFile(io.Directory directory) {
  io.Directory current = directory.absolute;
  while (true) {
    final file = io.File(path.join(current.path, '.engine-release.version'));
    if (file.existsSync()) {
      return file;
    }
    if (current.parent.path == current.path) {
      return null;
    }
    current = current.parent;
  }
}

/// Whether [releaseVersion], the content of the engine's
/// `.engine-release.version`, is the main branch's: `none`, where a release
/// branch has its version.
///
/// A release branch's screenshots go to Skia Gold under names of the
/// release ([SkiaGoldClient.addImg]).
bool isMainBranchVersion(String releaseVersion) {
  for (final String line in LineSplitter.split(releaseVersion)) {
    final String trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) {
      continue;
    }
    return trimmed == 'none';
  }
  return false;
}

final ArgParser _argParser = ArgParser()
  ..addOption(
    'suites',
    help:
        'A JSON file: for each suite whose screenshots go to Skia Gold, the keys '
        "felt's run step gives its Skia Gold client.",
    mandatory: true,
  )
  ..addOption(
    'testlogs',
    help: "Bazel's bazel-testlogs directory, which holds the outputs of the tests that ran.",
    mandatory: true,
  )
  ..addOption(
    'package',
    help: "The tests' Bazel package: a suite's tests are under <testlogs>/<package>/<suite>.",
    defaultsTo: 'engine/src/flutter/lib/web_ui',
  )
  ..addOption(
    'work-directory',
    help: 'Where the Skia Gold clients keep their files; a temporary directory by default.',
  )
  ..addFlag(
    'all',
    negatable: false,
    help: 'Send every screenshot, also one whose image Skia Gold accepts already.',
  )
  ..addFlag('dry-run', negatable: false, help: 'Send nothing; say what would be sent.')
  ..addFlag('help', abbr: 'h', negatable: false, help: 'Print this usage.');

Future<int> _run(List<String> arguments) async {
  final ArgResults options;
  try {
    options = _argParser.parse(arguments);
  } on FormatException catch (error) {
    io.stderr.writeln('${error.message}\n\n${_argParser.usage}');
    return 2;
  }
  if (options.flag('help')) {
    io.stdout.writeln(_argParser.usage);
    return 0;
  }
  final bool dryRun = options.flag('dry-run');
  final Map<String, String> environment = io.Platform.environment;
  final StringSink log = io.stdout;

  // The suites' screenshots, by set of keys.
  final Object? suites = json.decode(io.File(options.option('suites')!).readAsStringSync());
  if (suites is! Map<String, Object?>) {
    io.stderr.writeln('${options.option('suites')} is not a JSON object of suites.');
    return 2;
  }
  final logs = io.Directory(path.join(options.option('testlogs')!, options.option('package')));
  final screenshots = <String, (Map<String, String>, List<RecordedScreenshot>)>{};
  var total = 0;
  for (final MapEntry<String, Object?> suite in suites.entries) {
    final Map<String, String> keys = (suite.value! as Map<String, Object?>).cast<String, String>();
    final List<RecordedScreenshot> recorded;
    try {
      recorded = recordedScreenshots(io.Directory(path.join(logs.path, suite.key)));
    } on FormatException catch (error) {
      io.stderr.writeln(error.message);
      return 1;
    }
    total += recorded.length;
    screenshots
        .putIfAbsent(keySetName(keys), () => (keys, <RecordedScreenshot>[]))
        .$2
        .addAll(recorded);
  }
  log.writeln(
    '$total screenshot(s) recorded by the tests of ${suites.length} suite(s) under ${logs.path}, '
    'in ${screenshots.length} set(s) of keys',
  );
  if (total == 0) {
    return 0;
  }

  if (!dryRun) {
    if (!SkiaGoldClient.isLuciEnv() || !SkiaGoldClient.isAvailable()) {
      io.stderr.writeln(
        'Screenshots are sent to Skia Gold from a LUCI task that has goldctl (LUCI_CONTEXT, GOLDCTL). '
        'With --dry-run this says what would be sent.',
      );
      return 1;
    }
    final String? branch = environment['GIT_BRANCH'];
    if (branch != 'main' && branch != 'master') {
      // What felt's run does there: SkiaGoldClient.addImg sends nothing.
      log.writeln('The branch is $branch, not main or master: Skia Gold takes none of these.');
      return 0;
    }
  }

  // What Skia Gold accepts already: looked at in a presubmit, where a
  // screenshot that it accepts need not be sent.
  final String? changelist = tryjobChangelist(environment);
  Map<String, Set<String>>? accepted;
  final io.File? releaseVersion = releaseVersionFile(io.Directory.current);
  final bool mainVersion =
      releaseVersion != null && isMainBranchVersion(releaseVersion.readAsStringSync());
  if (options.flag('all')) {
    log.writeln('Every screenshot is sent (--all).');
  } else if (changelist == null && !dryRun) {
    log.writeln('Not a presubmit: every screenshot is sent.');
  } else if (!mainVersion) {
    log.writeln("A release branch's screenshots have names of their own: every one is sent.");
  } else {
    final httpClient = io.HttpClient();
    try {
      accepted = await fetchPositiveDigests(httpClient, changelist: changelist, log: io.stderr);
    } finally {
      httpClient.close(force: true);
    }
    log.writeln(
      accepted == null
          ? 'Skia Gold did not say what it accepts: every screenshot is sent.'
          : 'Skia Gold accepts images for ${accepted.length} tests'
                '${changelist == null ? '' : ", pull request $changelist's triage included"}: '
                'a screenshot whose image is among them is not sent.',
    );
  }

  final io.Directory work = switch (options.option('work-directory')) {
    final String directory => io.Directory(directory)..createSync(recursive: true),
    null => io.Directory.systemTemp.createTempSync('send_screenshots.'),
  };
  final SendResult result;
  try {
    result = await sendScreenshots(
      screenshots,
      accepted: accepted,
      log: log,
      dryRun: dryRun,
      newClient: (String set, Map<String, String> keys, int lane) {
        return SkiaGoldClient(
          io.Directory(path.join(work.path, set, '$lane'))..createSync(recursive: true),
          dimensions: keys,
          goldctlTimeoutPolicy: (timeout: const Duration(seconds: 60), maxAttempts: 3),
        );
      },
    );
  } finally {
    if (options.option('work-directory') == null) {
      work.deleteSync(recursive: true);
    }
  }
  log.writeln(
    '${result.sent} screenshot(s) ${dryRun ? 'would be sent' : 'sent'} to Skia Gold'
    '${accepted == null ? '' : '; ${result.accepted} not sent, their images accepted already'}'
    '${result.failures.isEmpty ? '' : '; ${result.failures.length} failed'}',
  );
  result.failures.forEach(io.stderr.writeln);
  return result.failures.isEmpty ? 0 : 1;
}

Future<void> main(List<String> arguments) async {
  io.exitCode = await _run(arguments);
}
