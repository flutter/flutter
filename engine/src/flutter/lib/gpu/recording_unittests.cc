// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/recording.h"

#include <deque>
#include <future>
#include <map>
#include <memory>
#include <string>
#include <thread>
#include <utility>
#include <vector>

#include "flutter/fml/synchronization/count_down_latch.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/fml/thread.h"
#include "flutter/lib/gpu/binding_set.h"
#include "flutter/lib/gpu/command_buffer.h"
#include "flutter/lib/gpu/context.h"
#include "flutter/lib/gpu/device_buffer.h"
#include "flutter/lib/gpu/render_pass.h"
#include "flutter/lib/gpu/render_pipeline.h"
#include "flutter/lib/gpu/replay.h"
#include "flutter/lib/gpu/shader.h"
#include "flutter/lib/gpu/texture.h"
#include "fml/memory/ref_ptr.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include "impeller/base/validation.h"
#include "impeller/core/device_buffer_descriptor.h"
#include "impeller/core/sampler_descriptor.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/renderer/pipeline.h"
#include "impeller/renderer/shader_function.h"
#include "impeller/renderer/shader_library.h"
#include "impeller/renderer/testing/mocks.h"

namespace flutter::gpu {
namespace {

using ::impeller::testing::MockCommandBuffer;
using ::impeller::testing::MockCommandQueue;
using ::impeller::testing::MockDeviceBuffer;
using ::impeller::testing::MockImpellerContext;
using ::impeller::testing::MockPipelineLibrary;
using ::impeller::testing::MockSampler;
using ::impeller::testing::MockSamplerLibrary;
using ::impeller::testing::MockTexture;
using ::testing::_;
using ::testing::NiceMock;
using ::testing::Return;

class FakeShaderFunction : public impeller::ShaderFunction {
 public:
  explicit FakeShaderFunction(impeller::ShaderStage stage)
      : ShaderFunction(impeller::UniqueID(), "function", stage) {}
};

// Resolves every name, unless told not to.
class FakeShaderLibrary : public impeller::ShaderLibrary {
 public:
  bool IsValid() const override { return true; }

  std::shared_ptr<const impeller::ShaderFunction> GetFunction(
      std::string_view name,
      impeller::ShaderStage stage) override {
    if (!resolves) {
      return nullptr;
    }
    // The same function until it is unregistered, as in a real library, so
    // that descriptors built from it compare equal.
    std::shared_ptr<const impeller::ShaderFunction>& function =
        functions_[{std::string(name), stage}];
    if (!function) {
      function = std::make_shared<FakeShaderFunction>(stage);
    }
    return function;
  }

  void RegisterFunction(std::string name,
                        impeller::ShaderStage stage,
                        std::shared_ptr<fml::Mapping> code,
                        RegistrationCallback callback) override {
    callback(true);
  }

  void UnregisterFunction(std::string name,
                          impeller::ShaderStage stage) override {
    functions_.erase({name, stage});
  }

  bool resolves = true;

 private:
  std::map<std::pair<std::string, impeller::ShaderStage>,
           std::shared_ptr<const impeller::ShaderFunction>>
      functions_;
};

class FakePipeline : public impeller::Pipeline<impeller::PipelineDescriptor> {
 public:
  explicit FakePipeline(const impeller::PipelineDescriptor& desc)
      : Pipeline(std::weak_ptr<impeller::PipelineLibrary>(), desc) {}

  bool IsValid() const override { return true; }
};

// A render pass that logs what a test wants to look at.
class FakeRenderPass : public impeller::RenderPass {
 public:
  FakeRenderPass(std::shared_ptr<const impeller::Context> context,
                 const impeller::RenderTarget& target)
      : RenderPass(std::move(context), target) {}

  bool IsValid() const override { return true; }

  void OnSetLabel(std::string_view label) override {}

  bool OnEncodeCommands(const impeller::Context& context) const override {
    return true;
  }

  void SetPipeline(impeller::PipelineRef pipeline) override { pipelines++; }

  void SetStencilReference(uint32_t value) override {
    stencil_reference = value;
  }

  void SetViewport(impeller::Viewport viewport) override {}

  void SetScissor(impeller::IRect32 scissor) override {}

  void SetElementCount(size_t count) override { element_count = count; }

  void SetInstanceCount(size_t count) override {}

  bool SetVertexBuffer(impeller::BufferView vertex_buffers[],
                       size_t vertex_buffer_count) override {
    last_vertex_buffer_count = vertex_buffer_count;
    return true;
  }

  bool SetIndexBuffer(impeller::BufferView index_buffer,
                      impeller::IndexType index_type) override {
    last_index_type = index_type;
    return true;
  }

  bool BindResource(impeller::ShaderStage stage,
                    impeller::DescriptorType type,
                    const impeller::ShaderUniformSlot& slot,
                    const impeller::ShaderMetadata* metadata,
                    impeller::BufferView view) override {
    if (log_binds) {
      buffer_offsets.push_back(view.GetRange().offset);
    }
    binds++;
    return true;
  }

