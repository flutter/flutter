// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_view_private.h"

#include <gdk/gdkwayland.h>

#include "flutter/shell/platform/linux/fl_engine_private.h"
#include "flutter/shell/platform/linux/fl_socket_accessible.h"
#include "flutter/shell/platform/linux/fl_view_renderer_opengl.h"
#include "flutter/shell/platform/linux/fl_view_renderer_software.h"
#include "flutter/shell/platform/linux/fl_view_renderer_subsurface.h"

static void size_allocate_cb(FlView* self) {
  fl_view_update_geometry(self);
}

void fl_view_platform_dispose_gestures(FlView* self) {
  g_clear_object(&self->zoom_gesture);
  g_clear_object(&self->rotate_gesture);
}

void fl_view_platform_dispose(FlView* self) {
  g_clear_object(&self->view_accessible);
}

void fl_view_platform_class_init(GtkWidgetClass* widget_class) {
  fl_view_input_gtk3_class_init(widget_class);
  gtk_widget_class_set_accessible_type(widget_class,
                                       fl_socket_accessible_get_type());
}

void fl_view_platform_setup(FlView* self) {
  self->view_accessible = fl_view_accessible_new(self->engine, self->view_id);
  fl_socket_accessible_embed(
      FL_SOCKET_ACCESSIBLE(gtk_widget_get_accessible(GTK_WIDGET(self))),
      ATK_PLUG(self->view_accessible));
}

void fl_view_gtk3_setup_renderer(FlView* self) {
  switch (fl_engine_get_renderer_type(self->engine)) {
    case kSoftware:
      self->renderer = FL_VIEW_RENDERER(
          fl_view_renderer_software_new(self->engine, self->sized_to_content));
      break;
    case kOpenGL:
    default:
      if (GDK_IS_WAYLAND_DISPLAY(gtk_widget_get_display(GTK_WIDGET(self)))) {
        self->renderer = FL_VIEW_RENDERER(fl_view_renderer_subsurface_new(
            self->engine, self->sized_to_content));
      } else {
        self->renderer = FL_VIEW_RENDERER(
            fl_view_renderer_opengl_new(self->engine, self->sized_to_content));
      }
      break;
  }
  g_object_ref_sink(self->renderer);
  self->render_area = GTK_WIDGET(self->renderer);
  gtk_widget_set_hexpand(self->render_area, TRUE);
  gtk_widget_set_vexpand(self->render_area, TRUE);
  fl_view_renderer_set_background_color(self->renderer, self->background_color);
  gtk_container_add(GTK_CONTAINER(self->event_box), self->render_area);
  gtk_widget_show(self->render_area);
  g_signal_connect_swapped(self->renderer, "realize",
                           G_CALLBACK(fl_view_render_area_realized), self);
  g_signal_connect_swapped(self->renderer, "size-allocate",
                           G_CALLBACK(size_allocate_cb), self);
  g_signal_connect_swapped(self->renderer, "first-frame",
                           G_CALLBACK(fl_view_emit_first_frame), self);
}

void fl_view_platform_init(FlView* self) {
  fl_view_input_gtk3_setup(self);
}

void fl_view_platform_update_semantics(FlView* self,
                                       const FlutterSemanticsUpdate2* update) {
  fl_view_accessible_handle_update_semantics(self->view_accessible, update);
}

void fl_view_platform_set_background_color(FlView* self, const GdkRGBA* color) {
  fl_view_renderer_set_background_color(self->renderer, color);
}

FlViewAccessible* fl_view_get_accessible(FlView* self) {
  g_return_val_if_fail(FL_IS_VIEW(self), nullptr);
  return self->view_accessible;
}
