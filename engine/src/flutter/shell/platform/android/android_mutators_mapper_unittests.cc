// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "flutter/shell/platform/android/android_mutators_mapper.h"

#include <csignal>
#include <cstdarg>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <string>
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
using ::testing::ElementsAre;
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

// Distinct synthetic JNI handles so tests can verify exact method/field routing
// rather than only total call counts.
struct StubJniHandles {
  const jclass mutators_stack_class = reinterpret_cast<jclass>(0x1001);
  const jclass path_class = reinterpret_cast<jclass>(0x1002);
  const jclass path_fill_type_class = reinterpret_cast<jclass>(0x1003);

  const jmethodID mutators_stack_init = reinterpret_cast<jmethodID>(0x2001);
  const jmethodID push_transform = reinterpret_cast<jmethodID>(0x2002);
  const jmethodID push_clip_rect = reinterpret_cast<jmethodID>(0x2003);
  const jmethodID push_clip_rrect = reinterpret_cast<jmethodID>(0x2004);
  const jmethodID push_opacity = reinterpret_cast<jmethodID>(0x2005);
  const jmethodID push_clip_path = reinterpret_cast<jmethodID>(0x2006);

  const jmethodID path_init = reinterpret_cast<jmethodID>(0x3001);
  const jmethodID path_set_fill_type = reinterpret_cast<jmethodID>(0x3002);
  const jmethodID path_move_to = reinterpret_cast<jmethodID>(0x3003);
  const jmethodID path_line_to = reinterpret_cast<jmethodID>(0x3004);
  const jmethodID path_quad_to = reinterpret_cast<jmethodID>(0x3005);
  const jmethodID path_cubic_to = reinterpret_cast<jmethodID>(0x3006);
  const jmethodID path_conic_to = reinterpret_cast<jmethodID>(0x3007);
  const jmethodID path_close = reinterpret_cast<jmethodID>(0x3008);

  const jfieldID fill_type_winding = reinterpret_cast<jfieldID>(0x4001);
  const jfieldID fill_type_even_odd = reinterpret_cast<jfieldID>(0x4002);
  const jobject fill_type_winding_obj = reinterpret_cast<jobject>(0x4101);
  const jobject fill_type_even_odd_obj = reinterpret_cast<jobject>(0x4102);

