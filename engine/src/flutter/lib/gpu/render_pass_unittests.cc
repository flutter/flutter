// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/render_pass.h"

#include <algorithm>
#include <limits>
#include <optional>
#include <utility>
#include <vector>

#include "gmock/gmock.h"
#include "gtest/gtest.h"

#include "flutter/lib/gpu/binding_set.h"
#include "flutter/lib/gpu/command_buffer.h"
#include "flutter/lib/gpu/formats.h"
#include "flutter/lib/gpu/prepared_pipeline.h"
#include "flutter/lib/gpu/render_pipeline.h"
#include "flutter/lib/gpu/shader.h"
#include "fml/memory/ref_ptr.h"
#include "impeller/base/validation.h"
#include "impeller/core/device_buffer_descriptor.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/renderer/testing/mocks.h"

namespace flutter::gpu {
namespace {

fml::RefPtr<Shader> MakeShader(impeller::ShaderStage stage) {
  return Shader::Make("library", "Entrypoint", stage,
                      /*code_mapping=*/nullptr, /*inputs=*/{}, /*layouts=*/{},
                      /*uniform_structs=*/{}, /*uniform_textures=*/{},
                      /*descriptor_set_layouts=*/{});
}

// A shader declaring one uniform struct, "FrameInfo".
fml::RefPtr<Shader> MakeShaderWithUniform(impeller::ShaderStage stage) {
  absl::flat_hash_map<std::string, Shader::UniformBinding> uniform_structs;
  uniform_structs["FrameInfo"] = Shader::UniformBinding{
      .slot = impeller::ShaderUniformSlot{.name = "FrameInfo"},
      .metadata = impeller::ShaderMetadata{.name = "FrameInfo", .members = {}},
      .size_in_bytes = 64,
  };
  return Shader::Make("library", "Entrypoint", stage,
                      /*code_mapping=*/nullptr, /*inputs=*/{}, /*layouts=*/{},
                      std::move(uniform_structs), /*uniform_textures=*/{},
                      /*descriptor_set_layouts=*/{});
}

std::shared_ptr<impeller::Texture> MakeTexture(
    impeller::PixelFormat format,
    impeller::SampleCount sample_count = impeller::SampleCount::kCount1) {
  impeller::TextureDescriptor desc;
  desc.size = impeller::ISize{1, 1};
  desc.format = format;
  desc.sample_count = sample_count;
  desc.type = sample_count == impeller::SampleCount::kCount1
                  ? impeller::TextureType::kTexture2D
                  : impeller::TextureType::kTexture2DMultisample;
  desc.storage_mode = impeller::StorageMode::kDevicePrivate;
  auto texture =
      std::make_shared<::testing::NiceMock<impeller::testing::MockTexture>>(
          desc);
  ON_CALL(*texture, IsValid).WillByDefault(::testing::Return(true));
  ON_CALL(*texture, GetSize).WillByDefault(::testing::Return(desc.size));
  return texture;
}

// A pass with a single color attachment, begun on [command_buffer].
fml::RefPtr<RenderPass> MakeBegunRenderPass(CommandBuffer& command_buffer) {
  impeller::ColorAttachment color;
  color.texture = MakeTexture(impeller::PixelFormat::kR8G8B8A8UNormInt);
  color.load_action = impeller::LoadAction::kClear;
  color.store_action = impeller::StoreAction::kStore;

  auto render_pass = fml::MakeRefCounted<RenderPass>();
  render_pass->GetRenderTarget().SetColorAttachment(color, 0);
  EXPECT_TRUE(render_pass->Begin(command_buffer));
  return render_pass;
}

fml::RefPtr<RenderPipeline> MakeRenderPipeline() {
  auto vertex = MakeShader(impeller::ShaderStage::kVertex);
  auto fragment = MakeShader(impeller::ShaderStage::kFragment);
  return fml::MakeRefCounted<RenderPipeline>(vertex, fragment,
                                             vertex->CreateVertexDescriptor());
}

fml::RefPtr<DeviceBuffer> MakeDeviceBuffer(size_t size) {
  impeller::DeviceBufferDescriptor desc;
  desc.size = size;
  return fml::MakeRefCounted<DeviceBuffer>(
      std::make_shared<impeller::testing::MockDeviceBuffer>(desc));
}

size_t CountOps(const RenderPass& render_pass, RecordedOp kind) {
  size_t count = 0;
  render_pass.GetRecordingForTesting()->ops.ForEach(
      [&](const OpHeader& header) { count += header.op == kind ? 1 : 0; });
  return count;
}

// Regression test for https://github.com/flutter/flutter/issues/188712:
// SetDepthWriteEnable must honor its argument. It previously ignored the
// argument and always enabled depth writes, so disabling depth writes (for
// example to keep overlapping translucent draws from self-occluding) had no
// effect.
TEST(FlutterGpuRenderPassTest, SetDepthWriteEnableHonorsArgument) {
  auto render_pass = fml::MakeRefCounted<RenderPass>();

  InternalFlutterGpu_RenderPass_SetDepthWriteEnable(render_pass.get(), true);
  EXPECT_TRUE(render_pass->GetPipelineState().depth.depth_write_enabled);

  InternalFlutterGpu_RenderPass_SetDepthWriteEnable(render_pass.get(), false);
  EXPECT_FALSE(render_pass->GetPipelineState().depth.depth_write_enabled);
}

// Draws memoize the built pipeline until the pipeline-affecting state
// changes, so every state mutation must mark the state dirty (a missed
// mutation would silently draw with a stale pipeline).
TEST(FlutterGpuRenderPassTest, PipelineStateMutationsMarkStateDirty) {
  auto render_pass = fml::MakeRefCounted<RenderPass>();

  // A fresh pass must build a pipeline on first draw.
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());

