// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/compute_pipeline_d3d12.h"

#include "flutter/fml/platform/win/wstring_conversion.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/shader_compiler_d3d12.h"
#include "impeller/renderer/backend/d3d12/shader_function_d3d12.h"

namespace impeller {

std::unique_ptr<ComputePipelineD3D12> ComputePipelineD3D12::Create(
    const ComputePipelineDescriptor& desc,
    const ComPtr<ID3D12Device>& device,
    ShaderCompilerD3D12& compiler,
    RootSignatureCacheD3D12& root_signatures,
    const std::weak_ptr<PipelineLibrary>& library) {
  TRACE_EVENT1("impeller", "ComputePipelineD3D12::Create", "label",
               desc.GetLabel().data());
  const std::string& label = desc.GetLabel();

  const auto* function =
      ShaderFunctionD3D12::Cast(desc.GetStageEntrypoint().get());
  if (!function || function->GetStage() != ShaderStage::kCompute) {
    VALIDATION_LOG << "Compute pipeline " << label << " has no compute shader.";
    return nullptr;
  }

  // Direct3D rejects an oversized thread group when the shader compiles, so
  // check first and say which limit it breaks.
  if (absl::Status status = desc.ValidateWorkgroupSize(
          {D3D12_CS_THREAD_GROUP_MAX_X, D3D12_CS_THREAD_GROUP_MAX_Y,
           D3D12_CS_THREAD_GROUP_MAX_Z},
          D3D12_CS_THREAD_GROUP_MAX_THREADS_PER_GROUP);
      !status.ok()) {
    VALIDATION_LOG << status.message();
    return nullptr;
  }

  std::string error;
  ComPtr<ID3DBlob> shader = compiler.Compile(*function, {}, &error);
  if (!shader) {
    VALIDATION_LOG << error;
    return nullptr;
  }

  auto root_signature = root_signatures.Get({function}, /*graphics=*/false);
  if (!root_signature) {
    VALIDATION_LOG << "Could not create a root signature for " << label;
    return nullptr;
  }

  D3D12_COMPUTE_PIPELINE_STATE_DESC state_desc = {};
  state_desc.pRootSignature = root_signature->Get();
  state_desc.CS.pShaderBytecode = shader->GetBufferPointer();
  state_desc.CS.BytecodeLength = shader->GetBufferSize();
  ComPtr<ID3D12PipelineState> pipeline_state;
  if (HRESULT result = device->CreateComputePipelineState(
          &state_desc, IID_PPV_ARGS(&pipeline_state));
      FAILED(result)) {
    VALIDATION_LOG << "Could not create compute pipeline state for " << label
                   << ": " << HResultToString(result);
    return nullptr;
  }
  if (!label.empty()) {
    pipeline_state->SetName(fml::Utf8ToWideString(label).c_str());
  }

  return std::unique_ptr<ComputePipelineD3D12>(new ComputePipelineD3D12(
      library, desc, std::move(root_signature), std::move(pipeline_state)));
}

ComputePipelineD3D12::ComputePipelineD3D12(
    std::weak_ptr<PipelineLibrary> library,
    const ComputePipelineDescriptor& desc,
    std::shared_ptr<RootSignatureD3D12> root_signature,
    ComPtr<ID3D12PipelineState> pipeline_state)
    : Pipeline(std::move(library), desc),
      root_signature_(std::move(root_signature)),
      pipeline_state_(std::move(pipeline_state)) {}

ComputePipelineD3D12::~ComputePipelineD3D12() = default;

bool ComputePipelineD3D12::IsValid() const {
  return pipeline_state_ != nullptr && root_signature_ != nullptr;
}

ID3D12PipelineState* ComputePipelineD3D12::GetPipelineState() const {
  return pipeline_state_.Get();
}

const std::shared_ptr<RootSignatureD3D12>&
ComputePipelineD3D12::GetRootSignature() const {
  return root_signature_;
}

}  // namespace impeller
