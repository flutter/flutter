// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <csignal>
#include <cstdarg>
#include <cstdint>
#include <cstdlib>
#include <unordered_map>
#include <vector>

#include "gmock/gmock.h"
#include "gtest/gtest.h"

#include "flutter/display_list/geometry/dl_path_builder.h"
#include "flutter/flow/embedded_views.h"
#include "flutter/fml/platform/android/jni_weak_ref.h"
#include "flutter/fml/platform/android/scoped_java_ref.h"
#include "flutter/shell/platform/android/android_shell_holder.h"
#include "flutter/shell/platform/android/jni/jni_mock.h"
#include "flutter/shell/platform/android/jni/mock_jni_env.h"
#include "flutter/shell/platform/android/platform_view_android.h"
#include "flutter/shell/platform/android/platform_view_android_jni_impl.h"
#include "impeller/toolkit/android/proc_table.h"
#include "impeller/toolkit/android/surface_transaction.h"

namespace flutter {
namespace testing {

using ::testing::_;
using ::testing::ElementsAre;
using ::testing::Return;
using ::testing::ReturnArg;

class PlatformViewAndroidJNIImplTest : public ::testing::Test {
 public:
  static void SetUpTestSuite() {
    static std::once_flag set_up_natives_flag;
    std::call_once(set_up_natives_flag, SetUpNatives);
  }

 private:
  static void SetUpNatives();
};

class MockJNIEnvProvider {
 public:
  MockJNIEnvProvider() { GetSharedMockJavaVM().SetJNIEnv(&env_); }
  ~MockJNIEnvProvider() { GetSharedMockJavaVM().SetJNIEnv(nullptr); }
  MockJNIEnv& env() { return env_; }

 private:
  MockJNIEnv env_;
};

void PlatformViewAndroidJNIImplTest::SetUpNatives() {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();

  const jclass kPlaceholderClass = reinterpret_cast<jclass>(100);
  const jfieldID kPlaceholderFieldID = reinterpret_cast<jfieldID>(200);
  const jmethodID kPlaceholderMethodID = reinterpret_cast<jmethodID>(300);
  const jobject kPlaceholderObject = reinterpret_cast<jobject>(400);

  EXPECT_CALL(mock_env, GetObjectRefType(_))
      .WillRepeatedly(Return(JNILocalRefType));
  EXPECT_CALL(mock_env, NewLocalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteLocalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, NewGlobalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteGlobalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, FindClass(_)).WillRepeatedly(Return(kPlaceholderClass));
  EXPECT_CALL(mock_env, GetFieldID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderFieldID));
  EXPECT_CALL(mock_env, GetMethodID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderMethodID));
  EXPECT_CALL(mock_env, GetStaticFieldID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderFieldID));
  EXPECT_CALL(mock_env, GetStaticObjectField(_, _))
      .WillRepeatedly(Return(kPlaceholderObject));
  EXPECT_CALL(mock_env, GetStaticMethodID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderMethodID));
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));
  EXPECT_CALL(mock_env, RegisterNatives(_, _, _)).WillRepeatedly(Return(0));

  PlatformViewAndroid::Register(&mock_env);
}

TEST_F(PlatformViewAndroidJNIImplTest, ImageGetHardwareBufferException) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();

  // Call ImageGetHardwareBuffer and simulate throwing an exception.
  // Verify that it clears the exception and does not abort the process.
  EXPECT_CALL(mock_env, GetObjectRefType(_))
      .WillRepeatedly(Return(JNILocalRefType));
  EXPECT_CALL(mock_env, NewLocalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteLocalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, CallObjectMethodV(_, _, _))
      .WillRepeatedly(Return(nullptr));
  EXPECT_CALL(mock_env, ExceptionCheck()).WillOnce(Return(JNI_TRUE));
  EXPECT_CALL(mock_env, ExceptionDescribe()).WillOnce(Return());
  EXPECT_CALL(mock_env, ExceptionClear()).Times(1).WillOnce(Return());

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_object;
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_object);

  fml::jni::ScopedJavaLocalRef<jobject> image(&mock_env,
                                              reinterpret_cast<jobject>(123));
  android_jni.ImageGetHardwareBuffer(image);
}

TEST_F(PlatformViewAndroidJNIImplTest,
       CreateTransactionRetainsGlobalRefUntilPublished) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);
  const jobject kJavaTxObj = reinterpret_cast<jobject>(0x2002);
  ASurfaceTransaction* const kNativeTx =
      reinterpret_cast<ASurfaceTransaction*>(0x3003);

  // Stub the NDK call so the fake Java object is never dereferenced.
  auto& from_java_proc =
      impeller::android::GetMutableProcTable().ASurfaceTransaction_fromJava;
  auto* real_from_java = from_java_proc.proc;
  from_java_proc.proc = [](JNIEnv*, jobject) -> ASurfaceTransaction* {
    return reinterpret_cast<ASurfaceTransaction*>(0x3003);
  };
  struct RestoreProc {
    decltype(from_java_proc.proc)* slot;
    decltype(from_java_proc.proc) prev;
    ~RestoreProc() { *slot = prev; }
  } restore{&from_java_proc.proc, real_from_java};

  EXPECT_CALL(mock_env, GetObjectRefType(_))
      .WillRepeatedly(Return(JNILocalRefType));
  EXPECT_CALL(mock_env, NewLocalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteLocalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, NewWeakGlobalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteWeakGlobalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));
  EXPECT_CALL(mock_env, CallObjectMethodV(kFlutterJniObj, _, _))
      .WillOnce(Return(kJavaTxObj));

  bool global_ref_alive = false;
  EXPECT_CALL(mock_env, NewGlobalRef(kJavaTxObj))
      .WillOnce([&](jobject obj) -> jobject {
        global_ref_alive = true;
        return obj;
      });
  EXPECT_CALL(mock_env, DeleteGlobalRef(kJavaTxObj)).WillOnce([&](jobject) {
    global_ref_alive = false;
  });

  bool publish_called = false;
  uint64_t received_cancel_handle = 0;
  EXPECT_CALL(mock_env, CallVoidMethodV(kFlutterJniObj, _, _))
      .WillOnce([&](jobject, jmethodID, va_list args) {
        // publishTransaction must receive the same transaction and cancel
        // handle while the global ref is still keeping it alive.
        va_list args_copy;
        va_copy(args_copy, args);
        EXPECT_EQ(va_arg(args_copy, jobject), kJavaTxObj);
        received_cancel_handle =
            static_cast<uint64_t>(va_arg(args_copy, jlong));
        va_end(args_copy);
        EXPECT_TRUE(global_ref_alive);
        publish_called = true;
      });

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

  std::function<bool(uint64_t)> publish_cb;
  ASurfaceTransaction* tx = android_jni.createTransaction(publish_cb);
  EXPECT_EQ(tx, kNativeTx);
  ASSERT_NE(publish_cb, nullptr);
  EXPECT_TRUE(global_ref_alive);
  EXPECT_FALSE(publish_called);

  EXPECT_TRUE(publish_cb(/*cancel_handle=*/42u));
  EXPECT_TRUE(publish_called);
  EXPECT_EQ(received_cancel_handle, 42u);
  EXPECT_FALSE(global_ref_alive);
}

