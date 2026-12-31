// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/lib/ui/painting/image_generator_registry.h"

#include "flutter/fml/mapping.h"
#include "flutter/shell/common/shell_test.h"
#include "flutter/testing/testing.h"

#include "third_party/skia/include/codec/SkCodecAnimation.h"

namespace flutter {
namespace testing {

static sk_sp<SkData> LoadValidImageFixture() {
  auto fixture_mapping = OpenFixtureAsMapping("DashInNooglerHat.jpg");

  // Remap to sk_sp<SkData>.
  SkData::ReleaseProc on_release = [](const void* ptr, void* context) -> void {
    delete reinterpret_cast<fml::FileMapping*>(context);
  };
  auto data = SkData::MakeWithProc(fixture_mapping->GetMapping(),
                                   fixture_mapping->GetSize(), on_release,
                                   fixture_mapping.get());

  if (data) {
    fixture_mapping.release();
  }

  return data;
}

TEST_F(ShellTest, CreateCompatibleReturnsBuiltinImageGeneratorForValidImage) {
  auto data = LoadValidImageFixture();

  // Fetch the generator and query for basic info
  ImageGeneratorRegistry registry;
  auto result = registry.CreateCompatibleGenerator(data);
  auto info = result->GetInfo();
  ASSERT_EQ(info.width(), 3024);
  ASSERT_EQ(info.height(), 4032);
}

TEST_F(ShellTest, CreateCompatibleReturnsNullptrForInvalidImage) {
  ImageGeneratorRegistry registry;
  auto result = registry.CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_EQ(result, nullptr);
}

class FakeImageGenerator : public ImageGenerator {
 public:
  explicit FakeImageGenerator(int identifiableFakeWidth)
      : info_(SkImageInfo::Make(identifiableFakeWidth,
                                identifiableFakeWidth,
                                SkColorType::kRGBA_8888_SkColorType,
                                SkAlphaType::kOpaque_SkAlphaType)) {};
  ~FakeImageGenerator() = default;
  const SkImageInfo& GetInfo() { return info_; }

  unsigned int GetFrameCount() const { return 1; }

  unsigned int GetPlayCount() const { return 1; }

  const ImageGenerator::FrameInfo GetFrameInfo(unsigned int frame_index) {
    return {std::nullopt, 0, SkCodecAnimation::DisposalMethod::kKeep};
  }

  SkISize GetScaledDimensions(float scale) {
    return SkISize::Make(info_.width(), info_.height());
  }

  bool GetPixels(const SkImageInfo& info,
                 void* pixels,
                 size_t row_bytes,
                 unsigned int frame_index,
                 std::optional<unsigned int> prior_frame) {
    return false;
  };

 private:
  SkImageInfo info_;
};

TEST_F(ShellTest, PositivePriorityTakesPrecedentOverDefaultGenerators) {
  ImageGeneratorRegistry registry;

  const int fake_width = 1337;
  registry.AddFactory(
      [fake_width](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(fake_width);
      },
      1);

  // Fetch the generator and query for basic info.
  auto result = registry.CreateCompatibleGenerator(LoadValidImageFixture());
  ASSERT_EQ(result->GetInfo().width(), fake_width);
}

TEST_F(ShellTest, DefaultGeneratorsTakePrecedentOverNegativePriority) {
  ImageGeneratorRegistry registry;

  registry.AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(1337);
      },
      -1);

  // Fetch the generator and query for basic info.
  auto result = registry.CreateCompatibleGenerator(LoadValidImageFixture());
  // If the real width of the image pops out, then the default generator was
  // returned rather than the fake one.
  ASSERT_EQ(result->GetInfo().width(), 3024);
}

TEST_F(ShellTest, DefaultGeneratorsTakePrecedentOverZeroPriority) {
  ImageGeneratorRegistry registry;

  registry.AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(1337);
      },
      0);

  // Fetch the generator and query for basic info.
  auto result = registry.CreateCompatibleGenerator(LoadValidImageFixture());
  // If the real width of the image pops out, then the default generator was
  // returned rather than the fake one.
  ASSERT_EQ(result->GetInfo().width(), 3024);
}

TEST_F(ShellTest, ImageGeneratorsWithSamePriorityCascadeChronologically) {
  ImageGeneratorRegistry registry;

  // Add 2 factories with the same high priority.
  registry.AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(1337);
      },
      5);
  registry.AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(7777);
      },
      5);

  // Feed empty data so that Skia's image generators will reject it, but ours
  // won't.
  auto result = registry.CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_EQ(result->GetInfo().width(), 1337);
}

