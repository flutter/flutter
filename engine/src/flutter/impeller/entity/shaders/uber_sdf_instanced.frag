// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Instanced, solid-color-only UberSDF fragment shader. The shape parameters
// come from per-instance varyings (see `uber_sdf_instanced.vert`) rather than
// the `FragInfo` uniform block.

#define UBER_SDF_INSTANCED 1
#include "uber_sdf_common.glsl"

// Gradients are never batched; `color_source_type` is always 0 (solid).
vec4 getGradientColor(float t) {
  return vec4(0.0);
}
