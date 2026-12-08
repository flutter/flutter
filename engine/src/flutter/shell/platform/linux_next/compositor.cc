// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux_next/compositor.h"

#include <poll.h>

#include <algorithm>
#include <chrono>
#include <cstdio>
#include <mutex>

#include "flutter/fml/eintr_wrapper.h"
#include "flutter/fml/logging.h"
#include "flutter/shell/platform/linux_next/flutter_linux_view.h"
#include "flutter/shell/platform/linux_next/wayland/dmabuf_buffer.h"
#include "flutter/shell/platform/linux_next/wayland/shm_buffer.h"

namespace flutter {

namespace {

// The number of buffers each view can have. Three allows one to be shown,
// one to be queued in the compositor and one to be drawn into.
constexpr size_t kMaxPoolSize = 3;

// How long to wait for the compositor to release a buffer before dropping a
// frame.
constexpr int kBufferWaitTimeoutMs = 100;

// Makes the render context current for the lifetime of this object, if it
// isn't already.
class ScopedRenderContext {
 public:
  explicit ScopedRenderContext(EGLManager* egl)
      : egl_(egl),
        made_current_(!egl->IsRenderContextCurrent() &&
                      egl->MakeRenderContextCurrent()) {}
  ~ScopedRenderContext() {
    if (made_current_) {
      egl_->ClearCurrent();
    }
  }

  bool is_current() const { return egl_->IsRenderContextCurrent(); }

 private:
  EGLManager* egl_;
  bool made_current_;
};

// Warns once, as copying frames is a notable reduction in performance.
void WarnShmFallback(const char* reason) {
  static std::once_flag once;
  std::call_once(once, [reason]() {
    fprintf(stderr,
            "Flutter: linux_dmabuf is not available (%s), falling back to "
            "wl_shm. Frames will be copied from the GPU, which reduces "
            "performance.\n",
            reason);
  });
}

}  // namespace

Compositor::Compositor(GpuDevice* gpu, EGLManager* egl, WaylandDisplay* display)
    : gpu_(gpu), egl_(egl), display_(display) {
  queue_ = wl_display_create_queue(display_->display());
  shm_wrapper_ = static_cast<wl_shm*>(wl_proxy_create_wrapper(display_->shm()));
  wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(shm_wrapper_), queue_);

  const char* unsupported_reason = nullptr;
  if (display_->dmabuf() == nullptr) {
    unsupported_reason = "the Wayland compositor does not support it";
  } else if (!gpu_->supports_dmabuf_import()) {
    unsupported_reason = "EGL does not support EGL_EXT_image_dma_buf_import";
  } else if (display_->GetModifiers(DmabufBuffer::kFormat).empty()) {
    unsupported_reason = "the Wayland compositor does not support ARGB8888";
  }
  if (unsupported_reason != nullptr) {
    WarnShmFallback(unsupported_reason);
    return;
  }

  use_dmabuf_ = true;
  dmabuf_wrapper_ = static_cast<zwp_linux_dmabuf_v1*>(
      wl_proxy_create_wrapper(display_->dmabuf()));
  wl_proxy_set_queue(reinterpret_cast<wl_proxy*>(dmabuf_wrapper_), queue_);
}

Compositor::~Compositor() {
  // The engine has shut down, so the raster thread is no longer using the
  // render context and it can be used to free the buffers.
  bool made_current = egl_ != nullptr && egl_->MakeRenderContextCurrent();
  pools_.clear();
  if (made_current) {
    egl_->ClearCurrent();
  }

  if (dmabuf_wrapper_ != nullptr) {
    wl_proxy_wrapper_destroy(dmabuf_wrapper_);
  }
  wl_proxy_wrapper_destroy(shm_wrapper_);
  wl_event_queue_destroy(queue_);
}

void Compositor::AddView(FlutterViewId view_id, FlutterLinuxView* view) {
  std::scoped_lock lock(views_mutex_);
  views_[view_id] = view;
}

void Compositor::RemoveView(FlutterViewId view_id) {
  // Holding the lock waits for any frame being presented to the view.
  std::scoped_lock lock(views_mutex_);
  views_.erase(view_id);
}

