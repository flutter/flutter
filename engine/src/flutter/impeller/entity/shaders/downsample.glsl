// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

precision highp float;

#include <impeller/constants.glsl>
#include <impeller/types.glsl>

uniform f16sampler2D texture_sampler;

uniform FragInfo {
  // The reads are 2 pixels apart, from -edge to edge.
  vec2 edge;
  float ratio;
  vec2 pixel_size;
}
frag_info;

in highp vec2 v_texture_coords;

out vec4 frag_color;

vec4 Sample(vec2 uv);

void main() {
  vec4 total = vec4(0.0);
  for (float i = -frag_info.edge.x; i <= frag_info.edge.x; i += 2) {
    for (float j = -frag_info.edge.y; j <= frag_info.edge.y; j += 2) {
      total += (Sample(v_texture_coords + frag_info.pixel_size * vec2(i, j)) *
                frag_info.ratio);
    }
  }
  frag_color = total;
}
