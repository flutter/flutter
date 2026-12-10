// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

/// Presents a single canvas directly, and exports bitmaps for compositions that
/// need several canvases. Exporting never clears the visible direct surface.
class HybridCanvasRasterizer extends SurfaceRasterizer<HybridCanvasViewRasterizer> {
  HybridCanvasRasterizer(
    this.createOnscreenSurface,
    OffscreenSurface Function(OffscreenCanvasProvider) createOffscreenSurface,
  ) : surfaceProvider = OffscreenSurfaceProvider(OffscreenCanvasProvider(), createOffscreenSurface);

  final OnscreenSurface Function(
    OnscreenCanvasProvider provider,
    ui.VoidCallback onContextLoss,
    void Function(double startDelayMs, double gapMs) onRasterTiming,
  )
  createOnscreenSurface;
  @override
  @protected
  @visibleForTesting
  final OffscreenSurfaceProvider surfaceProvider;
  OffscreenSurface? _exportSurface;
  Future<void> _pendingFrame = Future<void>.value();
  int? _resourceCacheMaxBytes;
  bool get _hasSingleView => activeViews.length == 1;

  /// Completes after the currently queued draws and context recovery finish.
  @visibleForTesting
  Future<void> get debugPendingFrame => _pendingFrame;

  @override
  HybridCanvasViewRasterizer buildViewRasterizer(EngineFlutterView view) =>
      HybridCanvasViewRasterizer(view, this);

  // Serialize frame commits and track native work before destroying surfaces.
  Future<void> _draw(Future<void> Function() draw) {
    final Future<void> result = _pendingFrame.then((_) => draw());
    _pendingFrame = result.then<void>((_) {}, onError: (Object error, StackTrace stack) {});
    return result;
  }

  OffscreenSurface get _export => _exportSurface ??= surfaceProvider.createSurface();

  @override
  void setResourceCacheMaxBytes(int bytes) {
    _resourceCacheMaxBytes = bytes;
    super.setResourceCacheMaxBytes(bytes);
    for (final HybridCanvasViewRasterizer view in activeViews) {
      view._directProvider.setSkiaResourceCacheMaxBytes(bytes);
    }
  }
}

class HybridCanvasViewRasterizer extends ViewRasterizer {
  HybridCanvasViewRasterizer(super.view, this.rasterizer) {
    _createDirectProvider();
    _stagingHost.style
      ..position = 'absolute'
      ..visibility = 'hidden'
      ..pointerEvents = 'none';
  }

  final HybridCanvasRasterizer rasterizer;
  late OnscreenSurfaceProvider _directProvider;
  DomDocument? _directDocument;
  final DomElement _stagingHost = createDomElement('flt-canvas-staging');
  OnscreenSurface? _directSurface;
  bool _directSurfaceFailed = false;
  DomCanvasImageSource? _presentedSource;
  HybridDisplayCanvas? _directCanvas;
  HybridDisplayCanvas? _nextDirectCanvas;
  List<HybridDisplayCanvas> _stagedCanvases = const <HybridDisplayCanvas>[];
  BitmapSize? _lastSize;
  double? _lastDevicePixelRatio;
  DomDocument? _lastDocument;
  double? _frameDevicePixelRatio;
  DomDocument? _frameDocument;
  bool _promotionAttempted = false;
  bool _drawing = false;
  // The embedder disposes its optimized pictures after rasterization. Keep
  // one immutable handle to the committed direct frame for context recovery.
  EnginePicture? _directPicture;
  EnginePicture? _nextDirectPicture;
  int _transparentFramesToSkip = 0;

  // On Safari the previous placeholder update can occupy the raster worker
  // after its render callback. A run of delayed starts justifies exporting
  // bitmaps until frames leave the worker enough time between submissions.
  static const int _consecutiveFrames = 4;
  int _delayedDirectFrames = 0;
  int _idleBitmapFrames = 0;
  double? _lastBitmapCommitMs;
  bool get _preferBitmaps => _delayedDirectFrames >= _consecutiveFrames;

