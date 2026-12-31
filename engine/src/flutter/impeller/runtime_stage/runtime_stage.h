// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RUNTIME_STAGE_RUNTIME_STAGE_H_
#define FLUTTER_IMPELLER_RUNTIME_STAGE_RUNTIME_STAGE_H_

#include <map>
#include <memory>
#include <string>

#include "flutter/fml/mapping.h"

#include "flutter/impeller/core/runtime_types.h"
#include "impeller/core/shader_types.h"
#include "runtime_stage_types_flatbuffers.h"
#include "third_party/abseil-cpp/absl/status/statusor.h"

namespace impeller {

class RuntimeStage {
 public:
  static const char* kVulkanUBOName;
  static const char* kContentRectInputName;

  using Map = std::map<RuntimeStageBackend, std::shared_ptr<RuntimeStage>>;
  static absl::StatusOr<Map> DecodeRuntimeStages(
      const std::shared_ptr<fml::Mapping>& payload);

  static absl::StatusOr<RuntimeStage> Create(
      const fb::RuntimeStage* runtime_stage,
      const std::shared_ptr<fml::Mapping>& payload);

  ~RuntimeStage();
  RuntimeStage(RuntimeStage&&);
  RuntimeStage& operator=(RuntimeStage&&);

  RuntimeShaderStage GetShaderStage() const;

  const std::vector<RuntimeUniformDescription>& GetUniforms() const;

  const std::vector<DescriptorSetLayout>& GetDescriptorSetLayouts() const;

  const std::string& GetEntrypoint() const;

  const RuntimeUniformDescription* GetUniform(const std::string& name) const;

  const std::shared_ptr<fml::Mapping>& GetCodeMapping() const;

  /// Whether the shader uses `FlutterContentCoord()` or `FlutterContentSize()`.
  bool UsesContentRect() const;

  bool IsDirty() const;

  void SetClean();

  /// Stable per-source identifier used to namespace this stage's entrypoint
  /// in the shared shader registry, so that user-supplied runtime shaders
  /// cannot collide with engine-internal shaders or with shaders from other
  /// asset paths. Defaults to a process-unique fallback assigned at decode
  /// time. Should be overwritten with a stable id (typically the asset path
  /// the stage was loaded from) so that hot reload of the same asset
  /// continues to evict and replace the same registry slot.
  void SetLibraryId(std::string library_id);

  const std::string& GetLibraryId() const;

 private:
  explicit RuntimeStage(std::shared_ptr<fml::Mapping> payload);

  std::shared_ptr<fml::Mapping> payload_;
  RuntimeShaderStage stage_ = RuntimeShaderStage::kVertex;
  std::string entrypoint_;
  std::shared_ptr<fml::Mapping> code_mapping_;
  std::vector<RuntimeUniformDescription> uniforms_;
  std::vector<DescriptorSetLayout> descriptor_set_layouts_;
  std::string library_id_;
  bool uses_content_rect_ = false;
  bool is_dirty_ = true;

  RuntimeStage(const RuntimeStage&) = delete;

  static std::unique_ptr<RuntimeStage> RuntimeStageIfPresent(
      const fb::RuntimeStage* runtime_stage,
      const std::shared_ptr<fml::Mapping>& payload);

  RuntimeStage& operator=(const RuntimeStage&) = delete;
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RUNTIME_STAGE_RUNTIME_STAGE_H_
