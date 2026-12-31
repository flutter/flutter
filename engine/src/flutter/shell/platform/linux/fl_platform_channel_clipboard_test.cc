// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/linux/fl_platform_channel.h"

#include <gio/gio.h>
#include <glib-object.h>
#include <glib.h>

#include <cstdint>
#include <cstring>
#include <map>
#include <string>
#include <utility>
#include <vector>

#include "flutter/shell/platform/linux/fl_binary_messenger_private.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_json_method_codec.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_method_channel.h"
#include "flutter/shell/platform/linux/public/flutter_linux/fl_value.h"
#include "flutter/shell/platform/linux/testing/fl_mock_binary_messenger.h"
#include "gtest/gtest.h"

namespace {

struct MockClipboardState {
  std::string text;
  std::map<std::string, std::vector<uint8_t>> data_by_format;
};

static FlMethodResponse* mock_clipboard_set_data(FlMethodCall* method_call,
                                                 const gchar* text,
                                                 gpointer user_data) {
  auto* state = static_cast<MockClipboardState*>(user_data);
  state->text.clear();
  state->data_by_format.clear();
  if (text != nullptr) {
    state->text = text;
  }
  FlValue* args = fl_method_call_get_args(method_call);
  if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* data_value = fl_value_lookup_string(args, "data");
    FlValue* format_value = fl_value_lookup_string(args, "format");
    const gchar* format =
        (format_value != nullptr &&
         fl_value_get_type(format_value) == FL_VALUE_TYPE_STRING)
            ? fl_value_get_string(format_value)
            : "application/octet-stream";
    if (data_value != nullptr) {
      std::vector<uint8_t> bytes;
      if (fl_value_get_type(data_value) == FL_VALUE_TYPE_UINT8_LIST) {
        const uint8_t* ptr = fl_value_get_uint8_list(data_value);
        bytes.assign(ptr, ptr + fl_value_get_length(data_value));
      } else if (fl_value_get_type(data_value) == FL_VALUE_TYPE_LIST) {
        for (size_t i = 0; i < fl_value_get_length(data_value); i++) {
          FlValue* elem = fl_value_get_list_value(data_value, i);
          if (fl_value_get_type(elem) == FL_VALUE_TYPE_INT) {
            bytes.push_back(
                static_cast<uint8_t>(fl_value_get_int(elem) & 0xFF));
          }
        }
      }
      state->data_by_format[format] = std::move(bytes);
    }
  }
  return FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
}

static FlMethodResponse* mock_clipboard_set_bytes(FlMethodCall* method_call,
                                                  const uint8_t* data,
                                                  size_t data_length,
                                                  const gchar* format,
                                                  gpointer user_data) {
  auto* state = static_cast<MockClipboardState*>(user_data);
  state->text.clear();
  state->data_by_format.clear();
  state->data_by_format[format != nullptr ? format
                                          : "application/octet-stream"] =
      std::vector<uint8_t>(data, data + data_length);
  return FL_METHOD_RESPONSE(fl_method_success_response_new(nullptr));
}

static FlMethodResponse* mock_clipboard_get_data(FlMethodCall* method_call,
                                                 const gchar* format,
                                                 gpointer user_data) {
  auto* state = static_cast<MockClipboardState*>(user_data);
  if (strcmp(format, "text/plain") == 0) {
    fl_platform_channel_respond_clipboard_get_data(
        method_call, state->text.empty() ? nullptr : state->text.c_str());
    return nullptr;
  }
  auto it = state->data_by_format.find(format);
  if (it != state->data_by_format.end()) {
    fl_platform_channel_respond_clipboard_get_bytes(
        method_call, it->second.data(), it->second.size());
  } else {
    fl_platform_channel_respond_clipboard_get_bytes(method_call, nullptr, 0);
  }
  return nullptr;
}

static FlMethodResponse* mock_clipboard_has_strings(FlMethodCall* method_call,
                                                    gpointer user_data) {
  auto* state = static_cast<MockClipboardState*>(user_data);
  const gchar* format = "text/plain";
  FlValue* args = fl_method_call_get_args(method_call);
  if (args != nullptr && fl_value_get_type(args) == FL_VALUE_TYPE_MAP) {
    FlValue* format_value = fl_value_lookup_string(args, "format");
    if (format_value != nullptr &&
        fl_value_get_type(format_value) == FL_VALUE_TYPE_STRING) {
      format = fl_value_get_string(format_value);
    }
  } else if (args != nullptr &&
             fl_value_get_type(args) == FL_VALUE_TYPE_STRING) {
    format = fl_value_get_string(args);
  }

  gboolean has_data = FALSE;
  if (strcmp(format, "text/plain") == 0) {
    has_data = !state->text.empty();
  } else {
    auto it = state->data_by_format.find(format);
    has_data = (it != state->data_by_format.end() && !it->second.empty());
  }
  fl_platform_channel_respond_clipboard_has_strings(method_call, has_data);
  return nullptr;
}

