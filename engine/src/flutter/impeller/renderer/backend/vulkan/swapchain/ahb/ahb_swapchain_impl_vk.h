// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_AHB_AHB_SWAPCHAIN_IMPL_VK_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_AHB_AHB_SWAPCHAIN_IMPL_VK_H_

#include <atomic>
#include <cstdint>
#include <memory>
#include <unordered_map>
#include <vector>

#include "flutter/fml/closure.h"
#include "flutter/fml/synchronization/waitable_event.h"
#include "impeller/base/thread.h"
#include "impeller/core/gpu_submission_tracker.h"
#include "impeller/renderer/backend/vulkan/android/ahb_texture_source_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/ahb/ahb_texture_pool_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/ahb/external_semaphore_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/swapchain_transients_vk.h"
#include "impeller/renderer/surface.h"
#include "impeller/toolkit/android/hardware_buffer.h"
#include "impeller/toolkit/android/surface_control.h"
#include "impeller/toolkit/android/surface_transaction.h"
#include "vulkan/vulkan_handles.hpp"

namespace impeller {

using CreateTransactionCB = std::function<android::SurfaceTransaction()>;

/// The maximum number of frames the GPU may still be rendering at once.
static constexpr const size_t kMaxFramesInFlight = 2u;

/// The maximum number of presented frames that may be waiting for their
/// transaction to complete. When this limit is reached, new frames are skipped
/// until a transaction completes.
///
/// This bounds the images allocated while transactions are not being applied,
/// for example while the display is off.
static constexpr const uint64_t kMaxOutstandingPresents = 10u;

struct AHBFrameSynchronizerVK {
  std::shared_ptr<fml::ManualResetWaitableEvent> pending_frame_completion;
  vk::UniqueSemaphore render_ready = {};
  std::shared_ptr<ExternalSemaphoreVK> present_ready;
  PendingGpuSubmission pending_submission;
  std::shared_ptr<CommandBuffer> final_cmd_buffer;
  bool has_onscreen = false;

  AHBFrameSynchronizerVK();

  ~AHBFrameSynchronizerVK();

  void ResetOnscreenState();

