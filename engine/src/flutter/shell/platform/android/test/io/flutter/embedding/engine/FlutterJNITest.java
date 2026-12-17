// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine;

import static io.flutter.Build.API_LEVELS;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.junit.Assert.assertSame;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.argThat;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.ArgumentMatchers.nullable;
import static org.mockito.Mockito.doNothing;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.annotation.TargetApi;
import android.content.Context;
import android.content.pm.PackageInfo;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.os.Build;
import android.os.LocaleList;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import com.getkeepsafe.relinker.ReLinker;
import com.getkeepsafe.relinker.ReLinkerInstance;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.embedding.engine.mutatorsstack.FlutterMutatorsStack;
import io.flutter.embedding.engine.renderer.FlutterUiDisplayListener;
import io.flutter.embedding.engine.renderer.FlutterUiResizeListener;
import io.flutter.embedding.engine.systemchannels.LocalizationChannel;
import io.flutter.plugin.localization.LocalizationPlugin;
import io.flutter.plugin.platform.PlatformViewsController;
import io.flutter.plugin.platform.PlatformViewsController2;
import java.io.File;
import java.io.IOException;
import java.nio.ByteBuffer;
import java.nio.charset.StandardCharsets;
import java.nio.file.Files;
import java.util.ArrayList;
import java.util.Collections;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.atomic.AtomicInteger;
import org.junit.After;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.robolectric.annotation.Config;
import org.robolectric.util.ReflectionHelpers;

@RunWith(AndroidJUnit4.class)
@TargetApi(API_LEVELS.API_24) // LocaleList and scriptCode are API 24+.
public class FlutterJNITest {
  @After
  public void tearDown() {
    ReflectionHelpers.setStaticField(FlutterJNI.class, "loadLibraryCalled", false);
  }

  @Test
  public void itAllowsFirstFrameListenersToRemoveThemselvesInline() {
    // --- Test Setup ---
    FlutterJNI flutterJNI = new FlutterJNI();

    AtomicInteger callbackInvocationCount = new AtomicInteger(0);
    FlutterUiDisplayListener callback =
        new FlutterUiDisplayListener() {
          @Override
          public void onFlutterUiDisplayed() {
            callbackInvocationCount.incrementAndGet();
            flutterJNI.removeIsDisplayingFlutterUiListener(this);
          }

          @Override
          public void onFlutterUiNoLongerDisplayed() {}
        };
    flutterJNI.addIsDisplayingFlutterUiListener(callback);

    // --- Execute Test ---
    flutterJNI.onFirstFrame();

    // --- Verify Results ---
    assertEquals(1, callbackInvocationCount.get());

    // --- Execute Test ---
    // The callback removed itself from the listener list. A second call doesn't call the callback.
    flutterJNI.onFirstFrame();

    // --- Verify Results ---
    assertEquals(1, callbackInvocationCount.get());
  }

