// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// TEMPORARY BENCHMARK INSTRUMENTATION (not for landing). See header.

#include "impeller/renderer/sdf_batch_stats.h"

#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <unordered_map>
#include <vector>

namespace impeller {
namespace sdf_batch_stats {

namespace {

struct DrawEvent {
  DrawClass draw_class = DrawClass::kUnknown;
  uint32_t blend_key = 0;
  std::optional<Rect> coverage;
};

// Run-length histogram buckets: 1, 2, 3-4, 5-8, 9-16, 17+.
constexpr size_t kBuckets = 6;

size_t BucketFor(size_t run) {
  if (run <= 1) {
    return 0;
  }
  if (run == 2) {
    return 1;
  }
  if (run <= 4) {
    return 2;
  }
  if (run <= 8) {
    return 3;
  }
  if (run <= 16) {
    return 4;
  }
  return 5;
}

struct FrameAccum {
  uint64_t passes = 0;
  uint64_t draws = 0;
  uint64_t sdf_solid = 0;
  uint64_t sdf_gradient = 0;
  uint64_t other = 0;
  uint64_t unknown = 0;
  // Draw counts remaining after simulated batching.
  uint64_t draws_a = 0;      // Consecutive, solid-color SDFs only.
  uint64_t draws_b = 0;      // Consecutive, solid + gradient SDFs.
  uint64_t draws_c16 = 0;    // Lookback 16 groups, solid + gradient.
  uint64_t draws_c256 = 0;   // Lookback 256 groups, solid + gradient.
  uint64_t draws_bound = 0;  // Per pass: non-SDF draws + distinct SDF keys.
  uint64_t runs_b = 0;
  uint64_t max_run_b = 0;
  std::array<uint64_t, kBuckets> hist_b = {};
  int64_t sdf_render_ns = 0;
  int64_t other_render_ns = 0;
};

struct State {
  bool in_entity = false;
  EntityInfo current;
  std::unordered_map<const RenderPass*, std::vector<DrawEvent>> open_passes;
  FrameAccum frame;
  uint64_t frame_index = 0;
};

State& GetState() {
  thread_local State state;
  return state;
}

bool IsSdf(DrawClass c) {
  return c == DrawClass::kSdfSolid || c == DrawClass::kSdfGradient;
}

// Number of draw groups when merging consecutive batchable events.
uint64_t CountConsecutive(const std::vector<DrawEvent>& events,
                          bool include_gradients,
                          FrameAccum* hist_out) {
  uint64_t groups = 0;
  bool prev_batchable = false;
  uint32_t prev_key = 0;
  size_t run = 0;
  auto flush_run = [&]() {
    if (hist_out && run > 0) {
      hist_out->runs_b++;
      hist_out->hist_b[BucketFor(run)]++;
      hist_out->max_run_b = std::max<uint64_t>(hist_out->max_run_b, run);
    }
    run = 0;
  };
  for (const DrawEvent& e : events) {
    bool batchable =
        e.draw_class == DrawClass::kSdfSolid ||
        (include_gradients && e.draw_class == DrawClass::kSdfGradient);
    if (batchable && prev_batchable && e.blend_key == prev_key) {
      run++;
    } else {
      flush_run();
      groups++;
      if (batchable) {
        run = 1;
      }
    }
    prev_batchable = batchable;
    prev_key = e.blend_key;
  }
  flush_run();
  return groups;
}

struct Group {
  bool batchable = false;
  bool barrier = false;
  uint32_t key = 0;
  Rect bounds;
  std::vector<Rect> rects;
};

bool GroupOverlaps(const Group& g, const Rect& r) {
  if (g.barrier) {
    return true;
  }
  if (!g.bounds.IntersectsWithRect(r)) {
    return false;
  }
  for (const Rect& gr : g.rects) {
    if (gr.IntersectsWithRect(r)) {
      return true;
    }
  }
  return false;
}

// Number of draw groups when a batchable event may join an earlier compatible
// group, as long as it doesn't overlap anything drawn in between.
uint64_t CountLookback(const std::vector<DrawEvent>& events, size_t lookback) {
  std::vector<Group> groups;
  for (const DrawEvent& e : events) {
    bool batchable = IsSdf(e.draw_class) && e.coverage.has_value();
    if (batchable) {
      const Rect& r = e.coverage.value();
      size_t stop = groups.size() > lookback ? groups.size() - lookback : 0;
      bool merged = false;
      for (size_t i = groups.size(); i > stop; i--) {
        Group& g = groups[i - 1];
        if (g.batchable && g.key == e.blend_key) {
          g.rects.push_back(r);
          g.bounds = g.bounds.Union(r);
          merged = true;
          break;
        }
        if (GroupOverlaps(g, r)) {
          break;
        }
      }
      if (merged) {
        continue;
      }
    }
    Group g;
    g.batchable = batchable;
    g.key = e.blend_key;
    if (e.coverage.has_value()) {
      g.bounds = e.coverage.value();
      g.rects.push_back(e.coverage.value());
    } else {
      g.barrier = true;
    }
    groups.push_back(std::move(g));
  }
  return groups.size();
}

uint64_t CountBound(const std::vector<DrawEvent>& events) {
  uint64_t non_sdf = 0;
  std::vector<uint32_t> keys;
  for (const DrawEvent& e : events) {
    if (IsSdf(e.draw_class)) {
      if (std::find(keys.begin(), keys.end(), e.blend_key) == keys.end()) {
        keys.push_back(e.blend_key);
      }
    } else {
      non_sdf++;
    }
  }
  return non_sdf + keys.size();
}

void FinalizePass(const std::vector<DrawEvent>& events, FrameAccum& f) {
  if (events.empty()) {
    return;
  }
  f.passes++;
  for (const DrawEvent& e : events) {
    f.draws++;
    switch (e.draw_class) {
      case DrawClass::kSdfSolid:
        f.sdf_solid++;
        break;
      case DrawClass::kSdfGradient:
        f.sdf_gradient++;
        break;
      case DrawClass::kOther:
        f.other++;
        break;
      case DrawClass::kUnknown:
        f.unknown++;
        break;
    }
  }
  f.draws_a += CountConsecutive(events, /*include_gradients=*/false, nullptr);
  f.draws_b += CountConsecutive(events, /*include_gradients=*/true, &f);
  f.draws_c16 += CountLookback(events, 16);
  f.draws_c256 += CountLookback(events, 256);
  f.draws_bound += CountBound(events);
}

}  // namespace

bool IsEnabled() {
  static const bool enabled = [] {
    const char* v = std::getenv("IMPELLER_SDF_BATCH_STATS");
    return v != nullptr && std::strcmp(v, "0") != 0;
  }();
  return enabled;
}

void BeginEntity(const EntityInfo& info) {
  State& s = GetState();
  s.in_entity = true;
  s.current = info;
}

void EndEntity(int64_t render_ns) {
  State& s = GetState();
  if (IsSdf(s.current.draw_class)) {
    s.frame.sdf_render_ns += render_ns;
  } else {
    s.frame.other_render_ns += render_ns;
  }
  s.in_entity = false;
  s.current = EntityInfo{};
}

void OnDraw(const RenderPass* pass) {
  if (!IsEnabled()) {
    return;
  }
  State& s = GetState();
  DrawEvent e;
  if (s.in_entity) {
    if (pass == s.current.pass) {
      e.draw_class = s.current.draw_class;
      e.blend_key = s.current.blend_key;
      e.coverage = s.current.coverage;
    } else {
      // Offscreen pass created while rendering this entity (e.g. a filter).
      e.draw_class = DrawClass::kOther;
    }
  }
  s.open_passes[pass].push_back(e);
}

void OnPassEnd(const RenderPass* pass) {
  if (!IsEnabled()) {
    return;
  }
  State& s = GetState();
  auto it = s.open_passes.find(pass);
  if (it == s.open_passes.end()) {
    return;
  }
  FinalizePass(it->second, s.frame);
  s.open_passes.erase(it);
}

void OnFrameEnd() {
  if (!IsEnabled()) {
    return;
  }
  State& s = GetState();
  for (const auto& [pass, events] : s.open_passes) {
    FinalizePass(events, s.frame);
  }
  s.open_passes.clear();
  const FrameAccum& f = s.frame;
  if (f.draws > 0) {
    std::fprintf(stderr,
                 "SDFSTAT,%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu,"
                 "%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu,%llu,%lld,%lld"
                 "\n",
                 static_cast<unsigned long long>(s.frame_index),
                 static_cast<unsigned long long>(f.passes),
                 static_cast<unsigned long long>(f.draws),
                 static_cast<unsigned long long>(f.sdf_solid),
                 static_cast<unsigned long long>(f.sdf_gradient),
                 static_cast<unsigned long long>(f.other),
                 static_cast<unsigned long long>(f.unknown),
                 static_cast<unsigned long long>(f.draws_a),
                 static_cast<unsigned long long>(f.draws_b),
                 static_cast<unsigned long long>(f.draws_c16),
                 static_cast<unsigned long long>(f.draws_c256),
                 static_cast<unsigned long long>(f.draws_bound),
                 static_cast<unsigned long long>(f.runs_b),
                 static_cast<unsigned long long>(f.max_run_b),
                 static_cast<unsigned long long>(f.hist_b[0]),
                 static_cast<unsigned long long>(f.hist_b[1]),
                 static_cast<unsigned long long>(f.hist_b[2]),
                 static_cast<unsigned long long>(f.hist_b[3]),
                 static_cast<unsigned long long>(f.hist_b[4]),
                 static_cast<unsigned long long>(f.hist_b[5]),
                 static_cast<long long>(f.sdf_render_ns),
                 static_cast<long long>(f.other_render_ns));
  }
  s.frame = FrameAccum{};
  s.frame_index++;
}

}  // namespace sdf_batch_stats
}  // namespace impeller
