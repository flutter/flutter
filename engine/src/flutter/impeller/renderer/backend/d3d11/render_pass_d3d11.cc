// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/render_pass_d3d11.h"

#include <utility>

#include "impeller/base/validation.h"

namespace impeller {

RenderPassD3D11::RenderPassD3D11(std::shared_ptr<const Context> context,
                                 const RenderTarget& target)
    : RenderPass(std::move(context), target) {}

// |RenderPass|
RenderPassD3D11::~RenderPassD3D11() = default;

// |RenderPass|
bool RenderPassD3D11::IsValid() const {
  return false;
}

// |RenderPass|
void RenderPassD3D11::OnSetLabel(std::string_view label) {}

// |RenderPass|
bool RenderPassD3D11::OnEncodeCommands(const Context& context) const {
  VALIDATION_LOG << "D3D11 render passes are not implemented yet.";
  return false;
}

}  // namespace impeller
