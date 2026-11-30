// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/entity/contents/uber_sdf_batch.h"

#include <cstddef>
#include <cstdlib>
#include <cstring>

#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/contents/contents.h"
#include "impeller/entity/contents/pipelines.h"
#include "impeller/entity/contents/uber_sdf_contents.h"
#include "impeller/renderer/render_pass.h"
#include "impeller/renderer/vertex_descriptor.h"

namespace impeller {

namespace {

std::optional<bool> gEnabledForTesting;

/// Upper bound on instances per draw, to bound the transient allocation.
constexpr size_t kMaxInstancesPerDraw = 4096u;

constexpr std::array<float, 8> kUnitQuad = {0, 0, 1, 0, 0, 1, 1, 1};

}  // namespace

bool UberSDFInstanceBatch::IsEnabled() {
  if (gEnabledForTesting.has_value()) {
    return gEnabledForTesting.value();
  }
  // EXPERIMENT (DeviceLab A/B): enabled by default so existing perf tasks
  // exercise instancing. Set IMPELLER_SDF_INSTANCING=0 to disable.
  static const bool enabled = [] {
    const char* value = std::getenv("IMPELLER_SDF_INSTANCING");
    return value == nullptr || std::strcmp(value, "0") != 0;
  }();
  return enabled;
}

void UberSDFInstanceBatch::SetEnabledForTesting(std::optional<bool> enabled) {
  gEnabledForTesting = enabled;
}

std::shared_ptr<VertexDescriptor> UberSDFInstanceBatch::MakeVertexDescriptor() {
  using VS = UberSDFInstancedPipeline::VertexShader;
  using FS = UberSDFInstancedPipeline::FragmentShader;

  std::vector<ShaderStageIOSlot> slots;
  auto add = [&slots](ShaderStageIOSlot slot, size_t binding, size_t offset) {
    slot.binding = binding;
    slot.offset = offset;
    slots.push_back(slot);
  };
  constexpr size_t kVec4 = 4 * sizeof(float);
  add(VS::kInputUnitPosition, 0, 0);
  add(VS::kInputInstanceMvp0, 1, offsetof(UberSDFInstanceData, mvp));
  add(VS::kInputInstanceMvp1, 1, offsetof(UberSDFInstanceData, mvp) + kVec4);
  add(VS::kInputInstanceMvp2, 1,
      offsetof(UberSDFInstanceData, mvp) + 2 * kVec4);
  add(VS::kInputInstanceMvp3, 1,
      offsetof(UberSDFInstanceData, mvp) + 3 * kVec4);
  add(VS::kInputInstanceBounds, 1, offsetof(UberSDFInstanceData, bounds));
  add(VS::kInputInstanceColor, 1, offsetof(UberSDFInstanceData, color));
  add(VS::kInputInstanceRadii, 1, offsetof(UberSDFInstanceData, radii));
  add(VS::kInputInstanceSizePixel, 1,
      offsetof(UberSDFInstanceData, size_pixel));
  add(VS::kInputInstanceSuperellipse, 1,
      offsetof(UberSDFInstanceData, superellipse));
  add(VS::kInputInstanceCenterRight, 1,
      offsetof(UberSDFInstanceData, center_right));
  add(VS::kInputInstanceFlags, 1, offsetof(UberSDFInstanceData, flags));

  const std::vector<ShaderStageBufferLayout> layouts = {
      ShaderStageBufferLayout{.stride = 2 * sizeof(float),
                              .binding = 0,
                              .input_rate = VertexInputRate::kVertex},
      ShaderStageBufferLayout{.stride = sizeof(UberSDFInstanceData),
                              .binding = 1,
                              .input_rate = VertexInputRate::kInstance},
  };

  auto vertex_descriptor = std::make_shared<VertexDescriptor>();
  vertex_descriptor->RegisterDescriptorSetLayouts(VS::kDescriptorSetLayouts);
  vertex_descriptor->RegisterDescriptorSetLayouts(FS::kDescriptorSetLayouts);
  vertex_descriptor->SetStageInputs(slots, layouts);
  return vertex_descriptor;
}

UberSDFInstanceBatch::UberSDFInstanceBatch() = default;

UberSDFInstanceBatch::~UberSDFInstanceBatch() = default;

void UberSDFInstanceBatch::Append(const ContentContext& renderer,
                                  const Entity& entity,
                                  const UberSDFContents& contents,
                                  const std::shared_ptr<RenderPass>& pass) {
  if (!instances_.empty() &&
      (pass_ != pass || blend_mode_ != entity.GetBlendMode() ||
       instances_.size() >= kMaxInstancesPerDraw)) {
    Flush(renderer);
  }
  pass_ = pass;
  blend_mode_ = entity.GetBlendMode();
  contents.WriteInstance(entity, *pass, instances_.emplace_back());
}

bool UberSDFInstanceBatch::Flush(const ContentContext& renderer) {
  if (instances_.empty()) {
    return true;
  }
  FML_DCHECK(pass_);
  RenderPass& pass = *pass_;

  auto& data_host_buffer = renderer.GetTransientsDataBuffer();
  std::array<BufferView, 2> vertex_buffers = {
      data_host_buffer.Emplace(kUnitQuad.data(), sizeof(kUnitQuad),
                               alignof(float)),
      data_host_buffer.Emplace(instances_.data(),
                               instances_.size() * sizeof(UberSDFInstanceData),
                               alignof(float)),
  };

  ContentContextOptions options = OptionsFromPass(pass);
  options.blend_mode = blend_mode_;
  options.primitive_type = PrimitiveType::kTriangleStrip;
  options.depth_write_enabled = blend_mode_ == BlendMode::kSrc;

  pass.SetCommandLabel("UberSDFInstanced");
  pass.SetPipeline(renderer.GetUberSDFInstancedPipeline(options));
  pass.SetStencilReference(0);
  pass.SetVertexBuffer(vertex_buffers.data(), vertex_buffers.size());
  pass.SetElementCount(4u);
  pass.SetInstanceCount(instances_.size());
  bool result = pass.Draw().ok();

  instances_.clear();
  pass_.reset();
  return result;
}

}  // namespace impeller
