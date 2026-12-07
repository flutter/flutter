// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_TRANSIENTS_CACHE_VK_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_TRANSIENTS_CACHE_VK_H_

#include <cstddef>
#include <cstdint>
#include <memory>
#include <vector>

#include "impeller/base/thread.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/renderer/backend/vulkan/swapchain/swapchain_transients_vk.h"

namespace impeller {

class Context;

/// Whether a set of transients has a multisampled color attachment.
enum class TransientsMSAA {
  kDisabled,
  kEnabled,
};

//------------------------------------------------------------------------------
/// @brief      Shares the transient attachments (MSAA color and
///             depth-stencil) of render targets that wrap an image Impeller
///             did not allocate, such as a swapchain image or an embedder
///             backing store.
///
///             Those attachments are as large as the image times the sample
///             count. On devices without lazily allocated memory they are
///             real allocations, and a caller that wraps a new image each
///             frame (an embedder presenting through a ring of scanout
///             buffers) would otherwise allocate and free a full set every
///             frame. Render targets are encoded one after another on the
///             raster thread and the contents of these attachments do not
///             outlive a render pass, so every render target of a given size
///             and format can use the same set.
///
///             The cache keeps the `kMaxEntries` most recently requested sets,
///             and drops a set that has gone `kMaxIdleRequests` requests
///             without being asked for, so the sizes a resize or a destroyed
///             surface leaves behind do not stay allocated. Requests are the
///             clock: a cache nothing is asking anything of keeps what it has
///             until `Clear`. Dropping a set from the cache does not free it
///             while a render target still holds it.
///
///             `GetTransients`, and access to the textures of the sets it
///             returns, must run on the raster thread. `Clear` and `Shutdown`
///             may be called from any thread.
///
class TransientsCacheVK {
 public:
  /// The number of distinct sets kept. Enough for a few views of different
  /// sizes; while a window is being resized, each new size replaces the
  /// least recently used one.
  static constexpr size_t kMaxEntries = 4u;

  /// How many requests for other sets a set survives. A render target asks
  /// once per frame, so this is a second or two of rendering for one view and
  /// proportionally less for several. Sets in steady use are asked for every
  /// frame and never get near it; a set dropped too soon costs one allocation
  /// when it is next needed.
  static constexpr uint64_t kMaxIdleRequests = 120u;

  explicit TransientsCacheVK(std::weak_ptr<Context> context);

  ~TransientsCacheVK();

  TransientsCacheVK(const TransientsCacheVK&) = delete;

  TransientsCacheVK& operator=(const TransientsCacheVK&) = delete;

  //----------------------------------------------------------------------------
  /// @brief      The transients for a render target of `desc`'s size and
  ///             format, created on first request. Null for an empty size,
  ///             and once `Shutdown` has been called.
  ///
  std::shared_ptr<SwapchainTransientsVK> GetTransients(
      const TextureDescriptor& desc,
      TransientsMSAA msaa);

  //----------------------------------------------------------------------------
  /// @brief      Drops every cached set. Sets still held by a render target are
  ///             freed when it lets go of them.
  ///
  void Clear();

  //----------------------------------------------------------------------------
  /// @brief      Drops every cached set, like `Clear`, and refuses every
  ///             request after it, so nothing allocates on a context that is
  ///             going away.
  ///
  void Shutdown();

  /// The number of sets currently cached. For tests.
  size_t GetEntryCountForTesting() const;

 private:
  struct Entry {
    PixelFormat format = PixelFormat::kUnknown;
    ISize size;
    TransientsMSAA msaa = TransientsMSAA::kDisabled;
    uint64_t last_used = 0u;
    std::shared_ptr<SwapchainTransientsVK> transients;
  };

  const std::weak_ptr<Context> context_;
  mutable Mutex mutex_;
  std::vector<Entry> entries_ IPLR_GUARDED_BY(mutex_);
  uint64_t request_count_ IPLR_GUARDED_BY(mutex_) = 0u;
  bool is_shut_down_ IPLR_GUARDED_BY(mutex_) = false;

  // Both hand back what they remove, for the caller to destroy after
  // unlocking: freeing the textures takes the allocator's lock.
  std::vector<Entry> DropIdle(uint64_t request) IPLR_REQUIRES(mutex_);
  void EvictIfFull(std::vector<Entry>* dropped) IPLR_REQUIRES(mutex_);
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_TRANSIENTS_CACHE_VK_H_
