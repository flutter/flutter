// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.deferredcomponents;

import static junit.framework.TestCase.assertEquals;
import static junit.framework.TestCase.assertFalse;
import static junit.framework.TestCase.assertTrue;
import static org.mockito.Mockito.any;
import static org.mockito.Mockito.anyInt;
import static org.mockito.Mockito.doReturn;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.mockStatic;
import static org.mockito.Mockito.spy;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;
import static org.robolectric.Shadows.shadowOf;

import android.content.Context;
import android.content.pm.ApplicationInfo;
import android.content.pm.PackageManager;
import android.content.pm.PackageManager.NameNotFoundException;
import android.content.res.AssetManager;
import android.os.Bundle;
import android.os.Looper;
import androidx.annotation.NonNull;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import com.google.android.gms.tasks.Tasks;
import com.google.android.play.core.splitinstall.SplitInstallException;
import com.google.android.play.core.splitinstall.SplitInstallManager;
import com.google.android.play.core.splitinstall.SplitInstallManagerFactory;
import com.google.android.play.core.splitinstall.SplitInstallRequest;
import com.google.android.play.core.splitinstall.SplitInstallSessionState;
import com.google.android.play.core.splitinstall.SplitInstallStateUpdatedListener;
import com.google.android.play.core.splitinstall.model.SplitInstallErrorCode;
import com.google.android.play.core.splitinstall.model.SplitInstallSessionStatus;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.flags.FlutterEngineFlags;
import io.flutter.embedding.engine.systemchannels.DeferredComponentChannel;
import java.io.File;
import java.util.Collections;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.mockito.MockedStatic;

@RunWith(AndroidJUnit4.class)
public class PlayStoreDeferredComponentManagerTest {
  private class TestFlutterJNI extends FlutterJNI {
    public int loadDartDeferredLibraryCalled = 0;
    public int updateAssetManagerCalled = 0;
    public int deferredComponentInstallFailureCalled = 0;
    public int failedLoadingUnitId;
    public boolean failureIsTransient;
    public String[] searchPaths;
    public int loadingUnitId;
    public AssetManager assetManager;
    public String assetBundlePath;

    public TestFlutterJNI() {}

    @Override
    public void loadDartDeferredLibrary(int loadingUnitId, @NonNull String[] searchPaths) {
      loadDartDeferredLibraryCalled++;
      this.searchPaths = searchPaths;
      this.loadingUnitId = loadingUnitId;
    }

    @Override
    public void updateJavaAssetManager(
        @NonNull AssetManager assetManager, @NonNull String assetBundlePath) {
      updateAssetManagerCalled++;
      this.loadingUnitId = loadingUnitId;
      this.assetManager = assetManager;
      this.assetBundlePath = assetBundlePath;
    }

    @Override
    public void deferredComponentInstallFailure(
        int loadingUnitId, @NonNull String error, boolean isTransient) {
      deferredComponentInstallFailureCalled++;
      this.failedLoadingUnitId = loadingUnitId;
      this.failureIsTransient = isTransient;
    }
  }

  // Skips the download process to directly call the loadAssets and loadDartLibrary methods.
  private class TestPlayStoreDeferredComponentManager extends PlayStoreDeferredComponentManager {
    public TestPlayStoreDeferredComponentManager(Context context, FlutterJNI jni) {
      super(context, jni);
    }

    @Override
    public void installDeferredComponent(int loadingUnitId, String componentName) {
      // Override this to skip the online SplitInstallManager portion.
      loadAssets(loadingUnitId, componentName);
      loadDartLibrary(loadingUnitId, componentName);
    }
  }

  @SuppressWarnings("deprecation")
  // getApplicationInfo
  private Context createSpyContext(Bundle metadata) throws NameNotFoundException {
    Context spyContext = spy(ApplicationProvider.getApplicationContext());
    doReturn(spyContext).when(spyContext).createPackageContext(any(), anyInt());
    if (metadata == null) {
      metadata = new Bundle();
    }
    PackageManager packageManager = mock(PackageManager.class);
    ApplicationInfo applicationInfo = mock(ApplicationInfo.class);
    applicationInfo.metaData = metadata;
    applicationInfo.splitSourceDirs = new String[1];
    applicationInfo.splitSourceDirs[0] = "some.invalid.apk";
    when(packageManager.getApplicationInfo(any(String.class), any(int.class)))
        .thenReturn(applicationInfo);
    doReturn(packageManager).when(spyContext).getPackageManager();
    doReturn(applicationInfo).when(spyContext).getApplicationInfo();
    return spyContext;
  }

