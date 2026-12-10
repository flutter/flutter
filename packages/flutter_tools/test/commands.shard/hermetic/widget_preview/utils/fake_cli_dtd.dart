// Copyright 2014 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';

import 'package:dtd/dtd.dart';
import 'package:flutter_tools/src/widget_preview/dtd_services.dart';
import 'package:flutter_tools/src/widget_preview/dtd_types.dart';
import 'package:json_rpc_2/json_rpc_2.dart';
import 'package:test/fake.dart';

/// Fake [DartToolingDaemon] implementation shared by widget preview CLI and
/// command hermetic tests.
class FakeCliDartToolingDaemon extends Fake implements DartToolingDaemon {
  FakeCliDartToolingDaemon({
    required this.serviceInfos,
    required this.serviceNames,
    this.callStateError,
    this.captureError,
    this.captureResponse,
    this.closeError,
    this.hangGetRegisteredServices = false,
    this.includeRequiredLspMethods = false,
    this.listPreviewsResponse,
    this.lspPreviewsError,
    this.lspPreviewsResponse,
    this.onGetServiceInfo,
    this.onShutdown,
    this.shutdownError,
  });

  final List<String> serviceNames;
  final Map<String, PreviewServiceInfo> serviceInfos;
  final bool hangGetRegisteredServices;
  final bool includeRequiredLspMethods;
  final Exception? lspPreviewsError;
  final FlutterWidgetPreviews? lspPreviewsResponse;
  final void Function(String? serviceName)? onGetServiceInfo;
  final Future<void> Function()? onShutdown;
  final RpcException? shutdownError;
  final registeredMethods = <String, Map<String, DTDServiceCallback>>{};
  PreviewListResponse? listPreviewsResponse;
  SyncPreviewsResponse syncResponse = const SyncPreviewsResponse(
    compileSuccess: true,
    errorPreviewCount: 0,
    fullRestart: false,
    reloaded: true,
  );
  CapturePreviewResponse? captureResponse;
  RpcException? captureError;
  StateError? callStateError;
  Exception? closeError;
  void Function(String streamId)? onStreamSubscribed;
  final _eventControllers = <String, StreamController<DTDEvent>>{};
  final _doneCompleter = Completer<void>();
  final calls = <Map<String, Object?>>[];
  final postedEvents = <({String streamId, String eventKind, Map<String, Object?> eventData})>[];
  bool closed = false;

  @override
  bool get isClosed => closed;

  @override
  Future<void> get done => _doneCompleter.future;

  void simulateUnexpectedDisconnect() {
    closed = true;
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
  }

  void emitEvent(String streamId, String kind) {
    _eventControllers[streamId]?.add(DTDEvent(streamId, kind, const <String, Object?>{}, 0));
  }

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
    postedEvents.add((streamId: streamId, eventKind: eventKind, eventData: eventData));
  }

  @override
  Stream<DTDEvent> onEvent(String streamId) => _eventControllers
      .putIfAbsent(streamId, () => StreamController<DTDEvent>(onCancel: () async {}))
      .stream;

  @override
  Future<void> streamListen(String streamId) async {
    onStreamSubscribed?.call(streamId);
  }

  @override
  Future<RegisteredServicesResponse> getRegisteredServices() async {
    if (hangGetRegisteredServices) {
      return Completer<RegisteredServicesResponse>().future;
    }
    return RegisteredServicesResponse.fromDTDResponse(
      DTDResponse('1', RegisteredServicesResponse.type, <String, Object?>{
        'type': RegisteredServicesResponse.type,
        'dtdServices': <String>[],
        'clientServices': <Map<String, Object?>>[
          for (final String name in serviceNames)
            <String, Object?>{'name': name, 'methods': <Map<String, Object?>>[]},
          if (includeRequiredLspMethods)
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
  }

  @override
  Future<DTDResponse> call(
    String? serviceName,
    String methodName, {
    Map<String, Object?>? params,
  }) async {
    calls.add(<String, Object?>{'service': serviceName, 'method': methodName, 'params': params});
    if (methodName != WidgetPreviewDtdServices.kGetServiceInfo) {
      if (callStateError case final StateError error) {
        throw error;
      }
    }
    switch (methodName) {
      case WidgetPreviewDtdServices.kGetServiceInfo:
        onGetServiceInfo?.call(serviceName);
        final PreviewServiceInfo? info = serviceInfos[serviceName];
        if (info == null) {
          throw RpcException(RpcErrorCodes.kMethodNotFound, 'Unknown service $serviceName');
        }
        return DTDResponse('1', PreviewServiceInfo.kTypeName, info.toJson());
      case WidgetPreviewDtdServices.kListPreviews:
        final PreviewListResponse response =
            listPreviewsResponse ?? const PreviewListResponse(previews: <PreviewEntry>[]);
        return DTDResponse('1', PreviewListResponse.kTypeName, response.toJson());
      case WidgetPreviewDtdServices.kSyncPreviews:
        return DTDResponse('1', SyncPreviewsResponse.kTypeName, syncResponse.toJson());
      case WidgetPreviewDtdServices.kCapturePreview:
        if (captureError case final RpcException error) {
          throw error;
        }
        final CapturePreviewResponse response =
            captureResponse ??
            const CapturePreviewResponse(
              diagnostics: <PreviewDiagnostic>[],
              hasErrors: false,
              pixelRatio: 1.0,
              previewId: 'default',
              renderedHeight: 100.0,
              renderedWidth: 100.0,
            );
        return DTDResponse('1', CapturePreviewResponse.kTypeName, response.toJson());
      case WidgetPreviewDtdServices.kGetFlutterWidgetPreviewsMethod:
        if (lspPreviewsError case final Exception error) {
          throw error;
        }
        final FlutterWidgetPreviews lspPreviews =
            lspPreviewsResponse ??
            const FlutterWidgetPreviews(
              namespaces: <String, String>{},
              previews: <FlutterWidgetPreviewDetails>[],
              scriptUris: <Uri>[],
            );
        return DTDResponse('1', 'result', <String, Object?>{'result': lspPreviews.toJson()});
      case WidgetPreviewDtdServices.kWorkspaceAnalysisCompleteMethod:
        return DTDResponse('1', 'Null', <String, Object?>{'type': 'Null', 'result': null});
      case WidgetPreviewDtdServices.kShutdown:
        if (shutdownError case final RpcException error) {
          throw error;
        }
        await onShutdown?.call();
        return DTDResponse('1', const Success().type, const Success().toJson());
      default:
        throw UnimplementedError('Unexpected DTD call: $serviceName.$methodName');
    }
  }

  @override
  Future<void> close() async {
    closed = true;
    if (!_doneCompleter.isCompleted) {
      _doneCompleter.complete();
    }
    for (final StreamController<DTDEvent> controller in _eventControllers.values) {
      unawaited(controller.close());
    }
    if (closeError case final Exception error) {
      throw error;
    }
  }
}
