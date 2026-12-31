// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/blit_pass_d3d11.h"

#include <cstring>
#include <ios>
#include <mutex>

#include "flutter/fml/logging.h"
#include "impeller/base/validation.h"
#include "impeller/core/buffer_view.h"
#include "impeller/renderer/backend/d3d11/context_d3d11.h"
#include "impeller/renderer/backend/d3d11/device_buffer_d3d11.h"
#include "impeller/renderer/backend/d3d11/formats_d3d11.h"
#include "impeller/renderer/backend/d3d11/texture_d3d11.h"

namespace impeller {

namespace {

using Microsoft::WRL::ComPtr;

// Depth/stencil and multisampled resources can only be copied as whole
// subresources.
bool RequiresWholeSubresourceCopy(const D3D11_TEXTURE2D_DESC& desc) {
  return desc.SampleDesc.Count > 1 ||
         (desc.BindFlags & D3D11_BIND_DEPTH_STENCIL) != 0;
}

}  // namespace

BlitPassD3D11::BlitPassD3D11(std::shared_ptr<const ContextD3D11> context)
    : context_(std::move(context)) {}

// |BlitPass|
BlitPassD3D11::~BlitPassD3D11() = default;

// |BlitPass|
bool BlitPassD3D11::IsValid() const {
  return context_ != nullptr;
}

// |BlitPass|
void BlitPassD3D11::OnSetLabel(std::string_view label) {
  label_ = std::string{label};
}

// |BlitPass|
bool BlitPassD3D11::EncodeCommands() const {
  if (!IsValid()) {
    return false;
  }
  bool result = true;
  {
    std::scoped_lock lock(context_->GetDeviceContextMutex());
    ID3D11DeviceContext* device_context = context_->GetDeviceContext();
    for (const auto& command : commands_) {
      if (!command.command(*context_, device_context)) {
        VALIDATION_LOG << "D3D11 blit command failed: " << command.label;
        result = false;
        break;
      }
    }
  }
  context_->FlushDebugMessages();
  return result;
}

// |BlitPass|
bool BlitPassD3D11::ResizeTexture(const std::shared_ptr<Texture>& source,
                                  const std::shared_ptr<Texture>& destination) {
  if (!source || !destination) {
    return false;
  }
  if (source->GetSize() == destination->GetSize() &&
      source->GetTextureDescriptor().format ==
          destination->GetTextureDescriptor().format &&
      source->GetTextureDescriptor().sample_count ==
          destination->GetTextureDescriptor().sample_count) {
    return OnCopyTextureToTextureCommand(source, destination,
                                         IRect::MakeSize(source->GetSize()),
                                         IPoint{}, "Resize Texture");
  }

  // Scaled copy: draw a fullscreen triangle sampling the source with linear
  // filtering into the destination.
  commands_.push_back(RecordedCommand{
      "Resize Texture",
      [source, destination](const ContextD3D11& context,
                            ID3D11DeviceContext* device_context) -> bool {
        auto& src = TextureD3D11::Cast(*source);
        auto& dst = TextureD3D11::Cast(*destination);
        ID3D11ShaderResourceView* srv = src.GetSRV();
        ID3D11RenderTargetView* rtv = dst.GetRTV();
        if (srv == nullptr || rtv == nullptr) {
          VALIDATION_LOG << "Resizing requires a sampleable source and a "
                            "renderable destination texture.";
          return false;
        }
        const ContextD3D11::BlitShaders* shaders = context.GetBlitShaders();
        if (shaders == nullptr) {
          return false;
        }
        const ISize size = destination->GetSize();

        // Start from (and leave behind) a clean pipeline state. Render passes
        // set up all the state they need.
        device_context->ClearState();
        device_context->OMSetRenderTargets(1, &rtv, nullptr);
        D3D11_VIEWPORT viewport = {};
        viewport.TopLeftX = 0.0f;
        viewport.TopLeftY = 0.0f;
        viewport.Width = static_cast<float>(size.width);
        viewport.Height = static_cast<float>(size.height);
        viewport.MinDepth = 0.0f;
        viewport.MaxDepth = 1.0f;
        device_context->RSSetViewports(1, &viewport);
        device_context->IASetPrimitiveTopology(
            D3D11_PRIMITIVE_TOPOLOGY_TRIANGLELIST);
        device_context->VSSetShader(shaders->vertex_shader.Get(), nullptr, 0);
        device_context->PSSetShader(shaders->pixel_shader.Get(), nullptr, 0);
        device_context->PSSetShaderResources(0, 1, &srv);
        ID3D11SamplerState* sampler = shaders->linear_sampler.Get();
        device_context->PSSetSamplers(0, 1, &sampler);
        device_context->Draw(3, 0);
        device_context->ClearState();
        return true;
      }});
  return true;
}

// |BlitPass|
bool BlitPassD3D11::OnCopyTextureToTextureCommand(
    std::shared_ptr<Texture> source,
    std::shared_ptr<Texture> destination,
    IRect source_region,
    IPoint destination_origin,
    std::string_view label) {
  commands_.push_back(RecordedCommand{
      std::string{label},
      [source = std::move(source), destination = std::move(destination),
       source_region,
       destination_origin](const ContextD3D11& context,
                           ID3D11DeviceContext* device_context) -> bool {
        const auto& src = TextureD3D11::Cast(*source);
        const auto& dst = TextureD3D11::Cast(*destination);
        if (!src.IsValid() || !dst.IsValid()) {
          return false;
        }
        D3D11_TEXTURE2D_DESC src_desc = {};
        D3D11_TEXTURE2D_DESC dst_desc = {};
        src.GetTexture()->GetDesc(&src_desc);
        dst.GetTexture()->GetDesc(&dst_desc);

        if (RequiresWholeSubresourceCopy(src_desc) ||
            RequiresWholeSubresourceCopy(dst_desc)) {
          if (source_region != IRect::MakeSize(source->GetSize()) ||
              destination_origin != IPoint{} ||
              source->GetSize() != destination->GetSize()) {
            VALIDATION_LOG << "Depth/stencil and multisampled textures can "
                              "only be copied in their entirety.";
            return false;
          }
          device_context->CopySubresourceRegion(dst.GetTexture(), 0, 0, 0, 0,
                                                src.GetTexture(), 0, nullptr);
          return true;
        }

        D3D11_BOX box = {};
        box.left = static_cast<UINT>(source_region.GetLeft());
        box.top = static_cast<UINT>(source_region.GetTop());
        box.right = static_cast<UINT>(source_region.GetRight());
        box.bottom = static_cast<UINT>(source_region.GetBottom());
        box.front = 0;
        box.back = 1;
        device_context->CopySubresourceRegion(
            dst.GetTexture(), 0, static_cast<UINT>(destination_origin.x),
            static_cast<UINT>(destination_origin.y), 0, src.GetTexture(), 0,
            &box);
        return true;
      }});
  return true;
}

// |BlitPass|
bool BlitPassD3D11::OnCopyTextureToBufferCommand(
    std::shared_ptr<Texture> source,
    std::shared_ptr<DeviceBuffer> destination,
    IRect source_region,
    size_t destination_offset,
    std::string_view label) {
  commands_.push_back(RecordedCommand{
      std::string{label},
      [source = std::move(source), destination = std::move(destination),
       source_region,
       destination_offset](const ContextD3D11& context,
                           ID3D11DeviceContext* device_context) -> bool {
        const auto& src = TextureD3D11::Cast(*source);
        if (!src.IsValid()) {
          return false;
        }
        const PixelFormat format = source->GetTextureDescriptor().format;
        const int64_t width = source_region.GetWidth();
        const int64_t height = source_region.GetHeight();
        if (width <= 0 || height <= 0) {
          return true;
        }
        const size_t bytes_per_row = BytesPerRowForTextureWidth(format, width);
        const size_t total_bytes = BytesForTextureRegion(format, width, height);
        if (bytes_per_row == 0u ||
            destination_offset + total_bytes >
                destination->GetDeviceBufferDescriptor().size) {
          VALIDATION_LOG << "Texture to buffer copy is out of bounds.";
          return false;
        }
        const size_t row_count = total_bytes / bytes_per_row;
        const size_t bytes_per_block = BytesPerBlockForPixelFormat(format);
        const size_t block_width = CompressedBlockWidthForPixelFormat(format);
        const size_t block_height = CompressedBlockHeightForPixelFormat(format);

        ID3D11Device* device = context.GetDevice();
        D3D11_TEXTURE2D_DESC src_desc = {};
        src.GetTexture()->GetDesc(&src_desc);

        // Resolve multisampled textures first.
        ComPtr<ID3D11Texture2D> copy_source = src.GetTexture();
        if (src_desc.SampleDesc.Count > 1) {
          if ((src_desc.BindFlags & D3D11_BIND_DEPTH_STENCIL) != 0) {
            VALIDATION_LOG << "Cannot read back multisampled depth textures.";
            return false;
          }
          D3D11_TEXTURE2D_DESC resolve_desc = src_desc;
          resolve_desc.SampleDesc.Count = 1;
          resolve_desc.SampleDesc.Quality = 0;
          resolve_desc.MipLevels = 1;
          resolve_desc.ArraySize = 1;
          resolve_desc.BindFlags = 0;
          resolve_desc.MiscFlags = 0;
          ComPtr<ID3D11Texture2D> resolved;
          if (FAILED(device->CreateTexture2D(&resolve_desc, nullptr,
                                             resolved.GetAddressOf()))) {
            VALIDATION_LOG << "Could not create resolve texture for readback.";
            return false;
          }
          device_context->ResolveSubresource(
              resolved.Get(), 0, src.GetTexture(), 0, ToDXGIFormat(format));
          copy_source = resolved;
          src_desc = resolve_desc;
        }

        // Depth/stencil resources can only be copied whole. Copy the entire
        // subresource and read the region out of it.
        const bool whole_copy =
            (src_desc.BindFlags & D3D11_BIND_DEPTH_STENCIL) != 0;

        D3D11_TEXTURE2D_DESC staging_desc = {};
        staging_desc.Width =
            whole_copy ? src_desc.Width : static_cast<UINT>(width);
        staging_desc.Height =
            whole_copy ? src_desc.Height : static_cast<UINT>(height);
        staging_desc.MipLevels = 1;
        staging_desc.ArraySize = 1;
        staging_desc.Format = src_desc.Format;
        staging_desc.SampleDesc.Count = 1;
        staging_desc.SampleDesc.Quality = 0;
        staging_desc.Usage = D3D11_USAGE_STAGING;
        staging_desc.BindFlags = 0;
        staging_desc.CPUAccessFlags = D3D11_CPU_ACCESS_READ;
        staging_desc.MiscFlags = 0;

        ComPtr<ID3D11Texture2D> staging;
        HRESULT hr = device->CreateTexture2D(&staging_desc, nullptr,
                                             staging.GetAddressOf());
        if (FAILED(hr)) {
          VALIDATION_LOG << "Could not create staging texture for readback. "
                            "HRESULT: 0x"
                         << std::hex << hr;
          return false;
        }

        size_t read_x = 0u;
        size_t read_y = 0u;
        if (whole_copy) {
          device_context->CopySubresourceRegion(staging.Get(), 0, 0, 0, 0,
                                                copy_source.Get(), 0, nullptr);
          read_x = static_cast<size_t>(source_region.GetX());
          read_y = static_cast<size_t>(source_region.GetY());
        } else {
          D3D11_BOX box = {};
          box.left = static_cast<UINT>(source_region.GetLeft());
          box.top = static_cast<UINT>(source_region.GetTop());
          box.right = static_cast<UINT>(source_region.GetRight());
          box.bottom = static_cast<UINT>(source_region.GetBottom());
          box.front = 0;
          box.back = 1;
          device_context->CopySubresourceRegion(staging.Get(), 0, 0, 0, 0,
                                                copy_source.Get(), 0, &box);
        }

        D3D11_MAPPED_SUBRESOURCE mapped = {};
        hr = device_context->Map(staging.Get(), 0, D3D11_MAP_READ, 0, &mapped);
        if (FAILED(hr)) {
          VALIDATION_LOG << "Could not map staging texture for readback. "
                            "HRESULT: 0x"
                         << std::hex << hr;
          return false;
        }

        uint8_t* dst = destination->OnGetContents() + destination_offset;
        const auto* mapped_bytes = static_cast<const uint8_t*>(mapped.pData);
        const size_t x_offset = (read_x / block_width) * bytes_per_block;
        const size_t y_offset = read_y / block_height;
        for (size_t row = 0; row < row_count; row++) {
          std::memcpy(
              dst + row * bytes_per_row,
              mapped_bytes + (row + y_offset) * mapped.RowPitch + x_offset,
              bytes_per_row);
        }
        device_context->Unmap(staging.Get(), 0);

        // The CPU shadow was written directly. Make sure the GPU copy of the
        // buffer picks up the change if it is ever used on the GPU.
        destination->Flush(Range{destination_offset, total_bytes});
        return true;
      }});
  return true;
}

// |BlitPass|
bool BlitPassD3D11::OnCopyBufferToTextureCommand(
    BufferView source,
    std::shared_ptr<Texture> destination,
    IRect destination_region,
    std::string_view label,
    uint32_t mip_level,
    uint32_t slice,
    bool convert_to_read) {
  commands_.push_back(RecordedCommand{
      std::string{label},
      [source = std::move(source), destination = std::move(destination),
       destination_region, mip_level,
       slice](const ContextD3D11& context,
              ID3D11DeviceContext* device_context) -> bool {
        const auto& dst = TextureD3D11::Cast(*destination);
        if (!dst.IsValid() || source.GetBuffer() == nullptr) {
          return false;
        }
        D3D11_TEXTURE2D_DESC dst_desc = {};
        dst.GetTexture()->GetDesc(&dst_desc);
        if (RequiresWholeSubresourceCopy(dst_desc)) {
          VALIDATION_LOG << "Cannot upload buffer contents to depth/stencil "
                            "or multisampled textures.";
          return false;
        }
        if (mip_level >= dst_desc.MipLevels || slice >= dst_desc.ArraySize) {
          return false;
        }
        const PixelFormat format = destination->GetTextureDescriptor().format;
        const auto& buffer = DeviceBufferD3D11::Cast(*source.GetBuffer());
        const uint8_t* data =
            buffer.GetCPUContents() + source.GetRange().offset;

        D3D11_BOX box = {};
        box.left = static_cast<UINT>(destination_region.GetLeft());
        box.top = static_cast<UINT>(destination_region.GetTop());
        box.right = static_cast<UINT>(destination_region.GetRight());
        box.bottom = static_cast<UINT>(destination_region.GetBottom());
        box.front = 0;
        box.back = 1;

        const UINT row_pitch = static_cast<UINT>(
            BytesPerRowForTextureWidth(format, destination_region.GetWidth()));
        const UINT depth_pitch = static_cast<UINT>(
            BytesForTextureRegion(format, destination_region.GetWidth(),
                                  destination_region.GetHeight()));
        device_context->UpdateSubresource(
            dst.GetTexture(),
            D3D11CalcSubresource(mip_level, slice, dst_desc.MipLevels), &box,
            data, row_pitch, depth_pitch);
        return true;
      }});
  return true;
}

// |BlitPass|
bool BlitPassD3D11::OnGenerateMipmapCommand(std::shared_ptr<Texture> texture,
                                            std::string_view label) {
  commands_.push_back(RecordedCommand{
      std::string{label},
      [texture = std::move(texture)](
          const ContextD3D11& context,
          ID3D11DeviceContext* device_context) -> bool {
        auto& tex = TextureD3D11::Cast(*texture);
        if (!tex.IsValid()) {
          return false;
        }
        if (texture->GetMipCount() <= 1u) {
          return true;
        }
        if (!tex.SupportsGenerateMips()) {
          VALIDATION_LOG << "Texture format "
                         << PixelFormatToString(
                                texture->GetTextureDescriptor().format)
                         << " does not support mipmap generation on D3D11.";
          return false;
        }
        ID3D11ShaderResourceView* srv = tex.GetSRV();
        if (srv == nullptr) {
          return false;
        }
        device_context->GenerateMips(srv);
        tex.SetMipmapGenerated();
        return true;
      }});
  return true;
}

}  // namespace impeller
