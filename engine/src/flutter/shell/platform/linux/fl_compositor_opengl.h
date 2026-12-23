// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_FL_COMPOSITOR_OPENGL_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_FL_COMPOSITOR_OPENGL_H_

#include <gtk/gtk.h>

#include "flutter/shell/platform/embedder/embedder.h"
#include "flutter/shell/platform/linux/fl_framebuffer.h"
#include "flutter/shell/platform/linux/fl_opengl_manager.h"

G_BEGIN_DECLS

G_DECLARE_FINAL_TYPE(FlCompositorOpenGL,
                     fl_compositor_opengl,
                     FL,
                     COMPOSITOR_OPENGL,
                     GObject)

/**
 * FlCompositorOpenGL:
 *
 * #FlCompositorOpenGL is a class that implements compositing using OpenGL.
 *
 * Layers are composited into the OpenGL framebuffer bound to the current
 * OpenGL context. The caller is responsible for binding the target framebuffer
 * and for reading the composited frame back if required.
 */

/**
 * fl_compositor_opengl_new:
 * @opengl_manager: an #FlOpenGLManager
 *
 * Creates a new OpenGL compositor.
 *
 * Returns: a new #FlCompositorOpenGL.
 */
FlCompositorOpenGL* fl_compositor_opengl_new(FlOpenGLManager* opengl_manager);

/**
 * fl_compositor_opengl_get_opengl_manager:
 * @compositor: an #FlCompositorOpenGL.
 *
 * Gets the OpenGL manager the frames are composited with.
 *
 * Returns: an #FlOpenGLManager.
 */
FlOpenGLManager* fl_compositor_opengl_get_opengl_manager(
    FlCompositorOpenGL* compositor);

/**
 * fl_compositor_opengl_can_fence:
 * @compositor: an #FlCompositorOpenGL.
 *
 * Checks whether fences can be used to synchronize a composited frame with the
 * context that presents it. Callers have to fall back to waiting for the
 * rendering to complete, e.g. with glFinish(), when this returns %FALSE.
 *
 * Returns: %TRUE if fences are available.
 */
gboolean fl_compositor_opengl_can_fence(FlCompositorOpenGL* compositor);

/**
 * fl_compositor_opengl_composite_layers:
 * @compositor: an #FlCompositorOpenGL.
 * @layers: layers to be composited.
 * @layers_count: number of layers.
 *
 * Composite @layers into the OpenGL framebuffer bound to the current OpenGL
 * context. The caller is responsible for making a context current that shares
 * resources with the engine's render context, and for binding the target
 * framebuffer before calling this function. Must be called on the raster
 * thread.
 */
void fl_compositor_opengl_composite_layers(FlCompositorOpenGL* compositor,
                                           const FlutterLayer** layers,
                                           size_t layers_count);

/**
 * fl_compositor_opengl_get_frame_format:
 * @layers: layers the frame is composited from.
 * @layers_count: number of layers.
 *
 * Gets the texture format to composite @layers into. This matches the format
 * the engine rendered them with, so the composited frame can be read back
 * correctly. Compositing into a mismatched format produces an empty frame.
 *
 * Returns: a texture format, e.g. GL_RGBA or GL_BGRA_EXT.
 */
GLint fl_compositor_opengl_get_frame_format(const FlutterLayer** layers,
                                            size_t layers_count);

G_END_DECLS

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_FL_COMPOSITOR_OPENGL_H_
