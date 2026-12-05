// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/context.h"

#include <future>

#include "flutter/lib/gpu/formats.h"
#include "flutter/lib/gpu/replay.h"
#include "flutter/lib/ui/ui_dart_state.h"
#include "fml/make_copyable.h"
#include "impeller/core/allocator.h"
#include "impeller/core/formats.h"
#include "impeller/core/texture_descriptor.h"
#include "impeller/renderer/context.h"
#include "tonic/converter/dart_converter.h"

namespace flutter {
namespace gpu {

bool SupportsNormalOffscreenMSAA(const impeller::Context& context) {
  auto& capabilities = context.GetCapabilities();
  return capabilities->SupportsOffscreenMSAA() &&
         !capabilities->SupportsImplicitResolvingMSAA();
}

bool SupportsCompute(const impeller::Context& context) {
  switch (context.GetBackendType()) {
    case impeller::Context::BackendType::kMetal:
    case impeller::Context::BackendType::kVulkan:
      return true;
    case impeller::Context::BackendType::kOpenGLES:
      return false;
  }
  return false;
}

IMPLEMENT_WRAPPERTYPEINFO(flutter_gpu, Context);

std::shared_ptr<impeller::Context> Context::default_context_;

void Context::SetOverrideContext(std::shared_ptr<impeller::Context> context) {
  default_context_ = std::move(context);
}

std::shared_ptr<impeller::Context> Context::GetOverrideContext() {
  return default_context_;
}

std::shared_ptr<impeller::Context> Context::GetDefaultContext(
    std::optional<std::string>& out_error) {
  auto override_context = GetOverrideContext();
  if (override_context) {
    return override_context;
  }

  auto dart_state = flutter::UIDartState::Current();
  if (!dart_state->IsImpellerEnabled()) {
    out_error =
        "Flutter GPU requires the Impeller rendering backend, but Impeller is "
        "not enabled. For more details about where Impeller is available and "
        "how to enable it, see: https://docs.flutter.dev/perf/impeller";
    return nullptr;
  }
  if (!dart_state->IsFlutterGPUEnabled()) {
    out_error =
        "Flutter GPU must be enabled via the Flutter GPU manifest "
        "setting. This can be done either via command line argument "
        "--enable-flutter-gpu or "
        "by adding the FLTEnableFlutterGPU key set to true in the Info.plist "
        "on iOS/macOS, or the io.flutter.embedding.android.EnableFlutterGPU "
        "metadata key to true in the AndroidManifest.xml on Android.";
    return nullptr;
  }
  // Grab the Impeller context from the IO manager.
  std::promise<std::shared_ptr<impeller::Context>> context_promise;
  auto impeller_context_future = context_promise.get_future();
  fml::TaskRunner::RunNowOrPostTask(
      dart_state->GetTaskRunners().GetIOTaskRunner(),
      fml::MakeCopyable([promise = std::move(context_promise),
                         io_manager = dart_state->GetIOManager()]() mutable {
        promise.set_value(io_manager ? io_manager->GetImpellerContext()
                                     : nullptr);
      }));
  auto context = impeller_context_future.get();

  if (!context) {
    out_error = "Unable to retrieve the Impeller context.";
  }
  return context;
}

Context::Context(std::shared_ptr<impeller::Context> context)
    : context_(std::move(context)),
      replay_queue_(
          std::make_shared<ReplayQueue>(context_,
                                        ReplayQueue::GetCurrentTaskRunner())) {}

Context::~Context() = default;

impeller::Context& Context::GetContext() {
  return *context_;
}

std::shared_ptr<impeller::Context>& Context::GetContextShared() {
  return context_;
}

}  // namespace gpu
}  // namespace flutter

//----------------------------------------------------------------------------
/// Exports
///

Dart_Handle InternalFlutterGpu_Context_InitializeDefault(Dart_Handle wrapper) {
  std::optional<std::string> out_error;
  auto impeller_context = flutter::gpu::Context::GetDefaultContext(out_error);
  if (out_error.has_value()) {
    return tonic::ToDart(out_error.value());
  }

  auto res = fml::MakeRefCounted<flutter::gpu::Context>(impeller_context);
  res->AssociateWithDartWrapper(wrapper);

  return Dart_Null();
}

