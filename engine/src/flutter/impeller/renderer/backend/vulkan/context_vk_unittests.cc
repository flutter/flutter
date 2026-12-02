// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <atomic>
#include <cstring>
#include <functional>
#include <optional>
#include <string_view>
#include <thread>

#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/testing/testing.h"  // IWYU pragma: keep
#include "impeller/base/validation.h"
#include "impeller/core/formats.h"
#include "impeller/renderer/backend/vulkan/command_pool_vk.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/khr/khr_swapchain_impl_vk.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"
#include "impeller/renderer/surface.h"
#include "vulkan/vulkan_core.h"

namespace impeller {
namespace testing {

TEST(ContextVKTest, CommonHardwareConcurrencyConfigurations) {
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(100u), 4u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(9u), 4u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(8u), 4u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(7u), 3u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(6u), 3u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(5u), 2u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(4u), 2u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(3u), 1u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(2u), 1u);
  EXPECT_EQ(ContextVK::ChooseThreadCountForWorkers(1u), 1u);
}

TEST(ContextVKTest, DeletesCommandPools) {
  std::weak_ptr<ContextVK> weak_context;
  std::weak_ptr<CommandPoolVK> weak_pool;
  {
    std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
    auto const pool = context->GetCommandPoolRecycler()->Get();
    weak_pool = pool;
    weak_context = context;
    ASSERT_TRUE(weak_pool.lock());
    ASSERT_TRUE(weak_context.lock());
  }
  ASSERT_FALSE(weak_pool.lock());
  ASSERT_FALSE(weak_context.lock());
}

TEST(ContextVKTest, DeletesCommandPoolsOnAllThreads) {
  std::weak_ptr<ContextVK> weak_context;
  std::weak_ptr<CommandPoolVK> weak_pool_main;

  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  weak_pool_main = context->GetCommandPoolRecycler()->Get();
  weak_context = context;
  ASSERT_TRUE(weak_pool_main.lock());
  ASSERT_TRUE(weak_context.lock());

  // Start a second thread that obtains a command pool.
  fml::AutoResetWaitableEvent latch1, latch2;
  std::weak_ptr<CommandPoolVK> weak_pool_thread;
  std::thread thread([&]() {
    weak_pool_thread = context->GetCommandPoolRecycler()->Get();
    latch1.Signal();
    latch2.Wait();
  });

  // Delete the ContextVK on the main thread.
  latch1.Wait();
  context.reset();
  ASSERT_FALSE(weak_pool_main.lock());
  ASSERT_FALSE(weak_context.lock());

  // Stop the second thread and check that its command pool has been deleted.
  latch2.Signal();
  thread.join();
  ASSERT_FALSE(weak_pool_thread.lock());
}

TEST(ContextVKTest, ThreadLocalCleanupDeletesCommandPool) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();

  fml::AutoResetWaitableEvent latch1, latch2;
  std::weak_ptr<CommandPoolVK> weak_pool;
  std::thread thread([&]() {
    weak_pool = context->GetCommandPoolRecycler()->Get();
    context->DisposeThreadLocalCachedResources();
    latch1.Signal();
    latch2.Wait();
  });

  latch1.Wait();
  ASSERT_FALSE(weak_pool.lock());

  latch2.Signal();
  thread.join();
}

TEST(ContextVKTest, DeletePipelineAfterContext) {
  std::shared_ptr<Pipeline<PipelineDescriptor>> pipeline;
  std::shared_ptr<std::vector<std::string>> functions;
  {
    std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
    PipelineDescriptor pipeline_desc;
    pipeline_desc.SetVertexDescriptor(std::make_shared<VertexDescriptor>());
    PipelineFuture<PipelineDescriptor> pipeline_future =
        context->GetPipelineLibrary()->GetPipeline(pipeline_desc);
    pipeline = pipeline_future.Get();
    ASSERT_TRUE(pipeline);
    functions = GetMockVulkanFunctions(context->GetDevice());
    ASSERT_TRUE(std::find(functions->begin(), functions->end(),
                          "vkCreateGraphicsPipelines") != functions->end());
  }
  ASSERT_TRUE(std::find(functions->begin(), functions->end(),
                        "vkDestroyDevice") != functions->end());
}

