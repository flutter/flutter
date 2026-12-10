// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dtd/dtd.dart';
import 'package:file/memory.dart';
import 'package:flutter/widget_previews.dart' show Preview;
import 'package:flutter/widgets.dart' show Brightness, Size, SizedBox, Text;
import 'package:flutter_tools/src/artifacts.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/cache.dart';
import 'package:flutter_tools/src/convert.dart';
import 'package:flutter_tools/src/dart/analysis.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/widget_preview/analytics.dart';
import 'package:flutter_tools/src/widget_preview/dtd_services.dart';
import 'package:flutter_tools/src/widget_preview/dtd_types.dart';
import 'package:flutter_tools/src/widget_preview/persistent_preferences.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:test/fake.dart';
import 'package:widget_preview_scaffold/src/dtd/dtd_services.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart'
    as scaffold_preview;
import 'package:widget_preview_scaffold/src/widget_preview_scaffold_controller.dart';

import '../../../../packages/flutter_tools/test/commands.shard/permeable/utils/project_testing_utils.dart';
import '../../../../packages/flutter_tools/test/integration.shard/test_utils.dart'
    show fileSystem, platform, processManager;
import '../../../../packages/flutter_tools/test/src/common.dart';
import '../../../../packages/flutter_tools/test/src/fakes.dart';

const _kProjectRootPath = '/project';

class FakeFlutterProject extends Fake implements FlutterProject {
  FakeFlutterProject();
}

class FakeAnalysisServer extends Fake implements AnalysisServer {
  @override
  Future<void> connectToDtd({required Uri dtdUri}) async {}
}

class _WindowsFakeScaffoldDtdServices extends Fake
    implements WidgetPreviewScaffoldDtdServices {
  @override
  bool get isWindows => true;

  @override
  scaffold_preview.PreviewListResponse Function({String? fileUri})?
  onGetPreviews;

  @override
  Future<scaffold_preview.CapturePreviewResponse> Function(
    scaffold_preview.PreviewCaptureRequest request,
  )?
  onCapturePreview;
}

void _stubDevToolsAddress(WidgetPreviewDtdServices server) {
  server.setDevToolsServerAddress(
    devToolsServerAddress: Uri.http('localhost:8282', 'devtools'),
    applicationUri: Uri(scheme: 'ws', host: 'localhost', port: 1234),
  );
}

