// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

/// @docImport 'flutter_goldens.dart';
library;

import 'dart:convert';
import 'dart:io' as io;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:file/file.dart';
import 'package:path/path.dart' as path;
import 'package:platform/platform.dart';
import 'package:process/process.dart';

// If you are here trying to figure out how to use golden files in the Flutter
// repo itself, consider reading this wiki page:
// https://github.com/flutter/flutter/blob/main/docs/contributing/testing/Writing-a-golden-file-test-for-package-flutter.md

const String _kFlutterRootKey = 'FLUTTER_ROOT';
const String _kGoldctlKey = 'GOLDCTL';
const String _kTestBrowserKey = 'FLUTTER_TEST_BROWSER';
const String _kWebRendererKey = 'FLUTTER_WEB_RENDERER';
const String _kImpellerKey = 'FLUTTER_TEST_IMPELLER';

/// Signature of callbacks used to inject [print] replacements.
typedef LogCallback = void Function(String);

/// Returns the digest by which Flutter Gold identifies the image in
/// [pngBytes]: the MD5 of its pixels as 8-bit RGBA without premultiplied
/// alpha, row by row.
///
/// This is what `goldctl` computes from the PNG file it uploads, so an image
/// has the digest here that it would have on the
/// [Flutter Gold dashboard](https://flutter-gold.skia.org), and can be
/// checked against the digests Gold holds for a test without sending it.
///
/// The PNG is decoded here rather than by the engine: the engine keeps
/// pixels premultiplied, and converting those back does not always restore
/// the bytes of a translucent pixel.
///
/// Throws a [FormatException] for anything but a non-interlaced PNG with
/// eight bits per sample, which is what the engine's encoder writes.
String goldDigest(List<int> pngBytes) {
  final Uint8List png = pngBytes is Uint8List ? pngBytes : Uint8List.fromList(pngBytes);
  return md5.convert(_pngToStraightRgba(png)).toString();
}

const List<int> _kPngSignature = <int>[0x89, 0x50, 0x4e, 0x47, 0x0d, 0x0a, 0x1a, 0x0a];

// PNG color types (the IHDR chunk's), to the number of samples per pixel.
const int _kPngGray = 0;
const int _kPngRgb = 2;
const int _kPngPalette = 3;
const int _kPngGrayAlpha = 4;
const int _kPngRgba = 6;
const Map<int, int> _kPngSamples = <int, int>{
  _kPngGray: 1,
  _kPngRgb: 3,
  _kPngPalette: 1,
  _kPngGrayAlpha: 2,
  _kPngRgba: 4,
};

