// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_FUNCTION_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_FUNCTION_D3D12_H_

#include <memory>
#include <string>
#include <vector>

#include "flutter/fml/mapping.h"
#include "impeller/base/backend_cast.h"
#include "impeller/renderer/shader_function.h"

namespace impeller {

/// One resource declaration in a translated shader, read off its register
/// annotation. The root signature is built from these, so the backend never
/// has to guess a binding's kind from reflection.
struct ShaderResourceD3D12 {
  enum class Kind {
    kConstantBuffer,  // register(b)
    kBufferSRV,       // ByteAddressBuffer at register(t)
    kTextureSRV,      // Texture* at register(t)
    kBufferUAV,       // RWByteAddressBuffer at register(u)
    kTextureUAV,      // RWTexture* at register(u)
    kSampler,         // register(s)
  };
  Kind kind = Kind::kConstantBuffer;
  uint32_t shader_register = 0;
  uint32_t register_space = 0;

  constexpr bool operator==(const ShaderResourceD3D12& o) const {
    return kind == o.kind && shader_register == o.shader_register &&
           register_space == o.register_space;
  }
};

/// Parses every `register(...)` annotated declaration out of HLSL text.
std::vector<ShaderResourceD3D12> ParseShaderResourcesD3D12(
    const std::string& hlsl);

/// Finds the entry point, the last function defined in the translated source.
std::string ParseEntryPointD3D12(const std::string& hlsl);

/// HLSL source plus the facts the pipeline needs to compile it. The bytecode
/// is produced per pipeline, since specialization constants are macros.
class ShaderFunctionD3D12 final
    : public ShaderFunction,
      public BackendCast<ShaderFunctionD3D12, ShaderFunction> {
 public:
  ShaderFunctionD3D12(UniqueID parent_library_id,
                      std::string name,
                      ShaderStage stage,
                      std::shared_ptr<const fml::Mapping> source);

  ~ShaderFunctionD3D12() override;

  bool IsValid() const;

  const std::string& GetSource() const;

  const std::string& GetEntryPoint() const;

  const std::vector<ShaderResourceD3D12>& GetResources() const;

  /// The thread group size of a compute shader, read off `numthreads`.
  /// Zero for other stages.
  const std::array<uint32_t, 3>& GetThreadGroupSize() const;

 private:
  std::string source_;
  std::string entry_point_;
  std::vector<ShaderResourceD3D12> resources_;
  std::array<uint32_t, 3> thread_group_size_ = {0u, 0u, 0u};

  ShaderFunctionD3D12(const ShaderFunctionD3D12&) = delete;
  ShaderFunctionD3D12& operator=(const ShaderFunctionD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_SHADER_FUNCTION_D3D12_H_
