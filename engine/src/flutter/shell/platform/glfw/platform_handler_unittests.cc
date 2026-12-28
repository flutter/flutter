// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <cstddef>
#include <cstdint>
#include <memory>
#include <string>
#include <unordered_map>
#include <utility>
#include <vector>

#include <GLFW/glfw3.h>
#include "flutter/shell/platform/common/client_wrapper/include/flutter/binary_messenger.h"
#include "flutter/shell/platform/common/client_wrapper/include/flutter/method_call.h"
#include "flutter/shell/platform/common/client_wrapper/include/flutter/method_result_functions.h"
#include "flutter/shell/platform/common/json_method_codec.h"
#include "flutter/shell/platform/glfw/platform_handler.h"
#include "gtest/gtest.h"
#include "rapidjson/document.h"
#include "rapidjson/rapidjson.h"

namespace {
std::string& GlfwClipboardString() {
  static auto* const clipboard = new std::string();
  return *clipboard;
}
}  // namespace

extern "C" {
const char* glfwGetClipboardString(GLFWwindow* window) {
  const std::string& clipboard = GlfwClipboardString();
  return clipboard.empty() ? nullptr : clipboard.c_str();
}

void glfwSetClipboardString(GLFWwindow* window, const char* string) {
  GlfwClipboardString() = string ? string : "";
}
}  // extern "C"

namespace flutter {
namespace testing {

namespace {

class TestBinaryMessenger : public BinaryMessenger {
 public:
  void Send(const std::string& channel,
            const uint8_t* message,
            size_t message_size,
            BinaryReply reply = nullptr) const override {}

  void SetMessageHandler(const std::string& channel,
                         BinaryMessageHandler handler) override {
    handlers_[channel] = std::move(handler);
  }

  bool SimulateEngineMessage(const std::string& channel,
                             const uint8_t* message,
                             size_t message_size,
                             BinaryReply reply) {
    std::unordered_map<std::string, BinaryMessageHandler>::iterator it =
        handlers_.find(channel);
    if (it == handlers_.end() || !it->second) {
      return false;
    }
    it->second(message, message_size, std::move(reply));
    return true;
  }

 private:
  std::unordered_map<std::string, BinaryMessageHandler> handlers_;
};

}  // namespace

TEST(GlfwPlatformHandlerTest, ClipboardRichDataRoundTrip) {
  TestBinaryMessenger messenger;
  GLFWwindow* fake_window = reinterpret_cast<GLFWwindow*>(1);
  PlatformHandler handler(&messenger, fake_window);

  // 1. Set PNG bytes on clipboard
  rapidjson::Document set_args;
  set_args.SetObject();
  rapidjson::Document::AllocatorType& allocator = set_args.GetAllocator();
  rapidjson::Value data_array(rapidjson::kArrayType);
  const std::vector<uint8_t> kPngBytes = {137, 80, 78, 71, 13, 10, 26, 10};
  for (uint8_t b : kPngBytes) {
    data_array.PushBack(b, allocator);
  }
  set_args.AddMember("data", data_array, allocator);
  set_args.AddMember("format", "image/png", allocator);

  std::unique_ptr<std::vector<uint8_t>> encoded_set =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>(
              "Clipboard.setData",
              std::make_unique<rapidjson::Document>(std::move(set_args))));

  bool set_succeeded = false;
  MethodResultFunctions<rapidjson::Document> set_result(
      [&set_succeeded](const rapidjson::Document* result) {
        set_succeeded = true;
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_set->data(), encoded_set->size(),
      [&set_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &set_result);
      });
  EXPECT_TRUE(set_succeeded);

