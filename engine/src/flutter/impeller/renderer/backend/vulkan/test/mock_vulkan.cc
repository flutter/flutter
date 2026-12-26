// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/test/mock_vulkan.h"

#include <atomic>
#include <cstdint>
#include <cstring>
#include <utility>
#include <vector>

#include "flutter/fml/logging.h"
#include "impeller/base/thread_safety.h"
#include "impeller/renderer/backend/vulkan/vk.h"  // IWYU pragma: keep.
#include "third_party/swiftshader/include/vulkan/vulkan_core.h"
#include "vulkan/vulkan.hpp"

namespace impeller {
namespace testing {

namespace {

class MockDevice;

struct MockCommandBuffer {
  explicit MockCommandBuffer(
      MockDevice& device,
      std::shared_ptr<std::vector<std::string>> called_functions)
      : device_(device), called_functions_(std::move(called_functions)) {}
  MockDevice& device_;
  std::shared_ptr<std::vector<std::string>> called_functions_;
  std::vector<VkImageMemoryBarrier> image_memory_barriers_;
  std::vector<VkViewport> recorded_viewports_;
  std::vector<VkPipelineStageFlagBits> recorded_timestamps_;
  std::vector<VkPipelineStageFlags> recorded_barrier_src_stages_;
};

class MockQueue {
 public:
  explicit MockQueue(MockDevice& device) : device_(device) {}

  MockDevice& device() const { return device_; }

 private:
  // The MockDevice owns the MockQueues, and each MockQueue holds a reference
  // to its parent device.
  MockDevice& device_;
};

struct MockQueryPool {
  explicit MockQueryPool(uint32_t count) : timestamps(count, 0u) {}
  Mutex mutex;
  std::vector<uint64_t> timestamps IPLR_GUARDED_BY(mutex);
};

struct MockCommandPool {};

struct MockDescriptorPool {};

struct MockSurfaceKHR {};

struct MockImage {};

struct MockSwapchainKHR {
  std::array<MockImage, 3> images{};
  size_t current_image = 0;
};

struct MockSemaphore {};

static ISize currentImageSize = ISize{1, 1};

class MockPhysicalDevice {
 public:
  std::weak_ptr<MockDevice>* CreateDevice();
  void DestroyDevice(const std::weak_ptr<MockDevice>& device);

 private:
  std::vector<std::shared_ptr<MockDevice>> devices_;
  std::vector<std::unique_ptr<std::weak_ptr<MockDevice>>> weak_devices_;
};

class MockInstance {
 public:
  MockPhysicalDevice& physical_device() { return physical_device_; }

 private:
  MockPhysicalDevice physical_device_;
};

class MockDevice final {
 public:
  explicit MockDevice(MockPhysicalDevice& physical_device)
      : physical_device_(physical_device),
        called_functions_(new std::vector<std::string>()),
        queue_(*this) {}

  MockPhysicalDevice& physical_device() { return physical_device_; }

  /// Sets the callback that `vkGetPipelineCacheData` calls for this device in
  /// place of its default implementation. Set from the
  /// `MockVulkanContextBuilder` when the device is created.
  void SetGetPipelineCacheDataCallback(GetPipelineCacheDataCallback callback) {
    get_pipeline_cache_data_callback_ = std::move(callback);
  }

  const GetPipelineCacheDataCallback& get_pipeline_cache_data_callback() const {
    return get_pipeline_cache_data_callback_;
  }

  /// Sets the callbacks that `vkDeviceWaitIdle` and `vkQueueSubmit` call for
  /// this device after recording the call. Set from the
  /// `MockVulkanContextBuilder` when the device is created.
  void SetDeviceWaitIdleCallback(DeviceWaitIdleCallback callback) {
    device_wait_idle_callback_ = std::move(callback);
  }

  const DeviceWaitIdleCallback& GetDeviceWaitIdleCallback() const {
    return device_wait_idle_callback_;
  }

  void SetQueueSubmitCallback(QueueSubmitCallback callback) {
    queue_submit_callback_ = std::move(callback);
  }

  const QueueSubmitCallback& GetQueueSubmitCallback() const {
    return queue_submit_callback_;
  }

  using WaitForFencesCallback =
      std::function<std::remove_pointer_t<PFN_vkWaitForFences>>;

  void SetWaitForFencesCallback(WaitForFencesCallback callback) {
    wait_for_fences_callback_ = std::move(callback);
  }

  const WaitForFencesCallback& GetWaitForFencesCallback() const {
    return wait_for_fences_callback_;
  }

  // Get the MockDevice wrapped by a VkDevice handle and check that the
  // VkDevice has not been destroyed.
  static MockDevice* Unwrap(VkDevice vk_device) {
    std::weak_ptr<MockDevice>* weak_device =
        reinterpret_cast<std::weak_ptr<MockDevice>*>(vk_device);
    std::shared_ptr strong_device = weak_device->lock();
    FML_CHECK(strong_device);
    return strong_device.get();
  }

  MockCommandBuffer* NewCommandBuffer() {
    auto buffer = std::make_unique<MockCommandBuffer>(*this, called_functions_);
    MockCommandBuffer* result = buffer.get();
    Lock lock(command_buffers_mutex_);
    command_buffers_.emplace_back(std::move(buffer));
    return result;
  }

  MockCommandPool* NewCommandPool() {
    auto pool = std::make_unique<MockCommandPool>();
    MockCommandPool* result = pool.get();
    Lock lock(commmand_pools_mutex_);
    command_pools_.emplace_back(std::move(pool));
    return result;
  }

  void DeleteCommandPool(MockCommandPool* pool) {
    Lock lock(commmand_pools_mutex_);
    auto it = std::find_if(command_pools_.begin(), command_pools_.end(),
                           [pool](const std::unique_ptr<MockCommandPool>& p) {
                             return p.get() == pool;
                           });
    if (it != command_pools_.end()) {
      command_pools_.erase(it);
    }
  }

  const std::shared_ptr<std::vector<std::string>>& GetCalledFunctions() {
    return called_functions_;
  }

  void AddCalledFunction(const std::string& function) {
    Lock lock(called_functions_mutex_);
    called_functions_->push_back(function);
  }

  void AddQueryPoolResultCount(uint32_t query_count) {
    Lock lock(called_functions_mutex_);
    query_pool_result_counts_.push_back(query_count);
  }

  std::vector<uint32_t> GetQueryPoolResultCounts() {
    Lock lock(called_functions_mutex_);
    return query_pool_result_counts_;
  }

  uint64_t NextMockTimestamp() {
    return next_mock_timestamp_.fetch_add(1000000u);
  }

  MockQueue& GetQueue() { return queue_; }

 private:
  MockDevice(const MockDevice&) = delete;

  MockDevice& operator=(const MockDevice&) = delete;

  MockPhysicalDevice& physical_device_;

  Mutex called_functions_mutex_;
  std::shared_ptr<std::vector<std::string>> called_functions_
      IPLR_GUARDED_BY(called_functions_mutex_);
  std::vector<uint32_t> query_pool_result_counts_
      IPLR_GUARDED_BY(called_functions_mutex_);

  Mutex command_buffers_mutex_;
  std::vector<std::unique_ptr<MockCommandBuffer>> command_buffers_
      IPLR_GUARDED_BY(command_buffers_mutex_);

  Mutex commmand_pools_mutex_;
  std::vector<std::unique_ptr<MockCommandPool>> command_pools_
      IPLR_GUARDED_BY(commmand_pools_mutex_);

