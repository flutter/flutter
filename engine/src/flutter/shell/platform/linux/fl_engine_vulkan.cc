// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_engine_vulkan.h"

#include <gdk/wayland/gdkwayland.h>

#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_gl_texture_vulkan.h"
#include "flutter/shell/platform/linux/fl_gtk4_runtime_api.h"

gboolean fl_engine_vulkan_initialize(FlVulkanManager* manager,
                                     FlutterVulkanRendererConfig* config,
                                     GError** error) {
#ifdef SHELL_ENABLE_VULKAN
  return fl_vulkan_manager_initialize(manager, config, error);
#else
  g_set_error_literal(error, fl_engine_error_quark(), FL_ENGINE_ERROR_FAILED,
                      "Embedder built without Vulkan rendering");
  return FALSE;
#endif
}

gboolean fl_engine_vulkan_probe(FlVulkanManager* manager,
                                FlOpenGLManager* opengl_manager,
                                GError** error) {
#ifdef SHELL_ENABLE_VULKAN
  GdkDisplay* display = gdk_display_get_default();
  if (!GDK_IS_WAYLAND_DISPLAY(display) ||
      g_strcmp0(g_getenv("FLUTTER_GTK4_ENABLE_DMABUF"), "0") == 0 ||
      !fl_gtk_runtime_supports_dmabuf_textures()) {
    g_set_error_literal(error, fl_engine_error_quark(), FL_ENGINE_ERROR_FAILED,
                        "Wayland DMA-BUF presentation unavailable");
    return FALSE;
  }
  const gchar* context_error = fl_gl_texture_check_context(opengl_manager);
  if (context_error != nullptr) {
    g_set_error_literal(error, fl_engine_error_quark(), FL_ENGINE_ERROR_FAILED,
                        context_error);
    return FALSE;
  }
  return fl_vulkan_manager_initialize_auto(manager, display, error);
#else
  g_set_error_literal(error, fl_engine_error_quark(), FL_ENGINE_ERROR_FAILED,
                      "Embedder built without Vulkan rendering");
  return FALSE;
#endif
}
