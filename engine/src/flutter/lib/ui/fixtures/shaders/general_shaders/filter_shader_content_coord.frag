// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <flutter/runtime_effect.glsl>

uniform vec2 u_size;
uniform sampler2D u_texture;

out vec4 frag_color;

// Encodes the content size and the x content coordinate into the color
// channels so they can be read back in tests.
void main() {
  float alpha = texture(u_texture, FlutterFragCoord().xy / u_size).a;
  vec3 encoded =
      vec3(FlutterContentSize(), FlutterContentCoord().x) / vec3(255.0);
  frag_color = vec4(encoded * alpha, alpha);
}