  bool BindResource(
      impeller::ShaderStage stage,
      impeller::DescriptorType type,
      const impeller::SampledImageSlot& slot,
      const impeller::ShaderMetadata* metadata,
      std::shared_ptr<const impeller::Texture> texture,
      impeller::raw_ptr<const impeller::Sampler> sampler) override {
    binds++;
    return true;
  }

  absl::Status Draw() override {
    draws++;
    if (log_binds) {
      binds_per_draw.push_back(binds);
    }
    binds = 0;
    return absl::OkStatus();
  }

  bool log_binds = false;
  std::vector<size_t> buffer_offsets;
  std::vector<size_t> binds_per_draw;
  size_t binds = 0;
  size_t draws = 0;
  size_t pipelines = 0;
  size_t element_count = 0;
  size_t last_vertex_buffer_count = 0;
  impeller::IndexType last_index_type = impeller::IndexType::kUnknown;
  uint32_t stencil_reference = 0;
};

fml::RefPtr<Shader> MakeShader(impeller::ShaderStage stage) {
  absl::flat_hash_map<std::string, Shader::UniformBinding> uniform_structs;
  for (const char* name : {"FrameInfo", "NodeInfo"}) {
    uniform_structs[name] = Shader::UniformBinding{
        .slot = impeller::ShaderUniformSlot{.name = name},
        .metadata = impeller::ShaderMetadata{.name = name, .members = {}},
        .size_in_bytes = 64,
    };
  }
  absl::flat_hash_map<std::string, Shader::TextureBinding> uniform_textures;
  Shader::TextureBinding texture_binding;
  texture_binding.slot = impeller::SampledImageSlot{.name = "tex"};
  texture_binding.metadata =
      impeller::ShaderMetadata{.name = "tex", .members = {}};
  uniform_textures["tex"] = texture_binding;
  return Shader::Make("library", "Entrypoint", stage,
                      /*code_mapping=*/nullptr, /*inputs=*/{}, /*layouts=*/{},
                      std::move(uniform_structs), std::move(uniform_textures),
                      /*descriptor_set_layouts=*/{});
}

class FlutterGpuRecordingTest : public ::testing::Test {
 protected:
  void SetUp() override {
    context_ = std::make_shared<NiceMock<MockImpellerContext>>();
    impeller_command_buffer_ =
        std::make_shared<NiceMock<MockCommandBuffer>>(context_);
    command_queue_ = std::make_shared<NiceMock<MockCommandQueue>>();
    sampler_library_ = std::make_shared<NiceMock<MockSamplerLibrary>>();
    pipeline_library_ = std::make_shared<NiceMock<MockPipelineLibrary>>();
    shader_library_ = std::make_shared<FakeShaderLibrary>();
    sampler_ = std::make_shared<MockSampler>(impeller::SamplerDescriptor{});

    ON_CALL(*context_, GetBackendType)
        .WillByDefault(Return(impeller::Context::BackendType::kMetal));
    ON_CALL(*context_, GetCommandQueue).WillByDefault(Return(command_queue_));
    ON_CALL(*context_, GetSamplerLibrary)
        .WillByDefault(Return(sampler_library_));
    ON_CALL(*context_, GetPipelineLibrary)
        .WillByDefault(Return(pipeline_library_));
    ON_CALL(*context_, GetShaderLibrary).WillByDefault(Return(shader_library_));
    ON_CALL(*context_, CreateCommandBuffer)
        .WillByDefault(Return(impeller_command_buffer_));
    ON_CALL(*impeller_command_buffer_, IsValid).WillByDefault(Return(true));
    ON_CALL(*impeller_command_buffer_, OnCreateRenderPass)
        .WillByDefault([this](const impeller::RenderTarget& target) {
          last_pass_ = std::make_shared<FakeRenderPass>(context_, target);
          return last_pass_;
        });
    ON_CALL(*sampler_library_, GetSampler)
        .WillByDefault(
            Return(impeller::raw_ptr<const impeller::Sampler>(sampler_)));
    ON_CALL(*pipeline_library_, GetPipeline(_, _, _))
        .WillByDefault([this](impeller::PipelineDescriptor descriptor,
                              bool async, bool threadsafe) {
          pipeline_builds_++;
          std::promise<
              std::shared_ptr<impeller::Pipeline<impeller::PipelineDescriptor>>>
              promise;
          promise.set_value(build_fails_
                                ? nullptr
                                : std::make_shared<FakePipeline>(descriptor));
          return impeller::PipelineFuture<impeller::PipelineDescriptor>{
              descriptor, promise.get_future().share()};
        });
    // The GPU finishes immediately.
    ON_CALL(*command_queue_, Submit(_, _))
        .WillByDefault(
            [](const std::vector<std::shared_ptr<impeller::CommandBuffer>>&,
               const impeller::CommandQueue::CompletionCallback& callback) {
              if (callback) {
                callback(impeller::CommandBuffer::Status::kCompleted);
              }
              return absl::OkStatus();
            });

    vertex_ = MakeShader(impeller::ShaderStage::kVertex);
    fragment_ = MakeShader(impeller::ShaderStage::kFragment);
    pipeline_ = fml::MakeRefCounted<RenderPipeline>(
        vertex_, fragment_, vertex_->CreateVertexDescriptor());
    buffer_ = MakeBuffer(4096);
    texture_ = MakeTexture();
  }

