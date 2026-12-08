// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#ifndef FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_MUTATORS_MAPPER_H_
#define FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_MUTATORS_MAPPER_H_

#include <jni.h>

#include <cstdint>
#include <memory>
#include <vector>

#include "flutter/flow/embedded_views.h"
#include "flutter/fml/macros.h"
#include "flutter/fml/platform/android/scoped_java_ref.h"

namespace flutter {

// Marshals Flutter platform view MutatorsStacks (including DisplayList clip
// paths) into Java FlutterMutatorsStack instances via a single batched
// ByteBuffer JNI call.
class AndroidMutatorsMapper {
 public:
  // Wire opcodes for the native-endian binary stream decoded by
  // FlutterMutatorsStack.fromByteBuffer(ByteBuffer).
  static constexpr int32_t kOpTransform = 0;
  static constexpr int32_t kOpClipRect = 1;
  static constexpr int32_t kOpClipRRect = 2;
  static constexpr int32_t kOpOpacity = 3;
  static constexpr int32_t kOpClipPath = 4;

  static constexpr int32_t kPathFillTypeNonZero = 0;
  static constexpr int32_t kPathFillTypeEvenOdd = 1;

  static constexpr int32_t kPathVerbMove = 0;
  static constexpr int32_t kPathVerbLine = 1;
  static constexpr int32_t kPathVerbQuad = 2;
  static constexpr int32_t kPathVerbConic = 3;
  static constexpr int32_t kPathVerbCubic = 4;
  static constexpr int32_t kPathVerbClose = 5;

  // Resolves and caches the process-wide JNI bindings for FlutterMutatorsStack.
  //
  // Must be called once during JNI_OnLoad (single-threaded, before engine
  // threads invoke ToJavaMutatorsStack) while the app ClassLoader is active:
  // threads attached later via AttachCurrentThread only see the system
  // ClassLoader and cannot FindClass app classes like FlutterMutatorsStack.
  // Returns false if any required class or method cannot be found or if a JNI
  // exception is already pending on entry.
  static bool Register(JNIEnv* env);

  // Creates an isolated mapper instance with resolved JNI bindings, querying
  // the device API level to decide whether Path.conicTo verbs are supported.
  static std::unique_ptr<AndroidMutatorsMapper> Create(JNIEnv* env);

  // Creates an isolated mapper instance with explicit conic verb capability.
  // Must be called on a thread whose ClassLoader can resolve
  // FlutterMutatorsStack. Exposed for unit tests so each test can configure
  // API < 34 vs API 34+ behavior without mutating process-wide state.
  static std::unique_ptr<AndroidMutatorsMapper> Create(JNIEnv* env,
                                                       bool allow_conics);

  // Builds a Java FlutterMutatorsStack using the process-wide mapper registered
  // via Register(). Returns a null local ref if Register() has not succeeded or
  // if any JNI allocation or method call fails (after clearing the exception).
  static fml::jni::ScopedJavaLocalRef<jobject> ToJavaMutatorsStack(
      JNIEnv* env,
      const MutatorsStack& mutators_stack);

  // Encodes |mutators_stack| into the native-endian binary stream consumed by
  // FlutterMutatorsStack.fromByteBuffer(). When |allow_conics| is false
  // (Android API < 34), conic path verbs are decomposed into quadratic curves.
  static std::vector<uint8_t> EncodeMutatorsStack(
      const MutatorsStack& mutators_stack,
      bool allow_conics);

  ~AndroidMutatorsMapper();

  // Builds a Java FlutterMutatorsStack populated from |mutators_stack| using
  // this mapper's JNI bindings. Returns a null local ref (after clearing any
  // pending JNI exception) if any JNI allocation or method call fails.
  fml::jni::ScopedJavaLocalRef<jobject> BuildJavaMutatorsStack(
      JNIEnv* env,
      const MutatorsStack& mutators_stack) const;

 private:
  struct JniBindings;

  explicit AndroidMutatorsMapper(std::unique_ptr<JniBindings> bindings);

  std::unique_ptr<JniBindings> bindings_;

  FML_DISALLOW_COPY_AND_ASSIGN(AndroidMutatorsMapper);
};

}  // namespace flutter

#endif  // FLUTTER_SHELL_PLATFORM_ANDROID_ANDROID_MUTATORS_MAPPER_H_
