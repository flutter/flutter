// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_LINUX_FL_ACCESSIBLE_SLIDER_H_
#define FLUTTER_SHELL_PLATFORM_LINUX_FL_ACCESSIBLE_SLIDER_H_

#include "flutter/shell/platform/linux/fl_accessible_node.h"

G_BEGIN_DECLS

G_DECLARE_FINAL_TYPE(FlAccessibleSlider,
                     fl_accessible_slider,
                     FL,
                     ACCESSIBLE_SLIDER,
                     FlAccessibleNode);

/**
 * fl_accessible_slider_new:
 * @engine: the #FlEngine this node came from.
 * @view_id: the ID of the view that contains this semantics node.
 * @id: the semantics node ID this object represents.
 *
 * Creates a new accessibility object that exposes the value of a Flutter
 * slider to ATK.
 *
 * Returns: a new #FlAccessibleNode.
 */
FlAccessibleNode* fl_accessible_slider_new(FlEngine* engine,
                                           FlutterViewId view_id,
                                           int32_t id);

G_END_DECLS

#endif  // FLUTTER_SHELL_PLATFORM_LINUX_FL_ACCESSIBLE_SLIDER_H_
