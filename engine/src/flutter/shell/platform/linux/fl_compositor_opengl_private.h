// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_FL_COMPOSITOR_OPENGL_PRIVATE_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_FL_COMPOSITOR_OPENGL_PRIVATE_H_

#include <epoxy/gl.h>

#include "flutter/shell/platform/linux/fl_compositor_opengl.h"
#include "flutter/shell/platform/linux/fl_task_runner.h"

#if FLUTTER_LINUX_GTK4
constexpr guint kGtk4DmabufSnapshotCount = 3;

enum class Gtk4DmabufSnapshotState {
  kAvailable,
  kPublished,
  kInUse,
};

struct Gtk4DmabufSnapshot {
  FlFramebuffer* framebuffer;
  Gtk4DmabufSnapshotState state;
};
#endif

struct _FlCompositorOpenGL {
  FlCompositor parent_instance;
  FlTaskRunner* task_runner;
  gboolean shareable;
  gboolean can_blit;
  gboolean can_fence;
  FlOpenGLManager* opengl_manager;
  FlFramebuffer* framebuffer;
  uint8_t* pixels;
  size_t pixels_length;
  gboolean pixels_are_bgra;
  bool blocking_main_thread;
  bool had_first_frame;

#if FLUTTER_LINUX_GTK4
  // Published EGL image storage must not be overwritten while GDK retains it.
  gboolean framebuffer_published;
  // Only GTK-bound frames have the synchronization required for acquisition.
  gboolean frame_for_subsurface;
  Gtk4DmabufSnapshot dmabuf_snapshots[kGtk4DmabufSnapshotCount];
  // Fence for a shareable framebuffer handed to GDK through a different GL
  // context. DMA-BUF textures have their own native fence.
  EGLDisplay native_texture_sync_display;
  EGLSyncKHR native_texture_sync;
  gboolean native_texture_sync_can_wait;
  gint dmabuf_published_snapshot;
  gboolean dmabuf_path_logged;
  gboolean dmabuf_capabilities_logged;
  gboolean dmabuf_fallback_logged;
  gboolean dmabuf_disabled;
  gboolean dmabuf_frame_failed;
  gboolean dmabuf_sync_warning_logged;
  gboolean dmabuf_snapshot_exhaustion_logged;
  int dmabuf_sync_fd;
#endif

  GLuint program;
  GLint offset_location;
  GLint scale_location;
  GLuint vertex_buffer;
  GMutex frame_mutex;
};

FlCompositorOpenGL* fl_compositor_opengl_new(FlTaskRunner* task_runner,
                                             FlOpenGLManager* opengl_manager,
                                             gboolean shareable);

inline void fl_compositor_opengl_blit_layer(const FlutterLayer* layer,
                                            GLint height) {
  // Flutter layer offsets have the origin at the top-left, OpenGL has
  // the origin at the bottom-left.
  GLint x0 = layer->offset.x;
  GLint y0 = height - (layer->offset.y + layer->size.height);
  GLint layer_width = layer->size.width;
  GLint layer_height = layer->size.height;
  glBlitFramebuffer(0, 0, layer_width, layer_height, x0, y0, x0 + layer_width,
                    y0 + layer_height, GL_COLOR_BUFFER_BIT, GL_NEAREST);
}

inline void fl_compositor_opengl_composite_layer(FlCompositorOpenGL* self,
                                                 FlFramebuffer* framebuffer,
                                                 double x,
                                                 double y,
                                                 int width,
                                                 int height) {
  double scale_x =
      static_cast<double>(fl_framebuffer_get_width(framebuffer)) / width;
  double scale_y =
      static_cast<double>(fl_framebuffer_get_height(framebuffer)) / height;
  glUniform2f(self->offset_location, (2 * x / width) + scale_x - 1.0,
              1.0 - (2 * y / height) - scale_y);
  glUniform2f(self->scale_location, scale_x, scale_y);

  GLuint texture_id = fl_framebuffer_get_texture_id(framebuffer);
  glBindTexture(GL_TEXTURE_2D, texture_id);

  glDrawArrays(GL_TRIANGLES, 0, 6);
}

gboolean fl_compositor_opengl_ensure_pixel_buffer(FlCompositorOpenGL* self,
                                                  size_t width,
                                                  size_t height);

#if FLUTTER_LINUX_GTK4
gboolean fl_compositor_opengl_gtk4_wait_for_texture(FlCompositorOpenGL* self);
GdkTexture* fl_compositor_opengl_acquire_texture(FlCompositor* compositor,
                                                 FlGdkSurface* surface,
                                                 GdkGLContext* context,
                                                 size_t width,
                                                 size_t height,
                                                 gboolean wait_for_frame);
void fl_compositor_opengl_gtk4_finish_present(FlCompositorOpenGL* self,
                                              GLint format,
                                              size_t width,
                                              size_t height);
void fl_compositor_opengl_gtk4_reset_frame_failure(FlCompositorOpenGL* self);
void fl_compositor_opengl_gtk4_init(FlCompositorOpenGL* self);
void fl_compositor_opengl_gtk4_dispose(FlCompositorOpenGL* self);
#endif

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_FL_COMPOSITOR_OPENGL_PRIVATE_H_
