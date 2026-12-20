// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/skwasm/surface.h"

#include <atomic>

#include <emscripten/wasm_worker.h>

#include "flutter/display_list/display_list.h"
#include "flutter/display_list/image/dl_image.h"
#include "flutter/skwasm/live_objects.h"
#include "flutter/skwasm/skwasm_support.h"
#include "third_party/skia/include/core/SkColorSpace.h"

// This file implements the C++ side of the Skwasm Surface API.
//
// The general lifecycle of a method call that needs to be performed on the
// web worker thread is as follows:
//
// 1. The method is called on the [Surface] object on the main thread.
//    This method will have the same name as the dart method that is calling it.
//    It will extract the arguments, generate a callback id, and then call a
//    `skwasm_dispatch*` method to send a message to the worker thread.
// 2. The `skwasm_dispatch*` method will be a javascript method in
//    `library_skwasm_support.js`. This method will use `postMessage` to send a
//    message to the worker thread.
// 3. The worker thread will receive the message in its `message` event
//    listener. The listener will call a `surface_*OnWorker` C++ method.
// 4. The `surface_*OnWorker` method will call the corresponding `*OnWorker`
//    method on the [Surface] object. This method will do the actual work of
//    the method call.
// 5. When the work is complete, the `*OnWorker` method will call a
//    `skwasm_report*` method. This will be a javascript method in
//    `library_skwasm_support.js` which will use `postMessage` to send a
//    message back to the main thread.
// 6. The main thread will receive the message in its `message` event listener.
//    The listener will call an `on*` method on the C++ [Surface] object.
// 7. The `on*` method will invoke the callback handler that was registered by
//    the Dart code, which will complete the future that was returned by the
//    original Dart method call.

namespace {
// We store the raster thread ID in a global atomic rather than a function-local
// static variable to avoid compiler-generated __cxa_guard locks. In Emscripten
// with -sWASM_WORKERS=1, condition variables (pthread_cond_wait) are stubs, so
// any contention or re-entrancy during function-local static initialization
// would result in an unrecoverable busy-spin on the main browser thread.
std::atomic<bool> g_raster_thread_initialized{false};
unsigned long g_raster_thread = 0;

// Main thread only: callback IDs are shared across all surfaces.
uint32_t g_next_callback_id = 0;

uint32_t NextCallbackId() {
  assert(emscripten_is_main_browser_thread());
  // Zero is reserved for an unset context-loss callback.
  if (++g_next_callback_id == 0) {
    ++g_next_callback_id;
  }
  return g_next_callback_id;
}
}  // namespace

unsigned long Skwasm::GetRasterThread() {
  if (!g_raster_thread_initialized.load(std::memory_order_acquire)) {
    if (skwasm_isSingleThreaded()) {
      skwasm_connectThread(0);
      g_raster_thread = 0UL;
      g_raster_thread_initialized.store(true, std::memory_order_release);
      return 0UL;
    }
    assert(emscripten_is_main_browser_thread());
    unsigned long t = emscripten_malloc_wasm_worker(65536);
    // Publish the raster thread ID before posting any work or message listeners
    // so any worker or callback can safely read g_raster_thread immediately.
    g_raster_thread = t;
    g_raster_thread_initialized.store(true, std::memory_order_release);

    emscripten_wasm_worker_post_function_v(t, []() {
      // Listen to the main thread from the worker
      skwasm_connectThread(0);
    });

    // Listen to messages from the worker on the main thread
    skwasm_connectThread(t);
  }
  return g_raster_thread;
}

Skwasm::Surface::Surface() {
  // Ensure the raster thread is initialized
  GetRasterThread();
}

// General getters are implemented in the header.

// Lifecycle

void Skwasm::Surface::SetCallbackHandler(CallbackHandler* callback_handler) {
  assert(emscripten_is_main_browser_thread());
  callback_handler_ = callback_handler;
}

void Skwasm::Surface::Dispose() {
  ReleaseContext();
  delete this;
}

void Skwasm::Surface::ReleaseContext() {
  if (render_context_) {
    if (gl_context_) {
      Skwasm::makeCurrent(gl_context_);
    }
    render_context_.reset();
  }
  if (gl_context_) {
    // Read this before destroying the context: GL.deleteContext clears
    // Emscripten's current context handle, but leaves GLctx and Module.ctx
    // referencing the deleted context, which keeps it from being collected.
    const bool was_current =
        emscripten_webgl_get_current_context() == gl_context_;
    skwasm_destroyContext(gl_context_);
    if (was_current) {
      // Skwasm::makeCurrent ignores a zero handle, so call Emscripten
      // directly to clear those references.
      emscripten_webgl_make_context_current(0);
    }
    gl_context_ = 0;
  }
}

