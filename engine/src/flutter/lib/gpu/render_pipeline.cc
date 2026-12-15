// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/render_pipeline.h"

#include <chrono>
#include <cstdint>
#include <cstring>
#include <optional>
#include <span>
#include <string_view>

#include "flutter/fml/logging.h"
#include "flutter/fml/trace_event.h"
#include "flutter/lib/gpu/formats.h"
#include "flutter/lib/gpu/replay.h"
#include "flutter/lib/gpu/shader.h"
#include "impeller/base/validation.h"
#include "impeller/core/shader_types.h"
#include "impeller/renderer/pipeline_descriptor.h"
#include "impeller/renderer/pipeline_library.h"
#include "impeller/renderer/shader_library.h"
#include "impeller/renderer/vertex_descriptor.h"
#include "third_party/abseil-cpp/absl/status/status.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"
#include "third_party/abseil-cpp/absl/strings/str_cat.h"
#include "third_party/tonic/typed_data/dart_byte_data.h"

namespace flutter {
namespace gpu {

IMPLEMENT_WRAPPERTYPEINFO(flutter_gpu, RenderPipeline);

RenderPipeline::RenderPipeline(
    fml::RefPtr<flutter::gpu::Shader> vertex_shader,
    fml::RefPtr<flutter::gpu::Shader> fragment_shader,
    std::shared_ptr<impeller::VertexDescriptor> vertex_descriptor)
    : vertex_shader_(std::move(vertex_shader)),
      fragment_shader_(std::move(fragment_shader)),
      vertex_descriptor_(std::move(vertex_descriptor)) {
  // Register the descriptor set layouts contributed by each shader exactly
  // once, here at construction. Doing this in BindToPipelineDescriptor (as
  // earlier revisions did) would append the same layouts on every bind
  // since `RegisterDescriptorSetLayouts` accumulates rather than replaces.
  vertex_descriptor_->RegisterDescriptorSetLayouts(
      vertex_shader_->GetDescriptorSetLayouts().data(),
      vertex_shader_->GetDescriptorSetLayouts().size());
  vertex_descriptor_->RegisterDescriptorSetLayouts(
      fragment_shader_->GetDescriptorSetLayouts().data(),
      fragment_shader_->GetDescriptorSetLayouts().size());
  core_ = std::make_shared<Core>(
      vertex_shader_->GetScopedName(), vertex_shader_->GetEntrypoint(),
      vertex_shader_->GetRegistration(), fragment_shader_->GetScopedName(),
      fragment_shader_->GetEntrypoint(), fragment_shader_->GetRegistration(),
      vertex_descriptor_);
}

const std::shared_ptr<const RenderPipeline::Core>& RenderPipeline::GetCore()
    const {
  return core_;
}

RenderPipeline::Core::Core(
    std::string vertex_name,
    std::string vertex_entrypoint,
    std::shared_future<bool> vertex_registration,
    std::string fragment_name,
    std::string fragment_entrypoint,
    std::shared_future<bool> fragment_registration,
    std::shared_ptr<impeller::VertexDescriptor> vertex_descriptor)
    : vertex_name_(std::move(vertex_name)),
      vertex_entrypoint_(std::move(vertex_entrypoint)),
      vertex_registration_(std::move(vertex_registration)),
      fragment_name_(std::move(fragment_name)),
      fragment_entrypoint_(std::move(fragment_entrypoint)),
      fragment_registration_(std::move(fragment_registration)),
      vertex_descriptor_(std::move(vertex_descriptor)) {}

bool RenderPipeline::Core::BindToPipelineDescriptor(
    impeller::ShaderLibrary& library,
    impeller::PipelineDescriptor& desc) const {
  // Both were queued ahead of any replay that uses this pipeline, so on the
  // replay thread they have already run. A later registration from a reload
  // may be queued behind this replay, so waiting on that one would deadlock.
  if (vertex_registration_.valid() && !vertex_registration_.get()) {
    VALIDATION_LOG << "Unable to register the vertex shader function '"
                   << vertex_entrypoint_ << "'.";
    return false;
  }
  if (fragment_registration_.valid() && !fragment_registration_.get()) {
    VALIDATION_LOG << "Unable to register the fragment shader function '"
                   << fragment_entrypoint_ << "'.";
    return false;
  }
  auto vertex_function =
      library.GetFunction(vertex_name_, impeller::ShaderStage::kVertex);
  if (!vertex_function) {
    VALIDATION_LOG << "Unable to resolve the vertex shader function '"
                   << vertex_entrypoint_ << "' from the shader library.";
    return false;
  }
  auto fragment_function =
      library.GetFunction(fragment_name_, impeller::ShaderStage::kFragment);
  if (!fragment_function) {
    VALIDATION_LOG << "Unable to resolve the fragment shader function '"
                   << fragment_entrypoint_ << "' from the shader library.";
    return false;
  }
  desc.SetVertexDescriptor(vertex_descriptor_);
  desc.AddStageEntrypoint(std::move(vertex_function));
  desc.AddStageEntrypoint(std::move(fragment_function));
  return true;
}

void RenderPipeline::Core::SyncRegistrationGeneration() const {
  // A reload replaced some shader's code, possibly this pipeline's. Recordings
  // retain what they used, so in-flight work is unaffected.
  const uint64_t generation = Shader::GetRegistrationGeneration();
  if (generation == resolved_generation_) {
    return;
  }
  resolved_generation_ = generation;
  resolved_.clear();
  std::scoped_lock lock(failed_mutex_);
  failed_keys_.clear();
  has_failures_.store(false, std::memory_order_relaxed);
}

// Whether the pipeline library should guard the pipeline for use off the
// thread that owns the context, which only OpenGL ES asks for.
static bool NeedsThreadsafePipeline(const impeller::Context& context) {
  return context.GetBackendType() == impeller::Context::BackendType::kOpenGLES;
}

std::shared_ptr<impeller::Pipeline<impeller::PipelineDescriptor>>
RenderPipeline::Core::Resolve(impeller::Context& context,
                              const PipelineState& state,
                              PipelineCounters* counters) const {
  SyncRegistrationGeneration();

  if (auto found = resolved_.find(state); found != resolved_.end()) {
    return found->second;
  }

  std::shared_ptr<impeller::Pipeline<impeller::PipelineDescriptor>>& pipeline =
      resolved_[state];

  impeller::PipelineDescriptor descriptor = state.ToDescriptor();
  if (BindToPipelineDescriptor(*context.GetShaderLibrary(), descriptor)) {
    auto& library = *context.GetPipelineLibrary();
    const bool requested = library.HasPipeline(descriptor);
    const impeller::PipelineFuture<impeller::PipelineDescriptor> future =
        library.GetPipeline(descriptor, /*async=*/true,
                            NeedsThreadsafePipeline(context));
    if (!requested || future.future.wait_for(std::chrono::seconds(0)) !=
                          std::future_status::ready) {
      // Nothing built this pipeline ahead of the draw, so the draw waits.
      TRACE_EVENT0("flutter", "FlutterGPU::CompilePipelineAtDraw");
      if (counters) {
        counters->compiled_at_draw.fetch_add(1, std::memory_order_relaxed);
        // Only worth a log once the app prepares pipelines, which makes a
        // compile at draw time a pipeline it missed.
        if (counters->prepared.load(std::memory_order_relaxed) > 0) {
          FML_DLOG(INFO) << "Flutter GPU compiled a render pipeline at draw "
                            "time (vertex shader '"
                         << vertex_entrypoint_ << "', fragment shader '"
                         << fragment_entrypoint_
                         << "'). Prepare it ahead of the draw with "
                            "GpuContext.prepareRenderPipeline to avoid the "
                            "wait.";
        }
      }
      // A build that is queued behind others runs here instead.
      // TODO(https://github.com/flutter/flutter/issues/194118): Do the same on
      // OpenGL ES. Its queued builds run on the IO thread's context, and this
      // thread may have no context current to run one on.
      if (!NeedsThreadsafePipeline(context)) {
        library.PerformEagerly(descriptor);
      }
    }
    pipeline = future.Get();
    if (!pipeline) {
      VALIDATION_LOG << "Failed to build the render pipeline. The vertex and "
                        "fragment shaders may be incompatible (for example, a "
                        "fragment input with no matching vertex output).";
    }
  }
  if (!pipeline) {
    MarkBuildFailed(state, resolved_generation_);
  }
  NoteResolved(state, pipeline != nullptr);
  return pipeline;
}

void RenderPipeline::Core::MarkBuildFailed(const PipelineState& state,
                                           uint64_t generation) const {
  std::scoped_lock lock(failed_mutex_);
  if (generation != Shader::GetRegistrationGeneration()) {
    return;
  }
  failed_keys_.insert(absl::HashOf(state));
  has_failures_.store(true, std::memory_order_relaxed);
}

std::string RenderPipeline::Core::GetBuildFailureMessage() const {
  // TODO(https://github.com/flutter/flutter/issues/194118): Carry the
  // backend's own error (the link log or the Metal error), which a pipeline
  // future has no room for and so only reaches the validation log.
  return absl::StrCat(
      "Failed to build the render pipeline for the vertex shader '",
      vertex_entrypoint_, "' and the fragment shader '", fragment_entrypoint_,
      "'. The shaders may be incompatible (for example, a fragment input with "
      "no matching vertex output); the Impeller validation log has the "
      "reason.");
}

void RenderPipeline::Core::NoteResolved(const PipelineState& state,
                                        bool succeeded) const {
  std::shared_ptr<PipelinePreparation> preparation;
  {
    std::scoped_lock lock(preparations_mutex_);
    if (preparations_generation_ != resolved_generation_) {
      preparations_generation_ = resolved_generation_;
      preparations_.clear();
    }
    auto [found, inserted] = preparations_.try_emplace(state);
    if (!inserted) {
      // A build was started ahead of the draw. The library completes it.
      return;
    }
    preparation = found->second = std::make_shared<PipelinePreparation>();
  }
  if (succeeded) {
    preparation->Complete(PipelinePreparation::Status::kReady);
  } else {
    preparation->Complete(PipelinePreparation::Status::kFailed,
                          GetBuildFailureMessage());
  }
}

std::shared_ptr<PipelinePreparation> RenderPipeline::Core::Prepare(
    ReplayQueue& queue,
    const PipelineState& state) const {
  std::shared_ptr<PipelinePreparation> preparation;
  {
    std::scoped_lock lock(preparations_mutex_);
    // Builds from before a reload may be of shader code it replaced.
    const uint64_t generation = Shader::GetRegistrationGeneration();
    if (preparations_generation_ != generation) {
      preparations_generation_ = generation;
      preparations_.clear();
    }
    auto [found, inserted] = preparations_.try_emplace(state);
    if (!inserted) {
      return found->second;
    }
    preparation = found->second = std::make_shared<PipelinePreparation>();
  }

  const std::shared_ptr<PipelineCounters>& counters =
      queue.GetPipelineCounters();
  counters->prepared.fetch_add(1, std::memory_order_relaxed);
  // The pipeline library is asked on the replay thread, which is where the
  // shaders register and where OpenGL ES keeps its pipelines. Nothing waits
  // there either, so encoding carries on while the backend compiles.
  queue.Post([core = shared_from_this(), context = queue.GetContext(), state,
              preparation, counters]() {
    core->StartPreparation(*context, state, preparation, counters);
  });
  return preparation;
}

void RenderPipeline::Core::StartPreparation(
    impeller::Context& context,
    const PipelineState& state,
    const std::shared_ptr<PipelinePreparation>& preparation,
    const std::shared_ptr<PipelineCounters>& counters) const {
  TRACE_EVENT0("flutter", "FlutterGPU::PreparePipeline");
  using Status = PipelinePreparation::Status;
  SyncRegistrationGeneration();

  auto complete = [preparation, counters](bool built, std::string error) {
    (built ? counters->built : counters->failed)
        .fetch_add(1, std::memory_order_relaxed);
    preparation->Complete(built ? Status::kReady : Status::kFailed,
                          std::move(error));
  };

  // A draw got here first.
  if (auto found = resolved_.find(state); found != resolved_.end()) {
    const bool built = found->second != nullptr;
    complete(built, built ? "" : GetBuildFailureMessage());
    return;
  }

  impeller::PipelineDescriptor descriptor = state.ToDescriptor();
  if (!BindToPipelineDescriptor(*context.GetShaderLibrary(), descriptor)) {
    MarkBuildFailed(state, resolved_generation_);
    complete(false,
             absl::StrCat("Failed to register the vertex shader '",
                          vertex_entrypoint_, "' or the fragment shader '",
                          fragment_entrypoint_, "' with the backend."));
    return;
  }

  const std::shared_ptr<impeller::PipelineLibrary> library =
      context.GetPipelineLibrary();
  const impeller::PipelineFuture<impeller::PipelineDescriptor> future =
      library->GetPipeline(descriptor, /*async=*/true,
                           NeedsThreadsafePipeline(context));
  library->AddPipelineCompletion(
      future,
      [core = shared_from_this(), state, generation = resolved_generation_,
       complete = std::move(complete)](
          const std::shared_ptr<
              impeller::Pipeline<impeller::PipelineDescriptor>>& pipeline) {
        if (pipeline) {
          complete(true, "");
          return;
        }
        // Draws with this state now fail when they are recorded.
        core->MarkBuildFailed(state, generation);
        complete(false, core->GetBuildFailureMessage());
      });
}

bool RenderPipeline::Core::HasBuildFailed(const PipelineState& state) const {
  if (!has_failures_.load(std::memory_order_relaxed)) {
    return false;
  }
  std::scoped_lock lock(failed_mutex_);
  return failed_keys_.contains(absl::HashOf(state));
}

bool RenderPipeline::BindToPipelineDescriptor(
    impeller::ShaderLibrary& library,
    impeller::PipelineDescriptor& desc) {
  return core_->BindToPipelineDescriptor(library, desc);
}

RenderPipeline::~RenderPipeline() = default;

const char* ValidateRenderPipelineShaderStages(const Shader& vertex_shader,
                                               const Shader& fragment_shader) {
  if (vertex_shader.GetShaderStage() != impeller::ShaderStage::kVertex) {
    return "The shader given for the vertex stage is not a vertex shader.";
  }
  if (fragment_shader.GetShaderStage() != impeller::ShaderStage::kFragment) {
    return "The shader given for the fragment stage is not a fragment "
           "shader.";
  }
  return nullptr;
}

namespace {

// Width of each "row" in the packed `bufferLayouts` ByteData passed from
// Dart: `[strideInBytes, attributeCount, stepMode]`. Each buffer's binding
// slot is implicit in its position in the array (the first buffer is slot 0,
// etc.).
constexpr size_t kBufferLayoutInts = 3;

// Width of each "row" in the packed `attributes` ByteData passed from Dart:
// `[offsetInBytes, formatIndex, nameByteLength]`. Attribute rows are
// flattened across buffers in buffer-list order; each buffer's
// `attributeCount` indicates how many attribute rows belong to it. The
// attribute name itself lives in a parallel `attribute_names` byte blob
// walked sequentially using the per-row `nameByteLength`.
constexpr size_t kAttributeInts = 3;

}  // namespace

// Builds an `impeller::VertexDescriptor` from the user-supplied buffer
// layout and attribute arrays, validating each entry against the vertex
// shader's reflection metadata. On validation failure, returns a non-OK
// status whose message describes the first problem found.
//
// Binding slots are implicit in buffer-list position. Buffer N (0-indexed)
// is bound at binding slot N. This makes sparse bindings impossible to
// express by construction; Impeller's RenderPass::SetVertexBuffer also
// rejects sparse bindings, and lifting that restriction would need a
// `firstBinding`-style entry point added to the HAL.
// TODO(https://github.com/flutter/flutter/issues/186308): Allow sparse
// vertex buffer binding slots.
absl::StatusOr<std::shared_ptr<impeller::VertexDescriptor>>
BuildCustomVertexDescriptor(const flutter::gpu::Shader& vertex_shader,
                            const impeller::Capabilities& capabilities,
                            std::span<const int32_t> buffer_layouts,
                            std::span<const int32_t> attributes,
                            std::span<const char> attribute_names) {
  const size_t buffer_layout_count = buffer_layouts.size() / kBufferLayoutInts;
  const size_t attribute_count = attributes.size() / kAttributeInts;
  const auto& shader_inputs = vertex_shader.GetStageInputs();

  std::vector<impeller::ShaderStageBufferLayout> stage_layouts;
  stage_layouts.reserve(buffer_layout_count);
  std::vector<impeller::ShaderStageIOSlot> stage_inputs;
  stage_inputs.reserve(attribute_count);

  size_t attr_cursor = 0;
  size_t name_cursor = 0;
  for (size_t buffer_index = 0; buffer_index < buffer_layout_count;
       ++buffer_index) {
    const int32_t stride = buffer_layouts[buffer_index * kBufferLayoutInts + 0];
    const int32_t attr_count_in_buffer =
        buffer_layouts[buffer_index * kBufferLayoutInts + 1];
    const int32_t step_mode =
        buffer_layouts[buffer_index * kBufferLayoutInts + 2];
    if (stride <= 0) {
      return absl::InvalidArgumentError(
          absl::StrCat("VertexBuffer.strideInBytes must be positive (got ",
                       stride, ") on buffer at index ", buffer_index, "."));
    }
    if (step_mode < 0 || step_mode > 1) {
      return absl::InvalidArgumentError(
          absl::StrCat("VertexBuffer.stepMode is out of range (got ", step_mode,
                       ") on buffer at index ", buffer_index, "."));
    }
    if (attr_count_in_buffer < 0 ||
        attr_cursor + static_cast<size_t>(attr_count_in_buffer) >
            attribute_count) {
      return absl::InvalidArgumentError(
          "Internal error: attribute count overruns the packed attributes "
          "blob.");
    }
    stage_layouts.push_back({static_cast<size_t>(stride), buffer_index,
                             step_mode == 0
                                 ? impeller::VertexInputRate::kVertex
                                 : impeller::VertexInputRate::kInstance});

    // Track each attribute's byte range within this buffer so we can
    // detect overlaps after building them all.
    struct AttrRange {
      std::string name;
      size_t begin;
      size_t end;
    };
    std::vector<AttrRange> ranges_in_buffer;
    ranges_in_buffer.reserve(attr_count_in_buffer);

    for (size_t a = 0; a < static_cast<size_t>(attr_count_in_buffer); ++a) {
      const int32_t offset = attributes[attr_cursor * kAttributeInts + 0];
      const int32_t format_index = attributes[attr_cursor * kAttributeInts + 1];
      const int32_t name_byte_length =
          attributes[attr_cursor * kAttributeInts + 2];
      ++attr_cursor;

      if (name_byte_length <= 0 ||
          name_cursor + static_cast<size_t>(name_byte_length) >
              attribute_names.size()) {
        return absl::InvalidArgumentError(
            "Internal error: attribute name overruns the packed names blob.");
      }
      const std::string_view name(attribute_names.data() + name_cursor,
                                  static_cast<size_t>(name_byte_length));
      name_cursor += static_cast<size_t>(name_byte_length);

      if (offset < 0) {
        return absl::InvalidArgumentError(absl::StrCat(
            "VertexAttribute '", name,
            "' offsetInBytes must be non-negative (got ", offset, ")."));
      }
      const std::optional<FlutterGPUVertexFormatInfo> format_info =
          GetVertexFormatInfo(format_index);
      if (!format_info.has_value()) {
        return absl::InvalidArgumentError(
            absl::StrCat("VertexAttribute '", name, "' format index ",
                         format_index, " is out of range."));
      }
      const FlutterGPUVertexFormatInfo& format = format_info.value();

      if (static_cast<size_t>(offset) + format.bytes_per_element >
          static_cast<size_t>(stride)) {
        return absl::InvalidArgumentError(absl::StrCat(
            "VertexAttribute '", name, "' (VertexFormat.", format.name,
            ", offset ", offset, " + ", format.bytes_per_element,
            " bytes) overruns stride of ", stride, " on buffer at index ",
            buffer_index, "."));
      }

      // Detect overlap against earlier attributes in this buffer before
      // doing any shader-side lookups, so the overlap diagnostic isn't
      // shadowed by a less informative name-mismatch error.
      const size_t begin = static_cast<size_t>(offset);
      const size_t end = begin + format.bytes_per_element;
      const std::string name_owned(name);
      for (const auto& other : ranges_in_buffer) {
        if (begin < other.end && other.begin < end) {
          return absl::InvalidArgumentError(
              absl::StrCat("VertexAttribute '", name, "' (bytes [", begin, ", ",
                           end, ")) overlaps VertexAttribute '", other.name,
                           "' (bytes [", other.begin, ", ", other.end,
                           ")) on buffer at index ", buffer_index, "."));
        }
      }
      ranges_in_buffer.push_back({name_owned, begin, end});

      // Find the matching shader input by name to validate format and to
      // copy the (location, set, columns, relaxed_precision) metadata we
      // don't carry on the Dart side. The Shader's IOSlot names point into
      // the shader bundle flatbuffer, which the Shader keeps alive via its
      // code mapping; the impellerc-generated builds use static string
      // literals. Either way, strcmp against a NUL-terminated needle is
      // safe.
      const impeller::ShaderStageIOSlot* shader_slot = nullptr;
      for (const auto& slot : shader_inputs) {
        if (slot.name != nullptr &&
            std::strcmp(slot.name, name_owned.c_str()) == 0) {
          shader_slot = &slot;
          break;
        }
      }
      if (shader_slot == nullptr) {
        return absl::InvalidArgumentError(absl::StrCat(
            "VertexAttribute name '", name,
            "' does not match any input declared by the bound vertex "
            "shader."));
      }
      if (!capabilities.SupportsVertexFormat(format.format)) {
        return absl::InvalidArgumentError(absl::StrCat(
            "VertexAttribute '", name, "' uses VertexFormat.", format.name,
            ", which this device does not support. Check "
            "GpuContext.supportsVertexFormat before using it."));
      }

      // The slot carries the supplied format so the backend reads the buffer
      // as described, not as the shader's input type implies. The shader
      // input must be of the format's scalar class (float, signed integer, or
      // unsigned integer). The component counts may differ, since missing
      // components read as (0, 0, 0, 1) and extra ones are ignored.
      impeller::ShaderStageIOSlot built = *shader_slot;
      built.binding = buffer_index;
      built.offset = static_cast<size_t>(offset);
      built.vertex_format = format.format;
      if (built.GetVertexAttributeFormat() ==
          impeller::VertexAttributeFormat::kInvalid) {
        return absl::InvalidArgumentError(absl::StrCat(
            "VertexAttribute '", name, "' (VertexFormat.", format.name,
            ") format does not match the vertex shader's declared input "
            "type."));
      }
      stage_inputs.push_back(built);
    }
  }

  if (attr_cursor != attribute_count) {
    return absl::InvalidArgumentError(
        "Internal error: attributes blob has trailing rows not consumed "
        "by any buffer.");
  }
  if (name_cursor != attribute_names.size()) {
    return absl::InvalidArgumentError(
        "Internal error: attribute names blob has trailing bytes.");
  }

  auto descriptor = std::make_shared<impeller::VertexDescriptor>();
  descriptor->SetStageInputs(stage_inputs, stage_layouts);
  return descriptor;
}

absl::Status ValidateDefaultVertexLayout(
    const Shader& vertex_shader,
    const impeller::Capabilities& capabilities) {
  for (const impeller::ShaderStageIOSlot& input :
       vertex_shader.GetStageInputs()) {
    const impeller::VertexAttributeFormat format =
        input.GetVertexAttributeFormat();
    if (format == impeller::VertexAttributeFormat::kInvalid ||
        capabilities.SupportsVertexFormat(format)) {
      continue;
    }
    std::string_view format_name = "an unknown format";
    for (int i = 0; i < kFlutterGPUVertexFormatCount; i++) {
      const FlutterGPUVertexFormatInfo info =
          GetVertexFormatInfo(static_cast<FlutterGPUVertexFormat>(i));
      if (info.format == format) {
        format_name = info.name;
        break;
      }
    }
    return absl::InvalidArgumentError(absl::StrCat(
        "The vertex shader input '", input.name != nullptr ? input.name : "",
        "' reads VertexFormat.", format_name,
        ", which this device does not support. Check "
        "GpuContext.supportsVertexFormat before using it."));
  }
  return absl::OkStatus();
}

}  // namespace gpu
}  // namespace flutter

