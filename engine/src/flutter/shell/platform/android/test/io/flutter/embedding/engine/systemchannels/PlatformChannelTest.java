// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.systemchannels;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertTrue;
import static org.mockito.ArgumentMatchers.refEq;
import static org.mockito.Mockito.doNothing;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.app.Activity;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.ContentProvider;
import android.content.ContentValues;
import android.content.Context;
import android.content.res.AssetFileDescriptor;
import android.database.Cursor;
import android.net.Uri;
import android.os.Bundle;
import android.os.ParcelFileDescriptor;
import androidx.test.core.app.ApplicationProvider;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import io.flutter.plugin.platform.PlatformPlugin;
import java.io.File;
import java.io.FileOutputStream;
import java.io.IOException;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;
import org.robolectric.Robolectric;

@RunWith(AndroidJUnit4.class)
public class PlatformChannelTest {
  @Test
  public void platformChannel_hasStringsMessage() {
    MethodChannel rawChannel = mock(MethodChannel.class);
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJNI, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel fakePlatformChannel = new PlatformChannel(dartExecutor);
    PlatformChannel.PlatformMessageHandler mockMessageHandler =
        mock(PlatformChannel.PlatformMessageHandler.class);
    fakePlatformChannel.setPlatformMessageHandler(mockMessageHandler);
    Boolean returnValue = true;
    when(mockMessageHandler.clipboardHasStrings()).thenReturn(returnValue);
    MethodCall methodCall = new MethodCall("Clipboard.hasStrings", null);
    MethodChannel.Result mockResult = mock(MethodChannel.Result.class);
    fakePlatformChannel.parsingMethodCallHandler.onMethodCall(methodCall, mockResult);

    JSONObject expected = new JSONObject();
    try {
      expected.put("value", returnValue);
    } catch (JSONException e) {
    }
    verify(mockResult).success(refEq(expected));
  }

  @Test
  public void platformChannel_shareInvokeMessage() {
    MethodChannel rawChannel = mock(MethodChannel.class);
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJNI, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel fakePlatformChannel = new PlatformChannel(dartExecutor);
    PlatformChannel.PlatformMessageHandler mockMessageHandler =
        mock(PlatformChannel.PlatformMessageHandler.class);
    fakePlatformChannel.setPlatformMessageHandler(mockMessageHandler);

    ArgumentCaptor<String> valueCapture = ArgumentCaptor.forClass(String.class);
    doNothing().when(mockMessageHandler).share(valueCapture.capture());

    final String expectedContent = "Flutter";
    MethodCall methodCall = new MethodCall("Share.invoke", expectedContent);
    MethodChannel.Result mockResult = mock(MethodChannel.Result.class);
    fakePlatformChannel.parsingMethodCallHandler.onMethodCall(methodCall, mockResult);

    assertEquals(expectedContent, valueCapture.getValue());
    verify(mockResult).success(null);
  }

  @Test
  public void platformChannel_replaysFrameworkHandlesBackForNewHandler() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJNI, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel fakePlatformChannel = new PlatformChannel(dartExecutor);
    PlatformChannel.PlatformMessageHandler firstMessageHandler =
        mock(PlatformChannel.PlatformMessageHandler.class);
    fakePlatformChannel.setPlatformMessageHandler(firstMessageHandler);

    MethodCall methodCall = new MethodCall("SystemNavigator.setFrameworkHandlesBack", true);
    MethodChannel.Result mockResult = mock(MethodChannel.Result.class);
    fakePlatformChannel.parsingMethodCallHandler.onMethodCall(methodCall, mockResult);
    fakePlatformChannel.setPlatformMessageHandler(null);

    PlatformChannel.PlatformMessageHandler replacementMessageHandler =
        mock(PlatformChannel.PlatformMessageHandler.class);
    fakePlatformChannel.setPlatformMessageHandler(replacementMessageHandler);

