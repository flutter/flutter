// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/windows/external_texture_d3d12.h"

#include "flutter/fml/logging.h"
#include "flutter/shell/platform/embedder/embedder_struct_macros.h"

namespace flutter {

using Microsoft::WRL::ComPtr;

namespace {

constexpr DXGI_FORMAT kPixelBufferFormat = DXGI_FORMAT_R8G8B8A8_UNORM;

bool IsSupportedSurfaceFormat(DXGI_FORMAT format) {
  switch (format) {
    case DXGI_FORMAT_B8G8R8A8_UNORM:
    case DXGI_FORMAT_B8G8R8A8_UNORM_SRGB:
    case DXGI_FORMAT_R8G8B8A8_UNORM:
    case DXGI_FORMAT_R8G8B8A8_UNORM_SRGB:
      return true;
    default:
      return false;
  }
}

}  // namespace

ExternalTextureD3D12PixelBuffer::ExternalTextureD3D12PixelBuffer(
    const FlutterDesktopPixelBufferTextureCallback texture_callback,
    void* user_data,
    d3d12::Manager* manager)
    : texture_callback_(texture_callback),
      user_data_(user_data),
      manager_(manager) {}

ExternalTextureD3D12PixelBuffer::~ExternalTextureD3D12PixelBuffer() = default;

bool ExternalTextureD3D12PixelBuffer::PopulateTexture(
    size_t width,
    size_t height,
    FlutterOpenGLTexture* opengl_texture) {
  return false;
}

bool ExternalTextureD3D12PixelBuffer::PopulateD3D12Texture(
    size_t width,
    size_t height,
    FlutterD3D12ExternalTexture* texture) {
  const FlutterDesktopPixelBuffer* pixel_buffer =
      texture_callback_(width, height, user_data_);
  if (!pixel_buffer || !pixel_buffer->buffer || pixel_buffer->width == 0u ||
      pixel_buffer->height == 0u) {
    return false;
  }
  if (!texture_ || texture_width_ != pixel_buffer->width ||
      texture_height_ != pixel_buffer->height) {
    // The engine holds its own reference to the old texture while it is still
    // drawing it.
    texture_ = manager_->CreateTexture(pixel_buffer->width,
                                       pixel_buffer->height, kPixelBufferFormat,
                                       /*render_target=*/false);
    if (!texture_) {
      return false;
    }
    texture_->SetName(L"Flutter Pixel Buffer Texture");
    texture_width_ = pixel_buffer->width;
    texture_height_ = pixel_buffer->height;
  }
  const bool uploaded = manager_->UploadPixels(
      texture_.Get(), pixel_buffer->buffer, pixel_buffer->width * 4u,
      pixel_buffer->width, pixel_buffer->height);
  if (pixel_buffer->release_callback) {
    pixel_buffer->release_callback(pixel_buffer->release_context);
  }
  if (!uploaded) {
    return false;
  }
  texture->resource = texture_.Get();
  texture->format = kPixelBufferFormat;
  texture->user_data = nullptr;
  texture->destruction_callback = nullptr;
  texture->width = texture_width_;
  texture->height = texture_height_;
  return true;
}

ExternalTextureD3D12Surface::ExternalTextureD3D12Surface(
    FlutterDesktopGpuSurfaceType type,
    const FlutterDesktopGpuSurfaceTextureCallback texture_callback,
    void* user_data,
    d3d12::Manager* manager)
    : type_(type),
      texture_callback_(texture_callback),
      user_data_(user_data),
      manager_(manager) {}

ExternalTextureD3D12Surface::~ExternalTextureD3D12Surface() {
  ReleaseSource();
}

bool ExternalTextureD3D12Surface::PopulateTexture(
    size_t width,
    size_t height,
    FlutterOpenGLTexture* opengl_texture) {
  return false;
}

void ExternalTextureD3D12Surface::ReleaseSource() {
  source_mutex_.Reset();
  source_.Reset();
  wrapped_texture_.Reset();
  texture_.Reset();
  format_ = DXGI_FORMAT_UNKNOWN;
  last_surface_handle_ = nullptr;
}

bool ExternalTextureD3D12Surface::OpenSource(
    const FlutterDesktopGpuSurfaceDescriptor* descriptor) {
  ReleaseSource();
  if (!d3d11_device_ &&
      !manager_->GetD3D11On12(&d3d11_device_, &d3d11_context_, &d3d11on12_)) {
    return false;
  }

  void* handle = SAFE_ACCESS(descriptor, handle, nullptr);
  HANDLE shared_handle = nullptr;
  if (type_ == kFlutterDesktopGpuSurfaceTypeDxgiSharedHandle) {
    shared_handle = static_cast<HANDLE>(handle);
  } else {
    // A texture from the plugin's own device can only cross over through a
    // shared handle. TODO(d3d12): give plugins the Direct3D 11 on 12 device
    // so textures created on it need no sharing.
    auto* d3d11_texture = static_cast<ID3D11Texture2D*>(handle);
    ComPtr<IDXGIResource> dxgi_resource;
    if (FAILED(d3d11_texture->QueryInterface(IID_PPV_ARGS(&dxgi_resource))) ||
        FAILED(dxgi_resource->GetSharedHandle(&shared_handle)) ||
        !shared_handle) {
      FML_LOG(ERROR) << "A Direct3D 11 texture handed to the Direct3D 12 "
                        "renderer must be created shared.";
      return false;
    }
  }

  ComPtr<ID3D11Resource> opened;
  if (FAILED(d3d11_device_->OpenSharedResource(shared_handle,
                                               IID_PPV_ARGS(&opened))) ||
      FAILED(opened.As(&source_))) {
    FML_LOG(ERROR) << "Could not open the shared texture.";
    return false;
  }
  // Optional. Plugins that synchronize with a keyed mutex expect it taken.
  opened.As(&source_mutex_);

  D3D11_TEXTURE2D_DESC source_desc = {};
  source_->GetDesc(&source_desc);
  if (!IsSupportedSurfaceFormat(source_desc.Format)) {
    FML_LOG(ERROR) << "Unsupported shared texture format " << source_desc.Format
                   << ".";
    ReleaseSource();
    return false;
  }
  format_ = source_desc.Format;

  texture_ = manager_->CreateTexture(source_desc.Width, source_desc.Height,
                                     format_, /*render_target=*/false);
  if (!texture_) {
    ReleaseSource();
    return false;
  }
  texture_->SetName(L"Flutter External Texture");
  D3D11_RESOURCE_FLAGS flags = {};
  flags.BindFlags = D3D11_BIND_SHADER_RESOURCE;
  if (FAILED(d3d11on12_->CreateWrappedResource(
          texture_.Get(), &flags, D3D12_RESOURCE_STATE_COMMON,
          D3D12_RESOURCE_STATE_COMMON, IID_PPV_ARGS(&wrapped_texture_)))) {
    FML_LOG(ERROR) << "Could not wrap the texture for Direct3D 11.";
    ReleaseSource();
    return false;
  }
  last_surface_handle_ = handle;
  return true;
}

bool ExternalTextureD3D12Surface::CopyFrame() {
  if (!source_ || !wrapped_texture_) {
    return false;
  }
  if (source_mutex_ && FAILED(source_mutex_->AcquireSync(0u, 1000u))) {
    FML_LOG(ERROR) << "Could not acquire the shared texture.";
    return false;
  }
  ID3D11Resource* wrapped[] = {wrapped_texture_.Get()};
  d3d11on12_->AcquireWrappedResources(wrapped, 1u);
  d3d11_context_->CopyResource(wrapped_texture_.Get(), source_.Get());
  d3d11on12_->ReleaseWrappedResources(wrapped, 1u);
  // The copy is submitted to the engine's queue, so the engine's sampling of
  // the texture is ordered after it.
  d3d11_context_->Flush();
  if (source_mutex_) {
    source_mutex_->ReleaseSync(0u);
  }
  return true;
}

bool ExternalTextureD3D12Surface::PopulateD3D12Texture(
    size_t width,
    size_t height,
    FlutterD3D12ExternalTexture* texture) {
  const FlutterDesktopGpuSurfaceDescriptor* descriptor =
      texture_callback_(width, height, user_data_);
  if (descriptor == nullptr ||
      SAFE_ACCESS(descriptor, handle, nullptr) == nullptr) {
    ReleaseSource();
    return false;
  }
  void* handle = SAFE_ACCESS(descriptor, handle, nullptr);
  bool ok = true;
  if (handle != last_surface_handle_ && !OpenSource(descriptor)) {
    ok = false;
  }
  if (ok && !CopyFrame()) {
    ok = false;
  }
  auto release_callback = SAFE_ACCESS(descriptor, release_callback, nullptr);
  if (release_callback) {
    release_callback(SAFE_ACCESS(descriptor, release_context, nullptr));
  }
  if (!ok) {
    return false;
  }
  texture->resource = texture_.Get();
  texture->format = format_;
  texture->user_data = nullptr;
  texture->destruction_callback = nullptr;
  texture->width = SAFE_ACCESS(descriptor, visible_width, 0);
  texture->height = SAFE_ACCESS(descriptor, visible_height, 0);
  return true;
}

}  // namespace flutter