TEST(ContextVKTest, DeleteShaderFunctionAfterContext) {
  std::shared_ptr<const ShaderFunction> shader_function;
  std::shared_ptr<std::vector<std::string>> functions;
  {
    std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
    PipelineDescriptor pipeline_desc;
    pipeline_desc.SetVertexDescriptor(std::make_shared<VertexDescriptor>());
    std::vector<uint8_t> data = {0x03, 0x02, 0x23, 0x07};
    context->GetShaderLibrary()->RegisterFunction(
        "foobar_fragment_main", ShaderStage::kFragment,
        std::make_shared<fml::DataMapping>(data), [](bool) {});
    shader_function = context->GetShaderLibrary()->GetFunction(
        "foobar_fragment_main", ShaderStage::kFragment);
    ASSERT_TRUE(shader_function);
    functions = GetMockVulkanFunctions(context->GetDevice());
    ASSERT_TRUE(std::find(functions->begin(), functions->end(),
                          "vkCreateShaderModule") != functions->end());
  }
  ASSERT_TRUE(std::find(functions->begin(), functions->end(),
                        "vkDestroyDevice") != functions->end());
}

TEST(ContextVKTest, DeletePipelineLibraryAfterContext) {
  std::shared_ptr<PipelineLibrary> pipeline_library;
  std::shared_ptr<std::vector<std::string>> functions;
  {
    std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
    PipelineDescriptor pipeline_desc;
    pipeline_desc.SetVertexDescriptor(std::make_shared<VertexDescriptor>());
    pipeline_library = context->GetPipelineLibrary();
    functions = GetMockVulkanFunctions(context->GetDevice());
    ASSERT_TRUE(std::find(functions->begin(), functions->end(),
                          "vkCreatePipelineCache") != functions->end());
  }
  ASSERT_TRUE(std::find(functions->begin(), functions->end(),
                        "vkDestroyDevice") != functions->end());
}

TEST(ContextVKTest, CanCreateContextInAbsenceOfValidationLayers) {
  // The mocked methods don't report the presence of a validation layer but we
  // explicitly ask for validation. Context creation should continue anyway.
  auto context = MockVulkanContextBuilder()
                     .SetSettingsCallback([](auto& settings) {
                       settings.enable_validation = true;
                     })
                     .Build();
  ASSERT_NE(context, nullptr);
  const CapabilitiesVK* capabilites_vk =
      reinterpret_cast<const CapabilitiesVK*>(context->GetCapabilities().get());
  ASSERT_FALSE(capabilites_vk->AreValidationsEnabled());
}

TEST(ContextVKTest, CanCreateContextWithValidationLayers) {
  auto context =
      MockVulkanContextBuilder()
          .SetSettingsCallback(
              [](auto& settings) { settings.enable_validation = true; })
          .SetInstanceExtensions(
              {"VK_KHR_surface", "VK_MVK_macos_surface", "VK_EXT_debug_utils"})
          .SetInstanceLayers({"VK_LAYER_KHRONOS_validation"})
          .Build();
  ASSERT_NE(context, nullptr);
  const CapabilitiesVK* capabilites_vk =
      reinterpret_cast<const CapabilitiesVK*>(context->GetCapabilities().get());
  ASSERT_TRUE(capabilites_vk->AreValidationsEnabled());
}