    verify(mockResult).success(null);
    verify(replacementMessageHandler).setFrameworkHandlesBack(true);
  }

  @Test
  public void platformChannel_remembersFrameworkHandlesBackWithoutHandler() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJNI, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel fakePlatformChannel = new PlatformChannel(dartExecutor);

    MethodCall methodCall = new MethodCall("SystemNavigator.setFrameworkHandlesBack", true);
    MethodChannel.Result mockResult = mock(MethodChannel.Result.class);
    fakePlatformChannel.parsingMethodCallHandler.onMethodCall(methodCall, mockResult);

    PlatformChannel.PlatformMessageHandler messageHandler =
        mock(PlatformChannel.PlatformMessageHandler.class);
    fakePlatformChannel.setPlatformMessageHandler(messageHandler);

    verify(mockResult).success(null);
    verify(messageHandler).setFrameworkHandlesBack(true);
  }

  @Test
  public void clipboardGetData_withBinaryFormat_returnsBytesResponse() throws JSONException {
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJni, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel fakePlatformChannel = new PlatformChannel(dartExecutor);
    PlatformChannel.PlatformMessageHandler mockMessageHandler =
        mock(PlatformChannel.PlatformMessageHandler.class);
    fakePlatformChannel.setPlatformMessageHandler(mockMessageHandler);

    byte[] pngBytes = new byte[] {(byte) 137, 80, 78, 71};
    when(mockMessageHandler.getClipboardBytes("image/png")).thenReturn(pngBytes);

    MethodCall methodCall = new MethodCall("Clipboard.getData", "image/png");
    MethodChannel.Result mockResult = mock(MethodChannel.Result.class);
    fakePlatformChannel.parsingMethodCallHandler.onMethodCall(methodCall, mockResult);

    ArgumentCaptor<Object> resultCaptor = ArgumentCaptor.forClass(Object.class);
    verify(mockResult).success(resultCaptor.capture());
    JSONObject response = (JSONObject) resultCaptor.getValue();
    assertEquals("image/png", response.getString("format"));
    JSONArray dataArray = response.getJSONArray("data");
    assertEquals(4, dataArray.length());
    assertEquals(137, dataArray.getInt(0));
    assertEquals(80, dataArray.getInt(1));
    assertEquals(78, dataArray.getInt(2));
    assertEquals(71, dataArray.getInt(3));
  }

  @Test
  public void clipboardSetData_withBinaryFormat_delegatesBytesToMessageHandler()
      throws JSONException {
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJni, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel fakePlatformChannel = new PlatformChannel(dartExecutor);
    PlatformChannel.PlatformMessageHandler mockMessageHandler =
        mock(PlatformChannel.PlatformMessageHandler.class);
    fakePlatformChannel.setPlatformMessageHandler(mockMessageHandler);

    JSONObject args = new JSONObject();
    JSONArray dataArray = new JSONArray();
    dataArray.put(137);
    dataArray.put(80);
    dataArray.put(78);
    dataArray.put(71);
    args.put("data", dataArray);
    args.put("format", "image/png");

    MethodCall methodCall = new MethodCall("Clipboard.setData", args);
    MethodChannel.Result mockResult = mock(MethodChannel.Result.class);
    fakePlatformChannel.parsingMethodCallHandler.onMethodCall(methodCall, mockResult);

    verify(mockMessageHandler)
        .setClipboardBytes("image/png", new byte[] {(byte) 137, 80, 78, 71}, null);
    verify(mockResult).success(null);
  }

  @Test
  public void clipboardSetData_withNullOrOmittedText_doesNotThrowJsonException()
      throws JSONException {
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJni, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel fakePlatformChannel = new PlatformChannel(dartExecutor);
    PlatformChannel.PlatformMessageHandler mockMessageHandler =
        mock(PlatformChannel.PlatformMessageHandler.class);
    fakePlatformChannel.setPlatformMessageHandler(mockMessageHandler);

    JSONObject nullTextArgs = new JSONObject();
    nullTextArgs.put("text", JSONObject.NULL);
    MethodChannel.Result nullTextResult = mock(MethodChannel.Result.class);
    fakePlatformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.setData", nullTextArgs), nullTextResult);
    verify(mockMessageHandler).setClipboardData("");
    verify(nullTextResult).success(null);

    JSONObject omittedTextArgs = new JSONObject();
    omittedTextArgs.put("format", "image/png");
    MethodChannel.Result omittedTextResult = mock(MethodChannel.Result.class);
    fakePlatformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.setData", omittedTextArgs), omittedTextResult);
    verify(omittedTextResult).success(null);
  }

  @Test
  public void platformChannel_endToEndWithPlatformPlugin_preservesBinaryAndTextTogether()
      throws JSONException {
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJni, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel platformChannel = new PlatformChannel(dartExecutor);

    Activity activity = Robolectric.buildActivity(Activity.class).setup().get();
    PlatformPlugin platformPlugin = new PlatformPlugin(activity, platformChannel);

    JSONObject setArgs = new JSONObject();
    JSONArray dataArray = new JSONArray();
    dataArray.put(137);
    dataArray.put(80);
    dataArray.put(78);
    dataArray.put(71);
    setArgs.put("data", dataArray);
    setArgs.put("format", "image/png");
    setArgs.put("text", "Fallback image caption");
    MethodChannel.Result setResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.setData", setArgs), setResult);
    verify(setResult).success(null);

    // Both image/png and text/plain should be available without clobbering each other.
    MethodChannel.Result hasImageResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.hasStrings", "image/png"), hasImageResult);
    ArgumentCaptor<Object> hasImageCaptor = ArgumentCaptor.forClass(Object.class);
    verify(hasImageResult).success(hasImageCaptor.capture());
    assertTrue(((JSONObject) hasImageCaptor.getValue()).getBoolean("value"));

    MethodChannel.Result hasTextResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.hasStrings", "text/plain"), hasTextResult);
    ArgumentCaptor<Object> hasTextCaptor = ArgumentCaptor.forClass(Object.class);
    verify(hasTextResult).success(hasTextCaptor.capture());
    assertTrue(((JSONObject) hasTextCaptor.getValue()).getBoolean("value"));

    MethodChannel.Result getImageResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.getData", "image/png"), getImageResult);
    ArgumentCaptor<Object> getImageCaptor = ArgumentCaptor.forClass(Object.class);
    verify(getImageResult).success(getImageCaptor.capture());
    JSONObject imageResponse = (JSONObject) getImageCaptor.getValue();
    assertEquals("image/png", imageResponse.getString("format"));
    assertEquals(4, imageResponse.getJSONArray("data").length());

    MethodChannel.Result getTextResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.getData", "text/plain"), getTextResult);
    ArgumentCaptor<Object> getTextCaptor = ArgumentCaptor.forClass(Object.class);
    verify(getTextResult).success(getTextCaptor.capture());
    JSONObject textResponse = (JSONObject) getTextCaptor.getValue();
    assertEquals("Fallback image caption", textResponse.getString("text"));

    platformPlugin.destroy();
  }

  @Test
  public void platformChannel_endToEndWithPlatformPluginClipboardBytesRoundTrip()
      throws JSONException {
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJni, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel platformChannel = new PlatformChannel(dartExecutor);

    Activity activity = Robolectric.buildActivity(Activity.class).setup().get();
    PlatformPlugin platformPlugin = new PlatformPlugin(activity, platformChannel);

    // 1. Set PNG bytes via PlatformChannel
    JSONObject setArgs = new JSONObject();
    JSONArray dataArray = new JSONArray();
    dataArray.put(137);
    dataArray.put(80);
    dataArray.put(78);
    dataArray.put(71);
    setArgs.put("data", dataArray);
    setArgs.put("format", "image/png");
    MethodChannel.Result setResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.setData", setArgs), setResult);
    verify(setResult).success(null);

    // 2. Check Clipboard.hasStrings with format = "image/png"
    MethodChannel.Result hasResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.hasStrings", "image/png"), hasResult);
    ArgumentCaptor<Object> hasCaptor = ArgumentCaptor.forClass(Object.class);
    verify(hasResult).success(hasCaptor.capture());
    assertTrue(((JSONObject) hasCaptor.getValue()).getBoolean("value"));

    // 3. Get PNG bytes via PlatformChannel
    MethodChannel.Result getResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.getData", "image/png"), getResult);
    ArgumentCaptor<Object> getCaptor = ArgumentCaptor.forClass(Object.class);
    verify(getResult).success(getCaptor.capture());
    JSONObject getResponse = (JSONObject) getCaptor.getValue();
    assertEquals("image/png", getResponse.getString("format"));
    JSONArray returnedArray = getResponse.getJSONArray("data");
    assertEquals(4, returnedArray.length());
    assertEquals(137, returnedArray.getInt(0));
    assertEquals(80, returnedArray.getInt(1));
    assertEquals(78, returnedArray.getInt(2));
    assertEquals(71, returnedArray.getInt(3));

    platformPlugin.destroy();
  }

  @Test
  public void platformChannel_endToEndWithPlatformPlugin_retrievesDataFromContentUri()
      throws Exception {
    Robolectric.buildContentProvider(PngContentProvider.class).create("io.flutter.test.provider");
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJni, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel platformChannel = new PlatformChannel(dartExecutor);

    Activity activity = Robolectric.buildActivity(Activity.class).setup().get();
    ClipboardManager clipboardManager =
        (ClipboardManager) activity.getSystemService(Context.CLIPBOARD_SERVICE);
    PlatformPlugin platformPlugin = new PlatformPlugin(activity, platformChannel);

    Uri contentUri = Uri.parse("content://io.flutter.test.provider/image.png");
    ClipData clip =
        new ClipData("image", new String[] {"image/png"}, new ClipData.Item(contentUri));
    clipboardManager.setPrimaryClip(clip);

    MethodChannel.Result getResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.getData", "image/png"), getResult);
    ArgumentCaptor<Object> getCaptor = ArgumentCaptor.forClass(Object.class);
    verify(getResult).success(getCaptor.capture());
    JSONObject getResponse = (JSONObject) getCaptor.getValue();
    assertEquals("image/png", getResponse.getString("format"));
    assertEquals(4, getResponse.getJSONArray("data").length());

    platformPlugin.destroy();
  }

  @Test
  public void platformChannel_endToEndWithPlatformPlugin_rejectsNonContentUri() {
    FlutterJNI mockFlutterJni = mock(FlutterJNI.class);
    DartExecutor dartExecutor =
        new DartExecutor(mockFlutterJni, ApplicationProvider.getApplicationContext().getAssets());
    PlatformChannel platformChannel = new PlatformChannel(dartExecutor);

    Activity activity = Robolectric.buildActivity(Activity.class).setup().get();
    ClipboardManager clipboardManager =
        (ClipboardManager) activity.getSystemService(Context.CLIPBOARD_SERVICE);
    PlatformPlugin platformPlugin = new PlatformPlugin(activity, platformChannel);

    Uri fileUri = Uri.parse("file:///sdcard/secret.png");
    ClipData fileClip =
        new ClipData("image", new String[] {"image/png"}, new ClipData.Item(fileUri));
    clipboardManager.setPrimaryClip(fileClip);

    MethodChannel.Result fileResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("Clipboard.getData", "image/png"), fileResult);
    verify(fileResult).success(null);

    platformPlugin.destroy();
  }

  public static class PngContentProvider extends ContentProvider {
    private static final byte[] payload = new byte[] {(byte) 137, 80, 78, 71};

    @Override
    public boolean onCreate() {
      return true;
    }

    @Override
    public AssetFileDescriptor openTypedAssetFile(Uri uri, String mimeTypeFilter, Bundle opts) {
      try {
        File tempFile = File.createTempFile("clipboard_test", ".png");
        tempFile.deleteOnExit();
        try (FileOutputStream fos = new FileOutputStream(tempFile)) {
          fos.write(payload);
        }
        ParcelFileDescriptor pfd =
            ParcelFileDescriptor.open(tempFile, ParcelFileDescriptor.MODE_READ_ONLY);
        return new AssetFileDescriptor(pfd, 0, payload.length);
      } catch (IOException e) {
        throw new RuntimeException(e);
      }
    }

    @Override
    public Cursor query(
        Uri uri, String[] projection, String selection, String[] selectionArgs, String sortOrder) {
      return null;
    }

    @Override
    public String getType(Uri uri) {
      return "image/png";
    }

    @Override
    public Uri insert(Uri uri, ContentValues values) {
      return null;
    }

    @Override
    public int delete(Uri uri, String selection, String[] selectionArgs) {
      return 0;
    }

    @Override
    public int update(Uri uri, ContentValues values, String selection, String[] selectionArgs) {
      return 0;
    }
  }
}