  void WaitForFence();
};

//------------------------------------------------------------------------------
/// @brief      The implementation of a swapchain at a specific size. Resizes to
///             the surface will cause the instance of the swapchain impl at
///             that size to be discarded along with all its caches and
///             transients.
///
class AHBSwapchainImplVK final
    : public std::enable_shared_from_this<AHBSwapchainImplVK> {
 public:
  //----------------------------------------------------------------------------
  /// @brief      Create a swapchain of a specific size whose images will be
  ///             presented to the provided surface control.
  ///
  /// @param[in]  context          The context whose allocators will be used to
  ///                              create swapchain image resources.
  /// @param[in]  surface_control  The surface control to which the swapchain
  ///                              images will be presented.
  /// @param[in]  size             The size of the swapchain images. This is
  ///                              constant for the lifecycle of the swapchain
  ///                              impl.
  /// @param[in]  enable_msaa      If the swapchain images will be presented
  ///                              using a render target that enables MSAA. This
  ///                              allows for additional caching of transients.
  ///
  /// @return     A valid swapchain impl if one can be created. `nullptr`
  ///             otherwise.
  ///
  static std::shared_ptr<AHBSwapchainImplVK> Create(
      const std::weak_ptr<Context>& context,
      std::weak_ptr<android::SurfaceControl> surface_control,
      const CreateTransactionCB& cb,
      const ISize& size,
      bool enable_msaa);

  ~AHBSwapchainImplVK();

  AHBSwapchainImplVK(const AHBSwapchainImplVK&) = delete;

  AHBSwapchainImplVK& operator=(const AHBSwapchainImplVK&) = delete;

  //----------------------------------------------------------------------------
  /// @return     The size of the swapchain images that will be displayed on the
  ///             surface control.
  ///
  const ISize& GetSize() const;

  //----------------------------------------------------------------------------
  /// @return     If the swapchain impl is valid. If it is not, the instance
  ///             must be discarded. There is no error recovery.
  ///
  bool IsValid() const;

  //----------------------------------------------------------------------------
  /// @brief      Get the descriptor used to create the hardware buffers that
  ///             will be displayed on the surface control.
  ///
  /// @return     The descriptor.
  ///
  const android::HardwareBufferDescriptor& GetDescriptor() const;

  //----------------------------------------------------------------------------
  /// @brief      Acquire the next surface that can be used to present to the
  ///             swapchain.
  ///
  /// @return     A surface if one can be created. If one cannot be created, it
  ///             is likely due to resource exhaustion, or because
  ///             `kMaxOutstandingPresents` presents are outstanding.
  ///
  std::unique_ptr<Surface> AcquireNextDrawable();

  void AddFinalCommandBuffer(std::shared_ptr<CommandBuffer> cmd_buffer);

 private:
  using AutoSemaSignaler = std::shared_ptr<fml::ScopedCleanupClosure>;

  std::weak_ptr<android::SurfaceControl> surface_control_;
  android::HardwareBufferDescriptor desc_;
  std::shared_ptr<AHBTexturePoolVK> pool_;
  std::shared_ptr<SwapchainTransientsVK> transients_;

  struct PendingBorrowedPresent {
    uint64_t registry_handle = 0;
    fml::UniqueFD cancel_fence;
    bool requires_fence_on_cancel = false;
  };

  // Guards `currently_displayed_texture_`, `last_completed_present_id_`,
  // `in_flight_textures_`, and `pending_borrowed_presents_`.
  Mutex currently_displayed_texture_mutex_;
  std::shared_ptr<AHBTextureSourceVK> currently_displayed_texture_
      IPLR_GUARDED_BY(currently_displayed_texture_mutex_);
  // Only written while holding currently_displayed_texture_mutex_ (so it stays
  // consistent with currently_displayed_texture_).
  uint64_t last_completed_present_id_
      IPLR_GUARDED_BY(currently_displayed_texture_mutex_) = 0;
  std::vector<std::shared_ptr<AHBTextureSourceVK>> in_flight_textures_
      IPLR_GUARDED_BY(currently_displayed_texture_mutex_);
  // Owned cancellation state for pending borrowed transactions, keyed by
  // `present_id`. Keeping the duplicated acquire fence and registry handle here
  // ensures swapchain destruction closes all FDs and unregisters all pending
  // tokens immediately if a window tears down before applyTransactionOnDraw
  // commits.
  std::unordered_map<uint64_t, PendingBorrowedPresent>
      pending_borrowed_presents_
          IPLR_GUARDED_BY(currently_displayed_texture_mutex_);
  // Counts presents whose SurfaceTransaction has neither completed nor been
  // canceled. Read on the raster thread in AcquireNextDrawable without taking
  // the lock.
  std::atomic<uint64_t> outstanding_presents_{0};

  std::vector<std::unique_ptr<AHBFrameSynchronizerVK>> frame_data_;
  size_t frame_index_ = 0;
  uint64_t next_present_id_ = 1;
  CreateTransactionCB cb_;
  bool is_valid_ = false;

  explicit AHBSwapchainImplVK(
      const std::weak_ptr<Context>& context,
      std::weak_ptr<android::SurfaceControl> surface_control,
      const CreateTransactionCB& cb,
      const ISize& size,
      bool enable_msaa);

  bool Present(const std::shared_ptr<AHBTextureSourceVK>& texture,
               size_t frame_index);

  void WaitIdle() const;

  vk::UniqueSemaphore CreateRenderReadySemaphore(
      const std::shared_ptr<fml::UniqueFD>& fd) const;

  bool ImportRenderReady(
      const std::shared_ptr<fml::UniqueFD>& render_ready_fence,
      const std::shared_ptr<AHBTextureSourceVK>& texture);

  std::shared_ptr<ExternalSemaphoreVK> SubmitSignalForPresentReady(
      const std::shared_ptr<AHBTextureSourceVK>& texture,
      size_t frame_index) const;

  void OnTextureUpdatedOnSurfaceControl(
      const std::weak_ptr<AHBTextureSourceVK>& weak_texture,
      ASurfaceTransactionStats* stats,
      uint64_t present_id);

  void OnTexturePresentationCanceled(
      const std::weak_ptr<AHBTextureSourceVK>& weak_texture,
      uint64_t present_id);
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_VULKAN_SWAPCHAIN_AHB_AHB_SWAPCHAIN_IMPL_VK_H_
