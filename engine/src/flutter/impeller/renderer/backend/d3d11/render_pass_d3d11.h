// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_RENDER_PASS_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_RENDER_PASS_D3D11_H_

#include <memory>
#include <string>
#include <vector>

#include "impeller/renderer/render_pass.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      A render pass that executes its commands on the D3D11 immediate
///             context when it is encoded, so encode order is execution order.
///
class RenderPassD3D11 final : public RenderPass {
 public:
  RenderPassD3D11(std::shared_ptr<const Context> context,
                  const RenderTarget& target);

  // |RenderPass|
  ~RenderPassD3D11() override;

  // |RenderPass|
  bool IsValid() const override;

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
                           const SampledImageSlot& slot,
                           std::unique_ptr<ShaderMetadata> metadata,
                           std::shared_ptr<const Texture> texture,
                           raw_ptr<const Sampler> sampler) override;

  // |RenderPass|
  bool BindDynamicResource(ShaderStage stage,
                           DescriptorType type,
                           const ShaderUniformSlot& slot,
                           std::unique_ptr<ShaderMetadata> metadata,
                           BufferView view) override;

 private:
  /// The shader stage and name of a bound resource. The base class does not
  /// record these, and D3D11 binds resources to registers found by name.
  struct BindingD3D11 {
    ShaderStage stage = ShaderStage::kUnknown;
    std::string name;
  };

  std::string label_;
  bool is_valid_ = false;
  // Parallel to `bound_buffers_`.
  std::vector<BindingD3D11> buffer_bindings_;
  // Parallel to `bound_textures_`.
  std::vector<BindingD3D11> texture_bindings_;

  // |RenderPass|
  void OnSetLabel(std::string_view label) override;

  // |RenderPass|
  bool OnEncodeCommands(const Context& context) const override;

  RenderPassD3D11(const RenderPassD3D11&) = delete;

  RenderPassD3D11& operator=(const RenderPassD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_RENDER_PASS_D3D11_H_