TEST_F(PlatformViewAndroidJNIImplTest,
       PublishCancelsUnappliedIfFlutterJNIWasCollected) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);
  const jobject kJavaTxObj = reinterpret_cast<jobject>(0x2002);

  // Stub the NDK calls so the fake objects are never dereferenced.
  auto& proc_table = impeller::android::GetMutableProcTable();
  auto* real_from_java = proc_table.ASurfaceTransaction_fromJava.proc;
  auto* real_apply = proc_table.ASurfaceTransaction_apply.proc;
  auto* real_set_on_complete =
      proc_table.ASurfaceTransaction_setOnComplete.proc;
  proc_table.ASurfaceTransaction_fromJava.proc =
      [](JNIEnv*, jobject) -> ASurfaceTransaction* {
    return reinterpret_cast<ASurfaceTransaction*>(0x3003);
  };
  static ASurfaceTransaction* applied_tx;
  applied_tx = nullptr;
  proc_table.ASurfaceTransaction_apply.proc = [](ASurfaceTransaction* tx) {
    applied_tx = tx;
  };
  proc_table.ASurfaceTransaction_setOnComplete.proc =
      [](ASurfaceTransaction*, void*, ASurfaceTransaction_OnComplete) {};
  struct RestoreProcs {
    impeller::android::ProcTable& table;
    decltype(real_from_java) from_java;
    decltype(real_apply) apply;
    decltype(real_set_on_complete) set_on_complete;
    ~RestoreProcs() {
      table.ASurfaceTransaction_fromJava.proc = from_java;
      table.ASurfaceTransaction_apply.proc = apply;
      table.ASurfaceTransaction_setOnComplete.proc = set_on_complete;
    }
  } restore{proc_table, real_from_java, real_apply, real_set_on_complete};

  // Resolving the weak FlutterJNI ref goes through NewLocalRef. Once
  // `flutter_jni_collected` is set, model the object having been collected.
  bool flutter_jni_collected = false;
  EXPECT_CALL(mock_env, GetObjectRefType(_))
      .WillRepeatedly(Return(JNILocalRefType));
  EXPECT_CALL(mock_env, NewLocalRef(_))
      .WillRepeatedly([&](jobject obj) -> jobject {
        return (obj == kFlutterJniObj && flutter_jni_collected) ? nullptr : obj;
      });
  EXPECT_CALL(mock_env, DeleteLocalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, NewWeakGlobalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteWeakGlobalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));
  EXPECT_CALL(mock_env, CallObjectMethodV(kFlutterJniObj, _, _))
      .WillOnce(Return(kJavaTxObj));

  bool global_ref_alive = false;
  EXPECT_CALL(mock_env, NewGlobalRef(kJavaTxObj))
      .WillOnce([&](jobject obj) -> jobject {
        global_ref_alive = true;
        return obj;
      });
  EXPECT_CALL(mock_env, DeleteGlobalRef(kJavaTxObj)).WillOnce([&](jobject) {
    global_ref_alive = false;
  });

  // There is no FlutterJNI to publish to.
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _)).Times(0);

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

  std::function<bool(uint64_t)> publish_cb;
  ASurfaceTransaction* tx = android_jni.createTransaction(publish_cb);
  ASSERT_NE(tx, nullptr);
  ASSERT_NE(publish_cb, nullptr);

  flutter_jni_collected = true;
  int cancel_calls = 0;
  uint64_t out_handle = 999u;
  impeller::android::SurfaceTransaction wrapped(tx, publish_cb);
  EXPECT_FALSE(wrapped.Apply(nullptr, [&]() { cancel_calls++; }, &out_handle));
  // Failed publication returns false and retires the registry handle directly
  // without invoking on_cancel (avoiding double-accounting in the caller) or
  // applying an untracked native transaction.
  EXPECT_EQ(applied_tx, nullptr);
  EXPECT_EQ(out_handle, 0u);
  EXPECT_EQ(cancel_calls, 0);
  EXPECT_FALSE(global_ref_alive);

  // A second invocation returns false and does not touch the transaction again.
  EXPECT_FALSE(publish_cb(0u));
  EXPECT_EQ(applied_tx, nullptr);
  EXPECT_EQ(cancel_calls, 0);
}