  void _recordRasterTiming(double startDelayMs, double gapMs) {
    if (_directCanvas != null) {
      // A slow wakeup after an idle interval can also occur on a light scene.
      final bool delayed = startDelayMs >= 1.0 && gapMs < 1.0;
      _delayedDirectFrames = delayed ? _delayedDirectFrames + 1 : 0;
    }
  }

  void _resetRasterDelays() {
    _delayedDirectFrames = 0;
    _idleBitmapFrames = 0;
    _lastBitmapCommitMs = null;
  }

  @override
  final DisplayCanvasFactory<HybridDisplayCanvas> displayFactory =
      DisplayCanvasFactory<HybridDisplayCanvas>(createCanvas: HybridDisplayCanvas.new);

  @visibleForTesting
  bool get debugIsDirect => _directCanvas != null;

  @visibleForTesting
  OnscreenSurface? get debugDirectSurface => _directSurface;

  void _createDirectProvider() {
    _directDocument = sceneElement.ownerDocument;
    _directProvider = OnscreenSurfaceProvider(
      OnscreenCanvasProvider(ownerDocument: _directDocument),
      (OnscreenCanvasProvider provider) =>
          rasterizer.createOnscreenSurface(provider, _onDirectContextLoss, _recordRasterTiming),
    );
    final int? cacheBytes = rasterizer._resourceCacheMaxBytes;
    if (cacheBytes != null) {
      _directProvider.setSkiaResourceCacheMaxBytes(cacheBytes);
    }
  }

  void _onDirectContextLoss() {
    _presentedSource = null;
    if (_directPicture == null) {
      return;
    }
    unawaited(
      rasterizer._draw(_restoreDirectPicture).catchError((Object error) {
        printWarning('Unable to restore Skwasm presentation: $error');
      }),
    );
  }

  Future<void> _restoreDirectPicture() async {
    // A newer queued frame may already have replaced the lost canvas.
    final EnginePicture? committed = _directPicture;
    if (isDisposed || committed == null || _presentedSource != null) {
      return;
    }
    // Disposal can release the view's handle while export is awaiting its surface.
    final EnginePicture picture = committed.clone();
    beginFrameSubmission();
    try {
      try {
        await _restoreAsBitmap(picture);
      } catch (_) {
        // A transfer can fail while the GPU is recovering. An idle view will
        // receive no more frames, so retry once while it still owns the canvas.
        if (!isDisposed) {
          await _restoreAsBitmap(picture);
        }
      }
    } finally {
      picture.dispose();
      endFrameSubmission();
    }
  }

  Future<void> _restoreAsBitmap(EnginePicture picture) async {
    final List<DomImageBitmap> bitmaps = await rasterizer._export.rasterizeToImageBitmaps(
      _lastSize!,
      <ui.Picture>[picture],
    );
    try {
      if (!isDisposed) {
        final HybridDisplayCanvas canvas = _directCanvas!;
        canvas._stageBitmap(bitmaps.single);
        canvas._publishBitmap();
        _presentDirectCanvas(null, null);
      }
    } finally {
      for (final bitmap in bitmaps) {
        bitmap.close();
      }
    }
  }

  void _stageDirectCanvas(HybridDisplayCanvas canvas, ui.Picture picture) {
    _nextDirectCanvas = canvas;
    _nextDirectPicture = (picture as EnginePicture).clone();
  }

  @override
  Future<void> draw(LayerTree layerTree, ui.Size frameSize, FrameTimingRecorder? recorder) =>
      rasterizer._draw(() async {
        _drawing = true;
        try {
          await super.draw(layerTree, frameSize, recorder);
        } finally {
          _drawing = false;
          _stagedCanvases = const <HybridDisplayCanvas>[];
          _nextDirectPicture?.dispose();
          _nextDirectPicture = null;
          _stagingHost.remove();
          if (isDisposed) {
            _directProvider.dispose();
          }
        }
      });

