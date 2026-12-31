// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/prepared_pipeline.h"

#include <string>
#include <utility>
#include <vector>

#include "flutter/lib/gpu/formats.h"
#include "flutter/lib/gpu/replay.h"
#include "flutter/lib/ui/ui_dart_state.h"
#include "fml/make_copyable.h"
#include "impeller/core/formats.h"
#include "third_party/abseil-cpp/absl/status/status.h"
#include "third_party/abseil-cpp/absl/strings/str_cat.h"
#include "third_party/tonic/dart_persistent_value.h"
#include "third_party/tonic/logging/dart_invoke.h"
#include "third_party/tonic/typed_data/dart_byte_data.h"
#include "tonic/converter/dart_converter.h"

namespace flutter {
namespace gpu {

IMPLEMENT_WRAPPERTYPEINFO(flutter_gpu, PreparedPipeline);

PreparedPipeline::PreparedPipeline(
    std::shared_ptr<PipelinePreparation> preparation)
    : preparation_(std::move(preparation)) {}

PreparedPipeline::~PreparedPipeline() = default;

static impeller::StencilAttachmentDescriptor UnpackStencil(
    std::span<const int32_t> packed) {
  impeller::StencilAttachmentDescriptor stencil;
  stencil.stencil_compare = ToImpellerCompareFunction(packed[0]);
  stencil.stencil_failure = ToImpellerStencilOperation(packed[1]);
  stencil.depth_failure = ToImpellerStencilOperation(packed[2]);
  stencil.depth_stencil_pass = ToImpellerStencilOperation(packed[3]);
  stencil.read_mask = static_cast<uint32_t>(packed[4]);
  stencil.write_mask = static_cast<uint32_t>(packed[5]);
  return stencil;
}

absl::StatusOr<PipelineState> UnpackPipelineState(
    std::span<const int32_t> packed,
    bool supports_offscreen_msaa) {
  if (packed.size() < kPackedPipelineStateHeaderInts) {
    return absl::InvalidArgumentError(
        "Internal error: the packed pipeline state is too short.");
  }
  const int32_t sample_count = packed[0];
  const int32_t color_attachment_count = packed[2];
  if (sample_count != 1 && sample_count != 4) {
    return absl::InvalidArgumentError(
        absl::StrCat("RenderTargetLayout.sampleCount must be 1 or 4 (got ",
                     sample_count, ")."));
  }
  if (color_attachment_count < 0 ||
      static_cast<size_t>(color_attachment_count) >
          PipelineState::kMaxColorAttachments) {
    return absl::InvalidArgumentError(
        absl::StrCat("RenderTargetLayout.colorFormats must hold at most ",
                     PipelineState::kMaxColorAttachments, " formats (got ",
                     color_attachment_count, ")."));
  }
  if (packed.size() != kPackedPipelineStateHeaderInts +
                           static_cast<size_t>(color_attachment_count) *
                               kPackedColorAttachmentInts) {
    return absl::InvalidArgumentError(
        "Internal error: the packed pipeline state has the wrong length.");
  }

  PipelineState state;
  // A pass that cannot multisample offscreen draws into the resolve texture
  // instead (see `InternalFlutterGpu_RenderPass_SetColorAttachment`).
  state.sample_count = sample_count == 4 && supports_offscreen_msaa
                           ? impeller::SampleCount::kCount4
                           : impeller::SampleCount::kCount1;

  const impeller::PixelFormat depth_stencil_format =
      ToImpellerPixelFormat(packed[1]);
  state.stencil_format = impeller::IsStencilWritable(depth_stencil_format)
                             ? depth_stencil_format
                             : impeller::PixelFormat::kUnknown;
  state.depth_format = impeller::IsDepthWritable(depth_stencil_format)
                           ? depth_stencil_format
                           : impeller::PixelFormat::kUnknown;

  state.color_attachment_count = static_cast<uint8_t>(color_attachment_count);
  state.cull_mode = ToImpellerCullMode(packed[3]);
  state.winding_order = ToImpellerWindingOrder(packed[4]);
  state.primitive_type = ToImpellerPrimitiveType(packed[5]);
  state.polygon_mode = ToImpellerPolygonMode(packed[6]);
  state.depth.depth_write_enabled = packed[7] != 0;
  state.depth.depth_compare = ToImpellerCompareFunction(packed[8]);
  state.stencil_front = UnpackStencil(packed.subspan(9, 6));
  state.stencil_back = UnpackStencil(packed.subspan(15, 6));

  for (size_t i = 0; i < state.color_attachment_count; i++) {
    const std::span<const int32_t> packed_color = packed.subspan(
        kPackedPipelineStateHeaderInts + i * kPackedColorAttachmentInts,
        kPackedColorAttachmentInts);
    impeller::ColorAttachmentDescriptor& color = state.colors[i];
    color.format = ToImpellerPixelFormat(packed_color[0]);
    if (color.format == impeller::PixelFormat::kUnknown) {
      return absl::InvalidArgumentError(
          absl::StrCat("RenderTargetLayout.colorFormats[", i,
                       "] is not a format a color attachment can have."));
    }
    color.blending_enabled = packed_color[1] != 0;
    // Without an equation the attachment keeps the one a pass starts with.
    if (packed_color[2] != 0) {
      color.color_blend_op = ToImpellerBlendOperation(packed_color[3]);
      color.src_color_blend_factor = ToImpellerBlendFactor(packed_color[4]);
      color.dst_color_blend_factor = ToImpellerBlendFactor(packed_color[5]);
      color.alpha_blend_op = ToImpellerBlendOperation(packed_color[6]);
      color.src_alpha_blend_factor = ToImpellerBlendFactor(packed_color[7]);
      color.dst_alpha_blend_factor = ToImpellerBlendFactor(packed_color[8]);
    }
  }
  return state;
}

}  // namespace gpu
}  // namespace flutter

