// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/root_signature_d3d12.h"

#include <algorithm>
#include <sstream>

#include "impeller/base/validation.h"

namespace impeller {

static constexpr uint32_t kNumWorkgroupsSpace = 1u;
static constexpr uint32_t kNumWorkgroupsRegister = 0u;

static bool ResourceLess(const ShaderResourceD3D12& a,
                         const ShaderResourceD3D12& b) {
  if (a.kind != b.kind) {
    return static_cast<int>(a.kind) < static_cast<int>(b.kind);
  }
  if (a.register_space != b.register_space) {
    return a.register_space < b.register_space;
  }
  return a.shader_register < b.shader_register;
}

RootSignatureD3D12::RootSignatureD3D12(
    const ComPtr<ID3D12Device>& device,
    std::vector<ShaderResourceD3D12> resources,
    bool graphics) {
  std::sort(resources.begin(), resources.end(), ResourceLess);
  resources.erase(std::unique(resources.begin(), resources.end()),
                  resources.end());

  std::vector<D3D12_ROOT_PARAMETER> parameters;
  // Ranges must outlive serialization and each table owns one.
  std::vector<D3D12_DESCRIPTOR_RANGE> ranges;
  ranges.reserve(resources.size());
  parameters.reserve(resources.size());

  uint32_t dword_cost = 0u;
  for (const auto& resource : resources) {
    D3D12_ROOT_PARAMETER parameter = {};
    parameter.ShaderVisibility = D3D12_SHADER_VISIBILITY_ALL;
    switch (resource.kind) {
      case ShaderResourceD3D12::Kind::kConstantBuffer:
      case ShaderResourceD3D12::Kind::kBufferSRV:
      case ShaderResourceD3D12::Kind::kBufferUAV: {
        switch (resource.kind) {
          case ShaderResourceD3D12::Kind::kConstantBuffer:
            parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_CBV;
            break;
          case ShaderResourceD3D12::Kind::kBufferSRV:
            parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_SRV;
            break;
          default:
            parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_UAV;
            break;
        }
        parameter.Descriptor.ShaderRegister = resource.shader_register;
        parameter.Descriptor.RegisterSpace = resource.register_space;
        dword_cost += 2u;
        break;
      }
      case ShaderResourceD3D12::Kind::kTextureSRV:
      case ShaderResourceD3D12::Kind::kTextureUAV:
      case ShaderResourceD3D12::Kind::kSampler: {
        D3D12_DESCRIPTOR_RANGE range = {};
        switch (resource.kind) {
          case ShaderResourceD3D12::Kind::kTextureSRV:
            range.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SRV;
            break;
          case ShaderResourceD3D12::Kind::kTextureUAV:
            range.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_UAV;
            break;
          default:
            range.RangeType = D3D12_DESCRIPTOR_RANGE_TYPE_SAMPLER;
            break;
        }
        range.NumDescriptors = 1u;
        range.BaseShaderRegister = resource.shader_register;
        range.RegisterSpace = resource.register_space;
        range.OffsetInDescriptorsFromTableStart = 0u;
        ranges.push_back(range);
        parameter.ParameterType = D3D12_ROOT_PARAMETER_TYPE_DESCRIPTOR_TABLE;
        parameter.DescriptorTable.NumDescriptorRanges = 1u;
        parameter.DescriptorTable.pDescriptorRanges = &ranges.back();
        dword_cost += 1u;
        break;
      }
    }
    bindings_.push_back(
        RootBindingD3D12{resource, static_cast<uint32_t>(parameters.size())});
    parameters.push_back(parameter);
  }

  if (dword_cost > 64u) {
    VALIDATION_LOG << "Root signature needs " << dword_cost
                   << " DWORDs, above the 64 DWORD limit.";
    bindings_.clear();
    return;
  }

  D3D12_ROOT_SIGNATURE_DESC desc = {};
  desc.NumParameters = static_cast<UINT>(parameters.size());
  desc.pParameters = parameters.data();
  desc.NumStaticSamplers = 0u;
  desc.pStaticSamplers = nullptr;
  desc.Flags =
      graphics ? D3D12_ROOT_SIGNATURE_FLAG_ALLOW_INPUT_ASSEMBLER_INPUT_LAYOUT
               : D3D12_ROOT_SIGNATURE_FLAG_NONE;

  ComPtr<ID3DBlob> blob;
  ComPtr<ID3DBlob> errors;
  HRESULT result = ::D3D12SerializeRootSignature(
      &desc, D3D_ROOT_SIGNATURE_VERSION_1_0, &blob, &errors);
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not serialize root signature: "
                   << HResultToString(result)
                   << (errors ? std::string(static_cast<const char*>(
                                                errors->GetBufferPointer()),
                                            errors->GetBufferSize())
                              : std::string());
    bindings_.clear();
    return;
  }
  result = device->CreateRootSignature(0, blob->GetBufferPointer(),
                                       blob->GetBufferSize(),
                                       IID_PPV_ARGS(&root_signature_));
  if (FAILED(result)) {
    VALIDATION_LOG << "Could not create root signature: "
                   << HResultToString(result);
    bindings_.clear();
    root_signature_.Reset();
  }
}

