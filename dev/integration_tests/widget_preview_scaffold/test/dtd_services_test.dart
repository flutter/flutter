// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:io'
    show HttpRequest, HttpServer, HttpStatus, WebSocket, WebSocketTransformer;

import 'package:dtd/dtd.dart';
import 'package:file/memory.dart';
import 'package:flutter/widget_previews.dart' show Preview;
import 'package:flutter/widgets.dart'
    show Brightness, Size, SizedBox, Text, WidgetsFlutterBinding;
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
import 'package:widget_preview_scaffold/src/utils/url/url.dart';
import 'package:widget_preview_scaffold/src/widget_preview.dart'
    as scaffold_preview;
import 'package:widget_preview_scaffold/src/widget_preview_scaffold_controller.dart';

import '../../../../packages/flutter_tools/test/commands.shard/permeable/utils/project_testing_utils.dart';
import '../../../../packages/flutter_tools/test/integration.shard/test_utils.dart'
    show fileSystem, platform, processManager;
import '../../../../packages/flutter_tools/test/src/common.dart';
import '../../../../packages/flutter_tools/test/src/fakes.dart';
import 'utils/widget_preview_scaffold_test_utils.dart' show makeTestPreview;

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

  @override
  FutureOr<void> Function()? onInPlaceHotReload;
}

void _stubDevToolsAddress(WidgetPreviewDtdServices server) {
  server.setDevToolsServerAddress(
    devToolsServerAddress: Uri.http('localhost:8282', 'devtools'),
    applicationUri: Uri(scheme: 'ws', host: 'localhost', port: 1234),
  );
}

