// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_BUFFER_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_BUFFER_D3D12_H_

#include <memory>

#include "impeller/base/backend_cast.h"
#include "impeller/renderer/backend/d3d12/d3d12.h"
#include "impeller/renderer/backend/d3d12/tracked_objects_d3d12.h"
#include "impeller/renderer/command_buffer.h"

namespace impeller {

class ContextD3D12;

class CommandBufferD3D12 final
    : public CommandBuffer,
      public BackendCast<CommandBufferD3D12, CommandBuffer>,
      public std::enable_shared_from_this<CommandBufferD3D12> {
 public:
  static std::shared_ptr<CommandBufferD3D12> Create(
      const std::weak_ptr<const Context>& context,
      const ContextD3D12& context_d3d12);

  ~CommandBufferD3D12() override;

  ID3D12GraphicsCommandList* GetCommandList() const;

  bool Track(std::shared_ptr<const DeviceBuffer> buffer);

  bool Track(std::shared_ptr<const Texture> texture);

  bool Track(ComPtr<IUnknown> object);

  /// Closes the list for execution. Returns false if recording failed.
  bool Close();

  /// Hands the tracked set to the queue, which keeps it until completion.
  std::shared_ptr<TrackedObjectsD3D12> TakeTrackedObjects();

  void BeginDebugEvent(std::string_view label) const;

  void EndDebugEvent() const;

  // |CommandBuffer|
  bool IsValid() const override;

  // |CommandBuffer|
  void SetLabel(std::string_view label) const override;

 private:
  std::shared_ptr<TrackedObjectsD3D12> tracked_objects_;
  bool is_closed_ = false;

  CommandBufferD3D12(std::weak_ptr<const Context> context,
                     std::shared_ptr<TrackedObjectsD3D12> tracked_objects);

  // |CommandBuffer|
  std::shared_ptr<RenderPass> OnCreateRenderPass(RenderTarget target) override;

  // |CommandBuffer|
  std::shared_ptr<BlitPass> OnCreateBlitPass() override;

  // |CommandBuffer|
  std::shared_ptr<ComputePass> OnCreateComputePass() override;

  // |CommandBuffer|
  bool OnSubmitCommands(CompletionCallback callback) override;

  // |CommandBuffer|
  void OnWaitUntilCompleted() override;

  // |CommandBuffer|
  void OnWaitUntilScheduled() override;

  CommandBufferD3D12(const CommandBufferD3D12&) = delete;
  CommandBufferD3D12& operator=(const CommandBufferD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_BUFFER_D3D12_H_
