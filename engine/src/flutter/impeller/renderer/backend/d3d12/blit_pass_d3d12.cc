// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/blit_pass_d3d12.h"

#include <cstring>

#include "impeller/base/validation.h"
#include "impeller/core/allocator.h"
#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/backend/d3d12/device_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/backend/d3d12/mipmap_generator_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"

namespace impeller {

static constexpr uint64_t kRowPitchAlignment =
    D3D12_TEXTURE_DATA_PITCH_ALIGNMENT;
static constexpr uint64_t kPlacementAlignment =
    D3D12_TEXTURE_DATA_PLACEMENT_ALIGNMENT;

static uint64_t AlignUp(uint64_t value, uint64_t alignment) {
  return (value + alignment - 1u) & ~(alignment - 1u);
}

/// The rows of texels (or texel blocks) in a region of a format.
static uint64_t RowsForRegion(PixelFormat format, int64_t height) {
  const size_t block_height = CompressedBlockHeightForPixelFormat(format);
  const uint64_t h = height <= 0 ? 0u : static_cast<uint64_t>(height);
  return (h + block_height - 1u) / block_height;
}

static D3D12_TEXTURE_COPY_LOCATION TextureLocation(ID3D12Resource* resource,
                                                   uint32_t subresource) {
  D3D12_TEXTURE_COPY_LOCATION location = {};
  location.pResource = resource;
  location.Type = D3D12_TEXTURE_COPY_TYPE_SUBRESOURCE_INDEX;
  location.SubresourceIndex = subresource;
  return location;
}

static D3D12_TEXTURE_COPY_LOCATION FootprintLocation(ID3D12Resource* resource,
                                                     uint64_t offset,
                                                     DXGI_FORMAT format,
                                                     const IRect& region,
                                                     uint32_t row_pitch) {
  D3D12_TEXTURE_COPY_LOCATION location = {};
  location.pResource = resource;
  location.Type = D3D12_TEXTURE_COPY_TYPE_PLACED_FOOTPRINT;
  location.PlacedFootprint.Offset = offset;
  location.PlacedFootprint.Footprint.Format = format;
  location.PlacedFootprint.Footprint.Width =
      static_cast<UINT>(region.GetWidth());
  location.PlacedFootprint.Footprint.Height =
      static_cast<UINT>(region.GetHeight());
  location.PlacedFootprint.Footprint.Depth = 1u;
  location.PlacedFootprint.Footprint.RowPitch = row_pitch;
  return location;
}

BlitPassD3D12::BlitPassD3D12(std::shared_ptr<const Context> context,
                             std::shared_ptr<CommandBufferD3D12> command_buffer)
    : context_(std::move(context)), command_buffer_(std::move(command_buffer)) {
  list_ = command_buffer_->GetCommandList();
}

BlitPassD3D12::~BlitPassD3D12() = default;

bool BlitPassD3D12::IsValid() const {
  return list_ != nullptr;
}

void BlitPassD3D12::OnSetLabel(std::string_view label) {}

bool BlitPassD3D12::EncodeCommands() const {
  return true;
}

bool BlitPassD3D12::ResizeTexture(const std::shared_ptr<Texture>& source,
                                  const std::shared_ptr<Texture>& destination) {
  if (!source || !destination) {
    return false;
  }
  const auto& generator = ContextD3D12::Cast(*context_).GetMipmapGenerator();
  if (!generator) {
    return false;
  }
  command_buffer_->Track(source);
  command_buffer_->Track(destination);
  return generator->Blit(*command_buffer_, TextureD3D12::Cast(*source),
                         TextureD3D12::Cast(*destination));
}

bool BlitPassD3D12::ConvertTextureToShaderRead(
    const std::shared_ptr<Texture>& texture) {
  if (!texture) {
    return false;
  }
  command_buffer_->Track(texture);
  TextureD3D12::Cast(*texture).TransitionTo(list_, kShaderReadStateD3D12);
  return true;
}

bool BlitPassD3D12::OnCopyTextureToTextureCommand(
    std::shared_ptr<Texture> source,
    std::shared_ptr<Texture> destination,
    IRect source_region,
    IPoint destination_origin,
    std::string_view label) {
  auto& src = TextureD3D12::Cast(*source);
  auto& dst = TextureD3D12::Cast(*destination);
  command_buffer_->Track(source);
  command_buffer_->Track(destination);

  src.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_SOURCE);
  dst.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_DEST);

  D3D12_BOX box = {};
  box.left = static_cast<UINT>(source_region.GetX());
  box.top = static_cast<UINT>(source_region.GetY());
  box.front = 0u;
  box.right =
      static_cast<UINT>(source_region.GetX() + source_region.GetWidth());
  box.bottom =
      static_cast<UINT>(source_region.GetY() + source_region.GetHeight());
  box.back = 1u;

  const auto dst_location = TextureLocation(dst.GetResource(), 0u);
  const auto src_location = TextureLocation(src.GetResource(), 0u);
  list_->CopyTextureRegion(
      &dst_location, static_cast<UINT>(destination_origin.x),
      static_cast<UINT>(destination_origin.y), 0u, &src_location, &box);

  src.TransitionTo(list_, kShaderReadStateD3D12);
  dst.TransitionTo(list_, kShaderReadStateD3D12);
  return true;
}

