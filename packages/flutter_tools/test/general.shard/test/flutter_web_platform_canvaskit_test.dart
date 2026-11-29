// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'package:file/file.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/bot_detector.dart';
import 'package:flutter_tools/src/base/config.dart';
import 'package:flutter_tools/src/base/io.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/platform.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/base/template.dart';
import 'package:flutter_tools/src/base/time.dart';
import 'package:flutter_tools/src/build_info.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/isolated/mustache_template.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/test/flutter_web_platform.dart';
import 'package:flutter_tools/src/web/chrome.dart';
import 'package:flutter_tools/src/web/compile.dart';
import 'package:flutter_tools/src/web/memory_fs.dart';
import 'package:shelf/shelf.dart' as shelf;

import '../../src/common.dart';
import '../../src/fake_process_manager.dart';
import '../../src/fakes.dart';

void main() {
  for (final style in <FileSystemStyle>[FileSystemStyle.posix, FileSystemStyle.windows]) {
    final styleName = style == FileSystemStyle.windows ? 'Windows' : 'POSIX';
    test('serves local CanvasKit assets with $styleName paths', () async {
      final FileSystem fileSystem = MemoryFileSystem.test(style: style);
      final logger = BufferLogger.test();
      final platform = FakePlatform(
        operatingSystem: style == FileSystemStyle.windows ? 'windows' : 'linux',
      );
      final processManager = FakeProcessManager.empty();
      final artifacts = Artifacts.test(fileSystem: fileSystem);
      final Directory projectDirectory = fileSystem.systemTempDirectory.createTempSync(
        'canvaskit_test.',
      );
      final server = _FakeServer();
      final chromiumLauncher = ChromiumLauncher(
        fileSystem: fileSystem,
        platform: platform,
        processManager: processManager,
        operatingSystemUtils: FakeOperatingSystemUtils(),
        browserFinder: (Platform platform, FileSystem fileSystem) => 'chrome',
        logger: logger,
      );
      final FlutterWebPlatform webPlatform = await FlutterWebPlatform.start(
        projectDirectory.path,
        buildDirectory: projectDirectory.childDirectory('build'),
        buildInfo: const BuildInfo(
          BuildMode.debug,
          '',
          packageConfigPath: '.dart_tool/package_config.json',
          treeShakeIcons: false,
        ),
        chromiumLauncher: chromiumLauncher,
        crossOriginIsolation: false,
        flutterProject: FlutterProject.fromDirectoryTest(projectDirectory),
        flutterTesterBinPath: artifacts.getArtifactPath(Artifact.flutterTester),
        context: _TestFlutterWebPlatformContext(
          artifacts: artifacts,
          botDetector: const FakeBotDetector(false),
          cache: Cache.test(processManager: FakeProcessManager.any()),
          config: Config.test(),
          fs: fileSystem,
          logger: logger,
          platform: platform,
          processManager: processManager,
          shutdownHooks: ShutdownHooks(),
          systemClock: const SystemClock(),
          templateRenderer: const MustacheTemplateRenderer(),
        ),
        useWasm: false,
        webMemoryFS: WebMemoryFS(),
        webRenderer: WebRendererMode.canvaskit,
        serverFactory: () async => server,
        testPackageUri: Uri.parse('test'),
      );
      try {
        for (final relativePath in <String>[
          'canvaskit.js',
          'canvaskit.wasm',
          'chromium/canvaskit.js',
          'chromium/canvaskit.wasm',
        ]) {
          final contents = 'contents of $relativePath';
          final File asset =
              fileSystem.file(
                  fileSystem.path.joinAll(<String>[
                    artifacts.getHostArtifact(HostArtifact.flutterWebSdk).path,
                    'canvaskit',
                    ...relativePath.split('/'),
                  ]),
                )
                ..createSync(recursive: true)
                ..writeAsStringSync(contents);

          final shelf.Response response = await server.handler!(
            shelf.Request('GET', Uri.parse('http://localhost/canvaskit/$relativePath')),
          );
          expect(response.statusCode, HttpStatus.ok);
          expect(
            response.headers[HttpHeaders.contentTypeHeader],
            relativePath.endsWith('.js') ? 'text/javascript' : 'application/wasm',
          );
          expect(response.headers[HttpHeaders.contentLengthHeader], asset.lengthSync().toString());
          expect(response.headers[HttpHeaders.cacheControlHeader], 'public, max-age=3600');
          expect(await response.readAsString(), contents);
        }

        fileSystem
            .directory(artifacts.getHostArtifact(HostArtifact.flutterWebSdk).path)
            .childFile('canvaskit.js')
            .writeAsStringSync('outside the CanvasKit directory');
        final File rootAsset = fileSystem.file(
          fileSystem.path.join(fileSystem.path.rootPrefix(projectDirectory.path), 'canvaskit.js'),
        )..writeAsStringSync('outside the web SDK directory');
        final encodedSeparators = style == FileSystemStyle.windows
            ? <String>['%5c', '%2f']
            : <String>['%2f', '%5c'];

        for (final path in <String>[
          'canvaskit',
          'canvaskit/',
          'canvaskit/chromium',
          'canvaskit/missing.js',
          'canvaskit-other/canvaskit.js',
          'canvaskit/../canvaskit.js',
          'canvaskit/%2e%2e/canvaskit.js',
          for (final encodedSeparator in encodedSeparators) ...<String>[
            'canvaskit/%2e%2e${encodedSeparator}canvaskit.js',
            'canvaskit/chromium/%2e%2e$encodedSeparator%2e%2e${encodedSeparator}canvaskit.js',
          ],
          'canvaskit/${Uri.encodeComponent(rootAsset.path)}',
        ]) {
          final shelf.Response response = await server.handler!(
            shelf.Request('GET', Uri.parse('http://localhost/$path')),
          );
          expect(response.statusCode, HttpStatus.notFound, reason: path);
        }
      } finally {
        await webPlatform.close();
      }
    });
  }
}

class _FakeServer implements shelf.Server {
  shelf.Handler? handler;

  @override
  Future<void> close() async {}

  @override
  void mount(shelf.Handler handler) {
    this.handler = handler;
  }

  @override
  Uri get url => Uri.parse('http://localhost');
}

/// Concrete test implementation of [FlutterWebPlatformContext].
class _TestFlutterWebPlatformContext({
  @override required final Artifacts artifacts,
  @override required final BotDetector botDetector,
  @override required final Cache cache,
  @override required final Config config,
  @override required final FileSystem fs,
  @override required final Logger logger,
  @override required final Platform platform,
  @override required final ProcessManager processManager,
  @override required final ShutdownHooks shutdownHooks,
  @override required final SystemClock systemClock,
  @override required final TemplateRenderer templateRenderer,
}) implements FlutterWebPlatformContext;