  void InstallLookupMocks(MockJNIEnv& mock_env,
                          LocalRefTracker& tracker,
                          bool include_conic_to,
                          bool* pending_exception = nullptr) const {
    EXPECT_CALL(mock_env, FindClass(_))
        .WillRepeatedly([&, this](const char* name) -> jclass {
          if (std::strcmp(name,
                          "io/flutter/embedding/engine/mutatorsstack/"
                          "FlutterMutatorsStack") == 0) {
            tracker.active[mutators_stack_class] += 1;
            return mutators_stack_class;
          }
          if (std::strcmp(name, "android/graphics/Path") == 0) {
            tracker.active[path_class] += 1;
            return path_class;
          }
          if (std::strcmp(name, "android/graphics/Path$FillType") == 0) {
            tracker.active[path_fill_type_class] += 1;
            return path_fill_type_class;
          }
          return nullptr;
        });

    EXPECT_CALL(mock_env, GetMethodID(_, _, _))
        .WillRepeatedly(
            [this, include_conic_to, pending_exception](
                jclass clazz, const char* name, const char* sig) -> jmethodID {
              if (clazz == mutators_stack_class) {
                if (std::strcmp(name, "<init>") == 0) {
                  return mutators_stack_init;
                }
                if (std::strcmp(name, "pushTransform") == 0) {
                  return push_transform;
                }
                if (std::strcmp(name, "pushClipRect") == 0) {
                  return push_clip_rect;
                }
                if (std::strcmp(name, "pushClipRRect") == 0) {
                  return push_clip_rrect;
                }
                if (std::strcmp(name, "pushOpacity") == 0) {
                  return push_opacity;
                }
                if (std::strcmp(name, "pushClipPath") == 0) {
                  return push_clip_path;
                }
              } else if (clazz == path_class) {
                if (std::strcmp(name, "<init>") == 0) {
                  return path_init;
                }
                if (std::strcmp(name, "setFillType") == 0) {
                  return path_set_fill_type;
                }
                if (std::strcmp(name, "moveTo") == 0) {
                  return path_move_to;
                }
                if (std::strcmp(name, "lineTo") == 0) {
                  return path_line_to;
                }
                if (std::strcmp(name, "quadTo") == 0) {
                  return path_quad_to;
                }
                if (std::strcmp(name, "cubicTo") == 0) {
                  return path_cubic_to;
                }
                if (std::strcmp(name, "conicTo") == 0) {
                  if (!include_conic_to) {
                    if (pending_exception != nullptr) {
                      *pending_exception = true;
                    }
                    return nullptr;
                  }
                  return path_conic_to;
                }
                if (std::strcmp(name, "close") == 0) {
                  return path_close;
                }
              }
              return nullptr;
            });

    EXPECT_CALL(mock_env, GetStaticFieldID(_, _, _))
        .WillRepeatedly([this](jclass clazz, const char* name,
                               const char* sig) -> jfieldID {
          if (clazz == path_fill_type_class) {
            if (std::strcmp(name, "WINDING") == 0) {
              return fill_type_winding;
            }
            if (std::strcmp(name, "EVEN_ODD") == 0) {
              return fill_type_even_odd;
            }
          }
          return nullptr;
        });

    EXPECT_CALL(mock_env, GetStaticObjectField(_, _))
        .WillRepeatedly([&, this](jclass clazz, jfieldID field_id) -> jobject {
          if (clazz == path_fill_type_class) {
            if (field_id == fill_type_winding) {
              tracker.active[fill_type_winding_obj] += 1;
              return fill_type_winding_obj;
            }
            if (field_id == fill_type_even_odd) {
              tracker.active[fill_type_even_odd_obj] += 1;
              return fill_type_even_odd_obj;
            }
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
  // Must not look up Path$FillType fields when an exception is already pending.
  EXPECT_CALL(mock_env, GetStaticFieldID(_, _, _)).Times(0);

  EXPECT_EQ(AndroidMutatorsMapper::Create(&mock_env), nullptr);
  EXPECT_FALSE(pending_exception);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperTest, CreateSucceedsWhenConicToIsMissing) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  bool pending_exception = false;
  handles.InstallLookupMocks(mock_env, tracker, /*include_conic_to=*/false,
                             &pending_exception);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly([&]() -> jboolean {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
  });
  // Optional Path.conicTo lookup on API < 34 must clear silently without
  // spamming logcat via ExceptionDescribe.
  EXPECT_CALL(mock_env, ExceptionDescribe()).Times(0);
  EXPECT_CALL(mock_env, ExceptionClear()).WillOnce([&]() {
    pending_exception = false;
  });

  auto mapper = AndroidMutatorsMapper::Create(&mock_env);
  ASSERT_NE(mapper, nullptr);
  EXPECT_FALSE(pending_exception);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperTest,
     BuildJavaMutatorsStackForwardsAllMutatorTypesWithExactArguments) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  handles.InstallLookupMocks(mock_env, tracker, /*include_conic_to=*/true);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  auto mapper = AndroidMutatorsMapper::Create(&mock_env);
  ASSERT_NE(mapper, nullptr);
  EXPECT_EQ(tracker.ActiveCount(), 0u);

  jobject mutators_stack_obj = nullptr;
  jobject path_obj = nullptr;
  std::unordered_map<jfloatArray, std::vector<float>> float_arrays;

  EXPECT_CALL(mock_env, NewObjectV(_, _, _))
      .Times(2)
      .WillOnce([&](jclass clazz, jmethodID method, va_list) -> jobject {
        EXPECT_EQ(clazz, handles.mutators_stack_class);
        EXPECT_EQ(method, handles.mutators_stack_init);
        mutators_stack_obj = tracker.AllocateNew<jobject>();
        return mutators_stack_obj;
      })
      .WillOnce([&](jclass clazz, jmethodID method, va_list) -> jobject {
        EXPECT_EQ(clazz, handles.path_class);
        EXPECT_EQ(method, handles.path_init);
        path_obj = tracker.AllocateNew<jobject>();
        return path_obj;
      });
  // Path.FillType enum constants are cached during Create(), so no per-frame
  // GetStaticObjectField call should occur.
  EXPECT_CALL(mock_env, GetStaticObjectField(_, _)).Times(0);
  EXPECT_CALL(mock_env, NewFloatArray(_))
      .WillRepeatedly([&](jsize len) -> jfloatArray {
        auto arr = tracker.AllocateNew<jfloatArray>();
        float_arrays[arr].resize(static_cast<size_t>(len));
        return arr;
      });
  EXPECT_CALL(mock_env, SetFloatArrayRegion(_, _, _, _))
      .WillRepeatedly(
          [&](jfloatArray arr, jsize start, jsize len, const jfloat* buf) {
            ASSERT_EQ(start, 0);
            auto& storage = float_arrays.at(arr);
            ASSERT_EQ(storage.size(), static_cast<size_t>(len));
            std::copy(buf, buf + len, storage.begin());
          });

  std::vector<float> pushed_transform;
  std::vector<float> pushed_clip_rect;
  int clip_rrect_calls = 0;
  float pushed_opacity = -1.0f;
  jobject pushed_clip_path = nullptr;
  int set_fill_type_calls = 0;
  int move_to_calls = 0;
  int line_to_calls = 0;
  int quad_to_calls = 0;
  int conic_to_calls = 0;
  int cubic_to_calls = 0;
  int close_calls = 0;

  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
      .WillRepeatedly([&](jobject obj, jmethodID method, va_list args) {
        if (obj == mutators_stack_obj) {
          if (method == handles.push_transform) {
            auto arr = va_arg(args, jfloatArray);
            pushed_transform = float_arrays.at(arr);
          } else if (method == handles.push_clip_rect) {
            // float promotes to double in C variadic calls.
            pushed_clip_rect = {
                static_cast<float>(va_arg(args, double)),
                static_cast<float>(va_arg(args, double)),
                static_cast<float>(va_arg(args, double)),
                static_cast<float>(va_arg(args, double)),
            };
          } else if (method == handles.push_clip_rrect) {
            ++clip_rrect_calls;
            (void)va_arg(args, double);
            (void)va_arg(args, double);
            (void)va_arg(args, double);
            (void)va_arg(args, double);
            auto radii_arr = va_arg(args, jfloatArray);
            EXPECT_THAT(
                float_arrays.at(radii_arr),
                ElementsAre(4.0f, 4.0f, 4.0f, 4.0f, 4.0f, 4.0f, 4.0f, 4.0f));
          } else if (method == handles.push_opacity) {
            pushed_opacity = static_cast<float>(va_arg(args, double));
          } else if (method == handles.push_clip_path) {
            pushed_clip_path = va_arg(args, jobject);
          } else {
            ADD_FAILURE() << "Unexpected FlutterMutatorsStack method: "
                          << method;
          }
        } else if (obj == path_obj) {
          if (method == handles.path_set_fill_type) {
            EXPECT_EQ(va_arg(args, jobject), handles.fill_type_even_odd_obj);
            ++set_fill_type_calls;
          } else if (method == handles.path_move_to) {
            ++move_to_calls;
          } else if (method == handles.path_line_to) {
            ++line_to_calls;
          } else if (method == handles.path_quad_to) {
            ++quad_to_calls;
          } else if (method == handles.path_conic_to) {
            ++conic_to_calls;
          } else if (method == handles.path_cubic_to) {
            ++cubic_to_calls;
          } else if (method == handles.path_close) {
            ++close_calls;
          } else {
            ADD_FAILURE() << "Unexpected Path method: " << method;
          }
        } else {
          ADD_FAILURE() << "Unexpected receiver object: " << obj;
        }
      });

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
      DlRect::MakeLTRB(0, 0, 20, 20), 4.0f));
  // Opacity byte 128 out of 255 (~0.502f).
  constexpr uint8_t kHalfAlpha = 128;
  stack.PushOpacity(kHalfAlpha);
  stack.PushClipPath(path_builder.TakePath());