  render_pass->ClearPipelineStateDirtyForTesting();
  InternalFlutterGpu_RenderPass_SetDepthWriteEnable(render_pass.get(), true);
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());

  render_pass->ClearPipelineStateDirtyForTesting();
  InternalFlutterGpu_RenderPass_SetColorBlendEnable(render_pass.get(), 0, true);
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());

  render_pass->ClearPipelineStateDirtyForTesting();
  InternalFlutterGpu_RenderPass_SetDepthCompareOperation(render_pass.get(), 0);
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());

  render_pass->ClearPipelineStateDirtyForTesting();
  render_pass->SetCullMode(impeller::CullMode::kBackFace);
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());

  render_pass->ClearPipelineStateDirtyForTesting();
  render_pass->SetWindingOrder(impeller::WindingOrder::kCounterClockwise);
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());

  render_pass->ClearPipelineStateDirtyForTesting();
  render_pass->SetPrimitiveType(impeller::PrimitiveType::kTriangleStrip);
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());

  render_pass->ClearPipelineStateDirtyForTesting();
  render_pass->SetPolygonMode(impeller::PolygonMode::kLine);
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());

  render_pass->ClearPipelineStateDirtyForTesting();
  auto pipeline = MakeRenderPipeline();
  render_pass->SetPipeline(pipeline.get());
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());
}

// Rebinding is a leaf call from Dart, which can't run the Dart API, and
// releasing the last reference to a pipeline's wrapper does. So a pass must
// not be what keeps the wrapper alive.
TEST(FlutterGpuRenderPassTest, BindingAPipelineDoesNotRetainItsWrapper) {
  auto render_pass = fml::MakeRefCounted<RenderPass>();
  auto pipeline = MakeRenderPipeline();
  std::weak_ptr<const RenderPipeline::Core> core = pipeline->GetCore();

  render_pass->SetPipeline(pipeline.get());
  EXPECT_TRUE(pipeline->HasOneRef());

  pipeline = nullptr;
  EXPECT_FALSE(core.expired());

  auto other = MakeRenderPipeline();
  render_pass->SetPipeline(other.get());
  EXPECT_TRUE(core.expired());
}

