// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// Reproduces, end to end, `Scene.toImage` from Dart while the view has no
// window surface, rendered by Impeller's Vulkan backend.
//
// The test loads the Vulkan loader built alongside it and leaves the choice of
// driver to the loader. `testing/run_tests.py` points the loader at the
// SwiftShader ICD with the `VK_DRIVER_FILES` environment variable. To run the
// test directly, set it to `<build dir>/vk_swiftshader_icd.json`.
//
// Like Android Vulkan, the platform view provides a |SnapshotSurfaceProducer|
// that never produces a surface. The snapshot must still render with a
// headless AiksContext.
//
// Regression test for https://github.com/flutter/flutter/issues/198669.

#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "flutter/fml/build_config.h"
#include "flutter/fml/mapping.h"
#include "flutter/fml/native_library.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/shell/common/platform_view.h"
#include "flutter/shell/common/shell_test.h"
#include "flutter/shell/common/snapshot_surface_producer.h"
#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include "impeller/entity/vk/entity_shaders_vk.h"
#include "impeller/entity/vk/framebuffer_blend_shaders_vk.h"
#include "impeller/entity/vk/modern_shaders_vk.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/vk/compute_shaders_vk.h"
#include "third_party/tonic/converter/dart_converter.h"

// CREATE_NATIVE_ENTRY is leaky by design
// NOLINTBEGIN(clang-analyzer-core.StackAddressEscape)

namespace flutter {
namespace testing {

namespace {

using ::testing::AtLeast;
using ::testing::ByMove;
using ::testing::Return;

class MockSnapshotSurfaceProducer : public SnapshotSurfaceProducer {
 public:
  MOCK_METHOD(std::unique_ptr<Surface>, CreateSnapshotSurface, (), (override));
};

/// The test never calls |PlatformViewNotifyCreated|, so the view never gets a
/// window surface, like an Android app before `SurfaceView.surfaceCreated` (or
/// after `surfaceDestroyed`).
class MockPlatformView : public PlatformView {
 public:
  MockPlatformView(PlatformView::Delegate& delegate,
                   const TaskRunners& task_runners)
      : PlatformView(delegate, task_runners) {}

  MOCK_METHOD(std::shared_ptr<impeller::Context>,
              GetImpellerContext,
              (),
              (const, override));
  MOCK_METHOD(std::unique_ptr<SnapshotSurfaceProducer>,
              CreateSnapshotSurfaceProducer,
              (),
              (override));
};

std::vector<std::shared_ptr<fml::Mapping>> ShaderLibraryMappings() {
  return {
      std::make_shared<fml::NonOwnedMapping>(impeller_entity_shaders_vk_data,
                                             impeller_entity_shaders_vk_length),
      std::make_shared<fml::NonOwnedMapping>(impeller_modern_shaders_vk_data,
                                             impeller_modern_shaders_vk_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_framebuffer_blend_shaders_vk_data,
          impeller_framebuffer_blend_shaders_vk_length),
      std::make_shared<fml::NonOwnedMapping>(
          impeller_compute_shaders_vk_data, impeller_compute_shaders_vk_length),
  };
}

#if FML_OS_WIN
constexpr const char* kVulkanLoaderName = "vulkan-1.dll";
#elif FML_OS_MACOSX
constexpr const char* kVulkanLoaderName = "libvulkan.dylib";
#else
constexpr const char* kVulkanLoaderName = "libvulkan.so.1";
#endif

}  // namespace

TEST_F(ShellTest, SceneToImageWithoutSurfaceOnImpellerVulkan) {
  // Declared first so that it outlives the context that calls into it.
  fml::RefPtr<fml::NativeLibrary> vulkan_loader =
      fml::NativeLibrary::Create(kVulkanLoaderName);
  ASSERT_TRUE(vulkan_loader) << "Could not load " << kVulkanLoaderName;
  std::optional<PFN_vkGetInstanceProcAddr> get_instance_proc_addr =
      vulkan_loader->ResolveFunction<PFN_vkGetInstanceProcAddr>(
          "vkGetInstanceProcAddr");
  ASSERT_TRUE(get_instance_proc_addr.has_value());

  impeller::ContextVK::Settings context_settings;
  context_settings.proc_address_callback = get_instance_proc_addr.value();
  context_settings.shader_libraries_data = ShaderLibraryMappings();
  std::shared_ptr<impeller::ContextVK> context =
      impeller::ContextVK::Create(std::move(context_settings));
  ASSERT_TRUE(context && context->IsValid())
      << "Could not create a Vulkan context. Is VK_DRIVER_FILES set to the "
         "SwiftShader ICD?";

  Settings settings = CreateSettingsForFixture();
  settings.enable_impeller = true;
  TaskRunners task_runners("test",                  // label
                           GetCurrentTaskRunner(),  // platform
                           CreateNewThread(),       // raster
                           CreateNewThread(),       // ui
                           CreateNewThread()        // io
  );

  std::unique_ptr<Shell> shell = CreateShell({
      .settings = settings,
      .task_runners = task_runners,
      .platform_view_create_callback =
          [&context](Shell& shell) -> std::unique_ptr<PlatformView> {
        // Like Android Vulkan: a producer exists, but it never produces a
        // surface since Vulkan has no notion of a current context. The
        // snapshot must consult it and then fall back to a headless
        // AiksContext.
        auto producer = std::make_unique<MockSnapshotSurfaceProducer>();
        EXPECT_CALL(*producer, CreateSnapshotSurface())
            .Times(AtLeast(1))
            .WillRepeatedly([] { return nullptr; });

        auto platform_view =
            std::make_unique<MockPlatformView>(shell, shell.GetTaskRunners());
        EXPECT_CALL(*platform_view, GetImpellerContext())
            .WillRepeatedly(Return(context));
        EXPECT_CALL(*platform_view, CreateSnapshotSurfaceProducer())
            .WillOnce(Return(ByMove(std::move(producer))));
        return platform_view;
      },
  });
  ASSERT_TRUE(shell->IsSetup());
  // Deliberately no PlatformViewNotifyCreated(): the rasterizer has no
  // surface.

  fml::AutoResetWaitableEvent latch;
  int64_t width = 0;
  int64_t height = 0;
  std::optional<std::string> error;
  AddNativeCallback(
      "SceneToImageResult", CREATE_NATIVE_ENTRY([&](Dart_NativeArguments args) {
        width = tonic::DartConverter<int64_t>::FromDart(
            Dart_GetNativeArgument(args, 0));
        height = tonic::DartConverter<int64_t>::FromDart(
            Dart_GetNativeArgument(args, 1));
        Dart_Handle error_handle = Dart_GetNativeArgument(args, 2);
        if (!Dart_IsNull(error_handle)) {
          error = tonic::DartConverter<std::string>::FromDart(error_handle);
        }
        latch.Signal();
      }));

  auto configuration = RunConfiguration::InferFromSettings(settings);
  configuration.SetEntrypoint("sceneToImageWithoutSurface");
  shell->RunEngine(std::move(configuration), [](auto result) {
    ASSERT_EQ(result, Engine::RunStatus::Success);
  });

  latch.Wait();
  EXPECT_EQ(error, std::nullopt);
  EXPECT_EQ(width, 8);
  EXPECT_EQ(height, 8);

  DestroyShell(std::move(shell), task_runners);
  context->Shutdown();
  context.reset();
}

}  // namespace testing
}  // namespace flutter

// NOLINTEND(clang-analyzer-core.StackAddressEscape)