// Main thread only
uint32_t Skwasm::Surface::SetCanvas(SkwasmObject canvas) {
  assert(emscripten_is_main_browser_thread());
  uint32_t callback_id = NextCallbackId();

  // Allocated here instead of on the worker so that g_next_callback_id is
  // only ever modified on the main thread.
  context_lost_callback_id_ = NextCallbackId();

  skwasm_dispatchTransferCanvas(GetRasterThread(), this, canvas, callback_id);
  return callback_id;
}

void Skwasm::Surface::OnInitialized(uint32_t callback_id, bool success) {
  assert(emscripten_is_main_browser_thread());
  // A context of 0 signals that initialization failed. Valid context lost
  // callback ids are always non-zero.
  callback_handler_(callback_id,
                    success ? (void*)context_lost_callback_id_ : nullptr,
                    __builtin_wasm_ref_null_extern());
}

// Worker thread only
void Skwasm::Surface::ReceiveCanvasOnWorker(SkwasmObject canvas,
                                            uint32_t callback_id) {
  ReleaseContext();
  canvas_width_ = 1;
  canvas_height_ = 1;
  bool antialias = skwasm_isWimp();
  gl_context_ = skwasm_getGlContextForCanvas(canvas, antialias, this);
  if (!gl_context_) {
    printf("Failed to create context!\n");
    // Report the failure so the main thread doesn't wait forever for a
    // surface that will never be initialized.
    skwasm_reportInitialized(this, callback_id, false);
    return;
  }

  Skwasm::makeCurrent(gl_context_);
  emscripten_webgl_enable_extension(gl_context_, "WEBGL_debug_renderer_info");

  // WebGL should already be clearing the color and stencil buffers, but do it
  // again here to ensure Skia receives them in the expected state.
  emscripten_glBindFramebuffer(GL_FRAMEBUFFER, 0);
  emscripten_glClearColor(0, 0, 0, 0);
  emscripten_glClearStencil(0);
  emscripten_glClear(GL_COLOR_BUFFER_BIT | GL_STENCIL_BUFFER_BIT);

  int sample_count = 0;
  int stencil = 0;
  emscripten_glGetIntegerv(GL_SAMPLES, &sample_count);
  emscripten_glGetIntegerv(GL_STENCIL_BITS, &stencil);

  render_context_ = Skwasm::RenderContext::Make(sample_count, stencil);
  if (!render_context_ ||
      !render_context_->Resize(canvas_width_, canvas_height_)) {
    FailInitializationOnWorker(callback_id);
    return;
  }

  if (resource_cache_limit_) {
    render_context_->SetResourceCacheLimit(*resource_cache_limit_);
  }

  skwasm_reportInitialized(this, callback_id, true);
}

void Skwasm::Surface::FailInitializationOnWorker(uint32_t callback_id) {
  ReleaseContext();
  skwasm_reportInitialized(this, callback_id, false);
}

// Resizing

uint32_t Skwasm::Surface::SetSize(int width, int height) {
  assert(emscripten_is_main_browser_thread());
  uint32_t callback_id = NextCallbackId();

  skwasm_dispatchResizeSurface(GetRasterThread(), this, width, height,
                               callback_id);
  return callback_id;
}

void Skwasm::Surface::OnResizeComplete(uint32_t callback_id) {
  assert(emscripten_is_main_browser_thread());
  callback_handler_(callback_id, nullptr, __builtin_wasm_ref_null_extern());
}

void Skwasm::Surface::ResizeOnWorker(int width,
                                     int height,
                                     uint32_t callback_id) {
  ResizeSurface(width, height);
  skwasm_reportResizeComplete(this, callback_id);
}

void Skwasm::Surface::ResizeSurface(int width, int height) {
  if (width != canvas_width_ || height != canvas_height_) {
    canvas_width_ = width;
    canvas_height_ = height;
    RecreateSurface();
  }
}

// Rendering

uint32_t Skwasm::Surface::RenderPictures(flutter::DisplayList** pictures,
                                         int count,
                                         int width,
                                         int height,
                                         bool capture_image_bitmaps) {
  assert(emscripten_is_main_browser_thread());
  assert(capture_image_bitmaps || count == 1);
  uint32_t callback_id = NextCallbackId();
  std::unique_ptr<sk_sp<flutter::DisplayList>[]> picture_pointers =
      std::make_unique<sk_sp<flutter::DisplayList>[]>(count);
  for (int i = 0; i < count; i++) {
    picture_pointers[i] = sk_ref_sp(pictures[i]);
  }

  // Releasing picture_pointers here and will recreate the unique_ptr on the
  // other thread See surface_renderPicturesOnWorker
  skwasm_dispatchRenderPictures(GetRasterThread(), this,
                                picture_pointers.release(), count, width,
                                height, callback_id, capture_image_bitmaps);
  return callback_id;
}