  // Default actions can form a cycle through the context.
  void TearDown() override { ::testing::Mock::VerifyAndClear(context_.get()); }

  fml::RefPtr<DeviceBuffer> MakeBuffer(size_t size) {
    impeller::DeviceBufferDescriptor desc;
    desc.size = size;
    return fml::MakeRefCounted<DeviceBuffer>(
        std::make_shared<NiceMock<MockDeviceBuffer>>(desc));
  }

  fml::RefPtr<Texture> MakeTexture() {
    impeller::TextureDescriptor desc;
    desc.size = impeller::ISize(4, 4);
    desc.format = impeller::PixelFormat::kR8G8B8A8UNormInt;
    desc.storage_mode = impeller::StorageMode::kDevicePrivate;
    auto texture = std::make_shared<NiceMock<MockTexture>>(desc);
    ON_CALL(*texture, IsValid).WillByDefault(Return(true));
    ON_CALL(*texture, GetSize).WillByDefault(Return(desc.size));
    return fml::MakeRefCounted<Texture>(texture);
  }

  fml::RefPtr<RenderPass> MakePass() {
    impeller::ColorAttachment color;
    color.texture = texture_->GetTexture();
    color.load_action = impeller::LoadAction::kClear;
    color.store_action = impeller::StoreAction::kStore;
    auto pass = fml::MakeRefCounted<RenderPass>();
    pass->GetRenderTarget().SetColorAttachment(color, 0);
    return pass;
  }

  // What a renderer does per draw: rebinds everything from scratch, re-sends
  // its state, and changes the state partway through.
  void RecordDraws(RenderPass& pass, size_t draws) {
    const impeller::SamplerDescriptor sampler;
    for (size_t i = 0; i < draws; i++) {
      pass.ClearBindings();
      pass.SetPipeline(pipeline_.get());
      pass.SetCullMode(i % 2 == 0 ? impeller::CullMode::kBackFace
                                  : impeller::CullMode::kFrontFace);
      pass.BindVertexBuffer(0, *buffer_, 0, 1024);
      pass.BindIndexBuffer(*buffer_, 1024, 1024, impeller::IndexType::k16bit);
      pass.BindUniform(*vertex_, vertex_->GetUniformStructAt(0), *buffer_, 0,
                       64);
      pass.BindUniform(*vertex_, vertex_->GetUniformStructAt(1), *buffer_,
                       64 * (i % 8), 64);
      pass.BindUniform(*fragment_, fragment_->GetUniformStructAt(0), *buffer_,
                       0, 64);
      pass.BindTexture(*fragment_, fragment_->GetUniformTextureAt(0), *texture_,
                       sampler);
      pass.SetStencilReference(static_cast<uint32_t>(i));
      EXPECT_TRUE(pass.Draw(36, 1, /*indexed=*/true));
    }
  }

  // Records and submits a frame of draws.
  void RunFrame(size_t draws) {
    auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context_);
    auto pass = MakePass();
    EXPECT_TRUE(pass->Begin(*command_buffer));
    RecordDraws(*pass, draws);
    pass->End();
    EXPECT_TRUE(command_buffer->Submit());
  }

