// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_BASE_RESOURCE_TRACKER_H_
#define FLUTTER_IMPELLER_BASE_RESOURCE_TRACKER_H_

#include <mutex>
#include <shared_mutex>
#include <unordered_map>

#include "flutter/fml/logging.h"
#include "impeller/base/thread.h"

namespace impeller {

// -----------------------------------------------------------------------------
/// @brief      Tracks live resource payloads with non-virtual invalidation
///             callbacks so an owner can synchronously invalidate all remaining
///             resources during teardown under an exclusive lifecycle lock.
///
class ResourceTracker final {
 public:
  using InvalidateFn = void (*)(void*);

  ResourceTracker() = default;
  ~ResourceTracker() {
    Lock lock(map_mutex_);
    FML_DCHECK(resources_.empty());
  }

  /// Acquire a shared lifecycle lock. Callers performing allocations,
  /// destructions, or operations that must not race with `Shutdown()` hold
  /// this lock and check `IsShutdown()` before touching owned state.
  std::shared_lock<std::shared_mutex> LockShared() const {
    return std::shared_lock<std::shared_mutex>(lifecycle_mutex_);
  }

  /// Must be called while holding `LockShared()` or `Shutdown()`'s exclusive
  /// lock.
  bool IsShutdown() const { return is_shutdown_; }

  /// Register a live resource payload with a non-virtual invalidation callback.
  /// Must be called while holding `LockShared()` after confirming
  /// `!IsShutdown()`.
  void Register(void* key, InvalidateFn invalidate_fn) {
    FML_DCHECK(key != nullptr);
    FML_DCHECK(invalidate_fn != nullptr);
    FML_DCHECK(!is_shutdown_);
    Lock lock(map_mutex_);
#if FML_DCHECK_IS_ON
    const bool inserted = resources_.emplace(key, invalidate_fn).second;
    FML_DCHECK(inserted);
#else
    resources_.emplace(key, invalidate_fn);
#endif
  }

  /// Unregister a live resource payload. Must be called while holding
  /// `LockShared()` after confirming `!IsShutdown()`.
  void Unregister(void* key) {
    FML_DCHECK(!is_shutdown_);
    Lock lock(map_mutex_);
#if FML_DCHECK_IS_ON
    size_t erased = resources_.erase(key);
    FML_DCHECK(erased == 1u);
#else
    resources_.erase(key);
#endif
  }

  /// Mark the tracker shut down and invalidate all remaining live resources.
  /// Runs `on_after_sweep` under the exclusive lifecycle lock so the caller can
  /// tear down shared backing state with zero live tracked resources.
  template <typename Fn>
  void Shutdown(Fn&& on_after_sweep) {
    std::unique_lock lifecycle_lock(lifecycle_mutex_);
    if (is_shutdown_) {
      return;
    }
    is_shutdown_ = true;
    std::unordered_map<void*, InvalidateFn> to_invalidate;
    {
      Lock map_lock(map_mutex_);
      to_invalidate.swap(resources_);
    }
    for (const auto& [key, invalidate_fn] : to_invalidate) {
      invalidate_fn(key);
    }
    on_after_sweep();
  }

 private:
  mutable std::shared_mutex lifecycle_mutex_;
  Mutex map_mutex_;
  std::unordered_map<void*, InvalidateFn> resources_
      IPLR_GUARDED_BY(map_mutex_);
  bool is_shutdown_ = false;

  ResourceTracker(const ResourceTracker&) = delete;
  ResourceTracker& operator=(const ResourceTracker&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_BASE_RESOURCE_TRACKER_H_
