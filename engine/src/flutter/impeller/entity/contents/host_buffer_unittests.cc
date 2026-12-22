// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <limits>
#include <utility>

#include "flutter/testing/testing.h"
#include "gmock/gmock.h"
#include "impeller/base/validation.h"
#include "impeller/core/allocator.h"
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

namespace {

class MockFlushableDeviceBuffer : public MockDeviceBuffer {
 public:
  explicit MockFlushableDeviceBuffer(const DeviceBufferDescriptor& desc)
      : MockDeviceBuffer(desc), storage_(desc.size, 0u) {}

  MOCK_METHOD(void, Flush, (std::optional<Range> range), (const, override));
  MOCK_METHOD(bool, NeedsFlush, (), (const, override));

  std::vector<uint8_t> storage_;
};

}  // namespace

TEST(HostBufferCachingTest, CachesContentsAndSkipsFlushWhenCoherent) {
  auto allocator = std::make_shared<::testing::NiceMock<MockAllocator>>();
  std::vector<std::shared_ptr<MockFlushableDeviceBuffer>> created_buffers;

  // Expect OnGetContents and NeedsFlush only once when frame 0's buffer
  // becomes active during construction, and zero Flush calls across all
  // emplacements.
  EXPECT_CALL(*allocator, OnCreateBuffer(::testing::_))
      .WillOnce([&](const DeviceBufferDescriptor& desc) {
        auto buffer =
            std::make_shared<::testing::StrictMock<MockFlushableDeviceBuffer>>(
                desc);
        EXPECT_CALL(*buffer, OnGetContents())
            .Times(1)
            .WillOnce(::testing::Return(buffer->storage_.data()));
        EXPECT_CALL(*buffer, NeedsFlush())
            .Times(1)
            .WillOnce(::testing::Return(false));
        EXPECT_CALL(*buffer, Flush(::testing::_)).Times(0);
        created_buffers.push_back(buffer);
        return buffer;
      })
      .WillRepeatedly([&](const DeviceBufferDescriptor& desc) {
        auto buffer =
            std::make_shared<::testing::StrictMock<MockFlushableDeviceBuffer>>(
                desc);
        created_buffers.push_back(buffer);
        return buffer;
      });

  auto host_buffer = HostBuffer::Create(allocator, nullptr, 16);
  ASSERT_EQ(created_buffers.size(), kHostBufferArenaSize);
  auto& frame0_buf = created_buffers[0];

  const uint32_t value = 0x12345678u;
  for (int i = 0; i < 8; i++) {
    auto view = host_buffer->Emplace(value);
    ASSERT_TRUE(view);
    EXPECT_EQ(view.GetBuffer(), frame0_buf.get());
  }
  auto cb_view =
      host_buffer->Emplace(16u, 16u, [](uint8_t* ptr) { ptr[0] = 0xAB; });
  ASSERT_TRUE(cb_view);
  EXPECT_EQ(cb_view.GetBuffer(), frame0_buf.get());
  EXPECT_EQ(frame0_buf->storage_[cb_view.GetRange().offset], 0xABu);

  // Overflow into a second block and verify the cache updates once for the new
  // buffer without flushing.
  EXPECT_CALL(*allocator, OnCreateBuffer(::testing::_))
      .WillOnce([&](const DeviceBufferDescriptor& desc) {
        auto buffer =
            std::make_shared<::testing::StrictMock<MockFlushableDeviceBuffer>>(
                desc);
        EXPECT_CALL(*buffer, OnGetContents())
            .Times(1)
            .WillOnce(::testing::Return(buffer->storage_.data()));
        EXPECT_CALL(*buffer, NeedsFlush())
            .Times(1)
            .WillOnce(::testing::Return(false));
        EXPECT_CALL(*buffer, Flush(::testing::_)).Times(0);
        created_buffers.push_back(buffer);
        return buffer;
      });
  auto overflow_view =
      host_buffer->Emplace(1024000u, 16u, [](uint8_t* ptr) { ptr[0] = 0xCD; });
  ASSERT_TRUE(overflow_view);
  ASSERT_EQ(created_buffers.size(), kHostBufferArenaSize + 1u);
  auto& overflow_buf = created_buffers.back();
  EXPECT_EQ(overflow_view.GetBuffer(), overflow_buf.get());
  EXPECT_EQ(overflow_buf->storage_[0], 0xCDu);

  // Reset to frame 1 and verify the cache switches to frame 1's buffer.
  auto& frame1_buf = created_buffers[1];
  EXPECT_CALL(*frame1_buf, OnGetContents())
      .Times(1)
      .WillOnce(::testing::Return(frame1_buf->storage_.data()));
  EXPECT_CALL(*frame1_buf, NeedsFlush())
      .Times(1)
      .WillOnce(::testing::Return(false));
  EXPECT_CALL(*frame1_buf, Flush(::testing::_)).Times(0);

  host_buffer->Reset();
  auto frame1_view = host_buffer->Emplace(value);
  EXPECT_EQ(frame1_view.GetBuffer(), frame1_buf.get());
}

TEST(HostBufferCachingTest, FlushesOnEmplaceWhenNotCoherent) {
  auto allocator = std::make_shared<::testing::NiceMock<MockAllocator>>();
  std::vector<std::shared_ptr<MockFlushableDeviceBuffer>> created_buffers;

  EXPECT_CALL(*allocator, OnCreateBuffer(::testing::_))
      .WillOnce([&](const DeviceBufferDescriptor& desc) {
        auto buffer =
            std::make_shared<::testing::StrictMock<MockFlushableDeviceBuffer>>(
                desc);
        EXPECT_CALL(*buffer, OnGetContents())
            .Times(1)
            .WillOnce(::testing::Return(buffer->storage_.data()));
        EXPECT_CALL(*buffer, NeedsFlush())
            .Times(1)
            .WillOnce(::testing::Return(true));
        EXPECT_CALL(*buffer, Flush(::testing::_)).Times(3);
        created_buffers.push_back(buffer);
        return buffer;
      })
      .WillRepeatedly([&](const DeviceBufferDescriptor& desc) {
        auto buffer =
            std::make_shared<::testing::StrictMock<MockFlushableDeviceBuffer>>(
                desc);
        created_buffers.push_back(buffer);
        return buffer;
      });

  auto host_buffer = HostBuffer::Create(allocator, nullptr, 16);
  const uint32_t value = 0xDEADBEEFu;
  ASSERT_TRUE(host_buffer->Emplace(value));
  ASSERT_TRUE(host_buffer->Emplace(value));
  ASSERT_TRUE(
      host_buffer->Emplace(16u, 16u, [](uint8_t* ptr) { ptr[0] = 0x42; }));
}

}  // namespace  testing
}  // namespace impeller
