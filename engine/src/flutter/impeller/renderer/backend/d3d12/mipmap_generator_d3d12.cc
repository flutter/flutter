// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/mipmap_generator_d3d12.h"

#include <algorithm>

#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/backend/d3d12/shader_compiler_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"

namespace impeller {

// A full screen triangle sampling one array slice of one mip level.
static constexpr const char kBlitShader[] = R"hlsl(
struct Varyings {
  float4 position : SV_Position;
  float2 uv : TEXCOORD0;
};

cbuffer Params : register(b0) {
  uint slice;
};

Texture2DArray<float4> source : register(t0);
SamplerState linear_sampler : register(s0);

Varyings VertexMain(uint id : SV_VertexID) {
  float2 uv = float2((id << 1) & 2, id & 2);
  Varyings output;
  output.position = float4(uv.x * 2.0 - 1.0, 1.0 - uv.y * 2.0, 0.0, 1.0);
  output.uv = uv;
  return output;
}

float4 FragmentMain(Varyings input) : SV_Target0 {
  return source.Sample(linear_sampler, float3(input.uv, slice));
}
)hlsl";

MipmapGeneratorD3D12::MipmapGeneratorD3D12(
    ComPtr<ID3D12Device> device,
    std::shared_ptr<ShaderCompilerD3D12> compiler)
    : device_(std::move(device)) {
  if (!device_ || !compiler) {
    return;
  }
  std::string error;
  vertex_shader_ = compiler->Compile(kBlitShader, "mipmap_blit", "VertexMain",
                                     ShaderStage::kVertex, {}, &error);
  if (!vertex_shader_) {
    VALIDATION_LOG << error;
    return;
  }
  fragment_shader_ =
      compiler->Compile(kBlitShader, "mipmap_blit", "FragmentMain",
                        ShaderStage::kFragment, {}, &error);
  if (!fragment_shader_) {
    VALIDATION_LOG << error;
    return;
  }

  D3D12_DESCRIPTOR_RANGE srv_range = {};
  srv_range.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
  srv_range.NumDescriptors = 1u;
  srv_range.BaseShaderRegister = 0u;
  srv_range.RegisterSpace = 0u;
  srv_range.OffsetInDescriptorsFromTableStart = 0u;

  D3D12_ROOT_PARAMETER parameters[2] = {};
  parameters[0].ParameterType = D3D12_ROOT_PARAMETER_TYPE_32BIT_CONSTANTS;
  parameters[0].Constants.ShaderRegister = 0u;
  parameters[0].Constants.RegisterSpace = 0u;
  parameters[0].Constants.Num32BitValues = 1u;
  parameters[0].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;
  parameters[1].ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
  parameters[1].DescriptorTable.NumDescriptorRanges = 1u;
  parameters[1].DescriptorTable.pDescriptorRanges = &srv_range;
  parameters[1].ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

  D3D12_STATIC_SAMPLER_DESC sampler = {};
  sampler.Filter = D3D12_FILTER_MIN_MAG_MIP_LINEAR;
  sampler.AddressU = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
  sampler.AddressV = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
  sampler.AddressW = D3D12_TEXTURE_ADDRESS_MODE_CLAMP;
  sampler.MaxAnisotropy = 1u;
  sampler.ComparisonFunc = D3D12_COMPARISON_FUNC_NEVER;
  sampler.MaxLOD = D3D12_FLOAT32_MAX;
  sampler.ShaderRegister = 0u;
  sampler.RegisterSpace = 0u;
  sampler.ShaderVisibility = D3D12_SHADER_VISIBILITY_PIXEL;

  D3D12_ROOT_SIGNATURE_DESC desc = {};
  desc.NumParameters = 2u;
  desc.pParameters = parameters;
  desc.NumStaticSamplers = 1u;
  desc.pStaticSamplers = &sampler;
  desc.Flags = D3D12_ROOT_SIGNATURE_FLAG_NONE;

  ComPtr<ID3DBlob> blob;
  ComPtr<ID3DBlob> errors;
  HRESULT result = ::D3D12SerializeRootSignature(
      &desc, D3D_ROOT_SIGNATURE_VERSION_1_0, &blob, &errors);
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not serialize the mipmap root signature: "
                   << HResultToString(result);
    return;
  }
  result = device_->CreateRootSignature(0, blob->GetBufferPointer(),
                                        blob->GetBufferSize(),
                                        IID_PPV_ARGS(&root_signature_));
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not create the mipmap root signature: "
                   << HResultToString(result);
    return;
  }
  is_valid_ = true;
}

