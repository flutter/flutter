// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_ROOT_SIGNATURE_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_ROOT_SIGNATURE_D3D12_H_

#include <memory>
#include <optional>
#include <unordered_map>
#include <vector>

#include "impeller/base/thread.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/backend/d3d12/shader_function_d3d12.h"

namespace impeller {

/// A root parameter and the shader resource it feeds.
struct RootBindingD3D12 {
  ShaderResourceD3D12 resource;
  uint32_t root_parameter_index = 0;
};

/// The root signature for one set of shader resources. Constant buffers and
/// raw buffers are root descriptors, each texture and sampler is a one entry
/// descriptor table pointing straight at the view's permanent slot.
class RootSignatureD3D12 {
 public:
  RootSignatureD3D12(const ComPtr<ID3D12Device>& device,
                     std::vector<ShaderResourceD3D12> resources,
                     bool graphics);

  ~RootSignatureD3D12();

  bool IsValid() const;

  ID3D12RootSignature* Get() const;

  const std::vector<RootBindingD3D12>& GetBindings() const;

  std::optional<uint32_t> FindParameter(ShaderResourceD3D12::Kind kind,
                                        uint32_t shader_register,
                                        uint32_t register_space = 0u) const;

  /// The parameter for the num workgroups constant buffer that compute
  /// shaders using gl_NumWorkGroups declare in register space 1.
  std::optional<uint32_t> GetNumWorkgroupsParameter() const;

 private:
  ComPtr<ID3D12RootSignature> root_signature_;
  std::vector<RootBindingD3D12> bindings_;

  RootSignatureD3D12(const RootSignatureD3D12&) = delete;
  RootSignatureD3D12& operator=(const RootSignatureD3D12&) = delete;
};

/// Shares root signatures between pipelines whose shaders declare the same
/// resources, which in practice is most pipelines.
class RootSignatureCacheD3D12 {
 public:
  explicit RootSignatureCacheD3D12(ComPtr<ID3D12Device> device);

  ~RootSignatureCacheD3D12();

  /// Merges the resources of every stage and returns the shared signature.
  std::shared_ptr<RootSignatureD3D12> Get(
      const std::vector<const ShaderFunctionD3D12*>& functions,
      bool graphics);

 private:
  ComPtr<ID3D12Device> device_;
  Mutex mutex_;
  std::unordered_map<std::string, std::shared_ptr<RootSignatureD3D12>> cache_
      IPLR_GUARDED_BY(mutex_);

  RootSignatureCacheD3D12(const RootSignatureCacheD3D12&) = delete;
  RootSignatureCacheD3D12& operator=(const RootSignatureCacheD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_ROOT_SIGNATURE_D3D12_H_
