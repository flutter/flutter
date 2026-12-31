// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

import 'dart:async';
import 'dart:typed_data';

import 'package:meta/meta.dart';
import 'package:ui/ui.dart' as ui;

import '../dom.dart';
import '../util.dart';
import 'canvas_provider.dart';
import 'rasterizer.dart';

/// A class which provides and manages [Surface] objects.
abstract class SurfaceProvider<C extends Surface, D extends CanvasProvider> {
  SurfaceProvider(this._canvasProvider, this.surfaceCreateFn);

  final D _canvasProvider;

  /// A function that creates a new surface of type [C] using a [CanvasProvider] of type [D].
  @visibleForTesting
  final C Function(D) surfaceCreateFn;

  final List<C> _createdSurfaces = <C>[];

  /// Creates a new [Surface], applies any configured resource cache limit, and
  /// tracks it until either the surface or this provider is disposed.
  C createSurface() {
    final C surface = surfaceCreateFn(_canvasProvider);
    if (_resourceCacheMaxBytes != null) {
      surface.setSkiaResourceCacheMaxBytes(_resourceCacheMaxBytes!);
    }
    _createdSurfaces.add(surface);
    surface.onDispose = () => _createdSurfaces.remove(surface);
    return surface;
  }

  /// Disposes all live surfaces created by this provider and clears its
  /// tracking list.
  void dispose() {
    for (final surface in List<C>.of(_createdSurfaces)) {
      surface.dispose();
    }
    _createdSurfaces.clear();
  }

  int? _resourceCacheMaxBytes;

  void setSkiaResourceCacheMaxBytes(int bytes) {
    _resourceCacheMaxBytes = bytes;
    for (final C surface in _createdSurfaces) {
      surface.setSkiaResourceCacheMaxBytes(bytes);
    }
  }
}

/// A [SurfaceProvider] that creates [OffscreenSurface] objects.
class OffscreenSurfaceProvider extends SurfaceProvider<OffscreenSurface, OffscreenCanvasProvider> {
  OffscreenSurfaceProvider(super.canvasProvider, super.surfaceCreateFn);
}

/// A [SurfaceProvider] that creates [OnscreenSurface] objects.
class OnscreenSurfaceProvider extends SurfaceProvider<OnscreenSurface, OnscreenCanvasProvider> {
  OnscreenSurfaceProvider(super.canvasProvider, super.surfaceCreateFn);
}

/// The base interface for a rendering surface.
abstract class Surface {
  /// Sets the size of the underlying canvas.
  FutureOr<void> setSize(BitmapSize size);

  /// Converts a `ui.Image` into a `ByteData` object in the specified format.
  Future<ByteData?> rasterizeImage(ui.Image image, ui.ImageByteFormat format);

  /// Whether this surface supports rasterizing an image directly into PNG format.
  bool get supportsPngEncoding;

  /// Sets the maximum number of bytes for the GPU resource cache.
  void setSkiaResourceCacheMaxBytes(int bytes);

  /// Discards the old graphics context and creates a new one using the
  /// provided canvas object.
  ///
  /// This is called by the `SurfaceManager` in response to a
  /// `webglcontextlost` event.
  Future<void> recreateContextForCanvas(DomEventTarget newCanvas);

  /// Whether [dispose] has been called on this surface.
  bool get isDisposed => _isDisposed;
  bool _isDisposed = false;

  /// Disposes of the surface and its resources.
  ///
  /// Calling this more than once has no effect.
  ///
  /// [onDispose] is invoked and cleared even if [disposeResources] throws, so
  /// the owning [SurfaceProvider] never keeps tracking a disposed surface.
  ///
  /// Subclasses must not override this method; implement [disposeResources]
  /// instead.
  void dispose() {
    if (_isDisposed) {
      return;
    }
    _isDisposed = true;
    try {
      disposeResources();
    } finally {
      final ui.VoidCallback? callback = onDispose;
      onDispose = null;
      callback?.call();
    }
  }

  /// Releases the resources owned by this surface.
  ///
  /// Called exactly once, by [dispose].
  @protected
  void disposeResources();

  /// Callback owned by [SurfaceProvider] and invoked when the surface is
  /// disposed so the provider can unregister it from its tracking list.
  ui.VoidCallback? onDispose;

  /// A [Future] which completes when the [Surface] is initialized and ready to
  /// render pictures.
  Future<void> get initialized;

  /// A pending initialization that delays picture submission, if any.
  ///
  /// Returning null lets a ready surface submit without another async gap.
  Future<void>? get pendingInitialization => null;

  /// The underlying canvas used to render the pixels.
  DomCanvasImageSource get canvasImageSource;

  /// Rasterizes the given [picture] to this canvas.
  Future<void> rasterizeToCanvas(ui.Picture picture);

  @visibleForTesting
  int get glContext;

  @visibleForTesting
  Future<void> triggerContextLoss();

  @visibleForTesting
  Future<void> get handledContextLossEvent;
}

/// A rendering surface that is optimized for producing `DomImageBitmap` objects.
///
/// This surface is not attached to the DOM and is used for off-screen rendering.
///
/// A single [OffscreenSurface] may be shared by multiple views (and, in some
/// renderers, by image rasterization). Therefore, operations that depend on the
/// size of the surface take the size as an argument and resize the surface as
/// part of the same indivisible operation. This guarantees that no other
/// operation can resize the surface between the resize and the capture.
abstract class OffscreenSurface extends Surface {
  /// Resizes this surface to [size] and rasterizes each of the given [pictures]
  /// into a `DomImageBitmap` of exactly [size].
  ///
  /// Resizing, rendering, and capturing the bitmaps happen atomically with
  /// respect to every other operation on this surface.
  Future<List<DomImageBitmap>> rasterizeToImageBitmaps(BitmapSize size, List<ui.Picture> pictures);

  /// Resizes this surface to [size] and rasterizes each of the given [pictures]
  /// in order, calling [onRendered] synchronously after each picture is
  /// rendered, while the surface's [Surface.canvasImageSource] still holds that
  /// picture.
  ///
  /// This is used when the browser does not support `createImageBitmap`.
  ///
  /// Resizing, rendering, and every call to [onRendered] happen atomically with
  /// respect to every other operation on this surface.
  Future<void> rasterizeToCanvasSource(
    BitmapSize size,
    List<ui.Picture> pictures,
    void Function(int index, DomCanvasImageSource source) onRendered,
  );
}

/// A rendering surface that is also a `DisplayCanvas`.
///
/// This surface renders a picture directly to an on-screen canvas that is
/// part of the DOM.
abstract class OnscreenSurface extends Surface implements DisplayCanvas {}