void Skwasm::Surface::OnRenderComplete(uint32_t callback_id,
                                       SkwasmObject image_bitmap) {
  assert(emscripten_is_main_browser_thread());
  callback_handler_(callback_id, nullptr, image_bitmap);
}

void Skwasm::Surface::RenderPicturesOnWorker(
    sk_sp<flutter::DisplayList>* pictures,
    int picture_count,
    int width,
    int height,
    uint32_t callback_id,
    double raster_start,
    bool capture_image_bitmaps) {
  if (!gl_context_ || !render_context_) {
    skwasm_resolveAndPostImages(this, __builtin_wasm_ref_null_extern(),
                                raster_start, callback_id);
    return;
  }
  // Resizing here, rather than in a separate message, guarantees that no other
  // message (e.g. a render for a differently-sized view) can resize the surface
  // between the resize and the capture below.
  ResizeSurface(width, height);
  Skwasm::makeCurrent(gl_context_);
  // This is initialized on the first call to `skwasm_captureImageBitmap` and
  // then populated with more bitmaps on subsequent calls.
  SkwasmObject image_bitmap_array = __builtin_wasm_ref_null_extern();
  for (int i = 0; i < picture_count; i++) {
    sk_sp<flutter::DisplayList> picture = pictures[i];
    render_context_->RenderPicture(picture);
    if (capture_image_bitmaps) {
      image_bitmap_array =
          skwasm_captureImageBitmap(gl_context_, image_bitmap_array);
    }
  }
  skwasm_resolveAndPostImages(this, image_bitmap_array, raster_start,
                              callback_id);
}

// Image Rasterization

uint32_t Skwasm::Surface::RasterizeImage(flutter::DlImage* image,
                                         Skwasm::ImageByteFormat format) {
  assert(emscripten_is_main_browser_thread());
  uint32_t callback_id = NextCallbackId();
  image->ref();

  skwasm_dispatchRasterizeImage(GetRasterThread(), this, image, format,
                                callback_id);
  return callback_id;
}

void Skwasm::Surface::OnRasterizeComplete(uint32_t callback_id, SkData* data) {
  assert(emscripten_is_main_browser_thread());
  callback_handler_(callback_id, data, __builtin_wasm_ref_null_extern());
}

void Skwasm::Surface::RasterizeImageOnWorker(flutter::DlImage* image,
                                             Skwasm::ImageByteFormat format,
                                             uint32_t callback_id) {
  // We handle PNG encoding with browser APIs so that we can omit libpng from
  // skia to save binary size.
  assert(format != Skwasm::ImageByteFormat::png);
  if (!gl_context_ || !render_context_) {
    image->unref();
    skwasm_postRasterizeResult(this, SkData::MakeEmpty().release(),
                               callback_id);
    return;
  }
  // The Skia render context draws the image to the surface and reads it back
  // with `glReadPixels`, so the surface must be at least as large as the image.
  // Resize in this message so that a concurrent render cannot change the size
  // in between.
  ResizeSurface(image->width(), image->height());
  Skwasm::makeCurrent(gl_context_);
  SkAlphaType alpha_type = format == Skwasm::ImageByteFormat::rawStraightRgba
                               ? SkAlphaType::kUnpremul_SkAlphaType
                               : SkAlphaType::kPremul_SkAlphaType;
  SkImageInfo info = SkImageInfo::Make(image->width(), image->height(),
                                       SkColorType::kRGBA_8888_SkColorType,
                                       alpha_type, SkColorSpace::MakeSRGB());
  sk_sp<SkData> data;
  size_t bytes_per_row = 4 * image->width();
  size_t byte_size = info.computeByteSize(bytes_per_row);
  data = SkData::MakeUninitialized(byte_size);
  uint8_t* pixels = reinterpret_cast<uint8_t*>(data->writable_data());

  render_context_->RasterizeImage(image, format,
                                  reinterpret_cast<void*>(pixels));

  image->unref();
  skwasm_postRasterizeResult(this, data.release(), callback_id);
}

// Context Loss

uint32_t Skwasm::Surface::TriggerContextLoss() {
  assert(emscripten_is_main_browser_thread());
  uint32_t callback_id = NextCallbackId();
  skwasm_dispatchTriggerContextLoss(GetRasterThread(), this, callback_id);
  return callback_id;
}

