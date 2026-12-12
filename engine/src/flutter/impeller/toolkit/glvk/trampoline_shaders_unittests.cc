// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <string_view>

#include "flutter/testing/testing.h"
#include "impeller/toolkit/glvk/trampoline_shaders.h"

namespace impeller::glvk::testing {

namespace {

bool Contains(std::string_view source, std::string_view text) {
  return source.find(text) != std::string_view::npos;
}

}  // namespace

// The GPUs CI runs on treat mediump as 32-bit floats, so a rendering test
// passes with or without highp texture coordinates. These tests check the
// shader source instead. With 16-bit mediump, texture coordinates in [0.5, 1)
// have a step of 1/2048, so wide sources would be sampled at the wrong texel.

TEST(TrampolineShadersTest, TextureCoordinatesAreHighpInBothStages) {
  constexpr std::string_view kVarying = "varying highp vec2 vTexCoord;";
  EXPECT_TRUE(Contains(kTrampolineVertexShader, kVarying))
      << kTrampolineVertexShader;
  EXPECT_TRUE(Contains(kTrampolineFragmentShader, kVarying))
      << kTrampolineFragmentShader;
}

TEST(TrampolineShadersTest, VertexShaderKeepsDefaultHighpPrecision) {
  EXPECT_FALSE(Contains(kTrampolineVertexShader, "precision mediump"))
      << kTrampolineVertexShader;
  EXPECT_FALSE(Contains(kTrampolineVertexShader, "precision lowp"))
      << kTrampolineVertexShader;
}

TEST(TrampolineShadersTest, UVTransformationIsAppliedInVertexShader) {
  // The fragment shader has mediump default precision, so the transformation
  // must not move back there.
  EXPECT_TRUE(Contains(kTrampolineVertexShader, "uUVTransformation"))
      << kTrampolineVertexShader;
  EXPECT_FALSE(Contains(kTrampolineFragmentShader, "uUVTransformation"))
      << kTrampolineFragmentShader;
  EXPECT_TRUE(
      Contains(kTrampolineFragmentShader, "texture2D(uTexture, vTexCoord)"))
      << kTrampolineFragmentShader;
}

}  // namespace impeller::glvk::testing