// In Impeller's 2D renderer, we no longer use stencil-only formats. They're
// less widely supported than combined depth-stencil formats, so make sure we
// don't fail initialization if we can't find a suitable stencil format.
TEST(CapabilitiesVKTest, ContextInitializesWithNoStencilFormat) {
  const std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetPhysicalDeviceFormatPropertiesCallback(
              [](VkPhysicalDevice physicalDevice, VkFormat format,
                 VkFormatProperties* pFormatProperties) {
                if (format == VK_FORMAT_R8G8B8A8_UNORM) {
                  pFormatProperties->optimalTilingFeatures =
                      static_cast<VkFormatFeatureFlags>(
                          vk::FormatFeatureFlagBits::eColorAttachment);
                } else if (format == VK_FORMAT_D32_SFLOAT_S8_UINT) {
                  pFormatProperties->optimalTilingFeatures =
                      static_cast<VkFormatFeatureFlags>(
                          vk::FormatFeatureFlagBits::eDepthStencilAttachment);
                }
                // Ignore just the stencil format.
              })
          .Build();
  ASSERT_NE(context, nullptr);
  const CapabilitiesVK* capabilites_vk =
      reinterpret_cast<const CapabilitiesVK*>(context->GetCapabilities().get());
  ASSERT_EQ(capabilites_vk->GetDefaultDepthStencilFormat(),
            PixelFormat::kD32FloatS8UInt);
  ASSERT_EQ(capabilites_vk->GetDefaultStencilFormat(),
            PixelFormat::kD32FloatS8UInt);
}

// Regression test for https://github.com/flutter/flutter/issues/189107.
// The core Vulkan 1.0 block-compression features (ETC2, ASTC LDR, BC) must be
// explicitly requested in GetEnabledDeviceFeatures so the read-back in
// SetPhysicalDevice reports real support. The mock device advertises all three
// as supported, so a device that enables them correctly must report them here.
TEST(CapabilitiesVKTest, ReportsBlockCompressedTextureSupport) {
  const std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  ASSERT_NE(context, nullptr);
  const CapabilitiesVK* capabilities_vk =
      reinterpret_cast<const CapabilitiesVK*>(context->GetCapabilities().get());
  EXPECT_TRUE(capabilities_vk->SupportsTextureCompression(
      CompressedTextureFamily::kETC2));
  EXPECT_TRUE(capabilities_vk->SupportsTextureCompression(
      CompressedTextureFamily::kASTC));
  EXPECT_TRUE(capabilities_vk->SupportsTextureCompression(
      CompressedTextureFamily::kBC));
}

// Impeller's 2D renderer relies on hardware support for a combined
// depth-stencil format (widely supported). So fail initialization if a suitable
// one couldn't be found. That way we have an opportunity to fallback to
// OpenGLES.
TEST(CapabilitiesVKTest,
     ContextFailsInitializationForNoCombinedDepthStencilFormat) {
  ScopedValidationDisable disable_validation;
  const std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetPhysicalDeviceFormatPropertiesCallback(
              [](VkPhysicalDevice physicalDevice, VkFormat format,
                 VkFormatProperties* pFormatProperties) {
                if (format == VK_FORMAT_R8G8B8A8_UNORM) {
                  pFormatProperties->optimalTilingFeatures =
                      static_cast<VkFormatFeatureFlags>(
                          vk::FormatFeatureFlagBits::eColorAttachment);
                }
                // Ignore combined depth-stencil formats.
              })
          .Build();
  ASSERT_EQ(context, nullptr);
}

TEST(ContextVKTest, WarmUpFunctionCreatesRenderPass) {
  const std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();

  context->SetOffscreenFormat(PixelFormat::kR8G8B8A8UNormInt);
  context->InitializeCommonlyUsedShadersIfNeeded();

  auto functions = GetMockVulkanFunctions(context->GetDevice());
  ASSERT_TRUE(std::find(functions->begin(), functions->end(),
                        "vkCreateRenderPass") != functions->end());
}

TEST(ContextVKTest, FatalMissingValidations) {
  EXPECT_DEATH(const std::shared_ptr<ContextVK> context =
                   MockVulkanContextBuilder()
                       .SetSettingsCallback([](ContextVK::Settings& settings) {
                         settings.enable_validation = true;
                         settings.fatal_missing_validations = true;
                       })
                       .Build(),
               "");
}

