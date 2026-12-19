// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#define FML_USED_ON_EMBEDDER

#include "flutter/shell/common/pipeline.h"

#include <atomic>
#include <functional>
#include <future>
#include <memory>
#include <thread>

#include "flutter/fml/thread.h"
#include "gtest/gtest.h"

namespace flutter {
namespace testing {

using IntPipeline = Pipeline<int>;
using Continuation = IntPipeline::ProducerContinuation;

TEST(PipelineTest, ConsumeOneVal) {
  std::shared_ptr<IntPipeline> pipeline = std::make_shared<IntPipeline>(2);

  Continuation continuation = pipeline->Produce();

  const int test_val = 1;
  PipelineProduceResult result =
      continuation.Complete(std::make_unique<int>(test_val));
  ASSERT_EQ(result.success, true);
  ASSERT_EQ(result.is_first_item, true);

  PipelineConsumeResult consume_result = pipeline->Consume(
      [&test_val](std::unique_ptr<int> v) { ASSERT_EQ(*v, test_val); });

  ASSERT_EQ(consume_result, PipelineConsumeResult::Done);
}

TEST(PipelineTest, ContinuationCanOnlyBeUsedOnce) {
  std::shared_ptr<IntPipeline> pipeline = std::make_shared<IntPipeline>(2);

  Continuation continuation = pipeline->Produce();

  const int test_val = 1;
  PipelineProduceResult result =
      continuation.Complete(std::make_unique<int>(test_val));
  ASSERT_EQ(result.success, true);
  ASSERT_EQ(result.is_first_item, true);

  PipelineConsumeResult consume_result_1 = pipeline->Consume(
      [&test_val](std::unique_ptr<int> v) { ASSERT_EQ(*v, test_val); });

  result = continuation.Complete(std::make_unique<int>(test_val));
  ASSERT_EQ(result.success, false);
  ASSERT_EQ(consume_result_1, PipelineConsumeResult::Done);

  PipelineConsumeResult consume_result_2 =
      pipeline->Consume([](std::unique_ptr<int> v) { FAIL(); });

  result = continuation.Complete(std::make_unique<int>(test_val));
  ASSERT_EQ(result.success, false);
  ASSERT_EQ(consume_result_2, PipelineConsumeResult::NoneAvailable);
}

TEST(PipelineTest, PushingMoreThanDepthCompletesFirstSubmission) {
  const int depth = 1;
  std::shared_ptr<IntPipeline> pipeline = std::make_shared<IntPipeline>(depth);

  Continuation continuation_1 = pipeline->Produce();
  Continuation continuation_2 = pipeline->Produce();

  const int test_val_1 = 1, test_val_2 = 2;
  PipelineProduceResult result =
      continuation_1.Complete(std::make_unique<int>(test_val_1));
  ASSERT_EQ(result.success, true);
  ASSERT_EQ(result.is_first_item, true);
  result = continuation_2.Complete(std::make_unique<int>(test_val_2));
  ASSERT_EQ(result.success, false);

  PipelineConsumeResult consume_result_1 = pipeline->Consume(
      [&test_val_1](std::unique_ptr<int> v) { ASSERT_EQ(*v, test_val_1); });

  ASSERT_EQ(consume_result_1, PipelineConsumeResult::Done);
}

TEST(PipelineTest, PushingMultiProcessesInOrder) {
  const int depth = 2;
  std::shared_ptr<IntPipeline> pipeline = std::make_shared<IntPipeline>(depth);

  Continuation continuation_1 = pipeline->Produce();
  Continuation continuation_2 = pipeline->Produce();

  const int test_val_1 = 1, test_val_2 = 2;
  PipelineProduceResult result =
      continuation_1.Complete(std::make_unique<int>(test_val_1));
  ASSERT_EQ(result.success, true);
  ASSERT_EQ(result.is_first_item, true);
  result = continuation_2.Complete(std::make_unique<int>(test_val_2));
  ASSERT_EQ(result.success, true);
  ASSERT_EQ(result.is_first_item, false);

  PipelineConsumeResult consume_result_1 = pipeline->Consume(
      [&test_val_1](std::unique_ptr<int> v) { ASSERT_EQ(*v, test_val_1); });
  ASSERT_EQ(consume_result_1, PipelineConsumeResult::MoreAvailable);

  PipelineConsumeResult consume_result_2 = pipeline->Consume(
      [&test_val_2](std::unique_ptr<int> v) { ASSERT_EQ(*v, test_val_2); });
  ASSERT_EQ(consume_result_2, PipelineConsumeResult::Done);
}

TEST(PipelineTest, ProduceIfEmptyDoesNotConsumeWhenQueueIsNotEmpty) {
  const int depth = 2;
  std::shared_ptr<IntPipeline> pipeline = std::make_shared<IntPipeline>(depth);

  Continuation continuation_1 = pipeline->Produce();
  Continuation continuation_2 = pipeline->ProduceIfEmpty();

  const int test_val_1 = 1, test_val_2 = 2;
  PipelineProduceResult result =
      continuation_1.Complete(std::make_unique<int>(test_val_1));
  ASSERT_EQ(result.success, true);
  ASSERT_EQ(result.is_first_item, true);
  result = continuation_2.Complete(std::make_unique<int>(test_val_2));
  ASSERT_EQ(result.success, false);

  PipelineConsumeResult consume_result_1 = pipeline->Consume(
      [&test_val_1](std::unique_ptr<int> v) { ASSERT_EQ(*v, test_val_1); });
  ASSERT_EQ(consume_result_1, PipelineConsumeResult::Done);
}

TEST(PipelineTest, ProduceIfEmptySuccessfulIfQueueIsEmpty) {
  const int depth = 1;
  std::shared_ptr<IntPipeline> pipeline = std::make_shared<IntPipeline>(depth);

  Continuation continuation_1 = pipeline->ProduceIfEmpty();

  const int test_val_1 = 1;
  PipelineProduceResult result =
      continuation_1.Complete(std::make_unique<int>(test_val_1));
  ASSERT_EQ(result.success, true);
  ASSERT_EQ(result.is_first_item, true);

  PipelineConsumeResult consume_result_1 = pipeline->Consume(
      [&test_val_1](std::unique_ptr<int> v) { ASSERT_EQ(*v, test_val_1); });
  ASSERT_EQ(consume_result_1, PipelineConsumeResult::Done);
}

TEST(PipelineTest, ConcurrentAnimatorAndRasterizerPatternDoesNotLoseWakeup) {
  constexpr int kRounds = 50000;
  std::shared_ptr<IntPipeline> pipeline = std::make_shared<IntPipeline>(2);

  fml::Thread raster_thread("pipeline_raster");

  std::atomic<int> start_round{0};
  std::atomic<int> finished_round{0};
  std::atomic<bool> producer_committed{false};
  std::atomic<bool> stop{false};
  std::atomic<bool> lost_wakeup{false};
  std::atomic<bool> fifo_order_valid{true};

  raster_thread.GetTaskRunner()->PostTask([&]() {
    std::unique_ptr<int> first_item;
    std::unique_ptr<int> second_item;
    const IntPipeline::Consumer capture_first =
        [&first_item](std::unique_ptr<int> v) { first_item = std::move(v); };
    const IntPipeline::Consumer capture_second =
        [&second_item](std::unique_ptr<int> v) { second_item = std::move(v); };

    int last_round = 0;
    while (true) {
      int spins = 0;
      int round = start_round.load(std::memory_order_acquire);
      while (round == last_round) {
        if (stop.load(std::memory_order_acquire)) {
          return;
        }
        if (++spins > 256) {
          std::this_thread::yield();
          spins = 0;
        }
        round = start_round.load(std::memory_order_acquire);
      }
      last_round = round;

      // Sweep arrival phase so Consume and the second ProducerCommit collide at
      // queue_mutex_ across both debug and optimized builds.
      const int stagger = (round & 31) - 16;
      if (stagger > 0) {
        volatile int delay = 0;
        for (int i = 0; i < stagger * 4; ++i) {
          delay = i;
        }
        static_cast<void>(delay);
      }

      const int expected_first = round * 2 - 1;
      const int expected_second = round * 2;
      bool consumed_second = false;

      PipelineConsumeResult consume_1 = pipeline->Consume(capture_first);
      if (consume_1 == PipelineConsumeResult::NoneAvailable || !first_item ||
          *first_item != expected_first) {
        fifo_order_valid.store(false, std::memory_order_relaxed);
      }
      if (consume_1 == PipelineConsumeResult::MoreAvailable) {
        // Because Pipeline has a single consumer, observing MoreAvailable means
        // the second item is already committed in the queue, so an immediate
        // follow-up Consume must never report NoneAvailable.
        PipelineConsumeResult consume_2 = pipeline->Consume(capture_second);
        if (consume_2 == PipelineConsumeResult::NoneAvailable) {
          lost_wakeup.store(true, std::memory_order_release);
        } else {
          consumed_second = true;
          if (!second_item || *second_item != expected_second) {
            fifo_order_valid.store(false, std::memory_order_relaxed);
          }
        }
      }

      // Wait until the producer finishes the second Complete() before draining
      // so all Consume() calls remain strictly on the single consumer thread.
      while (!producer_committed.load(std::memory_order_acquire)) {
        std::this_thread::yield();
      }
      first_item.reset();
      second_item.reset();
      if (!consumed_second && !lost_wakeup.load(std::memory_order_relaxed)) {
        PipelineConsumeResult drain_result = pipeline->Consume(capture_second);
        if (drain_result != PipelineConsumeResult::Done || !second_item ||
            *second_item != expected_second) {
          fifo_order_valid.store(false, std::memory_order_relaxed);
        }
        second_item.reset();
      }
      finished_round.store(round, std::memory_order_release);
    }
  });

  for (int round = 1; round <= kRounds; ++round) {
    Continuation first = pipeline->Produce();
    EXPECT_TRUE(first);
    if (!first) {
      break;
    }
    PipelineProduceResult first_result =
        first.Complete(std::make_unique<int>(round * 2 - 1));
    EXPECT_TRUE(first_result.success);
    EXPECT_TRUE(first_result.is_first_item);
    if (!first_result.success || !first_result.is_first_item) {
      break;
    }

    Continuation second = pipeline->Produce();
    EXPECT_TRUE(second);
    if (!second) {
      break;
    }
    std::unique_ptr<int> second_payload = std::make_unique<int>(round * 2);
    producer_committed.store(false, std::memory_order_relaxed);

    start_round.store(round, std::memory_order_release);
    const int stagger = (round & 31) - 16;
    if (stagger < 0) {
      volatile int delay = 0;
      for (int i = 0; i < (-stagger) * 4; ++i) {
        delay = i;
      }
      static_cast<void>(delay);
    }
    PipelineProduceResult second_result =
        second.Complete(std::move(second_payload));
    producer_committed.store(true, std::memory_order_release);

    int spins = 0;
    while (finished_round.load(std::memory_order_acquire) != round) {
      if (++spins > 256) {
        std::this_thread::yield();
        spins = 0;
      }
    }

    EXPECT_TRUE(second_result.success);
    if (!second_result.success || lost_wakeup.load(std::memory_order_acquire) ||
        !fifo_order_valid.load(std::memory_order_relaxed)) {
      break;
    }
  }

  stop.store(true, std::memory_order_release);
  raster_thread.Join();

  EXPECT_FALSE(lost_wakeup.load(std::memory_order_acquire));
  EXPECT_TRUE(fifo_order_valid.load(std::memory_order_relaxed));
}

}  // namespace testing
}  // namespace flutter
