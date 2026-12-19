// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_COMMAND_BUFFER_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_COMMAND_BUFFER_D3D11_H_

#include <memory>

#include "impeller/renderer/command_buffer.h"

namespace impeller {

class ContextD3D11;

//------------------------------------------------------------------------------
/// @brief      A command buffer for the D3D11 backend.
///
///             Render and blit passes execute their commands on the immediate
///             context when they are encoded. Submission therefore only
///             flushes the immediate context and reports completion.
///
class CommandBufferD3D11 final : public CommandBuffer {
 public:
  // |CommandBuffer|
  ~CommandBufferD3D11() override;

 private:
  friend class ContextD3D11;

  explicit CommandBufferD3D11(std::weak_ptr<const Context> context);

  // |CommandBuffer|
  void SetLabel(std::string_view label) const override;

  // |CommandBuffer|
  bool IsValid() const override;

  // |CommandBuffer|
  bool OnSubmitCommands(CompletionCallback callback) override;

  // |CommandBuffer|
  void OnWaitUntilCompleted() override;

  // |CommandBuffer|
  void OnWaitUntilScheduled() override;

  // |CommandBuffer|
  std::shared_ptr<RenderPass> OnCreateRenderPass(RenderTarget target) override;

  // |CommandBuffer|
  std::shared_ptr<BlitPass> OnCreateBlitPass() override;

  // |CommandBuffer|
  std::shared_ptr<ComputePass> OnCreateComputePass() override;

  CommandBufferD3D11(const CommandBufferD3D11&) = delete;

  CommandBufferD3D11& operator=(const CommandBufferD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_COMMAND_BUFFER_D3D11_H_