  {
    auto java_stack = mapper->BuildJavaMutatorsStack(&mock_env, stack);
    ASSERT_FALSE(java_stack.is_null());
    EXPECT_EQ(java_stack.obj(), mutators_stack_obj);
    // Only the returned FlutterMutatorsStack local ref remains alive.
    EXPECT_EQ(tracker.ActiveCount(), 1u);
  }

  EXPECT_EQ(tracker.ActiveCount(), 0u);
  EXPECT_THAT(pushed_transform, ElementsAre(1.0f, 0.0f, 2.0f, 0.0f, 1.0f, 3.0f,
                                            0.0f, 0.0f, 1.0f));
  EXPECT_THAT(pushed_clip_rect, ElementsAre(1.0f, 2.0f, 40.0f, 50.0f));
  EXPECT_EQ(clip_rrect_calls, 2);
  EXPECT_THAT(pushed_opacity, FloatEq(kHalfAlpha / 255.0f));
  EXPECT_EQ(pushed_clip_path, path_obj);
  EXPECT_EQ(set_fill_type_calls, 1);
  EXPECT_EQ(move_to_calls, 1);
  // Explicit LineTo plus implicit closing LineTo synthesized by SkPath::Iter.
  EXPECT_EQ(line_to_calls, 2);
  EXPECT_EQ(quad_to_calls, 1);
  EXPECT_EQ(conic_to_calls, 1);
  EXPECT_EQ(cubic_to_calls, 1);
  EXPECT_EQ(close_calls, 1);
}