/// Decodes a PNG into width * height * 4 bytes of RGBA, alpha not
/// premultiplied.
Uint8List _pngToStraightRgba(Uint8List png) {
  if (png.length < _kPngSignature.length) {
    throw const FormatException('Not a PNG image.');
  }
  for (var i = 0; i < _kPngSignature.length; i += 1) {
    if (png[i] != _kPngSignature[i]) {
      throw const FormatException('Not a PNG image.');
    }
  }
  final data = ByteData.sublistView(png);
  final compressed = BytesBuilder(copy: false);
  int? width;
  int? height;
  int? colorType;
  Uint8List? palette;
  Uint8List? paletteAlpha;
  int offset = _kPngSignature.length;
  // A chunk: its length, its four-letter type, its data, its checksum.
  while (offset + 12 <= png.length) {
    final int length = data.getUint32(offset);
    final type = String.fromCharCodes(png, offset + 4, offset + 8);
    final int start = offset + 8;
    if (start + length + 4 > png.length) {
      throw const FormatException('Truncated PNG image.');
    }
    final body = Uint8List.sublistView(png, start, start + length);
    offset = start + length + 4;
    switch (type) {
      case 'IHDR':
        width = data.getUint32(start);
        height = data.getUint32(start + 4);
        colorType = body[9];
        if (body[8] != 8 || body[12] != 0 || !_kPngSamples.containsKey(colorType)) {
          throw FormatException(
            'Unsupported PNG image: ${body[8]} bits per sample, color type $colorType, '
            'interlace method ${body[12]}.',
          );
        }
      case 'PLTE':
        palette = body;
      case 'tRNS':
        if (colorType != _kPngPalette) {
          throw const FormatException('Unsupported PNG image: a transparent color key.');
        }
        paletteAlpha = body;
      case 'IDAT':
        compressed.add(body);
    }
  }
  if (width == null || height == null || colorType == null) {
    throw const FormatException('Not a PNG image: no header.');
  }

  final int samples = _kPngSamples[colorType]!;
  final int stride = width * samples;
  final List<int> filtered = io.zlib.decode(compressed.takeBytes());
  if (filtered.length < (stride + 1) * height) {
    throw const FormatException('Truncated PNG image data.');
  }
  // Undo each row's filter: a byte is stored as its difference from a
  // prediction made of the bytes to its left (a), above it (b) and above
  // that one's left (c).
  final pixels = Uint8List(stride * height);
  var source = 0;
  for (var y = 0; y < height; y += 1) {
    final int filter = filtered[source];
    source += 1;
    final int row = y * stride;
    for (var x = 0; x < stride; x += 1) {
      final int a = x >= samples ? pixels[row + x - samples] : 0;
      final int b = y > 0 ? pixels[row - stride + x] : 0;
      final int c = x >= samples && y > 0 ? pixels[row - stride + x - samples] : 0;
      final int prediction;
      switch (filter) {
        case 0:
          prediction = 0;
        case 1:
          prediction = a;
        case 2:
          prediction = b;
        case 3:
          prediction = (a + b) >> 1;
        case 4:
          final int p = a + b - c;
          final int pa = (p - a).abs();
          final int pb = (p - b).abs();
          final int pc = (p - c).abs();
          prediction = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c);
        default:
          throw FormatException('Invalid PNG image: row filter $filter.');
      }
      pixels[row + x] = (filtered[source] + prediction) & 0xff;
      source += 1;
    }
  }

  final rgba = Uint8List(width * height * 4);
  for (var pixel = 0, i = 0, o = 0; pixel < width * height; pixel += 1, i += samples, o += 4) {
    switch (colorType) {
      case _kPngRgba:
        rgba[o] = pixels[i];
        rgba[o + 1] = pixels[i + 1];
        rgba[o + 2] = pixels[i + 2];
        rgba[o + 3] = pixels[i + 3];
      case _kPngRgb:
        rgba[o] = pixels[i];
        rgba[o + 1] = pixels[i + 1];
        rgba[o + 2] = pixels[i + 2];
        rgba[o + 3] = 0xff;
      case _kPngGray:
        rgba[o] = rgba[o + 1] = rgba[o + 2] = pixels[i];
        rgba[o + 3] = 0xff;
      case _kPngGrayAlpha:
        rgba[o] = rgba[o + 1] = rgba[o + 2] = pixels[i];
        rgba[o + 3] = pixels[i + 1];
      case _kPngPalette:
        final int index = pixels[i];
        if (palette == null || index * 3 + 2 >= palette.length) {
          throw const FormatException('Invalid PNG image: a color outside the palette.');
        }
        rgba[o] = palette[index * 3];
        rgba[o + 1] = palette[index * 3 + 1];
        rgba[o + 2] = palette[index * 3 + 2];
        rgba[o + 3] = paletteAlpha != null && index < paletteAlpha.length
            ? paletteAlpha[index]
            : 0xff;
    }
  }
  return rgba;
}

/// Exception thrown when an error is returned from the [SkiaGoldClient].
class SkiaException implements Exception {
  /// Creates a new `SkiaException` with a required error [message].
  const SkiaException(this.message);

  /// A message describing the error.
  final String message;

  /// Returns a description of the Skia exception.
  ///
  /// The description always contains the [message].
  @override
  String toString() => 'SkiaException: $message';
}

/// A client for uploading image tests and making baseline requests to the
/// Flutter Gold Dashboard.
class SkiaGoldClient {
  /// Creates a [SkiaGoldClient] with the given [workDirectory] and [Platform].
  ///
  /// All other parameters are optional. They may be provided in tests to
  /// override the defaults for [fs], [process], and [httpClient].
  SkiaGoldClient(
    this.workDirectory, {
    required this.fs,
    required this.process,
    required this.platform,
    required this.httpClient,
    required this.log,
  });

