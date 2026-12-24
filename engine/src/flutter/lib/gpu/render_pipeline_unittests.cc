// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/gpu/render_pipeline.h"

#include <chrono>
#include <future>
#include <set>
#include <string>
#include <vector>

#include "gmock/gmock.h"
#include "gtest/gtest.h"

#include "flutter/lib/gpu/context.h"
#include "flutter/lib/gpu/formats.h"
#include "flutter/lib/gpu/shader.h"
#include "impeller/base/validation.h"
#include "impeller/renderer/shader_library.h"
#include "impeller/renderer/testing/mocks.h"

namespace flutter::gpu {
namespace {

fml::RefPtr<Shader> MakeShader(impeller::ShaderStage stage) {
  return Shader::Make("library", "Entrypoint", stage,
                      /*code_mapping=*/nullptr, /*inputs=*/{}, /*layouts=*/{},
                      /*uniform_structs=*/{}, /*uniform_textures=*/{},
                      /*descriptor_set_layouts=*/{});
}

// Pairing shaders of the wrong stages previously constructed a pipeline that
// only failed at first draw, deep inside backend pipeline compilation; the
// stages must be rejected with an error at creation instead.
TEST(FlutterGpuRenderPipelineTest, ValidatesShaderStages) {
  auto vertex = MakeShader(impeller::ShaderStage::kVertex);
  auto fragment = MakeShader(impeller::ShaderStage::kFragment);

  EXPECT_EQ(ValidateRenderPipelineShaderStages(*vertex, *fragment), nullptr);

  const char* swapped = ValidateRenderPipelineShaderStages(*fragment, *vertex);
  ASSERT_NE(swapped, nullptr);
  EXPECT_NE(std::string(swapped).find("vertex"), std::string::npos);

  const char* two_vertex = ValidateRenderPipelineShaderStages(*vertex, *vertex);
  ASSERT_NE(two_vertex, nullptr);
  EXPECT_NE(std::string(two_vertex).find("fragment"), std::string::npos);
}

// Registers immediately, with a result the test picks.
class FakeShaderLibrary : public impeller::ShaderLibrary {
 public:
  bool IsValid() const override { return true; }

  std::shared_ptr<const impeller::ShaderFunction> GetFunction(
      std::string_view name,
      impeller::ShaderStage stage) override {
    return nullptr;
  }

  void RegisterFunction(std::string name,
                        impeller::ShaderStage stage,
                        std::shared_ptr<fml::Mapping> code,
                        RegistrationCallback callback) override {
    registrations++;
    if (defer) {
      deferred.push_back(std::move(callback));
      return;
    }
    callback(succeed);
  }

  void UnregisterFunction(std::string name,
                          impeller::ShaderStage stage) override {}

  void RunDeferred() {
    for (auto& callback : deferred) {
      callback(succeed);
    }
    deferred.clear();
  }

