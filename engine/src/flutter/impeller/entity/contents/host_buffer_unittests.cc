// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <limits>
#include <utility>
#include <vector>

#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "impeller/base/validation.h"
#include "impeller/core/allocator.h"
#include "impeller/core/device_buffer.h"
#include "impeller/core/host_buffer.h"
#include "impeller/core/idle_waiter.h"
#include "impeller/entity/entity_playground.h"
#include "impeller/renderer/testing/mocks.h"

namespace impeller {
namespace testing {

class MockIdleWaiter : public IdleWaiter {
 public:
  MOCK_METHOD(void, WaitIdle, (), (const, override));
};

using HostBufferTest = EntityPlayground;
INSTANTIATE_PLAYGROUND_SUITE(HostBufferTest);

TEST_P(HostBufferTest, IdleWaiter) {
  auto mock_idle_waiter = std::make_shared<MockIdleWaiter>();
  {
    auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                     mock_idle_waiter, 256);
    EXPECT_CALL(*mock_idle_waiter, WaitIdle());
  }
}

TEST_P(HostBufferTest, CanEmplace) {
  struct Length2 {
    uint8_t pad[2];
  };
  static_assert(sizeof(Length2) == 2u);

  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256);

  for (size_t i = 0; i < 12500; i++) {
    auto view = buffer->Emplace(Length2{});
    ASSERT_TRUE(view);
    ASSERT_EQ(view.GetRange(), Range(i * sizeof(Length2), 2u));
  }
}

TEST_P(HostBufferTest, CanEmplaceWithAlignment) {
  struct Length2 {
    uint8_t pad[2];
  };
  static_assert(sizeof(Length2) == 2);
  struct alignas(16) Align16 {
    uint8_t pad[2];
  };
  static_assert(alignof(Align16) == 16);
  static_assert(sizeof(Align16) == 16);

  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256);
  ASSERT_TRUE(buffer);

  {
    auto view = buffer->Emplace(Length2{});
    ASSERT_TRUE(view);
    ASSERT_EQ(view.GetRange(), Range(0u, 2u));
  }

  {
    auto view = buffer->Emplace(Align16{});
    ASSERT_TRUE(view);
    ASSERT_EQ(view.GetRange().offset, 16u);
    ASSERT_EQ(view.GetRange().length, 16u);
  }
  {
    auto view = buffer->Emplace(Length2{});
    ASSERT_TRUE(view);
    ASSERT_EQ(view.GetRange(), Range(32u, 2u));
  }

  {
    auto view = buffer->Emplace(Align16{});
    ASSERT_TRUE(view);
    ASSERT_EQ(view.GetRange().offset, 48u);
    ASSERT_EQ(view.GetRange().length, 16u);
  }
}

TEST_P(HostBufferTest, HostBufferInitialState) {
  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256);

  EXPECT_EQ(buffer->GetStateForTest().current_buffer, 0u);
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 0u);
  EXPECT_EQ(buffer->GetStateForTest().total_buffer_count, 1u);
}

TEST_P(HostBufferTest, ResetIncrementsFrameCounter) {
  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256);

  EXPECT_EQ(buffer->GetStateForTest().current_frame, 0u);

  buffer->Reset();
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 1u);

  buffer->Reset();
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 2u);

  buffer->Reset();
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 3u);

  buffer->Reset();
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 0u);
}

TEST_P(HostBufferTest,
       EmplacingLargerThanBlockSizeCreatesOneOffBufferCallback) {
  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256);

  // Emplace an amount larger than the block size, to verify that the host
  // buffer does not create a buffer.
  auto buffer_view = buffer->Emplace(1024000 + 10, 0, [](uint8_t* data) {});

  EXPECT_EQ(buffer->GetStateForTest().current_buffer, 0u);
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 0u);
  EXPECT_EQ(buffer->GetStateForTest().total_buffer_count, 1u);
}

TEST_P(HostBufferTest, EmplacingLargerThanBlockSizeCreatesOneOffBuffer) {
  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256);

  // Emplace an amount larger than the block size, to verify that the host
  // buffer does not create a buffer.
  auto buffer_view = buffer->Emplace(nullptr, 1024000 + 10, 0);

  EXPECT_EQ(buffer->GetStateForTest().current_buffer, 0u);
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 0u);
  EXPECT_EQ(buffer->GetStateForTest().total_buffer_count, 1u);
}