  @Test
  public void computePlatformResolvedLocaleCallsLocalizationPluginProperly() {
    // --- Test Setup ---
    FlutterJNI flutterJNI = new FlutterJNI();

    Context context = mock(Context.class);
    Resources resources = mock(Resources.class);
    Configuration config = mock(Configuration.class);
    DartExecutor dartExecutor = mock(DartExecutor.class);
    LocaleList localeList =
        new LocaleList(
            new Locale.Builder().setLanguage("es").setRegion("MX").build(),
            new Locale.Builder().setLanguage("zh").setRegion("CN").build(),
            new Locale.Builder().setLanguage("en").setRegion("US").build());
    when(context.getResources()).thenReturn(resources);
    when(resources.getConfiguration()).thenReturn(config);
    when(config.getLocales()).thenReturn(localeList);

    flutterJNI.setLocalizationPlugin(
        new LocalizationPlugin(context, new LocalizationChannel(dartExecutor)));
    String[] supportedLocales =
        new String[] {
          "fr", "FR", "",
          "zh", "", "",
          "en", "CA", ""
        };
    String[] result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(3, result.length);
    assertEquals("zh", result[0]);
    assertEquals("", result[1]);
    assertEquals("", result[2]);

    supportedLocales =
        new String[] {
          "fr", "FR", "",
          "ar", "", "",
          "en", "CA", ""
        };
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(3, result.length);
    assertEquals("en", result[0]);
    assertEquals("CA", result[1]);
    assertEquals("", result[2]);

    supportedLocales =
        new String[] {
          "fr", "FR", "",
          "ar", "", "",
          "en", "US", ""
        };
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(3, result.length);
    assertEquals("en", result[0]);
    assertEquals("US", result[1]);
    assertEquals("", result[2]);

    supportedLocales =
        new String[] {
          "ar", "", "",
          "es", "MX", "",
          "en", "US", ""
        };
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(3, result.length);
    assertEquals("es", result[0]);
    assertEquals("MX", result[1]);
    assertEquals("", result[2]);

    // Empty supportedLocales.
    supportedLocales = new String[] {};
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    assertEquals(0, result.length);

    // Empty preferredLocales.
    supportedLocales =
        new String[] {
          "fr", "FR", "",
          "zh", "", "",
          "en", "CA", ""
        };
    localeList = new LocaleList();
    when(config.getLocales()).thenReturn(localeList);
    result = flutterJNI.computePlatformResolvedLocale(supportedLocales);
    // The first locale is default.
    assertEquals(3, result.length);
    assertEquals("fr", result[0]);
    assertEquals("FR", result[1]);
    assertEquals("", result[2]);
  }

  @Test
  public void setAccessibilityIfAttached() {
    // --- Test Setup ---
    FlutterJNITester flutterJNI = new FlutterJNITester(true);
    int expectedFlag = 100;

    flutterJNI.setAccessibilityFeatures(expectedFlag);
    assertEquals(expectedFlag, flutterJNI.flags);

    flutterJNI.setSemanticsEnabled(true);
    assertTrue(flutterJNI.semanticsEnabled);
  }

  @Test
  public void doesNotSetAccessibilityIfNotAttached() {
    // --- Test Setup ---
    FlutterJNITester flutterJNI = new FlutterJNITester(false);
    int flags = 100;

    flutterJNI.setAccessibilityFeatures(flags);
    assertEquals(0, flutterJNI.flags);

    flutterJNI.setSemanticsEnabled(true);
    assertFalse(flutterJNI.semanticsEnabled);
  }

