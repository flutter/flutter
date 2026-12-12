// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/swapchain/transients_cache_vk.h"

#include <algorithm>
#include <iterator>
#include <utility>

namespace impeller {

TransientsCacheVK::TransientsCacheVK(std::weak_ptr<Context> context)
    : context_(std::move(context)) {}

TransientsCacheVK::~TransientsCacheVK() = default;

std::shared_ptr<SwapchainTransientsVK> TransientsCacheVK::GetTransients(
    const TextureDescriptor& desc,
    TransientsMSAA msaa) {
  // Declared before the lock so that it is destroyed after it.
  std::vector<Entry> dropped;
  Lock lock(mutex_);
  if (is_shut_down_ || desc.size.IsEmpty()) {
    return nullptr;
  }
  const uint64_t request = ++request_count_;
  // Look up before pruning, so a set asked for right on the idle boundary is
  // kept rather than dropped and allocated again.
  std::shared_ptr<SwapchainTransientsVK> hit;
  for (auto& entry : entries_) {
    if (entry.format == desc.format && entry.size == desc.size &&
        entry.msaa == msaa) {
      entry.last_used = request;
      hit = entry.transients;
      break;
    }
  }
  dropped = DropIdle(request);
  if (hit) {
    return hit;
  }

  EvictIfFull(&dropped);
  Entry& entry = entries_.emplace_back();
  entry.format = desc.format;
  entry.size = desc.size;
  entry.msaa = msaa;
  entry.last_used = request;
  entry.transients = std::make_shared<SwapchainTransientsVK>(
      context_, desc, msaa == TransientsMSAA::kEnabled);
  return entry.transients;
}

std::vector<TransientsCacheVK::Entry> TransientsCacheVK::DropIdle(
    uint64_t request) {
  auto idle = std::partition(
      entries_.begin(), entries_.end(), [request](const Entry& entry) {
        return request - entry.last_used <= kMaxIdleRequests;
      });
  std::vector<Entry> dropped(std::make_move_iterator(idle),
                             std::make_move_iterator(entries_.end()));
  entries_.erase(idle, entries_.end());
  return dropped;
}

void TransientsCacheVK::EvictIfFull(std::vector<Entry>* dropped) {
  if (entries_.size() < kMaxEntries) {
    return;
  }
  auto oldest = std::min_element(
      entries_.begin(), entries_.end(),
      [](const Entry& a, const Entry& b) { return a.last_used < b.last_used; });
  dropped->push_back(std::move(*oldest));
  entries_.erase(oldest);
}

void TransientsCacheVK::Clear() {
  // Release outside the lock: freeing the textures takes the allocator's.
  std::vector<Entry> dropped;
  {
    Lock lock(mutex_);
    dropped.swap(entries_);
  }
}

void TransientsCacheVK::Shutdown() {
  std::vector<Entry> dropped;
  {
    Lock lock(mutex_);
    is_shut_down_ = true;
    dropped.swap(entries_);
  }
}

size_t TransientsCacheVK::GetEntryCountForTesting() const {
  Lock lock(mutex_);
  return entries_.size();
}

}  // namespace impeller