TEST_F(PlatformViewAndroidJNIImplTest,
       PublishExceptionReturnsFalseFromApplyWithoutInvokingOnCancel) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);
  const jobject kJavaTxObj = reinterpret_cast<jobject>(0x2002);

  auto& proc_table = impeller::android::GetMutableProcTable();
  auto* real_from_java = proc_table.ASurfaceTransaction_fromJava.proc;
  auto* real_apply = proc_table.ASurfaceTransaction_apply.proc;
  auto* real_set_on_complete =
      proc_table.ASurfaceTransaction_setOnComplete.proc;
  proc_table.ASurfaceTransaction_fromJava.proc =
      [](JNIEnv*, jobject) -> ASurfaceTransaction* {
    return reinterpret_cast<ASurfaceTransaction*>(0x3004);
  };
  static ASurfaceTransaction* applied_tx;
  static void* registered_ctx;
  static ASurfaceTransaction_OnComplete registered_fn;
  applied_tx = nullptr;
  registered_ctx = nullptr;
  registered_fn = nullptr;
  proc_table.ASurfaceTransaction_apply.proc = [](ASurfaceTransaction* tx) {
    applied_tx = tx;
  };
  proc_table.ASurfaceTransaction_setOnComplete.proc =
      [](ASurfaceTransaction*, void* ctx, ASurfaceTransaction_OnComplete fn) {
        registered_ctx = ctx;
        registered_fn = fn;
      };
  struct RestoreProcTable {
    impeller::android::ProcTable& table;
    decltype(real_from_java) from_java;
    decltype(real_apply) apply;
    decltype(real_set_on_complete) set_on_complete;
    ~RestoreProcTable() {
      table.ASurfaceTransaction_fromJava.proc = from_java;
      table.ASurfaceTransaction_apply.proc = apply;
      table.ASurfaceTransaction_setOnComplete.proc = set_on_complete;
    }
  } restore{proc_table, real_from_java, real_apply, real_set_on_complete};

  EXPECT_CALL(mock_env, GetObjectRefType(_))
      .WillRepeatedly(Return(JNILocalRefType));
  EXPECT_CALL(mock_env, NewLocalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteLocalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, NewWeakGlobalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteWeakGlobalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, CallObjectMethodV(kFlutterJniObj, _, _))
      .WillOnce(Return(kJavaTxObj));
  EXPECT_CALL(mock_env, NewGlobalRef(kJavaTxObj)).WillOnce(Return(kJavaTxObj));
  EXPECT_CALL(mock_env, DeleteGlobalRef(kJavaTxObj)).Times(1);
  // First ExceptionCheck (after createUnpublishedTransaction) succeeds;
  // second ExceptionCheck (after publishTransaction) reports a Java exception.
  EXPECT_CALL(mock_env, ExceptionCheck())
      .WillOnce(Return(JNI_FALSE))
      .WillOnce(Return(JNI_TRUE));
  EXPECT_CALL(mock_env, ExceptionDescribe()).Times(1);
  EXPECT_CALL(mock_env, ExceptionClear()).Times(1);
  EXPECT_CALL(mock_env, CallVoidMethodV(kFlutterJniObj, _, _)).Times(1);

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

  std::function<bool(uint64_t)> publish_cb;
  ASurfaceTransaction* tx = android_jni.createTransaction(publish_cb);
  ASSERT_NE(tx, nullptr);

  int complete_calls = 0;
  int cancel_calls = 0;
  impeller::android::SurfaceTransaction wrapped(tx, publish_cb);
  EXPECT_FALSE(wrapped.Apply([&](auto) { complete_calls++; },
                             [&]() { cancel_calls++; }));
  EXPECT_EQ(applied_tx, nullptr);
  EXPECT_EQ(cancel_calls, 0);
  // Registry entry was retired on publish failure, so a late OnComplete is a
  // no-op.
  ASSERT_NE(registered_fn, nullptr);
  registered_fn(registered_ctx,
                reinterpret_cast<ASurfaceTransactionStats*>(0x1));
  EXPECT_EQ(complete_calls, 0);
}

TEST_F(PlatformViewAndroidJNIImplTest, SetViewportMetricsEmptyArrays) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();

  typedef void (*SetViewportMetricsFn)(
      JNIEnv*, jobject, jlong, jfloat, jint, jint, jint, jint, jint, jint, jint,
      jint, jint, jint, jint, jint, jint, jint, jint, jintArray, jintArray,
      jintArray, jint, jint, jint, jint, jint, jint, jint, jint);

  SetViewportMetricsFn set_viewport_metrics = nullptr;

  const jclass kPlaceholderClass = reinterpret_cast<jclass>(100);
  const jfieldID kPlaceholderFieldID = reinterpret_cast<jfieldID>(200);
  const jmethodID kPlaceholderMethodID = reinterpret_cast<jmethodID>(300);

  EXPECT_CALL(mock_env, GetObjectRefType(_))
      .WillRepeatedly(Return(JNILocalRefType));
  EXPECT_CALL(mock_env, NewLocalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteLocalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, NewGlobalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteGlobalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, FindClass(_)).WillRepeatedly(Return(kPlaceholderClass));
  EXPECT_CALL(mock_env, GetFieldID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderFieldID));
  EXPECT_CALL(mock_env, GetMethodID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderMethodID));
  EXPECT_CALL(mock_env, GetStaticFieldID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderFieldID));
  EXPECT_CALL(mock_env, GetStaticObjectField(_, _))
      .WillRepeatedly(Return(reinterpret_cast<jobject>(400)));
  EXPECT_CALL(mock_env, GetStaticMethodID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderMethodID));
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  EXPECT_CALL(mock_env, RegisterNatives(_, _, _))
      .WillRepeatedly(
          [&](jclass clazz, const JNINativeMethod* methods, jint nMethods) {
            for (jint i = 0; i < nMethods; ++i) {
              if (strcmp(methods[i].name, "nativeSetViewportMetrics") == 0) {
                set_viewport_metrics =
                    reinterpret_cast<SetViewportMetricsFn>(methods[i].fnPtr);
              }
            }
            return 0;
          });

  PlatformViewAndroid::Register(&mock_env);

  ASSERT_NE(set_viewport_metrics, nullptr);

  EXPECT_CALL(mock_env, GetArrayLength(_)).WillRepeatedly(Return(0));
  EXPECT_CALL(mock_env, GetIntArrayRegion(_, _, _, _)).Times(0);

  Settings settings;
  settings.enable_software_rendering = false;
  auto jni = std::make_shared<JNIMock>();
  auto holder = std::make_unique<AndroidShellHolder>(
      settings, jni, AndroidRenderingAPI::kImpellerOpenGLES);

  jobject jcaller = reinterpret_cast<jobject>(123);
  jintArray bounds = reinterpret_cast<jintArray>(456);
  jintArray type = reinterpret_cast<jintArray>(789);
  jintArray state = reinterpret_cast<jintArray>(1011);

  set_viewport_metrics(&mock_env, jcaller,
                       reinterpret_cast<jlong>(holder.get()), 1.0f, 100, 100, 0,
                       0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, bounds, type, state,
                       0, 0, 0, 0, 0, 0, 0, 0);
}

