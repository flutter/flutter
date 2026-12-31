// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// TODO(simolus3): Remove these analyzer ignores, https://dartbug.com/63166.
// ignore: unnecessary_import, import_internal_library
import 'dart:_js_interop_wasm';
import 'dart:_wasm';
import 'dart:async';
import 'dart:ffi';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/src/engine/skwasm/skwasm_impl.dart';
import 'package:ui/ui.dart' as ui;

extension type RasterResult._(JSObject _) implements JSObject {
  external double get rasterStartMilliseconds;
  external double get rasterEndMilliseconds;
  external JSArray<JSAny> get imageBitmaps;
}

WasmVoid callbackHandler(WasmI32 callbackId, WasmI32 context, WasmExternRef? jsContext) {
  // Actually hide this call behind whether skwasm is enabled. Otherwise, the SkwasmCallbackHandler
  // won't actually be tree-shaken, and we end up with skwasm imports in non-skwasm builds.
  if (FlutterConfiguration.flutterWebUseSkwasm) {
    SkwasmCallbackHandler.instance.handleCallback(callbackId, context, jsContext);
  }
  return WasmVoid();
}

// This class handles callbacks coming from Skwasm by keeping a map of callback IDs to Completers
class SkwasmCallbackHandler {
  SkwasmCallbackHandler._withCallbackPointer(this.callbackPointer);

  factory SkwasmCallbackHandler._() {
    final WasmFuncRef wasmFunction =
        WasmFunction<WasmVoid Function(WasmI32, WasmI32, WasmExternRef?)>.fromFunction(
          callbackHandler,
        );
    final int functionIndex = addFunction(wasmFunction).toIntUnsigned();
    return SkwasmCallbackHandler._withCallbackPointer(
      OnRenderCallbackHandle.fromAddress(functionIndex),
    );
  }
  static SkwasmCallbackHandler instance = SkwasmCallbackHandler._();

  final OnRenderCallbackHandle callbackPointer;
  final Map<CallbackId, (Completer<JSAny>, Zone)> _pendingCallbacks =
      <int, (Completer<JSAny>, Zone)>{};

  @visibleForTesting
  int get debugPendingCallbackCount => _pendingCallbacks.length;

  // Returns a future that will resolve when Skwasm calls back with the given callbackID
  Future<JSAny> registerCallback(int callbackId) {
    final completer = Completer<JSAny>();
    _pendingCallbacks[callbackId] = (completer, Zone.current);
    return completer.future;
  }

  void _unregisterContextLossCallback(CallbackId callbackId) {
    _pendingCallbacks.remove(callbackId);
  }

  void handleCallback(WasmI32 callbackId, WasmI32 context, WasmExternRef? jsContext) {
    final (Completer<JSAny>, Zone)? record = _pendingCallbacks.remove(callbackId.toIntUnsigned());
    if (record == null) {
      // A context loss notification may already be on its way from the raster
      // worker when the canvas is replaced or the surface is disposed.
      if (jsContext.isNull && context.toIntUnsigned() == 0) {
        return;
      }
      throw StateError(
        'Received a result for unregistered callback ${callbackId.toIntUnsigned()}.',
      );
    }
    final (Completer<JSAny> completer, Zone zone) = record;
    zone.run(() {
      // Skwasm can either callback with a JS object (an externref) or it can call back
      // with a simple integer, which usually refers to a pointer on its heap. In order
      // to coerce these into a single type, we just make the completers take a JSAny
      // that either contains the JS object or a JSNumber that contains the integer value.
      if (!jsContext.isNull) {
        completer.complete(jsContext!.toJS);
      } else {
        completer.complete(context.toIntUnsigned().toJS);
      }
    });
  }
}

typedef RenderResult = ({
  List<DomImageBitmap> imageBitmaps,
  int rasterStartMicros,
  int rasterEndMicros,
});

class SkwasmSurface extends OffscreenSurface {
  factory SkwasmSurface(OffscreenCanvasProvider canvasProvider) {
    final SurfaceHandle handle = withStackScope<SurfaceHandle>((StackScope scope) {
      return surfaceCreate();
    });
    final surface = SkwasmSurface._fromHandle(handle, canvasProvider);
    return surface;
  }

  SkwasmSurface._fromHandle(this.handle, this._canvasProvider)
    : _initializedCompleter = Completer<void>() {
    surfaceSetCallbackHandler(handle, SkwasmCallbackHandler.instance.callbackPointer);
    _canvas = _canvasProvider.acquireCanvas(const BitmapSize(1, 1), onContextLost: onContextLost);
    _initialize();
  }

  final OffscreenCanvasProvider _canvasProvider;