TEST(FlutterGpuRenderPassTest, BindingANullPipelineReleasesTheCore) {
  auto render_pass = fml::MakeRefCounted<RenderPass>();
  auto pipeline = MakeRenderPipeline();
  std::weak_ptr<const RenderPipeline::Core> core = pipeline->GetCore();

  render_pass->SetPipeline(pipeline.get());
  pipeline = nullptr;
  EXPECT_FALSE(core.expired());

  render_pass->SetPipeline(nullptr);
  EXPECT_TRUE(core.expired());
}

// Callers re-send the same fixed-function state and rebind the same pipeline
// ahead of most draws. Dirtying on those redundant assignments would rebuild
// the pipeline for every draw and leave the memoization doing nothing.
TEST(FlutterGpuRenderPassTest, RedundantPipelineStateAssignmentsAreIgnored) {
  auto render_pass = fml::MakeRefCounted<RenderPass>();
  auto pipeline = MakeRenderPipeline();

  render_pass->SetCullMode(impeller::CullMode::kBackFace);
  render_pass->SetWindingOrder(impeller::WindingOrder::kCounterClockwise);
  render_pass->SetPrimitiveType(impeller::PrimitiveType::kTriangleStrip);
  render_pass->SetPolygonMode(impeller::PolygonMode::kLine);
  render_pass->SetPipeline(pipeline.get());

  render_pass->ClearPipelineStateDirtyForTesting();
  render_pass->SetCullMode(impeller::CullMode::kBackFace);
  render_pass->SetWindingOrder(impeller::WindingOrder::kCounterClockwise);
  render_pass->SetPrimitiveType(impeller::PrimitiveType::kTriangleStrip);
  render_pass->SetPolygonMode(impeller::PolygonMode::kLine);
  render_pass->SetPipeline(pipeline.get());
  InternalFlutterGpu_RenderPass_SetColorBlendEnable(render_pass.get(), 0,
                                                    false);
  InternalFlutterGpu_RenderPass_SetDepthWriteEnable(render_pass.get(), false);
  EXPECT_FALSE(render_pass->IsPipelineStateDirtyForTesting());

  // A real change still dirties.
  render_pass->SetCullMode(impeller::CullMode::kFrontFace);
  EXPECT_TRUE(render_pass->IsPipelineStateDirtyForTesting());
}

// Draws record the pipeline state when it was last dirtied, so consecutive
// draws share one record.
TEST(FlutterGpuRenderPassTest, DrawsRecordPipelineStateOnlyWhenItChanges) {
  auto context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context);
  auto render_pass = MakeBegunRenderPass(*command_buffer);
  auto pipeline = MakeRenderPipeline();
  render_pass->SetPipeline(pipeline.get());

  EXPECT_TRUE(render_pass->Draw(3, 1, /*indexed=*/false));
  EXPECT_TRUE(render_pass->Draw(3, 1, /*indexed=*/false));
  render_pass->SetCullMode(impeller::CullMode::kBackFace);
  EXPECT_TRUE(render_pass->Draw(3, 1, /*indexed=*/false));
  // No index buffer bound.
  EXPECT_FALSE(render_pass->Draw(3, 1, /*indexed=*/true));

  EXPECT_EQ(CountOps(*render_pass, RecordedOp::kSetPipelineState), 2u);
  EXPECT_EQ(CountOps(*render_pass, RecordedOp::kDraw), 3u);
}

