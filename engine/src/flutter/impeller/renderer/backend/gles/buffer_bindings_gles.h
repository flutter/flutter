// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_IMPELLER_RENDERER_BACKEND_GLES_BUFFER_BINDINGS_GLES_H_
#define FLUTTER_IMPELLER_RENDERER_BACKEND_GLES_BUFFER_BINDINGS_GLES_H_

#include <vector>

#include "impeller/core/shader_types.h"
#include "impeller/renderer/backend/gles/device_buffer_gles.h"
#include "impeller/renderer/backend/gles/gles.h"
#include "impeller/renderer/backend/gles/handle_gles.h"
#include "impeller/renderer/backend/gles/proc_table_gles.h"
#include "impeller/renderer/backend/gles/sampler_gles.h"
#include "impeller/renderer/backend/gles/texture_gles.h"
#include "impeller/renderer/command.h"
#include "third_party/abseil-cpp/absl/container/flat_hash_map.h"

namespace impeller {

namespace testing {
FML_TEST_CLASS(BufferBindingsGLESTest, BindUniformData);
FML_TEST_CLASS(BufferBindingsGLESTest, BindArrayData);
FML_TEST_CLASS(BufferBindingsGLESTest, BindUniformDataVerticesAndMatrices);
FML_TEST_CLASS(BufferBindingsGLESTest, BindUniformFailsWithoutFloatType);
FML_TEST_CLASS(BufferBindingsGLESTest,
               BindsTexturesAcrossThePerStageUnitBoundary);
FML_TEST_CLASS(BufferBindingsGLESTest, RejectsTexturesBeyondThePerStageLimit);
FML_TEST_CLASS(BufferBindingsGLESTest, RejectsTexturesBeyondTheCombinedLimit);
FML_TEST_CLASS(BufferBindingsGLESTest,
               SkipsRedundantSamplerConfigurationOnSameTexture);
}  // namespace testing

//------------------------------------------------------------------------------
/// @brief      Caches the sampler configuration state applied to GL texture
///             objects during a render pass.
///
class SamplerStateCache {
 public:
  SamplerStateCache() = default;

  ~SamplerStateCache() = default;

  bool ConfigureBoundTexture(const SamplerGLES& sampler,
                             const TextureGLES& texture,
                             const ProcTableGLES& gl);

 private:
  absl::flat_hash_map<HandleGLES, uint64_t, HandleGLES::Hash, HandleGLES::Equal>
      configured_samplers_;

  SamplerStateCache(const SamplerStateCache&) = delete;

  SamplerStateCache& operator=(const SamplerStateCache&) = delete;
};

//------------------------------------------------------------------------------
/// @brief      Sets up stage bindings for single draw call in the OpenGLES
///             backend.
///
class BufferBindingsGLES {
 public:
  BufferBindingsGLES();

  ~BufferBindingsGLES();

  bool RegisterVertexStageInput(
      const ProcTableGLES& gl,
      const std::vector<ShaderStageIOSlot>& inputs,
      const std::vector<ShaderStageBufferLayout>& layouts);

  bool ReadUniformsBindings(const ProcTableGLES& gl, GLuint program);

  /// Bind the vertex attributes for buffer slot [binding].
  ///
  /// [instance] re-points instance-rate attributes at the given instance,
  /// used to emulate an instanced draw on drivers without hardware
  /// instancing support. It is 0 for a non-instanced or hardware-instanced
  /// draw.
  bool BindVertexAttributes(const ProcTableGLES& gl,
                            size_t binding,
                            size_t vertex_offset,
                            size_t instance = 0);

  bool BindUniformData(const ProcTableGLES& gl,
                       const std::vector<TextureAndSampler>& bound_textures,
                       const std::vector<BufferResource>& bound_buffers,
                       Range texture_range,
                       Range buffer_range,
                       SamplerStateCache* sampler_cache = nullptr);

  bool UnbindVertexAttributes(const ProcTableGLES& gl);

