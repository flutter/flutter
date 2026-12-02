// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_DEVICE_HOLDER_VK_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_DEVICE_HOLDER_VK_H_

#include <memory>

#include "impeller/base/thread.h"
#include "impeller/renderer/backend/vulkan/vk.h"  // IWYU pragma: keep.

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      Holds a strong reference to the underlying logical Vulkan
///             device. This comes in handy when the context is being torn down
///             and the various components on different threads may need to
///             orchestrate safe shutdown.
///
class DeviceHolderVK {
 public:
  virtual ~DeviceHolderVK() = default;

  virtual const vk::Device& GetDevice() const = 0;

  virtual const vk::PhysicalDevice& GetPhysicalDevice() const = 0;

  // Serializes host queue access with device-wide idle waits while allowing
  // concurrent operations on distinct Vulkan queues.
  // Acquire this lock before an individual queue mutex.
  std::shared_ptr<RWMutex> GetQueueHostMutex() const {
    return queue_host_mutex_;
  }

 private:
  const std::shared_ptr<RWMutex> queue_host_mutex_ =
      std::make_shared<RWMutex>();
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_DEVICE_HOLDER_VK_H_
