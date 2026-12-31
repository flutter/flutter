// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_DEVICE_BUFFER_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_DEVICE_BUFFER_D3D11_H_

#include <memory>
#include <optional>
#include <string>

#include "impeller/base/backend_cast.h"
#include "impeller/base/thread.h"
#include "impeller/core/device_buffer.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"

namespace impeller {

//------------------------------------------------------------------------------
/// @brief      A device buffer that keeps a CPU shadow copy of its contents
///             (for all storage modes) and lazily mirrors it into an
///             ID3D11Buffer usable as a vertex and index buffer.
///
///             Writes to the CPU contents must be followed by `Flush` (which
///             `CopyHostBuffer` and `HostBuffer` already do) so that the
///             dirty region is uploaded on the next `GetBufferForRange`.
///
class DeviceBufferD3D11 final
    : public DeviceBuffer,
      public BackendCast<DeviceBufferD3D11, DeviceBuffer> {
 public:
  DeviceBufferD3D11(DeviceBufferDescriptor desc,
                    Microsoft::WRL::ComPtr<ID3D11Device> device);

  // |DeviceBuffer|
  ~DeviceBufferD3D11() override;

  //----------------------------------------------------------------------------
  /// @return     The CPU shadow copy of the buffer contents. Used e.g. for
  ///             uploading uniform data into constant buffers.
  ///
  const uint8_t* GetCPUContents() const;

  //----------------------------------------------------------------------------
  /// @brief      Ensures the GPU copy of the buffer is up to date with the CPU
  ///             shadow copy (at least for `range`) and returns the
  ///             ID3D11Buffer, created with
  ///             D3D11_BIND_VERTEX_BUFFER | D3D11_BIND_INDEX_BUFFER.
  ///
  ///             The caller must hold the device context mutex.
  ///
  /// @param[in]  ctx    The immediate device context.
  /// @param[in]  range  The range of the buffer that is about to be used.
  ///
  /// @return     The buffer or nullptr on failure.
  ///
  ID3D11Buffer* GetBufferForRange(ID3D11DeviceContext* ctx, Range range) const;

  // |DeviceBuffer|
  void Flush(std::optional<Range> range = std::nullopt) const override;

 private:
  Microsoft::WRL::ComPtr<ID3D11Device> device_;
  std::unique_ptr<uint8_t[]> contents_;
  // Lazily created. Only accessed while holding the device context mutex.
  mutable Microsoft::WRL::ComPtr<ID3D11Buffer> buffer_;
  mutable Mutex dirty_range_mutex_;
  mutable std::optional<Range> dirty_range_ IPLR_GUARDED_BY(dirty_range_mutex_);
  mutable Mutex label_mutex_;
  std::string label_ IPLR_GUARDED_BY(label_mutex_);

  // |DeviceBuffer|
  uint8_t* OnGetContents() const override;

  // |DeviceBuffer|
  bool OnCopyHostBuffer(const uint8_t* source,
                        Range source_range,
                        size_t offset) override;

  // |DeviceBuffer|
  bool SetLabel(std::string_view label) override;

  // |DeviceBuffer|
  bool SetLabel(std::string_view label, Range range) override;

  DeviceBufferD3D11(const DeviceBufferD3D11&) = delete;

  DeviceBufferD3D11& operator=(const DeviceBufferD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_DEVICE_BUFFER_D3D11_H_
