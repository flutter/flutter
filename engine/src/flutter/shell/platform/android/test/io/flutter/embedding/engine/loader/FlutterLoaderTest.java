// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.loader;

import static io.flutter.Build.API_LEVELS;
import static junit.framework.TestCase.assertFalse;
import static junit.framework.TestCase.assertTrue;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertNotNull;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.fail;
import static org.mockito.Mockito.any;
import static org.mockito.Mockito.anyInt;
import static org.mockito.Mockito.anyLong;
import static org.mockito.Mockito.anyString;
import static org.mockito.Mockito.clearInvocations;
import static org.mockito.Mockito.doAnswer;
import static org.mockito.Mockito.doNothing;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.eq;
import static org.mockito.Mockito.inOrder;
import static org.mockito.Mockito.isNull;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;
import static org.robolectric.shadows.ShadowLooper.shadowMainLooper;

import android.app.ActivityManager;
import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.os.Bundle;
import android.util.DisplayMetrics;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.FlutterInjector;
import io.flutter.embedding.engine.FlutterEngine;
import io.flutter.embedding.engine.FlutterEngineGroup;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.dart.DartExecutor.DartEntrypoint;
import io.flutter.embedding.engine.flags.FlutterEngineFlags;
import java.io.File;
import java.io.IOException;
import java.nio.file.Files;
import java.nio.file.Path;
import java.nio.file.Paths;
import java.util.ArrayList;
import java.util.Arrays;
import java.util.Collections;
import java.util.List;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Future;
import java.util.concurrent.atomic.AtomicLong;
import java.util.concurrent.atomic.AtomicReference;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.mockito.InOrder;
import org.mockito.Mockito;
import org.robolectric.annotation.Config;

@RunWith(AndroidJUnit4.class)
public class FlutterLoaderTest {
  private final Context ctx = ApplicationProvider.getApplicationContext();

  // Default value for flags to test if they are successfully loaded.
  private static final boolean defaultFlagTestValue = true;

  @Test
  public void itReportsUninitializedAfterCreating() {
    FlutterLoader flutterLoader = new FlutterLoader();
    assertFalse(flutterLoader.initialized());
  }

  @Test
  public void getManifestEngineShellArgs_parsesJsonList() {
    Bundle bundle = new Bundle();
    bundle.putString(
        "io.flutter.app.androidEngineShellArgs", "[\"--route=/test\", \"--enable-impeller=true\"]");
    List<String> result = FlutterLoader.getManifestEngineShellArgs(bundle);
    assertNotNull(result);
    assertEquals(2, result.size());
    assertEquals("--route=/test", result.get(0));
    assertEquals("--enable-impeller=true", result.get(1));
  }

  @Test
  public void getManifestEngineShellArgs_returnsNullWhenEmptyOrMissing() {
    assertNull(FlutterLoader.getManifestEngineShellArgs(null));

    Bundle bundle = new Bundle();
    assertNull(FlutterLoader.getManifestEngineShellArgs(bundle));

    bundle.putString("io.flutter.app.androidEngineShellArgs", "");
    assertNull(FlutterLoader.getManifestEngineShellArgs(bundle));
  }