void Compositor::GetFlutterCompositor(FlutterCompositor* compositor) {
  *compositor = {};
  compositor->struct_size = sizeof(FlutterCompositor);
  compositor->user_data = this;
  compositor->create_backing_store_callback =
      [](const FlutterBackingStoreConfig* config,
         FlutterBackingStore* backing_store_out, void* user_data) {
        return static_cast<Compositor*>(user_data)->CreateBackingStore(
            *config, backing_store_out);
      };
  compositor->collect_backing_store_callback =
      [](const FlutterBackingStore* backing_store, void* user_data) {
        return static_cast<Compositor*>(user_data)->CollectBackingStore(
            backing_store);
      };
  compositor->present_view_callback = [](const FlutterPresentViewInfo* info) {
    return static_cast<Compositor*>(info->user_data)
        ->Present(info->view_id, info->layers, info->layers_count);
  };
}

bool Compositor::CreateBackingStore(const FlutterBackingStoreConfig& config,
                                    FlutterBackingStore* result) {
  int width = static_cast<int>(config.size.width);
  int height = static_cast<int>(config.size.height);
  if (width <= 0 || height <= 0) {
    return false;
  }

  ScopedRenderContext context(egl_);
  if (!context.is_current()) {
    return false;
  }
  PoolBuffer* pool_buffer = GetBuffer(config.view_id, width, height);
  if (pool_buffer == nullptr) {
    return false;
  }
  pool_buffer->in_use = true;

  result->user_data = pool_buffer;
  result->type = kFlutterBackingStoreTypeOpenGL;
  result->open_gl.type = kFlutterOpenGLTargetTypeFramebuffer;
  result->open_gl.framebuffer.target = RenderBuffer::kGLFormat;
  result->open_gl.framebuffer.name = pool_buffer->buffer->framebuffer();
  result->open_gl.framebuffer.user_data = nullptr;
  result->open_gl.framebuffer.destruction_callback = [](void* user_data) {};
  return true;
}

bool Compositor::CollectBackingStore(const FlutterBackingStore* store) {
  // The buffer stays in the pool for reuse once the compositor releases it.
  static_cast<PoolBuffer*>(store->user_data)->in_use = false;
  return true;
}

bool Compositor::Present(FlutterViewId view_id,
                         const FlutterLayer** layers,
                         size_t layers_count) {
  if (layers_count == 0) {
    return true;
  }
  // Without platform views, frames are a single backing store layer, which
  // is shown in the window's surface.
  if (layers[0]->type != kFlutterLayerContentTypeBackingStore) {
    FML_LOG(ERROR) << "The bottom layer must be a backing store";
    return false;
  }

  std::scoped_lock lock(views_mutex_);
  auto it = views_.find(view_id);
  if (it == views_.end()) {
    // The view has been removed.
    return true;
  }

  ScopedRenderContext context(egl_);
  if (!context.is_current()) {
    return false;
  }
  RenderBuffer* buffer =
      static_cast<PoolBuffer*>(layers[0]->backing_store->user_data)
          ->buffer.get();
  if (!buffer->PrepareToPresent()) {
    return false;
  }
  // Submit the rendering commands. The compositor waits for them to complete
  // using the implicit fences on the dmabufs.
  glFlush();
  buffer->set_busy(true);
  it->second->PresentBuffer(buffer);
  return true;
}

