// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_TEST_MOCK_VULKAN_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_TEST_MOCK_VULKAN_H_

#include <functional>
#include <memory>
#include <string>
#include <type_traits>
#include <vector>

#include "impeller/base/thread.h"
#include "impeller/renderer/backend/vulkan/context_vk.h"
#include "vulkan/vulkan_core.h"
#include "vulkan/vulkan_enums.hpp"

namespace impeller {
namespace testing {

/// A replacement implementation of `vkGetPipelineCacheData`.
using GetPipelineCacheDataCallback =
    std::function<std::remove_pointer_t<PFN_vkGetPipelineCacheData>>;

/// A replacement implementation of `vkDeviceWaitIdle`.
using DeviceWaitIdleCallback =
    std::function<std::remove_pointer_t<PFN_vkDeviceWaitIdle>>;

/// A replacement implementation of `vkQueueSubmit`.
using QueueSubmitCallback =
    std::function<std::remove_pointer_t<PFN_vkQueueSubmit>>;

/// A replacement implementation of `vkGetSemaphoreFdKHR`.
using GetSemaphoreFdCallback =
    std::function<std::remove_pointer_t<PFN_vkGetSemaphoreFdKHR>>;

/// A replacement implementation of `vkImportSemaphoreFdKHR`.
using ImportSemaphoreFdCallback =
    std::function<std::remove_pointer_t<PFN_vkImportSemaphoreFdKHR>>;

std::shared_ptr<std::vector<std::string>> GetMockVulkanFunctions(
    VkDevice device);

// A test-controlled version of |vk::Fence|.
class MockFence final {
 public:
  MockFence() = default;

  // Returns the result that was set in the constructor or |SetStatus|.
  VkResult GetStatus() { return static_cast<VkResult>(result_.load()); }

  // Sets the result that will be returned by `GetFenceStatus`.
  void SetStatus(vk::Result result) { result_ = result; }

  // Sets the result that will be returned by `GetFenceStatus`.
  static void SetStatus(vk::UniqueFence& fence, vk::Result result) {
    // Cast the fence to a MockFence and set the result.
    VkFence raw_fence = fence.get();
    MockFence* mock_fence = reinterpret_cast<MockFence*>(raw_fence);
    mock_fence->SetStatus(result);
  }

  // Gets a raw pointer to manipulate the fence after it's been moved.
  static MockFence* GetRawPointer(vk::UniqueFence& fence) {
    // Cast the fence to a MockFence and get the result.
    VkFence raw_fence = fence.get();
    MockFence* mock_fence = reinterpret_cast<MockFence*>(raw_fence);
    return mock_fence;
  }

 private:
  std::atomic<vk::Result> result_ = vk::Result::eSuccess;

  MockFence(const MockFence&) = delete;

  MockFence& operator=(const MockFence&) = delete;
};

class MockVulkanContextBuilder {
 public:
  MockVulkanContextBuilder();

  //------------------------------------------------------------------------------
  /// @brief      Initialize a mocked Vulkan instance and select a physical
  ///             device without creating the logical device or full context.
  ///
  /// @return     A `ContextVK::DeviceSelection` if a physical device can be
  ///             selected.
  ///
  absl::StatusOr<ContextVK::DeviceSelection> SelectDevice();

  //------------------------------------------------------------------------------
  /// @brief      Create a Vulkan context with Vulkan functions mocked. The
  ///             caller is given a chance to tinker on the settings right
  ///             before a context is created.
  ///
  /// @return     A context if one can be created.
  ///
  std::shared_ptr<ContextVK> Build();

  /// A callback that allows the modification of the ContextVK::Settings before
  /// the context is made.
  MockVulkanContextBuilder& SetSettingsCallback(
      const std::function<void(ContextVK::Settings&)>& settings_callback) {
    settings_callback_ = settings_callback;
    return *this;
  }

  MockVulkanContextBuilder& SetInstanceExtensions(
      const std::vector<std::string>& instance_extensions) {
    instance_extensions_ = instance_extensions;
    return *this;
  }

  MockVulkanContextBuilder& SetInstanceLayers(
      const std::vector<std::string>& instance_layers) {
    instance_layers_ = instance_layers;
    return *this;
  }

  MockVulkanContextBuilder& SetDeviceExtensions(
      const std::vector<std::string>& device_extensions) {
    device_extensions_ = device_extensions;
    return *this;
  }

  /// Set the behavior of vkGetPhysicalDeviceFormatProperties, which needs to
  /// respond differently for different formats.
  MockVulkanContextBuilder& SetPhysicalDeviceFormatPropertiesCallback(
      std::function<void(VkPhysicalDevice physicalDevice,
                         VkFormat format,
                         VkFormatProperties* pFormatProperties)>
          format_properties_callback) {
    format_properties_callback_ = std::move(format_properties_callback);
    return *this;
  }

  MockVulkanContextBuilder& SetPhysicalPropertiesCallback(
      std::function<void(VkPhysicalDevice device,
                         VkPhysicalDeviceProperties* physicalProperties)>
          physical_properties_callback) {
    physical_properties_callback_ = std::move(physical_properties_callback);
    return *this;
  }

  MockVulkanContextBuilder SetEmbedderData(
      const ContextVK::EmbedderData& embedder_data) {
    embedder_data_ = embedder_data;
    return *this;
  }

