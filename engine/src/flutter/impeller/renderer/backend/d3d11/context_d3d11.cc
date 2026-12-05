// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/d3d11/context_d3d11.h"

#include <d3dcompiler.h>

#include <ios>
#include <iterator>
#include <sstream>
#include <thread>
#include <vector>

#include "flutter/fml/logging.h"
#include "flutter/fml/platform/win/wstring_conversion.h"
#include "flutter/fml/trace_event.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/backend/d3d11/allocator_d3d11.h"
#include "impeller/renderer/backend/d3d11/command_buffer_d3d11.h"
#include "impeller/renderer/backend/d3d11/pipeline_library_d3d11.h"
#include "impeller/renderer/backend/d3d11/sampler_library_d3d11.h"
#include "impeller/renderer/backend/d3d11/shader_library_d3d11.h"

namespace impeller {

namespace {

using Microsoft::WRL::ComPtr;

struct DeviceAndContext {
  ComPtr<ID3D11Device> device;
  ComPtr<ID3D11DeviceContext> context;
};

HRESULT CreateDeviceWithFlags(D3D_DRIVER_TYPE driver_type,
                              UINT flags,
                              DeviceAndContext& result) {
  static constexpr D3D_FEATURE_LEVEL kFeatureLevels[] = {
      D3D_FEATURE_LEVEL_11_1,
      D3D_FEATURE_LEVEL_11_0,
  };
  HRESULT hr = D3D11CreateDevice(
      nullptr, driver_type, nullptr, flags, kFeatureLevels,
      static_cast<UINT>(std::size(kFeatureLevels)), D3D11_SDK_VERSION,
      result.device.ReleaseAndGetAddressOf(), nullptr,
      result.context.ReleaseAndGetAddressOf());
  if (hr == E_INVALIDARG) {
    // The D3D11.0 runtime doesn't know about feature level 11_1.
    hr = D3D11CreateDevice(nullptr, driver_type, nullptr, flags,
                           kFeatureLevels + 1, 1u, D3D11_SDK_VERSION,
                           result.device.ReleaseAndGetAddressOf(), nullptr,
                           result.context.ReleaseAndGetAddressOf());
  }
  return hr;
}

HRESULT CreateDevice(D3D_DRIVER_TYPE driver_type, DeviceAndContext& result) {
  const UINT flags = D3D11_CREATE_DEVICE_BGRA_SUPPORT;
#ifndef NDEBUG
  // Prefer the debug layer if it is installed (Graphics Tools optional
  // feature). Fall back to a regular device otherwise.
  HRESULT debug_hr = CreateDeviceWithFlags(
      driver_type, flags | D3D11_CREATE_DEVICE_DEBUG, result);
  if (SUCCEEDED(debug_hr)) {
    return debug_hr;
  }
  FML_LOG(INFO) << "D3D11 debug layer unavailable (HRESULT: 0x" << std::hex
                << debug_hr << "). Creating a device without it.";
#endif  // NDEBUG
  return CreateDeviceWithFlags(driver_type, flags, result);
}

std::string DescribeAdapter(ID3D11Device* device, bool is_warp) {
  ComPtr<IDXGIDevice> dxgi_device;
  ComPtr<IDXGIAdapter> adapter;
  DXGI_ADAPTER_DESC desc = {};
  if (FAILED(
          device->QueryInterface(IID_PPV_ARGS(dxgi_device.GetAddressOf()))) ||
      FAILED(dxgi_device->GetAdapter(adapter.GetAddressOf())) ||
      FAILED(adapter->GetDesc(&desc))) {
    return is_warp ? "D3D11 WARP" : "D3D11 Unknown Adapter";
  }
  std::stringstream stream;
  stream << fml::WideStringToUtf8(desc.Description) << " (D3D11"
         << (is_warp ? ", WARP" : "") << ")";
  return stream.str();
}

const char* SeverityToString(D3D11_MESSAGE_SEVERITY severity) {
  switch (severity) {
    case D3D11_MESSAGE_SEVERITY_CORRUPTION:
      return "CORRUPTION";
    case D3D11_MESSAGE_SEVERITY_ERROR:
      return "ERROR";
    case D3D11_MESSAGE_SEVERITY_WARNING:
      return "WARNING";
    case D3D11_MESSAGE_SEVERITY_INFO:
      return "INFO";
    case D3D11_MESSAGE_SEVERITY_MESSAGE:
      return "MESSAGE";
  }
  return "UNKNOWN";
}

}  // namespace

std::shared_ptr<ContextD3D11> ContextD3D11::Create(
    const Flags& flags,
    const std::vector<std::shared_ptr<fml::Mapping>>& shader_libraries,
    bool use_warp) {
  TRACE_EVENT0("impeller", "ContextD3D11::Create");

  DeviceAndContext device_and_context;
  bool is_warp = use_warp;
  HRESULT hr = E_FAIL;
  if (!use_warp) {
    hr = CreateDevice(D3D_DRIVER_TYPE_HARDWARE, device_and_context);
    if (FAILED(hr)) {
      FML_LOG(WARNING) << "Could not create a hardware D3D11 device (HRESULT: "
                          "0x"
                       << std::hex << hr << "). Falling back to WARP.";
      is_warp = true;
    }
  }
  if (is_warp) {
    hr = CreateDevice(D3D_DRIVER_TYPE_WARP, device_and_context);
  }
  if (FAILED(hr) || !device_and_context.device || !device_and_context.context) {
    VALIDATION_LOG << "Could not create a D3D11 device. HRESULT: 0x" << std::hex
                   << hr;
    return nullptr;
  }

  auto context = std::shared_ptr<ContextD3D11>(
      new ContextD3D11(flags, std::move(device_and_context.device),
                       std::move(device_and_context.context), is_warp));
  context->Setup(shader_libraries);
  if (!context->IsValid()) {
    context->FlushDebugMessages();
    return nullptr;
  }
  return context;
}

ContextD3D11::ContextD3D11(const Flags& flags,
                           ComPtr<ID3D11Device> device,
                           ComPtr<ID3D11DeviceContext> device_context,
                           bool is_warp)
    : Context(flags),
      device_(std::move(device)),
      device_context_(std::move(device_context)),
      is_warp_(is_warp) {}

void ContextD3D11::Setup(
    const std::vector<std::shared_ptr<fml::Mapping>>& shader_libraries) {
  feature_level_ = device_->GetFeatureLevel();
  device_description_ = DescribeAdapter(device_.Get(), is_warp_);

  // Route debug layer messages to the log, if the debug layer is enabled.
  if (SUCCEEDED(device_.As(&info_queue_)) && info_queue_) {
    D3D11_MESSAGE_SEVERITY denied_severities[] = {
        D3D11_MESSAGE_SEVERITY_INFO,
        D3D11_MESSAGE_SEVERITY_MESSAGE,
    };
    D3D11_INFO_QUEUE_FILTER filter = {};
    filter.DenyList.NumSeverities =
        static_cast<UINT>(std::size(denied_severities));
    filter.DenyList.pSeverityList = denied_severities;
    info_queue_->PushStorageFilter(&filter);
    FML_LOG(INFO) << "D3D11 debug layer enabled.";
  } else {
    info_queue_.Reset();
  }

  FML_LOG(INFO) << "Using " << device_description_ << ", feature level 0x"
                << std::hex << static_cast<int>(feature_level_);

  // Shader library.
  {
    auto library = std::make_shared<ShaderLibraryD3D11>(shader_libraries);
    if (!library->IsValid()) {
      VALIDATION_LOG << "Could not create a valid D3D11 shader library.";
      return;
    }
    shader_library_ = std::move(library);
  }

  // Pipeline library.
  pipeline_library_ = std::make_shared<PipelineLibraryD3D11>(
      std::weak_ptr<ContextD3D11>(weak_from_this()));

  // Allocator.
  resource_allocator_ = std::make_shared<AllocatorD3D11>(
      std::weak_ptr<ContextD3D11>(weak_from_this()), device_);

  // Sampler library.
  sampler_library_ = std::make_shared<SamplerLibraryD3D11>(device_);

  // Capabilities.
  capabilities_ =
      CapabilitiesBuilder()
          .SetSupportsOffscreenMSAA(false)
          .SetSupportsSSBO(false)
          .SetSupportsTextureToTextureBlits(true)
          .SetSupportsFramebufferFetch(false)
          .SetSupportsCompute(false)
          .SetSupportsComputeSubgroups(false)
          .SetSupportsReadFromResolve(false)
          .SetDefaultColorFormat(PixelFormat::kR8G8B8A8UNormInt)
          .SetDefaultStencilFormat(PixelFormat::kD24UnormS8Uint)
          .SetDefaultDepthStencilFormat(PixelFormat::kD24UnormS8Uint)
          .SetSupportsDecalSamplerAddressMode(true)
          .SetSupportsDeviceTransientTextures(false)
          .SetSupportsExtendedRangeFormats(false)
          .SetSupportsTextureCompression(CompressedTextureFamily::kBC, true)
          .SetDefaultGlyphAtlasFormat(PixelFormat::kA8UNormInt)
          .SetSupportsTriangleFan(false)
          .SetMaximumRenderPassAttachmentSize(
              ISize{D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION,
                    D3D11_REQ_TEXTURE2D_U_OR_V_DIMENSION})
          .SetMaxSamplerAnisotropy(D3D11_REQ_MAXANISOTROPY)
          .SetMinimumUniformAlignment(256u)
          .SetNeedsPartitionedHostBuffer(false)
          .Build();

  command_queue_ = std::make_shared<CommandQueue>();
  is_valid_ = true;
}

ContextD3D11::~ContextD3D11() {
  FlushDebugMessages();
}

// |Context|
Context::BackendType ContextD3D11::GetBackendType() const {
  return Context::BackendType::kD3D11;
}

// |Context|
std::string ContextD3D11::DescribeGpuModel() const {
  return device_description_;
}

// |Context|
bool ContextD3D11::IsValid() const {
  return is_valid_;
}

// |Context|
const std::shared_ptr<const Capabilities>& ContextD3D11::GetCapabilities()
    const {
  return capabilities_;
}

// |Context|
std::shared_ptr<Allocator> ContextD3D11::GetResourceAllocator() const {
  return resource_allocator_;
}

// |Context|
std::shared_ptr<ShaderLibrary> ContextD3D11::GetShaderLibrary() const {
  return shader_library_;
}

// |Context|
std::shared_ptr<SamplerLibrary> ContextD3D11::GetSamplerLibrary() const {
  return sampler_library_;
}

// |Context|
std::shared_ptr<PipelineLibrary> ContextD3D11::GetPipelineLibrary() const {
  return pipeline_library_;
}

// |Context|
std::shared_ptr<CommandBuffer> ContextD3D11::CreateCommandBuffer() const {
  if (!IsValid()) {
    return nullptr;
  }
  return std::shared_ptr<CommandBufferD3D11>(
      new CommandBufferD3D11(weak_from_this()));
}

// |Context|
std::shared_ptr<CommandQueue> ContextD3D11::GetCommandQueue() const {
  return command_queue_;
}

// |Context|
void ContextD3D11::Shutdown() {
  if (!device_context_) {
    return;
  }
  std::scoped_lock lock(device_context_mutex_);
  device_context_->ClearState();
  device_context_->Flush();
}

// |Context|
RuntimeStageBackend ContextD3D11::GetRuntimeStageBackend() const {
  // TODO(d3d11): There is no D3D11 runtime stage backend yet. Runtime effects
  // are not supported.
  return RuntimeStageBackend::kVulkan;
}

// |Context|
bool ContextD3D11::FinishQueue() {
  if (!IsValid()) {
    return false;
  }
  D3D11_QUERY_DESC query_desc = {};
  query_desc.Query = D3D11_QUERY_EVENT;
  ComPtr<ID3D11Query> query;
  if (FAILED(device_->CreateQuery(&query_desc, query.GetAddressOf()))) {
    return false;
  }
  {
    std::scoped_lock lock(device_context_mutex_);
    device_context_->End(query.Get());
    device_context_->Flush();
  }
  while (true) {
    HRESULT hr = S_FALSE;
    {
      std::scoped_lock lock(device_context_mutex_);
      hr = device_context_->GetData(query.Get(), nullptr, 0, 0);
    }
    if (hr == S_OK) {
      return true;
    }
    if (FAILED(hr)) {
      return false;
    }
    std::this_thread::yield();
  }
}

ID3D11Device* ContextD3D11::GetDevice() const {
  return device_.Get();
}

ID3D11DeviceContext* ContextD3D11::GetDeviceContext() const {
  return device_context_.Get();
}

std::recursive_mutex& ContextD3D11::GetDeviceContextMutex() const {
  return device_context_mutex_;
}

D3D_FEATURE_LEVEL ContextD3D11::GetFeatureLevel() const {
  return feature_level_;
}

bool ContextD3D11::IsWARP() const {
  return is_warp_;
}

void ContextD3D11::FlushDebugMessages() const {
  if (!info_queue_) {
    return;
  }
  std::scoped_lock lock(device_context_mutex_);
  const UINT64 count = info_queue_->GetNumStoredMessages();
  std::vector<uint8_t> storage;
  for (UINT64 i = 0; i < count; i++) {
    SIZE_T length = 0;
    if (FAILED(info_queue_->GetMessage(i, nullptr, &length)) || length == 0) {
      continue;
    }
    storage.resize(length);
    auto* message = reinterpret_cast<D3D11_MESSAGE*>(storage.data());
    if (FAILED(info_queue_->GetMessage(i, message, &length))) {
      continue;
    }
    switch (message->Severity) {
      case D3D11_MESSAGE_SEVERITY_CORRUPTION:
      case D3D11_MESSAGE_SEVERITY_ERROR:
        FML_LOG(ERROR) << "[D3D11 " << SeverityToString(message->Severity)
                       << " #" << static_cast<int>(message->ID) << "] "
                       << std::string_view(
                              message->pDescription,
                              message->DescriptionByteLength > 0
                                  ? message->DescriptionByteLength - 1
                                  : 0);
        break;
      case D3D11_MESSAGE_SEVERITY_WARNING:
      case D3D11_MESSAGE_SEVERITY_INFO:
      case D3D11_MESSAGE_SEVERITY_MESSAGE:
        FML_LOG(WARNING) << "[D3D11 " << SeverityToString(message->Severity)
                         << " #" << static_cast<int>(message->ID) << "] "
                         << std::string_view(
                                message->pDescription,
                                message->DescriptionByteLength > 0
                                    ? message->DescriptionByteLength - 1
                                    : 0);
        break;
    }
  }
  info_queue_->ClearStoredMessages();
}

namespace {

constexpr char kBlitShaderSource[] = R"(
struct VSOut {
  float4 position : SV_Position;
  float2 uv : TEXCOORD0;
};

VSOut VSMain(uint id : SV_VertexID) {
  VSOut result;
  float2 uv = float2((id << 1) & 2, id & 2);
  result.uv = uv;
  result.position = float4(uv * float2(2.0, -2.0) + float2(-1.0, 1.0), 0.0, 1.0);
  return result;
}

Texture2D source_texture : register(t0);
SamplerState source_sampler : register(s0);

float4 PSMain(VSOut input) : SV_Target {
  return source_texture.Sample(source_sampler, input.uv);
}
)";

ComPtr<ID3DBlob> CompileBlitShader(const char* entry_point,
                                   const char* target) {
  ComPtr<ID3DBlob> code;
  ComPtr<ID3DBlob> errors;
  HRESULT hr = D3DCompile(kBlitShaderSource, sizeof(kBlitShaderSource) - 1,
                          "impeller_d3d11_blit", nullptr, nullptr, entry_point,
                          target, D3DCOMPILE_OPTIMIZATION_LEVEL3, 0,
                          code.GetAddressOf(), errors.GetAddressOf());
  if (FAILED(hr)) {
    VALIDATION_LOG << "Could not compile the D3D11 blit shader " << entry_point
                   << ": "
                   << (errors ? static_cast<const char*>(
                                    errors->GetBufferPointer())
                              : "unknown error");
    return nullptr;
  }
  return code;
}

}  // namespace

