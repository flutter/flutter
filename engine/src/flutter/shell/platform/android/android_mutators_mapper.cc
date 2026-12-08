// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/android_mutators_mapper.h"

#include <android/api-level.h>

#include <algorithm>
#include <cstring>
#include <utility>

#include "flutter/display_list/geometry/dl_path.h"
#include "flutter/fml/logging.h"
#include "flutter/fml/platform/android/jni_util.h"

namespace flutter {

struct AndroidMutatorsMapper::JniBindings {
  fml::jni::ScopedJavaGlobalRef<jclass> mutators_stack_class;
  jmethodID mutators_stack_init_method = nullptr;
  jmethodID mutators_stack_from_byte_buffer_method = nullptr;
  bool allow_conics = false;
};

namespace {

// android.graphics.Path.conicTo was introduced in Android 14 (API 34).
constexpr int kMinApiLevelPathConicTo = 34;

// Stack buffer capacity covering typical mutator stacks (several transforms
// and rect/rrect clips) without heap allocation before spilling to std::vector.
constexpr size_t kInlineBufferBytes = 256;

// Process-wide registered mapper written once during single-threaded JNI_OnLoad
// before engine threads call ToJavaMutatorsStack. Intentionally not destroyed
// at process exit so JNI global references are not deleted after JVM shutdown.
static AndroidMutatorsMapper* g_mutators_mapper = nullptr;

// Logs and clears unexpected Java exceptions on required JNI lookups
// (silent=false invokes ExceptionDescribe so NoClassDefFoundError or
// NoSuchMethodError causes—such as ProGuard/R8 stripping—are preserved in
// logcat rather than silently discarded).
void LogAndClearRequiredLookupException(JNIEnv* env,
                                        const char* error_message) {
  fml::jni::ClearException(env, /*silent=*/false);
  FML_LOG(ERROR) << error_message;
}

bool FindClassGlobalRef(JNIEnv* env,
                        const char* class_name,
                        const char* error_message,
                        fml::jni::ScopedJavaGlobalRef<jclass>* out_ref) {
  fml::jni::ScopedJavaLocalRef<jclass> local_class(env,
                                                   env->FindClass(class_name));
  if (local_class.is_null()) {
    LogAndClearRequiredLookupException(env, error_message);
    return false;
  }
  out_ref->Reset(env, local_class.obj());
  if (out_ref->is_null()) {
    LogAndClearRequiredLookupException(env, error_message);
    return false;
  }
  return true;
}

bool FindMethodId(JNIEnv* env,
                  jclass clazz,
                  const char* method_name,
                  const char* signature,
                  const char* error_message,
                  jmethodID* out_method) {
  *out_method = env->GetMethodID(clazz, method_name, signature);
  if (*out_method == nullptr) {
    LogAndClearRequiredLookupException(env, error_message);
    return false;
  }
  return true;
}

bool FindStaticMethodId(JNIEnv* env,
                        jclass clazz,
                        const char* method_name,
                        const char* signature,
                        const char* error_message,
                        jmethodID* out_method) {
  *out_method = env->GetStaticMethodID(clazz, method_name, signature);
  if (*out_method == nullptr) {
    LogAndClearRequiredLookupException(env, error_message);
    return false;
  }
  return true;
}

// Writes 4-byte aligned native-endian int32/jfloat records into an inline stack
// buffer, spilling to heap storage only for large payloads (e.g. complex
// paths).
class ByteBufferWriter {
 public:
  void WriteInt32(int32_t value) { AppendBytes(&value, sizeof(value)); }

  void WriteFloat(jfloat value) { AppendBytes(&value, sizeof(value)); }

  size_t ReserveInt32() {
    const size_t offset = size_;
    WriteInt32(0);
    return offset;
  }

  void PatchInt32(size_t offset, int32_t value) {
    FML_DCHECK(offset + sizeof(value) <= size_);
    std::memcpy(data() + offset, &value, sizeof(value));
  }

  uint8_t* data() {
    return heap_storage_.empty() ? inline_storage_ : heap_storage_.data();
  }

  const uint8_t* data() const {
    return heap_storage_.empty() ? inline_storage_ : heap_storage_.data();
  }

  size_t size() const { return size_; }
  bool empty() const { return size_ == 0; }

 private:
  void AppendBytes(const void* src, size_t len) {
    const size_t new_size = size_ + len;
    if (heap_storage_.empty() && new_size <= kInlineBufferBytes) {
      std::memcpy(inline_storage_ + size_, src, len);
      size_ = new_size;
      return;
    }
    if (heap_storage_.empty()) {
      // Double capacity on first spill to amortize growth for long clip paths.
      heap_storage_.reserve(std::max(new_size, kInlineBufferBytes * 2));
      heap_storage_.insert(heap_storage_.end(), inline_storage_,
                           inline_storage_ + size_);
    }
    const auto* bytes = static_cast<const uint8_t*>(src);
    heap_storage_.insert(heap_storage_.end(), bytes, bytes + len);
    size_ = heap_storage_.size();
  }