  @override
  bool get supportsPngEncoding => false;
  late DomOffscreenCanvas _canvas;
  late SurfaceHandle handle;
  double _currentDevicePixelRatio = -1;
  BitmapSize _currentSize = const BitmapSize(1, 1);
  Completer<void> _initializedCompleter;
  bool _initializationFailed = false;
  Completer<void>? _handledContextLostEvent;
  CallbackId? _contextLossCallbackId;

  // Intentionally destroying the WebGL context removes its listener without
  // reporting a context loss. Don't let the global callback map retain this
  // surface and its zone indefinitely.
  void _unregisterContextLossCallback() {
    final CallbackId? id = _contextLossCallbackId;
    if (id != null) {
      SkwasmCallbackHandler.instance._unregisterContextLossCallback(id);
      _contextLossCallbackId = null;
    }
  }

  /// Handles the context lost event by acquiring a new canvas and recreating the
  /// context.
  void onContextLost() {
    if (isDisposed) {
      return;
    }
    if (!_initializedCompleter.isCompleted) {
      _initializedCompleter.complete();
    }
    _initializedCompleter = Completer<void>();
    _initializationFailed = false;
    _handledContextLostEvent?.complete();
    final DomOffscreenCanvas newCanvas = _canvasProvider.acquireCanvas(
      _currentSize,
      onContextLost: onContextLost,
    );
    unawaited(recreateContextForCanvas(newCanvas).catchError((Object _) {}));
  }

  void _initialize() {
    _unregisterContextLossCallback();
    final DomOffscreenCanvas canvas = _canvas;
    final CallbackId callbackId = surfaceSetCanvas(handle, canvas);

    SkwasmCallbackHandler.instance.registerCallback(callbackId).then((JSAny contextLostCallbackId) {
      // Release the canvas that was transferred, even if a newer one has
      // replaced it in the meantime. Its DOM listeners can no longer fire.
      _canvasProvider.releaseCanvas(canvas);
      if (!identical(canvas, _canvas)) {
        // Another canvas took over while this one was being initialized.
        return;
      }
      if (isDisposed) {
        // The initialization callback is the last user of the native handle.
        surfaceDestroy(handle);
        if (!_initializedCompleter.isCompleted) {
          _initializedCompleter.complete();
        }
        return;
      }
      final int contextLostId = (contextLostCallbackId as JSNumber).toDartInt;
      if (contextLostId == 0) {
        // Skwasm could not create a WebGL context for the canvas, so this
        // surface can never render. Report the failure on [initialized] once
        // and let subsequent frames return early rather than hanging or
        // rethrowing on every frame.
        const message =
            'Skwasm failed to create a WebGL2 context. Nothing will be '
            'rendered. This usually means WebGL2 is unavailable or the GPU '
            'process failed in this browser.';
        _initializationFailed = true;
        if (!_initializedCompleter.isCompleted) {
          _initializedCompleter.completeError(StateError(message));
        }
        return;
      }
      // The context may have been lost before the Surface finished
      // initializing.
      if (!_initializedCompleter.isCompleted) {
        _initializedCompleter.complete();
      }
      _contextLossCallbackId = contextLostId;
      SkwasmCallbackHandler.instance.registerCallback(contextLostId).then((_) {
        // The callback may have completed just before it was unregistered.
        if (_contextLossCallbackId != contextLostId) {
          return;
        }
        _contextLossCallbackId = null;
        onContextLost();
      });
    });
  }

  @override
  Future<ByteData?> rasterizeImage(ui.Image image, ui.ImageByteFormat format) async {
    await initialized;
    if (isDisposed) {
      return null;
    }

    final EngineImage engineImage;
    final SkwasmImage skwasmImage;
    if (image case EngineImage(backendImage: final SkwasmImage delegate)) {
      engineImage = image;
      skwasmImage = delegate;
    } else {
      throw ArgumentError('The image being rasterized must be a Skwasm image.');
    }

    // The raster thread resizes the surface to fit the image in the same message
    // that rasterizes it, so no other operation can resize it in between.
    _currentSize = BitmapSize(engineImage.width, engineImage.height);

    // Initiate the native rasterization call. This schedules the rasterization on the C++
    // side and returns a callback ID that will resolve when the image bytes are ready.
    final int callbackId = surfaceRasterizeImage(handle, skwasmImage.handle, format.index);

    final int context =
        (await SkwasmCallbackHandler.instance.registerCallback(callbackId) as JSNumber).toDartInt;

    final SkDataHandle dataHandle = SkDataHandle.fromAddress(context);
    final int byteCount = skDataGetSize(dataHandle);
    final Pointer<Uint8> dataPointer = skDataGetConstPointer(dataHandle).cast<Uint8>();

    final output = Uint8List(byteCount);
    for (var i = 0; i < byteCount; i++) {
      output[i] = dataPointer[i];
    }

    if (format == ui.ImageByteFormat.rawStraightRgba) {
      unpremultiplyRawRgba(output);
    }

    skDataDispose(dataHandle);

    return ByteData.sublistView(output);
  }

