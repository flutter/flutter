// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/shader_library.h"

#include <array>
#include <memory>
#include <optional>
#include <utility>
#include <vector>

#include "flutter/assets/asset_manager.h"
#include "flutter/lib/gpu/shader.h"
#include "flutter/lib/ui/ui_dart_state.h"
#include "flutter/lib/ui/window/platform_configuration.h"
#include "fml/mapping.h"
#include "fml/memory/ref_ptr.h"
#include "impeller/base/validation.h"
#include "impeller/core/shader_types.h"
#include "impeller/renderer/shader_key.h"
#include "impeller/shader_bundle/shader_bundle_flatbuffers.h"
#include "lib/gpu/context.h"
#include "third_party/tonic/typed_data/dart_byte_data.h"

namespace flutter {
namespace gpu {

IMPLEMENT_WRAPPERTYPEINFO(flutter_gpu, ShaderLibrary);

fml::RefPtr<ShaderLibrary> ShaderLibrary::override_shader_library_;

fml::RefPtr<ShaderLibrary> ShaderLibrary::MakeFromAsset(
    impeller::Context::BackendType backend_type,
    const std::string& name,
    std::string& out_error) {
  if (override_shader_library_) {
    return override_shader_library_;
  }

  auto dart_state = UIDartState::Current();
  std::shared_ptr<AssetManager> asset_manager =
      dart_state->platform_configuration()->client()->GetAssetManager();

  std::unique_ptr<fml::Mapping> data = asset_manager->GetAsMapping(name);
  if (data == nullptr) {
    out_error = std::string("Asset '") + name + std::string("' not found.");
    return nullptr;
  }

  return MakeFromFlatbuffer(backend_type, std::move(data), name);
}

fml::RefPtr<ShaderLibrary> ShaderLibrary::MakeFromShaders(ShaderMap shaders) {
  return fml::MakeRefCounted<flutter::gpu::ShaderLibrary>(nullptr,
                                                          std::move(shaders));
}

static impeller::ShaderStage ToShaderStage(
    impeller::fb::shaderbundle::ShaderStage stage) {
  switch (stage) {
    case impeller::fb::shaderbundle::ShaderStage::kVertex:
      return impeller::ShaderStage::kVertex;
    case impeller::fb::shaderbundle::ShaderStage::kFragment:
      return impeller::ShaderStage::kFragment;
    case impeller::fb::shaderbundle::ShaderStage::kCompute:
      return impeller::ShaderStage::kCompute;
  }
  FML_UNREACHABLE();
}

static Shader::StorageBufferBinding::Access ToStorageBufferAccess(
    impeller::fb::shaderbundle::ShaderResourceAccess access) {
  switch (access) {
    case impeller::fb::shaderbundle::ShaderResourceAccess::kReadWrite:
      return Shader::StorageBufferBinding::Access::kReadWrite;
    case impeller::fb::shaderbundle::ShaderResourceAccess::kReadOnly:
      return Shader::StorageBufferBinding::Access::kReadOnly;
    case impeller::fb::shaderbundle::ShaderResourceAccess::kWriteOnly:
      return Shader::StorageBufferBinding::Access::kWriteOnly;
  }
  FML_UNREACHABLE();
}

static impeller::ShaderType FromInputType(
    impeller::fb::shaderbundle::InputDataType input_type) {
  switch (input_type) {
    case impeller::fb::shaderbundle::InputDataType::kBoolean:
      return impeller::ShaderType::kBoolean;
    case impeller::fb::shaderbundle::InputDataType::kSignedByte:
      return impeller::ShaderType::kSignedByte;
    case impeller::fb::shaderbundle::InputDataType::kUnsignedByte:
      return impeller::ShaderType::kUnsignedByte;
    case impeller::fb::shaderbundle::InputDataType::kSignedShort:
      return impeller::ShaderType::kSignedShort;
    case impeller::fb::shaderbundle::InputDataType::kUnsignedShort:
      return impeller::ShaderType::kUnsignedShort;
    case impeller::fb::shaderbundle::InputDataType::kSignedInt:
      return impeller::ShaderType::kSignedInt;
    case impeller::fb::shaderbundle::InputDataType::kUnsignedInt:
      return impeller::ShaderType::kUnsignedInt;
    case impeller::fb::shaderbundle::InputDataType::kSignedInt64:
      return impeller::ShaderType::kSignedInt64;
    case impeller::fb::shaderbundle::InputDataType::kUnsignedInt64:
      return impeller::ShaderType::kUnsignedInt64;
    case impeller::fb::shaderbundle::InputDataType::kFloat:
      return impeller::ShaderType::kFloat;
    case impeller::fb::shaderbundle::InputDataType::kDouble:
      return impeller::ShaderType::kDouble;
  }
}

static impeller::ShaderType FromUniformType(
    impeller::fb::shaderbundle::UniformDataType uniform_type) {
  switch (uniform_type) {
    case impeller::fb::shaderbundle::UniformDataType::kBoolean:
      return impeller::ShaderType::kBoolean;
    case impeller::fb::shaderbundle::UniformDataType::kSignedByte:
      return impeller::ShaderType::kSignedByte;
    case impeller::fb::shaderbundle::UniformDataType::kUnsignedByte:
      return impeller::ShaderType::kUnsignedByte;
    case impeller::fb::shaderbundle::UniformDataType::kSignedShort:
      return impeller::ShaderType::kSignedShort;
    case impeller::fb::shaderbundle::UniformDataType::kUnsignedShort:
      return impeller::ShaderType::kUnsignedShort;
    case impeller::fb::shaderbundle::UniformDataType::kSignedInt:
      return impeller::ShaderType::kSignedInt;
    case impeller::fb::shaderbundle::UniformDataType::kUnsignedInt:
      return impeller::ShaderType::kUnsignedInt;
    case impeller::fb::shaderbundle::UniformDataType::kSignedInt64:
      return impeller::ShaderType::kSignedInt64;
    case impeller::fb::shaderbundle::UniformDataType::kUnsignedInt64:
      return impeller::ShaderType::kUnsignedInt64;
    case impeller::fb::shaderbundle::UniformDataType::kFloat:
      return impeller::ShaderType::kFloat;
    case impeller::fb::shaderbundle::UniformDataType::kDouble:
      return impeller::ShaderType::kDouble;
    case impeller::fb::shaderbundle::UniformDataType::kHalfFloat:
      return impeller::ShaderType::kHalfFloat;
    case impeller::fb::shaderbundle::UniformDataType::kSampledImage:
      return impeller::ShaderType::kSampledImage;
  }
}

static size_t SizeOfInputType(
    impeller::fb::shaderbundle::InputDataType input_type) {
  switch (input_type) {
    case impeller::fb::shaderbundle::InputDataType::kBoolean:
      return 1;
    case impeller::fb::shaderbundle::InputDataType::kSignedByte:
      return 1;
    case impeller::fb::shaderbundle::InputDataType::kUnsignedByte:
      return 1;
    case impeller::fb::shaderbundle::InputDataType::kSignedShort:
      return 2;
    case impeller::fb::shaderbundle::InputDataType::kUnsignedShort:
      return 2;
    case impeller::fb::shaderbundle::InputDataType::kSignedInt:
      return 4;
    case impeller::fb::shaderbundle::InputDataType::kUnsignedInt:
      return 4;
    case impeller::fb::shaderbundle::InputDataType::kSignedInt64:
      return 8;
    case impeller::fb::shaderbundle::InputDataType::kUnsignedInt64:
      return 8;
    case impeller::fb::shaderbundle::InputDataType::kFloat:
      return 4;
    case impeller::fb::shaderbundle::InputDataType::kDouble:
      return 8;
  }
}

static const impeller::fb::shaderbundle::BackendShader* GetShaderBackend(
    impeller::Context::BackendType backend_type,
    const impeller::fb::shaderbundle::Shader* shader) {
  switch (backend_type) {
    case impeller::Context::BackendType::kMetal:
#ifdef FML_OS_IOS
      return shader->metal_ios();
#else
      return shader->metal_desktop();
#endif
    case impeller::Context::BackendType::kOpenGLES:
      return shader->opengl_es();
    case impeller::Context::BackendType::kVulkan:
      return shader->vulkan();
  }
}

static ShaderLibrary::ShaderMap ParseShaderBundle(
    impeller::Context::BackendType backend_type,
    const std::shared_ptr<fml::Mapping>& payload,
    const std::string& library_id) {
  ShaderLibrary::ShaderMap shader_map;
  if (payload == nullptr || !payload->GetMapping()) {
    return shader_map;
  }
  // `ShaderBundleBufferHasIdentifier` reads the file identifier at a fixed
  // offset, so a buffer too small to hold the root offset plus the identifier
  // would be read out of bounds. A `fromBytes` caller can pass arbitrary bytes,
  // so reject undersized buffers before sniffing the identifier.
  if (payload->GetSize() <
      sizeof(flatbuffers::uoffset_t) + flatbuffers::kFileIdentifierLength) {
    return shader_map;
  }
  if (!impeller::fb::shaderbundle::ShaderBundleBufferHasIdentifier(
          payload->GetMapping())) {
    return shader_map;
  }
  // Structurally verify the FlatBuffer before accessing any fields. A buffer
  // with a valid "IPSB" identifier but corrupt internal offsets would otherwise
  // be read out of bounds. This mirrors the verification added for the runtime
  // stage and shader archive loaders.
  flatbuffers::Verifier verifier(
      reinterpret_cast<const uint8_t*>(payload->GetMapping()),
      payload->GetSize());
  if (!impeller::fb::shaderbundle::VerifyShaderBundleBuffer(verifier)) {
    return shader_map;
  }
  auto* bundle =
      impeller::fb::shaderbundle::GetShaderBundle(payload->GetMapping());
  if (!bundle) {
    return shader_map;
  }

  const auto version = bundle->format_version();
  const auto expected = static_cast<uint32_t>(
      impeller::fb::shaderbundle::ShaderBundleFormatVersion::kVersion);
  if (version != expected) {
    VALIDATION_LOG << "Unsupported shader bundle format version: " << version
                   << ", expected: " << expected
                   << ". This shader bundle was compiled with an incompatible "
                      "version of impellerc. Please rebuild the shader bundle "
                      "with the version of impellerc that ships with the "
                      "current Flutter SDK.";
    return shader_map;
  }

  for (const auto* bundled_shader : *bundle->shaders()) {
    const impeller::fb::shaderbundle::BackendShader* backend_shader =
        GetShaderBackend(backend_type, bundled_shader);
    if (!backend_shader) {
      VALIDATION_LOG << "Failed to unpack shader \""
                     << bundled_shader->name()->c_str() << "\" from bundle.";
      continue;
    }

    auto code_mapping = std::make_shared<fml::NonOwnedMapping>(
        backend_shader->shader()->data(),   //
        backend_shader->shader()->size(),   //
        [payload = payload](auto, auto) {}  //
    );

    std::vector<impeller::DescriptorSetLayout> descriptor_set_layouts;

    // Metal's shader compiler removes resources a shader never uses, and
    // reflection stamps them with the optimized-out sentinel, while Vulkan
    // keeps them. A compute pass requires every resource its shader declares
    // to be bound, so a compute shader keeps them on every backend, and the
    // compute pass skips the backend bind for them. Render stages drop them.
    const bool keep_optimized_out =
        backend_shader->stage() ==
        impeller::fb::shaderbundle::ShaderStage::kCompute;

    absl::flat_hash_map<std::string, Shader::UniformBinding> uniform_structs;
    if (backend_shader->uniform_structs() != nullptr) {
      for (const auto& uniform : *backend_shader->uniform_structs()) {
        if (!keep_optimized_out &&
            uniform->ext_res_0() == impeller::kOptimizedOutBinding) {
          // A dead-code-eliminated uniform block, dropped for the same reason
          // as the optimized-out samplers below.
          continue;
        }
        std::vector<impeller::ShaderStructMemberMetadata> members;
        if (uniform->fields() != nullptr) {
          for (const auto& struct_member : *uniform->fields()) {
            const impeller::ShaderType type =
                FromUniformType(struct_member->type());
            members.push_back(impeller::ShaderStructMemberMetadata{
                .type = type,
                .name = struct_member->name()->c_str(),
                .offset = static_cast<size_t>(struct_member->offset_in_bytes()),
                .size =
                    static_cast<size_t>(struct_member->element_size_in_bytes()),
                .byte_length =
                    static_cast<size_t>(struct_member->total_size_in_bytes()),
                .array_elements =
                    struct_member->array_elements() == 0
                        ? std::optional<size_t>(std::nullopt)
                        : static_cast<size_t>(struct_member->array_elements()),
                .float_type = impeller::DeriveShaderFloatType(
                    type, static_cast<size_t>(struct_member->vec_size()),
                    static_cast<size_t>(struct_member->columns())),
            });
          }
        }

        uniform_structs[uniform->name()->str()] = Shader::UniformBinding{
            .slot =
                impeller::ShaderUniformSlot{
                    .name = uniform->name()->c_str(),
                    .ext_res_0 = static_cast<size_t>(uniform->ext_res_0()),
                    .set = static_cast<size_t>(uniform->set()),
                    .binding = static_cast<size_t>(uniform->binding()),
                },
            .metadata =
                impeller::ShaderMetadata{
                    .name = uniform->name()->c_str(),
                    .members = members,
                },
            .size_in_bytes = static_cast<size_t>(uniform->size_in_bytes()),
        };

        descriptor_set_layouts.push_back(impeller::DescriptorSetLayout{
            static_cast<uint32_t>(uniform->binding()),
            impeller::DescriptorType::kUniformBuffer,
            ToShaderStage(backend_shader->stage()),
        });
      }
    }

    absl::flat_hash_map<std::string, Shader::TextureBinding> uniform_textures;
    if (backend_shader->uniform_textures() != nullptr) {
      for (const auto& uniform : *backend_shader->uniform_textures()) {
        if (!keep_optimized_out &&
            uniform->ext_res_0() == impeller::kOptimizedOutBinding) {
          // The shader compiler dead-code-eliminated this sampler. Reflection
          // still lists it but stamps the out-of-range binding sentinel, so
          // drop it here rather than register a binding that cannot be bound.
          continue;
        }
        Shader::TextureBinding texture_binding;
        texture_binding.slot = impeller::SampledImageSlot{
            .name = uniform->name()->c_str(),
            .texture_index = static_cast<size_t>(uniform->ext_res_0()),
            .set = static_cast<size_t>(uniform->set()),
            .binding = static_cast<size_t>(uniform->binding()),
        };
        texture_binding.metadata = impeller::ShaderMetadata{
            .name = uniform->name()->c_str(),
            .members = {},
        };

        uniform_textures[uniform->name()->str()] = texture_binding;

        descriptor_set_layouts.push_back(impeller::DescriptorSetLayout{
            static_cast<uint32_t>(uniform->binding()),
            impeller::DescriptorType::kSampledImage,
            ToShaderStage(backend_shader->stage()),
        });
      }
    }

    absl::flat_hash_map<std::string, Shader::StorageBufferBinding>
        storage_buffers;
    if (backend_shader->storage_buffers() != nullptr) {
      for (const auto& storage_buffer : *backend_shader->storage_buffers()) {
        if (storage_buffer->name() == nullptr) {
          // A malformed bundle from `ShaderLibrary.fromBytes`; the verifier
          // does not require optional fields to be present.
          continue;
        }
        if (!keep_optimized_out &&
            storage_buffer->ext_res_0() == impeller::kOptimizedOutBinding) {
          continue;
        }
        storage_buffers[storage_buffer->name()->str()] =
            Shader::StorageBufferBinding{
                .slot =
                    impeller::ShaderUniformSlot{
                        .name = storage_buffer->name()->c_str(),
                        .ext_res_0 =
                            static_cast<size_t>(storage_buffer->ext_res_0()),
                        .set = static_cast<size_t>(storage_buffer->set()),
                        .binding =
                            static_cast<size_t>(storage_buffer->binding()),
                    },
                .metadata =
                    impeller::ShaderMetadata{
                        .name = storage_buffer->name()->c_str(),
                        .members = {},
                    },
                .access = ToStorageBufferAccess(storage_buffer->access()),
                .size_in_bytes =
                    static_cast<size_t>(storage_buffer->size_in_bytes()),
                .runtime_array_stride =
                    static_cast<size_t>(storage_buffer->runtime_array_stride()),
        };

        descriptor_set_layouts.push_back(impeller::DescriptorSetLayout{
            static_cast<uint32_t>(storage_buffer->binding()),
            impeller::DescriptorType::kStorageBuffer,
            ToShaderStage(backend_shader->stage()),
        });
      }
    }

    std::optional<std::array<uint32_t, 3>> workgroup_size;
    if (backend_shader->stage() ==
        impeller::fb::shaderbundle::ShaderStage::kCompute) {
      const auto* size = backend_shader->workgroup_size();
      if (size == nullptr || size->x() == 0u || size->y() == 0u ||
          size->z() == 0u) {
        VALIDATION_LOG << "Compute shader \"" << bundled_shader->name()->c_str()
                       << "\" in the bundle has no workgroup size.";
        continue;
      }
      workgroup_size = {size->x(), size->y(), size->z()};
    }

    std::vector<impeller::ShaderStageIOSlot> inputs;
    std::vector<impeller::ShaderStageBufferLayout> layouts;
    // A vertex shader without inputs, such as one that builds its positions
    // from `gl_VertexIndex`, has no `inputs` vector in the bundle.
    const auto* inputs_fb = backend_shader->inputs();
    if (backend_shader->stage() ==
            impeller::fb::shaderbundle::ShaderStage::kVertex &&
        inputs_fb != nullptr) {
      inputs.reserve(inputs_fb->size());
      size_t default_stride = 0;
      for (const auto& input : *inputs_fb) {
        impeller::ShaderStageIOSlot slot{};
        slot.name = input->name()->c_str();
        slot.location = input->location();
        slot.set = input->set();
        slot.binding = input->binding();
        slot.type = FromInputType(input->type());
        slot.bit_width = input->bit_width();
        slot.vec_size = input->vec_size();
        slot.columns = input->columns();
        slot.offset = input->offset();
        inputs.emplace_back(slot);

        default_stride +=
            SizeOfInputType(input->type()) * slot.vec_size * slot.columns;
      }
      layouts = {impeller::ShaderStageBufferLayout{
          .stride = default_stride,
          .binding = 0u,
      }};
    }

    auto shader = flutter::gpu::Shader::Make(
        library_id, backend_shader->entrypoint()->str(),
        ToShaderStage(backend_shader->stage()), std::move(code_mapping),
        std::move(inputs), std::move(layouts), std::move(uniform_structs),
        std::move(uniform_textures), std::move(descriptor_set_layouts),
        std::move(storage_buffers), workgroup_size);
    shader_map[bundled_shader->name()->str()] = std::move(shader);
  }

  return shader_map;
}

fml::RefPtr<ShaderLibrary> ShaderLibrary::MakeFromFlatbuffer(
    impeller::Context::BackendType backend_type,
    std::shared_ptr<fml::Mapping> payload,
    std::string library_id) {
  if (payload == nullptr || !payload->GetMapping()) {
    return nullptr;
  }
  if (library_id.empty()) {
    library_id = impeller::ShaderKey::MakeFallbackLibraryId();
  }
  ShaderMap shader_map = ParseShaderBundle(backend_type, payload, library_id);
  if (shader_map.empty()) {
    return nullptr;
  }
  return fml::MakeRefCounted<flutter::gpu::ShaderLibrary>(
      std::move(payload), std::move(shader_map), std::move(library_id));
}

std::string ShaderLibrary::ReloadFromAsset(
    impeller::Context::BackendType backend_type,
    const std::string& name) {
  auto dart_state = UIDartState::Current();
  std::shared_ptr<AssetManager> asset_manager =
      dart_state->platform_configuration()->client()->GetAssetManager();

  std::unique_ptr<fml::Mapping> data = asset_manager->GetAsMapping(name);
  if (data == nullptr) {
    return "Asset '" + name + "' not found.";
  }
  return ReloadFromFlatbuffer(backend_type, std::move(data));
}

std::string ShaderLibrary::ReloadFromFlatbuffer(
    impeller::Context::BackendType backend_type,
    std::shared_ptr<fml::Mapping> payload) {
  if (payload == nullptr || !payload->GetMapping()) {
    return "Empty shader bundle payload.";
  }
  ShaderMap new_shaders = ParseShaderBundle(backend_type, payload, library_id_);
  if (new_shaders.empty()) {
    return "Shader bundle could not be parsed.";
  }

  // Reuse the existing Shader instance for any name that survives the
  // reload so user-held Dart wrappers stay attached to live data. Names
  // that disappeared in the new bundle drop out of the map; names that
  // are new get added. The eviction of old shader functions happens
  // lazily in `Shader::ScheduleRegistration` when the dirty bit is observed.
  ShaderMap merged;
  for (auto& [name, parsed] : new_shaders) {
    auto it = shaders_.find(name);
    if (it != shaders_.end()) {
      it->second->ResetFrom(*parsed);
      merged[name] = it->second;
    } else {
      merged[name] = std::move(parsed);
    }
  }
  shaders_ = std::move(merged);
  payload_ = std::move(payload);
  return "";
}

void ShaderLibrary::SetOverride(
    fml::RefPtr<ShaderLibrary> override_shader_library) {
  override_shader_library_ = std::move(override_shader_library);
}

fml::RefPtr<Shader> ShaderLibrary::GetShader(const std::string& shader_name,
                                             Dart_Handle shader_wrapper) {
  auto it = shaders_.find(shader_name);
  if (it == shaders_.end()) {
    return nullptr;  // No matching shaders.
  }
  auto shader = it->second;

  if (shader->dart_wrapper() == nullptr) {
    shader->AssociateWithDartWrapper(shader_wrapper);
  }
  return shader;
}

fml::RefPtr<Shader> ShaderLibrary::FindShaderForTesting(
    const std::string& shader_name) const {
  auto it = shaders_.find(shader_name);
  if (it == shaders_.end()) {
    return nullptr;
  }
  return it->second;
}

ShaderLibrary::ShaderLibrary(std::shared_ptr<fml::Mapping> payload,
                             ShaderMap shaders,
                             std::string library_id)
    : payload_(std::move(payload)),
      shaders_(std::move(shaders)),
      library_id_(std::move(library_id)) {}

ShaderLibrary::~ShaderLibrary() = default;

}  // namespace gpu
}  // namespace flutter

