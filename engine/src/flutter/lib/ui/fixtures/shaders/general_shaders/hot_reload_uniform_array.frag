#version 320 es

// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Note: Don't update this file without updating `hot_reload_uniform_array_shrunk.frag`.

precision highp float;

layout(location = 0) out vec4 oColor;

uniform float uValues[4];
uniform vec2 uAfter;

void main() {
  oColor = vec4(uValues[0] + uValues[1], uValues[2] + uValues[3], uAfter);
}