bool BlitPassD3D12::OnCopyTextureToBufferCommand(
    std::shared_ptr<Texture> source,
    std::shared_ptr<DeviceBuffer> destination,
    IRect source_region,
    size_t destination_offset,
    std::string_view label) {
  auto& src = TextureD3D12::Cast(*source);
  auto& dst = DeviceBufferD3D12::Cast(*destination);
  command_buffer_->Track(source);
  command_buffer_->Track(destination);

  const PixelFormat format = src.GetTextureDescriptor().format;
  const uint64_t tight_pitch =
      BytesPerRowForTextureWidth(format, source_region.GetWidth());
  const uint64_t rows = RowsForRegion(format, source_region.GetHeight());
  if (tight_pitch == 0u || rows == 0u) {
    return true;
  }

  src.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_SOURCE);
  dst.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_DEST);

  D3D12_BOX box = {};
  box.left = static_cast<UINT>(source_region.GetX());
  box.top = static_cast<UINT>(source_region.GetY());
  box.front = 0u;
  box.right =
      static_cast<UINT>(source_region.GetX() + source_region.GetWidth());
  box.bottom =
      static_cast<UINT>(source_region.GetY() + source_region.GetHeight());
  box.back = 1u;
  const auto src_location = TextureLocation(src.GetResource(), 0u);

  const bool aligned = tight_pitch % kRowPitchAlignment == 0u &&
                       destination_offset % kPlacementAlignment == 0u;
  if (aligned) {
    const auto dst_location = FootprintLocation(
        dst.GetResource(), destination_offset, src.GetDXGIFormat(),
        source_region, static_cast<uint32_t>(tight_pitch));
    list_->CopyTextureRegion(&dst_location, 0u, 0u, 0u, &src_location, &box);
    src.TransitionTo(list_, kShaderReadStateD3D12);
    return true;
  }

  // Copy into a pitch aligned staging buffer, then compact the rows into the
  // destination so it ends up tightly packed like the renderer expects.
  const uint64_t staging_pitch = AlignUp(tight_pitch, kRowPitchAlignment);
  DeviceBufferDescriptor staging_desc;
  staging_desc.storage_mode = StorageMode::kDevicePrivate;
  staging_desc.size = staging_pitch * rows;
  auto staging = context_->GetResourceAllocator()->CreateBuffer(staging_desc);
  if (!staging) {
    VALIDATION_LOG << "Could not create a readback staging buffer.";
    return false;
  }
  staging->SetLabel("Readback Staging");
  command_buffer_->Track(staging);
  auto& staging_d3d12 = DeviceBufferD3D12::Cast(*staging);

  staging_d3d12.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_DEST);
  const auto staging_location =
      FootprintLocation(staging_d3d12.GetResource(), 0u, src.GetDXGIFormat(),
                        source_region, static_cast<uint32_t>(staging_pitch));
  list_->CopyTextureRegion(&staging_location, 0u, 0u, 0u, &src_location, &box);
  staging_d3d12.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_SOURCE);

  for (uint64_t row = 0; row < rows; row++) {
    list_->CopyBufferRegion(
        dst.GetResource(), destination_offset + row * tight_pitch,
        staging_d3d12.GetResource(), row * staging_pitch, tight_pitch);
  }
  src.TransitionTo(list_, kShaderReadStateD3D12);
  return true;
}