  public void onDisplayPlatformView_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);
    FlutterMutatorsStack stack = new FlutterMutatorsStack();
    // --- Execute Test ---
    flutterJNI.onDisplayPlatformView(
        /*viewId=*/ 1,
        /*x=*/ 10,
        /*y=*/ 20,
        /*width=*/ 100,
        /*height=*/ 200,
        /*viewWidth=*/ 100,
        /*viewHeight=*/ 200,
        /*mutatorsStack=*/ stack);

    // --- Verify Results ---
    verify(platformViewsController, times(1))
        .onDisplayPlatformView(
            /*viewId=*/ 1,
            /*x=*/ 10,
            /*y=*/ 20,
            /*width=*/ 100,
            /*height=*/ 200,
            /*viewWidth=*/ 100,
            /*viewHeight=*/ 200,
            /*mutatorsStack=*/ stack);
  }

  @Test
  public void onDisplayOverlaySurface_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);

    // --- Execute Test ---
    flutterJNI.onDisplayOverlaySurface(
        /*id=*/ 1, /*x=*/ 10, /*y=*/ 20, /*width=*/ 100, /*height=*/ 200);

    // --- Verify Results ---
    verify(platformViewsController, times(1))
        .onDisplayOverlaySurface(/*id=*/ 1, /*x=*/ 10, /*y=*/ 20, /*width=*/ 100, /*height=*/ 200);
  }

  @Test
  public void onBeginFrame_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    // --- Test Setup ---
    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);

    // --- Execute Test ---
    flutterJNI.onBeginFrame();

    // --- Verify Results ---
    verify(platformViewsController, times(1)).onBeginFrame();
  }

  @Test
  public void onEndFrame_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    // --- Test Setup ---
    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);

    // --- Execute Test ---
    flutterJNI.onEndFrame();

    // --- Verify Results ---
    verify(platformViewsController, times(1)).onEndFrame();
  }

  @Test
  public void createOverlaySurface_callsPlatformViewsController() {
    PlatformViewsController platformViewsController = mock(PlatformViewsController.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController(platformViewsController);

    // --- Execute Test ---
    flutterJNI.createOverlaySurface();

    // --- Verify Results ---
    verify(platformViewsController, times(1)).createOverlaySurface();
  }

  @Test
  public void createOverlaySurface2_callsPlatformViewsController2WithDimensions() {
    PlatformViewsController2 platformViewsController2 = mock(PlatformViewsController2.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setPlatformViewsController2(platformViewsController2);

    // --- Execute Test ---
    flutterJNI.createOverlaySurface2(1080, 2400);

    // --- Verify Results ---
    verify(platformViewsController2, times(1)).createOverlaySurface(1080, 2400);
  }

  @Test
  public void setSemanticsTreeEnabled_callsAccessibilityDelegate() {
    FlutterJNI.AccessibilityDelegate accessibilityDelegate =
        mock(FlutterJNI.AccessibilityDelegate.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setAccessibilityDelegate(accessibilityDelegate);

    // --- Execute Test ---
    flutterJNI.setSemanticsTreeEnabled(true);

    // --- Verify Results ---
    verify(accessibilityDelegate, never()).resetSemantics();
  }

  @Test
  public void setSemanticsTreeEnabled_callsAccessibilityDelegateWhenFalse() {
    FlutterJNI.AccessibilityDelegate accessibilityDelegate =
        mock(FlutterJNI.AccessibilityDelegate.class);

    FlutterJNI flutterJNI = new FlutterJNI();
    flutterJNI.setAccessibilityDelegate(accessibilityDelegate);

    // --- Execute Test ---
    flutterJNI.setSemanticsTreeEnabled(false);

    // --- Verify Results ---
    verify(accessibilityDelegate, times(1)).resetSemantics();
  }

  @Test(expected = IllegalArgumentException.class)
  public void invokePlatformMessageResponseCallback_wantsDirectBuffer() {
    FlutterJNI flutterJNI = new FlutterJNI();
    ByteBuffer buffer = ByteBuffer.allocate(4);
    flutterJNI.invokePlatformMessageResponseCallback(0, buffer, buffer.position());
  }

  @Test
  public void setRefreshRateFPS_callsUpdateRefreshRate() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    // --- Execute Test ---
    flutterJNI.setRefreshRateFPS(120.0f);
    // --- Verify Results ---
    verify(flutterJNI, times(1)).updateRefreshRate();
  }

  @Test
  public void addAndRemoveFlutterUiResizeListener() {
    // Setup test.
    FlutterJNI flutterJNI = new FlutterJNI();
    FlutterUiResizeListener listener = mock(FlutterUiResizeListener.class);

    // Execute behavior under test.
    flutterJNI.addResizingFlutterUiListener(listener);
    flutterJNI.maybeResizeSurfaceView(100, 200);

    // Verify results.
    verify(listener, times(1)).resizeEngineView(100, 200);

    // Execute behavior under test.
    flutterJNI.removeResizingFlutterUiListener(listener);
    flutterJNI.maybeResizeSurfaceView(100, 200);

    // Verify results.
    verify(listener, times(1)).resizeEngineView(100, 200);
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_usesSystemLinkerFirstBelowApi37() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    doNothing().when(flutterJNI).loadFlutterLibraryWithSystemLinker();

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryWithSystemLinker();
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any(), nullable(String.class));
    verify(context, never()).getPackageManager();
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_fallsBackToVersionedReLinkerBelowApi37() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    PackageInfo packageInfo = new PackageInfo();
    packageInfo.setLongVersionCode(42L);
    packageInfo.lastUpdateTime = 1700000000000L;
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getPackageInfo(
            eq("com.example.app"), argThat(flags -> flags != null && flags.getValue() == 0L)))
        .thenReturn(packageInfo);
    doThrow(new UnsatisfiedLinkError("missing"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any(), nullable(String.class));

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryWithSystemLinker();
    verify(flutterJNI, times(1)).loadFlutterLibraryWithReLinker(context, "42-1700000000000");
  }

  @Test
  @Config(sdk = API_LEVELS.API_27)
  @SuppressWarnings("deprecation")
  public void loadLibrary_usesLegacyVersionCodeForReLinkerBelowApi28() throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    PackageInfo packageInfo = new PackageInfo();
    packageInfo.versionCode = 7;
    packageInfo.lastUpdateTime = 9000L;
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getPackageInfo("com.example.app", 0)).thenReturn(packageInfo);
    doThrow(new UnsatisfiedLinkError("missing"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any(), nullable(String.class));

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryWithReLinker(context, "7-9000");
  }

  @Test
  @Config(sdk = API_LEVELS.API_32)
  @SuppressWarnings("deprecation")
  public void loadLibrary_usesLongVersionCodeWithLegacyGetPackageInfoBetweenApi28And32()
      throws Exception {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    PackageInfo packageInfo = new PackageInfo();
    packageInfo.setLongVersionCode(1L << 33);
    packageInfo.lastUpdateTime = 1234L;
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getPackageInfo("com.example.app", 0)).thenReturn(packageInfo);
    doThrow(new UnsatisfiedLinkError("missing"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any(), nullable(String.class));

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryWithReLinker(context, (1L << 33) + "-1234");
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_passesNullVersionWhenPackageInfoUnavailable() throws Exception {
    assertNull(FlutterJNI.ReLinkerVersionHelper.getLibraryVersion(null));

    Context nullPmCtx = mock(Context.class);
    when(nullPmCtx.getPackageManager()).thenReturn(null);
    when(nullPmCtx.getPackageName()).thenReturn("com.example.app");
    assertNull(FlutterJNI.ReLinkerVersionHelper.getLibraryVersion(nullPmCtx));

    Context nullPkgCtx = mock(Context.class);
    when(nullPkgCtx.getPackageManager()).thenReturn(mock(PackageManager.class));
    when(nullPkgCtx.getPackageName()).thenReturn(null);
    assertNull(FlutterJNI.ReLinkerVersionHelper.getLibraryVersion(nullPkgCtx));

    Context emptyPkgCtx = mock(Context.class);
    when(emptyPkgCtx.getPackageManager()).thenReturn(mock(PackageManager.class));
    when(emptyPkgCtx.getPackageName()).thenReturn("");
    assertNull(FlutterJNI.ReLinkerVersionHelper.getLibraryVersion(emptyPkgCtx));

    Context nullInfoCtx = mock(Context.class);
    PackageManager nullInfoPm = mock(PackageManager.class);
    when(nullInfoCtx.getPackageManager()).thenReturn(nullInfoPm);
    when(nullInfoCtx.getPackageName()).thenReturn("com.example.app");
    when(nullInfoPm.getPackageInfo(
            eq("com.example.app"), argThat(flags -> flags != null && flags.getValue() == 0L)))
        .thenReturn(null);
    assertNull(FlutterJNI.ReLinkerVersionHelper.getLibraryVersion(nullInfoCtx));

    Context throwingCtx = mock(Context.class);
    when(throwingCtx.getPackageManager()).thenThrow(new RuntimeException("dead system"));
    assertNull(FlutterJNI.ReLinkerVersionHelper.getLibraryVersion(throwingCtx));

    Context runtimeErrCtx = mock(Context.class);
    PackageManager runtimeErrPm = mock(PackageManager.class);
    when(runtimeErrCtx.getPackageManager()).thenReturn(runtimeErrPm);
    when(runtimeErrCtx.getPackageName()).thenReturn("com.example.app");
    when(runtimeErrPm.getPackageInfo(
            eq("com.example.app"), argThat(flags -> flags != null && flags.getValue() == 0L)))
        .thenThrow(new RuntimeException("binder failure"));
    assertNull(FlutterJNI.ReLinkerVersionHelper.getLibraryVersion(runtimeErrCtx));

    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    PackageManager packageManager = mock(PackageManager.class);
    when(context.getPackageManager()).thenReturn(packageManager);
    when(context.getPackageName()).thenReturn("com.example.app");
    when(packageManager.getPackageInfo(
            eq("com.example.app"), argThat(flags -> flags != null && flags.getValue() == 0L)))
        .thenThrow(new PackageManager.NameNotFoundException("missing"));
    doThrow(new UnsatisfiedLinkError("missing"))
        .when(flutterJNI)
        .loadFlutterLibraryWithSystemLinker();
    doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any(), nullable(String.class));

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryWithReLinker(context, null);
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadFlutterLibraryWithReLinker_cleansUpOldVersionsAndForcesWhenNull()
      throws Exception {
    File appLibDir = Files.createTempDirectory("flutter_relinker_test").toFile();
    try {
      File legacyUnversioned = new File(appLibDir, "libflutter.so");
      File olderVersioned = new File(appLibDir, "libflutter.so.1-1000");
      File unrelatedSibling = new File(appLibDir, "libflutter_other.so");
      Files.write(legacyUnversioned.toPath(), "old".getBytes(StandardCharsets.UTF_8));
      Files.write(olderVersioned.toPath(), "v1".getBytes(StandardCharsets.UTF_8));
      Files.write(unrelatedSibling.toPath(), "keep".getBytes(StandardCharsets.UTF_8));

      Context context = mock(Context.class);
      when(context.getDir("lib", Context.MODE_PRIVATE)).thenReturn(appLibDir);

      List<String> loadedPaths = new ArrayList<>();
      AtomicInteger installCount = new AtomicInteger(0);
      ReLinker.LibraryLoader failingLoader =
          new ReLinker.LibraryLoader() {
            @Override
            public void loadLibrary(String libraryName) {
              throw new UnsatisfiedLinkError("stale");
            }

            @Override
            public void loadPath(String libraryPath) {
              loadedPaths.add(libraryPath);
            }

            @Override
            public String mapLibraryName(String libraryName) {
              return "lib" + libraryName + ".so";
            }

            @Override
            public String unmapLibraryName(String mappedLibraryName) {
              return mappedLibraryName.substring(3, mappedLibraryName.length() - 3);
            }

            @Override
            public String[] supportedAbis() {
              return new String[] {"arm64-v8a"};
            }
          };
      ReLinker.LibraryInstaller fakeInstaller =
          (ctx, abis, mappedLibraryName, destination, instance) -> {
            installCount.incrementAndGet();
            try {
              Files.write(destination.toPath(), "fresh".getBytes(StandardCharsets.UTF_8));
            } catch (IOException e) {
              throw new RuntimeException(e);
            }
          };

      FlutterJNI flutterJNI = new FlutterJNI();
      ReLinkerInstance reLinker = new ReLinkerInstance(failingLoader, fakeInstaller) {};
      flutterJNI.loadFlutterLibraryWithReLinker(reLinker, context, "2-2000");

      File currentVersioned = new File(appLibDir, "libflutter.so.2-2000");
      assertFalse(legacyUnversioned.exists());
      assertFalse(olderVersioned.exists());
      assertTrue(unrelatedSibling.exists());
      assertTrue(currentVersioned.exists());
      assertEquals(1, installCount.get());
      assertEquals(Collections.singletonList(currentVersioned.getAbsolutePath()), loadedPaths);

      // Re-running with the same version reuses the existing extracted file without re-extracting.
      ReLinkerInstance sameVersionReLinker = new ReLinkerInstance(failingLoader, fakeInstaller) {};
      flutterJNI.loadFlutterLibraryWithReLinker(sameVersionReLinker, context, "2-2000");
      assertEquals(1, installCount.get());

      // When version is null, force() re-extracts instead of reusing a stale unversioned file.
      Files.write(legacyUnversioned.toPath(), "stale".getBytes(StandardCharsets.UTF_8));
      ReLinkerInstance nullVersionReLinker = new ReLinkerInstance(failingLoader, fakeInstaller) {};
      flutterJNI.loadFlutterLibraryWithReLinker(nullVersionReLinker, context, null);
      assertEquals(2, installCount.get());
      assertEquals("fresh", Files.readString(legacyUnversioned.toPath()));
      assertFalse(currentVersioned.exists());
      assertTrue(unrelatedSibling.exists());
    } finally {
      File[] files = appLibDir.listFiles();
      if (files != null) {
        for (File file : files) {
          file.delete();
        }
      }
      appLibDir.delete();
    }
  }

  @Test
  public void loadLibrary_usesSystemLinkerOnApi37AndAbove() {
    // TODO(gmackall): Update when robolectric supports testing on API 37.
    // Robolectric 4.16 has no shadow for API 37 yet, so override SDK_INT directly rather than
    // relying on @Config(sdk = API_LEVELS.API_37).
    int originalSdkInt = Build.VERSION.SDK_INT;
    try {
      ReflectionHelpers.setStaticField(Build.VERSION.class, "SDK_INT", API_LEVELS.API_37);

      FlutterJNI flutterJNI = spy(new FlutterJNI());
      Context context = mock(Context.class);
      // Avoid actually loading the native library during the test.
      doNothing().when(flutterJNI).loadFlutterLibraryWithReLinker(any(), nullable(String.class));
      doNothing().when(flutterJNI).loadFlutterLibraryWithSystemLinker();

      flutterJNI.loadLibrary(context);

      verify(flutterJNI, times(1)).loadFlutterLibraryWithSystemLinker();
      verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any(), nullable(String.class));
    } finally {
      ReflectionHelpers.setStaticField(Build.VERSION.class, "SDK_INT", originalSdkInt);
    }
  }

  @Test
  @Config(sdk = API_LEVELS.API_37)
  public void loadLibrary_rethrowsWithoutReLinkerOnApi37AndAbove() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    UnsatisfiedLinkError expected = new UnsatisfiedLinkError("missing");
    doThrow(expected).when(flutterJNI).loadFlutterLibraryWithSystemLinker();

    UnsatisfiedLinkError actual =
        assertThrows(UnsatisfiedLinkError.class, () -> flutterJNI.loadLibrary(context));

    assertSame(expected, actual);
    verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any(), nullable(String.class));
    verify(context, never()).getPackageManager();
    assertFalse(ReflectionHelpers.getStaticField(FlutterJNI.class, "loadLibraryCalled"));
  }

  static class FlutterJNITester extends FlutterJNI {
    FlutterJNITester(boolean attached) {
      this.isAttached = attached;
    }

    final boolean isAttached;
    boolean semanticsEnabled = false;
    int flags = 0;

    @Override
    public boolean isAttached() {
      return isAttached;
    }

    @Override
    public void setSemanticsEnabledInNative(boolean enabled) {
      semanticsEnabled = enabled;
    }

    @Override
    public void setAccessibilityFeaturesInNative(int flags) {
      this.flags = flags;
    }
  }
}
