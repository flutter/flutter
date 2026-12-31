// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.
import 'dart:async';

import 'package:meta/meta.dart';
import 'package:ui/src/engine.dart';
import 'package:ui/ui.dart' as ui;

/// A [Rasterizer] creates [ViewRasterizer]s which are able to draw Flutter
/// content into [FlutterView]s.
abstract class Rasterizer {
  /// Creates a [ViewRasterizer] for a given [view].
  ViewRasterizer createViewRasterizer(EngineFlutterView view);

  /// Creates a [Surface] which is to be used for [Picture.toImage] calls.
  Surface createPictureToImageSurface();

  /// Sets the maximum size of the resource cache to [bytes].
  void setResourceCacheMaxBytes(int bytes);

  /// Disposes this rasterizer and all [ViewRasterizer]s that it created.
  void dispose();

  /// Provides the surfaces used by this rasterizer.
  @protected
  @visibleForTesting
  SurfaceProvider get surfaceProvider;
}

/// Owns the view rasterizers that share a [SurfaceProvider].
abstract class SurfaceRasterizer<V extends ViewRasterizer> extends Rasterizer {
  SurfaceRasterizer() {
    assert(() {
      registerHotRestartListener(dispose);
      return true;
    }());
  }

  final Map<EngineFlutterView, V> _views = <EngineFlutterView, V>{};

  /// Includes disposed views whose frames are still using their canvases.
  int _liveFactories = 0;
  bool _disposed = false;

  /// Builds the rasterizer for a newly registered view.
  @protected
  V buildViewRasterizer(EngineFlutterView view);

  @override
  V createViewRasterizer(EngineFlutterView view) {
    assert(!_disposed);
    return _views.putIfAbsent(view, () {
      final V rasterizer = buildViewRasterizer(view);
      rasterizer._owner = this;
      _liveFactories++;
      return rasterizer;
    });
  }

  void _unregisterView(EngineFlutterView view) {
    _views.remove(view);
  }

  void _disposeViewFactory(ViewRasterizer rasterizer) {
    try {
      rasterizer.displayFactory.dispose();
    } finally {
      _liveFactories--;
      if (_disposed && _liveFactories == 0) {
        surfaceProvider.dispose();
      }
    }
  }

  @override
  void dispose() {
    if (_disposed) {
      return;
    }
    _disposed = true;
    if (_liveFactories == 0) {
      surfaceProvider.dispose();
      return;
    }
    for (final V rasterizer in _views.values.toList()) {
      rasterizer.dispose();
    }
  }

  @override
  Surface createPictureToImageSurface() => surfaceProvider.createSurface();

  @override
  void setResourceCacheMaxBytes(int bytes) => surfaceProvider.setSkiaResourceCacheMaxBytes(bytes);
}

// Fractional device pixel ratios can make a physical size slightly imprecise.
// A replacement must have drawable pixels after the same rounding as draw().
BitmapSize _frameBitmapSize(ui.Size size) =>
    size.isEmpty ? BitmapSize.zero : BitmapSize.fromSize(size);

/// Composites Flutter content into a [FlutterView]. Manages the creation of
/// [DisplayCanvas] objects to render the content into.
abstract class ViewRasterizer {
  ViewRasterizer(this.view) {
    view.dom.setScene(sceneElement);
  }

  /// The view this rasterizer renders into.
  final EngineFlutterView view;

  /// The queue of render requests for this view.
  final RenderQueue queue = RenderQueue();

  SurfaceRasterizer<ViewRasterizer>? _owner;

  /// Keeps the shared surface provider and display factory alive while waiting
  /// for a surface or submitting a frame, even on failure.
  bool _submittingFrame = false;

  /// Whether this rasterizer has been disposed.
  bool get isDisposed => _isDisposed;

  /// The size of the current frame being rasterized.
  BitmapSize currentFrameSize = BitmapSize.zero;

  /// The context which is persisted between frames.
  final CompositorContext context = CompositorContext();

  /// The platform view embedder.
  late final PlatformViewEmbedder viewEmbedder = PlatformViewEmbedder(sceneElement, this);

  /// A factory for creating overlays.
  DisplayCanvasFactory<DisplayCanvas> get displayFactory;

  /// The DOM element which this rasterizer should raster into.
  final DomElement sceneElement = domDocument.createElement('flt-scene');

  /// The last layer tree that was rendered. Only non-null if in debug mode.
  LayerTree? _lastRenderedLayerTree;