// The load order is exercised with an injected loader rather than real
// dlopen(): the property under test is purely the ordering (first-to-last,
// stop at the first that loads), and a fake loader makes that deterministic
// and free of any platform- or system-library-specific behavior. Whether a
// given path format is actually loadable is covered end-to-end by
// dev/integration_tests/deferred_components_test.
TEST(FindFirstLoadableLibraryTest, TriesInOrderAndStopsAtFirstSuccess) {
  std::vector<std::string> attempted;
  void* const handle = reinterpret_cast<void*>(0x1234);
  auto opener = [&](const std::string& path) -> void* {
    attempted.push_back(path);
    return path == "b" ? handle : nullptr;
  };
  EXPECT_EQ(FindFirstLoadableLibrary({"a", "b", "c"}, opener), handle);
  // "c" is never attempted because "b" already loaded.
  EXPECT_THAT(attempted, ElementsAre("a", "b"));
}

TEST(FindFirstLoadableLibraryTest, TriesAllAndReturnsNullWhenNoneLoad) {
  std::vector<std::string> attempted;
  auto opener = [&](const std::string& path) -> void* {
    attempted.push_back(path);
    return nullptr;
  };
  EXPECT_EQ(FindFirstLoadableLibrary({"a", "b"}, opener), nullptr);
  EXPECT_THAT(attempted, ElementsAre("a", "b"));
}

TEST(FindFirstLoadableLibraryTest, EmptyReturnsNull) {
  EXPECT_EQ(FindFirstLoadableLibrary(
                {}, [](const std::string&) -> void* { return nullptr; }),
            nullptr);
}

namespace {

struct LocalRefTracker {
  std::vector<std::unordered_map<jobject, int>> frames{1};
  uintptr_t next_id = 0x5000;

  template <typename T>
  T TrackNew(T ref) {
    if (ref != nullptr) {
      ++frames.back()[reinterpret_cast<jobject>(ref)];
    }
    return ref;
  }

  template <typename T>
  T AllocateNew() {
    return TrackNew(reinterpret_cast<T>(next_id++));
  }

  void TrackDelete(jobject ref) {
    if (ref == nullptr) {
      return;
    }
    for (auto it = frames.rbegin(); it != frames.rend(); ++it) {
      auto found = it->find(ref);
      if (found != it->end()) {
        if (--found->second == 0) {
          it->erase(found);
        }
        return;
      }
    }
    ADD_FAILURE() << "DeleteLocalRef called on untracked or already-deleted "
                     "local reference: "
                  << ref;
  }

  jint PushFrame(jint capacity) {
    frames.emplace_back();
    return JNI_OK;
  }

  jobject PopFrame(jobject result) {
    EXPECT_GT(frames.size(), 1u);
    if (frames.size() > 1u) {
      frames.pop_back();
    }
    if (result != nullptr) {
      TrackNew(result);
    }
    return result;
  }

  size_t ActiveCount() const {
    size_t total = 0;
    for (const auto& frame : frames) {
      for (const auto& [ref, count] : frame) {
        total += static_cast<size_t>(count);
      }
    }
    return total;
  }

  void InstallDefaults(MockJNIEnv& mock_env) {
    EXPECT_CALL(mock_env, GetObjectRefType(_))
        .WillRepeatedly(Return(JNILocalRefType));
    EXPECT_CALL(mock_env, NewLocalRef(_))
        .WillRepeatedly(
            [this](jobject obj) -> jobject { return TrackNew(obj); });
    EXPECT_CALL(mock_env, DeleteLocalRef(_))
        .WillRepeatedly([this](jobject obj) { TrackDelete(obj); });
    EXPECT_CALL(mock_env, NewWeakGlobalRef(_)).WillRepeatedly(ReturnArg<0>());
    EXPECT_CALL(mock_env, DeleteWeakGlobalRef(_)).WillRepeatedly(Return());
    EXPECT_CALL(mock_env, PushLocalFrame(_))
        .WillRepeatedly(
            [this](jint capacity) -> jint { return PushFrame(capacity); });
    EXPECT_CALL(mock_env, PopLocalFrame(_))
        .WillRepeatedly(
            [this](jobject result) -> jobject { return PopFrame(result); });
  }
};

}  // namespace

