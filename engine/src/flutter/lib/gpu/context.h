// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_LIB_GPU_CONTEXT_H_
#define FLUTTER_LIB_GPU_CONTEXT_H_

#include <cstdint>

#include "dart_api.h"
#include "flutter/lib/gpu/export.h"
#include "flutter/lib/ui/dart_wrapper.h"
#include "impeller/renderer/context.h"

namespace flutter {
namespace gpu {

bool SupportsNormalOffscreenMSAA(const impeller::Context& context);

/// Whether Flutter GPU supports compute on `context`: true on Metal and
/// Vulkan, false on OpenGL ES. This is independent of
/// `impeller::Capabilities::SupportsCompute`, since it reports whether
/// Flutter GPU implements its whole compute contract on the backend.
bool SupportsCompute(const impeller::Context& context);

class ReplayQueue;

class Context : public RefCountedDartWrappable<Context> {
  DEFINE_WRAPPERTYPEINFO();
  FML_FRIEND_MAKE_REF_COUNTED(Context);

 public:
  static void SetOverrideContext(std::shared_ptr<impeller::Context> context);

  static std::shared_ptr<impeller::Context> GetOverrideContext();

  static std::shared_ptr<impeller::Context> GetDefaultContext(
      std::optional<std::string>& out_error);

  explicit Context(std::shared_ptr<impeller::Context> context);
  ~Context() override;

  impeller::Context& GetContext();

  std::shared_ptr<impeller::Context>& GetContextShared();

  /// Where this context's work is encoded and submitted.
  const std::shared_ptr<ReplayQueue>& GetReplayQueue() const {
    return replay_queue_;
  }

 private:
  /// An Impeller context that takes precedent over the IO state context when
  /// set. This is used to inject the context when running with the Impeller
  /// playground, which doesn't instantiate an Engine instance.
  static std::shared_ptr<impeller::Context> default_context_;

  std::shared_ptr<impeller::Context> context_;
  std::shared_ptr<ReplayQueue> replay_queue_;

  FML_DISALLOW_COPY_AND_ASSIGN(Context);
};

}  // namespace gpu
}  // namespace flutter

//----------------------------------------------------------------------------
/// Exports
///

extern "C" {

FLUTTER_GPU_EXPORT
extern Dart_Handle InternalFlutterGpu_Context_InitializeDefault(
    Dart_Handle wrapper);

FLUTTER_GPU_EXPORT
extern int InternalFlutterGpu_Context_GetBackendType(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern int InternalFlutterGpu_Context_GetDefaultColorFormat(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern int InternalFlutterGpu_Context_GetDefaultStencilFormat(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern int InternalFlutterGpu_Context_GetDefaultDepthStencilFormat(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern int InternalFlutterGpu_Context_GetMinimumUniformByteAlignment(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern int InternalFlutterGpu_Context_GetMinimumStorageBufferAlignment(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern uint32_t InternalFlutterGpu_Context_GetMaximumRenderTargetSize(
    flutter::gpu::Context* wrapper,
    int dimension);

FLUTTER_GPU_EXPORT
extern bool InternalFlutterGpu_Context_GetSupportsCompute(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern uint32_t
InternalFlutterGpu_Context_GetMaximumComputeWorkgroupInvocations(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern uint32_t InternalFlutterGpu_Context_GetMaximumComputeWorkgroupSize(
    flutter::gpu::Context* wrapper,
    int dimension);

FLUTTER_GPU_EXPORT
extern uint32_t InternalFlutterGpu_Context_GetMaximumComputeWorkgroupCount(
    flutter::gpu::Context* wrapper,
    int dimension);

FLUTTER_GPU_EXPORT
extern int64_t InternalFlutterGpu_Context_GetMaximumComputeSharedMemorySize(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern bool InternalFlutterGpu_Context_GetSupportsOffscreenMSAA(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern bool InternalFlutterGpu_Context_GetSupportsFramebufferRenderMipmap(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern bool InternalFlutterGpu_Context_GetSupportsManuallyMippedTextures(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern bool InternalFlutterGpu_Context_GetSupportsTextureArrays(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern int InternalFlutterGpu_Context_GetMaxSamplerAnisotropy(
    flutter::gpu::Context* wrapper);

FLUTTER_GPU_EXPORT
extern bool InternalFlutterGpu_Context_SupportsTextureCompression(
    flutter::gpu::Context* wrapper,
    int family);

FLUTTER_GPU_EXPORT
extern bool InternalFlutterGpu_Context_SupportsTextureFormat(
    flutter::gpu::Context* wrapper,
    int format,
    bool render_target,
    bool shader_read,
    bool shader_write);

FLUTTER_GPU_EXPORT
extern bool InternalFlutterGpu_Context_SupportsVertexFormat(
    flutter::gpu::Context* wrapper,
    int format);

/// One of the context's `PipelineCounters`. [counter] is 0 for prepared, 1 for
/// built, 2 for failed and 3 for compiled at draw time.
FLUTTER_GPU_EXPORT
extern int64_t InternalFlutterGpu_Context_GetPipelineCounter(
    flutter::gpu::Context* wrapper,
    int counter);

}  // extern "C"

#endif  // FLUTTER_LIB_GPU_CONTEXT_H_