  /// Monotonically increasing counter combined with process ID to ensure unique
  /// temporary file names during atomic cache writes.
  static int _tempFileCounter = 0;

  /// The file system to use for storing the local clone of the repository.
  ///
  /// This is useful in tests, where a local file system (the default) can be
  /// replaced by a memory file system.
  final FileSystem fs;

  /// The environment (current working directory, identity of the OS,
  /// environment variables, etc).
  final Platform platform;

  /// A controller for launching sub-processes.
  ///
  /// This is useful in tests, where the real process manager (the default) can
  /// be replaced by a mock process manager that doesn't really create
  /// sub-processes.
  final ProcessManager process;

  /// A client for making Http requests to the Flutter Gold dashboard.
  final io.HttpClient httpClient;

  /// The local [Directory] within the comparison root for the current test
  /// context. In this directory, the client will create image and JSON files
  /// for the goldctl tool to use.
  ///
  /// This is informed by [FlutterGoldenFileComparator.basedir]. It cannot be
  /// null.
  final Directory workDirectory;

  /// The logging function to use when reporting messages to the console.
  final LogCallback log;

  /// The local [Directory] where the Flutter repository is hosted.
  ///
  /// Uses the [fs] file system.
  Directory get _flutterRoot => fs.directory(platform.environment[_kFlutterRootKey]);

  /// The path to the local [Directory] where the goldctl tool is hosted.
  ///
  /// Uses the [platform] environment in this implementation.
  String get _goldctl => platform.environment[_kGoldctlKey]!;

  /// Prepares the local work space for golden file testing and calls the
  /// goldctl `auth` command.
  ///
  /// This ensures that the goldctl tool is authorized and ready for testing.
  /// Used by the [FlutterPostSubmitFileComparator] and the
  /// [FlutterPreSubmitFileComparator].
  Future<void> auth() async {
    if (await clientIsAuthorized()) {
      return;
    }
    final authCommand = <String>[
      _goldctl,
      'auth',
      '--work-dir',
      workDirectory.childDirectory('temp').path,
      '--luci',
    ];

    final io.ProcessResult result = await process.run(authCommand);

    if (result.exitCode != 0) {
      final buf = StringBuffer()
        ..writeln('Skia Gold authorization failed.')
        ..writeln(
          'Luci environments authenticate using the file provided '
          'by LUCI_CONTEXT. There may be an error with this file or Gold '
          'authentication.',
        )
        ..writeln('Debug information for Gold --------------------------------')
        ..writeln('stdout: ${result.stdout}')
        ..writeln('stderr: ${result.stderr}');
      throw SkiaException(buf.toString());
    }
  }

  /// Signals if this client is initialized for uploading images to the Gold
  /// service.
  ///
  /// Since Flutter framework tests are executed in parallel, and in random
  /// order, this will signal is this instance of the Gold client has been
  /// initialized.
  bool _initialized = false;

  /// Executes the `imgtest init` command in the goldctl tool.
  ///
  /// The `imgtest` command collects and uploads test results to the Skia Gold
  /// backend, the `init` argument initializes the current test. Used by the
  /// [FlutterPostSubmitFileComparator].
  Future<void> imgtestInit() async {
    // This client has already been initialized
    if (_initialized) {
      return;
    }

    final File keys = workDirectory.childFile('keys.json');
    final File failures = workDirectory.childFile('failures.json');

    await keys.writeAsString(_getKeysJSON());
    await failures.create();
    final String commitHash = await _getCurrentCommit();

    final imgtestInitCommand = <String>[
      _goldctl,
      'imgtest',
      'init',
      '--instance',
      'flutter',
      '--work-dir',
      workDirectory.childDirectory('temp').path,
      '--commit',
      commitHash,
      '--keys-file',
      keys.path,
      '--failure-file',
      failures.path,
      '--passfail',
    ];

    final io.ProcessResult result = await process.run(imgtestInitCommand);

    if (result.exitCode != 0) {
      _initialized = false;
      final buf = StringBuffer()
        ..writeln('Skia Gold imgtest init failed.')
        ..writeln('An error occurred when initializing golden file test with ')
        ..writeln('goldctl.')
        ..writeln()
        ..writeln('Debug information for Gold --------------------------------')
        ..writeln('stdout: ${result.stdout}')
        ..writeln('stderr: ${result.stderr}');
      throw SkiaException(buf.toString());
    }
    _initialized = true;
  }