// Regression test for https://github.com/flutter/flutter/issues/194154:
// every color attachment of a pipeline used to get attachment 0's format, and
// blend state set for an index without an attachment was added to the
// pipeline as an attachment with an unknown format.
TEST(FlutterGpuRenderPassTest, PipelineColorAttachmentsTakeTheirOwnFormats) {
  auto context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context);
  auto render_pass = fml::MakeRefCounted<RenderPass>();
  for (auto [index, format] :
       {std::pair{0u, impeller::PixelFormat::kR16G16B16A16Float},
        std::pair{1u, impeller::PixelFormat::kR8G8B8A8UNormInt}}) {
    impeller::ColorAttachment color;
    color.texture = MakeTexture(format);
    color.load_action = impeller::LoadAction::kClear;
    color.store_action = impeller::StoreAction::kStore;
    render_pass->GetRenderTarget().SetColorAttachment(color, index);
  }
  ASSERT_TRUE(render_pass->Begin(*command_buffer));

  InternalFlutterGpu_RenderPass_SetColorBlendEnable(render_pass.get(), 3, true);
  auto pipeline = MakeRenderPipeline();
  render_pass->SetPipeline(pipeline.get());
  ASSERT_TRUE(render_pass->Draw(3, 1, /*indexed=*/false));

  std::optional<impeller::PipelineDescriptor> descriptor;
  render_pass->GetRecordingForTesting()->ops.ForEach(
      [&](const OpHeader& header) {
        if (header.op == RecordedOp::kSetPipelineState) {
          descriptor = static_cast<const SetPipelineStateOp&>(header)
                           .state.ToDescriptor();
        }
      });
  ASSERT_TRUE(descriptor.has_value());

  const auto& colors = descriptor->GetColorAttachmentDescriptors();
  ASSERT_EQ(colors.size(), 2u);
  EXPECT_EQ(colors.at(0).format, impeller::PixelFormat::kR16G16B16A16Float);
  EXPECT_EQ(colors.at(1).format, impeller::PixelFormat::kR8G8B8A8UNormInt);
}

// Once a pass ends its recording belongs to the replay thread, so the pass
// must not record anything more into it.
TEST(FlutterGpuRenderPassTest, EndedPassesRecordNothing) {
  auto context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context);
  auto render_pass = MakeBegunRenderPass(*command_buffer);
  auto pipeline = MakeRenderPipeline();
  render_pass->SetPipeline(pipeline.get());
  EXPECT_TRUE(render_pass->Draw(3, 1, /*indexed=*/false));

  {
    // The mock context makes no command buffer, so the inline replay fails.
    impeller::ScopedValidationDisable disable_validation;
    render_pass->End();
  }

  EXPECT_EQ(render_pass->GetRecordingForTesting(), nullptr);
  EXPECT_FALSE(render_pass->Draw(3, 1, /*indexed=*/false));
}

// A later command ends the open pass without telling the pass.
TEST(FlutterGpuRenderPassTest, PassesEndedByALaterPassRecordNothing) {
  auto context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context);
  auto first = MakeBegunRenderPass(*command_buffer);
  auto pipeline = MakeRenderPipeline();
  first->SetPipeline(pipeline.get());

  impeller::ScopedValidationDisable disable_validation;
  auto second = MakeBegunRenderPass(*command_buffer);

  EXPECT_EQ(first->GetRecordingForTesting(), nullptr);
  EXPECT_FALSE(first->Draw(3, 1, /*indexed=*/false));
  EXPECT_NE(second->GetRecordingForTesting(), nullptr);
}

TEST(FlutterGpuRenderPassTest, ViewsMustFitTheirBuffer) {
  auto context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context);
  auto render_pass = MakeBegunRenderPass(*command_buffer);
  auto shader = MakeShaderWithUniform(impeller::ShaderStage::kVertex);
  auto buffer = MakeDeviceBuffer(128);

  EXPECT_TRUE(render_pass->BindUniform(*shader, shader->GetUniformStructAt(0),
                                       *buffer, 64, 64));
  EXPECT_FALSE(render_pass->BindUniform(*shader, shader->GetUniformStructAt(0),
                                        *buffer, 100, 64));
  // A sum that overflows must not pass the bounds check.
  EXPECT_FALSE(render_pass->BindUniform(*shader, shader->GetUniformStructAt(0),
                                        *buffer, 64,
                                        std::numeric_limits<size_t>::max()));

  render_pass->BindVertexBuffer(0, *buffer, 64, 64);
  render_pass->BindVertexBuffer(0, *buffer, 100, 64);
  render_pass->BindIndexBuffer(*buffer, 100, 64, impeller::IndexType::k16bit);
  EXPECT_EQ(CountOps(*render_pass, RecordedOp::kBindVertexBuffer), 1u);
  EXPECT_EQ(CountOps(*render_pass, RecordedOp::kBindIndexBuffer), 0u);
}