  // 2. Check Clipboard.hasStrings with "image/png"
  auto has_args = std::make_unique<rapidjson::Document>();
  has_args->SetString("image/png");
  std::unique_ptr<std::vector<uint8_t>> encoded_has =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.hasStrings",
                                          std::move(has_args)));

  bool has_data = false;
  MethodResultFunctions<rapidjson::Document> has_result(
      [&has_data](const rapidjson::Document* result) {
        if (result && result->IsObject() && result->HasMember("value") &&
            (*result)["value"].IsBool()) {
          has_data = (*result)["value"].GetBool();
        }
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_has->data(), encoded_has->size(),
      [&has_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &has_result);
      });
  EXPECT_TRUE(has_data);

  // 3. Get PNG bytes via Clipboard.getData("image/png")
  auto get_args = std::make_unique<rapidjson::Document>();
  get_args->SetString("image/png");
  std::unique_ptr<std::vector<uint8_t>> encoded_get =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.getData",
                                          std::move(get_args)));

  std::vector<uint8_t> received_bytes;
  std::string received_format;
  MethodResultFunctions<rapidjson::Document> get_result(
      [&received_bytes, &received_format](const rapidjson::Document* result) {
        if (result && result->IsObject()) {
          if (result->HasMember("format") && (*result)["format"].IsString()) {
            received_format = (*result)["format"].GetString();
          }
          if (result->HasMember("data") && (*result)["data"].IsArray()) {
            for (const rapidjson::Value& elem : (*result)["data"].GetArray()) {
              received_bytes.push_back(static_cast<uint8_t>(elem.GetInt()));
            }
          }
        }
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_get->data(), encoded_get->size(),
      [&get_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &get_result);
      });
  EXPECT_EQ(received_format, "image/png");
  EXPECT_EQ(received_bytes, kPngBytes);
}

TEST(GlfwPlatformHandlerTest, ClipboardPlainTextRoundTrip) {
  GlfwClipboardString().clear();
  TestBinaryMessenger messenger;
  GLFWwindow* fake_window = reinterpret_cast<GLFWwindow*>(1);
  PlatformHandler handler(&messenger, fake_window);

  rapidjson::Document set_args;
  set_args.SetObject();
  set_args.AddMember("text", "Hello GLFW Clipboard", set_args.GetAllocator());
  std::unique_ptr<std::vector<uint8_t>> encoded_set =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>(
              "Clipboard.setData",
              std::make_unique<rapidjson::Document>(std::move(set_args))));

  bool set_succeeded = false;
  MethodResultFunctions<rapidjson::Document> set_result(
      [&set_succeeded](const rapidjson::Document* result) {
        set_succeeded = true;
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_set->data(), encoded_set->size(),
      [&set_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &set_result);
      });
  EXPECT_TRUE(set_succeeded);

  auto has_args = std::make_unique<rapidjson::Document>();
  has_args->SetString("text/plain");
  std::unique_ptr<std::vector<uint8_t>> encoded_has =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.hasStrings",
                                          std::move(has_args)));

  bool has_strings = false;
  MethodResultFunctions<rapidjson::Document> has_result(
      [&has_strings](const rapidjson::Document* result) {
        if (result && result->IsObject() && result->HasMember("value") &&
            (*result)["value"].IsBool()) {
          has_strings = (*result)["value"].GetBool();
        }
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_has->data(), encoded_has->size(),
      [&has_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &has_result);
      });
  EXPECT_TRUE(has_strings);

  auto get_args = std::make_unique<rapidjson::Document>();
  get_args->SetString("text/plain");
  std::unique_ptr<std::vector<uint8_t>> encoded_get =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.getData",
                                          std::move(get_args)));

  std::string received_text;
  MethodResultFunctions<rapidjson::Document> get_result(
      [&received_text](const rapidjson::Document* result) {
        if (result && result->IsObject() && result->HasMember("text") &&
            (*result)["text"].IsString()) {
          received_text = (*result)["text"].GetString();
        }
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_get->data(), encoded_get->size(),
      [&get_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &get_result);
      });
  EXPECT_EQ(received_text, "Hello GLFW Clipboard");
}