  int registrations = 0;
  bool succeed = true;
  bool defer = false;
  std::vector<RegistrationCallback> deferred;
};

// Registration is scheduled, not waited on, so a shader registers once per
// version of its code, plus a retry after a failed registration. Without a
// raster task runner (as here) it runs inline.
TEST(FlutterGpuRenderPipelineTest, ScheduleRegistrationOncePerVersion) {
  auto library = std::make_shared<FakeShaderLibrary>();
  auto impeller_context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  ON_CALL(*impeller_context, GetShaderLibrary)
      .WillByDefault(::testing::Return(library));
  auto context = fml::MakeRefCounted<Context>(impeller_context);
  auto shader = MakeShader(impeller::ShaderStage::kVertex);

  EXPECT_TRUE(shader->IsDirty());
  shader->ScheduleRegistration(*context);
  EXPECT_FALSE(shader->IsDirty());
  EXPECT_TRUE(shader->GetRegistration().get());
  shader->ScheduleRegistration(*context);
  EXPECT_EQ(library->registrations, 1);

  // A reload makes the shader dirty again.
  shader->ResetFrom(*MakeShader(impeller::ShaderStage::kVertex));
  shader->ScheduleRegistration(*context);
  EXPECT_EQ(library->registrations, 2);

  // A failed registration is retried by the next pipeline.
  library->succeed = false;
  shader->ResetFrom(*MakeShader(impeller::ShaderStage::kVertex));
  shader->ScheduleRegistration(*context);
  EXPECT_FALSE(shader->GetRegistration().get());
  library->succeed = true;
  shader->ScheduleRegistration(*context);
  EXPECT_EQ(library->registrations, 4);
  EXPECT_TRUE(shader->GetRegistration().get());
}

// Resolving a pipeline waits on its shaders' registrations, so a failed one
// fails the bind instead of reading a library slot that was never filled.
TEST(FlutterGpuRenderPipelineTest, BindFailsWhenRegistrationFailed) {
  auto library = std::make_shared<FakeShaderLibrary>();
  library->succeed = false;
  auto impeller_context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  ON_CALL(*impeller_context, GetShaderLibrary)
      .WillByDefault(::testing::Return(library));
  auto context = fml::MakeRefCounted<Context>(impeller_context);
  auto vertex = MakeShader(impeller::ShaderStage::kVertex);
  auto fragment = MakeShader(impeller::ShaderStage::kFragment);
  vertex->ScheduleRegistration(*context);
  fragment->ScheduleRegistration(*context);
  auto pipeline = fml::MakeRefCounted<RenderPipeline>(
      vertex, fragment, vertex->CreateVertexDescriptor());

  impeller::PipelineDescriptor desc;
  impeller::ScopedValidationDisable disable_validation;
  EXPECT_FALSE(pipeline->GetCore()->BindToPipelineDescriptor(*library, desc));
}

// A reload can schedule a registration after a replay that uses an existing
// pipeline was queued, behind it on the same thread. Resolving that pipeline
// must not wait on the newer registration, or the replay thread deadlocks.
TEST(FlutterGpuRenderPipelineTest, BindIgnoresRegistrationsAfterCreation) {
  auto library = std::make_shared<FakeShaderLibrary>();
  auto impeller_context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  ON_CALL(*impeller_context, GetShaderLibrary)
      .WillByDefault(::testing::Return(library));
  auto context = fml::MakeRefCounted<Context>(impeller_context);
  auto vertex = MakeShader(impeller::ShaderStage::kVertex);
  auto fragment = MakeShader(impeller::ShaderStage::kFragment);
  vertex->ScheduleRegistration(*context);
  fragment->ScheduleRegistration(*context);
  auto pipeline = fml::MakeRefCounted<RenderPipeline>(
      vertex, fragment, vertex->CreateVertexDescriptor());

  library->defer = true;
  vertex->ResetFrom(*MakeShader(impeller::ShaderStage::kVertex));
  vertex->ScheduleRegistration(*context);
  ASSERT_EQ(library->deferred.size(), 1u);

  impeller::ScopedValidationDisable disable_validation;
  auto bind = std::async(std::launch::async, [&pipeline, &library]() {
    impeller::PipelineDescriptor desc;
    return pipeline->GetCore()->BindToPipelineDescriptor(*library, desc);
  });
  EXPECT_EQ(bind.wait_for(std::chrono::seconds(5)), std::future_status::ready);
  library->RunDeferred();
  bind.wait();
}

// The Dart `VertexFormat` enum crosses as its index, so the values it shipped
// with must keep theirs.
static_assert(static_cast<int>(FlutterGPUVertexFormat::kFloat32) == 0);
static_assert(static_cast<int>(FlutterGPUVertexFormat::kFloat32x4) == 3);
static_assert(static_cast<int>(FlutterGPUVertexFormat::kUInt32) == 4);
static_assert(static_cast<int>(FlutterGPUVertexFormat::kSInt32) == 8);
static_assert(static_cast<int>(FlutterGPUVertexFormat::kSInt32x4) == 11);

TEST(FlutterGpuVertexFormatTest, EveryFormatMapsToADistinctHalFormat) {
  std::set<impeller::VertexAttributeFormat> formats;
  std::set<std::string> names;
  for (int i = 0; i < kFlutterGPUVertexFormatCount; i++) {
    const std::optional<FlutterGPUVertexFormatInfo> info =
        GetVertexFormatInfo(i);
    ASSERT_TRUE(info.has_value()) << i;
    EXPECT_NE(info->format, impeller::VertexAttributeFormat::kInvalid) << i;
    EXPECT_GT(info->bytes_per_element, 0u) << i;
    EXPECT_TRUE(formats.insert(info->format).second) << info->name;
    EXPECT_TRUE(names.insert(info->name).second) << info->name;
    EXPECT_EQ(ToImpellerVertexAttributeFormat(i), info->format);
  }
}

TEST(FlutterGpuVertexFormatTest, MapsNarrowAndPackedFormats) {
  using Format = impeller::VertexAttributeFormat;
  struct Expected {
    FlutterGPUVertexFormat value;
    Format format;
    size_t bytes_per_element;
    std::string name;
  };
  const Expected expected[] = {
      {FlutterGPUVertexFormat::kFloat32x3, Format::kFloat32x3, 12, "float32x3"},
      {FlutterGPUVertexFormat::kUInt32x2, Format::kUInt32x2, 8, "uint32x2"},
      {FlutterGPUVertexFormat::kFloat16x2, Format::kFloat16x2, 4, "float16x2"},
      {FlutterGPUVertexFormat::kUInt8x4, Format::kUInt8x4, 4, "uint8x4"},
      {FlutterGPUVertexFormat::kSInt8x3, Format::kSInt8x3, 3, "sint8x3"},
      {FlutterGPUVertexFormat::kUNorm8, Format::kUNorm8, 1, "unorm8"},
      {FlutterGPUVertexFormat::kSNorm8x2, Format::kSNorm8x2, 2, "snorm8x2"},
      {FlutterGPUVertexFormat::kUNorm8x4BGRA, Format::kUNorm8x4BGRA, 4,
       "unorm8x4Bgra"},
      {FlutterGPUVertexFormat::kUInt16x4, Format::kUInt16x4, 8, "uint16x4"},
      {FlutterGPUVertexFormat::kSInt16x2, Format::kSInt16x2, 4, "sint16x2"},
      {FlutterGPUVertexFormat::kSInt16x4, Format::kSInt16x4, 8, "sint16x4"},
      {FlutterGPUVertexFormat::kUNorm16x3, Format::kUNorm16x3, 6, "unorm16x3"},
      {FlutterGPUVertexFormat::kSNorm16x4, Format::kSNorm16x4, 8, "snorm16x4"},
      {FlutterGPUVertexFormat::kUNormR10G10B10A2, Format::kUNormR10G10B10A2, 4,
       "unorm10_10_10_2"},
  };
  for (const Expected& e : expected) {
    const FlutterGPUVertexFormatInfo info = GetVertexFormatInfo(e.value);
    EXPECT_EQ(info.format, e.format) << e.name;
    EXPECT_EQ(info.bytes_per_element, e.bytes_per_element) << e.name;
    EXPECT_EQ(info.name, e.name);
  }
}

TEST(FlutterGpuVertexFormatTest, RejectsIndicesOutsideTheEnum) {
  EXPECT_FALSE(GetVertexFormatInfo(-1).has_value());
  EXPECT_FALSE(GetVertexFormatInfo(kFlutterGPUVertexFormatCount).has_value());
  EXPECT_EQ(ToImpellerVertexAttributeFormat(-1),
            impeller::VertexAttributeFormat::kInvalid);
  EXPECT_EQ(ToImpellerVertexAttributeFormat(kFlutterGPUVertexFormatCount),
            impeller::VertexAttributeFormat::kInvalid);
}

// The query is the device's answer for the format the Dart index names.
TEST(FlutterGpuVertexFormatTest, ContextReportsTheCapability) {
  auto capabilities = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockCapabilities>>();
  ON_CALL(*capabilities, SupportsVertexFormat)
      .WillByDefault([](impeller::VertexAttributeFormat format) {
        return format == impeller::VertexAttributeFormat::kSInt16x2;
      });
  const std::shared_ptr<const impeller::Capabilities> const_capabilities =
      capabilities;
  auto impeller_context = std::make_shared<
      ::testing::NiceMock<impeller::testing::MockImpellerContext>>();
  ON_CALL(*impeller_context, GetCapabilities)
      .WillByDefault(::testing::ReturnRef(const_capabilities));
  auto context = fml::MakeRefCounted<Context>(impeller_context);

  EXPECT_TRUE(InternalFlutterGpu_Context_SupportsVertexFormat(
      context.get(), static_cast<int>(FlutterGPUVertexFormat::kSInt16x2)));
  EXPECT_FALSE(InternalFlutterGpu_Context_SupportsVertexFormat(
      context.get(), static_cast<int>(FlutterGPUVertexFormat::kSInt16x4)));
  EXPECT_FALSE(
      InternalFlutterGpu_Context_SupportsVertexFormat(context.get(), -1));
  EXPECT_FALSE(InternalFlutterGpu_Context_SupportsVertexFormat(
      context.get(), kFlutterGPUVertexFormatCount));
}

impeller::ShaderStageIOSlot MakeInput(const char* name,
                                      size_t location,
                                      impeller::ShaderType type,
                                      size_t vec_size) {
  return impeller::ShaderStageIOSlot{
      .name = name,
      .location = location,
      .set = 0,
      .binding = 0,
      .type = type,
      .bit_width = 32,
      .vec_size = vec_size,
      .columns = 1,
      .offset = 0,
      .relaxed_precision = false,
  };
}

// Declares `vec4 color`, `ivec2 cell`, and `uvec4 flags`.
fml::RefPtr<Shader> MakeVertexShaderWithInputs() {
  return Shader::Make(
      "library", "Entrypoint", impeller::ShaderStage::kVertex,
      /*code_mapping=*/nullptr,
      /*inputs=*/
      {
          MakeInput("color", 0, impeller::ShaderType::kFloat, 4),
          MakeInput("cell", 1, impeller::ShaderType::kSignedInt, 2),
          MakeInput("flags", 2, impeller::ShaderType::kUnsignedInt, 4),
      },
      /*layouts=*/{}, /*uniform_structs=*/{}, /*uniform_textures=*/{},
      /*descriptor_set_layouts=*/{});
}

// Builds a layout of one buffer holding one attribute at offset 0.
absl::StatusOr<std::shared_ptr<impeller::VertexDescriptor>> BuildOneAttribute(
    const impeller::Capabilities& capabilities,
    const std::string& name,
    FlutterGPUVertexFormat format,
    int32_t stride) {
  const int32_t buffer_layouts[] = {stride, 1, 0};
  const int32_t attributes[] = {0, static_cast<int32_t>(format),
                                static_cast<int32_t>(name.size())};
  return BuildCustomVertexDescriptor(*MakeVertexShaderWithInputs(),
                                     capabilities, buffer_layouts, attributes,
                                     name);
}

class FlutterGpuVertexLayoutTest : public ::testing::Test {
 protected:
  void SetUp() override {
    ON_CALL(capabilities_, SupportsVertexFormat)
        .WillByDefault([this](impeller::VertexAttributeFormat format) {
          return !unsupported_.contains(format);
        });
  }

