// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dtd/dtd.dart';
import 'package:file/memory.dart';
import 'package:flutter_tools/src/base/file_system.dart';
import 'package:flutter_tools/src/base/logger.dart';
import 'package:flutter_tools/src/base/process.dart';
import 'package:flutter_tools/src/project.dart';
import 'package:flutter_tools/src/widget_preview/analytics.dart';
import 'package:flutter_tools/src/widget_preview/dtd_services.dart';
import 'package:flutter_tools/src/widget_preview/dtd_types.dart';
import 'package:json_rpc_2/error_code.dart' as error_code;
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:test/fake.dart';

import '../../../src/common.dart';

class FakeWidgetPreviewAnalytics extends Fake implements WidgetPreviewAnalytics {
  int reportPreviewerConnectedCount = 0;

  @override
  void reportPreviewerConnected() {
    reportPreviewerConnectedCount++;
  }
}

class FakeDtdLauncher extends Fake implements DtdLauncher {
  int disposeCount = 0;

  @override
  Future<void> dispose() async {
    disposeCount++;
  }
}

class FakeDartToolingDaemon extends Fake implements DartToolingDaemon {
  final postedEvents = <({String streamId, String eventKind, Map<String, Object?> eventData})>[];
  final registeredMethods = <String, Map<String, DTDServiceCallback>>{};
  final _eventControllers = <String, StreamController<DTDEvent>>{};
  final subscribedStreams = <String>{};
  int getRegisteredServicesCallCount = 0;
  int streamListenCallCount = 0;
  int streamCancelCallCount = 0;
  int waitForAnalysisCallCount = 0;
  RegisteredServicesResponse registeredServicesResponse = const RegisteredServicesResponse(
    clientServices: [],
    dtdServices: <String>[],
  );
  RpcException? streamListenError;
  Exception? closeException;
  Exception? postEventException;
  Error? postEventError;
  Future<DTDResponse> Function(
    String? serviceName,
    String methodName,
    Map<String, Object?>? params,
  )?
  onCall;

  bool hasListener(String streamId) => _eventControllers[streamId]?.hasListener ?? false;

  @override
  Future<void> registerService(
    String service,
    String method,
    DTDServiceCallback callback, {
    Map<String, Object?>? capabilities,
  }) async {
    registeredMethods.putIfAbsent(service, () => <String, DTDServiceCallback>{})[method] = callback;
  }

  @override
  Future<void> postEvent(String streamId, String eventKind, Map<String, Object?> eventData) async {
    if (postEventException case final Exception error) {
      throw error;
    }
    if (postEventError case final Error error) {
      throw error;
    }
    postedEvents.add((streamId: streamId, eventKind: eventKind, eventData: eventData));
  }

  @override
  Future<void> streamListen(String streamId) async {
    streamListenCallCount++;
    if (streamListenError case final RpcException error) {
      throw error;
    }
    if (subscribedStreams.contains(streamId)) {
      throw RpcException(RpcErrorCodes.kStreamAlreadySubscribed, 'Stream already subscribed');
    }
    subscribedStreams.add(streamId);
  }

  @override
  Future<void> streamCancel(String streamId) async {
    streamCancelCallCount++;
    if (!subscribedStreams.contains(streamId)) {
      throw RpcException(RpcErrorCodes.kStreamNotSubscribed, 'Stream not subscribed');
    }
    subscribedStreams.remove(streamId);
  }

  @override
  Stream<DTDEvent> onEvent(String streamId) {
    return _eventControllers.putIfAbsent(streamId, StreamController<DTDEvent>.broadcast).stream;
  }

  void postFakeEvent(String streamId, String eventKind, Map<String, Object?> eventData) {
    _eventControllers[streamId]?.add(DTDEvent(streamId, eventKind, eventData, 0));
  }

  @override
  Future<RegisteredServicesResponse> getRegisteredServices() async {
    getRegisteredServicesCallCount++;
    return registeredServicesResponse;
  }

  @override
  Future<DTDResponse> call(
    String? serviceName,
    String methodName, {
    Map<String, Object?>? params,
  }) async {
    if (onCall case final handler?) {
      return handler(serviceName, methodName, params);
    }
    if (serviceName == 'Lsp' &&
        (methodName == 'dart/workspace/getFlutterWidgetPreviews' ||
            methodName == 'dart/textDocument/getFlutterWidgetPreviews')) {
      return DTDResponse('1', 'result', <String, Object?>{
        'result': <String, Object?>{
          'namespaces': <String, String>{},
          'previews': <Map<String, Object?>>[],
          'scriptUris': <String>[],
        },
      });
    }
    if (serviceName == 'Lsp' && methodName == 'dart/workspace/analysis/complete') {
      waitForAnalysisCallCount++;
      return DTDResponse('1', 'Null', <String, Object?>{'type': 'Null', 'result': null});
    }
    throw UnimplementedError('Unexpected call: $serviceName.$methodName');
  }

  @override
  Future<void> close() async {
    for (final StreamController<DTDEvent> controller in _eventControllers.values) {
      await controller.close();
    }
    if (closeException case final Exception error) {
      throw error;
    }
  }
}

DTDServiceCallback _callbackFor(WidgetPreviewDtdServices services, String method) {
  for (final (String name, DTDServiceCallback callback) in services.services) {
    if (name == method) {
      return callback;
    }
  }
  fail('Expected service method "$method" to be registered.');
}

Matcher _throwsRpcCode(int code) =>
    throwsA(isA<RpcException>().having((RpcException e) => e.code, 'code', code));