// A shader reload swaps the reflection a recorded binding points into. The
// recording keeps the old reflection alive so the binding stays valid until
// replay.
TEST(FlutterGpuRenderPassTest, RecordingRetainsReflectionAcrossReload) {
  auto context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context);
  auto render_pass = MakeBegunRenderPass(*command_buffer);

  auto shader = MakeShaderWithUniform(impeller::ShaderStage::kVertex);
  auto buffer = MakeDeviceBuffer(128);
  ASSERT_TRUE(render_pass->BindUniform(*shader, shader->GetUniformStructAt(0),
                                       *buffer, 0, 64));

  std::weak_ptr<const Shader::Reflection> recorded = shader->GetReflection();
  auto reloaded = MakeShaderWithUniform(impeller::ShaderStage::kVertex);
  shader->ResetFrom(*reloaded);
  EXPECT_NE(shader->GetReflection(), recorded.lock());
  EXPECT_FALSE(recorded.expired());

  {
    // The mock context makes no command buffer, so the inline replay fails
    // and nothing else holds the recording.
    impeller::ScopedValidationDisable disable_validation;
    render_pass->End();
    command_buffer->Submit();
  }
  EXPECT_TRUE(recorded.expired());
}

// A pass with a color attachment per format, and a depth-stencil attachment
// unless its format is unknown, begun on [command_buffer].
fml::RefPtr<RenderPass> MakeBegunRenderPass(
    CommandBuffer& command_buffer,
    const std::vector<impeller::PixelFormat>& color_formats,
    impeller::PixelFormat depth_stencil_format,
    impeller::SampleCount sample_count = impeller::SampleCount::kCount1) {
  auto render_pass = fml::MakeRefCounted<RenderPass>();
  for (size_t i = 0; i < color_formats.size(); i++) {
    impeller::ColorAttachment color;
    color.texture = MakeTexture(color_formats[i], sample_count);
    color.load_action = impeller::LoadAction::kClear;
    color.store_action = impeller::StoreAction::kStore;
    render_pass->GetRenderTarget().SetColorAttachment(color, i);
  }
  if (depth_stencil_format != impeller::PixelFormat::kUnknown) {
    impeller::DepthAttachment depth;
    depth.texture = MakeTexture(depth_stencil_format, sample_count);
    render_pass->GetRenderTarget().SetDepthAttachment(depth);
    impeller::StencilAttachment stencil;
    stencil.texture = depth.texture;
    render_pass->GetRenderTarget().SetStencilAttachment(stencil);
  }
  EXPECT_TRUE(render_pass->Begin(command_buffer));
  return render_pass;
}