//----------------------------------------------------------------------------
/// Exports
///

namespace {

// Copies the bytes of a Dart `ByteData` into an owned mapping, so the shader
// bundle data outlives the (temporarily acquired) Dart buffer. Returns null if
// the handle is not typed data.
std::shared_ptr<fml::Mapping> ShaderBundleMappingFromByteData(
    Dart_Handle byte_data) {
  tonic::DartByteData data(byte_data);
  if (!data.data()) {
    return nullptr;
  }
  const auto* bytes = static_cast<const uint8_t*>(data.data());
  return std::make_shared<fml::DataMapping>(
      std::vector<uint8_t>(bytes, bytes + data.length_in_bytes()));
}

}  // namespace

Dart_Handle InternalFlutterGpu_ShaderLibrary_InitializeWithAsset(
    Dart_Handle wrapper,
    Dart_Handle asset_name) {
  if (!Dart_IsString(asset_name)) {
    return tonic::ToDart("Asset name must be a string");
  }

  std::optional<std::string> out_error;
  auto impeller_context = flutter::gpu::Context::GetDefaultContext(out_error);
  if (out_error.has_value()) {
    return tonic::ToDart(out_error.value());
  }

  std::string error;
  auto res = flutter::gpu::ShaderLibrary::MakeFromAsset(
      impeller_context->GetBackendType(), tonic::StdStringFromDart(asset_name),
      error);
  if (!res) {
    return tonic::ToDart(error);
  }
  res->AssociateWithDartWrapper(wrapper);
  return Dart_Null();
}

