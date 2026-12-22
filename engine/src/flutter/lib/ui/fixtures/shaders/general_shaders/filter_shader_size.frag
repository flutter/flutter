// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <flutter/runtime_effect.glsl>

uniform vec2 u_size;
uniform sampler2D u_texture;

out vec4 frag_color;

// Shows the size of the filter input as a color, up to 255 pixels.
void main() {
  frag_color = vec4(u_size / 255.0, 0.0, 1.0);
}