// Packs a pipeline state the way the Dart `PreparedPipeline` does, with the
// state of a pass that calls no setters.
std::vector<int32_t> PackDefaultState(
    const std::vector<FlutterGPUPixelFormat>& color_formats,
    FlutterGPUPixelFormat depth_stencil_format,
    int sample_count = 1) {
  std::vector<int32_t> packed(kPackedPipelineStateHeaderInts +
                              color_formats.size() *
                                  kPackedColorAttachmentInts);
  packed[0] = sample_count;
  packed[1] = static_cast<int32_t>(depth_stencil_format);
  packed[2] = static_cast<int32_t>(color_formats.size());
  packed[3] = static_cast<int32_t>(FlutterGPUCullMode::kNone);
  packed[4] = static_cast<int32_t>(FlutterGPUWindingOrder::kClockwise);
  packed[5] = static_cast<int32_t>(FlutterGPUPrimitiveType::kTriangle);
  packed[6] = static_cast<int32_t>(FlutterGPUPolygonMode::kFill);
  packed[7] = 0;
  packed[8] = static_cast<int32_t>(FlutterGPUCompareFunction::kAlways);
  for (size_t face : {9, 15}) {
    packed[face] = static_cast<int32_t>(FlutterGPUCompareFunction::kAlways);
    packed[face + 1] = static_cast<int32_t>(FlutterGPUStencilOperation::kKeep);
    packed[face + 2] = static_cast<int32_t>(FlutterGPUStencilOperation::kKeep);
    packed[face + 3] = static_cast<int32_t>(FlutterGPUStencilOperation::kKeep);
    packed[face + 4] = -1;
    packed[face + 5] = -1;
  }
  for (size_t i = 0; i < color_formats.size(); i++) {
    packed[kPackedPipelineStateHeaderInts + i * kPackedColorAttachmentInts] =
        static_cast<int32_t>(color_formats[i]);
  }
  return packed;
}

// A pipeline is prepared for a key built from Dart values. It has to be the
// key a pass computes from its target and its setters, or the draw misses
// the prepared pipeline and compiles another one.
TEST(FlutterGpuPreparedPipelineTest, UnpackedStateMatchesAnUntouchedPass) {
  auto context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context);
  auto render_pass =
      MakeBegunRenderPass(*command_buffer,
                          {impeller::PixelFormat::kR8G8B8A8UNormInt,
                           impeller::PixelFormat::kR16G16B16A16Float},
                          impeller::PixelFormat::kD24UnormS8Uint);

  const absl::StatusOr<PipelineState> state = UnpackPipelineState(
      PackDefaultState({FlutterGPUPixelFormat::kR8G8B8A8UNormInt,
                        FlutterGPUPixelFormat::kR16G16B16A16Float},
                       FlutterGPUPixelFormat::kD24UnormS8Uint),
      /*supports_offscreen_msaa=*/true);
  ASSERT_TRUE(state.ok()) << state.status().message();
  EXPECT_TRUE(*state == render_pass->GetPipelineState());
  EXPECT_EQ(absl::HashOf(*state),
            absl::HashOf(render_pass->GetPipelineState()));
}

