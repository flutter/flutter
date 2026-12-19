// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_TEXTURE_D3D11_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_TEXTURE_D3D11_H_

#include <map>
#include <memory>
#include <mutex>
#include <utility>

#include "impeller/base/backend_cast.h"
#include "impeller/core/texture.h"
#include "impeller/renderer/backend/d3d11/d3d11.h"

namespace impeller {

class ContextD3D11;

//------------------------------------------------------------------------------
/// @brief      A texture backed by an ID3D11Texture2D (2D, 2D array, cube map
///             or multisampled 2D).
///
///             Views (shader resource, render target, depth stencil) are
///             created lazily and cached. View accessors are thread safe.
///
class TextureD3D11 final : public Texture,
                           public BackendCast<TextureD3D11, Texture> {
 public:
  //----------------------------------------------------------------------------
  /// @brief      Creates a new texture on the device of the given context.
  ///
  /// @return     The texture. Check `IsValid()`.
  ///
  TextureD3D11(std::weak_ptr<ContextD3D11> context, TextureDescriptor desc);

  //----------------------------------------------------------------------------
  /// @brief      Wraps an existing texture (for example a swapchain back
  ///             buffer). The descriptor must match the texture.
  ///
  /// @return     The texture. Check `IsValid()`.
  ///
  static std::shared_ptr<TextureD3D11> Wrap(
      std::weak_ptr<ContextD3D11> context,
      TextureDescriptor desc,
      Microsoft::WRL::ComPtr<ID3D11Texture2D> texture);

  // |Texture|
  ~TextureD3D11() override;

  //----------------------------------------------------------------------------
  /// @return     The underlying texture resource.
  ///
  ID3D11Texture2D* GetTexture() const;

  //----------------------------------------------------------------------------
  /// @return     A shader resource view covering all mip levels and slices, or
  ///             nullptr if the texture is not sampleable. For depth/stencil
  ///             textures the view exposes the depth component.
  ///
  ID3D11ShaderResourceView* GetSRV();

  //----------------------------------------------------------------------------
  /// @return     A render target view of mip 0 / slice 0, or nullptr if the
  ///             texture cannot be rendered to as a color attachment.
  ///
  ID3D11RenderTargetView* GetRTV();

  //----------------------------------------------------------------------------
  /// @return     A render target view of the given mip level and slice (cube
  ///             face or array layer), or nullptr.
  ///
  ID3D11RenderTargetView* GetRTV(uint32_t mip_level, uint32_t slice);

  //----------------------------------------------------------------------------
  /// @return     A depth stencil view of mip 0 / slice 0, or nullptr if the
  ///             texture is not a depth/stencil texture.
  ///
  ID3D11DepthStencilView* GetDSV();

  //----------------------------------------------------------------------------
  /// @return     A depth stencil view of the given mip level and slice, or
  ///             nullptr.
  ///
  ID3D11DepthStencilView* GetDSV(uint32_t mip_level, uint32_t slice);

  //----------------------------------------------------------------------------
  /// @return     The DXGI format the texture resource was created with.
  ///
  DXGI_FORMAT GetResourceFormat() const;

  //----------------------------------------------------------------------------
  /// @return     Whether ID3D11DeviceContext::GenerateMips can be used.
  ///
  bool SupportsGenerateMips() const;

  //----------------------------------------------------------------------------
  /// @brief      Marks the mip chain as generated.
  ///
  void SetMipmapGenerated();

  // |Texture|
  bool IsValid() const override;

  // |Texture|
  ISize GetSize() const override;

  // |Texture|
  void SetLabel(std::string_view label) override;

  // |Texture|
  void SetLabel(std::string_view label, std::string_view trailing) override;

 private:
  std::weak_ptr<ContextD3D11> context_;
  Microsoft::WRL::ComPtr<ID3D11Device> device_;
  Microsoft::WRL::ComPtr<ID3D11Texture2D> texture_;
  DXGI_FORMAT resource_format_ = DXGI_FORMAT_UNKNOWN;
  bool supports_generate_mips_ = false;
  bool is_valid_ = false;

  std::mutex views_mutex_;
  Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> srv_;
  bool srv_failed_ = false;
  std::map<std::pair<uint32_t, uint32_t>,
           Microsoft::WRL::ComPtr<ID3D11RenderTargetView>>
      rtvs_;
  std::map<std::pair<uint32_t, uint32_t>,
           Microsoft::WRL::ComPtr<ID3D11DepthStencilView>>
      dsvs_;

  TextureD3D11(std::weak_ptr<ContextD3D11> context,
               TextureDescriptor desc,
               Microsoft::WRL::ComPtr<ID3D11Texture2D> texture);

  // |Texture|
  bool OnSetContents(const uint8_t* contents,
                     size_t length,
                     size_t slice) override;

  // |Texture|
  bool OnSetContents(std::shared_ptr<const fml::Mapping> mapping,
                     size_t slice) override;

  TextureD3D11(const TextureD3D11&) = delete;

  TextureD3D11& operator=(const TextureD3D11&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_D3D11_TEXTURE_D3D11_H_
