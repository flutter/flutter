// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_FL_VIEW_GTK4_ACCESSIBILITY_PRIVATE_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_FL_VIEW_GTK4_ACCESSIBILITY_PRIVATE_H_

#include "flutter/shell/platform/linux/fl_view_gtk4_accessibility.h"

typedef struct _FlGtk4AccessibleNode FlGtk4AccessibleNode;

struct _FlViewGtk4Accessibility {
  FlView* view;
  FlutterViewId view_id;
  FlAccessibilitySemanticsStore* semantics_store;
  FlGtk4AccessibleNode* root_node;
  GHashTable* native_nodes_by_id;
};

// GN selects the implementation. The native implementation also checks the
// installed GTK capabilities before exposing the tree.
void fl_view_gtk4_accessibility_init_backend(FlViewGtk4Accessibility* self);
void fl_view_gtk4_accessibility_dispose_backend(FlViewGtk4Accessibility* self);
void fl_view_gtk4_accessibility_update_backend(
    FlViewGtk4Accessibility* self,
    const FlutterSemanticsUpdate2* update);
void fl_view_gtk4_accessibility_parent_render_area(
    FlViewGtk4Accessibility* self);

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_FL_VIEW_GTK4_ACCESSIBILITY_PRIVATE_H_
