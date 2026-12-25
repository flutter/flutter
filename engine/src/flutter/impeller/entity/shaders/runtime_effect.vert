// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <impeller/types.glsl>

// GLSL ES 1.00 does not support interpolation qualifiers. This must match the
// qualifier used in impeller/compiler/shader_lib/flutter/runtime_effect.glsl.
#if defined(IMPELLER_TARGET_OPENGLES) && !defined(IMPELLER_TARGET_OPENGLES3)
#define FLUTTER_RUNTIME_EFFECT_FLAT
#else
#define FLUTTER_RUNTIME_EFFECT_FLAT flat
#endif

uniform FrameInfo {
  mat4 mvp;
  // xy: The origin of the full, unclipped content in the local coordinate
  //     space of `position`.
  // zw: The size of the full, unclipped content.
  vec4 content_rect;
}
frame_info;

in vec2 position;

// Note: The GLES backend uses name matching for attribute locations, the other
// backends use the explicit locations. The names, locations, and qualifiers
// must match the inputs in:
// impeller/compiler/shader_lib/flutter/runtime_effect.glsl
layout(location = 0) out vec2 _fragCoord;
layout(location = 1) FLUTTER_RUNTIME_EFFECT_FLAT out vec4 _contentRect;

void main() {
  gl_Position = frame_info.mvp * vec4(position, 0.0, 1.0);
  _fragCoord = position;
  _contentRect = frame_info.content_rect;
}