  ::testing::NiceMock<impeller::testing::MockCapabilities> capabilities_;
  std::set<impeller::VertexAttributeFormat> unsupported_;
};

TEST_F(FlutterGpuVertexLayoutTest, CarriesTheSuppliedFormat) {
  auto built = BuildOneAttribute(capabilities_, "cell",
                                 FlutterGPUVertexFormat::kSInt16x2, 4);
  ASSERT_TRUE(built.ok()) << built.status().message();
  const auto& inputs = (*built)->GetStageInputs();
  ASSERT_EQ(inputs.size(), 1u);
  EXPECT_EQ(inputs[0].location, 1u);
  EXPECT_EQ(inputs[0].GetVertexAttributeFormat(),
            impeller::VertexAttributeFormat::kSInt16x2);
}

// A normalized format feeds a float input, and the component counts need not
// match. The buffer is read as described, not as the input is declared.
TEST_F(FlutterGpuVertexLayoutTest, NormalizedFormatsFeedFloatInputs) {
  auto built = BuildOneAttribute(capabilities_, "color",
                                 FlutterGPUVertexFormat::kUNorm8x2, 4);
  ASSERT_TRUE(built.ok()) << built.status().message();
  EXPECT_EQ((*built)->GetStageInputs()[0].GetVertexAttributeFormat(),
            impeller::VertexAttributeFormat::kUNorm8x2);

  built = BuildOneAttribute(capabilities_, "color",
                            FlutterGPUVertexFormat::kUNormR10G10B10A2, 4);
  ASSERT_TRUE(built.ok()) << built.status().message();
  EXPECT_EQ((*built)->GetStageInputs()[0].GetVertexAttributeFormat(),
            impeller::VertexAttributeFormat::kUNormR10G10B10A2);
}

TEST_F(FlutterGpuVertexLayoutTest, RejectsAFormatOfAnotherScalarClass) {
  struct Case {
    const char* name;
    FlutterGPUVertexFormat format;
  };
  const Case cases[] = {
      {"color", FlutterGPUVertexFormat::kSInt16x4},
      {"color", FlutterGPUVertexFormat::kUInt8x4},
      {"cell", FlutterGPUVertexFormat::kUInt16x2},
      {"cell", FlutterGPUVertexFormat::kSNorm16x2},
      {"cell", FlutterGPUVertexFormat::kFloat16x2},
      {"flags", FlutterGPUVertexFormat::kSInt8x4},
      {"flags", FlutterGPUVertexFormat::kUNorm8x4},
  };
  for (const Case& c : cases) {
    auto built = BuildOneAttribute(capabilities_, c.name, c.format, 16);
    const std::string name = GetVertexFormatInfo(c.format).name;
    ASSERT_FALSE(built.ok()) << name;
    EXPECT_THAT(std::string(built.status().message()),
                ::testing::AllOf(
                    ::testing::HasSubstr("VertexFormat." + name),
                    ::testing::HasSubstr("does not match the vertex shader's "
                                         "declared input type")));
  }
}

TEST_F(FlutterGpuVertexLayoutTest, RejectsAFormatTheDeviceLacks) {
  unsupported_ = {impeller::VertexAttributeFormat::kUInt8x4};

  auto built = BuildOneAttribute(capabilities_, "flags",
                                 FlutterGPUVertexFormat::kUInt8x4, 4);
  ASSERT_FALSE(built.ok());
  EXPECT_THAT(std::string(built.status().message()),
              ::testing::AllOf(
                  ::testing::HasSubstr("'flags'"),
                  ::testing::HasSubstr("VertexFormat.uint8x4"),
                  ::testing::HasSubstr("GpuContext.supportsVertexFormat")));

  // Other formats on the same input are unaffected.
  built = BuildOneAttribute(capabilities_, "flags",
                            FlutterGPUVertexFormat::kUInt16x4, 8);
  EXPECT_TRUE(built.ok()) << built.status().message();
}

// Without a Dart layout the pipeline reads what the shader declares, here 32
// bit integers for `cell` and `flags`.
TEST_F(FlutterGpuVertexLayoutTest, DefaultLayoutRejectsAFormatTheDeviceLacks) {
  auto shader = MakeVertexShaderWithInputs();
  EXPECT_TRUE(ValidateDefaultVertexLayout(*shader, capabilities_).ok());

  unsupported_ = {impeller::VertexAttributeFormat::kUInt32x4};
  const absl::Status status =
      ValidateDefaultVertexLayout(*shader, capabilities_);
  ASSERT_FALSE(status.ok());
  EXPECT_THAT(std::string(status.message()),
              ::testing::AllOf(
                  ::testing::HasSubstr("'flags'"),
                  ::testing::HasSubstr("VertexFormat.uint32x4"),
                  ::testing::HasSubstr("GpuContext.supportsVertexFormat")));
}

// The stride check names the format and its size, which is how the Dart side
// tests that its enum order matches this one.
TEST_F(FlutterGpuVertexLayoutTest, StrideOverrunNamesTheFormat) {
  auto built = BuildOneAttribute(capabilities_, "cell",
                                 FlutterGPUVertexFormat::kSInt16x4, 4);
  ASSERT_FALSE(built.ok());
  EXPECT_THAT(std::string(built.status().message()),
              ::testing::HasSubstr("(VertexFormat.sint16x4, offset 0 + 8 "
                                   "bytes) overruns stride of 4"));
}

}  // namespace
}  // namespace flutter::gpu
