// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/render_pass_d3d11.h"

#include <algorithm>
#include <array>
#include <mutex>
#include <optional>

#include "flutter/fml/closure.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d11/context_d3d11.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/backend/d3d11/device_buffer_d3d11.h"
#include "impeller/renderer/backend/d3d11/formats_d3d11.h"
#include "impeller/renderer/backend/d3d11/pipeline_d3d11.h"
#include "impeller/renderer/backend/d3d11/pipeline_library_d3d11.h"
#include "impeller/renderer/backend/d3d11/sampler_d3d11.h"
#include "impeller/renderer/backend/d3d11/texture_d3d11.h"
#include "impeller/renderer/command.h"

namespace impeller {

RenderPassD3D11::RenderPassD3D11(std::shared_ptr<const Context> context,
                                 const RenderTarget& target)
    : RenderPass(std::move(context), target) {
  is_valid_ = context_ && context_->IsValid() &&
              context_->GetBackendType() == Context::BackendType::kD3D11;
}

// |RenderPass|
RenderPassD3D11::~RenderPassD3D11() = default;

// |RenderPass|
bool RenderPassD3D11::IsValid() const {
  return is_valid_;
}

// |RenderPass|
void RenderPassD3D11::OnSetLabel(std::string_view label) {
  label_ = std::string{label};
}

// |RenderPass|
bool RenderPassD3D11::BindResource(ShaderStage stage,
                                   DescriptorType type,
                                   const ShaderUniformSlot& slot,
                                   const ShaderMetadata* metadata,
                                   BufferView view) {
  if (!RenderPass::BindResource(stage, type, slot, metadata, std::move(view))) {
    return false;
  }
  buffer_bindings_.push_back(
      {stage, slot.name != nullptr ? std::string{slot.name} : std::string{}});
  return true;
}

// |RenderPass|
bool RenderPassD3D11::BindResource(ShaderStage stage,
                                   DescriptorType type,
                                   const SampledImageSlot& slot,
                                   const ShaderMetadata* metadata,
                                   std::shared_ptr<const Texture> texture,
                                   raw_ptr<const Sampler> sampler) {
  if (!RenderPass::BindResource(stage, type, slot, metadata, std::move(texture),
                                sampler)) {
    return false;
  }
  texture_bindings_.push_back(
      {stage, slot.name != nullptr ? std::string{slot.name} : std::string{}});
  return true;
}

// |RenderPass|
bool RenderPassD3D11::BindDynamicResource(
    ShaderStage stage,
    DescriptorType type,
    const SampledImageSlot& slot,
    std::unique_ptr<ShaderMetadata> metadata,
    std::shared_ptr<const Texture> texture,
    raw_ptr<const Sampler> sampler) {
  std::string name =
      slot.name != nullptr ? std::string{slot.name} : std::string{};
  if (!RenderPass::BindDynamicResource(stage, type, slot, std::move(metadata),
                                       std::move(texture), sampler)) {
    return false;
  }
  texture_bindings_.push_back({stage, std::move(name)});
  return true;
}

// |RenderPass|
bool RenderPassD3D11::BindDynamicResource(
    ShaderStage stage,
    DescriptorType type,
    const ShaderUniformSlot& slot,
    std::unique_ptr<ShaderMetadata> metadata,
    BufferView view) {
  std::string name =
      slot.name != nullptr ? std::string{slot.name} : std::string{};
  if (!RenderPass::BindDynamicResource(stage, type, slot, std::move(metadata),
                                       std::move(view))) {
    return false;
  }
  buffer_bindings_.push_back({stage, std::move(name)});
  return true;
}

namespace {

constexpr UINT kMaxColorAttachments = D3D11_SIMULTANEOUS_RENDER_TARGET_COUNT;
constexpr UINT kMaxShaderResources =
    D3D11_COMMONSHADER_INPUT_RESOURCE_SLOT_COUNT;

D3D11_VIEWPORT ToD3D11Viewport(const Viewport& viewport) {
  D3D11_VIEWPORT result = {};
  result.TopLeftX = viewport.rect.GetX();
  result.TopLeftY = viewport.rect.GetY();
  result.Width = viewport.rect.GetWidth();
  result.Height = viewport.rect.GetHeight();
  result.MinDepth = viewport.depth_range.z_near;
  result.MaxDepth = viewport.depth_range.z_far;
  return result;
}

D3D11_RECT ToD3D11Rect(const IRect32& rect) {
  D3D11_RECT result = {};
  result.left = static_cast<LONG>(rect.GetLeft());
  result.top = static_cast<LONG>(rect.GetTop());
  result.right = static_cast<LONG>(rect.GetRight());
  result.bottom = static_cast<LONG>(rect.GetBottom());
  return result;
}

/// Looks up a resource by the name the binding was made with, falling back to
/// the name in the shader metadata.
template <class Map>
const typename Map::mapped_type* FindResource(const Map& map,
                                              const std::string& name,
                                              const ShaderMetadata* metadata) {
  if (auto found = map.find(name); found != map.end()) {
    return &found->second;
  }
  if (metadata != nullptr && metadata->name != name) {
    if (auto found = map.find(metadata->name); found != map.end()) {
      return &found->second;
    }
  }
  return nullptr;
}

/// The per-stage shader resource view slots that were bound during the pass,
/// so they can be unbound at the end of it.
struct BoundShaderResources {
  UINT vertex_count = 0u;
  UINT fragment_count = 0u;