  @override
  void setSkiaResourceCacheMaxBytes(int bytes) {
    surfaceSetResourceCacheLimitBytes(handle, bytes);
  }

  @override
  void disposeResources() {
    _unregisterContextLossCallback();
    // Surface::OnInitialized still needs the handle to deliver the result of
    // SetCanvas. If it is pending, let that callback destroy the surface.
    if (_initializedCompleter.isCompleted) {
      surfaceDestroy(handle);
    }
  }

  @override
  Future<List<DomImageBitmap>> rasterizeToImageBitmaps(
    BitmapSize size,
    List<ui.Picture> pictures,
  ) async {
    if (_initializationFailed) {
      return <DomImageBitmap>[];
    }
    await initialized;
    if (isDisposed) {
      return <DomImageBitmap>[];
    }
    // The size is sent along with the pictures, so the raster thread resizes and
    // renders in a single message. Messages are processed in order, so no other
    // operation can resize the surface in between.
    _currentSize = size;
    final int callbackId = withStackScope((StackScope scope) {
      final Pointer<PictureHandle> pictureHandles = scope
          .allocPointerArray(pictures.length)
          .cast<PictureHandle>();
      for (var i = 0; i < pictures.length; i++) {
        pictureHandles[i] = ((pictures[i] as EnginePicture).backendPicture as SkwasmPicture).handle;
      }
      return surfaceRenderPictures(
        handle,
        pictureHandles,
        pictures.length,
        size.width,
        size.height,
        true,
      );
    });
    final rasterResult =
        (await SkwasmCallbackHandler.instance.registerCallback(callbackId)) as RasterResult;
    final RenderResult result = (
      imageBitmaps: rasterResult.imageBitmaps.toDart.cast<DomImageBitmap>(),
      rasterStartMicros: (rasterResult.rasterStartMilliseconds * 1000).toInt(),
      rasterEndMicros: (rasterResult.rasterEndMilliseconds * 1000).toInt(),
    );
    return result.imageBitmaps;
  }

  @override
  Future<void> recreateContextForCanvas(DomEventTarget newCanvas) async {
    if (isDisposed) {
      return;
    }
    _canvas = newCanvas as DomOffscreenCanvas;
    if (_initializedCompleter.isCompleted) {
      _initializedCompleter = Completer<void>();
      _initializationFailed = false;
    }
    _initialize();
    await initialized;
    if (isDisposed || !identical(newCanvas, _canvas)) {
      return;
    }
    final BitmapSize lastSize = _currentSize;
    // Reset _currentSize to force `setSize` to actually size the underlying
    // Surface.
    _currentSize = const BitmapSize(1, 1);
    await setSize(lastSize);
  }

  @override
  Future<void> setSize(BitmapSize size) async {
    if (_initializationFailed) {
      return;
    }
    await initialized;
    if (isDisposed) {
      return;
    }
    final double devicePixelRatio = EngineFlutterDisplay.instance.devicePixelRatio;
    if (_currentSize == size && devicePixelRatio == _currentDevicePixelRatio) {
      return;
    }
    _currentDevicePixelRatio = devicePixelRatio;
    _currentSize = size;
    final int callbackId = surfaceSetSize(handle, size.width, size.height);
    await SkwasmCallbackHandler.instance.registerCallback(callbackId);
  }

  @override
  int get glContext => surfaceGetGlContext(handle);

  @override
  Future<void> get initialized => _initializedCompleter.future;

  @override
  Future<void> triggerContextLoss() async {
    _handledContextLostEvent = Completer<void>();
    final int callbackId = surfaceTriggerContextLoss(handle);
    await SkwasmCallbackHandler.instance.registerCallback(callbackId);
  }

  @override
  Future<void> get handledContextLossEvent => _handledContextLostEvent!.future;

  // TODO(harryterkelsen): Implement this to support MultiSurfaceRasterizer in
  // Skwasm.
  @override
  DomCanvasImageSource get canvasImageSource =>
      throw StateError('canvasImageSource is not supported for SkwasmSurface');

  // TODO(harryterkelsen): Implement this to support MultiSurfaceRasterizer in
  // Skwasm.
  @override
  Future<void> rasterizeToCanvas(ui.Picture picture) {
    throw UnsupportedError('rasterizeToCanvas is not supported for SkwasmSurface');
  }

  @override
  Future<void> rasterizeToCanvasSource(
    BitmapSize size,
    List<ui.Picture> pictures,
    void Function(int index, DomCanvasImageSource source) onRendered,
  ) {
    throw UnsupportedError('rasterizeToCanvasSource is not supported for SkwasmSurface');
  }
}