  std::shared_ptr<NiceMock<MockImpellerContext>> context_;
  std::shared_ptr<NiceMock<MockCommandBuffer>> impeller_command_buffer_;
  std::shared_ptr<NiceMock<MockCommandQueue>> command_queue_;
  std::shared_ptr<NiceMock<MockSamplerLibrary>> sampler_library_;
  std::shared_ptr<NiceMock<MockPipelineLibrary>> pipeline_library_;
  std::shared_ptr<FakeShaderLibrary> shader_library_;
  std::shared_ptr<const impeller::Sampler> sampler_;
  std::shared_ptr<FakeRenderPass> last_pass_;
  fml::RefPtr<Shader> vertex_;
  fml::RefPtr<Shader> fragment_;
  fml::RefPtr<RenderPipeline> pipeline_;
  fml::RefPtr<DeviceBuffer> buffer_;
  fml::RefPtr<Texture> texture_;
  size_t pipeline_builds_ = 0;
  bool build_fails_ = false;
};

// Only a change of state costs a lookup, and only a new state costs a build.
TEST_F(FlutterGpuRecordingTest, PipelinesBuildOncePerState) {
  RunFrame(100);
  // The back and front face culling states, across every frame so far.
  EXPECT_EQ(pipeline_builds_, 2u);
  RunFrame(100);
  EXPECT_EQ(pipeline_builds_, 2u);
  EXPECT_EQ(last_pass_->pipelines, 100u);
  EXPECT_EQ(last_pass_->draws, 100u);
}

// A reload replaces a shader's code, so what was built from it can't be used
// for new work.
TEST_F(FlutterGpuRecordingTest, ReplacingAShaderRebuildsPipelines) {
  auto context = fml::MakeRefCounted<Context>(context_);
  vertex_->ScheduleRegistration(*context);
  RunFrame(1);
  const size_t builds = pipeline_builds_;
  ASSERT_GT(builds, 0u);

  vertex_->ResetFrom(*MakeShader(impeller::ShaderStage::kVertex));
  vertex_->ScheduleRegistration(*context);
  RunFrame(1);
  EXPECT_GT(pipeline_builds_, builds);
}

// A build failure is only discovered at replay. That draw is dropped, and later
// draws with the same state fail when recorded, so the caller sees it.
TEST_F(FlutterGpuRecordingTest, KnownBuildFailuresFailDrawsWhenRecorded) {
  impeller::ScopedValidationDisable disable_validation;
  build_fails_ = true;

  auto first_buffer = fml::MakeRefCounted<CommandBuffer>(context_);
  auto first = MakePass();
  ASSERT_TRUE(first->Begin(*first_buffer));
  first->SetPipeline(pipeline_.get());
  EXPECT_TRUE(first->Draw(3, 1, /*indexed=*/false));
  first->End();
  EXPECT_EQ(last_pass_->draws, 0u);
  EXPECT_TRUE(first_buffer->Submit());

  auto second_buffer = fml::MakeRefCounted<CommandBuffer>(context_);
  auto second = MakePass();
  ASSERT_TRUE(second->Begin(*second_buffer));
  second->SetPipeline(pipeline_.get());
  EXPECT_FALSE(second->Draw(3, 1, /*indexed=*/false));

  // Different state is unaffected.
  second->SetCullMode(impeller::CullMode::kFrontFace);
  EXPECT_TRUE(second->Draw(3, 1, /*indexed=*/false));
  second->End();
}

TEST_F(FlutterGpuRecordingTest, DrawsFailWithoutAPipeline) {
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context_);
  auto pass = MakePass();
  ASSERT_TRUE(pass->Begin(*command_buffer));
  EXPECT_FALSE(pass->Draw(3, 1, /*indexed=*/false));

  pass->SetPipeline(pipeline_.get());
  EXPECT_TRUE(pass->Draw(3, 1, /*indexed=*/false));

  pass->SetPipeline(nullptr);
  EXPECT_FALSE(pass->Draw(3, 1, /*indexed=*/false));

  pass->SetPipeline(pipeline_.get());
  EXPECT_TRUE(pass->Draw(3, 1, /*indexed=*/false));
  pass->End();
  EXPECT_EQ(last_pass_->draws, 2u);
}

// An individual bind overrides a set member by coming after it, and sets go in
// slots, so rebinding one per draw must not accumulate bindings.
TEST_F(FlutterGpuRecordingTest, ReplayFollowsBindingRules) {
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context_);
  auto pass = MakePass();
  ASSERT_TRUE(pass->Begin(*command_buffer));
  pass->SetPipeline(pipeline_.get());

  auto set = fml::MakeRefCounted<BindingSet>();
  ASSERT_TRUE(set->AddUniform(*vertex_, 0, buffer_->GetBuffer(), 256, 64));
  pass->BindSet(0, set.get());
  pass->BindSet(0, set.get());
  pass->BindSet(RenderPass::kMaxBindingSets, set.get());
  pass->BindUniform(*vertex_, vertex_->GetUniformStructAt(0), *buffer_, 512,
                    64);
  // Rebinding replaces the earlier bind of the same binding.
  pass->BindUniform(*vertex_, vertex_->GetUniformStructAt(0), *buffer_, 576,
                    64);
  EXPECT_TRUE(pass->Draw(3, 1, /*indexed=*/false));

  // Bindings persist across draws until cleared.
  EXPECT_TRUE(pass->Draw(3, 1, /*indexed=*/false));
  pass->ClearBindings();
  EXPECT_TRUE(pass->Draw(3, 1, /*indexed=*/false));

  // The pass is created when it is replayed, so logging starts at the first
  // bind through a recording replayed here.
  PassRecording* recording = pass->GetRecordingForTesting();
  FakeRenderPass target(context_, recording->render_target);
  target.log_binds = true;
  ReplayQueue queue(context_, nullptr);
  queue.GetReplayer().ReplayRender(*recording, target);

  EXPECT_THAT(target.buffer_offsets,
              ::testing::ElementsAre(256u, 576u, 256u, 576u));
  EXPECT_THAT(target.binds_per_draw, ::testing::ElementsAre(2u, 2u, 0u));
  pass->End();
}