TEST_F(PlatformViewAndroidJNIImplTest,
       FlutterViewOnDisplayPlatformViewDeletesLocalRefs) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);

  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));
  EXPECT_CALL(mock_env, NewObjectV(_, _, _))
      .WillOnce([&](jclass, jmethodID, va_list) -> jobject {
        return tracker.AllocateNew<jobject>();
      });
  EXPECT_CALL(mock_env, NewFloatArray(_))
      .WillRepeatedly([&](jsize) -> jfloatArray {
        return tracker.AllocateNew<jfloatArray>();
      });
  EXPECT_CALL(mock_env, SetFloatArrayRegion(_, _, _, _))
      .WillRepeatedly(Return());

  int void_calls = 0;
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
      .WillRepeatedly([&](jobject, jmethodID, va_list) { ++void_calls; });

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

  MutatorsStack stack;
  stack.PushTransform(DlMatrix::MakeTranslation({4.0f, 8.0f}));
  stack.PushClipRect(DlRect::MakeLTRB(0.0f, 0.0f, 50.0f, 50.0f));
  stack.PushClipRRect(
      DlRoundRect::MakeRectRadius(DlRect::MakeLTRB(0, 0, 20, 20), 3.0f));
  stack.PushClipRSE(DlRoundSuperellipse::MakeRectRadius(
      DlRect::MakeLTRB(0, 0, 20, 20), 3.0f));

  android_jni.FlutterViewOnDisplayPlatformView(1, 0, 0, 100, 100, 100, 100,
                                               stack);

  // 4 mutator pushes + 1 final onDisplayPlatformView call.
  EXPECT_EQ(void_calls, 5);
  EXPECT_EQ(tracker.frames.size(), 1u);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST_F(PlatformViewAndroidJNIImplTest,
       FlutterViewOnDisplayPlatformViewForwardsOpacityAndClipPath) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);
  jobject mutators_stack_obj = nullptr;
  jobject path_obj = nullptr;

  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));
  // 1st NewObjectV: FlutterMutatorsStack; 2nd NewObjectV: android.graphics.Path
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
  // Path.FillType enum constants are cached at Register() time.
  EXPECT_CALL(mock_env, GetStaticObjectField(_, _)).Times(0);
  EXPECT_CALL(mock_env, NewFloatArray(_))
      .WillRepeatedly([&](jsize) -> jfloatArray {
        return tracker.AllocateNew<jfloatArray>();
      });
  EXPECT_CALL(mock_env, SetFloatArrayRegion(_, _, _, _))
      .WillRepeatedly(Return());

  int mutator_stack_calls = 0;
  int path_calls = 0;
  int display_calls = 0;
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
      .WillRepeatedly([&](jobject obj, jmethodID, va_list) {
        if (obj == mutators_stack_obj) {
          ++mutator_stack_calls;
        } else if (obj == path_obj) {
          ++path_calls;
        } else if (obj == kFlutterJniObj) {
          ++display_calls;
        }
      });

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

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
  stack.PushClipRect(DlRect::MakeLTRB(0.0f, 0.0f, 40.0f, 40.0f));
  stack.PushClipRRect(
      DlRoundRect::MakeRectRadius(DlRect::MakeLTRB(0, 0, 20, 20), 4.0f));
  stack.PushClipRSE(DlRoundSuperellipse::MakeRectRadius(
      DlRect::MakeLTRB(0, 0, 20, 20), 4.0f));
  stack.PushOpacity(180);
  stack.PushClipPath(path_builder.TakePath());

  android_jni.FlutterViewOnDisplayPlatformView(3, 0, 0, 100, 100, 100, 100,
                                               stack);

  // 6 mutators: transform, clipRect, clipRRect, clipRSE, opacity, clipPath.
  EXPECT_EQ(mutator_stack_calls, 6);
  // 8 Path methods: setFillType, moveTo, lineTo, quadTo, conicTo, cubicTo,
  // implicit closing lineTo from SkPath::Iter, close.
  EXPECT_EQ(path_calls, 8);
  EXPECT_EQ(display_calls, 1);
  EXPECT_EQ(tracker.frames.size(), 1u);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

class PlatformViewAndroidJNIImplDeathTest
    : public PlatformViewAndroidJNIImplTest {};

TEST_F(PlatformViewAndroidJNIImplDeathTest,
       DisplayPlatformViewFailsFastOnPathException) {
  for (int variant = 0; variant < 2; ++variant) {
    // On Android, FML_CHECK logs to logcat rather than stderr before calling
    // abort(), so assert SIGABRT directly.
    EXPECT_EXIT(
        {
          MockJNIEnvProvider env_provider;
          MockJNIEnv& mock_env = env_provider.env();
          LocalRefTracker tracker;
          tracker.InstallDefaults(mock_env);

          const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);
          const jmethodID kStubMethodId = reinterpret_cast<jmethodID>(0x2002);

          fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env,
                                                            kFlutterJniObj);
          PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

          DlPathBuilder path_builder;
          path_builder.SetFillType(DlPathFillType::kOdd)
              .MoveTo({0.0f, 0.0f})
              .LineTo({10.0f, 5.0f})
              .Close();
          MutatorsStack stack;
          stack.PushClipPath(path_builder.TakePath());

          bool pending_exception = false;
          int new_object_calls = 0;
          jobject mutators_stack_obj = nullptr;

          EXPECT_CALL(mock_env, FindClass(_))
              .WillRepeatedly([&](const char*) -> jclass {
                return tracker.AllocateNew<jclass>();
              });
          EXPECT_CALL(mock_env, GetMethodID(_, _, _))
              .WillRepeatedly(Return(kStubMethodId));
          EXPECT_CALL(mock_env, NewObjectV(_, _, _))
              .WillRepeatedly([&](jclass, jmethodID, va_list) -> jobject {
                ++new_object_calls;
                if (new_object_calls == 1) {
                  mutators_stack_obj = tracker.AllocateNew<jobject>();
                  return mutators_stack_obj;
                }
                if (new_object_calls == 2) {
                  // Simulate android.graphics.Path.<init> throwing an
                  // exception.
                  pending_exception = true;
                  return nullptr;
                }
                return tracker.AllocateNew<jobject>();
              });
          EXPECT_CALL(mock_env, ExceptionCheck())
              .WillRepeatedly([&]() -> jboolean {
                return pending_exception ? JNI_TRUE : JNI_FALSE;
              });
          EXPECT_CALL(mock_env, ExceptionOccurred())
              .WillOnce([&]() -> jthrowable {
                return tracker.AllocateNew<jthrowable>();
              });
          EXPECT_CALL(mock_env, ExceptionClear()).WillOnce([&]() {
            pending_exception = false;
          });
          EXPECT_CALL(mock_env, CallObjectMethodV(_, _, _))
              .WillRepeatedly(Return(nullptr));
          // Must fail fast before calling pushClipPath or
          // onDisplayPlatformView.
          EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _))
              .WillRepeatedly([&](jobject obj, jmethodID, va_list) {
                if (obj == kFlutterJniObj || obj == mutators_stack_obj) {
                  std::_Exit(0);
                }
              });

          if (variant == 0) {
            android_jni.FlutterViewOnDisplayPlatformView(1, 0, 0, 100, 100, 100,
                                                         100, stack);
          } else {
            android_jni.onDisplayPlatformView2(1, 0, 0, 100, 100, 100, 100,
                                               stack);
          }
        },
        ::testing::KilledBySignal(SIGABRT), "");
  }
}