RootSignatureD3D12::~RootSignatureD3D12() = default;

bool RootSignatureD3D12::IsValid() const {
  return !!root_signature_;
}

ID3D12RootSignature* RootSignatureD3D12::Get() const {
  return root_signature_.Get();
}

const std::vector<RootBindingD3D12>& RootSignatureD3D12::GetBindings() const {
  return bindings_;
}

std::optional<uint32_t> RootSignatureD3D12::FindParameter(
    ShaderResourceD3D12::Kind kind,
    uint32_t shader_register,
    uint32_t register_space) const {
  for (const auto& binding : bindings_) {
    if (binding.resource.kind == kind &&
        binding.resource.shader_register == shader_register &&
        binding.resource.register_space == register_space) {
      return binding.root_parameter_index;
    }
  }
  return std::nullopt;
}

std::optional<uint32_t> RootSignatureD3D12::GetNumWorkgroupsParameter() const {
  return FindParameter(ShaderResourceD3D12::Kind::kConstantBuffer,
                       kNumWorkgroupsRegister, kNumWorkgroupsSpace);
}

RootSignatureCacheD3D12::RootSignatureCacheD3D12(ComPtr<ID3D12Device> device)
    : device_(std::move(device)) {}

RootSignatureCacheD3D12::~RootSignatureCacheD3D12() = default;

std::shared_ptr<RootSignatureD3D12> RootSignatureCacheD3D12::Get(
    const std::vector<const ShaderFunctionD3D12*>& functions,
    bool graphics) {
  std::vector<ShaderResourceD3D12> resources;
  for (const auto* function : functions) {
    if (!function) {
      continue;
    }
    const auto& function_resources = function->GetResources();
    resources.insert(resources.end(), function_resources.begin(),
                     function_resources.end());
  }
  std::sort(resources.begin(), resources.end(), ResourceLess);
  resources.erase(std::unique(resources.begin(), resources.end()),
                  resources.end());

  std::stringstream key_stream;
  key_stream << (graphics ? 'g' : 'c');
  for (const auto& resource : resources) {
    key_stream << '|' << static_cast<int>(resource.kind) << ':'
               << resource.register_space << ':' << resource.shader_register;
  }
  const std::string key = key_stream.str();

  Lock lock(mutex_);
  auto found = cache_.find(key);
  if (found != cache_.end()) {
    return found->second;
  }
  auto signature = std::make_shared<RootSignatureD3D12>(
      device_, std::move(resources), graphics);
  if (!signature->IsValid()) {
    return nullptr;
  }
  cache_[key] = signature;
  return signature;
}

}  // namespace impeller