  MockQueue queue_;
  std::atomic<uint64_t> next_mock_timestamp_{1000000u};
  GetPipelineCacheDataCallback get_pipeline_cache_data_callback_;
  DeviceWaitIdleCallback device_wait_idle_callback_;
  QueueSubmitCallback queue_submit_callback_;
  WaitForFencesCallback wait_for_fences_callback_;
};

std::weak_ptr<MockDevice>* MockPhysicalDevice::CreateDevice() {
  auto strong_device = std::make_shared<MockDevice>(*this);
  devices_.push_back(strong_device);
  weak_devices_.push_back(
      std::make_unique<std::weak_ptr<MockDevice>>(strong_device));
  return weak_devices_.back().get();
}

void MockPhysicalDevice::DestroyDevice(
    const std::weak_ptr<MockDevice>& device) {
  std::shared_ptr<MockDevice> strong_device = device.lock();
  FML_CHECK(strong_device);

  // Remove the strong reference to the device from the devices_ list but keep
  // the weak pointer in weak_devices_ that is wrapped by the VkDevice handle.
  // This allows MockDevice::Unwrap to safely detect that the VkDevice
  // references a device that has been destroyed.
  std::erase(devices_, strong_device);
}

struct MockVulkanState {
  std::vector<std::string> instance_extensions;
  std::vector<std::string> instance_layers;
  std::vector<std::string> device_extensions;
  std::function<void(VkPhysicalDevice physicalDevice,
                     VkFormat format,
                     VkFormatProperties* pFormatProperties)>
      format_properties_callback;
  std::function<void(VkPhysicalDevice physicalDevice,
                     VkPhysicalDeviceProperties* pProperties)>
      physical_device_properties_callback;
  std::function<std::remove_pointer_t<PFN_vkWaitForFences>>
      wait_for_fences_callback;
  std::function<std::remove_pointer_t<PFN_vkAcquireNextImageKHR>>
      acquire_next_image_callback;
  GetPipelineCacheDataCallback get_pipeline_cache_data_callback;
  DeviceWaitIdleCallback device_wait_idle_callback;
  QueueSubmitCallback queue_submit_callback;
  GetSemaphoreFdCallback get_semaphore_fd_callback;
  ImportSemaphoreFdCallback import_semaphore_fd_callback;
  // When > 0, the next vkCreateImage for a fixed-rate-compressed image returns
  // VK_ERROR_COMPRESSION_EXHAUSTED_EXT and decrements (models PowerVR).
  int compression_exhausted_create_image_failures = 0;
};

class MockVulkanStatePtr {
 public:
  MockVulkanStatePtr() = default;

  ~MockVulkanStatePtr() {
    FML_CHECK(ptr_ == nullptr)
        << "MockVulkanState was not null upon thread exit. Leak detected!";
  }

  void reset(MockVulkanState* ptr = nullptr) {
    if (ptr_) {
      delete ptr_;
    }
    ptr_ = ptr;
  }

  MockVulkanStatePtr(const MockVulkanStatePtr&) = delete;
  MockVulkanStatePtr& operator=(const MockVulkanStatePtr&) = delete;
  MockVulkanState* get() const { return ptr_; }
  MockVulkanState& operator*() const { return *ptr_; }
  MockVulkanState* operator->() const { return ptr_; }
  explicit operator bool() const { return ptr_ != nullptr; }

