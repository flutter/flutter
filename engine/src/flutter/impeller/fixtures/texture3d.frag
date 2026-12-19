// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

in vec2 interpolated_texture_coordinates;
out vec4 frag_color;
uniform sampler3D volume;

void main() {
  vec3 coordinates = vec3(0.5, 0.5, interpolated_texture_coordinates.x);
  float value = texture(volume, coordinates).r;
  frag_color = vec4(vec3(value), 1.0);
}