extern int InternalFlutterGpu_Context_GetDefaultColorFormat(
    flutter::gpu::Context* wrapper) {
  return static_cast<int>(flutter::gpu::FromImpellerPixelFormat(
      wrapper->GetContext().GetCapabilities()->GetDefaultColorFormat()));
}

extern int InternalFlutterGpu_Context_GetDefaultStencilFormat(
    flutter::gpu::Context* wrapper) {
  return static_cast<int>(flutter::gpu::FromImpellerPixelFormat(
      wrapper->GetContext().GetCapabilities()->GetDefaultStencilFormat()));
}

extern int InternalFlutterGpu_Context_GetDefaultDepthStencilFormat(
    flutter::gpu::Context* wrapper) {
  return static_cast<int>(flutter::gpu::FromImpellerPixelFormat(
      wrapper->GetContext().GetCapabilities()->GetDefaultDepthStencilFormat()));
}

extern int InternalFlutterGpu_Context_GetMinimumUniformByteAlignment(
    flutter::gpu::Context* wrapper) {
  return wrapper->GetContext().GetCapabilities()->GetMinimumUniformAlignment();
}

extern int InternalFlutterGpu_Context_GetMinimumStorageBufferAlignment(
    flutter::gpu::Context* wrapper) {
  return wrapper->GetContext()
      .GetCapabilities()
      ->GetMinimumStorageBufferAlignment();
}

extern bool InternalFlutterGpu_Context_GetSupportsCompute(
    flutter::gpu::Context* wrapper) {
  return flutter::gpu::SupportsCompute(wrapper->GetContext());
}

// A render target must be both attachable and creatable, so this is the
// smaller of the attachment limit and the allocator's texture size limit, which
// on Vulkan are separate (maxFramebufferWidth/Height and maxImageDimension2D)
// and not ordered by the spec.
//
// TODO(spydon): On OpenGL ES, a render-target-only depth/stencil texture, or an
// MSAA color texture without implicit resolve, is a renderbuffer, bounded by
// GL_MAX_RENDERBUFFER_SIZE rather than GL_MAX_TEXTURE_SIZE.
// CapabilitiesGLES::GetMaximumRenderPassAttachmentSize should take that and
// GL_MAX_VIEWPORT_DIMS into account.
extern uint32_t InternalFlutterGpu_Context_GetMaximumRenderTargetSize(
    flutter::gpu::Context* wrapper,
    int dimension) {
  const impeller::Context& context = wrapper->GetContext();
  const impeller::ISize size =
      context.GetCapabilities()->GetMaximumRenderPassAttachmentSize().Min(
          context.GetResourceAllocator()->GetMaxTextureSizeSupported());
  switch (dimension) {
    case 0:
      return static_cast<uint32_t>(size.width);
    case 1:
      return static_cast<uint32_t>(size.height);
    default:
      return 0u;
  }
}

// The compute limits are zero wherever Flutter GPU does not support compute,
// whatever the backend reports.

extern uint32_t
InternalFlutterGpu_Context_GetMaximumComputeWorkgroupInvocations(
    flutter::gpu::Context* wrapper) {
  const impeller::Context& context = wrapper->GetContext();
  if (!flutter::gpu::SupportsCompute(context)) {
    return 0u;
  }
  return context.GetCapabilities()
      ->GetComputeLimits()
      .max_workgroup_invocations;
}

extern uint32_t InternalFlutterGpu_Context_GetMaximumComputeWorkgroupSize(
    flutter::gpu::Context* wrapper,
    int dimension) {
  const impeller::Context& context = wrapper->GetContext();
  if (!flutter::gpu::SupportsCompute(context) || dimension < 0 ||
      dimension > 2) {
    return 0u;
  }
  return context.GetCapabilities()
      ->GetComputeLimits()
      .max_workgroup_size[dimension];
}

extern uint32_t InternalFlutterGpu_Context_GetMaximumComputeWorkgroupCount(
    flutter::gpu::Context* wrapper,
    int dimension) {
  const impeller::Context& context = wrapper->GetContext();
  if (!flutter::gpu::SupportsCompute(context) || dimension < 0 ||
      dimension > 2) {
    return 0u;
  }
  return context.GetCapabilities()
      ->GetComputeLimits()
      .max_workgroup_count[dimension];
}