TEST(AndroidMutatorsMapperTest,
     BuildJavaMutatorsStackDecomposesConicsWhenConicToUnavailable) {
  ScopedMockJNIEnv env_scope;
  MockJNIEnv& mock_env = env_scope.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  StubJniHandles handles;
  bool pending_exception = false;
  handles.InstallLookupMocks(mock_env, tracker, /*include_conic_to=*/false,
                             &pending_exception);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly([&]() -> jboolean {
    return pending_exception ? JNI_TRUE : JNI_FALSE;
  });
  EXPECT_CALL(mock_env, ExceptionClear()).WillOnce([&]() {
    pending_exception = false;
  });

  auto mapper = AndroidMutatorsMapper::Create(&mock_env);
  ASSERT_NE(mapper, nullptr);

  jobject mutators_stack_obj = nullptr;
  jobject path_obj = nullptr;
  EXPECT_CALL(mock_env, NewObjectV(_, _, _))
      .Times(2)
      .WillOnce([&](jclass, jmethodID, va_list) -> jobject {
        mutators_stack_obj = tracker.AllocateNew<jobject>();
        return mutators_stack_obj;
      })
      .WillOnce([&](jclass, jmethodID, va_list) -> jobject {
        path_obj = tracker.AllocateNew<jobject>();
        return path_obj;
      });
  EXPECT_CALL(mock_env, GetStaticObjectField(_, _)).Times(0);

  int quad_to_calls = 0;
  int conic_to_calls = 0;
  int push_clip_path_calls = 0;
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
      .WillRepeatedly([&](jobject obj, jmethodID method, va_list) {
        if (obj == path_obj) {
          if (method == handles.path_quad_to) {
            ++quad_to_calls;
          } else if (method == handles.path_conic_to) {
            ++conic_to_calls;
          }
        } else if (obj == mutators_stack_obj &&
                   method == handles.push_clip_path) {
          ++push_clip_path_calls;
        }
      });

  DlPathBuilder path_builder;
  path_builder.MoveTo({0.0f, 0.0f})
      .ConicCurveTo({10.0f, 20.0f}, {20.0f, 0.0f}, 0.707f)
      .Close();
  MutatorsStack stack;
  stack.PushClipPath(path_builder.TakePath());

  {
    auto java_stack = mapper->BuildJavaMutatorsStack(&mock_env, stack);
    ASSERT_FALSE(java_stack.is_null());
  }

  EXPECT_EQ(conic_to_calls, 0);
  EXPECT_GT(quad_to_calls, 0);
  EXPECT_EQ(push_clip_path_calls, 1);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST(AndroidMutatorsMapperDeathTest,
     BuildJavaMutatorsStackFailsFastOnPathInitException) {
  // On Android, FML_CHECK logs to logcat rather than stderr before calling
  // abort(), so assert SIGABRT directly.
  EXPECT_EXIT(
      {
        ScopedMockJNIEnv env_scope;
        MockJNIEnv& mock_env = env_scope.env();
        LocalRefTracker tracker;
        tracker.InstallDefaults(mock_env);

        StubJniHandles handles;
        handles.InstallLookupMocks(mock_env, tracker,
                                   /*include_conic_to=*/true);
        EXPECT_CALL(mock_env, ExceptionCheck())
            .WillRepeatedly(Return(JNI_FALSE));

        auto mapper = AndroidMutatorsMapper::Create(&mock_env);
        ASSERT_NE(mapper, nullptr);

        ::testing::Mock::VerifyAndClearExpectations(&mock_env);
        tracker.InstallDefaults(mock_env);

        bool pending_exception = false;
        InstallExceptionFormattingMocks(mock_env, tracker, pending_exception);

        jobject mutators_stack_obj = nullptr;
        int new_object_calls = 0;
        EXPECT_CALL(mock_env, NewObjectV(_, _, _))
            .WillRepeatedly([&](jclass, jmethodID, va_list) -> jobject {
              ++new_object_calls;
              if (new_object_calls == 1) {
                mutators_stack_obj = tracker.AllocateNew<jobject>();
                return mutators_stack_obj;
              }
              if (new_object_calls == 2) {
                // Simulate android.graphics.Path.<init> throwing an exception.
                pending_exception = true;
                return nullptr;
              }
              return tracker.AllocateNew<jobject>();
            });
        // If any Path or pushClipPath method runs after the exception instead
        // of aborting immediately, exit 0 so EXPECT_DEATH fails.
        EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
            .WillRepeatedly([&](jobject obj, jmethodID, va_list) {
              if (obj == mutators_stack_obj) {
                std::_Exit(0);
              }
            });

        DlPathBuilder path_builder;
        path_builder.SetFillType(DlPathFillType::kOdd)
            .MoveTo({0.0f, 0.0f})
            .LineTo({10.0f, 5.0f})
            .Close();
        MutatorsStack stack;
        stack.PushClipPath(path_builder.TakePath());

        (void)mapper->BuildJavaMutatorsStack(&mock_env, stack);
      },
      ::testing::KilledBySignal(SIGABRT), "");
}

TEST(AndroidMutatorsMapperDeathTest,
     BuildJavaMutatorsStackFailsFastOnMidPathException) {
  EXPECT_EXIT(
      {
        ScopedMockJNIEnv env_scope;
        MockJNIEnv& mock_env = env_scope.env();
        LocalRefTracker tracker;
        tracker.InstallDefaults(mock_env);

        StubJniHandles handles;
        handles.InstallLookupMocks(mock_env, tracker,
                                   /*include_conic_to=*/true);
        EXPECT_CALL(mock_env, ExceptionCheck())
            .WillRepeatedly(Return(JNI_FALSE));

        auto mapper = AndroidMutatorsMapper::Create(&mock_env);
        ASSERT_NE(mapper, nullptr);

        ::testing::Mock::VerifyAndClearExpectations(&mock_env);
        tracker.InstallDefaults(mock_env);

        bool pending_exception = false;
        InstallExceptionFormattingMocks(mock_env, tracker, pending_exception);

        jobject mutators_stack_obj = nullptr;
        jobject path_obj = nullptr;
        int new_object_calls = 0;
        EXPECT_CALL(mock_env, NewObjectV(_, _, _))
            .WillRepeatedly([&](jclass, jmethodID, va_list) -> jobject {
              ++new_object_calls;
              if (new_object_calls == 1) {
                mutators_stack_obj = tracker.AllocateNew<jobject>();
                return mutators_stack_obj;
              }
              if (new_object_calls == 2) {
                path_obj = tracker.AllocateNew<jobject>();
                return path_obj;
              }
              return tracker.AllocateNew<jobject>();
            });

        EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
            .WillRepeatedly([&](jobject obj, jmethodID method, va_list) {
              if (obj == path_obj) {
                if (method == handles.path_set_fill_type) {
                  return;
                }
                if (method == handles.path_move_to) {
                  // Simulate Path.moveTo throwing an exception.
                  pending_exception = true;
                  return;
                }
                // Any subsequent Path call means we failed to abort
                // immediately.
                std::_Exit(0);
              } else if (obj == mutators_stack_obj) {
                std::_Exit(0);
              }
            });

        DlPathBuilder path_builder;
        path_builder.SetFillType(DlPathFillType::kNonZero)
            .MoveTo({0.0f, 0.0f})
            .LineTo({10.0f, 5.0f})
            .ConicCurveTo({15.0f, 10.0f}, {20.0f, 0.0f}, 0.707f)
            .Close();
        MutatorsStack stack;
        stack.PushClipPath(path_builder.TakePath());

        (void)mapper->BuildJavaMutatorsStack(&mock_env, stack);
      },
      ::testing::KilledBySignal(SIGABRT), "");
}

TEST(AndroidMutatorsMapperDeathTest,
     BuildJavaMutatorsStackFailsFastOnFloatArrayAllocationException) {
  EXPECT_EXIT(
      {
        ScopedMockJNIEnv env_scope;
        MockJNIEnv& mock_env = env_scope.env();
        LocalRefTracker tracker;
        tracker.InstallDefaults(mock_env);

        StubJniHandles handles;
        handles.InstallLookupMocks(mock_env, tracker,
                                   /*include_conic_to=*/true);
        EXPECT_CALL(mock_env, ExceptionCheck())
            .WillRepeatedly(Return(JNI_FALSE));

        auto mapper = AndroidMutatorsMapper::Create(&mock_env);
        ASSERT_NE(mapper, nullptr);

        ::testing::Mock::VerifyAndClearExpectations(&mock_env);
        tracker.InstallDefaults(mock_env);

        bool pending_exception = false;
        InstallExceptionFormattingMocks(mock_env, tracker, pending_exception);

        jobject mutators_stack_obj = nullptr;
        int new_object_calls = 0;
        EXPECT_CALL(mock_env, NewObjectV(_, _, _))
            .WillRepeatedly([&](jclass, jmethodID, va_list) -> jobject {
              ++new_object_calls;
              if (new_object_calls == 1) {
                mutators_stack_obj = tracker.AllocateNew<jobject>();
                return mutators_stack_obj;
              }
              return tracker.AllocateNew<jobject>();
            });
        EXPECT_CALL(mock_env, NewFloatArray(_))
            .WillOnce([&](jsize) -> jfloatArray {
              // Simulate OOM during jfloatArray allocation.
              pending_exception = true;
              return nullptr;
            });
        // Any follow-up array or pushTransform call means we didn't fail fast.
        EXPECT_CALL(mock_env, SetFloatArrayRegion(_, _, _, _))
            .WillRepeatedly([](jfloatArray, jsize, jsize, const jfloat*) {
              std::_Exit(0);
            });
        EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
            .WillRepeatedly([&](jobject obj, jmethodID, va_list) {
              if (obj == mutators_stack_obj) {
                std::_Exit(0);
              }
            });

        MutatorsStack stack;
        stack.PushTransform(DlMatrix::MakeTranslation({1.0f, 2.0f}));

        (void)mapper->BuildJavaMutatorsStack(&mock_env, stack);
      },
      ::testing::KilledBySignal(SIGABRT), "");
}

TEST(AndroidMutatorsMapperDeathTest,
     BuildJavaMutatorsStackFailsFastWhenExceptionAlreadyPending) {
  EXPECT_EXIT(
      {
        ScopedMockJNIEnv env_scope;
        MockJNIEnv& mock_env = env_scope.env();
        LocalRefTracker tracker;
        tracker.InstallDefaults(mock_env);

        StubJniHandles handles;
        handles.InstallLookupMocks(mock_env, tracker,
                                   /*include_conic_to=*/true);
        EXPECT_CALL(mock_env, ExceptionCheck())
            .WillRepeatedly(Return(JNI_FALSE));

        auto mapper = AndroidMutatorsMapper::Create(&mock_env);
        ASSERT_NE(mapper, nullptr);

        ::testing::Mock::VerifyAndClearExpectations(&mock_env);
        tracker.InstallDefaults(mock_env);

        bool pending_exception = true;
        InstallExceptionFormattingMocks(mock_env, tracker, pending_exception);
        EXPECT_CALL(mock_env, NewObjectV(_, _, _))
            .WillRepeatedly([&](jclass clazz, jmethodID, va_list) -> jobject {
              // Must abort before attempting to allocate FlutterMutatorsStack.
              if (clazz == handles.mutators_stack_class) {
                std::_Exit(0);
              }
              return tracker.AllocateNew<jobject>();
            });
        EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
            .WillRepeatedly(Return());

        MutatorsStack stack;
        // Arbitrary non-opaque alpha value (128/255) to populate the stack.
        constexpr uint8_t kHalfAlpha = 128;
        stack.PushOpacity(kHalfAlpha);

        (void)mapper->BuildJavaMutatorsStack(&mock_env, stack);
      },
      ::testing::KilledBySignal(SIGABRT), "");
}

}  // namespace
}  // namespace testing
}  // namespace flutter
