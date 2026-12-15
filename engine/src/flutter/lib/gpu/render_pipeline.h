// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_LIB_GPU_RENDER_PIPELINE_H_
#define FLUTTER_LIB_GPU_RENDER_PIPELINE_H_

#include <atomic>
#include <cstdint>
#include <future>
#include <memory>
#include <mutex>
#include <span>
#include <string>

#include "flutter/lib/gpu/context.h"
#include "flutter/lib/gpu/export.h"
#include "flutter/lib/gpu/pipeline_preparation.h"
#include "flutter/lib/gpu/pipeline_state.h"
#include "flutter/lib/gpu/shader.h"
#include "flutter/lib/ui/dart_wrapper.h"
#include "impeller/renderer/capabilities.h"
#include "impeller/renderer/context.h"
#include "impeller/renderer/pipeline.h"
#include "impeller/renderer/pipeline_descriptor.h"
#include "impeller/renderer/vertex_descriptor.h"
#include "third_party/abseil-cpp/absl/container/flat_hash_map.h"
#include "third_party/abseil-cpp/absl/container/flat_hash_set.h"
#include "third_party/abseil-cpp/absl/status/status.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"

namespace flutter {
namespace gpu {

class ReplayQueue;

class RenderPipeline : public RefCountedDartWrappable<RenderPipeline> {
  DEFINE_WRAPPERTYPEINFO();
  FML_FRIEND_MAKE_REF_COUNTED(RenderPipeline);

 public:
  /// What resolving a backend pipeline needs, without the Dart wrapper, so a
  /// recording can hold it and drop it on any thread.
  class Core : public std::enable_shared_from_this<Core> {
   public:
    Core(std::string vertex_name,
         std::string vertex_entrypoint,
         std::shared_future<bool> vertex_registration,
         std::string fragment_name,
         std::string fragment_entrypoint,
         std::shared_future<bool> fragment_registration,
         std::shared_ptr<impeller::VertexDescriptor> vertex_descriptor);

    /// Sets the vertex descriptor and stage entrypoints on `desc`, after
    /// waiting for the shader registrations current when the pipeline was
    /// created. Returns false (after a validation log naming the shader) when
    /// a registration failed or a stage's function is not in `library`.
    [[nodiscard]] bool BindToPipelineDescriptor(
        impeller::ShaderLibrary& library,
        impeller::PipelineDescriptor& desc) const;

    /// The backend pipeline for `state`, built on first use, or null if it
    /// fails to build. Only for use on the replay thread.
    ///
    /// Waits for the pipeline if it is not built yet, which `counters`
    /// records. `Prepare` builds one ahead of time so that this does not wait.
    ///
    /// Keyed on plain data so that a state change costs one hash, instead of
    /// building a descriptor and looking it up in the pipeline library.
    std::shared_ptr<impeller::Pipeline<impeller::PipelineDescriptor>> Resolve(
        impeller::Context& context,
        const PipelineState& state,
        PipelineCounters* counters = nullptr) const;

    /// Starts building the backend pipeline for `state` without waiting for
    /// it, unless a build for `state` was already started or a draw already
    /// built it. Returns the build, which every caller asking for `state`
    /// shares.
    ///
    /// May be called on any thread. The build starts on `queue`'s thread and
    /// finishes wherever the backend compiles pipelines.
    std::shared_ptr<PipelinePreparation> Prepare(
        ReplayQueue& queue,
        const PipelineState& state) const;

    /// Whether the backend failed to build the pipeline for `state`, so that
    /// draws with that state fail on the recording thread instead of being
    /// dropped at replay.
    bool HasBuildFailed(const PipelineState& state) const;

   private:
    /// Drops what was built from shader code that a reload has since replaced.
    /// Replay thread only.
    void SyncRegistrationGeneration() const;

    /// Asks the pipeline library for the pipeline, and completes
    /// `preparation` when the library has built it. Replay thread only.
    void StartPreparation(
        impeller::Context& context,
        const PipelineState& state,
        const std::shared_ptr<PipelinePreparation>& preparation,
        const std::shared_ptr<PipelineCounters>& counters) const;

    /// Records that the backend failed to build `state` from the shader code
    /// of `generation`, unless a reload replaced that code since.
    void MarkBuildFailed(const PipelineState& state, uint64_t generation) const;

    /// Records the outcome of a build that a draw waited for, so that
    /// `Prepare` reports it without building anything.
    void NoteResolved(const PipelineState& state, bool succeeded) const;

    /// Describes a failed build for a Dart error.
    std::string GetBuildFailureMessage() const;

    const std::string vertex_name_;
    const std::string vertex_entrypoint_;
    const std::shared_future<bool> vertex_registration_;
    const std::string fragment_name_;
    const std::string fragment_entrypoint_;
    const std::shared_future<bool> fragment_registration_;
    const std::shared_ptr<impeller::VertexDescriptor> vertex_descriptor_;