TEST(GlfwPlatformHandlerTest, ClipboardNonExistentFormatAndErrorBranches) {
  TestBinaryMessenger messenger;
  GLFWwindow* fake_window = reinterpret_cast<GLFWwindow*>(1);
  PlatformHandler handler(&messenger, fake_window);

  // 1. Non-existent format lookup returns null/empty document.
  auto missing_args = std::make_unique<rapidjson::Document>();
  missing_args->SetString("image/gif");
  std::unique_ptr<std::vector<uint8_t>> encoded_missing =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.getData",
                                          std::move(missing_args)));

  bool missing_succeeded = false;
  bool missing_is_null = false;
  MethodResultFunctions<rapidjson::Document> missing_result(
      [&missing_succeeded,
       &missing_is_null](const rapidjson::Document* result) {
        missing_succeeded = true;
        missing_is_null = (result == nullptr || result->IsNull());
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_missing->data(), encoded_missing->size(),
      [&missing_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &missing_result);
      });
  EXPECT_TRUE(missing_succeeded);
  EXPECT_TRUE(missing_is_null);

  // 2. Invalid format argument type in Clipboard.getData returns an error.
  auto bad_get_args = std::make_unique<rapidjson::Document>();
  bad_get_args->SetInt(42);
  std::unique_ptr<std::vector<uint8_t>> encoded_bad_get =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.getData",
                                          std::move(bad_get_args)));

  std::string get_error_code;
  MethodResultFunctions<rapidjson::Document> bad_get_result(
      [](const rapidjson::Document* result) {},
      [&get_error_code](const std::string& code, const std::string& message,
                        const rapidjson::Document* details) {
        get_error_code = code;
      },
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_bad_get->data(), encoded_bad_get->size(),
      [&bad_get_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &bad_get_result);
      });
  EXPECT_FALSE(get_error_code.empty());

  // 3. Invalid non-integer element in Clipboard.setData data array returns an
  // error.
  rapidjson::Document bad_set_args;
  bad_set_args.SetObject();
  rapidjson::Document::AllocatorType& allocator = bad_set_args.GetAllocator();
  rapidjson::Value bad_data_array(rapidjson::kArrayType);
  bad_data_array.PushBack("not-a-byte", allocator);
  bad_set_args.AddMember("data", bad_data_array, allocator);
  bad_set_args.AddMember("format", "image/png", allocator);
  std::unique_ptr<std::vector<uint8_t>> encoded_bad_set =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>(
              "Clipboard.setData",
              std::make_unique<rapidjson::Document>(std::move(bad_set_args))));

  std::string set_error_code;
  MethodResultFunctions<rapidjson::Document> bad_set_result(
      [](const rapidjson::Document* result) {},
      [&set_error_code](const std::string& code, const std::string& message,
                        const rapidjson::Document* details) {
        set_error_code = code;
      },
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_bad_set->data(), encoded_bad_set->size(),
      [&bad_set_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &bad_set_result);
      });
  EXPECT_FALSE(set_error_code.empty());
}