 private:
  MockVulkanState* ptr_ = nullptr;
};

static thread_local MockVulkanStatePtr g_mock_vulkan_state;

static MockVulkanState& GetMockVulkanState() {
  FML_CHECK(g_mock_vulkan_state) << "MockVulkanState must be initialized.";
  return *g_mock_vulkan_state;
}

void noop() {}

VkResult vkEnumerateInstanceExtensionProperties(
    const char* pLayerName,
    uint32_t* pPropertyCount,
    VkExtensionProperties* pProperties) {
  if (!pProperties) {
    *pPropertyCount = GetMockVulkanState().instance_extensions.size();
    return VK_SUCCESS;
  } else {
    uint32_t count = 0;
    VkResult result = VK_SUCCESS;
    for (const std::string& ext : GetMockVulkanState().instance_extensions) {
      if (count >= *pPropertyCount) {
        result = VK_INCOMPLETE;
        break;
      }
      snprintf(pProperties[count].extensionName,
               sizeof(pProperties[count].extensionName), "%s", ext.c_str());
      pProperties[count].specVersion = 0;
      count++;
    }
    *pPropertyCount = count;
    return result;
  }
}

VkResult vkEnumerateInstanceLayerProperties(uint32_t* pPropertyCount,
                                            VkLayerProperties* pProperties) {
  if (!pProperties) {
    *pPropertyCount = GetMockVulkanState().instance_layers.size();
    return VK_SUCCESS;
  } else {
    uint32_t count = 0;
    VkResult result = VK_SUCCESS;
    for (const std::string& ext : GetMockVulkanState().instance_layers) {
      if (count >= *pPropertyCount) {
        result = VK_INCOMPLETE;
        break;
      }
      snprintf(pProperties[count].layerName,
               sizeof(pProperties[count].layerName), "%s", ext.c_str());
      pProperties[count].specVersion = 0;
      count++;
    }
    *pPropertyCount = count;
    return result;
  }
}

VkResult vkEnumeratePhysicalDevices(VkInstance instance,
                                    uint32_t* pPhysicalDeviceCount,
                                    VkPhysicalDevice* pPhysicalDevices) {
  if (!pPhysicalDevices) {
    *pPhysicalDeviceCount = 1;
  } else {
    MockInstance* mock_instance = reinterpret_cast<MockInstance*>(instance);
    pPhysicalDevices[0] =
        reinterpret_cast<VkPhysicalDevice>(&mock_instance->physical_device());
  }
  return VK_SUCCESS;
}

void vkGetPhysicalDeviceFormatProperties(
    VkPhysicalDevice physicalDevice,
    VkFormat format,
    VkFormatProperties* pFormatProperties) {
  if (GetMockVulkanState().format_properties_callback) {
    GetMockVulkanState().format_properties_callback(physicalDevice, format,
                                                    pFormatProperties);
  }
}

void vkGetPhysicalDeviceProperties(VkPhysicalDevice physicalDevice,
                                   VkPhysicalDeviceProperties* pProperties) {
  pProperties->limits.framebufferColorSampleCounts =
      static_cast<VkSampleCountFlags>(VK_SAMPLE_COUNT_1_BIT |
                                      VK_SAMPLE_COUNT_4_BIT);
  pProperties->limits.maxImageDimension2D = 4096;
  pProperties->limits.timestampPeriod = 1;
  if (GetMockVulkanState().physical_device_properties_callback) {
    GetMockVulkanState().physical_device_properties_callback(physicalDevice,
                                                             pProperties);
  }
}

void vkGetPhysicalDeviceFeatures2(VkPhysicalDevice physicalDevice,
                                  VkPhysicalDeviceFeatures2* pFeatures) {
  // Advertise the core block-compressed texture features so tests can exercise
  // the GetEnabledDeviceFeatures -> SetPhysicalDevice plumbing that gates
  // CapabilitiesVK::SupportsTextureCompression. Without this the mock reports
  // these core Vulkan 1.0 features as VK_FALSE and the capability is always
  // false regardless of the enable path.
  pFeatures->features.textureCompressionETC2 = VK_TRUE;
  pFeatures->features.textureCompressionASTC_LDR = VK_TRUE;
  pFeatures->features.textureCompressionBC = VK_TRUE;

  // Advertise the features the mock supports by walking the pNext chain.
  auto* next = reinterpret_cast<VkBaseOutStructure*>(pFeatures->pNext);
  while (next != nullptr) {
    if (next->sType ==
        VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_COMPRESSION_CONTROL_FEATURES_EXT) {
      reinterpret_cast<VkPhysicalDeviceImageCompressionControlFeaturesEXT*>(
          next)
          ->imageCompressionControl = VK_TRUE;
    }
    next = next->pNext;
  }
}

VkResult vkGetPhysicalDeviceImageFormatProperties2(
    VkPhysicalDevice physicalDevice,
    const VkPhysicalDeviceImageFormatInfo2* pImageFormatInfo,
    VkImageFormatProperties2* pImageFormatProperties) {
  // Report fixed-rate compression support when it is queried (i.e. the input
  // carries a VkImageCompressionControlEXT and the output a
  // VkImageCompressionPropertiesEXT).
  bool compression_requested = false;
  const auto* in =
      reinterpret_cast<const VkBaseInStructure*>(pImageFormatInfo->pNext);
  while (in != nullptr) {
    if (in->sType == VK_STRUCTURE_TYPE_IMAGE_COMPRESSION_CONTROL_EXT) {
      compression_requested = true;
    }
    in = in->pNext;
  }
  auto* out =
      reinterpret_cast<VkBaseOutStructure*>(pImageFormatProperties->pNext);
  while (compression_requested && out != nullptr) {
    if (out->sType == VK_STRUCTURE_TYPE_IMAGE_COMPRESSION_PROPERTIES_EXT) {
      auto* props = reinterpret_cast<VkImageCompressionPropertiesEXT*>(out);
      props->imageCompressionFlags =
          VK_IMAGE_COMPRESSION_FIXED_RATE_EXPLICIT_EXT;
      props->imageCompressionFixedRateFlags =
          VK_IMAGE_COMPRESSION_FIXED_RATE_4BPC_BIT_EXT;
    }
    out = out->pNext;
  }
  return VK_SUCCESS;
}

void vkGetPhysicalDeviceQueueFamilyProperties(
    VkPhysicalDevice physicalDevice,
    uint32_t* pQueueFamilyPropertyCount,
    VkQueueFamilyProperties* pQueueFamilyProperties) {
  if (!pQueueFamilyProperties) {
    *pQueueFamilyPropertyCount = 1;
  } else {
    pQueueFamilyProperties[0].queueCount = 3;
    pQueueFamilyProperties[0].queueFlags = static_cast<VkQueueFlags>(
        VK_QUEUE_TRANSFER_BIT | VK_QUEUE_COMPUTE_BIT | VK_QUEUE_GRAPHICS_BIT);
  }
}

VkResult vkEnumerateDeviceExtensionProperties(
    VkPhysicalDevice physicalDevice,
    const char* pLayerName,
    uint32_t* pPropertyCount,
    VkExtensionProperties* pProperties) {
  if (!pProperties) {
    *pPropertyCount = GetMockVulkanState().device_extensions.size();
    return VK_SUCCESS;
  } else {
    uint32_t count = 0;
    VkResult result = VK_SUCCESS;
    for (const std::string& ext : GetMockVulkanState().device_extensions) {
      if (count >= *pPropertyCount) {
        result = VK_INCOMPLETE;
        break;
      }
      snprintf(pProperties[count].extensionName,
               sizeof(pProperties[count].extensionName), "%s", ext.c_str());
      pProperties[count].specVersion = 0;
      count++;
    }
    *pPropertyCount = count;
    return result;
  }
}

VkResult vkCreateDevice(VkPhysicalDevice physicalDevice,
                        const VkDeviceCreateInfo* pCreateInfo,
                        const VkAllocationCallbacks* pAllocator,
                        VkDevice* pDevice) {
  MockPhysicalDevice* mock_physical_device =
      reinterpret_cast<MockPhysicalDevice*>(physicalDevice);
  *pDevice = reinterpret_cast<VkDevice>(mock_physical_device->CreateDevice());
  // The mock state is thread-local, but vkGetPipelineCacheData is usually
  // called on a worker thread, so store the callback on the device. The same
  // applies to vkDeviceWaitIdle and vkQueueSubmit.
  if (g_mock_vulkan_state) {
    MockDevice* mock_device = MockDevice::Unwrap(*pDevice);
    mock_device->SetGetPipelineCacheDataCallback(
        GetMockVulkanState().get_pipeline_cache_data_callback);
    mock_device->SetDeviceWaitIdleCallback(
        GetMockVulkanState().device_wait_idle_callback);
    mock_device->SetQueueSubmitCallback(
        GetMockVulkanState().queue_submit_callback);
    mock_device->SetWaitForFencesCallback(
        GetMockVulkanState().wait_for_fences_callback);
  }
  return VK_SUCCESS;
}

VkResult vkCreateInstance(const VkInstanceCreateInfo* pCreateInfo,
                          const VkAllocationCallbacks* pAllocator,
                          VkInstance* pInstance) {
  *pInstance = reinterpret_cast<VkInstance>(new MockInstance());
  return VK_SUCCESS;
}

void vkGetPhysicalDeviceMemoryProperties(
    VkPhysicalDevice physicalDevice,
    VkPhysicalDeviceMemoryProperties* pMemoryProperties) {
  pMemoryProperties->memoryTypeCount = 2;
  pMemoryProperties->memoryHeapCount = 2;
  pMemoryProperties->memoryTypes[0].heapIndex = 0;
  pMemoryProperties->memoryTypes[0].propertyFlags =
      VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT |
      VK_MEMORY_PROPERTY_HOST_COHERENT_BIT |
      VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT;
  pMemoryProperties->memoryTypes[1].heapIndex = 1;
  pMemoryProperties->memoryTypes[1].propertyFlags =
      VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;
  pMemoryProperties->memoryHeaps[0].size = 1024 * 1024 * 1024;
  pMemoryProperties->memoryHeaps[0].flags = VK_MEMORY_HEAP_DEVICE_LOCAL_BIT;
  pMemoryProperties->memoryHeaps[1].size = 1024 * 1024 * 1024;
  pMemoryProperties->memoryHeaps[1].flags = VK_MEMORY_HEAP_DEVICE_LOCAL_BIT;
}

VkResult vkCreatePipelineCache(VkDevice device,
                               const VkPipelineCacheCreateInfo* pCreateInfo,
                               const VkAllocationCallbacks* pAllocator,
                               VkPipelineCache* pPipelineCache) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkCreatePipelineCache");
  *pPipelineCache = reinterpret_cast<VkPipelineCache>(0xb000dead);
  return VK_SUCCESS;
}

VkResult vkCreateCommandPool(VkDevice device,
                             const VkCommandPoolCreateInfo* pCreateInfo,
                             const VkAllocationCallbacks* pAllocator,
                             VkCommandPool* pCommandPool) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkCreateCommandPool");
  *pCommandPool =
      reinterpret_cast<VkCommandPool>(mock_device->NewCommandPool());
  return VK_SUCCESS;
}

VkResult vkResetCommandPool(VkDevice device,
                            VkCommandPool commandPool,
                            VkCommandPoolResetFlags flags) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  if (flags & VK_COMMAND_POOL_RESET_RELEASE_RESOURCES_BIT) {
    mock_device->AddCalledFunction("vkResetCommandPoolReleaseResources");
  } else {
    mock_device->AddCalledFunction("vkResetCommandPool");
  }
  return VK_SUCCESS;
}

VkResult vkAllocateCommandBuffers(
    VkDevice device,
    const VkCommandBufferAllocateInfo* pAllocateInfo,
    VkCommandBuffer* pCommandBuffers) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkAllocateCommandBuffers");
  *pCommandBuffers =
      reinterpret_cast<VkCommandBuffer>(mock_device->NewCommandBuffer());
  return VK_SUCCESS;
}

VkResult vkBeginCommandBuffer(VkCommandBuffer commandBuffer,
                              const VkCommandBufferBeginInfo* pBeginInfo) {
  return VK_SUCCESS;
}

VkResult vkCreateImage(VkDevice device,
                       const VkImageCreateInfo* pCreateInfo,
                       const VkAllocationCallbacks* pAllocator,
                       VkImage* pImage) {
  MockDevice::Unwrap(device)->AddCalledFunction("vkCreateImage");
  // Simulate VK_ERROR_COMPRESSION_EXHAUSTED_EXT for fixed-rate-compressed image
  // creates (the spec only returns this error for compression requests).
  if (g_mock_vulkan_state &&
      g_mock_vulkan_state->compression_exhausted_create_image_failures > 0) {
    const auto* next =
        reinterpret_cast<const VkBaseInStructure*>(pCreateInfo->pNext);
    while (next != nullptr) {
      if (next->sType == VK_STRUCTURE_TYPE_IMAGE_COMPRESSION_CONTROL_EXT) {
        g_mock_vulkan_state->compression_exhausted_create_image_failures--;
        return VK_ERROR_COMPRESSION_EXHAUSTED_EXT;
      }
      next = next->pNext;
    }
  }
  *pImage = reinterpret_cast<VkImage>(0xD0D0CACA);
  return VK_SUCCESS;
}

void vkDestroyImage(VkDevice device,
                    VkImage image,
                    const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyImage");
}

