// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMPUTE_PASS_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMPUTE_PASS_D3D12_H_

#include <memory>
#include <string>
#include <vector>

#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/compute_pass.h"

namespace impeller {

class CommandBufferD3D12;
class DeviceBufferD3D12;
class RootSignatureD3D12;
class SamplerD3D12;
class TextureD3D12;

/// Records dispatches straight into the command list. Bindings are kept by
/// shader register and applied at each dispatch, so they persist across
/// dispatches until rebound, like the other backends.
class ComputePassD3D12 final : public ComputePass {
 public:
  // |ComputePass|
  ~ComputePassD3D12() override;

 private:
  friend class CommandBufferD3D12;

  struct BufferBinding {
    DescriptorType type = DescriptorType::kUniformBuffer;
    uint32_t shader_register = 0u;
    const DeviceBufferD3D12* buffer = nullptr;
    D3D12_GPU_VIRTUAL_ADDRESS address = 0u;
  };

  struct TextureBinding {
    uint32_t shader_register = 0u;
    const TextureD3D12* texture = nullptr;
    const SamplerD3D12* sampler = nullptr;
  };

  std::shared_ptr<CommandBufferD3D12> command_buffer_;
  ID3D12GraphicsCommandList* list_ = nullptr;
  std::string label_;
  bool is_valid_ = false;
  std::shared_ptr<Pipeline<ComputePipelineDescriptor>> pipeline_;
  std::vector<BufferBinding> buffer_bindings_;
  std::vector<TextureBinding> texture_bindings_;
  bool has_label_ = false;
  /// Constant buffer slots holding the workgroup counts for shaders that read
  /// gl_NumWorkGroups, one per dispatch.
  std::shared_ptr<DeviceBuffer> num_workgroups_buffer_;
  size_t num_workgroups_used_ = 0u;

  ComputePassD3D12(std::shared_ptr<const Context> context,
                   std::shared_ptr<CommandBufferD3D12> command_buffer);

  // |ComputePass|
  bool IsValid() const override;

  // |ComputePass|
  void OnSetLabel(const std::string& label) override;

  // |ComputePass|
  bool EncodeCommands() const override;

  // |ComputePass|
  void SetCommandLabel(std::string_view label) override;

  // |ComputePass|
  void SetPipeline(const std::shared_ptr<Pipeline<ComputePipelineDescriptor>>&
                       pipeline) override;

  // |ComputePass|
  void AddBufferMemoryBarrier() override;

  // |ComputePass|
  void AddTextureMemoryBarrier() override;

  // |ComputePass|
  absl::Status Compute(std::array<uint32_t, 3> workgroup_count) override;

  // |ResourceBinder|
  bool BindResource(ShaderStage stage,
                    DescriptorType type,
                    const ShaderUniformSlot& slot,
                    const ShaderMetadata* metadata,
                    BufferView view) override;

  // |ResourceBinder|
  bool BindResource(ShaderStage stage,
                    DescriptorType type,
                    const SampledImageSlot& slot,
                    const ShaderMetadata* metadata,
                    std::shared_ptr<const Texture> texture,
                    raw_ptr<const Sampler> sampler) override;

  bool BindBuffer(DescriptorType type, size_t binding, BufferView view);

  bool BindTexture(size_t binding,
                   const std::shared_ptr<const Texture>& texture,
                   raw_ptr<const Sampler> sampler);

  /// Sets every root parameter of the signature that has a binding, with the
  /// resource transitions the dispatch needs.
  bool ApplyBindings(const RootSignatureD3D12& root_signature);

  /// Writes the workgroup counts into a fresh constant buffer slot and binds
  /// it to `parameter`.
  bool BindNumWorkgroups(uint32_t parameter,
                         std::array<uint32_t, 3> workgroup_count);

  /// Makes every unordered access write recorded so far visible to what
  /// follows.
  void RecordUnorderedAccessBarrier();

  void PopCommandLabel();

  ComputePassD3D12(const ComputePassD3D12&) = delete;

  ComputePassD3D12& operator=(const ComputePassD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMPUTE_PASS_D3D12_H_