MipmapGeneratorD3D12::~MipmapGeneratorD3D12() = default;

bool MipmapGeneratorD3D12::IsValid() const {
  return is_valid_;
}

ID3D12PipelineState* MipmapGeneratorD3D12::GetPipeline(DXGI_FORMAT format) {
  Lock lock(pipelines_mutex_);
  auto found = pipelines_.find(format);
  if (found != pipelines_.end()) {
    return found->second.Get();
  }
  D3D12_GRAPHICS_PIPELINE_STATE_DESC desc = {};
  desc.pRootSignature = root_signature_.Get();
  desc.VS.pShaderBytecode = vertex_shader_->GetBufferPointer();
  desc.VS.BytecodeLength = vertex_shader_->GetBufferSize();
  desc.PS.pShaderBytecode = fragment_shader_->GetBufferPointer();
  desc.PS.BytecodeLength = fragment_shader_->GetBufferSize();
  desc.BlendState.RenderTarget[0].RenderTargetWriteMask =
      D3D12_COLOR_WRITE_ENABLE_ALL;
  desc.SampleMask = UINT_MAX;
  desc.RasterizerState.FillMode = D3D12_FILL_MODE_SOLID;
  desc.RasterizerState.CullMode = D3D12_CULL_MODE_NONE;
  desc.RasterizerState.DepthClipEnable = TRUE;
  desc.PrimitiveTopologyType = D3D12_PRIMITIVE_TOPOLOGY_TYPE_TRIANGLE;
  desc.NumRenderTargets = 1u;
  desc.RTVFormats[0] = format;
  desc.SampleDesc.Count = 1u;
  ComPtr<ID3D12PipelineState> state;
  if (HRESULT result =
          device_->CreateGraphicsPipelineState(&desc, IID_PPV_ARGS(&state));
      FAILED(result)) {
    VALIDATION_LOG << "Could not create the mipmap pipeline for format "
                   << format << ": " << HResultToString(result);
    return nullptr;
  }
  state->SetName(L"Impeller Mipmap Blit");
  pipelines_[format] = state;
  return state.Get();
}