const ContextD3D11::BlitShaders* ContextD3D11::GetBlitShaders() const {
  std::scoped_lock lock(blit_shaders_mutex_);
  if (blit_shaders_ || blit_shaders_failed_) {
    return blit_shaders_.get();
  }
  blit_shaders_failed_ = true;

  auto vs_code = CompileBlitShader("VSMain", "vs_5_0");
  auto ps_code = CompileBlitShader("PSMain", "ps_5_0");
  if (!vs_code || !ps_code) {
    return nullptr;
  }
  auto shaders = std::make_unique<BlitShaders>();
  if (FAILED(device_->CreateVertexShader(
          vs_code->GetBufferPointer(), vs_code->GetBufferSize(), nullptr,
          shaders->vertex_shader.GetAddressOf())) ||
      FAILED(device_->CreatePixelShader(
          ps_code->GetBufferPointer(), ps_code->GetBufferSize(), nullptr,
          shaders->pixel_shader.GetAddressOf()))) {
    VALIDATION_LOG << "Could not create the D3D11 blit shaders.";
    return nullptr;
  }

  D3D11_SAMPLER_DESC sampler_desc = {};
  sampler_desc.Filter = D3D11_FILTER_MIN_MAG_MIP_LINEAR;
  sampler_desc.AddressU = D3D11_TEXTURE_ADDRESS_CLAMP;
  sampler_desc.AddressV = D3D11_TEXTURE_ADDRESS_CLAMP;
  sampler_desc.AddressW = D3D11_TEXTURE_ADDRESS_CLAMP;
  sampler_desc.MaxAnisotropy = 1;
  sampler_desc.ComparisonFunc = D3D11_COMPARISON_NEVER;
  sampler_desc.MinLOD = 0.0f;
  sampler_desc.MaxLOD = D3D11_FLOAT32_MAX;
  if (FAILED(device_->CreateSamplerState(
          &sampler_desc, shaders->linear_sampler.GetAddressOf()))) {
    VALIDATION_LOG << "Could not create the D3D11 blit sampler.";
    return nullptr;
  }
  SetD3D11DebugName(shaders->vertex_shader.Get(), "Blit VS");
  SetD3D11DebugName(shaders->pixel_shader.Get(), "Blit PS");
  SetD3D11DebugName(shaders->linear_sampler.Get(), "Blit Sampler");

  blit_shaders_ = std::move(shaders);
  blit_shaders_failed_ = false;
  return blit_shaders_.get();
}

}  // namespace impeller
