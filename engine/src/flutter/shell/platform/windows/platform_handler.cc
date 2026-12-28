// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifdef NOGDI
#undef NOGDI
#endif

#include "flutter/shell/platform/windows/platform_handler.h"

#include <windows.h>

#ifdef ERROR
#undef ERROR
#endif

#include <algorithm>
#include <cstring>
#include <optional>

#include "flutter/fml/logging.h"
#include "flutter/fml/macros.h"
#include "flutter/fml/platform/win/wstring_conversion.h"
#include "flutter/shell/platform/common/client_wrapper/include/flutter/method_result_functions.h"
#include "flutter/shell/platform/common/json_method_codec.h"
#include "flutter/shell/platform/windows/flutter_windows_view.h"

static constexpr char kChannelName[] = "flutter/platform";

static constexpr char kGetClipboardDataMethod[] = "Clipboard.getData";
static constexpr char kHasStringsClipboardMethod[] = "Clipboard.hasStrings";
static constexpr char kSetClipboardDataMethod[] = "Clipboard.setData";
static constexpr char kExitApplicationMethod[] = "System.exitApplication";
static constexpr char kRequestAppExitMethod[] = "System.requestAppExit";
static constexpr char kInitializationCompleteMethod[] =
    "System.initializationComplete";
static constexpr char kPlaySoundMethod[] = "SystemSound.play";

static constexpr char kExitCodeKey[] = "exitCode";

static constexpr char kExitTypeKey[] = "type";

static constexpr char kExitResponseKey[] = "response";
static constexpr char kExitResponseCancel[] = "cancel";
static constexpr char kExitResponseExit[] = "exit";

static constexpr char kTextPlainFormat[] = "text/plain";
static constexpr char kTextKey[] = "text";
static constexpr char kDataKey[] = "data";
static constexpr char kFormatKey[] = "format";
static constexpr char kUnknownClipboardFormatMessage[] =
    "Unknown clipboard format";

static constexpr char kValueKey[] = "value";
static constexpr int kAccessDeniedErrorCode = 5;
static constexpr int kErrorSuccess = 0;

static constexpr char kExitRequestError[] = "ExitApplication error";
static constexpr char kInvalidExitRequestMessage[] =
    "Invalid application exit request";

namespace flutter {

namespace {

static const std::wstring kWindowClassName = L"FlutterPlatformHandler";

// A scoped wrapper for GlobalAlloc/GlobalFree.
class ScopedGlobalMemory {
 public:
  // Allocates |bytes| bytes of global memory with the given flags.
  ScopedGlobalMemory(unsigned int flags, size_t bytes) {
    memory_ = ::GlobalAlloc(flags, bytes);
    if (!memory_) {
      FML_LOG(ERROR) << "Unable to allocate global memory: "
                     << static_cast<int>(::GetLastError());
    }
  }

  ~ScopedGlobalMemory() {
    if (memory_) {
      if (::GlobalFree(memory_) != nullptr) {
        FML_LOG(ERROR) << "Failed to free global allocation: "
                       << static_cast<int>(::GetLastError());
      }
    }
  }

  // Returns the memory pointer, which will be nullptr if allocation failed.
  void* get() { return memory_; }

  void* release() {
    void* memory = memory_;
    memory_ = nullptr;
    return memory;
  }

 private:
  HGLOBAL memory_;

  FML_DISALLOW_COPY_AND_ASSIGN(ScopedGlobalMemory);
};

// A scoped wrapper for GlobalLock/GlobalUnlock.
class ScopedGlobalLock {
 public:
  // Attempts to acquire a global lock on |memory| for the life of this object.
  ScopedGlobalLock(HGLOBAL memory) {
    source_ = memory;
    if (memory) {
      locked_memory_ = ::GlobalLock(memory);
      if (!locked_memory_) {
        FML_LOG(ERROR) << "Unable to acquire global lock: " << ::GetLastError();
      }
    }
  }

  ~ScopedGlobalLock() {
    if (locked_memory_) {
      if (!::GlobalUnlock(source_)) {
        DWORD error = ::GetLastError();
        if (error != NO_ERROR) {
          FML_LOG(ERROR) << "Unable to release global lock: "
                         << ::GetLastError();
        }
      }
    }
  }

