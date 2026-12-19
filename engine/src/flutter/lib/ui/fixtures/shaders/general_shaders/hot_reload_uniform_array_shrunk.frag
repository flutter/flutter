#version 320 es

// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// The same uniforms as `hot_reload_uniform_array.frag`, with `uValues` cut down from
// four elements to two.

precision highp float;

layout(location = 0) out vec4 oColor;

uniform float uValues[2];
uniform vec2 uAfter;

void main() {
  oColor = vec4(uValues[0], uValues[1], uAfter);
}