TEST_F(PlatformViewAndroidJNIImplTest,
       OnDisplayPlatformView2DeletesMutatorsStackAndPathLocalRefs) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);

  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));
  // 1st NewObjectV: FlutterMutatorsStack; 2nd NewObjectV: android.graphics.Path
  EXPECT_CALL(mock_env, NewObjectV(_, _, _))
      .Times(2)
      .WillRepeatedly([&](jclass, jmethodID, va_list) -> jobject {
        return tracker.AllocateNew<jobject>();
      });
  EXPECT_CALL(mock_env, GetStaticObjectField(_, _)).Times(0);
  EXPECT_CALL(mock_env, NewFloatArray(_))
      .WillRepeatedly([&](jsize) -> jfloatArray {
        return tracker.AllocateNew<jfloatArray>();
      });
  EXPECT_CALL(mock_env, SetFloatArrayRegion(_, _, _, _))
      .WillRepeatedly(Return());
  EXPECT_CALL(mock_env, CallVoidMethodV(_, _, _)).WillRepeatedly(Return());

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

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
  stack.PushClipRect(DlRect::MakeLTRB(0.0f, 0.0f, 40.0f, 40.0f));
  stack.PushClipRRect(
      DlRoundRect::MakeRectRadius(DlRect::MakeLTRB(0, 0, 20, 20), 4.0f));
  stack.PushClipRSE(DlRoundSuperellipse::MakeRectRadius(
      DlRect::MakeLTRB(0, 0, 20, 20), 4.0f));
  stack.PushOpacity(180);
  stack.PushClipPath(path_builder.TakePath());

  android_jni.onDisplayPlatformView2(7, 0, 0, 100, 100, 100, 100, stack);

  EXPECT_EQ(tracker.frames.size(), 1u);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST_F(PlatformViewAndroidJNIImplTest,
       CreateOverlaySurfaceDeletesLocalRefsAndPopsLocalFrame) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);

  int from_surface_calls = 0;
  jobject last_surface_arg = nullptr;

  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(
      flutter_jni_ref,
      [&](JNIEnv* env, jobject surface) -> AndroidNativeWindow::Handle {
        ++from_surface_calls;
        last_surface_arg = surface;
        // Simulate ANativeWindow_fromSurface leaving an internal local ref in
        // the active frame
        // (https://code.google.com/p/android/issues/detail?id=68174).
        env->NewLocalRef(reinterpret_cast<jobject>(0x9999));
        return nullptr;
      });

  for (int variant = 0; variant < 2; ++variant) {
    from_surface_calls = 0;
    last_surface_arg = nullptr;
    jobject overlay_obj = nullptr;
    jobject surface_obj = nullptr;

    EXPECT_CALL(mock_env, CallObjectMethodV(_, _, _))
        .Times(2)
        .WillOnce([&](jobject obj, jmethodID, va_list args) -> jobject {
          EXPECT_EQ(obj, kFlutterJniObj);
          if (variant == 1) {
            va_list args_copy;
            va_copy(args_copy, args);
            EXPECT_EQ(va_arg(args_copy, jint), 1080);
            EXPECT_EQ(va_arg(args_copy, jint), 2400);
            va_end(args_copy);
          }
          overlay_obj = tracker.AllocateNew<jobject>();
          return overlay_obj;
        })
        .WillOnce([&](jobject obj, jmethodID, va_list) -> jobject {
          EXPECT_EQ(obj, overlay_obj);
          surface_obj = tracker.AllocateNew<jobject>();
          return surface_obj;
        });
    EXPECT_CALL(mock_env, CallIntMethodV(_, _, _))
        .WillOnce([&](jobject obj, jmethodID, va_list) -> jint {
          EXPECT_EQ(obj, overlay_obj);
          return 42 + variant;
        });

    auto metadata = (variant == 0)
                        ? android_jni.FlutterViewCreateOverlaySurface()
                        : android_jni.createOverlaySurface2(1080, 2400);
    ASSERT_NE(metadata, nullptr);
    EXPECT_EQ(metadata->id, 42 + variant);
    EXPECT_EQ(from_surface_calls, 1);
    EXPECT_EQ(last_surface_arg, surface_obj);
    EXPECT_EQ(tracker.frames.size(), 1u);
    EXPECT_EQ(tracker.ActiveCount(), 0u);
  }

  // Null surface returned by FlutterOverlaySurface.getSurface() skips
  // ANativeWindow_fromSurface and leaves zero leaked local refs.
  from_surface_calls = 0;
  jobject overlay_obj = nullptr;
  EXPECT_CALL(mock_env, CallObjectMethodV(_, _, _))
      .Times(2)
      .WillOnce([&](jobject obj, jmethodID, va_list) -> jobject {
        EXPECT_EQ(obj, kFlutterJniObj);
        overlay_obj = tracker.AllocateNew<jobject>();
        return overlay_obj;
      })
      .WillOnce([&](jobject obj, jmethodID, va_list) -> jobject {
        EXPECT_EQ(obj, overlay_obj);
        return nullptr;
      });
  EXPECT_CALL(mock_env, CallIntMethodV(_, _, _))
      .WillOnce([&](jobject obj, jmethodID, va_list) -> jint {
        EXPECT_EQ(obj, overlay_obj);
        return 99;
      });
  auto null_surface_metadata = android_jni.createOverlaySurface2(1080, 2400);
  ASSERT_NE(null_surface_metadata, nullptr);
  EXPECT_EQ(null_surface_metadata->id, 99);
  ASSERT_NE(null_surface_metadata->window.get(), nullptr);
  EXPECT_FALSE(null_surface_metadata->window->IsValid());
  EXPECT_EQ(from_surface_calls, 0);
  EXPECT_EQ(tracker.frames.size(), 1u);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST_F(PlatformViewAndroidJNIImplTest,
       ComputePlatformResolvedLocaleDeletesLocalRefsAndHandlesNullResult) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);
  std::unordered_map<jstring, std::u16string> string_table;

  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));
  EXPECT_CALL(mock_env, FindClass(_))
      .WillRepeatedly(
          [&](const char*) -> jclass { return tracker.AllocateNew<jclass>(); });
  EXPECT_CALL(mock_env, NewObjectArray(_, _, _))
      .WillRepeatedly([&](jsize, jclass, jobject) -> jobjectArray {
        return tracker.AllocateNew<jobjectArray>();
      });
  EXPECT_CALL(mock_env, NewString(_, _))
      .WillRepeatedly([&](const jchar* chars, jsize len) -> jstring {
        jstring s = tracker.AllocateNew<jstring>();
        string_table[s] =
            std::u16string(reinterpret_cast<const char16_t*>(chars), len);
        return s;
      });
  EXPECT_CALL(mock_env, SetObjectArrayElement(_, _, _))
      .WillRepeatedly(Return());
  EXPECT_CALL(mock_env, GetStringChars(_, _))
      .WillRepeatedly([&](jstring s, jboolean*) -> const jchar* {
        return reinterpret_cast<const char*>(string_table.at(s).data()) !=
                       nullptr
                   ? reinterpret_cast<const jchar*>(string_table.at(s).data())
                   : nullptr;
      });
  EXPECT_CALL(mock_env, GetStringLength(_))
      .WillRepeatedly([&](jstring s) -> jsize {
        return static_cast<jsize>(string_table.at(s).size());
      });
  EXPECT_CALL(mock_env, ReleaseStringChars(_, _)).WillRepeatedly(Return());

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

  // Case 1: Non-null 3-element result array deletes both the array ref and
  // each element jstring local ref.
  jobjectArray result_array = nullptr;
  const std::vector<std::u16string> kResolved = {u"en", u"US", u""};
  EXPECT_CALL(mock_env, CallObjectMethodV(kFlutterJniObj, _, _))
      .WillOnce([&](jobject, jmethodID, va_list) -> jobject {
        result_array = tracker.AllocateNew<jobjectArray>();
        return result_array;
      });
  EXPECT_CALL(mock_env, GetArrayLength(_)).WillOnce([&](jarray arr) -> jsize {
    EXPECT_EQ(arr, result_array);
    return static_cast<jsize>(kResolved.size());
  });
  EXPECT_CALL(mock_env, GetObjectArrayElement(_, _))
      .Times(3)
      .WillRepeatedly([&](jobjectArray arr, jsize idx) -> jobject {
        EXPECT_EQ(arr, result_array);
        jstring elem = tracker.AllocateNew<jstring>();
        string_table[elem] = kResolved.at(static_cast<size_t>(idx));
        return elem;
      });

  auto resolved = android_jni.FlutterViewComputePlatformResolvedLocale(
      {"en", "US", "Latn"});
  ASSERT_NE(resolved, nullptr);
  EXPECT_THAT(*resolved, ElementsAre("en", "US", ""));
  EXPECT_EQ(tracker.ActiveCount(), 0u);

  // Case 2: Null result array does not call GetArrayLength(nullptr) and leaves
  // zero leaked local refs.
  EXPECT_CALL(mock_env, CallObjectMethodV(kFlutterJniObj, _, _))
      .WillOnce(Return(nullptr));
  EXPECT_CALL(mock_env, GetArrayLength(_)).Times(0);

  auto empty_resolved =
      android_jni.FlutterViewComputePlatformResolvedLocale({"en", "US", ""});
  ASSERT_NE(empty_resolved, nullptr);
  EXPECT_TRUE(empty_resolved->empty());
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST_F(PlatformViewAndroidJNIImplTest,
       OnBeginFrame2AndDirectTransactionsCommittedForwardToJava) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();
  LocalRefTracker tracker;
  tracker.InstallDefaults(mock_env);

  const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  std::vector<std::pair<bool, int64_t>> begin_frame_args;
  int direct_committed_calls = 0;
  int discard_pending_calls = 0;
  EXPECT_CALL(mock_env, CallLongMethodV(kFlutterJniObj, _, _))
      .WillOnce(Return(static_cast<jlong>(42)));
  EXPECT_CALL(mock_env, CallBooleanMethodV(kFlutterJniObj, _, _))
      .Times(2)
      .WillOnce([&](jobject, jmethodID, va_list args) -> jboolean {
        va_list copy;
        va_copy(copy, args);
        bool wait = va_arg(copy, int) != 0;
        int64_t frame_id = static_cast<int64_t>(va_arg(copy, jlong));
        va_end(copy);
        begin_frame_args.emplace_back(wait, frame_id);
        return JNI_TRUE;
      })
      .WillOnce([&](jobject, jmethodID, va_list args) -> jboolean {
        va_list copy;
        va_copy(copy, args);
        bool wait = va_arg(copy, int) != 0;
        int64_t frame_id = static_cast<int64_t>(va_arg(copy, jlong));
        va_end(copy);
        begin_frame_args.emplace_back(wait, frame_id);
        return JNI_FALSE;
      });
  EXPECT_CALL(mock_env, CallVoidMethodV(kFlutterJniObj, _, _))
      .Times(2)
      .WillOnce([&](jobject, jmethodID, va_list) { ++discard_pending_calls; })
      .WillOnce([&](jobject, jmethodID, va_list) { ++direct_committed_calls; });

  fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env, kFlutterJniObj);
  PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);

  EXPECT_EQ(android_jni.sealFrameTransactions(), 42);
  EXPECT_TRUE(android_jni.onBeginFrame2(/*wait_for_direct_commit=*/false, 42));
  EXPECT_FALSE(android_jni.onBeginFrame2(/*wait_for_direct_commit=*/true, 41));
  android_jni.discardPendingTransactions();
  android_jni.onDirectTransactionsCommitted();

  EXPECT_THAT(begin_frame_args,
              ElementsAre(std::make_pair(false, 42), std::make_pair(true, 41)));
  EXPECT_EQ(discard_pending_calls, 1);
  EXPECT_EQ(direct_committed_calls, 1);
  EXPECT_EQ(tracker.ActiveCount(), 0u);
}

