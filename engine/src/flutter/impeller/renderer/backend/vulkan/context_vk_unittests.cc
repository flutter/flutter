// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <algorithm>
#include <atomic>
#include <chrono>
#include <functional>
#include <optional>
#include <string_view>
#include <thread>
#include <vector>

#include "flutter/fml/synchronization/waitable_event.h"
#include "flutter/testing/testing.h"  // IWYU pragma: keep
#include "impeller/base/validation.h"
#include "impeller/core/formats.h"
#include "impeller/renderer/backend/vulkan/command_pool_vk.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"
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

// Vertex formats are gated on the device's per-format buffer features, since
// not every format Impeller can describe is mandatory in Vulkan.
TEST(CapabilitiesVKTest, ReportsVertexFormatSupport) {
  const std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetPhysicalDeviceFormatPropertiesCallback(
              [](VkPhysicalDevice physicalDevice, VkFormat format,
                 VkFormatProperties* pFormatProperties) {
                if (format == VK_FORMAT_R8G8B8A8_UNORM) {
                  pFormatProperties->optimalTilingFeatures =
                      static_cast<VkFormatFeatureFlags>(
                          vk::FormatFeatureFlagBits::eColorAttachment);
                  pFormatProperties->bufferFeatures =
                      static_cast<VkFormatFeatureFlags>(
                          vk::FormatFeatureFlagBits::eVertexBuffer);
                } else if (format == VK_FORMAT_D24_UNORM_S8_UINT) {
                  pFormatProperties->optimalTilingFeatures =
                      static_cast<VkFormatFeatureFlags>(
                          vk::FormatFeatureFlagBits::eDepthStencilAttachment);
                }
              })
          .Build();
  ASSERT_NE(context, nullptr);
  const CapabilitiesVK* capabilities_vk =
      reinterpret_cast<const CapabilitiesVK*>(context->GetCapabilities().get());

  EXPECT_TRUE(
      capabilities_vk->SupportsVertexFormat(VertexAttributeFormat::kUNorm8x4));
  // The device does not advertise the byte-swizzled format.
  EXPECT_FALSE(capabilities_vk->SupportsVertexFormat(
      VertexAttributeFormat::kUNorm8x4BGRA));
  EXPECT_FALSE(
      capabilities_vk->SupportsVertexFormat(VertexAttributeFormat::kInvalid));
}

namespace {

// Reports the formats a context needs to initialize, plus sampling, linear
// filtering and copy support for every format in `sampleable`.
std::function<void(VkPhysicalDevice, VkFormat, VkFormatProperties*)>
FormatPropertiesWithSampleable(std::vector<VkFormat> sampleable) {
  return [sampleable = std::move(sampleable)](
             VkPhysicalDevice physicalDevice, VkFormat format,
             VkFormatProperties* pFormatProperties) {
    if (format == VK_FORMAT_R8G8B8A8_UNORM) {
      pFormatProperties->optimalTilingFeatures =
          static_cast<VkFormatFeatureFlags>(
              vk::FormatFeatureFlagBits::eColorAttachment);
    } else if (format == VK_FORMAT_D32_SFLOAT_S8_UINT) {
      pFormatProperties->optimalTilingFeatures =
          static_cast<VkFormatFeatureFlags>(
              vk::FormatFeatureFlagBits::eDepthStencilAttachment);
    } else if (std::find(sampleable.begin(), sampleable.end(), format) !=
               sampleable.end()) {
      pFormatProperties->optimalTilingFeatures =
          static_cast<VkFormatFeatureFlags>(
              vk::FormatFeatureFlagBits::eSampledImage |
              vk::FormatFeatureFlagBits::eSampledImageFilterLinear |
              vk::FormatFeatureFlagBits::eTransferSrc |
              vk::FormatFeatureFlagBits::eTransferDst);
    }
  };
}

}  // namespace

TEST(CapabilitiesVKTest, ReportsNorm16FormatSupport) {
  const std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetPhysicalDeviceFormatPropertiesCallback(
              FormatPropertiesWithSampleable({
                  VK_FORMAT_R16_UNORM,
                  VK_FORMAT_R16_SNORM,
                  VK_FORMAT_R16G16_UNORM,
                  VK_FORMAT_R16G16_SNORM,
                  VK_FORMAT_R16G16B16A16_UNORM,
              }))
          .Build();
  ASSERT_NE(context, nullptr);
  EXPECT_TRUE(context->GetCapabilities()->SupportsNorm16Formats());
}