  alignas(int32_t) uint8_t inline_storage_[kInlineBufferBytes] = {};
  std::vector<uint8_t> heap_storage_;
  size_t size_ = 0;
};

// Serializes DisplayList path verbs directly into a ByteBufferWriter with zero
// JNI crossings during DlPath::Dispatch.
class PathEncoder final : public DlPathReceiver {
 public:
  PathEncoder(ByteBufferWriter& writer, bool allow_conics)
      : writer_(writer), allow_conics_(allow_conics) {}

  void MoveTo(const DlPoint& p2, bool will_be_closed) override {
    writer_.WriteInt32(AndroidMutatorsMapper::kPathVerbMove);
    writer_.WriteFloat(static_cast<jfloat>(p2.x));
    writer_.WriteFloat(static_cast<jfloat>(p2.y));
    ++verb_count_;
  }

  void LineTo(const DlPoint& p2) override {
    writer_.WriteInt32(AndroidMutatorsMapper::kPathVerbLine);
    writer_.WriteFloat(static_cast<jfloat>(p2.x));
    writer_.WriteFloat(static_cast<jfloat>(p2.y));
    ++verb_count_;
  }

  void QuadTo(const DlPoint& cp, const DlPoint& p2) override {
    writer_.WriteInt32(AndroidMutatorsMapper::kPathVerbQuad);
    writer_.WriteFloat(static_cast<jfloat>(cp.x));
    writer_.WriteFloat(static_cast<jfloat>(cp.y));
    writer_.WriteFloat(static_cast<jfloat>(p2.x));
    writer_.WriteFloat(static_cast<jfloat>(p2.y));
    ++verb_count_;
  }

  bool ConicTo(const DlPoint& cp, const DlPoint& p2, DlScalar weight) override {
    if (!allow_conics_) {
      // Return false so DlPath::Dispatch decomposes conics into QuadTo calls
      // for Android API levels below 34.
      return false;
    }
    writer_.WriteInt32(AndroidMutatorsMapper::kPathVerbConic);
    writer_.WriteFloat(static_cast<jfloat>(cp.x));
    writer_.WriteFloat(static_cast<jfloat>(cp.y));
    writer_.WriteFloat(static_cast<jfloat>(p2.x));
    writer_.WriteFloat(static_cast<jfloat>(p2.y));
    writer_.WriteFloat(static_cast<jfloat>(weight));
    ++verb_count_;
    return true;
  }

  void CubicTo(const DlPoint& cp1,
               const DlPoint& cp2,
               const DlPoint& p2) override {
    writer_.WriteInt32(AndroidMutatorsMapper::kPathVerbCubic);
    writer_.WriteFloat(static_cast<jfloat>(cp1.x));
    writer_.WriteFloat(static_cast<jfloat>(cp1.y));
    writer_.WriteFloat(static_cast<jfloat>(cp2.x));
    writer_.WriteFloat(static_cast<jfloat>(cp2.y));
    writer_.WriteFloat(static_cast<jfloat>(p2.x));
    writer_.WriteFloat(static_cast<jfloat>(p2.y));
    ++verb_count_;
  }

  void Close() override {
    writer_.WriteInt32(AndroidMutatorsMapper::kPathVerbClose);
    ++verb_count_;
  }

  int32_t verb_count() const { return verb_count_; }

