// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.util;

import static org.junit.Assert.assertArrayEquals;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;

import android.content.pm.ApplicationInfo;
import java.util.Arrays;
import java.util.List;
import org.junit.After;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.RobolectricTestRunner;
import org.robolectric.shadows.ShadowBuild;
import org.robolectric.shadows.ShadowVMRuntime;

@RunWith(RobolectricTestRunner.class)
public class NativeLibraryPathsTest {
  @After
  public void tearDown() {
    ShadowBuild.reset();
    ShadowVMRuntime.reset();
  }

  @Test
  public void getDeviceAbisForProcessBitness_selects64BitAbisWhen64Bit() {
    ShadowBuild.setSupported64BitAbis(new String[] {"x86_64", "arm64-v8a"});
    ShadowBuild.setSupported32BitAbis(new String[] {"x86", "armeabi-v7a"});
    ShadowVMRuntime.setIs64Bit(true);

    assertArrayEquals(
        new String[] {"x86_64", "arm64-v8a"}, NativeLibraryPaths.getDeviceAbisForProcessBitness());
  }

  @Test
  public void getDeviceAbisForProcessBitness_selects32BitAbisWhen32Bit() {
    ShadowBuild.setSupported64BitAbis(new String[] {"arm64-v8a"});
    ShadowBuild.setSupported32BitAbis(new String[] {"armeabi-v7a", "x86"});
    ShadowVMRuntime.setIs64Bit(false);

    assertArrayEquals(
        new String[] {"armeabi-v7a", "x86"}, NativeLibraryPaths.getDeviceAbisForProcessBitness());
  }

  @Test
  public void getDeviceAbisForProcessBitness_returnsEmptyArrayWhenBuildAbisNull() {
    ShadowBuild.setSupported64BitAbis(null);
    ShadowBuild.setSupported32BitAbis(null);

    ShadowVMRuntime.setIs64Bit(true);
    assertArrayEquals(new String[0], NativeLibraryPaths.getDeviceAbisForProcessBitness());

    ShadowVMRuntime.setIs64Bit(false);
    assertArrayEquals(new String[0], NativeLibraryPaths.getDeviceAbisForProcessBitness());
  }

  @Test
  public void getApkLibraryPaths_ordersMatchingAbiSplitThenBaseThenOtherSplits() {
    ApplicationInfo appInfo = new ApplicationInfo();
    appInfo.splitSourceDirs =
        new String[] {
          "/data/app/new/split_config.en.apk",
          "/data/app/new/split_config.arm64_v8a.apk",
          "/data/app/new/split_feature.apk",
        };
    appInfo.sourceDir = "/data/app/new/base.apk";

    List<String> paths =
        NativeLibraryPaths.getApkLibraryPaths(
            appInfo, "libflutter.so", new String[] {"x86_64", "arm64-v8a"});

    assertEquals(
        Arrays.asList(
            "/data/app/new/base.apk!/lib/x86_64/libflutter.so",
            "/data/app/new/split_config.en.apk!/lib/x86_64/libflutter.so",
            "/data/app/new/split_config.arm64_v8a.apk!/lib/x86_64/libflutter.so",
            "/data/app/new/split_feature.apk!/lib/x86_64/libflutter.so",
            "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libflutter.so",
            "/data/app/new/base.apk!/lib/arm64-v8a/libflutter.so",
            "/data/app/new/split_config.en.apk!/lib/arm64-v8a/libflutter.so",
            "/data/app/new/split_feature.apk!/lib/arm64-v8a/libflutter.so"),
        paths);
  }

  @Test
  public void getApkLibraryPaths_skipsNullAndEmptyEntries() {
    ApplicationInfo appInfo = new ApplicationInfo();
    appInfo.splitSourceDirs = new String[] {null, "", "/data/app/new/split.apk"};
    appInfo.sourceDir = "";

    assertEquals(
        Arrays.asList("/data/app/new/split.apk!/lib/arm64-v8a/libapp.so"),
        NativeLibraryPaths.getApkLibraryPaths(
            appInfo, "libapp.so", new String[] {null, "", "arm64-v8a"}));
  }

  @Test
  public void getApkLibraryPaths_returnsEmptyWhenInputsEmpty() {
    assertTrue(
        NativeLibraryPaths.getApkLibraryPaths(
                new ApplicationInfo(), "libflutter.so", new String[] {"arm64-v8a"})
            .isEmpty());

    ApplicationInfo appInfo = new ApplicationInfo();
    appInfo.sourceDir = "/data/app/new/base.apk";
    assertTrue(
        NativeLibraryPaths.getApkLibraryPaths(appInfo, "", new String[] {"arm64-v8a"}).isEmpty());
    assertTrue(
        NativeLibraryPaths.getApkLibraryPaths(appInfo, "libflutter.so", new String[0]).isEmpty());
  }
}
