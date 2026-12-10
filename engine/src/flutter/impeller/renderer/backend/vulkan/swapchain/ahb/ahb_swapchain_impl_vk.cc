// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/swapchain/ahb/ahb_swapchain_impl_vk.h"

#include "fml/closure.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "impeller/renderer/backend/vulkan/gpu_tracer_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/ahb/ahb_formats.h"
#include "impeller/renderer/backend/vulkan/swapchain/ahb/external_semaphore_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/surface_vk.h"
#include "impeller/renderer/backend/vulkan/swapchain/swapchain_vk.h"
#include "impeller/toolkit/android/surface_transaction.h"
#include "impeller/toolkit/android/surface_transaction_stats.h"

namespace impeller {

static TextureDescriptor ToSwapchainTextureDescriptor(
    const android::HardwareBufferDescriptor& ahb_desc) {
  TextureDescriptor desc;
  desc.storage_mode = StorageMode::kDevicePrivate;
  desc.type = TextureType::kTexture2D;
  desc.format = ToPixelFormat(ahb_desc.format);
  desc.size = ahb_desc.size;
  desc.mip_count = 1u;
  desc.usage = TextureUsage::kRenderTarget;
  desc.sample_count = SampleCount::kCount1;
  desc.compression_type = CompressionType::kLossless;
  return desc;
}

AHBFrameSynchronizerVK::AHBFrameSynchronizerVK(const vk::Device& device) {
  auto acquire_res = device.createFenceUnique({});
  if (acquire_res.result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not create synchronizer.";
    return;
  }
  acquire = std::move(acquire_res.value);
  is_valid = true;
}

AHBFrameSynchronizerVK::~AHBFrameSynchronizerVK() = default;

bool AHBFrameSynchronizerVK::IsValid() const {
  return is_valid;
}

void AHBFrameSynchronizerVK::ResetOnscreenState() {
  has_onscreen = false;
  final_cmd_buffer.reset();
  pending_submission.Complete();
}

bool AHBFrameSynchronizerVK::WaitForFence(const vk::Device& device) {
  if (!acquire_fence_pending) {
    ResetOnscreenState();
    return true;
  }
  if (auto result = device.waitForFences(
          *acquire,                             // fence
          true,                                 // wait all
          std::numeric_limits<uint64_t>::max()  // timeout (ns)
      );
      result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Fence wait failed: " << vk::to_string(result);
    return false;
  }
  acquire_fence_pending = false;
  ResetOnscreenState();
  if (auto result = device.resetFences(*acquire);
      result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not reset fence: " << vk::to_string(result);
    return false;
  }
  return true;
}

std::shared_ptr<AHBSwapchainImplVK> AHBSwapchainImplVK::Create(
    const std::weak_ptr<Context>& context,
    std::weak_ptr<android::SurfaceControl> surface_control,
    const CreateTransactionCB& cb,
    const ISize& size,
    bool enable_msaa) {
  auto impl = std::shared_ptr<AHBSwapchainImplVK>(new AHBSwapchainImplVK(
      context, std::move(surface_control), cb, size, enable_msaa));
  return impl->IsValid() ? impl : nullptr;
}

AHBSwapchainImplVK::AHBSwapchainImplVK(
    const std::weak_ptr<Context>& context,
    std::weak_ptr<android::SurfaceControl> surface_control,
    const CreateTransactionCB& cb,
    const ISize& size,
    bool enable_msaa)
    : surface_control_(std::move(surface_control)), cb_(cb) {
  desc_ = android::HardwareBufferDescriptor::MakeForSwapchainImage(size);
  pool_ = std::make_shared<AHBTexturePoolVK>(context, desc_);
  if (!pool_->IsValid()) {
    return;
  }
  transients_ = std::make_shared<SwapchainTransientsVK>(
      context, ToSwapchainTextureDescriptor(desc_), enable_msaa);

  auto context_strong = context.lock();
  if (!context_strong) {
    return;
  }
  auto& context_vk = ContextVK::Cast(*context_strong);
  for (auto i = 0u; i < kMaxFramesInFlight; i++) {
    auto sync = std::make_unique<AHBFrameSynchronizerVK>(
        context_vk.GetDeviceHolder()->GetDevice());
    if (!sync->IsValid()) {
      return;
    }
    frame_data_.push_back(std::move(sync));
  }

  auto control = surface_control_.lock();
  is_valid_ = control && control->IsValid();
}

AHBSwapchainImplVK::~AHBSwapchainImplVK() {
  // Ensure that the Vulkan device is idle before destroying objects that the
  // device may have been using.
  WaitIdle();
}

const ISize& AHBSwapchainImplVK::GetSize() const {
  return desc_.size;
}

bool AHBSwapchainImplVK::IsValid() const {
  return is_valid_;
}

const android::HardwareBufferDescriptor& AHBSwapchainImplVK::GetDescriptor()
    const {
  return desc_;
}

void AHBSwapchainImplVK::WaitIdle() const {
  if (transients_) {
    if (auto context = transients_->GetContext().lock()) {
      auto result = ContextVK::Cast(*context).WaitIdle();
      if (result != vk::Result::eSuccess) {
        FML_LOG(INFO) << "Device waitIdle failed: " << vk::to_string(result);
      }
    }
  }
}

std::unique_ptr<Surface> AHBSwapchainImplVK::AcquireNextDrawable() {
  auto context = transients_->GetContext().lock();
  if (!context) {
    return nullptr;
  }

  // If too many presents are still waiting for their transaction to complete
  // (e.g. the display is off), skip the frame instead of allocating another
  // image.
  const uint64_t last_present_id = next_present_id_ - 1;
  const uint64_t outstanding_presents =
      last_present_id -
      last_completed_present_id_.load(std::memory_order_relaxed);
  if (outstanding_presents >= kMaxOutstandingPresents) {
    return nullptr;
  }

  frame_index_ = (frame_index_ + 1) % kMaxFramesInFlight;

  if (!frame_data_[frame_index_]->WaitForFence(
          ContextVK::Cast(*context).GetDevice())) {
    return nullptr;
  }

  if (!is_valid_) {
    return nullptr;
  }

  auto pool_entry = pool_->Pop();

  if (!pool_entry.IsValid()) {
    VALIDATION_LOG << "Could not create AHB texture source.";
    return nullptr;
  }

  // Import the render ready semaphore that will block onscreen rendering until
  // it is ready.
  if (!ImportRenderReady(pool_entry.render_ready_fence, pool_entry.texture)) {
    VALIDATION_LOG << "Could wait on render ready fence.";
    return nullptr;
  }

  ContextVK::Cast(*context).GetGPUTracer()->MarkFrameStart();

  size_t frame_index = frame_index_;
  auto surface = SurfaceVK::WrapSwapchainImage(
      transients_, pool_entry.texture,
      [weak = weak_from_this(), texture = pool_entry.texture, frame_index]() {
        auto thiz = weak.lock();
        if (!thiz) {
          VALIDATION_LOG << "Swapchain died before image could be presented.";
          return false;
        }
        return thiz->Present(texture, frame_index);
      });

  if (!surface) {
    return nullptr;
  }

  return surface;
}

bool AHBSwapchainImplVK::Present(
    const std::shared_ptr<AHBTextureSourceVK>& texture,
    size_t frame_index) {
  fml::ScopedCleanupClosure mark_frame_end([&transients = transients_]() {
    auto context = transients->GetContext().lock();
    if (context) {
      ContextVK::Cast(*context).GetGPUTracer()->MarkFrameEnd();
    }
  });
  if (frame_index >= frame_data_.size()) {
    return false;
  }
  auto& sync = frame_data_[frame_index];
  fml::ScopedCleanupClosure cancel_pending(
      [&sync]() { sync->ResetOnscreenState(); });

  auto control = surface_control_.lock();
  if (!control || !control->IsValid()) {
    VALIDATION_LOG << "Surface control died before swapchain image could be "
                      "presented.";
    return false;
  }

  if (!texture) {
    return false;
  }

  auto present_ready = SubmitSignalForPresentReady(texture, frame_index);

  if (!present_ready) {
    VALIDATION_LOG << "Could not submit completion signal.";
    return false;
  }
  cancel_pending.Release();

  android::SurfaceTransaction transaction =
      (cb_) ? cb_() : impeller::android::SurfaceTransaction();
  if (!transaction.SetContents(control.get(),               //
                               texture->GetBackingStore(),  //
                               present_ready->CreateFD()    //
                               )) {
    VALIDATION_LOG << "Could not set swapchain image contents on the surface "
                      "control.";
    return false;
  }
  const uint64_t present_id = next_present_id_++;
  return transaction.Apply([texture, present_id, weak = weak_from_this()](
                               ASurfaceTransactionStats* stats) {
    auto thiz = weak.lock();
    if (!thiz) {
      return;
    }
    thiz->OnTextureUpdatedOnSurfaceControl(texture, stats, present_id);
  });
}

void AHBSwapchainImplVK::AddFinalCommandBuffer(
    std::shared_ptr<CommandBuffer> cmd_buffer) {
  auto& sync = frame_data_[frame_index_];
  sync->final_cmd_buffer = std::move(cmd_buffer);
  sync->has_onscreen = true;
  // Record before RenderToTarget calls HostBuffer::Reset(), which runs before
  // Present().
  if (auto context = transients_->GetContext().lock()) {
    sync->pending_submission = PendingGpuSubmission(
        ContextVK::Cast(*context).GetMutableSubmissionTracker());
  }
}

std::shared_ptr<ExternalSemaphoreVK>
AHBSwapchainImplVK::SubmitSignalForPresentReady(
    const std::shared_ptr<AHBTextureSourceVK>& texture,
    size_t frame_index) const {
  auto context = transients_->GetContext().lock();
  if (!context) {
    return nullptr;
  }

  auto present_ready = std::make_shared<ExternalSemaphoreVK>(context);
  if (!present_ready || !present_ready->IsValid()) {
    return nullptr;
  }

  auto& sync = frame_data_[frame_index];
  if (!sync->has_onscreen || !sync->final_cmd_buffer) {
    return nullptr;
  }
  sync->has_onscreen = false;
  auto command_buffer = sync->final_cmd_buffer;
  CommandBufferVK& command_buffer_vk = CommandBufferVK::Cast(*command_buffer);
  const auto command_encoder_vk = command_buffer_vk.GetCommandBuffer();
  if (!command_buffer_vk.EndCommandBuffer()) {
    return nullptr;
  }
  sync->present_ready = present_ready;

  vk::SubmitInfo submit_info;
  vk::PipelineStageFlags wait_stage =
      vk::PipelineStageFlagBits::eColorAttachmentOutput;
  if (sync->render_ready) {
    submit_info.setPWaitSemaphores(&sync->render_ready.get());
    submit_info.setWaitSemaphoreCount(1);
    submit_info.setWaitDstStageMask(wait_stage);
  }
  submit_info.setCommandBuffers(command_encoder_vk);
  submit_info.setPSignalSemaphores(&sync->present_ready->GetHandle());
  submit_info.setSignalSemaphoreCount(1);

  const auto& context_vk = ContextVK::Cast(*context);
  auto result =
      context_vk.GetGraphicsQueue()->Submit(submit_info, *sync->acquire);
  if (result != vk::Result::eSuccess) {
    return nullptr;
  }
  sync->acquire_fence_pending = true;
  TrackSwapchainSubmissionWithFenceWaiter(context_vk, sync->pending_submission);
  context_vk.GetGPUTracer()->ReleaseCommandBufferOnFence(context_vk,
                                                         command_buffer_vk);
  return present_ready;
}

vk::UniqueSemaphore AHBSwapchainImplVK::CreateRenderReadySemaphore(
    const std::shared_ptr<fml::UniqueFD>& fd) const {
  if (!fd->is_valid()) {
    return {};
  }

  auto context = transients_->GetContext().lock();
  if (!context) {
    return {};
  }

  const auto& context_vk = ContextVK::Cast(*context);
  const auto& device = context_vk.GetDevice();

  auto signal_wait = device.createSemaphoreUnique({});
  if (signal_wait.result != vk::Result::eSuccess) {
    return {};
  }

  context_vk.SetDebugName(*signal_wait.value, "AHBRenderReadySemaphore");

  vk::ImportSemaphoreFdInfoKHR import_info;
  import_info.semaphore = *signal_wait.value;
  import_info.fd = fd->get();
  import_info.handleType = vk::ExternalSemaphoreHandleTypeFlagBits::eSyncFd;
  // From the spec: Sync FDs can only be imported temporarily.
  import_info.flags = vk::SemaphoreImportFlagBitsKHR::eTemporary;

  const auto import_result = device.importSemaphoreFdKHR(import_info);

  if (import_result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not import semaphore FD: "
                   << vk::to_string(import_result);
    return {};
  }

  // From the spec: Importing a semaphore payload from a file descriptor
  // transfers ownership of the file descriptor from the application to the
  // Vulkan implementation. The application must not perform any operations on
  // the file descriptor after a successful import.
  [[maybe_unused]] auto released = fd->release();

  return std::move(signal_wait.value);
}

bool AHBSwapchainImplVK::ImportRenderReady(
    const std::shared_ptr<fml::UniqueFD>& render_ready_fence,
    const std::shared_ptr<AHBTextureSourceVK>& texture) {
  auto context = transients_->GetContext().lock();
  if (!context) {
    return false;
  }

  // If there is no render ready fence, we are already ready to render into
  // the texture. There is nothing more to do.
  if (!render_ready_fence || !render_ready_fence->is_valid()) {
    frame_data_[frame_index_]->render_ready = {};
    return true;
  }

  auto semaphore = CreateRenderReadySemaphore(render_ready_fence);
  if (!semaphore) {
    return false;
  }
  // This semaphore will be later used to block the onscreen render pass
  // from starting until the system is done reading the onscreen.
  frame_data_[frame_index_]->render_ready = std::move(semaphore);
  return true;
}

void AHBSwapchainImplVK::OnTextureUpdatedOnSurfaceControl(
    std::shared_ptr<AHBTextureSourceVK> texture,
    ASurfaceTransactionStats* stats,
    uint64_t present_id) {
  auto control = surface_control_.lock();
  if (!control) {
    return;
  }

  // Ask for an FD that gets signaled when the previous buffer is released. This
  // can be invalid if there is no wait necessary.
  auto render_ready_fence =
      android::CreatePreviousReleaseFence(*control, stats);

  // The transaction completion indicates that the surface control now
  // references the hardware buffer. We can recycle the previous set buffer
  // safely.
  //
  // When two transactions on the same SurfaceControl are merged before a
  // single Choreographer draw (for example via
  // ViewRootImpl.applyTransactionOnDraw), the later transaction's buffer
  // overwrites the earlier one, but Android's SurfaceComposerClient retains
  // both transaction completion callbacks in an unordered set and may invoke
  // the newer callback before the older, superseded callback. Track the
  // monotonic present ID so a superseded callback recycles its own dropped
  // texture directly instead of displacing the currently displayed texture.
  Lock lock(currently_displayed_texture_mutex_);
  if (present_id > last_completed_present_id_.load(std::memory_order_relaxed)) {
    last_completed_present_id_.store(present_id, std::memory_order_relaxed);
    auto old_texture = currently_displayed_texture_;
    currently_displayed_texture_ = std::move(texture);
    pool_->Push(std::move(old_texture), std::move(render_ready_fence));
  } else {
    pool_->Push(std::move(texture), std::move(render_ready_fence));
  }
}

}  // namespace impeller
