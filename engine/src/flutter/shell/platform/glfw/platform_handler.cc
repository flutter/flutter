// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/glfw/platform_handler.h"

#include <cstdint>
#include <cstring>
#include <string>
#include <utility>
#include <vector>

#include "flutter/shell/platform/common/json_method_codec.h"
#include "rapidjson/document.h"

static constexpr char kChannelName[] = "flutter/platform";

static constexpr char kGetClipboardDataMethod[] = "Clipboard.getData";
static constexpr char kSetClipboardDataMethod[] = "Clipboard.setData";
static constexpr char kHasStringsClipboardMethod[] = "Clipboard.hasStrings";
static constexpr char kSystemNavigatorPopMethod[] = "SystemNavigator.pop";

static constexpr char kTextPlainFormat[] = "text/plain";
static constexpr char kTextKey[] = "text";
static constexpr char kDataKey[] = "data";
static constexpr char kFormatKey[] = "format";
static constexpr char kValueKey[] = "value";

static constexpr char kNoWindowError[] = "Missing window error";
static constexpr char kUnknownClipboardFormatError[] =
    "Unknown clipboard format error";

namespace flutter {

PlatformHandler::PlatformHandler(flutter::BinaryMessenger* messenger,
                                 GLFWwindow* window)
    : channel_(std::make_unique<flutter::MethodChannel<rapidjson::Document>>(
          messenger,
          kChannelName,
          &flutter::JsonMethodCodec::GetInstance())),
      window_(window) {
  channel_->SetMethodCallHandler(
      [this](
          const flutter::MethodCall<rapidjson::Document>& call,
          std::unique_ptr<flutter::MethodResult<rapidjson::Document>> result) {
        HandleMethodCall(call, std::move(result));
      });
}

void PlatformHandler::HandleMethodCall(
    const flutter::MethodCall<rapidjson::Document>& method_call,
    std::unique_ptr<flutter::MethodResult<rapidjson::Document>> result) {
  const std::string& method = method_call.method_name();

  if (method.compare(kGetClipboardDataMethod) == 0) {
    if (!window_) {
      result->Error(kNoWindowError,
                    "Clipboard is not available in GLFW headless mode.");
      return;
    }
    std::string format_str = kTextPlainFormat;
    if (method_call.arguments() && !method_call.arguments()->IsNull()) {
      const rapidjson::Value& arg = *method_call.arguments();
      if (arg.IsString()) {
        format_str = std::string(arg.GetString(), arg.GetStringLength());
      } else if (arg.IsArray() && !arg.Empty() && arg[0].IsString()) {
        format_str = std::string(arg[0].GetString(), arg[0].GetStringLength());
      } else {
        result->Error(kUnknownClipboardFormatError,
                      "Invalid clipboard format argument.");
        return;
      }
    }

    if (format_str.empty() || format_str == kTextPlainFormat) {
      const char* clipboard_data = glfwGetClipboardString(window_);
      if (clipboard_data == nullptr) {
        result->Error(kUnknownClipboardFormatError,
                      "Failed to retrieve clipboard data from GLFW api.");
        return;
      }
      rapidjson::Document document;
      document.SetObject();
      rapidjson::Document::AllocatorType& allocator = document.GetAllocator();
      document.AddMember(rapidjson::Value(kTextKey, allocator),
                         rapidjson::Value(clipboard_data, allocator),
                         allocator);
      result->Success(document);
      return;
    }

    auto it = clipboard_data_.find(format_str);
    if (it == clipboard_data_.end()) {
      result->Success(rapidjson::Document());
      return;
    }
    rapidjson::Document document;
    document.SetObject();
    rapidjson::Document::AllocatorType& allocator = document.GetAllocator();
    rapidjson::Value data_array(rapidjson::kArrayType);
    data_array.Reserve(static_cast<rapidjson::SizeType>(it->second.size()),
                       allocator);
    for (uint8_t byte : it->second) {
      data_array.PushBack(static_cast<int>(byte), allocator);
    }
    document.AddMember(rapidjson::Value(kDataKey, allocator), data_array,
                       allocator);
    document.AddMember(rapidjson::Value(kFormatKey, allocator),
                       rapidjson::Value(format_str.c_str(), allocator),
                       allocator);
    result->Success(document);
  } else if (method == kHasStringsClipboardMethod) {
    if (!window_) {
      result->Error(kNoWindowError,
                    "Clipboard is not available in GLFW headless mode.");
      return;
    }
    std::string format_str = kTextPlainFormat;
    if (method_call.arguments() && !method_call.arguments()->IsNull()) {
      const rapidjson::Value& arg = *method_call.arguments();
      if (arg.IsString()) {
        format_str = std::string(arg.GetString(), arg.GetStringLength());
      } else if (arg.IsArray() && !arg.Empty() && arg[0].IsString()) {
        format_str = std::string(arg[0].GetString(), arg[0].GetStringLength());
      }
    }
    bool has_data = false;
    if (format_str.empty() || format_str == kTextPlainFormat) {
      const char* clipboard_data = glfwGetClipboardString(window_);
      has_data = clipboard_data != nullptr && strlen(clipboard_data) > 0;
    } else {
      auto it = clipboard_data_.find(format_str);
      has_data = it != clipboard_data_.end() && !it->second.empty();
    }
    rapidjson::Document document;
    document.SetObject();
    rapidjson::Document::AllocatorType& allocator = document.GetAllocator();
    document.AddMember(rapidjson::Value(kValueKey, allocator),
                       rapidjson::Value(has_data), allocator);
    result->Success(document);
  } else if (method.compare(kSetClipboardDataMethod) == 0) {
    if (!window_) {
      result->Error(kNoWindowError,
                    "Clipboard is not available in GLFW headless mode.");
      return;
    }
    if (!method_call.arguments() || !method_call.arguments()->IsObject()) {
      result->Error(kUnknownClipboardFormatError,
                    "Missing clipboard data object.");
      return;
    }
    const rapidjson::Value& document = *method_call.arguments();
    std::string format_str = kTextPlainFormat;
    rapidjson::Value::ConstMemberIterator format_itr =
        document.FindMember(kFormatKey);
    if (format_itr != document.MemberEnd() && format_itr->value.IsString()) {
      format_str = std::string(format_itr->value.GetString(),
                               format_itr->value.GetStringLength());
    }
    rapidjson::Value::ConstMemberIterator text_itr =
        document.FindMember(kTextKey);
    const bool has_text =
        text_itr != document.MemberEnd() && text_itr->value.IsString();
    rapidjson::Value::ConstMemberIterator data_itr =
        document.FindMember(kDataKey);
    if (data_itr != document.MemberEnd() && data_itr->value.IsArray()) {
      std::vector<uint8_t> bytes;
      bytes.reserve(data_itr->value.Size());
      for (const auto& elem : data_itr->value.GetArray()) {
        if (!elem.IsInt()) {
          result->Error(kUnknownClipboardFormatError,
                        "Invalid byte in clipboard data array.");
          return;
        }
        bytes.push_back(static_cast<uint8_t>(elem.GetInt() & 0xFF));
      }
      clipboard_data_.clear();
      if (format_str.empty() || format_str == kTextPlainFormat) {
        if (has_text) {
          glfwSetClipboardString(window_, text_itr->value.GetString());
        } else {
          std::string plain_text(reinterpret_cast<const char*>(bytes.data()),
                                 bytes.size());
          glfwSetClipboardString(window_, plain_text.c_str());
        }
      } else {
        clipboard_data_[format_str] = std::move(bytes);
        if (has_text) {
          glfwSetClipboardString(window_, text_itr->value.GetString());
        } else {
          glfwSetClipboardString(window_, "");
        }
      }
      result->Success();
      return;
    }
    if (!has_text) {
      result->Error(kUnknownClipboardFormatError,
                    "Missing text to store on clipboard.");
      return;
    }
    clipboard_data_.clear();
    if (format_str.empty() || format_str == kTextPlainFormat) {
      glfwSetClipboardString(window_, text_itr->value.GetString());
    } else {
      const char* str = text_itr->value.GetString();
      size_t len = text_itr->value.GetStringLength();
      clipboard_data_[format_str] = std::vector<uint8_t>(str, str + len);
      glfwSetClipboardString(window_, "");
    }
    result->Success();
  } else if (method.compare(kSystemNavigatorPopMethod) == 0) {
    exit(EXIT_SUCCESS);
  } else {
    result->NotImplemented();
  }
}
}  // namespace flutter
