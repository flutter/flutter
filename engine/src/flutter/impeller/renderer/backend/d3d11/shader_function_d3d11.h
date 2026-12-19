// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SHADER_FUNCTION_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SHADER_FUNCTION_D3D11_H_

#include <memory>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

#include "flutter/fml/mapping.h"
#include "impeller/base/backend_cast.h"
#include "impeller/geometry/scalar.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/shader_function.h"

namespace impeller {

class ShaderLibraryD3D11;

//------------------------------------------------------------------------------
/// @brief      The location of a constant buffer in a compiled shader.
///
struct ConstantBufferBindingD3D11 {
  /// The `b` register the constant buffer is bound to.
  UINT slot = 0u;
  /// The size of the constant buffer declared by the shader, in bytes.
  UINT size = 0u;
};

//------------------------------------------------------------------------------
/// @brief      The resources used by a compiled shader, keyed by name, as
///             reflected from the compiled bytecode.
///
///             Resources that the shader compiler optimized out are absent.
///
struct ShaderResourcesD3D11 {
  /// Constant buffers (`cbuffer`), keyed by the uniform block name.
  std::unordered_map<std::string, ConstantBufferBindingD3D11> constant_buffers;
  /// Shader resource views (textures and buffers), keyed by name, mapping to
  /// the `t` register.
  std::unordered_map<std::string, UINT> shader_resources;
  /// Samplers, keyed by name, mapping to the `s` register.
  std::unordered_map<std::string, UINT> samplers;
};

//------------------------------------------------------------------------------
/// @brief      A shader compiled for a specific device and set of
///             specialization constants.
///
struct CompiledShaderD3D11 {
  ShaderStage stage = ShaderStage::kUnknown;
  Microsoft::WRL::ComPtr<ID3DBlob> bytecode;
  Microsoft::WRL::ComPtr<ID3D11VertexShader> vertex_shader;
  Microsoft::WRL::ComPtr<ID3D11PixelShader> pixel_shader;
  Microsoft::WRL::ComPtr<ID3D11ComputeShader> compute_shader;
  ShaderResourcesD3D11 resources;
};

//------------------------------------------------------------------------------
/// @brief      A shader function whose HLSL source is compiled lazily, the
///             first time a pipeline using it is created.
///
///             Compilations are cached per device and set of specialization
///             constants, so pipeline variants that only differ in fixed
///             function state share the compiled shader.
///
class ShaderFunctionD3D11 final
    : public ShaderFunction,
      public BackendCast<ShaderFunctionD3D11, ShaderFunction> {
 public:
  // |ShaderFunction|
  ~ShaderFunctionD3D11() override;

  //----------------------------------------------------------------------------
  /// @return     The HLSL source code of the function.
  ///
  const std::shared_ptr<const fml::Mapping>& GetSourceMapping() const;

  //----------------------------------------------------------------------------
  /// @brief      Compiles the function with D3DCompile and creates the shader
  ///             object, or returns a previous compilation result.
  ///
  ///             Thread safe. May be called from any thread.
  ///
  /// @param[in]  device                    The device to create the shader
  ///                                       object on.
  /// @param[in]  specialization_constants  The values of the specialization
  ///                                       constants, passed to the HLSL
  ///                                       source as
  ///                                       `SPIRV_CROSS_CONSTANT_ID_<n>`
  ///                                       defines.
  /// @param[in]  label                     A label used in error messages.
  ///
  /// @return     The compiled shader, or nullptr if compilation failed.
  ///
  std::shared_ptr<const CompiledShaderD3D11> GetOrCompile(
      ID3D11Device* device,
      const std::vector<Scalar>& specialization_constants,
      std::string_view label) const;

 private:
  friend ShaderLibraryD3D11;

  struct CacheKey {
    ID3D11Device* device = nullptr;
    std::vector<Scalar> specialization_constants;

    bool operator==(const CacheKey& other) const {
      return device == other.device &&
             specialization_constants == other.specialization_constants;
    }
  };

  std::shared_ptr<const fml::Mapping> mapping_;
  mutable std::mutex cache_mutex_;
  // Linear search is fine; there are very few entries per function.
  mutable std::vector<
      std::pair<CacheKey, std::shared_ptr<const CompiledShaderD3D11>>>
      cache_;

  ShaderFunctionD3D11(UniqueID library_id,
                      ShaderStage stage,
                      std::string name,
                      std::shared_ptr<const fml::Mapping> mapping);

  std::shared_ptr<const CompiledShaderD3D11> Compile(
      ID3D11Device* device,
      const std::vector<Scalar>& specialization_constants,
      std::string_view label) const;

  ShaderFunctionD3D11(const ShaderFunctionD3D11&) = delete;

  ShaderFunctionD3D11& operator=(const ShaderFunctionD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_SHADER_FUNCTION_D3D11_H_