TEST(ContextVKTest, HasDefaultColorFormat) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();

  const CapabilitiesVK* capabilites_vk =
      reinterpret_cast<const CapabilitiesVK*>(context->GetCapabilities().get());
  ASSERT_NE(capabilites_vk->GetDefaultColorFormat(), PixelFormat::kUnknown);
}

TEST(ContextVKTest, EmbedderOverridesUsesInstanceExtensions) {
  ContextVK::EmbedderData data;
  auto other_context = MockVulkanContextBuilder().Build();

  data.instance = other_context->GetInstance();
  data.device = other_context->GetDevice();
  data.physical_device = other_context->GetPhysicalDevice();
  data.queue = VkQueue{};
  data.queue_family_index = 0;
  // Missing surface extension.
  data.instance_extensions = {};
  data.device_extensions = {"VK_KHR_swapchain"};

  ScopedValidationDisable scoped;
  auto context = MockVulkanContextBuilder().SetEmbedderData(data).Build();

  EXPECT_EQ(context, nullptr);
}

TEST(ContextVKTest, EmbedderOverrides) {
  ContextVK::EmbedderData data;
  auto other_context = MockVulkanContextBuilder().Build();

  data.instance = other_context->GetInstance();
  data.device = other_context->GetDevice();
  data.physical_device = other_context->GetPhysicalDevice();
  data.queue = VkQueue{};
  data.queue_family_index = 0;
  data.instance_extensions = {"VK_KHR_surface",
                              "VK_KHR_portability_enumeration"};
  data.device_extensions = {"VK_KHR_swapchain"};

  auto context = MockVulkanContextBuilder().SetEmbedderData(data).Build();

  EXPECT_TRUE(context->IsValid());
  EXPECT_EQ(context->GetInstance(), other_context->GetInstance());
  EXPECT_EQ(context->GetDevice(), other_context->GetDevice());
  EXPECT_EQ(context->GetPhysicalDevice(), other_context->GetPhysicalDevice());
  EXPECT_EQ(context->GetGraphicsQueue()->GetIndex().index, 0u);
  EXPECT_EQ(context->GetGraphicsQueue()->GetIndex().family, 0u);
}

TEST(ContextVKTest, BatchSubmitCommandBuffersOnArm) {
  std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetPhysicalPropertiesCallback(
              [](VkPhysicalDevice device, VkPhysicalDeviceProperties* prop) {
                prop->vendorID = 0x13B5;  // ARM
                prop->deviceType = VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU;
              })
          .Build();

  EXPECT_TRUE(context->EnqueueCommandBuffer(context->CreateCommandBuffer()));
  EXPECT_TRUE(context->EnqueueCommandBuffer(context->CreateCommandBuffer()));

  // If command buffers are batch submitted, we should have created them but not
  // created the fence to track them after enqueing.
  auto functions = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_TRUE(std::find(functions->begin(), functions->end(),
                        "vkAllocateCommandBuffers") != functions->end());
  EXPECT_TRUE(std::find(functions->begin(), functions->end(),
                        "vkCreateFence") == functions->end());

  context->FlushCommandBuffers();

  // After flushing, the fence should be created.
  functions = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_TRUE(std::find(functions->begin(), functions->end(),
                        "vkCreateFence") != functions->end());
}

TEST(ContextVKTest, BatchSubmitCommandBuffersOnNonArm) {
  std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetPhysicalPropertiesCallback(
              [](VkPhysicalDevice device, VkPhysicalDeviceProperties* prop) {
                prop->vendorID = 0x8686;  // Made up ID
                prop->deviceType = VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU;
              })
          .Build();

  EXPECT_TRUE(context->EnqueueCommandBuffer(context->CreateCommandBuffer()));
  EXPECT_TRUE(context->EnqueueCommandBuffer(context->CreateCommandBuffer()));

  // If command buffers are batched and not submitted, we should have created
  // them and a corresponding fence immediately.
  auto functions = GetMockVulkanFunctions(context->GetDevice());
  EXPECT_TRUE(std::find(functions->begin(), functions->end(),
                        "vkAllocateCommandBuffers") != functions->end());
  EXPECT_FALSE(std::find(functions->begin(), functions->end(),
                         "vkCreateFence") != functions->end());
}

