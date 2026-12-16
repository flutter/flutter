// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#include <array>
#include <chrono>
#include <cstdlib>
#include <memory>
#include <optional>
#include <string>
#include <thread>
#include <vector>

#include "flutter/common/settings.h"
#include "flutter/common/task_runners.h"
#include "flutter/fml/message_loop.h"
#include "flutter/fml/synchronization/count_down_latch.h"
#include "flutter/fml/time/time_point.h"
#include "flutter/lib/gpu/context.h"
#include "flutter/lib/gpu/shader_library.h"
#include "flutter/lib/gpu/texture.h"
#include "flutter/runtime/dart_isolate.h"
#include "flutter/runtime/dart_vm_lifecycle.h"
#include "flutter/testing/dart_fixture.h"
#include "flutter/testing/dart_isolate_runner.h"
#include "flutter/testing/test_dart_native_resolver.h"
#include "flutter/testing/testing.h"
#include "fml/memory/ref_ptr.h"
#include "impeller/base/validation.h"
#include "impeller/core/device_buffer_descriptor.h"
#include "impeller/fixtures/texture.frag.h"
#include "impeller/fixtures/texture.vert.h"
#include "impeller/playground/playground_test.h"
#include "impeller/renderer/pipeline_library.h"
#include "impeller/renderer/render_pass.h"
#include "impeller/renderer/vertex_buffer_builder.h"

#include "gtest/gtest.h"
#include "third_party/imgui/imgui.h"
#include "third_party/tonic/dart_microtask_queue.h"