void vkGetImageMemoryRequirements2KHR(
    VkDevice device,
    const VkImageMemoryRequirementsInfo2* pInfo,
    VkMemoryRequirements2* pMemoryRequirements) {
  pMemoryRequirements->memoryRequirements.size = 1024;
  pMemoryRequirements->memoryRequirements.memoryTypeBits = 1;
}

VkResult vkAllocateMemory(VkDevice device,
                          const VkMemoryAllocateInfo* pAllocateInfo,
                          const VkAllocationCallbacks* pAllocator,
                          VkDeviceMemory* pMemory) {
  *pMemory = reinterpret_cast<VkDeviceMemory>(0xCAFEB0BA);
  return VK_SUCCESS;
}

VkResult vkMapMemory(VkDevice device,
                     VkDeviceMemory memory,
                     VkDeviceSize offset,
                     VkDeviceSize size,
                     VkMemoryMapFlags flags,
                     void** ppData) {
  alignas(16) static uint8_t mapped_memory[65536];
  *ppData = mapped_memory;
  return VK_SUCCESS;
}

void vkUnmapMemory(VkDevice device, VkDeviceMemory memory) {}

VkResult vkBindImageMemory(VkDevice device,
                           VkImage image,
                           VkDeviceMemory memory,
                           VkDeviceSize memoryOffset) {
  return VK_SUCCESS;
}

VkResult vkCreateImageView(VkDevice device,
                           const VkImageViewCreateInfo* pCreateInfo,
                           const VkAllocationCallbacks* pAllocator,
                           VkImageView* pView) {
  // Handles are distinct so tests can tell two views of the same image apart.
  static std::atomic_uint64_t next_handle = 0xFEE1DEAD;
  *pView = reinterpret_cast<VkImageView>(next_handle.fetch_add(1));
  return VK_SUCCESS;
}

void vkDestroyImageView(VkDevice device,
                        VkImageView imageView,
                        const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyImageView");
}

VkResult vkCreateBuffer(VkDevice device,
                        const VkBufferCreateInfo* pCreateInfo,
                        const VkAllocationCallbacks* pAllocator,
                        VkBuffer* pBuffer) {
  *pBuffer = reinterpret_cast<VkBuffer>(0xDEADDEAD);
  return VK_SUCCESS;
}

void vkDestroyBuffer(VkDevice device,
                     VkBuffer buffer,
                     const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyBuffer");
}

void vkGetBufferMemoryRequirements2KHR(
    VkDevice device,
    const VkBufferMemoryRequirementsInfo2* pInfo,
    VkMemoryRequirements2* pMemoryRequirements) {
  pMemoryRequirements->memoryRequirements.size = 1024;
  pMemoryRequirements->memoryRequirements.memoryTypeBits = 1;
}

VkResult vkBindBufferMemory(VkDevice device,
                            VkBuffer buffer,
                            VkDeviceMemory memory,
                            VkDeviceSize memoryOffset) {
  return VK_SUCCESS;
}

VkResult vkCreateRenderPass(VkDevice device,
                            const VkRenderPassCreateInfo* pCreateInfo,
                            const VkAllocationCallbacks* pAllocator,
                            VkRenderPass* pRenderPass) {
  *pRenderPass = reinterpret_cast<VkRenderPass>(0x12341234);
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkCreateRenderPass");
  return VK_SUCCESS;
}

VkResult vkCreateDescriptorSetLayout(
    VkDevice device,
    const VkDescriptorSetLayoutCreateInfo* pCreateInfo,
    const VkAllocationCallbacks* pAllocator,
    VkDescriptorSetLayout* pSetLayout) {
  *pSetLayout = reinterpret_cast<VkDescriptorSetLayout>(0x77777777);
  return VK_SUCCESS;
}

VkResult vkCreatePipelineLayout(VkDevice device,
                                const VkPipelineLayoutCreateInfo* pCreateInfo,
                                const VkAllocationCallbacks* pAllocator,
                                VkPipelineLayout* pPipelineLayout) {
  *pPipelineLayout = reinterpret_cast<VkPipelineLayout>(0x88888888);
  return VK_SUCCESS;
}

VkResult vkCreateGraphicsPipelines(
    VkDevice device,
    VkPipelineCache pipelineCache,
    uint32_t createInfoCount,
    const VkGraphicsPipelineCreateInfo* pCreateInfos,
    const VkAllocationCallbacks* pAllocator,
    VkPipeline* pPipelines) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkCreateGraphicsPipelines");
  *pPipelines = reinterpret_cast<VkPipeline>(0x99999999);
  return VK_SUCCESS;
}

VkResult vkDeviceWaitIdle(VkDevice device) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDeviceWaitIdle");
  if (const auto& callback = mock_device->GetDeviceWaitIdleCallback()) {
    return callback(device);
  }
  return VK_SUCCESS;
}

void vkDestroyDevice(VkDevice device, const VkAllocationCallbacks* pAllocator) {
  std::weak_ptr<MockDevice>* weak_device =
      reinterpret_cast<std::weak_ptr<MockDevice>*>(device);

  {
    MockDevice* mock_device = MockDevice::Unwrap(device);
    mock_device->AddCalledFunction("vkDestroyDevice");

    // mock_device is no longer usable after calling DestroyDevice
    mock_device->physical_device().DestroyDevice(*weak_device);
  }
}

void vkDestroyInstance(VkInstance instance,
                       const VkAllocationCallbacks* pAllocator) {
  if (g_mock_vulkan_state) {
    g_mock_vulkan_state.reset();
  }
  MockInstance* mock_instance = reinterpret_cast<MockInstance*>(instance);
  delete mock_instance;
}

void vkDestroyPipeline(VkDevice device,
                       VkPipeline pipeline,
                       const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyPipeline");
}

VkResult vkCreateShaderModule(VkDevice device,
                              const VkShaderModuleCreateInfo* pCreateInfo,
                              const VkAllocationCallbacks* pAllocator,
                              VkShaderModule* pShaderModule) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkCreateShaderModule");
  *pShaderModule = reinterpret_cast<VkShaderModule>(0x11111111);
  return VK_SUCCESS;
}

void vkDestroyShaderModule(VkDevice device,
                           VkShaderModule shaderModule,
                           const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyShaderModule");
}

void vkDestroyPipelineCache(VkDevice device,
                            VkPipelineCache pipelineCache,
                            const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyPipelineCache");
}

void vkDestroySurfaceKHR(VkInstance instance,
                         VkSurfaceKHR surface,
                         const VkAllocationCallbacks* pAllocator) {
  return;
}

void vkCmdBindPipeline(VkCommandBuffer commandBuffer,
                       VkPipelineBindPoint pipelineBindPoint,
                       VkPipeline pipeline) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(commandBuffer);
  mock_command_buffer->device_.AddCalledFunction("vkCmdBindPipeline");
}

void vkCmdPipelineBarrier(VkCommandBuffer commandBuffer,
                          VkPipelineStageFlags srcStageMask,
                          VkPipelineStageFlags dstStageMask,
                          VkDependencyFlags dependencyFlags,
                          uint32_t memoryBarrierCount,
                          const VkMemoryBarrier* pMemoryBarriers,
                          uint32_t bufferMemoryBarrierCount,
                          const VkBufferMemoryBarrier* pBufferMemoryBarriers,
                          uint32_t imageMemoryBarrierCount,
                          const VkImageMemoryBarrier* pImageMemoryBarriers) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(commandBuffer);
  mock_command_buffer->device_.AddCalledFunction("vkCmdPipelineBarrier");
  mock_command_buffer->recorded_barrier_src_stages_.push_back(srcStageMask);
  if (pImageMemoryBarriers) {
    for (uint32_t i = 0; i < imageMemoryBarrierCount; ++i) {
      mock_command_buffer->image_memory_barriers_.push_back(
          pImageMemoryBarriers[i]);
    }
  }
}

void vkCmdSetStencilReference(VkCommandBuffer commandBuffer,
                              VkStencilFaceFlags faceMask,
                              uint32_t reference) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(commandBuffer);
  mock_command_buffer->device_.AddCalledFunction("vkCmdSetStencilReference");
}

