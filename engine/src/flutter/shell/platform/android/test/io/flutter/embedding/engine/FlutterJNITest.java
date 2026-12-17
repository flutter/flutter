// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine;

import static io.flutter.Build.API_LEVELS;
import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertThrows;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.anyFloat;
import static org.mockito.Mockito.doNothing;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.doThrow;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.never;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.times;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.annotation.TargetApi;
import android.content.Context;
import android.content.res.Configuration;
import android.content.res.Resources;
import android.os.Build;
import android.os.LocaleList;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import com.getkeepsafe.relinker.MissingLibraryException;
import com.getkeepsafe.relinker.ReLinker;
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
import java.util.Locale;
import java.util.concurrent.atomic.AtomicInteger;
import java.util.concurrent.atomic.AtomicReference;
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
  public void loadLibrary_usesReLinkerBelowApi37() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    Context context = mock(Context.class);
    // Avoid actually loading the native library during the test.
    doReturn(false).when(flutterJNI).loadFlutterLibraryWithReLinker(any());
    doNothing().when(flutterJNI).loadFlutterLibraryWithSystemLinker();

    flutterJNI.loadLibrary(context);

    verify(flutterJNI, times(1)).loadFlutterLibraryWithReLinker(context);
    verify(flutterJNI, never()).loadFlutterLibraryWithSystemLinker();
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
      doReturn(false).when(flutterJNI).loadFlutterLibraryWithReLinker(any());
      doNothing().when(flutterJNI).loadFlutterLibraryWithSystemLinker();

      flutterJNI.loadLibrary(context);

      verify(flutterJNI, times(1)).loadFlutterLibraryWithSystemLinker();
      verify(flutterJNI, never()).loadFlutterLibraryWithReLinker(any());
    } finally {
      ReflectionHelpers.setStaticField(Build.VERSION.class, "SDK_INT", originalSdkInt);
    }
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadFlutterLibraryWithReLinker_usesCodeCacheDirInsteadOfAppLib() {
    Context context = ApplicationProvider.getApplicationContext();
    File expectedCodeCacheLibDir =
        new File(context.getCodeCacheDir(), FlutterJNI.CodeCacheReLinker.WORKAROUND_LIB_DIR_NAME);
    File legacyAppLibDir = new File(context.getDataDir(), "app_lib");
    assertFalse(
        "Expected code_cache/flutter_lib to be absent initially", expectedCodeCacheLibDir.exists());
    assertFalse("Expected app_lib to be absent initially", legacyAppLibDir.exists());

    FlutterJNI flutterJNI = new FlutterJNI();
    assertThrows(
        MissingLibraryException.class, () -> flutterJNI.loadFlutterLibraryWithReLinker(context));

    assertTrue(
        "Expected ReLinker to create workaround dir under code_cache: " + expectedCodeCacheLibDir,
        expectedCodeCacheLibDir.isDirectory());
    assertFalse(
        "Expected ReLinker not to create legacy app_lib dir: " + legacyAppLibDir,
        legacyAppLibDir.exists());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void codeCacheReLinker_returnsAndCreatesSubdirectoryUnderCodeCacheDir() {
    Context context = ApplicationProvider.getApplicationContext();
    File expectedDir =
        new File(context.getCodeCacheDir(), FlutterJNI.CodeCacheReLinker.WORKAROUND_LIB_DIR_NAME);
    File legacyAppLibDir = new File(context.getDataDir(), "app_lib");
    assertFalse("Expected code_cache/flutter_lib to be absent initially", expectedDir.exists());

    FlutterJNI.CodeCacheReLinker reLinker = new FlutterJNI.CodeCacheReLinker();
    File actualDir = reLinker.getWorkaroundLibDir(context);

    assertEquals(expectedDir, actualDir);
    assertFalse(
        "Expected usedLegacyWorkaroundDir to remain false when code_cache succeeds",
        reLinker.usedLegacyWorkaroundDir());
    assertTrue(
        "Expected getWorkaroundLibDir to create workaround directory: " + actualDir,
        actualDir.isDirectory());
    assertFalse(
        "Expected getWorkaroundLibDir not to create legacy app_lib directory: " + legacyAppLibDir,
        legacyAppLibDir.exists());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void codeCacheReLinker_fallsBackToAppLibWhenCodeCacheDirIsNull() {
    Context context = ApplicationProvider.getApplicationContext();
    Context spyContext = spy(context);
    doReturn(null).when(spyContext).getCodeCacheDir();

    FlutterJNI.CodeCacheReLinker reLinker = new FlutterJNI.CodeCacheReLinker();
    File actualDir = reLinker.getWorkaroundLibDir(spyContext);

    assertEquals(new File(context.getDataDir(), "app_lib"), actualDir);
    assertTrue(
        "Expected usedLegacyWorkaroundDir to be true after null code_cache fallback",
        reLinker.usedLegacyWorkaroundDir());
    assertTrue(
        "Expected fallback app_lib directory to exist: " + actualDir, actualDir.isDirectory());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void codeCacheReLinker_fallsBackToAppLibWhenSubdirectoryCannotBeCreated()
      throws IOException {
    Context context = ApplicationProvider.getApplicationContext();
    File blockingFile =
        new File(context.getCodeCacheDir(), FlutterJNI.CodeCacheReLinker.WORKAROUND_LIB_DIR_NAME);
    assertTrue("Failed to create blocking file at " + blockingFile, blockingFile.createNewFile());

    FlutterJNI.CodeCacheReLinker reLinker = new FlutterJNI.CodeCacheReLinker();
    File actualDir = reLinker.getWorkaroundLibDir(context);

    assertEquals(new File(context.getDataDir(), "app_lib"), actualDir);
    assertTrue(
        "Expected usedLegacyWorkaroundDir to be true after mkdirs fallback",
        reLinker.usedLegacyWorkaroundDir());
    assertTrue(
        "Expected fallback app_lib directory to exist: " + actualDir, actualDir.isDirectory());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_platformLinkerSucceedsBelowApi37_deletesOnlyLegacyFlutterFiles()
      throws IOException {
    Context context = ApplicationProvider.getApplicationContext();
    LegacyAppLibFixture fixture = createLegacyAppLibFixture(context);

    AtomicReference<String> loadedPath = new AtomicReference<>();
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(
            new FlutterJNI.CodeCacheReLinker(
                createFakeLibraryLoader(/* failPlatformLoad= */ false, loadedPath),
                createFakeLibraryInstaller()))
        .when(flutterJNI)
        .createCodeCacheReLinker();

    flutterJNI.loadLibrary(context);

    assertEquals(null, loadedPath.get());
    fixture.assertOnlyFlutterFilesDeleted();
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_codeCacheExtractionBelowApi37_loadsFromCodeCacheAndDeletesLegacyAppLib()
      throws IOException {
    Context context = ApplicationProvider.getApplicationContext();
    LegacyAppLibFixture fixture = createLegacyAppLibFixture(context);
    File expectedCodeCacheLib =
        new File(
            new File(
                context.getCodeCacheDir(), FlutterJNI.CodeCacheReLinker.WORKAROUND_LIB_DIR_NAME),
            "libflutter.so");

    AtomicReference<String> loadedPath = new AtomicReference<>();
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(
            new FlutterJNI.CodeCacheReLinker(
                createFakeLibraryLoader(/* failPlatformLoad= */ true, loadedPath),
                createFakeLibraryInstaller()))
        .when(flutterJNI)
        .createCodeCacheReLinker();

    flutterJNI.loadLibrary(context);

    assertEquals(expectedCodeCacheLib.getAbsolutePath(), loadedPath.get());
    assertTrue(
        "Expected extracted library in code_cache to be preserved: " + expectedCodeCacheLib,
        expectedCodeCacheLib.isFile());
    fixture.assertOnlyFlutterFilesDeleted();
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_fallbackToAppLibWhenCodeCacheDirIsNull_preservesExtractedLibrary() {
    Context context = ApplicationProvider.getApplicationContext();
    Context spyContext = spy(context);
    doReturn(null).when(spyContext).getCodeCacheDir();
    File expectedAppLibFile = new File(new File(context.getDataDir(), "app_lib"), "libflutter.so");

    AtomicReference<String> loadedPath = new AtomicReference<>();
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(
            new FlutterJNI.CodeCacheReLinker(
                createFakeLibraryLoader(/* failPlatformLoad= */ true, loadedPath),
                createFakeLibraryInstaller()))
        .when(flutterJNI)
        .createCodeCacheReLinker();

    flutterJNI.loadLibrary(spyContext);

    assertEquals(expectedAppLibFile.getAbsolutePath(), loadedPath.get());
    assertTrue(
        "Expected fallback app_lib/libflutter.so to be preserved after load: " + expectedAppLibFile,
        expectedAppLibFile.isFile());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_fallbackToAppLibWhenCodeCacheSubdirBlocked_preservesExtractedLibrary()
      throws IOException {
    Context context = ApplicationProvider.getApplicationContext();
    File blockingFile =
        new File(context.getCodeCacheDir(), FlutterJNI.CodeCacheReLinker.WORKAROUND_LIB_DIR_NAME);
    assertTrue("Failed to create blocking file at " + blockingFile, blockingFile.createNewFile());
    File expectedAppLibFile = new File(new File(context.getDataDir(), "app_lib"), "libflutter.so");

    AtomicReference<String> loadedPath = new AtomicReference<>();
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(
            new FlutterJNI.CodeCacheReLinker(
                createFakeLibraryLoader(/* failPlatformLoad= */ true, loadedPath),
                createFakeLibraryInstaller()))
        .when(flutterJNI)
        .createCodeCacheReLinker();

    flutterJNI.loadLibrary(context);

    assertEquals(expectedAppLibFile.getAbsolutePath(), loadedPath.get());
    assertTrue(
        "Expected fallback app_lib/libflutter.so to be preserved after load: " + expectedAppLibFile,
        expectedAppLibFile.isFile());
  }

  @Test
  @Config(sdk = API_LEVELS.API_37)
  public void loadLibrary_systemLinkerOnApi37_deletesLegacyAppLibAndAllowsNullContext()
      throws IOException {
    Context context = ApplicationProvider.getApplicationContext();
    LegacyAppLibFixture fixture = createLegacyAppLibFixture(context);

    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doNothing().when(flutterJNI).loadFlutterLibraryWithSystemLinker();

    flutterJNI.loadLibrary(context);
    fixture.assertOnlyFlutterFilesDeleted();

    // Passing null on API 37+ must not throw during legacy cleanup.
    flutterJNI.loadLibrary(null);
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_failedLoadDoesNotDeleteLegacyAppLib() throws IOException {
    Context context = ApplicationProvider.getApplicationContext();
    LegacyAppLibFixture fixture = createLegacyAppLibFixture(context);

    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doThrow(new UnsatisfiedLinkError("Simulated load failure"))
        .when(flutterJNI)
        .loadFlutterLibraryWithReLinker(any());

    assertThrows(UnsatisfiedLinkError.class, () -> flutterJNI.loadLibrary(context));

    assertTrue(
        "Expected legacy app_lib/libflutter.so to be preserved when load fails",
        fixture.unversionedFlutterLib.isFile());
    assertTrue(
        "Expected legacy app_lib/libflutter.so.123 to be preserved when load fails",
        fixture.versionedFlutterLib.isFile());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_doesNotCreateAppLibDirWhenAbsent() {
    Context context = ApplicationProvider.getApplicationContext();
    File legacyAppLibDir = new File(context.getDataDir(), "app_lib");
    assertFalse("Expected app_lib to be absent initially", legacyAppLibDir.exists());

    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(false).when(flutterJNI).loadFlutterLibraryWithReLinker(any());

    flutterJNI.loadLibrary(context);

    assertFalse(
        "Expected legacy cleanup not to create app_lib when absent: " + legacyAppLibDir,
        legacyAppLibDir.exists());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_preservesAppLibWhenItIsARegularFile() throws IOException {
    Context context = ApplicationProvider.getApplicationContext();
    File appLibFile = new File(context.getDataDir(), "app_lib");
    assertTrue("Failed to create regular file at " + appLibFile, appLibFile.createNewFile());

    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(false).when(flutterJNI).loadFlutterLibraryWithReLinker(any());

    flutterJNI.loadLibrary(context);

    assertTrue(
        "Expected regular file at app_lib to be preserved: " + appLibFile, appLibFile.isFile());
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_handlesNullDataDirWithoutCrashing() {
    Context context = ApplicationProvider.getApplicationContext();
    Context spyContext = spy(context);
    doReturn(null).when(spyContext).getDataDir();

    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(false).when(flutterJNI).loadFlutterLibraryWithReLinker(any());

    flutterJNI.loadLibrary(spyContext);

    verify(spyContext, times(1)).getDataDir();
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_swallowsUnsupportedOperationExceptionFromGetDataDir() {
    assertGetDataDirExceptionSwallowed(new UnsupportedOperationException("MockContext"));
  }

  @Test
  @Config(sdk = API_LEVELS.API_36)
  public void loadLibrary_swallowsRuntimeAndSecurityExceptionsFromGetDataDir() {
    assertGetDataDirExceptionSwallowed(new RuntimeException("Storage unavailable"));
    assertGetDataDirExceptionSwallowed(new SecurityException("Access denied"));
  }

  private void assertGetDataDirExceptionSwallowed(RuntimeException exception) {
    Context context = ApplicationProvider.getApplicationContext();
    Context spyContext = spy(context);
    doThrow(exception).when(spyContext).getDataDir();

    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(false).when(flutterJNI).loadFlutterLibraryWithReLinker(any());

    flutterJNI.loadLibrary(spyContext);

    verify(spyContext, times(1)).getDataDir();
  }

  private static ReLinker.LibraryLoader createFakeLibraryLoader(
      boolean failPlatformLoad, AtomicReference<String> loadedPath) {
    return new ReLinker.LibraryLoader() {
      @Override
      public void loadLibrary(String libraryName) {
        if (failPlatformLoad) {
          throw new UnsatisfiedLinkError("Simulated platform linker failure for " + libraryName);
        }
      }

      @Override
      public void loadPath(String libraryPath) {
        loadedPath.set(libraryPath);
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
  }

  private static ReLinker.LibraryInstaller createFakeLibraryInstaller() {
    return (ctx, abis, mappedLibraryName, destination, instance) -> {
      // Mirrors ApkLibraryInstaller, which calls createNewFile() without calling mkdirs().
      File parentDir = destination.getParentFile();
      assertTrue(
          "Expected parent workaround directory to exist before extraction: " + parentDir,
          parentDir != null && parentDir.isDirectory());
      try {
        assertTrue(
            "Expected createNewFile() to succeed at " + destination, destination.createNewFile());
      } catch (IOException e) {
        throw new AssertionError("Failed to create extracted library at " + destination, e);
      }
    };
  }

  private static LegacyAppLibFixture createLegacyAppLibFixture(Context context) throws IOException {
    File legacyLibDir = new File(context.getDataDir(), "app_lib");
    assertTrue("Failed to create test app_lib directory: " + legacyLibDir, legacyLibDir.mkdirs());
    LegacyAppLibFixture fixture = new LegacyAppLibFixture(legacyLibDir);
    assertTrue(fixture.unversionedFlutterLib.createNewFile());
    assertTrue(fixture.versionedFlutterLib.createNewFile());
    assertTrue(fixture.unrelatedLib.createNewFile());
    assertTrue(fixture.similarPrefixLib.createNewFile());
    assertTrue(fixture.matchingPrefixDir.mkdir());
    return fixture;
  }

  private static final class LegacyAppLibFixture {
    final File unversionedFlutterLib;
    final File versionedFlutterLib;
    final File unrelatedLib;
    final File similarPrefixLib;
    final File matchingPrefixDir;

    LegacyAppLibFixture(File legacyLibDir) {
      this.unversionedFlutterLib = new File(legacyLibDir, "libflutter.so");
      this.versionedFlutterLib = new File(legacyLibDir, "libflutter.so.123");
      this.unrelatedLib = new File(legacyLibDir, "libother.so");
      this.similarPrefixLib = new File(legacyLibDir, "libflutter_plugin.so");
      this.matchingPrefixDir = new File(legacyLibDir, "libflutter.so.dir");
    }

    void assertOnlyFlutterFilesDeleted() {
      assertFalse(
          "Expected legacy app_lib/libflutter.so to be deleted: " + unversionedFlutterLib,
          unversionedFlutterLib.exists());
      assertFalse(
          "Expected legacy app_lib/libflutter.so.123 to be deleted: " + versionedFlutterLib,
          versionedFlutterLib.exists());
      assertTrue(
          "Expected unrelated app_lib/libother.so to be preserved: " + unrelatedLib,
          unrelatedLib.exists());
      assertTrue(
          "Expected app_lib/libflutter_plugin.so to be preserved: " + similarPrefixLib,
          similarPrefixLib.exists());
      assertTrue(
          "Expected subdirectory app_lib/libflutter.so.dir to be preserved: " + matchingPrefixDir,
          matchingPrefixDir.isDirectory());
    }
  }

  /**
   * Creates a spied {@link FlutterJNI} whose native linker and refresh-rate calls are stubbed so
   * cross-package tests can exercise {@link FlutterJNI#loadLibrary(Context)} safely.
   */
  public static FlutterJNI createSpyWithStubbedLinker() {
    FlutterJNI flutterJNI = spy(new FlutterJNI());
    doReturn(false).when(flutterJNI).loadFlutterLibraryWithReLinker(any());
    doNothing().when(flutterJNI).loadFlutterLibraryWithSystemLinker();
    doNothing().when(flutterJNI).updateRefreshRate();
    doNothing().when(flutterJNI).setRefreshRateFPS(anyFloat());
    doNothing().when(flutterJNI).prefetchDefaultFontManager();
    return flutterJNI;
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
