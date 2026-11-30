// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_FL_VIEW_PRIVATE_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_FL_VIEW_PRIVATE_H_

#include "flutter/shell/platform/linux/fl_compositor.h"
#include "flutter/shell/platform/linux/fl_pointer_manager.h"
#include "flutter/shell/platform/linux/fl_scrolling_manager.h"
#include "flutter/shell/platform/linux/fl_touch_manager.h"
#include "flutter/shell/platform/linux/fl_window_state_monitor.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_engine.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_view.h"
#if FLUTTER_LINUX_GTK4
#include "flutter/shell/platform/linux/fl_subsurface_egl.h"
#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility.h"
#endif
#if !FLUTTER_LINUX_GTK4
#include "flutter/shell/platform/linux/fl_view_accessible.h"
#include "flutter/shell/platform/linux/fl_view_renderer.h"
#endif

G_BEGIN_DECLS

struct _FlView {
  GtkBox parent_instance;

  GtkWidget* event_box;
  GtkGesture* zoom_gesture;
  GtkGesture* rotate_gesture;
  GtkWidget* render_area;
  GdkGLContext* render_context;
  FlEngine* engine;
  FlCompositor* compositor;
  FlutterViewId view_id;
  GdkRGBA* background_color;
  gboolean have_first_frame;
  gboolean needs_frame_after_realize;
#if FLUTTER_LINUX_GTK4
  GdkSurface* scale_surface;
  gulong scale_changed_id;
  gulong enter_monitor_id;
  gulong leave_monitor_id;
#endif
  FlWindowStateMonitor* window_state_monitor;
  FlScrollingManager* scrolling_manager;
  FlPointerManager* pointer_manager;
  FlTouchManager* touch_manager;
#if !FLUTTER_LINUX_GTK4
  // GTK3 retains the upstream renderer-owned OpenGL frame lifecycle.
  FlViewRenderer* renderer;
  FlViewAccessible* view_accessible;
#endif
  guint cursor_changed_cb_id;
  guint on_pre_engine_restart_cb_id;
  guint update_semantics_cb_id;
  gboolean sized_to_content;
#if FLUTTER_LINUX_GTK4
  gboolean native_texture_ready;
  guint native_texture_retry_source_id;
  FlViewGtk4Accessibility* accessibility_backend;
  // Fixed at construction. A requested presenter can become ready after resize.
  gboolean subsurface_requested;
  GMutex subsurface_mutex;
  FlSubsurfaceEGL* subsurface_egl;
  FlSubsurface* subsurface;  // GTK thread only.
  // Last GTK allocation in logical pixels and its integral buffer scale.
  int subsurface_width;
  int subsurface_height;
  int subsurface_scale;
#endif
  GCancellable* cancellable;
};

void fl_view_update_geometry(FlView* view);
void fl_view_update_geometry_with_size(FlView* view,
                                       int width,
                                       int height,
                                       bool update_content_scale = false);
void fl_view_render_area_realized(FlView* view);
void fl_view_emit_first_frame(FlView* view);

// Toolkit-specific lifecycle hooks are supplied by the selected source set.
void fl_view_platform_class_init(GtkWidgetClass* widget_class);
void fl_view_platform_init(FlView* view);
void fl_view_platform_setup(FlView* view);
void fl_view_platform_dispose_gestures(FlView* view);
void fl_view_platform_dispose(FlView* view);
void fl_view_platform_update_semantics(FlView* view,
                                       const FlutterSemanticsUpdate2* update);
void fl_view_platform_set_background_color(FlView* view, const GdkRGBA* color);

#if !FLUTTER_LINUX_GTK4
/**
 * fl_view_get_accessible:
 * @view: an #FlView.
 *
 * Get the accessible object for this view.
 *
 * Returns: an #FlViewAccessible.
 */
FlViewAccessible* fl_view_get_accessible(FlView* view);
void fl_view_gtk3_setup_renderer(FlView* view);
void fl_view_input_gtk3_class_init(GtkWidgetClass* widget_class);
void fl_view_input_gtk3_setup(FlView* view);
#else
void fl_view_render_area_unrealized(FlView* view);
GtkWidget* fl_view_gtk4_get_toplevel_window(FlView* view);
void fl_view_gtk4_set_cursor(FlView* view, const gchar* cursor_name);
gboolean fl_view_gtk4_legacy_event_cb(FlView* view, GdkEvent* event);
void fl_view_gtk4_update_accessible_name(FlView* view);
void fl_view_gtk4_update_accessible_tree(FlView* view);
void fl_view_gtk4_clear_subsurface(FlView* view);
void fl_view_gtk4_resize_subsurface(FlView* view, int width, int height);
void fl_view_gtk4_setup_rendering(FlView* view);
void fl_view_gtk4_cancel_native_texture_retry(FlView* view);
void fl_view_gtk4_present_layers(FlView* view,
                                 const FlutterLayer** layers,
                                 size_t layers_count);
#endif

G_END_DECLS

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_FL_VIEW_PRIVATE_H_