//----------------------------------------------------------------------------
/// Exports
///

Dart_Handle InternalFlutterGpu_RenderPipeline_Initialize(
    Dart_Handle wrapper,
    flutter::gpu::Context* gpu_context,
    flutter::gpu::Shader* vertex_shader,
    flutter::gpu::Shader* fragment_shader,
    Dart_Handle buffer_layouts_handle,
    Dart_Handle attributes_handle,
    Dart_Handle attribute_names_handle) {
  // Swapped or mismatched stages would otherwise only fail at first draw,
  // deep inside backend pipeline compilation.
  if (const char* stage_error =
          flutter::gpu::ValidateRenderPipelineShaderStages(*vertex_shader,
                                                           *fragment_shader)) {
    return tonic::ToDart(stage_error);
  }

  std::shared_ptr<impeller::VertexDescriptor> vertex_descriptor;

  const bool buffer_layouts_provided = !Dart_IsNull(buffer_layouts_handle);
  const bool attributes_provided = !Dart_IsNull(attributes_handle);
  const bool attribute_names_provided = !Dart_IsNull(attribute_names_handle);
  if (buffer_layouts_provided != attributes_provided ||
      attributes_provided != attribute_names_provided) {
    return tonic::ToDart(
        "VertexLayout requires buffer layouts, attributes, and attribute "
        "names to be provided together.");
  }

  if (buffer_layouts_provided) {
    // Copy the packed Dart-side ByteData buffers into local vectors so the
    // tonic::DartByteData typed-data handles are released before we make any
    // call back into the Dart VM (e.g. tonic::ToDart for an error string).
    // Holding a typed-data handle while calling into the VM raises
    // "Callbacks into the Dart VM are currently prohibited." Errors raised
    // inside the inner scope must therefore be deferred to a local string
    // and returned only after the typed-data handles go out of scope.
    std::vector<int32_t> buffer_layouts_ints;
    std::vector<int32_t> attribute_ints;
    std::vector<char> attribute_names_bytes;
    std::string copy_error;
    {
      tonic::DartByteData buffer_layouts_data(buffer_layouts_handle);
      tonic::DartByteData attributes_data(attributes_handle);
      tonic::DartByteData attribute_names_data(attribute_names_handle);
      if (buffer_layouts_data.length_in_bytes() %
              (flutter::gpu::kBufferLayoutInts * sizeof(int32_t)) !=
          0) {
        copy_error =
            "Internal error: buffer layouts ByteData has invalid length.";
      } else if (attributes_data.length_in_bytes() %
                     (flutter::gpu::kAttributeInts * sizeof(int32_t)) !=
                 0) {
        copy_error = "Internal error: attributes ByteData has invalid length.";
      } else {
        const auto* buffer_layouts_src =
            static_cast<const int32_t*>(buffer_layouts_data.data());
        const auto* attributes_src =
            static_cast<const int32_t*>(attributes_data.data());
        const auto* names_src =
            static_cast<const char*>(attribute_names_data.data());
        buffer_layouts_ints.assign(
            buffer_layouts_src,
            buffer_layouts_src +
                buffer_layouts_data.length_in_bytes() / sizeof(int32_t));
        attribute_ints.assign(
            attributes_src, attributes_src + attributes_data.length_in_bytes() /
                                                 sizeof(int32_t));
        attribute_names_bytes.assign(
            names_src, names_src + attribute_names_data.length_in_bytes());
      }
    }
    if (!copy_error.empty()) {
      return tonic::ToDart(copy_error);
    }

    absl::StatusOr<std::shared_ptr<impeller::VertexDescriptor>> built =
        flutter::gpu::BuildCustomVertexDescriptor(
            *vertex_shader, *gpu_context->GetContext().GetCapabilities(),
            std::span<const int32_t>(buffer_layouts_ints.data(),
                                     buffer_layouts_ints.size()),
            std::span<const int32_t>(attribute_ints.data(),
                                     attribute_ints.size()),
            std::span<const char>(attribute_names_bytes.data(),
                                  attribute_names_bytes.size()));
    if (!built.ok()) {
      return tonic::ToDart(std::string(built.status().message()));
    }
    vertex_descriptor = *std::move(built);
  } else {
    const absl::Status status = flutter::gpu::ValidateDefaultVertexLayout(
        *vertex_shader, *gpu_context->GetContext().GetCapabilities());
    if (!status.ok()) {
      return tonic::ToDart(std::string(status.message()));
    }
    vertex_descriptor = vertex_shader->CreateVertexDescriptor();
  }

  // Registration runs where pipelines are resolved; resolving waits on it. A
  // rejected layout returns above, so it registers nothing.
  vertex_shader->ScheduleRegistration(*gpu_context);
  fragment_shader->ScheduleRegistration(*gpu_context);

  auto res = fml::MakeRefCounted<flutter::gpu::RenderPipeline>(
      fml::RefPtr<flutter::gpu::Shader>(vertex_shader),    //
      fml::RefPtr<flutter::gpu::Shader>(fragment_shader),  //
      std::move(vertex_descriptor));
  res->AssociateWithDartWrapper(wrapper);

  return Dart_Null();
}