TEST_P(HostBufferTest, UnusedBuffersAreDiscardedWhenResetting) {
  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256);

  // Emplace two large allocations to force the allocation of a second buffer.
  auto buffer_view_a = buffer->Emplace(1020000, 0, [](uint8_t* data) {});
  auto buffer_view_b = buffer->Emplace(1020000, 0, [](uint8_t* data) {});

  EXPECT_EQ(buffer->GetStateForTest().current_buffer, 1u);
  EXPECT_EQ(buffer->GetStateForTest().total_buffer_count, 2u);
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 0u);

  // Reset until we get back to this frame.
  for (auto i = 0; i < 4; i++) {
    buffer->Reset();
  }

  EXPECT_EQ(buffer->GetStateForTest().current_buffer, 0u);
  EXPECT_EQ(buffer->GetStateForTest().total_buffer_count, 2u);
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 0u);

  // Now when we reset, the buffer should get dropped.
  // Reset until we get back to this frame.
  for (auto i = 0; i < 4; i++) {
    buffer->Reset();
  }

  EXPECT_EQ(buffer->GetStateForTest().current_buffer, 0u);
  EXPECT_EQ(buffer->GetStateForTest().total_buffer_count, 1u);
  EXPECT_EQ(buffer->GetStateForTest().current_frame, 0u);
}

TEST_P(HostBufferTest, EmplaceWithProcIsAligned) {
  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256);

  BufferView view = buffer->Emplace(std::array<char, 21>());
  EXPECT_EQ(view.GetRange(), Range(0, 21));

  view = buffer->Emplace(64, 16, [](uint8_t*) {});
  EXPECT_EQ(view.GetRange(), Range(32, 64));
}

static constexpr const size_t kMagicFailingAllocation = 1024000 * 2;

class FailingAllocator : public Allocator {
 public:
  explicit FailingAllocator(std::shared_ptr<Allocator> delegate)
      : Allocator(), delegate_(std::move(delegate)) {}

  ~FailingAllocator() = default;

  std::shared_ptr<DeviceBuffer> OnCreateBuffer(
      const DeviceBufferDescriptor& desc) {
    // Magic number used in test below to trigger failure.
    if (desc.size == kMagicFailingAllocation) {
      return nullptr;
    }
    return delegate_->CreateBuffer(desc);
  }

  std::shared_ptr<Texture> OnCreateTexture(const TextureDescriptor& desc,
                                           bool threadsafe) {
    return delegate_->CreateTexture(desc);
  }

  ISize GetMaxTextureSizeSupported() const override {
    return delegate_->GetMaxTextureSizeSupported();
  }

 private:
  std::shared_ptr<Allocator> delegate_;
};

TEST(GpuSubmissionTrackerTest, WatermarkHandlesOutOfOrderCompletion) {
  GpuSubmissionTracker tracker;
  EXPECT_EQ(tracker.CompletedThrough(), 0u);
  uint64_t a = tracker.RecordSubmission();
  uint64_t b = tracker.RecordSubmission();
  uint64_t c = tracker.RecordSubmission();
  EXPECT_EQ(tracker.LatestSubmission(), c);

  tracker.RecordCompletion(b);
  EXPECT_EQ(tracker.CompletedThrough(), 0u);
  tracker.RecordCompletion(a);
  EXPECT_EQ(tracker.CompletedThrough(), b);
  tracker.RecordCompletion(c);
  EXPECT_EQ(tracker.CompletedThrough(), c);
}

TEST_P(HostBufferTest, PendingEntriesAreReplacedNotReused) {
  auto tracker = std::make_shared<GpuSubmissionTracker>();
  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256, tracker);

  // Write to the first arena entry and pretend its GPU work never completes.
  const DeviceBuffer* first_entry = buffer->EmplaceUniform(0.0f).GetBuffer();
  uint64_t pending = tracker->RecordSubmission();
  for (size_t i = 0; i < kHostBufferArenaSize; i++) {
    buffer->Reset();
  }

  // The entry must be replaced with a fresh allocation.
  EXPECT_NE(buffer->EmplaceUniform(0.0f).GetBuffer(), first_entry);

  // Once completed, entries are reused in place.
  tracker->RecordCompletion(pending);
  const DeviceBuffer* second_entry = buffer->EmplaceUniform(0.0f).GetBuffer();
  for (size_t i = 0; i < kHostBufferArenaSize; i++) {
    buffer->Reset();
  }
  EXPECT_EQ(buffer->EmplaceUniform(0.0f).GetBuffer(), second_entry);
}

class HostBufferAllocationTest : public ::testing::Test {
 protected:
  HostBufferAllocationTest() {
    ON_CALL(*allocator_, OnCreateBuffer(::testing::_))
        .WillByDefault([this](const DeviceBufferDescriptor& desc)
                           -> std::shared_ptr<DeviceBuffer> {
          if (fail_allocations_) {
            return nullptr;
          }
          auto buffer =
              std::make_shared<::testing::NiceMock<MockDeviceBuffer>>(desc);
          auto contents = std::make_shared<std::vector<uint8_t>>(desc.size);
          ON_CALL(*buffer, OnGetContents()).WillByDefault([contents]() {
            return contents->data();
          });
          last_buffer_ = buffer;
          return buffer;
        });
  }

  std::shared_ptr<MockAllocator> allocator_ =
      std::make_shared<::testing::NiceMock<MockAllocator>>();
  bool fail_allocations_ = false;
  std::weak_ptr<DeviceBuffer> last_buffer_;
};

