// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_RENDER_PASS_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_RENDER_PASS_D3D11_H_

#include <memory>

#include "impeller/renderer/render_pass.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      A render pass for the D3D11 backend.
///
///             TODO(gaaclarke): This is a placeholder that fails to encode.
///             Rendering is implemented in a follow-up.
///
class RenderPassD3D11 final : public RenderPass {
 public:
  RenderPassD3D11(std::shared_ptr<const Context> context,
                  const RenderTarget& target);

  // |RenderPass|
  ~RenderPassD3D11() override;

  // |RenderPass|
  bool IsValid() const override;

 private:
  // |RenderPass|
  void OnSetLabel(std::string_view label) override;

  // |RenderPass|
  bool OnEncodeCommands(const Context& context) const override;

  RenderPassD3D11(const RenderPassD3D11&) = delete;

  RenderPassD3D11& operator=(const RenderPassD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_RENDER_PASS_D3D11_H_