TEST(FlutterGpuPreparedPipelineTest, UnpackedStateMatchesAConfiguredPass) {
  auto context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context);
  auto render_pass = MakeBegunRenderPass(
      *command_buffer,
      {impeller::PixelFormat::kR8G8B8A8UNormInt,
       impeller::PixelFormat::kR8G8B8A8UNormInt},
      impeller::PixelFormat::kD32FloatS8UInt, impeller::SampleCount::kCount4);

  // The Dart enum indices a renderer would send through the pass setters.
  const int cull_mode = static_cast<int>(FlutterGPUCullMode::kBackFace);
  const int winding =
      static_cast<int>(FlutterGPUWindingOrder::kCounterClockwise);
  const int primitive =
      static_cast<int>(FlutterGPUPrimitiveType::kTriangleStrip);
  const int polygon = static_cast<int>(FlutterGPUPolygonMode::kLine);
  const int depth_compare = static_cast<int>(FlutterGPUCompareFunction::kLess);
  const int front[] = {
      static_cast<int>(FlutterGPUCompareFunction::kEqual),
      static_cast<int>(FlutterGPUStencilOperation::kZero),
      static_cast<int>(FlutterGPUStencilOperation::kInvert),
      static_cast<int>(FlutterGPUStencilOperation::kSetToReferenceValue),
      0x0F,
      0xF0};
  const int back[] = {
      static_cast<int>(FlutterGPUCompareFunction::kNotEqual),
      static_cast<int>(FlutterGPUStencilOperation::kKeep),
      static_cast<int>(FlutterGPUStencilOperation::kIncrementClamp),
      static_cast<int>(FlutterGPUStencilOperation::kDecrementWrap),
      0xFF,
      -1};
  const int equation[] = {
      static_cast<int>(FlutterGPUBlendOperation::kSubtract),
      static_cast<int>(FlutterGPUBlendFactor::kOne),
      static_cast<int>(FlutterGPUBlendFactor::kOneMinusSourceColor),
      static_cast<int>(FlutterGPUBlendOperation::kReverseSubtract),
      static_cast<int>(FlutterGPUBlendFactor::kDestinationAlpha),
      static_cast<int>(FlutterGPUBlendFactor::kZero)};

  InternalFlutterGpu_RenderPass_SetCullMode(render_pass.get(), cull_mode);
  InternalFlutterGpu_RenderPass_SetWindingOrder(render_pass.get(), winding);
  InternalFlutterGpu_RenderPass_SetPrimitiveType(render_pass.get(), primitive);
  InternalFlutterGpu_RenderPass_SetPolygonMode(render_pass.get(), polygon);
  InternalFlutterGpu_RenderPass_SetDepthWriteEnable(render_pass.get(), true);
  InternalFlutterGpu_RenderPass_SetDepthCompareOperation(render_pass.get(),
                                                         depth_compare);
  InternalFlutterGpu_RenderPass_SetStencilConfig(
      render_pass.get(), front[0], front[1], front[2], front[3], front[4],
      front[5], /*target_face=*/1);
  InternalFlutterGpu_RenderPass_SetStencilConfig(
      render_pass.get(), back[0], back[1], back[2], back[3], back[4], back[5],
      /*target_face=*/2);
  // The first attachment blends with the equation a pass starts with, and the
  // second has an equation but does not blend.
  InternalFlutterGpu_RenderPass_SetColorBlendEnable(render_pass.get(), 0, true);
  InternalFlutterGpu_RenderPass_SetColorBlendEquation(
      render_pass.get(), 1, equation[0], equation[1], equation[2], equation[3],
      equation[4], equation[5]);

  std::vector<int32_t> packed =
      PackDefaultState({FlutterGPUPixelFormat::kR8G8B8A8UNormInt,
                        FlutterGPUPixelFormat::kR8G8B8A8UNormInt},
                       FlutterGPUPixelFormat::kD32FloatS8UInt,
                       /*sample_count=*/4);
  packed[3] = cull_mode;
  packed[4] = winding;
  packed[5] = primitive;
  packed[6] = polygon;
  packed[7] = 1;
  packed[8] = depth_compare;
  std::copy(std::begin(front), std::end(front), packed.begin() + 9);
  std::copy(std::begin(back), std::end(back), packed.begin() + 15);
  const size_t first = kPackedPipelineStateHeaderInts;
  const size_t second = first + kPackedColorAttachmentInts;
  packed[first + 1] = 1;
  packed[second + 2] = 1;
  std::copy(std::begin(equation), std::end(equation),
            packed.begin() + second + 3);

  const absl::StatusOr<PipelineState> state =
      UnpackPipelineState(packed, /*supports_offscreen_msaa=*/true);
  ASSERT_TRUE(state.ok()) << state.status().message();
  EXPECT_TRUE(*state == render_pass->GetPipelineState());
  EXPECT_EQ(absl::HashOf(*state),
            absl::HashOf(render_pass->GetPipelineState()));

  // The state is not trivially the default one.
  EXPECT_EQ(state->sample_count, impeller::SampleCount::kCount4);
  EXPECT_EQ(state->depth_format, impeller::PixelFormat::kD32FloatS8UInt);
  EXPECT_EQ(state->stencil_format, impeller::PixelFormat::kD32FloatS8UInt);
  EXPECT_EQ(state->stencil_back.write_mask, 0xFFFFFFFFu);
  EXPECT_TRUE(state->colors[0].blending_enabled);
  EXPECT_EQ(state->colors[0].src_color_blend_factor,
            impeller::BlendFactor::kSourceAlpha);
  EXPECT_FALSE(state->colors[1].blending_enabled);
  EXPECT_EQ(state->colors[1].color_blend_op,
            impeller::BlendOperation::kSubtract);
}