extern int64_t InternalFlutterGpu_Context_GetMaximumComputeSharedMemorySize(
    flutter::gpu::Context* wrapper) {
  const impeller::Context& context = wrapper->GetContext();
  if (!flutter::gpu::SupportsCompute(context)) {
    return 0;
  }
  return static_cast<int64_t>(
      context.GetCapabilities()->GetComputeLimits().max_shared_memory_size);
}

extern bool InternalFlutterGpu_Context_GetSupportsOffscreenMSAA(
    flutter::gpu::Context* wrapper) {
  return flutter::gpu::SupportsNormalOffscreenMSAA(wrapper->GetContext());
}

extern bool InternalFlutterGpu_Context_GetSupportsFramebufferRenderMipmap(
    flutter::gpu::Context* wrapper) {
  return wrapper->GetContext()
      .GetCapabilities()
      ->SupportsFramebufferRenderMipmap();
}

extern bool InternalFlutterGpu_Context_GetSupportsManuallyMippedTextures(
    flutter::gpu::Context* wrapper) {
  return wrapper->GetContext()
      .GetCapabilities()
      ->SupportsManuallyMippedTextures();
}

extern bool InternalFlutterGpu_Context_GetSupportsTextureArrays(
    flutter::gpu::Context* wrapper) {
  // TODO(bdero): Shader bundles do not carry an OpenGL ES 3.0 shader variant
  // yet, so user shaders cannot sample 2D array textures on the GLES backend
  // even when the context itself supports them. Once the bundle format gains
  // an ES 3.0 variant, gate on the context capability alone.
  if (wrapper->GetContext().GetBackendType() ==
      impeller::Context::BackendType::kOpenGLES) {
    return false;
  }
  return wrapper->GetContext().GetCapabilities()->SupportsTextureArrays();
}

extern int InternalFlutterGpu_Context_GetMaxSamplerAnisotropy(
    flutter::gpu::Context* wrapper) {
  return wrapper->GetContext().GetCapabilities()->GetMaxSamplerAnisotropy();
}

extern bool InternalFlutterGpu_Context_SupportsTextureCompression(
    flutter::gpu::Context* wrapper,
    int family) {
  return wrapper->GetContext().GetCapabilities()->SupportsTextureCompression(
      flutter::gpu::ToImpellerCompressedTextureFamily(family));
}

extern bool InternalFlutterGpu_Context_SupportsTextureFormat(
    flutter::gpu::Context* wrapper,
    int format,
    bool render_target,
    bool shader_read,
    bool shader_write) {
  const impeller::PixelFormat impeller_format =
      flutter::gpu::ToImpellerPixelFormat(format);
  if (impeller_format == impeller::PixelFormat::kUnknown) {
    return false;
  }
  // Compressed formats are sample-only: shader_read must be true, and
  // render-target or shader-write usage is never available.
  if (impeller::IsCompressed(impeller_format)) {
    if (render_target || shader_write || !shader_read) {
      return false;
    }
    return wrapper->GetContext().GetCapabilities()->SupportsTextureCompression(
        impeller::CompressedTextureFamilyForFormat(impeller_format));
  }
  // The 16-bit per channel formats are sample-only too, and each family is
  // gated by its own capability.
  if (impeller::IsNorm16(impeller_format) ||
      impeller::IsSampleOnlyFloat16(impeller_format)) {
    if (render_target || shader_write || !shader_read) {
      return false;
    }
    const auto& capabilities = wrapper->GetContext().GetCapabilities();
    return impeller::IsNorm16(impeller_format)
               ? capabilities->SupportsNorm16Sampling()
               : capabilities->SupportsFloat16Formats();
  }
  // For the remaining uncompressed formats, today's Impeller capability
  // surface does not expose a per-format usage query, so this returns true.
  // As that surface grows it should be wired in here.
  return true;
}

extern bool InternalFlutterGpu_Context_Supports16BitTextureLinearFiltering(
    flutter::gpu::Context* wrapper,
    int format) {
  const impeller::PixelFormat impeller_format =
      flutter::gpu::ToImpellerPixelFormat(format);
  const auto& capabilities = wrapper->GetContext().GetCapabilities();
  if (impeller::IsNorm16(impeller_format)) {
    return capabilities->SupportsNorm16LinearFiltering(impeller_format);
  }
  return impeller::IsSampleOnlyFloat16(impeller_format) &&
         capabilities->SupportsFloat16Formats();
}
