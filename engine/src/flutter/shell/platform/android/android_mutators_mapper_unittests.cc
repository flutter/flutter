// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/android_mutators_mapper.h"

#include <cstdarg>
#include <cstdint>
#include <cstring>
#include <unordered_map>
#include <vector>

#include "gmock/gmock.h"
#include "gtest/gtest.h"

#include "flutter/display_list/geometry/dl_path_builder.h"
#include "flutter/flow/embedded_views.h"
#include "flutter/shell/platform/android/jni/mock_jni_env.h"

namespace flutter {
namespace testing {
namespace {

using ::testing::_;
using ::testing::FloatEq;
using ::testing::Return;
using ::testing::ReturnArg;

// Binds a MockJNIEnv to the shared MockJavaVM for the lifetime of a test.
class ScopedMockJNIEnv {
 public:
  ScopedMockJNIEnv() { MockJavaVM::SharedInstance().SetJNIEnv(&env_); }
  ~ScopedMockJNIEnv() { MockJavaVM::SharedInstance().SetJNIEnv(nullptr); }

  MockJNIEnv& env() { return env_; }

 private:
  MockJNIEnv env_;
};

// Tracks local JNI references created during a test so every allocation must be
// explicitly deleted via DeleteLocalRef.
struct LocalRefTracker {
  // Base sentinel address for synthesized local references (non-null, unique).
  uintptr_t next_id = 0x50000;
  std::unordered_map<jobject, int> active;

  template <typename T>
  T AllocateNew() {
    auto handle = reinterpret_cast<T>(next_id);
    next_id += 0x10;
    active[static_cast<jobject>(handle)] += 1;
    return handle;
  }

  size_t ActiveCount() const {
    size_t total = 0;
    for (const auto& [obj, count] : active) {
      total += static_cast<size_t>(count);
    }
    return total;
  }

  void InstallDefaults(MockJNIEnv& mock_env) {
    EXPECT_CALL(mock_env, GetObjectRefType(_))
        .WillRepeatedly(Return(JNILocalRefType));
    EXPECT_CALL(mock_env, NewGlobalRef(_)).WillRepeatedly(ReturnArg<0>());
    EXPECT_CALL(mock_env, DeleteGlobalRef(_)).WillRepeatedly(Return());
    EXPECT_CALL(mock_env, NewLocalRef(_))
        .WillRepeatedly([this](jobject obj) -> jobject {
          if (obj == nullptr) {
            return nullptr;
          }
          return AllocateNew<jobject>();
        });
    EXPECT_CALL(mock_env, DeleteLocalRef(_))
        .WillRepeatedly([this](jobject obj) {
          if (obj == nullptr) {
            return;
          }
          auto it = active.find(obj);
          ASSERT_NE(it, active.end())
              << "DeleteLocalRef called on unknown or already-deleted ref "
              << obj;
          if (--it->second == 0) {
            active.erase(it);
          }
        });
  }
};

// Reader for inspecting native-endian encoded mutator streams in tests.
class ByteBufferReader {
 public:
  ByteBufferReader(const uint8_t* data, size_t size)
      : data_(data), size_(size) {}

  int32_t ReadInt32() {
    EXPECT_LE(offset_ + sizeof(int32_t), size_);
    int32_t value = 0;
    std::memcpy(&value, data_ + offset_, sizeof(int32_t));
    offset_ += sizeof(int32_t);
    return value;
  }

  float ReadFloat() {
    EXPECT_LE(offset_ + sizeof(float), size_);
    float value = 0.0f;
    std::memcpy(&value, data_ + offset_, sizeof(float));
    offset_ += sizeof(float);
    return value;
  }

  bool AtEnd() const { return offset_ == size_; }
  size_t remaining() const { return size_ - offset_; }

