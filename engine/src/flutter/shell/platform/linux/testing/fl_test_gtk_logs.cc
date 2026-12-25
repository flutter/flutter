// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "fl_test_gtk_logs.h"

#include <mutex>
#include <string>
#include <vector>

namespace flutter {
namespace testing {

namespace {

struct LogEntry {
  GLogLevelFlags level;
  std::string message;
};

struct LogState {
  std::mutex mutex;
  bool gtk_initialized = false;
  GLogWriterFunc log_writer_cb = nullptr;
  GLogLevelFlags received_log_levels = static_cast<GLogLevelFlags>(0x0);
  std::vector<LogEntry> received_logs;
};

LogState& get_log_state() {
  static auto* state = new LogState();
  return *state;
}

GLogWriterOutput log_writer(GLogLevelFlags log_level,
                            const GLogField* fields,
                            gsize n_fields,
                            gpointer user_data) {
  GLogWriterFunc writer_cb = nullptr;
  {
    LogState& state = get_log_state();
    std::lock_guard<std::mutex> lock(state.mutex);
    state.received_log_levels =
        static_cast<GLogLevelFlags>(log_level | state.received_log_levels);
    for (gsize i = 0; i < n_fields; i++) {
      if (g_strcmp0(fields[i].key, "MESSAGE") == 0 &&
          fields[i].value != nullptr) {
        const char* message = static_cast<const char*>(fields[i].value);
        if (fields[i].length < 0) {
          state.received_logs.push_back({log_level, std::string(message)});
        } else {
          state.received_logs.push_back(
              {log_level,
               std::string(message, static_cast<size_t>(fields[i].length))});
        }
      }
    }
    writer_cb = state.log_writer_cb;
  }

  if (writer_cb == nullptr) {
    return g_log_writer_default(log_level, fields, n_fields, user_data);
  }
  GLogWriterOutput result = writer_cb(log_level, fields, n_fields, user_data);
  if (result != G_LOG_WRITER_HANDLED) {
    return g_log_writer_default(log_level, fields, n_fields, user_data);
  }
  return result;
}

}  // namespace

void fl_ensure_gtk_init(GLogWriterFunc writer) {
  LogState& state = get_log_state();
  bool needs_init = false;
  {
    std::lock_guard<std::mutex> lock(state.mutex);
    if (!state.gtk_initialized) {
      needs_init = true;
      state.gtk_initialized = true;
    }
  }
  if (needs_init) {
    // Tests must not connect to a Wayland compositor; libwayland is replaced
    // with a mock (see mock_wayland.h) and GDK would be talking to that.
    gdk_set_allowed_backends("x11");
    gtk_init(0, nullptr);
    g_log_set_writer_func(log_writer, nullptr, nullptr);
  }
  std::lock_guard<std::mutex> lock(state.mutex);
  state.received_log_levels = static_cast<GLogLevelFlags>(0x0);
  state.received_logs.clear();
  state.log_writer_cb = writer;
}

void fl_reset_received_gtk_log_levels() {
  LogState& state = get_log_state();
  std::lock_guard<std::mutex> lock(state.mutex);
  state.received_log_levels = static_cast<GLogLevelFlags>(0x0);
  state.received_logs.clear();
}

GLogLevelFlags fl_get_received_gtk_log_levels() {
  LogState& state = get_log_state();
  std::lock_guard<std::mutex> lock(state.mutex);
  return state.received_log_levels;
}

bool fl_has_received_gtk_log_level(GLogLevelFlags level) {
  LogState& state = get_log_state();
  std::lock_guard<std::mutex> lock(state.mutex);
  return (state.received_log_levels & level) != 0;
}

std::vector<std::string> fl_get_received_gtk_log_messages(
    GLogLevelFlags level) {
  LogState& state = get_log_state();
  std::lock_guard<std::mutex> lock(state.mutex);
  std::vector<std::string> messages;
  for (const auto& entry : state.received_logs) {
    if ((entry.level & level) != 0) {
      messages.push_back(entry.message);
    }
  }
  return messages;
}

}  // namespace testing
}  // namespace flutter