// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "tonic/dart_wrappable.h"

#include "tonic/dart_class_library.h"
#include "tonic/dart_state.h"
#include "tonic/dart_wrapper_info.h"
#include "tonic/logging/dart_error.h"

namespace tonic {

DartWrappable::~DartWrappable() {
  if (auto dart_state = dart_wrapper_.dart_state().lock()) {
    dart_state->UnregisterDartWrappable(this);
  }
  // Calls the destructor of dart_wrapper_ to delete WeakPersistentHandle.
}

// TODO(dnfield): Delete this. https://github.com/flutter/flutter/issues/50997
Dart_Handle DartWrappable::CreateDartWrapper(DartState* dart_state) {
  if (!dart_wrapper_.is_empty()) {
    // Any previously given out wrapper must have been GCed.
    TONIC_DCHECK(Dart_IsNull(dart_wrapper_.Get()));
    bool was_tracked = false;
    if (auto old_state = dart_wrapper_.dart_state().lock()) {
      was_tracked = old_state->UnregisterDartWrappable(this);
    }
    dart_wrapper_.Clear();
    if (was_tracked) {
      this->ReleaseDartWrappableReference();
    }
  }

  const DartWrapperInfo& info = GetDartWrapperInfo();

  Dart_PersistentHandle type = dart_state->class_library().GetClass(info);
  TONIC_DCHECK(!CheckAndHandleError(type));

  Dart_Handle wrapper =
      Dart_New(type, dart_state->private_constructor_name(), 0, nullptr);

  TONIC_DCHECK(!CheckAndHandleError(wrapper));

  Dart_Handle res = Dart_SetNativeInstanceField(
      wrapper, kPeerIndex, reinterpret_cast<intptr_t>(this));
  TONIC_DCHECK(!CheckAndHandleError(res));

  // Balanced in FinalizeDartWrapper, ClearDartWrapper, or
  // ClearDartWrapperOnIsolateShutdown.
  this->RetainDartWrappableReference();
  dart_state->RegisterDartWrappable(this);
  dart_wrapper_.Set(dart_state, wrapper, this, sizeof(*this),
                    &FinalizeDartWrapper);

  return wrapper;
}

void DartWrappable::AssociateWithDartWrapper(Dart_Handle wrapper) {
  if (!dart_wrapper_.is_empty()) {
    // Any previously given out wrapper must have been GCed.
    TONIC_DCHECK(Dart_IsNull(dart_wrapper_.Get()));
    bool was_tracked = false;
    if (auto old_state = dart_wrapper_.dart_state().lock()) {
      was_tracked = old_state->UnregisterDartWrappable(this);
    }
    dart_wrapper_.Clear();
    if (was_tracked) {
      this->ReleaseDartWrappableReference();
    }
  }

  TONIC_CHECK(!CheckAndHandleError(wrapper));

  TONIC_CHECK(!CheckAndHandleError(Dart_SetNativeInstanceField(
      wrapper, kPeerIndex, reinterpret_cast<intptr_t>(this))));

  // Balanced in FinalizeDartWrapper, ClearDartWrapper, or
  // ClearDartWrapperOnIsolateShutdown.
  this->RetainDartWrappableReference();

  DartState* dart_state = DartState::Current();
  dart_state->RegisterDartWrappable(this);
  dart_wrapper_.Set(dart_state, wrapper, this, sizeof(*this),
                    &FinalizeDartWrapper);
}

void DartWrappable::ClearDartWrapper() {
  TONIC_DCHECK(!dart_wrapper_.is_empty());
  if (auto dart_state = dart_wrapper_.dart_state().lock()) {
    if (!dart_state->UnregisterDartWrappable(this)) {
      return;
    }
  }
  Dart_Handle wrapper = dart_wrapper_.Get();
  if (wrapper != nullptr && !Dart_IsNull(wrapper)) {
    TONIC_CHECK(!CheckAndHandleError(
        Dart_SetNativeInstanceField(wrapper, kPeerIndex, 0)));
  }
  dart_wrapper_.Clear();
  this->ReleaseDartWrappableReference();
}

void DartWrappable::ClearDartWrapperOnIsolateShutdown() {
  if (!dart_wrapper_.is_empty()) {
    Dart_Handle wrapper = dart_wrapper_.Get();
    if (wrapper != nullptr && !Dart_IsNull(wrapper)) {
      TONIC_CHECK(!CheckAndHandleError(
          Dart_SetNativeInstanceField(wrapper, kPeerIndex, 0)));
    }
    dart_wrapper_.Clear();
  }
  this->ReleaseDartWrappableReference();
}

void DartWrappable::FinalizeDartWrapper(void* isolate_callback_data,
                                        void* peer) {
  DartWrappable* wrappable = reinterpret_cast<DartWrappable*>(peer);
  // If ClearDartWrapper() or DartState::ClearDartWrappables() already unlinked
  // this wrappable, it owns deleting the weak handle and releasing the
  // wrapper's reference; return early to avoid a double release.
  if (auto dart_state = wrappable->dart_wrapper_.dart_state().lock()) {
    if (!dart_state->UnregisterDartWrappable(wrappable)) {
      return;
    }
  }
  wrappable->ReleaseDartWrappableReference();  // Balanced in CreateDartWrapper.
}

Dart_PersistentHandle DartWrappable::GetTypeForWrapper(
    tonic::DartState* dart_state,
    const tonic::DartWrapperInfo& wrapper_info) {
  return dart_state->class_library().GetClass(wrapper_info);
}

DartWrappable* DartConverterWrappable::FromDart(Dart_Handle handle) {
  if (Dart_IsNull(handle)) {
    return nullptr;
  }
  intptr_t peer = 0;
  Dart_Handle result =
      Dart_GetNativeInstanceField(handle, DartWrappable::kPeerIndex, &peer);
  if (Dart_IsError(result))
    return nullptr;
  return reinterpret_cast<DartWrappable*>(peer);
}

DartWrappable* DartConverterWrappable::FromArguments(Dart_NativeArguments args,
                                                     int index,
                                                     Dart_Handle& exception) {
  intptr_t native_fields[DartWrappable::kNumberOfNativeFields];
  Dart_Handle result = Dart_GetNativeFieldsOfArgument(
      args, index, DartWrappable::kNumberOfNativeFields, native_fields);
  if (Dart_IsError(result)) {
    exception = Dart_NewStringFromCString(DartError::kInvalidArgument);
    return nullptr;
  }
  if (!native_fields[DartWrappable::kPeerIndex])
    return nullptr;
  return reinterpret_cast<DartWrappable*>(
      native_fields[DartWrappable::kPeerIndex]);
}

}  // namespace tonic