 private:
  const uint8_t* data_;
  size_t size_;
  size_t offset_ = 0;
};

struct StubJniHandles {
  const jclass mutators_stack_class = reinterpret_cast<jclass>(0x1001);
  const jmethodID mutators_stack_init = reinterpret_cast<jmethodID>(0x2001);
  const jmethodID from_byte_buffer = reinterpret_cast<jmethodID>(0x2002);

  void InstallLookupMocks(MockJNIEnv& mock_env,
                          LocalRefTracker& tracker) const {
    EXPECT_CALL(mock_env, FindClass(_))
        .WillRepeatedly([&, this](const char* name) -> jclass {
          if (std::strcmp(name,
                          "io/flutter/embedding/engine/mutatorsstack/"
                          "FlutterMutatorsStack") == 0) {
            tracker.active[mutators_stack_class] += 1;
            return mutators_stack_class;
          }
          return nullptr;
        });

    EXPECT_CALL(mock_env, GetMethodID(_, _, _))
        .WillRepeatedly([this](jclass clazz, const char* name,
                               const char* sig) -> jmethodID {
          if (clazz == mutators_stack_class &&
              std::strcmp(name, "<init>") == 0 &&
              std::strcmp(sig, "()V") == 0) {
            return mutators_stack_init;
          }
          return nullptr;
        });

    EXPECT_CALL(mock_env, GetStaticMethodID(_, _, _))
        .WillRepeatedly([this](jclass clazz, const char* name,
                               const char* sig) -> jmethodID {
          if (clazz == mutators_stack_class &&
              std::strcmp(name, "fromByteBuffer") == 0 &&
              std::strcmp(sig,
                          "(Ljava/nio/ByteBuffer;)"
                          "Lio/flutter/embedding/engine/mutatorsstack/"
                          "FlutterMutatorsStack;") == 0) {
            return from_byte_buffer;
          }
          return nullptr;
        });
  }
};

// Installs minimal mocks needed by fml::jni::CheckException's
// GetJavaExceptionInfo formatting path when simulating a thrown Java exception.
void InstallExceptionFormattingMocks(MockJNIEnv& mock_env,
                                     LocalRefTracker& tracker,
                                     bool& pending_exception) {
  const jmethodID kFormatMethodId = reinterpret_cast<jmethodID>(0x9001);
  EXPECT_CALL(mock_env, FindClass(_))
      .WillRepeatedly(
          [&](const char*) -> jclass { return tracker.AllocateNew<jclass>(); });
  EXPECT_CALL(mock_env, GetMethodID(_, _, _))
      .WillRepeatedly(Return(kFormatMethodId));
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly([&]() -> jboolean {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
  });
  EXPECT_CALL(mock_env, ExceptionOccurred()).WillOnce([&]() -> jthrowable {
    return tracker.AllocateNew<jthrowable>();
  });
  EXPECT_CALL(mock_env, ExceptionClear()).WillOnce([&]() {
    pending_exception = false;
  });
  EXPECT_CALL(mock_env, CallObjectMethodV(_, _, _))
      .WillRepeatedly(Return(nullptr));
}

TEST(AndroidMutatorsMapperTest, CreateReturnsNullWhenEnvIsNull) {
  EXPECT_EQ(AndroidMutatorsMapper::Create(nullptr), nullptr);
}

TEST(AndroidMutatorsMapperTest,
     CreateReturnsNullWhenMutatorsStackClassIsMissing) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  bool pending_exception = false;
  EXPECT_CALL(mock_env, FindClass(_)).WillOnce([&](const char* name) -> jclass {
    EXPECT_STREQ(name,
                 "io/flutter/embedding/engine/mutatorsstack/"
                 "FlutterMutatorsStack");
    pending_exception = true;
    return nullptr;
  });
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly([&]() -> jboolean {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
  });
  // Required class lookup failures must describe the exception before clearing.
  EXPECT_CALL(mock_env, ExceptionDescribe()).WillOnce(Return());
  EXPECT_CALL(mock_env, ExceptionClear()).WillOnce([&]() {
    pending_exception = false;
  });