Compositor::PoolBuffer* Compositor::GetBuffer(FlutterViewId view_id,
                                              int width,
                                              int height) {
  DispatchBufferEvents();
  RemoveUnusedPools();

  std::vector<std::unique_ptr<PoolBuffer>>& pool = pools_[view_id];

  // Drop buffers that are the wrong size once the compositor is done with
  // them, e.g. after the window is resized.
  pool.erase(std::remove_if(pool.begin(), pool.end(),
                            [width, height](const auto& b) {
                              return !b->in_use && !b->buffer->busy() &&
                                     (b->buffer->width() != width ||
                                      b->buffer->height() != height);
                            }),
             pool.end());

  PoolBuffer* pool_buffer = FindFreeBuffer(pool, width, height);
  if (pool_buffer != nullptr) {
    return pool_buffer;
  }

  if (pool.size() >= kMaxPoolSize) {
    // Wait for the compositor to release a buffer.
    auto deadline = std::chrono::steady_clock::now() +
                    std::chrono::milliseconds(kBufferWaitTimeoutMs);
    while (pool_buffer == nullptr) {
      auto remaining = std::chrono::duration_cast<std::chrono::milliseconds>(
          deadline - std::chrono::steady_clock::now());
      if (remaining.count() <= 0 || !WaitForBufferEvents(remaining.count())) {
        break;
      }
      pool_buffer = FindFreeBuffer(pool, width, height);
    }
    if (pool_buffer == nullptr) {
      FML_DLOG(WARNING) << "Dropping frame, the compositor is not releasing "
                           "buffers";
    }
    return pool_buffer;
  }

  std::unique_ptr<RenderBuffer> buffer = AllocateBuffer(width, height);
  if (!buffer) {
    return nullptr;
  }
  auto new_buffer = std::make_unique<PoolBuffer>();
  new_buffer->buffer = std::move(buffer);
  pool.push_back(std::move(new_buffer));
  return pool.back().get();
}

std::unique_ptr<RenderBuffer> Compositor::AllocateBuffer(int width,
                                                         int height) {
  // Impeller needs a depth/stencil attachment, and Skia may use the stencil.
  constexpr bool kDepthStencil = true;
  if (use_dmabuf_) {
    std::unique_ptr<RenderBuffer> buffer = DmabufBuffer::Create(
        gpu_, egl_, display_->display(), queue_, dmabuf_wrapper_,
        display_->GetModifiers(DmabufBuffer::kFormat), width, height,
        kDepthStencil);
    if (buffer) {
      dmabuf_allocated_ = true;
      return buffer;
    }
    // Once dmabufs work, a failure is likely to be temporary (e.g. out of
    // memory), so don't switch to the slower path.
    if (dmabuf_allocated_) {
      return nullptr;
    }
    WarnShmFallback("a buffer could not be allocated");
    use_dmabuf_ = false;
  }
  return ShmBuffer::Create(egl_, shm_wrapper_, width, height, kDepthStencil);
}

Compositor::PoolBuffer* Compositor::FindFreeBuffer(
    std::vector<std::unique_ptr<PoolBuffer>>& pool,
    int width,
    int height) {
  for (auto& b : pool) {
    if (!b->in_use && !b->buffer->busy() && b->buffer->width() == width &&
        b->buffer->height() == height) {
      return b.get();
    }
  }
  return nullptr;
}

void Compositor::RemoveUnusedPools() {
  std::scoped_lock lock(views_mutex_);
  for (auto it = pools_.begin(); it != pools_.end();) {
    bool in_use = std::any_of(it->second.begin(), it->second.end(),
                              [](const auto& b) { return b->in_use; });
    if (views_.count(it->first) == 0 && !in_use) {
      it = pools_.erase(it);
    } else {
      ++it;
    }
  }
}

void Compositor::DispatchBufferEvents() {
  wl_display_dispatch_queue_pending(display_->display(), queue_);
}

bool Compositor::WaitForBufferEvents(int timeout_ms) {
  wl_display* display = display_->display();
  while (wl_display_prepare_read_queue(display, queue_) != 0) {
    if (wl_display_dispatch_queue_pending(display, queue_) < 0) {
      return false;
    }
  }
  wl_display_flush(display);

  pollfd fd = {.fd = wl_display_get_fd(display), .events = POLLIN};
  int result = FML_HANDLE_EINTR(poll(&fd, 1, timeout_ms));
  if (result <= 0) {
    wl_display_cancel_read(display);
    return false;
  }
  if (wl_display_read_events(display) < 0) {
    return false;
  }
  return wl_display_dispatch_queue_pending(display, queue_) >= 0;
}

}  // namespace flutter