  /// Executes the `imgtest add` command in the goldctl tool.
  ///
  /// The `imgtest` command collects and uploads test results to the Skia Gold
  /// backend, the `add` argument uploads the current image test. A response is
  /// returned from the invocation of this command that indicates a pass or fail
  /// result.
  ///
  /// The [testName] and [goldenFile] parameters reference the current
  /// comparison being evaluated by the [FlutterPostSubmitFileComparator].
  Future<bool> imgtestAdd(String testName, File goldenFile) async {
    final imgtestCommand = <String>[
      _goldctl,
      'imgtest',
      'add',
      '--work-dir',
      workDirectory.childDirectory('temp').path,
      '--test-name',
      cleanTestName(testName),
      '--png-file',
      goldenFile.path,
      '--passfail',
    ];

    final io.ProcessResult result = await process.run(imgtestCommand);

    if (result.exitCode != 0) {
      // If an unapproved image has made it to post-submit, throw to close the
      // tree.
      String? resultContents;
      final File resultFile = workDirectory.childFile(fs.path.join('result-state.json'));
      if (resultFile.existsSync()) {
        resultContents = await resultFile.readAsString();
      }

      final buf = StringBuffer()
        ..writeln('Skia Gold received an unapproved image in post-submit ')
        ..writeln('testing. Golden file images in flutter/flutter are triaged ')
        ..writeln('in pre-submit during code review for the given PR.')
        ..writeln()
        ..writeln('Visit https://flutter-gold.skia.org/ to view and approve ')
        ..writeln('the image(s), or revert the associated change. For more ')
        ..writeln('information, visit the wiki: ')
        ..writeln(
          'https://github.com/flutter/flutter/blob/main/docs/contributing/testing/Writing-a-golden-file-test-for-package-flutter.md',
        )
        ..writeln()
        ..writeln('Debug information for Gold --------------------------------')
        ..writeln('stdout: ${result.stdout}')
        ..writeln('stderr: ${result.stderr}')
        ..writeln()
        ..writeln('result-state.json: ${resultContents ?? 'No result file found.'}');
      throw SkiaException(buf.toString());
    }

    return true;
  }

  /// Signals if this client is initialized for uploading tryjobs to the Gold
  /// service.
  ///
  /// Since Flutter framework tests are executed in parallel, and in random
  /// order, this will signal is this instance of the Gold client has been
  /// initialized for tryjobs.
  bool _tryjobInitialized = false;

  /// Executes the `imgtest init` command in the goldctl tool for tryjobs.
  ///
  /// The `imgtest` command collects and uploads test results to the Skia Gold
  /// backend, the `init` argument initializes the current tryjob. Used by the
  /// [FlutterPreSubmitFileComparator].
  Future<void> tryjobInit() async {
    // This client has already been initialized
    if (_tryjobInitialized) {
      return;
    }

    final File keys = workDirectory.childFile('keys.json');
    final File failures = workDirectory.childFile('failures.json');

    await keys.writeAsString(_getKeysJSON());
    await failures.create();
    final String commitHash = await _getCurrentCommit();

    final imgtestInitCommand = <String>[
      _goldctl,
      'imgtest',
      'init',
      '--instance',
      'flutter',
      '--work-dir',
      workDirectory.childDirectory('temp').path,
      '--commit',
      commitHash,
      '--keys-file',
      keys.path,
      '--failure-file',
      failures.path,
      '--passfail',
      '--crs',
      'github',
      '--patchset_id',
      commitHash,
      ...getCIArguments(),
    ];

    final io.ProcessResult result = await process.run(imgtestInitCommand);

    if (result.exitCode != 0) {
      _tryjobInitialized = false;
      final buf = StringBuffer()
        ..writeln('Skia Gold tryjobInit failure.')
        ..writeln('An error occurred when initializing golden file tryjob with ')
        ..writeln('goldctl.')
        ..writeln()
        ..writeln('Debug information for Gold --------------------------------')
        ..writeln('stdout: ${result.stdout}')
        ..writeln('stderr: ${result.stderr}');
      throw SkiaException(buf.toString());
    }
    _tryjobInitialized = true;
  }