TEST_F(HostBufferAllocationTest, PendingEntryIsRetiredWhenReplacementFails) {
  ScopedValidationDisable disable;
  auto tracker = std::make_shared<GpuSubmissionTracker>();
  auto buffer = HostBuffer::Create(allocator_, nullptr, 256, tracker);

  // Use the last entry allocated at construction so a weak pointer can
  // observe its lifetime without extending it.
  for (size_t i = 1; i < kHostBufferArenaSize; i++) {
    buffer->Reset();
  }
  auto in_flight = last_buffer_;
  constexpr uint8_t original = 0x12;
  constexpr uint8_t replacement = 0x34;
  auto submitted_view = buffer->Emplace(original);
  ASSERT_TRUE(submitted_view);
  ASSERT_EQ(submitted_view.GetBuffer(), in_flight.lock().get());
  auto pending = tracker->RecordSubmission();

  fail_allocations_ = true;
  for (size_t i = 0; i < kHostBufferArenaSize; i++) {
    buffer->Reset();
  }

  auto failed_view = buffer->Emplace(replacement);
  EXPECT_FALSE(failed_view);
  EXPECT_EQ(failed_view.GetRange(), Range(0u, 0u));
  EXPECT_FALSE(buffer->Emplace(sizeof(replacement), 1u,
                               [](uint8_t*) { ADD_FAILURE(); }));
  EXPECT_EQ(buffer->GetStateForTest().total_buffer_count, 0u);

  fail_allocations_ = false;
  auto recovered_view = buffer->Emplace(replacement);
  ASSERT_TRUE(recovered_view);
  EXPECT_EQ(recovered_view.GetRange(), Range(0u, sizeof(replacement)));
  {
    auto retired_buffer = in_flight.lock();
    ASSERT_TRUE(retired_buffer);
    EXPECT_NE(recovered_view.GetBuffer(), retired_buffer.get());
    EXPECT_EQ(retired_buffer->OnGetContents()[submitted_view.GetRange().offset],
              original);
  }

  tracker->RecordCompletion(pending);
  buffer->Reset();
  EXPECT_TRUE(in_flight.expired());
  EXPECT_TRUE(buffer->Emplace(replacement));
}

TEST_P(HostBufferTest, CompletedEntriesAreReusedWithoutTrackerChurn) {
  auto tracker = std::make_shared<GpuSubmissionTracker>();
  auto buffer = HostBuffer::Create(GetContext()->GetResourceAllocator(),
                                   GetContext()->GetIdleWaiter(), 256, tracker);

  // Simulate frames whose GPU work completes promptly. Entries must be
  // reused, not replaced.
  const DeviceBuffer* entry = buffer->EmplaceUniform(0.0f).GetBuffer();
  for (size_t i = 0; i < kHostBufferArenaSize * 3; i++) {
    tracker->RecordCompletion(tracker->RecordSubmission());
    buffer->Reset();
  }
  EXPECT_EQ(buffer->EmplaceUniform(0.0f).GetBuffer(), entry);
}

TEST_P(HostBufferTest, EmplaceWithFailingAllocationDoesntCrash) {
  ScopedValidationDisable disable;
  std::shared_ptr<FailingAllocator> allocator =
      std::make_shared<FailingAllocator>(GetContext()->GetResourceAllocator());
  auto buffer =
      HostBuffer::Create(allocator, GetContext()->GetIdleWaiter(), 256);

  auto view = buffer->Emplace(nullptr, kMagicFailingAllocation, 0);

  EXPECT_EQ(view.GetBuffer(), nullptr);
  EXPECT_EQ(view.GetRange().offset, 0u);
  EXPECT_EQ(view.GetRange().length, 0u);
}

TEST_F(HostBufferAllocationTest, EmplaceCanRetryAfterFailingToGrowArenaEntry) {
  ScopedValidationDisable disable;
  auto buffer = HostBuffer::Create(allocator_, nullptr, 256);

  auto first_view = buffer->Emplace(uint8_t{0});
  ASSERT_TRUE(first_view);
  size_t block_size = first_view.GetBuffer()->GetDeviceBufferDescriptor().size;
  fail_allocations_ = true;
  EXPECT_FALSE(buffer->Emplace(nullptr, block_size, 0));
  EXPECT_EQ(buffer->GetStateForTest().current_buffer, 0u);

  auto small_view = buffer->Emplace(uint8_t{1});
  EXPECT_EQ(small_view.GetBuffer(), first_view.GetBuffer());
  EXPECT_EQ(small_view.GetRange(), Range(1u, 1u));

  fail_allocations_ = false;
  auto grown_view = buffer->Emplace(nullptr, block_size, 0);
  ASSERT_TRUE(grown_view);
  EXPECT_NE(grown_view.GetBuffer(), first_view.GetBuffer());
  EXPECT_EQ(grown_view.GetRange(), Range(0u, block_size));
}

}  // namespace  testing
}  // namespace impeller