TEST_F(FlutterGpuRecordingTest, ReplayKeepsDrawState) {
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context_);
  auto pass = MakePass();
  ASSERT_TRUE(pass->Begin(*command_buffer));
  pass->SetPipeline(pipeline_.get());
  pass->BindVertexBuffer(0, *buffer_, 0, 64);
  pass->BindVertexBuffer(1, *buffer_, 64, 64);
  pass->BindIndexBuffer(*buffer_, 128, 64, impeller::IndexType::k32bit);
  pass->SetStencilReference(7u);
  EXPECT_TRUE(pass->Draw(9, 1, /*indexed=*/true));

  PassRecording* recording = pass->GetRecordingForTesting();
  FakeRenderPass target(context_, recording->render_target);
  ReplayQueue queue(context_, nullptr);
  queue.GetReplayer().ReplayRender(*recording, target);

  EXPECT_EQ(target.element_count, 9u);
  EXPECT_EQ(target.last_vertex_buffer_count, 2u);
  EXPECT_EQ(target.last_index_type, impeller::IndexType::k32bit);
  EXPECT_EQ(target.stencil_reference, 7u);
  pass->End();
}

// Ops are visited in order however many chunks they span.
// A pipeline library that builds when the test says so, and remembers what it
// was asked for the way a real one does.
class DeferredPipelineLibrary : public impeller::PipelineLibrary {
 public:
  using Promise = std::promise<
      std::shared_ptr<impeller::Pipeline<impeller::PipelineDescriptor>>>;

  bool IsValid() const override { return true; }

  impeller::PipelineFuture<impeller::PipelineDescriptor> GetPipeline(
      impeller::PipelineDescriptor descriptor,
      bool async,
      bool threadsafe) override {
    last_threadsafe = threadsafe;
    for (Build& build : builds_) {
      if (build.descriptor.IsEqual(descriptor)) {
        return build.future;
      }
    }
    Build& build = builds_.emplace_back();
    build.descriptor = descriptor;
    build.future = {descriptor, build.promise.get_future().share()};
    if (!defer) {
      Finish(build);
    }
    return build.future;
  }

  impeller::PipelineFuture<impeller::ComputePipelineDescriptor> GetPipeline(
      impeller::ComputePipelineDescriptor descriptor,
      bool async) override {
    return {};
  }

  bool HasPipeline(const impeller::PipelineDescriptor& descriptor) override {
    for (const Build& build : builds_) {
      if (build.descriptor.IsEqual(descriptor)) {
        return true;
      }
    }
    return false;
  }

  void RemovePipelinesWithEntryPoint(
      std::shared_ptr<const impeller::ShaderFunction> function) override {
    builds_.clear();
  }

  // What a backend's compile queue does for a job nobody started.
  void PerformEagerly(const impeller::PipelineDescriptor& descriptor) override {
    eager_requests++;
    for (Build& build : builds_) {
      if (build.descriptor.IsEqual(descriptor) && !build.finished) {
        Finish(build);
      }
    }
  }

  // Finishes every build that is still pending.
  void FinishBuilds() {
    for (Build& build : builds_) {
      if (!build.finished) {
        Finish(build);
      }
    }
  }

  size_t GetBuildCount() const { return builds_.size(); }

  bool defer = true;
  bool succeed = true;
  bool last_threadsafe = false;
  size_t eager_requests = 0;

 private:
  struct Build {
    impeller::PipelineDescriptor descriptor;
    Promise promise;
    impeller::PipelineFuture<impeller::PipelineDescriptor> future;
    bool finished = false;
  };

  void Finish(Build& build) {
    build.finished = true;
    build.promise.set_value(
        succeed ? std::make_shared<FakePipeline>(build.descriptor) : nullptr);
    DidCompletePipeline(build.descriptor);
  }

  // A deque, so that a build stays put while later ones are added.
  std::deque<Build> builds_;
};

class FlutterGpuPreparePipelineTest : public FlutterGpuRecordingTest {
 protected:
  using Status = PipelinePreparation::Status;

  void SetUp() override {
    FlutterGpuRecordingTest::SetUp();
    library_ = std::make_shared<DeferredPipelineLibrary>();
    ON_CALL(*context_, GetPipelineLibrary).WillByDefault(Return(library_));
    queue_ = std::make_shared<ReplayQueue>(context_, nullptr);
    counters_ = queue_->GetPipelineCounters();
  }

  // The state of a pass from `MakePass` that calls no setters.
  static PipelineState MakeState() {
    PipelineState state;
    state.color_attachment_count = 1;
    state.colors[0].format = impeller::PixelFormat::kR8G8B8A8UNormInt;
    return state;
  }