TEST_F(PlatformViewAndroidJNIImplTest,
       NativeTransactionRouterAndCancelCallbacksAreRegistered) {
  MockJNIEnvProvider env_provider;
  MockJNIEnv& mock_env = env_provider.env();

  using OnEndFrameCommittedFn = void (*)(JNIEnv*, jobject, jlong, jint);
  using SetPendingOverlaySyncFn = void (*)(JNIEnv*, jobject, jlong, jboolean);
  using CancelUnappliedTxFn = void (*)(JNIEnv*, jobject, jlong);

  OnEndFrameCommittedFn on_end_frame_committed = nullptr;
  SetPendingOverlaySyncFn set_pending_overlay_sync = nullptr;
  CancelUnappliedTxFn cancel_unapplied_tx = nullptr;

  const jclass kPlaceholderClass = reinterpret_cast<jclass>(100);
  const jfieldID kPlaceholderFieldID = reinterpret_cast<jfieldID>(200);
  const jmethodID kPlaceholderMethodID = reinterpret_cast<jmethodID>(300);

  EXPECT_CALL(mock_env, GetObjectRefType(_))
      .WillRepeatedly(Return(JNILocalRefType));
  EXPECT_CALL(mock_env, NewLocalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteLocalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, NewGlobalRef(_)).WillRepeatedly(ReturnArg<0>());
  EXPECT_CALL(mock_env, DeleteGlobalRef(_)).WillRepeatedly(Return());
  EXPECT_CALL(mock_env, FindClass(_)).WillRepeatedly(Return(kPlaceholderClass));
  EXPECT_CALL(mock_env, GetFieldID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderFieldID));
  EXPECT_CALL(mock_env, GetMethodID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderMethodID));
  EXPECT_CALL(mock_env, GetStaticFieldID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderFieldID));
  EXPECT_CALL(mock_env, GetStaticObjectField(_, _))
      .WillRepeatedly(Return(reinterpret_cast<jobject>(400)));
  EXPECT_CALL(mock_env, GetStaticMethodID(_, _, _))
      .WillRepeatedly(Return(kPlaceholderMethodID));
  EXPECT_CALL(mock_env, ExceptionCheck()).WillRepeatedly(Return(JNI_FALSE));

  EXPECT_CALL(mock_env, RegisterNatives(_, _, _))
      .WillRepeatedly([&](jclass, const JNINativeMethod* methods,
                          jint nMethods) {
        for (jint i = 0; i < nMethods; ++i) {
          if (strcmp(methods[i].name, "nativeOnEndFrameTransactionCommitted") ==
              0) {
            on_end_frame_committed =
                reinterpret_cast<OnEndFrameCommittedFn>(methods[i].fnPtr);
          } else if (strcmp(methods[i].name,
                            "nativeSetHasPendingOverlaySync") == 0) {
            set_pending_overlay_sync =
                reinterpret_cast<SetPendingOverlaySyncFn>(methods[i].fnPtr);
          } else if (strcmp(methods[i].name,
                            "nativeCancelUnappliedTransaction") == 0) {
            cancel_unapplied_tx =
                reinterpret_cast<CancelUnappliedTxFn>(methods[i].fnPtr);
          }
        }
        return 0;
      });

  PlatformViewAndroid::Register(&mock_env);
  ASSERT_NE(on_end_frame_committed, nullptr);
  ASSERT_NE(set_pending_overlay_sync, nullptr);
  ASSERT_NE(cancel_unapplied_tx, nullptr);

  // Verify nativeCancelUnappliedTransaction invokes the registered OnCancel.
  auto& set_on_complete = impeller::android::GetMutableProcTable()
                              .ASurfaceTransaction_setOnComplete;
  auto* prev_set_on_complete = set_on_complete.proc;
  set_on_complete.proc = [](ASurfaceTransaction*, void*,
                            ASurfaceTransaction_OnComplete) {};
  struct RestoreProc {
    decltype(set_on_complete.proc)* slot;
    decltype(set_on_complete.proc) prev;
    ~RestoreProc() { *slot = prev; }
  } restore{&set_on_complete.proc, prev_set_on_complete};

  uint64_t handle = 0;
  int canceled = 0;
  impeller::android::SurfaceTransaction tx(
      reinterpret_cast<ASurfaceTransaction*>(0x5555), [&](uint64_t h) {
        handle = h;
        return true;
      });
  ASSERT_TRUE(tx.Apply(nullptr, [&]() { ++canceled; }));
  ASSERT_NE(handle, 0u);
  cancel_unapplied_tx(&mock_env, reinterpret_cast<jobject>(123),
                      static_cast<jlong>(handle));
  EXPECT_EQ(canceled, 1);

  // Verify nativeOnEndFrameTransactionCommitted and
  // nativeSetHasPendingOverlaySync forward to PlatformViewAndroid's
  // SurfaceTransactionRouter.
  Settings settings;
  settings.enable_software_rendering = false;
  auto jni = std::make_shared<JNIMock>();
  auto holder = std::make_unique<AndroidShellHolder>(
      settings, jni, AndroidRenderingAPI::kImpellerOpenGLES);
  const auto& router =
      holder->GetPlatformView()->GetTransactionRouterForTesting();
  ASSERT_NE(router, nullptr);

  router->OnPlatformFrameSubmitted();
  EXPECT_TRUE(router->HasUncommittedPlatformFrames());
  on_end_frame_committed(&mock_env, reinterpret_cast<jobject>(123),
                         reinterpret_cast<jlong>(holder.get()), 1);
  EXPECT_FALSE(router->HasUncommittedPlatformFrames());

  EXPECT_FALSE(router->HasPendingOverlaySync());
  set_pending_overlay_sync(&mock_env, reinterpret_cast<jobject>(123),
                           reinterpret_cast<jlong>(holder.get()), JNI_TRUE);
  EXPECT_TRUE(router->HasPendingOverlaySync());
  set_pending_overlay_sync(&mock_env, reinterpret_cast<jobject>(123),
                           reinterpret_cast<jlong>(holder.get()), JNI_FALSE);
  EXPECT_FALSE(router->HasPendingOverlaySync());
}

TEST_F(PlatformViewAndroidJNIImplDeathTest,
       HidePlatformView2FailsFastOnJavaException) {
  EXPECT_EXIT(
      {
        MockJNIEnvProvider env_provider;
        MockJNIEnv& mock_env = env_provider.env();
        LocalRefTracker tracker;
        tracker.InstallDefaults(mock_env);

        const jobject kFlutterJniObj = reinterpret_cast<jobject>(0x1001);
        EXPECT_CALL(mock_env, CallVoidMethodV(kFlutterJniObj, _, _))
            .WillOnce(Return());
        EXPECT_CALL(mock_env, ExceptionCheck()).WillOnce(Return(JNI_TRUE));
        EXPECT_CALL(mock_env, ExceptionDescribe()).WillOnce(Return());
        EXPECT_CALL(mock_env, ExceptionClear()).WillOnce(Return());

        fml::jni::JavaObjectWeakGlobalRef flutter_jni_ref(&mock_env,
                                                          kFlutterJniObj);
        PlatformViewAndroidJNIImpl android_jni(flutter_jni_ref);
        android_jni.hidePlatformView2(42);
      },
      ::testing::KilledBySignal(SIGABRT), "");
}

}  // namespace testing
}  // namespace flutter