  EXPECT_EQ(AndroidMutatorsMapper::Create(&mock_env), nullptr);
  EXPECT_FALSE(pending_exception);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperTest,
     CreateReturnsNullWhenFromByteBufferMethodIsMissing) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  bool pending_exception = false;
  EXPECT_CALL(mock_env, FindClass(_)).WillOnce([&](const char*) -> jclass {
    tracker.active[handles.mutators_stack_class] += 1;
    return handles.mutators_stack_class;
  });
  EXPECT_CALL(mock_env, GetMethodID(_, _, _))
      .WillOnce(Return(handles.mutators_stack_init));
  EXPECT_CALL(mock_env, GetStaticMethodID(_, _, _))
      .WillOnce([&](jclass, const char*, const char*) -> jmethodID {
        pending_exception = true;
        return nullptr;
      });
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly([&]() -> jboolean {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
  });
  EXPECT_CALL(mock_env, ExceptionDescribe()).WillOnce(Return());
  EXPECT_CALL(mock_env, ExceptionClear()).WillOnce([&]() {
    pending_exception = false;
  });

  EXPECT_EQ(AndroidMutatorsMapper::Create(&mock_env), nullptr);
  EXPECT_FALSE(pending_exception);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperTest, CreateReturnsNullWhenExceptionAlreadyPending) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  bool pending_exception = true;
  InstallExceptionFormattingMocks(mock_env, tracker, pending_exception);
  EXPECT_CALL(mock_env, NewObjectV(_, _, _))
      .WillRepeatedly([&](jclass, jmethodID, va_list) -> jobject {
        return tracker.AllocateNew<jobject>();
      });
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, GetStaticMethodID(_, _, _)).Times(0);

  EXPECT_EQ(AndroidMutatorsMapper::Create(&mock_env), nullptr);
  EXPECT_FALSE(pending_exception);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperTest, EncodeMutatorsStackSerializesAllMutatorTypes) {
  DlPathBuilder path_builder;
  path_builder.SetFillType(DlPathFillType::kOdd)
      .MoveTo({0.0f, 0.0f})
      .LineTo({10.0f, 5.0f})
      .QuadraticCurveTo({15.0f, 0.0f}, {20.0f, 10.0f})
      .ConicCurveTo({25.0f, 15.0f}, {30.0f, 10.0f}, 0.707f)
      .CubicCurveTo({35.0f, 0.0f}, {40.0f, 20.0f}, {50.0f, 10.0f})
      .Close();

  MutatorsStack stack;
  stack.PushTransform(DlMatrix::MakeTranslation({2.0f, 3.0f}));
  stack.PushClipRect(DlRect::MakeLTRB(1.0f, 2.0f, 40.0f, 50.0f));
  stack.PushClipRRect(
      DlRoundRect::MakeRectRadius(DlRect::MakeLTRB(0, 0, 20, 20), 4.0f));
  stack.PushClipRSE(DlRoundSuperellipse::MakeRectRadius(
      DlRect::MakeLTRB(0, 0, 20, 20), 5.0f));
  // Opacity byte 128 out of 255 (~0.502f).
  constexpr uint8_t kHalfAlpha = 128;
  stack.PushOpacity(kHalfAlpha);
  stack.PushClipPath(path_builder.TakePath());

  const std::vector<uint8_t> encoded =
      AndroidMutatorsMapper::EncodeMutatorsStack(stack, /*allow_conics=*/true);
  ByteBufferReader reader(encoded.data(), encoded.size());

  // 1. Transform
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kOpTransform);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(1.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(2.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(1.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(3.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(1.0f));

  // 2. ClipRect
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kOpClipRect);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(1.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(2.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(40.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(50.0f));

  // 3. ClipRRect
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kOpClipRRect);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(20.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(20.0f));
  for (int i = 0; i < 8; ++i) {
    EXPECT_THAT(reader.ReadFloat(), FloatEq(4.0f));
  }

  // 4. ClipRSE (serialized as ClipRRect approximation)
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kOpClipRRect);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(20.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(20.0f));
  for (int i = 0; i < 8; ++i) {
    EXPECT_THAT(reader.ReadFloat(), FloatEq(5.0f));
  }

  // 5. Opacity
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kOpOpacity);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(kHalfAlpha / 255.0f));

  // 6. ClipPath (7 verbs: move, line, quad, conic, cubic, implicit close line,
  // close)
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kOpClipPath);
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathFillTypeEvenOdd);
  const int32_t verb_count = reader.ReadInt32();
  EXPECT_EQ(verb_count, 7);

  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathVerbMove);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));

  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathVerbLine);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(10.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(5.0f));

  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathVerbQuad);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(15.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(20.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(10.0f));

  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathVerbConic);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(25.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(15.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(30.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(10.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.707f));

  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathVerbCubic);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(35.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(40.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(20.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(50.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(10.0f));

  // Implicit closing LineTo synthesized by SkPath::Iter before Close.
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathVerbLine);
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));
  EXPECT_THAT(reader.ReadFloat(), FloatEq(0.0f));

  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathVerbClose);
  EXPECT_TRUE(reader.AtEnd());
}

