// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/surface_texture_external_texture_vk_impeller.h"

#include <poll.h>

#include <cerrno>
#include <chrono>

#include <GLES2/gl2.h>
#define GL_GLEXT_PROTOTYPES
#include <GLES2/gl2ext.h>

#include "flutter/fml/trace_event.h"
#include "flutter/fml/unique_fd.h"
#include "flutter/impeller/display_list/dl_image_impeller.h"
#include "flutter/impeller/renderer/backend/vulkan/capabilities_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/fence_waiter_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/surface_context_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/texture_vk.h"
#include "flutter/impeller/toolkit/android/hardware_buffer.h"

namespace flutter {

using namespace impeller;

SurfaceTextureExternalTextureVKImpeller::
    SurfaceTextureExternalTextureVKImpeller(
        std::shared_ptr<impeller::ContextVK> context,
        int64_t id,
        const fml::jni::ScopedJavaGlobalRef<jobject>& surface_texture,
        const std::shared_ptr<PlatformViewAndroidJNI>& jni_facade)
    : SurfaceTextureExternalTexture(id, surface_texture, jni_facade),
      context_(std::move(context)),
      trampoline_(std::make_shared<glvk::Trampoline>()) {
  is_valid_ = trampoline_->IsValid();
}

SurfaceTextureExternalTextureVKImpeller::
    ~SurfaceTextureExternalTextureVKImpeller() = default;

enum class LayoutUpdateMode {
  kSync,
  kAsync,
};

// Imports a sync file descriptor as a Vulkan semaphore. On success, the
// semaphore takes ownership of the descriptor. On failure, the descriptor is
// left untouched.
static vk::UniqueSemaphore ImportSyncFD(const ContextVK& context,
                                        fml::UniqueFD& fd) {
  if (!fd.is_valid()) {
    return {};
  }
  auto semaphore = context.GetDevice().createSemaphoreUnique({});
  if (semaphore.result != vk::Result::eSuccess) {
    return {};
  }
  context.SetDebugName(*semaphore.value, "GLVKBlitCompleteSemaphore");

  vk::ImportSemaphoreFdInfoKHR import_info;
  import_info.semaphore = *semaphore.value;
  import_info.fd = fd.get();
  import_info.handleType = vk::ExternalSemaphoreHandleTypeFlagBits::eSyncFd;
  // From the spec: Sync FDs can only be imported temporarily.
  import_info.flags = vk::SemaphoreImportFlagBitsKHR::eTemporary;
  const auto result = context.GetDevice().importSemaphoreFdKHR(import_info);
  if (result != vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not import semaphore FD: "
                   << vk::to_string(result);
    return {};
  }
  // From the spec: The application must not perform any operations on the
  // file descriptor after a successful import.
  [[maybe_unused]] auto released = fd.release();
  return std::move(semaphore.value);
}

// Blocks until a sync file descriptor signals. Used as a fallback when it
// cannot be imported into Vulkan.
static void WaitForSyncFD(const fml::UniqueFD& fd) {
  if (!fd.is_valid()) {
    return;
  }
  TRACE_EVENT0("flutter", __FUNCTION__);
  struct pollfd poll_fd = {.fd = fd.get(), .events = POLLIN};
  int result = 0;
  do {
    result = ::poll(&poll_fd, 1, /*timeout=*/1000);
  } while (result == -1 && (errno == EINTR || errno == EAGAIN));
  if (result != 1) {
    VALIDATION_LOG << "Could not wait for OpenGL blit to complete.";
  }
}

static bool SetTextureLayout(const ContextVK& context,
                             const TextureSourceVK* texture,
                             vk::ImageLayout layout,
                             LayoutUpdateMode mode,
                             vk::UniqueSemaphore wait_semaphore = {}) {
  TRACE_EVENT0("flutter", __FUNCTION__);
  if (!texture) {
    return true;
  }
  auto command_buffer = context.CreateCommandBuffer();
  if (!command_buffer) {
    VALIDATION_LOG
        << "Could not create command buffer for texture layout update.";
    return false;
  }
  command_buffer->SetLabel("GLVKTextureLayoutUpdateCB");
  const CommandBufferVK& encoder = CommandBufferVK::Cast(*command_buffer);
  const auto command_buffer_vk = encoder.GetCommandBuffer();

  BarrierVK barrier;
  barrier.cmd_buffer = command_buffer_vk;
  barrier.new_layout = layout;
  barrier.src_stage = vk::PipelineStageFlagBits::eColorAttachmentOutput |
                      impeller::vk::PipelineStageFlagBits::eFragmentShader;
  barrier.src_access = vk::AccessFlagBits::eColorAttachmentWrite |
                       vk::AccessFlagBits::eShaderRead;
  barrier.dst_stage = impeller::vk::PipelineStageFlagBits::eFragmentShader;
  barrier.dst_access = vk::AccessFlagBits::eShaderRead;

  if (!texture->SetLayout(barrier).ok()) {
    VALIDATION_LOG << "Could not encoder layout transition.";
    return false;
  }

  encoder.EndCommandBuffer();

  vk::SubmitInfo submit_info;
  submit_info.setCommandBuffers(command_buffer_vk);

  // Wait on the semaphore at the stages in the barrier's first scope. This
  // chains the semaphore, the layout transition, and later shader reads.
  const vk::PipelineStageFlags wait_stage = barrier.src_stage;
  // The submit info points at this handle rather than copying it. Keep a copy
  // here, because `wait_semaphore` is moved from (and nulled) before the
  // asynchronous submission.
  const vk::Semaphore raw_wait_semaphore = wait_semaphore.get();
  if (raw_wait_semaphore) {
    submit_info.setWaitSemaphores(raw_wait_semaphore);
    submit_info.setWaitDstStageMask(wait_stage);
  }

  auto fence_pair =
      context.GetDevice().createFenceUnique(vk::FenceCreateFlags{});
  if (fence_pair.result != impeller::vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not create fence.";
    return false;
  }
  vk::UniqueFence fence = std::move(fence_pair.value);

  if (mode == LayoutUpdateMode::kAsync) {
    // The command buffer and semaphore must outlive the submission, so release
    // them only once the fence signals.
    auto submit = [&](vk::Fence submit_fence) -> absl::Status {
      if (context.GetGraphicsQueue()->Submit(submit_info, submit_fence) !=
          vk::Result::eSuccess) {
        return absl::InternalError("Could not submit layout transition.");
      }
      return absl::OkStatus();
    };
    auto shared_semaphore =
        std::make_shared<vk::UniqueSemaphore>(std::move(wait_semaphore));
    auto status = context.GetFenceWaiter()->AddFence(
        std::move(fence), submit, [command_buffer, shared_semaphore]() mutable {
          shared_semaphore.reset();
          command_buffer.reset();
        });
    if (!status.ok()) {
      VALIDATION_LOG << "Could not submit layout transition: " << status;
      return false;
    }
    return true;
  }

  if (context.GetGraphicsQueue()->Submit(submit_info, fence.get()) !=
      impeller::vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not submit layout transition fence.";
    return false;
  }

  using namespace std::chrono_literals;

  if (context.GetDevice().waitForFences(
          fence.get(),                                                      //
          VK_TRUE,                                                          //
          std::chrono::duration_cast<std::chrono::nanoseconds>(1s).count()  //
          ) != impeller::vk::Result::eSuccess) {
    VALIDATION_LOG << "Could not perform sync wait on fence.";
    return false;
  }

  return true;
}

// |SurfaceTextureExternalTexture|
void SurfaceTextureExternalTextureVKImpeller::ProcessFrame(
    PaintContext& context,
    const SkRect& bounds) {
  if (!is_valid_ || !context.aiks_context) {
    VALIDATION_LOG << "Invalid external texture.";
    return;
  }
  const auto& surface_context =
      SurfaceContextVK::Cast(*context.aiks_context->GetContext());
  const auto& context_vk = ContextVK::Cast(*surface_context.GetParent());

  auto dst_texture = GetCachedTextureSource(
      surface_context.GetParent(),
      ComputeTextureSize(ToDlRect(bounds), context.canvas->GetMatrix()));
  if (!dst_texture || !dst_texture->IsValid()) {
    VALIDATION_LOG << "Could not fetch trampoline texture target.";
    return;
  }

  auto current_context = trampoline_->MakeCurrentContext();

  GLuint src_gl_texture = {};
  glGenTextures(1u, &src_gl_texture);
  Attach(src_gl_texture);
  Update();

  SetTextureLayout(context_vk, dst_texture.get(),
                   vk::ImageLayout::eColorAttachmentOptimal,
                   LayoutUpdateMode::kSync);

  impeller::Matrix uv_transformation;
  GetCurrentUVTransformation().getColMajor(
      reinterpret_cast<SkScalar*>(&uv_transformation));

  glvk::Trampoline::GLTextureInfo src_texture;
  src_texture.texture = src_gl_texture;
  src_texture.target = GL_TEXTURE_EXTERNAL_OES;
  src_texture.uv_transformation = uv_transformation;

  // Vulkan must not sample the texture before the OpenGL blit completes. If
  // Vulkan can import sync file descriptors, wait on the blit on the GPU.
  // Otherwise, the trampoline blocks until the blit completes.
  const bool can_import_sync_fd =
      CapabilitiesVK::Cast(*context_vk.GetCapabilities())
          .SupportsExternalSemaphoreExtensions();
  fml::UniqueFD blit_fence;
  if (!trampoline_->BlitTextureOpenGLToVulkan(
          src_texture, *dst_texture,
          can_import_sync_fd ? &blit_fence : nullptr)) {
    VALIDATION_LOG << "Texture copy failed.";
  }

  vk::UniqueSemaphore blit_semaphore = ImportSyncFD(context_vk, blit_fence);
  if (!blit_semaphore) {
    // Either there is no fence, or it could not be imported. In the latter
    // case, wait on the CPU instead.
    WaitForSyncFD(blit_fence);
  }

  SetTextureLayout(context_vk, dst_texture.get(),
                   vk::ImageLayout::eShaderReadOnlyOptimal,
                   LayoutUpdateMode::kAsync, std::move(blit_semaphore));

  glDeleteTextures(1u, &src_gl_texture);

  dl_image_ = DlImageImpeller::Make(
      std::make_shared<TextureVK>(surface_context.GetParent(), dst_texture));
}

// |SurfaceTextureExternalTexture|
void SurfaceTextureExternalTextureVKImpeller::Detach() {
  // Detaching from the underlying surface texture requires a context to be
  // current. On the other hand, the texture source is a pure Vulkan construct
  // and has no EGL related requirements.
  auto context = trampoline_->MakeCurrentContext();
  SurfaceTextureExternalTexture::Detach();
  cached_texture_source_.reset();
}

impeller::ISize SurfaceTextureExternalTextureVKImpeller::ComputeTextureSize(
    const DlRect& bounds,
    const DlMatrix& matrix) {
  // Round rather than truncate. Under a fractional translation (for example,
  // while scrolling), floating point error can produce a mapped size such as
  // 891.99994 for a 892 pixel tall texture. Truncating that would make the
  // size alternate between frames and reallocate the intermediate texture
  // each time. See https://github.com/flutter/flutter/issues/197775.
  const DlRect transformed = bounds.TransformAndClipBounds(matrix);
  // Converting a non-finite size to integers is undefined behavior.
  if (!transformed.IsFinite()) {
    return {};
  }
  return impeller::ISize(transformed.GetSize().Round());
}

std::shared_ptr<impeller::AHBTextureSourceVK>
SurfaceTextureExternalTextureVKImpeller::GetCachedTextureSource(
    const std::shared_ptr<Context>& context,
    const impeller::ISize& size) {
  if (cached_texture_source_ &&
      cached_texture_source_->GetTextureDescriptor().size == size) {
    return cached_texture_source_;
  }
  cached_texture_source_ = nullptr;

  android::HardwareBufferDescriptor ahb_descriptor;
  ahb_descriptor.format = android::HardwareBufferFormat::kR8G8B8A8UNormInt;
  ahb_descriptor.size = size.Max(ISize{1u, 1u});
  ahb_descriptor.usage =
      android::HardwareBufferUsageFlags::kFrameBufferAttachment |
      android::HardwareBufferUsageFlags::kSampledImage;

  if (!ahb_descriptor.IsAllocatable()) {
    VALIDATION_LOG << "Invalid hardware buffer texture descriptor.";
    return nullptr;
  }

  auto ahb = std::make_unique<android::HardwareBuffer>(ahb_descriptor);
  if (!ahb->IsValid()) {
    VALIDATION_LOG << "Could not allocate hardware buffer.";
    return nullptr;
  }

  auto texture_source =
      std::make_shared<AHBTextureSourceVK>(context, std::move(ahb), false);

  if (!texture_source->IsValid()) {
    VALIDATION_LOG << "Could not create trampoline texture source.";
    return nullptr;
  }
  cached_texture_source_ = std::move(texture_source);
  return cached_texture_source_;
}

// |SurfaceTextureExternalTexture|
void SurfaceTextureExternalTextureVKImpeller::DrawFrame(
    PaintContext& context,
    const SkRect& bounds,
    const DlImageSampling sampling) const {
  context.canvas->DrawImageRect(dl_image_, ToDlRect(bounds), sampling,
                                context.paint);
}

}  // namespace flutter
