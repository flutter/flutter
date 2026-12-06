// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_DISPLAY_LIST_DL_IMAGE_IMPELLER_H_
#define FLUTTER_IMPELLER_DISPLAY_LIST_DL_IMAGE_IMPELLER_H_

#include "flutter/display_list/image/dl_image.h"
#include "impeller/core/texture.h"

namespace impeller {

class AiksContext;
class Context;
class ContentContext;

class DlImageImpeller : public flutter::DlImage {
 public:
  // |DlImage|
  Type GetImageType() const override { return Type::kImpeller; }

  // |DlImage|
  const DlImageImpeller* asImpellerImage() const override { return this; }

  // |DlImage|
  bool isTextureBacked() const override { return true; }

  /// Returns the backing texture if it is already available without a renderer.
  virtual std::shared_ptr<Texture> GetExistingImpellerTexture() const {
    return nullptr;
  }

  virtual std::shared_ptr<Texture> GetImpellerTexture(
      ContentContext& renderer) const = 0;

  /// The texture backing this image if it already exists, without rendering
  /// anything, so it can be called without a renderer and on any thread.
  /// Null when the image has no texture yet or needs a renderer to produce
  /// one.
  virtual std::shared_ptr<Texture> GetResolvedTexture() const {
    return nullptr;
  }

  std::shared_ptr<Texture> GetCachedTexture(ContentContext& renderer) const;

  static sk_sp<DlImageImpeller> Make(
      std::shared_ptr<Texture> texture,
      OwningContext owning_context = OwningContext::kIO);

  static sk_sp<DlImageImpeller> MakeFromYUVTextures(
      AiksContext* aiks_context,
      std::shared_ptr<Texture> y_texture,
      std::shared_ptr<Texture> uv_texture,
      YUVColorSpace yuv_color_space);
};

class DlImageImpellerTexture final : public DlImageImpeller {
 public:
  DlImageImpellerTexture(std::shared_ptr<Texture> texture,
                         OwningContext owning_context);

  ~DlImageImpellerTexture() override;

  // |DlImageImpeller|
  std::shared_ptr<Texture> GetExistingImpellerTexture() const override;

  // |DlImageImpeller|
  std::shared_ptr<Texture> GetImpellerTexture(
      ContentContext& renderer) const override;

  // |DlImageImpeller|
  std::shared_ptr<Texture> GetResolvedTexture() const override;

  flutter::DlColorSpace GetColorSpace() const override;
  bool isOpaque() const override;
  bool isUIThreadSafe() const override;
  flutter::DlISize GetSize() const override;
  size_t GetApproximateByteSize() const override;
  OwningContext owning_context() const override { return owning_context_; }

 private:
  std::shared_ptr<Texture> texture_;
  OwningContext owning_context_;

  DlImageImpellerTexture(const DlImageImpellerTexture&) = delete;
  DlImageImpellerTexture& operator=(const DlImageImpellerTexture&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_DISPLAY_LIST_DL_IMAGE_IMPELLER_H_
