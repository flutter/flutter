// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_renderable.h"

G_DEFINE_INTERFACE(FlRenderable, fl_renderable, G_TYPE_OBJECT)

static gboolean fl_renderable_has_previous_frame_default(FlRenderable* self) {
  return FALSE;
}

static void fl_renderable_default_init(FlRenderableInterface* iface) {
  iface->has_previous_frame = fl_renderable_has_previous_frame_default;
}

void fl_renderable_present_layers(FlRenderable* self,
                                  const FlutterLayer** layers,
                                  size_t layers_count,
                                  const FlutterRect* painted_region) {
  g_return_if_fail(FL_IS_RENDERABLE(self));

  FL_RENDERABLE_GET_IFACE(self)->present_layers(self, layers, layers_count,
                                                painted_region);
}

gboolean fl_renderable_has_previous_frame(FlRenderable* self) {
  g_return_val_if_fail(FL_IS_RENDERABLE(self), FALSE);

  return FL_RENDERABLE_GET_IFACE(self)->has_previous_frame(self);
}