Dart_Handle InternalFlutterGpu_ShaderLibrary_ReinitializeWithAsset(
    flutter::gpu::ShaderLibrary* wrapper,
    Dart_Handle asset_name) {
  if (!Dart_IsString(asset_name)) {
    return tonic::ToDart("Asset name must be a string");
  }

  std::optional<std::string> out_error;
  auto impeller_context = flutter::gpu::Context::GetDefaultContext(out_error);
  if (out_error.has_value()) {
    return tonic::ToDart(out_error.value());
  }

  std::string error = wrapper->ReloadFromAsset(
      impeller_context->GetBackendType(), tonic::StdStringFromDart(asset_name));
  if (!error.empty()) {
    return tonic::ToDart(error);
  }
  return Dart_Null();
}

Dart_Handle InternalFlutterGpu_ShaderLibrary_InitializeWithBytes(
    Dart_Handle wrapper,
    Dart_Handle byte_data) {
  std::optional<std::string> out_error;
  auto impeller_context = flutter::gpu::Context::GetDefaultContext(out_error);
  if (out_error.has_value()) {
    return tonic::ToDart(out_error.value());
  }

  std::shared_ptr<fml::Mapping> payload =
      ShaderBundleMappingFromByteData(byte_data);
  if (payload == nullptr) {
    return tonic::ToDart("Shader bundle bytes must be a ByteData.");
  }

  auto res = flutter::gpu::ShaderLibrary::MakeFromFlatbuffer(
      impeller_context->GetBackendType(), std::move(payload));
  if (!res) {
    return tonic::ToDart(
        "Failed to parse the shader bundle bytes. The bytes must be a shader "
        "bundle compiled by a compatible impellerc.");
  }
  res->AssociateWithDartWrapper(wrapper);
  return Dart_Null();
}