  std::shared_ptr<PipelinePreparation> Prepare(const PipelineState& state) {
    return pipeline_->GetCore()->Prepare(*queue_, state);
  }

  // Records one draw with the pipeline in a pass from `MakePass`, and submits.
  // Returns whether the draw was recorded.
  bool DrawFrame() {
    auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context_, queue_);
    auto pass = MakePass();
    EXPECT_TRUE(pass->Begin(*command_buffer));
    pass->SetPipeline(pipeline_.get());
    const bool recorded = pass->Draw(3, 1, /*indexed=*/false);
    pass->End();
    EXPECT_TRUE(command_buffer->Submit());
    return recorded;
  }

  std::shared_ptr<DeferredPipelineLibrary> library_;
  std::shared_ptr<ReplayQueue> queue_;
  std::shared_ptr<PipelineCounters> counters_;
};

// Preparing asks the library for the pipeline and returns while it builds.
TEST_F(FlutterGpuPreparePipelineTest, PrepareDoesNotWaitForTheBuild) {
  std::shared_ptr<PipelinePreparation> preparation = Prepare(MakeState());
  EXPECT_EQ(preparation->GetStatus(), Status::kPending);
  EXPECT_EQ(library_->GetBuildCount(), 1u);
  EXPECT_EQ(counters_->prepared.load(), 1u);
  EXPECT_EQ(counters_->built.load(), 0u);

  int completions = 0;
  preparation->WhenComplete([&]() { completions++; });
  EXPECT_EQ(completions, 0);

  library_->FinishBuilds();
  EXPECT_EQ(preparation->GetStatus(), Status::kReady);
  EXPECT_TRUE(preparation->GetError().empty());
  EXPECT_EQ(completions, 1);
  EXPECT_EQ(counters_->built.load(), 1u);
  EXPECT_EQ(counters_->failed.load(), 0u);
  EXPECT_EQ(counters_->compiled_at_draw.load(), 0u);
}

TEST_F(FlutterGpuPreparePipelineTest, PrepareSharesOneBuildPerState) {
  const PipelineState state = MakeState();
  PipelineState culled = state;
  culled.cull_mode = impeller::CullMode::kBackFace;

  std::shared_ptr<PipelinePreparation> first = Prepare(state);
  EXPECT_EQ(Prepare(state), first);
  EXPECT_EQ(library_->GetBuildCount(), 1u);
  EXPECT_EQ(counters_->prepared.load(), 1u);

  std::shared_ptr<PipelinePreparation> other = Prepare(culled);
  EXPECT_NE(other, first);
  EXPECT_EQ(library_->GetBuildCount(), 2u);
  EXPECT_EQ(counters_->prepared.load(), 2u);

  library_->FinishBuilds();
  EXPECT_EQ(Prepare(state), first);
  EXPECT_EQ(first->GetStatus(), Status::kReady);
  EXPECT_EQ(other->GetStatus(), Status::kReady);
  EXPECT_EQ(library_->GetBuildCount(), 2u);
}

// A draw with a prepared pipeline finds it built, and compiles nothing.
TEST_F(FlutterGpuPreparePipelineTest, DrawsAfterPrepareCompileNothing) {
  std::shared_ptr<PipelinePreparation> preparation = Prepare(MakeState());
  library_->FinishBuilds();
  ASSERT_EQ(preparation->GetStatus(), Status::kReady);

  EXPECT_TRUE(DrawFrame());
  EXPECT_EQ(last_pass_->draws, 1u);
  EXPECT_EQ(library_->GetBuildCount(), 1u);
  EXPECT_EQ(library_->eager_requests, 0u);
  EXPECT_EQ(counters_->compiled_at_draw.load(), 0u);
}

// Drawing does not need a prepared pipeline. It builds what is missing, and a
// later prepare of that state has nothing left to do.
TEST_F(FlutterGpuPreparePipelineTest, DrawsWithoutPrepareBuildThePipeline) {
  library_->defer = false;
  EXPECT_TRUE(DrawFrame());
  EXPECT_EQ(last_pass_->draws, 1u);
  EXPECT_EQ(library_->GetBuildCount(), 1u);
  EXPECT_EQ(counters_->compiled_at_draw.load(), 1u);

  // The second frame resolves from the pipeline's own cache.
  EXPECT_TRUE(DrawFrame());
  EXPECT_EQ(counters_->compiled_at_draw.load(), 1u);

  std::shared_ptr<PipelinePreparation> preparation = Prepare(MakeState());
  EXPECT_EQ(preparation->GetStatus(), Status::kReady);
  EXPECT_EQ(library_->GetBuildCount(), 1u);
  EXPECT_EQ(counters_->prepared.load(), 0u);
}

