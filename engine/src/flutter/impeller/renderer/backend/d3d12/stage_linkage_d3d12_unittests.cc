// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/testing.h"
#include "impeller/renderer/backend/d3d12/stage_linkage_d3d12.h"

namespace impeller {
namespace testing {

static const char kVertex[] = R"(
struct SPIRV_Cross_Output
{
    float2 v_screen_position : TEXCOORD0;
    float4 v_color : TEXCOORD1;
    float4 gl_Position : SV_Position;
};
)";

TEST(StageLinkageD3D12Test, AddsMissingVaryingsInVertexOrder) {
  const std::string fragment = R"(
struct SPIRV_Cross_Input
{
    float4 gl_FragCoord : SV_Position;
};

struct SPIRV_Cross_Output
{
    float4 frag_color : SV_Target0;
};
)";
  const std::string aligned = AlignFragmentInputsD3D12(kVertex, fragment);
  const std::string expected = R"(
struct SPIRV_Cross_Input
{
    float2 v_screen_position : TEXCOORD0;
    float4 v_color : TEXCOORD1;
    float4 gl_FragCoord : SV_Position;
};

struct SPIRV_Cross_Output
{
    float4 frag_color : SV_Target0;
};
)";
  EXPECT_EQ(aligned, expected);
}

TEST(StageLinkageD3D12Test, KeepsFragmentNamesAndReordersToMatch) {
  const std::string fragment = R"(
struct SPIRV_Cross_Input
{
    float4 color : TEXCOORD1;
};
)";
  const std::string aligned = AlignFragmentInputsD3D12(kVertex, fragment);
  const std::string expected = R"(
struct SPIRV_Cross_Input
{
    float2 v_screen_position : TEXCOORD0;
    float4 color : TEXCOORD1;
    float4 gl_Position : SV_Position;
};
)";
  EXPECT_EQ(aligned, expected);
}

TEST(StageLinkageD3D12Test, LeavesSourceAloneWithoutInputs) {
  const std::string fragment = "float4 main() : SV_Target0 { return 0; }\n";
  EXPECT_EQ(AlignFragmentInputsD3D12(kVertex, fragment), fragment);
}

}  // namespace testing
}  // namespace impeller
