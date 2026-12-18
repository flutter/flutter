// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include "impeller/renderer/backend/metal/shader_function_mtl.h"

#include <TargetConditionals.h>
#include <dispatch/dispatch.h>

namespace impeller {

ShaderFunctionMTL::ShaderFunctionMTL(UniqueID parent_library_id,
                                     id<MTLFunction> function,
                                     id<MTLLibrary> library,
                                     std::string name,
                                     ShaderStage stage)
    : ShaderFunction(parent_library_id, std::move(name), stage),
      function_(function),
      library_(library) {}

ShaderFunctionMTL::~ShaderFunctionMTL() = default;

void ShaderFunctionMTL::GetMTLFunctionSpecialized(
    const std::vector<Scalar>& constants,
    const CompileCallback& callback) const {
  MTLFunctionConstantValues* constantValues =
      [[MTLFunctionConstantValues alloc] init];
  size_t index = 0;
  for (const auto value : constants) {
    Scalar copied_value = value;
    [constantValues setConstantValue:&copied_value
                                type:MTLDataTypeFloat
                             atIndex:index];
    index++;
  }
  CompileCallback callback_value = callback;
#if defined(__x86_64__) && TARGET_OS_OSX
  // Legacy Mac1 Metal implementations can block when a specialized-function
  // completion immediately starts another compiler request. Execute the
  // synchronous specialization on a serial worker outside Metal's callback.
  if (![library_.device supportsFamily:MTLGPUFamilyMac2]) {
    static dispatch_queue_t shader_compile_queue = dispatch_queue_create(
        "io.flutter.impeller.shader_compile", DISPATCH_QUEUE_SERIAL);
    id<MTLLibrary> library = library_;
    NSString* name = @(GetName().data());
    dispatch_async(shader_compile_queue, ^{
      NSError* error = nil;
      id<MTLFunction> function = [library newFunctionWithName:name
                                               constantValues:constantValues
                                                        error:&error];
      callback_value(function);
    });
    return;
  }
#endif
  [library_ newFunctionWithName:@(GetName().data())
                 constantValues:constantValues
              completionHandler:^(id<MTLFunction> _Nullable function,
                                  NSError* _Nullable error) {
                callback_value(function);
              }];
}

id<MTLFunction> ShaderFunctionMTL::GetMTLFunction() const {
  return function_;
}

}  // namespace impeller