  // Creates a PlayStoreDeferredComponentManager backed by the given SplitInstallManager so tests
  // can
  // exercise the real installDeferredComponent path through SplitInstallManager.startInstall.
  private PlayStoreDeferredComponentManager createManagerWithSplitInstallManager(
      Context context, FlutterJNI jni, SplitInstallManager splitInstallManager) {
    try (MockedStatic<SplitInstallManagerFactory> factory =
        mockStatic(SplitInstallManagerFactory.class)) {
      factory
          .when(() -> SplitInstallManagerFactory.create(any(Context.class)))
          .thenReturn(splitInstallManager);
      return new PlayStoreDeferredComponentManager(context, jni);
    }
  }

  private SplitInstallStateUpdatedListener captureStateUpdatedListener(
      SplitInstallManager splitInstallManager) {
    ArgumentCaptor<SplitInstallStateUpdatedListener> listenerCaptor =
        ArgumentCaptor.forClass(SplitInstallStateUpdatedListener.class);
    verify(splitInstallManager).registerListener(listenerCaptor.capture());
    return listenerCaptor.getValue();
  }

  private static SplitInstallSessionState createSessionState(
      int sessionId, int status, int errorCode, String moduleName) {
    return SplitInstallSessionState.create(
        sessionId,
        status,
        errorCode,
        0,
        0,
        Collections.singletonList(moduleName),
        Collections.emptyList());
  }

  @Test
  public void installDeferredComponentStartsSplitInstall() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    SplitInstallManager splitInstallManager = mock(SplitInstallManager.class);
    when(splitInstallManager.startInstall(any(SplitInstallRequest.class)))
        .thenReturn(Tasks.forResult(42));
    PlayStoreDeferredComponentManager playStoreManager =
        createManagerWithSplitInstallManager(spyContext, jni, splitInstallManager);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    shadowOf(Looper.getMainLooper()).idle();