static FlPlatformChannelVTable mock_vtable = {
    .clipboard_set_data = mock_clipboard_set_data,
    .clipboard_get_data = mock_clipboard_get_data,
    .clipboard_has_strings = mock_clipboard_has_strings,
    .clipboard_set_bytes = mock_clipboard_set_bytes,
};

}  // namespace

TEST(FlPlatformChannelTest, ClipboardRichDataRoundTrip) {
  g_autoptr(FlMockBinaryMessenger) messenger = fl_mock_binary_messenger_new();
  MockClipboardState state;
  g_autoptr(FlPlatformChannel) channel = fl_platform_channel_new(
      FL_BINARY_MESSENGER(messenger), &mock_vtable, &state);
  EXPECT_NE(channel, nullptr);

  const uint8_t png_bytes[] = {0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A};
  g_autoptr(FlValue) set_args = fl_value_new_map();
  fl_value_set_string_take(
      set_args, "data", fl_value_new_uint8_list(png_bytes, sizeof(png_bytes)));
  fl_value_set_string_take(set_args, "format",
                           fl_value_new_string("image/png"));

  bool set_called = false;
  fl_mock_binary_messenger_invoke_json_method(
      messenger, "flutter/platform", "Clipboard.setData", set_args,
      [](FlMockBinaryMessenger* messenger, FlMethodResponse* response,
         gpointer user_data) {
        *static_cast<bool*>(user_data) = true;
        EXPECT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
      },
      &set_called);
  EXPECT_TRUE(set_called);

  g_autoptr(FlValue) has_png_args = fl_value_new_map();
  fl_value_set_string_take(has_png_args, "format",
                           fl_value_new_string("image/png"));
  bool has_png_called = false;
  fl_mock_binary_messenger_invoke_json_method(
      messenger, "flutter/platform", "Clipboard.hasStrings", has_png_args,
      [](FlMockBinaryMessenger* messenger, FlMethodResponse* response,
         gpointer user_data) {
        *static_cast<bool*>(user_data) = true;
        ASSERT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
        FlValue* result = fl_method_success_response_get_result(
            FL_METHOD_SUCCESS_RESPONSE(response));
        ASSERT_NE(result, nullptr);
        ASSERT_EQ(fl_value_get_type(result), FL_VALUE_TYPE_MAP);
        FlValue* has_strings_value = fl_value_lookup_string(result, "value");
        ASSERT_NE(has_strings_value, nullptr);
        EXPECT_TRUE(fl_value_get_bool(has_strings_value));
      },
      &has_png_called);
  EXPECT_TRUE(has_png_called);

  g_autoptr(FlValue) get_args = fl_value_new_string("image/png");
  bool get_called = false;
  fl_mock_binary_messenger_invoke_json_method(
      messenger, "flutter/platform", "Clipboard.getData", get_args,
      [](FlMockBinaryMessenger* messenger, FlMethodResponse* response,
         gpointer user_data) {
        *static_cast<bool*>(user_data) = true;
        ASSERT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
        FlValue* result = fl_method_success_response_get_result(
            FL_METHOD_SUCCESS_RESPONSE(response));
        ASSERT_NE(result, nullptr);
        ASSERT_EQ(fl_value_get_type(result), FL_VALUE_TYPE_MAP);
        FlValue* data = fl_value_lookup_string(result, "data");
        ASSERT_NE(data, nullptr);
        ASSERT_EQ(fl_value_get_type(data), FL_VALUE_TYPE_LIST);
        ASSERT_EQ(fl_value_get_length(data), 8u);
        const uint8_t expected[] = {0x89, 0x50, 0x4E, 0x47,
                                    0x0D, 0x0A, 0x1A, 0x0A};
        for (size_t i = 0; i < 8; i++) {
          FlValue* elem = fl_value_get_list_value(data, i);
          ASSERT_EQ(fl_value_get_type(elem), FL_VALUE_TYPE_INT);
          EXPECT_EQ(static_cast<uint8_t>(fl_value_get_int(elem)), expected[i]);
        }
      },
      &get_called);
  EXPECT_TRUE(get_called);
}

