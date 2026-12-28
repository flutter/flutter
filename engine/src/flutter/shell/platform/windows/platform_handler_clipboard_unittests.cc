// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifdef NOGDI
#undef NOGDI
#endif

#include <windows.h>

#ifdef ERROR
#undef ERROR
#endif

#include <cstddef>
#include <cstdint>
#include <cstring>
#include <memory>
#include <optional>
#include <string>
#include <string_view>
#include <unordered_map>
#include <utility>
#include <variant>
#include <vector>

#include "flutter/shell/platform/common/client_wrapper/include/flutter/binary_messenger.h"
#include "flutter/shell/platform/common/client_wrapper/include/flutter/method_call.h"
#include "flutter/shell/platform/common/client_wrapper/include/flutter/method_result_functions.h"
#include "flutter/shell/platform/common/json_method_codec.h"
#include "flutter/shell/platform/windows/platform_handler.h"
#include "gtest/gtest.h"
#include "rapidjson/document.h"
#include "rapidjson/rapidjson.h"

namespace flutter {
namespace testing {

namespace {

struct FakeClipboardState {
  int open_error_code = 0;
  int get_error_code = 0;
  int set_error_code = 0;
  std::optional<std::wstring> text;
  std::unordered_map<std::string, std::vector<uint8_t>> data_by_format;
};

class FakeScopedClipboard : public ScopedClipboardInterface {
 public:
  explicit FakeScopedClipboard(FakeClipboardState* state) : state_(state) {}

  int Open(HWND window) override { return state_->open_error_code; }

  bool HasString() override { return state_->text.has_value(); }

  std::variant<std::wstring, int> GetString() override {
    if (state_->get_error_code != 0) {
      return state_->get_error_code;
    }
    return state_->text.value_or(L"");
  }

  int SetString(const std::wstring string) override {
    if (state_->set_error_code != 0) {
      return state_->set_error_code;
    }
    state_->data_by_format.clear();
    state_->text = string;
    return 0;
  }

  bool HasFormat(std::string_view format) override {
    if (format.empty() || format == "text/plain") {
      return HasString();
    }
    return state_->data_by_format.find(std::string(format)) !=
           state_->data_by_format.end();
  }

  std::variant<std::vector<uint8_t>, int> GetBytes(
      std::string_view format) override {
    if (state_->get_error_code != 0) {
      return state_->get_error_code;
    }
    std::unordered_map<std::string, std::vector<uint8_t>>::const_iterator it =
        state_->data_by_format.find(std::string(format));
    if (it == state_->data_by_format.end()) {
      return std::vector<uint8_t>{};
    }
    return it->second;
  }

  int SetBytes(std::string_view format,
               const std::vector<uint8_t>& bytes) override {
    if (state_->set_error_code != 0) {
      return state_->set_error_code;
    }
    state_->text.reset();
    state_->data_by_format.clear();
    state_->data_by_format[std::string(format)] = bytes;
    return 0;
  }

 private:
  FakeClipboardState* state_;
};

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

TEST(PlatformHandlerTest, ClipboardRichDataRoundTrip) {
  FakeClipboardState clipboard_state;
  TestBinaryMessenger messenger;
  PlatformHandler handler(&messenger, nullptr, [&clipboard_state]() {
    return std::make_unique<FakeScopedClipboard>(&clipboard_state);
  });

  // 1. Set PNG bytes on the clipboard via Clipboard.setData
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
  has_args->SetArray();
  has_args->PushBack("image/png", has_args->GetAllocator());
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
  get_args->SetArray();
  get_args->PushBack("image/png", get_args->GetAllocator());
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

TEST(PlatformHandlerTest, ClipboardPlainTextRoundTrip) {
  FakeClipboardState clipboard_state;
  TestBinaryMessenger messenger;
  PlatformHandler handler(&messenger, nullptr, [&clipboard_state]() {
    return std::make_unique<FakeScopedClipboard>(&clipboard_state);
  });

  rapidjson::Document set_args;
  set_args.SetObject();
  set_args.AddMember("text", "Hello Windows Clipboard",
                     set_args.GetAllocator());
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
  EXPECT_EQ(received_text, "Hello Windows Clipboard");
}

TEST(PlatformHandlerTest, ClipboardNonExistentFormatAndErrorBranches) {
  FakeClipboardState clipboard_state;
  TestBinaryMessenger messenger;
  PlatformHandler handler(&messenger, nullptr, [&clipboard_state]() {
    return std::make_unique<FakeScopedClipboard>(&clipboard_state);
  });

  // 1. Non-existent format in Clipboard.hasStrings returns false.
  auto has_missing_args = std::make_unique<rapidjson::Document>();
  has_missing_args->SetString("image/gif");
  std::unique_ptr<std::vector<uint8_t>> encoded_has_missing =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.hasStrings",
                                          std::move(has_missing_args)));