// Where offscreen MSAA is unavailable a pass draws into the resolve texture,
// so a pipeline prepared for four samples is the single sample one.
TEST(FlutterGpuPreparedPipelineTest, UnpackFallsBackToOneSample) {
  const std::vector<int32_t> packed =
      PackDefaultState({FlutterGPUPixelFormat::kR8G8B8A8UNormInt},
                       FlutterGPUPixelFormat::kUnknown, /*sample_count=*/4);
  absl::StatusOr<PipelineState> state =
      UnpackPipelineState(packed, /*supports_offscreen_msaa=*/true);
  ASSERT_TRUE(state.ok());
  EXPECT_EQ(state->sample_count, impeller::SampleCount::kCount4);

  state = UnpackPipelineState(packed, /*supports_offscreen_msaa=*/false);
  ASSERT_TRUE(state.ok());
  EXPECT_EQ(state->sample_count, impeller::SampleCount::kCount1);
}

// A stencil only format has no depth to write.
TEST(FlutterGpuPreparedPipelineTest, UnpackSplitsTheDepthStencilFormat) {
  absl::StatusOr<PipelineState> state = UnpackPipelineState(
      PackDefaultState({FlutterGPUPixelFormat::kR8G8B8A8UNormInt},
                       FlutterGPUPixelFormat::kS8UInt),
      /*supports_offscreen_msaa=*/true);
  ASSERT_TRUE(state.ok());
  EXPECT_EQ(state->stencil_format, impeller::PixelFormat::kS8UInt);
  EXPECT_EQ(state->depth_format, impeller::PixelFormat::kUnknown);

  state = UnpackPipelineState(
      PackDefaultState({FlutterGPUPixelFormat::kR8G8B8A8UNormInt},
                       FlutterGPUPixelFormat::kUnknown),
      /*supports_offscreen_msaa=*/true);
  ASSERT_TRUE(state.ok());
  EXPECT_EQ(state->stencil_format, impeller::PixelFormat::kUnknown);
  EXPECT_EQ(state->depth_format, impeller::PixelFormat::kUnknown);
}

TEST(FlutterGpuPreparedPipelineTest, UnpackRejectsMalformedLayouts) {
  const auto message = [](const std::vector<int32_t>& packed) {
    const absl::StatusOr<PipelineState> state =
        UnpackPipelineState(packed, /*supports_offscreen_msaa=*/true);
    EXPECT_FALSE(state.ok());
    return std::string(state.status().message());
  };

  std::vector<int32_t> packed =
      PackDefaultState({FlutterGPUPixelFormat::kR8G8B8A8UNormInt},
                       FlutterGPUPixelFormat::kUnknown, /*sample_count=*/2);
  EXPECT_THAT(message(packed), ::testing::HasSubstr("sampleCount"));

  packed = PackDefaultState({FlutterGPUPixelFormat::kUnknown},
                            FlutterGPUPixelFormat::kUnknown);
  EXPECT_THAT(message(packed), ::testing::HasSubstr("colorFormats[0]"));

  packed = PackDefaultState(std::vector<FlutterGPUPixelFormat>(
                                PipelineState::kMaxColorAttachments + 1,
                                FlutterGPUPixelFormat::kR8G8B8A8UNormInt),
                            FlutterGPUPixelFormat::kUnknown);
  EXPECT_THAT(message(packed), ::testing::HasSubstr("at most 8"));

  packed = PackDefaultState({FlutterGPUPixelFormat::kR8G8B8A8UNormInt},
                            FlutterGPUPixelFormat::kUnknown);
  packed.pop_back();
  EXPECT_THAT(message(packed), ::testing::HasSubstr("wrong length"));
  EXPECT_THAT(message({}), ::testing::HasSubstr("too short"));
}

}  // namespace
}  // namespace flutter::gpu