  @Test
  public void itReportsInitializedAfterInitializing() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);

    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();
    assertTrue(flutterLoader.initialized());
    verify(mockFlutterJNI, times(1)).loadLibrary(ctx);
    verify(mockFlutterJNI, times(1)).updateRefreshRate();
  }

  @Test
  public void unsatisfiedLinkErrorPathDoesNotExist() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    String path = "/path/that/doesnt/exist";
    ctx.getApplicationInfo().nativeLibraryDir = path;
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);

    Mockito.doThrow(new UnsatisfiedLinkError("couldn't find \"libflutter.so\""))
        .when(mockFlutterJNI)
        .loadLibrary(ctx);
    try {
      flutterLoader.startInitialization(ctx);
      flutterLoader.ensureInitializationComplete(ctx, null);
      shadowMainLooper().idle();
      fail(); // Should not get here.
    } catch (RuntimeException re) {
      Throwable e = re.getCause();
      assertNotNull(e);
      assertNotNull(e.getMessage());
      assertTrue(
          e.getMessage()
              .contains(
                  "and the native libraries directory (with path " + path + ") does not exist"));
    }
  }

  @Test
  public void unsatisfiedLinkErrorContainsSplitDirs() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    ctx.getApplicationInfo().nativeLibraryDir = "/path/that/doesnt/exist";
    String splitDir = "/path/to/split/dir";
    ctx.getApplicationInfo().splitSourceDirs = new String[] {splitDir, "/other/split/path/dir"};
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);

    Mockito.doThrow(new UnsatisfiedLinkError("couldn't find \"libflutter.so\""))
        .when(mockFlutterJNI)
        .loadLibrary(ctx);
    try {
      flutterLoader.startInitialization(ctx);
      flutterLoader.ensureInitializationComplete(ctx, null);
      shadowMainLooper().idle();
      fail(); // Should not get here.
    } catch (RuntimeException re) {
      Throwable e = re.getCause();
      assertNotNull(e);
      assertNotNull(e.getMessage());
      assertTrue(e.getMessage().contains(splitDir));
    }
  }

  @Test
  public void itDefaultsTheOldGenHeapSizeAppropriately() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);

    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    ActivityManager activityManager =
        (ActivityManager) ctx.getSystemService(Context.ACTIVITY_SERVICE);
    ActivityManager.MemoryInfo memInfo = new ActivityManager.MemoryInfo();
    activityManager.getMemoryInfo(memInfo);
    int oldGenHeapSizeMegaBytes = (int) (memInfo.totalMem / 1e6 / 2);
    final String oldGenHeapArg = "--old-gen-heap-size=" + oldGenHeapSizeMegaBytes;
    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertTrue(arguments.contains(oldGenHeapArg));
  }

  @Test
  public void itDefaultsTheResourceCacheMaxBytesThresholdAppropriately() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);

    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    DisplayMetrics displayMetrics = ctx.getResources().getDisplayMetrics();
    int screenWidth = displayMetrics.widthPixels;
    int screenHeight = displayMetrics.heightPixels;
    int resourceCacheMaxBytesThreshold = screenWidth * screenHeight * 12 * 4;
    final String resourceCacheMaxBytesThresholdArg =
        "--resource-cache-max-bytes-threshold=" + resourceCacheMaxBytesThreshold;
    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertTrue(arguments.contains(resourceCacheMaxBytesThresholdArg));
  }

  @Test
  public void itSetsLeakVMToTrueByDefault() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);

    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    final String leakVMArg = "--leak-vm=true";
    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertTrue(arguments.contains(leakVMArg));
  }

  @Test
  public void itUsesCorrectExecutorService() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    ExecutorService mockExecutorService = mock(ExecutorService.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI, mockExecutorService);

    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);
    verify(mockExecutorService, times(1)).submit(any(Callable.class));
  }

  @Test
  public void itDoesNotSetEnableImpellerByDefault() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);

    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    final String enableImpellerArg = "--enable-impeller";
    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertFalse(arguments.contains(enableImpellerArg));
  }

  @Test
  public void itDoesNotSetEnableVulkanValidationByDefault() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);

    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    final String enableVulkanValidationArg = "--enable-vulkan-validation";
    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertFalse(arguments.contains(enableVulkanValidationArg));
  }

  @Test
  public void itSetsDeprecatedAotSharedLibraryNameIfPathIsInInternalStorage() throws IOException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    Context mockApplicationContext = mock(Context.class);
    File internalStorageDir = ctx.getFilesDir();
    Path internalStorageDirAsPathObj = internalStorageDir.toPath();

    ctx.getApplicationInfo().nativeLibraryDir =
        Paths.get("some", "path", "doesnt", "matter").toString();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);

    // Test paths for library living within internal storage.
    String librarySoFileName = "library.so";
    Path testPath = internalStorageDirAsPathObj.resolve(librarySoFileName);

    String path = testPath.toString();
    Bundle metadata = new Bundle();
    metadata.putString(
        "io.flutter.embedding.engine.loader.FlutterLoader.aot-shared-library-name", path);
    ctx.getApplicationInfo().metaData = metadata;

    flutterLoader.ensureInitializationComplete(ctx, null);

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI)
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());

    List<String> actualArgs = Arrays.asList(shellArgsCaptor.getValue());

    // This check works because the tests run in debug mode. If run in release (or JIT release)
    // mode, actualArgs would contain the default arguments for AOT shared library name on top
    // of aotSharedLibraryNameArg.
    String canonicalTestPath = testPath.toFile().getCanonicalPath();
    String canonicalAotSharedLibraryNameArg = "--aot-shared-library-name=" + canonicalTestPath;
    assertTrue(
        "Args sent to FlutterJni.init incorrectly did not include path " + path,
        actualArgs.contains(canonicalAotSharedLibraryNameArg));

    // Reset FlutterLoader and mockFlutterJNI to make more calls to
    // FlutterLoader.ensureInitialized and mockFlutterJNI.init for testing.
    flutterLoader.initialized = false;
    clearInvocations(mockFlutterJNI);
  }

  @Test
  public void itSetsAotSharedLibraryNameIfPathIsInInternalStorageInReleaseMode()
      throws IOException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    Context mockApplicationContext = mock(Context.class);
    File internalStorageDir = ctx.getFilesDir();
    Path internalStorageDirAsPathObj = internalStorageDir.toPath();

    ctx.getApplicationInfo().nativeLibraryDir =
        Paths.get("some", "path", "doesnt", "matter").toString();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);

    // Test paths for library living within internal storage.
    String librarySoFileName = "library.so";
    Path testPath = internalStorageDirAsPathObj.resolve(librarySoFileName);

    String path = testPath.toString();
    Bundle metadata = new Bundle();
    metadata.putString("io.flutter.embedding.android.AOTSharedLibraryName", path);
    ctx.getApplicationInfo().metaData = metadata;

    flutterLoader.ensureInitializationComplete(ctx, null, true);

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI)
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> actualArgs = Arrays.asList(shellArgsCaptor.getValue());

    // This check works because the tests run in debug mode. If run in release (or JIT release)
    // mode, actualArgs would contain the default arguments for AOT shared library name on top
    // of aotSharedLibraryNameArg.
    String canonicalTestPath = testPath.toFile().getCanonicalPath();
    String canonicalAotSharedLibraryNameArg = "--aot-shared-library-name=" + canonicalTestPath;
    assertTrue(
        "Args sent to FlutterJni.init incorrectly did not include path " + path,
        actualArgs.contains(canonicalAotSharedLibraryNameArg));

    // Reset FlutterLoader and mockFlutterJNI to make more calls to
    // FlutterLoader.ensureInitialized and mockFlutterJNI.init for testing.
    flutterLoader.initialized = false;
    clearInvocations(mockFlutterJNI);
  }

  @Test
  public void itSetsEnableHcppFromMetaData() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metaData = new Bundle();
    metaData.putBoolean("io.flutter.embedding.android.EnableHcpp", true);
    ctx.getApplicationInfo().metaData = metaData;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    final String hcppArg = "--enable-hcpp-and-surface-control=true";
    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertTrue(arguments.contains(hcppArg));
  }

  @Test
  public void itDisablesHcppFromMetaData() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metaData = new Bundle();
    metaData.putBoolean("io.flutter.embedding.android.EnableHcpp", false);
    ctx.getApplicationInfo().metaData = metaData;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertTrue(arguments.contains("--enable-hcpp-and-surface-control=false"));
    assertFalse(arguments.contains("--enable-hcpp-and-surface-control=true"));
  }

  @Test
  public void ifHcppDisabledViaCommandLineAndEnabledViaManifestThenCommandLineTakesPrecedence() {
    String expectedHcppArgFromMetadata = "--enable-hcpp-and-surface-control=true";
    String expectedHcppArgFromCommandLine = "--enable-hcpp-and-surface-control=false";

    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metaData = new Bundle();
    metaData.putBoolean("io.flutter.embedding.android.EnableHcpp", true);
    ctx.getApplicationInfo().metaData = metaData;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, new String[] {expectedHcppArgFromCommandLine});
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());

    // The engine uses the last value specified for a switch, so the command line argument must
    // come after the manifest metadata argument.
    assertTrue(arguments.contains(expectedHcppArgFromMetadata));
    assertTrue(arguments.contains(expectedHcppArgFromCommandLine));
    assertTrue(
        arguments.indexOf(expectedHcppArgFromMetadata)
            < arguments.indexOf(expectedHcppArgFromCommandLine));
  }

  @Test
  public void itSetsHcppDisabledCommandLineFlagFromManifestMetadataInReleaseMode() {
    testMultipleFlagsFromManifestMetadata(
        "[\"--enable-hcpp-and-surface-control=false\"]",
        new String[] {"--enable-hcpp-and-surface-control=false"},
        true,
        true);
  }

  @Test
  public void itSetsHcppEnabledCommandLineFlagFromManifestMetadataInReleaseMode() {
    testMultipleFlagsFromManifestMetadata(
        "[\"--enable-hcpp-and-surface-control=true\"]",
        new String[] {"--enable-hcpp-and-surface-control=true"},
        true,
        true);
  }

  @Test
  public void itSetsShaderInitModeFromMetaData() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metaData = new Bundle();
    metaData.putBoolean("io.flutter.embedding.android.ImpellerLazyShaderInitialization", true);
    ctx.getApplicationInfo().metaData = metaData;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    final String shaderModeArg = "--impeller-lazy-shader-mode";
    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertTrue(arguments.contains(shaderModeArg));
  }

  @Test
  public void itSetsAotSharedLibraryNameIfPathIsInInternalStorage() throws IOException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    Context mockApplicationContext = mock(Context.class);
    File internalStorageDir = ctx.getFilesDir();
    Path internalStorageDirAsPathObj = internalStorageDir.toPath();

    ctx.getApplicationInfo().nativeLibraryDir =
        Paths.get("some", "path", "doesnt", "matter").toString();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);

    // Test paths for library living within internal storage.
    String librarySoFileName = "library.so";
    Path pathWithDirectInternalStoragePath = internalStorageDirAsPathObj.resolve(librarySoFileName);
    Path pathWithNestedInternalStoragePath =
        internalStorageDirAsPathObj.resolve(Paths.get("some", "directories", librarySoFileName));
    Path pathWithIndirectInternalStoragePath1 =
        internalStorageDirAsPathObj.resolve(Paths.get("someDirectory", "..", librarySoFileName));
    Path pathWithIndirectInternalStoragePath2 =
        internalStorageDirAsPathObj.resolve(
            Paths.get("some", "directory", "..", "..", librarySoFileName));
    Path pathWithIndirectInternalStoragePath3 =
        internalStorageDirAsPathObj.resolve(
            Paths.get("some", "directory", "..", librarySoFileName));

    Path[] pathsToTest = {
      pathWithDirectInternalStoragePath,
      pathWithNestedInternalStoragePath,
      pathWithIndirectInternalStoragePath1,
      pathWithIndirectInternalStoragePath2,
      pathWithIndirectInternalStoragePath3
    };

    for (Path testPath : pathsToTest) {
      String path = testPath.toString();
      Bundle metadata = new Bundle();
      metadata.putString("io.flutter.embedding.android.AOTSharedLibraryName", path);
      ctx.getApplicationInfo().metaData = metadata;

      flutterLoader.ensureInitializationComplete(ctx, null);

      ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
      verify(mockFlutterJNI)
          .init(
              eq(ctx),
              shellArgsCaptor.capture(),
              anyString(),
              anyString(),
              anyString(),
              anyLong(),
              anyInt());

      List<String> actualArgs = Arrays.asList(shellArgsCaptor.getValue());

      // This check works because the tests run in debug mode. If run in release (or JIT release)
      // mode, actualArgs would contain the default arguments for AOT shared library name on top
      // of aotSharedLibraryNameArg.
      String canonicalTestPath = testPath.toFile().getCanonicalPath();
      String canonicalAotSharedLibraryNameArg = "--aot-shared-library-name=" + canonicalTestPath;
      assertTrue(
          "Args sent to FlutterJni.init incorrectly did not include path " + path,
          actualArgs.contains(canonicalAotSharedLibraryNameArg));

      // Reset FlutterLoader and mockFlutterJNI to make more calls to
      // FlutterLoader.ensureInitialized and mockFlutterJNI.init for testing.
      flutterLoader.initialized = false;
      clearInvocations(mockFlutterJNI);
    }
  }

  @Test
  public void itDoesNotSetAotSharedLibraryNameIfPathOutsideInternalStorage() throws IOException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    Context mockApplicationContext = mock(Context.class);
    File internalStorageDir = ctx.getFilesDir();
    Path internalStorageDirAsPathObj = internalStorageDir.toPath();
    String internalStorageDirPath = internalStorageDir.getCanonicalPath();

    ctx.getApplicationInfo().nativeLibraryDir =
        Paths.get("some", "path", "doesnt", "matter").toString();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);

    // Test paths for library living outside internal storage.
    String librarySoFileName = "library.so";
    Path pathThatIsCompletelyUnrelated = Paths.get("please", "do", "fail");
    Path pathWithIndirectOutsideInternalStorage =
        internalStorageDirAsPathObj.resolve(Paths.get("..", librarySoFileName));
    Path pathWithMoreIndirectOutsideInternalStorage =
        internalStorageDirAsPathObj.resolve(
            Paths.get("some", "directory", "..", "..", "..", librarySoFileName));
    Path pathWithoutSoFile =
        internalStorageDirAsPathObj.resolve(Paths.get("library.somethingElse"));
    Path pathWithPartialInternalStoragePath =
        internalStorageDirAsPathObj.getParent().resolve(librarySoFileName);
    String sneakyDirectoryName =
        internalStorageDirAsPathObj.getFileName().toString() + "extraChars";
    Path pathWithSneakyPartialInternalStoragePath =
        internalStorageDirAsPathObj.resolve(
            Paths.get("..", sneakyDirectoryName, librarySoFileName));

    Path[] pathsToTest = {
      pathThatIsCompletelyUnrelated,
      pathWithIndirectOutsideInternalStorage,
      pathWithMoreIndirectOutsideInternalStorage,
      pathWithoutSoFile,
      pathWithPartialInternalStoragePath,
      pathWithSneakyPartialInternalStoragePath
    };

    for (Path testPath : pathsToTest) {
      String path = testPath.toString();
      Bundle metadata = new Bundle();
      metadata.putString("io.flutter.embedding.android.AOTSharedLibraryName", path);
      ctx.getApplicationInfo().metaData = metadata;

      flutterLoader.ensureInitializationComplete(ctx, null);

      ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
      verify(mockFlutterJNI)
          .init(
              eq(ctx),
              shellArgsCaptor.capture(),
              anyString(),
              anyString(),
              anyString(),
              anyLong(),
              anyInt());

      List<String> actualArgs = Arrays.asList(shellArgsCaptor.getValue());

      // This check works because the tests run in debug mode. If run in release (or JIT release)
      // mode, actualArgs would contain the default arguments for AOT shared library name on top
      // of aotSharedLibraryNameArg.
      String canonicalTestPath = testPath.toFile().getCanonicalPath();
      String canonicalAotSharedLibraryNameArg = "--aot-shared-library-name=" + canonicalTestPath;
      assertFalse(
          "Args sent to FlutterJni.init incorrectly included canonical path " + canonicalTestPath,
          actualArgs.contains(canonicalAotSharedLibraryNameArg));

      // Reset FlutterLoader and mockFlutterJNI to make more calls to
      // FlutterLoader.ensureInitialized and mockFlutterJNI.init for testing.
      flutterLoader.initialized = false;
      clearInvocations(mockFlutterJNI);
    }
  }

  @Test
  public void itDoesNotSetAotSharedLibraryNameIfPathIsInvalid() throws IOException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    Context mockApplicationContext = mock(Context.class);
    File internalStorageDir = ctx.getFilesDir();
    Path internalStorageDirAsPathObj = internalStorageDir.toPath();

    ctx.getApplicationInfo().nativeLibraryDir =
        Paths.get("some", "path", "doesnt", "matter").toString();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);

    String invalidFilePath = "my\0file.so";

    Bundle metadata = new Bundle();
    metadata.putString("io.flutter.embedding.android.AOTSharedLibraryName", invalidFilePath);
    ctx.getApplicationInfo().metaData = metadata;

    flutterLoader.ensureInitializationComplete(ctx, null);

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI)
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());

    List<String> actualArgs = Arrays.asList(shellArgsCaptor.getValue());

    // This check works because the tests run in debug mode. If run in release (or JIT release)
    // mode, actualArgs would contain the default arguments for AOT shared library name on top
    // of aotSharedLibraryNameArg.
    for (String arg : actualArgs) {
      if (arg.startsWith("--aot-shared-library-name=")) {
        fail();
      }
    }
  }

  @Test
  public void itSetsAotSharedLibraryNameAsExpectedIfSymlinkPointsToInternalStorage()
      throws IOException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    Context mockApplicationContext = mock(Context.class);
    File internalStorageDir = ctx.getFilesDir();
    Path internalStorageDirAsPathObj = internalStorageDir.toPath();

    ctx.getApplicationInfo().nativeLibraryDir =
        Paths.get("some", "path", "doesnt", "matter").toString();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);

    File realSoFile = File.createTempFile("real", ".so", internalStorageDir);
    File spySymlinkFile = spy(new File(internalStorageDir, "symlink_to_real.so"));
    Files.deleteIfExists(spySymlinkFile.toPath());

    // Simulate a symlink since some filesystems do not support symlinks.
    when(flutterLoader.getFileFromPath(spySymlinkFile.getPath())).thenReturn(spySymlinkFile);
    doReturn(realSoFile.getCanonicalPath()).when(spySymlinkFile).getCanonicalPath();

    Bundle metadata = new Bundle();
    metadata.putString(
        "io.flutter.embedding.android.AOTSharedLibraryName", spySymlinkFile.getPath());
    ctx.getApplicationInfo().metaData = metadata;
    flutterLoader.ensureInitializationComplete(ctx, null);

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI)
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());

    List<String> actualArgs = Arrays.asList(shellArgsCaptor.getValue());

    String canonicalSymlinkCanonicalizedPath = realSoFile.getCanonicalPath();
    String aotSharedLibraryNameFlag = "--aot-shared-library-name=";
    String symlinkAotSharedLibraryNameArg = aotSharedLibraryNameFlag + spySymlinkFile.getPath();
    String canonicalAotSharedLibraryNameArg =
        aotSharedLibraryNameFlag + canonicalSymlinkCanonicalizedPath;
    assertFalse(
        "Args sent to FlutterJni.init incorrectly included absolute symlink path: "
            + spySymlinkFile.getAbsolutePath(),
        actualArgs.contains(symlinkAotSharedLibraryNameArg));
    assertTrue(
        "Args sent to FlutterJni.init incorrectly did not include canonicalized path of symlink: "
            + canonicalSymlinkCanonicalizedPath,
        actualArgs.contains(canonicalAotSharedLibraryNameArg));

    // Clean up created files.
    spySymlinkFile.delete();
    realSoFile.delete();
  }

  @Test
  public void itSetsAotSharedLibraryNameAsExpectedIfSymlinkIsNotSafe() throws IOException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    Context mockApplicationContext = mock(Context.class);
    File internalStorageDir = ctx.getFilesDir();
    Path internalStorageDirAsPathObj = internalStorageDir.toPath();

    ctx.getApplicationInfo().nativeLibraryDir =
        Paths.get("some", "path", "doesnt", "matter").toString();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);

    File nonSoFile = File.createTempFile("real", ".somethingElse", internalStorageDir);
    File fileJustOutsideInternalStorage =
        new File(internalStorageDir.getParentFile(), "not_in_internal_storage.so");
    File spySymlinkFile = spy(new File(internalStorageDir, "symlink.so"));
    List<File> unsafeFiles = Arrays.asList(nonSoFile, fileJustOutsideInternalStorage);
    Files.deleteIfExists(spySymlinkFile.toPath());

    Bundle metadata = new Bundle();
    metadata.putString(
        "io.flutter.embedding.android.AOTSharedLibraryName", spySymlinkFile.getAbsolutePath());
    ctx.getApplicationInfo().metaData = metadata;

    for (File unsafeFile : unsafeFiles) {
      // Simulate a symlink since some filesystems do not support symlinks.
      when(flutterLoader.getFileFromPath(spySymlinkFile.getPath())).thenReturn(spySymlinkFile);
      doReturn(unsafeFile.getCanonicalPath()).when(spySymlinkFile).getCanonicalPath();

      flutterLoader.ensureInitializationComplete(ctx, null);

      ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
      verify(mockFlutterJNI)
          .init(
              eq(ctx),
              shellArgsCaptor.capture(),
              anyString(),
              anyString(),
              anyString(),
              anyLong(),
              anyInt());

      List<String> actualArgs = Arrays.asList(shellArgsCaptor.getValue());

      String canonicalSymlinkCanonicalizedPath = unsafeFile.getCanonicalPath();
      String aotSharedLibraryNameFlag = "--aot-shared-library-name=";
      String symlinkAotSharedLibraryNameArg =
          aotSharedLibraryNameFlag + spySymlinkFile.getAbsolutePath();
      String canonicalAotSharedLibraryNameArg =
          aotSharedLibraryNameFlag + canonicalSymlinkCanonicalizedPath;
      assertFalse(
          "Args sent to FlutterJni.init incorrectly included canonicalized path of symlink: "
              + canonicalSymlinkCanonicalizedPath,
          actualArgs.contains(canonicalAotSharedLibraryNameArg));
      assertFalse(
          "Args sent to FlutterJni.init incorrectly included absolute path of symlink: "
              + spySymlinkFile.getAbsolutePath(),
          actualArgs.contains(symlinkAotSharedLibraryNameArg));

      // Clean up created files.
      spySymlinkFile.delete();
      unsafeFile.delete();

      // Reset FlutterLoader and mockFlutterJNI to make more calls to
      // FlutterLoader.ensureInitialized and mockFlutterJNI.init for testing.
      flutterLoader.initialized = false;
      clearInvocations(mockFlutterJNI);
    }
  }

  @Test
  public void itSetsEnableSoftwareRenderingFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EnableSoftwareRendering",
        defaultFlagTestValue,
        "--enable-software-rendering");
  }

  @Test
  public void getSofwareRenderingEnabledViaManifest_returnsExpectedValueWhenSetViaManifest() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metadata = new Bundle();

    metadata.putBoolean("io.flutter.embedding.android.EnableSoftwareRendering", true);

    ctx.getApplicationInfo().metaData = metadata;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, null);
    shadowMainLooper().idle();

    assertTrue(flutterLoader.getSofwareRenderingEnabledViaManifest());
  }

  @Test
  public void itSetsSkiaDeterministicRenderingFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.SkiaDeterministicRendering",
        defaultFlagTestValue,
        "--skia-deterministic-rendering");
  }

  @Test
  public void itSetsFlutterAssetsDirFromMetadata() {
    String expectedAssetsDir = "flutter_assets_dir";
    // Test debug mode
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.FlutterAssetsDir",
        expectedAssetsDir,
        "--flutter-assets-dir=" + expectedAssetsDir);

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.FlutterAssetsDir",
        expectedAssetsDir,
        "--flutter-assets-dir=" + expectedAssetsDir);
  }

  @Test
  public void itSetsDeprecatedFlutterAssetsDirFromMetadata() {
    String expectedAssetsDir = "flutter_assets_dir";

    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.engine.loader.FlutterLoader.flutter-assets-dir",
        expectedAssetsDir,
        "--flutter-assets-dir=" + expectedAssetsDir);

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.engine.loader.FlutterLoader.flutter-assets-dir",
        expectedAssetsDir,
        "--flutter-assets-dir=" + expectedAssetsDir);
  }

  @Test
  public void itSetsOldGenHeapSizeFromMetadata() {
    // Test old gen heap size can be set from metadata in debug mode.
    int expectedOldGenHeapSize = 256;
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.OldGenHeapSize",
        expectedOldGenHeapSize,
        "--old-gen-heap-size=" + expectedOldGenHeapSize);

    // Test old gen heap size can be set from metadta in release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.OldGenHeapSize",
        expectedOldGenHeapSize,
        "--old-gen-heap-size=" + expectedOldGenHeapSize);

    // Test that default old gen heap size will not be included if it
    // is configured via the manifest.
    ActivityManager activityManager =
        (ActivityManager) ctx.getSystemService(Context.ACTIVITY_SERVICE);
    ActivityManager.MemoryInfo memInfo = new ActivityManager.MemoryInfo();
    activityManager.getMemoryInfo(memInfo);
    int oldGenHeapSizeMegaBytes = (int) (memInfo.totalMem / 1e6 / 2);
    testFlagFromMetadataNotPresent(
        "io.flutter.embedding.android.OldGenHeapSize",
        expectedOldGenHeapSize,
        "--old-gen-heap-size=" + oldGenHeapSizeMegaBytes);
  }

  @Test
  public void itSetsEnableImpellerFromMetadata() {
    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EnableImpeller",
        defaultFlagTestValue,
        "--enable-impeller=true");

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.EnableImpeller", false, "--enable-impeller=false");
  }

  @Test
  public void itSetsImpellerBackendFromMetadata() {
    String expectedImpellerBackend = "Vulkan";

    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.ImpellerBackend",
        expectedImpellerBackend,
        "--impeller-backend=" + expectedImpellerBackend);

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.ImpellerBackend",
        expectedImpellerBackend,
        "--impeller-backend=" + expectedImpellerBackend);
  }

  @Test
  public void itSetsVmSnapshotDataFromMetadata() {
    String expectedVmSnapshotData = "vm_snapshot_data";

    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.VmSnapshotData",
        expectedVmSnapshotData,
        "--vm-snapshot-data=" + expectedVmSnapshotData);

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.VmSnapshotData",
        expectedVmSnapshotData,
        "--vm-snapshot-data=" + expectedVmSnapshotData);
  }

  @Test
  public void itSetsIsolateSnapshotDataFromMetadata() {
    String expectedIsolateSnapshotData = "isolate_snapshot_data";

    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.IsolateSnapshotData",
        expectedIsolateSnapshotData,
        "--isolate-snapshot-data=" + expectedIsolateSnapshotData);

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.IsolateSnapshotData",
        expectedIsolateSnapshotData,
        "--isolate-snapshot-data=" + expectedIsolateSnapshotData);
  }

  @Test
  public void itSetsUseTestFontsFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.UseTestFonts", defaultFlagTestValue, "--use-test-fonts");
  }

  @Test
  public void itSetsVmServicePortFromMetadata() {
    int expectedVmServicePort = 12345;
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.VMServicePort",
        expectedVmServicePort,
        "--vm-service-port=" + expectedVmServicePort);
  }

  @Test
  public void itSetsEnableVulkanValidationFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EnableVulkanValidation",
        defaultFlagTestValue,
        "--enable-vulkan-validation");
  }

  @Test
  public void itSetsLeakVMFromMetadata() {
    // Test that LeakVM can be set via manifest.
    testFlagFromMetadataPresent("io.flutter.embedding.android.LeakVM", false, "--leak-vm=false");

    // Test that default LeakVM will not be included if it is configured via the manifest.
    testFlagFromMetadataNotPresent("io.flutter.embedding.android.LeakVM", false, "--leak-vm=true");
  }

  @Test
  public void itSetsTraceStartupFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.TraceStartup", defaultFlagTestValue, "--trace-startup");
  }

  @Test
  public void itSetsStartPausedFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.StartPaused", defaultFlagTestValue, "--start-paused");
  }

  @Test
  public void itSetsDisableServiceAuthCodesFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.DisableServiceAuthCodes",
        defaultFlagTestValue,
        "--disable-service-auth-codes");
  }

  @Test
  public void itSetsEndlessTraceBufferFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EndlessTraceBuffer",
        defaultFlagTestValue,
        "--endless-trace-buffer");
  }

  @Test
  public void itSetsEnableDartProfilingFromMetadata() {
    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EnableDartProfiling",
        defaultFlagTestValue,
        "--enable-dart-profiling");

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.EnableDartProfiling",
        defaultFlagTestValue,
        "--enable-dart-profiling");
  }

  @Test
  public void itSetsProfileStartupFromMetadata() {
    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.ProfileStartup", defaultFlagTestValue, "--profile-startup");

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.ProfileStartup", defaultFlagTestValue, "--profile-startup");
  }

  @Test
  public void itSetsMergedPlatformUiThreadFromMetadata() {
    for (String value : new String[] {"enabled", "mergeAfterLaunch"}) {
      // Test debug mode.
      testFlagFromMetadataPresent(
          "io.flutter.embedding.android.MergedPlatformUIThread",
          value,
          "--merged-platform-ui-thread=" + value);

      // Test release mode.
      testFlagFromMetadataPresentInReleaseMode(
          "io.flutter.embedding.android.MergedPlatformUIThread",
          value,
          "--merged-platform-ui-thread=" + value);
    }
  }

  @Test
  public void itDoesNotSetMergedPlatformUiThreadWithoutValueFromMetadata() {
    // The engine ignores --merged-platform-ui-thread without a value, so the flag must be passed
    // along with the value specified in the manifest.
    testFlagFromMetadataNotPresent(
        "io.flutter.embedding.android.MergedPlatformUIThread",
        "mergeAfterLaunch",
        "--merged-platform-ui-thread");
  }

  @Test
  public void itSetsTraceSkiaFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.TraceSkia", defaultFlagTestValue, "--trace-skia");
  }

  @Test
  public void itSetsTraceSkiaAllowlistFromMetadata() {
    String expectedTraceSkiaAllowList = "allowed1,allowed2,allowed3";
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.TraceSkiaAllowList",
        expectedTraceSkiaAllowList,
        "--trace-skia-allowlist=" + expectedTraceSkiaAllowList);
  }

  @Test
  public void itSetsTraceSystraceFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.TraceSystrace", defaultFlagTestValue, "--trace-systrace");
  }

  @Test
  public void itSetsTraceToFileFromMetadata() {
    String expectedTraceToFilePath = "/path/to/trace/file";
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.TraceToFile",
        expectedTraceToFilePath,
        "--trace-to-file=" + expectedTraceToFilePath);
  }

  @Test
  public void itSetsProfileMicrotasksFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.ProfileMicrotasks",
        defaultFlagTestValue,
        "--profile-microtasks");
  }

  @Test
  public void itSetsDumpSkpOnShaderCompilationFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.DumpSkpOnShaderCompilation",
        defaultFlagTestValue,
        "--dump-skp-on-shader-compilation");
  }

  @Test
  public void itSetsPurgePersistentCacheFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.PurgePersistentCache",
        defaultFlagTestValue,
        "--purge-persistent-cache");
  }

  @Test
  public void itSetsVerboseLoggingFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.VerboseLogging", defaultFlagTestValue, "--verbose-logging");
  }

  @Test
  public void itSetsDartFlagsFromMetadata() {
    String expectedDartFlags = "--enable-asserts --enable-vm-service";
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.DartFlags",
        expectedDartFlags,
        "--dart-flags=" + expectedDartFlags);
  }

  @Test
  public void itSetsEnableFlutterGPUFromMetadata() {
    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EnableFlutterGPU",
        defaultFlagTestValue,
        "--enable-flutter-gpu");

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.EnableFlutterGPU",
        defaultFlagTestValue,
        "--enable-flutter-gpu");
  }

  @Test
  public void itSetsImpellerLazyShaderModeFromMetadata() {
    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.ImpellerLazyShaderInitialization",
        defaultFlagTestValue,
        "--impeller-lazy-shader-mode");

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.ImpellerLazyShaderInitialization",
        defaultFlagTestValue,
        "--impeller-lazy-shader-mode");
  }

  @Test
  public void itSetsEnableSDFsFromMetadata() {
    // Test debug mode.
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EnableSDFs", defaultFlagTestValue, "--impeller-use-sdfs");

    // Test release mode.
    testFlagFromMetadataPresentInReleaseMode(
        "io.flutter.embedding.android.EnableSDFs", defaultFlagTestValue, "--impeller-use-sdfs");
  }

  @Test
  public void itSetsEnableOpenGLGPUTracingFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EnableOpenGLGPUTracing",
        defaultFlagTestValue,
        "--enable-opengl-gpu-tracing");
  }

  @Test
  public void itSetsEnableVulkanGPUTracingFromMetadata() {
    testFlagFromMetadataPresent(
        "io.flutter.embedding.android.EnableVulkanGPUTracing",
        defaultFlagTestValue,
        "--enable-vulkan-gpu-tracing");
  }

  @Test
  public void itDoesNotSetBooleanFlagWithMalformedOrMissingValue() {
    // A key present with a non-boolean string value should NOT enable the flag.
    testFlagFromMetadataNotPresent(
        "io.flutter.embedding.android.EnableVulkanValidation",
        "Fasle",
        "--enable-vulkan-validation");

    // A key present with a null value should NOT enable the flag.
    testFlagFromMetadataNotPresent(
        "io.flutter.embedding.android.EnableVulkanValidation", null, "--enable-vulkan-validation");
  }

  @Test
  public void itDoesNotSetTestFlagFromMetadata() {
    testFlagFromMetadataNotPresent(
        "io.flutter.embedding.android.TestFlag", defaultFlagTestValue, "--test-flag");
  }

  @Test
  public void itDoesNotSetFlagDisallowedinReleaseMode() {
    testFlagFromMetadataNotPresentInReleaseMode(
        "io.flutter.embedding.android.TraceSkia", defaultFlagTestValue, "--test-flag");
  }

  @Test
  public void itDoesNotSetDisableMergedPlatformUIThreadFromMetadata() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metadata = new Bundle();

    metadata.putBoolean("io.flutter.embedding.android.DisableMergedPlatformUIThread", true);
    ctx.getApplicationInfo().metaData = metadata;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);

    // Verify that an IllegalArgumentException is thrown when DisableMergedPlatformUIThread is set,
    // as it is no longer supported.
    Exception exception =
        assertThrows(
            RuntimeException.class, () -> flutterLoader.ensureInitializationComplete(ctx, null));
    Throwable cause = exception.getCause();

    assertNotNull(cause);
    assertTrue(
        "Expected cause to be IllegalArgumentException", cause instanceof IllegalArgumentException);
    assertTrue(
        cause
            .getMessage()
            .contains(
                "io.flutter.embedding.android.DisableMergedPlatformUIThread is disabled and no longer allowed."));
  }

  @Test
  public void itDoesSetRecognizedCommandLineArgument() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metadata = new Bundle();

    String[] recognizedArg = {"--enable-impeller=true"};

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, recognizedArg);
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());

    assertTrue(
        "Recognized argument '"
            + recognizedArg[0]
            + "' was not found in the arguments passed to FlutterJNI.init",
        arguments.contains(recognizedArg[0]));
  }

  @Test
  public void ifFlagSetViaManifestAndCommandLineThenCommandLineTakesPrecedence() {
    String expectedImpellerArgFromMetadata = "--enable-impeller=true";
    String expectedImpellerArgFromCommandLine = "--enable-impeller=false";

    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metadata = new Bundle();

    // Place metadata key and value into the metadata bundle used to mock the manifest.
    metadata.putBoolean("io.flutter.embedding.android.EnableImpeller", true);
    ctx.getApplicationInfo().metaData = metadata;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(
        ctx, new String[] {expectedImpellerArgFromCommandLine});
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());

    // Verify that the command line argument takes precedence over the manifest metadata.
    assertTrue(
        arguments.indexOf(expectedImpellerArgFromMetadata)
            < arguments.indexOf(expectedImpellerArgFromCommandLine));
  }

  @Test
  public void ifAOTSharedLibraryNameSetViaManifestAndCommandLineThenCommandLineTakesPrecedence()
      throws IOException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    File internalStorageDir = ctx.getFilesDir();
    Path internalStorageDirAsPathObj = internalStorageDir.toPath();

    ctx.getApplicationInfo().nativeLibraryDir =
        Paths.get("some", "path", "doesnt", "matter").toString();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx);

    // Test paths for library living within internal storage.
    Path pathWithDirectInternalStoragePath1 = internalStorageDirAsPathObj.resolve("library1.so");
    Path pathWithDirectInternalStoragePath2 = internalStorageDirAsPathObj.resolve("library2.so");

    String expectedAotSharedLibraryNameFromMetadata =
        "--aot-shared-library-name="
            + pathWithDirectInternalStoragePath1.toFile().getCanonicalPath();
    String expectedAotSharedLibraryNameFromCommandLine =
        "--aot-shared-library-name="
            + pathWithDirectInternalStoragePath2.toFile().getCanonicalPath();

    Bundle metadata = new Bundle();

    // Place metadata key and value into the metadata bundle used to mock the manifest.
    metadata.putString(
        "io.flutter.embedding.android.AOTSharedLibraryName",
        pathWithDirectInternalStoragePath1.toFile().getCanonicalPath());
    ctx.getApplicationInfo().metaData = metadata;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(
        ctx,
        new String[] {expectedAotSharedLibraryNameFromCommandLine, "--enable-opengl-gpu-tracing"});
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());

    // Verify that the command line argument takes precedence over the manifest metadata.
    assertTrue(
        arguments.indexOf(expectedAotSharedLibraryNameFromCommandLine)
            < arguments.indexOf(expectedAotSharedLibraryNameFromMetadata));

    // Verify other command line arguments are still passed through.
    assertTrue(
        "Expected argument --enable-opengl-gpu-tracing was not found in the arguments passed to FlutterJNI.init",
        arguments.contains("--enable-opengl-gpu-tracing"));
  }

  @Test
  public void itDoesNotSetCommandLineFlagWhenDisallowedInReleaseMode() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    String expectedArg = "--verbose-logging";

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, new String[] {expectedArg}, true);
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());

    assertFalse(
        "Unexpected argument '"
            + expectedArg
            + "' was found in the arguments passed to FlutterJNI.init",
        arguments.contains(expectedArg));
  }

  @Test
  public void itSetsSingleCommandLineFlagFromManifestMetadataInReleaseMode() {
    testMultipleFlagsFromManifestMetadata(
        "[\"--enable-impeller=true\"]", new String[] {"--enable-impeller=true"}, true, true);
  }

  @Test
  public void itSetsMultipleCommandLineFlagsFromManifestMetadataInReleaseMode() {
    testMultipleFlagsFromManifestMetadata(
        "[\"--enable-impeller=true\",\"--enable-dart-profiling\"]",
        new String[] {"--enable-impeller=true", "--enable-dart-profiling"},
        true,
        true);
  }

  @Test
  public void itSetsMergedPlatformUiThreadCommandLineFlagFromManifestMetadataInReleaseMode() {
    testMultipleFlagsFromManifestMetadata(
        "[\"--merged-platform-ui-thread=mergeAfterLaunch\"]",
        new String[] {"--merged-platform-ui-thread=mergeAfterLaunch"},
        true,
        true);
  }

  @Test
  public void
      itSetsMultipleCommandLineFlagsWithSpecialCharactersFromManifestMetadataInReleaseMode() {
    testMultipleFlagsFromManifestMetadata(
        "[\"--flutter-assets-dir=\\\"path/<to>/'a'& file\\\"\",\"--enable-impeller=true\"]",
        new String[] {"--flutter-assets-dir=\"path/<to>/'a'& file\"", "--enable-impeller=true"},
        true,
        true);
  }

  @Test
  public void itIgnoresCommandLineFlagsFromManifestMetadataInDebugMode() {
    testMultipleFlagsFromManifestMetadata(
        "[\"--enable-impeller=true\"]", new String[] {"--enable-impeller=true"}, false, false);
  }

  @Test
  public void itDoesNotReadAndroidEngineShellArgsFromManifestInDebugMode() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metadata = spy(new Bundle());

    metadata.putString(
        "io.flutter.app.androidEngineShellArgs",
        "[\"--enable-impeller=true\",\"--enable-dart-profiling\"]");
    ctx.getApplicationInfo().metaData = metadata;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, null, false);
    shadowMainLooper().idle();

    verify(metadata, never()).getString("io.flutter.app.androidEngineShellArgs");

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());
    assertFalse(arguments.contains("--enable-impeller=true"));
    assertFalse(arguments.contains("--enable-dart-profiling"));
  }

  @Test
  public void itSetsCommandLineFlagsFromManifestMetadataInReleaseModeAndTakesPrecedence() {
    String expectedImpellerArgFromMetadata = "--enable-impeller=false";
    String expectedImpellerArgFromShellArgs = "--enable-impeller=true";

    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metadata = new Bundle();

    // Place metadata key and value into the metadata bundle used to mock the manifest.
    metadata.putBoolean("io.flutter.embedding.android.EnableImpeller", false);

    // Mock metadata put into the manifest by the Flutter tool when command line flag specified.
    metadata.putString(
        "io.flutter.app.androidEngineShellArgs", "[\"" + expectedImpellerArgFromShellArgs + "\"]");

    ctx.getApplicationInfo().metaData = metadata;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, null, true);
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());

    // Verify that the command line argument takes precedence over the manifest metadata.
    assertTrue(
        arguments.indexOf(expectedImpellerArgFromMetadata)
            < arguments.indexOf(expectedImpellerArgFromShellArgs));
  }

  private void testMultipleFlagsFromManifestMetadata(
      String jsonFlags, String[] expectedArgs, boolean shouldBeSet, boolean isReleaseMode) {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metadata = new Bundle();

    metadata.putString("io.flutter.app.androidEngineShellArgs", jsonFlags);
    ctx.getApplicationInfo().metaData = metadata;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, null, isReleaseMode);
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());

    for (String expectedArg : expectedArgs) {
      if (shouldBeSet) {
        assertTrue(
            "Expected argument '"
                + expectedArg
                + "' was not found in the arguments passed to FlutterJNI.init",
            arguments.contains(expectedArg));
      } else {
        assertFalse(
            "Unexpected argument '"
                + expectedArg
                + "' was found in the arguments passed to FlutterJNI.init",
            arguments.contains(expectedArg));
      }
    }
  }

  private void testFlagFromMetadataPresentInReleaseMode(
      String metadataKey, Object metadataValue, String expectedArg) {
    testFlagFromMetadata(metadataKey, metadataValue, expectedArg, true, true);
  }

  private void testFlagFromMetadataNotPresentInReleaseMode(
      String metadataKey, Object metadataValue, String expectedArg) {
    testFlagFromMetadata(metadataKey, metadataValue, expectedArg, false, true);
  }

  private void testFlagFromMetadataNotPresent(
      String metadataKey, Object metadataValue, String expectedArg) {
    testFlagFromMetadata(metadataKey, metadataValue, expectedArg, false, false);
  }

  private void testFlagFromMetadataPresent(
      String metadataKey, Object metadataValue, String expectedArg) {
    testFlagFromMetadata(metadataKey, metadataValue, expectedArg, true, false);
  }

  @Test
  public void addDefaultAotSharedLibraryNameArgs_prioritizesAbiSplitThenBaseThenOtherSplits() {
    FlutterLoader flutterLoader =
        createInitializedLoader(
            "/data/app/old/lib/arm64", null, new String[] {"arm64-v8a", "x86_64"});
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    freshInfo.splitSourceDirs =
        new String[] {
          "/data/app/new/split_ads.apk",
          "/data/app/new/split_config.en.apk",
          "/data/app/new/split_config.arm64_v8a.apk"
        };
    freshInfo.sourceDir = "/data/app/new/base.apk";
    List<String> shellArgs = new ArrayList<>();

    flutterLoader.addDefaultAotSharedLibraryNameArgs(
        freshInfo, /* allowFreshFallbacks= */ true, shellArgs);

    assertEquals(
        Arrays.asList(
            "--aot-shared-library-name=libapp.so",
            "--aot-shared-library-name=/data/app/old/lib/arm64/libapp.so",
            "--aot-shared-library-name=/data/app/new/lib/arm64/libapp.so",
            "--aot-shared-library-name=/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libapp.so",
            "--aot-shared-library-name=/data/app/new/base.apk!/lib/arm64-v8a/libapp.so",
            "--aot-shared-library-name=/data/app/new/split_ads.apk!/lib/arm64-v8a/libapp.so",
            "--aot-shared-library-name=/data/app/new/split_config.en.apk!/lib/arm64-v8a/libapp.so",
            "--aot-shared-library-name=/data/app/new/base.apk!/lib/x86_64/libapp.so",
            "--aot-shared-library-name=/data/app/new/split_ads.apk!/lib/x86_64/libapp.so",
            "--aot-shared-library-name=/data/app/new/split_config.en.apk!/lib/x86_64/libapp.so",
            "--aot-shared-library-name=/data/app/new/split_config.arm64_v8a.apk!/lib/x86_64/libapp.so"),
        shellArgs);
  }

  @Test
  public void addDefaultAotSharedLibraryNameArgs_skipsFreshFallbacksWhenVersionSkewDisallows() {
    FlutterLoader flutterLoader =
        createInitializedLoader("/data/app/old/lib/arm64", null, new String[] {"arm64-v8a"});
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    freshInfo.splitSourceDirs = new String[] {"/data/app/new/split_config.arm64_v8a.apk"};
    freshInfo.sourceDir = "/data/app/new/base.apk";
    List<String> shellArgs = new ArrayList<>();

    flutterLoader.addDefaultAotSharedLibraryNameArgs(
        freshInfo, /* allowFreshFallbacks= */ false, shellArgs);

    assertEquals(
        Arrays.asList(
            "--aot-shared-library-name=libapp.so",
            "--aot-shared-library-name=/data/app/old/lib/arm64/libapp.so"),
        shellArgs);
  }

  @Test
  @Config(sdk = API_LEVELS.API_33)
  public void shouldAllowFreshAotFallbacks_skipsPackageInfoOnApi33AndAbove() throws Exception {
    Context spyCtx = spy(ctx);
    PackageManager spyPm = spy(ctx.getPackageManager());
    ApplicationInfo cachedInfo = new ApplicationInfo(ctx.getApplicationInfo());
    cachedInfo.nativeLibraryDir = "/data/app/old/lib/arm";
    ApplicationInfo freshInfo = new ApplicationInfo(ctx.getApplicationInfo());
    freshInfo.nativeLibraryDir = "/data/app/adjusted/lib/arm";
    freshInfo.sourceDir = "/data/app/adjusted/base.apk";
    doReturn(spyCtx).when(spyCtx).getApplicationContext();
    doReturn(spyPm).when(spyCtx).getPackageManager();
    doReturn(cachedInfo)
        .when(spyPm)
        .getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);

    // Prevent the background initTask (which runs ResourceExtractor in debug builds) from calling
    // getPackageInfo while verifying startInitialization.
    FlutterLoader startOnlyLoader =
        new FlutterLoader(mock(FlutterJNI.class), mock(ExecutorService.class));
    startOnlyLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    verify(spyPm, times(1)).getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);
    verifyNoPackageInfoCalls(spyPm);

    doReturn(cachedInfo, freshInfo)
        .when(spyPm)
        .getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
    doReturn(true).when(flutterLoader).isAotMode();
    doReturn(new String[] {"armeabi-v7a"}).when(flutterLoader).getDeviceAbisForProcessBitness();
    flutterLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    flutterLoader.initResultFuture.get();
    clearInvocations(spyPm);
    flutterLoader.ensureInitializationComplete(spyCtx, null);
    shadowMainLooper().idle();

    verify(spyPm, times(1)).getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);
    verifyNoPackageInfoCalls(spyPm);
    List<String> shellArgs = captureAotInitShellArgs(mockFlutterJNI, spyCtx);
    assertTrue(shellArgs.contains("--aot-shared-library-name=/data/app/old/lib/arm/libapp.so"));
    assertTrue(
        shellArgs.contains("--aot-shared-library-name=/data/app/adjusted/lib/arm/libapp.so"));
    assertTrue(
        shellArgs.contains(
            "--aot-shared-library-name=/data/app/adjusted/base.apk!/lib/armeabi-v7a/libapp.so"));
    assertTrue(flutterLoader.shouldAllowFreshAotFallbacks(null));
  }

  @Test
  @Config(sdk = API_LEVELS.API_33)
  @SuppressWarnings("deprecation")
  public void getVersionCode_usesPackageInfoFlagsOnApi33() throws Exception {
    Context mockCtx = mock(Context.class);
    PackageManager mockPm = mock(PackageManager.class);
    PackageInfo packageInfo = new PackageInfo();
    long versionCode = (1L << 32) | 42L;
    packageInfo.setLongVersionCode(versionCode);
    when(mockCtx.getPackageManager()).thenReturn(mockPm);
    when(mockCtx.getPackageName()).thenReturn("com.example.app");
    when(mockPm.getPackageInfo(eq("com.example.app"), any(PackageManager.PackageInfoFlags.class)))
        .thenReturn(packageInfo);

    assertEquals(Long.valueOf(versionCode), FlutterLoader.getVersionCode(mockCtx));
    ArgumentCaptor<PackageManager.PackageInfoFlags> flagsCaptor =
        ArgumentCaptor.forClass(PackageManager.PackageInfoFlags.class);
    verify(mockPm, times(1)).getPackageInfo(eq("com.example.app"), flagsCaptor.capture());
    assertEquals(0L, flagsCaptor.getValue().getValue());
    verify(mockPm, never()).getPackageInfo(anyString(), anyInt());
  }

  @SuppressWarnings("deprecation")
  private static void verifyNoPackageInfoCalls(PackageManager pm) throws Exception {
    verify(pm, never()).getPackageInfo(anyString(), anyInt());
    verify(pm, never()).getPackageInfo(anyString(), any(PackageManager.PackageInfoFlags.class));
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  @SuppressWarnings("deprecation")
  public void shouldAllowFreshAotFallbacks_checksVersionCodeBelowApi33() throws Exception {
    long expectedVersionCode =
        ctx.getPackageManager().getPackageInfo(ctx.getPackageName(), 0).getLongVersionCode();
    FlutterLoader flutterLoader =
        createInitializedLoader("/data/app/old/lib/arm64", null, new String[] {"arm64-v8a"});

    assertTrue(flutterLoader.shouldAllowFreshAotFallbacks(expectedVersionCode));
    assertFalse(flutterLoader.shouldAllowFreshAotFallbacks(expectedVersionCode + 1));
    assertFalse(flutterLoader.shouldAllowFreshAotFallbacks(null));
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  @SuppressWarnings("deprecation")
  public void init_bracketsApplicationInfoReadsWithVersionCodeBelowApi33() throws Exception {
    Context spyCtx = spy(ctx);
    PackageManager mockPm = mock(PackageManager.class);
    doReturn(spyCtx).when(spyCtx).getApplicationContext();
    doReturn(mockPm).when(spyCtx).getPackageManager();
    doReturn(ctx.getPackageName()).when(spyCtx).getPackageName();
    when(mockPm.getPackageInfo(ctx.getPackageName(), 0)).thenReturn(null);
    when(mockPm.getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA))
        .thenReturn(ctx.getApplicationInfo());

    FlutterLoader startOnlyLoader =
        new FlutterLoader(mock(FlutterJNI.class), mock(ExecutorService.class));
    startOnlyLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    InOrder startOrder = inOrder(mockPm);
    startOrder.verify(mockPm, times(1)).getPackageInfo(ctx.getPackageName(), 0);
    startOrder
        .verify(mockPm, times(1))
        .getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);
    verify(mockPm, times(1)).getPackageInfo(ctx.getPackageName(), 0);
    verify(mockPm, times(1)).getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);

    FlutterLoader nullInfoLoader = new FlutterLoader(mock(FlutterJNI.class));
    nullInfoLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    nullInfoLoader.initResultFuture.get();
    clearInvocations(mockPm);
    nullInfoLoader.ensureInitializationComplete(spyCtx, null);
    shadowMainLooper().idle();
    InOrder completeOrder = inOrder(mockPm);
    completeOrder
        .verify(mockPm, times(1))
        .getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);
    completeOrder.verify(mockPm, times(1)).getPackageInfo(ctx.getPackageName(), 0);
    verify(mockPm, times(1)).getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);
    verify(mockPm, times(1)).getPackageInfo(ctx.getPackageName(), 0);
    assertFalse(nullInfoLoader.shouldAllowFreshAotFallbacks(1000L));
    assertFalse(nullInfoLoader.shouldAllowFreshAotFallbacks(null));
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  @SuppressWarnings("deprecation")
  public void getVersionCode_returnsNullAndDoesNotWedgeInitOnException() throws Exception {
    Context spyCtx = spy(ctx);
    PackageManager mockPm = mock(PackageManager.class);
    doReturn(spyCtx).when(spyCtx).getApplicationContext();
    doReturn(mockPm).when(spyCtx).getPackageManager();
    doReturn(ctx.getPackageName()).when(spyCtx).getPackageName();
    when(mockPm.getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA))
        .thenReturn(ctx.getApplicationInfo());

    when(mockPm.getPackageInfo(ctx.getPackageName(), 0))
        .thenThrow(new PackageManager.NameNotFoundException("missing"));
    assertNull(FlutterLoader.getVersionCode(spyCtx));

    Mockito.doThrow(new SecurityException("denied"))
        .when(mockPm)
        .getPackageInfo(ctx.getPackageName(), 0);
    ExecutorService mockExecutor = mock(ExecutorService.class);
    doReturn(mock(Future.class)).when(mockExecutor).submit(any(Callable.class));
    FlutterLoader throwingLoader = new FlutterLoader(mock(FlutterJNI.class), mockExecutor);
    throwingLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    assertNotNull(throwingLoader.initResultFuture);
    assertFalse(throwingLoader.shouldAllowFreshAotFallbacks(1000L));
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  @SuppressWarnings("deprecation")
  public void ensureInitializationComplete_usesFreshGetApplicationInfoNativeLibraryDirBelowApi33()
      throws Exception {
    Context spyCtx = spy(ctx);
    PackageManager spyPm = spy(ctx.getPackageManager());
    ApplicationInfo cachedInfo = new ApplicationInfo(ctx.getApplicationInfo());
    cachedInfo.nativeLibraryDir = "/data/app/old/lib/arm";
    ApplicationInfo freshInfo = new ApplicationInfo(ctx.getApplicationInfo());
    freshInfo.nativeLibraryDir = "/data/app/adjusted/lib/arm";
    doReturn(spyCtx).when(spyCtx).getApplicationContext();
    doReturn(spyPm).when(spyCtx).getPackageManager();
    doReturn(cachedInfo, freshInfo)
        .when(spyPm)
        .getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);

    FlutterJNI mockJni = mock(FlutterJNI.class);
    FlutterLoader spyLoader = spy(new FlutterLoader(mockJni));
    doReturn(true).when(spyLoader).isAotMode();
    doReturn(new String[] {"armeabi-v7a"}).when(spyLoader).getDeviceAbisForProcessBitness();
    spyLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    spyLoader.ensureInitializationComplete(spyCtx, null);
    shadowMainLooper().idle();

    List<String> shellArgs = captureAotInitShellArgs(mockJni, spyCtx);
    assertTrue(shellArgs.contains("--aot-shared-library-name=/data/app/old/lib/arm/libapp.so"));
    assertTrue(
        shellArgs.contains("--aot-shared-library-name=/data/app/adjusted/lib/arm/libapp.so"));
    verify(spyPm, times(2)).getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA);
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  @SuppressWarnings("deprecation")
  public void ensureInitializationComplete_gatesFreshAotFallbacksOnVersionCodeBelowApi33()
      throws Exception {
    // Use values outside Java's Long cache (-128..127) so value equality is exercised.
    List<String> matchingArgs = runAotInitWithVersionChange(1000L, 1000L);
    assertTrue(matchingArgs.contains("--aot-shared-library-name=libapp.so"));
    assertTrue(
        matchingArgs.contains("--aot-shared-library-name=/data/app/old/lib/arm64/libapp.so"));
    assertTrue(
        matchingArgs.contains("--aot-shared-library-name=/data/app/new/lib/arm64/libapp.so"));
    assertTrue(
        matchingArgs.contains(
            "--aot-shared-library-name=/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libapp.so"));
    assertTrue(
        matchingArgs.contains(
            "--aot-shared-library-name=/data/app/new/base.apk!/lib/arm64-v8a/libapp.so"));

    List<String> mismatchedArgs = runAotInitWithVersionChange(1000L, 1001L);
    assertTrue(mismatchedArgs.contains("--aot-shared-library-name=libapp.so"));
    assertTrue(
        mismatchedArgs.contains("--aot-shared-library-name=/data/app/old/lib/arm64/libapp.so"));
    assertFalse(
        mismatchedArgs.contains("--aot-shared-library-name=/data/app/new/lib/arm64/libapp.so"));
    assertFalse(
        mismatchedArgs.contains(
            "--aot-shared-library-name=/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libapp.so"));
    assertFalse(
        mismatchedArgs.contains(
            "--aot-shared-library-name=/data/app/new/base.apk!/lib/arm64-v8a/libapp.so"));
  }

  @SuppressWarnings("deprecation")
  private List<String> runAotInitWithVersionChange(long initialVersion, long freshVersion)
      throws Exception {
    Context mockCtx = spy(ctx);
    PackageManager mockPm = mock(PackageManager.class);
    doReturn(mockCtx).when(mockCtx).getApplicationContext();
    doReturn(mockPm).when(mockCtx).getPackageManager();
    doReturn(ctx.getPackageName()).when(mockCtx).getPackageName();

    ApplicationInfo oldInfo = new ApplicationInfo(ctx.getApplicationInfo());
    oldInfo.nativeLibraryDir = "/data/app/old/lib/arm64";
    oldInfo.sourceDir = "/data/app/old/base.apk";
    ApplicationInfo newInfo = new ApplicationInfo(ctx.getApplicationInfo());
    newInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    newInfo.splitSourceDirs = new String[] {"/data/app/new/split_config.arm64_v8a.apk"};
    newInfo.sourceDir = "/data/app/new/base.apk";
    when(mockPm.getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA))
        .thenReturn(oldInfo, newInfo);

    AtomicLong currentVersion = new AtomicLong(initialVersion);
    when(mockPm.getPackageInfo(ctx.getPackageName(), 0))
        .thenAnswer(
            invocation -> {
              PackageInfo info = new PackageInfo();
              info.setLongVersionCode(currentVersion.get());
              return info;
            });

    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader loader = spy(new FlutterLoader(mockFlutterJNI));
    doReturn(true).when(loader).isAotMode();
    doReturn(new String[] {"arm64-v8a"}).when(loader).getDeviceAbisForProcessBitness();
    loader.startInitialization(mockCtx, new FlutterLoader.Settings());
    loader.initResultFuture.get();
    currentVersion.set(freshVersion);
    loader.ensureInitializationComplete(mockCtx, null);
    shadowMainLooper().idle();
    return captureAotInitShellArgs(mockFlutterJNI, mockCtx);
  }

  private static List<String> captureAotInitShellArgs(FlutterJNI mockFlutterJNI, Context context) {
    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(context),
            shellArgsCaptor.capture(),
            isNull(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    return Arrays.asList(shellArgsCaptor.getValue());
  }

  @Test
  @Config(sdk = API_LEVELS.API_28)
  @SuppressWarnings("deprecation")
  public void getVersionCode_readsLongVersionCodeOnApi28AndAbove() throws Exception {
    Context mockCtx = mock(Context.class);
    PackageManager mockPm = mock(PackageManager.class);
    PackageInfo packageInfo = new PackageInfo();
    long versionCode = (1L << 32) | 42L;
    packageInfo.setLongVersionCode(versionCode);
    when(mockCtx.getPackageManager()).thenReturn(mockPm);
    when(mockCtx.getPackageName()).thenReturn("com.example.app");
    when(mockPm.getPackageInfo("com.example.app", 0)).thenReturn(packageInfo);

    assertEquals(Long.valueOf(versionCode), FlutterLoader.getVersionCode(mockCtx));
  }

  @Test
  @Config(sdk = API_LEVELS.API_27)
  @SuppressWarnings("deprecation")
  public void getVersionCode_readsLegacyVersionCodeBelowApi28() throws Exception {
    Context mockCtx = mock(Context.class);
    PackageManager mockPm = mock(PackageManager.class);
    PackageInfo packageInfo = new PackageInfo();
    packageInfo.versionCode = 42;
    when(mockCtx.getPackageManager()).thenReturn(mockPm);
    when(mockCtx.getPackageName()).thenReturn("com.example.app");
    when(mockPm.getPackageInfo("com.example.app", 0)).thenReturn(packageInfo);

    assertEquals(Long.valueOf(42L), FlutterLoader.getVersionCode(mockCtx));
  }

  @Test
  public void addDefaultAotSharedLibraryNameArgs_doesNotDuplicateUnchangedNativeLibraryDir() {
    FlutterLoader flutterLoader =
        createInitializedLoader("/data/app/same/lib/arm", null, new String[] {"armeabi-v7a"});
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.nativeLibraryDir = "/data/app/same/lib/arm";
    freshInfo.sourceDir = "/data/app/same/base.apk";
    List<String> shellArgs = new ArrayList<>();

    flutterLoader.addDefaultAotSharedLibraryNameArgs(
        freshInfo, /* allowFreshFallbacks= */ true, shellArgs);

    assertEquals(
        Arrays.asList(
            "--aot-shared-library-name=libapp.so",
            "--aot-shared-library-name=/data/app/same/lib/arm/libapp.so",
            "--aot-shared-library-name=/data/app/same/base.apk!/lib/armeabi-v7a/libapp.so"),
        shellArgs);
  }

  @Test
  public void addDefaultAotSharedLibraryNameArgs_skipsFallbacksForNonPlainLibraryNames() {
    for (String nonPlainName :
        new String[] {"../escape/libapp.so", "/custom/libapp.so", "dir/libapp.so", ".", "..", ""}) {
      FlutterLoader flutterLoader =
          createInitializedLoader(
              "/data/app/old/lib/arm64", nonPlainName, new String[] {"arm64-v8a"});
      ApplicationInfo freshInfo = new ApplicationInfo();
      freshInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
      freshInfo.splitSourceDirs = new String[] {"/data/app/new/split.apk"};
      freshInfo.sourceDir = "/data/app/new/base.apk";
      List<String> shellArgs = new ArrayList<>();

      flutterLoader.addDefaultAotSharedLibraryNameArgs(
          freshInfo, /* allowFreshFallbacks= */ true, shellArgs);

      assertEquals(
          "Unexpected args for " + nonPlainName,
          Arrays.asList(
              "--aot-shared-library-name=" + nonPlainName,
              "--aot-shared-library-name=/data/app/old/lib/arm64/" + nonPlainName),
          shellArgs);
    }
  }

  @Test
  public void addDefaultAotSharedLibraryNameArgs_usesCustomPlainNameAndOmitsNullCachedDir() {
    FlutterLoader flutterLoader =
        createInitializedLoader(null, "libcustom.so", new String[] {"arm64-v8a"});
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    freshInfo.sourceDir = "/data/app/new/base.apk";
    List<String> shellArgs = new ArrayList<>();
    shellArgs.add("--aot-shared-library-name=/override/liboverride.so");

    flutterLoader.addDefaultAotSharedLibraryNameArgs(
        freshInfo, /* allowFreshFallbacks= */ true, shellArgs);

    assertEquals(
        Arrays.asList(
            "--aot-shared-library-name=/override/liboverride.so",
            "--aot-shared-library-name=libcustom.so",
            "--aot-shared-library-name=/data/app/new/lib/arm64/libcustom.so",
            "--aot-shared-library-name=/data/app/new/base.apk!/lib/arm64-v8a/libcustom.so"),
        shellArgs);
  }

  @Test
  public void addDefaultAotSharedLibraryNameArgs_ignoresNullAndEmptyPathsAndAbis() {
    FlutterLoader flutterLoader =
        createInitializedLoader(
            "/data/app/old/lib/arm64", null, new String[] {null, "", "arm64-v8a"});
    ApplicationInfo freshInfo = new ApplicationInfo();
    freshInfo.nativeLibraryDir = "";
    freshInfo.splitSourceDirs = new String[] {null, "", "/data/app/new/split.apk"};
    freshInfo.sourceDir = "";
    List<String> shellArgs = new ArrayList<>();

    flutterLoader.addDefaultAotSharedLibraryNameArgs(
        freshInfo, /* allowFreshFallbacks= */ true, shellArgs);

    assertEquals(
        Arrays.asList(
            "--aot-shared-library-name=libapp.so",
            "--aot-shared-library-name=/data/app/old/lib/arm64/libapp.so",
            "--aot-shared-library-name=/data/app/new/split.apk!/lib/arm64-v8a/libapp.so"),
        shellArgs);

    ApplicationInfo emptyInfo = new ApplicationInfo();
    List<String> emptyArgs = new ArrayList<>();
    flutterLoader.addDefaultAotSharedLibraryNameArgs(
        emptyInfo, /* allowFreshFallbacks= */ true, emptyArgs);
    assertEquals(
        Arrays.asList(
            "--aot-shared-library-name=libapp.so",
            "--aot-shared-library-name=/data/app/old/lib/arm64/libapp.so"),
        emptyArgs);

    assertNotNull(new FlutterLoader().getDeviceAbisForProcessBitness());
  }

  @Test
  @SuppressWarnings("deprecation")
  public void refreshAotSharedLibraryPaths_updatesNativeWithFreshPathsAfterSplitInstall()
      throws Exception {
    Context spyCtx = spy(ctx);
    PackageManager mockPm = mock(PackageManager.class);
    doReturn(spyCtx).when(spyCtx).getApplicationContext();
    doReturn(mockPm).when(spyCtx).getPackageManager();
    doReturn(ctx.getPackageName()).when(spyCtx).getPackageName();

    ApplicationInfo oldInfo = new ApplicationInfo(ctx.getApplicationInfo());
    oldInfo.nativeLibraryDir = "/data/app/old/lib/arm64";
    oldInfo.splitSourceDirs = new String[] {"/data/app/old/split_config.arm64_v8a.apk"};
    oldInfo.sourceDir = "/data/app/old/base.apk";
    ApplicationInfo newInfo = new ApplicationInfo(ctx.getApplicationInfo());
    newInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    newInfo.splitSourceDirs =
        new String[] {
          "/data/app/new/split_config.en.apk", "/data/app/new/split_config.arm64_v8a.apk"
        };
    newInfo.sourceDir = "/data/app/new/base.apk";

    AtomicReference<ApplicationInfo> currentAppInfo = new AtomicReference<>(oldInfo);
    when(mockPm.getApplicationInfo(eq(ctx.getPackageName()), eq(PackageManager.GET_META_DATA)))
        .thenAnswer(invocation -> currentAppInfo.get());
    when(mockPm.getApplicationInfo(
            eq(ctx.getPackageName()), any(PackageManager.ApplicationInfoFlags.class)))
        .thenAnswer(invocation -> currentAppInfo.get());

    FlutterJNI mockJni = mock(FlutterJNI.class);
    when(mockJni.updateApplicationLibraryPaths(any())).thenReturn(true);
    FlutterLoader loader = spy(new FlutterLoader(mockJni));
    doReturn(true).when(loader).isAotMode();
    doReturn(new String[] {"arm64-v8a"}).when(loader).getDeviceAbisForProcessBitness();

    loader.startInitialization(spyCtx, new FlutterLoader.Settings());
    loader.ensureInitializationComplete(spyCtx, null);
    shadowMainLooper().idle();

    assertEquals(
        Arrays.asList(
            "libapp.so",
            "/data/app/old/lib/arm64/libapp.so",
            "/data/app/old/split_config.arm64_v8a.apk!/lib/arm64-v8a/libapp.so",
            "/data/app/old/base.apk!/lib/arm64-v8a/libapp.so"),
        loader.getAotSharedLibraryPaths());

    // Unchanged ApplicationInfo skips JNI update and returns empty.
    assertEquals(Collections.emptyList(), loader.refreshAotSharedLibraryPaths(spyCtx));
    verify(mockJni, never()).updateApplicationLibraryPaths(any());

    // Simulate a --dont-kill split install moving the package to a new directory.
    currentAppInfo.set(newInfo);
    List<String> expectedRefreshed =
        Arrays.asList(
            "/data/app/new/lib/arm64/libapp.so",
            "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libapp.so",
            "/data/app/new/base.apk!/lib/arm64-v8a/libapp.so",
            "/data/app/new/split_config.en.apk!/lib/arm64-v8a/libapp.so");

    List<String> refreshed = loader.refreshAotSharedLibraryPaths(spyCtx);
    assertEquals(expectedRefreshed, refreshed);
    assertEquals(expectedRefreshed, loader.getAotSharedLibraryPaths());

    ArgumentCaptor<String[]> updatedPathsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockJni, times(1)).updateApplicationLibraryPaths(updatedPathsCaptor.capture());
    assertEquals(expectedRefreshed, Arrays.asList(updatedPathsCaptor.getValue()));

    // A second refresh with the same new paths does not call JNI again.
    assertEquals(Collections.emptyList(), loader.refreshAotSharedLibraryPaths(spyCtx));
    verify(mockJni, times(1)).updateApplicationLibraryPaths(any());
  }

  @Test
  @SuppressWarnings("deprecation")
  public void refreshAotSharedLibraryPaths_skipsWhenNotAotNonPlainNativeRejectedOrPmFails()
      throws Exception {
    Context spyCtx = spy(ctx);
    PackageManager mockPm = mock(PackageManager.class);
    doReturn(spyCtx).when(spyCtx).getApplicationContext();
    doReturn(mockPm).when(spyCtx).getPackageManager();
    doReturn(ctx.getPackageName()).when(spyCtx).getPackageName();

    ApplicationInfo oldInfo = new ApplicationInfo(ctx.getApplicationInfo());
    oldInfo.nativeLibraryDir = "/data/app/old/lib/arm64";
    oldInfo.sourceDir = "/data/app/old/base.apk";
    ApplicationInfo newInfo = new ApplicationInfo(ctx.getApplicationInfo());
    newInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    newInfo.sourceDir = "/data/app/new/base.apk";

    // Uninitialized loader returns empty without touching PackageManager.
    FlutterJNI uninitJni = mock(FlutterJNI.class);
    FlutterLoader uninitLoader = new FlutterLoader(uninitJni);
    assertEquals(Collections.emptyList(), uninitLoader.refreshAotSharedLibraryPaths(spyCtx));

    // Non-AOT (debug/JIT) mode returns empty without calling JNI.
    when(mockPm.getApplicationInfo(eq(ctx.getPackageName()), eq(PackageManager.GET_META_DATA)))
        .thenReturn(oldInfo);
    FlutterJNI jitJni = mock(FlutterJNI.class);
    FlutterLoader jitLoader = spy(new FlutterLoader(jitJni));
    doReturn(false).when(jitLoader).isAotMode();
    jitLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    jitLoader.ensureInitializationComplete(spyCtx, null);
    shadowMainLooper().idle();
    assertEquals(Collections.emptyList(), jitLoader.getAotSharedLibraryPaths());
    assertEquals(Collections.emptyList(), jitLoader.refreshAotSharedLibraryPaths(spyCtx));
    verify(jitJni, never()).updateApplicationLibraryPaths(any());

    // Non-plain AOT library name skips fresh fallback paths.
    ApplicationInfo nonPlainInfo = new ApplicationInfo(oldInfo);
    Bundle nonPlainMeta = new Bundle();
    nonPlainMeta.putString(FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME.metadataKey, "dir/libapp.so");
    nonPlainInfo.metaData = nonPlainMeta;
    when(mockPm.getApplicationInfo(eq(ctx.getPackageName()), eq(PackageManager.GET_META_DATA)))
        .thenReturn(nonPlainInfo);
    FlutterJNI nonPlainJni = mock(FlutterJNI.class);
    FlutterLoader nonPlainLoader = spy(new FlutterLoader(nonPlainJni));
    doReturn(true).when(nonPlainLoader).isAotMode();
    nonPlainLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    nonPlainLoader.ensureInitializationComplete(spyCtx, null);
    shadowMainLooper().idle();
    assertEquals(Collections.emptyList(), nonPlainLoader.refreshAotSharedLibraryPaths(spyCtx));
    verify(nonPlainJni, never()).updateApplicationLibraryPaths(any());

    // Native returning false (e.g. Dart VM already running) returns empty and preserves old paths.
    when(mockPm.getApplicationInfo(eq(ctx.getPackageName()), eq(PackageManager.GET_META_DATA)))
        .thenReturn(oldInfo);
    when(mockPm.getApplicationInfo(
            eq(ctx.getPackageName()), any(PackageManager.ApplicationInfoFlags.class)))
        .thenReturn(newInfo);
    FlutterJNI vmRunningJni = mock(FlutterJNI.class);
    when(vmRunningJni.updateApplicationLibraryPaths(any())).thenReturn(false);
    FlutterLoader vmRunningLoader = spy(new FlutterLoader(vmRunningJni));
    doReturn(true).when(vmRunningLoader).isAotMode();
    doReturn(new String[] {"arm64-v8a"}).when(vmRunningLoader).getDeviceAbisForProcessBitness();
    vmRunningLoader.startInitialization(spyCtx, new FlutterLoader.Settings());
    vmRunningLoader.ensureInitializationComplete(spyCtx, null);
    shadowMainLooper().idle();
    List<String> pathsBefore = vmRunningLoader.getAotSharedLibraryPaths();
    assertEquals(Collections.emptyList(), vmRunningLoader.refreshAotSharedLibraryPaths(spyCtx));
    assertEquals(pathsBefore, vmRunningLoader.getAotSharedLibraryPaths());

    // PackageManager throwing NameNotFoundException fails closed.
    when(mockPm.getApplicationInfo(
            eq(ctx.getPackageName()), any(PackageManager.ApplicationInfoFlags.class)))
        .thenThrow(new PackageManager.NameNotFoundException("gone"));
    assertEquals(Collections.emptyList(), vmRunningLoader.refreshAotSharedLibraryPaths(spyCtx));
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  @SuppressWarnings("deprecation")
  public void refreshAotSharedLibraryPaths_gatesOnVersionCodeBelowApi33() throws Exception {
    Context spyCtx = spy(ctx);
    PackageManager mockPm = mock(PackageManager.class);
    doReturn(spyCtx).when(spyCtx).getApplicationContext();
    doReturn(mockPm).when(spyCtx).getPackageManager();
    doReturn(ctx.getPackageName()).when(spyCtx).getPackageName();

    ApplicationInfo oldInfo = new ApplicationInfo(ctx.getApplicationInfo());
    oldInfo.nativeLibraryDir = "/data/app/old/lib/arm64";
    oldInfo.sourceDir = "/data/app/old/base.apk";
    ApplicationInfo newInfo = new ApplicationInfo(ctx.getApplicationInfo());
    newInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    newInfo.splitSourceDirs = new String[] {"/data/app/new/split_config.arm64_v8a.apk"};
    newInfo.sourceDir = "/data/app/new/base.apk";

    when(mockPm.getApplicationInfo(ctx.getPackageName(), PackageManager.GET_META_DATA))
        .thenReturn(oldInfo);
    when(mockPm.getApplicationInfo(ctx.getPackageName(), 0)).thenReturn(newInfo);

    AtomicReference<Long> currentVersion = new AtomicReference<>(1000L);
    when(mockPm.getPackageInfo(ctx.getPackageName(), 0))
        .thenAnswer(
            invocation -> {
              Long version = currentVersion.get();
              if (version == null) {
                throw new PackageManager.NameNotFoundException("unreadable");
              }
              PackageInfo info = new PackageInfo();
              info.setLongVersionCode(version);
              return info;
            });

    FlutterJNI mockJni = mock(FlutterJNI.class);
    when(mockJni.updateApplicationLibraryPaths(any())).thenReturn(true);
    FlutterLoader loader = spy(new FlutterLoader(mockJni));
    doReturn(true).when(loader).isAotMode();
    doReturn(new String[] {"arm64-v8a"}).when(loader).getDeviceAbisForProcessBitness();
    loader.startInitialization(spyCtx, new FlutterLoader.Settings());
    loader.ensureInitializationComplete(spyCtx, null);
    shadowMainLooper().idle();

    // Cross-version update fails closed on API 24-32.
    currentVersion.set(1001L);
    assertEquals(Collections.emptyList(), loader.refreshAotSharedLibraryPaths(spyCtx));
    verify(mockJni, never()).updateApplicationLibraryPaths(any());

    // Unreadable version code also fails closed on API 24-32.
    currentVersion.set(null);
    assertEquals(Collections.emptyList(), loader.refreshAotSharedLibraryPaths(spyCtx));
    verify(mockJni, never()).updateApplicationLibraryPaths(any());

    // Matching version code (same-version split install) allows refresh.
    currentVersion.set(1000L);
    List<String> refreshed = loader.refreshAotSharedLibraryPaths(spyCtx);
    assertEquals(
        Arrays.asList(
            "/data/app/new/lib/arm64/libapp.so",
            "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libapp.so",
            "/data/app/new/base.apk!/lib/arm64-v8a/libapp.so"),
        refreshed);
    verify(mockJni, times(1)).updateApplicationLibraryPaths(any());
  }

  @Test
  @SuppressWarnings("deprecation")
  public void flutterEngineGroup_refreshesStaleAotPathsAndRetriesAttachAfterSplitInstall()
      throws Exception {
    Context spyCtx = spy(ctx);
    PackageManager mockPm = mock(PackageManager.class);
    doReturn(spyCtx).when(spyCtx).getApplicationContext();
    doReturn(mockPm).when(spyCtx).getPackageManager();
    doReturn(ctx.getPackageName()).when(spyCtx).getPackageName();

    ApplicationInfo oldInfo = new ApplicationInfo(ctx.getApplicationInfo());
    oldInfo.nativeLibraryDir = "/data/app/old/lib/arm64";
    oldInfo.splitSourceDirs = new String[] {"/data/app/old/split_config.arm64_v8a.apk"};
    oldInfo.sourceDir = "/data/app/old/base.apk";
    ApplicationInfo newInfo = new ApplicationInfo(ctx.getApplicationInfo());
    newInfo.nativeLibraryDir = "/data/app/new/lib/arm64";
    newInfo.splitSourceDirs = new String[] {"/data/app/new/split_config.arm64_v8a.apk"};
    newInfo.sourceDir = "/data/app/new/base.apk";

    AtomicReference<ApplicationInfo> currentAppInfo = new AtomicReference<>(oldInfo);
    when(mockPm.getApplicationInfo(eq(ctx.getPackageName()), eq(PackageManager.GET_META_DATA)))
        .thenAnswer(invocation -> currentAppInfo.get());
    when(mockPm.getApplicationInfo(
            eq(ctx.getPackageName()), any(PackageManager.ApplicationInfoFlags.class)))
        .thenAnswer(invocation -> currentAppInfo.get());

    // Simulate native FlutterMain state: attach succeeds only after native paths include the new
    // directory produced by the --dont-kill split install.
    AtomicReference<List<String>> nativeAotPaths = new AtomicReference<>(new ArrayList<>());
    FlutterJNI loaderJni = spy(new FlutterJNI());
    doNothing().when(loaderJni).loadLibrary(any());
    doNothing().when(loaderJni).updateRefreshRate();
    doNothing().when(loaderJni).prefetchDefaultFontManager();
    doAnswer(
            invocation -> {
              String[] shellArgs = invocation.getArgument(1);
              List<String> initialPaths = new ArrayList<>();
              for (String arg : shellArgs) {
                if (arg.startsWith("--aot-shared-library-name=")) {
                  initialPaths.add(arg.substring("--aot-shared-library-name=".length()));
                }
              }
              nativeAotPaths.set(initialPaths);
              return null;
            })
        .when(loaderJni)
        .init(any(), any(), any(), any(), any(), anyLong(), anyInt());
    doAnswer(
            invocation -> {
              String[] updated = invocation.getArgument(0);
              nativeAotPaths.set(Arrays.asList(updated));
              return true;
            })
        .when(loaderJni)
        .updateApplicationLibraryPaths(any());

    FlutterJNI engineJni = spy(new FlutterJNI());
    doAnswer(
            invocation ->
                nativeAotPaths
                        .get()
                        .contains(
                            "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libapp.so")
                    ? 1234L
                    : 0L)
        .when(engineJni)
        .performNativeAttach(engineJni);
    doNothing().when(engineJni).dispatchPlatformMessage(any(), any(), anyInt(), anyInt());
    doNothing()
        .when(engineJni)
        .runBundleAndSnapshotFromLibrary(any(), any(), any(), any(), any(), anyLong());

    FlutterLoader realLoader = spy(new FlutterLoader(loaderJni));
    doReturn(true).when(realLoader).isAotMode();
    doReturn(new String[] {"arm64-v8a"}).when(realLoader).getDeviceAbisForProcessBitness();

    try {
      FlutterInjector.reset();
      FlutterInjector.setInstance(
          new FlutterInjector.Builder()
              .setFlutterLoader(realLoader)
              .setFlutterJNIFactory(
                  new FlutterJNI.Factory() {
                    @Override
                    public FlutterJNI provideFlutterJNI() {
                      return engineJni;
                    }
                  })
              .build());

      // 1. Host constructs FlutterEngineGroup early, freezing old paths in FlutterMain.
      FlutterEngineGroup engineGroup = new FlutterEngineGroup(spyCtx);
      shadowMainLooper().idle();
      assertTrue(realLoader.initialized());

      // 2. A --dont-kill split install moves APKs to /data/app/new/ before the first engine runs.
      currentAppInfo.set(newInfo);

      // 3. First createAndRunEngine fails initial attach (0 handle), refreshes AOT paths, and
      // succeeds on the single retry.
      FlutterEngine engine =
          engineGroup.createAndRunEngine(
              new FlutterEngineGroup.Options(spyCtx)
                  .setDartEntrypoint(mock(DartEntrypoint.class))
                  .setAutomaticallyRegisterPlugins(false));

      assertNotNull(engine);
      assertTrue(engineJni.isAttached());
      verify(engineJni, times(2)).attachToNative();
      verify(loaderJni, times(1)).updateApplicationLibraryPaths(any());
      assertEquals(
          Arrays.asList(
              "/data/app/new/lib/arm64/libapp.so",
              "/data/app/new/split_config.arm64_v8a.apk!/lib/arm64-v8a/libapp.so",
              "/data/app/new/base.apk!/lib/arm64-v8a/libapp.so"),
          nativeAotPaths.get());
    } finally {
      FlutterInjector.reset();
    }
  }

  private FlutterLoader createInitializedLoader(
      String cachedNativeLibDir, String aotLibraryName, String[] supportedAbis) {
    ApplicationInfo appInfo = ctx.getApplicationInfo();
    String originalNativeLibDir = appInfo.nativeLibraryDir;
    Bundle originalMetaData = appInfo.metaData;
    try {
      appInfo.nativeLibraryDir = cachedNativeLibDir;
      Bundle metadata = new Bundle();
      if (aotLibraryName != null) {
        metadata.putString(FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME.metadataKey, aotLibraryName);
      }
      appInfo.metaData = metadata;
      FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
      FlutterLoader flutterLoader = spy(new FlutterLoader(mockFlutterJNI));
      doReturn(supportedAbis).when(flutterLoader).getDeviceAbisForProcessBitness();
      flutterLoader.startInitialization(ctx, new FlutterLoader.Settings());
      flutterLoader.ensureInitializationComplete(ctx, null);
      shadowMainLooper().idle();
      return flutterLoader;
    } finally {
      appInfo.nativeLibraryDir = originalNativeLibDir;
      appInfo.metaData = originalMetaData;
    }
  }

  // Test that specified shell argument can be set via manifest metadata as expected.
  private void testFlagFromMetadata(
      String metadataKey,
      Object metadataValue,
      String expectedArg,
      boolean shouldBeSet,
      boolean isReleaseMode) {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    FlutterLoader flutterLoader = new FlutterLoader(mockFlutterJNI);
    Bundle metadata = new Bundle();

    // Place metadata key and value into the metadata bundle used to mock the manifest.
    if (metadataValue == null) {
      metadata.putString(metadataKey, null);
    } else if (metadataValue instanceof Boolean) {
      metadata.putBoolean(metadataKey, (Boolean) metadataValue);
    } else if (metadataValue instanceof Integer) {
      metadata.putInt(metadataKey, (Integer) metadataValue);
    } else if (metadataValue instanceof String) {
      metadata.putString(metadataKey, (String) metadataValue);
    } else {
      throw new IllegalArgumentException(
          "Unsupported metadataValue type: " + metadataValue.getClass());
    }

    ctx.getApplicationInfo().metaData = metadata;

    FlutterLoader.Settings settings = new FlutterLoader.Settings();
    assertFalse(flutterLoader.initialized());
    flutterLoader.startInitialization(ctx, settings);
    flutterLoader.ensureInitializationComplete(ctx, null, isReleaseMode);
    shadowMainLooper().idle();

    ArgumentCaptor<String[]> shellArgsCaptor = ArgumentCaptor.forClass(String[].class);
    verify(mockFlutterJNI, times(1))
        .init(
            eq(ctx),
            shellArgsCaptor.capture(),
            anyString(),
            anyString(),
            anyString(),
            anyLong(),
            anyInt());
    List<String> arguments = Arrays.asList(shellArgsCaptor.getValue());

    if (shouldBeSet) {
      assertTrue(
          "Expected argument '"
              + expectedArg
              + "' was not found in the arguments passed to FlutterJNI.init",
          arguments.contains(expectedArg));
    } else {
      assertFalse(
          "Unexpected argument '"
              + expectedArg
              + "' was found in the arguments passed to FlutterJNI.init",
          arguments.contains(expectedArg));
    }
  }
}
