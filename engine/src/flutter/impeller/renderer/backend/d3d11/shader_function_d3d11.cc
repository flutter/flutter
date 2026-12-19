// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/shader_function_d3d11.h"

#include <d3dcompiler.h>

#include <sstream>

#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"

namespace impeller {

namespace {

using D3DReflectProc = HRESULT(WINAPI*)(LPCVOID src_data,
                                        SIZE_T src_data_size,
                                        REFIID interface_id,
                                        void** reflector);

struct D3DCompilerProcs {
  pD3DCompile compile = nullptr;
  D3DReflectProc reflect = nullptr;

  bool IsValid() const { return compile != nullptr && reflect != nullptr; }
};

// The compiler is loaded dynamically (like ANGLE does) so that no import
// library is needed. d3dcompiler_47.dll ships with Windows 10 and later.
const D3DCompilerProcs& GetD3DCompilerProcs() {
  static const D3DCompilerProcs procs = []() {
    D3DCompilerProcs result;
    HMODULE module = ::LoadLibraryW(D3DCOMPILER_DLL_W);
    if (module == nullptr) {
      VALIDATION_LOG << "Could not load the HLSL compiler ("
                     << D3DCOMPILER_DLL_A << ").";
      return result;
    }
    result.compile =
        reinterpret_cast<pD3DCompile>(::GetProcAddress(module, "D3DCompile"));
    result.reflect = reinterpret_cast<D3DReflectProc>(
        ::GetProcAddress(module, "D3DReflect"));
    if (!result.IsValid()) {
      VALIDATION_LOG << "Could not find D3DCompile and D3DReflect in "
                     << D3DCOMPILER_DLL_A << ".";
    }
    return result;
  }();
  return procs;
}

const char* ShaderStageToTarget(ShaderStage stage) {
  switch (stage) {
    case ShaderStage::kVertex:
      return "vs_5_0";
    case ShaderStage::kFragment:
      return "ps_5_0";
    case ShaderStage::kCompute:
      return "cs_5_0";
    case ShaderStage::kUnknown:
      return nullptr;
  }
  return nullptr;
}

const char* ShaderStageToString(ShaderStage stage) {
  switch (stage) {
    case ShaderStage::kVertex:
      return "vertex";
    case ShaderStage::kFragment:
      return "fragment";
    case ShaderStage::kCompute:
      return "compute";
    case ShaderStage::kUnknown:
      return "unknown";
  }
  return "unknown";
}

std::string BlobToString(ID3DBlob* blob) {
  if (blob == nullptr || blob->GetBufferSize() == 0u) {
    return "";
  }
  return std::string{static_cast<const char*>(blob->GetBufferPointer()),
                     blob->GetBufferSize()};
}

bool ReflectResources(const D3DCompilerProcs& procs,
                      ID3DBlob* bytecode,
                      ShaderResourcesD3D11& resources) {
  Microsoft::WRL::ComPtr<ID3D11ShaderReflection> reflection;
  HRESULT hr =
      procs.reflect(bytecode->GetBufferPointer(),      //
                    bytecode->GetBufferSize(),         //
                    __uuidof(ID3D11ShaderReflection),  //
                    reinterpret_cast<void**>(reflection.GetAddressOf()));
  if (FAILED(hr) || !reflection) {
    VALIDATION_LOG << "Could not reflect compiled shader. HRESULT: 0x"
                   << std::hex << static_cast<uint32_t>(hr);
    return false;
  }

  D3D11_SHADER_DESC shader_desc = {};
  if (FAILED(reflection->GetDesc(&shader_desc))) {
    VALIDATION_LOG << "Could not get the compiled shader description.";
    return false;
  }

  for (UINT i = 0; i < shader_desc.BoundResources; i++) {
    D3D11_SHADER_INPUT_BIND_DESC bind_desc = {};
    if (FAILED(reflection->GetResourceBindingDesc(i, &bind_desc)) ||
        bind_desc.Name == nullptr) {
      continue;
    }
    switch (bind_desc.Type) {
      case D3D_SIT_CBUFFER: {
        ConstantBufferBindingD3D11 binding;
        binding.slot = bind_desc.BindPoint;
        ID3D11ShaderReflectionConstantBuffer* constant_buffer =
            reflection->GetConstantBufferByName(bind_desc.Name);
        D3D11_SHADER_BUFFER_DESC buffer_desc = {};
        if (constant_buffer != nullptr &&
            SUCCEEDED(constant_buffer->GetDesc(&buffer_desc))) {
          binding.size = buffer_desc.Size;
        }
        resources.constant_buffers[bind_desc.Name] = binding;
        break;
      }
      case D3D_SIT_TBUFFER:
      case D3D_SIT_TEXTURE:
      case D3D_SIT_STRUCTURED:
      case D3D_SIT_BYTEADDRESS:
        resources.shader_resources[bind_desc.Name] = bind_desc.BindPoint;
        break;
      case D3D_SIT_SAMPLER: {
        std::string_view name{bind_desc.Name};
        resources.samplers[std::string{name}] = bind_desc.BindPoint;
        // SPIRV-Cross splits a combined image sampler `X` into a texture `X`
        // and a sampler `_X_sampler`. Make the sampler available under the
        // name of the combined image sampler too.
        constexpr std::string_view kPrefix = "_";
        constexpr std::string_view kSuffix = "_sampler";
        if (name.size() > kPrefix.size() + kSuffix.size() &&
            name.substr(0, kPrefix.size()) == kPrefix &&
            name.substr(name.size() - kSuffix.size()) == kSuffix) {
          const std::string combined_name{name.substr(
              kPrefix.size(), name.size() - kPrefix.size() - kSuffix.size())};
          resources.samplers.try_emplace(combined_name, bind_desc.BindPoint);
        }
        break;
      }
      default:
        // Unordered access views are not used by render pipelines.
        break;
    }
  }
  return true;
}

}  // namespace

ShaderFunctionD3D11::ShaderFunctionD3D11(
    UniqueID library_id,
    ShaderStage stage,
    std::string name,
    std::shared_ptr<const fml::Mapping> mapping)
    : ShaderFunction(library_id, std::move(name), stage),
      mapping_(std::move(mapping)) {}

// |ShaderFunction|
ShaderFunctionD3D11::~ShaderFunctionD3D11() = default;

const std::shared_ptr<const fml::Mapping>&
ShaderFunctionD3D11::GetSourceMapping() const {
  return mapping_;
}

std::shared_ptr<const CompiledShaderD3D11> ShaderFunctionD3D11::GetOrCompile(
    ID3D11Device* device,
    const std::vector<Scalar>& specialization_constants,
    std::string_view label) const {
  if (device == nullptr) {
    return nullptr;
  }
  // Compilation happens with the lock held so that concurrent requests for
  // the same shader (common when pipeline variants are created in parallel)
  // wait for and share a single compilation.
  std::scoped_lock lock(cache_mutex_);
  for (const auto& entry : cache_) {
    if (entry.first.device == device &&
        entry.first.specialization_constants == specialization_constants) {
      return entry.second;
    }
  }
  auto compiled = Compile(device, specialization_constants, label);
  if (compiled) {
    cache_.emplace_back(CacheKey{device, specialization_constants}, compiled);
  }
  return compiled;
}

std::shared_ptr<const CompiledShaderD3D11> ShaderFunctionD3D11::Compile(
    ID3D11Device* device,
    const std::vector<Scalar>& specialization_constants,
    std::string_view label) const {
  TRACE_EVENT1("impeller", "ShaderFunctionD3D11::Compile", "Name",
               GetName().c_str());

  const ShaderStage stage = GetStage();
  const char* target = ShaderStageToTarget(stage);
  if (target == nullptr) {
    VALIDATION_LOG << "Unknown shader stage for shader " << GetName();
    return nullptr;
  }

  if (!mapping_ || mapping_->GetMapping() == nullptr ||
      mapping_->GetSize() == 0u) {
    VALIDATION_LOG << "Shader " << GetName() << " has no source.";
    return nullptr;
  }

  const D3DCompilerProcs& procs = GetD3DCompilerProcs();
  if (!procs.IsValid()) {
    return nullptr;
  }

  // Specialization constants are emitted by SPIRV-Cross as overridable
  // macros. This mirrors what the OpenGL ES backend does.
  std::vector<std::string> define_names;
  std::vector<std::string> define_values;
  define_names.reserve(specialization_constants.size());
  define_values.reserve(specialization_constants.size());
  for (size_t i = 0; i < specialization_constants.size(); i++) {
    define_names.push_back("SPIRV_CROSS_CONSTANT_ID_" + std::to_string(i));
    std::stringstream value;
    value << std::fixed << specialization_constants[i];
    define_values.push_back(value.str());
  }
  std::vector<D3D_SHADER_MACRO> defines;
  defines.reserve(specialization_constants.size() + 1u);
  for (size_t i = 0; i < define_names.size(); i++) {
    defines.push_back({define_names[i].c_str(), define_values[i].c_str()});
  }
  defines.push_back({nullptr, nullptr});

  const std::string source_name = std::string{label} + " (" + GetName() + ")";

  Microsoft::WRL::ComPtr<ID3DBlob> bytecode;
  Microsoft::WRL::ComPtr<ID3DBlob> errors;
  HRESULT hr = procs.compile(mapping_->GetMapping(),          // src data
                             mapping_->GetSize(),             // src size
                             source_name.c_str(),             // source name
                             defines.data(),                  // defines
                             nullptr,                         // include
                             "main",                          // entry point
                             target,                          // target
                             D3DCOMPILE_OPTIMIZATION_LEVEL1,  // flags 1
                             0u,                              // flags 2
                             bytecode.GetAddressOf(),         // code
                             errors.GetAddressOf()            // errors
  );
  if (FAILED(hr) || !bytecode) {
    VALIDATION_LOG << "Failed to compile " << ShaderStageToString(stage)
                   << " shader for '" << source_name << "' (HRESULT 0x"
                   << std::hex << static_cast<uint32_t>(hr) << std::dec
                   << ") with error:\n"
                   << BlobToString(errors.Get()) << "\nShader source was:\n"
                   << std::string_view{
                          reinterpret_cast<const char*>(mapping_->GetMapping()),
                          mapping_->GetSize()};
    return nullptr;
  }

  auto compiled = std::make_shared<CompiledShaderD3D11>();
  compiled->stage = stage;
  compiled->bytecode = bytecode;

  if (!ReflectResources(procs, bytecode.Get(), compiled->resources)) {
    return nullptr;
  }

  const void* code = bytecode->GetBufferPointer();
  const SIZE_T code_size = bytecode->GetBufferSize();
  switch (stage) {
    case ShaderStage::kVertex:
      hr = device->CreateVertexShader(code, code_size, nullptr,
                                      compiled->vertex_shader.GetAddressOf());
      SetD3D11DebugName(compiled->vertex_shader.Get(), source_name);
      break;
    case ShaderStage::kFragment:
      hr = device->CreatePixelShader(code, code_size, nullptr,
                                     compiled->pixel_shader.GetAddressOf());
      SetD3D11DebugName(compiled->pixel_shader.Get(), source_name);
      break;
    case ShaderStage::kCompute:
      hr = device->CreateComputeShader(code, code_size, nullptr,
                                       compiled->compute_shader.GetAddressOf());
      SetD3D11DebugName(compiled->compute_shader.Get(), source_name);
      break;
    case ShaderStage::kUnknown:
      hr = E_INVALIDARG;
      break;
  }
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not create " << ShaderStageToString(stage)
                   << " shader object for '" << source_name << "' (HRESULT 0x"
                   << std::hex << static_cast<uint32_t>(hr) << ").";
    return nullptr;
  }

  return compiled;
}

}  // namespace impeller
