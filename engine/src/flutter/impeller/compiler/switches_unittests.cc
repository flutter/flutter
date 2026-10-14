// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

#include <initializer_list>
#include <sstream>
#include <vector>

#include "flutter/fml/command_line.h"
#include "flutter/fml/file.h"
#include "flutter/fml/string_conversion.h"
#include "flutter/testing/testing.h"
#include "impeller/compiler/switches.h"
#include "impeller/compiler/types.h"
#include "impeller/compiler/utilities.h"

namespace impeller {
namespace compiler {
namespace testing {

Switches MakeSwitchesDesktopGL(
    std::initializer_list<const char*> additional_options = {}) {
  std::vector<const char*> options = {"--opengl-desktop", "--input=input.vert",
                                      "--sl=output.vert",
                                      "--spirv=output.spirv"};
  options.insert(options.end(), additional_options.begin(),
                 additional_options.end());

  auto cl = fml::CommandLineFromIteratorsWithArgv0("impellerc", options.begin(),
                                                   options.end());
  return Switches(cl);
}

TEST(SwitchesTest, DoesntMangleUnicodeIncludes) {
  // A directory of the test's own: created in the fixtures directory, it
  // would be left behind there.
  fml::ScopedTemporaryDirectory temp_dir;
  const char* directory_name = "test_shader_include_Ã�";
  fml::CreateDirectory(temp_dir.fd(), {directory_name},
                       fml::FilePermission::kRead);

  auto include_path = temp_dir.path() + "/" + directory_name;
  auto include_option = "--include=" + include_path;

  Switches switches = MakeSwitchesDesktopGL({include_option.c_str()});

  ASSERT_TRUE(switches.AreValid(std::cout));
  ASSERT_EQ(switches.include_directories.size(), 1u);
  ASSERT_NE(switches.include_directories[0].dir, nullptr);
  ASSERT_EQ(switches.include_directories[0].name, include_path);
}

TEST(SwitchesTest, SourceLanguageDefaultsToGLSL) {
  Switches switches = MakeSwitchesDesktopGL();
  ASSERT_TRUE(switches.AreValid(std::cout));
  ASSERT_EQ(switches.source_language, SourceLanguage::kGLSL);
}

TEST(SwitchesTest, SourceLanguageCanBeSetToHLSL) {
  Switches switches = MakeSwitchesDesktopGL({"--source-language=hLsL"});
  ASSERT_TRUE(switches.AreValid(std::cout));
  ASSERT_EQ(switches.source_language, SourceLanguage::kHLSL);
}

TEST(SwitchesTest, DefaultEntryPointIsMain) {
  Switches switches = MakeSwitchesDesktopGL({});
  ASSERT_TRUE(switches.AreValid(std::cout));
  ASSERT_EQ(switches.entry_point, "main");
}

TEST(SwitchesTest, EntryPointCanBeSetForHLSL) {
  Switches switches = MakeSwitchesDesktopGL({"--entry-point=CustomEntryPoint"});
  ASSERT_TRUE(switches.AreValid(std::cout));
  ASSERT_EQ(switches.entry_point, "CustomEntryPoint");
}

TEST(SwitchesTEst, ConvertToEntrypointName) {
  ASSERT_EQ(ConvertToEntrypointName("mandelbrot_unrolled"),
            "mandelbrot_unrolled");
  ASSERT_EQ(ConvertToEntrypointName("mandelbrot-unrolled"),
            "mandelbrotunrolled");
  ASSERT_EQ(ConvertToEntrypointName("7_"), "i_7_");
  ASSERT_EQ(ConvertToEntrypointName("415"), "i_415");
  ASSERT_EQ(ConvertToEntrypointName("#$%"), "i_");
  ASSERT_EQ(ConvertToEntrypointName(""), "");
}

TEST(SwitchesTest, ShaderBundleModeValid) {
  // Shader bundles process multiple shaders, and so the single-file input/spirv
  // flags are not required.
  std::vector<const char*> options = {"--shader-bundle={}",
                                      "--sl=test.shaderbundle"};

  auto cl = fml::CommandLineFromIteratorsWithArgv0("impellerc", options.begin(),
                                                   options.end());
  Switches switches(cl);
  ASSERT_TRUE(switches.AreValid(std::cout));
  ASSERT_EQ(switches.shader_bundle, "{}");
}

TEST(SwitchesTest, ShaderBundleTargetsEveryBackendByDefault) {
  std::vector<const char*> options = {"--shader-bundle={}",
                                      "--sl=test.shaderbundle"};

  auto cl = fml::CommandLineFromIteratorsWithArgv0("impellerc", options.begin(),
                                                   options.end());
  Switches switches(cl);
  ASSERT_TRUE(switches.AreValid(std::cout));
  EXPECT_EQ(switches.PlatformsToBundle(),
            (std::vector<TargetPlatform>{
                TargetPlatform::kMetalIOS, TargetPlatform::kMetalDesktop,
                TargetPlatform::kOpenGLES, TargetPlatform::kOpenGLDesktop,
                TargetPlatform::kVulkan}));
}

TEST(SwitchesTest, ShaderBundleTargetsCanBeNarrowedToOneBackend) {
  std::vector<const char*> options = {"--shader-bundle={}",
                                      "--sl=test.shaderbundle", "--metal-ios"};

  auto cl = fml::CommandLineFromIteratorsWithArgv0("impellerc", options.begin(),
                                                   options.end());
  Switches switches(cl);
  ASSERT_TRUE(switches.AreValid(std::cout));
  EXPECT_EQ(switches.PlatformsToBundle(),
            (std::vector<TargetPlatform>{TargetPlatform::kMetalIOS}));
}

TEST(SwitchesTest, ShaderBundleTargetsCombineAcrossPlatformFlags) {
  // More than one platform flag is an error for single shader compiles, but
  // selects a set of backends for a bundle.
  std::vector<const char*> options = {"--shader-bundle={}",
                                      "--sl=test.shaderbundle", "--opengl-es",
                                      "--vulkan"};

  auto cl = fml::CommandLineFromIteratorsWithArgv0("impellerc", options.begin(),
                                                   options.end());
  Switches switches(cl);
  ASSERT_TRUE(switches.AreValid(std::cout));
  EXPECT_EQ(switches.PlatformsToBundle(),
            (std::vector<TargetPlatform>{TargetPlatform::kOpenGLES,
                                         TargetPlatform::kVulkan}));
}

TEST(SwitchesTest, ShaderBundleRejectsRuntimeStages) {
  std::vector<const char*> options = {
      "--shader-bundle={}", "--sl=test.shaderbundle", "--runtime-stage-metal"};

  auto cl = fml::CommandLineFromIteratorsWithArgv0("impellerc", options.begin(),
                                                   options.end());
  Switches switches(cl);
  std::stringstream explain;
  EXPECT_FALSE(switches.AreValid(explain));
  EXPECT_NE(explain.str().find("Runtime stages cannot be compiled into a "
                               "shader bundle"),
            std::string::npos)
      << explain.str();
}

TEST(SwitchesTest, RejectsMoreThanOnePlatformOutsideAShaderBundle) {
  std::vector<const char*> options = {"--input=input.vert", "--sl=test.sl",
                                      "--spirv=test.spirv", "--metal-ios",
                                      "--vulkan"};

  auto cl = fml::CommandLineFromIteratorsWithArgv0("impellerc", options.begin(),
                                                   options.end());
  Switches switches(cl);
  std::stringstream explain;
  EXPECT_FALSE(switches.AreValid(explain));
  EXPECT_NE(explain.str().find("Only one target platform may be specified"),
            std::string::npos)
      << explain.str();
}

TEST(SwitchesTest, EntryPointPrefixIsApplied) {
  Switches switches =
      MakeSwitchesDesktopGL({"--entry-point-prefix=my_prefix_"});
  ASSERT_TRUE(switches.AreValid(std::cout));
  EXPECT_EQ(switches.entry_point_prefix, "my_prefix_");

  switches.source_file_name = "test.frag";
  auto options = switches.CreateSourceOptions();
  EXPECT_EQ(options.entry_point_name, "my_prefix_test_fragment_main");
}

TEST(SwitchesTest, CommandLinePathUtf8) {
  std::u16string filename = u"test\u1234";
  std::string input_flag = "--input=" + fml::Utf16ToUtf8(filename);
  Switches switches = MakeSwitchesDesktopGL({input_flag.c_str()});
  ASSERT_TRUE(switches.AreValid(std::cout));
  ASSERT_EQ(switches.source_file_name, filename);
}

TEST(SwitchesTest, MinifyFlagIsPropagatedToSourceOptions) {
  Switches default_switches = MakeSwitchesDesktopGL({});
  ASSERT_TRUE(default_switches.AreValid(std::cout));
  EXPECT_FALSE(default_switches.minify);
  EXPECT_FALSE(default_switches.CreateSourceOptions().minify);

  Switches minify_switches = MakeSwitchesDesktopGL({"--minify"});
  ASSERT_TRUE(minify_switches.AreValid(std::cout));
  EXPECT_TRUE(minify_switches.minify);
  EXPECT_TRUE(minify_switches.CreateSourceOptions().minify);
}

}  // namespace testing
}  // namespace compiler
}  // namespace impeller
