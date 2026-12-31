// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/entity/contents/uber_sdf_batch.h"

#include <array>
#include <cstddef>

#include "impeller/base/flags.h"
#include "impeller/base/validation.h"
#include "impeller/entity/contents/content_context.h"
#include "impeller/entity/contents/contents.h"
#include "impeller/entity/contents/pipelines.h"
#include "impeller/entity/contents/uber_sdf_contents.h"
#include "impeller/renderer/capabilities.h"
#include "impeller/renderer/context.h"
#include "impeller/renderer/render_pass.h"
#include "impeller/renderer/shader_library.h"
#include "impeller/renderer/vertex_descriptor.h"

namespace impeller {

namespace {

constexpr std::array<float, 8> kUnitQuad = {0, 0, 1, 0, 0, 1, 1, 1};

}  // namespace

bool UberSDFInstanceBatch::IsSupported(const Context& context) {
  using VS = UberSDFInstancedPipeline::VertexShader;
  using FS = UberSDFInstancedPipeline::FragmentShader;

  const Flags& flags = context.GetFlags();
  if (!flags.use_sdfs || !flags.use_sdf_instancing) {
    return false;
  }
  if (context.GetCapabilities()->GetMaxInstancedVertexAttributes() <
      VS::kAllShaderStageInputs.size()) {
    return false;
  }
  // The instanced shaders are only in the modern shader library, which not
  // every context registers.
  const std::shared_ptr<ShaderLibrary>& library = context.GetShaderLibrary();
  return library &&
         library->GetFunction(VS::kEntrypointName, ShaderStage::kVertex) &&
         library->GetFunction(FS::kEntrypointName, ShaderStage::kFragment);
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
  add(VS::kInputInstanceSizePixel, 1, offsetof(UberSDFInstanceData, size));
  add(VS::kInputInstanceSuperellipse, 1,
      offsetof(UberSDFInstanceData, superellipse_degree));
  add(VS::kInputInstanceCenterRight, 1,
      offsetof(UberSDFInstanceData, circle_center_right));
  add(VS::kInputInstanceFlags, 1, offsetof(UberSDFInstanceData, type));
  FML_DCHECK(slots.size() == VS::kAllShaderStageInputs.size())
      << "Every vertex shader input must be wired up.";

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

UberSDFInstanceBatch::UberSDFInstanceBatch(UberSDFInstanceBatch&&) noexcept =
    default;

UberSDFInstanceBatch& UberSDFInstanceBatch::operator=(
    UberSDFInstanceBatch&&) noexcept = default;

void UberSDFInstanceBatch::Append(const ContentContext& renderer,
                                  const Entity& entity,
                                  const UberSDFContents& contents,
                                  RenderPass& pass) {
  FML_DCHECK(entity.GetBlendMode() <= Entity::kLastPipelineBlendMode);
  UberSDFInstanceData instance;
  contents.WriteInstance(entity, pass, instance);
  if (instance.bounds.IsEmpty()) {
    // Matches the non-instanced path, where `FillRectGeometry` draws nothing
    // for empty (e.g. inverted or NaN) bounds.
    return;
  }
  if (!instances_.empty() && (blend_mode_ != entity.GetBlendMode() ||
                              instances_.size() >= kMaxInstancesPerDraw)) {
    Flush(renderer, pass);
  }
  blend_mode_ = entity.GetBlendMode();
  instances_.push_back(instance);
}

bool UberSDFInstanceBatch::Flush(const ContentContext& renderer,
                                 RenderPass& pass) {
  if (instances_.empty()) {
    return true;
  }
  const size_t instance_count = instances_.size();

  ContentContextOptions options = OptionsFromPass(pass);
  options.blend_mode = blend_mode_;
  options.primitive_type = PrimitiveType::kTriangleStrip;
  options.depth_write_enabled = blend_mode_ == BlendMode::kSrc;
  PipelineRef pipeline = renderer.GetUberSDFInstancedPipeline(options);

  auto& data_host_buffer = renderer.GetTransientsDataBuffer();
  std::array<BufferView, 2> vertex_buffers = {
      data_host_buffer.Emplace(kUnitQuad.data(), sizeof(kUnitQuad),
                               alignof(float)),
      data_host_buffer.Emplace(instances_.data(),
                               instance_count * sizeof(UberSDFInstanceData),
                               alignof(float)),
  };

  // The pending instances are consumed whether or not the draw succeeds.
  instances_.clear();

  // Validate and bind the vertex buffers before anything else touches the
  // pass: the command label may open a debug group that is only closed by
  // `Draw`. Never draw after a failed `SetVertexBuffer`, since a previous
  // draw's buffers would still be bound and could be read out of bounds.
  if (!pipeline || !vertex_buffers[0] || !vertex_buffers[1]) {
    VALIDATION_LOG << "Could not prepare the instanced UberSDF draw.";
    return false;
  }
  if (!pass.SetVertexBuffer(vertex_buffers.data(), vertex_buffers.size())) {
    return false;
  }

  pass.SetCommandLabel("UberSDFInstanced");
  pass.SetPipeline(pipeline);
  pass.SetStencilReference(0);
  pass.SetElementCount(4u);
  pass.SetInstanceCount(instance_count);
  return pass.Draw().ok();
}

}  // namespace impeller
