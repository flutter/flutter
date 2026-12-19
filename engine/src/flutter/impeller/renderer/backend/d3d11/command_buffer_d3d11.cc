// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/command_buffer_d3d11.h"

#include <mutex>

#include "impeller/renderer/backend/d3d11/blit_pass_d3d11.h"
#include "impeller/renderer/backend/d3d11/context_d3d11.h"
#include "impeller/renderer/backend/d3d11/render_pass_d3d11.h"
#include "impeller/renderer/render_target.h"

namespace impeller {

CommandBufferD3D11::CommandBufferD3D11(std::weak_ptr<const Context> context)
    : CommandBuffer(std::move(context)) {}

CommandBufferD3D11::~CommandBufferD3D11() = default;

// |CommandBuffer|
void CommandBufferD3D11::SetLabel(std::string_view label) const {}

// |CommandBuffer|
bool CommandBufferD3D11::IsValid() const {
  return true;
}

// |CommandBuffer|
bool CommandBufferD3D11::OnSubmitCommands(CompletionCallback callback) {
  // All commands have already been executed on the immediate context when
  // their passes were encoded.
  auto context = context_.lock();
  if (!context) {
    if (callback) {
      callback(CommandBuffer::Status::kError);
    }
    return false;
  }
  const auto& context_d3d11 = ContextD3D11::Cast(*context);
  {
    std::scoped_lock lock(context_d3d11.GetDeviceContextMutex());
    context_d3d11.GetDeviceContext()->Flush();
  }
  context_d3d11.FlushDebugMessages();
  if (callback) {
    callback(CommandBuffer::Status::kCompleted);
  }
  return true;
}

// |CommandBuffer|
void CommandBufferD3D11::OnWaitUntilCompleted() {
  // Readbacks are synchronous so there is nothing to wait for.
}

// |CommandBuffer|
void CommandBufferD3D11::OnWaitUntilScheduled() {
  auto context = context_.lock();
  if (!context) {
    return;
  }
  const auto& context_d3d11 = ContextD3D11::Cast(*context);
  std::scoped_lock lock(context_d3d11.GetDeviceContextMutex());
  context_d3d11.GetDeviceContext()->Flush();
}

// |CommandBuffer|
std::shared_ptr<RenderPass> CommandBufferD3D11::OnCreateRenderPass(
    RenderTarget target) {
  auto context = context_.lock();
  if (!context) {
    return nullptr;
  }
  std::shared_ptr<RenderPass> pass = std::shared_ptr<RenderPassD3D11>(
      new RenderPassD3D11(std::move(context), target));
  if (!pass->IsValid()) {
    return nullptr;
  }
  return pass;
}

// |CommandBuffer|
std::shared_ptr<BlitPass> CommandBufferD3D11::OnCreateBlitPass() {
  auto context = context_.lock();
  if (!context) {
    return nullptr;
  }
  std::shared_ptr<BlitPass> pass =
      std::shared_ptr<BlitPassD3D11>(new BlitPassD3D11(
          std::static_pointer_cast<const ContextD3D11>(std::move(context))));
  if (!pass->IsValid()) {
    return nullptr;
  }
  return pass;
}

// |CommandBuffer|
std::shared_ptr<ComputePass> CommandBufferD3D11::OnCreateComputePass() {
  return nullptr;
}

}  // namespace impeller