    // Replay thread only.
    mutable absl::flat_hash_map<
        PipelineState,
        std::shared_ptr<impeller::Pipeline<impeller::PipelineDescriptor>>>
        resolved_;
    mutable uint64_t resolved_generation_ = 0;

    // Keeps the check on the recording thread free of locks and hashing,
    // since a pipeline almost never fails to build.
    mutable std::atomic<bool> has_failures_ = false;
    mutable std::mutex failed_mutex_;
    mutable absl::flat_hash_set<size_t> failed_keys_;

    // The builds started for each state, from any thread.
    mutable std::mutex preparations_mutex_;
    mutable absl::flat_hash_map<PipelineState,
                                std::shared_ptr<PipelinePreparation>>
        preparations_;
    mutable uint64_t preparations_generation_ = 0;
  };

  RenderPipeline(fml::RefPtr<flutter::gpu::Shader> vertex_shader,
                 fml::RefPtr<flutter::gpu::Shader> fragment_shader,
                 std::shared_ptr<impeller::VertexDescriptor> vertex_descriptor);

  ~RenderPipeline() override;

  /// Sets this pipeline's vertex descriptor and stage entrypoints on `desc`.
  /// Returns false (after a validation log naming the shader) when either
  /// stage's function cannot be resolved from `library`, in which case the
  /// descriptor must not be used to build a backend pipeline.
  [[nodiscard]] bool BindToPipelineDescriptor(
      impeller::ShaderLibrary& library,
      impeller::PipelineDescriptor& desc);

  const std::shared_ptr<const Core>& GetCore() const;

 private:
  fml::RefPtr<flutter::gpu::Shader> vertex_shader_;
  fml::RefPtr<flutter::gpu::Shader> fragment_shader_;
  // Vertex descriptor used at pipeline-build time. When the caller passes
  // a custom `VertexLayout` to `GpuContext.createRenderPipeline`, this is
  // built from that layout against the vertex shader's reflection metadata.
  // Otherwise it is the impellerc-generated default for the vertex shader.
  //
  // Shared rather than unique because `impeller::PipelineDescriptor::
  // SetVertexDescriptor` stores its argument as `shared_ptr<VertexDescriptor>`
  // and `impeller::VertexDescriptor` is non-copyable; we have to keep a
  // reference here so the descriptor remains valid across the many
  // `BindToPipelineDescriptor` calls a single pipeline may participate in.
  std::shared_ptr<impeller::VertexDescriptor> vertex_descriptor_;
  std::shared_ptr<const Core> core_;

  FML_DISALLOW_COPY_AND_ASSIGN(RenderPipeline);
};

/// Checks that `vertex_shader` and `fragment_shader` are actually a vertex
/// and a fragment shader, returning an error message suitable for a Dart
/// exception when they are not (pairing the wrong stages otherwise fails
/// deep inside backend pipeline compilation with no useful signal).
const char* ValidateRenderPipelineShaderStages(const Shader& vertex_shader,
                                               const Shader& fragment_shader);

/// Builds the vertex descriptor for a Dart `VertexLayout`, which arrives
/// packed as rows of `[strideInBytes, attributeCount, stepMode]` per buffer,
/// rows of `[offsetInBytes, formatIndex, nameByteLength]` per attribute, and
/// the attribute names concatenated.
///
/// Returns an error message suitable for a Dart exception when the layout is
/// malformed, names an input `vertex_shader` does not declare, uses a format
/// `capabilities` does not support, or pairs a format with an input of
/// another scalar class.
absl::StatusOr<std::shared_ptr<impeller::VertexDescriptor>>
BuildCustomVertexDescriptor(const Shader& vertex_shader,
                            const impeller::Capabilities& capabilities,
                            std::span<const int32_t> buffer_layouts,
                            std::span<const int32_t> attributes,
                            std::span<const char> attribute_names);

/// Checks the layout `vertex_shader` declares, which a pipeline created
/// without a Dart `VertexLayout` uses, for formats `capabilities` does not
/// support.
absl::Status ValidateDefaultVertexLayout(
    const Shader& vertex_shader,
    const impeller::Capabilities& capabilities);

}  // namespace gpu
}  // namespace flutter

//----------------------------------------------------------------------------
/// Exports
///

extern "C" {

FLUTTER_GPU_EXPORT
extern Dart_Handle InternalFlutterGpu_RenderPipeline_Initialize(
    Dart_Handle wrapper,
    flutter::gpu::Context* gpu_context,
    flutter::gpu::Shader* vertex_shader,
    flutter::gpu::Shader* fragment_shader,
    Dart_Handle buffer_layouts_handle,
    Dart_Handle attributes_handle,
    Dart_Handle attribute_names_handle);

}  // extern "C"

#endif  // FLUTTER_LIB_GPU_RENDER_PIPELINE_H_
