// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_QUEUE_D3D12_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_QUEUE_D3D12_H_

#include <memory>

#include "impeller/renderer/command_queue.h"

namespace impeller {

class ContextD3D12;

class CommandQueueD3D12 final : public CommandQueue {
 public:
  explicit CommandQueueD3D12(const std::weak_ptr<ContextD3D12>& context);

  ~CommandQueueD3D12() override;

  // |CommandQueue|
  absl::Status Submit(
      const std::vector<std::shared_ptr<CommandBuffer>>& buffers,
      const CompletionCallback& completion_callback = {}) override;

  // |CommandQueue|
  SubmitResult SubmitWithReceipt(
      const std::shared_ptr<CommandBuffer>& buffer,
      const CompletionCallback& completion_callback = {}) override;

 private:
  std::weak_ptr<ContextD3D12> context_;

  CommandQueueD3D12(const CommandQueueD3D12&) = delete;
  CommandQueueD3D12& operator=(const CommandQueueD3D12&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D12_COMMAND_QUEUE_D3D12_H_