TEST(FlPlatformChannelTest, ClipboardPlainTextRoundTrip) {
  g_autoptr(FlMockBinaryMessenger) messenger = fl_mock_binary_messenger_new();
  MockClipboardState state;
  g_autoptr(FlPlatformChannel) channel = fl_platform_channel_new(
      FL_BINARY_MESSENGER(messenger), &mock_vtable, &state);
  EXPECT_NE(channel, nullptr);

  g_autoptr(FlValue) set_args = fl_value_new_map();
  fl_value_set_string_take(set_args, "text",
                           fl_value_new_string("Hello Linux GTK"));

  bool set_called = false;
  fl_mock_binary_messenger_invoke_json_method(
      messenger, "flutter/platform", "Clipboard.setData", set_args,
      [](FlMockBinaryMessenger* messenger, FlMethodResponse* response,
         gpointer user_data) {
        *static_cast<bool*>(user_data) = true;
        EXPECT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
      },
      &set_called);
  EXPECT_TRUE(set_called);

  g_autoptr(FlValue) get_args = fl_value_new_string("text/plain");
  bool get_called = false;
  fl_mock_binary_messenger_invoke_json_method(
      messenger, "flutter/platform", "Clipboard.getData", get_args,
      [](FlMockBinaryMessenger* messenger, FlMethodResponse* response,
         gpointer user_data) {
        *static_cast<bool*>(user_data) = true;
        ASSERT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
        FlValue* result = fl_method_success_response_get_result(
            FL_METHOD_SUCCESS_RESPONSE(response));
        ASSERT_NE(result, nullptr);
        ASSERT_EQ(fl_value_get_type(result), FL_VALUE_TYPE_MAP);
        FlValue* text = fl_value_lookup_string(result, "text");
        ASSERT_NE(text, nullptr);
        EXPECT_STREQ(fl_value_get_string(text), "Hello Linux GTK");
      },
      &get_called);
  EXPECT_TRUE(get_called);
}

TEST(FlPlatformChannelTest, ClipboardReadOnlyImageFormatGifRoundTrip) {
  g_autoptr(FlMockBinaryMessenger) messenger = fl_mock_binary_messenger_new();
  MockClipboardState state;
  g_autoptr(FlPlatformChannel) channel = fl_platform_channel_new(
      FL_BINARY_MESSENGER(messenger), &mock_vtable, &state);
  EXPECT_NE(channel, nullptr);

  const uint8_t gif_bytes[] = {'G', 'I', 'F', '8', '9', 'a'};
  g_autoptr(FlValue) set_args = fl_value_new_map();
  fl_value_set_string_take(
      set_args, "data", fl_value_new_uint8_list(gif_bytes, sizeof(gif_bytes)));
  fl_value_set_string_take(set_args, "format",
                           fl_value_new_string("image/gif"));

  bool set_called = false;
  fl_mock_binary_messenger_invoke_json_method(
      messenger, "flutter/platform", "Clipboard.setData", set_args,
      [](FlMockBinaryMessenger* messenger, FlMethodResponse* response,
         gpointer user_data) {
        *static_cast<bool*>(user_data) = true;
        EXPECT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
      },
      &set_called);
  EXPECT_TRUE(set_called);

  g_autoptr(FlValue) has_gif_args = fl_value_new_string("image/gif");
  bool has_gif_called = false;
  fl_mock_binary_messenger_invoke_json_method(
      messenger, "flutter/platform", "Clipboard.hasStrings", has_gif_args,
      [](FlMockBinaryMessenger* messenger, FlMethodResponse* response,
         gpointer user_data) {
        *static_cast<bool*>(user_data) = true;
        ASSERT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
        FlValue* result = fl_method_success_response_get_result(
            FL_METHOD_SUCCESS_RESPONSE(response));
        ASSERT_NE(result, nullptr);
        FlValue* has_strings_value = fl_value_lookup_string(result, "value");
        ASSERT_NE(has_strings_value, nullptr);
        EXPECT_TRUE(fl_value_get_bool(has_strings_value));
      },
      &has_gif_called);
  EXPECT_TRUE(has_gif_called);

  g_autoptr(FlValue) get_args = fl_value_new_string("image/gif");
  bool get_called = false;
  fl_mock_binary_messenger_invoke_json_method(
      messenger, "flutter/platform", "Clipboard.getData", get_args,
      [](FlMockBinaryMessenger* messenger, FlMethodResponse* response,
         gpointer user_data) {
        *static_cast<bool*>(user_data) = true;
        ASSERT_TRUE(FL_IS_METHOD_SUCCESS_RESPONSE(response));
        FlValue* result = fl_method_success_response_get_result(
            FL_METHOD_SUCCESS_RESPONSE(response));
        ASSERT_NE(result, nullptr);
        FlValue* data = fl_value_lookup_string(result, "data");
        ASSERT_NE(data, nullptr);
        ASSERT_EQ(fl_value_get_length(data), 6u);
        const uint8_t expected[] = {'G', 'I', 'F', '8', '9', 'a'};
        for (size_t i = 0; i < 6; i++) {
          EXPECT_EQ(static_cast<uint8_t>(
                        fl_value_get_int(fl_value_get_list_value(data, i))),
                    expected[i]);
        }
      },
      &get_called);
  EXPECT_TRUE(get_called);
}
