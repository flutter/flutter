// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_BLIT_PASS_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_BLIT_PASS_D3D11_H_

#include <functional>
#include <memory>
#include <string>
#include <vector>

#include "impeller/renderer/backend/d3d11/d3d11.h"
#include "impeller/renderer/blit_pass.h"

namespace impeller {

class ContextD3D11;

//------------------------------------------------------------------------------
/// @brief      A blit pass for the D3D11 backend. Commands are recorded and
///             then executed on the immediate context when the pass is
///             encoded. Texture to buffer copies (readbacks) are synchronous.
///
class BlitPassD3D11 final : public BlitPass {
 public:
  // |BlitPass|
  ~BlitPassD3D11() override;

 private:
  friend class CommandBufferD3D11;

  using Command = std::function<bool(const ContextD3D11& context,
                                     ID3D11DeviceContext* device_context)>;

  struct RecordedCommand {
    std::string label;
    Command command;
  };

  std::shared_ptr<const ContextD3D11> context_;
  std::vector<RecordedCommand> commands_;
  std::string label_;

  explicit BlitPassD3D11(std::shared_ptr<const ContextD3D11> context);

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

  BlitPassD3D11(const BlitPassD3D11&) = delete;

  BlitPassD3D11& operator=(const BlitPassD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_BLIT_PASS_D3D11_H_