  /// Executes the `imgtest add` command in the goldctl tool for tryjobs.
  ///
  /// The `imgtest` command collects and uploads test results to the Skia Gold
  /// backend, the `add` argument uploads the current image test. A response is
  /// returned from the invocation of this command that indicates a pass or fail
  /// result for the tryjob.
  ///
  /// The [testName] and [goldenFile] parameters reference the current
  /// comparison being evaluated by the [FlutterPreSubmitFileComparator].
  ///
  /// If the tryjob fails due to pixel differences, the method will succeed
  /// as the failure will be triaged in the 'Flutter Gold' dashboard, and the
  /// `stdout` will contain the failure message; otherwise will return `null`.
  Future<String?> tryjobAdd(String testName, File goldenFile) async {
    final imgtestCommand = <String>[
      _goldctl,
      'imgtest',
      'add',
      '--work-dir',
      workDirectory.childDirectory('temp').path,
      '--test-name',
      cleanTestName(testName),
      '--png-file',
      goldenFile.path,
    ];

    final io.ProcessResult result = await process.run(imgtestCommand);

    final resultStdout = result.stdout.toString();
    if (result.exitCode != 0 &&
        !(resultStdout.contains('Untriaged') || resultStdout.contains('negative image'))) {
      String? resultContents;
      final File resultFile = workDirectory.childFile(fs.path.join('result-state.json'));
      if (resultFile.existsSync()) {
        resultContents = await resultFile.readAsString();
      }
      final buf = StringBuffer()
        ..writeln('Unexpected Gold tryjobAdd failure.')
        ..writeln('Tryjob execution for golden file test $testName failed for')
        ..writeln('a reason unrelated to pixel comparison.')
        ..writeln()
        ..writeln('Debug information for Gold --------------------------------')
        ..writeln('stdout: ${result.stdout}')
        ..writeln('stderr: ${result.stderr}')
        ..writeln()
        ..writeln()
        ..writeln('result-state.json: ${resultContents ?? 'No result file found.'}');
      throw SkiaException(buf.toString());
    }
    return result.exitCode == 0 ? null : resultStdout;
  }

  /// Sends every PNG file under [images] to Flutter Gold as a result of the
  /// pull request's tryjob, a file's path under [images] being its golden's
  /// name, as [tryjobAdd] takes it.
  ///
  /// This is for a runner whose tests have no network and so cannot send
  /// their images themselves: the tests leave the images that are to go to
  /// Gold in a directory (the offline comparator's `FLUTTER_GOLD_FAILURES`:
  /// the images Gold does not accept, and those of tests Gold does not
  /// know), and the runner sends them once the tests are over. Gold then
  /// shows them on the pull request's page, to be triaged.
  ///
  /// Authorizes and initializes the tryjob first ([auth], [tryjobInit]) if
  /// there is an image to send.
  ///
  /// Returns, by golden name without its extension, what [tryjobAdd] returned
  /// for each image: Gold's message for an image it holds as untriaged or
  /// negative, null for one it accepts.
  Future<Map<String, String?>> tryjobAddDirectory(Directory images) async {
    final List<File> files =
        images
            .listSync(recursive: true)
            .whereType<File>()
            .where((File file) => path.extension(file.path) == '.png')
            .toList()
          ..sort((File a, File b) => a.path.compareTo(b.path));
    final results = <String, String?>{};
    if (files.isEmpty) {
      return results;
    }
    await auth();
    await tryjobInit();
    for (final file in files) {
      final String golden = fs.path.relative(file.path, from: images.path);
      results[cleanTestName(golden)] = await tryjobAdd(golden, file);
    }
    return results;
  }

