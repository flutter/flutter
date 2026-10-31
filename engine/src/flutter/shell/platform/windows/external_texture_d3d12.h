// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_WINDOWS_EXTERNAL_TEXTURE_D3D12_H_
#define FLUTTER_SHELL_PLATFORM_WINDOWS_EXTERNAL_TEXTURE_D3D12_H_

#include <d3d11.h>
#include <wrl/client.h>

#include "flutter/fml/macros.h"
#include "flutter/shell/platform/common/public/flutter_texture_registrar.h"
#include "flutter/shell/platform/windows/d3d12/manager.h"
#include "flutter/shell/platform/windows/external_texture.h"

namespace flutter {

// A pixel buffer texture uploaded to a Direct3D 12 texture every frame.
class ExternalTextureD3D12PixelBuffer : public ExternalTexture {
 public:
  ExternalTextureD3D12PixelBuffer(
      const FlutterDesktopPixelBufferTextureCallback texture_callback,
      void* user_data,
      d3d12::Manager* manager);

  ~ExternalTextureD3D12PixelBuffer() override;

  // |ExternalTexture|
  bool PopulateTexture(size_t width,
                       size_t height,
                       FlutterOpenGLTexture* opengl_texture) override;

  // |ExternalTexture|
  bool PopulateD3D12Texture(size_t width,
                            size_t height,
                            FlutterD3D12ExternalTexture* texture) override;

 private:
  const FlutterDesktopPixelBufferTextureCallback texture_callback_;
  void* const user_data_;
  d3d12::Manager* manager_;
  Microsoft::WRL::ComPtr<ID3D12Resource> texture_;
  size_t texture_width_ = 0u;
  size_t texture_height_ = 0u;

  FML_DISALLOW_COPY_AND_ASSIGN(ExternalTextureD3D12PixelBuffer);
};

// A Direct3D 11 texture a plugin shares, copied through a Direct3D 11 on 12
// device into a texture the engine samples.
class ExternalTextureD3D12Surface : public ExternalTexture {
 public:
  ExternalTextureD3D12Surface(
      FlutterDesktopGpuSurfaceType type,
      const FlutterDesktopGpuSurfaceTextureCallback texture_callback,
      void* user_data,
      d3d12::Manager* manager);

  ~ExternalTextureD3D12Surface() override;

  // |ExternalTexture|
  bool PopulateTexture(size_t width,
                       size_t height,
                       FlutterOpenGLTexture* opengl_texture) override;

  // |ExternalTexture|
  bool PopulateD3D12Texture(size_t width,
                            size_t height,
                            FlutterD3D12ExternalTexture* texture) override;

 private:
  // Opens the plugin's texture and creates the matching engine texture.
  bool OpenSource(const FlutterDesktopGpuSurfaceDescriptor* descriptor);

  // Copies the plugin's texture into the engine texture.
  bool CopyFrame();

  void ReleaseSource();

  const FlutterDesktopGpuSurfaceType type_;
  const FlutterDesktopGpuSurfaceTextureCallback texture_callback_;
  void* const user_data_;
  d3d12::Manager* manager_;
  Microsoft::WRL::ComPtr<ID3D11Device> d3d11_device_;
  Microsoft::WRL::ComPtr<ID3D11DeviceContext> d3d11_context_;
  Microsoft::WRL::ComPtr<ID3D11On12Device> d3d11on12_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> source_;
  Microsoft::WRL::ComPtr<IDXGIKeyedMutex> source_mutex_;
  Microsoft::WRL::ComPtr<ID3D12Resource> texture_;
  Microsoft::WRL::ComPtr<ID3D11Resource> wrapped_texture_;
  DXGI_FORMAT format_ = DXGI_FORMAT_UNKNOWN;
  void* last_surface_handle_ = nullptr;

  FML_DISALLOW_COPY_AND_ASSIGN(ExternalTextureD3D12Surface);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_WINDOWS_EXTERNAL_TEXTURE_D3D12_H_