void vkCmdSetScissor(VkCommandBuffer commandBuffer,
                     uint32_t firstScissor,
                     uint32_t scissorCount,
                     const VkRect2D* pScissors) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(commandBuffer);
  mock_command_buffer->device_.AddCalledFunction("vkCmdSetScissor");
}

void vkCmdSetViewport(VkCommandBuffer commandBuffer,
                      uint32_t firstViewport,
                      uint32_t viewportCount,
                      const VkViewport* pViewports) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(commandBuffer);
  mock_command_buffer->device_.AddCalledFunction("vkCmdSetViewport");
  for (uint32_t i = 0; i < viewportCount; ++i) {
    mock_command_buffer->recorded_viewports_.push_back(pViewports[i]);
  }
}

void vkFreeCommandBuffers(VkDevice device,
                          VkCommandPool commandPool,
                          uint32_t commandBufferCount,
                          const VkCommandBuffer* pCommandBuffers) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkFreeCommandBuffers");
}

void vkDestroyCommandPool(VkDevice device,
                          VkCommandPool commandPool,
                          const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->DeleteCommandPool(
      reinterpret_cast<MockCommandPool*>(commandPool));
  mock_device->AddCalledFunction("vkDestroyCommandPool");
}

VkResult vkEndCommandBuffer(VkCommandBuffer commandBuffer) {
  return VK_SUCCESS;
}

VkResult vkCreateFence(VkDevice device,
                       const VkFenceCreateInfo* pCreateInfo,
                       const VkAllocationCallbacks* pAllocator,
                       VkFence* pFence) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkCreateFence");
  *pFence = reinterpret_cast<VkFence>(new MockFence());
  return VK_SUCCESS;
}

VkResult vkDestroyFence(VkDevice device,
                        VkFence fence,
                        const VkAllocationCallbacks* pAllocator) {
  delete reinterpret_cast<MockFence*>(fence);
  return VK_SUCCESS;
}

void vkGetDeviceQueue(VkDevice device,
                      uint32_t queueFamilyIndex,
                      uint32_t queueIndex,
                      VkQueue* pQueue) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  *pQueue = reinterpret_cast<VkQueue>(&mock_device->GetQueue());
}

VkResult vkQueueSubmit(VkQueue queue,
                       uint32_t submitCount,
                       const VkSubmitInfo* pSubmits,
                       VkFence fence) {
  const MockQueue* mock_queue = reinterpret_cast<const MockQueue*>(queue);
  mock_queue->device().AddCalledFunction("vkQueueSubmit");
  if (const auto& callback = mock_queue->device().GetQueueSubmitCallback()) {
    return callback(queue, submitCount, pSubmits, fence);
  }
  return VK_SUCCESS;
}

VkResult vkQueuePresentKHR(VkQueue queue,
                           const VkPresentInfoKHR* pPresentInfo) {
  const MockQueue* mock_queue = reinterpret_cast<const MockQueue*>(queue);
  mock_queue->device().AddCalledFunction("vkQueuePresentKHR");
  return VK_SUCCESS;
}

VkResult vkWaitForFences(VkDevice device,
                         uint32_t fenceCount,
                         const VkFence* pFences,
                         VkBool32 waitAll,
                         uint64_t timeout) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  if (const auto& callback = mock_device->GetWaitForFencesCallback()) {
    return callback(device, fenceCount, pFences, waitAll, timeout);
  }
  return VK_SUCCESS;
}

VkResult vkGetFenceStatus(VkDevice device, VkFence fence) {
  MockFence* mock_fence = reinterpret_cast<MockFence*>(fence);
  return mock_fence->GetStatus();
}

VkResult vkResetFences(VkDevice device,
                       uint32_t fenceCount,
                       const VkFence* fences) {
  return VK_SUCCESS;
}

VkResult vkCreateDebugUtilsMessengerEXT(
    VkInstance instance,
    const VkDebugUtilsMessengerCreateInfoEXT* pCreateInfo,
    const VkAllocationCallbacks* pAllocator,
    VkDebugUtilsMessengerEXT* pMessenger) {
  return VK_SUCCESS;
}

VkResult vkSetDebugUtilsObjectNameEXT(
    VkDevice device,
    const VkDebugUtilsObjectNameInfoEXT* pNameInfo) {
  return VK_SUCCESS;
}

VkResult vkCreateQueryPool(VkDevice device,
                           const VkQueryPoolCreateInfo* pCreateInfo,
                           const VkAllocationCallbacks* pAllocator,
                           VkQueryPool* pQueryPool) {
  uint32_t count = pCreateInfo ? pCreateInfo->queryCount : 0u;
  *pQueryPool = reinterpret_cast<VkQueryPool>(new MockQueryPool(count));
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkCreateQueryPool");
  return VK_SUCCESS;
}

void vkDestroyQueryPool(VkDevice device,
                        VkQueryPool queryPool,
                        const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyQueryPool");
  delete reinterpret_cast<MockQueryPool*>(queryPool);
}

void vkCmdResetQueryPool(VkCommandBuffer commandBuffer,
                         VkQueryPool queryPool,
                         uint32_t firstQuery,
                         uint32_t queryCount) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(commandBuffer);
  mock_command_buffer->device_.AddCalledFunction("vkCmdResetQueryPool");
  MockQueryPool* mock_pool = reinterpret_cast<MockQueryPool*>(queryPool);
  Lock lock(mock_pool->mutex);
  for (uint32_t i = 0; i < queryCount; ++i) {
    uint32_t idx = firstQuery + i;
    if (idx < mock_pool->timestamps.size()) {
      mock_pool->timestamps[idx] = 0u;
    }
  }
}

void vkCmdWriteTimestamp(VkCommandBuffer commandBuffer,
                         VkPipelineStageFlagBits pipelineStage,
                         VkQueryPool queryPool,
                         uint32_t query) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(commandBuffer);
  mock_command_buffer->device_.AddCalledFunction("vkCmdWriteTimestamp");
  mock_command_buffer->recorded_timestamps_.push_back(pipelineStage);
  MockQueryPool* mock_pool = reinterpret_cast<MockQueryPool*>(queryPool);
  Lock lock(mock_pool->mutex);
  if (query < mock_pool->timestamps.size()) {
    mock_pool->timestamps[query] =
        mock_command_buffer->device_.NextMockTimestamp();
  }
}

VkResult vkGetQueryPoolResults(VkDevice device,
                               VkQueryPool queryPool,
                               uint32_t firstQuery,
                               uint32_t queryCount,
                               size_t dataSize,
                               void* pData,
                               VkDeviceSize stride,
                               VkQueryResultFlags flags) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  MockQueryPool* mock_pool = reinterpret_cast<MockQueryPool*>(queryPool);
  {
    Lock lock(mock_pool->mutex);
    const bool is_64_bit = (flags & VK_QUERY_RESULT_64_BIT) != 0;
    const size_t write_size = is_64_bit ? sizeof(uint64_t) : sizeof(uint32_t);
    const size_t element_size =
        stride > 0 ? static_cast<size_t>(stride) : write_size;
    uint8_t* dst = static_cast<uint8_t*>(pData);
    for (uint32_t i = 0; i < queryCount; ++i) {
      if (i * element_size + write_size > dataSize) {
        break;
      }
      uint32_t query_idx = firstQuery + i;
      uint64_t value = query_idx < mock_pool->timestamps.size()
                           ? mock_pool->timestamps[query_idx]
                           : static_cast<uint64_t>(query_idx);
      if (is_64_bit) {
        std::memcpy(dst + i * element_size, &value, sizeof(uint64_t));
      } else {
        uint32_t value32 = static_cast<uint32_t>(value);
        std::memcpy(dst + i * element_size, &value32, sizeof(uint32_t));
      }
    }
  }
  mock_device->AddQueryPoolResultCount(queryCount);
  mock_device->AddCalledFunction("vkGetQueryPoolResults");
  return VK_SUCCESS;
}

VkResult vkCreateDescriptorPool(VkDevice device,
                                const VkDescriptorPoolCreateInfo* pCreateInfo,
                                const VkAllocationCallbacks* pAllocator,
                                VkDescriptorPool* pDescriptorPool) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  *pDescriptorPool =
      reinterpret_cast<VkDescriptorPool>(new MockDescriptorPool());
  mock_device->AddCalledFunction("vkCreateDescriptorPool");
  return VK_SUCCESS;
}

