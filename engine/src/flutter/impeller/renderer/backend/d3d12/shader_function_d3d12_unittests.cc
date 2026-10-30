// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/testing/testing.h"
#include "impeller/renderer/backend/d3d12/shader_function_d3d12.h"

namespace impeller {
namespace testing {

TEST(ShaderFunctionD3D12Test, ParsesEveryRegisterClass) {
  const std::string hlsl = R"(
cbuffer FragInfo : register(b65, space0)
{
    float frag_info_alpha : packoffset(c0);
};

Texture2D<float4> texture_sampler : register(t64, space0);
SamplerState _texture_sampler_sampler : register(s64, space0);
ByteAddressBuffer color_data : register(t66, space0);
RWByteAddressBuffer output_data : register(u0, space0);
cbuffer SPIRV_Cross_NumWorkgroups : register(b0, space1)
{
    uint3 SPIRV_Cross_NumWorkgroups_count : packoffset(c0);
};
)";
  const auto resources = ParseShaderResourcesD3D12(hlsl);
  ASSERT_EQ(resources.size(), 6u);
  EXPECT_EQ(resources[0].kind, ShaderResourceD3D12::Kind::kConstantBuffer);
  EXPECT_EQ(resources[0].shader_register, 65u);
  EXPECT_EQ(resources[0].register_space, 0u);
  EXPECT_EQ(resources[1].kind, ShaderResourceD3D12::Kind::kTextureSRV);
  EXPECT_EQ(resources[1].shader_register, 64u);
  EXPECT_EQ(resources[2].kind, ShaderResourceD3D12::Kind::kSampler);
  EXPECT_EQ(resources[2].shader_register, 64u);
  EXPECT_EQ(resources[3].kind, ShaderResourceD3D12::Kind::kBufferSRV);
  EXPECT_EQ(resources[3].shader_register, 66u);
  EXPECT_EQ(resources[4].kind, ShaderResourceD3D12::Kind::kBufferUAV);
  EXPECT_EQ(resources[4].shader_register, 0u);
  EXPECT_EQ(resources[5].kind, ShaderResourceD3D12::Kind::kConstantBuffer);
  EXPECT_EQ(resources[5].shader_register, 0u);
  EXPECT_EQ(resources[5].register_space, 1u);
}

TEST(ShaderFunctionD3D12Test, FindsTheEntryPoint) {
  const std::string hlsl = R"(
static float4 gl_Position;

struct SPIRV_Cross_Output
{
    float4 gl_Position : SV_Position;
};

void imp_solid_fill_vertex_main_inner()
{
    gl_Position = float4(0.0f, 0.0f, 0.0f, 1.0f);
}

SPIRV_Cross_Output imp_solid_fill_vertex_main(SPIRV_Cross_Input stage_input)
{
    imp_solid_fill_vertex_main_inner();
    SPIRV_Cross_Output stage_output;
    return stage_output;
}
)";
  EXPECT_EQ(ParseEntryPointD3D12(hlsl), "imp_solid_fill_vertex_main");

  const std::string compute = R"(
void imp_test_compute_main_inner(uint3 gl_GlobalInvocationID)
{
}

[numthreads(2, 3, 4)]
void imp_test_compute_main(SPIRV_Cross_Input stage_input)
{
    imp_test_compute_main_inner(stage_input.gl_GlobalInvocationID);
}
)";
  EXPECT_EQ(ParseEntryPointD3D12(compute), "imp_test_compute_main");
}

}  // namespace testing
}  // namespace impeller