TEST(GlfwPlatformHandlerTest, ClipboardSynchronizesSystemTextWithRichData) {
  GlfwClipboardString() = "stale clipboard text";
  TestBinaryMessenger messenger;
  GLFWwindow* fake_window = reinterpret_cast<GLFWwindow*>(1);
  PlatformHandler handler(&messenger, fake_window);

  // 1. Setting binary-only data clears stale GLFW plain text.
  {
    rapidjson::Document set_args;
    set_args.SetObject();
    auto& allocator = set_args.GetAllocator();
    rapidjson::Value data_array(rapidjson::kArrayType);
    data_array.PushBack(137, allocator);
    data_array.PushBack(80, allocator);
    set_args.AddMember("data", data_array, allocator);
    set_args.AddMember("format", "image/png", allocator);

    auto encoded_set = JsonMethodCodec::GetInstance().EncodeMethodCall(
        MethodCall<rapidjson::Document>(
            "Clipboard.setData",
            std::make_unique<rapidjson::Document>(std::move(set_args))));
    MethodResultFunctions<rapidjson::Document> set_result(
        [](const rapidjson::Document*) {},
        [](const std::string&, const std::string&, const rapidjson::Document*) {
        },
        []() {});
    messenger.SimulateEngineMessage(
        "flutter/platform", encoded_set->data(), encoded_set->size(),
        [&set_result](const uint8_t* reply, size_t reply_size) {
          JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
              reply, reply_size, &set_result);
        });

    auto has_args = std::make_unique<rapidjson::Document>();
    has_args->SetString("text/plain");
    auto encoded_has = JsonMethodCodec::GetInstance().EncodeMethodCall(
        MethodCall<rapidjson::Document>("Clipboard.hasStrings",
                                        std::move(has_args)));
    bool has_plain_text = true;
    MethodResultFunctions<rapidjson::Document> has_result(
        [&has_plain_text](const rapidjson::Document* result) {
          if (result && result->IsObject() && result->HasMember("value")) {
            has_plain_text = (*result)["value"].GetBool();
          }
        },
        [](const std::string&, const std::string&, const rapidjson::Document*) {
        },
        []() {});
    messenger.SimulateEngineMessage(
        "flutter/platform", encoded_has->data(), encoded_has->size(),
        [&has_result](const uint8_t* reply, size_t reply_size) {
          JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
              reply, reply_size, &has_result);
        });
    EXPECT_FALSE(has_plain_text);
  }

  // 2. Setting data bytes for text/plain updates GLFW system clipboard string.
  {
    rapidjson::Document set_args;
    set_args.SetObject();
    auto& allocator = set_args.GetAllocator();
    rapidjson::Value data_array(rapidjson::kArrayType);
    const std::string kPlain = "UTF8 bytes plain";
    for (char c : kPlain) {
      data_array.PushBack(static_cast<uint8_t>(c), allocator);
    }
    set_args.AddMember("data", data_array, allocator);
    set_args.AddMember("format", "text/plain", allocator);

    auto encoded_set = JsonMethodCodec::GetInstance().EncodeMethodCall(
        MethodCall<rapidjson::Document>(
            "Clipboard.setData",
            std::make_unique<rapidjson::Document>(std::move(set_args))));
    MethodResultFunctions<rapidjson::Document> set_result(
        [](const rapidjson::Document*) {},
        [](const std::string&, const std::string&, const rapidjson::Document*) {
        },
        []() {});
    messenger.SimulateEngineMessage(
        "flutter/platform", encoded_set->data(), encoded_set->size(),
        [&set_result](const uint8_t* reply, size_t reply_size) {
          JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
              reply, reply_size, &set_result);
        });

    auto get_args = std::make_unique<rapidjson::Document>();
    get_args->SetString("text/plain");
    auto encoded_get = JsonMethodCodec::GetInstance().EncodeMethodCall(
        MethodCall<rapidjson::Document>("Clipboard.getData",
                                        std::move(get_args)));
    std::string received_text;
    MethodResultFunctions<rapidjson::Document> get_result(
        [&received_text](const rapidjson::Document* result) {
          if (result && result->IsObject() && result->HasMember("text")) {
            received_text = (*result)["text"].GetString();
          }
        },
        [](const std::string&, const std::string&, const rapidjson::Document*) {
        },
        []() {});
    messenger.SimulateEngineMessage(
        "flutter/platform", encoded_get->data(), encoded_get->size(),
        [&get_result](const uint8_t* reply, size_t reply_size) {
          JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
              reply, reply_size, &get_result);
        });
    EXPECT_EQ(received_text, kPlain);
  }

  // 3. Setting binary data WITH fallback text preserves both representations.
  {
    rapidjson::Document set_args;
    set_args.SetObject();
    auto& allocator = set_args.GetAllocator();
    rapidjson::Value data_array(rapidjson::kArrayType);
    data_array.PushBack(0x89, allocator);
    data_array.PushBack(0x50, allocator);
    set_args.AddMember("data", data_array, allocator);
    set_args.AddMember("format", "image/png", allocator);
    set_args.AddMember("text", "Alt caption", allocator);

    auto encoded_set = JsonMethodCodec::GetInstance().EncodeMethodCall(
        MethodCall<rapidjson::Document>(
            "Clipboard.setData",
            std::make_unique<rapidjson::Document>(std::move(set_args))));
    MethodResultFunctions<rapidjson::Document> set_result(
        [](const rapidjson::Document*) {},
        [](const std::string&, const std::string&, const rapidjson::Document*) {
        },
        []() {});
    messenger.SimulateEngineMessage(
        "flutter/platform", encoded_set->data(), encoded_set->size(),
        [&set_result](const uint8_t* reply, size_t reply_size) {
          JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
              reply, reply_size, &set_result);
        });

    EXPECT_EQ(GlfwClipboardString(), "Alt caption");
  }
}

}  // namespace testing
}  // namespace flutter