TEST(AndroidMutatorsMapperTest,
     EncodeMutatorsStackDecomposesConicsWhenDisallowed) {
  DlPathBuilder path_builder;
  path_builder.MoveTo({0.0f, 0.0f})
      .ConicCurveTo({10.0f, 20.0f}, {20.0f, 0.0f}, 0.707f)
      .Close();
  MutatorsStack stack;
  stack.PushClipPath(path_builder.TakePath());

  const std::vector<uint8_t> encoded =
      AndroidMutatorsMapper::EncodeMutatorsStack(stack, /*allow_conics=*/false);
  ByteBufferReader reader(encoded.data(), encoded.size());

  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kOpClipPath);
  EXPECT_EQ(reader.ReadInt32(), AndroidMutatorsMapper::kPathFillTypeNonZero);
  const int32_t verb_count = reader.ReadInt32();
  EXPECT_GT(verb_count, 2);

  int quad_verbs = 0;
  int conic_verbs = 0;
  for (int32_t i = 0; i < verb_count; ++i) {
    const int32_t verb = reader.ReadInt32();
    switch (verb) {
      case AndroidMutatorsMapper::kPathVerbMove:
      case AndroidMutatorsMapper::kPathVerbLine:
        reader.ReadFloat();
        reader.ReadFloat();
        break;
      case AndroidMutatorsMapper::kPathVerbQuad:
        ++quad_verbs;
        for (int f = 0; f < 4; ++f) {
          reader.ReadFloat();
        }
        break;
      case AndroidMutatorsMapper::kPathVerbConic:
        ++conic_verbs;
        for (int f = 0; f < 5; ++f) {
          reader.ReadFloat();
        }
        break;
      case AndroidMutatorsMapper::kPathVerbClose:
        break;
      default:
        ADD_FAILURE() << "Unexpected verb: " << verb;
        break;
    }
  }
  EXPECT_EQ(conic_verbs, 0);
  EXPECT_GT(quad_verbs, 0);
  EXPECT_TRUE(reader.AtEnd());
}

