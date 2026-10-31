// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/embedder/embedder_external_texture_d3d12.h"

#include "flutter/fml/logging.h"
#include "flutter/impeller/display_list/dl_image_impeller.h"
#include "flutter/shell/platform/embedder/embedder_struct_macros.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/display_list/aiks_context.h"
#include "impeller/renderer/backend/d3d12/formats_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"
#include "impeller/renderer/context.h"

namespace flutter {

EmbedderExternalTextureD3D12::EmbedderExternalTextureD3D12(
    int64_t texture_identifier,
    const ExternalTextureCallback& callback)
    : Texture(texture_identifier), external_texture_callback_(callback) {
  FML_DCHECK(external_texture_callback_);
}

EmbedderExternalTextureD3D12::~EmbedderExternalTextureD3D12() = default;

void EmbedderExternalTextureD3D12::Paint(PaintContext& context,
                                         const DlRect& bounds,
                                         bool freeze,
                                         const DlImageSampling sampling) {
  if (last_image_ == nullptr && !freeze) {
    last_image_ =
        ResolveTexture(Id(), context.aiks_context,
                       SkISize::Make(bounds.GetWidth(), bounds.GetHeight()));
  }

  DlCanvas* canvas = context.canvas;
  const DlPaint* paint = context.paint;

  if (last_image_) {
    DlRect image_bounds = DlRect::Make(last_image_->GetBounds());
    if (bounds != image_bounds) {
      canvas->DrawImageRect(last_image_, image_bounds, bounds, sampling, paint);
    } else {
      canvas->DrawImage(last_image_, bounds.GetOrigin(), sampling, paint);
    }
  }
}

sk_sp<DlImage> EmbedderExternalTextureD3D12::ResolveTexture(
    int64_t texture_id,
    impeller::AiksContext* aiks_context,
    const SkISize& size) {
  if (!aiks_context) {
    return nullptr;
  }

  std::unique_ptr<FlutterD3D12ExternalTexture> texture_desc =
      external_texture_callback_(texture_id, size.width(), size.height());
  if (!texture_desc) {
    return nullptr;
  }
  FlutterD3D12ExternalTexture* desc = texture_desc.get();

  const auto destruction_callback =
      SAFE_ACCESS(desc, destruction_callback, nullptr);
  void* user_data = SAFE_ACCESS(desc, user_data, nullptr);
  const auto release = [destruction_callback, user_data]() {
    if (destruction_callback) {
      destruction_callback(user_data);
    }
  };

  ID3D12Resource* resource =
      static_cast<ID3D12Resource*>(SAFE_ACCESS(desc, resource, nullptr));
  if (!resource) {
    FML_LOG(ERROR) << "Embedder supplied a null Direct3D 12 resource.";
    release();
    return nullptr;
  }

  const impeller::PixelFormat format = impeller::FromDXGIFormat(
      static_cast<DXGI_FORMAT>(SAFE_ACCESS(desc, format, 0u)));
  if (format == impeller::PixelFormat::kUnknown) {
    FML_LOG(ERROR) << "Embedder supplied an external texture in an "
                      "unsupported format.";
    release();
    return nullptr;
  }

  size_t width = size.width();
  size_t height = size.height();
  if (SAFE_ACCESS(desc, width, 0) != 0 && SAFE_ACCESS(desc, height, 0) != 0) {
    width = SAFE_ACCESS(desc, width, 0);
    height = SAFE_ACCESS(desc, height, 0);
  }

  impeller::TextureDescriptor impeller_desc;
  impeller_desc.storage_mode = impeller::StorageMode::kDevicePrivate;
  impeller_desc.format = format;
  impeller_desc.size = impeller::ISize{static_cast<int64_t>(width),
                                       static_cast<int64_t>(height)};
  impeller_desc.type = impeller::TextureType::kTexture2D;
  impeller_desc.sample_count = impeller::SampleCount::kCount1;
  impeller_desc.compression_type = impeller::CompressionType::kLossless;
  impeller_desc.mip_count = 1u;
  impeller_desc.usage = impeller::TextureUsage::kShaderRead;

  auto texture = std::make_shared<impeller::TextureD3D12>(
      aiks_context->GetContext(), impeller_desc,
      impeller::ComPtr<ID3D12Resource>(resource), D3D12_RESOURCE_STATE_COMMON,
      /*is_wrapped=*/true);
  texture->SetLabel("EmbedderExternalTexture");
  texture->SetDestructionCallback(release);

  return impeller::DlImageImpeller::Make(std::move(texture));
}

void EmbedderExternalTextureD3D12::OnGrContextCreated() {}

void EmbedderExternalTextureD3D12::OnGrContextDestroyed() {
  last_image_ = nullptr;
}

void EmbedderExternalTextureD3D12::MarkNewFrameAvailable() {
  last_image_ = nullptr;
}

void EmbedderExternalTextureD3D12::OnTextureUnregistered() {}

}  // namespace flutter