 private:
  ByteBufferWriter& writer_;
  const bool allow_conics_;
  int32_t verb_count_ = 0;
};

void EncodeIntoWriter(const MutatorsStack& mutators_stack,
                      bool allow_conics,
                      ByteBufferWriter& writer) {
  for (auto iter = mutators_stack.Begin(); iter != mutators_stack.End();
       ++iter) {
    switch ((*iter)->GetType()) {
      case MutatorType::kTransform: {
        const DlMatrix& matrix = (*iter)->GetMatrix();
        writer.WriteInt32(AndroidMutatorsMapper::kOpTransform);
        // Row-major 3x3 affine matrix elements matching
        // android.graphics.Matrix.
        writer.WriteFloat(static_cast<jfloat>(matrix.m[0]));
        writer.WriteFloat(static_cast<jfloat>(matrix.m[4]));
        writer.WriteFloat(static_cast<jfloat>(matrix.m[12]));
        writer.WriteFloat(static_cast<jfloat>(matrix.m[1]));
        writer.WriteFloat(static_cast<jfloat>(matrix.m[5]));
        writer.WriteFloat(static_cast<jfloat>(matrix.m[13]));
        writer.WriteFloat(static_cast<jfloat>(matrix.m[3]));
        writer.WriteFloat(static_cast<jfloat>(matrix.m[7]));
        writer.WriteFloat(static_cast<jfloat>(matrix.m[15]));
        break;
      }
      case MutatorType::kClipRect: {
        const DlRect& rect = (*iter)->GetRect();
        writer.WriteInt32(AndroidMutatorsMapper::kOpClipRect);
        writer.WriteFloat(static_cast<jfloat>(rect.GetLeft()));
        writer.WriteFloat(static_cast<jfloat>(rect.GetTop()));
        writer.WriteFloat(static_cast<jfloat>(rect.GetRight()));
        writer.WriteFloat(static_cast<jfloat>(rect.GetBottom()));
        break;
      }
      case MutatorType::kClipRRect:
      case MutatorType::kClipRSE: {
        const DlRoundRect& rrect = (*iter)->GetType() == MutatorType::kClipRRect
                                       ? (*iter)->GetRRect()
                                       : (*iter)->GetRSEApproximation();
        const DlRect& rect = rrect.GetBounds();
        const DlRoundingRadii& radii = rrect.GetRadii();
        writer.WriteInt32(AndroidMutatorsMapper::kOpClipRRect);
        writer.WriteFloat(static_cast<jfloat>(rect.GetLeft()));
        writer.WriteFloat(static_cast<jfloat>(rect.GetTop()));
        writer.WriteFloat(static_cast<jfloat>(rect.GetRight()));
        writer.WriteFloat(static_cast<jfloat>(rect.GetBottom()));
        writer.WriteFloat(static_cast<jfloat>(radii.top_left.width));
        writer.WriteFloat(static_cast<jfloat>(radii.top_left.height));
        writer.WriteFloat(static_cast<jfloat>(radii.top_right.width));
        writer.WriteFloat(static_cast<jfloat>(radii.top_right.height));
        writer.WriteFloat(static_cast<jfloat>(radii.bottom_right.width));
        writer.WriteFloat(static_cast<jfloat>(radii.bottom_right.height));
        writer.WriteFloat(static_cast<jfloat>(radii.bottom_left.width));
        writer.WriteFloat(static_cast<jfloat>(radii.bottom_left.height));
        break;
      }
      case MutatorType::kOpacity: {
        writer.WriteInt32(AndroidMutatorsMapper::kOpOpacity);
        writer.WriteFloat(static_cast<jfloat>((*iter)->GetAlphaFloat()));
        break;
      }
      case MutatorType::kClipPath: {
        const auto& dl_path = (*iter)->GetPath();
        // The layer mutator mechanism should have already caught and
        // redirected these simplified path cases, which is important because
        // the conics they generate (in the case of oval and rrect) will
        // not match the results of an impeller path conversion very closely.
        FML_DCHECK(!dl_path.IsRect());
        FML_DCHECK(!dl_path.IsOval());
        FML_DCHECK(!dl_path.IsRoundRect());

        writer.WriteInt32(AndroidMutatorsMapper::kOpClipPath);
        const int32_t fill_type =
            dl_path.GetFillType() == DlPathFillType::kOdd
                ? AndroidMutatorsMapper::kPathFillTypeEvenOdd
                : AndroidMutatorsMapper::kPathFillTypeNonZero;
        writer.WriteInt32(fill_type);
        const size_t verb_count_offset = writer.ReserveInt32();

        PathEncoder encoder(writer, allow_conics);
        dl_path.Dispatch(encoder);
        writer.PatchInt32(verb_count_offset, encoder.verb_count());
        break;
      }
      // TODO(cyanglaz): Implement other mutators.
      // https://github.com/flutter/flutter/issues/58426
      case MutatorType::kBackdropFilter:
      case MutatorType::kBackdropClipRect:
      case MutatorType::kBackdropClipRRect:
      case MutatorType::kBackdropClipRSuperellipse:
      case MutatorType::kBackdropClipPath:
        break;
    }
  }
}

}  // namespace

AndroidMutatorsMapper::AndroidMutatorsMapper(
    std::unique_ptr<JniBindings> bindings)
    : bindings_(std::move(bindings)) {}

AndroidMutatorsMapper::~AndroidMutatorsMapper() = default;

std::unique_ptr<AndroidMutatorsMapper> AndroidMutatorsMapper::Create(
    JNIEnv* env) {
  return Create(env, android_get_device_api_level() >= kMinApiLevelPathConicTo);
}

std::unique_ptr<AndroidMutatorsMapper> AndroidMutatorsMapper::Create(
    JNIEnv* env,
    bool allow_conics) {
  if (env == nullptr) {
    FML_LOG(ERROR) << "No JNIEnv provided";
    return nullptr;
  }
  // JNI forbids calling FindClass/GetMethodID while an exception is pending.
  if (!fml::jni::CheckException(env)) {
    return nullptr;
  }

  auto bindings = std::make_unique<JniBindings>();
  bindings->allow_conics = allow_conics;

  if (!FindClassGlobalRef(
          env, "io/flutter/embedding/engine/mutatorsstack/FlutterMutatorsStack",
          "Could not locate FlutterMutatorsStack",
          &bindings->mutators_stack_class)) {
    return nullptr;
  }
  if (!FindMethodId(env, bindings->mutators_stack_class.obj(), "<init>", "()V",
                    "Could not locate FlutterMutatorsStack.init method",
                    &bindings->mutators_stack_init_method)) {
    return nullptr;
  }
  if (!FindStaticMethodId(
          env, bindings->mutators_stack_class.obj(), "fromByteBuffer",
          "(Ljava/nio/ByteBuffer;)"
          "Lio/flutter/embedding/engine/mutatorsstack/FlutterMutatorsStack;",
          "Could not locate FlutterMutatorsStack.fromByteBuffer method",
          &bindings->mutators_stack_from_byte_buffer_method)) {
    return nullptr;
  }

  return std::unique_ptr<AndroidMutatorsMapper>(
      new AndroidMutatorsMapper(std::move(bindings)));
}

bool AndroidMutatorsMapper::Register(JNIEnv* env) {
  auto mapper = Create(env);
  if (!mapper) {
    return false;
  }
  delete g_mutators_mapper;
  g_mutators_mapper = mapper.release();
  return true;
}

fml::jni::ScopedJavaLocalRef<jobject>
AndroidMutatorsMapper::ToJavaMutatorsStack(
    JNIEnv* env,
    const MutatorsStack& mutators_stack) {
  FML_DCHECK(g_mutators_mapper != nullptr);
  if (g_mutators_mapper == nullptr) {
    return fml::jni::ScopedJavaLocalRef<jobject>();
  }
  return g_mutators_mapper->BuildJavaMutatorsStack(env, mutators_stack);
}

std::vector<uint8_t> AndroidMutatorsMapper::EncodeMutatorsStack(
    const MutatorsStack& mutators_stack,
    bool allow_conics) {
  ByteBufferWriter writer;
  EncodeIntoWriter(mutators_stack, allow_conics, writer);
  return std::vector<uint8_t>(writer.data(), writer.data() + writer.size());
}

fml::jni::ScopedJavaLocalRef<jobject>
AndroidMutatorsMapper::BuildJavaMutatorsStack(
    JNIEnv* env,
    const MutatorsStack& mutators_stack) const {
  if (env == nullptr || bindings_ == nullptr) {
    return fml::jni::ScopedJavaLocalRef<jobject>();
  }
  // JNI forbids calling NewObject/NewDirectByteBuffer with a pending exception.
  if (!fml::jni::CheckException(env)) {
    return fml::jni::ScopedJavaLocalRef<jobject>();
  }

  // Declared before direct_buffer so the backing memory outlives the
  // NewDirectByteBuffer local reference and synchronous fromByteBuffer call.
  ByteBufferWriter writer;
  EncodeIntoWriter(mutators_stack, bindings_->allow_conics, writer);

  if (writer.empty()) {
    fml::jni::ScopedJavaLocalRef<jobject> empty_stack(
        env, env->NewObject(bindings_->mutators_stack_class.obj(),
                            bindings_->mutators_stack_init_method));
    if (!fml::jni::CheckException(env) || empty_stack.is_null()) {
      empty_stack.Reset();
    }
    return empty_stack;
  }

  fml::jni::ScopedJavaLocalRef<jobject> direct_buffer(
      env, env->NewDirectByteBuffer(writer.data(),
                                    static_cast<jlong>(writer.size())));
  if (!fml::jni::CheckException(env) || direct_buffer.is_null()) {
    return fml::jni::ScopedJavaLocalRef<jobject>();
  }

  fml::jni::ScopedJavaLocalRef<jobject> java_mutators_stack(
      env, env->CallStaticObjectMethod(
               bindings_->mutators_stack_class.obj(),
               bindings_->mutators_stack_from_byte_buffer_method,
               direct_buffer.obj()));
  if (!fml::jni::CheckException(env) || java_mutators_stack.is_null()) {
    java_mutators_stack.Reset();
  }
  return java_mutators_stack;
}

}  // namespace flutter
