// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility_private.h"

#include "flutter/shell/platform/linux/fl_gtk4_runtime_api.h"
#include "flutter/shell/platform/linux/fl_view_private.h"

static const gchar* fl_view_gtk4_accessibility_get_root_label(
    FlViewGtk4Accessibility* self) {
  if (self->semantics_store == nullptr) {
    return nullptr;
  }

  const FlAccessibilitySemanticsNode* root =
      fl_accessibility_semantics_store_lookup_node(self->semantics_store, 0);
  if (root == nullptr || root->label == nullptr || root->label[0] == '\0') {
    return nullptr;
  }
  return root->label;
}

FlViewGtk4Accessibility* fl_view_gtk4_accessibility_new(FlView* view,
                                                        FlutterViewId view_id) {
  FlViewGtk4Accessibility* self = g_new0(FlViewGtk4Accessibility, 1);
  self->view = view;
  self->view_id = view_id;
  self->semantics_store = fl_accessibility_semantics_store_new(view_id);
  fl_view_gtk4_accessibility_init_backend(self);
  return self;
}

void fl_view_gtk4_accessibility_dispose(FlViewGtk4Accessibility* self) {
  if (self == nullptr) {
    return;
  }

  fl_view_gtk4_accessibility_dispose_backend(self);
  g_clear_object(&self->semantics_store);
  g_free(self);
}

void fl_view_gtk4_accessibility_handle_update(
    FlViewGtk4Accessibility* self,
    const FlutterSemanticsUpdate2* update) {
  g_return_if_fail(self != nullptr);
  g_return_if_fail(update != nullptr);

  if (self->semantics_store == nullptr || update->view_id != self->view_id) {
    return;
  }

  fl_accessibility_semantics_store_handle_update(self->semantics_store, update);
  fl_view_gtk4_accessibility_update_backend(self, update);
}

void fl_view_gtk4_accessibility_update_accessible_name(
    FlViewGtk4Accessibility* self) {
  g_return_if_fail(self != nullptr);

  const gchar* label = fl_view_gtk4_accessibility_get_root_label(self);
  if (label == nullptr) {
    gtk_accessible_reset_property(GTK_ACCESSIBLE(self->view),
                                  GTK_ACCESSIBLE_PROPERTY_LABEL);
    return;
  }
  GtkAccessibleProperty property = GTK_ACCESSIBLE_PROPERTY_LABEL;
  GtkAccessibleProperty properties[] = {property};
  GValue value = G_VALUE_INIT;
  gtk_accessible_property_init_value(property, &value);
  g_value_set_string(&value, label);
  gtk_accessible_update_property_value(GTK_ACCESSIBLE(self->view), 1,
                                       properties, &value);
  g_value_unset(&value);
}

void fl_view_gtk4_accessibility_send_announcement(FlViewGtk4Accessibility* self,
                                                  const char* message,
                                                  gboolean assertive) {
  g_return_if_fail(self != nullptr);

  fl_gtk_runtime_accessible_announce(GTK_ACCESSIBLE(self->view), message,
                                     assertive ? 1 : 0);
}

void fl_view_gtk4_accessibility_parent_render_area(
    FlViewGtk4Accessibility* self) {
  fl_gtk_runtime_accessible_set_accessible_parent(
      GTK_ACCESSIBLE(self->view->render_area), GTK_ACCESSIBLE(self->view),
      nullptr);
}