void main() {
  late FileSystem fs;
  late Logger logger;
  late ShutdownHooks shutdownHooks;
  late FakeDartToolingDaemon fakeDtd;
  late FlutterProject project;
  late WidgetPreviewDtdServices dtdServices;

  WidgetPreviewDtdServices createServices({
    bool addUuid = false,
    DartToolingDaemon? dtd,
    Future<DartToolingDaemon> Function(Uri dtdWsUri)? dtdConnector,
    DtdLauncher? dtdLauncher,
    FlutterWidgetPreviews? Function()? lspPreviewsProvider,
    void Function()? onActivity,
    void Function()? onShutdownRequest,
    Future<SyncPreviewsResponse> Function({required Duration timeout})? onSyncPreviews,
    WidgetPreviewAnalytics? previewAnalytics,
    FlutterProject? targetProject,
    String projectRootPath = '/project',
    bool registerServices = true,
    Uri? Function()? webPreviewUriProvider,
  }) {
    return WidgetPreviewDtdServices(
      addUuidToServiceName: addUuid,
      dtd: dtd,
      dtdConnector: dtdConnector,
      dtdLauncher: dtdLauncher ?? FakeDtdLauncher(),
      fs: fs,
      logger: logger,
      lspPreviewsProvider: lspPreviewsProvider ?? () => null,
      onActivity: onActivity,
      onHotRestartPreviewerRequest: () {},
      onShutdownRequest: onShutdownRequest,
      onSyncPreviews:
          onSyncPreviews ??
          ({required Duration timeout}) async => const SyncPreviewsResponse(
            compileSuccess: true,
            errorPreviewCount: 0,
            fullRestart: false,
            reloaded: false,
          ),
      previewAnalytics: previewAnalytics ?? FakeWidgetPreviewAnalytics(),
      project: targetProject ?? project,
      projectRootPath: projectRootPath,
      registerServices: registerServices,
      shutdownHooks: shutdownHooks,
      webPreviewUriProvider: webPreviewUriProvider ?? () => null,
    );
  }

  setUp(() {
    fs = MemoryFileSystem.test();
    logger = BufferLogger.test();
    shutdownHooks = ShutdownHooks();
    fakeDtd = FakeDartToolingDaemon();
    project = FlutterProject.fromDirectoryTest(fs.directory('project'));

    dtdServices = createServices(dtd: fakeDtd);
  });

  tearDown(() async {
    await fakeDtd.close();
  });

  test(
    'concurrent calls to getFlutterWidgetPreviews do not throw stream already subscribed',
    () async {
      final Future<FlutterWidgetPreviews> future1 = dtdServices.getFlutterWidgetPreviews();
      final Future<FlutterWidgetPreviews> future2 = dtdServices.getFlutterWidgetPreviews();

      // Allow both futures to initiate _waitForLspService and reach the waiting state.
      await pumpEventQueue();

      // Simulate LSP service finishing registration with DTD.
      fakeDtd.postFakeEvent(
        WidgetPreviewDtdServices.kLspStream,
        WidgetPreviewDtdServices.kLspInitializedEvent,
        <String, Object?>{},
      );

      final (FlutterWidgetPreviews result1, FlutterWidgetPreviews result2) = await (
        future1,
        future2,
      ).wait;
      expect(result1.previews, isEmpty);
      expect(result2.previews, isEmpty);
      expect(fakeDtd.streamListenCallCount, 1);
      expect(fakeDtd.getRegisteredServicesCallCount, 1);
    },
  );

  test('mixed concurrent calls to getFlutterWidgetPreviews and '
      'getFlutterWidgetPreviewsForFile do not throw', () async {
    final Future<FlutterWidgetPreviews> future1 = dtdServices.getFlutterWidgetPreviews();
    final Future<FlutterWidgetPreviews> future2 = dtdServices.getFlutterWidgetPreviewsForFile(
      filePath: fs.path.join('lib', 'main.dart'),
    );

    await pumpEventQueue();

    fakeDtd.postFakeEvent(
      WidgetPreviewDtdServices.kLspStream,
      WidgetPreviewDtdServices.kLspInitializedEvent,
      <String, Object?>{},
    );

    final (FlutterWidgetPreviews result1, FlutterWidgetPreviews result2) = await (
      future1,
      future2,
    ).wait;
    expect(result1.previews, isEmpty);
    expect(result2.previews, isEmpty);
    expect(fakeDtd.streamListenCallCount, 1);
    expect(fakeDtd.getRegisteredServicesCallCount, 1);
  });

  test('getFlutterWidgetPreviews succeeds when stream is already subscribed', () async {
    // Simulate the stream already being subscribed on DTD prior to calling _waitForLspService.
    fakeDtd.subscribedStreams.add(WidgetPreviewDtdServices.kLspStream);

    final Future<FlutterWidgetPreviews> future = dtdServices.getFlutterWidgetPreviews();
    await pumpEventQueue();

    fakeDtd.postFakeEvent(
      WidgetPreviewDtdServices.kLspStream,
      WidgetPreviewDtdServices.kLspInitializedEvent,
      <String, Object?>{},
    );

    final FlutterWidgetPreviews result = await future;
    expect(result.previews, isEmpty);
  });

  test('waitForAnalysis calls Lsp.dart/workspace/analysis/complete over DTD', () async {
    final Future<void> future = dtdServices.waitForAnalysis(delay: Duration.zero);
    await pumpEventQueue();

    fakeDtd.postFakeEvent(
      WidgetPreviewDtdServices.kLspStream,
      WidgetPreviewDtdServices.kLspInitializedEvent,
      <String, Object?>{},
    );

    await future;
    expect(fakeDtd.waitForAnalysisCallCount, 1);
  });

  test(
    'waits for Lsp initialized event when only a subset of required Lsp methods are registered',
    () async {
      fakeDtd.registeredServicesResponse = RegisteredServicesResponse.fromDTDResponse(
        DTDResponse('1', RegisteredServicesResponse.type, <String, Object?>{
          'type': RegisteredServicesResponse.type,
          'dtdServices': <String>[],
          'clientServices': <Map<String, Object?>>[
            <String, Object?>{
              'name': WidgetPreviewDtdServices.kLspStream,
              'methods': <Map<String, Object?>>[
                <String, Object?>{'name': WidgetPreviewDtdServices.kGetFlutterWidgetPreviewsMethod},
              ],
            },
          ],
        }),
      );

      var completed = false;
      final Future<FlutterWidgetPreviews> future = dtdServices.getFlutterWidgetPreviews().then((
        FlutterWidgetPreviews value,
      ) {
        completed = true;
        return value;
      });

      await pumpEventQueue();
      expect(completed, isFalse);

      fakeDtd.postFakeEvent(
        WidgetPreviewDtdServices.kLspStream,
        WidgetPreviewDtdServices.kLspInitializedEvent,
        <String, Object?>{},
      );

      final FlutterWidgetPreviews result = await future;
      expect(completed, isTrue);
      expect(result.previews, isEmpty);
    },
  );

  test(
    'proceeds without waiting for event when all required Lsp methods are already registered',
    () async {
      fakeDtd.registeredServicesResponse = RegisteredServicesResponse.fromDTDResponse(
        DTDResponse('1', RegisteredServicesResponse.type, <String, Object?>{
          'type': RegisteredServicesResponse.type,
          'dtdServices': <String>[],
          'clientServices': <Map<String, Object?>>[
            <String, Object?>{
              'name': WidgetPreviewDtdServices.kLspStream,
              'methods': <Map<String, Object?>>[
                for (final String method in WidgetPreviewDtdServices.kRequiredLspServices)
                  <String, Object?>{'name': method},
              ],
            },
          ],
        }),
      );

      final FlutterWidgetPreviews result = await dtdServices.getFlutterWidgetPreviews();
      expect(result.previews, isEmpty);
      expect(fakeDtd.getRegisteredServicesCallCount, 1);
    },
  );

  test('cancels the Lsp event subscription when streamListen fails', () async {
    fakeDtd.streamListenError = RpcErrorCodes.buildRpcException(RpcErrorCodes.kConnectionFailed);

    await expectLater(
      dtdServices.getFlutterWidgetPreviews(),
      throwsA(
        isA<RpcException>().having(
          (RpcException e) => e.code,
          'code',
          RpcErrorCodes.kConnectionFailed,
        ),
      ),
    );
    expect(fakeDtd.hasListener(WidgetPreviewDtdServices.kLspStream), isFalse);
  });

  group('DTD Types', () {
    test('PreviewServiceInfo serialization', () {
      const info = PreviewServiceInfo(
        dtdUri: 'ws://127.0.0.1:42135/xyz',
        previewService: 'widget-preview-123',
        projectRoot: '/abs/path/to/project',
        scaffoldConnected: true,
        scaffoldService: 'PreviewScaffold-123',
        scaffoldStream: 'WidgetPreviewScaffold-123',
        webPreviewUri: 'http://127.0.0.1:8080',
      );
      expect(
        info.toJson(),
        equals(<String, Object?>{
          PreviewServiceInfo.kType: PreviewServiceInfo.kTypeName,
          PreviewServiceInfo.kDtdUri: 'ws://127.0.0.1:42135/xyz',
          PreviewServiceInfo.kProjectRoot: '/abs/path/to/project',
          PreviewServiceInfo.kPreviewService: 'widget-preview-123',
          PreviewServiceInfo.kScaffoldService: 'PreviewScaffold-123',
          PreviewServiceInfo.kScaffoldStream: 'WidgetPreviewScaffold-123',
          PreviewServiceInfo.kWebPreviewUri: 'http://127.0.0.1:8080',
          PreviewServiceInfo.kScaffoldConnected: true,
        }),
      );

      const disconnectedInfo = PreviewServiceInfo(
        dtdUri: 'ws://127.0.0.1:42135/xyz',
        previewService: 'widget-preview',
        projectRoot: '/abs/path/to/project',
        scaffoldConnected: false,
        scaffoldService: 'PreviewScaffold',
        scaffoldStream: 'WidgetPreviewScaffold',
      );
      final Map<String, Object?> disconnectedJson = disconnectedInfo.toJson();
      expect(disconnectedJson.containsKey(PreviewServiceInfo.kWebPreviewUri), isTrue);
      expect(disconnectedJson[PreviewServiceInfo.kWebPreviewUri], isNull);
    });

    test('SyncPreviewsResponse serialization', () {
      const okResponse = SyncPreviewsResponse(
        compileSuccess: true,
        errorPreviewCount: 0,
        fullRestart: false,
        reloaded: true,
      );
      expect(
        okResponse.toJson(),
        equals(<String, Object?>{
          SyncPreviewsResponse.kType: SyncPreviewsResponse.kTypeName,
          SyncPreviewsResponse.kReloaded: true,
          SyncPreviewsResponse.kFullRestart: false,
          SyncPreviewsResponse.kCompileSuccess: true,
          SyncPreviewsResponse.kCompileError: null,
          SyncPreviewsResponse.kErrorPreviewCount: 0,
        }),
      );

      const failedResponse = SyncPreviewsResponse(
        compileError: 'Failed to recompile application.',
        compileSuccess: false,
        errorPreviewCount: 2,
        fullRestart: true,
        reloaded: false,
      );
      expect(
        failedResponse.toJson(),
        equals(<String, Object?>{
          SyncPreviewsResponse.kType: SyncPreviewsResponse.kTypeName,
          SyncPreviewsResponse.kReloaded: false,
          SyncPreviewsResponse.kFullRestart: true,
          SyncPreviewsResponse.kCompileSuccess: false,
          SyncPreviewsResponse.kCompileError: 'Failed to recompile application.',
          SyncPreviewsResponse.kErrorPreviewCount: 2,
        }),
      );
    });

    test('PreviewEntry and PreviewListResponse serialization and round-trip', () {
      const entry = PreviewEntry(
        brightness: 'light',
        column: 5,
        functionName: 'cardPreview',
        group: 'Default',
        hasError: false,
        height: 667.0,
        id: 'package:my_app/card.dart::cardPreview',
        libraryUri: 'package:my_app/card.dart',
        line: 12,
        name: 'Mobile Light',
        packageName: 'my_app',
        scriptUri: 'file:///abs/path/lib/card.dart',
        width: 375.0,
      );
      final Map<String, Object?> entryJson = entry.toJson();
      expect(
        entryJson,
        equals(<String, Object?>{
          'id': 'package:my_app/card.dart::cardPreview',
          'libraryUri': 'package:my_app/card.dart',
          'scriptUri': 'file:///abs/path/lib/card.dart',
          'packageName': 'my_app',
          'functionName': 'cardPreview',
          'multiPreviewIndex': null,
          'line': 12,
          'column': 5,
          'group': 'Default',
          'name': 'Mobile Light',
          'width': 375.0,
          'height': 667.0,
          'textScaleFactor': null,
          'brightness': 'light',
          'hasError': false,
          'errorMessage': null,
        }),
      );
      expect(
        PreviewEntry.fromJson(<String, Object?>{...entryJson, 'width': 375, 'height': 667})
            .toJson(),
        equals(entryJson),
      );

      const listResponse = PreviewListResponse(previews: <PreviewEntry>[entry]);
      final Map<String, Object?> listJson = listResponse.toJson();
      expect(listJson[PreviewListResponse.kType], PreviewListResponse.kTypeName);
      final deserializedList = PreviewListResponse.fromDTDResponse(
        DTDResponse('1', PreviewListResponse.kTypeName, listJson),
      );
      expect(deserializedList.toJson(), equals(listJson));
      expect(deserializedList.previews.single.id, entry.id);
    });

    test(
      'PreviewListResponse.fromDTDResponse rejects mismatched response types with INVALID_PARAMS',
      () {
        final wrongType = DTDResponse('1', 'WrongType', <String, Object?>{'type': 'WrongType'});
        expect(
          () => PreviewListResponse.fromDTDResponse(wrongType),
          _throwsRpcCode(error_code.INVALID_PARAMS),
        );
        expect(
          () => PreviewServiceInfo.fromDTDResponse(wrongType),
          _throwsRpcCode(error_code.INVALID_PARAMS),
        );
        expect(
          () => SyncPreviewsResponse.fromDTDResponse(wrongType),
          _throwsRpcCode(error_code.INVALID_PARAMS),
        );
        expect(
          () => CapturePreviewResponse.fromDTDResponse(wrongType),
          _throwsRpcCode(error_code.INVALID_PARAMS),
        );
      },
    );

    test('CapturePreviewResponse and PreviewDiagnostic round-trip and withoutImage', () {
      const diag = PreviewDiagnostic(
        kind: .overflow,
        overflowAxis: 'horizontal',
        overflowPixels: 24.5,
        overflowSide: 'right',
        phase: .paint,
        summary: 'A RenderFlex overflowed by 24.5 pixels on the right.',
        targetType: 'RenderFlex',
      );
      const response = CapturePreviewResponse(
        diagnostics: <PreviewDiagnostic>[diag],
        hasErrors: true,
        imageBase64: 'iVBORw0KGgo=',
        name: 'Card',
        pixelRatio: 2.0,
        previewId: 'package:my_app/card.dart::cardPreview',
        renderedHeight: 200.0,
        renderedWidth: 300.0,
      );
      final Map<String, Object?> encoded = response.toJson();
      final decoded = CapturePreviewResponse.fromDTDResponse(
        DTDResponse('1', CapturePreviewResponse.kTypeName, encoded),
      );
      expect(decoded.toJson(), equals(encoded));
      expect(decoded.diagnostics, equals(const <PreviewDiagnostic>[diag]));
      expect(decoded.withoutImage().imageBase64, isNull);
    });

    test('WidgetPreviewSessionInfo.tryParse parses valid JSON and rejects invalid payloads', () {
      final info = WidgetPreviewSessionInfo(
        dtdUri: 'ws://127.0.0.1:42135/xyz',
        pid: 1234,
        previewService: 'widget-preview-1',
        projectRoot: '/project',
        scaffoldService: 'PreviewScaffold-1',
        webPreviewUri: 'http://127.0.0.1:8080',
      );
      final WidgetPreviewSessionInfo? parsed = WidgetPreviewSessionInfo.tryParse(
        '{"dtdUri":"ws://127.0.0.1:42135/xyz","pid":1234,"previewService":"widget-preview-1",'
        '"projectRoot":"/project","scaffoldService":"PreviewScaffold-1",'
        '"webPreviewUri":"http://127.0.0.1:8080"}',
      );
      expect(parsed?.toJson(), equals(info.toJson()));
      expect(WidgetPreviewSessionInfo.tryParse('{invalid'), isNull);
      expect(
        WidgetPreviewSessionInfo.tryParse(
          '{"dtdUri":"ws://127.0.0.1:42135/xyz","pid":0,"previewService":"a",'
          '"projectRoot":"/project","scaffoldService":"b"}',
        ),
        isNull,
      );
    });
  });

  group('WidgetPreviewDtdServices Method Registration & Handlers', () {
    test('builds matching service and stream names with and without UUID', () {
      final WidgetPreviewDtdServices withoutUuid = createServices();
      expect(withoutUuid.widgetPreviewService, 'widget-preview');
      expect(withoutUuid.widgetPreviewScaffoldService, 'PreviewScaffold');
      expect(withoutUuid.widgetPreviewScaffoldStream, 'WidgetPreviewScaffold');

      final WidgetPreviewDtdServices withUuid = createServices(addUuid: true);
      final String uuid = withUuid.serviceUuid;
      expect(uuid, isNotEmpty);
      expect(withUuid.widgetPreviewService, 'widget-preview-$uuid');
      expect(withUuid.widgetPreviewScaffoldService, 'PreviewScaffold-$uuid');
      expect(withUuid.widgetPreviewScaffoldStream, 'WidgetPreviewScaffold-$uuid');
    });

    test('registers expected DTD service methods', () {
      final WidgetPreviewDtdServices services = createServices();
      expect(
        <String>{for (final (String name, _) in services.services) name},
        equals(<String>{
          WidgetPreviewDtdServices.kHotRestartPreviewer,
          WidgetPreviewDtdServices.kIsWindows,
          WidgetPreviewDtdServices.kResolveUri,
          WidgetPreviewDtdServices.kSetPreference,
          WidgetPreviewDtdServices.kGetPreference,
          WidgetPreviewDtdServices.kGetDevToolsUri,
          WidgetPreviewDtdServices.kGetServiceInfo,
          WidgetPreviewDtdServices.kSyncPreviews,
          WidgetPreviewDtdServices.kListPreviews,
          WidgetPreviewDtdServices.kShutdown,
        }),
      );
    });

    test('invokes onActivity on RPC calls and onShutdownRequest on shutdown', () async {
      final fakeDtd = FakeDartToolingDaemon();
      addTearDown(fakeDtd.close);
      var activityCount = 0;
      var shutdownCount = 0;
      final WidgetPreviewDtdServices services = createServices(
        dtdConnector: (_) async => fakeDtd,
        onActivity: () => activityCount++,
        onShutdownRequest: () => shutdownCount++,
      );
      await services.connect(dtdWsUri: Uri.parse('ws://127.0.0.1:54322/secret'));

      await _callbackFor(services, WidgetPreviewDtdServices.kGetServiceInfo)(
        Parameters('getServiceInfo', <String, Object?>{}),
      );
      expect(activityCount, 1);

      final Map<String, Object?> response = await _callbackFor(
        services,
        WidgetPreviewDtdServices.kShutdown,
      )(Parameters('shutdown', <String, Object?>{}));
      expect(shutdownCount, 1);
      expect(response, equals(const Success().toJson()));
    });

    test('connect skips service registration when registerServices is false', () async {
      final fakeDtd = FakeDartToolingDaemon();
      addTearDown(fakeDtd.close);
      final Uri dtdUri = Uri.parse('ws://127.0.0.1:54322/secret');
      final WidgetPreviewDtdServices services = createServices(
        addUuid: true,
        dtdConnector: (_) async => fakeDtd,
        registerServices: false,
      );
      await services.connect(dtdWsUri: dtdUri);

      expect(services.dtdUri, dtdUri);
      expect(fakeDtd.registeredMethods, isEmpty);
      expect(fakeDtd.subscribedStreams, isEmpty);
    });

    test('dispose still disposes dtdLauncher when dtd.close throws', () async {
      final fakeDtd = FakeDartToolingDaemon()..closeException = Exception('socket closed');
      final fakeLauncher = FakeDtdLauncher();
      final WidgetPreviewDtdServices services = createServices(
        dtd: fakeDtd,
        dtdLauncher: fakeLauncher,
      );

      await expectLater(services.dispose(), throwsA(isA<Exception>()));
      expect(fakeLauncher.disposeCount, 1);
    });

    test('returns PreviewServiceInfo from getServiceInfo', () async {
      final fakeDtd = FakeDartToolingDaemon();
      addTearDown(fakeDtd.close);
      final WidgetPreviewDtdServices services = createServices(
        addUuid: true,
        dtdConnector: (_) async => fakeDtd,
        webPreviewUriProvider: () => Uri.parse('http://127.0.0.1:8080'),
      );
      await services.connect(dtdWsUri: Uri.parse('ws://127.0.0.1:54322/secret'));

      final DTDServiceCallback callback = _callbackFor(
        services,
        WidgetPreviewDtdServices.kGetServiceInfo,
      );
      final Map<String, Object?> initial = await callback(
        Parameters('getServiceInfo', <String, Object?>{}),
      );
      final String uuid = services.serviceUuid;
      expect(initial[PreviewServiceInfo.kType], PreviewServiceInfo.kTypeName);
      expect(initial[PreviewServiceInfo.kDtdUri], 'ws://127.0.0.1:54322/secret');
      expect(initial[PreviewServiceInfo.kProjectRoot], '/project');
      expect(initial[PreviewServiceInfo.kPreviewService], 'widget-preview-$uuid');
      expect(initial[PreviewServiceInfo.kScaffoldService], 'PreviewScaffold-$uuid');
      expect(initial[PreviewServiceInfo.kScaffoldStream], 'WidgetPreviewScaffold-$uuid');
      expect(initial[PreviewServiceInfo.kWebPreviewUri], 'http://127.0.0.1:8080');
      expect(initial[PreviewServiceInfo.kScaffoldConnected], isFalse);

      fakeDtd.postFakeEvent(
        services.widgetPreviewScaffoldStream,
        WidgetPreviewDtdServices.kWidgetPreviewConnectedEvent,
        const <String, Object?>{},
      );
      await pumpEventQueue();

      final Map<String, Object?> connected = await callback(
        Parameters('getServiceInfo', <String, Object?>{}),
      );
      expect(connected[PreviewServiceInfo.kScaffoldConnected], isTrue);
    });

    test('syncPreviews forwards timeout and validates parameters', () async {
      Duration? receivedTimeout;
      final WidgetPreviewDtdServices services = createServices(
        onSyncPreviews: ({required Duration timeout}) async {
          receivedTimeout = timeout;
          return const SyncPreviewsResponse(
            compileSuccess: true,
            errorPreviewCount: 1,
            fullRestart: false,
            reloaded: true,
          );
        },
      );
      final DTDServiceCallback callback = _callbackFor(
        services,
        WidgetPreviewDtdServices.kSyncPreviews,
      );

      for (final params in <Map<String, Object?>?>[
        null,
        <String, Object?>{},
        <String, Object?>{'timeoutMs': null},
      ]) {
        receivedTimeout = null;
        final Map<String, Object?> response = await callback(Parameters('syncPreviews', params));
        expect(
          receivedTimeout,
          const Duration(milliseconds: WidgetPreviewDtdServices.kDefaultSyncTimeoutMs),
        );
        expect(response[SyncPreviewsResponse.kType], SyncPreviewsResponse.kTypeName);
        expect(response[SyncPreviewsResponse.kReloaded], isTrue);
        expect(response[SyncPreviewsResponse.kErrorPreviewCount], 1);
      }

      await callback(Parameters('syncPreviews', <String, Object?>{'timeoutMs': 12500}));
      expect(receivedTimeout, const Duration(milliseconds: 12500));

      for (final invalidTimeout in const <Object>[-1, 'invalid']) {
        await expectLater(
          callback(Parameters('syncPreviews', <String, Object?>{'timeoutMs': invalidTimeout})),
          _throwsRpcCode(error_code.INVALID_PARAMS),
        );
      }
    });

    test(
      'tracks scaffoldConnected across Connected events, markScaffoldDisconnected, and timeouts',
      () async {
        const defaultTimeout = Duration(seconds: 5);
        final fakeDtd = FakeDartToolingDaemon();
        addTearDown(fakeDtd.close);
        final fakeAnalytics = FakeWidgetPreviewAnalytics();
        final WidgetPreviewDtdServices services = createServices(
          dtdConnector: (_) async => fakeDtd,
          previewAnalytics: fakeAnalytics,
        );
        await services.connect(dtdWsUri: Uri.parse('ws://127.0.0.1:54322/secret'));
        expect(services.scaffoldConnected, isFalse);

        var waiterCompleted = false;
        final Future<void> initialWait = services
            .waitForScaffoldConnected(timeout: defaultTimeout)
            .then((_) {
              waiterCompleted = true;
            });
        await pumpEventQueue();
        expect(waiterCompleted, isFalse);

        fakeDtd.postFakeEvent(
          services.widgetPreviewScaffoldStream,
          WidgetPreviewDtdServices.kWidgetPreviewConnectedEvent,
          const <String, Object?>{},
        );
        await initialWait;
        expect(waiterCompleted, isTrue);
        expect(services.scaffoldConnected, isTrue);
        expect(fakeAnalytics.reportPreviewerConnectedCount, 1);

        await services.waitForScaffoldConnected(timeout: Duration.zero);

        services.markScaffoldDisconnected();
        expect(services.scaffoldConnected, isFalse);
        await expectLater(
          services.waitForScaffoldConnected(timeout: Duration.zero),
          throwsA(isA<TimeoutException>()),
        );
        expect(services.scaffoldConnected, isFalse);

        final Future<void> secondWait = services.waitForScaffoldConnected(timeout: defaultTimeout);
        fakeDtd.postFakeEvent(
          services.widgetPreviewScaffoldStream,
          WidgetPreviewDtdServices.kWidgetPreviewConnectedEvent,
          const <String, Object?>{},
        );
        await secondWait;
        expect(services.scaffoldConnected, isTrue);
        expect(fakeAnalytics.reportPreviewerConnectedCount, 2);

        services.markScaffoldDisconnected();
        expect(services.scaffoldConnected, isFalse);
        final Future<void> restoredWait = services.waitForScaffoldConnected(
          timeout: defaultTimeout,
        );
        services.markScaffoldConnected();
        await restoredWait;
        expect(services.scaffoldConnected, isTrue);
        expect(fakeAnalytics.reportPreviewerConnectedCount, 2);
      },
    );

    test(
      'postPreviewReloaded emits PreviewReloaded and ignores disconnected or closed DTD',
      () async {
        await createServices().postPreviewReloaded(fullRestart: false);

        final fakeDtd = FakeDartToolingDaemon();
        addTearDown(fakeDtd.close);
        final WidgetPreviewDtdServices services = createServices(
          addUuid: true,
          dtdConnector: (_) async => fakeDtd,
        );
        await services.connect(dtdWsUri: Uri.parse('ws://127.0.0.1:54322/secret'));

        await services.postPreviewReloaded(fullRestart: false);
        await services.postPreviewReloaded(fullRestart: true);
        expect(fakeDtd.postedEvents, hasLength(2));
        expect(fakeDtd.postedEvents.first.streamId, services.widgetPreviewScaffoldStream);
        expect(
          fakeDtd.postedEvents.first.eventKind,
          WidgetPreviewDtdServices.kPreviewReloadedEvent,
        );
        expect(
          fakeDtd.postedEvents.first.eventData,
          equals(const <String, Object?>{WidgetPreviewDtdServices.kFullRestart: false}),
        );
        expect(fakeDtd.postedEvents.last.streamId, services.widgetPreviewScaffoldStream);
        expect(fakeDtd.postedEvents.last.eventKind, WidgetPreviewDtdServices.kPreviewReloadedEvent);
        expect(
          fakeDtd.postedEvents.last.eventData,
          equals(const <String, Object?>{WidgetPreviewDtdServices.kFullRestart: true}),
        );

        fakeDtd.postEventException = RpcException(
          RpcErrorCodes.kConnectionFailed,
          'Connection closed',
        );
        await services.postPreviewReloaded(fullRestart: false);

        fakeDtd
          ..postEventException = null
          ..postEventError = StateError('The client is closed.');
        await services.postPreviewReloaded(fullRestart: true);
      },
    );

    test('listPreviews syncs when requested, delegates to scaffold getPreviews when connected, '
        'and falls back to LSP metadata when disconnected or failed compilation', () async {
      final lspPreviews = FlutterWidgetPreviews(
        namespaces: const <String, String>{},
        previews: <FlutterWidgetPreviewDetails>[
          FlutterWidgetPreviewDetails(
            functionName: 'cardPreview',
            hasError: false,
            dependencyHasErrors: false,
            isBuilder: false,
            isMultiPreview: false,
            packageName: 'my_app',
            position: const Position(character: 5, line: 12),
            previewAnnotation:
                "const _i4.Preview(group: 'Cards', name: 'Mobile Light', "
                'size: _i5.Size(375, 667.0), textScaleFactor: 1.25, '
                'brightness: _i5.Brightness.light)',
            scriptUri: Uri.parse('file:///project/lib/card.dart'),
            libraryUri: Uri.parse('package:my_app/card.dart'),
          ),
          FlutterWidgetPreviewDetails(
            functionName: 'brokenPreview',
            hasError: true,
            dependencyHasErrors: false,
            isBuilder: false,
            isMultiPreview: false,
            packageName: 'my_app',
            position: const Position(character: 1, line: 30),
            previewAnnotation: 'const _i4.Preview()',
            scriptUri: Uri.parse('file:///project/lib/broken.dart'),
            libraryUri: Uri.parse('package:my_app/broken.dart'),
          ),
          FlutterWidgetPreviewDetails(
            functionName: 'outsideLibPreview',
            hasError: false,
            dependencyHasErrors: false,
            isBuilder: false,
            isMultiPreview: false,
            position: const Position(character: 1, line: 4),
            previewAnnotation: 'const _i4.Preview()',
            scriptUri: Uri.parse('file:///project/test/preview_test.dart'),
            libraryUri: Uri.parse('test/preview_test.dart'),
          ),
        ],
        scriptUris: <Uri>[
          Uri.parse('file:///project/lib/card.dart'),
          Uri.parse('file:///project/lib/broken.dart'),
        ],
      );
      final fakeDtd = FakeDartToolingDaemon();
      addTearDown(fakeDtd.close);

      var syncCallCount = 0;
      var syncCompileSuccess = true;
      final scaffoldCalls = <Map<String, Object?>?>[];
      var throwServiceDisappeared = false;
      var returnNullLspPreviews = false;

      const scaffoldEntry = PreviewEntry(
        brightness: 'dark',
        column: 5,
        functionName: 'cardPreviews',
        group: 'Cards',
        hasError: false,
        height: 667.0,
        id: 'package:my_app/card.dart::cardPreviews#0',
        libraryUri: 'package:my_app/card.dart',
        line: 12,
        multiPreviewIndex: 0,
        name: 'Dark Variant',
        packageName: 'my_app',
        scriptUri: 'file:///project/lib/card.dart',
        width: 375.0,
      );

      final WidgetPreviewDtdServices services = createServices(
        addUuid: true,
        dtdConnector: (_) async => fakeDtd,
        lspPreviewsProvider: () => returnNullLspPreviews ? null : lspPreviews,
        onSyncPreviews: ({required Duration timeout}) async {
          syncCallCount++;
          return SyncPreviewsResponse(
            compileError: syncCompileSuccess ? null : 'Compile failed',
            compileSuccess: syncCompileSuccess,
            errorPreviewCount: syncCompileSuccess ? 0 : 1,
            fullRestart: false,
            reloaded: syncCompileSuccess,
          );
        },
      );
      fakeDtd.onCall =
          (String? serviceName, String methodName, Map<String, Object?>? params) async {
            if (serviceName == services.widgetPreviewScaffoldService &&
                methodName == WidgetPreviewDtdServices.kGetPreviews) {
              if (throwServiceDisappeared) {
                throw RpcException(RpcErrorCodes.kServiceDisappeared, 'Service disappeared');
              }
              scaffoldCalls.add(params);
              return DTDResponse(
                '1',
                PreviewListResponse.kTypeName,
                const PreviewListResponse(previews: <PreviewEntry>[scaffoldEntry]).toJson(),
              );
            }
            throw UnimplementedError('Unexpected call: $serviceName.$methodName');
          };

      await services.connect(dtdWsUri: Uri.parse('ws://127.0.0.1:54322/secret'));
      final DTDServiceCallback listCallback = _callbackFor(
        services,
        WidgetPreviewDtdServices.kListPreviews,
      );

      final PreviewListResponse fallbackAll = PreviewListResponse.fromJson(
        await listCallback(Parameters('listPreviews', <String, Object?>{})),
      );
      expect(syncCallCount, 1);
      expect(scaffoldCalls, isEmpty);
      expect(
        fallbackAll.previews.map((PreviewEntry e) => e.id).toList(),
        equals(<String>[
          'package:my_app/broken.dart::brokenPreview',
          'package:my_app/card.dart::cardPreview',
        ]),
      );
      final PreviewEntry brokenFallback = fallbackAll.previews.first;
      expect(brokenFallback.hasError, isTrue);
      expect(brokenFallback.errorMessage, 'package:my_app/broken.dart has errors!');
      expect(brokenFallback.group, 'Invalid Previews');

      final PreviewEntry cardFallback = fallbackAll.previews.last;
      expect(cardFallback.hasError, isFalse);
      expect(cardFallback.errorMessage, isNull);
      expect(cardFallback.group, 'Default');
      expect(cardFallback.name, isNull);
      expect(cardFallback.width, isNull);
      expect(cardFallback.height, isNull);
      expect(cardFallback.textScaleFactor, isNull);
      expect(cardFallback.brightness, isNull);

      final PreviewListResponse filteredFallback = PreviewListResponse.fromJson(
        await listCallback(
          Parameters('listPreviews', <String, Object?>{
            'fileUri': 'package:my_app/card.dart',
            'sync': false,
          }),
        ),
      );
      expect(syncCallCount, 1);
      expect(filteredFallback.previews.single.id, 'package:my_app/card.dart::cardPreview');

      services.markScaffoldConnected();
      final PreviewListResponse connectedList = PreviewListResponse.fromJson(
        await listCallback(
          Parameters('listPreviews', <String, Object?>{'fileUri': 'file:///project/lib/card.dart'}),
        ),
      );
      expect(syncCallCount, 2);
      expect(
        scaffoldCalls,
        equals(<Map<String, Object?>?>[
          <String, Object?>{'fileUri': 'file:///project/lib/card.dart'},
        ]),
      );
      expect(
        connectedList.previews.map((PreviewEntry e) => e.toJson()).toList(),
        equals(<Map<String, Object?>>[scaffoldEntry.toJson()]),
      );

      syncCompileSuccess = false;
      final PreviewListResponse compileFailed = PreviewListResponse.fromJson(
        await listCallback(Parameters('listPreviews', <String, Object?>{})),
      );
      expect(syncCallCount, 3);
      expect(scaffoldCalls, hasLength(1));
      expect(compileFailed.previews, hasLength(2));

      syncCompileSuccess = true;
      throwServiceDisappeared = true;
      final PreviewListResponse disappeared = PreviewListResponse.fromJson(
        await listCallback(Parameters('listPreviews', <String, Object?>{'sync': false})),
      );
      expect(syncCallCount, 3);
      expect(disappeared.previews, hasLength(2));

      returnNullLspPreviews = true;
      final PreviewListResponse emptyFallback = PreviewListResponse.fromJson(
        await listCallback(Parameters('listPreviews', <String, Object?>{'sync': false})),
      );
      expect(emptyFallback.previews, isEmpty);
    });

    test('connect leaves dtdUri null when connection fails', () async {
      final WidgetPreviewDtdServices services = createServices(
        dtdConnector: (_) => Future<DartToolingDaemon>.error(Exception('Connection refused')),
      );
      await expectLater(
        services.connect(dtdWsUri: Uri.parse('ws://127.0.0.1:1')),
        throwsA(isA<Exception>()),
      );
      expect(services.dtdUri, isNull);
    });

    test('listPreviews matches symlinked fileUri against scriptUri', () async {
      final fakeDtd = FakeDartToolingDaemon();
      addTearDown(fakeDtd.close);
      final File realFile = (fs.directory(
        '/real/app/lib',
      )..createSync(recursive: true)).childFile('main.dart')..writeAsStringSync('');
      final Link symlinkFile = fs.link(
        (fs.directory('/link/app/lib')..createSync(recursive: true)).childFile('main.dart').path,
      )..createSync(realFile.path);

      final WidgetPreviewDtdServices services = createServices(
        dtd: fakeDtd,
        lspPreviewsProvider: () => FlutterWidgetPreviews(
          namespaces: const <String, String>{},
          previews: <FlutterWidgetPreviewDetails>[
            FlutterWidgetPreviewDetails(
              dependencyHasErrors: false,
              functionName: 'myPreview',
              hasError: false,
              isBuilder: false,
              isMultiPreview: false,
              libraryUri: Uri.parse('package:my_app/main.dart'),
              packageName: 'my_app',
              position: const Position(character: 1, line: 5),
              previewAnnotation: 'const Preview()',
              scriptUri: realFile.uri,
            ),
          ],
          scriptUris: <Uri>[realFile.uri],
        ),
      );

      final PreviewListResponse response = PreviewListResponse.fromJson(
        await _callbackFor(services, WidgetPreviewDtdServices.kListPreviews)(
          Parameters('listPreviews', <String, Object?>{
            'fileUri': fs.file(symlinkFile.path).uri.toString(),
            'sync': false,
          }),
        ),
      );
      expect(response.previews.single.functionName, 'myPreview');

      final forwardedFileUris = <Object?>[];
      fakeDtd.onCall =
          (String? serviceName, String methodName, Map<String, Object?>? params) async {
            forwardedFileUris.add(params?[WidgetPreviewDtdServices.kFileUri]);
            return DTDResponse(
              '1',
              PreviewListResponse.kTypeName,
              const PreviewListResponse(previews: <PreviewEntry>[]).toJson(),
            );
          };
      services.markScaffoldConnected();
      await _callbackFor(services, WidgetPreviewDtdServices.kListPreviews)(
        Parameters('listPreviews', <String, Object?>{
          'fileUri': fs.file(symlinkFile.path).uri.toString(),
          'sync': false,
        }),
      );
      expect(forwardedFileUris, equals(<Object?>[realFile.uri.toString()]));
    });
  });
}
