// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SKWASM_SURFACE_H_
#define FLUTTER_SKWASM_SURFACE_H_

#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include <emscripten.h>
#include <emscripten/html5_webgl.h>
#include <emscripten/threading.h>
#include <webgl/webgl1.h>
#include <cassert>
#include <optional>
#include "export.h"
#include "render_context.h"
#include "wrappers.h"

namespace flutter {
class DisplayList;
}

namespace Skwasm {

unsigned long GetRasterThread();

class TextureSourceWrapper {
 public:
  TextureSourceWrapper(SkwasmObject texture_source);
  ~TextureSourceWrapper();

  SkwasmObject GetTextureSource();
};

class Surface {
 public:
  using CallbackHandler = void(uint32_t, void*, SkwasmObject);

  // Main thread only
  Surface();

  // General getters
  EMSCRIPTEN_WEBGL_CONTEXT_HANDLE GetGlContext() { return gl_context_; }

  // Lifecycle
  void SetCallbackHandler(CallbackHandler* callback_handler);
  void Dispose();

  // Surface setup
  uint32_t SetCanvas(SkwasmObject canvas);
  void OnInitialized(uint32_t callback_id, bool success);
  void ReceiveCanvasOnWorker(SkwasmObject canvas, uint32_t callback_id);
  void FailInitializationOnWorker(uint32_t callback_id);

  // Resizing
  uint32_t SetSize(int width, int height);
  void OnResizeComplete(uint32_t callback_id);
  void ResizeOnWorker(int width, int height, uint32_t callback_id);

  // Rendering
  //
  // The surface is resized to `width`x`height` on the worker as part of the
  // same message that renders the pictures. This makes resize + render +
  // capture atomic with respect to every other operation on this surface,
  // which may be shared by multiple views and by image rasterization.
  //
  // When capture_image_bitmaps is false, count must be 1 because each picture
  // clears the surface before drawing. The completion callback still runs,
  // but returns no image bitmaps.
  uint32_t RenderPictures(flutter::DisplayList** picture,
                          int count,
                          int width,
                          int height,
                          bool capture_image_bitmaps);
  void OnRenderComplete(uint32_t callback_id, SkwasmObject image_bitmap);
  void RenderPicturesOnWorker(sk_sp<flutter::DisplayList>* picture,
                              int picture_count,
                              int width,
                              int height,
                              uint32_t callback_id,
                              double raster_start,
                              bool capture_image_bitmaps);

  // Image Rasterization
  uint32_t RasterizeImage(flutter::DlImage* image, ImageByteFormat format);
  void OnRasterizeComplete(uint32_t callback_id, SkData* data);
  void RasterizeImageOnWorker(flutter::DlImage* image,
                              ImageByteFormat format,
                              uint32_t callback_id);

  // Context Loss
  uint32_t TriggerContextLoss();
  void OnContextLossTriggered(uint32_t callback_id);
  void ReportContextLost(uint32_t callback_id);
  void TriggerContextLossOnWorker(uint32_t callback_id);
  void OnContextLost();

  // Other
  void SetResourceCacheLimit(int bytes);
  void SetResourceCacheLimitOnWorker(int bytes);
  std::unique_ptr<TextureSourceWrapper> CreateTextureSourceWrapper(
      SkwasmObject textureSource);

 private:
  void Init();
  void ReleaseContext();
  void ResizeSurface(int width, int height);
  void RecreateSurface();

  CallbackHandler* callback_handler_ = nullptr;

  int canvas_width_ = 0;
  int canvas_height_ = 0;

  EMSCRIPTEN_WEBGL_CONTEXT_HANDLE gl_context_ = 0;
  std::unique_ptr<RenderContext> render_context_;
  uint32_t context_lost_callback_id_ = 0;

  // Worker thread only: the desired resource cache limit for the surface,
  // reapplied whenever the render context is (re)created.
  std::optional<int> resource_cache_limit_;

  bool is_initialized_ = false;
};
}  // namespace Skwasm

#endif  // FLUTTER_SKWASM_SURFACE_H_