//----------------------------------------------------------------------------
/// Exports
///

Dart_Handle InternalFlutterGpu_PreparedPipeline_Initialize(
    Dart_Handle wrapper,
    flutter::gpu::Context* gpu_context,
    flutter::gpu::RenderPipeline* pipeline,
    Dart_Handle packed_state_handle,
    Dart_Handle completion_callback) {
  // Copied so that the typed data is released before calling into the VM.
  std::vector<int32_t> packed;
  {
    tonic::DartByteData data(packed_state_handle);
    const auto* ints = static_cast<const int32_t*>(data.data());
    packed.assign(ints, ints + data.length_in_bytes() / sizeof(int32_t));
  }
  const absl::StatusOr<flutter::gpu::PipelineState> state =
      flutter::gpu::UnpackPipelineState(
          packed,
          flutter::gpu::SupportsNormalOffscreenMSAA(gpu_context->GetContext()));
  if (!state.ok()) {
    return tonic::ToDart(std::string(state.status().message()));
  }

  std::shared_ptr<flutter::gpu::PipelinePreparation> preparation =
      pipeline->GetCore()->Prepare(*gpu_context->GetReplayQueue(), *state);

  if (Dart_IsClosure(completion_callback)) {
    auto* dart_state = flutter::UIDartState::Current();
    auto callback = std::make_unique<tonic::DartPersistentValue>(
        dart_state, completion_callback);
    // The build finishes on whichever thread the backend compiles on, and
    // Dart hears about it on the UI thread.
    preparation->WhenComplete(fml::MakeCopyable(
        [callback = std::move(callback),
         ui_task_runner =
             dart_state->GetTaskRunners().GetUITaskRunner()]() mutable {
          ui_task_runner->PostTask(
              fml::MakeCopyable([callback = std::move(callback)]() mutable {
                auto dart_state = callback->dart_state().lock();
                if (!dart_state) {
                  // The root isolate could have died in the meantime.
                  return;
                }
                tonic::DartState::Scope scope(dart_state);
                tonic::DartInvoke(callback->Get(), {});
                // The callback is associated with the Dart isolate and must
                // be deleted on the UI thread.
                callback.reset();
              }));
        }));
  }

  auto res = fml::MakeRefCounted<flutter::gpu::PreparedPipeline>(
      std::move(preparation));
  res->AssociateWithDartWrapper(wrapper);
  return Dart_Null();
}

int InternalFlutterGpu_PreparedPipeline_GetStatus(
    flutter::gpu::PreparedPipeline* wrapper) {
  return static_cast<int>(wrapper->GetPreparation()->GetStatus());
}

Dart_Handle InternalFlutterGpu_PreparedPipeline_GetError(
    flutter::gpu::PreparedPipeline* wrapper) {
  if (wrapper->GetPreparation()->GetStatus() !=
      flutter::gpu::PipelinePreparation::Status::kFailed) {
    return Dart_Null();
  }
  return tonic::ToDart(wrapper->GetPreparation()->GetError());
}
