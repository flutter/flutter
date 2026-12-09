// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/testing/mock_renderable.h"

struct _FlMockRenderable {
  GObject parent_instance;

  gboolean has_previous_frame;

  // The painted region of the last frame, if it had one.
  gboolean has_painted_region;
  FlutterRect painted_region;
};

static void mock_renderable_iface_init(FlRenderableInterface* iface);

G_DEFINE_TYPE_WITH_CODE(FlMockRenderable,
                        fl_mock_renderable,
                        g_object_get_type(),
                        G_IMPLEMENT_INTERFACE(fl_renderable_get_type(),
                                              mock_renderable_iface_init))

static void mock_renderable_present_layers(FlRenderable* renderable,
                                           const FlutterLayer** layers,
                                           size_t layers_count,
                                           const FlutterRect* painted_region) {
  FlMockRenderable* self = FL_MOCK_RENDERABLE(renderable);
  self->has_painted_region = painted_region != nullptr;
  if (painted_region != nullptr) {
    self->painted_region = *painted_region;
  }
}

static gboolean mock_renderable_has_previous_frame(FlRenderable* renderable) {
  return FL_MOCK_RENDERABLE(renderable)->has_previous_frame;
}

static void mock_renderable_iface_init(FlRenderableInterface* iface) {
  iface->present_layers = mock_renderable_present_layers;
  iface->has_previous_frame = mock_renderable_has_previous_frame;
}

static void fl_mock_renderable_class_init(FlMockRenderableClass* klass) {}

static void fl_mock_renderable_init(FlMockRenderable* self) {}

// Creates a sub renderable.
FlMockRenderable* fl_mock_renderable_new() {
  return FL_MOCK_RENDERABLE(
      g_object_new(fl_mock_renderable_get_type(), nullptr));
}

void fl_mock_renderable_set_has_previous_frame(FlMockRenderable* self,
                                               gboolean has_previous_frame) {
  self->has_previous_frame = has_previous_frame;
}

const FlutterRect* fl_mock_renderable_get_painted_region(
    FlMockRenderable* self) {
  return self->has_painted_region ? &self->painted_region : nullptr;
}