  /// Returns the latest positive digest for the given test known to Flutter
  /// Gold at head.
  Future<String?> getExpectationForTest(String testName) async {
    late String? expectation;
    final String traceID = getTraceID(testName);
    final Uri requestForExpectations = Uri.parse(
      'https://flutter-gold.skia.org/json/v2/latestpositivedigest/$traceID',
    );
    late String rawResponse;
    try {
      final io.HttpClientRequest request = await httpClient.getUrl(requestForExpectations);
      final io.HttpClientResponse response = await request.close();
      rawResponse = await utf8.decodeStream(response);
      final dynamic jsonResponse = json.decode(rawResponse);
      if (jsonResponse is! Map<String, dynamic>) {
        throw const FormatException('Skia gold expectations do not match expected format.');
      }
      expectation = jsonResponse['digest'] as String?;
    } on FormatException catch (error) {
      log(
        'Formatting error detected requesting expectations from Flutter Gold.\n'
        'error: $error\n'
        'url: $requestForExpectations\n'
        'response: $rawResponse',
      );
      rethrow;
    }
    return expectation;
  }

  /// Returns a list of bytes representing the golden image retrieved from the
  /// Flutter Gold dashboard.
  ///
  /// The provided image hash represents an expectation from Flutter Gold.
  /// Baselines are cached on disk at `.dart_tool/flutter_goldens_cache/baselines`
  /// to avoid redundant network requests across test runs.
  Future<List<int>> getImageBytes(String imageHash) async {
    Directory? cacheDirectory;
    if (platform.environment.containsKey(_kFlutterRootKey)) {
      cacheDirectory = _flutterRoot
          .childDirectory('.dart_tool')
          .childDirectory('flutter_goldens_cache')
          .childDirectory('baselines');
      final File cachedFile = cacheDirectory.childFile('$imageHash.png');
      if (cachedFile.existsSync()) {
        return cachedFile.readAsBytes();
      }
    }

    final imageBytes = <int>[];
    final Uri requestForImage = Uri.parse(
      'https://flutter-gold.skia.org/img/images/$imageHash.png',
    );
    final io.HttpClientRequest request = await httpClient.getUrl(requestForImage);
    final io.HttpClientResponse response = await request.close();
    await response.forEach((List<int> bytes) => imageBytes.addAll(bytes));

    if (cacheDirectory != null && imageBytes.isNotEmpty) {
      try {
        if (!cacheDirectory.existsSync()) {
          cacheDirectory.createSync(recursive: true);
        }
        final int pid = io.pid;
        final int counter = _tempFileCounter;
        _tempFileCounter += 1;
        final File tempFile = cacheDirectory.childFile('$imageHash.png.tmp.${pid}_$counter');
        await tempFile.writeAsBytes(imageBytes, flush: true);
        final File targetFile = cacheDirectory.childFile('$imageHash.png');
        try {
          if (!targetFile.existsSync()) {
            await tempFile.rename(targetFile.path);
          }
        } on FileSystemException {
          if (!targetFile.existsSync()) {
            rethrow;
          }
        } finally {
          try {
            if (tempFile.existsSync()) {
              tempFile.deleteSync();
            }
          } catch (_) {}
        }
      } catch (_) {
        // Caching is best-effort.
      }
    }

    return imageBytes;
  }

  /// Returns the current commit hash of the Flutter repository.
  Future<String> _getCurrentCommit() async {
    if (!_flutterRoot.existsSync()) {
      throw SkiaException('Flutter root could not be found: $_flutterRoot\n');
    } else {
      final io.ProcessResult revParse = await process.run(<String>[
        'git',
        'rev-parse',
        'HEAD',
      ], workingDirectory: _flutterRoot.path);
      if (revParse.exitCode != 0) {
        throw const SkiaException('Current commit of Flutter can not be found.');
      }
      return (revParse.stdout as String).trim();
    }
  }

  /// Returns a JSON String with keys value pairs used to uniquely identify the
  /// configuration that generated the given golden file.
  ///
  /// Currently, the only key value pairs being tracked is the platform the
  /// image was rendered on, and for web tests, the browser the image was
  /// rendered on.
  String _getKeysJSON() {
    final String? webRenderer = _webRendererValue;
    final keys = <String, dynamic>{
      'Platform': platform.operatingSystem,
      'CI': 'luci',
      if (_isImpeller) 'impeller': 'swiftshader',
    };
    if (isBrowserTest) {
      keys['Browser'] = _browserKey;
      keys['Platform'] = '${keys['Platform']}-browser';
      if (webRenderer != null) {
        keys['WebRenderer'] = webRenderer;
      }
    }
    return json.encode(keys);
  }

