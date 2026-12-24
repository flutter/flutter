// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_FL_OPENGL_MANAGER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_FL_OPENGL_MANAGER_H_

// Avoid pulling in X11 headers (via <epoxy/egl.h>), which define `None` and
// `Bool` as macros that collide with googletest in transitively-including test
// translation units. EGLDisplay/EGLContext are platform-independent handles.
#define EGL_NO_X11
#include <epoxy/egl.h>
#include <glib-object.h>

#include "flutter/shell/platform/linux/fl_compositor_opengl_shader.h"

G_BEGIN_DECLS

G_DECLARE_FINAL_TYPE(FlOpenGLManager,
                     fl_opengl_manager,
                     FL,
                     OPENGL_MANAGER,
                     GObject)

/**
 * fl_opengl_manager_new:
 *
 * Creates an object that allows Flutter to render by OpenGL ES.
 *
 * Returns: a new #FlOpenGLManager.
 */
FlOpenGLManager* fl_opengl_manager_new();

/**
 * fl_opengl_manager_make_current:
 * @manager: an #FlOpenGLManager.
 *
 * Makes the rendering context current.
 *
 * Returns: %TRUE if the context made current.
 */
gboolean fl_opengl_manager_make_current(FlOpenGLManager* manager);

/**
 * fl_opengl_manager_make_resource_current:
 * @manager: an #FlOpenGLManager.
 *
 * Makes the resource rendering context current.
 *
 * Returns: %TRUE if the context made current.
 */
gboolean fl_opengl_manager_make_resource_current(FlOpenGLManager* manager);

/**
 * fl_opengl_manager_clear_current:
 * @manager: an #FlOpenGLManager.
 *
 * Clears the current rendering context.
 *
 * Returns: %TRUE if the context cleared.
 */
gboolean fl_opengl_manager_clear_current(FlOpenGLManager* manager);

/**
 * fl_opengl_manager_get_display:
 * @manager: an #FlOpenGLManager.
 *
 * Gets the EGL display the engine renders to. This can be used to create
 * additional EGL contexts that share resources with the engine.
 *
 * Returns: an %EGLDisplay.
 */
EGLDisplay fl_opengl_manager_get_display(FlOpenGLManager* manager);

/**
 * fl_opengl_manager_get_context:
 * @manager: an #FlOpenGLManager.
 *
 * Gets the EGL context the engine renders with. This can be used as a share
 * context when creating additional EGL contexts so they can access textures
 * rendered by the engine directly (without using EGLImage).
 *
 * Returns: an %EGLContext.
 */
EGLContext fl_opengl_manager_get_context(FlOpenGLManager* manager);

/**
 * fl_opengl_manager_get_compositor_shader:
 * @manager: an #FlOpenGLManager.
 *
 * Gets the shader used to composite frames. The shader is created the first
 * time this is called, which must be on the raster thread with a context that
 * shares resources with the engine's render context current.
 *
 * Returns: (transfer none): an #FlCompositorOpenGLShader.
 */
FlCompositorOpenGLShader* fl_opengl_manager_get_compositor_shader(
    FlOpenGLManager* manager);

/**
 * fl_opengl_manager_can_blit:
 * @manager: an #FlOpenGLManager.
 *
 * Checks whether glBlitFramebuffer can be used on the currently current OpenGL
 * context. glBlitFramebuffer is a GLES3 / OpenGL 3.0 function that may be
 * missing or broken on some drivers, so callers should fall back to shader
 * compositing when this returns %FALSE. Requires an OpenGL context to be
 * current.
 *
 * Returns: %TRUE if glBlitFramebuffer is available.
 */
gboolean fl_opengl_manager_can_blit(FlOpenGLManager* manager);

/**
 * fl_opengl_manager_can_fence:
 * @manager: an #FlOpenGLManager.
 *
 * Checks whether fences can be used to synchronize rendering between OpenGL
 * contexts. Fences are an extension that may be missing on some drivers, so
 * callers should fall back to waiting for the rendering to complete, e.g. with
 * glFinish(), when this returns %FALSE.
 *
 * Returns: %TRUE if fences are available.
 */
gboolean fl_opengl_manager_can_fence(FlOpenGLManager* manager);

/**
 * fl_opengl_manager_can_wait_sync:
 * @manager: an #FlOpenGLManager.
 *
 * Checks whether a fence can be waited for by the GPU, i.e. without blocking
 * the thread doing the waiting. This is an extension that may be missing on
 * some drivers, so callers should fall back to blocking when this returns
 * %FALSE.
 *
 * Returns: %TRUE if fences can be waited for without blocking.
 */
gboolean fl_opengl_manager_can_wait_sync(FlOpenGLManager* manager);

G_END_DECLS

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_FL_OPENGL_MANAGER_H_
