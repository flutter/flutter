// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/render_pass_d3d12.h"

#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/backend/d3d12/device_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/backend/d3d12/pipeline_d3d12.h"
#include "impeller/renderer/backend/d3d12/root_signature_d3d12.h"
#include "impeller/renderer/backend/d3d12/sampler_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"
#include "impeller/renderer/pipeline_library.h"

namespace impeller {

static D3D12_VIEWPORT ToD3D12Viewport(const Viewport& viewport) {
  D3D12_VIEWPORT result = {};
  result.TopLeftX = viewport.rect.GetX();
  result.TopLeftY = viewport.rect.GetY();
  result.Width = viewport.rect.GetWidth();
  result.Height = viewport.rect.GetHeight();
  result.MinDepth = viewport.depth_range.z_near;
  result.MaxDepth = viewport.depth_range.z_far;
  return result;
}

static D3D12_RECT ToD3D12Rect(const IRect32& rect) {
  D3D12_RECT result = {};
  result.left = rect.GetX();
  result.top = rect.GetY();
  result.right = rect.GetX() + rect.GetWidth();
  result.bottom = rect.GetY() + rect.GetHeight();
  return result;
}

RenderPassD3D12::RenderPassD3D12(
    const std::shared_ptr<const Context>& context,
    const RenderTarget& target,
    std::shared_ptr<CommandBufferD3D12> command_buffer)
    : RenderPass(context, target), command_buffer_(std::move(command_buffer)) {
  list_ = command_buffer_->GetCommandList();
  if (!list_) {
    return;
  }
  is_valid_ = Begin();
}

RenderPassD3D12::~RenderPassD3D12() = default;

bool RenderPassD3D12::Begin() {
  std::array<D3D12_CPU_DESCRIPTOR_HANDLE,
             D3D12_SIMULTANEOUS_RENDER_TARGET_COUNT>
      rtvs = {};
  size_t rtv_count = 0u;
  bool ok = true;

  render_target_.IterateAllColorAttachments(
      [&](size_t index, const ColorAttachment& attachment) -> bool {
        if (index >= rtvs.size() || !attachment.texture) {
          ok = false;
          return false;
        }
        command_buffer_->Track(attachment.texture);
        command_buffer_->Track(attachment.resolve_texture);
        auto& texture = TextureD3D12::Cast(*attachment.texture);
        texture.TransitionTo(list_, D3D12_RESOURCE_STATE_RENDER_TARGET);
        const D3D12_CPU_DESCRIPTOR_HANDLE rtv =
            texture.GetRenderTargetView(attachment.mip_level, attachment.slice);
        if (rtv.ptr == 0u) {
          ok = false;
          return false;
        }
        switch (attachment.load_action) {
          case LoadAction::kClear: {
            const float color[4] = {
                attachment.clear_color.red, attachment.clear_color.green,
                attachment.clear_color.blue, attachment.clear_color.alpha};
            list_->ClearRenderTargetView(rtv, color, 0u, nullptr);
            break;
          }
          case LoadAction::kDontCare: {
            D3D12_DISCARD_REGION region = {};
            region.FirstSubresource = texture.GetSubresourceIndex(
                attachment.mip_level, attachment.slice);
            region.NumSubresources = 1u;
            list_->DiscardResource(texture.GetResource(), &region);
            break;
          }
          case LoadAction::kLoad:
            break;
        }
        rtvs[index] = rtv;
        rtv_count = std::max(rtv_count, index + 1u);
        return true;
      });
  if (!ok) {
    VALIDATION_LOG << "Could not set up color attachments.";
    return false;
  }

  D3D12_CPU_DESCRIPTOR_HANDLE dsv = {};
  const auto& depth = render_target_.GetDepthAttachment();
  const auto& stencil = render_target_.GetStencilAttachment();
  const Attachment* depth_stencil =
      depth.has_value()     ? static_cast<const Attachment*>(&depth.value())
      : stencil.has_value() ? static_cast<const Attachment*>(&stencil.value())
                            : nullptr;
  if (depth_stencil && depth_stencil->texture) {
    command_buffer_->Track(depth_stencil->texture);
    auto& texture = TextureD3D12::Cast(*depth_stencil->texture);
    texture.TransitionTo(list_, D3D12_RESOURCE_STATE_DEPTH_WRITE);
    dsv = texture.GetDepthStencilView(depth_stencil->mip_level,
                                      depth_stencil->slice);
    if (dsv.ptr == 0u) {
      VALIDATION_LOG << "Could not create a depth stencil view.";
      return false;
    }
    D3D12_CLEAR_FLAGS clear_flags = {};
    if (depth.has_value() && depth->load_action == LoadAction::kClear) {
      clear_flags |= D3D12_CLEAR_FLAG_DEPTH;
    }
    if (stencil.has_value() && stencil->load_action == LoadAction::kClear) {
      clear_flags |= D3D12_CLEAR_FLAG_STENCIL;
    }
    if (clear_flags) {
      list_->ClearDepthStencilView(
          dsv, clear_flags,
          depth.has_value() ? static_cast<float>(depth->clear_depth) : 0.0f,
          stencil.has_value() ? static_cast<UINT8>(stencil->clear_stencil) : 0u,
          0u, nullptr);
    }
  }

  list_->OMSetRenderTargets(static_cast<UINT>(rtv_count), rtvs.data(), FALSE,
                            dsv.ptr ? &dsv : nullptr);

  const ISize size = render_target_.GetRenderTargetSize();
  SetViewport(Viewport{.rect = Rect::MakeSize(size)});
  SetScissor(IRect32::MakeSize(size));
  list_->OMSetStencilRef(0u);
  bound_stencil_reference_ = 0u;
  return true;
}

bool RenderPassD3D12::IsValid() const {
  return is_valid_;
}

void RenderPassD3D12::OnSetLabel(std::string_view label) {}

void RenderPassD3D12::ResetDrawState() {
  pipeline_ = PipelineRef(nullptr);
  vertex_view_count_ = 0u;
  index_type_ = IndexType::kNone;
  index_view_ = {};
  element_count_ = 0u;
  instance_count_ = 1u;
  base_vertex_ = 0u;
  buffer_binding_count_ = 0u;
  texture_binding_count_ = 0u;
}

void RenderPassD3D12::SetPipeline(PipelineRef pipeline) {
  pipeline_ = pipeline;
  if (pipeline_) {
    context_->GetPipelineLibrary()->LogPipelineUsage(pipeline->GetDescriptor());
  }
}

void RenderPassD3D12::SetCommandLabel(std::string_view label) {
#ifdef IMPELLER_DEBUG
  command_buffer_->BeginDebugEvent(label);
  has_label_ = true;
#endif  // IMPELLER_DEBUG
}

void RenderPassD3D12::SetStencilReference(uint32_t value) {
  if (bound_stencil_reference_ == value) {
    return;
  }
  bound_stencil_reference_ = value;
  list_->OMSetStencilRef(value);
}

void RenderPassD3D12::SetBaseVertex(uint64_t value) {
  base_vertex_ = value;
}

void RenderPassD3D12::SetViewport(Viewport viewport) {
  const D3D12_VIEWPORT d3d_viewport = ToD3D12Viewport(viewport);
  list_->RSSetViewports(1u, &d3d_viewport);
}

void RenderPassD3D12::SetScissor(IRect32 scissor) {
  const D3D12_RECT rect = ToD3D12Rect(scissor);
  list_->RSSetScissorRects(1u, &rect);
}

void RenderPassD3D12::SetElementCount(size_t count) {
  element_count_ = count;
}

void RenderPassD3D12::SetInstanceCount(size_t count) {
  instance_count_ = count;
}

bool RenderPassD3D12::SetVertexBuffer(BufferView vertex_buffers[],
                                      size_t vertex_buffer_count) {
  if (!ValidateVertexBuffers(vertex_buffers, vertex_buffer_count)) {
    return false;
  }
  if (vertex_buffer_count > kMaxVertexBuffersD3D12) {
    VALIDATION_LOG << "Too many vertex buffers.";
    return false;
  }
  for (size_t i = 0; i < vertex_buffer_count; i++) {
    const auto& buffer =
        DeviceBufferD3D12::Cast(*vertex_buffers[i].GetBuffer());
    buffer.TransitionTo(list_, D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
    const Range range = vertex_buffers[i].GetRange();
    vertex_views_[i].BufferLocation = buffer.GetGPUAddress() + range.offset;
    vertex_views_[i].SizeInBytes = static_cast<UINT>(range.length);
    // The stride comes from the pipeline at draw time.
    vertex_views_[i].StrideInBytes = 0u;
    if (auto device_buffer = vertex_buffers[i].TakeBuffer()) {
      command_buffer_->Track(std::move(device_buffer));
    }
  }
  vertex_view_count_ = vertex_buffer_count;
  return true;
}

bool RenderPassD3D12::SetIndexBuffer(BufferView index_buffer,
                                     IndexType index_type) {
  if (!ValidateIndexBuffer(index_buffer, index_type)) {
    return false;
  }
  index_type_ = index_type;
  if (index_type == IndexType::kNone) {
    index_view_ = {};
    return true;
  }
  if (!index_buffer || !index_buffer.GetBuffer()) {
    VALIDATION_LOG << "Invalid index buffer.";
    return false;
  }
  const auto& buffer = DeviceBufferD3D12::Cast(*index_buffer.GetBuffer());
  buffer.TransitionTo(list_, D3D12_RESOURCE_STATE_INDEX_BUFFER);
  const Range range = index_buffer.GetRange();
  index_view_.BufferLocation = buffer.GetGPUAddress() + range.offset;
  index_view_.SizeInBytes = static_cast<UINT>(range.length);
  index_view_.Format = ToDXGIIndexFormat(index_type);
  if (auto device_buffer = index_buffer.TakeBuffer()) {
    command_buffer_->Track(std::move(device_buffer));
  }
  return true;
}

bool RenderPassD3D12::ApplyBindings(const RootSignatureD3D12& root_signature) {
  for (size_t i = 0; i < buffer_binding_count_; i++) {
    const BufferBinding& binding = buffer_bindings_[i];
    switch (binding.type) {
      case DescriptorType::kUniformBuffer: {
        auto parameter = root_signature.FindParameter(
            ShaderResourceD3D12::Kind::kConstantBuffer,
            binding.shader_register);
        if (!parameter.has_value()) {
          // The compiler dropped an unused block. Nothing to bind.
          break;
        }
        binding.buffer->TransitionTo(
            list_, D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
        list_->SetGraphicsRootConstantBufferView(parameter.value(),
                                                 binding.address);
        break;
      }
      case DescriptorType::kStorageBuffer: {
        if (auto parameter = root_signature.FindParameter(
                ShaderResourceD3D12::Kind::kBufferSRV, binding.shader_register);
            parameter.has_value()) {
          binding.buffer->TransitionTo(list_, kShaderReadStateD3D12);
          list_->SetGraphicsRootShaderResourceView(parameter.value(),
                                                   binding.address);
        } else if (auto uav = root_signature.FindParameter(
                       ShaderResourceD3D12::Kind::kBufferUAV,
                       binding.shader_register);
                   uav.has_value()) {
          binding.buffer->TransitionTo(list_,
                                       D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
          list_->SetGraphicsRootUnorderedAccessView(uav.value(),
                                                    binding.address);
        }
        break;
      }
      case DescriptorType::kSampler:
      case DescriptorType::kSampledImage:
      case DescriptorType::kImage:
      case DescriptorType::kInputAttachment:
        break;
    }
  }

  for (size_t i = 0; i < texture_binding_count_; i++) {
    const TextureBinding& binding = texture_bindings_[i];
    if (auto parameter = root_signature.FindParameter(
            ShaderResourceD3D12::Kind::kTextureSRV, binding.shader_register);
        parameter.has_value()) {
      const D3D12_GPU_DESCRIPTOR_HANDLE srv =
          binding.texture->GetShaderResourceView();
      if (srv.ptr == 0u) {
        return false;
      }
      list_->SetGraphicsRootDescriptorTable(parameter.value(), srv);
    }
    if (auto parameter = root_signature.FindParameter(
            ShaderResourceD3D12::Kind::kSampler, binding.shader_register);
        parameter.has_value()) {
      list_->SetGraphicsRootDescriptorTable(parameter.value(),
                                            binding.sampler->GetGPUHandle());
    }
  }
  return true;
}

absl::Status RenderPassD3D12::Draw() {
  if (!pipeline_) {
    ResetDrawState();
    return absl::Status(absl::StatusCode::kCancelled,
                        "No valid pipeline is bound to the RenderPass.");
  }
  const auto& pipeline = PipelineD3D12::Cast(*pipeline_);
  const auto& root_signature = pipeline.GetRootSignature();
  if (!root_signature) {
    ResetDrawState();
    return absl::Status(absl::StatusCode::kCancelled,
                        "The pipeline has no root signature.");
  }

  if (root_signature->Get() != bound_root_signature_) {
    bound_root_signature_ = root_signature->Get();
    list_->SetGraphicsRootSignature(bound_root_signature_);
  }
  ID3D12PipelineState* state = pipeline.GetPipelineState(index_type_);
  if (state != bound_state_) {
    bound_state_ = state;
    list_->SetPipelineState(state);
  }
  const D3D_PRIMITIVE_TOPOLOGY topology = pipeline.GetTopology();
  if (topology != bound_topology_) {
    bound_topology_ = topology;
    list_->IASetPrimitiveTopology(topology);
  }

  if (!ApplyBindings(*root_signature)) {
    ResetDrawState();
    return absl::Status(absl::StatusCode::kCancelled,
                        "Could not bind the draw's resources.");
  }

  if (vertex_view_count_ > 0u) {
    for (size_t i = 0; i < vertex_view_count_; i++) {
      vertex_views_[i].StrideInBytes =
          pipeline.GetVertexStride(static_cast<uint32_t>(i));
    }
    list_->IASetVertexBuffers(0u, static_cast<UINT>(vertex_view_count_),
                              vertex_views_.data());
  }

  if (index_type_ == IndexType::kNone || index_type_ == IndexType::kUnknown) {
    list_->DrawInstanced(static_cast<UINT>(element_count_),
                         static_cast<UINT>(instance_count_),
                         static_cast<UINT>(base_vertex_), 0u);
  } else {
    list_->IASetIndexBuffer(&index_view_);
    list_->DrawIndexedInstanced(static_cast<UINT>(element_count_),
                                static_cast<UINT>(instance_count_), 0u,
                                static_cast<INT>(base_vertex_), 0u);
  }

#ifdef IMPELLER_DEBUG
  if (has_label_) {
    command_buffer_->EndDebugEvent();
  }
#endif  // IMPELLER_DEBUG
  has_label_ = false;
  ResetDrawState();
  return absl::OkStatus();
}

bool RenderPassD3D12::BindBuffer(DescriptorType type,
                                 size_t binding,
                                 BufferView view) {
  if (!view || !view.GetBuffer()) {
    return false;
  }
  if (buffer_binding_count_ >= kMaxBindingsD3D12) {
    VALIDATION_LOG << "Too many buffer bindings in one draw.";
    return false;
  }
  const auto& buffer = DeviceBufferD3D12::Cast(*view.GetBuffer());
  BufferBinding& entry = buffer_bindings_[buffer_binding_count_++];
  entry.type = type;
  entry.shader_register = static_cast<uint32_t>(binding);
  entry.buffer = &buffer;
  entry.address = buffer.GetGPUAddress() + view.GetRange().offset;
  if (auto device_buffer = view.TakeBuffer()) {
    command_buffer_->Track(std::move(device_buffer));
  }
  return true;
}

bool RenderPassD3D12::BindTexture(size_t binding,
                                  const std::shared_ptr<const Texture>& texture,
                                  raw_ptr<const Sampler> sampler) {
  if (!texture || !texture->IsValid() || !sampler) {
    return false;
  }
  if (texture_binding_count_ >= kMaxBindingsD3D12) {
    VALIDATION_LOG << "Too many texture bindings in one draw.";
    return false;
  }
  const auto& texture_d3d12 = TextureD3D12::Cast(*texture);
  // The texture may have been rendered to earlier in this command list.
  texture_d3d12.TransitionTo(list_, kShaderReadStateD3D12);
  command_buffer_->Track(texture);

  TextureBinding& entry = texture_bindings_[texture_binding_count_++];
  entry.shader_register = static_cast<uint32_t>(binding);
  entry.texture = &texture_d3d12;
  entry.sampler = &SamplerD3D12::Cast(*sampler);
  return true;
}

bool RenderPassD3D12::BindResource(ShaderStage stage,
                                   DescriptorType type,
                                   const ShaderUniformSlot& slot,
                                   const ShaderMetadata* metadata,
                                   BufferView view) {
  return BindBuffer(type, slot.binding, std::move(view));
}

bool RenderPassD3D12::BindDynamicResource(
    ShaderStage stage,
    DescriptorType type,
    const ShaderUniformSlot& slot,
    std::unique_ptr<ShaderMetadata> metadata,
    BufferView view) {
  return BindBuffer(type, slot.binding, std::move(view));
}

bool RenderPassD3D12::BindResource(ShaderStage stage,
                                   DescriptorType type,
                                   const SampledImageSlot& slot,
                                   const ShaderMetadata* metadata,
                                   std::shared_ptr<const Texture> texture,
                                   raw_ptr<const Sampler> sampler) {
  return BindTexture(slot.binding, texture, sampler);
}

bool RenderPassD3D12::BindDynamicResource(
    ShaderStage stage,
    DescriptorType type,
    const SampledImageSlot& slot,
    std::unique_ptr<ShaderMetadata> metadata,
    std::shared_ptr<const Texture> texture,
    raw_ptr<const Sampler> sampler) {
  return BindTexture(slot.binding, texture, sampler);
}

bool RenderPassD3D12::OnEncodeCommands(const Context& context) const {
  // Resolve multisampled color and leave every attachment readable. A
  // texture owned elsewhere (a swapchain back buffer, an embedder backing
  // store) is handed back in the common state, which is what its owner
  // expects and is also the present state.
  const auto finished_state = [](const TextureD3D12& texture) {
    return texture.IsWrapped() ? D3D12_RESOURCE_STATE_COMMON
                               : kShaderReadStateD3D12;
  };
  render_target_.IterateAllColorAttachments(
      [&](size_t index, const ColorAttachment& attachment) -> bool {
        auto& color = TextureD3D12::Cast(*attachment.texture);
        if (attachment.resolve_texture) {
          auto& resolve = TextureD3D12::Cast(*attachment.resolve_texture);
          color.TransitionTo(list_, D3D12_RESOURCE_STATE_RESOLVE_SOURCE);
          resolve.TransitionTo(list_, D3D12_RESOURCE_STATE_RESOLVE_DEST);
          list_->ResolveSubresource(resolve.GetResource(),
                                    resolve.GetSubresourceIndex(
                                        attachment.mip_level, attachment.slice),
                                    color.GetResource(), 0u,
                                    resolve.GetDXGIFormat());
          resolve.TransitionTo(list_, finished_state(resolve));
          if (CanDiscardAttachmentWhenDone(attachment.store_action)) {
            color.TransitionTo(list_, D3D12_RESOURCE_STATE_RENDER_TARGET);
            list_->DiscardResource(color.GetResource(), nullptr);
          }
        } else {
          color.TransitionTo(list_, finished_state(color));
        }
        return true;
      });
  return true;
}

}  // namespace impeller