  bool has_gif = true;
  MethodResultFunctions<rapidjson::Document> has_missing_result(
      [&has_gif](const rapidjson::Document* result) {
        if (result && result->IsObject() && result->HasMember("value") &&
            (*result)["value"].IsBool()) {
          has_gif = (*result)["value"].GetBool();
        }
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_has_missing->data(),
      encoded_has_missing->size(),
      [&has_missing_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &has_missing_result);
      });
  EXPECT_FALSE(has_gif);

  // 2. Non-existent format in Clipboard.getData returns null.
  auto get_missing_args = std::make_unique<rapidjson::Document>();
  get_missing_args->SetString("image/gif");
  std::unique_ptr<std::vector<uint8_t>> encoded_get_missing =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.getData",
                                          std::move(get_missing_args)));

  bool missing_succeeded = false;
  bool missing_is_null = false;
  MethodResultFunctions<rapidjson::Document> get_missing_result(
      [&missing_succeeded,
       &missing_is_null](const rapidjson::Document* result) {
        missing_succeeded = true;
        missing_is_null = (result == nullptr || result->IsNull());
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_get_missing->data(),
      encoded_get_missing->size(),
      [&get_missing_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &get_missing_result);
      });
  EXPECT_TRUE(missing_succeeded);
  EXPECT_TRUE(missing_is_null);

  // 3. Invalid argument type in Clipboard.getData returns error.
  auto bad_get_args = std::make_unique<rapidjson::Document>();
  bad_get_args->SetInt(99);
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

  // 4. Non-integer element in Clipboard.setData data array returns error.
  rapidjson::Document bad_set_args;
  bad_set_args.SetObject();
  rapidjson::Document::AllocatorType& allocator = bad_set_args.GetAllocator();
  rapidjson::Value bad_data_array(rapidjson::kArrayType);
  bad_data_array.PushBack("invalid", allocator);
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

  // 5. Clipboard Open failure propagates error in getData, while ACCESS_DENIED
  // (5) in hasStrings returns value=false.
  clipboard_state.open_error_code = 5;
  auto access_denied_args = std::make_unique<rapidjson::Document>();
  access_denied_args->SetString("image/png");
  std::unique_ptr<std::vector<uint8_t>> encoded_access_denied =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.hasStrings",
                                          std::move(access_denied_args)));

  bool access_denied_has_value = true;
  MethodResultFunctions<rapidjson::Document> access_denied_result(
      [&access_denied_has_value](const rapidjson::Document* result) {
        if (result && result->IsObject() && result->HasMember("value") &&
            (*result)["value"].IsBool()) {
          access_denied_has_value = (*result)["value"].GetBool();
        }
      },
      [](const std::string& code, const std::string& message,
         const rapidjson::Document* details) {},
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_access_denied->data(),
      encoded_access_denied->size(),
      [&access_denied_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &access_denied_result);
      });
  EXPECT_FALSE(access_denied_has_value);

  auto open_fail_get_args = std::make_unique<rapidjson::Document>();
  open_fail_get_args->SetString("image/png");
  std::unique_ptr<std::vector<uint8_t>> encoded_open_fail_get =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.getData",
                                          std::move(open_fail_get_args)));

  int reported_open_error = 0;
  MethodResultFunctions<rapidjson::Document> open_fail_get_result(
      [](const rapidjson::Document* result) {},
      [&reported_open_error](const std::string& code,
                             const std::string& message,
                             const rapidjson::Document* details) {
        if (details && details->IsInt()) {
          reported_open_error = details->GetInt();
        }
      },
      []() {});

  messenger.SimulateEngineMessage(
      "flutter/platform", encoded_open_fail_get->data(),
      encoded_open_fail_get->size(),
      [&open_fail_get_result](const uint8_t* reply, size_t reply_size) {
        JsonMethodCodec::GetInstance().DecodeAndProcessResponseEnvelope(
            reply, reply_size, &open_fail_get_result);
      });
  EXPECT_EQ(reported_open_error, 5);
}

