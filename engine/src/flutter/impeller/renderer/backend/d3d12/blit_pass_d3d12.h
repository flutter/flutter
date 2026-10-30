// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_BLIT_PASS_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_BLIT_PASS_D3D12_H_

#include <memory>

#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/blit_pass.h"
#include "impeller/renderer/context.h"

namespace impeller {

class CommandBufferD3D12;

/// Records copies straight into the command list. Texture copies need 256
/// byte aligned rows and 512 byte aligned offsets, which the renderer's tightly
/// packed buffers rarely have, so those go through a staging buffer.
class BlitPassD3D12 final : public BlitPass {
 public:
  ~BlitPassD3D12() override;

 private:
  friend class CommandBufferD3D12;

  std::shared_ptr<const Context> context_;
  std::shared_ptr<CommandBufferD3D12> command_buffer_;
  ID3D12GraphicsCommandList* list_ = nullptr;

  BlitPassD3D12(std::shared_ptr<const Context> context,
                std::shared_ptr<CommandBufferD3D12> command_buffer);

  // |BlitPass|
  bool IsValid() const override;

  // |BlitPass|
  void OnSetLabel(std::string_view label) override;

  // |BlitPass|
  bool EncodeCommands() const override;

  // |BlitPass|
  bool ResizeTexture(const std::shared_ptr<Texture>& source,
                     const std::shared_ptr<Texture>& destination) override;

  // |BlitPass|
  bool ConvertTextureToShaderRead(
      const std::shared_ptr<Texture>& texture) override;

  // |BlitPass|
  bool OnCopyTextureToTextureCommand(std::shared_ptr<Texture> source,
                                     std::shared_ptr<Texture> destination,
                                     IRect source_region,
                                     IPoint destination_origin,
                                     std::string_view label) override;

  // |BlitPass|
  bool OnCopyTextureToBufferCommand(std::shared_ptr<Texture> source,
                                    std::shared_ptr<DeviceBuffer> destination,
                                    IRect source_region,
                                    size_t destination_offset,
                                    std::string_view label) override;

  // |BlitPass|
  bool OnCopyBufferToTextureCommand(BufferView source,
                                    std::shared_ptr<Texture> destination,
                                    IRect destination_region,
                                    std::string_view label,
                                    uint32_t mip_level,
                                    uint32_t slice,
                                    bool convert_to_read) override;

  // |BlitPass|
  bool OnGenerateMipmapCommand(std::shared_ptr<Texture> texture,
                               std::string_view label) override;

  BlitPassD3D12(const BlitPassD3D12&) = delete;
  BlitPassD3D12& operator=(const BlitPassD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_BLIT_PASS_D3D12_H_