 private:
  FML_FRIEND_TEST(testing::BufferBindingsGLESTest, BindUniformData);
  FML_FRIEND_TEST(testing::BufferBindingsGLESTest, BindArrayData);
  FML_FRIEND_TEST(testing::BufferBindingsGLESTest,
                  BindUniformDataVerticesAndMatrices);
  FML_FRIEND_TEST(testing::BufferBindingsGLESTest,
                  BindUniformFailsWithoutFloatType);
  FML_FRIEND_TEST(testing::BufferBindingsGLESTest,
                  BindsTexturesAcrossThePerStageUnitBoundary);
  FML_FRIEND_TEST(testing::BufferBindingsGLESTest,
                  RejectsTexturesBeyondThePerStageLimit);
  FML_FRIEND_TEST(testing::BufferBindingsGLESTest,
                  RejectsTexturesBeyondTheCombinedLimit);
  FML_FRIEND_TEST(testing::BufferBindingsGLESTest,
                  SkipsRedundantSamplerConfigurationOnSameTexture);
  //----------------------------------------------------------------------------
  /// @brief      The arguments to glVertexAttribPointer, or to
  ///             glVertexAttribIPointer when `integer` is set.
  ///
  struct VertexAttribPointer {
    GLuint index = 0u;
    GLint size = 4;
    GLenum type = GL_FLOAT;
    GLboolean normalized = GL_FALSE;
    GLsizei stride = 0u;
    GLsizei offset = 0u;
    // glVertexAttribDivisor value: 0 advances per vertex, 1 per instance.
    GLuint vertex_attrib_divisor = 0u;
    // Integer-typed inputs must be bound with glVertexAttribIPointer, which
    // delivers the value unconverted.
    bool integer = false;
  };
  std::vector<std::vector<VertexAttribPointer>> vertex_attrib_arrays_;
  // Holds a uniform array with its padding removed while it is uploaded.
  std::vector<uint8_t> array_element_scratch_;

  absl::flat_hash_map<std::string, GLint> uniform_locations_;
  struct UBOInfo {
    GLint block_index = 0;
    GLuint binding_point = 0;
    GLint data_size = 0;
  };
  absl::flat_hash_map<std::string, UBOInfo> ubo_locations_;

  using BindingMap = absl::flat_hash_map<std::string, std::vector<GLint>>;
  BindingMap binding_map_ = {};
  GLuint vertex_array_object_ = 0;
  GLuint program_handle_ = GL_NONE;
  bool use_ubo_ = false;

  const std::vector<GLint>& ComputeUniformLocations(
      const ShaderMetadata* metadata);

  bool ReadUniformsBindingsV2(const ProcTableGLES& gl, GLuint program);

  bool ReadUniformsBindingsV3(const ProcTableGLES& gl, GLuint program);

  GLint ComputeTextureLocation(const ShaderMetadata* metadata);

  bool BindUniformBuffer(const ProcTableGLES& gl, const BufferResource& buffer);

  bool BindUniformBufferV2(const ProcTableGLES& gl,
                           const BufferView& buffer,
                           const ShaderMetadata* metadata,
                           const DeviceBufferGLES& device_buffer_gles);

  bool BindUniformBufferV3(const ProcTableGLES& gl,
                           const BufferView& buffer,
                           const ShaderMetadata* metadata,
                           const DeviceBufferGLES& device_buffer_gles);

  std::optional<size_t> BindTextures(
      const ProcTableGLES& gl,
      const std::vector<TextureAndSampler>& bound_textures,
      Range texture_range,
      ShaderStage stage,
      size_t unit_start_index = 0,
      SamplerStateCache* sampler_cache = nullptr);

  BufferBindingsGLES(const BufferBindingsGLES&) = delete;

  BufferBindingsGLES& operator=(const BufferBindingsGLES&) = delete;

  // For testing.
  void SetUniformBindings(
      absl::flat_hash_map<std::string, GLint> uniform_locations) {
    uniform_locations_ = std::move(uniform_locations);
  }
};

}  // namespace impeller

#endif  // FLUTTER_IMPELLER_RENDERER_BACKEND_GLES_BUFFER_BINDINGS_GLES_H_