bool MipmapGeneratorD3D12::Draw(ID3D12GraphicsCommandList* list,
                                D3D12_GPU_DESCRIPTOR_HANDLE source_view,
                                D3D12_CPU_DESCRIPTOR_HANDLE target_view,
                                DXGI_FORMAT format,
                                uint32_t width,
                                uint32_t height,
                                uint32_t slice) {
  ID3D12PipelineState* pipeline = GetPipeline(format);
  if (!pipeline || source_view.ptr == 0u || target_view.ptr == 0u) {
    return false;
  }
  list->SetGraphicsRootSignature(root_signature_.Get());
  list->SetPipelineState(pipeline);
  list->IASetPrimitiveTopology(D3D_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
  list->OMSetRenderTargets(1u, &target_view, FALSE, nullptr);
  D3D12_VIEWPORT viewport = {
      0.0f, 0.0f, static_cast<float>(width), static_cast<float>(height),
      0.0f, 1.0f};
  list->RSSetViewports(1u, &viewport);
  D3D12_RECT scissor = {0, 0, static_cast<LONG>(width),
                        static_cast<LONG>(height)};
  list->RSSetScissorRects(1u, &scissor);
  list->SetGraphicsRoot32BitConstant(0u, slice, 0u);
  list->SetGraphicsRootDescriptorTable(1u, source_view);
  list->DrawInstanced(3u, 1u, 0u, 0u);
  return true;
}

bool MipmapGeneratorD3D12::GenerateMipmaps(CommandBufferD3D12& command_buffer,
                                           TextureD3D12& texture) {
  if (!is_valid_) {
    return false;
  }
  const auto& desc = texture.GetTextureDescriptor();
  const uint32_t mip_count = static_cast<uint32_t>(desc.mip_count);
  if (mip_count <= 1u) {
    texture.SetMipmapGenerated();
    return true;
  }
  if (IsDepthStencilFormat(desc.format) || IsCompressed(desc.format)) {
    VALIDATION_LOG << "Cannot generate mipmaps for "
                   << PixelFormatToString(desc.format);
    return false;
  }
  ID3D12GraphicsCommandList* list = command_buffer.GetCommandList();
  const uint32_t array_size = texture.GetArraySize();
  const D3D12_RESOURCE_STATES start_state = texture.GetState();
  const DXGI_FORMAT format = texture.GetDXGIFormat();

  // Every subresource ends up in the shader read state, so the bookkeeping
  // below only has to know where each one started.
  for (uint32_t slice = 0; slice < array_size; slice++) {
    texture.TransitionSubresource(list, texture.GetSubresourceIndex(0u, slice),
                                  start_state, kShaderReadStateD3D12);
  }
  for (uint32_t level = 1; level < mip_count; level++) {
    const uint32_t width =
        std::max<uint32_t>(1u, static_cast<uint32_t>(desc.size.width) >> level);
    const uint32_t height = std::max<uint32_t>(
        1u, static_cast<uint32_t>(desc.size.height) >> level);
    const D3D12_GPU_DESCRIPTOR_HANDLE source_view =
        texture.GetMipShaderResourceView(level - 1u);
    for (uint32_t slice = 0; slice < array_size; slice++) {
      const uint32_t subresource = texture.GetSubresourceIndex(level, slice);
      texture.TransitionSubresource(list, subresource, start_state,
                                    D3D12_RESOURCE_STATE_RENDER_TARGET);
      if (!Draw(list, source_view, texture.GetRenderTargetView(level, slice),
                format, width, height, slice)) {
        return false;
      }
      texture.TransitionSubresource(list, subresource,
                                    D3D12_RESOURCE_STATE_RENDER_TARGET,
                                    kShaderReadStateD3D12);
    }
  }
  texture.SetStateWithoutEncoding(kShaderReadStateD3D12);
  texture.SetMipmapGenerated();
  return true;
}

bool MipmapGeneratorD3D12::Blit(CommandBufferD3D12& command_buffer,
                                TextureD3D12& source,
                                TextureD3D12& destination) {
  if (!is_valid_) {
    return false;
  }
  const auto& dst_desc = destination.GetTextureDescriptor();
  if (IsDepthStencilFormat(dst_desc.format) || IsCompressed(dst_desc.format)) {
    VALIDATION_LOG << "Cannot blit into "
                   << PixelFormatToString(dst_desc.format);
    return false;
  }
  ID3D12GraphicsCommandList* list = command_buffer.GetCommandList();
  source.TransitionTo(list, kShaderReadStateD3D12);
  destination.TransitionTo(list, D3D12_RESOURCE_STATE_RENDER_TARGET);
  const bool drawn =
      Draw(list, source.GetMipShaderResourceView(0u),
           destination.GetRenderTargetView(0u, 0u), destination.GetDXGIFormat(),
           static_cast<uint32_t>(dst_desc.size.width),
           static_cast<uint32_t>(dst_desc.size.height), 0u);
  destination.TransitionTo(list, kShaderReadStateD3D12);
  return drawn;
}

}  // namespace impeller
