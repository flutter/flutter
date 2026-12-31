// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_TESTING_MOCK_GTK_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_TESTING_MOCK_GTK_H_

#include "gmock/gmock.h"

#include <atk/atk.h>
#include <gtk/gtk.h>

struct wl_display;
struct wl_surface;

namespace flutter {
namespace testing {

class MockGtk {
 public:
  MockGtk();
  ~MockGtk();

  MOCK_METHOD(GdkKeymap*, gdk_keymap_get_for_display, (GdkDisplay * display));
  MOCK_METHOD(guint,
              gdk_keymap_lookup_key,
              (GdkKeymap * keymap, const GdkKeymapKey* key));
  MOCK_METHOD(int, gdk_display_get_n_monitors, (GdkDisplay * display));
  MOCK_METHOD(GdkMonitor*,
              gdk_display_get_monitor,
              (GdkDisplay * display, int n));
  MOCK_METHOD(void,
              gdk_monitor_get_geometry,
              (GdkMonitor * monitor, GdkRectangle* geometry));
  MOCK_METHOD(int, gdk_monitor_get_refresh_rate, (GdkMonitor * monitor));
  MOCK_METHOD(int, gdk_monitor_get_scale_factor, (GdkMonitor * monitor));
  MOCK_METHOD(GdkWindowState, gdk_window_get_state, (GdkWindow * window));
  MOCK_METHOD(int, gdk_window_get_width, (GdkWindow * window));
  MOCK_METHOD(int, gdk_window_get_height, (GdkWindow * window));
  MOCK_METHOD(void, gtk_window_new, (GtkWindow * window, GtkWindowType type));
  MOCK_METHOD(void,
              gtk_window_set_default_size,
              (GtkWindow * window, gint width, gint height));
  MOCK_METHOD(void,
              gtk_window_set_title,
              (GtkWindow * window, const gchar* title));
  MOCK_METHOD(void,
              gtk_window_set_geometry_hints,
              (GtkWindow * window,
               GtkWidget* widget,
               GdkGeometry* geometry,
               GdkWindowHints geometry_mask));
  MOCK_METHOD(void,
              gtk_window_resize,
              (GtkWindow * window, gint width, gint height));
  MOCK_METHOD(void, gtk_window_maximize, (GtkWindow * window));
  MOCK_METHOD(void, gtk_window_unmaximize, (GtkWindow * window));
  MOCK_METHOD(gboolean, gtk_window_is_maximized, (GtkWindow * window));
  MOCK_METHOD(void, gtk_window_iconify, (GtkWindow * window));
  MOCK_METHOD(void, gtk_window_deiconify, (GtkWindow * window));
  MOCK_METHOD(void, gtk_widget_destroy, (GtkWidget * widget));
  MOCK_METHOD(gboolean,
              gtk_widget_translate_coordinates,
              (GtkWidget * src_widget,
               GtkWidget* dest_widget,
               gint src_x,
               gint src_y,
               gint* dest_x,
               gint* dest_y));
  MOCK_METHOD(GtkWidget*, gtk_widget_get_toplevel, (GtkWidget * widget));
  MOCK_METHOD(GdkDisplay*, gtk_widget_get_display, (GtkWidget * widget));
  MOCK_METHOD(struct wl_display*,
              gdk_wayland_display_get_wl_display,
              (GdkDisplay * display));
  MOCK_METHOD(struct wl_surface*,
              gdk_wayland_window_get_wl_surface,
              (GdkWindow * window));
  MOCK_METHOD(GdkWindow*, gtk_widget_get_window, (GtkWidget * widget));
  MOCK_METHOD(void,
              gtk_im_context_set_client_window,
              (GtkIMContext * context, GdkWindow* window));
  MOCK_METHOD(void,
              gtk_im_context_get_preedit_string,
              (GtkIMContext * context,
               gchar** str,
               PangoAttrList** attrs,
               gint* cursor_pos));
  MOCK_METHOD(gboolean,
              gtk_im_context_filter_keypress,
              (GtkIMContext * context, GdkEventKey* event));
  MOCK_METHOD(gboolean, gtk_im_context_focus_in, (GtkIMContext * context));
  MOCK_METHOD(void, gtk_im_context_focus_out, (GtkIMContext * context));
  MOCK_METHOD(void,
              gtk_im_context_set_cursor_location,
              (GtkIMContext * context, const GdkRectangle* area));
  MOCK_METHOD(
      void,
      gtk_im_context_set_surrounding,
      (GtkIMContext * context, const gchar* text, gint len, gint cursor_index));
  MOCK_METHOD(void,
              atk_object_notify_state_change,
              (AtkObject * accessible, AtkState state, gboolean value));
  MOCK_METHOD(void,
              g_object_set,
              (GObject * object, const gchar* property_name, gint value));
  MOCK_METHOD(gint, gtk_widget_get_scale_factor, (GtkWidget * widget));
  MOCK_METHOD(GdkGLContext*,
              gdk_window_create_gl_context,
              (GdkWindow * window, GError** error));

  GThread* thread;
};

}  // namespace testing
}  // namespace flutter

// Calls original gtk_widget_destroy.
void fl_gtk_widget_destroy(GtkWidget* widget);

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_TESTING_MOCK_GTK_H_
