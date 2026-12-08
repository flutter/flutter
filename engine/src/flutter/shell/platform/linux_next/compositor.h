// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_NEXT_COMPOSITOR_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_NEXT_COMPOSITOR_H_

#include <map>
#include <memory>
#include <mutex>
#include <vector>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/linux_next/egl_manager.h"
#include "flutter/shell/platform/linux_next/gpu_device.h"
#include "flutter/shell/platform/linux_next/render_buffer.h"
#include "flutter/shell/platform/linux_next/wayland/wayland_display.h"

namespace flutter {

class FlutterLinuxView;

// Implements Flutter's compositor. Flutter renders with OpenGL ES into
// buffers provided by the compositor, which are then shown in the view they
// were rendered for.
//
// Backing stores are created, collected and presented on the raster thread.
class Compositor {
 public:
  // |gpu|, |egl| and |display| must outlive the compositor. |egl| must render
  // on |gpu|.
  Compositor(GpuDevice* gpu, EGLManager* egl, WaylandDisplay* display);
  ~Compositor();

  // Registers |view| to have frames for |view_id| presented to it. Called on
  // the platform thread.
  void AddView(FlutterViewId view_id, FlutterLinuxView* view);

  // Stops presenting frames to the view with |view_id|. Once this returns
  // the view is no longer used. Called on the platform thread.
  void RemoveView(FlutterViewId view_id);

  // Fills in |compositor| to have the engine use this object.
  void GetFlutterCompositor(FlutterCompositor* compositor);

  // |FlutterCompositor.create_backing_store_callback|
  bool CreateBackingStore(const FlutterBackingStoreConfig& config,
                          FlutterBackingStore* result);

  // |FlutterCompositor.collect_backing_store_callback|
  bool CollectBackingStore(const FlutterBackingStore* store);

  // |FlutterCompositor.present_view_callback|
  bool Present(FlutterViewId view_id,
               const FlutterLayer** layers,
               size_t layers_count);

 private:
  // A buffer that can be used as a backing store.
  struct PoolBuffer {
    std::unique_ptr<RenderBuffer> buffer;

    // True while Flutter is using the buffer as a backing store.
    bool in_use = false;
  };

  // Returns a buffer of the given size from the pool for |view_id|,
  // allocating one if necessary. Returns nullptr, dropping the frame, if a
  // buffer can't be allocated or the display server is holding on to all of
  // them.
  PoolBuffer* GetBuffer(FlutterViewId view_id, int width, int height);

  // Allocates a new buffer of the given size.
  std::unique_ptr<RenderBuffer> AllocateBuffer(int width, int height);

  // Returns a free buffer of the given size from |pool|, or nullptr.
  static PoolBuffer* FindFreeBuffer(
      std::vector<std::unique_ptr<PoolBuffer>>& pool,
      int width,
      int height);

  // Frees the buffers of views that have been removed, once the engine has
  // finished with them.
  void RemoveUnusedPools();

  // Processes buffer release events from the display server.
  void DispatchBufferEvents();

  // Waits for a buffer release event, up to |timeout_ms|. Returns false if
  // the wait timed out or failed.
  bool WaitForBufferEvents(int timeout_ms);

  GpuDevice* gpu_;
  EGLManager* egl_;
  WaylandDisplay* display_;

  // Events for buffers are on a separate queue so they can be processed on
  // the raster thread independently of the platform thread.
  wl_event_queue* queue_ = nullptr;
  wl_shm* shm_wrapper_ = nullptr;
  zwp_linux_dmabuf_v1* dmabuf_wrapper_ = nullptr;

  // True if buffers are shared as dmabufs. Only accessed on the raster thread
  // once set.
  bool use_dmabuf_ = false;

  // True once a dmabuf has been allocated, after which there is no fallback
  // to shared memory.
  bool dmabuf_allocated_ = false;

  // Buffers for each view. Only accessed on the raster thread.
  std::map<FlutterViewId, std::vector<std::unique_ptr<PoolBuffer>>> pools_;

  // Held while presenting, so views aren't removed while frames are being
  // presented to them.
  std::mutex views_mutex_;
  std::map<FlutterViewId, FlutterLinuxView*> views_;

  FML_DISALLOW_COPY_AND_ASSIGN(Compositor);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_NEXT_COMPOSITOR_H_