namespace impeller {
namespace testing {

static void InstantiateTestShaderLibrary(Context::BackendType backend_type,
                                         const std::string& bundle_name) {
  auto fixture = flutter::testing::OpenFixtureAsMapping(bundle_name);
  auto library = flutter::gpu::ShaderLibrary::MakeFromFlatbuffer(
      backend_type, std::move(fixture));
  flutter::gpu::ShaderLibrary::SetOverride(library);
}

// Drains the microtask queue so async Dart entry points run to completion.
// Returns false if a microtask produced an unhandled error. Must be called
// inside an isolate scope. The fixture entry points are now async (shader
// loading returns a Future), and on native everything they await is already
// available, so the work finishes as microtasks with no message loop needed.
static bool DrainMicrotasks() {
  auto* queue = tonic::DartMicrotaskQueue::GetForCurrentThread();
  if (queue == nullptr) {
    return true;
  }
  queue->RunMicrotasks();
  return queue->GetLastError() == tonic::kNoError;
}

// Runs what Flutter GPU queued on the raster task runner, which in these tests
// is this thread. Must be called outside of an isolate scope, since completion
// callbacks enter the isolate.
static void RunQueuedTasks() {
  fml::MessageLoop::GetCurrent().RunExpiredTasksNow();
}

class RendererDartTest : public PlaygroundTest,
                         public flutter::testing::DartFixture {
 public:
  RendererDartTest()
      : settings_(CreateSettingsForFixture()),
        vm_ref_(flutter::DartVMRef::Create(settings_)) {
    fml::MessageLoop::EnsureInitializedForCurrentThread();

    current_task_runner_ = fml::MessageLoop::GetCurrent().GetTaskRunner();

    isolate_ = CreateDartIsolate();
    assert(isolate_);
    assert(isolate_->get()->GetPhase() == flutter::DartIsolate::Phase::Running);

    // Set up native callbacks.
    //
    // Note: The Dart isolate is configured (by
    //       `RendererDartTest::CreateDartIsolate`) to use the main thread, so
    //       there's no need for additional synchronization.
    {
      auto set_display_texture = [this](Dart_NativeArguments args) {
        flutter::gpu::Texture* texture =
            tonic::DartConverter<flutter::gpu::Texture*>::FromDart(
                Dart_GetNativeArgument(args, 0));
        assert(texture != nullptr);  // Should always be a valid pointer.
        received_texture_ = texture->GetTexture();
      };
      AddNativeCallback("SetDisplayTexture",
                        CREATE_NATIVE_ENTRY(set_display_texture));
    }
    {
      auto expect_texture_color = [this](Dart_NativeArguments args) {
        flutter::gpu::Texture* texture =
            tonic::DartConverter<flutter::gpu::Texture*>::FromDart(
                Dart_GetNativeArgument(args, 0));
        assert(texture != nullptr);
        ExpectedTextureColor expected;
        expected.texture = texture->GetTexture();
        expected.label = tonic::DartConverter<std::string>::FromDart(
            Dart_GetNativeArgument(args, 1));
        for (int i = 0; i < 4; i++) {
          expected.color[i] = tonic::DartConverter<int>::FromDart(
              Dart_GetNativeArgument(args, i + 2));
        }
        expected_texture_colors_.push_back(std::move(expected));
      };
      AddNativeCallback("ExpectTextureColor",
                        CREATE_NATIVE_ENTRY(expect_texture_color));
    }
    {
      auto preparation_finished = [this](Dart_NativeArguments args) {
        preparation_succeeded_ = tonic::DartConverter<bool>::FromDart(
            Dart_GetNativeArgument(args, 0));
      };
      AddNativeCallback("PreparationFinished",
                        CREATE_NATIVE_ENTRY(preparation_finished));
    }
  }

  ~RendererDartTest() override {
    isolate_.reset();
    RunQueuedTasks();
  }

  flutter::testing::AutoIsolateShutdown* GetIsolate() {
    // Sneak the context into the Flutter GPU API.
    assert(GetContext() != nullptr);
    flutter::gpu::Context::SetOverrideContext(GetContext());

    InstantiateTestShaderLibrary(GetContext()->GetBackendType(),
                                 shader_bundle_name_);

    return isolate_.get();
  }

  /// @brief  Sets the shader bundle fixture that the Dart side gets from
  ///         `ShaderLibrary.fromAsset`, whatever asset name it asks for.
  void SetShaderBundle(std::string bundle_name) {
    shader_bundle_name_ = std::move(bundle_name);
  }

  /// @brief  Run a Dart function that's expected to create a texture and pass
  ///         it back for rendering via `drawToPlayground`.
  std::shared_ptr<Texture> GetRenderedTextureFromDart(
      const char* dart_function_name) {
    bool success =
        GetIsolate()->RunInIsolateScope([this, &dart_function_name]() -> bool {
          Dart_Handle args[] = {tonic::ToDart(GetWindowSize().width),
                                tonic::ToDart(GetWindowSize().height)};
          if (tonic::CheckAndHandleError(
                  ::Dart_Invoke(Dart_RootLibrary(),
                                tonic::ToDart(dart_function_name), 2, args))) {
            return false;
          }
          return DrainMicrotasks();
        });
    RunQueuedTasks();
    if (!success) {
      FML_LOG(ERROR) << "Failed to invoke dart test function:"
                     << dart_function_name;
      return nullptr;
    }
    if (!received_texture_) {
      FML_LOG(ERROR) << "Dart test function `" << dart_function_name
                     << "` did not invoke `drawToPlaygroundSurface`.";
      return nullptr;
    }
    return received_texture_;
  }

  /// @brief  Invokes a Dart function.
  ///
  ///         Returns false if invoking the function failed or if any unhandled
  ///         exceptions were thrown.
  bool RunDartFunction(const char* dart_function_name) {
    bool success =
        GetIsolate()->RunInIsolateScope([&dart_function_name]() -> bool {
          if (tonic::CheckAndHandleError(::Dart_Invoke(
                  Dart_RootLibrary(), tonic::ToDart(dart_function_name), 0,
                  nullptr))) {
            return false;
          }
          return DrainMicrotasks();
        });
    RunQueuedTasks();
    return success;
  }

  /// @brief  Invokes a Dart function with the window's width and height as
  ///         arguments.
  ///
  ///         Returns false if invoking the function failed or if any unhandled
  ///         exceptions were thrown.
  bool RunDartFunctionWithWindowSize(const char* dart_function_name) {
    bool success =
        GetIsolate()->RunInIsolateScope([this, &dart_function_name]() -> bool {
          Dart_Handle args[] = {tonic::ToDart(GetWindowSize().width),
                                tonic::ToDart(GetWindowSize().height)};
          if (tonic::CheckAndHandleError(
                  ::Dart_Invoke(Dart_RootLibrary(),
                                tonic::ToDart(dart_function_name), 2, args))) {
            return false;
          }
          return DrainMicrotasks();
        });
    RunQueuedTasks();
    return success;
  }

  /// @brief  Waits for the pipeline `prepareMismatchedPipeline` prepared, which
  ///         the backend may build on a thread of its own. Returns whether it
  ///         was built, or nothing if it took too long.
  std::optional<bool> WaitForPreparation() {
    const fml::TimePoint deadline =
        fml::TimePoint::Now() + fml::TimeDelta::FromSeconds(30);
    while (!preparation_succeeded_.has_value() &&
           fml::TimePoint::Now() < deadline) {
      std::this_thread::sleep_for(std::chrono::milliseconds(1));
      if (!RunDartFunction("pollMismatchedPipeline")) {
        break;
      }
    }
    return preparation_succeeded_;
  }

  /// @brief  Reads back every texture the Dart test passed to
  ///         `expectTextureColor` and checks that each pixel is within
  ///         `tolerance` of the color it gave. Returns how many were read.
  size_t CheckExpectedTextureColors(int tolerance) {
    auto context = GetContext();
    size_t checked = 0;
    for (const ExpectedTextureColor& expected : expected_texture_colors_) {
      const TextureDescriptor& texture_desc =
          expected.texture->GetTextureDescriptor();
      EXPECT_EQ(texture_desc.format, PixelFormat::kR8G8B8A8UNormInt);

      DeviceBufferDescriptor desc;
      desc.size = texture_desc.GetByteSizeOfBaseMipLevel();
      desc.readback = true;
      desc.storage_mode = StorageMode::kHostVisible;
      auto readback = context->GetResourceAllocator()->CreateBuffer(desc);
      auto command_buffer = context->CreateCommandBuffer();
      auto blit_pass = command_buffer->CreateBlitPass();
      EXPECT_TRUE(blit_pass->AddCopy(expected.texture, readback));
      EXPECT_TRUE(blit_pass->EncodeCommands());
      auto latch = std::make_shared<fml::CountDownLatch>(1u);
      EXPECT_TRUE(context->GetCommandQueue()
                      ->Submit({command_buffer},
                               [latch](CommandBuffer::Status status) {
                                 EXPECT_EQ(status,
                                           CommandBuffer::Status::kCompleted);
                                 latch->CountDown();
                               })
                      .ok());
      latch->Wait();
      readback->Invalidate();

      const uint8_t* pixels = readback->OnGetContents();
      size_t mismatch = desc.size;
      for (size_t i = 0; i < desc.size && mismatch == desc.size; i += 4) {
        for (size_t c = 0; c < 4; c++) {
          if (std::abs(pixels[i + c] - expected.color[c]) > tolerance) {
            mismatch = i;
          }
        }
      }
      if (mismatch != desc.size) {
        ADD_FAILURE() << expected.label << " drew ("
                      << static_cast<int>(pixels[mismatch]) << ", "
                      << static_cast<int>(pixels[mismatch + 1]) << ", "
                      << static_cast<int>(pixels[mismatch + 2]) << ", "
                      << static_cast<int>(pixels[mismatch + 3]) << ") at pixel "
                      << mismatch / 4 << ", expected (" << expected.color[0]
                      << ", " << expected.color[1] << ", " << expected.color[2]
                      << ", " << expected.color[3] << ").";
      }
      checked++;
    }
    expected_texture_colors_.clear();
    return checked;
  }

  /// @brief  Call a dart function that produces a texture and render the result
  ///         in the playground.
  ///
  ///         If the playground isn't enabled, the function is simply run once
  ///         in order to verify that it doesn't throw any unhandled exceptions.
  bool RenderDartToPlayground(const char* dart_function_name) {
    if (!IsPlaygroundEnabled()) {
      // If the playground is not enabled, run the function instead to at least
      // verify that it doesn't crash.
      return RunDartFunctionWithWindowSize(dart_function_name);
    }

    auto context = GetContext();
    assert(context != nullptr);

    //------------------------------------------------------------------------------
    /// Prepare pipeline.
    ///

    using TextureVS = TextureVertexShader;
    using TextureFS = TextureFragmentShader;
    using TexturePipelineBuilder = PipelineBuilder<TextureVS, TextureFS>;

    auto pipeline_desc =
        TexturePipelineBuilder::MakeDefaultPipelineDescriptor(*context);
    if (!pipeline_desc.has_value()) {
      FML_LOG(ERROR) << "Failed to create default pipeline descriptor.";
      return false;
    }
    pipeline_desc->SetSampleCount(SampleCount::kCount4);
    pipeline_desc->SetStencilAttachmentDescriptors(std::nullopt);
    pipeline_desc->SetDepthStencilAttachmentDescriptor(std::nullopt);
    pipeline_desc->SetStencilPixelFormat(PixelFormat::kUnknown);
    pipeline_desc->SetDepthPixelFormat(PixelFormat::kUnknown);

    auto pipeline =
        context->GetPipelineLibrary()->GetPipeline(pipeline_desc).Get();
    if (!pipeline || !pipeline->IsValid()) {
      FML_LOG(ERROR) << "Failed to create default pipeline.";
      return false;
    }

    //------------------------------------------------------------------------------
    /// Prepare vertex data.
    ///

    VertexBufferBuilder<TextureVS::PerVertexData> texture_vtx_builder;

    // Always stretch out the texture to fill the screen.

    // clang-format off
    texture_vtx_builder.AddVertices({
        {{-0.5, -0.5, 0.0}, {0.0, 0.0}},  // 1
        {{ 0.5, -0.5, 0.0}, {1.0, 0.0}},  // 2
        {{ 0.5,  0.5, 0.0}, {1.0, 1.0}},  // 3
        {{-0.5, -0.5, 0.0}, {0.0, 0.0}},  // 1
        {{ 0.5,  0.5, 0.0}, {1.0, 1.0}},  // 3
        {{-0.5,  0.5, 0.0}, {0.0, 1.0}},  // 4
    });
    // clang-format on

    //------------------------------------------------------------------------------
    /// Prepare sampler.
    ///

    const auto& sampler = context->GetSamplerLibrary()->GetSampler({});
    if (!sampler) {
      FML_LOG(ERROR) << "Failed to create default sampler.";
      return false;
    }

    //------------------------------------------------------------------------------
    /// Render to playground.
    ///

    SinglePassCallback callback = [&](RenderPass& pass) {
      auto texture = GetRenderedTextureFromDart(dart_function_name);
      if (!texture) {
        return false;
      }

      auto buffer = HostBuffer::Create(
          context->GetResourceAllocator(), context->GetIdleWaiter(),
          context->GetCapabilities()->GetMinimumUniformAlignment());

      pass.SetVertexBuffer(texture_vtx_builder.CreateVertexBuffer(
          *context->GetResourceAllocator()));

      TextureVS::UniformBuffer uniforms;
      uniforms.mvp = Matrix();
      TextureVS::BindUniformBuffer(pass, buffer->EmplaceUniform(uniforms));
      TextureFS::BindTextureContents(pass, texture, sampler);

      pass.SetPipeline(pipeline);

      if (!pass.Draw().ok()) {
        return false;
      }
      return true;
    };
    return OpenPlaygroundHere(callback);
  }

 private:
  std::unique_ptr<flutter::testing::AutoIsolateShutdown> CreateDartIsolate() {
    const auto settings = CreateSettingsForFixture();
    flutter::TaskRunners task_runners(flutter::testing::GetCurrentTestName(),
                                      current_task_runner_,  //
                                      current_task_runner_,  //
                                      current_task_runner_,  //
                                      current_task_runner_   //
    );
    return flutter::testing::RunDartCodeInIsolate(
        vm_ref_, settings, task_runners, "main", {},
        flutter::testing::GetDefaultKernelFilePath());
  }

  const flutter::Settings settings_;
  flutter::DartVMRef vm_ref_;
  fml::RefPtr<fml::TaskRunner> current_task_runner_;
  std::unique_ptr<flutter::testing::AutoIsolateShutdown> isolate_;

  std::shared_ptr<Texture> received_texture_;
  std::string shader_bundle_name_ = "playground.shaderbundle";

  struct ExpectedTextureColor {
    std::shared_ptr<Texture> texture;
    std::string label;
    std::array<int, 4> color = {};
  };
  std::vector<ExpectedTextureColor> expected_texture_colors_;

  std::optional<bool> preparation_succeeded_;
};

INSTANTIATE_PLAYGROUND_SUITE(RendererDartTest);

TEST_P(RendererDartTest, CanRunDartInPlaygroundFrame) {
  SinglePassCallback callback = [&](RenderPass& pass) {
    if (IsPlaygroundEnabled()) {
      ImGui::Begin("Dart test", nullptr);
      ImGui::Text(
          "This test executes Dart code during the playground frame callback.");
      ImGui::End();
    }

    return RunDartFunction("sayHi");
  };
  ASSERT_TRUE(OpenPlaygroundHere(callback));
}

/// These test entries correspond to Dart functions located in
/// `flutter/impeller/fixtures/dart_tests.dart`

TEST_P(RendererDartTest, CanInstantiateFlutterGPUContext) {
  ASSERT_TRUE(RunDartFunction("instantiateDefaultContext"));
}

TEST_P(RendererDartTest, CanCreateShaderLibrary) {
  ASSERT_TRUE(RunDartFunction("canCreateShaderLibrary"));
}

TEST_P(RendererDartTest, CanReflectUniformStructs) {
  ASSERT_TRUE(RunDartFunction("canReflectUniformStructs"));
}

TEST_P(RendererDartTest, CanCreateRenderPassAndSubmit) {
  ASSERT_TRUE(RenderDartToPlayground("canCreateRenderPassAndSubmit"));
}

TEST_P(RendererDartTest, VertexFormatsMatchNative) {
  ASSERT_TRUE(RunDartFunction("vertexFormatsMatchNative"));
}

TEST_P(RendererDartTest, CanDrawWithVertexFormats) {
  // Built as GLSL ES 3.00, which integer vertex inputs need on OpenGL ES.
  SetShaderBundle("vertex_formats.shaderbundle");
  ASSERT_TRUE(RunDartFunction("canDrawWithVertexFormats"));
  // Normalized formats are rounded to the nearest 8-bit value.
  const size_t drawn = CheckExpectedTextureColors(/*tolerance=*/2);
  if (GetBackend() == PlaygroundBackend::kMetal) {
    // Metal has every format.
    EXPECT_EQ(drawn, 50u);
  } else {
    EXPECT_GE(drawn, 16u);
  }
}

TEST_P(RendererDartTest, PreparedPipelineReportsFailure) {
  // The backend logs why it could not build the pipeline.
  ScopedValidationDisable disable_validation;

  ASSERT_TRUE(RunDartFunction("prepareMismatchedPipeline"));
  const std::optional<bool> succeeded = WaitForPreparation();
  ASSERT_TRUE(succeeded.has_value());

  // Vulkan drivers are free to build a mismatched pipeline anyway.
  if (GetBackend() == PlaygroundBackend::kVulkan && succeeded.value()) {
    return;
  }
  EXPECT_FALSE(succeeded.value());
  EXPECT_TRUE(RunDartFunction("mismatchedPipelineReportsFailure"));
}

}  // namespace testing
}  // namespace impeller
