// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/vulkan/wrapped_render_target_vk.h"

#include <string>

#include "flutter/fml/logging.h"
#include "impeller/renderer/backend/vulkan/barrier_vk.h"
#include "impeller/renderer/backend/vulkan/command_buffer_vk.h"
#include "impeller/renderer/backend/vulkan/texture_vk.h"
#include "impeller/renderer/command_queue.h"

namespace impeller {

std::optional<RenderTarget> WrapRenderTargetVK(
    const std::shared_ptr<SwapchainTransientsVK>& transients,
    const std::shared_ptr<TextureSourceVK>& image,
    std::string_view label) {
  if (!transients || !image) {
    return std::nullopt;
  }

  auto context = transients->GetContext().lock();
  if (!context) {
    return std::nullopt;
  }

  const auto enable_msaa = transients->IsMSAAEnabled();
  const auto image_desc = image->GetTextureDescriptor();

  std::shared_ptr<Texture> resolve_tex =
      std::make_shared<TextureVK>(context, image);
  resolve_tex->SetLabel("Impeller" + std::string(label) + "Resolve");

  ColorAttachment color0;
  color0.clear_color = Color::DarkSlateGray();
  color0.load_action = LoadAction::kClear;
  if (enable_msaa) {
    color0.texture = transients->GetMSAATexture();
    if (!color0.texture) {
      // The allocation failed. Without this the render target would have no
      // color attachment and fail later, on the raster thread.
      return std::nullopt;
    }
    color0.store_action = StoreAction::kMultisampleResolve;
    color0.resolve_texture = resolve_tex;
  } else {
    color0.texture = resolve_tex;
    color0.store_action = StoreAction::kStore;
  }

  RenderTarget render_target;
  render_target.SetColorAttachment(color0, 0u);
  render_target.SetupDepthStencilAttachments(
      /*context=*/*context,                            //
      /*allocator=*/*context->GetResourceAllocator(),  //
      /*size=*/image_desc.size,                        //
      /*msaa=*/enable_msaa,                            //
      /*label=*/label,                                 //
      /*stencil_attachment_config=*/
      RenderTarget::kDefaultStencilAttachmentConfig,                  //
      /*depth_stencil_texture=*/transients->GetDepthStencilTexture()  //
  );
  return render_target;
}

std::optional<RenderTarget> WrapRenderTargetVK(
    const ContextVK& context,
    const std::shared_ptr<TextureSourceVK>& image,
    std::string_view label,
    bool enable_msaa) {
  if (!image) {
    return std::nullopt;
  }
  auto transients = context.GetSwapchainTransients(
      image->GetTextureDescriptor(), enable_msaa);
  if (!transients) {
    FML_LOG(ERROR) << "Could not get transient attachments for the wrapped "
                      "image.";
    return std::nullopt;
  }
  return WrapRenderTargetVK(transients, image, label);
}

bool TransitionWrappedImageVK(const Context& context,
                              const std::shared_ptr<Texture>& texture,
                              vk::ImageLayout layout) {
  if (!texture) {
    return false;
  }
  const auto& texture_vk = TextureVK::Cast(*texture);
  if (texture_vk.GetLayout() == layout) {
    return true;
  }

  auto cmd_buffer = context.CreateCommandBuffer();
  if (!cmd_buffer) {
    return false;
  }
  auto& cmd_buffer_vk = CommandBufferVK::Cast(*cmd_buffer);
  if (!cmd_buffer_vk.Track(texture)) {
    return false;
  }

  BarrierVK barrier;
  barrier.cmd_buffer = cmd_buffer_vk.GetCommandBuffer();
  barrier.new_layout = layout;
  barrier.src_stage = vk::PipelineStageFlagBits::eColorAttachmentOutput;
  barrier.src_access = vk::AccessFlagBits::eColorAttachmentWrite;
  // Make the writes visible only to the use the layout is for.
  switch (layout) {
    case vk::ImageLayout::eColorAttachmentOptimal:
      barrier.dst_stage = vk::PipelineStageFlagBits::eColorAttachmentOutput;
      barrier.dst_access = vk::AccessFlagBits::eColorAttachmentRead |
                           vk::AccessFlagBits::eColorAttachmentWrite;
      break;
    case vk::ImageLayout::eShaderReadOnlyOptimal:
      barrier.dst_stage = vk::PipelineStageFlagBits::eVertexShader |
                          vk::PipelineStageFlagBits::eFragmentShader |
                          vk::PipelineStageFlagBits::eComputeShader;
      barrier.dst_access = vk::AccessFlagBits::eShaderRead;
      break;
    case vk::ImageLayout::eTransferSrcOptimal:
      barrier.dst_stage = vk::PipelineStageFlagBits::eTransfer;
      barrier.dst_access = vk::AccessFlagBits::eTransferRead;
      break;
    case vk::ImageLayout::ePresentSrcKHR:
      // Presentation makes the writes visible itself.
      barrier.dst_stage = vk::PipelineStageFlagBits::eBottomOfPipe;
      barrier.dst_access = {};
      break;
    default:
      barrier.dst_stage = vk::PipelineStageFlagBits::eAllCommands;
      barrier.dst_access =
          vk::AccessFlagBits::eMemoryRead | vk::AccessFlagBits::eMemoryWrite;
      break;
  }
  if (!texture_vk.SetLayout(barrier)) {
    return false;
  }

  return context.GetCommandQueue()->Submit({std::move(cmd_buffer)}).ok();
}

}  // namespace impeller
