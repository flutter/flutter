// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/debug_d3d12.h"

#include <iterator>
#include <vector>

#include "impeller/base/validation.h"

namespace impeller {

void DebugD3D12::EnableDebugLayer() {
  ComPtr<ID3D12Debug> debug;
  if (SUCCEEDED(::D3D12GetDebugInterface(IID_PPV_ARGS(&debug)))) {
    debug->EnableDebugLayer();
  } else {
    FML_LOG(WARNING) << "The D3D12 debug layer is not installed. Enable "
                        "Graphics Tools in Windows optional features.";
  }
}

std::shared_ptr<DebugD3D12> DebugD3D12::Create(
    const ComPtr<ID3D12Device>& device) {
  ComPtr<ID3D12InfoQueue> info_queue;
  if (!device || FAILED(device.As(&info_queue))) {
    return nullptr;
  }
  info_queue->SetMuteDebugOutput(FALSE);
  // Breaking would hang an unattended test run; errors are reported through
  // the validation log instead.
  info_queue->SetBreakOnSeverity(D3D12_MESSAGE_SEVERITY_CORRUPTION, FALSE);
  info_queue->SetBreakOnSeverity(D3D12_MESSAGE_SEVERITY_ERROR, FALSE);

  // Clear colors vary per pass, so the optimized clear value is only a hint
  // here, and object lifetime reports are noise in a run that tears contexts
  // down on purpose.
  D3D12_MESSAGE_ID denied_ids[] = {
      D3D12_MESSAGE_ID_CLEARRENDERTARGETVIEW_MISMATCHINGCLEARVALUE,
      D3D12_MESSAGE_ID_CLEARDEPTHSTENCILVIEW_MISMATCHINGCLEARVALUE,
  };
  D3D12_MESSAGE_CATEGORY denied_categories[] = {
      D3D12_MESSAGE_CATEGORY_CLEANUP,
  };
  D3D12_INFO_QUEUE_FILTER filter = {};
  filter.DenyList.NumIDs = static_cast<UINT>(std::size(denied_ids));
  filter.DenyList.pIDList = denied_ids;
  filter.DenyList.NumCategories =
      static_cast<UINT>(std::size(denied_categories));
  filter.DenyList.pCategoryList = denied_categories;
  info_queue->AddStorageFilterEntries(&filter);

  return std::shared_ptr<DebugD3D12>(new DebugD3D12(std::move(info_queue)));
}

DebugD3D12::DebugD3D12(ComPtr<ID3D12InfoQueue> info_queue)
    : info_queue_(std::move(info_queue)) {}

DebugD3D12::~DebugD3D12() = default;

void DebugD3D12::DrainMessages() {
  Lock lock(mutex_);
  const UINT64 count = info_queue_->GetNumStoredMessages();
  std::vector<char> storage;
  for (UINT64 i = 0; i < count; i++) {
    SIZE_T length = 0;
    if (FAILED(info_queue_->GetMessage(i, nullptr, &length)) || length == 0) {
      continue;
    }
    storage.resize(length);
    auto* message = reinterpret_cast<D3D12_MESSAGE*>(storage.data());
    if (FAILED(info_queue_->GetMessage(i, message, &length))) {
      continue;
    }
    switch (message->Severity) {
      case D3D12_MESSAGE_SEVERITY_CORRUPTION:
      case D3D12_MESSAGE_SEVERITY_ERROR:
        VALIDATION_LOG << "D3D12 debug layer: " << message->pDescription;
        break;
      case D3D12_MESSAGE_SEVERITY_WARNING:
        FML_LOG(WARNING) << "D3D12 debug layer: " << message->pDescription;
        break;
      case D3D12_MESSAGE_SEVERITY_INFO:
      case D3D12_MESSAGE_SEVERITY_MESSAGE:
        break;
    }
  }
  info_queue_->ClearStoredMessages();
}

}  // namespace impeller
