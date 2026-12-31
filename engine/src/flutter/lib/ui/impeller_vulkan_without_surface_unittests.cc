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

#include <atomic>
#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <vector>

#include "flutter/display_list/dl_builder.h"
#include "flutter/fml/build_config.h"
#include "flutter/fml/closure.h"
#include "flutter/fml/mapping.h"
#include "flutter/fml/native_library.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/shell/common/platform_view.h"
#include "flutter/shell/common/rasterizer.h"
#include "flutter/shell/common/shell_test.h"
#include "flutter/shell/common/snapshot_surface_producer.h"
#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "gtest/gtest.h"
#include "impeller/display_list/aiks_context.h"
#include "impeller/entity/render_target_cache.h"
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

struct DeviceWaitIdleCounter {
  static inline PFN_vkGetInstanceProcAddr real_get_instance_proc_addr = nullptr;
  static inline PFN_vkGetDeviceProcAddr real_get_device_proc_addr = nullptr;
  static inline PFN_vkDeviceWaitIdle real_device_wait_idle = nullptr;
  static inline std::atomic<int> count{0};

  static VkResult VKAPI_CALL DeviceWaitIdle(VkDevice device) {
    count.fetch_add(1, std::memory_order_relaxed);
    return real_device_wait_idle(device);
  }

  static PFN_vkVoidFunction VKAPI_CALL GetDeviceProcAddr(VkDevice device,
                                                         const char* name) {
    PFN_vkVoidFunction fn = real_get_device_proc_addr(device, name);
    if (fn && std::strcmp(name, "vkDeviceWaitIdle") == 0) {
      real_device_wait_idle = reinterpret_cast<PFN_vkDeviceWaitIdle>(fn);
      return reinterpret_cast<PFN_vkVoidFunction>(&DeviceWaitIdle);
    }
    return fn;
  }

  static PFN_vkVoidFunction VKAPI_CALL GetInstanceProcAddr(VkInstance instance,
                                                           const char* name) {
    PFN_vkVoidFunction fn = real_get_instance_proc_addr(instance, name);
    if (fn && std::strcmp(name, "vkGetDeviceProcAddr") == 0) {
      real_get_device_proc_addr =
          reinterpret_cast<PFN_vkGetDeviceProcAddr>(fn);
      return reinterpret_cast<PFN_vkVoidFunction>(&GetDeviceProcAddr);
    }
    if (fn && std::strcmp(name, "vkDeviceWaitIdle") == 0) {
      real_device_wait_idle = reinterpret_cast<PFN_vkDeviceWaitIdle>(fn);
      return reinterpret_cast<PFN_vkVoidFunction>(&DeviceWaitIdle);
    }
    return fn;
  }
};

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