TEST(ContextVKTest, AHBSwapchainCapabilitiesCanBeMissing) {
  {
    std::shared_ptr<ContextVK> context =
        MockVulkanContextBuilder()
            .SetSettingsCallback([](ContextVK::Settings& settings) {
              settings.enable_surface_control = true;
            })
            .Build();

    EXPECT_FALSE(context->GetShouldEnableSurfaceControlSwapchain());
  }

  ContextVK::EmbedderData data;
  auto other_context = MockVulkanContextBuilder().Build();

  data.instance = other_context->GetInstance();
  data.device = other_context->GetDevice();
  data.physical_device = other_context->GetPhysicalDevice();
  data.queue = VkQueue{};
  data.queue_family_index = 0;
  data.instance_extensions = {"VK_KHR_surface", "VK_KHR_android_surface"};
  data.device_extensions = {"VK_KHR_swapchain",
                            VK_KHR_EXTERNAL_FENCE_FD_EXTENSION_NAME,
                            VK_KHR_EXTERNAL_FENCE_EXTENSION_NAME,
                            VK_KHR_EXTERNAL_SEMAPHORE_FD_EXTENSION_NAME,
                            VK_KHR_EXTERNAL_SEMAPHORE_EXTENSION_NAME};

  auto context = MockVulkanContextBuilder()
                     .SetSettingsCallback([](ContextVK::Settings& settings) {
                       settings.enable_surface_control = true;
                     })
                     .SetEmbedderData(data)
                     .Build();

  EXPECT_TRUE(context->GetShouldEnableSurfaceControlSwapchain());

}  // namespace impeller

TEST(ContextVKTest, HashIsUniqueAcrossThreads) {
  uint64_t hash1, hash2;
  std::thread thread1([&]() {
    auto context = MockVulkanContextBuilder().Build();
    hash1 = context->GetHash();
  });
  std::thread thread2([&]() {
    auto context = MockVulkanContextBuilder().Build();
    hash2 = context->GetHash();
  });
  thread1.join();
  thread2.join();

  EXPECT_NE(hash1, hash2);
}

namespace {

constexpr std::string_view kAdreno630Name = "Adreno (TM) 630";
constexpr uint32_t kQualcommVendorID = 0x5143;

void SetAdreno630Properties(VkPhysicalDevice device,
                            VkPhysicalDeviceProperties* prop) {
  prop->vendorID = kQualcommVendorID;
  kAdreno630Name.copy(prop->deviceName, kAdreno630Name.size());
  prop->deviceName[kAdreno630Name.size()] = '\0';
  prop->deviceType = VK_PHYSICAL_DEVICE_TYPE_INTEGRATED_GPU;
}

}  // namespace

TEST(ContextVKTest, SelectDeviceExposesDriverInfoBeforeContextCreation) {
  absl::StatusOr<ContextVK::DeviceSelection> selection =
      MockVulkanContextBuilder()
          .SetPhysicalPropertiesCallback(SetAdreno630Properties)
          .SelectDevice();

  ASSERT_TRUE(selection.ok());
  EXPECT_EQ(selection->driver_info->GetVendor(), VendorVK::kQualcomm);
  EXPECT_EQ(selection->driver_info->GetAdrenoGPUInfo(), AdrenoGPU::kAdreno630);
  EXPECT_TRUE(selection->driver_info->IsKnownBadDriver());
  // Dropping `selection` without calling CreateContext() tears down the Vulkan
  // instance cleanly (verified by MockVulkanStatePtr's thread-exit leak check).
}