  /// Removes the file extension from the [fileName] to represent the test name
  /// properly.
  String cleanTestName(String fileName) {
    return fileName.split(path.extension(fileName))[0];
  }

  /// Returns a boolean value to prevent the client from re-authorizing itself
  /// for multiple tests.
  Future<bool> clientIsAuthorized() async {
    final File authFile = workDirectory.childFile(fs.path.join('temp', 'auth_opt.json'));

    if (authFile.existsSync()) {
      final String contents = await authFile.readAsString();
      final decoded = json.decode(contents) as Map<String, dynamic>;
      return !(decoded['GSUtil'] as bool);
    }
    return false;
  }

  /// Returns a list of arguments for initializing a tryjob based on the testing
  /// environment.
  List<String> getCIArguments() {
    // TODO(mdebbar): Read the build ID from a dedicated environment variable.
    // https://github.com/flutter/flutter/issues/198502
    //
    // LUCI sets LOGDOG_STREAM_PREFIX to `buildbucket/<host>/<build ID>`,
    // optionally followed by more path segments.
    final String logdogPrefix = platform.environment['LOGDOG_STREAM_PREFIX']!;
    final RegExpMatch? buildId = RegExp(r'^buildbucket/[^/]+/(\d+)(?:/|$)')
        .firstMatch(logdogPrefix);
    if (buildId == null) {
      throw SkiaException(
        'Could not find the Buildbucket build ID in LOGDOG_STREAM_PREFIX: $logdogPrefix',
      );
    }
    final String jobId = buildId.group(1)!;
    final List<String> refs = platform.environment['GOLD_TRYJOB']!.split('/');
    final String pullRequest = refs[refs.length - 2];

    return <String>['--changelist', pullRequest, '--cis', 'buildbucket', '--jobid', jobId];
  }

  /// Whether this client is running tests for a browser.
  bool get isBrowserTest => platform.environment[_kTestBrowserKey] != null;

  bool get _isBrowserSkiaTest {
    return isBrowserTest &&
        switch (platform.environment[_kWebRendererKey]) {
          'canvaskit' || 'skwasm' => true,
          _ => false,
        };
  }

  String? get _webRendererValue {
    return _isBrowserSkiaTest ? platform.environment[_kWebRendererKey] : null;
  }

  bool get _isImpeller {
    return platform.environment[_kImpellerKey] != null;
  }

  String get _browserKey {
    assert(isBrowserTest);
    return platform.environment[_kTestBrowserKey]!;
  }

  /// Returns a trace id based on the current testing environment to lookup
  /// the latest positive digest on Flutter Gold with a hex-encoded md5 hash of
  /// the image keys.
  String getTraceID(String testName) {
    final String? webRenderer = _webRendererValue;
    final bool isLuci = platform.environment.containsKey('SWARMING_TASK_ID');
    // On LUCI CI, web tests capture baselines on Linux ('linux-browser').
    // When running browser tests locally on macOS/Windows, we normalize the
    // platform to 'linux-browser' so that local tests query the canonical CI baselines.
    // Native tests preserve platform.operatingSystem directly.
    final String platformValue = isBrowserTest
        ? (isLuci ? '${platform.operatingSystem}-browser' : 'linux-browser')
        : platform.operatingSystem;
    final parameters = <String, Object?>{
      if (isBrowserTest) 'Browser': _browserKey,
      'CI': 'luci',
      'Platform': platformValue,
      'WebRenderer': ?webRenderer,
      if (_isImpeller) 'impeller': 'swiftshader',
      'name': testName,
      'source_type': 'flutter',
    };
    final sorted = <String, Object?>{};
    for (final String key in parameters.keys.toList()..sort()) {
      sorted[key] = parameters[key];
    }
    final String jsonTrace = json.encode(sorted);
    final md5Sum = md5.convert(utf8.encode(jsonTrace)).toString();
    return md5Sum;
  }
}