TEST_F(
    ShellTest,
    ImageGeneratorRegistryCloneCopiesRegisteredFactoriesAndPreservesOrdering) {
  ImageGeneratorRegistry registry;

  // Negative priority fallback (similar to Android's platform decoder).
  registry.AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(100);
      },
      -1);

  // Two factories at the same positive priority matching 2-byte payloads.
  registry.AddFactory(
      [](const sk_sp<SkData>& buffer) -> std::shared_ptr<ImageGenerator> {
        if (buffer && buffer->size() == 2) {
          return std::make_unique<FakeImageGenerator>(200);
        }
        return nullptr;
      },
      5);
  registry.AddFactory(
      [](const sk_sp<SkData>& buffer) -> std::shared_ptr<ImageGenerator> {
        if (buffer && buffer->size() == 2) {
          return std::make_unique<FakeImageGenerator>(300);
        }
        return nullptr;
      },
      5);

  auto cloned = registry.Clone();
  ASSERT_NE(cloned, nullptr);

  // Built-in codecs still take precedence over the negative-priority fallback.
  auto valid_result =
      cloned->CreateCompatibleGenerator(LoadValidImageFixture());
  ASSERT_NE(valid_result, nullptr);
  ASSERT_EQ(valid_result->GetInfo().width(), 3024);

  // Inherited negative-priority fallback handles payloads built-ins reject.
  auto fallback_result = cloned->CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_NE(fallback_result, nullptr);
  ASSERT_EQ(fallback_result->GetInfo().width(), 100);

  // Inherited positive-priority factories preserve chronological tie-breaking.
  sk_sp<SkData> two_bytes = SkData::MakeWithCopy("ab", 2);
  auto positive_result = cloned->CreateCompatibleGenerator(two_bytes);
  ASSERT_NE(positive_result, nullptr);
  ASSERT_EQ(positive_result->GetInfo().width(), 200);

  // Factories added to the clone at existing priorities must sort after the
  // inherited factories (verifying the registration nonce was preserved).
  cloned->AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(400);
      },
      -1);
  cloned->AddFactory(
      [](const sk_sp<SkData>& buffer) -> std::shared_ptr<ImageGenerator> {
        if (buffer && buffer->size() == 2) {
          return std::make_unique<FakeImageGenerator>(600);
        }
        return nullptr;
      },
      5);

  auto fallback_after_add =
      cloned->CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_NE(fallback_after_add, nullptr);
  ASSERT_EQ(fallback_after_add->GetInfo().width(), 100);

  auto positive_after_add = cloned->CreateCompatibleGenerator(two_bytes);
  ASSERT_NE(positive_after_add, nullptr);
  ASSERT_EQ(positive_after_add->GetInfo().width(), 200);

  // Adding a priority-0 factory to the clone must insert cleanly (not collide
  // with built-ins' nonces), outrank the -1 fallbacks, and still rank after
  // the built-in codecs.
  cloned->AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(500);
      },
      0);
  sk_sp<SkData> three_bytes = SkData::MakeWithCopy("abc", 3);
  auto priority_zero_result = cloned->CreateCompatibleGenerator(three_bytes);
  ASSERT_NE(priority_zero_result, nullptr);
  ASSERT_EQ(priority_zero_result->GetInfo().width(), 500);

  auto builtin_after_priority_zero =
      cloned->CreateCompatibleGenerator(LoadValidImageFixture());
  ASSERT_NE(builtin_after_priority_zero, nullptr);
  ASSERT_EQ(builtin_after_priority_zero->GetInfo().width(), 3024);
}

TEST_F(ShellTest, ImageGeneratorRegistryCloneIsIndependentFromOriginal) {
  auto registry = std::make_unique<ImageGeneratorRegistry>();
  registry->AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(100);
      },
      -1);

  auto cloned = registry->Clone();
  ASSERT_NE(cloned, nullptr);

  auto original_weak = registry->GetWeakPtr();
  auto cloned_weak = cloned->GetWeakPtr();
  ASSERT_TRUE(original_weak);
  ASSERT_TRUE(cloned_weak);
  ASSERT_NE(original_weak.get(), cloned_weak.get());

  // Registering on the clone does not affect the original.
  cloned->AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(999);
      },
      10);
  auto original_result =
      registry->CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_NE(original_result, nullptr);
  ASSERT_EQ(original_result->GetInfo().width(), 100);

  auto cloned_result = cloned->CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_NE(cloned_result, nullptr);
  ASSERT_EQ(cloned_result->GetInfo().width(), 999);

  // Registering on the original does not affect the clone.
  registry->AddFactory(
      [](const sk_sp<SkData>& buffer) {
        return std::make_unique<FakeImageGenerator>(888);
      },
      20);
  auto original_after_add =
      registry->CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_NE(original_after_add, nullptr);
  ASSERT_EQ(original_after_add->GetInfo().width(), 888);

  auto cloned_after_parent_add =
      cloned->CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_NE(cloned_after_parent_add, nullptr);
  ASSERT_EQ(cloned_after_parent_add->GetInfo().width(), 999);

  // Destroying the original invalidates only its weak pointer; the clone
  // continues to work.
  registry.reset();
  ASSERT_FALSE(original_weak);
  ASSERT_TRUE(cloned_weak);
  auto cloned_after_destroy =
      cloned_weak->CreateCompatibleGenerator(SkData::MakeEmpty());
  ASSERT_NE(cloned_after_destroy, nullptr);
  ASSERT_EQ(cloned_after_destroy->GetInfo().width(), 999);
}

TEST_F(ShellTest, ImageGeneratorRegistryCloneInvokesInheritedFactoryOnce) {
  int probe_calls = 0;
  ImageGeneratorRegistry registry;
  registry.AddFactory(
      [&probe_calls](
          const sk_sp<SkData>& buffer) -> std::shared_ptr<ImageGenerator> {
        probe_calls++;
        return nullptr;
      },
      0);

  auto cloned = registry.Clone();
  ASSERT_NE(cloned, nullptr);

  // Built-in Skia codecs (registered before the probe at priority 0) handle
  // valid JPEG data before the probe is reached.
  auto valid_result =
      cloned->CreateCompatibleGenerator(LoadValidImageFixture());
  ASSERT_NE(valid_result, nullptr);
  ASSERT_EQ(valid_result->GetInfo().width(), 3024);
  ASSERT_EQ(probe_calls, 0);

  // On unrecognized data, the inherited probe is invoked exactly once.
  ASSERT_EQ(cloned->CreateCompatibleGenerator(SkData::MakeEmpty()), nullptr);
  ASSERT_EQ(probe_calls, 1);
}

}  // namespace testing
}  // namespace flutter