TEST(ContextVKTest, SelectDeviceCanFinishCreatingContext) {
  absl::StatusOr<ContextVK::DeviceSelection> selection =
      MockVulkanContextBuilder()
          .SetPhysicalPropertiesCallback(SetAdreno630Properties)
          .SelectDevice();

  ASSERT_TRUE(selection.ok());
  std::shared_ptr<ContextVK> context = selection->CreateContext();

  ASSERT_NE(context, nullptr);
  EXPECT_TRUE(context->IsValid());
  // The same DriverInfoVK inspected on the selection is retained by the
  // context.
  EXPECT_EQ(context->GetDriverInfo()->GetAdrenoGPUInfo(),
            AdrenoGPU::kAdreno630);
  EXPECT_EQ(context->DescribeGpuModel(), std::string(kAdreno630Name));

  // CreateContext() consumes the selection; calling it again returns nullptr.
  EXPECT_EQ(selection->CreateContext(), nullptr);
}

TEST(ContextVKTest, CreateAcceptsKnownBadDriversByDefault) {
  // ContextVK::Create does not reject known-bad drivers on its own; callers
  // without a fallback rely on this.
  std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetPhysicalPropertiesCallback(SetAdreno630Properties)
          .Build();

  ASSERT_NE(context, nullptr);
  EXPECT_TRUE(context->IsValid());
  EXPECT_TRUE(context->GetDriverInfo()->IsKnownBadDriver());
}

namespace {

// Keep the first Vulkan call on the stack while the other thread attempts its
// call. Always release and join both threads before checking the results, so a
// missing lock fails the test instead of leaving a blocked worker behind.
void ExpectDeviceIdleExcludesQueueCall(
    vk::Device device,
    const std::function<void()>& wait_idle,
    const std::function<vk::Result()>& queue_call,
    bool present,
    bool idle_first) {
  fml::ManualResetWaitableEvent first_entered;
  fml::ManualResetWaitableEvent second_attempted;
  fml::ManualResetWaitableEvent second_entered;
  fml::ManualResetWaitableEvent release_first;
  std::atomic<bool> first_active = false;
  std::atomic<bool> overlapped = false;

  const auto observe_host_call = [&](bool first) {
    if (first) {
      first_active = true;
      first_entered.Signal();
      EXPECT_FALSE(
          release_first.WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));
      first_active = false;
    } else {
      overlapped = first_active.load();
      second_entered.Signal();
    }
  };
  SetNextMockIdleCallback(device, [&] { observe_host_call(idle_first); });
  if (present) {
    SetMockVulkanQueuePresentCallback(device,
                                      [&] { observe_host_call(!idle_first); });
  } else {
    SetMockVulkanQueueSubmitCallback(
        device, [&](MockFence*) { observe_host_call(!idle_first); });
  }

  vk::Result queue_result = vk::Result::eErrorUnknown;
  const auto invoke = [&](bool idle) {
    if (idle) {
      wait_idle();
    } else {
      queue_result = queue_call();
    }
  };
  std::thread first([&] { invoke(idle_first); });
  EXPECT_FALSE(first_entered.WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));
  std::thread second([&] {
    second_attempted.Signal();
    invoke(!idle_first);
  });
  EXPECT_FALSE(
      second_attempted.WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));
  const bool entered_while_blocked =
      !second_entered.WaitWithTimeout(fml::TimeDelta::FromMilliseconds(200));
  release_first.Signal();
  first.join();
  second.join();
  SetMockVulkanQueueSubmitCallback(device, {});
  SetMockVulkanQueuePresentCallback(device, {});
  SetNextMockIdleCallback(device, {});
  EXPECT_TRUE(second_entered.IsSignaledForTest());
  EXPECT_EQ(queue_result, vk::Result::eSuccess);
  EXPECT_FALSE(entered_while_blocked);
  EXPECT_FALSE(overlapped.load())
      << "vkDeviceWaitIdle overlapped a same-device queue host call";
}

}  // namespace