TEST(AndroidMutatorsMapperTest,
     BuildJavaMutatorsStackUsesInitFastPathForEmptyStack) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  handles.InstallLookupMocks(mock_env, tracker);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  auto mapper = AndroidMutatorsMapper::Create(&mock_env, /*allow_conics=*/true);
  ASSERT_NE(mapper, nullptr);

  jobject empty_stack_obj = nullptr;
  EXPECT_CALL(mock_env, NewObjectV(handles.mutators_stack_class,
                                   handles.mutators_stack_init, _))
      .WillOnce([&](jclass, jmethodID, va_list) -> jobject {
        empty_stack_obj = tracker.AllocateNew<jobject>();
        return empty_stack_obj;
      });
  EXPECT_CALL(mock_env, NewDirectByteBuffer(_, _)).Times(0);
  EXPECT_CALL(mock_env, CallStaticObjectMethodV(_, _, _)).Times(0);

  MutatorsStack empty_stack;
  {
    auto java_stack = mapper->BuildJavaMutatorsStack(&mock_env, empty_stack);
    ASSERT_FALSE(java_stack.is_null());
    EXPECT_EQ(java_stack.obj(), empty_stack_obj);
    EXPECT_EQ(tracker.ActiveCount(), 1u);
  }
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperTest,
     BuildJavaMutatorsStackBatchesIntoSingleDirectByteBufferCallAndSpillsHeap) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  handles.InstallLookupMocks(mock_env, tracker);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  auto mapper = AndroidMutatorsMapper::Create(&mock_env, /*allow_conics=*/true);
  ASSERT_NE(mapper, nullptr);

  // Build a 40-vertex polygon clip path (> 480 bytes) so ByteBufferWriter
  // exercises its heap spill beyond the 256-byte inline stack buffer.
  DlPathBuilder path_builder;
  path_builder.MoveTo({0.0f, 0.0f});
  constexpr int kPolygonSides = 40;
  for (int i = 1; i <= kPolygonSides; ++i) {
    path_builder.LineTo({static_cast<float>(i), static_cast<float>(i * 2)});
  }
  path_builder.Close();

  MutatorsStack stack;
  stack.PushTransform(DlMatrix::MakeTranslation({4.0f, 8.0f}));
  stack.PushClipPath(path_builder.TakePath());

  const std::vector<uint8_t> expected_bytes =
      AndroidMutatorsMapper::EncodeMutatorsStack(stack, /*allow_conics=*/true);
  ASSERT_GT(expected_bytes.size(), 256u);

  jobject direct_buffer_obj = nullptr;
  jobject result_stack_obj = nullptr;
  std::vector<uint8_t> captured_bytes;

  EXPECT_CALL(mock_env, NewObjectV(_, _, _)).Times(0);
  EXPECT_CALL(mock_env, NewFloatArray(_)).Times(0);
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _)).Times(0);
  EXPECT_CALL(mock_env, NewDirectByteBuffer(_, _))
      .WillOnce([&](void* address, jlong capacity) -> jobject {
        EXPECT_NE(address, nullptr);
        EXPECT_EQ(capacity, static_cast<jlong>(expected_bytes.size()));
        const auto* ptr = static_cast<const uint8_t*>(address);
        captured_bytes.assign(ptr, ptr + capacity);
        direct_buffer_obj = tracker.AllocateNew<jobject>();
        return direct_buffer_obj;
      });
  EXPECT_CALL(mock_env, CallStaticObjectMethodV(handles.mutators_stack_class,
                                                handles.from_byte_buffer, _))
      .WillOnce([&](jclass, jmethodID, va_list args) -> jobject {
        EXPECT_EQ(va_arg(args, jobject), direct_buffer_obj);
        result_stack_obj = tracker.AllocateNew<jobject>();
        return result_stack_obj;
      });

  {
    auto java_stack = mapper->BuildJavaMutatorsStack(&mock_env, stack);
    ASSERT_FALSE(java_stack.is_null());
    EXPECT_EQ(java_stack.obj(), result_stack_obj);
    // The temporary DirectByteBuffer local ref must already be released; only
    // the returned FlutterMutatorsStack local ref remains alive.
    EXPECT_EQ(tracker.ActiveCount(), 1u);
  }
  EXPECT_EQ(tracker.ActiveCount(), 0u);
  EXPECT_EQ(captured_bytes, expected_bytes);
}

