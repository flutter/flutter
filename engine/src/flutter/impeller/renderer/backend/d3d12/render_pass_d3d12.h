// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_RENDER_PASS_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_RENDER_PASS_D3D12_H_

#include <array>
#include <memory>

#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/render_pass.h"

namespace impeller {

class CommandBufferD3D12;
class DeviceBufferD3D12;
class PipelineD3D12;
class RootSignatureD3D12;
class SamplerD3D12;
class TextureD3D12;

/// Records each command straight into the command list as the renderer sets
/// it, like the Metal and Vulkan backends. Resource bindings are collected
/// and written as root parameters at draw time, since the renderer may bind
/// before it picks the pipeline whose root signature they belong to.
class RenderPassD3D12 final : public RenderPass {
 public:
  ~RenderPassD3D12() override;

 private:
  friend class CommandBufferD3D12;

  static constexpr size_t kMaxVertexBuffersD3D12 = 16u;
  static constexpr size_t kMaxBindingsD3D12 = 32u;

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
  bool is_valid_ = false;
  bool has_label_ = false;

  // Per draw state.
  PipelineRef pipeline_ = PipelineRef(nullptr);
  std::array<D3D12_VERTEX_BUFFER_VIEW, kMaxVertexBuffersD3D12> vertex_views_;
  size_t vertex_view_count_ = 0u;
  D3D12_INDEX_BUFFER_VIEW index_view_ = {};
  IndexType index_type_ = IndexType::kNone;
  size_t element_count_ = 0u;
  size_t instance_count_ = 1u;
  uint64_t base_vertex_ = 0u;
  std::array<BufferBinding, kMaxBindingsD3D12> buffer_bindings_;
  size_t buffer_binding_count_ = 0u;
  std::array<TextureBinding, kMaxBindingsD3D12> texture_bindings_;
  size_t texture_binding_count_ = 0u;

  // Deduplicated list state.
  ID3D12PipelineState* bound_state_ = nullptr;
  ID3D12RootSignature* bound_root_signature_ = nullptr;
  D3D_PRIMITIVE_TOPOLOGY bound_topology_ = D3D_PRIMITIVE_TOPOLOGY_UNDEFINED;
  uint32_t bound_stencil_reference_ = 0u;

  RenderPassD3D12(const std::shared_ptr<const Context>& context,
                  const RenderTarget& target,
                  std::shared_ptr<CommandBufferD3D12> command_buffer);

  bool Begin();

  void ResetDrawState();

  bool ApplyBindings(const RootSignatureD3D12& root_signature);

  // |RenderPass|
  bool IsValid() const override;

  // |RenderPass|
  void OnSetLabel(std::string_view label) override;

  // |RenderPass|
  bool OnEncodeCommands(const Context& context) const override;

  // |RenderPass|
  void SetPipeline(PipelineRef pipeline) override;

  // |RenderPass|
  void SetCommandLabel(std::string_view label) override;

  // |RenderPass|
  void SetStencilReference(uint32_t value) override;

  // |RenderPass|
  void SetBaseVertex(uint64_t value) override;

  // |RenderPass|
  void SetViewport(Viewport viewport) override;

  // |RenderPass|
  void SetScissor(IRect32 scissor) override;

  // |RenderPass|
  void SetElementCount(size_t count) override;

  // |RenderPass|
  void SetInstanceCount(size_t count) override;

  // |RenderPass|
  bool SetVertexBuffer(BufferView vertex_buffers[],
                       size_t vertex_buffer_count) override;

  // |RenderPass|
  bool SetIndexBuffer(BufferView index_buffer, IndexType index_type) override;

  // |RenderPass|
  absl::Status Draw() override;

  // |RenderPass|
  bool BindResource(ShaderStage stage,
                    DescriptorType type,
                    const ShaderUniformSlot& slot,
                    const ShaderMetadata* metadata,
                    BufferView view) override;

  // |RenderPass|
  bool BindResource(ShaderStage stage,
                    DescriptorType type,
                    const SampledImageSlot& slot,
                    const ShaderMetadata* metadata,
                    std::shared_ptr<const Texture> texture,
                    raw_ptr<const Sampler> sampler) override;

  // |RenderPass|
  bool BindDynamicResource(ShaderStage stage,
                           DescriptorType type,
                           const ShaderUniformSlot& slot,
                           std::unique_ptr<ShaderMetadata> metadata,
                           BufferView view) override;

  // |RenderPass|
  bool BindDynamicResource(ShaderStage stage,
                           DescriptorType type,
                           const SampledImageSlot& slot,
                           std::unique_ptr<ShaderMetadata> metadata,
                           std::shared_ptr<const Texture> texture,
                           raw_ptr<const Sampler> sampler) override;

  bool BindBuffer(DescriptorType type, size_t binding, BufferView view);

  bool BindTexture(size_t binding,
                   const std::shared_ptr<const Texture>& texture,
                   raw_ptr<const Sampler> sampler);

  RenderPassD3D12(const RenderPassD3D12&) = delete;
  RenderPassD3D12& operator=(const RenderPassD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_RENDER_PASS_D3D12_H_
