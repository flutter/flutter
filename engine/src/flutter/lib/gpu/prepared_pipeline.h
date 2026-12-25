// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_LIB_GPU_PREPARED_PIPELINE_H_
#define FLUTTER_LIB_GPU_PREPARED_PIPELINE_H_

#include <cstddef>
#include <cstdint>
#include <memory>
#include <span>

#include "flutter/lib/gpu/context.h"
#include "flutter/lib/gpu/export.h"
#include "flutter/lib/gpu/pipeline_preparation.h"
#include "flutter/lib/gpu/pipeline_state.h"
#include "flutter/lib/gpu/render_pipeline.h"
#include "flutter/lib/ui/dart_wrapper.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"

namespace flutter {
namespace gpu {

/// The Dart handle to a backend pipeline that is building, or was built, ahead
/// of the draws that use it.
class PreparedPipeline : public RefCountedDartWrappable<PreparedPipeline> {
  DEFINE_WRAPPERTYPEINFO();
  FML_FRIEND_MAKE_REF_COUNTED(PreparedPipeline);

 public:
  explicit PreparedPipeline(std::shared_ptr<PipelinePreparation> preparation);

  ~PreparedPipeline() override;

  const std::shared_ptr<PipelinePreparation>& GetPreparation() const {
    return preparation_;
  }

 private:
  std::shared_ptr<PipelinePreparation> preparation_;

  FML_DISALLOW_COPY_AND_ASSIGN(PreparedPipeline);
};

/// The ints a packed pipeline state starts with: the sample count, the
/// depth-stencil format, the color attachment count, the cull mode, the
/// winding order, the primitive type, the polygon mode, depth write enable,
/// the depth compare function, then six ints for the front stencil and six
/// for the back (compare function, stencil failure, depth failure and
/// depth-stencil pass operations, read mask, write mask).
inline constexpr size_t kPackedPipelineStateHeaderInts = 21;

/// The ints a packed pipeline state holds for each color attachment: its
/// format, whether it blends, whether a blend equation follows, then the
/// equation (color operation, source and destination color factors, alpha
/// operation, source and destination alpha factors).
inline constexpr size_t kPackedColorAttachmentInts = 9;

/// Builds the pipeline state that a render pass has when it draws into a
/// target of the packed layout with the packed fixed-function state, so that
/// a pipeline prepared for it is the one such a draw resolves.
///
/// [packed] is what the Dart `GpuContext.prepareRenderPipeline` sends. Enums
/// cross as their Dart index. Returns an error for a malformed layout.
absl::StatusOr<PipelineState> UnpackPipelineState(
    std::span<const int32_t> packed,
    bool supports_offscreen_msaa);

}  // namespace gpu
}  // namespace flutter

//----------------------------------------------------------------------------
/// Exports
///

extern "C" {

FLUTTER_GPU_EXPORT
extern Dart_Handle InternalFlutterGpu_PreparedPipeline_Initialize(
    Dart_Handle wrapper,
    flutter::gpu::Context* gpu_context,
    flutter::gpu::RenderPipeline* pipeline,
    Dart_Handle packed_state_handle,
    Dart_Handle completion_callback);

FLUTTER_GPU_EXPORT
extern int InternalFlutterGpu_PreparedPipeline_GetStatus(
    flutter::gpu::PreparedPipeline* wrapper);

FLUTTER_GPU_EXPORT
extern Dart_Handle InternalFlutterGpu_PreparedPipeline_GetError(
    flutter::gpu::PreparedPipeline* wrapper);

}  // extern "C"

#endif  // FLUTTER_LIB_GPU_PREPARED_PIPELINE_H_
