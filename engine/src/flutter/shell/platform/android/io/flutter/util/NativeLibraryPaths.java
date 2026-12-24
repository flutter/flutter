// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.util;

import android.content.pm.ApplicationInfo;
import android.os.Build;
import android.os.Process;
import androidx.annotation.NonNull;
import androidx.annotation.Nullable;
import java.io.File;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;

/**
 * Helpers for resolving device ABIs and APK native library paths for the current process.
 *
 * <p>Intended for internal use by the Flutter Android embedding.
 */
public final class NativeLibraryPaths {
  // Android has no public constants for this path format. Bionic loads uncompressed, page-aligned
  // "<apk>!/<entry>" directly from the APK (see kZipFileSeparator in
  // bionic/linker/linker_utils.cpp), and APKs put native libs under lib/<abi>/.
  private static final String APK_LIB_DIR_SUFFIX = "!/lib/";

  // PackageInstaller names installed splits "split_<name>.apk", and bundletool/Play names ABI
  // splits "config.<abi>" with '_' instead of '-'. This is only used to try the ABI split first;
  // other splits are still added after sourceDir.
  private static final String ABI_SPLIT_FILE_PREFIX = "split_config.";

  private NativeLibraryPaths() {}

  /**
   * Returns the device's supported ABIs for the current process's bitness, in preference order.
   * This comes from {@link Build} rather than the ABIs Flutter supports or bundles in the APK,
   * since {@code ApplicationInfo.primaryCpuAbi} is hidden.
   *
   * @return A non-null array of ABI names (empty if {@link Build} returns null).
   */
  @NonNull
  public static String[] getDeviceAbisForProcessBitness() {
    String[] abis = Process.is64Bit() ? Build.SUPPORTED_64_BIT_ABIS : Build.SUPPORTED_32_BIT_ABIS;
    return abis != null ? abis : new String[0];
  }

  /**
   * Returns candidate {@code <apk>!/lib/<abi>/<libraryName>} paths derived from {@code
   * applicationInfo} in load order.
   *
   * <p>For each non-empty ABI in {@code abis}, emits matching {@code split_config.<abi>.apk} splits
   * (with {@code '-'} replaced by {@code '_'}) first, then {@code sourceDir}, then any remaining
   * non-empty entries from {@code splitSourceDirs}. Null or empty APK paths and ABIs are skipped,
   * so the returned list contains at most {@code abis.length * (splits + base)} entries.
   *
   * @param applicationInfo The package's {@link ApplicationInfo}.
   * @param libraryName The shared library filename (for example, {@code libflutter.so}).
   * @param abis Ordered list of candidate ABIs to inspect.
   * @return An unmodifiable list of ordered candidate paths, or an empty list if none apply.
   */
  @NonNull
  public static List<String> getApkLibraryPaths(
      @NonNull ApplicationInfo applicationInfo,
      @NonNull String libraryName,
      @NonNull String[] abis) {
    if (libraryName.isEmpty() || abis.length == 0) {
      return Collections.emptyList();
    }
    List<String> splitPaths = collectNonEmptySplitPaths(applicationInfo.splitSourceDirs);
    String sourceDir = isNonEmpty(applicationInfo.sourceDir) ? applicationInfo.sourceDir : null;
    if (splitPaths.isEmpty() && sourceDir == null) {
      return Collections.emptyList();
    }
    List<String> candidates = new ArrayList<>();
    for (String abi : abis) {
      if (isNonEmpty(abi)) {
        appendApkPathsForAbi(candidates, abi, libraryName, splitPaths, sourceDir);
      }
    }
    return Collections.unmodifiableList(candidates);
  }

  @NonNull
  private static List<String> collectNonEmptySplitPaths(@Nullable String[] splitSourceDirs) {
    if (splitSourceDirs == null) {
      return Collections.emptyList();
    }
    List<String> splitPaths = new ArrayList<>(splitSourceDirs.length);
    for (String splitSourceDir : splitSourceDirs) {
      if (isNonEmpty(splitSourceDir)) {
        splitPaths.add(splitSourceDir);
      }
    }
    return splitPaths;
  }

  private static void appendApkPathsForAbi(
      @NonNull List<String> candidates,
      @NonNull String abi,
      @NonNull String libraryName,
      @NonNull List<String> splitPaths,
      @Nullable String sourceDir) {
    String suffix = APK_LIB_DIR_SUFFIX + abi + "/" + libraryName;
    String expectedAbiSplitName = ABI_SPLIT_FILE_PREFIX + abi.replace('-', '_') + ".apk";
    List<String> otherSplits = new ArrayList<>();
    for (String splitPath : splitPaths) {
      if (expectedAbiSplitName.equals(new File(splitPath).getName())) {
        candidates.add(splitPath + suffix);
      } else {
        otherSplits.add(splitPath);
      }
    }
    if (sourceDir != null) {
      candidates.add(sourceDir + suffix);
    }
    for (String splitPath : otherSplits) {
      candidates.add(splitPath + suffix);
    }
  }

  private static boolean isNonEmpty(@Nullable String value) {
    return value != null && !value.isEmpty();
  }
}