TEST(ContextVKTest, DeviceWaitIdleExcludesQueueSubmitAndPresent) {
  struct QueueCall {
    const char* name;
    vk::Result (*invoke)(QueueVK&);
  };
  const QueueCall queue_calls[] = {
      {"vkQueueSubmit(SubmitInfo)",
       [](QueueVK& queue) {
         return queue.Submit(vk::SubmitInfo{}, vk::Fence{});
       }},
      {"vkQueueSubmit(Fence)",
       [](QueueVK& queue) { return queue.Submit(vk::Fence{}); }},
      {"vkQueuePresentKHR",
       [](QueueVK& queue) { return queue.Present(vk::PresentInfoKHR{}); }},
  };

  for (const auto& [name, invoke_queue_call] : queue_calls) {
    for (const bool idle_first : {false, true}) {
      SCOPED_TRACE(::testing::Message()
                   << name
                   << (idle_first ? " after vkDeviceWaitIdle"
                                  : " before vkDeviceWaitIdle"));

      std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
      ASSERT_NE(context, nullptr);
      ExpectDeviceIdleExcludesQueueCall(
          context->GetDevice(), [&] { context->GetIdleWaiter()->WaitIdle(); },
          [&] { return invoke_queue_call(*context->GetGraphicsQueue()); },
          std::strcmp(name, "vkQueuePresentKHR") == 0, idle_first);
    }
  }
}

TEST(ContextVKTest, DestructorWaitIdleExcludesQueueSubmit) {
  for (const bool idle_first : {false, true}) {
    SCOPED_TRACE(idle_first);
    auto context = MockVulkanContextBuilder().Build();
    ASSERT_NE(context, nullptr);
    // Keep the device and queue alive independently of the context being
    // destroyed. The submit thread must not access the context itself.
    const auto device_holder = context->GetDeviceHolder();
    const auto queue = context->GetGraphicsQueue();
    ExpectDeviceIdleExcludesQueueCall(
        device_holder->GetDevice(), [&] { context.reset(); },
        [&] { return queue->Submit(vk::Fence{}); }, false, idle_first);
    EXPECT_EQ(context, nullptr);
  }
}

TEST(ContextVKTest, KHRSwapchainWaitIdleExcludesQueueSubmit) {
  for (const bool idle_first : {false, true}) {
    SCOPED_TRACE(idle_first);
    auto context = MockVulkanContextBuilder().Build();
    ASSERT_NE(context, nullptr);
    vk::UniqueSurfaceKHR surface;
#if FML_OS_DARWIN
    auto result = context->GetInstance().createMetalSurfaceEXTUnique({});
    ASSERT_EQ(result.result, vk::Result::eSuccess);
    surface = std::move(result.value);
#endif
    auto swapchain = KHRSwapchainImplVK::Create(context, std::move(surface),
                                                ISize{1, 1}, false);
    ASSERT_TRUE(swapchain);
    ASSERT_TRUE(swapchain->IsValid());
    ExpectDeviceIdleExcludesQueueCall(
        context->GetDevice(), [&] { swapchain->DestroySwapchain(); },
        [&] { return context->GetGraphicsQueue()->Submit(vk::Fence{}); }, false,
        idle_first);
    EXPECT_FALSE(swapchain->IsValid());
  }
}