// A draw that needs a pipeline still queued to build runs that build itself
// rather than waiting behind the others.
TEST_F(FlutterGpuPreparePipelineTest, DrawRunsAQueuedBuildItself) {
  std::shared_ptr<PipelinePreparation> preparation = Prepare(MakeState());
  ASSERT_EQ(preparation->GetStatus(), Status::kPending);

  EXPECT_TRUE(DrawFrame());
  EXPECT_EQ(last_pass_->draws, 1u);
  EXPECT_EQ(library_->eager_requests, 1u);
  EXPECT_EQ(library_->GetBuildCount(), 1u);
  EXPECT_EQ(preparation->GetStatus(), Status::kReady);
  EXPECT_EQ(counters_->compiled_at_draw.load(), 1u);
  EXPECT_EQ(counters_->built.load(), 1u);
}

// OpenGL ES builds on the IO thread's context, which the replay thread must
// not take over, and its pipelines need the threadsafe guard.
TEST_F(FlutterGpuPreparePipelineTest, OpenGLESWaitsForItsCompileQueue) {
  ON_CALL(*context_, GetBackendType)
      .WillByDefault(Return(impeller::Context::BackendType::kOpenGLES));
  library_->defer = false;

  std::shared_ptr<PipelinePreparation> preparation = Prepare(MakeState());
  EXPECT_EQ(preparation->GetStatus(), Status::kReady);
  EXPECT_TRUE(library_->last_threadsafe);

  PipelineState culled = MakeState();
  culled.cull_mode = impeller::CullMode::kBackFace;
  EXPECT_NE(pipeline_->GetCore()->Resolve(*context_, culled, counters_.get()),
            nullptr);
  EXPECT_TRUE(library_->last_threadsafe);
  EXPECT_EQ(library_->eager_requests, 0u);
  EXPECT_EQ(counters_->compiled_at_draw.load(), 1u);
}

// A failed build is reported by the preparation, and draws that need it fail
// when they are recorded.
TEST_F(FlutterGpuPreparePipelineTest, FailedPrepareFailsDraws) {
  impeller::ScopedValidationDisable disable_validation;
  library_->succeed = false;

  std::shared_ptr<PipelinePreparation> preparation = Prepare(MakeState());
  EXPECT_EQ(preparation->GetStatus(), Status::kPending);
  EXPECT_FALSE(pipeline_->GetCore()->HasBuildFailed(MakeState()));

  library_->FinishBuilds();
  EXPECT_EQ(preparation->GetStatus(), Status::kFailed);
  EXPECT_THAT(preparation->GetError(),
              ::testing::HasSubstr("Failed to build the render pipeline"));
  EXPECT_TRUE(pipeline_->GetCore()->HasBuildFailed(MakeState()));
  EXPECT_EQ(counters_->failed.load(), 1u);
  EXPECT_EQ(counters_->built.load(), 0u);

  EXPECT_FALSE(DrawFrame());
  // The same failure is handed out again without another build.
  EXPECT_EQ(Prepare(MakeState()), preparation);
  EXPECT_EQ(library_->GetBuildCount(), 1u);
}

// A shader that cannot be resolved fails the preparation without reaching
// the pipeline library.
TEST_F(FlutterGpuPreparePipelineTest, PrepareFailsWithoutTheShaders) {
  impeller::ScopedValidationDisable disable_validation;
  shader_library_->resolves = false;

  std::shared_ptr<PipelinePreparation> preparation = Prepare(MakeState());
  EXPECT_EQ(preparation->GetStatus(), Status::kFailed);
  EXPECT_FALSE(preparation->GetError().empty());
  EXPECT_EQ(library_->GetBuildCount(), 0u);
  EXPECT_EQ(counters_->failed.load(), 1u);
  EXPECT_TRUE(pipeline_->GetCore()->HasBuildFailed(MakeState()));
}

// A pass can ask whether its next draw would wait. Asking starts the build.
TEST_F(FlutterGpuPreparePipelineTest, PassReportsWhetherItsPipelineIsReady) {
  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context_, queue_);
  auto pass = MakePass();
  EXPECT_FALSE(pass->IsBoundPipelineReady());
  ASSERT_TRUE(pass->Begin(*command_buffer));

  // Nothing is bound, so there is nothing to build.
  EXPECT_FALSE(pass->IsBoundPipelineReady());
  EXPECT_EQ(library_->GetBuildCount(), 0u);

  pass->SetPipeline(pipeline_.get());
  EXPECT_FALSE(pass->IsBoundPipelineReady());
  EXPECT_FALSE(pass->IsBoundPipelineReady());
  EXPECT_EQ(library_->GetBuildCount(), 1u);
  EXPECT_EQ(counters_->prepared.load(), 1u);

  library_->FinishBuilds();
  EXPECT_TRUE(pass->IsBoundPipelineReady());
  // The state the pass asked about is the one the explicit path prepares.
  EXPECT_EQ(Prepare(MakeState())->GetStatus(), Status::kReady);
  EXPECT_EQ(library_->GetBuildCount(), 1u);

  // Other state is another pipeline.
  pass->SetCullMode(impeller::CullMode::kBackFace);
  EXPECT_FALSE(pass->IsBoundPipelineReady());
  EXPECT_EQ(library_->GetBuildCount(), 2u);
  library_->FinishBuilds();
  EXPECT_TRUE(pass->IsBoundPipelineReady());

  EXPECT_TRUE(pass->Draw(3, 1, /*indexed=*/false));
  pass->End();
  EXPECT_TRUE(command_buffer->Submit());
  EXPECT_EQ(counters_->compiled_at_draw.load(), 0u);
}