  /// Draws the [layerTree] at [frameSize] (in physical pixels) to the screen
  /// for the view associated with this rasterizer.
  Future<void> draw(LayerTree layerTree, ui.Size frameSize, FrameTimingRecorder? recorder) async {
    final BitmapSize bitmapSize = _frameBitmapSize(frameSize);
    if (_isDisposed || bitmapSize.isEmpty) {
      // The view was disposed or the available drawing area is empty (or
      // rounds to 0 physical pixels). Skip drawing.
      // Record all the draw steps as happening instantly so we don't crash
      // when submitting frame timings.
      recorder?.recordRasterStart();
      recorder?.recordRasterFinish();
      return;
    }

    currentFrameSize = bitmapSize;
    viewEmbedder.frameSize = currentFrameSize;
    final Frame compositorFrame = context.acquireFrame(viewEmbedder);

    // Raster time includes the engine's preroll, measure, composition
    // optimization, and paint passes, as well as rasterizing the pictures.
    recorder?.recordRasterStart();
    compositorFrame.raster(layerTree, currentFrameSize);
    _lastRenderedLayerTree = layerTree;

    final Stopwatch? presentationTimer = Profiler.isBenchmarkMode ? (Stopwatch()..start()) : null;
    await prepareToDraw();
    if (_isDisposed) {
      // The view was disposed while preparing to draw. Don't submit the frame,
      // which would allocate new display canvases for the disposed view.
      recorder?.recordRasterFinish();
      return;
    }
    _submittingFrame = true;
    try {
      // A canvas transfer can span several frames. Only coalesce before
      // leasing overlays or submitting pictures to the raster thread.
      final Future<void>? pending = viewEmbedder.hasPendingPictures
          ? pendingSurfaceInitialization
          : null;
      if (pending != null) {
        await pending;
        if (_isDisposed) {
          recorder?.recordRasterFinish();
          return;
        }
        if (queue.supersedeCurrentIfNeeded()) {
          viewEmbedder.discardPendingComposition();
          return;
        }
      }
      await viewEmbedder.submitFrame(recorder);
    } catch (_) {
      viewEmbedder.discardPendingComposition();
      rethrow;
    } finally {
      _submittingFrame = false;
      if (_isDisposed) {
        _owner?._disposeViewFactory(this);
      }
    }
    if (presentationTimer != null) {
      presentationTimer.stop();
      Profiler.instance.benchmark(
        kProfilePresentationDuration,
        presentationTimer.elapsedMicroseconds.toDouble(),
      );
    }
  }

  /// An outstanding surface initialization that must finish before submission.
  ///
  /// Only queried when the optimized composition has pictures to rasterize.
  Future<void>? get pendingSurfaceInitialization => null;

  /// Do some initialization to prepare to draw a frame.
  Future<void> prepareToDraw();

  /// Rasterizes the given [pictures] into the [displayCanvases].
  ///
  /// Throws an [ArgumentError] if [displayCanvases] and [pictures] are not
  /// the same length.
  Future<void> rasterize(
    List<DisplayCanvas> displayCanvases,
    List<ui.Picture> pictures,
    FrameTimingRecorder? recorder,
  );

  /// Get a [DisplayCanvas] to use as an overlay.
  DisplayCanvas getOverlay() {
    return displayFactory.getCanvas();
  }

  /// Release the given [overlay] so it may be reused.
  void releaseOverlay(DisplayCanvas overlay) {
    displayFactory.releaseCanvas(overlay);
  }

  /// Release all overlays.
  void releaseOverlays() {
    displayFactory.releaseCanvases();
  }

  /// Remove all overlays that have been created from the DOM.
  void removeOverlaysFromDom() {
    displayFactory.removeCanvasesFromDom();
  }

  bool _isDisposed = false;

  /// Disposes this rasterizer.
  ///
  /// After this is called, [draw] does nothing.
  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    _owner?._unregisterView(view);
    viewEmbedder.dispose();
    if (!_submittingFrame) {
      _owner?._disposeViewFactory(this);
    }
  }

  /// Clears the state. Used in tests.
  void debugClear() {
    viewEmbedder.debugClear();
  }

  /// Returns helpful debug information.
  Map<String, dynamic>? dumpDebugInfo() {
    if (kDebugMode) {
      if (_lastRenderedLayerTree != null) {
        return _lastRenderedLayerTree!.dumpDebugInfo();
      }
    }
    return null;
  }
}

/// A [DisplayCanvas] is an abstraction for a canvas element which displays
/// Skia-drawn pictures to the screen. They are also sometimes called "overlays"
/// because they can be overlaid on top of platform views, which are HTML
/// content that isn't rendered by Skia.
///
/// [DisplayCanvas]es are drawn into with [ViewRasterizer.rasterize].
abstract class DisplayCanvas {
  /// The DOM element which, when appended to the scene host, will display the
  /// Skia-rendered content to the screen.
  DomElement get hostElement;

  /// Whether or not this overlay canvas is attached to the DOM.
  bool get isConnected;

  /// Initialize the overlay.
  void initialize();

  /// Marks whether this canvas is used as an overlay between platform views.
  void setIsOverlay(bool isOverlay) {}

  /// Disposes this overlay.
  void dispose();
}

/// Encapsulates a request to render a [ui.Scene] at a given physical [size].
class RenderRequest {
  RenderRequest(this.scene, this.size, this.recorder);

  final ui.Scene scene;
  final ui.Size size;
  final FrameTimingRecorder? recorder;
  final Completer<void> completer = Completer<void>();

  /// A newer request replaced this one before it reached the raster thread.
  bool superseded = false;
}

/// A per-view queue of render requests. Only contains the current render
/// request and the next render request. If a new render request is made before
/// the current request is complete, then the next render request is replaced
/// with the most recently requested render and the other one is dropped.
class RenderQueue {
  RenderQueue();

  RenderRequest? current;
  RenderRequest? next;

  /// Marks the current request as superseded and returns true if a drawable replacement is queued.
  ///
  /// Call only while waiting for a surface, before submitting any pictures.
  /// A replacement that rounds to zero pixels would be ignored by [ViewRasterizer.draw].
  bool supersedeCurrentIfNeeded() {
    final RenderRequest? request = current;
    final RenderRequest? replacement = next;
    if (request == null || replacement == null || _frameBitmapSize(replacement.size).isEmpty) {
      return false;
    }
    request.superseded = true;
    return true;
  }
}
