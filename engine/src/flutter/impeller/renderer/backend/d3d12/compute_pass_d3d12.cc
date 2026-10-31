// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d12/compute_pass_d3d12.h"

#include <cstring>

#include "flutter/fml/closure.h"
#include "impeller/base/validation.h"
#include "impeller/core/allocator.h"
#include "impeller/renderer/backend/d3d12/command_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/compute_pipeline_d3d12.h"
#include "impeller/renderer/backend/d3d12/device_buffer_d3d12.h"
#include "impeller/renderer/backend/d3d12/root_signature_d3d12.h"
#include "impeller/renderer/backend/d3d12/sampler_d3d12.h"
#include "impeller/renderer/backend/d3d12/texture_d3d12.h"
#include "impeller/renderer/context.h"

namespace impeller {

namespace {

constexpr size_t kNumWorkgroupsSlotSize =
    D3D12_CONSTANT_BUFFER_DATA_PLACEMENT_ALIGNMENT;
constexpr size_t kNumWorkgroupsSlots = 64u;

}  // namespace

ComputePassD3D12::ComputePassD3D12(
    std::shared_ptr<const Context> context,
    std::shared_ptr<CommandBufferD3D12> command_buffer)
    : ComputePass(std::move(context)),
      command_buffer_(std::move(command_buffer)) {
  list_ = command_buffer_ ? command_buffer_->GetCommandList() : nullptr;
  is_valid_ = list_ != nullptr;
}

ComputePassD3D12::~ComputePassD3D12() = default;

bool ComputePassD3D12::IsValid() const {
  return is_valid_;
}

void ComputePassD3D12::OnSetLabel(const std::string& label) {
  label_ = label;
}

bool ComputePassD3D12::EncodeCommands() const {
  // Everything was recorded as it came in.
  return is_valid_;
}

void ComputePassD3D12::SetCommandLabel(std::string_view label) {
#ifdef IMPELLER_DEBUG
  command_buffer_->BeginDebugEvent(label);
  has_label_ = true;
#endif  // IMPELLER_DEBUG
}

void ComputePassD3D12::PopCommandLabel() {
#ifdef IMPELLER_DEBUG
  if (has_label_) {
    command_buffer_->EndDebugEvent();
  }
  has_label_ = false;
#endif  // IMPELLER_DEBUG
}

void ComputePassD3D12::SetPipeline(
    const std::shared_ptr<Pipeline<ComputePipelineDescriptor>>& pipeline) {
  FML_DCHECK(pipeline) << "A compute pass must not be given a null pipeline.";
  pipeline_ = pipeline;
}

void ComputePassD3D12::RecordUnorderedAccessBarrier() {
  D3D12_RESOURCE_BARRIER barrier = {};
  barrier.Type = D3D12_RESOURCE_BARRIER_TYPE_UAV;
  // A null resource covers every unordered access view.
  barrier.UAV.pResource = nullptr;
  list_->ResourceBarrier(1u, &barrier);
}

void ComputePassD3D12::AddBufferMemoryBarrier() {
  RecordUnorderedAccessBarrier();
}

void ComputePassD3D12::AddTextureMemoryBarrier() {
  RecordUnorderedAccessBarrier();
}

bool ComputePassD3D12::BindBuffer(DescriptorType type,
                                  size_t binding,
                                  BufferView view) {
  if (!view || !view.GetBuffer()) {
    return false;
  }
  const auto& buffer = DeviceBufferD3D12::Cast(*view.GetBuffer());
  BufferBinding entry;
  entry.type = type;
  entry.shader_register = static_cast<uint32_t>(binding);
  entry.buffer = &buffer;
  entry.address = buffer.GetGPUAddress() + view.GetRange().offset;
  if (auto device_buffer = view.TakeBuffer()) {
    command_buffer_->Track(std::move(device_buffer));
  }
  // A later binding of the same register replaces the earlier one.
  for (BufferBinding& existing : buffer_bindings_) {
    if (existing.shader_register == entry.shader_register &&
        existing.type == entry.type) {
      existing = entry;
      return true;
    }
  }
  buffer_bindings_.push_back(entry);
  return true;
}

bool ComputePassD3D12::BindTexture(
    size_t binding,
    const std::shared_ptr<const Texture>& texture,
    raw_ptr<const Sampler> sampler) {
  if (!texture || !texture->IsValid() || !sampler) {
    return false;
  }
  const auto& texture_d3d12 = TextureD3D12::Cast(*texture);
  command_buffer_->Track(texture);
  TextureBinding entry;
  entry.shader_register = static_cast<uint32_t>(binding);
  entry.texture = &texture_d3d12;
  entry.sampler = &SamplerD3D12::Cast(*sampler);
  for (TextureBinding& existing : texture_bindings_) {
    if (existing.shader_register == entry.shader_register) {
      existing = entry;
      return true;
    }
  }
  texture_bindings_.push_back(entry);
  return true;
}

bool ComputePassD3D12::BindResource(ShaderStage stage,
                                    DescriptorType type,
                                    const ShaderUniformSlot& slot,
                                    const ShaderMetadata* metadata,
                                    BufferView view) {
  return BindBuffer(type, slot.binding, std::move(view));
}

bool ComputePassD3D12::BindResource(ShaderStage stage,
                                    DescriptorType type,
                                    const SampledImageSlot& slot,
                                    const ShaderMetadata* metadata,
                                    std::shared_ptr<const Texture> texture,
                                    raw_ptr<const Sampler> sampler) {
  return BindTexture(slot.binding, texture, sampler);
}

bool ComputePassD3D12::ApplyBindings(const RootSignatureD3D12& root_signature) {
  for (const BufferBinding& binding : buffer_bindings_) {
    switch (binding.type) {
      case DescriptorType::kUniformBuffer: {
        auto parameter = root_signature.FindParameter(
            ShaderResourceD3D12::Kind::kConstantBuffer,
            binding.shader_register);
        if (!parameter.has_value()) {
          // The compiler dropped an unused block. Nothing to bind.
          break;
        }
        binding.buffer->TransitionTo(
            list_, D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
        list_->SetComputeRootConstantBufferView(parameter.value(),
                                                binding.address);
        break;
      }
      case DescriptorType::kStorageBuffer: {
        if (auto parameter = root_signature.FindParameter(
                ShaderResourceD3D12::Kind::kBufferSRV, binding.shader_register);
            parameter.has_value()) {
          binding.buffer->TransitionTo(
              list_, D3D12_RESOURCE_STATE_NON_PIXEL_SHADER_RESOURCE);
          list_->SetComputeRootShaderResourceView(parameter.value(),
                                                  binding.address);
        } else if (auto uav = root_signature.FindParameter(
                       ShaderResourceD3D12::Kind::kBufferUAV,
                       binding.shader_register);
                   uav.has_value()) {
          binding.buffer->TransitionTo(list_,
                                       D3D12_RESOURCE_STATE_UNORDERED_ACCESS);
          list_->SetComputeRootUnorderedAccessView(uav.value(),
                                                   binding.address);
        }
        break;
      }
      case DescriptorType::kSampler:
      case DescriptorType::kSampledImage:
      case DescriptorType::kImage:
      case DescriptorType::kInputAttachment:
        break;
    }
  }

  for (const TextureBinding& binding : texture_bindings_) {
    if (auto parameter = root_signature.FindParameter(
            ShaderResourceD3D12::Kind::kTextureSRV, binding.shader_register);
        parameter.has_value()) {
      // The texture may have been written earlier in this command list.
      binding.texture->TransitionTo(list_, kShaderReadStateD3D12);
      const D3D12_GPU_DESCRIPTOR_HANDLE srv =
          binding.texture->GetShaderResourceView();
      if (srv.ptr == 0u) {
        return false;
      }
      list_->SetComputeRootDescriptorTable(parameter.value(), srv);
    }
    if (auto parameter = root_signature.FindParameter(
            ShaderResourceD3D12::Kind::kSampler, binding.shader_register);
        parameter.has_value()) {
      list_->SetComputeRootDescriptorTable(parameter.value(),
                                           binding.sampler->GetGPUHandle());
    }
    // TODO(d3d12): storage images (RWTexture) need unordered access views on
    // TextureD3D12. No shader in the tree writes a texture from compute yet.
  }
  return true;
}

bool ComputePassD3D12::BindNumWorkgroups(
    uint32_t parameter,
    std::array<uint32_t, 3> workgroup_count) {
  if (!num_workgroups_buffer_ || num_workgroups_used_ == kNumWorkgroupsSlots) {
    DeviceBufferDescriptor desc;
    desc.storage_mode = StorageMode::kHostVisible;
    desc.size = kNumWorkgroupsSlotSize * kNumWorkgroupsSlots;
    num_workgroups_buffer_ =
        context_->GetResourceAllocator()->CreateBuffer(desc);
    if (!num_workgroups_buffer_) {
      VALIDATION_LOG << "Could not allocate the workgroup count buffer.";
      return false;
    }
    num_workgroups_buffer_->SetLabel("Compute Workgroup Counts");
    command_buffer_->Track(num_workgroups_buffer_);
    num_workgroups_used_ = 0u;
  }
  uint8_t* contents = num_workgroups_buffer_->OnGetContents();
  if (!contents) {
    return false;
  }
  const size_t offset = num_workgroups_used_ * kNumWorkgroupsSlotSize;
  std::memcpy(contents + offset, workgroup_count.data(),
              sizeof(uint32_t) * workgroup_count.size());
  const auto& buffer = DeviceBufferD3D12::Cast(*num_workgroups_buffer_);
  buffer.TransitionTo(list_, D3D12_RESOURCE_STATE_VERTEX_AND_CONSTANT_BUFFER);
  list_->SetComputeRootConstantBufferView(parameter,
                                          buffer.GetGPUAddress() + offset);
  num_workgroups_used_++;
  return true;
}

absl::Status ComputePassD3D12::Compute(
    std::array<uint32_t, 3> workgroup_count) {
  // The label set by `SetCommandLabel` applies to this dispatch only.
  fml::ScopedCleanupClosure pop_label([this]() { PopCommandLabel(); });

  // A dispatch with no workgroups does nothing, like a draw with no vertices.
  if (workgroup_count[0] == 0u || workgroup_count[1] == 0u ||
      workgroup_count[2] == 0u) {
    return absl::OkStatus();
  }
  if (!pipeline_) {
    return absl::Status(absl::StatusCode::kCancelled,
                        "No compute pipeline is bound.");
  }
  const ComputeLimits limits = context_->GetCapabilities()->GetComputeLimits();
  for (size_t i = 0u; i < 3u; i++) {
    if (workgroup_count[i] > limits.max_workgroup_count[i]) {
      return absl::Status(absl::StatusCode::kInvalidArgument,
                          "The workgroup count exceeds the device limit.");
    }
  }

  const auto& pipeline = ComputePipelineD3D12::Cast(*pipeline_);
  const auto& root_signature = pipeline.GetRootSignature();
  if (!root_signature || !pipeline.IsValid()) {
    return absl::Status(absl::StatusCode::kCancelled,
                        "The compute pipeline is invalid.");
  }

  list_->SetComputeRootSignature(root_signature->Get());
  list_->SetPipelineState(pipeline.GetPipelineState());
  if (!ApplyBindings(*root_signature)) {
    return absl::Status(absl::StatusCode::kCancelled,
                        "Could not bind the compute resources.");
  }
  if (auto parameter = root_signature->GetNumWorkgroupsParameter();
      parameter.has_value() &&
      !BindNumWorkgroups(parameter.value(), workgroup_count)) {
    return absl::Status(absl::StatusCode::kCancelled,
                        "Could not bind the workgroup counts.");
  }

  // Order this dispatch after every unordered access write recorded so far in
  // the list, whether by an earlier dispatch or an earlier pass. State
  // transitions cover the other kinds of access.
  RecordUnorderedAccessBarrier();

  list_->Dispatch(workgroup_count[0], workgroup_count[1], workgroup_count[2]);
  return absl::OkStatus();
}

}  // namespace impeller
