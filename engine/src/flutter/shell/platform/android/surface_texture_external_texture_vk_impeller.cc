// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/surface_texture_external_texture_vk_impeller.h"

#include <GLES2/gl2.h>
#define GL_GLEXT_PROTOTYPES
#include <GLES2/gl2ext.h>

#include "flutter/fml/unique_fd.h"
#include "flutter/impeller/display_list/dl_image_impeller.h"
#include "flutter/impeller/renderer/backend/vulkan/capabilities_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/surface_context_vk.h"
#include "flutter/impeller/renderer/backend/vulkan/texture_vk.h"
#include "flutter/impeller/toolkit/android/hardware_buffer.h"
#include "flutter/shell/platform/android/surface_texture_blit_sync_vk.h"

namespace flutter {

using namespace impeller;

namespace {

// The size, in device pixels, that the frame is copied at for these bounds.
ISize GetCopySize(const Texture::PaintContext& context, const SkRect& bounds) {
  return SurfaceTextureExternalTextureVKImpeller::ComputeTextureSize(
             ToDlRect(bounds), context.canvas->GetMatrix())
      .Max(ISize{1u, 1u});
}

}  // namespace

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

  auto dst_texture = GetCachedTextureSource(surface_context.GetParent(),
                                            GetCopySize(context, bounds));
  if (!dst_texture || !dst_texture->IsValid()) {
    VALIDATION_LOG << "Could not fetch trampoline texture target.";
    return;
  }

  auto current_context = trampoline_->MakeCurrentContext();

  GLuint src_gl_texture = {};
  glGenTextures(1u, &src_gl_texture);
  Attach(src_gl_texture);
  Update();

  SetTextureLayout(context_vk, dst_texture,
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

  SharedHandleVK<vk::Semaphore> blit_semaphore =
      ImportSyncFD(context_vk, blit_fence);
  if (!blit_semaphore) {
    // Either there is no fence, or it could not be imported. In the latter
    // case, wait on the CPU instead.
    WaitForSyncFD(blit_fence);
  }

  SetTextureLayout(context_vk, dst_texture,
                   vk::ImageLayout::eShaderReadOnlyOptimal,
                   LayoutUpdateMode::kAsync, blit_semaphore);

  glDeleteTextures(1u, &src_gl_texture);

  dl_image_ = DlImageImpeller::Make(
      std::make_shared<TextureVK>(surface_context.GetParent(), dst_texture));
}

// |SurfaceTextureExternalTexture|
bool SurfaceTextureExternalTextureVKImpeller::NeedsReprocess(
    const PaintContext& context,
    const SkRect& bounds) const {
  // The frame is copied at its on-screen size, so copy it again if that changed
  // or if the last copy failed.
  return context.canvas &&
         (!cached_texture_source_ ||
          cached_texture_source_->GetTextureDescriptor().size !=
              GetCopySize(context, bounds));
}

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