bool BlitPassD3D12::OnCopyBufferToTextureCommand(
    BufferView source,
    std::shared_ptr<Texture> destination,
    IRect destination_region,
    std::string_view label,
    uint32_t mip_level,
    uint32_t slice,
    bool convert_to_read) {
  if (!source || !source.GetBuffer() || !destination) {
    return false;
  }
  auto& dst = TextureD3D12::Cast(*destination);
  const auto& src = DeviceBufferD3D12::Cast(*source.GetBuffer());
  command_buffer_->Track(destination);

  const PixelFormat format = dst.GetTextureDescriptor().format;
  const uint64_t tight_pitch =
      BytesPerRowForTextureWidth(format, destination_region.GetWidth());
  const uint64_t rows = RowsForRegion(format, destination_region.GetHeight());
  if (tight_pitch == 0u || rows == 0u) {
    return true;
  }
  const Range range = source.GetRange();
  if (range.length < tight_pitch * rows) {
    VALIDATION_LOG << "Source buffer is too small for the texture region.";
    return false;
  }

  dst.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_DEST);
  const auto dst_location = TextureLocation(
      dst.GetResource(), dst.GetSubresourceIndex(mip_level, slice));
  const UINT dst_x = static_cast<UINT>(destination_region.GetX());
  const UINT dst_y = static_cast<UINT>(destination_region.GetY());

  const bool aligned = tight_pitch % kRowPitchAlignment == 0u &&
                       range.offset % kPlacementAlignment == 0u;
  if (aligned) {
    src.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_SOURCE);
    const auto src_location = FootprintLocation(
        src.GetResource(), range.offset, dst.GetDXGIFormat(),
        destination_region, static_cast<uint32_t>(tight_pitch));
    list_->CopyTextureRegion(&dst_location, dst_x, dst_y, 0u, &src_location,
                             nullptr);
  } else {
    const uint64_t staging_pitch = AlignUp(tight_pitch, kRowPitchAlignment);
    DeviceBufferDescriptor staging_desc;
    staging_desc.size = staging_pitch * rows;
    const uint8_t* host_source = src.OnGetContents();
    staging_desc.storage_mode =
        host_source ? StorageMode::kHostVisible : StorageMode::kDevicePrivate;
    auto staging = context_->GetResourceAllocator()->CreateBuffer(staging_desc);
    if (!staging) {
      VALIDATION_LOG << "Could not create an upload staging buffer.";
      return false;
    }
    staging->SetLabel("Upload Staging");
    command_buffer_->Track(staging);
    auto& staging_d3d12 = DeviceBufferD3D12::Cast(*staging);

    if (host_source) {
      uint8_t* staging_contents = staging_d3d12.OnGetContents();
      for (uint64_t row = 0; row < rows; row++) {
        ::memcpy(staging_contents + row * staging_pitch,
                 host_source + range.offset + row * tight_pitch, tight_pitch);
      }
    } else {
      src.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_SOURCE);
      staging_d3d12.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_DEST);
      for (uint64_t row = 0; row < rows; row++) {
        list_->CopyBufferRegion(staging_d3d12.GetResource(),
                                row * staging_pitch, src.GetResource(),
                                range.offset + row * tight_pitch, tight_pitch);
      }
      staging_d3d12.TransitionTo(list_, D3D12_RESOURCE_STATE_COPY_SOURCE);
    }
    const auto src_location = FootprintLocation(
        staging_d3d12.GetResource(), 0u, dst.GetDXGIFormat(),
        destination_region, static_cast<uint32_t>(staging_pitch));
    list_->CopyTextureRegion(&dst_location, dst_x, dst_y, 0u, &src_location,
                             nullptr);
  }

  if (auto device_buffer = source.TakeBuffer()) {
    command_buffer_->Track(std::move(device_buffer));
  }
  if (convert_to_read) {
    dst.TransitionTo(list_, kShaderReadStateD3D12);
  }
  return true;
}

bool BlitPassD3D12::OnGenerateMipmapCommand(std::shared_ptr<Texture> texture,
                                            std::string_view label) {
  if (!texture) {
    return false;
  }
  const auto& generator = ContextD3D12::Cast(*context_).GetMipmapGenerator();
  if (!generator) {
    return false;
  }
  command_buffer_->Track(texture);
  return generator->GenerateMipmaps(*command_buffer_,
                                    TextureD3D12::Cast(*texture));
}

}  // namespace impeller