void main() {
  WidgetsFlutterBinding.ensureInitialized();

  group('$WidgetPreviewDtdServices', () {
    WidgetPreviewDtdServices? dtdServer;
    late LoggingProcessManager loggingProcessManager;
    late Logger logger;
    WidgetPreviewScaffoldDtdServices? scaffoldDtd;

    setUp(() async {
      loggingProcessManager = LoggingProcessManager();
      logger = BufferLogger.test();
    });

    tearDown(() async {
      debugResetUrlTestState();
      await scaffoldDtd?.closeDtd();
      scaffoldDtd = null;
      await dtdServer?.shutdownHooks.runShutdownHooks(logger);
      dtdServer = null;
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
      dtdServer = server;
      return server;
    }

    Future<WidgetPreviewScaffoldDtdServices> connectPrimaryScaffold() async {
      final dtd = WidgetPreviewScaffoldDtdServices();
      scaffoldDtd = dtd;
      await dtd.connect(dtdUri: dtdServer!.dtdUri);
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
        final WidgetPreviewDtdServices server = await launchDtdServer(
          webPreviewUriProvider: () => currentWebUri,
        );
        final WidgetPreviewScaffoldDtdServices dtd =
            await connectPrimaryScaffold();
        await server.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );

        final expectedWebUri = Uri.parse('http://127.0.0.1:8080');
        currentWebUri = expectedWebUri;

        final Map<String, Object?> info = (await dtd.dtd.call(
          WidgetPreviewDtdServices.kWidgetPreviewServiceRoot,
          WidgetPreviewDtdServices.kGetServiceInfo,
        )).result;
        expect(info[PreviewServiceInfo.kType], PreviewServiceInfo.kTypeName);
        expect(info[PreviewServiceInfo.kDtdUri], server.dtdUri.toString());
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
        final WidgetPreviewDtdServices server = await launchDtdServer(
          dtdProcessManager: loggingProcessManager,
        );

        // Connect to the DTD instance and invoke the getDevToolsUri endpoint.
        final WidgetPreviewScaffoldDtdServices dtd =
            await connectPrimaryScaffold();

        final devToolsUriResponseFuture = dtd.getDevToolsUri();

        server.setDevToolsServerAddress(
          devToolsServerAddress: Uri.http('localhost:8282', 'devtools'),
          applicationUri: Uri(scheme: 'ws', host: 'localhost', port: 1234),
        );
        final actualDevToolsUri = await server.devToolsServerAddress;
        expect(await devToolsUriResponseFuture, actualDevToolsUri);
      },
    );

    test('can set and retreive values from $PersistentPreferences', () async {
      final WidgetPreviewDtdServices server = await launchDtdServer();

      // The properties file should be created by the PersistentProperties constructor.
      final File preferencesFile = server.preferences.file;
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
        final WidgetPreviewDtdServices server = await launchDtdServer(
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
        _stubDevToolsAddress(server);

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

        await dtd.connect(dtdUri: server.dtdUri);
        await server.waitForScaffoldConnected(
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
      'viewer-only readOnly connect skips service registration and Connected, and reloads on PreviewReloaded',
      () async {
        final WidgetPreviewDtdServices server = await launchDtdServer();
        _stubDevToolsAddress(server);

        final observerDtd = await DartToolingDaemon.connect(server.dtdUri!);
        addTearDown(observerDtd.close);
        final observedEvents = <DTDEvent>[];
        var nextObserverWaiter = (
          kind: '',
          count: 0,
          completer: Completer<void>()..complete(),
        );
        int countEvents(String kind) =>
            observedEvents.where((DTDEvent e) => e.kind == kind).length;
        Future<void> waitForObservedEvents(String kind, int expectedCount) {
          if (countEvents(kind) >= expectedCount) {
            return Future<void>.value();
          }
          final completer = Completer<void>();
          nextObserverWaiter = (
            kind: kind,
            count: expectedCount,
            completer: completer,
          );
          return completer.future.timeout(const Duration(seconds: 5));
        }

        final StreamSubscription<DTDEvent> observerSub = observerDtd
            .onEvent(WidgetPreviewDtdServices.kWidgetPreviewScaffoldStreamRoot)
            .listen((DTDEvent event) {
              observedEvents.add(event);
              if (!nextObserverWaiter.completer.isCompleted &&
                  event.kind == nextObserverWaiter.kind &&
                  countEvents(nextObserverWaiter.kind) >=
                      nextObserverWaiter.count) {
                nextObserverWaiter.completer.complete();
              }
            });
        addTearDown(observerSub.cancel);
        await observerDtd.streamListen(
          WidgetPreviewDtdServices.kWidgetPreviewScaffoldStreamRoot,
        );

        Completer<void>? nextReload;
        debugSetReloadHandler(() {
          if (nextReload case final Completer<void> completer
              when !completer.isCompleted) {
            completer.complete();
          }
        });

        final primaryDtd = WidgetPreviewScaffoldDtdServices();
        scaffoldDtd = primaryDtd;
        WidgetPreviewScaffoldController(
          dtdServicesOverride: primaryDtd,
          previews: () => <scaffold_preview.WidgetPreview>[
            makeTestPreview(
              fileStem: 'card',
              functionName: 'primaryCard',
              name: 'Primary',
              previewFunction: () => const SizedBox(),
            ),
          ],
        );
        await primaryDtd.connect(dtdUri: server.dtdUri);
        await server.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );
        await waitForObservedEvents(
          WidgetPreviewDtdServices.kWidgetPreviewConnectedEvent,
          1,
        );
        expect(
          countEvents(WidgetPreviewDtdServices.kWidgetPreviewConnectedEvent),
          1,
        );

        debugSetUrlFragment(
          'embed=1&previewId=Primary&dtdProxy=/dtd_ws',
          baseUri: Uri.parse('https://preview.proxy.example:8443/'),
        );
        expect(
          EmbedPreviewParams.fromCurrentUrl().resolveDtdProxyUri(getBaseUri()),
          Uri.parse('wss://preview.proxy.example:8443/dtd_ws'),
        );

        final viewerDtd = WidgetPreviewScaffoldDtdServices();
        addTearDown(viewerDtd.dispose);
        await viewerDtd.connect(dtdUri: server.dtdUri, readOnly: true);

        final DTDResponse primaryList = await observerDtd.call(
          WidgetPreviewDtdServices.kWidgetPreviewScaffoldServiceRoot,
          WidgetPreviewScaffoldDtdServices.kGetPreviews,
        );
        expect(
          PreviewListResponse.fromDTDResponse(primaryList).previews,
          hasLength(1),
        );
        expect(
          countEvents(WidgetPreviewDtdServices.kWidgetPreviewConnectedEvent),
          1,
        );

        nextReload = Completer<void>();
        await server.postPreviewReloaded(fullRestart: false);
        await nextReload.future.timeout(const Duration(seconds: 5));
        await waitForObservedEvents(
          WidgetPreviewDtdServices.kPreviewReloadedEvent,
          1,
        );
        expect(debugReloadCount, 1);

        await viewerDtd.dispose();
        await server.postPreviewReloaded(fullRestart: false);
        await waitForObservedEvents(
          WidgetPreviewDtdServices.kPreviewReloadedEvent,
          2,
        );
        await pumpEventQueue();
        expect(debugReloadCount, 1);

        // Connecting with embed=1 in the URL fragment also enters viewer-only
        // mode without explicit readOnly: true.
        final defaultViewerDtd = WidgetPreviewScaffoldDtdServices();
        addTearDown(defaultViewerDtd.dispose);
        await defaultViewerDtd.connect(dtdUri: server.dtdUri);
        nextReload = Completer<void>();
        await server.postPreviewReloaded(fullRestart: true);
        await nextReload.future.timeout(const Duration(seconds: 5));
        await waitForObservedEvents(
          WidgetPreviewDtdServices.kPreviewReloadedEvent,
          3,
        );
        expect(debugReloadCount, 2);

        final List<DTDEvent> reloadedEvents = observedEvents
            .where(
              (DTDEvent e) =>
                  e.kind == WidgetPreviewDtdServices.kPreviewReloadedEvent,
            )
            .toList();
        expect(reloadedEvents, hasLength(3));
        expect(
          reloadedEvents.first.data[WidgetPreviewDtdServices.kFullRestart],
          isFalse,
        );
        expect(
          reloadedEvents.last.data[WidgetPreviewDtdServices.kFullRestart],
          isTrue,
        );

        await defaultViewerDtd.dispose();
        await server.postPreviewReloaded(fullRestart: false);
        await waitForObservedEvents(
          WidgetPreviewDtdServices.kPreviewReloadedEvent,
          4,
        );
        await pumpEventQueue();
        expect(debugReloadCount, 2);
      },
    );

    test(
      'viewer-only mode hot-reloads modules in-place and refreshes controller without reloadWindow, falling back on fullRestart or error',
      () async {
        final WidgetPreviewDtdServices server = await launchDtdServer();
        _stubDevToolsAddress(server);

        debugSetUrlFragment(
          'embed=1&previewId=*',
          baseUri: Uri.parse('http://localhost:8080/live'),
        );
        var currentTitle = 'Before Reload';
        var serverRevision = 4;
        var shouldFailHotReload = false;
        final observedSinceRevisions = <int>[];

        debugSetInitialLiveRevision(serverRevision);
        debugSetHotReloadHandler((int sinceRevision) async {
          observedSinceRevisions.add(sinceRevision);
          return shouldFailHotReload ? null : serverRevision;
        });
        Completer<void>? nextWindowReload;
        debugSetReloadHandler(() {
          if (nextWindowReload case final Completer<void> completer
              when !completer.isCompleted) {
            completer.complete();
          }
        });

        final viewerDtd = WidgetPreviewScaffoldDtdServices();
        addTearDown(viewerDtd.dispose);
        final controller = WidgetPreviewScaffoldController(
          dtdServicesOverride: viewerDtd,
          previews: () => <scaffold_preview.WidgetPreview>[
            makeTestPreview(
              fileStem: 'card',
              functionName: 'liveCard',
              name: currentTitle,
              previewFunction: () => const SizedBox(),
            ),
          ],
        );

        await viewerDtd.connect(dtdUri: server.dtdUri, readOnly: true);
        expect(controller.previews.single.name, 'Before Reload');

        for (final (String nextTitle, int nextRev, int expectedRevCount)
            in const <(String, int, int)>[
              ('After In-Place Reload', 5, 1),
              ('Second In-Place Reload', 6, 2),
            ]) {
          final revisionUpdated = Completer<void>();
          void onRevisionChanged() {
            if (controller.previewsRevisionListenable.value >=
                    expectedRevCount &&
                !revisionUpdated.isCompleted) {
              revisionUpdated.complete();
            }
          }

          controller.previewsRevisionListenable.addListener(onRevisionChanged);
          currentTitle = nextTitle;
          serverRevision = nextRev;
          await server.postPreviewReloaded(fullRestart: false);
          await revisionUpdated.future.timeout(const Duration(seconds: 5));
          controller.previewsRevisionListenable.removeListener(
            onRevisionChanged,
          );
          expect(debugHotReloadCount, expectedRevCount);
          expect(debugReloadCount, 0);
          expect(controller.previewsRevisionListenable.value, expectedRevCount);
          expect(controller.previews.single.name, nextTitle);
        }
        expect(observedSinceRevisions, <int>[4, 5]);

        nextWindowReload = Completer<void>();
        await server.postPreviewReloaded(fullRestart: true);
        await nextWindowReload.future.timeout(const Duration(seconds: 5));
        expect(debugHotReloadCount, 2);
        expect(debugReloadCount, 1);

        shouldFailHotReload = true;
        nextWindowReload = Completer<void>();
        await server.postPreviewReloaded(fullRestart: false);
        await nextWindowReload.future.timeout(const Duration(seconds: 5));
        expect(observedSinceRevisions, <int>[4, 5, 6]);
        expect(debugHotReloadCount, 3);
        expect(debugReloadCount, 2);
      },
    );

    test('viewer-only mode reconnects when DTD connection drops', () async {
      final fakeDtd = await _startFakeDtdServer();
      final viewerDtd = WidgetPreviewScaffoldDtdServices();
      addTearDown(viewerDtd.dispose);
      await viewerDtd.connect(dtdUri: fakeDtd.uri, readOnly: true);
      await fakeDtd.firstSocket()!.close();
      await fakeDtd.secondConnected.future.timeout(const Duration(seconds: 5));
      expect(fakeDtd.connectionCount(), 2);
      expect(debugReloadCount, 0);
    });

    test(
      'viewer-only mode catches up missed revisions on reconnect without reloading when unchanged',
      () async {
        final fakeDtd = await _startFakeDtdServer();
        var serverRevision = 4;
        var inPlaceHotReloads = 0;
        final observedSinceRevisions = <int>[];
        Completer<void>? nextHotReloadCall;
        Completer<void>? nextInPlaceHotReload;
        debugSetInitialLiveRevision(serverRevision);
        debugSetHotReloadHandler((int sinceRevision) async {
          observedSinceRevisions.add(sinceRevision);
          if (nextHotReloadCall case final Completer<void> completer
              when !completer.isCompleted) {
            completer.complete();
          }
          return serverRevision;
        });

        final viewerDtd = WidgetPreviewScaffoldDtdServices(
          onInPlaceHotReload: () {
            inPlaceHotReloads++;
            if (nextInPlaceHotReload case final Completer<void> completer
                when !completer.isCompleted) {
              completer.complete();
            }
          },
        );
        addTearDown(viewerDtd.dispose);
        await viewerDtd.connect(dtdUri: fakeDtd.uri, readOnly: true);

        // Simulate edits happening while the WebSocket was disconnected.
        serverRevision = 6;
        nextHotReloadCall = Completer<void>();
        nextInPlaceHotReload = Completer<void>();
        await fakeDtd.latestSocket()!.close();
        await fakeDtd.secondConnected.future.timeout(
          const Duration(seconds: 5),
        );
        await nextInPlaceHotReload.future.timeout(const Duration(seconds: 5));
        expect(observedSinceRevisions, <int>[4]);
        expect(inPlaceHotReloads, 1);
        expect(debugReloadCount, 0);

        // A reconnect with no missed revisions is a no-op (no reassemble/reload).
        final thirdConnected = Completer<void>();
        fakeDtd.setOnConnection(() {
          if (fakeDtd.connectionCount() == 3 && !thirdConnected.isCompleted) {
            thirdConnected.complete();
          }
        });
        nextHotReloadCall = Completer<void>();
        await fakeDtd.latestSocket()!.close();
        await thirdConnected.future.timeout(const Duration(seconds: 5));
        await nextHotReloadCall.future.timeout(const Duration(seconds: 5));
        await pumpEventQueue();
        expect(observedSinceRevisions, <int>[4, 6]);
        expect(inPlaceHotReloads, 1);
        expect(debugReloadCount, 0);
      },
    );

    test(
      'viewer-only mode reloads window instead of looping when streamListen is rejected after daemon restart',
      () async {
        var rejectStreamListen = false;
        final fakeDtd = await _startFakeDtdServer(
          shouldRejectStreamListen: () => rejectStreamListen,
        );
        final reloadTriggered = Completer<void>();
        debugSetReloadHandler(() {
          if (!reloadTriggered.isCompleted) {
            reloadTriggered.complete();
          }
        });
        final viewerDtd = WidgetPreviewScaffoldDtdServices();
        addTearDown(viewerDtd.dispose);
        await viewerDtd.connect(dtdUri: fakeDtd.uri, readOnly: true);

        rejectStreamListen = true;
        await fakeDtd.firstSocket()!.close();
        await reloadTriggered.future.timeout(const Duration(seconds: 5));
        expect(debugReloadCount, 1);
        expect(fakeDtd.connectionCount(), 2);

        await pumpEventQueue();
        expect(viewerDtd.hasScheduledReconnect, isFalse);
        expect(fakeDtd.connectionCount(), 2);
      },
    );

    test(
      'viewer-only mode schedules reconnect when initial connect fails transiently',
      () async {
        var rejectNextConnect = true;
        final fakeDtd = await _startFakeDtdServer(
          shouldRejectUpgrade: () => rejectNextConnect,
        );
        final connected = Completer<void>();
        fakeDtd.setOnConnection(() {
          if (!connected.isCompleted) {
            connected.complete();
          }
        });
        final viewerDtd = WidgetPreviewScaffoldDtdServices();
        addTearDown(viewerDtd.dispose);

        await viewerDtd.connect(dtdUri: fakeDtd.uri, readOnly: true);
        expect(fakeDtd.connectionCount(), 0);

        rejectNextConnect = false;
        await connected.future.timeout(const Duration(seconds: 5));
        expect(fakeDtd.connectionCount(), 1);
      },
    );

    test(
      'viewer-only mode schedules reconnect when socket closes mid-streamListen (StateError)',
      () async {
        var dropDuringStreamListen = true;
        final fakeDtd = await _startFakeDtdServer(
          shouldDropOnStreamListen: () => dropDuringStreamListen,
        );
        final viewerDtd = WidgetPreviewScaffoldDtdServices();
        addTearDown(viewerDtd.dispose);

        await viewerDtd.connect(dtdUri: fakeDtd.uri, readOnly: true);
        expect(fakeDtd.connectionCount(), 1);

        dropDuringStreamListen = false;
        await fakeDtd.secondConnected.future.timeout(
          const Duration(seconds: 5),
        );
        expect(fakeDtd.connectionCount(), 2);
      },
    );

    test(
      'syncViewerReload catches up missed revisions and reconnects closed viewer socket',
      () async {
        var rejectUpgrade = true;
        final fakeDtd = await _startFakeDtdServer(
          shouldRejectUpgrade: () => rejectUpgrade,
        );
        var serverRevision = 4;
        var inPlaceHotReloads = 0;
        final observedSinceRevisions = <int>[];
        debugSetInitialLiveRevision(serverRevision);
        debugSetHotReloadHandler((int sinceRevision) async {
          observedSinceRevisions.add(sinceRevision);
          return serverRevision;
        });

        final connected = Completer<void>();
        fakeDtd.setOnConnection(() {
          if (!connected.isCompleted) {
            connected.complete();
          }
        });

        final viewerDtd = WidgetPreviewScaffoldDtdServices(
          onInPlaceHotReload: () => inPlaceHotReloads++,
        );
        addTearDown(viewerDtd.dispose);
        await viewerDtd.connect(dtdUri: fakeDtd.uri, readOnly: true);
        expect(fakeDtd.connectionCount(), 0);
        expect(viewerDtd.hasScheduledReconnect, isTrue);

        rejectUpgrade = false;
        serverRevision = 6;
        final Future<void> syncFuture = viewerDtd.syncViewerReload();
        // Calling syncViewerReload must cancel the pending backoff timer
        // synchronously and reconnect directly.
        expect(viewerDtd.hasScheduledReconnect, isFalse);
        await syncFuture;
        await connected.future;
        expect(observedSinceRevisions, <int>[4]);
        expect(inPlaceHotReloads, 1);
        expect(debugReloadCount, 0);
      },
    );

    test(
      'dispose during in-flight hotReloadLiveModules suppresses reloadWindow fallback',
      () async {
        final WidgetPreviewDtdServices server = await launchDtdServer();
        _stubDevToolsAddress(server);

        debugSetInitialLiveRevision(4);
        final hotReloadStarted = Completer<void>();
        final hotReloadResult = Completer<int?>();
        debugSetHotReloadHandler((int sinceRevision) {
          if (!hotReloadStarted.isCompleted) {
            hotReloadStarted.complete();
          }
          return hotReloadResult.future;
        });

        final viewerDtd = WidgetPreviewScaffoldDtdServices();
        addTearDown(viewerDtd.dispose);
        await viewerDtd.connect(dtdUri: server.dtdUri, readOnly: true);

        await server.postPreviewReloaded(fullRestart: false);
        await hotReloadStarted.future.timeout(const Duration(seconds: 5));
        await viewerDtd.dispose();
        hotReloadResult.complete(null);
        await pumpEventQueue();
        expect(debugReloadCount, 0);
      },
    );

    test('dispose cancels pending viewer-only reconnect timer', () async {
      final fakeDtd = await _startFakeDtdServer();
      final viewerDtd = WidgetPreviewScaffoldDtdServices();
      await viewerDtd.connect(dtdUri: fakeDtd.uri, readOnly: true);
      final Future<void> closed = viewerDtd.dtd.done;
      await fakeDtd.firstSocket()!.close();
      await closed.timeout(const Duration(seconds: 5));
      await pumpEventQueue();
      expect(viewerDtd.hasScheduledReconnect, isTrue);
      await viewerDtd.dispose();
      await pumpEventQueue();
      expect(viewerDtd.hasScheduledReconnect, isFalse);
      expect(fakeDtd.connectionCount(), 1);

      // Subsequent connect calls after disposal are ignored.
      await viewerDtd.connect(dtdUri: fakeDtd.uri, readOnly: true);
      expect(fakeDtd.connectionCount(), 1);
      expect(viewerDtd.hasScheduledReconnect, isFalse);
    });

    test(
      'retries service registration when previous scaffold connection closes shortly after connect',
      () async {
        final WidgetPreviewDtdServices server = await launchDtdServer();
        _stubDevToolsAddress(server);

        final firstScaffold = WidgetPreviewScaffoldDtdServices();
        addTearDown(firstScaffold.closeDtd);
        await firstScaffold.connect(dtdUri: server.dtdUri);
        await server.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );

        server.markScaffoldDisconnected();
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
          dtdUri: server.dtdUri,
        );

        await retryAttempted.future;
        await firstScaffold.dtd.close();

        await reconnectFuture;
        await server.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );
        expect(server.scaffoldConnected, isTrue);
      },
    );

    test(
      'keeps running without posting Connected when another scaffold holds the service',
      () async {
        final WidgetPreviewDtdServices server = await launchDtdServer();
        _stubDevToolsAddress(server);

        var firstScaffoldCalls = 0;
        final firstScaffold = WidgetPreviewScaffoldDtdServices()
          ..onGetPreviews = ({String? fileUri}) {
            firstScaffoldCalls++;
            return scaffold_preview.PreviewListResponse.empty;
          };
        addTearDown(firstScaffold.closeDtd);
        await firstScaffold.connect(dtdUri: server.dtdUri);
        await server.waitForScaffoldConnected(
          timeout: const Duration(seconds: 5),
        );

        server.markScaffoldDisconnected();
        var secondScaffoldCalls = 0;
        final secondScaffold = WidgetPreviewScaffoldDtdServices()
          ..onGetPreviews = ({String? fileUri}) {
            secondScaffoldCalls++;
            return scaffold_preview.PreviewListResponse.empty;
          };
        scaffoldDtd = secondScaffold;
        await secondScaffold.connect(dtdUri: server.dtdUri);

        // Ownership stays with the first scaffold and no Connected event is
        // emitted by the second tab.
        expect(server.scaffoldConnected, isFalse);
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
        final WidgetPreviewDtdServices server = await launchDtdServer();
        _stubDevToolsAddress(server);

        scaffold_preview.PreviewCaptureRequest? receivedRequest;
        final dtd = WidgetPreviewScaffoldDtdServices();
        scaffoldDtd = dtd;
        await dtd.connect(dtdUri: server.dtdUri);
        await server.waitForScaffoldConnected(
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

Future<
  ({
    Uri uri,
    WebSocket? Function() firstSocket,
    WebSocket? Function() latestSocket,
    int Function() connectionCount,
    Completer<void> secondConnected,
    void Function(void Function()? callback) setOnConnection,
  })
>
_startFakeDtdServer({
  bool Function()? shouldDropOnStreamListen,
  bool Function()? shouldRejectStreamListen,
  bool Function()? shouldRejectUpgrade,
}) async {
  var connections = 0;
  final secondConnected = Completer<void>();
  final sockets = <WebSocket>[];
  void Function()? onConnection;
  final HttpServer server = await HttpServer.bind('127.0.0.1', 0);
  addTearDown(() async {
    for (final WebSocket socket in sockets) {
      await socket.close();
    }
    await server.close(force: true);
  });
  server.listen((HttpRequest request) async {
    if (shouldRejectUpgrade?.call() ?? false) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    final WebSocket ws = await WebSocketTransformer.upgrade(request);
    sockets.add(ws);
    connections++;
    if (connections >= 2 && !secondConnected.isCompleted) {
      secondConnected.complete();
    }
    onConnection?.call();
    ws.listen((Object? raw) {
      final Object? decoded = jsonDecode(raw! as String);
      if (decoded is Map<String, Object?> && decoded.containsKey('id')) {
        if ((shouldDropOnStreamListen?.call() ?? false) &&
            decoded['method'] == 'streamListen') {
          unawaited(ws.close());
          return;
        }
        if ((shouldRejectStreamListen?.call() ?? false) &&
            decoded['method'] == 'streamListen') {
          ws.add(
            jsonEncode(<String, Object?>{
              'jsonrpc': '2.0',
              'id': decoded['id'],
              'error': <String, Object?>{
                'code': RpcErrorCodes.kMethodNotFound,
                'message':
                    'Stream "streamListen" is not allowed on this endpoint.',
              },
            }),
          );
          return;
        }
        ws.add(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': decoded['id'],
            'result': <String, Object?>{'type': 'Success'},
          }),
        );
      }
    });
  });
  return (
    uri: Uri.parse('ws://127.0.0.1:${server.port}'),
    firstSocket: () => sockets.isEmpty ? null : sockets.first,
    latestSocket: () => sockets.isEmpty ? null : sockets.last,
    connectionCount: () => connections,
    secondConnected: secondConnected,
    setOnConnection: (void Function()? callback) => onConnection = callback,
  );
}