void vkDestroyDescriptorPool(VkDevice device,
                             VkDescriptorPool descriptorPool,
                             const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyDescriptorPool");
  delete reinterpret_cast<MockDescriptorPool*>(descriptorPool);
}

VkResult vkResetDescriptorPool(VkDevice device,
                               VkDescriptorPool descriptorPool,
                               VkDescriptorPoolResetFlags flags) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkResetDescriptorPool");
  return VK_SUCCESS;
}

VkResult vkAllocateDescriptorSets(
    VkDevice device,
    const VkDescriptorSetAllocateInfo* pAllocateInfo,
    VkDescriptorSet* pDescriptorSets) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkAllocateDescriptorSets");
  return VK_SUCCESS;
}

VkResult vkGetPhysicalDeviceSurfaceFormatsKHR(
    VkPhysicalDevice physicalDevice,
    VkSurfaceKHR surface,
    uint32_t* pSurfaceFormatCount,
    VkSurfaceFormatKHR* pSurfaceFormats) {
  *pSurfaceFormatCount = 1u;
  if (pSurfaceFormats != nullptr) {
    pSurfaceFormats[0] =
        VkSurfaceFormatKHR{.format = VK_FORMAT_R8G8B8A8_UNORM,
                           .colorSpace = VK_COLOR_SPACE_SRGB_NONLINEAR_KHR};
  }
  return VK_SUCCESS;
}

VkResult vkGetPhysicalDeviceSurfaceCapabilitiesKHR(
    VkPhysicalDevice physicalDevice,
    VkSurfaceKHR surface,
    VkSurfaceCapabilitiesKHR* pSurfaceCapabilities) {
  *pSurfaceCapabilities = VkSurfaceCapabilitiesKHR{
      .minImageCount = 3,
      .maxImageCount = 6,
      .currentExtent =
          VkExtent2D{
              .width = static_cast<uint32_t>(currentImageSize.width),
              .height = static_cast<uint32_t>(currentImageSize.height),
          },
      .minImageExtent =
          VkExtent2D{
              .width = 0,
              .height = 0,
          },
      .maxImageExtent =
          VkExtent2D{
              .width = static_cast<uint32_t>(currentImageSize.width),
              .height = static_cast<uint32_t>(currentImageSize.height),
          },
      .maxImageArrayLayers = 1,
      .supportedTransforms =
          VkSurfaceTransformFlagBitsKHR::VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
      .currentTransform =
          VkSurfaceTransformFlagBitsKHR::VK_SURFACE_TRANSFORM_IDENTITY_BIT_KHR,
      .supportedCompositeAlpha = VkCompositeAlphaFlagBitsKHR::
          VK_COMPOSITE_ALPHA_PRE_MULTIPLIED_BIT_KHR,
      .supportedUsageFlags =
          VkImageUsageFlagBits::VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT};
  return VK_SUCCESS;
}

VkResult vkGetPhysicalDeviceSurfaceSupportKHR(VkPhysicalDevice physicalDevice,
                                              uint32_t queueFamilyIndex,
                                              VkSurfaceKHR surface,
                                              VkBool32* pSupported) {
  *pSupported = VK_TRUE;
  return VK_SUCCESS;
}

VkResult vkCreateSwapchainKHR(VkDevice device,
                              const VkSwapchainCreateInfoKHR* pCreateInfo,
                              const VkAllocationCallbacks* pAllocator,
                              VkSwapchainKHR* pSwapchain) {
  *pSwapchain = reinterpret_cast<VkSwapchainKHR>(new MockSwapchainKHR());
  return VK_SUCCESS;
}

void vkDestroySwapchainKHR(VkDevice device,
                           VkSwapchainKHR swapchain,
                           const VkAllocationCallbacks* pAllocator) {
  delete reinterpret_cast<MockSwapchainKHR*>(swapchain);
}

VkResult vkGetSwapchainImagesKHR(VkDevice device,
                                 VkSwapchainKHR swapchain,
                                 uint32_t* pSwapchainImageCount,
                                 VkImage* pSwapchainImages) {
  MockSwapchainKHR* mock_swapchain =
      reinterpret_cast<MockSwapchainKHR*>(swapchain);
  auto& images = mock_swapchain->images;
  *pSwapchainImageCount = images.size();
  if (pSwapchainImages != nullptr) {
    for (size_t i = 0; i < images.size(); i++) {
      pSwapchainImages[i] = reinterpret_cast<VkImage>(&images[i]);
    }
  }
  return VK_SUCCESS;
}

VkResult vkCreateSemaphore(VkDevice device,
                           const VkSemaphoreCreateInfo* pCreateInfo,
                           const VkAllocationCallbacks* pAllocator,
                           VkSemaphore* pSemaphore) {
  *pSemaphore = reinterpret_cast<VkSemaphore>(new MockSemaphore());
  return VK_SUCCESS;
}

void vkDestroySemaphore(VkDevice device,
                        VkSemaphore semaphore,
                        const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroySemaphore");
  delete reinterpret_cast<MockSemaphore*>(semaphore);
}

VkResult vkGetSemaphoreFdKHR(VkDevice device,
                             const VkSemaphoreGetFdInfoKHR* pGetFdInfo,
                             int* pFd) {
  if (g_mock_vulkan_state && GetMockVulkanState().get_semaphore_fd_callback) {
    return GetMockVulkanState().get_semaphore_fd_callback(device, pGetFdInfo,
                                                          pFd);
  }
  *pFd = -1;
  return VK_SUCCESS;
}

VkResult vkImportSemaphoreFdKHR(
    VkDevice device,
    const VkImportSemaphoreFdInfoKHR* pImportSemaphoreFdInfo) {
  if (g_mock_vulkan_state &&
      GetMockVulkanState().import_semaphore_fd_callback) {
    return GetMockVulkanState().import_semaphore_fd_callback(
        device, pImportSemaphoreFdInfo);
  }
  return VK_SUCCESS;
}

VkResult vkAcquireNextImageKHR(VkDevice device,
                               VkSwapchainKHR swapchain,
                               uint64_t timeout,
                               VkSemaphore semaphore,
                               VkFence fence,
                               uint32_t* pImageIndex) {
  if (g_mock_vulkan_state && GetMockVulkanState().acquire_next_image_callback) {
    return GetMockVulkanState().acquire_next_image_callback(
        device, swapchain, timeout, semaphore, fence, pImageIndex);
  }
  auto current_index =
      reinterpret_cast<MockSwapchainKHR*>(swapchain)->current_image++;
  *pImageIndex = (current_index + 1) % 3u;
  return VK_SUCCESS;
}

VkResult vkCreateFramebuffer(VkDevice device,
                             const VkFramebufferCreateInfo* pCreateInfo,
                             const VkAllocationCallbacks* pAllocator,
                             VkFramebuffer* pFramebuffer) {
  static std::atomic_uint64_t next_handle = 0x1000;
  *pFramebuffer = reinterpret_cast<VkFramebuffer>(next_handle.fetch_add(1));
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkCreateFramebuffer");
  return VK_SUCCESS;
}

void vkDestroyFramebuffer(VkDevice device,
                          VkFramebuffer framebuffer,
                          const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyFramebuffer");
}

void vkDestroyRenderPass(VkDevice device,
                         VkRenderPass renderPass,
                         const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroyRenderPass");
}

VkResult vkCreateSampler(VkDevice device,
                         const VkSamplerCreateInfo* pCreateInfo,
                         const VkAllocationCallbacks* pAllocator,
                         VkSampler* pSampler) {
  static std::atomic_uint64_t next_handle = 0x1000;
  *pSampler = reinterpret_cast<VkSampler>(next_handle.fetch_add(1));
  return VK_SUCCESS;
}

void vkDestroySampler(VkDevice device,
                      VkSampler sampler,
                      const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroySampler");
}