  // Returns the locked memory pointer, which will be nullptr if acquiring the
  // lock failed.
  void* get() { return locked_memory_; }

 private:
  HGLOBAL source_;
  void* locked_memory_;

  FML_DISALLOW_COPY_AND_ASSIGN(ScopedGlobalLock);
};

std::vector<UINT> GetClipboardFormatsForMimeType(std::string_view format) {
  if (format.empty() || format == kTextPlainFormat) {
    return {CF_UNICODETEXT, CF_TEXT};
  }
  if (format == "image/png") {
    return {::RegisterClipboardFormatW(L"PNG"),
            ::RegisterClipboardFormatW(L"image/png")};
  }
  if (format == "image/jpeg" || format == "image/jpg") {
    return {::RegisterClipboardFormatW(L"JFIF"),
            ::RegisterClipboardFormatW(L"JPEG"),
            ::RegisterClipboardFormatW(L"image/jpeg")};
  }
  if (format == "image/gif") {
    return {::RegisterClipboardFormatW(L"GIF"),
            ::RegisterClipboardFormatW(L"image/gif")};
  }
  if (format == "image/bmp") {
    return {::RegisterClipboardFormatW(L"image/bmp"), CF_DIB, CF_DIBV5};
  }
  if (format == "text/html") {
    return {::RegisterClipboardFormatW(L"HTML Format"),
            ::RegisterClipboardFormatW(L"text/html")};
  }
  std::wstring wide_format = fml::Utf8ToWideString(format);
  UINT registered = ::RegisterClipboardFormatW(wide_format.c_str());
  if (registered == 0) {
    return {};
  }
  return {registered};
}

// A Clipboard wrapper that automatically closes the clipboard when it goes out
// of scope.
class ScopedClipboard : public ScopedClipboardInterface {
 public:
  ScopedClipboard();
  virtual ~ScopedClipboard();

  int Open(HWND window) override;

  bool HasString() override;

  std::variant<std::wstring, int> GetString() override;

  int SetString(const std::wstring string) override;

  bool HasFormat(std::string_view format) override;

  std::variant<std::vector<uint8_t>, int> GetBytes(
      std::string_view format) override;

  int SetBytes(std::string_view format,
               const std::vector<uint8_t>& bytes) override;

 private:
  bool opened_ = false;