// Regression test for https://github.com/flutter/flutter/issues/198670:
// consecutive headless Vulkan snapshots reuse the cached AiksContext instead
// of tearing down a temporary HostBuffer (and calling vkDeviceWaitIdle) on
// every snapshot.
TEST_F(ShellTest,
       HeadlessVulkanSnapshotsReuseAiksContextWithoutDeviceWaitIdle) {
  fml::RefPtr<fml::NativeLibrary> vulkan_loader =
      fml::NativeLibrary::Create(kVulkanLoaderName);
  ASSERT_TRUE(vulkan_loader) << "Could not load " << kVulkanLoaderName;
  std::optional<PFN_vkGetInstanceProcAddr> get_instance_proc_addr =
      vulkan_loader->ResolveFunction<PFN_vkGetInstanceProcAddr>(
          "vkGetInstanceProcAddr");
  ASSERT_TRUE(get_instance_proc_addr.has_value());

  DeviceWaitIdleCounter::real_get_instance_proc_addr =
      get_instance_proc_addr.value();
  DeviceWaitIdleCounter::real_get_device_proc_addr = nullptr;
  DeviceWaitIdleCounter::real_device_wait_idle = nullptr;
  DeviceWaitIdleCounter::count.store(0, std::memory_order_relaxed);
  fml::ScopedCleanupClosure reset_counter([] {
    DeviceWaitIdleCounter::real_get_instance_proc_addr = nullptr;
    DeviceWaitIdleCounter::real_get_device_proc_addr = nullptr;
    DeviceWaitIdleCounter::real_device_wait_idle = nullptr;
    DeviceWaitIdleCounter::count.store(0, std::memory_order_relaxed);
  });

  impeller::ContextVK::Settings context_settings;
  context_settings.proc_address_callback =
      &DeviceWaitIdleCounter::GetInstanceProcAddr;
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
        auto producer = std::make_unique<MockSnapshotSurfaceProducer>();
        EXPECT_CALL(*producer, CreateSnapshotSurface())
            .Times(AtLeast(2))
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

  fml::AutoResetWaitableEvent latch;
  task_runners.GetRasterTaskRunner()->PostTask([&] {
    Rasterizer* rasterizer = shell->GetRasterizer().get();
    ASSERT_TRUE(rasterizer);
    auto& selection = static_cast<SnapshotController::Delegate&>(*rasterizer);
    auto& snapshots = static_cast<SnapshotDelegate&>(*rasterizer);

    DisplayListBuilder builder;
    builder.DrawRect(DlRect::MakeLTRB(1, 1, 6, 6), DlPaint());
    sk_sp<DisplayList> list = builder.Build();

    const int idle_before =
        DeviceWaitIdleCounter::count.load(std::memory_order_relaxed);
    impeller::AiksContext* first_used = nullptr;
    auto first = snapshots.MakeImpellerSnapshotSync(
        [&](impeller::AiksContext* used) {
          first_used = used;
          return list;
        },
        {8, 8}, SnapshotPixelFormat::kDontCare);
    ASSERT_TRUE(first);
    ASSERT_NE(first_used, nullptr);

    impeller::AiksContext* second_used = nullptr;
    auto second = snapshots.MakeImpellerSnapshotSync(
        [&](impeller::AiksContext* used) {
          second_used = used;
          return list;
        },
        {8, 8}, SnapshotPixelFormat::kDontCare);
    ASSERT_TRUE(second);
    EXPECT_EQ(second_used, first_used);
    EXPECT_EQ(DeviceWaitIdleCounter::count.load(std::memory_order_relaxed),
              idle_before);

    // Low-memory warnings clear the cached headless AiksContext's caches
    // without discarding the context itself.
    auto& content = first_used->GetContentContext();
    auto& rt_cache = *static_cast<impeller::RenderTargetCache*>(
        content.GetRenderTargetCache().get());
    const auto* dummy_key = reinterpret_cast<const DlImage*>(0x1);
    impeller::TextureDescriptor desc;
    desc.size = {4, 4};
    desc.format = impeller::PixelFormat::kR8G8B8A8UNormInt;
    auto cached_texture = context->GetResourceAllocator()->CreateTexture(desc);
    ASSERT_TRUE(cached_texture);
    content.SetTextureCachingEnabled(true);
    content.SetCachedTexture(dummy_key, cached_texture);
    rt_cache.Start();
    ASSERT_TRUE(rt_cache.CreateOffscreen(*context, {8, 8}, 1).IsValid());
    rt_cache.End();
    ASSERT_GT(rt_cache.CachedTextureCount(), 0u);

    rasterizer->NotifyLowMemoryWarning();
    EXPECT_EQ(content.GetCachedTexture(dummy_key), nullptr);
    EXPECT_EQ(rt_cache.CachedTextureCount(), 0u);
    EXPECT_EQ(selection.GetAiksContext().get(), first_used);

    // Teardown releases the cached headless AiksContext, and clearing the
    // Impeller context makes GetAiksContext() return nullptr safely.
    std::weak_ptr<impeller::AiksContext> cached_weak =
        selection.GetAiksContext();
    rasterizer->Teardown();
    EXPECT_TRUE(cached_weak.expired());

    rasterizer->SetImpellerContext(nullptr);
    EXPECT_EQ(selection.GetAiksContext(), nullptr);

    latch.Signal();
  });
  latch.Wait();

  DestroyShell(std::move(shell), task_runners);
  context->Shutdown();
  context.reset();
}

}  // namespace testing
}  // namespace flutter

// NOLINTEND(clang-analyzer-core.StackAddressEscape)