void main() {
  group('$WidgetPreviewDtdServices', () {
    late WidgetPreviewDtdServices dtdServer;
    late LoggingProcessManager loggingProcessManager;
    late Logger logger;
    WidgetPreviewScaffoldDtdServices? scaffoldDtd;

    setUp(() async {
      loggingProcessManager = LoggingProcessManager();
      logger = BufferLogger.test();
    });

    tearDown(() async {
      await scaffoldDtd?.closeDtd();
      scaffoldDtd = null;
      await dtdServer.shutdownHooks.runShutdownHooks(logger);
    });

    Future<WidgetPreviewDtdServices> launchDtdServer({
      LoggingProcessManager? dtdProcessManager,
      void Function()? onHotRestartPreviewerRequest,
      Future<SyncPreviewsResponse> Function({required Duration timeout})?
      onSyncPreviews,
      Uri? Function()? webPreviewUriProvider,
    }) async {
      final resolvedProcessManager = dtdProcessManager ?? processManager;
      final String flutterRoot = getFlutterRoot();
      final cache = Cache.test(
        rootOverride: fileSystem.directory(flutterRoot),
        flutterRoot: flutterRoot,
        fileSystem: fileSystem,
        logger: logger,
        platform: platform,
        processManager: resolvedProcessManager,
      );
      final artifacts = CachedArtifacts(
        fileSystem: fileSystem,
        cache: cache,
        platform: platform,
        operatingSystemUtils: cache.osUtils,
      );
      final server = WidgetPreviewDtdServices(
        previewAnalytics: WidgetPreviewAnalytics(
          analytics: getInitializedFakeAnalyticsInstance(
            // We don't care about anything written to the file system by analytics, so we're safe
            // to use a different file system here.
            fs: MemoryFileSystem.test(),
            fakeFlutterVersion: FakeFlutterVersion(),
          ),
        ),
        fs: MemoryFileSystem.test(),
        logger: logger,
        shutdownHooks: ShutdownHooks(),
        dtdLauncher: DtdLauncher(
          logger: logger,
          artifacts: artifacts,
          processManager: resolvedProcessManager,
        ),
        lspPreviewsProvider: () => null,
        onHotRestartPreviewerRequest: onHotRestartPreviewerRequest ?? () {},
        onSyncPreviews:
            onSyncPreviews ??
            ({required Duration timeout}) async => const SyncPreviewsResponse(
              compileSuccess: true,
              errorPreviewCount: 0,
              fullRestart: false,
              reloaded: false,
            ),
        project: FakeFlutterProject(),
        projectRootPath: _kProjectRootPath,
        addUuidToServiceName: false,
        webPreviewUriProvider: webPreviewUriProvider ?? () => null,
      );
      await server.launchAndConnect(analysisServer: FakeAnalysisServer());
      return server;
    }

    Future<WidgetPreviewScaffoldDtdServices> connectPrimaryScaffold() async {
      final dtd = WidgetPreviewScaffoldDtdServices();
      scaffoldDtd = dtd;
      await dtd.connect(dtdUri: dtdServer.dtdUri);
      return dtd;
    }

    test(
      'handles ${WidgetPreviewDtdServices.kHotRestartPreviewer} invocations',
      () async {
        // Start DTD and register the widget preview DTD services with a custom handler for hot
        // restart requests.
        final hotRestartRequestCompleter = Completer<void>();
        dtdServer = await launchDtdServer(
          onHotRestartPreviewerRequest: hotRestartRequestCompleter.complete,
          dtdProcessManager: loggingProcessManager,
        );

        // Connect to the DTD instance and invoke the hot restart endpoint.
        final WidgetPreviewScaffoldDtdServices dtd =
            await connectPrimaryScaffold();

        await dtd.hotRestartPreviewer();

        // Ensure the custom handler is actually invoked.
        await hotRestartRequestCompleter.future;
      },
    );

    test(
      'handles ${WidgetPreviewDtdServices.kGetServiceInfo} invocations',
      () async {
        Uri? currentWebUri;
        dtdServer = await launchDtdServer(
          webPreviewUriProvider: () => currentWebUri,
        );
        final WidgetPreviewScaffoldDtdServices dtd =
            await connectPrimaryScaffold();
        await dtdServer.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );

        final expectedWebUri = Uri.parse('http://127.0.0.1:8080');
        currentWebUri = expectedWebUri;

        final Map<String, Object?> info = (await dtd.dtd.call(
          WidgetPreviewDtdServices.kWidgetPreviewServiceRoot,
          WidgetPreviewDtdServices.kGetServiceInfo,
        )).result;
        expect(info[PreviewServiceInfo.kType], PreviewServiceInfo.kTypeName);
        expect(info[PreviewServiceInfo.kDtdUri], dtdServer.dtdUri.toString());
        expect(info[PreviewServiceInfo.kProjectRoot], _kProjectRootPath);
        expect(
          info[PreviewServiceInfo.kPreviewService],
          WidgetPreviewDtdServices.kWidgetPreviewServiceRoot,
        );
        expect(
          info[PreviewServiceInfo.kScaffoldService],
          WidgetPreviewDtdServices.kWidgetPreviewScaffoldServiceRoot,
        );
        expect(
          info[PreviewServiceInfo.kScaffoldStream],
          WidgetPreviewDtdServices.kWidgetPreviewScaffoldStreamRoot,
        );
        expect(
          info[PreviewServiceInfo.kWebPreviewUri],
          expectedWebUri.toString(),
        );
        expect(info[PreviewServiceInfo.kScaffoldConnected], isTrue);
      },
    );

    test(
      'handles ${WidgetPreviewDtdServices.kGetDevToolsUri} invocation',
      () async {
        // Start DTD and register the widget preview DTD services.
        dtdServer = await launchDtdServer(
          dtdProcessManager: loggingProcessManager,
        );

        // Connect to the DTD instance and invoke the getDevToolsUri endpoint.
        final WidgetPreviewScaffoldDtdServices dtd =
            await connectPrimaryScaffold();

        final devToolsUriResponseFuture = dtd.getDevToolsUri();

        dtdServer.setDevToolsServerAddress(
          devToolsServerAddress: Uri.http('localhost:8282', 'devtools'),
          applicationUri: Uri(scheme: 'ws', host: 'localhost', port: 1234),
        );
        final actualDevToolsUri = await dtdServer.devToolsServerAddress;
        expect(await devToolsUriResponseFuture, actualDevToolsUri);
      },
    );

    test('can set and retreive values from $PersistentPreferences', () async {
      dtdServer = await launchDtdServer();

      // The properties file should be created by the PersistentProperties constructor.
      final File preferencesFile = dtdServer.preferences.file;
      expect(preferencesFile.existsSync(), true);

      // Connect to the DTD instance.
      final WidgetPreviewScaffoldDtdServices dtd =
          await connectPrimaryScaffold();

      const kTestKey = 'myKey';

      // The preferences file should be empty.
      expect(await dtd.getPreference(kTestKey), null);
      expect(preferencesFile.readAsStringSync(), isEmpty);

      // Set a preference and ensure it's read back.
      const kFirstValue = 'foo';
      await dtd.setPreference(kTestKey, kFirstValue);
      expect(await dtd.getPreference(kTestKey), kFirstValue);
      expect(json.decode(preferencesFile.readAsStringSync()), {
        kTestKey: kFirstValue,
      });

      // Overwrite kTestKey and ensure it's read back.
      const kSecondValue = 'bar';
      await dtd.setPreference(kTestKey, kSecondValue);
      expect(await dtd.getPreference(kTestKey), kSecondValue);
      expect(json.decode(preferencesFile.readAsStringSync()), {
        kTestKey: kSecondValue,
      });

      // Write a flag.
      const kFlagKey = 'flag';
      await dtd.setPreference(kFlagKey, true);
      expect(await dtd.getFlag(kFlagKey), true);
      expect(json.decode(preferencesFile.readAsStringSync()), {
        kFlagKey: true,
        kTestKey: kSecondValue,
      });

      // Remove an entry.
      await dtd.setPreference(kTestKey, null);
      expect(await dtd.getPreference(kTestKey), null);
      expect(json.decode(preferencesFile.readAsStringSync()), {kFlagKey: true});
    });

    test(
      'registers ${WidgetPreviewScaffoldDtdServices.kGetPreviews} on scaffold '
      'service and delegates ${WidgetPreviewDtdServices.kListPreviews} end-to-end',
      () async {
        var syncCalls = 0;
        dtdServer = await launchDtdServer(
          onSyncPreviews: ({required Duration timeout}) async {
            syncCalls++;
            return const SyncPreviewsResponse(
              compileSuccess: true,
              errorPreviewCount: 0,
              fullRestart: false,
              reloaded: true,
            );
          },
        );
        _stubDevToolsAddress(dtdServer);

        var currentPreviews = <scaffold_preview.WidgetPreview>[
          scaffold_preview.WidgetPreview.test(
            builder: () => const SizedBox(),
            column: 5,
            functionName: 'cardPreview',
            libraryUri: 'package:my_app/card.dart',
            line: 12,
            packageName: 'my_app',
            previewData: const Preview(
              brightness: Brightness.light,
              group: 'Cards',
              name: 'Mobile Light',
              size: Size(375, 667),
            ),
            scriptUri: 'file:///my_app/lib/card.dart',
          ),
          scaffold_preview.WidgetPreview.test(
            builder: () => const Text('broken'),
            column: 1,
            errorMessage: 'package:my_app/broken.dart has errors!',
            functionName: 'brokenPreview',
            hasError: true,
            libraryUri: 'package:my_app/broken.dart',
            line: 20,
            packageName: 'my_app',
            previewData: const Preview(group: 'Invalid Previews'),
            scriptUri: 'file:///my_app/lib/broken.dart',
          ),
          scaffold_preview.WidgetPreview.test(
            builder: () => const SizedBox(),
            column: 3,
            functionName: 'multiVariant',
            libraryUri: 'package:my_app/multi.dart',
            line: 8,
            multiPreviewIndex: 2,
            packageName: 'my_app',
            previewData: const Preview(
              size: Size.infinite,
              textScaleFactor: double.nan,
            ),
            scriptUri: 'file:///my_app/lib/multi.dart',
          ),
        ];

        final dtd = WidgetPreviewScaffoldDtdServices();
        scaffoldDtd = dtd;
        final controller = WidgetPreviewScaffoldController(
          dtdServicesOverride: dtd,
          previews: () => currentPreviews,
        );

        await dtd.connect(dtdUri: dtdServer.dtdUri);
        await dtdServer.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );
        expect(controller.filterBySelectedFileListenable.value, isTrue);

        final PreviewListResponse allPreviews =
            PreviewListResponse.fromDTDResponse(
              await dtd.dtd.call(
                WidgetPreviewDtdServices.kWidgetPreviewScaffoldServiceRoot,
                WidgetPreviewScaffoldDtdServices.kGetPreviews,
              ),
            );
        expect(allPreviews.previews, hasLength(3));
        expect(
          allPreviews.previews[0].id,
          'package:my_app/card.dart::cardPreview',
        );
        expect(allPreviews.previews[0].hasError, isFalse);
        expect(
          allPreviews.previews[1].id,
          'package:my_app/broken.dart::brokenPreview',
        );
        expect(allPreviews.previews[1].hasError, isTrue);
        expect(
          allPreviews.previews[1].errorMessage,
          'package:my_app/broken.dart has errors!',
        );
        expect(
          allPreviews.previews[2].id,
          'package:my_app/multi.dart::multiVariant#2',
        );
        expect(allPreviews.previews[2].multiPreviewIndex, 2);
        expect(allPreviews.previews[2].width, isNull);
        expect(allPreviews.previews[2].height, isNull);
        expect(allPreviews.previews[2].textScaleFactor, isNull);

        final PreviewListResponse filteredList =
            PreviewListResponse.fromDTDResponse(
              await dtd.dtd.call(
                WidgetPreviewDtdServices.kWidgetPreviewServiceRoot,
                WidgetPreviewDtdServices.kListPreviews,
                params: <String, Object?>{
                  'fileUri': 'package:my_app/card.dart',
                },
              ),
            );
        expect(syncCalls, 1);
        expect(filteredList.previews, hasLength(1));
        expect(
          filteredList.previews.single.id,
          'package:my_app/card.dart::cardPreview',
        );
        expect(filteredList.previews.single.width, 375.0);
        expect(filteredList.previews.single.height, 667.0);
        expect(filteredList.previews.single.brightness, 'light');

        // Verify onHotReload refreshes the snapshot returned by getPreviews.
        currentPreviews = <scaffold_preview.WidgetPreview>[
          currentPreviews.first,
        ];
        controller.onHotReload();
        final PreviewListResponse reloadedList =
            PreviewListResponse.fromDTDResponse(
              await dtd.dtd.call(
                WidgetPreviewDtdServices.kWidgetPreviewServiceRoot,
                WidgetPreviewDtdServices.kListPreviews,
                params: <String, Object?>{'sync': false},
              ),
            );
        expect(syncCalls, 1);
        expect(reloadedList.previews, hasLength(1));
      },
    );

    test(
      'retries service registration when previous scaffold connection closes shortly after connect',
      () async {
        dtdServer = await launchDtdServer();
        _stubDevToolsAddress(dtdServer);

        final firstScaffold = WidgetPreviewScaffoldDtdServices();
        addTearDown(firstScaffold.closeDtd);
        await firstScaffold.connect(dtdUri: dtdServer.dtdUri);
        await dtdServer.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );

        dtdServer.markScaffoldDisconnected();
        final retryAttempted = Completer<void>();
        final secondScaffold = WidgetPreviewScaffoldDtdServices(
          onRegistrationRetry: () {
            if (!retryAttempted.isCompleted) {
              retryAttempted.complete();
            }
          },
        );
        scaffoldDtd = secondScaffold;
        final Future<void> reconnectFuture = secondScaffold.connect(
          dtdUri: dtdServer.dtdUri,
        );

        await retryAttempted.future;
        await firstScaffold.dtd.close();

        await reconnectFuture;
        await dtdServer.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );
        expect(dtdServer.scaffoldConnected, isTrue);
      },
    );

    test(
      'keeps running without posting Connected when another scaffold holds the service',
      () async {
        dtdServer = await launchDtdServer();
        _stubDevToolsAddress(dtdServer);

        var firstScaffoldCalls = 0;
        final firstScaffold = WidgetPreviewScaffoldDtdServices()
          ..onGetPreviews = ({String? fileUri}) {
            firstScaffoldCalls++;
            return scaffold_preview.PreviewListResponse.empty;
          };
        addTearDown(firstScaffold.closeDtd);
        await firstScaffold.connect(dtdUri: dtdServer.dtdUri);
        await dtdServer.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );

        dtdServer.markScaffoldDisconnected();
        var secondScaffoldCalls = 0;
        final secondScaffold = WidgetPreviewScaffoldDtdServices()
          ..onGetPreviews = ({String? fileUri}) {
            secondScaffoldCalls++;
            return scaffold_preview.PreviewListResponse.empty;
          };
        scaffoldDtd = secondScaffold;
        await secondScaffold.connect(dtdUri: dtdServer.dtdUri);

        // Ownership stays with the first scaffold and no Connected event is
        // emitted by the second tab.
        expect(dtdServer.scaffoldConnected, isFalse);
        await secondScaffold.dtd.call(
          WidgetPreviewDtdServices.kWidgetPreviewScaffoldServiceRoot,
          WidgetPreviewScaffoldDtdServices.kGetPreviews,
        );
        expect(firstScaffoldCalls, 1);
        expect(secondScaffoldCalls, 0);
      },
    );

    test(
      'registers capturePreview over DTD, validates params, and serializes responses',
      () async {
        dtdServer = await launchDtdServer();
        _stubDevToolsAddress(dtdServer);

        scaffold_preview.PreviewCaptureRequest? receivedRequest;
        final dtd = WidgetPreviewScaffoldDtdServices();
        scaffoldDtd = dtd;
        await dtd.connect(dtdUri: dtdServer.dtdUri);
        await dtdServer.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );

        for (final Map<String, Object?> invalidParams
            in const <Map<String, Object?>>[
              <String, Object?>{},
              <String, Object?>{'previewId': 'card', 'brightness': 'sepia'},
              <String, Object?>{'previewId': 'card', 'width': 0},
              <String, Object?>{'previewId': 'card', 'height': -10},
              <String, Object?>{'previewId': 'card', 'pumpMs': -1},
            ]) {
          await expectLater(
            dtd.dtd.call(
              WidgetPreviewDtdServices.kWidgetPreviewScaffoldServiceRoot,
              WidgetPreviewScaffoldDtdServices.kCapturePreview,
              params: invalidParams,
            ),
            throwsA(
              isA<RpcException>().having(
                (RpcException e) => e.code,
                'code',
                RpcErrorCodes.kInvalidParams,
              ),
            ),
          );
        }

        await expectLater(
          dtd.dtd.call(
            WidgetPreviewDtdServices.kWidgetPreviewScaffoldServiceRoot,
            WidgetPreviewScaffoldDtdServices.kCapturePreview,
            params: <String, Object?>{'previewId': 'card'},
          ),
          throwsA(
            isA<RpcException>().having(
              (RpcException e) => e.code,
              'code',
              WidgetPreviewScaffoldDtdServices.kCaptureUnavailableErrorCode,
            ),
          ),
        );

        dtd.onCapturePreview =
            (scaffold_preview.PreviewCaptureRequest req) async {
              receivedRequest = req;
              return const scaffold_preview.CapturePreviewResponse(
                diagnostics: <scaffold_preview.PreviewDiagnostic>[
                  scaffold_preview.PreviewDiagnostic(
                    kind: .textTruncated,
                    phase: .layout,
                    severity: .warning,
                    summary: 'Text truncated',
                    targetType: 'RenderParagraph',
                  ),
                ],
                hasErrors: false,
                imageBase64: 'cG5n',
                name: 'Card',
                pixelRatio: 2.0,
                previewId: 'package:my_app/card.dart::card',
                renderedHeight: 120.0,
                renderedWidth: 240.0,
              );
            };

        final DTDResponse validResponse = await dtd.dtd.call(
          WidgetPreviewDtdServices.kWidgetPreviewScaffoldServiceRoot,
          WidgetPreviewScaffoldDtdServices.kCapturePreview,
          params: <String, Object?>{
            'previewId': 'package:my_app/card.dart::card',
            'brightness': 'dark',
            'width': 240,
            'height': 120,
            'pixelRatio': 2,
            'textScaleFactor': 1.5,
            'includeImage': false,
            'pumpMs': 50,
          },
        );
        expect(receivedRequest?.previewId, 'package:my_app/card.dart::card');
        expect(receivedRequest?.brightness, Brightness.dark);
        expect(receivedRequest?.width, 240.0);
        expect(receivedRequest?.height, 120.0);
        expect(receivedRequest?.pixelRatio, 2.0);
        expect(receivedRequest?.textScaleFactor, 1.5);
        expect(receivedRequest?.includeImage, isFalse);
        expect(receivedRequest?.pumpMs, 50);
        expect(validResponse.result, <String, Object?>{
          'type': scaffold_preview.CapturePreviewResponse.kTypeName,
          'previewId': 'package:my_app/card.dart::card',
          'name': 'Card',
          'renderedWidth': 240.0,
          'renderedHeight': 120.0,
          'pixelRatio': 2.0,
          'imageBase64': 'cG5n',
          'hasErrors': false,
          'diagnostics': <Map<String, Object?>>[
            <String, Object?>{
              'phase': 'layout',
              'kind': 'text_truncated',
              'severity': 'warning',
              'summary': 'Text truncated',
              'targetType': 'RenderParagraph',
            },
          ],
        });
      },
    );
  });

  group('$WidgetPreviewScaffoldController', () {
    test(
      'matches Windows fileUri paths and URIs in scaffold getPreviews',
      () async {
        final windowsDtd = _WindowsFakeScaffoldDtdServices();
        final controller = WidgetPreviewScaffoldController(
          dtdServicesOverride: windowsDtd,
          previews: () => <scaffold_preview.WidgetPreview>[
            scaffold_preview.WidgetPreview.test(
              builder: () => const SizedBox(),
              column: 1,
              functionName: 'winPreview',
              libraryUri: 'package:my_app/card.dart',
              line: 5,
              packageName: 'my_app',
              previewData: const Preview(),
              scriptUri: 'file:///C:/my_app/lib/card.dart',
            ),
          ],
        );

        final scaffold_preview.PreviewListResponse byWindowsPath = controller
            .getPreviews(fileUri: r'C:\my_app\lib\card.dart');
        expect(
          byWindowsPath.toJson()['previews']! as List<Object?>,
          hasLength(1),
        );

        final scaffold_preview.PreviewListResponse byFileUri = controller
            .getPreviews(fileUri: 'file:///c:/my_app/lib/card.dart');
        expect(byFileUri.toJson()['previews']! as List<Object?>, hasLength(1));
      },
    );
  });
}