    ArgumentCaptor<SplitInstallRequest> requestCaptor =
        ArgumentCaptor.forClass(SplitInstallRequest.class);
    verify(splitInstallManager).startInstall(requestCaptor.capture());
    assertEquals(
        Collections.singletonList("TestModuleName"), requestCaptor.getValue().getModuleNames());
    assertEquals(
        "Requested", playStoreManager.getDeferredComponentInstallState(123, "TestModuleName"));
    assertEquals(0, jni.deferredComponentInstallFailureCalled);
  }

  @Test
  public void installDeferredComponentResolvesComponentNameFromLoadingUnitMapping()
      throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Bundle bundle = new Bundle();
    bundle.putString(PlayStoreDeferredComponentManager.MAPPING_KEY, "123:TestModuleName");
    Context spyContext = createSpyContext(bundle);
    SplitInstallManager splitInstallManager = mock(SplitInstallManager.class);
    when(splitInstallManager.startInstall(any(SplitInstallRequest.class)))
        .thenReturn(Tasks.forResult(42));
    PlayStoreDeferredComponentManager playStoreManager =
        createManagerWithSplitInstallManager(spyContext, jni, splitInstallManager);

    playStoreManager.installDeferredComponent(123, null);
    shadowOf(Looper.getMainLooper()).idle();

    ArgumentCaptor<SplitInstallRequest> requestCaptor =
        ArgumentCaptor.forClass(SplitInstallRequest.class);
    verify(splitInstallManager).startInstall(requestCaptor.capture());
    assertEquals(
        Collections.singletonList("TestModuleName"), requestCaptor.getValue().getModuleNames());
    assertEquals("Requested", playStoreManager.getDeferredComponentInstallState(123, null));
  }

  @Test
  public void installDeferredComponentReportsTransientFailureOnNetworkError()
      throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    SplitInstallManager splitInstallManager = mock(SplitInstallManager.class);
    when(splitInstallManager.startInstall(any(SplitInstallRequest.class)))
        .thenReturn(
            Tasks.forException(new SplitInstallException(SplitInstallErrorCode.NETWORK_ERROR)));
    PlayStoreDeferredComponentManager playStoreManager =
        createManagerWithSplitInstallManager(spyContext, jni, splitInstallManager);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    shadowOf(Looper.getMainLooper()).idle();

    assertEquals(1, jni.deferredComponentInstallFailureCalled);
    assertEquals(123, jni.failedLoadingUnitId);
    assertTrue(jni.failureIsTransient);
    assertEquals(
        "unknown", playStoreManager.getDeferredComponentInstallState(123, "TestModuleName"));
  }

  @Test
  public void installDeferredComponentReportsNonTransientFailureOnModuleUnavailable()
      throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    SplitInstallManager splitInstallManager = mock(SplitInstallManager.class);
    when(splitInstallManager.startInstall(any(SplitInstallRequest.class)))
        .thenReturn(
            Tasks.forException(
                new SplitInstallException(SplitInstallErrorCode.MODULE_UNAVAILABLE)));
    PlayStoreDeferredComponentManager playStoreManager =
        createManagerWithSplitInstallManager(spyContext, jni, splitInstallManager);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    shadowOf(Looper.getMainLooper()).idle();

    assertEquals(1, jni.deferredComponentInstallFailureCalled);
    assertEquals(123, jni.failedLoadingUnitId);
    assertFalse(jni.failureIsTransient);
  }

  @Test
  public void installedSessionStateLoadsComponent() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    doReturn(null).when(spyContext).getAssets();
    String soTestFilename = "libapp.so-123.part.so";
    String soTestPath = "test/path/" + soTestFilename;
    doReturn(new File(soTestPath)).when(spyContext).getFilesDir();
    SplitInstallManager splitInstallManager = mock(SplitInstallManager.class);
    when(splitInstallManager.startInstall(any(SplitInstallRequest.class)))
        .thenReturn(Tasks.forResult(42));
    PlayStoreDeferredComponentManager playStoreManager =
        createManagerWithSplitInstallManager(spyContext, jni, splitInstallManager);
    SplitInstallStateUpdatedListener listener = captureStateUpdatedListener(splitInstallManager);
    DeferredComponentChannel channel = mock(DeferredComponentChannel.class);
    playStoreManager.setDeferredComponentChannel(channel);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    shadowOf(Looper.getMainLooper()).idle();
    listener.onStateUpdate(
        createSessionState(
            42,
            SplitInstallSessionStatus.INSTALLED,
            SplitInstallErrorCode.NO_ERROR,
            "TestModuleName"));

    assertEquals(1, jni.updateAssetManagerCalled);
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);
    assertEquals(123, jni.loadingUnitId);
    assertEquals(soTestFilename, jni.searchPaths[0]);
    verify(channel).completeInstallSuccess("TestModuleName");
    assertEquals(
        "installed", playStoreManager.getDeferredComponentInstallState(123, "TestModuleName"));
  }

  @Test
  public void failedSessionStateReportsFailure() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    SplitInstallManager splitInstallManager = mock(SplitInstallManager.class);
    when(splitInstallManager.startInstall(any(SplitInstallRequest.class)))
        .thenReturn(Tasks.forResult(42));
    PlayStoreDeferredComponentManager playStoreManager =
        createManagerWithSplitInstallManager(spyContext, jni, splitInstallManager);
    SplitInstallStateUpdatedListener listener = captureStateUpdatedListener(splitInstallManager);
    DeferredComponentChannel channel = mock(DeferredComponentChannel.class);
    playStoreManager.setDeferredComponentChannel(channel);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    shadowOf(Looper.getMainLooper()).idle();
    listener.onStateUpdate(
        createSessionState(
            42,
            SplitInstallSessionStatus.FAILED,
            SplitInstallErrorCode.INSUFFICIENT_STORAGE,
            "TestModuleName"));

    assertEquals(1, jni.deferredComponentInstallFailureCalled);
    assertEquals(123, jni.failedLoadingUnitId);
    assertTrue(jni.failureIsTransient);
    assertEquals(0, jni.loadDartDeferredLibraryCalled);
    verify(channel)
        .completeInstallError("TestModuleName", "Android Deferred Component failed to install.");
    assertEquals(
        "failed", playStoreManager.getDeferredComponentInstallState(123, "TestModuleName"));
  }

  @Test
  public void downloadCallsJNIFunctions() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    doReturn(null).when(spyContext).getAssets();
    String soTestFilename = "libapp.so-123.part.so";
    String soTestPath = "test/path/" + soTestFilename;
    doReturn(new File(soTestPath)).when(spyContext).getFilesDir();
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);
    assertEquals(0, jni.loadingUnitId);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(1, jni.updateAssetManagerCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    assertEquals(soTestFilename, jni.searchPaths[0]);
    assertTrue(jni.searchPaths[1].endsWith(soTestPath));
    assertEquals(2, jni.searchPaths.length);
    assertEquals(123, jni.loadingUnitId);
    assertEquals("flutter_assets", jni.assetBundlePath);
  }

  @Test
  public void downloadCallsJNIFunctionsWithFilenameFromManifest() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();

    Bundle bundle = new Bundle();
    bundle.putString(FlutterEngineFlags.AOT_SHARED_LIBRARY_NAME.metadataKey, "custom_name.so");
    bundle.putString(FlutterEngineFlags.FLUTTER_ASSETS_DIR.metadataKey, "custom_assets");

    Context spyContext = createSpyContext(bundle);
    doReturn(null).when(spyContext).getAssets();

    String soTestFilename = "custom_name.so-123.part.so";
    String soTestPath = "test/path/" + soTestFilename;
    doReturn(new File(soTestPath)).when(spyContext).getFilesDir();
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);
    assertEquals(0, jni.loadingUnitId);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(1, jni.updateAssetManagerCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    assertEquals(soTestFilename, jni.searchPaths[0]);
    assertTrue(jni.searchPaths[1].endsWith(soTestPath));
    assertEquals(2, jni.searchPaths.length);
    assertEquals(123, jni.loadingUnitId);
    assertEquals("custom_assets", jni.assetBundlePath);
  }

  @Test
  public void downloadCallsJNIFunctionsWithSharedLibraryNameFromManifest()
      throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();

    Bundle bundle = new Bundle();
    bundle.putString(PlayStoreDeferredComponentManager.MAPPING_KEY, "123:module:custom_name.so");
    bundle.putString(FlutterEngineFlags.FLUTTER_ASSETS_DIR.metadataKey, "custom_assets");

    Context spyContext = createSpyContext(bundle);
    doReturn(null).when(spyContext).getAssets();

    String soTestFilename = "custom_name.so";
    String soTestPath = "test/path/" + soTestFilename;
    doReturn(new File(soTestPath)).when(spyContext).getFilesDir();
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);
    assertEquals(0, jni.loadingUnitId);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(1, jni.updateAssetManagerCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    assertEquals(soTestFilename, jni.searchPaths[0]);
    assertTrue(jni.searchPaths[1].endsWith(soTestPath));
    assertEquals(2, jni.searchPaths.length);
    assertEquals(123, jni.loadingUnitId);
    assertEquals("custom_assets", jni.assetBundlePath);
  }

  @Test
  public void manifestMappingHandlesBaseModuleEmptyString() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();

    Bundle bundle = new Bundle();
    bundle.putString(
        PlayStoreDeferredComponentManager.MAPPING_KEY, "123:module:custom_name.so,3:,4:");
    bundle.putString(FlutterEngineFlags.FLUTTER_ASSETS_DIR.metadataKey, "custom_assets");

    Context spyContext = createSpyContext(bundle);
    doReturn(null).when(spyContext).getAssets();

    String soTestFilename = "libapp.so-3.part.so";
    String soTestPath = "test/path/" + soTestFilename;
    doReturn(new File(soTestPath)).when(spyContext).getFilesDir();
    PlayStoreDeferredComponentManager playStoreManager =
        new PlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);
    assertEquals(0, jni.loadingUnitId);

    playStoreManager.installDeferredComponent(3, null);
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(0, jni.updateAssetManagerCalled); // no assets to load for base
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    assertEquals(soTestFilename, jni.searchPaths[0]);
    assertTrue(jni.searchPaths[1].endsWith(soTestPath));
    assertEquals(2, jni.searchPaths.length);
    assertEquals(3, jni.loadingUnitId);
  }

  @Test
  public void searchPathsAddsApks() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    doReturn(null).when(spyContext).getAssets();
    String apkTestPath = "test/path/TestModuleName_armeabi_v7a.apk";
    doReturn(new File(apkTestPath)).when(spyContext).getFilesDir();
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);

    assertEquals(0, jni.loadingUnitId);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(1, jni.updateAssetManagerCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    assertEquals("libapp.so-123.part.so", jni.searchPaths[0]);
    assertTrue(jni.searchPaths[1].endsWith(apkTestPath + "!lib/armeabi-v7a/libapp.so-123.part.so"));
    assertEquals(2, jni.searchPaths.length);
    assertEquals(123, jni.loadingUnitId);
  }

  @Test
  public void searchPathsPrioritizeSignedApksOverInternalStorageSo() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    doReturn(null).when(spyContext).getAssets();

    // A standalone, unbundled .so file sitting directly in the app-writable internal storage dir
    // (getFilesDir()).
    String soTestPath = "test/path/libapp.so-123.part.so";
    doReturn(new File(soTestPath)).when(spyContext).getFilesDir();

    // A signed split APK installed by the OS, referenced via splitSourceDirs.
    String apkTestPath = "test/path/TestModuleName_armeabi_v7a.apk";
    spyContext.getApplicationInfo().splitSourceDirs = new String[] {apkTestPath};

    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    // Search paths are ordered most-preferred first (the native loader tries them in order and
    // stops at the first that loads). The OS-installed signed APK must be ordered before the
    // app-writable getFilesDir() .so, so it is attempted first.
    assertEquals(3, jni.searchPaths.length);
    assertEquals("libapp.so-123.part.so", jni.searchPaths[0]);
    assertTrue(jni.searchPaths[1].endsWith(apkTestPath + "!lib/armeabi-v7a/libapp.so-123.part.so"));
    assertTrue(jni.searchPaths[2].endsWith(soTestPath));
    assertEquals(123, jni.loadingUnitId);
  }

  @Test
  public void searchPathsSearchesSplitConfig() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    doReturn(null).when(spyContext).getAssets();
    String apkTestPath = "test/path/split_config.armeabi_v7a.apk";
    doReturn(new File(apkTestPath)).when(spyContext).getFilesDir();
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);

    assertEquals(0, jni.loadingUnitId);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(1, jni.updateAssetManagerCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    assertEquals("libapp.so-123.part.so", jni.searchPaths[0]);
    assertTrue(jni.searchPaths[1].endsWith(apkTestPath + "!lib/armeabi-v7a/libapp.so-123.part.so"));
    assertEquals(2, jni.searchPaths.length);
    assertEquals(123, jni.loadingUnitId);
  }

  @Test
  public void invalidSearchPathsAreIgnored() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    doReturn(null).when(spyContext).getAssets();
    String apkTestPath = "test/path/invalidpath.apk";
    doReturn(new File(apkTestPath)).when(spyContext).getFilesDir();
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);

    assertEquals(0, jni.loadingUnitId);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(1, jni.updateAssetManagerCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    assertEquals("libapp.so-123.part.so", jni.searchPaths[0]);
    assertEquals(1, jni.searchPaths.length);
    assertEquals(123, jni.loadingUnitId);
  }

  @Test
  public void assetManagerUpdateInvoked() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    doReturn(null).when(spyContext).getAssets();
    AssetManager assetManager = spyContext.getAssets();
    String apkTestPath = "blah doesn't matter here";
    doReturn(new File(apkTestPath)).when(spyContext).getFilesDir();
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    jni.setDeferredComponentManager(playStoreManager);

    assertEquals(0, jni.loadingUnitId);

    playStoreManager.installDeferredComponent(123, "TestModuleName");
    assertEquals(1, jni.loadDartDeferredLibraryCalled);
    assertEquals(1, jni.updateAssetManagerCalled);
    assertEquals(0, jni.deferredComponentInstallFailureCalled);

    assertEquals(jni.assetManager, assetManager);
  }

  @Test
  public void stateGetterReturnsUnknowByDefault() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Context spyContext = createSpyContext(null);
    doReturn(null).when(spyContext).getAssets();
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
    assertEquals("unknown", playStoreManager.getDeferredComponentInstallState(-1, "invalidName"));
  }

  @Test
  public void loadingUnitMappingFindsMatch() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Bundle bundle = new Bundle();
    bundle.putString(PlayStoreDeferredComponentManager.MAPPING_KEY, "2:module1,5:module2");
    Context spyContext = createSpyContext(bundle);
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);

    assertTrue(playStoreManager.uninstallDeferredComponent(5, null));
    assertTrue(playStoreManager.uninstallDeferredComponent(2, null));
    assertFalse(playStoreManager.uninstallDeferredComponent(3, null));
  }

  @Test
  public void assetOnlyMappingParses() throws NameNotFoundException {
    TestFlutterJNI jni = new TestFlutterJNI();
    Bundle bundle = new Bundle();
    bundle.putString(PlayStoreDeferredComponentManager.MAPPING_KEY, "");
    Context spyContext = createSpyContext(bundle);
    TestPlayStoreDeferredComponentManager playStoreManager =
        new TestPlayStoreDeferredComponentManager(spyContext, jni);
  }
}
