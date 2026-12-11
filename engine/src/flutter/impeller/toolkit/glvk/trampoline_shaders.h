// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_TOOLKIT_GLVK_TRAMPOLINE_SHADERS_H_
#define FLUTTER_IMPELLER_TOOLKIT_GLVK_TRAMPOLINE_SHADERS_H_

namespace impeller::glvk {

// Texture coordinates must be computed and interpolated in highp. With mediump,
// which may be a 16-bit float, they cannot address every texel of sources
// larger than 2048 pixels. Floats are highp by default in vertex shaders.
inline constexpr const char* kTrampolineVertexShader =
    R"IMPELLER_SHADER(#version 100

uniform mat4 uUVTransformation;

attribute vec2 aPosition;
attribute vec2 aTexCoord;

varying highp vec2 vTexCoord;

void main() {
  gl_Position = vec4(aPosition, 0.0, 1.0);
  vTexCoord = (uUVTransformation * vec4(aTexCoord, 0.0, 1.0)).xy;
}
)IMPELLER_SHADER";

inline constexpr const char* kTrampolineFragmentShader =
    R"IMPELLER_SHADER(#version 100

#extension GL_OES_EGL_image_external : require

precision mediump float;

uniform samplerExternalOES uTexture;

varying highp vec2 vTexCoord;

void main() {
  gl_FragColor = texture2D(uTexture, vTexCoord);
}

)IMPELLER_SHADER";

}  // namespace impeller::glvk

#endif  // FLUTTER_IMPELLER_TOOLKIT_GLVK_TRAMPOLINE_SHADERS_H_
