// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility_private.h"

void fl_view_gtk4_accessibility_init_backend(FlViewGtk4Accessibility* self) {}

void fl_view_gtk4_accessibility_dispose_backend(FlViewGtk4Accessibility* self) {
}

void fl_view_gtk4_accessibility_update_backend(
    FlViewGtk4Accessibility* self,
    const FlutterSemanticsUpdate2* update) {
  fl_view_gtk4_accessibility_update_accessible_name(self);
  fl_view_gtk4_accessibility_update_accessible_tree(self);
}

void fl_view_gtk4_accessibility_update_accessible_tree(
    FlViewGtk4Accessibility* self) {
  g_return_if_fail(self != nullptr);

  fl_view_gtk4_accessibility_parent_render_area(self);
}

gboolean fl_view_gtk4_accessibility_native_tree_is_enabled_for_testing() {
  return FALSE;
}

GtkAccessible* fl_view_gtk4_accessibility_ref_native_root_for_testing(
    FlViewGtk4Accessibility* self) {
  g_return_val_if_fail(self != nullptr, nullptr);
  return nullptr;
}

GtkAccessible* fl_view_gtk4_accessibility_ref_first_native_child_for_testing(
    GtkAccessible* accessible) {
  return nullptr;
}

GtkAccessible* fl_view_gtk4_accessibility_ref_next_native_sibling_for_testing(
    GtkAccessible* accessible) {
  return nullptr;
}

gboolean fl_view_gtk4_accessibility_get_native_bounds_for_testing(
    GtkAccessible* accessible,
    int* x,
    int* y,
    int* width,
    int* height) {
  return FALSE;
}

GBytes* fl_view_gtk4_accessibility_ref_native_text_for_testing(
    GtkAccessible* accessible) {
  return nullptr;
}
