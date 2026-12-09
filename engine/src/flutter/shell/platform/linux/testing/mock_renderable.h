// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_TESTING_MOCK_RENDERABLE_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_TESTING_MOCK_RENDERABLE_H_

#include "flutter/shell/platform/linux/fl_renderable.h"

G_BEGIN_DECLS

G_DECLARE_FINAL_TYPE(FlMockRenderable,
                     fl_mock_renderable,
                     FL,
                     MOCK_RENDERABLE,
                     GObject)

FlMockRenderable* fl_mock_renderable_new();

// Sets what fl_renderable_has_previous_frame() returns, FALSE by default.
void fl_mock_renderable_set_has_previous_frame(FlMockRenderable* renderable,
                                               gboolean has_previous_frame);

// Gets the painted region of the last frame presented, or nullptr if there was
// none or it was painted whole.
const FlutterRect* fl_mock_renderable_get_painted_region(
    FlMockRenderable* renderable);

G_END_DECLS

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_TESTING_MOCK_RENDERABLE_H_
