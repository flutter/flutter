// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/compute_pass_d3d12.h"

#include "flutter/fml/platform/win/wstring_conversion.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d12/blit_pass_d3d12.h"
#include "impeller/renderer/backend/d3d12/command_pool_d3d12.h"
#include "impeller/renderer/backend/d3d12/context_d3d12.h"
#include "impeller/renderer/backend/d3d12/render_pass_d3d12.h"

namespace impeller {

std::shared_ptr<CommandBufferD3D12> CommandBufferD3D12::Create(
    const std::weak_ptr<const Context>& context,
    const ContextD3D12& context_d3d12) {
  auto entry = context_d3d12.GetCommandPool()->Acquire();
  if (!entry.IsValid()) {
    return nullptr;
  }
  // Every table a draw binds lives in these two heaps.
  ID3D12DescriptorHeap* heaps[] = {
      context_d3d12.GetShaderResourceViewHeap().GetHeap(),
      context_d3d12.GetSamplerHeap().GetHeap(),
  };
  entry.list->SetDescriptorHeaps(2u, heaps);
  auto tracked = std::make_shared<TrackedObjectsD3D12>(
      context_d3d12.GetCommandPool(), std::move(entry));
  return std::shared_ptr<CommandBufferD3D12>(
      new CommandBufferD3D12(context, std::move(tracked)));
}

CommandBufferD3D12::CommandBufferD3D12(
    std::weak_ptr<const Context> context,
    std::shared_ptr<TrackedObjectsD3D12> tracked_objects)
    : CommandBuffer(std::move(context)),
      tracked_objects_(std::move(tracked_objects)) {}

CommandBufferD3D12::~CommandBufferD3D12() {
  if (tracked_objects_ && !is_closed_) {
    // Never submitted. Close the list so the allocator can be reset when the
    // pool hands it out again.
    tracked_objects_->GetCommandList()->Close();
  }
}

ID3D12GraphicsCommandList* CommandBufferD3D12::GetCommandList() const {
  return tracked_objects_ ? tracked_objects_->GetCommandList() : nullptr;
}

bool CommandBufferD3D12::Track(std::shared_ptr<const DeviceBuffer> buffer) {
  if (!tracked_objects_) {
    return false;
  }
  tracked_objects_->Track(std::move(buffer));
  return true;
}

bool CommandBufferD3D12::Track(std::shared_ptr<const Texture> texture) {
  if (!tracked_objects_) {
    return false;
  }
  tracked_objects_->Track(std::move(texture));
  return true;
}

bool CommandBufferD3D12::Track(ComPtr<IUnknown> object) {
  if (!tracked_objects_) {
    return false;
  }
  tracked_objects_->Track(std::move(object));
  return true;
}

bool CommandBufferD3D12::Close() {
  if (is_closed_) {
    return true;
  }
  if (!tracked_objects_) {
    return false;
  }
  is_closed_ = true;
  if (HRESULT result = tracked_objects_->GetCommandList()->Close();
      FAILED(result)) {
    VALIDATION_LOG << "Could not close command list: "
                   << HResultToString(result);
    return false;
  }
  return true;
}

std::shared_ptr<TrackedObjectsD3D12> CommandBufferD3D12::TakeTrackedObjects() {
  return std::move(tracked_objects_);
}

void CommandBufferD3D12::BeginDebugEvent(std::string_view label) const {
#ifdef IMPELLER_DEBUG
  if (auto* list = GetCommandList(); list && !label.empty()) {
    // Metadata 1 is a null terminated UTF-8 string, which PIX and RenderDoc
    // both read.
    const std::string text(label);
    list->BeginEvent(1u, text.c_str(), static_cast<UINT>(text.size() + 1u));
  }
#endif  // IMPELLER_DEBUG
}

void CommandBufferD3D12::EndDebugEvent() const {
#ifdef IMPELLER_DEBUG
  if (auto* list = GetCommandList()) {
    list->EndEvent();
  }
#endif  // IMPELLER_DEBUG
}

bool CommandBufferD3D12::IsValid() const {
  return tracked_objects_ && tracked_objects_->IsValid();
}

void CommandBufferD3D12::SetLabel(std::string_view label) const {
#ifdef IMPELLER_DEBUG
  if (auto* list = GetCommandList(); list && !label.empty()) {
    list->SetName(fml::Utf8ToWideString(std::string(label)).c_str());
  }
#endif  // IMPELLER_DEBUG
}

std::shared_ptr<RenderPass> CommandBufferD3D12::OnCreateRenderPass(
    RenderTarget target) {
  auto context = context_.lock();
  if (!context || !IsValid()) {
    return nullptr;
  }
  auto pass = std::shared_ptr<RenderPassD3D12>(
      new RenderPassD3D12(context, target, shared_from_this()));
  if (!pass->IsValid()) {
    return nullptr;
  }
  return pass;
}

std::shared_ptr<BlitPass> CommandBufferD3D12::OnCreateBlitPass() {
  auto context = context_.lock();
  if (!context || !IsValid()) {
    return nullptr;
  }
  auto pass = std::shared_ptr<BlitPassD3D12>(
      new BlitPassD3D12(context, shared_from_this()));
  if (!pass->IsValid()) {
    return nullptr;
  }
  return pass;
}

std::shared_ptr<ComputePass> CommandBufferD3D12::OnCreateComputePass() {
  auto context = context_.lock();
  if (!context || !IsValid()) {
    return nullptr;
  }
  auto pass = std::shared_ptr<ComputePassD3D12>(
      new ComputePassD3D12(context, shared_from_this()));
  if (!pass->IsValid()) {
    return nullptr;
  }
  return pass;
}

bool CommandBufferD3D12::OnSubmitCommands(CompletionCallback callback) {
  // Submission always goes through the command queue.
  FML_UNREACHABLE();
}

void CommandBufferD3D12::OnWaitUntilCompleted() {}

void CommandBufferD3D12::OnWaitUntilScheduled() {}

}  // namespace impeller