VkResult vkCreateSamplerYcbcrConversion(
    VkDevice device,
    const VkSamplerYcbcrConversionCreateInfo* pCreateInfo,
    const VkAllocationCallbacks* pAllocator,
    VkSamplerYcbcrConversion* pYcbcrConversion) {
  static std::atomic_uint64_t next_handle = 0x1000;
  *pYcbcrConversion =
      reinterpret_cast<VkSamplerYcbcrConversion>(next_handle.fetch_add(1));
  return VK_SUCCESS;
}

void vkDestroySamplerYcbcrConversion(VkDevice device,
                                     VkSamplerYcbcrConversion ycbcrConversion,
                                     const VkAllocationCallbacks* pAllocator) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkDestroySamplerYcbcrConversion");
}

void vkTrimCommandPool(VkDevice device,
                       VkCommandPool commandPool,
                       VkCommandPoolTrimFlags flags) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkTrimCommandPool");
}

VkResult vkGetPipelineCacheData(VkDevice device,
                                VkPipelineCache pipelineCache,
                                size_t* pDataSize,
                                void* pData) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  mock_device->AddCalledFunction("vkGetPipelineCacheData");
  if (const auto& callback = mock_device->get_pipeline_cache_data_callback()) {
    return callback(device, pipelineCache, pDataSize, pData);
  }
  if (pData) {
    const std::array<uint8_t, 5> cache_data{1, 2, 3, 4, 5};
    size_t dst_buffer_size = *pDataSize;
    size_t length = std::min(dst_buffer_size, cache_data.size());
    std::memcpy(pData, cache_data.data(), length);
    *pDataSize = length;
    return (dst_buffer_size >= length) ? VK_SUCCESS : VK_INCOMPLETE;
  } else {
    *pDataSize = 10;
    return VK_SUCCESS;
  }
}

#if FML_OS_ANDROID

VkResult vkGetAndroidHardwareBufferPropertiesANDROID(
    VkDevice device,
    const struct AHardwareBuffer* buffer,
    VkAndroidHardwareBufferPropertiesANDROID* pProperties) {
  pProperties->memoryTypeBits = VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT;

  auto* out = reinterpret_cast<VkBaseOutStructure*>(pProperties->pNext);
  while (out != nullptr) {
    if (out->sType ==
        VK_STRUCTURE_TYPE_ANDROID_HARDWARE_BUFFER_FORMAT_PROPERTIES_ANDROID) {
      reinterpret_cast<VkAndroidHardwareBufferFormatPropertiesANDROID*>(out)
          ->format = VK_FORMAT_R8G8B8A8_UNORM;
    }
    out = out->pNext;
  }

  return VK_SUCCESS;
}

#endif  // FML_OS_ANDROID

