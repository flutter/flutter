// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_DEVICE_BUFFER_VK_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_DEVICE_BUFFER_VK_H_

#include <atomic>
#include <memory>
#include <optional>

#include "impeller/base/backend_cast.h"
#include "impeller/base/resource_tracker.h"
#include "impeller/core/device_buffer.h"
#include "impeller/renderer/backend/vulkan/resource_manager_vk.h"
#include "impeller/renderer/backend/vulkan/vma.h"

namespace impeller {

class DeviceBufferVK final : public DeviceBuffer,
                             public BackendCast<DeviceBufferVK, DeviceBuffer> {
 public:
  DeviceBufferVK(DeviceBufferDescriptor desc,
                 std::weak_ptr<Context> context,
                 UniqueBufferVMA buffer,
                 VmaAllocationInfo info,
                 bool is_host_coherent,
                 std::shared_ptr<ResourceTracker> tracker);

  // |DeviceBuffer|
  ~DeviceBufferVK() override;

  vk::Buffer GetBuffer() const;

  // Visible for testing.
  bool IsHostCoherent() const;

 private:
  friend class AllocatorVK;

  struct BufferResource {
    std::shared_ptr<ResourceTracker> tracker;
    UniqueBufferVMA buffer;
    /// Non-owning pointer to memory persistently mapped by `buffer`'s VMA
    /// allocation, or null if the buffer is not host-visible or has been
    /// invalidated. Cleared to null before `buffer` is destroyed in
    /// `Invalidate()` or `~BufferResource()`. Callers that dereference this
    /// pointer must keep `ContextVK` alive for the duration of the access so
    /// context teardown cannot unmap it underneath them.
    std::atomic<uint8_t*> mapped_data{nullptr};

    BufferResource() = default;

    BufferResource(UniqueBufferVMA p_buffer,
                   uint8_t* p_mapped_data,
                   std::shared_ptr<ResourceTracker> p_tracker)
        : tracker(std::move(p_tracker)),
          buffer(std::move(p_buffer)),
          mapped_data(p_mapped_data) {}

    BufferResource(BufferResource&& o) noexcept
        : tracker(std::move(o.tracker)),
          buffer(std::move(o.buffer)),
          mapped_data(
              o.mapped_data.exchange(nullptr, std::memory_order_relaxed)) {}

    ~BufferResource();

    static void Invalidate(void* ptr);

    BufferResource(const BufferResource&) = delete;

    BufferResource& operator=(const BufferResource&) = delete;
  };

  std::weak_ptr<Context> context_;
  std::shared_ptr<ResourceTracker> tracker_;
  UniqueResourceVKT<BufferResource> resource_;
  bool is_host_coherent_ = false;

  std::optional<std::shared_lock<std::shared_mutex>> LockIfValid() const;

  // |DeviceBuffer|
  uint8_t* OnGetContents() const override;

  // |DeviceBuffer|
  bool OnCopyHostBuffer(const uint8_t* source,
                        Range source_range,
                        size_t offset) override;

  // |DeviceBuffer|
  bool SetLabel(std::string_view label) override;

  // |DeviceBuffer|
  bool SetLabel(std::string_view label, Range range) override;

  // |DeviceBuffer|
  void Flush(std::optional<Range> range) const override;

  // |DeviceBuffer|
  void Invalidate(std::optional<Range> range) const override;

  DeviceBufferVK(const DeviceBufferVK&) = delete;

  DeviceBufferVK& operator=(const DeviceBufferVK&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_DEVICE_BUFFER_VK_H_