TEST(PlatformHandlerTest, ConvertDibToBmpAndStripBmpHeaderRoundTrip) {
  // 1. 24-bpp BI_RGB DIB -> synthesizes 14-byte BITMAPFILEHEADER with bfOffBits
  // = 54.
  BITMAPINFOHEADER bmi24 = {};
  bmi24.biSize = sizeof(BITMAPINFOHEADER);
  bmi24.biWidth = 1;
  bmi24.biHeight = 1;
  bmi24.biPlanes = 1;
  bmi24.biBitCount = 24;
  bmi24.biCompression = BI_RGB;
  std::vector<uint8_t> dib24(sizeof(BITMAPINFOHEADER) + 4, 0);
  memcpy(dib24.data(), &bmi24, sizeof(BITMAPINFOHEADER));
  dib24[sizeof(BITMAPINFOHEADER)] = 0x11;
  dib24[sizeof(BITMAPINFOHEADER) + 1] = 0x22;
  dib24[sizeof(BITMAPINFOHEADER) + 2] = 0x33;

  std::vector<uint8_t> bmp24 = ConvertDibToBmp(dib24.data(), dib24.size());
  ASSERT_EQ(bmp24.size(), sizeof(BITMAPFILEHEADER) + dib24.size());
  BITMAPFILEHEADER header24 = {};
  memcpy(&header24, bmp24.data(), sizeof(BITMAPFILEHEADER));
  EXPECT_EQ(header24.bfType, 0x4D42);
  EXPECT_EQ(header24.bfSize,
            static_cast<DWORD>(sizeof(BITMAPFILEHEADER) + dib24.size()));
  EXPECT_EQ(header24.bfOffBits, static_cast<DWORD>(sizeof(BITMAPFILEHEADER) +
                                                   sizeof(BITMAPINFOHEADER)));

  // Stripping the BMP header yields the exact original DIB payload.
  std::vector<uint8_t> stripped = StripBmpHeaderForDib(bmp24);
  EXPECT_EQ(stripped, dib24);

  // Calling ConvertDibToBmp on data that already has a "BM" header is a no-op.
  EXPECT_EQ(ConvertDibToBmp(bmp24.data(), bmp24.size()), bmp24);

  // 2. 8-bpp indexed DIB -> bfOffBits accounts for 256 RGBQUAD palette entries.
  BITMAPINFOHEADER bmi8 = {};
  bmi8.biSize = sizeof(BITMAPINFOHEADER);
  bmi8.biWidth = 1;
  bmi8.biHeight = 1;
  bmi8.biPlanes = 1;
  bmi8.biBitCount = 8;
  bmi8.biCompression = BI_RGB;
  std::vector<uint8_t> dib8(
      sizeof(BITMAPINFOHEADER) + 256 * sizeof(RGBQUAD) + 4, 0);
  memcpy(dib8.data(), &bmi8, sizeof(BITMAPINFOHEADER));
  std::vector<uint8_t> bmp8 = ConvertDibToBmp(dib8.data(), dib8.size());
  BITMAPFILEHEADER header8 = {};
  memcpy(&header8, bmp8.data(), sizeof(BITMAPFILEHEADER));
  EXPECT_EQ(header8.bfOffBits, static_cast<DWORD>(sizeof(BITMAPFILEHEADER) +
                                                  sizeof(BITMAPINFOHEADER) +
                                                  256 * sizeof(RGBQUAD)));

  // 3. 32-bpp BI_BITFIELDS DIB -> bfOffBits accounts for 3 DWORD color masks.
  BITMAPINFOHEADER bmi_bf = {};
  bmi_bf.biSize = sizeof(BITMAPINFOHEADER);
  bmi_bf.biWidth = 1;
  bmi_bf.biHeight = 1;
  bmi_bf.biPlanes = 1;
  bmi_bf.biBitCount = 32;
  bmi_bf.biCompression = BI_BITFIELDS;
  std::vector<uint8_t> dib_bf(sizeof(BITMAPINFOHEADER) + 3 * sizeof(DWORD) + 4,
                              0);
  memcpy(dib_bf.data(), &bmi_bf, sizeof(BITMAPINFOHEADER));
  std::vector<uint8_t> bmp_bf = ConvertDibToBmp(dib_bf.data(), dib_bf.size());
  BITMAPFILEHEADER header_bf = {};
  memcpy(&header_bf, bmp_bf.data(), sizeof(BITMAPFILEHEADER));
  EXPECT_EQ(header_bf.bfOffBits,
            static_cast<DWORD>(sizeof(BITMAPFILEHEADER) +
                               sizeof(BITMAPINFOHEADER) + 3 * sizeof(DWORD)));

  // 4. Malformed DIB with overflowing biClrUsed returns raw input unchanged.
  BITMAPINFOHEADER bmi_bad = {};
  bmi_bad.biSize = sizeof(BITMAPINFOHEADER);
  bmi_bad.biWidth = 1;
  bmi_bad.biHeight = 1;
  bmi_bad.biPlanes = 1;
  bmi_bad.biBitCount = 8;
  bmi_bad.biClrUsed = 0x40000001u;
  std::vector<uint8_t> dib_bad(sizeof(BITMAPINFOHEADER) + 4, 0);
  memcpy(dib_bad.data(), &bmi_bad, sizeof(BITMAPINFOHEADER));
  EXPECT_EQ(ConvertDibToBmp(dib_bad.data(), dib_bad.size()), dib_bad);
}