PFN_vkVoidFunction GetMockVulkanProcAddress(VkInstance instance,
                                            const char* pName) {
  if (strcmp("vkEnumerateInstanceExtensionProperties", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkEnumerateInstanceExtensionProperties);
  } else if (strcmp("vkEnumerateInstanceLayerProperties", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkEnumerateInstanceLayerProperties);
  } else if (strcmp("vkEnumeratePhysicalDevices", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkEnumeratePhysicalDevices);
  } else if (strcmp("vkGetPhysicalDeviceFormatProperties", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetPhysicalDeviceFormatProperties);
  } else if (strcmp("vkGetPhysicalDeviceProperties", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkGetPhysicalDeviceProperties);
  } else if (strcmp("vkGetPhysicalDeviceFeatures2", pName) == 0 ||
             strcmp("vkGetPhysicalDeviceFeatures2KHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkGetPhysicalDeviceFeatures2);
  } else if (strcmp("vkGetPhysicalDeviceImageFormatProperties2", pName) == 0 ||
             strcmp("vkGetPhysicalDeviceImageFormatProperties2KHR", pName) ==
                 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetPhysicalDeviceImageFormatProperties2);
  } else if (strcmp("vkGetPhysicalDeviceQueueFamilyProperties", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetPhysicalDeviceQueueFamilyProperties);
  } else if (strcmp("vkEnumerateDeviceExtensionProperties", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkEnumerateDeviceExtensionProperties);
  } else if (strcmp("vkCreateDevice", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateDevice);
  } else if (strcmp("vkCreateInstance", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateInstance);
  } else if (strcmp("vkGetPhysicalDeviceMemoryProperties", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetPhysicalDeviceMemoryProperties);
  } else if (strcmp("vkCreatePipelineCache", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreatePipelineCache);
  } else if (strcmp("vkCreateCommandPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateCommandPool);
  } else if (strcmp("vkResetCommandPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkResetCommandPool);
  } else if (strcmp("vkAllocateCommandBuffers", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkAllocateCommandBuffers);
  } else if (strcmp("vkBeginCommandBuffer", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkBeginCommandBuffer);
  } else if (strcmp("vkCreateImage", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateImage);
  } else if (strcmp("vkDestroyImage", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyImage);
  } else if (strcmp("vkGetInstanceProcAddr", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(GetMockVulkanProcAddress);
  } else if (strcmp("vkGetDeviceProcAddr", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(GetMockVulkanProcAddress);
  } else if (strcmp("vkGetImageMemoryRequirements2KHR", pName) == 0 ||
             strcmp("vkGetImageMemoryRequirements2", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetImageMemoryRequirements2KHR);
  } else if (strcmp("vkAllocateMemory", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkAllocateMemory);
  } else if (strcmp("vkMapMemory", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkMapMemory);
  } else if (strcmp("vkUnmapMemory", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkUnmapMemory);
  } else if (strcmp("vkBindImageMemory", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkBindImageMemory);
  } else if (strcmp("vkCreateImageView", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateImageView);
  } else if (strcmp("vkDestroyImageView", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyImageView);
  } else if (strcmp("vkCreateBuffer", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateBuffer);
  } else if (strcmp("vkDestroyBuffer", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyBuffer);
  } else if (strcmp("vkGetBufferMemoryRequirements2KHR", pName) == 0 ||
             strcmp("vkGetBufferMemoryRequirements2", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetBufferMemoryRequirements2KHR);
  } else if (strcmp("vkBindBufferMemory", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkBindBufferMemory);
  } else if (strcmp("vkCreateRenderPass", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateRenderPass);
  } else if (strcmp("vkDestroyRenderPass", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyRenderPass);
  } else if (strcmp("vkCreateDescriptorSetLayout", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateDescriptorSetLayout);
  } else if (strcmp("vkCreatePipelineLayout", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreatePipelineLayout);
  } else if (strcmp("vkCreateGraphicsPipelines", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateGraphicsPipelines);
  } else if (strcmp("vkDeviceWaitIdle", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDeviceWaitIdle);
  } else if (strcmp("vkDestroyDevice", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyDevice);
  } else if (strcmp("vkDestroyInstance", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyInstance);
  } else if (strcmp("vkDestroyPipeline", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyPipeline);
  } else if (strcmp("vkCreateShaderModule", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateShaderModule);
  } else if (strcmp("vkDestroyShaderModule", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyShaderModule);
  } else if (strcmp("vkDestroyPipelineCache", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyPipelineCache);
  } else if (strcmp("vkCmdBindPipeline", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCmdBindPipeline);
  } else if (strcmp("vkCmdPipelineBarrier", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCmdPipelineBarrier);
  } else if (strcmp("vkCmdSetStencilReference", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCmdSetStencilReference);
  } else if (strcmp("vkCmdSetScissor", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCmdSetScissor);
  } else if (strcmp("vkCmdSetViewport", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCmdSetViewport);
  } else if (strcmp("vkDestroyCommandPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyCommandPool);
  } else if (strcmp("vkFreeCommandBuffers", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkFreeCommandBuffers);
  } else if (strcmp("vkEndCommandBuffer", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkEndCommandBuffer);
  } else if (strcmp("vkCreateFence", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateFence);
  } else if (strcmp("vkDestroyFence", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyFence);
  } else if (strcmp("vkGetDeviceQueue", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkGetDeviceQueue);
  } else if (strcmp("vkQueueSubmit", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkQueueSubmit);
  } else if (strcmp("vkQueuePresentKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkQueuePresentKHR);
  } else if (strcmp("vkWaitForFences", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkWaitForFences);
  } else if (strcmp("vkGetFenceStatus", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkGetFenceStatus);
  } else if (strcmp("vkResetFences", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkResetFences);
  } else if (strcmp("vkCreateDebugUtilsMessengerEXT", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateDebugUtilsMessengerEXT);
  } else if (strcmp("vkSetDebugUtilsObjectNameEXT", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkSetDebugUtilsObjectNameEXT);
  } else if (strcmp("vkCreateQueryPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateQueryPool);
  } else if (strcmp("vkDestroyQueryPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyQueryPool);
  } else if (strcmp("vkCmdResetQueryPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCmdResetQueryPool);
  } else if (strcmp("vkCmdWriteTimestamp", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCmdWriteTimestamp);
  } else if (strcmp("vkGetQueryPoolResults", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkGetQueryPoolResults);
  } else if (strcmp("vkCreateDescriptorPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateDescriptorPool);
  } else if (strcmp("vkDestroyDescriptorPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyDescriptorPool);
  } else if (strcmp("vkResetDescriptorPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkResetDescriptorPool);
  } else if (strcmp("vkAllocateDescriptorSets", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkAllocateDescriptorSets);
  } else if (strcmp("vkGetPhysicalDeviceSurfaceFormatsKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetPhysicalDeviceSurfaceFormatsKHR);
  } else if (strcmp("vkGetPhysicalDeviceSurfaceCapabilitiesKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetPhysicalDeviceSurfaceCapabilitiesKHR);
  } else if (strcmp("vkGetPhysicalDeviceSurfaceSupportKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetPhysicalDeviceSurfaceSupportKHR);
  } else if (strcmp("vkCreateSwapchainKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateSwapchainKHR);
  } else if (strcmp("vkDestroySwapchainKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroySwapchainKHR);
  } else if (strcmp("vkGetSwapchainImagesKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkGetSwapchainImagesKHR);
  } else if (strcmp("vkCreateSemaphore", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateSemaphore);
  } else if (strcmp("vkDestroySemaphore", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroySemaphore);
  } else if (strcmp("vkGetSemaphoreFdKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkGetSemaphoreFdKHR);
  } else if (strcmp("vkImportSemaphoreFdKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkImportSemaphoreFdKHR);
  } else if (strcmp("vkDestroySurfaceKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroySurfaceKHR);
  } else if (strcmp("vkAcquireNextImageKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkAcquireNextImageKHR);
  } else if (strcmp("vkCreateFramebuffer", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateFramebuffer);
  } else if (strcmp("vkDestroyFramebuffer", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroyFramebuffer);
  } else if (strcmp("vkCreateSampler", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateSampler);
  } else if (strcmp("vkDestroySampler", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkDestroySampler);
  } else if (strcmp("vkCreateSamplerYcbcrConversion", pName) == 0 ||
             strcmp("vkCreateSamplerYcbcrConversionKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkCreateSamplerYcbcrConversion);
  } else if (strcmp("vkDestroySamplerYcbcrConversion", pName) == 0 ||
             strcmp("vkDestroySamplerYcbcrConversionKHR", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkDestroySamplerYcbcrConversion);
  } else if (strcmp("vkTrimCommandPool", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkTrimCommandPool);
  } else if (strcmp("vkGetPipelineCacheData", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(vkGetPipelineCacheData);
  }

#if FML_OS_ANDROID
  if (strcmp("vkGetAndroidHardwareBufferPropertiesANDROID", pName) == 0) {
    return reinterpret_cast<PFN_vkVoidFunction>(
        vkGetAndroidHardwareBufferPropertiesANDROID);
  }
#endif  // FML_OS_ANDROID

  return noop;
}

}  // namespace

MockVulkanContextBuilder::MockVulkanContextBuilder()
    : instance_extensions_({"VK_KHR_surface", "VK_MVK_macos_surface"}),
      device_extensions_({"VK_KHR_swapchain"}),
      format_properties_callback_([](VkPhysicalDevice physicalDevice,
                                     VkFormat format,
                                     VkFormatProperties* pFormatProperties) {
        if (format == VK_FORMAT_R8G8B8A8_UNORM) {
          pFormatProperties->optimalTilingFeatures =
              static_cast<VkFormatFeatureFlags>(
                  vk::FormatFeatureFlagBits::eColorAttachment);
        } else if (format == VK_FORMAT_D32_SFLOAT_S8_UINT) {
          pFormatProperties->optimalTilingFeatures =
              static_cast<VkFormatFeatureFlags>(
                  vk::FormatFeatureFlagBits::eDepthStencilAttachment);
        } else if (format == VK_FORMAT_S8_UINT) {
          pFormatProperties->optimalTilingFeatures =
              static_cast<VkFormatFeatureFlags>(
                  vk::FormatFeatureFlagBits::eDepthStencilAttachment);
        }
      }) {}

ContextVK::Settings MockVulkanContextBuilder::PrepareSettings() {
  ContextVK::Settings settings;
  settings.proc_address_callback = GetMockVulkanProcAddress;
  if (settings_callback_) {
    settings_callback_(settings);
  }
  g_mock_vulkan_state.reset(new MockVulkanState());
  g_mock_vulkan_state->instance_extensions = instance_extensions_;
  g_mock_vulkan_state->instance_layers = instance_layers_;
  g_mock_vulkan_state->device_extensions = device_extensions_;
  g_mock_vulkan_state->format_properties_callback = format_properties_callback_;
  g_mock_vulkan_state->physical_device_properties_callback =
      physical_properties_callback_;
  g_mock_vulkan_state->acquire_next_image_callback =
      acquire_next_image_callback_;
  g_mock_vulkan_state->wait_for_fences_callback = wait_for_fences_callback_;
  g_mock_vulkan_state->get_pipeline_cache_data_callback =
      get_pipeline_cache_data_callback_;
  g_mock_vulkan_state->device_wait_idle_callback = device_wait_idle_callback_;
  g_mock_vulkan_state->queue_submit_callback = queue_submit_callback_;
  g_mock_vulkan_state->get_semaphore_fd_callback = get_semaphore_fd_callback_;
  g_mock_vulkan_state->import_semaphore_fd_callback =
      import_semaphore_fd_callback_;
  g_mock_vulkan_state->compression_exhausted_create_image_failures =
      compression_exhausted_create_image_failures_;
  settings.embedder_data = embedder_data_;
  return settings;
}

absl::StatusOr<ContextVK::DeviceSelection>
MockVulkanContextBuilder::SelectDevice() {
  return ContextVK::SelectDevice(PrepareSettings());
}

std::shared_ptr<ContextVK> MockVulkanContextBuilder::Build() {
  auto message_loop = fml::ConcurrentMessageLoop::Create();
  return ContextVK::Create(PrepareSettings());
}

std::shared_ptr<std::vector<std::string>> GetMockVulkanFunctions(
    VkDevice device) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  return mock_device->GetCalledFunctions();
}

void SetSwapchainImageSize(ISize size) {
  currentImageSize = size;
}

std::vector<VkImageMemoryBarrier>& GetImageMemoryBarriers(
    VkCommandBuffer buffer) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(buffer);
  return mock_command_buffer->image_memory_barriers_;
}

const std::vector<VkViewport>& GetRecordedViewports(VkCommandBuffer buffer) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(buffer);
  return mock_command_buffer->recorded_viewports_;
}

const std::vector<VkPipelineStageFlagBits>& GetRecordedTimestamps(
    VkCommandBuffer buffer) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(buffer);
  return mock_command_buffer->recorded_timestamps_;
}

const std::vector<VkPipelineStageFlags>& GetRecordedBarrierSrcStages(
    VkCommandBuffer buffer) {
  MockCommandBuffer* mock_command_buffer =
      reinterpret_cast<MockCommandBuffer*>(buffer);
  return mock_command_buffer->recorded_barrier_src_stages_;
}

std::vector<uint32_t> GetQueryPoolResultCounts(VkDevice device) {
  MockDevice* mock_device = MockDevice::Unwrap(device);
  return mock_device->GetQueryPoolResultCounts();
}

}  // namespace testing
}  // namespace impeller