Dart_Handle InternalFlutterGpu_ShaderLibrary_ReinitializeWithBytes(
    flutter::gpu::ShaderLibrary* wrapper,
    Dart_Handle byte_data) {
  std::optional<std::string> out_error;
  auto impeller_context = flutter::gpu::Context::GetDefaultContext(out_error);
  if (out_error.has_value()) {
    return tonic::ToDart(out_error.value());
  }

  std::shared_ptr<fml::Mapping> payload =
      ShaderBundleMappingFromByteData(byte_data);
  if (payload == nullptr) {
    return tonic::ToDart("Shader bundle bytes must be a ByteData.");
  }

  std::string error = wrapper->ReloadFromFlatbuffer(
      impeller_context->GetBackendType(), std::move(payload));
  if (!error.empty()) {
    return tonic::ToDart(error);
  }
  return Dart_Null();
}

Dart_Handle InternalFlutterGpu_ShaderLibrary_GetShader(
    flutter::gpu::ShaderLibrary* wrapper,
    Dart_Handle shader_name,
    Dart_Handle shader_wrapper) {
  FML_DCHECK(Dart_IsString(shader_name));
  auto shader =
      wrapper->GetShader(tonic::StdStringFromDart(shader_name), shader_wrapper);
  if (!shader) {
    return Dart_Null();
  }
  return tonic::ToDart(shader.get());
}
