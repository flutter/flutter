// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/external_view_embedder/surface_transaction_router.h"

#include <utility>

#include "flutter/fml/logging.h"

namespace flutter {

SurfaceTransactionRouter::DirectFramesDrainedCallback
SurfaceTransactionRouter::MakePlatformDrainCallback(
    fml::RefPtr<fml::TaskRunner> platform_task_runner,
    std::function<void()> on_drained_on_platform_thread) {
  return [platform_task_runner = std::move(platform_task_runner),
          on_drained = std::move(on_drained_on_platform_thread)](
             const std::weak_ptr<SurfaceTransactionRouter>& weak_router) {
    if (!platform_task_runner || !on_drained) {
      return;
    }
    platform_task_runner->PostTask([weak_router, on_drained]() {
      auto router = weak_router.lock();
      if (!router || router->ArmDirectDrainNotificationIfNeeded()) {
        // Either the router is gone, or a newer direct frame is still
        // uncommitted (e.g. a late Binder exchange consumed a newer arm).
        // Re-arming above ensures that newer direct frame's drain will post a
        // fresh wakeup.
        return;
      }
      on_drained();
    });
  };
}

SurfaceTransactionRouter::SurfaceTransactionRouter(
    DirectFramesDrainedCallback on_direct_frames_drained)
    : on_direct_frames_drained_(std::move(on_direct_frames_drained)) {}

SurfaceTransactionRouter::~SurfaceTransactionRouter() = default;

void SurfaceTransactionRouter::SetFrameRoute(Route route) {
  frame_route_ = route;
}

SurfaceTransactionRouter::Route SurfaceTransactionRouter::GetFrameRoute()
    const {
  return frame_route_;
}

void SurfaceTransactionRouter::OnPlatformFrameSubmitted() {
  uncommitted_platform_frames_.fetch_add(1, std::memory_order_acq_rel);
}

void SurfaceTransactionRouter::OnPlatformFramesCommitted(int32_t count) {
  if (count <= 0) {
    return;
  }
  // Saturate at zero rather than trusting every caller to be paired: a stray
  // commit must not let the count go negative and mask a later submission.
  int32_t current =
      uncommitted_platform_frames_.load(std::memory_order_acquire);
  if (count > current) {
    FML_DLOG(WARNING) << "Committed platform frame count (" << count
                      << ") exceeded uncommitted count (" << current
                      << "); saturating at zero.";
  }
  while (current > 0) {
    const int32_t next = count >= current ? 0 : current - count;
    if (uncommitted_platform_frames_.compare_exchange_weak(
            current, next, std::memory_order_acq_rel,
            std::memory_order_acquire)) {
      break;
    }
  }
}

bool SurfaceTransactionRouter::HasUncommittedPlatformFrames() const {
  return uncommitted_platform_frames_.load(std::memory_order_acquire) > 0;
}

void SurfaceTransactionRouter::OnDirectFrameSubmitted() {
  uncommitted_direct_frames_.fetch_add(1, std::memory_order_acq_rel);
}

void SurfaceTransactionRouter::OnDirectFrameCommitted() {
  int32_t current = uncommitted_direct_frames_.load(std::memory_order_acquire);
  while (true) {
    if (current <= 0) {
      FML_DLOG(WARNING) << "Direct frame commit reported with no uncommitted "
                           "direct frames; saturating at zero.";
      return;
    }
    const int32_t next = current - 1;
    // The four seq_cst operations across OnDirectFrameCommitted (decrement CAS
    // then flag exchange) and ArmDirectDrainNotificationIfNeeded (flag store
    // then count re-load) form a Dekker barrier so no armed wait loses its
    // drain notification.
    if (uncommitted_direct_frames_.compare_exchange_weak(
            current, next, std::memory_order_seq_cst,
            std::memory_order_acquire)) {
      if (next == 0 &&
          notify_on_direct_drain_.exchange(false, std::memory_order_seq_cst) &&
          on_direct_frames_drained_) {
        on_direct_frames_drained_(weak_from_this());
      }
      return;
    }
  }
}

bool SurfaceTransactionRouter::HasUncommittedDirectFrames() const {
  return uncommitted_direct_frames_.load(std::memory_order_acquire) > 0;
}

bool SurfaceTransactionRouter::ArmDirectDrainNotificationIfNeeded() {
  if (uncommitted_direct_frames_.load(std::memory_order_acquire) == 0) {
    return false;
  }
  notify_on_direct_drain_.store(true, std::memory_order_seq_cst);
  if (uncommitted_direct_frames_.load(std::memory_order_seq_cst) == 0) {
    notify_on_direct_drain_.store(false, std::memory_order_release);
    return false;
  }
  return true;
}

void SurfaceTransactionRouter::SetHasPendingOverlaySync(bool pending) {
  has_pending_overlay_sync_.store(pending, std::memory_order_release);
}

bool SurfaceTransactionRouter::HasPendingOverlaySync() const {
  return has_pending_overlay_sync_.load(std::memory_order_acquire);
}

void SurfaceTransactionRouter::OnSurfaceResized() {
  surface_resized_.store(true, std::memory_order_release);
}

bool SurfaceTransactionRouter::ConsumeSurfaceResized() {
  return surface_resized_.exchange(false, std::memory_order_acq_rel);
}

}  // namespace flutter
