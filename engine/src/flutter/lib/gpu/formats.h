// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_LIB_GPU_FORMATS_H_
#define FLUTTER_LIB_GPU_FORMATS_H_

#include <algorithm>
#include <optional>

#include "fml/logging.h"
#include "impeller/core/formats.h"
#include "impeller/core/sampler_descriptor.h"
#include "impeller/core/shader_types.h"

// ATTENTION! ATTENTION! ATTENTION!
// All enums defined in this file must exactly match the contents and order of
// the corresponding enums defined in `gpu/lib/src/formats.dart` and
// `gpu/lib/src/vertex_layout.dart`.

namespace flutter {
namespace gpu {

enum class FlutterGPUStorageMode {
  kHostVisible,
  kDevicePrivate,
  kDeviceTransient,
};

constexpr impeller::StorageMode ToImpellerStorageMode(
    FlutterGPUStorageMode value) {
  switch (value) {
    case FlutterGPUStorageMode::kHostVisible:
      return impeller::StorageMode::kHostVisible;
    case FlutterGPUStorageMode::kDevicePrivate:
      return impeller::StorageMode::kDevicePrivate;
    case FlutterGPUStorageMode::kDeviceTransient:
      return impeller::StorageMode::kDeviceTransient;
  }
}

constexpr impeller::StorageMode ToImpellerStorageMode(int value) {
  return ToImpellerStorageMode(static_cast<FlutterGPUStorageMode>(value));
}

constexpr FlutterGPUStorageMode FromImpellerStorageMode(
    impeller::StorageMode value) {
  switch (value) {
    case impeller::StorageMode::kHostVisible:
      return FlutterGPUStorageMode::kHostVisible;
    case impeller::StorageMode::kDevicePrivate:
      return FlutterGPUStorageMode::kDevicePrivate;
    case impeller::StorageMode::kDeviceTransient:
      return FlutterGPUStorageMode::kDeviceTransient;
  }
}

enum class FlutterGPUTextureType {
  kTexture2D,
  kTexture2DMultisample,
  kTextureCube,
  kTextureExternalOES,
  kTexture2DArray,
};

constexpr impeller::TextureType ToImpellerTextureType(
    FlutterGPUTextureType value) {
  switch (value) {
    case FlutterGPUTextureType::kTexture2D:
      return impeller::TextureType::kTexture2D;
    case FlutterGPUTextureType::kTexture2DMultisample:
      return impeller::TextureType::kTexture2DMultisample;
    case FlutterGPUTextureType::kTextureCube:
      return impeller::TextureType::kTextureCube;
    case FlutterGPUTextureType::kTextureExternalOES:
      return impeller::TextureType::kTextureExternalOES;
    case FlutterGPUTextureType::kTexture2DArray:
      return impeller::TextureType::kTexture2DArray;
  }
}

constexpr impeller::TextureType ToImpellerTextureType(int value) {
  return ToImpellerTextureType(static_cast<FlutterGPUTextureType>(value));
}

constexpr FlutterGPUTextureType FromImpellerTextureType(
    impeller::TextureType value) {
  switch (value) {
    case impeller::TextureType::kTexture2D:
      return FlutterGPUTextureType::kTexture2D;
    case impeller::TextureType::kTexture2DMultisample:
      return FlutterGPUTextureType::kTexture2DMultisample;
    case impeller::TextureType::kTextureCube:
      return FlutterGPUTextureType::kTextureCube;
    case impeller::TextureType::kTextureExternalOES:
      return FlutterGPUTextureType::kTextureExternalOES;
    case impeller::TextureType::kTexture2DArray:
      return FlutterGPUTextureType::kTexture2DArray;
  }
}

enum class FlutterGPUPixelFormat {
  kUnknown,
  kA8UNormInt,
  kR8UNormInt,
  kR8G8UNormInt,
  kR8G8B8A8UNormInt,
  kR8G8B8A8UNormIntSRGB,
  kB8G8R8A8UNormInt,
  kB8G8R8A8UNormIntSRGB,
  kR32G32B32A32Float,
  kR16G16B16A16Float,
  kR32Float,
  kS8UInt,
  kD24UnormS8Uint,
  kD32FloatS8UInt,
  // Block-compressed formats. Sample-only; support is per-family.
  kBC1RGBAUNormInt,
  kBC1RGBAUNormIntSRGB,
  kBC3RGBAUNormInt,
  kBC3RGBAUNormIntSRGB,
  kBC5RGUNormInt,
  kBC7RGBAUNormInt,
  kBC7RGBAUNormIntSRGB,
  kETC2RGB8UNormInt,
  kETC2RGB8UNormIntSRGB,
  kETC2RGBA8UNormInt,
  kETC2RGBA8UNormIntSRGB,
  kASTC4x4LDR,
  kASTC4x4LDRSRGB,
  kASTC8x8LDR,
  kASTC8x8LDRSRGB,
  // ASTC HDR has no sRGB variant; the data is already linear floating point.
  kASTC4x4HDR,
  kASTC8x8HDR,
};

enum class FlutterGPUTextureCompressionFamily {
  kBC,
  kETC2,
  kASTC,
  kASTCHDR,
};

constexpr impeller::CompressedTextureFamily ToImpellerCompressedTextureFamily(
    FlutterGPUTextureCompressionFamily value) {
  switch (value) {
    case FlutterGPUTextureCompressionFamily::kBC:
      return impeller::CompressedTextureFamily::kBC;
    case FlutterGPUTextureCompressionFamily::kETC2:
      return impeller::CompressedTextureFamily::kETC2;
    case FlutterGPUTextureCompressionFamily::kASTC:
      return impeller::CompressedTextureFamily::kASTC;
    case FlutterGPUTextureCompressionFamily::kASTCHDR:
      return impeller::CompressedTextureFamily::kASTCHDR;
  }
}

constexpr impeller::CompressedTextureFamily ToImpellerCompressedTextureFamily(
    int value) {
  return ToImpellerCompressedTextureFamily(
      static_cast<FlutterGPUTextureCompressionFamily>(value));
}

constexpr impeller::PixelFormat ToImpellerPixelFormat(
    FlutterGPUPixelFormat value) {
  switch (value) {
    case FlutterGPUPixelFormat::kUnknown:
      return impeller::PixelFormat::kUnknown;
    case FlutterGPUPixelFormat::kA8UNormInt:
      return impeller::PixelFormat::kA8UNormInt;
    case FlutterGPUPixelFormat::kR8UNormInt:
      return impeller::PixelFormat::kR8UNormInt;
    case FlutterGPUPixelFormat::kR8G8UNormInt:
      return impeller::PixelFormat::kR8G8UNormInt;
    case FlutterGPUPixelFormat::kR8G8B8A8UNormInt:
      return impeller::PixelFormat::kR8G8B8A8UNormInt;
    case FlutterGPUPixelFormat::kR8G8B8A8UNormIntSRGB:
      return impeller::PixelFormat::kR8G8B8A8UNormIntSRGB;
    case FlutterGPUPixelFormat::kB8G8R8A8UNormInt:
      return impeller::PixelFormat::kB8G8R8A8UNormInt;
    case FlutterGPUPixelFormat::kB8G8R8A8UNormIntSRGB:
      return impeller::PixelFormat::kB8G8R8A8UNormIntSRGB;
    case FlutterGPUPixelFormat::kR32G32B32A32Float:
      return impeller::PixelFormat::kR32G32B32A32Float;
    case FlutterGPUPixelFormat::kR16G16B16A16Float:
      return impeller::PixelFormat::kR16G16B16A16Float;
    case FlutterGPUPixelFormat::kR32Float:
      return impeller::PixelFormat::kR32Float;
    case FlutterGPUPixelFormat::kS8UInt:
      return impeller::PixelFormat::kS8UInt;
    case FlutterGPUPixelFormat::kD24UnormS8Uint:
      return impeller::PixelFormat::kD24UnormS8Uint;
    case FlutterGPUPixelFormat::kD32FloatS8UInt:
      return impeller::PixelFormat::kD32FloatS8UInt;
    case FlutterGPUPixelFormat::kBC1RGBAUNormInt:
      return impeller::PixelFormat::kBC1RGBAUNormInt;
    case FlutterGPUPixelFormat::kBC1RGBAUNormIntSRGB:
      return impeller::PixelFormat::kBC1RGBAUNormIntSRGB;
    case FlutterGPUPixelFormat::kBC3RGBAUNormInt:
      return impeller::PixelFormat::kBC3RGBAUNormInt;
    case FlutterGPUPixelFormat::kBC3RGBAUNormIntSRGB:
      return impeller::PixelFormat::kBC3RGBAUNormIntSRGB;
    case FlutterGPUPixelFormat::kBC5RGUNormInt:
      return impeller::PixelFormat::kBC5RGUNormInt;
    case FlutterGPUPixelFormat::kBC7RGBAUNormInt:
      return impeller::PixelFormat::kBC7RGBAUNormInt;
    case FlutterGPUPixelFormat::kBC7RGBAUNormIntSRGB:
      return impeller::PixelFormat::kBC7RGBAUNormIntSRGB;
    case FlutterGPUPixelFormat::kETC2RGB8UNormInt:
      return impeller::PixelFormat::kETC2RGB8UNormInt;
    case FlutterGPUPixelFormat::kETC2RGB8UNormIntSRGB:
      return impeller::PixelFormat::kETC2RGB8UNormIntSRGB;
    case FlutterGPUPixelFormat::kETC2RGBA8UNormInt:
      return impeller::PixelFormat::kETC2RGBA8UNormInt;
    case FlutterGPUPixelFormat::kETC2RGBA8UNormIntSRGB:
      return impeller::PixelFormat::kETC2RGBA8UNormIntSRGB;
    case FlutterGPUPixelFormat::kASTC4x4LDR:
      return impeller::PixelFormat::kASTC4x4LDR;
    case FlutterGPUPixelFormat::kASTC4x4LDRSRGB:
      return impeller::PixelFormat::kASTC4x4LDRSRGB;
    case FlutterGPUPixelFormat::kASTC8x8LDR:
      return impeller::PixelFormat::kASTC8x8LDR;
    case FlutterGPUPixelFormat::kASTC8x8LDRSRGB:
      return impeller::PixelFormat::kASTC8x8LDRSRGB;
    case FlutterGPUPixelFormat::kASTC4x4HDR:
      return impeller::PixelFormat::kASTC4x4HDR;
    case FlutterGPUPixelFormat::kASTC8x8HDR:
      return impeller::PixelFormat::kASTC8x8HDR;
  }
}

constexpr impeller::PixelFormat ToImpellerPixelFormat(int value) {
  return ToImpellerPixelFormat(static_cast<FlutterGPUPixelFormat>(value));
}

constexpr FlutterGPUPixelFormat FromImpellerPixelFormat(
    impeller::PixelFormat value) {
  switch (value) {
    case impeller::PixelFormat::kUnknown:
      return FlutterGPUPixelFormat::kUnknown;
    case impeller::PixelFormat::kR32Float:
      return FlutterGPUPixelFormat::kR32Float;
    case impeller::PixelFormat::kA8UNormInt:
      return FlutterGPUPixelFormat::kA8UNormInt;
    case impeller::PixelFormat::kR8UNormInt:
      return FlutterGPUPixelFormat::kR8UNormInt;
    case impeller::PixelFormat::kR8G8UNormInt:
      return FlutterGPUPixelFormat::kR8G8UNormInt;
    case impeller::PixelFormat::kR8G8B8A8UNormInt:
      return FlutterGPUPixelFormat::kR8G8B8A8UNormInt;
    case impeller::PixelFormat::kR8G8B8A8UNormIntSRGB:
      return FlutterGPUPixelFormat::kR8G8B8A8UNormIntSRGB;
    case impeller::PixelFormat::kB8G8R8A8UNormInt:
      return FlutterGPUPixelFormat::kB8G8R8A8UNormInt;
    case impeller::PixelFormat::kB8G8R8A8UNormIntSRGB:
      return FlutterGPUPixelFormat::kB8G8R8A8UNormIntSRGB;
    case impeller::PixelFormat::kR32G32B32A32Float:
      return FlutterGPUPixelFormat::kR32G32B32A32Float;
    case impeller::PixelFormat::kR16G16B16A16Float:
      return FlutterGPUPixelFormat::kR16G16B16A16Float;
    case impeller::PixelFormat::kB10G10R10XR:
    case impeller::PixelFormat::kB10G10R10XRSRGB:
    case impeller::PixelFormat::kB10G10R10A10XR:
      // Apple-only extended-range formats, not exposed by the Flutter GPU API.
      return FlutterGPUPixelFormat::kUnknown;
    case impeller::PixelFormat::kS8UInt:
      return FlutterGPUPixelFormat::kS8UInt;
    case impeller::PixelFormat::kD24UnormS8Uint:
      return FlutterGPUPixelFormat::kD24UnormS8Uint;
    case impeller::PixelFormat::kD32FloatS8UInt:
      return FlutterGPUPixelFormat::kD32FloatS8UInt;
    case impeller::PixelFormat::kBC1RGBAUNormInt:
      return FlutterGPUPixelFormat::kBC1RGBAUNormInt;
    case impeller::PixelFormat::kBC1RGBAUNormIntSRGB:
      return FlutterGPUPixelFormat::kBC1RGBAUNormIntSRGB;
    case impeller::PixelFormat::kBC3RGBAUNormInt:
      return FlutterGPUPixelFormat::kBC3RGBAUNormInt;
    case impeller::PixelFormat::kBC3RGBAUNormIntSRGB:
      return FlutterGPUPixelFormat::kBC3RGBAUNormIntSRGB;
    case impeller::PixelFormat::kBC5RGUNormInt:
      return FlutterGPUPixelFormat::kBC5RGUNormInt;
    case impeller::PixelFormat::kBC7RGBAUNormInt:
      return FlutterGPUPixelFormat::kBC7RGBAUNormInt;
    case impeller::PixelFormat::kBC7RGBAUNormIntSRGB:
      return FlutterGPUPixelFormat::kBC7RGBAUNormIntSRGB;
    case impeller::PixelFormat::kETC2RGB8UNormInt:
      return FlutterGPUPixelFormat::kETC2RGB8UNormInt;
    case impeller::PixelFormat::kETC2RGB8UNormIntSRGB:
      return FlutterGPUPixelFormat::kETC2RGB8UNormIntSRGB;
    case impeller::PixelFormat::kETC2RGBA8UNormInt:
      return FlutterGPUPixelFormat::kETC2RGBA8UNormInt;
    case impeller::PixelFormat::kETC2RGBA8UNormIntSRGB:
      return FlutterGPUPixelFormat::kETC2RGBA8UNormIntSRGB;
    case impeller::PixelFormat::kASTC4x4LDR:
      return FlutterGPUPixelFormat::kASTC4x4LDR;
    case impeller::PixelFormat::kASTC4x4LDRSRGB:
      return FlutterGPUPixelFormat::kASTC4x4LDRSRGB;
    case impeller::PixelFormat::kASTC8x8LDR:
      return FlutterGPUPixelFormat::kASTC8x8LDR;
    case impeller::PixelFormat::kASTC8x8LDRSRGB:
      return FlutterGPUPixelFormat::kASTC8x8LDRSRGB;
    case impeller::PixelFormat::kASTC4x4HDR:
      return FlutterGPUPixelFormat::kASTC4x4HDR;
    case impeller::PixelFormat::kASTC8x8HDR:
      return FlutterGPUPixelFormat::kASTC8x8HDR;
    // 16-bit per channel formats are not yet exposed by the Flutter GPU API.
    case impeller::PixelFormat::kR16Float:
    case impeller::PixelFormat::kR16G16Float:
    case impeller::PixelFormat::kR16UNormInt:
    case impeller::PixelFormat::kR16SNormInt:
    case impeller::PixelFormat::kR16G16UNormInt:
    case impeller::PixelFormat::kR16G16SNormInt:
    case impeller::PixelFormat::kR16G16B16A16UNormInt:
      return FlutterGPUPixelFormat::kUnknown;
  }
}

enum class FlutterGPUBlendFactor {
  kZero,
  kOne,
  kSourceColor,
  kOneMinusSourceColor,
  kSourceAlpha,
  kOneMinusSourceAlpha,
  kDestinationColor,
  kOneMinusDestinationColor,
  kDestinationAlpha,
  kOneMinusDestinationAlpha,
  kSourceAlphaSaturated,
  kBlendColor,
  kOneMinusBlendColor,
  kBlendAlpha,
  kOneMinusBlendAlpha,
};

constexpr impeller::BlendFactor ToImpellerBlendFactor(
    FlutterGPUBlendFactor value) {
  switch (value) {
    case FlutterGPUBlendFactor::kZero:
      return impeller::BlendFactor::kZero;
    case FlutterGPUBlendFactor::kOne:
      return impeller::BlendFactor::kOne;
    case FlutterGPUBlendFactor::kSourceColor:
      return impeller::BlendFactor::kSourceColor;
    case FlutterGPUBlendFactor::kOneMinusSourceColor:
      return impeller::BlendFactor::kOneMinusSourceColor;
    case FlutterGPUBlendFactor::kSourceAlpha:
      return impeller::BlendFactor::kSourceAlpha;
    case FlutterGPUBlendFactor::kOneMinusSourceAlpha:
      return impeller::BlendFactor::kOneMinusSourceAlpha;
    case FlutterGPUBlendFactor::kDestinationColor:
      return impeller::BlendFactor::kDestinationColor;
    case FlutterGPUBlendFactor::kOneMinusDestinationColor:
      return impeller::BlendFactor::kOneMinusDestinationColor;
    case FlutterGPUBlendFactor::kDestinationAlpha:
      return impeller::BlendFactor::kDestinationAlpha;
    case FlutterGPUBlendFactor::kOneMinusDestinationAlpha:
      return impeller::BlendFactor::kOneMinusDestinationAlpha;
    case FlutterGPUBlendFactor::kSourceAlphaSaturated:
      return impeller::BlendFactor::kSourceAlphaSaturated;
    case FlutterGPUBlendFactor::kBlendColor:
      return impeller::BlendFactor::kBlendColor;
    case FlutterGPUBlendFactor::kOneMinusBlendColor:
      return impeller::BlendFactor::kOneMinusBlendColor;
    case FlutterGPUBlendFactor::kBlendAlpha:
      return impeller::BlendFactor::kBlendAlpha;
    case FlutterGPUBlendFactor::kOneMinusBlendAlpha:
      return impeller::BlendFactor::kOneMinusBlendAlpha;
  }
}

constexpr impeller::BlendFactor ToImpellerBlendFactor(int value) {
  return ToImpellerBlendFactor(static_cast<FlutterGPUBlendFactor>(value));
}

enum class FlutterGPUBlendOperation {
  kAdd,
  kSubtract,
  kReverseSubtract,
};

constexpr impeller::BlendOperation ToImpellerBlendOperation(
    FlutterGPUBlendOperation value) {
  switch (value) {
    case FlutterGPUBlendOperation::kAdd:
      return impeller::BlendOperation::kAdd;
    case FlutterGPUBlendOperation::kSubtract:
      return impeller::BlendOperation::kSubtract;
    case FlutterGPUBlendOperation::kReverseSubtract:
      return impeller::BlendOperation::kReverseSubtract;
  }
}

constexpr impeller::BlendOperation ToImpellerBlendOperation(int value) {
  return ToImpellerBlendOperation(static_cast<FlutterGPUBlendOperation>(value));
}

enum class FlutterGPULoadAction {
  kDontCare,
  kLoad,
  kClear,
};

constexpr impeller::LoadAction ToImpellerLoadAction(
    FlutterGPULoadAction value) {
  switch (value) {
    case FlutterGPULoadAction::kDontCare:
      return impeller::LoadAction::kDontCare;
    case FlutterGPULoadAction::kLoad:
      return impeller::LoadAction::kLoad;
    case FlutterGPULoadAction::kClear:
      return impeller::LoadAction::kClear;
  }
}

constexpr impeller::LoadAction ToImpellerLoadAction(int value) {
  return ToImpellerLoadAction(static_cast<FlutterGPULoadAction>(value));
}

enum class FlutterGPUStoreAction {
  kDontCare,
  kStore,
  kMultisampleResolve,
  kStoreAndMultisampleResolve,
};

constexpr impeller::StoreAction ToImpellerStoreAction(
    FlutterGPUStoreAction value) {
  switch (value) {
    case FlutterGPUStoreAction::kDontCare:
      return impeller::StoreAction::kDontCare;
    case FlutterGPUStoreAction::kStore:
      return impeller::StoreAction::kStore;
    case FlutterGPUStoreAction::kMultisampleResolve:
      return impeller::StoreAction::kMultisampleResolve;
    case FlutterGPUStoreAction::kStoreAndMultisampleResolve:
      return impeller::StoreAction::kStoreAndMultisampleResolve;
  }
}

constexpr impeller::StoreAction ToImpellerStoreAction(int value) {
  return ToImpellerStoreAction(static_cast<FlutterGPUStoreAction>(value));
}

enum class FlutterGPUShaderStage {
  kVertex,
  kFragment,
};

constexpr impeller::ShaderStage ToImpellerShaderStage(
    FlutterGPUShaderStage value) {
  switch (value) {
    case FlutterGPUShaderStage::kVertex:
      return impeller::ShaderStage::kVertex;
    case FlutterGPUShaderStage::kFragment:
      return impeller::ShaderStage::kFragment;
  }
}

constexpr impeller::ShaderStage ToImpellerShaderStage(int value) {
  return ToImpellerShaderStage(static_cast<FlutterGPUShaderStage>(value));
}

constexpr FlutterGPUShaderStage FromImpellerShaderStage(
    impeller::ShaderStage value) {
  switch (value) {
    case impeller::ShaderStage::kVertex:
      return FlutterGPUShaderStage::kVertex;
    case impeller::ShaderStage::kFragment:
      return FlutterGPUShaderStage::kFragment;
    case impeller::ShaderStage::kUnknown:
    case impeller::ShaderStage::kCompute:
      FML_LOG(FATAL) << "Invalid Flutter GPU ShaderStage "
                     << static_cast<size_t>(value);
      FML_UNREACHABLE();
  }
}

enum class FlutterGPUMinMagFilter {
  kNearest,
  kLinear,
};

constexpr impeller::MinMagFilter ToImpellerMinMagFilter(
    FlutterGPUMinMagFilter value) {
  switch (value) {
    case FlutterGPUMinMagFilter::kNearest:
      return impeller::MinMagFilter::kNearest;
    case FlutterGPUMinMagFilter::kLinear:
      return impeller::MinMagFilter::kLinear;
  }
}

constexpr impeller::MinMagFilter ToImpellerMinMagFilter(int value) {
  return ToImpellerMinMagFilter(static_cast<FlutterGPUMinMagFilter>(value));
}

enum class FlutterGPUMipFilter {
  kNearest,
  kLinear,
};

constexpr impeller::MipFilter ToImpellerMipFilter(FlutterGPUMipFilter value) {
  switch (value) {
    case FlutterGPUMipFilter::kNearest:
      return impeller::MipFilter::kNearest;
    case FlutterGPUMipFilter::kLinear:
      return impeller::MipFilter::kLinear;
  }
}

constexpr impeller::MipFilter ToImpellerMipFilter(int value) {
  return ToImpellerMipFilter(static_cast<FlutterGPUMipFilter>(value));
}

enum class FlutterGPUSamplerAddressMode {
  kClampToEdge,
  kRepeat,
  kMirror,
};

constexpr impeller::SamplerAddressMode ToImpellerSamplerAddressMode(
    FlutterGPUSamplerAddressMode value) {
  switch (value) {
    case FlutterGPUSamplerAddressMode::kClampToEdge:
      return impeller::SamplerAddressMode::kClampToEdge;
    case FlutterGPUSamplerAddressMode::kRepeat:
      return impeller::SamplerAddressMode::kRepeat;
    case FlutterGPUSamplerAddressMode::kMirror:
      return impeller::SamplerAddressMode::kMirror;
  }
}

constexpr impeller::SamplerAddressMode ToImpellerSamplerAddressMode(int value) {
  return ToImpellerSamplerAddressMode(
      static_cast<FlutterGPUSamplerAddressMode>(value));
}

/// Builds a sampler descriptor from the enum indices and anisotropy clamp
/// that `SamplerOptions` marshals across the Dart boundary.
inline impeller::SamplerDescriptor ToImpellerSamplerDescriptor(
    int min_filter,
    int mag_filter,
    int mip_filter,
    int width_address_mode,
    int height_address_mode,
    int max_anisotropy) {
  impeller::SamplerDescriptor desc;
  desc.min_filter = ToImpellerMinMagFilter(min_filter);
  desc.mag_filter = ToImpellerMinMagFilter(mag_filter);
  desc.mip_filter = ToImpellerMipFilter(mip_filter);
  desc.width_address_mode = ToImpellerSamplerAddressMode(width_address_mode);
  desc.height_address_mode = ToImpellerSamplerAddressMode(height_address_mode);
  // Backends clamp this to the device limit reported by
  // Capabilities::GetMaxSamplerAnisotropy.
  desc.max_anisotropy =
      static_cast<uint8_t>(std::clamp(max_anisotropy, 1, 255));
  return desc;
}

enum class FlutterGPUIndexType {
  k16bit,
  k32bit,
};

constexpr impeller::IndexType ToImpellerIndexType(FlutterGPUIndexType value) {
  switch (value) {
    case FlutterGPUIndexType::k16bit:
      return impeller::IndexType::k16bit;
    case FlutterGPUIndexType::k32bit:
      return impeller::IndexType::k32bit;
  }
}

constexpr impeller::IndexType ToImpellerIndexType(int value) {
  return ToImpellerIndexType(static_cast<FlutterGPUIndexType>(value));
}

enum class FlutterGPUPrimitiveType {
  kTriangle,
  kTriangleStrip,
  kLine,
  kLineStrip,
  kPoint,
};

constexpr impeller::PrimitiveType ToImpellerPrimitiveType(
    FlutterGPUPrimitiveType value) {
  switch (value) {
    case FlutterGPUPrimitiveType::kTriangle:
      return impeller::PrimitiveType::kTriangle;
    case FlutterGPUPrimitiveType::kTriangleStrip:
      return impeller::PrimitiveType::kTriangleStrip;
    case FlutterGPUPrimitiveType::kLine:
      return impeller::PrimitiveType::kLine;
    case FlutterGPUPrimitiveType::kLineStrip:
      return impeller::PrimitiveType::kLineStrip;
    case FlutterGPUPrimitiveType::kPoint:
      return impeller::PrimitiveType::kPoint;
  }
}

constexpr impeller::PrimitiveType ToImpellerPrimitiveType(int value) {
  return ToImpellerPrimitiveType(static_cast<FlutterGPUPrimitiveType>(value));
}

enum class FlutterGPUCompareFunction {
  kNever,
  kAlways,
  kLess,
  kEqual,
  kLessEqual,
  kGreater,
  kNotEqual,
  kGreaterEqual,
};

constexpr impeller::CompareFunction ToImpellerCompareFunction(
    FlutterGPUCompareFunction value) {
  switch (value) {
    case FlutterGPUCompareFunction::kNever:
      return impeller::CompareFunction::kNever;
    case FlutterGPUCompareFunction::kAlways:
      return impeller::CompareFunction::kAlways;
    case FlutterGPUCompareFunction::kLess:
      return impeller::CompareFunction::kLess;
    case FlutterGPUCompareFunction::kEqual:
      return impeller::CompareFunction::kEqual;
    case FlutterGPUCompareFunction::kLessEqual:
      return impeller::CompareFunction::kLessEqual;
    case FlutterGPUCompareFunction::kGreater:
      return impeller::CompareFunction::kGreater;
    case FlutterGPUCompareFunction::kNotEqual:
      return impeller::CompareFunction::kNotEqual;
    case FlutterGPUCompareFunction::kGreaterEqual:
      return impeller::CompareFunction::kGreaterEqual;
  }
}

constexpr impeller::CompareFunction ToImpellerCompareFunction(int value) {
  return ToImpellerCompareFunction(
      static_cast<FlutterGPUCompareFunction>(value));
}

enum class FlutterGPUStencilOperation {
  kKeep,
  kZero,
  kSetToReferenceValue,
  kIncrementClamp,
  kDecrementClamp,
  kInvert,
  kIncrementWrap,
  kDecrementWrap,
};

constexpr impeller::StencilOperation ToImpellerStencilOperation(
    FlutterGPUStencilOperation value) {
  switch (value) {
    case FlutterGPUStencilOperation::kKeep:
      return impeller::StencilOperation::kKeep;
    case FlutterGPUStencilOperation::kZero:
      return impeller::StencilOperation::kZero;
    case FlutterGPUStencilOperation::kSetToReferenceValue:
      return impeller::StencilOperation::kSetToReferenceValue;
    case FlutterGPUStencilOperation::kIncrementClamp:
      return impeller::StencilOperation::kIncrementClamp;
    case FlutterGPUStencilOperation::kDecrementClamp:
      return impeller::StencilOperation::kDecrementClamp;
    case FlutterGPUStencilOperation::kInvert:
      return impeller::StencilOperation::kInvert;
    case FlutterGPUStencilOperation::kIncrementWrap:
      return impeller::StencilOperation::kIncrementWrap;
    case FlutterGPUStencilOperation::kDecrementWrap:
      return impeller::StencilOperation::kDecrementWrap;
  }
}

constexpr impeller::StencilOperation ToImpellerStencilOperation(int value) {
  return ToImpellerStencilOperation(
      static_cast<FlutterGPUStencilOperation>(value));
}

enum class FlutterGPUCullMode {
  kNone,
  kFrontFace,
  kBackFace,
};

constexpr impeller::CullMode ToImpellerCullMode(FlutterGPUCullMode value) {
  switch (value) {
    case FlutterGPUCullMode::kNone:
      return impeller::CullMode::kNone;
    case FlutterGPUCullMode::kFrontFace:
      return impeller::CullMode::kFrontFace;
    case FlutterGPUCullMode::kBackFace:
      return impeller::CullMode::kBackFace;
  }
}

constexpr impeller::CullMode ToImpellerCullMode(int value) {
  return ToImpellerCullMode(static_cast<FlutterGPUCullMode>(value));
}

enum class FlutterGPUWindingOrder {
  kClockwise,
  kCounterClockwise,
};

constexpr impeller::WindingOrder ToImpellerWindingOrder(
    FlutterGPUWindingOrder value) {
  switch (value) {
    case FlutterGPUWindingOrder::kClockwise:
      return impeller::WindingOrder::kClockwise;
    case FlutterGPUWindingOrder::kCounterClockwise:
      return impeller::WindingOrder::kCounterClockwise;
  }
}

constexpr impeller::WindingOrder ToImpellerWindingOrder(int value) {
  return ToImpellerWindingOrder(static_cast<FlutterGPUWindingOrder>(value));
}

enum class FlutterGPUPolygonMode {
  kFill,
  kLine,
};

constexpr impeller::PolygonMode ToImpellerPolygonMode(
    FlutterGPUPolygonMode value) {
  switch (value) {
    case FlutterGPUPolygonMode::kFill:
      return impeller::PolygonMode::kFill;
    case FlutterGPUPolygonMode::kLine:
      return impeller::PolygonMode::kLine;
  }
}

constexpr impeller::PolygonMode ToImpellerPolygonMode(int value) {
  return ToImpellerPolygonMode(static_cast<FlutterGPUPolygonMode>(value));
}

// Mirrors `VertexFormat` in `gpu/lib/src/vertex_layout.dart`, which crosses
// to native as its enum index.
enum class FlutterGPUVertexFormat {
  kFloat32,
  kFloat32x2,
  kFloat32x3,
  kFloat32x4,
  kUInt32,
  kUInt32x2,
  kUInt32x3,
  kUInt32x4,
  kSInt32,
  kSInt32x2,
  kSInt32x3,
  kSInt32x4,
  kFloat16,
  kFloat16x2,
  kFloat16x3,
  kFloat16x4,
  kUInt8,
  kUInt8x2,
  kUInt8x3,
  kUInt8x4,
  kSInt8,
  kSInt8x2,
  kSInt8x3,
  kSInt8x4,
  kUNorm8,
  kUNorm8x2,
  kUNorm8x3,
  kUNorm8x4,
  kSNorm8,
  kSNorm8x2,
  kSNorm8x3,
  kSNorm8x4,
  kUNorm8x4BGRA,
  kUInt16,
  kUInt16x2,
  kUInt16x3,
  kUInt16x4,
  kSInt16,
  kSInt16x2,
  kSInt16x3,
  kSInt16x4,
  kUNorm16,
  kUNorm16x2,
  kUNorm16x3,
  kUNorm16x4,
  kSNorm16,
  kSNorm16x2,
  kSNorm16x3,
  kSNorm16x4,
  kUNormR10G10B10A2,
};

constexpr int kFlutterGPUVertexFormatCount =
    static_cast<int>(FlutterGPUVertexFormat::kUNormR10G10B10A2) + 1;

struct FlutterGPUVertexFormatInfo {
  impeller::VertexAttributeFormat format;
  size_t bytes_per_element;
  // The name of the Dart enum value, for error messages.
  const char* name;
};

constexpr FlutterGPUVertexFormatInfo GetVertexFormatInfo(
    FlutterGPUVertexFormat value) {
  using Format = impeller::VertexAttributeFormat;
  switch (value) {
    case FlutterGPUVertexFormat::kFloat32:
      return {Format::kFloat32, 4, "float32"};
    case FlutterGPUVertexFormat::kFloat32x2:
      return {Format::kFloat32x2, 8, "float32x2"};
    case FlutterGPUVertexFormat::kFloat32x3:
      return {Format::kFloat32x3, 12, "float32x3"};
    case FlutterGPUVertexFormat::kFloat32x4:
      return {Format::kFloat32x4, 16, "float32x4"};
    case FlutterGPUVertexFormat::kUInt32:
      return {Format::kUInt32, 4, "uint32"};
    case FlutterGPUVertexFormat::kUInt32x2:
      return {Format::kUInt32x2, 8, "uint32x2"};
    case FlutterGPUVertexFormat::kUInt32x3:
      return {Format::kUInt32x3, 12, "uint32x3"};
    case FlutterGPUVertexFormat::kUInt32x4:
      return {Format::kUInt32x4, 16, "uint32x4"};
    case FlutterGPUVertexFormat::kSInt32:
      return {Format::kSInt32, 4, "sint32"};
    case FlutterGPUVertexFormat::kSInt32x2:
      return {Format::kSInt32x2, 8, "sint32x2"};
    case FlutterGPUVertexFormat::kSInt32x3:
      return {Format::kSInt32x3, 12, "sint32x3"};
    case FlutterGPUVertexFormat::kSInt32x4:
      return {Format::kSInt32x4, 16, "sint32x4"};
    case FlutterGPUVertexFormat::kFloat16:
      return {Format::kFloat16, 2, "float16"};
    case FlutterGPUVertexFormat::kFloat16x2:
      return {Format::kFloat16x2, 4, "float16x2"};
    case FlutterGPUVertexFormat::kFloat16x3:
      return {Format::kFloat16x3, 6, "float16x3"};
    case FlutterGPUVertexFormat::kFloat16x4:
      return {Format::kFloat16x4, 8, "float16x4"};
    case FlutterGPUVertexFormat::kUInt8:
      return {Format::kUInt8, 1, "uint8"};
    case FlutterGPUVertexFormat::kUInt8x2:
      return {Format::kUInt8x2, 2, "uint8x2"};
    case FlutterGPUVertexFormat::kUInt8x3:
      return {Format::kUInt8x3, 3, "uint8x3"};
    case FlutterGPUVertexFormat::kUInt8x4:
      return {Format::kUInt8x4, 4, "uint8x4"};
    case FlutterGPUVertexFormat::kSInt8:
      return {Format::kSInt8, 1, "sint8"};
    case FlutterGPUVertexFormat::kSInt8x2:
      return {Format::kSInt8x2, 2, "sint8x2"};
    case FlutterGPUVertexFormat::kSInt8x3:
      return {Format::kSInt8x3, 3, "sint8x3"};
    case FlutterGPUVertexFormat::kSInt8x4:
      return {Format::kSInt8x4, 4, "sint8x4"};
    case FlutterGPUVertexFormat::kUNorm8:
      return {Format::kUNorm8, 1, "unorm8"};
    case FlutterGPUVertexFormat::kUNorm8x2:
      return {Format::kUNorm8x2, 2, "unorm8x2"};
    case FlutterGPUVertexFormat::kUNorm8x3:
      return {Format::kUNorm8x3, 3, "unorm8x3"};
    case FlutterGPUVertexFormat::kUNorm8x4:
      return {Format::kUNorm8x4, 4, "unorm8x4"};
    case FlutterGPUVertexFormat::kSNorm8:
      return {Format::kSNorm8, 1, "snorm8"};
    case FlutterGPUVertexFormat::kSNorm8x2:
      return {Format::kSNorm8x2, 2, "snorm8x2"};
    case FlutterGPUVertexFormat::kSNorm8x3:
      return {Format::kSNorm8x3, 3, "snorm8x3"};
    case FlutterGPUVertexFormat::kSNorm8x4:
      return {Format::kSNorm8x4, 4, "snorm8x4"};
    case FlutterGPUVertexFormat::kUNorm8x4BGRA:
      return {Format::kUNorm8x4BGRA, 4, "unorm8x4Bgra"};
    case FlutterGPUVertexFormat::kUInt16:
      return {Format::kUInt16, 2, "uint16"};
    case FlutterGPUVertexFormat::kUInt16x2:
      return {Format::kUInt16x2, 4, "uint16x2"};
    case FlutterGPUVertexFormat::kUInt16x3:
      return {Format::kUInt16x3, 6, "uint16x3"};
    case FlutterGPUVertexFormat::kUInt16x4:
      return {Format::kUInt16x4, 8, "uint16x4"};
    case FlutterGPUVertexFormat::kSInt16:
      return {Format::kSInt16, 2, "sint16"};
    case FlutterGPUVertexFormat::kSInt16x2:
      return {Format::kSInt16x2, 4, "sint16x2"};
    case FlutterGPUVertexFormat::kSInt16x3:
      return {Format::kSInt16x3, 6, "sint16x3"};
    case FlutterGPUVertexFormat::kSInt16x4:
      return {Format::kSInt16x4, 8, "sint16x4"};
    case FlutterGPUVertexFormat::kUNorm16:
      return {Format::kUNorm16, 2, "unorm16"};
    case FlutterGPUVertexFormat::kUNorm16x2:
      return {Format::kUNorm16x2, 4, "unorm16x2"};
    case FlutterGPUVertexFormat::kUNorm16x3:
      return {Format::kUNorm16x3, 6, "unorm16x3"};
    case FlutterGPUVertexFormat::kUNorm16x4:
      return {Format::kUNorm16x4, 8, "unorm16x4"};
    case FlutterGPUVertexFormat::kSNorm16:
      return {Format::kSNorm16, 2, "snorm16"};
    case FlutterGPUVertexFormat::kSNorm16x2:
      return {Format::kSNorm16x2, 4, "snorm16x2"};
    case FlutterGPUVertexFormat::kSNorm16x3:
      return {Format::kSNorm16x3, 6, "snorm16x3"};
    case FlutterGPUVertexFormat::kSNorm16x4:
      return {Format::kSNorm16x4, 8, "snorm16x4"};
    case FlutterGPUVertexFormat::kUNormR10G10B10A2:
      return {Format::kUNormR10G10B10A2, 4, "unorm10_10_10_2"};
  }
}

// Returns no value when `value` is not the index of a Dart `VertexFormat`.
constexpr std::optional<FlutterGPUVertexFormatInfo> GetVertexFormatInfo(
    int value) {
  if (value < 0 || value >= kFlutterGPUVertexFormatCount) {
    return std::nullopt;
  }
  return GetVertexFormatInfo(static_cast<FlutterGPUVertexFormat>(value));
}

constexpr impeller::VertexAttributeFormat ToImpellerVertexAttributeFormat(
    int value) {
  const std::optional<FlutterGPUVertexFormatInfo> info =
      GetVertexFormatInfo(value);
  return info.has_value() ? info->format
                          : impeller::VertexAttributeFormat::kInvalid;
}

}  // namespace gpu
}  // namespace flutter

#endif  // FLUTTER_LIB_GPU_FORMATS_H_
