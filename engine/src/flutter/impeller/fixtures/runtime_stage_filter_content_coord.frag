// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <flutter/runtime_effect.glsl>

uniform vec2 u_size;
// When > 0.5, the effect is positioned with `FlutterContentCoord()` and
// `FlutterContentSize()`, otherwise with `FlutterFragCoord()` and `u_size`.
uniform float u_use_content_coord;
uniform sampler2D u_texture;

out vec4 frag_color;

void main() {
  // The input texture is always sampled with `FlutterFragCoord()`.
  vec2 texture_uv = FlutterFragCoord() / u_size;
  vec4 color = texture(u_texture, texture_uv);

  vec2 effect_uv = texture_uv;
  if (u_use_content_coord > 0.5) {
    effect_uv = FlutterContentCoord() / FlutterContentSize();
  }

  // A vertical gradient tint, horizontal stripes, and a border at the edges of
  // the content. These should scroll with the content.
  vec3 tint = mix(vec3(0.1, 0.4, 1.0), vec3(1.0, 0.3, 0.1), effect_uv.y);
  float stripe = step(0.5, fract(effect_uv.y * 10.0));
  vec2 edge = min(effect_uv, 1.0 - effect_uv);
  float border = 1.0 - step(0.03, min(edge.x, edge.y));

  // `color` is premultiplied, so scale the effect colors by its alpha.
  vec3 rgb = mix(color.rgb, tint * color.a, 0.35 + 0.2 * stripe);
  rgb = mix(rgb, vec3(1.0, 1.0, 0.0) * color.a, border);
  frag_color = vec4(rgb, color.a);
}
