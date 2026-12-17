// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <future>
#include <memory>
#include <thread>

#include "impeller/renderer/pipeline_use_counter.h"
#include "impeller/renderer/testing/mocks.h"

namespace impeller {
namespace testing {

class TestPipeline : public Pipeline<PipelineDescriptor> {
 public:
  explicit TestPipeline(const PipelineDescriptor& desc)
      : Pipeline(std::weak_ptr<PipelineLibrary>(), desc) {}

  bool IsValid() const override { return true; }
};

TEST(MockPipelineLibrary, LogAndGetPipelineUsageSinglePipeline) {
  MockPipelineLibrary pipeline_library;

  PipelineDescriptor pipeline_desc;
  pipeline_desc.SetLabel("pipeline");

  pipeline_library.LogPipelineUsage(pipeline_desc);
  pipeline_library.LogPipelineUsage(pipeline_desc);

  auto usage = pipeline_library.GetPipelineUsage();
#if FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG || \
    FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE
  EXPECT_EQ(usage[pipeline_desc].count, 2);
#else
  EXPECT_EQ(usage[pipeline_desc].count, 0);
#endif
}

TEST(MockPipelineLibrary, LogAndGetPipelineUsageMultiplePipelines) {
  MockPipelineLibrary pipeline_library;

  PipelineDescriptor pipeline_a;
  pipeline_a.SetLabel("pipeline_a");

  PipelineDescriptor pipeline_b;
  pipeline_b.SetLabel("pipeline_b");

  pipeline_library.LogPipelineUsage(pipeline_a);
  pipeline_library.LogPipelineUsage(pipeline_a);
  pipeline_library.LogPipelineUsage(pipeline_b);

  auto usage = pipeline_library.GetPipelineUsage();

#if FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG || \
    FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE
  EXPECT_EQ(usage[pipeline_a].count, 2);
  EXPECT_EQ(usage[pipeline_b].count, 1);
#else
  EXPECT_EQ(usage[pipeline_a].count, 0);
  EXPECT_EQ(usage[pipeline_b].count, 0);
#endif
}

TEST(MockPipelineLibrary, LogPipelineCreationMarksPipelineEagerlyCreated) {
  MockPipelineLibrary pipeline_library;

  PipelineDescriptor eager_desc;
  eager_desc.SetLabel("eager_pipeline");

  PipelineDescriptor unused_eager_desc;
  unused_eager_desc.SetLabel("unused_eager_pipeline");

  PipelineDescriptor lazy_desc;
  lazy_desc.SetLabel("lazy_pipeline");

  pipeline_library.LogPipelineCreation(eager_desc);
  pipeline_library.LogPipelineUsage(eager_desc);
  pipeline_library.LogPipelineCreation(unused_eager_desc);
  pipeline_library.LogPipelineUsage(lazy_desc);

  auto usage = pipeline_library.GetPipelineUsage();
#if FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG || \
    FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE
  EXPECT_EQ(usage.size(), 3u);
  EXPECT_EQ(usage[eager_desc].count, 1);
  EXPECT_TRUE(usage[eager_desc].eagerly_created);
  // Eagerly created pipelines are reported even if they are never bound.
  EXPECT_EQ(usage[unused_eager_desc].count, 0);
  EXPECT_TRUE(usage[unused_eager_desc].eagerly_created);
  EXPECT_EQ(usage[lazy_desc].count, 1);
  EXPECT_FALSE(usage[lazy_desc].eagerly_created);
#else
  EXPECT_TRUE(usage.empty());
#endif
}

// A pass reports its uses once per distinct pipeline when flushed, with the
// same totals as logging every use.
TEST(MockPipelineLibrary, PipelineUseCounterReportsTotalsOnFlush) {
  MockPipelineLibrary pipeline_library;

  PipelineDescriptor desc_a;
  desc_a.SetLabel("pipeline_a");
  PipelineDescriptor desc_b;
  desc_b.SetLabel("pipeline_b");
  std::shared_ptr<Pipeline<PipelineDescriptor>> pipeline_a =
      std::make_shared<TestPipeline>(desc_a);
  std::shared_ptr<Pipeline<PipelineDescriptor>> pipeline_b =
      std::make_shared<TestPipeline>(desc_b);

  PipelineUseCounter counter;
  counter.Count(PipelineRef(pipeline_a));
  counter.Count(PipelineRef(pipeline_a));
  counter.Count(PipelineRef(pipeline_b));
  counter.Count(PipelineRef(pipeline_a));
  EXPECT_TRUE(pipeline_library.GetPipelineUsage().empty());

  counter.Flush(pipeline_library);
  counter.Flush(pipeline_library);
  auto usage = pipeline_library.GetPipelineUsage();

#if FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_DEBUG || \
    FLUTTER_RUNTIME_MODE == FLUTTER_RUNTIME_MODE_PROFILE
  EXPECT_EQ(usage[desc_a].count, 3);
  EXPECT_EQ(usage[desc_b].count, 1);
#else
  EXPECT_EQ(usage[desc_a].count, 0);
  EXPECT_EQ(usage[desc_b].count, 0);
#endif
}

namespace {

using PipelinePromise =
    std::promise<std::shared_ptr<Pipeline<PipelineDescriptor>>>;

PipelineFuture<PipelineDescriptor> MakeFuture(const PipelineDescriptor& desc,
                                              PipelinePromise& promise) {
  return PipelineFuture<PipelineDescriptor>{desc, promise.get_future().share()};
}

}  // namespace

// A pipeline that is already built completes before the call returns.
TEST(MockPipelineLibrary, PipelineCompletionRunsAtOnceForABuiltPipeline) {
  MockPipelineLibrary pipeline_library;
  PipelineDescriptor desc;
  desc.SetLabel("pipeline");
  std::shared_ptr<Pipeline<PipelineDescriptor>> pipeline =
      std::make_shared<TestPipeline>(desc);
  PipelinePromise promise;
  PipelineFuture<PipelineDescriptor> future = MakeFuture(desc, promise);
  promise.set_value(pipeline);

  std::shared_ptr<Pipeline<PipelineDescriptor>> completed;
  int completions = 0;
  pipeline_library.AddPipelineCompletion(
      future, [&](std::shared_ptr<Pipeline<PipelineDescriptor>> result) {
        completed = std::move(result);
        completions++;
      });
  EXPECT_EQ(completions, 1);
  EXPECT_EQ(completed, pipeline);
}

// A future without a descriptor is already finished, and completes at once.
TEST(MockPipelineLibrary, PipelineCompletionRunsAtOnceWithoutADescriptor) {
  MockPipelineLibrary pipeline_library;
  PipelineDescriptor desc;
  desc.SetLabel("pipeline");
  std::shared_ptr<Pipeline<PipelineDescriptor>> pipeline =
      std::make_shared<TestPipeline>(desc);
  PipelinePromise promise;
  promise.set_value(pipeline);
  PipelineFuture<PipelineDescriptor> future{std::nullopt,
                                            promise.get_future().share()};

  std::shared_ptr<Pipeline<PipelineDescriptor>> completed;
  int completions = 0;
  pipeline_library.AddPipelineCompletion(
      future, [&](std::shared_ptr<Pipeline<PipelineDescriptor>> result) {
        completed = std::move(result);
        completions++;
      });
  EXPECT_EQ(completions, 1);
  EXPECT_EQ(completed, pipeline);
}

// A pipeline that is still building completes when the backend says so, on
// the thread that built it, and only once.
TEST(MockPipelineLibrary, PipelineCompletionRunsWhenThePipelineIsBuilt) {
  MockPipelineLibrary pipeline_library;
  PipelineDescriptor desc;
  desc.SetLabel("pipeline");
  PipelinePromise promise;
  PipelineFuture<PipelineDescriptor> future = MakeFuture(desc, promise);

  std::shared_ptr<Pipeline<PipelineDescriptor>> completed;
  std::thread::id completion_thread;
  int completions = 0;
  pipeline_library.AddPipelineCompletion(
      future, [&](std::shared_ptr<Pipeline<PipelineDescriptor>> result) {
        completed = std::move(result);
        completion_thread = std::this_thread::get_id();
        completions++;
      });
  EXPECT_EQ(completions, 0);

  // Nothing is ready yet, so there is nothing to run.
  pipeline_library.DidCompletePipeline(desc);
  EXPECT_EQ(completions, 0);

  std::shared_ptr<Pipeline<PipelineDescriptor>> pipeline =
      std::make_shared<TestPipeline>(desc);
  std::thread builder([&]() {
    promise.set_value(pipeline);
    pipeline_library.DidCompletePipeline(desc);
  });
  const std::thread::id builder_thread = builder.get_id();
  builder.join();
  EXPECT_EQ(completions, 1);
  EXPECT_EQ(completed, pipeline);
  EXPECT_EQ(completion_thread, builder_thread);

  pipeline_library.DidCompletePipeline(desc);
  EXPECT_EQ(completions, 1);
}

TEST(MockPipelineLibrary, PipelineCompletionReportsAFailedBuildAsNull) {
  MockPipelineLibrary pipeline_library;
  PipelineDescriptor desc;
  desc.SetLabel("pipeline");
  PipelinePromise promise;
  PipelineFuture<PipelineDescriptor> future = MakeFuture(desc, promise);

  bool completed = false;
  std::shared_ptr<Pipeline<PipelineDescriptor>> result =
      std::make_shared<TestPipeline>(desc);
  pipeline_library.AddPipelineCompletion(
      future, [&](std::shared_ptr<Pipeline<PipelineDescriptor>> pipeline) {
        completed = true;
        result = std::move(pipeline);
      });
  promise.set_value(nullptr);
  pipeline_library.DidCompletePipeline(desc);
  EXPECT_TRUE(completed);
  EXPECT_EQ(result, nullptr);

  // A future that was never valid has nothing to wait for.
  completed = false;
  pipeline_library.AddPipelineCompletion(
      PipelineFuture<PipelineDescriptor>{},
      [&](const std::shared_ptr<Pipeline<PipelineDescriptor>>& pipeline) {
        completed = true;
        EXPECT_EQ(pipeline, nullptr);
      });
  EXPECT_TRUE(completed);
}

// Removing a pipeline that is still building and asking for it again leaves
// two builds of one descriptor, which finish separately.
TEST(MockPipelineLibrary, PipelineCompletionWaitsForItsOwnFuture) {
  MockPipelineLibrary pipeline_library;
  PipelineDescriptor desc;
  desc.SetLabel("pipeline");
  PipelineDescriptor other_desc;
  other_desc.SetLabel("other_pipeline");
  PipelinePromise first_promise;
  PipelinePromise second_promise;
  PipelinePromise other_promise;

  int first = 0;
  int second = 0;
  int other = 0;
  auto count = [](int& counter) {
    return [&counter](const std::shared_ptr<Pipeline<PipelineDescriptor>>&) {
      counter++;
    };
  };
  pipeline_library.AddPipelineCompletion(MakeFuture(desc, first_promise),
                                         count(first));
  pipeline_library.AddPipelineCompletion(MakeFuture(desc, second_promise),
                                         count(second));
  pipeline_library.AddPipelineCompletion(MakeFuture(other_desc, other_promise),
                                         count(other));

  second_promise.set_value(std::make_shared<TestPipeline>(desc));
  pipeline_library.DidCompletePipeline(desc);
  EXPECT_EQ(first, 0);
  EXPECT_EQ(second, 1);
  EXPECT_EQ(other, 0);

  first_promise.set_value(std::make_shared<TestPipeline>(desc));
  pipeline_library.DidCompletePipeline(desc);
  EXPECT_EQ(first, 1);
  EXPECT_EQ(second, 1);
  EXPECT_EQ(other, 0);

  other_promise.set_value(nullptr);
  pipeline_library.DidCompletePipeline(other_desc);
  EXPECT_EQ(first, 1);
  EXPECT_EQ(second, 1);
  EXPECT_EQ(other, 1);
}

}  // namespace  testing
}  // namespace impeller