// A reload replaces the shader code a preparation was built from, so the
// state has to be built again.
TEST_F(FlutterGpuPreparePipelineTest, PrepareBuildsAgainAfterAReload) {
  auto context = fml::MakeRefCounted<Context>(context_);
  vertex_->ScheduleRegistration(*context);

  std::shared_ptr<PipelinePreparation> before = Prepare(MakeState());
  library_->FinishBuilds();
  ASSERT_EQ(before->GetStatus(), Status::kReady);
  ASSERT_EQ(library_->GetBuildCount(), 1u);

  // Registering the reloaded code evicts what was built from the old code.
  vertex_->ResetFrom(*MakeShader(impeller::ShaderStage::kVertex));
  vertex_->ScheduleRegistration(*context);
  ASSERT_EQ(library_->GetBuildCount(), 0u);

  std::shared_ptr<PipelinePreparation> after = Prepare(MakeState());
  EXPECT_NE(after, before);
  EXPECT_EQ(after->GetStatus(), Status::kPending);
  EXPECT_EQ(library_->GetBuildCount(), 1u);
  library_->FinishBuilds();
  EXPECT_EQ(after->GetStatus(), Status::kReady);
}

TEST(FlutterGpuOpStreamTest, ForEachCrossesChunks) {
  OpStream stream;
  constexpr uint32_t kOps = 10000;
  static_assert(kOps * sizeof(SetStencilReferenceOp) > RecordingChunk::kSize);
  for (uint32_t i = 0; i < kOps; i++) {
    stream.Append<SetStencilReferenceOp>()->reference = i;
  }

  uint32_t next = 0;
  stream.ForEach([&](const OpHeader& header) {
    ASSERT_EQ(header.op, RecordedOp::kSetStencilReference);
    EXPECT_EQ(static_cast<const SetStencilReferenceOp&>(header).reference,
              next);
    next++;
  });
  EXPECT_EQ(next, kOps);

  stream.Reset();
  stream.ForEach([](const OpHeader& header) { FAIL(); });
}

TEST(FlutterGpuSamplerKeyTest, KeysRoundTrip) {
  impeller::SamplerDescriptor sampler;
  sampler.min_filter = impeller::MinMagFilter::kLinear;
  sampler.mag_filter = impeller::MinMagFilter::kLinear;
  sampler.mip_filter = impeller::MipFilter::kLinear;
  sampler.width_address_mode = impeller::SamplerAddressMode::kRepeat;
  sampler.height_address_mode = impeller::SamplerAddressMode::kMirror;
  sampler.max_anisotropy = 8;
  const uint64_t key = impeller::SamplerDescriptor::ToKey(sampler);
  EXPECT_EQ(impeller::SamplerDescriptor::ToKey(
                impeller::SamplerDescriptor::FromKey(key)),
            key);
}

// The point of recording: a pass is encoded while the next is being recorded,
// without waiting for the command buffer to be submitted.
TEST_F(FlutterGpuRecordingTest, EndedPassesEncodeBeforeSubmit) {
  fml::Thread replay_thread("replay");
  auto queue =
      std::make_shared<ReplayQueue>(context_, replay_thread.GetTaskRunner());

  fml::AutoResetWaitableEvent encoded;
  std::thread::id encoded_on;
  ON_CALL(*impeller_command_buffer_, OnCreateRenderPass)
      .WillByDefault([&](const impeller::RenderTarget& target) {
        encoded_on = std::this_thread::get_id();
        encoded.Signal();
        return std::make_shared<FakeRenderPass>(context_, target);
      });

  auto command_buffer = fml::MakeRefCounted<CommandBuffer>(context_, queue);
  auto pass = MakePass();
  ASSERT_TRUE(pass->Begin(*command_buffer));
  RecordDraws(*pass, 10);
  pass->End();

  encoded.Wait();
  EXPECT_NE(encoded_on, std::this_thread::get_id());

  fml::AutoResetWaitableEvent completed;
  EXPECT_TRUE(command_buffer->Submit(
      [&completed](impeller::CommandBuffer::Status status) {
        EXPECT_EQ(status, impeller::CommandBuffer::Status::kCompleted);
        completed.Signal();
      }));
  completed.Wait();
  replay_thread.Join();
}

}  // namespace
}  // namespace flutter::gpu