TEST(AndroidMutatorsMapperTest,
     BuildJavaMutatorsStackAbortsCleanlyOnDirectByteBufferException) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  handles.InstallLookupMocks(mock_env, tracker);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  auto mapper = AndroidMutatorsMapper::Create(&mock_env, /*allow_conics=*/true);
  ASSERT_NE(mapper, nullptr);

  ::testing::Mock::VerifyAndClearExpectations(&mock_env);
  tracker.InstallDefaults(mock_env);

  bool pending_exception = false;
  InstallExceptionFormattingMocks(mock_env, tracker, pending_exception);
  EXPECT_CALL(mock_env, NewObjectV(_, _, _))
      .WillRepeatedly([&](jclass, jmethodID, va_list) -> jobject {
        return tracker.AllocateNew<jobject>();
      });
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, NewDirectByteBuffer(_, _))
      .WillOnce([&](void*, jlong) -> jobject {
        pending_exception = true;
        return nullptr;
      });
  EXPECT_CALL(mock_env, CallStaticObjectMethodV(_, _, _)).Times(0);

  MutatorsStack stack;
  stack.PushOpacity(128);

  auto java_stack = mapper->BuildJavaMutatorsStack(&mock_env, stack);
  EXPECT_TRUE(java_stack.is_null());
  EXPECT_FALSE(pending_exception);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperTest,
     BuildJavaMutatorsStackAbortsCleanlyOnFromByteBufferException) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  handles.InstallLookupMocks(mock_env, tracker);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  auto mapper = AndroidMutatorsMapper::Create(&mock_env, /*allow_conics=*/true);
  ASSERT_NE(mapper, nullptr);

  ::testing::Mock::VerifyAndClearExpectations(&mock_env);
  tracker.InstallDefaults(mock_env);

  bool pending_exception = false;
  InstallExceptionFormattingMocks(mock_env, tracker, pending_exception);
  EXPECT_CALL(mock_env, NewObjectV(_, _, _))
      .WillRepeatedly([&](jclass, jmethodID, va_list) -> jobject {
        return tracker.AllocateNew<jobject>();
      });
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, NewDirectByteBuffer(_, _))
      .WillOnce([&](void*, jlong) -> jobject {
        return tracker.AllocateNew<jobject>();
      });
  EXPECT_CALL(mock_env, CallStaticObjectMethodV(_, _, _))
      .WillOnce([&](jclass, jmethodID, va_list) -> jobject {
        pending_exception = true;
        return nullptr;
      });

  MutatorsStack stack;
  stack.PushOpacity(128);

  auto java_stack = mapper->BuildJavaMutatorsStack(&mock_env, stack);
  EXPECT_TRUE(java_stack.is_null());
  EXPECT_FALSE(pending_exception);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperTest,
     BuildJavaMutatorsStackAbortsWhenExceptionAlreadyPending) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  handles.InstallLookupMocks(mock_env, tracker);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  auto mapper = AndroidMutatorsMapper::Create(&mock_env, /*allow_conics=*/true);
  ASSERT_NE(mapper, nullptr);

  ::testing::Mock::VerifyAndClearExpectations(&mock_env);
  tracker.InstallDefaults(mock_env);

  bool pending_exception = true;
  InstallExceptionFormattingMocks(mock_env, tracker, pending_exception);
  EXPECT_CALL(mock_env, NewObjectV(_, _, _))
      .WillRepeatedly([&](jclass clazz, jmethodID, va_list) -> jobject {
        EXPECT_NE(clazz, handles.mutators_stack_class);
        return tracker.AllocateNew<jobject>();
      });
  EXPECT_CALL(mock_env, NewDirectByteBuffer(_, _)).Times(0);
  EXPECT_CALL(mock_env, CallStaticObjectMethodV(_, _, _)).Times(0);
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _)).WillRepeatedly(Return());

  MutatorsStack stack;
  stack.PushOpacity(128);

  auto java_stack = mapper->BuildJavaMutatorsStack(&mock_env, stack);
  EXPECT_TRUE(java_stack.is_null());
  EXPECT_FALSE(pending_exception);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

}  // namespace
}  // namespace testing
}  // namespace flutter