void Skwasm::Surface::OnContextLossTriggered(uint32_t callback_id) {
  assert(emscripten_is_main_browser_thread());
  callback_handler_(callback_id, nullptr, __builtin_wasm_ref_null_extern());
}

void Skwasm::Surface::ReportContextLost(uint32_t callback_id) {
  assert(emscripten_is_main_browser_thread());
  callback_handler_(callback_id, nullptr, __builtin_wasm_ref_null_extern());
}

void Skwasm::Surface::TriggerContextLossOnWorker(uint32_t callback_id) {
  if (gl_context_) {
    Skwasm::makeCurrent(gl_context_);
    skwasm_triggerContextLossOnCanvas();
  }
  skwasm_reportContextLossTriggered(this, callback_id);
}

void Skwasm::Surface::OnContextLost() {
  if (!context_lost_callback_id_) {
    printf("Received context lost event but never set callback handler!\n");
    return;
  }
  skwasm_reportContextLost(this, context_lost_callback_id_);
}

// Other

// Main thread only
void Skwasm::Surface::SetResourceCacheLimit(int bytes) {
  assert(emscripten_is_main_browser_thread());
  skwasm_dispatchSetResourceCacheLimit(GetRasterThread(), this, bytes);
}

// Worker thread only
void Skwasm::Surface::SetResourceCacheLimitOnWorker(int bytes) {
  // Always stored so ReceiveCanvasOnWorker can reapply it whenever the
  // render context is (re)created.
  resource_cache_limit_ = bytes;
  if (render_context_) {
    Skwasm::makeCurrent(gl_context_);
    render_context_->SetResourceCacheLimit(bytes);
  }
}

std::unique_ptr<Skwasm::TextureSourceWrapper>
Skwasm::Surface::CreateTextureSourceWrapper(SkwasmObject texture_source) {
  return std::unique_ptr<Skwasm::TextureSourceWrapper>(
      new Skwasm::TextureSourceWrapper(texture_source));
}

// Private methods

void Skwasm::Surface::RecreateSurface() {
  if (!gl_context_ || !render_context_) {
    return;
  }
  Skwasm::makeCurrent(gl_context_);
  skwasm_resizeCanvas(gl_context_, canvas_width_, canvas_height_);
  render_context_->Resize(canvas_width_, canvas_height_);
}

// TextureSourceWrapper implementation

Skwasm::TextureSourceWrapper::TextureSourceWrapper(
    SkwasmObject texture_source) {
  skwasm_setAssociatedObjectOnThread(GetRasterThread(), this, texture_source);
}

Skwasm::TextureSourceWrapper::~TextureSourceWrapper() {
  skwasm_disposeAssociatedObjectOnThread(GetRasterThread(), this);
}

SkwasmObject Skwasm::TextureSourceWrapper::GetTextureSource() {
  return skwasm_getAssociatedObject(this);
}

// C-style API

SKWASM_EXPORT Skwasm::Surface* surface_create() {
  Skwasm::live_surface_count++;
  return new Skwasm::Surface();
}

SKWASM_EXPORT uint32_t surface_setCanvas(Skwasm::Surface* surface,
                                         SkwasmObject canvas) {
  // Dispatch to the worker so the canvas can be transferred to the worker.
  return surface->SetCanvas(canvas);
}

SKWASM_EXPORT void surface_receiveCanvasOnWorker(Skwasm::Surface* surface,
                                                 SkwasmObject canvas,
                                                 uint32_t callback_id) {
  surface->ReceiveCanvasOnWorker(canvas, callback_id);
}

SKWASM_EXPORT void surface_failInitializationOnWorker(Skwasm::Surface* surface,
                                                      uint32_t callback_id) {
  surface->FailInitializationOnWorker(callback_id);
}

SKWASM_EXPORT void surface_onInitialized(Skwasm::Surface* surface,
                                         uint32_t callback_id,
                                         bool success) {
  surface->OnInitialized(callback_id, success);
}

SKWASM_EXPORT uint32_t surface_setSize(Skwasm::Surface* surface,
                                       int width,
                                       int height) {
  return surface->SetSize(width, height);
}

SKWASM_EXPORT void surface_resizeOnWorker(Skwasm::Surface* surface,
                                          int width,
                                          int height,
                                          uint32_t callback_id) {
  surface->ResizeOnWorker(width, height, callback_id);
}

SKWASM_EXPORT void surface_onResizeComplete(Skwasm::Surface* surface,
                                            uint32_t callback_id) {
  surface->OnResizeComplete(callback_id);
}