  FML_DISALLOW_COPY_AND_ASSIGN(ScopedClipboard);
};

ScopedClipboard::ScopedClipboard() {}

ScopedClipboard::~ScopedClipboard() {
  if (opened_) {
    ::CloseClipboard();
  }
}

int ScopedClipboard::Open(HWND window) {
  opened_ = ::OpenClipboard(window);

  if (!opened_) {
    return ::GetLastError();
  }

  return kErrorSuccess;
}

bool ScopedClipboard::HasString() {
  // Allow either plain text format, since getting data will auto-interpolate.
  return ::IsClipboardFormatAvailable(CF_UNICODETEXT) ||
         ::IsClipboardFormatAvailable(CF_TEXT);
}

std::variant<std::wstring, int> ScopedClipboard::GetString() {
  FML_DCHECK(opened_) << "Called GetString when clipboard is closed";

  HANDLE data = ::GetClipboardData(CF_UNICODETEXT);
  if (data == nullptr) {
    return static_cast<int>(::GetLastError());
  }
  ScopedGlobalLock locked_data(data);

  if (!locked_data.get()) {
    return static_cast<int>(::GetLastError());
  }
  return static_cast<wchar_t*>(locked_data.get());
}

int ScopedClipboard::SetString(const std::wstring string) {
  FML_DCHECK(opened_) << "Called SetString when clipboard is closed";
  if (!::EmptyClipboard()) {
    return ::GetLastError();
  }
  size_t null_terminated_byte_count =
      sizeof(decltype(string)::traits_type::char_type) * (string.size() + 1);
  ScopedGlobalMemory destination_memory(GMEM_MOVEABLE,
                                        null_terminated_byte_count);
  ScopedGlobalLock locked_memory(destination_memory.get());
  if (!locked_memory.get()) {
    return ::GetLastError();
  }
  memcpy(locked_memory.get(), string.c_str(), null_terminated_byte_count);
  if (!::SetClipboardData(CF_UNICODETEXT, locked_memory.get())) {
    return ::GetLastError();
  }
  // The clipboard now owns the global memory.
  destination_memory.release();
  return kErrorSuccess;
}

bool ScopedClipboard::HasFormat(std::string_view format) {
  if (format.empty() || format == kTextPlainFormat) {
    return HasString();
  }
  for (UINT cf : GetClipboardFormatsForMimeType(format)) {
    if (cf != 0 && ::IsClipboardFormatAvailable(cf)) {
      return true;
    }
  }
  return false;
}

std::variant<std::vector<uint8_t>, int> ScopedClipboard::GetBytes(
    std::string_view format) {
  FML_DCHECK(opened_) << "Called GetBytes when clipboard is closed";

  for (UINT cf : GetClipboardFormatsForMimeType(format)) {
    if (cf == 0 || !::IsClipboardFormatAvailable(cf)) {
      continue;
    }
    HANDLE data = ::GetClipboardData(cf);
    if (data == nullptr) {
      continue;
    }
    SIZE_T size = ::GlobalSize(data);
    ScopedGlobalLock locked_data(data);
    if (!locked_data.get()) {
      return static_cast<int>(::GetLastError());
    }
    const uint8_t* raw_bytes = static_cast<const uint8_t*>(locked_data.get());
    if (cf == CF_DIB || cf == CF_DIBV5) {
      return ConvertDibToBmp(raw_bytes, size);
    }
    return std::vector<uint8_t>(raw_bytes, raw_bytes + size);
  }
  return std::vector<uint8_t>{};
}

int ScopedClipboard::SetBytes(std::string_view format,
                              const std::vector<uint8_t>& bytes) {
  FML_DCHECK(opened_) << "Called SetBytes when clipboard is closed";
  if (!::EmptyClipboard()) {
    return ::GetLastError();
  }
  std::vector<UINT> formats = GetClipboardFormatsForMimeType(format);
  if (formats.empty()) {
    return ERROR_INVALID_PARAMETER;
  }
  bool any_succeeded = false;
  for (UINT cf : formats) {
    if (cf == 0) {
      continue;
    }
    const uint8_t* payload = bytes.data();
    size_t payload_size = bytes.size();
    std::vector<uint8_t> dib_payload;
    if (cf == CF_DIB || cf == CF_DIBV5) {
      dib_payload = StripBmpHeaderForDib(bytes);
      payload = dib_payload.data();
      payload_size = dib_payload.size();
    }
    const size_t alloc_size = std::max<size_t>(payload_size, 1);
    ScopedGlobalMemory destination_memory(GMEM_MOVEABLE, alloc_size);
    if (!destination_memory.get()) {
      continue;
    }
    {
      ScopedGlobalLock locked_memory(destination_memory.get());
      if (!locked_memory.get()) {
        continue;
      }
      if (payload_size > 0) {
        memcpy(locked_memory.get(), payload, payload_size);
      } else {
        memset(locked_memory.get(), 0, alloc_size);
      }
    }
    if (::SetClipboardData(cf, destination_memory.get())) {
      destination_memory.release();
      any_succeeded = true;
    }
  }
  if (!any_succeeded) {
    return ::GetLastError();
  }
  return kErrorSuccess;
}

}  // namespace

std::vector<uint8_t> ConvertDibToBmp(const uint8_t* dib_data, size_t dib_size) {
  if (dib_data == nullptr || dib_size == 0) {
    return {};
  }
  if (dib_size < sizeof(BITMAPINFOHEADER) ||
      (dib_size >= sizeof(BITMAPFILEHEADER) && dib_data[0] == 'B' &&
       dib_data[1] == 'M')) {
    return std::vector<uint8_t>(dib_data, dib_data + dib_size);
  }
  BITMAPINFOHEADER bmi = {};
  memcpy(&bmi, dib_data, sizeof(BITMAPINFOHEADER));
  if (bmi.biSize < sizeof(BITMAPINFOHEADER) || bmi.biSize > dib_size) {
    return std::vector<uint8_t>(dib_data, dib_data + dib_size);
  }
  size_t palette_size = 0;
  if (bmi.biClrUsed != 0) {
    palette_size = static_cast<size_t>(bmi.biClrUsed) * sizeof(RGBQUAD);
  } else if (bmi.biBitCount > 0 && bmi.biBitCount <= 8) {
    palette_size = (size_t{1} << bmi.biBitCount) * sizeof(RGBQUAD);
  } else if (bmi.biCompression == BI_BITFIELDS &&
             bmi.biSize == sizeof(BITMAPINFOHEADER)) {
    palette_size = 3 * sizeof(DWORD);
  }
  if (palette_size > dib_size - bmi.biSize) {
    return std::vector<uint8_t>(dib_data, dib_data + dib_size);
  }
  BITMAPFILEHEADER bmf = {};
  bmf.bfType = 0x4D42;  // 'BM' in little-endian.
  bmf.bfSize = static_cast<DWORD>(sizeof(BITMAPFILEHEADER) + dib_size);
  bmf.bfOffBits =
      static_cast<DWORD>(sizeof(BITMAPFILEHEADER) + bmi.biSize + palette_size);
  std::vector<uint8_t> result(sizeof(BITMAPFILEHEADER) + dib_size);
  memcpy(result.data(), &bmf, sizeof(BITMAPFILEHEADER));
  memcpy(result.data() + sizeof(BITMAPFILEHEADER), dib_data, dib_size);
  return result;
}

std::vector<uint8_t> StripBmpHeaderForDib(
    const std::vector<uint8_t>& bmp_bytes) {
  if (bmp_bytes.size() > sizeof(BITMAPFILEHEADER) && bmp_bytes[0] == 'B' &&
      bmp_bytes[1] == 'M') {
    return std::vector<uint8_t>(bmp_bytes.begin() + sizeof(BITMAPFILEHEADER),
                                bmp_bytes.end());
  }
  return bmp_bytes;
}

static AppExitType StringToAppExitType(const std::string& string) {
  if (string.compare(PlatformHandler::kExitTypeRequired) == 0) {
    return AppExitType::required;
  } else if (string.compare(PlatformHandler::kExitTypeCancelable) == 0) {
    return AppExitType::cancelable;
  }
  FML_LOG(ERROR) << string << " is not recognized as a valid exit type.";
  return AppExitType::required;
}

PlatformHandler::PlatformHandler(
    BinaryMessenger* messenger,
    FlutterWindowsEngine* engine,
    std::optional<std::function<std::unique_ptr<ScopedClipboardInterface>()>>
        scoped_clipboard_provider)
    : channel_(std::make_unique<MethodChannel<rapidjson::Document>>(
          messenger,
          kChannelName,
          &JsonMethodCodec::GetInstance())),
      engine_(engine) {
  channel_->SetMethodCallHandler(
      [this](const MethodCall<rapidjson::Document>& call,
             std::unique_ptr<MethodResult<rapidjson::Document>> result) {
        HandleMethodCall(call, std::move(result));
      });
  if (scoped_clipboard_provider.has_value()) {
    scoped_clipboard_provider_ = scoped_clipboard_provider.value();
  } else {
    scoped_clipboard_provider_ = []() {
      return std::make_unique<ScopedClipboard>();
    };
  }

  WNDCLASS window_class = RegisterWindowClass();
  window_handle_ =
      CreateWindowEx(0, window_class.lpszClassName, L"", 0, 0, 0, 0, 0,
                     HWND_MESSAGE, nullptr, window_class.hInstance, nullptr);

  if (window_handle_) {
    SetWindowLongPtr(window_handle_, GWLP_USERDATA,
                     reinterpret_cast<LONG_PTR>(this));
  } else {
    auto error = GetLastError();
    LPWSTR message = nullptr;
    [[maybe_unused]] size_t size = FormatMessageW(
        FORMAT_MESSAGE_ALLOCATE_BUFFER | FORMAT_MESSAGE_FROM_SYSTEM |
            FORMAT_MESSAGE_IGNORE_INSERTS,
        NULL, error, MAKELANGID(LANG_NEUTRAL, SUBLANG_DEFAULT),
        reinterpret_cast<LPWSTR>(&message), 0, NULL);
    OutputDebugString(message);
    LocalFree(message);
  }
}

PlatformHandler::~PlatformHandler() {
  if (window_handle_) {
    DestroyWindow(window_handle_);
    window_handle_ = nullptr;
  }
  UnregisterClass(kWindowClassName.c_str(), nullptr);
}

void PlatformHandler::GetPlainText(
    std::unique_ptr<MethodResult<rapidjson::Document>> result,
    std::string_view key) {
  std::unique_ptr<ScopedClipboardInterface> clipboard =
      scoped_clipboard_provider_();

  int open_result = clipboard->Open(window_handle_);
  if (open_result != kErrorSuccess) {
    rapidjson::Document error_code;
    error_code.SetInt(open_result);
    result->Error(kClipboardError, "Unable to open clipboard", error_code);
    return;
  }
  if (!clipboard->HasString()) {
    result->Success(rapidjson::Document());
    return;
  }
  std::variant<std::wstring, int> get_string_result = clipboard->GetString();
  if (std::holds_alternative<int>(get_string_result)) {
    rapidjson::Document error_code;
    error_code.SetInt(std::get<int>(get_string_result));
    result->Error(kClipboardError, "Unable to get clipboard data", error_code);
    return;
  }

  rapidjson::Document document;
  document.SetObject();
  rapidjson::Document::AllocatorType& allocator = document.GetAllocator();
  document.AddMember(
      rapidjson::Value(key.data(), allocator),
      rapidjson::Value(
          fml::WideStringToUtf8(std::get<std::wstring>(get_string_result)),
          allocator),
      allocator);
  result->Success(document);
}

void PlatformHandler::GetClipboardBytes(
    std::unique_ptr<MethodResult<rapidjson::Document>> result,
    std::string_view format) {
  std::unique_ptr<ScopedClipboardInterface> clipboard =
      scoped_clipboard_provider_();

  int open_result = clipboard->Open(window_handle_);
  if (open_result != kErrorSuccess) {
    rapidjson::Document error_code;
    error_code.SetInt(open_result);
    result->Error(kClipboardError, "Unable to open clipboard", error_code);
    return;
  }
  if (!clipboard->HasFormat(format)) {
    result->Success(rapidjson::Document());
    return;
  }
  std::variant<std::vector<uint8_t>, int> get_bytes_result =
      clipboard->GetBytes(format);
  if (std::holds_alternative<int>(get_bytes_result)) {
    rapidjson::Document error_code;
    error_code.SetInt(std::get<int>(get_bytes_result));
    result->Error(kClipboardError, "Unable to get clipboard data", error_code);
    return;
  }

  const std::vector<uint8_t>& bytes =
      std::get<std::vector<uint8_t>>(get_bytes_result);
  rapidjson::Document document;
  document.SetObject();
  rapidjson::Document::AllocatorType& allocator = document.GetAllocator();
  rapidjson::Value data_array(rapidjson::kArrayType);
  data_array.Reserve(static_cast<rapidjson::SizeType>(bytes.size()), allocator);
  for (uint8_t byte : bytes) {
    data_array.PushBack(static_cast<int>(byte), allocator);
  }
  document.AddMember(rapidjson::Value(kDataKey, allocator), data_array,
                     allocator);
  document.AddMember(
      rapidjson::Value(kFormatKey, allocator),
      rapidjson::Value(format.data(),
                       static_cast<rapidjson::SizeType>(format.size()),
                       allocator),
      allocator);
  result->Success(document);
}

void PlatformHandler::GetHasStrings(
    std::unique_ptr<MethodResult<rapidjson::Document>> result) {
  GetHasClipboardData(std::move(result), kTextPlainFormat);
}

void PlatformHandler::GetHasClipboardData(
    std::unique_ptr<MethodResult<rapidjson::Document>> result,
    std::string_view format) {
  std::unique_ptr<ScopedClipboardInterface> clipboard =
      scoped_clipboard_provider_();

  bool has_data;
  int open_result = clipboard->Open(window_handle_);
  if (open_result != kErrorSuccess) {
    // Swallow errors of type ERROR_ACCESS_DENIED. These happen when the app is
    // not in the foreground and GetHasStrings is irrelevant.
    // See https://github.com/flutter/flutter/issues/95817.
    if (open_result != kAccessDeniedErrorCode) {
      rapidjson::Document error_code;
      error_code.SetInt(open_result);
      result->Error(kClipboardError, "Unable to open clipboard", error_code);
      return;
    }
    has_data = false;
  } else if (format.empty() || format == kTextPlainFormat) {
    has_data = clipboard->HasString();
  } else {
    has_data = clipboard->HasFormat(format);
  }

  rapidjson::Document document;
  document.SetObject();
  rapidjson::Document::AllocatorType& allocator = document.GetAllocator();
  document.AddMember(rapidjson::Value(kValueKey, allocator),
                     rapidjson::Value(has_data), allocator);
  result->Success(document);
}

void PlatformHandler::SetPlainText(
    std::string_view text,
    std::unique_ptr<MethodResult<rapidjson::Document>> result) {
  std::unique_ptr<ScopedClipboardInterface> clipboard =
      scoped_clipboard_provider_();

  int open_result = clipboard->Open(window_handle_);
  if (open_result != kErrorSuccess) {
    rapidjson::Document error_code;
    error_code.SetInt(open_result);
    result->Error(kClipboardError, "Unable to open clipboard", error_code);
    return;
  }
  std::wstring clipboard_text = fml::Utf8ToWideString(text);
  // Windows clipboard strings are null-terminated, so an embedded null
  // character causes other applications to paste only the text before it.
  std::replace(clipboard_text.begin(), clipboard_text.end(), L'\0', L'\uFFFD');
  int set_result = clipboard->SetString(clipboard_text);
  if (set_result != kErrorSuccess) {
    rapidjson::Document error_code;
    error_code.SetInt(set_result);
    result->Error(kClipboardError, "Unable to set clipboard data", error_code);
    return;
  }
  result->Success();
}

void PlatformHandler::SetClipboardBytes(
    std::string_view format,
    const std::vector<uint8_t>& bytes,
    std::unique_ptr<MethodResult<rapidjson::Document>> result) {
  std::unique_ptr<ScopedClipboardInterface> clipboard =
      scoped_clipboard_provider_();

  int open_result = clipboard->Open(window_handle_);
  if (open_result != kErrorSuccess) {
    rapidjson::Document error_code;
    error_code.SetInt(open_result);
    result->Error(kClipboardError, "Unable to open clipboard", error_code);
    return;
  }
  int set_result = clipboard->SetBytes(format, bytes);
  if (set_result != kErrorSuccess) {
    rapidjson::Document error_code;
    error_code.SetInt(set_result);
    result->Error(kClipboardError, "Unable to set clipboard data", error_code);
    return;
  }
  result->Success();
}

void PlatformHandler::SystemSoundPlay(
    const std::string& sound_type,
    std::unique_ptr<MethodResult<rapidjson::Document>> result) {
  if (sound_type.compare(kSoundTypeAlert) == 0) {
    MessageBeep(MB_OK);
    result->Success();
  } else if (sound_type.compare(kSoundTypeClick) == 0) {
    // No-op, as there is no system sound for key presses.
    result->Success();
  } else if (sound_type.compare(kSoundTypeTick) == 0) {
    // No-op, as there is no system sound for ticks.
    result->Success();
  } else {
    result->NotImplemented();
  }
}

void PlatformHandler::SystemExitApplication(
    AppExitType exit_type,
    UINT exit_code,
    std::unique_ptr<MethodResult<rapidjson::Document>> result) {
  rapidjson::Document result_doc;
  result_doc.SetObject();
  if (exit_type == AppExitType::required) {
    QuitApplication(std::nullopt, std::nullopt, std::nullopt, exit_code);
    result_doc.GetObj().AddMember(kExitResponseKey, kExitResponseExit,
                                  result_doc.GetAllocator());
    result->Success(result_doc);
  } else {
    RequestAppExit(std::nullopt, std::nullopt, std::nullopt, exit_type,
                   exit_code);
    result_doc.GetObj().AddMember(kExitResponseKey, kExitResponseCancel,
                                  result_doc.GetAllocator());
    result->Success(result_doc);
  }
}

// Indicates whether an exit request may be canceled by the framework.
// These values must be kept in sync with ExitType in platform_handler.h
static constexpr const char* kExitTypeNames[] = {
    PlatformHandler::kExitTypeRequired, PlatformHandler::kExitTypeCancelable};

void PlatformHandler::RequestAppExit(std::optional<HWND> hwnd,
                                     std::optional<WPARAM> wparam,
                                     std::optional<LPARAM> lparam,
                                     AppExitType exit_type,
                                     UINT exit_code) {
  auto callback = std::make_unique<MethodResultFunctions<rapidjson::Document>>(
      [this, exit_code, hwnd, wparam,
       lparam](const rapidjson::Document* response) {
        RequestAppExitSuccess(hwnd, wparam, lparam, response, exit_code);
      },
      nullptr, nullptr);
  auto args = std::make_unique<rapidjson::Document>();
  args->SetObject();
  args->GetObj().AddMember(
      kExitTypeKey, std::string(kExitTypeNames[static_cast<int>(exit_type)]),
      args->GetAllocator());
  channel_->InvokeMethod(kRequestAppExitMethod, std::move(args),
                         std::move(callback));
}

void PlatformHandler::RequestAppExitSuccess(std::optional<HWND> hwnd,
                                            std::optional<WPARAM> wparam,
                                            std::optional<LPARAM> lparam,
                                            const rapidjson::Document* result,
                                            UINT exit_code) {
  rapidjson::Value::ConstMemberIterator itr =
      result->FindMember(kExitResponseKey);
  if (itr == result->MemberEnd() || !itr->value.IsString()) {
    FML_LOG(ERROR) << "Application request response did not contain a valid "
                      "response value";
    return;
  }
  const std::string& exit_type = itr->value.GetString();

  if (exit_type.compare(kExitResponseExit) == 0) {
    QuitApplication(hwnd, wparam, lparam, exit_code);
  }
}

void PlatformHandler::QuitApplication(std::optional<HWND> hwnd,
                                      std::optional<WPARAM> wparam,
                                      std::optional<LPARAM> lparam,
                                      UINT exit_code) {
  if (engine_) {
    engine_->OnQuit(hwnd, wparam, lparam, exit_code);
  }
}

void PlatformHandler::HandleMethodCall(
    const MethodCall<rapidjson::Document>& method_call,
    std::unique_ptr<MethodResult<rapidjson::Document>> result) {
  const std::string& method = method_call.method_name();
  if (method.compare(kExitApplicationMethod) == 0) {
    const rapidjson::Value& arguments = method_call.arguments()[0];

    rapidjson::Value::ConstMemberIterator itr =
        arguments.FindMember(kExitTypeKey);
    if (itr == arguments.MemberEnd() || !itr->value.IsString()) {
      result->Error(kExitRequestError, kInvalidExitRequestMessage);
      return;
    }
    const std::string& exit_type = itr->value.GetString();

    itr = arguments.FindMember(kExitCodeKey);
    if (itr == arguments.MemberEnd() || !itr->value.IsInt()) {
      result->Error(kExitRequestError, kInvalidExitRequestMessage);
      return;
    }
    UINT exit_code = arguments[kExitCodeKey].GetInt();

    SystemExitApplication(StringToAppExitType(exit_type), exit_code,
                          std::move(result));
  } else if (method.compare(kGetClipboardDataMethod) == 0) {
    std::string_view format_str = kTextPlainFormat;
    if (method_call.arguments() && !method_call.arguments()->IsNull()) {
      const rapidjson::Value& arg = *method_call.arguments();
      if (arg.IsString()) {
        format_str = std::string_view(arg.GetString(), arg.GetStringLength());
      } else if (arg.IsArray() && !arg.Empty() && arg[0].IsString()) {
        format_str =
            std::string_view(arg[0].GetString(), arg[0].GetStringLength());
      } else {
        result->Error(kClipboardError, kUnknownClipboardFormatMessage);
        return;
      }
    }
    if (format_str.empty() || format_str == kTextPlainFormat) {
      GetPlainText(std::move(result), kTextKey);
    } else {
      GetClipboardBytes(std::move(result), format_str);
    }
  } else if (method.compare(kHasStringsClipboardMethod) == 0) {
    std::string_view format_str = kTextPlainFormat;
    if (method_call.arguments() && !method_call.arguments()->IsNull()) {
      const rapidjson::Value& arg = *method_call.arguments();
      if (arg.IsString()) {
        format_str = std::string_view(arg.GetString(), arg.GetStringLength());
      } else if (arg.IsArray() && !arg.Empty() && arg[0].IsString()) {
        format_str =
            std::string_view(arg[0].GetString(), arg[0].GetStringLength());
      } else {
        result->Error(kClipboardError, kUnknownClipboardFormatMessage);
        return;
      }
    }
    if (format_str.empty() || format_str == kTextPlainFormat) {
      GetHasStrings(std::move(result));
    } else {
      GetHasClipboardData(std::move(result), format_str);
    }
  } else if (method.compare(kSetClipboardDataMethod) == 0) {
    if (!method_call.arguments() || !method_call.arguments()->IsObject()) {
      result->Error(kClipboardError, kUnknownClipboardFormatMessage);
      return;
    }
    const rapidjson::Value& document = *method_call.arguments();
    std::string_view format_str = kTextPlainFormat;
    rapidjson::Value::ConstMemberIterator format_itr =
        document.FindMember(kFormatKey);
    if (format_itr != document.MemberEnd() && format_itr->value.IsString()) {
      format_str = std::string_view(format_itr->value.GetString(),
                                    format_itr->value.GetStringLength());
    }
    rapidjson::Value::ConstMemberIterator data_itr =
        document.FindMember(kDataKey);
    if (data_itr != document.MemberEnd() && data_itr->value.IsArray()) {
      std::vector<uint8_t> bytes;
      bytes.reserve(data_itr->value.Size());
      for (const rapidjson::Value& elem : data_itr->value.GetArray()) {
        if (!elem.IsInt()) {
          result->Error(kClipboardError, kUnknownClipboardFormatMessage);
          return;
        }
        bytes.push_back(static_cast<uint8_t>(elem.GetInt() & 0xFF));
      }
      SetClipboardBytes(format_str, bytes, std::move(result));
      return;
    }
    rapidjson::Value::ConstMemberIterator itr = document.FindMember(kTextKey);
    if (itr == document.MemberEnd() || !itr->value.IsString()) {
      result->Error(kClipboardError, kUnknownClipboardFormatMessage);
      return;
    }
    std::string_view text_str(itr->value.GetString(),
                              itr->value.GetStringLength());
    if (format_str.empty() || format_str == kTextPlainFormat) {
      SetPlainText(text_str, std::move(result));
    } else {
      std::vector<uint8_t> bytes(text_str.begin(), text_str.end());
      SetClipboardBytes(format_str, bytes, std::move(result));
    }
  } else if (method.compare(kPlaySoundMethod) == 0) {
    // Only one string argument is expected.
    const rapidjson::Value& sound_type = method_call.arguments()[0];

    SystemSoundPlay(sound_type.GetString(), std::move(result));
  } else if (method.compare(kInitializationCompleteMethod) == 0) {
    // Deprecated but should not cause an error.
    result->Success();
  } else {
    result->NotImplemented();
  }
}

WNDCLASS PlatformHandler::RegisterWindowClass() {
  WNDCLASS window_class{};
  window_class.hCursor = nullptr;
  window_class.lpszClassName = kWindowClassName.c_str();
  window_class.style = 0;
  window_class.cbClsExtra = 0;
  window_class.cbWndExtra = 0;
  window_class.hInstance = GetModuleHandle(nullptr);
  window_class.hIcon = nullptr;
  window_class.hbrBackground = 0;
  window_class.lpszMenuName = nullptr;
  window_class.lpfnWndProc = WndProc;
  RegisterClass(&window_class);
  return window_class;
}

LRESULT PlatformHandler::WndProc(HWND const window,
                                 UINT const message,
                                 WPARAM const wparam,
                                 LPARAM const lparam) noexcept {
  return DefWindowProc(window, message, wparam, lparam);
}

}  // namespace flutter