TEST(ContextVKTest, DistinctQueuesRunConcurrentlyUnderQueueHostRWMutex) {
  std::shared_ptr<ContextVK> context = MockVulkanContextBuilder().Build();
  ASSERT_NE(context, nullptr);
  const auto device = context->GetDevice();
  const auto host_mutex = context->GetDeviceHolder()->GetQueueHostMutex();
  const auto queues =
      QueuesVK::FromQueueIndices(device, {0, 0}, {1, 0}, {0, 0}, host_mutex);
  ASSERT_TRUE(queues.IsValid());
  EXPECT_EQ(queues.graphics_queue, queues.transfer_queue);
  EXPECT_NE(queues.graphics_queue, queues.compute_queue);
  EXPECT_EQ(device.getQueue(0, 0), device.getQueue(0, 0));
  EXPECT_NE(device.getQueue(0, 0), device.getQueue(1, 0));
  EXPECT_NE(device.getQueue(0, 0), device.getQueue(0, 1));
  EXPECT_NE(device.getQueue(1, 0), device.getQueue(0, 1));

  fml::ManualResetWaitableEvent first_entered;
  fml::ManualResetWaitableEvent second_entered;
  fml::ManualResetWaitableEvent release_first;

  SetMockVulkanQueueSubmitCallback(device, [&](MockFence*) {
    first_entered.Signal();
    EXPECT_FALSE(release_first.WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));
  });
  SetMockVulkanQueuePresentCallback(device, [&] { second_entered.Signal(); });

  vk::Result submit_result = vk::Result::eErrorUnknown;
  vk::Result present_result = vk::Result::eErrorUnknown;
  std::thread first(
      [&] { submit_result = queues.graphics_queue->Submit(vk::Fence{}); });
  EXPECT_FALSE(first_entered.WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));

  std::thread second([&] {
    present_result = queues.compute_queue->Present(vk::PresentInfoKHR{});
  });
  const bool concurrent =
      !second_entered.WaitWithTimeout(fml::TimeDelta::FromSeconds(5));
  release_first.Signal();
  first.join();
  second.join();

  SetMockVulkanQueueSubmitCallback(device, {});
  SetMockVulkanQueuePresentCallback(device, {});
  EXPECT_TRUE(concurrent)
      << "Distinct QueueVK instances should not serialize each other";
  EXPECT_EQ(submit_result, vk::Result::eSuccess);
  EXPECT_EQ(present_result, vk::Result::eSuccess);
}

TEST(ContextVKTest, AliasedQueueCallsSerialize) {
  auto context = MockVulkanContextBuilder().Build();
  ASSERT_NE(context, nullptr);
  const auto device = context->GetDevice();
  const auto queues = QueuesVK::FromQueueIndices(
      device, {0, 0}, {1, 0}, {0, 0},
      context->GetDeviceHolder()->GetQueueHostMutex());
  ASSERT_EQ(queues.graphics_queue, queues.transfer_queue);
  for (const bool present : {false, true}) {
    SCOPED_TRACE(present);
    fml::ManualResetWaitableEvent submit_entered;
    fml::ManualResetWaitableEvent release_submit;
    fml::ManualResetWaitableEvent second_attempted;
    fml::ManualResetWaitableEvent second_entered;
    std::atomic<bool> submit_active = false;
    std::atomic<bool> overlapped = false;
    SetMockVulkanQueueSubmitCallback(device, [&](MockFence*) {
      submit_active = true;
      submit_entered.Signal();
      EXPECT_FALSE(
          release_submit.WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));
      submit_active = false;
    });
    std::thread first([&] {
      EXPECT_EQ(queues.graphics_queue->Submit(vk::Fence{}),
                vk::Result::eSuccess);
    });
    EXPECT_FALSE(
        submit_entered.WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));
    const auto observe_second = [&] {
      overlapped = submit_active.load();
      second_entered.Signal();
    };
    if (present) {
      SetMockVulkanQueuePresentCallback(device, observe_second);
    } else {
      SetMockVulkanQueueSubmitCallback(device,
                                       [&](MockFence*) { observe_second(); });
    }
    std::thread second([&] {
      second_attempted.Signal();
      EXPECT_EQ(present ? queues.transfer_queue->Present(vk::PresentInfoKHR{})
                        : queues.transfer_queue->Submit(vk::SubmitInfo{},
                                                        vk::Fence{}),
                vk::Result::eSuccess);
    });
    EXPECT_FALSE(
        second_attempted.WaitWithTimeout(fml::TimeDelta::FromSeconds(5)));
    const bool entered_while_blocked =
        !second_entered.WaitWithTimeout(fml::TimeDelta::FromMilliseconds(200));
    release_submit.Signal();
    first.join();
    second.join();
    SetMockVulkanQueueSubmitCallback(device, {});
    SetMockVulkanQueuePresentCallback(device, {});
    EXPECT_TRUE(second_entered.IsSignaledForTest());
    EXPECT_FALSE(entered_while_blocked);
    EXPECT_FALSE(overlapped.load());
  }
}

}  // namespace testing
}  // namespace impeller