  @override
  Future<void> prepareToDraw() async {
    // Resizing the direct surface here could clear the currently visible frame
    // before we know whether the next composition needs bitmap export.
  }

  @override
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  ) async {
    if (displayCanvases.length != pictures.length) {
      throw ArgumentError('Called rasterize() with a different number of canvases and pictures.');
    }
    _stagedCanvases = const <HybridDisplayCanvas>[];
    _nextDirectCanvas = null;
    final double dpr = EngineFlutterDisplay.instance.devicePixelRatio;
    _frameDevicePixelRatio = dpr;
    _frameDocument = sceneElement.ownerDocument;
    final bool metricsChanged =
        _lastSize != currentFrameSize ||
        _lastDevicePixelRatio != dpr ||
        _lastDocument != _frameDocument;
    final bool sourceChanged =
        _directSurface != null && _presentedSource != _directSurface!.canvasImageSource;
    final bool single =
        displayCanvases.length == 1 && rasterizer._hasSingleView && !debugOverlayOptimizationBounds;
    final bool platformViewsChanged = single && viewEmbedder.hasPlatformViewChanges;
    if (metricsChanged || sourceChanged || !single || platformViewsChanged) {
      _promotionAttempted = false;
      _transparentFramesToSkip = 0;
      _resetRasterDelays();
    } else if (_preferBitmaps && _lastBitmapCommitMs != null) {
      // Use actual idle time, so a busy animation keeps its bitmap surface and
      // a lighter scene can promote again without a resize or a view change.
      final double idleMs = domWindow.performance.now() - _lastBitmapCommitMs!;
      _idleBitmapFrames = idleMs >= 4.0 ? _idleBitmapFrames + 1 : 0;
      if (_idleBitmapFrames >= _consecutiveFrames) {
        _resetRasterDelays();
        _promotionAttempted = false;
      }
    }
    try {
      if (single &&
          identical(_directCanvas, displayCanvases.single) &&
          !metricsChanged &&
          !sourceChanged &&
          !platformViewsChanged &&
          !_preferBitmaps &&
          !_directSurfaceFailed) {
        try {
          await _directSurface!.rasterizeToCanvas(pictures.single);
          if (_presentedSource != null) {
            _stageDirectCanvas(_directCanvas!, pictures.single);
            return;
          }
        } catch (error) {
          // Keep the previous frame until a bitmap can replace it at commit.
          _directSurfaceFailed = true;
          _promotionAttempted = true;
          printWarning('Unable to use direct Skwasm presentation: $error');
        }
      }
      if (pictures.isEmpty || isDisposed) {
        return;
      }
      final List<DomImageBitmap> bitmaps = await rasterizer._export.rasterizeToImageBitmaps(
        currentFrameSize,
        pictures,
      );
      try {
        if (isDisposed) {
          return;
        }
        if (bitmaps.length != pictures.length) {
          throw StateError('Skwasm did not export every picture in the frame.');
        }
        final List<HybridDisplayCanvas> canvases = displayCanvases.cast<HybridDisplayCanvas>();
        // Leave the visible direct surface untouched through an exit or resize.
        // A following frame can attempt entry from the committed bitmap.
        if (single &&
            !metricsChanged &&
            _directCanvas == null &&
            !_preferBitmaps &&
            !_promotionAttempted &&
            (sceneElement.isConnected ?? false)) {
          if (_transparentFramesToSkip > 0) {
            _transparentFramesToSkip--;
          } else {
            await _tryDirectCanvas(canvases.single, pictures.single, bitmaps.single);
          }
        }
        if (!isDisposed) {
          // A browser can reject any transfer. Complete every transfer off-DOM
          // before the embedder hands off the visible canvases.
          for (var i = 0; i < bitmaps.length; i++) {
            canvases[i]._stageBitmap(bitmaps[i]);
          }
          _stagedCanvases = canvases;
        }
      } finally {
        for (final bitmap in bitmaps) {
          bitmap.close();
        }
      }
    } finally {
      recorder?.recordRasterFinish();
    }
  }

  Future<void> _tryDirectCanvas(
    HybridDisplayCanvas canvas,
    ui.Picture picture,
    DomImageBitmap bitmap,
  ) async {
    _promotionAttempted = true;
    try {
      if (_directDocument != sceneElement.ownerDocument) {
        _discardDirectSurface();
        _createDirectProvider();
      }
      final OnscreenSurface surface = _directSurface ??= _directProvider.createSurface();
      _stagingHost.append(surface.hostElement);
      sceneElement.append(_stagingHost);
      await surface.setSize(currentFrameSize);
      await surface.rasterizeToCanvas(picture);
      _presentedSource = surface.canvasImageSource;
      if (await _isPlaceholderReady(surface, bitmap) && !isDisposed && _presentedSource != null) {
        _stageDirectCanvas(canvas, picture);
      }
    } catch (error) {
      _discardDirectSurface();
      printWarning('Unable to use direct Skwasm presentation: $error');
    }
  }

  // A native render callback and rAF are not presentation fences. Compare the
  // placeholder with the independently exported image before revealing it.
  Future<bool> _isPlaceholderReady(OnscreenSurface surface, DomImageBitmap expected) async {
    if (isDisposed) {
      return false;
    }
    final size = BitmapSize(expected.width, expected.height);
    final DomHTMLCanvasElement snapshot = createDomCanvasElement(
      width: size.width,
      height: size.height,
    );
    try {
      final context = snapshot.getContext('2d', <String, Object>{
        'alpha': true,
        'colorSpace': 'srgb',
        'willReadFrequently': true,
      }) as DomCanvasRenderingContext2D?;
      if (context == null) {
        return false;
      }
      context.globalCompositeOperation = 'copy';
      context.drawImage(expected, 0, 0);
      final Int32List reference = _readPixels(context, size);
      if (!reference.any((int pixel) => pixel != 0)) {
        // An unpublished placeholder is also transparent. Try again when the
        // bitmap has visible pixels to distinguish it from an empty canvas.
        // Bound full-frame readbacks for continuously transparent animations.
        _transparentFramesToSkip = 30;
        _promotionAttempted = false;
        return false;
      }
      // Bound retries separately from native work and reference preparation.
      // Either can exceed 100 ms on a cold, full-size canvas.
      final deadline = Stopwatch()..start();
      var reads = 0;
      while (!isDisposed && reads < 3 && deadline.elapsedMilliseconds < 100) {
        // Background tabs can suspend animation callbacks and throttle timers.
        // If this timer fires late, still sample the pixels before deciding
        // whether to schedule another observation.
        await Future<void>.delayed(const Duration(milliseconds: 16));
        if (isDisposed) {
          break;
        }
        final source = surface.canvasImageSource as DomHTMLCanvasElement;
        if (source.width != size.width || source.height != size.height) {
          continue;
        }
        reads++;
        // drawImage can do nothing while the worker's placeholder is not ready.
        // Do not mistake pixels left by the reference or an earlier observation
        // for a newly published frame.
        context.clearRect(0, 0, size.width, size.height);
        context.drawImage(source, 0, 0);
        final Int32List observed = _readPixels(context, size);
        // Synchronous readback cannot be interrupted. Accept verified pixels
        // even if that observation finishes after the retry window expires.
        if (_samePixels(reference, observed)) {
          return true;
        }
      }
      return false;
    } finally {
      snapshot.width = snapshot.height = 0;
    }
  }

  Int32List _readPixels(DomCanvasRenderingContext2D context, BitmapSize size) {
    final Uint8ClampedList rgba = context.getImageData(0, 0, size.width, size.height).data;
    // Copy and compare all four channels as one word. Byte-wise Wasm interop
    // and generic list equality can exhaust the budget at desktop resolutions.
    return Int32List.fromList(rgba.buffer.asInt32List(rgba.offsetInBytes, rgba.lengthInBytes ~/ 4));
  }

  bool _samePixels(Int32List reference, Int32List observed) {
    final int length = reference.length;
    if (length != observed.length) {
      return false;
    }
    for (var i = 0; i < length; i++) {
      if (reference[i] != observed[i]) {
        return false;
      }
    }
    return true;
  }

  @override
  void commitFrame() {
    if (isDisposed) {
      return;
    }
    for (final HybridDisplayCanvas canvas in _stagedCanvases) {
      canvas._publishBitmap();
    }
    _stagedCanvases = const <HybridDisplayCanvas>[];
    // Context loss can invalidate a verified entry while submitFrame resumes.
    if (_directCanvas == null && _presentedSource == null) {
      _nextDirectCanvas = null;
    }
    final HybridDisplayCanvas? next = _nextDirectCanvas;
    _presentDirectCanvas(next, next == null ? null : _nextDirectPicture);
    if (next != null) {
      _nextDirectPicture = null;
    } else if (_preferBitmaps) {
      _lastBitmapCommitMs = domWindow.performance.now();
    }
    // Staging is only needed while observing an entry candidate. Keep the
    // published scene limited to its composition canvases and platform views.
    _stagingHost.remove();
    _lastSize = currentFrameSize;
    // Changes arriving during native work belong to the next frame. Reading
    // live metrics here would hide them from that frame's change detection.
    _lastDevicePixelRatio = _frameDevicePixelRatio;
    _lastDocument = _frameDocument;
  }

  void _presentDirectCanvas(HybridDisplayCanvas? canvas, EnginePicture? picture) {
    if (!identical(_directCanvas, canvas)) {
      _directCanvas?.canvasElement.style.removeProperty('visibility');
      if (canvas == null) {
        if (_directSurfaceFailed) {
          _discardDirectSurface();
        } else if (_directSurface != null) {
          _stagingHost.append(_directSurface!.hostElement);
        }
      } else {
        final OnscreenSurface surface = _directSurface!;
        canvas.hostElement.append(surface.hostElement);
        canvas.canvasElement.style.visibility = 'hidden';
      }
      _directCanvas = canvas;
    }
    if (canvas != null) {
      _directSurface!.setIsOverlay(canvas._isOverlay);
    }
    _directPicture?.dispose();
    _directPicture = picture;
  }

  void _discardDirectSurface() {
    _directSurface?.hostElement.remove();
    _directProvider.dispose();
    _directSurface = null;
    _presentedSource = null;
    _directSurfaceFailed = false;
  }

  @override
  void dispose() {
    if (isDisposed) {
      return;
    }
    super.dispose();
    _stagingHost.remove();
    _directSurface?.hostElement.remove();
    _directPicture?.dispose();
    _directPicture = null;
    if (!_drawing) {
      _directProvider.dispose();
    }
  }
}

/// Keeps the current bitmap visible while the next frame's bitmaps are uploaded.
class HybridDisplayCanvas extends DisplayCanvas {
  @override
  final DomElement hostElement = createDomElement('flt-canvas-container');

  RenderCanvas? _visible;
  RenderCanvas? _spare;
  bool _isOverlay = false;

  DomHTMLCanvasElement get canvasElement => _visible!.canvasElement;

  void _stageBitmap(DomImageBitmap bitmap) => (_spare ??= RenderCanvas()).render(bitmap);

  void _publishBitmap() {
    final RenderCanvas next = _spare!;
    final RenderCanvas? previous = _visible;
    if (previous == null) {
      hostElement.prepend(next.canvasElement);
    } else {
      previous.canvasElement.replaceWith(next.canvasElement);
      previous.canvasElement.style.removeProperty('visibility');
    }
    _visible = next;
    _spare = previous;
  }

  @override
  bool get isConnected => hostElement.isConnected ?? false;

  @override
  void initialize() {}

  @override
  void setIsOverlay(bool isOverlay) {
    _isOverlay = isOverlay;
  }

  @override
  void dispose() {
    _visible = _spare = null;
  }
}