  void Track(ShaderStage stage, UINT slot) {
    if (stage == ShaderStage::kVertex) {
      vertex_count = std::max(vertex_count, slot + 1u);
    } else if (stage == ShaderStage::kFragment) {
      fragment_count = std::max(fragment_count, slot + 1u);
    }
  }

  void Unbind(ID3D11DeviceContext* context) const {
    std::array<ID3D11ShaderResourceView*, kMaxShaderResources> null_views = {};
    if (vertex_count > 0u) {
      context->VSSetShaderResources(0u, vertex_count, null_views.data());
    }
    if (fragment_count > 0u) {
      context->PSSetShaderResources(0u, fragment_count, null_views.data());
    }
  }
};

}  // namespace

// |RenderPass|
bool RenderPassD3D11::OnEncodeCommands(const Context& context) const {
  TRACE_EVENT0("impeller", "RenderPassD3D11::OnEncodeCommands");
  if (!IsValid()) {
    return false;
  }
  if (buffer_bindings_.size() != bound_buffers_.size() ||
      texture_bindings_.size() != bound_textures_.size()) {
    VALIDATION_LOG << "Render pass resource bindings are inconsistent.";
    return false;
  }

  const ContextD3D11& context_d3d11 = ContextD3D11::Cast(context);
  ID3D11Device* device = context_d3d11.GetDevice();
  const std::shared_ptr<PipelineLibrary> pipeline_library =
      context.GetPipelineLibrary();
  if (device == nullptr || !pipeline_library) {
    return false;
  }
  ConstantBufferPoolD3D11& constant_buffers =
      PipelineLibraryD3D11::Cast(*pipeline_library).GetConstantBufferPool();

  std::scoped_lock lock(context_d3d11.GetDeviceContextMutex());
  ID3D11DeviceContext* device_context = context_d3d11.GetDeviceContext();
  if (device_context == nullptr) {
    return false;
  }

#ifdef IMPELLER_DEBUG
  Microsoft::WRL::ComPtr<ID3DUserDefinedAnnotation> annotation;
  if (FAILED(device_context->QueryInterface(
          __uuidof(ID3DUserDefinedAnnotation),
          reinterpret_cast<void**>(annotation.GetAddressOf())))) {
    annotation.Reset();
  }
  auto to_wide = [](std::string_view label) {
    // Debug labels are ASCII in practice.
    return std::wstring(label.begin(), label.end());
  };
  fml::ScopedCleanupClosure end_pass_event(
      [&annotation]() { annotation->EndEvent(); });
  if (annotation && !label_.empty()) {
    annotation->BeginEvent(to_wide(label_).c_str());
  } else {
    end_pass_event.Release();
  }
#endif  // IMPELLER_DEBUG

  const RenderTarget& render_target = GetRenderTarget();
  const ISize target_size = GetRenderTargetSize();

  //----------------------------------------------------------------------------
  /// Color attachments.
  ///
  std::array<ID3D11RenderTargetView*, kMaxColorAttachments> rtvs = {};
  UINT rtv_count = 0u;
  const bool color_ok = render_target.IterateAllColorAttachments(
      [&](size_t index, const ColorAttachment& attachment) -> bool {
        if (index >= kMaxColorAttachments) {
          VALIDATION_LOG << "Color attachment index " << index
                         << " is out of range.";
          return false;
        }
        if (!attachment.texture) {
          return true;
        }
        TextureD3D11& texture = TextureD3D11::Cast(*attachment.texture);
        ID3D11RenderTargetView* rtv =
            (attachment.mip_level == 0u && attachment.slice == 0u)
                ? texture.GetRTV()
                : texture.GetRTV(attachment.mip_level, attachment.slice);
        if (rtv == nullptr) {
          VALIDATION_LOG << "Could not get a render target view for color "
                            "attachment "
                         << index << ".";
          return false;
        }
        rtvs[index] = rtv;
        rtv_count = std::max(rtv_count, static_cast<UINT>(index) + 1u);
        if (CanClearAttachment(attachment.load_action)) {
          const Color& clear = attachment.clear_color;
          const FLOAT clear_color[4] = {clear.red, clear.green, clear.blue,
                                        clear.alpha};
          device_context->ClearRenderTargetView(rtv, clear_color);
        }
        return true;
      });
  if (!color_ok) {
    return false;
  }

  //----------------------------------------------------------------------------
  /// Depth and stencil attachments. D3D11 has a single depth stencil view, so
  /// the depth and stencil attachments must share a texture.
  ///
  const std::optional<DepthAttachment>& depth =
      render_target.GetDepthAttachment();
  const std::optional<StencilAttachment>& stencil =
      render_target.GetStencilAttachment();
  const Attachment* depth_stencil_attachment = nullptr;
  if (depth.has_value() && depth->texture) {
    depth_stencil_attachment = &depth.value();
  } else if (stencil.has_value() && stencil->texture) {
    depth_stencil_attachment = &stencil.value();
  }
  ID3D11DepthStencilView* dsv = nullptr;
  UINT depth_stencil_clear_flags = 0u;
  FLOAT clear_depth = 0.0f;
  UINT8 clear_stencil = 0u;
  if (depth_stencil_attachment != nullptr) {
    TextureD3D11& texture =
        TextureD3D11::Cast(*depth_stencil_attachment->texture);
    dsv = (depth_stencil_attachment->mip_level == 0u &&
           depth_stencil_attachment->slice == 0u)
              ? texture.GetDSV()
              : texture.GetDSV(depth_stencil_attachment->mip_level,
                               depth_stencil_attachment->slice);
    if (dsv == nullptr) {
      VALIDATION_LOG << "Could not get a depth stencil view.";
      return false;
    }
    if (depth.has_value() && depth->texture &&
        CanClearAttachment(depth->load_action)) {
      depth_stencil_clear_flags |= D3D11_CLEAR_DEPTH;
      clear_depth = static_cast<FLOAT>(depth->clear_depth);
    }
    if (stencil.has_value() && stencil->texture) {
      if (stencil->texture != depth_stencil_attachment->texture) {
        VALIDATION_LOG << "Separate depth and stencil textures are not "
                          "supported by the D3D11 backend. The stencil "
                          "attachment is ignored.";
      } else if (CanClearAttachment(stencil->load_action)) {
        depth_stencil_clear_flags |= D3D11_CLEAR_STENCIL;
        clear_stencil = static_cast<UINT8>(stencil->clear_stencil & 0xFFu);
      }
    }
  }

  device_context->OMSetRenderTargets(rtv_count, rtvs.data(), dsv);
  if (dsv != nullptr && depth_stencil_clear_flags != 0u) {
    device_context->ClearDepthStencilView(dsv, depth_stencil_clear_flags,
                                          clear_depth, clear_stencil);
  }

  // Stages not used by Impeller.
  device_context->GSSetShader(nullptr, nullptr, 0u);
  device_context->HSSetShader(nullptr, nullptr, 0u);
  device_context->DSSetShader(nullptr, nullptr, 0u);

  //----------------------------------------------------------------------------
  /// Default viewport and scissor (the whole render target).
  ///
  const Viewport default_viewport = {.rect = Rect::MakeSize(target_size)};
  std::optional<Viewport> current_viewport;
  const D3D11_RECT full_scissor = {0, 0, static_cast<LONG>(target_size.width),
                                   static_cast<LONG>(target_size.height)};
  device_context->RSSetScissorRects(1u, &full_scissor);

  //----------------------------------------------------------------------------
  /// Commands.
  ///
  const PipelineD3D11* current_pipeline = nullptr;
  std::optional<uint32_t> current_stencil_reference;
  BoundShaderResources bound_shader_resources;

  for (const Command& command : commands_) {
#ifdef IMPELLER_DEBUG
    fml::ScopedCleanupClosure end_command_event(
        [&annotation]() { annotation->EndEvent(); });
    if (annotation && !command.label.empty()) {
      annotation->BeginEvent(to_wide(command.label).c_str());
    } else {
      end_command_event.Release();
    }
#endif  // IMPELLER_DEBUG

    if (!command.pipeline) {
      continue;
    }
    const PipelineD3D11& pipeline = PipelineD3D11::Cast(*command.pipeline);
    if (!pipeline.IsValid()) {
      continue;
    }
    pipeline_library->LogPipelineUsage(pipeline.GetDescriptor());

    //--------------------------------------------------------------------------
    /// Pipeline state.
    ///
    if (current_pipeline != &pipeline) {
      device_context->IASetInputLayout(pipeline.GetInputLayout());
      device_context->IASetPrimitiveTopology(pipeline.GetPrimitiveTopology());
      device_context->VSSetShader(pipeline.GetVertexShader(), nullptr, 0u);
      device_context->PSSetShader(pipeline.GetPixelShader(), nullptr, 0u);
      device_context->OMSetBlendState(pipeline.GetBlendState(), nullptr,
                                      0xFFFFFFFFu);
      device_context->RSSetState(pipeline.GetRasterizerState());
      device_context->OMSetDepthStencilState(pipeline.GetDepthStencilState(),
                                             command.stencil_reference);
      current_pipeline = &pipeline;
      current_stencil_reference = command.stencil_reference;
    } else if (current_stencil_reference != command.stencil_reference) {
      device_context->OMSetDepthStencilState(pipeline.GetDepthStencilState(),
                                             command.stencil_reference);
      current_stencil_reference = command.stencil_reference;
    }

    //--------------------------------------------------------------------------
    /// Viewport and scissor. The scissor persists until a command sets a new
    /// one, matching the other backends.
    ///
    const Viewport viewport = command.viewport.value_or(default_viewport);
    if (!current_viewport.has_value() ||
        !(current_viewport.value() == viewport)) {
      const D3D11_VIEWPORT d3d_viewport = ToD3D11Viewport(viewport);
      device_context->RSSetViewports(1u, &d3d_viewport);
      current_viewport = viewport;
    }
    if (command.scissor.has_value()) {
      const D3D11_RECT scissor = ToD3D11Rect(command.scissor.value());
      device_context->RSSetScissorRects(1u, &scissor);
    }

    //--------------------------------------------------------------------------
    /// Vertex buffers.
    ///
    bool buffers_ok = true;
    const size_t vertex_buffer_count = std::min<size_t>(
        command.vertex_buffers.length, PipelineD3D11::kMaxVertexBufferBindings);
    std::array<ID3D11Buffer*, PipelineD3D11::kMaxVertexBufferBindings>
        vertex_buffers = {};
    std::array<UINT, PipelineD3D11::kMaxVertexBufferBindings> strides = {};
    std::array<UINT, PipelineD3D11::kMaxVertexBufferBindings> offsets = {};
    for (size_t i = 0; i < vertex_buffer_count; i++) {
      const BufferView& view =
          vertex_buffers_[command.vertex_buffers.offset + i];
      const DeviceBuffer* buffer = view.GetBuffer();
      if (buffer == nullptr) {
        buffers_ok = false;
        break;
      }
      vertex_buffers[i] = DeviceBufferD3D11::Cast(*buffer).GetBufferForRange(
          device_context, view.GetRange());
      if (vertex_buffers[i] == nullptr) {
        buffers_ok = false;
        break;
      }
      strides[i] = pipeline.GetVertexBufferStride(i);
      offsets[i] = static_cast<UINT>(view.GetRange().offset);
    }
    if (!buffers_ok) {
      VALIDATION_LOG << "Could not bind vertex buffers.";
      continue;
    }
    if (vertex_buffer_count > 0u) {
      device_context->IASetVertexBuffers(
          0u, static_cast<UINT>(vertex_buffer_count), vertex_buffers.data(),
          strides.data(), offsets.data());
    }

    //--------------------------------------------------------------------------
    /// Index buffer.
    ///
    const bool is_indexed = command.index_type != IndexType::kNone &&
                            command.index_type != IndexType::kUnknown &&
                            command.index_buffer;
    if (is_indexed) {
      const BufferView& view = command.index_buffer;
      ID3D11Buffer* index_buffer =
          DeviceBufferD3D11::Cast(*view.GetBuffer())
              .GetBufferForRange(device_context, view.GetRange());
      if (index_buffer == nullptr) {
        VALIDATION_LOG << "Could not bind the index buffer.";
        continue;
      }
      device_context->IASetIndexBuffer(
          index_buffer,
          command.index_type == IndexType::k16bit ? DXGI_FORMAT_R16_UINT
                                                  : DXGI_FORMAT_R32_UINT,
          static_cast<UINT>(view.GetRange().offset));
    }

    //--------------------------------------------------------------------------
    /// Uniform buffers. The data is copied out of the CPU shadow of the device
    /// buffer into a constant buffer per stage and slot.
    ///
    for (size_t i = command.bound_buffers.offset;
         i < command.bound_buffers.offset + command.bound_buffers.length; i++) {
      const BufferResource& resource = bound_buffers_[i];
      const BindingD3D11& binding = buffer_bindings_[i];
      const ShaderResourcesD3D11* resources =
          pipeline.GetShaderResources(binding.stage);
      if (resources == nullptr) {
        continue;
      }
      const ConstantBufferBindingD3D11* constant_buffer = FindResource(
          resources->constant_buffers, binding.name, resource.GetMetadata());
      if (constant_buffer == nullptr) {
        // Optimized out of the shader, or not a constant buffer.
        continue;
      }
      const BufferView& view = resource.resource;
      const DeviceBuffer* device_buffer = view.GetBuffer();
      if (device_buffer == nullptr) {
        continue;
      }
      const uint8_t* contents =
          DeviceBufferD3D11::Cast(*device_buffer).GetCPUContents();
      if (contents == nullptr) {
        continue;
      }
      ID3D11Buffer* buffer = constant_buffers.Upload(
          device, device_context, binding.stage, constant_buffer->slot,
          contents + view.GetRange().offset, view.GetRange().length,
          constant_buffer->size);
      if (buffer == nullptr) {
        continue;
      }
      if (binding.stage == ShaderStage::kVertex) {
        device_context->VSSetConstantBuffers(constant_buffer->slot, 1u,
                                             &buffer);
      } else if (binding.stage == ShaderStage::kFragment) {
        device_context->PSSetConstantBuffers(constant_buffer->slot, 1u,
                                             &buffer);
      }
    }

    //--------------------------------------------------------------------------
    /// Textures and samplers.
    ///
    for (size_t i = command.bound_textures.offset;
         i < command.bound_textures.offset + command.bound_textures.length;
         i++) {
      const TextureAndSampler& texture_and_sampler = bound_textures_[i];
      const BindingD3D11& binding = texture_bindings_[i];
      const ShaderResourcesD3D11* resources =
          pipeline.GetShaderResources(binding.stage);
      if (resources == nullptr) {
        continue;
      }
      const ShaderMetadata* metadata =
          texture_and_sampler.texture.GetMetadata();
      const UINT* srv_slot =
          FindResource(resources->shader_resources, binding.name, metadata);
      if (srv_slot != nullptr && texture_and_sampler.texture.resource) {
        // The views are created lazily, which mutates the texture.
        TextureD3D11& texture = const_cast<TextureD3D11&>(
            TextureD3D11::Cast(*texture_and_sampler.texture.resource));
        ID3D11ShaderResourceView* srv = texture.GetSRV();
        if (srv == nullptr) {
          VALIDATION_LOG << "Texture bound to " << binding.name
                         << " is not sampleable.";
        } else if (binding.stage == ShaderStage::kVertex) {
          device_context->VSSetShaderResources(*srv_slot, 1u, &srv);
          bound_shader_resources.Track(binding.stage, *srv_slot);
        } else if (binding.stage == ShaderStage::kFragment) {
          device_context->PSSetShaderResources(*srv_slot, 1u, &srv);
          bound_shader_resources.Track(binding.stage, *srv_slot);
        }
      }
      const UINT* sampler_slot =
          FindResource(resources->samplers, binding.name, metadata);
      if (sampler_slot != nullptr && texture_and_sampler.sampler) {
        ID3D11SamplerState* sampler =
            SamplerD3D11::Cast(*texture_and_sampler.sampler).GetSamplerState();
        if (binding.stage == ShaderStage::kVertex) {
          device_context->VSSetSamplers(*sampler_slot, 1u, &sampler);
        } else if (binding.stage == ShaderStage::kFragment) {
          device_context->PSSetSamplers(*sampler_slot, 1u, &sampler);
        }
      }
    }

    //--------------------------------------------------------------------------
    /// Draw.
    ///
    if (command.instance_count == 0u || command.element_count == 0u) {
      continue;
    }
    const INT base_vertex = static_cast<INT>(command.base_vertex);
    if (is_indexed) {
      if (command.instance_count > 1u) {
        device_context->DrawIndexedInstanced(
            command.element_count, command.instance_count, 0u, base_vertex, 0u);
      } else {
        device_context->DrawIndexed(command.element_count, 0u, base_vertex);
      }
    } else {
      if (command.instance_count > 1u) {
        device_context->DrawInstanced(command.element_count,
                                      command.instance_count,
                                      static_cast<UINT>(base_vertex), 0u);
      } else {
        device_context->Draw(command.element_count,
                             static_cast<UINT>(base_vertex));
      }
    }
  }

  //----------------------------------------------------------------------------
  /// Unbind the attachments and shader resources so that the textures can be
  /// used by later passes without read/write hazards.
  ///
  device_context->OMSetRenderTargets(0u, nullptr, nullptr);
  bound_shader_resources.Unbind(device_context);

  //----------------------------------------------------------------------------
  /// Resolve multisampled color attachments.
  ///
  render_target.IterateAllColorAttachments(
      [&](size_t index, const ColorAttachment& attachment) -> bool {
        if (!attachment.texture || !attachment.resolve_texture) {
          return true;
        }
        if (attachment.store_action != StoreAction::kMultisampleResolve &&
            attachment.store_action !=
                StoreAction::kStoreAndMultisampleResolve) {
          return true;
        }
        const TextureD3D11& source = TextureD3D11::Cast(*attachment.texture);
        const TextureD3D11& destination =
            TextureD3D11::Cast(*attachment.resolve_texture);
        const DXGI_FORMAT format =
            ToDXGIFormat(source.GetTextureDescriptor().format);
        if (source.GetTexture() == nullptr ||
            destination.GetTexture() == nullptr ||
            format == DXGI_FORMAT_UNKNOWN) {
          VALIDATION_LOG << "Could not resolve color attachment " << index
                         << ".";
          return true;
        }
        device_context->ResolveSubresource(destination.GetTexture(), 0u,
                                           source.GetTexture(), 0u, format);
        return true;
      });

  context_d3d11.FlushDebugMessages();
  return true;
}

}  // namespace impeller