  MockVulkanContextBuilder SetAcquireNextImageCallback(
      std::function<std::remove_pointer_t<PFN_vkAcquireNextImageKHR>>
          acquire_next_image_callback) {
    acquire_next_image_callback_ = std::move(acquire_next_image_callback);
    return *this;
  }

  MockVulkanContextBuilder SetWaitForFencesCallback(
      std::function<std::remove_pointer_t<PFN_vkWaitForFences>>
          wait_for_fences_callback) {
    wait_for_fences_callback_ = std::move(wait_for_fences_callback);
    return *this;
  }

  /// Sets the callback that implements `vkGetPipelineCacheData` for devices
  /// created by this builder. It is called on whichever thread persists the
  /// pipeline cache, which is usually a worker thread.
  MockVulkanContextBuilder& SetGetPipelineCacheDataCallback(
      GetPipelineCacheDataCallback get_pipeline_cache_data_callback) {
    get_pipeline_cache_data_callback_ =
        std::move(get_pipeline_cache_data_callback);
    return *this;
  }

  /// Sets the callback that implements `vkDeviceWaitIdle` for devices created
  /// by this builder. It is called on whichever thread waits on the device.
  MockVulkanContextBuilder& SetDeviceWaitIdleCallback(
      DeviceWaitIdleCallback device_wait_idle_callback) {
    device_wait_idle_callback_ = std::move(device_wait_idle_callback);
    return *this;
  }

  /// Sets the callback that implements `vkQueueSubmit` for queues of devices
  /// created by this builder. It is called on whichever thread submits.
  MockVulkanContextBuilder& SetQueueSubmitCallback(
      QueueSubmitCallback queue_submit_callback) {
    queue_submit_callback_ = std::move(queue_submit_callback);
    return *this;
  }

  /// Sets the callback that implements `vkGetSemaphoreFdKHR`. It is only
  /// called for exports on the thread that built the context.
  MockVulkanContextBuilder& SetGetSemaphoreFdCallback(
      GetSemaphoreFdCallback get_semaphore_fd_callback) {
    get_semaphore_fd_callback_ = std::move(get_semaphore_fd_callback);
    return *this;
  }

  /// Sets the callback that implements `vkImportSemaphoreFdKHR`. It is only
  /// called for imports on the thread that built the context.
  MockVulkanContextBuilder& SetImportSemaphoreFdCallback(
      ImportSemaphoreFdCallback import_semaphore_fd_callback) {
    import_semaphore_fd_callback_ = std::move(import_semaphore_fd_callback);
    return *this;
  }

  /// Make the next `count` calls to vkCreateImage for a fixed-rate-compressed
  /// image (one carrying a VkImageCompressionControlEXT in its pNext chain)
  /// fail with VK_ERROR_COMPRESSION_EXHAUSTED_EXT. Also advertises the
  /// VK_EXT_image_compression_control feature/format support so the
  /// fixed-rate-compression path is exercised.
  MockVulkanContextBuilder& SetCompressionExhaustedCreateImageFailures(
      int count) {
    compression_exhausted_create_image_failures_ = count;
    return *this;
  }

 private:
  ContextVK::Settings PrepareSettings();

  std::function<void(ContextVK::Settings&)> settings_callback_;
  std::vector<std::string> instance_extensions_;
  std::vector<std::string> instance_layers_;
  std::vector<std::string> device_extensions_;
  std::optional<ContextVK::EmbedderData> embedder_data_;
  std::function<void(VkPhysicalDevice physicalDevice,
                     VkFormat format,
                     VkFormatProperties* pFormatProperties)>
      format_properties_callback_;
  std::function<void(VkPhysicalDevice device,
                     VkPhysicalDeviceProperties* physicalProperties)>
      physical_properties_callback_;
  std::function<std::remove_pointer_t<PFN_vkAcquireNextImageKHR>>
      acquire_next_image_callback_;
  std::function<std::remove_pointer_t<PFN_vkWaitForFences>>
      wait_for_fences_callback_;
  GetPipelineCacheDataCallback get_pipeline_cache_data_callback_;
  DeviceWaitIdleCallback device_wait_idle_callback_;
  QueueSubmitCallback queue_submit_callback_;
  GetSemaphoreFdCallback get_semaphore_fd_callback_;
  ImportSemaphoreFdCallback import_semaphore_fd_callback_;
  int compression_exhausted_create_image_failures_ = 0;
};

/// @brief Override the image size returned by all swapchain images.
void SetSwapchainImageSize(ISize size);

std::vector<VkImageMemoryBarrier>& GetImageMemoryBarriers(
    VkCommandBuffer buffer);

/// @brief Returns the viewports passed to `vkCmdSetViewport` calls on the
///        given command buffer, in call order.
const std::vector<VkViewport>& GetRecordedViewports(VkCommandBuffer buffer);

/// @brief Returns the pipeline stages passed to `vkCmdWriteTimestamp` calls on
///        the given command buffer, in call order.
const std::vector<VkPipelineStageFlagBits>& GetRecordedTimestamps(
    VkCommandBuffer buffer);

/// @brief Returns the source stages passed to `vkCmdPipelineBarrier` calls on
///        the given command buffer, in call order.
const std::vector<VkPipelineStageFlags>& GetRecordedBarrierSrcStages(
    VkCommandBuffer buffer);

/// @brief Returns the `queryCount` values passed to `vkGetQueryPoolResults`
///        calls on the given device, in call order.
std::vector<uint32_t> GetQueryPoolResultCounts(VkDevice device);

}  // namespace testing
}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_TEST_MOCK_VULKAN_H_
