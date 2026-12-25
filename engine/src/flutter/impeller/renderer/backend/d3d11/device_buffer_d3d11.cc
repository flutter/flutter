// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/device_buffer_d3d11.h"

#include <algorithm>
#include <cstring>
#include <ios>
#include <utility>

#include "flutter/fml/logging.h"
#include "impeller/base/validation.h"

namespace impeller {

namespace {

void MergeRange(std::optional<Range>& dst, Range src) {
  if (src.length == 0u) {
    return;
  }
  if (!dst.has_value()) {
    dst = src;
    return;
  }
  dst = dst->Merge(src);
}

}  // namespace

DeviceBufferD3D11::DeviceBufferD3D11(
    DeviceBufferDescriptor desc,
    Microsoft::WRL::ComPtr<ID3D11Device> device)
    : DeviceBuffer(desc), device_(std::move(device)) {
  // Always allocate at least one byte so that the contents pointer is never
  // null. The allocation is zero initialized.
  contents_ = std::make_unique<uint8_t[]>(std::max<size_t>(desc.size, 1u));
}

// |DeviceBuffer|
DeviceBufferD3D11::~DeviceBufferD3D11() = default;

const uint8_t* DeviceBufferD3D11::GetCPUContents() const {
  return contents_.get();
}

// |DeviceBuffer|
uint8_t* DeviceBufferD3D11::OnGetContents() const {
  return contents_.get();
}

// |DeviceBuffer|
bool DeviceBufferD3D11::OnCopyHostBuffer(const uint8_t* source,
                                         Range source_range,
                                         size_t offset) {
  if (offset + source_range.length > desc_.size) {
    return false;
  }
  std::memmove(contents_.get() + offset, source + source_range.offset,
               source_range.length);
  Flush(Range{offset, source_range.length});
  return true;
}

// |DeviceBuffer|
void DeviceBufferD3D11::Flush(std::optional<Range> range) const {
  Lock lock(dirty_range_mutex_);
  if (!range.has_value()) {
    MergeRange(dirty_range_, Range{0u, desc_.size});
    return;
  }
  // Clamp to the buffer size.
  if (range->offset >= desc_.size) {
    return;
  }
  const size_t length = std::min(range->length, desc_.size - range->offset);
  MergeRange(dirty_range_, Range{range->offset, length});
}

ID3D11Buffer* DeviceBufferD3D11::GetBufferForRange(ID3D11DeviceContext* ctx,
                                                   Range range) const {
  // The whole dirty region is uploaded regardless of the requested range. This
  // keeps the dirty tracking simple and correct.
  (void)range;

  if (desc_.size == 0u || !device_) {
    return nullptr;
  }

  if (!buffer_) {
    D3D11_BUFFER_DESC buffer_desc = {};
    buffer_desc.ByteWidth = static_cast<UINT>(desc_.size);
    buffer_desc.Usage = D3D11_USAGE_DEFAULT;
    buffer_desc.BindFlags = D3D11_BIND_VERTEX_BUFFER | D3D11_BIND_INDEX_BUFFER;
    buffer_desc.CPUAccessFlags = 0;
    buffer_desc.MiscFlags = 0;
    buffer_desc.StructureByteStride = 0;

    // Take the dirty range before snapshotting the contents. A concurrent
    // Flush then re-marks its range dirty for the next call.
    {
      Lock lock(dirty_range_mutex_);
      dirty_range_.reset();
    }

    D3D11_SUBRESOURCE_DATA initial_data = {};
    initial_data.pSysMem = contents_.get();

    HRESULT hr = device_->CreateBuffer(&buffer_desc, &initial_data,
                                       buffer_.GetAddressOf());
    if (FAILED(hr)) {
      VALIDATION_LOG << "Could not create D3D11 buffer of size " << desc_.size
                     << ". HRESULT: 0x" << std::hex << hr;
      buffer_.Reset();
      return nullptr;
    }
    std::string label;
    {
      Lock lock(label_mutex_);
      label = label_;
    }
    SetD3D11DebugName(buffer_.Get(), label);
    return buffer_.Get();
  }

  std::optional<Range> dirty;
  {
    Lock lock(dirty_range_mutex_);
    std::swap(dirty, dirty_range_);
  }
  if (dirty.has_value() && dirty->length > 0u && ctx != nullptr) {
    D3D11_BOX box = {};
    box.left = static_cast<UINT>(dirty->offset);
    box.right = static_cast<UINT>(dirty->offset + dirty->length);
    box.top = 0;
    box.bottom = 1;
    box.front = 0;
    box.back = 1;
    ctx->UpdateSubresource(buffer_.Get(), 0, &box,
                           contents_.get() + dirty->offset, 0, 0);
  }
  return buffer_.Get();
}

// |DeviceBuffer|
bool DeviceBufferD3D11::SetLabel(std::string_view label) {
  {
    Lock lock(label_mutex_);
    label_ = std::string{label};
  }
  // Note: The buffer is only ever created while holding the device context
  // mutex. Racing with that creation would at worst lose the label, which is
  // harmless since the label is applied on creation too.
  return true;
}

// |DeviceBuffer|
bool DeviceBufferD3D11::SetLabel(std::string_view label, Range range) {
  (void)range;
  return SetLabel(label);
}

}  // namespace impeller