SKWASM_EXPORT unsigned long surface_getThreadId(Skwasm::Surface* surface) {
  return Skwasm::GetRasterThread();
}

SKWASM_EXPORT EMSCRIPTEN_WEBGL_CONTEXT_HANDLE
surface_getGlContext(Skwasm::Surface* surface) {
  return surface->GetGlContext();
}

SKWASM_EXPORT uint32_t surface_triggerContextLoss(Skwasm::Surface* surface) {
  return surface->TriggerContextLoss();
}

SKWASM_EXPORT void surface_triggerContextLossOnWorker(Skwasm::Surface* surface,
                                                      uint32_t callback_id) {
  surface->TriggerContextLossOnWorker(callback_id);
}

SKWASM_EXPORT void surface_onContextLossTriggered(Skwasm::Surface* surface,
                                                  uint32_t callback_id) {
  surface->OnContextLossTriggered(callback_id);
}

SKWASM_EXPORT void surface_reportContextLost(Skwasm::Surface* surface,
                                             uint32_t callback_id) {
  surface->ReportContextLost(callback_id);
}

SKWASM_EXPORT void surface_setCallbackHandler(
    Skwasm::Surface* surface,
    Skwasm::Surface::CallbackHandler* callback_handler) {
  surface->SetCallbackHandler(callback_handler);
}

SKWASM_EXPORT void surface_destroy(Skwasm::Surface* surface) {
  Skwasm::live_surface_count--;
  // Dispatch to the worker
  skwasm_dispatchDisposeSurface(Skwasm::GetRasterThread(), surface);
}

SKWASM_EXPORT void surface_dispose(Skwasm::Surface* surface) {
  // This should be called directly only on the worker
  surface->Dispose();
}

SKWASM_EXPORT void surface_setResourceCacheLimitBytes(Skwasm::Surface* surface,
                                                      int bytes) {
  // Dispatch to the worker, which owns the render context.
  surface->SetResourceCacheLimit(bytes);
}

SKWASM_EXPORT void surface_setResourceCacheLimitOnWorker(
    Skwasm::Surface* surface,
    int bytes) {
  surface->SetResourceCacheLimitOnWorker(bytes);
}

SKWASM_EXPORT uint32_t surface_renderPictures(Skwasm::Surface* surface,
                                              flutter::DisplayList** pictures,
                                              int count,
                                              int width,
                                              int height,
                                              bool capture_image_bitmaps) {
  return surface->RenderPictures(pictures, count, width, height,
                                 capture_image_bitmaps);
}

SKWASM_EXPORT void surface_renderPicturesOnWorker(
    Skwasm::Surface* surface,
    sk_sp<flutter::DisplayList>* pictures,
    int picture_count,
    int width,
    int height,
    uint32_t callback_id,
    double raster_start,
    bool capture_image_bitmaps) {
  // This will release the pictures when they leave scope.
  std::unique_ptr<sk_sp<flutter::DisplayList>[]> pictures_pointer =
      std::unique_ptr<sk_sp<flutter::DisplayList>[]>(pictures);
  surface->RenderPicturesOnWorker(pictures_pointer.get(), picture_count, width,
                                  height, callback_id, raster_start,
                                  capture_image_bitmaps);
}

SKWASM_EXPORT uint32_t surface_rasterizeImage(Skwasm::Surface* surface,
                                              flutter::DlImage* image,
                                              Skwasm::ImageByteFormat format) {
  return surface->RasterizeImage(image, format);
}

SKWASM_EXPORT void surface_rasterizeImageOnWorker(
    Skwasm::Surface* surface,
    flutter::DlImage* image,
    Skwasm::ImageByteFormat format,
    uint32_t callback_id) {
  surface->RasterizeImageOnWorker(image, format, callback_id);
}

// This is used by the skwasm JS support code to call back into C++ when the
// we finish creating the image bitmap, which is an asynchronous operation.
SKWASM_EXPORT void surface_onRenderComplete(Skwasm::Surface* surface,
                                            uint32_t callback_id,
                                            SkwasmObject image_bitmap) {
  surface->OnRenderComplete(callback_id, image_bitmap);
}

SKWASM_EXPORT void surface_onRasterizeComplete(Skwasm::Surface* surface,
                                               SkData* data,
                                               uint32_t callback_id) {
  surface->OnRasterizeComplete(callback_id, data);
}

SKWASM_EXPORT void surface_onContextLost(Skwasm::Surface* surface) {
  surface->OnContextLost();
}

SKWASM_EXPORT bool skwasm_isMultiThreaded() {
  return !skwasm_isSingleThreaded();
}