TEST(PlatformHandlerTest, ClipboardEmptyBytesPayloadRoundTrip) {
  FakeClipboardState clipboard_state;
  TestBinaryMessenger messenger;
  PlatformHandler handler(&messenger, nullptr, [&clipboard_state]() {
    return std::make_unique<FakeScopedClipboard>(&clipboard_state);
  });

  // Set 0-byte payload via Clipboard.setData.
  rapidjson::Document set_args;
  set_args.SetObject();
  rapidjson::Document::AllocatorType& allocator = set_args.GetAllocator();
  rapidjson::Value empty_data_array(rapidjson::kArrayType);
  set_args.AddMember("data", empty_data_array, allocator);
  set_args.AddMember("format", "application/octet-stream", allocator);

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
  EXPECT_TRUE(clipboard_state.data_by_format.find("application/octet-stream") !=
              clipboard_state.data_by_format.end());
  EXPECT_TRUE(
      clipboard_state.data_by_format["application/octet-stream"].empty());

  auto get_args = std::make_unique<rapidjson::Document>();
  get_args->SetString("application/octet-stream");
  std::unique_ptr<std::vector<uint8_t>> encoded_get =
      JsonMethodCodec::GetInstance().EncodeMethodCall(
          MethodCall<rapidjson::Document>("Clipboard.getData",
                                          std::move(get_args)));

  bool has_data_field = false;
  size_t returned_size = 999;
  MethodResultFunctions<rapidjson::Document> get_result(
      [&has_data_field, &returned_size](const rapidjson::Document* result) {
        if (result && result->IsObject() && result->HasMember("data") &&
            (*result)["data"].IsArray()) {
          has_data_field = true;
          returned_size = (*result)["data"].Size();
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
  EXPECT_TRUE(has_data_field);
  EXPECT_EQ(returned_size, 0u);
}

}  // namespace testing
}  // namespace flutter