TEST(CapabilitiesVKTest, Norm16FormatsNeedEveryFormat) {
  // A device with R16 but without SNorm or RGBA16 reports no support.
  const std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetPhysicalDeviceFormatPropertiesCallback(
              FormatPropertiesWithSampleable(
                  {VK_FORMAT_R16_UNORM, VK_FORMAT_R16G16_UNORM}))
          .Build();
  ASSERT_NE(context, nullptr);
  EXPECT_FALSE(context->GetCapabilities()->SupportsNorm16Formats());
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

// vkDeviceWaitIdle requires external synchronization of every queue created
// from the device, so queue submissions must not overlap with it.
TEST(ContextVKTest, QueueSubmitWaitsForDeviceWaitIdle) {
  std::atomic_bool block_wait_idle = false;
  std::atomic_bool submitted = false;
  fml::AutoResetWaitableEvent wait_idle_entered;
  fml::ManualResetWaitableEvent release_wait_idle;
  std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetDeviceWaitIdleCallback([&](VkDevice device) {
            if (block_wait_idle.exchange(false)) {
              wait_idle_entered.Signal();
              release_wait_idle.Wait();
            }
            return VK_SUCCESS;
          })
          .SetQueueSubmitCallback([&](VkQueue queue, uint32_t submit_count,
                                      const VkSubmitInfo* submits,
                                      VkFence fence) {
            submitted = true;
            return VK_SUCCESS;
          })
          .Build();
  ASSERT_TRUE(context && context->IsValid());
  submitted = false;
  block_wait_idle = true;

  std::thread waiter(
      [&] { [[maybe_unused]] auto result = context->WaitIdle(); });
  wait_idle_entered.Wait();
  std::thread submitter([&] {
    [[maybe_unused]] auto result =
        context->GetGraphicsQueue()->Submit(vk::Fence{});
  });

  // The submission must not reach the driver while vkDeviceWaitIdle is in
  // progress. This can only fail (never flake) if the exclusion is missing.
  std::this_thread::sleep_for(std::chrono::milliseconds(50));
  EXPECT_FALSE(submitted);

  release_wait_idle.Signal();
  waiter.join();
  submitter.join();
  EXPECT_TRUE(submitted);
}

TEST(ContextVKTest, IdleWaiterWaitsForQueueSubmit) {
  std::atomic_bool block_submit = false;
  std::atomic_bool wait_idle_called = false;
  fml::AutoResetWaitableEvent submit_entered;
  fml::ManualResetWaitableEvent release_submit;
  std::shared_ptr<ContextVK> context =
      MockVulkanContextBuilder()
          .SetDeviceWaitIdleCallback([&](VkDevice device) {
            wait_idle_called = true;
            return VK_SUCCESS;
          })
          .SetQueueSubmitCallback([&](VkQueue queue, uint32_t submit_count,
                                      const VkSubmitInfo* submits,
                                      VkFence fence) {
            if (block_submit.exchange(false)) {
              submit_entered.Signal();
              release_submit.Wait();
            }
            return VK_SUCCESS;
          })
          .Build();
  ASSERT_TRUE(context && context->IsValid());
  block_submit = true;

  std::thread submitter([&] {
    [[maybe_unused]] auto result =
        context->GetGraphicsQueue()->Submit(vk::Fence{});
  });
  submit_entered.Wait();
  wait_idle_called = false;
  std::thread waiter([&] { context->GetIdleWaiter()->WaitIdle(); });

  // vkDeviceWaitIdle must not reach the driver while a submission is in
  // progress. This can only fail (never flake) if the exclusion is missing.
  std::this_thread::sleep_for(std::chrono::milliseconds(50));
  EXPECT_FALSE(wait_idle_called);

  release_submit.Signal();
  submitter.join();
  waiter.join();
  EXPECT_TRUE(wait_idle_called);
}

}  // namespace testing
}  // namespace impeller
