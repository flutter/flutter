// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

in vec2 position;
in ivec4 color;
out vec4 v_color;

void main() {
  v_color = vec4(color) / 127.0;
  gl_Position = vec4(position, 0.0, 1.0);
}
