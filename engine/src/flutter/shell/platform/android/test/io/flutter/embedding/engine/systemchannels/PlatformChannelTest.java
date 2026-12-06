// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

package io.flutter.embedding.engine.systemchannels;

import static org.junit.Assert.assertEquals;
import static org.junit.Assert.assertFalse;
import static org.junit.Assert.assertNull;
import static org.mockito.ArgumentMatchers.any;
import static org.mockito.ArgumentMatchers.eq;
import static org.mockito.ArgumentMatchers.isNull;
import static org.mockito.ArgumentMatchers.refEq;
import static org.mockito.Mockito.doNothing;
import static org.mockito.Mockito.mock;
import static org.mockito.Mockito.verify;
import static org.mockito.Mockito.when;

import android.content.res.AssetManager;
import androidx.test.ext.junit.runners.AndroidJUnit4;
import io.flutter.embedding.engine.FlutterJNI;
import io.flutter.embedding.engine.dart.DartExecutor;
import io.flutter.plugin.common.JSONMethodCodec;
import io.flutter.plugin.common.MethodCall;
import io.flutter.plugin.common.MethodChannel;
import java.nio.ByteBuffer;
import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import org.junit.Test;
import org.junit.runner.RunWith;
import org.mockito.ArgumentCaptor;

@RunWith(AndroidJUnit4.class)
public class PlatformChannelTest {
  @Test
  public void platformChannel_hasStringsMessage() {
    MethodChannel rawChannel = mock(MethodChannel.class);
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    DartExecutor dartExecutor = new DartExecutor(mockFlutterJNI, mock(AssetManager.class));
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
    DartExecutor dartExecutor = new DartExecutor(mockFlutterJNI, mock(AssetManager.class));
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
    DartExecutor dartExecutor = new DartExecutor(mockFlutterJNI, mock(AssetManager.class));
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
    DartExecutor dartExecutor = new DartExecutor(mockFlutterJNI, mock(AssetManager.class));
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
  public void platformChannel_handlesShowAndHideSystemContextMenuWithoutPlatformMessageHandler()
      throws JSONException {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    DartExecutor dartExecutor = new DartExecutor(mockFlutterJNI, mock(AssetManager.class));
    PlatformChannel platformChannel = new PlatformChannel(dartExecutor);
    PlatformChannel.SystemContextMenuHandler menuHandler =
        mock(PlatformChannel.SystemContextMenuHandler.class);
    platformChannel.setSystemContextMenuHandler(menuHandler);

    JSONObject rect =
        new JSONObject().put("x", 10.5).put("y", 20.0).put("width", 100.0).put("height", 40.0);
    JSONArray items =
        new JSONArray()
            .put(new JSONObject().put("type", "paste"))
            .put(new JSONObject().put("type", "custom").put("title", "Translate").put("id", "42"));
    JSONObject showArgs = new JSONObject().put("targetRect", rect).put("items", items);

    MethodChannel.Result showResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("ContextMenu.showSystemContextMenu", showArgs), showResult);

    ArgumentCaptor<PlatformChannel.SystemContextMenuRequest> requestCaptor =
        ArgumentCaptor.forClass(PlatformChannel.SystemContextMenuRequest.class);
    verify(menuHandler).showSystemContextMenu(requestCaptor.capture());
    verify(showResult).success(null);

    PlatformChannel.SystemContextMenuRequest captured = requestCaptor.getValue();
    assertEquals(10.5, captured.x, 0.0);
    assertEquals(20.0, captured.y, 0.0);
    assertEquals(100.0, captured.width, 0.0);
    assertEquals(40.0, captured.height, 0.0);
    assertEquals(2, captured.items.size());
    assertEquals("paste", captured.items.get(0).type);
    assertNull(captured.items.get(0).title);
    assertEquals("custom", captured.items.get(1).type);
    assertEquals("Translate", captured.items.get(1).title);
    assertEquals("42", captured.items.get(1).callbackId);

    MethodChannel.Result hideResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("ContextMenu.hideSystemContextMenu", null), hideResult);
    verify(menuHandler).hideSystemContextMenu();
    verify(hideResult).success(null);
  }

  @Test
  public void platformChannel_rejectsMalformedShowSystemContextMenu() {
    FlutterJNI mockFlutterJNI = mock(FlutterJNI.class);
    DartExecutor dartExecutor = new DartExecutor(mockFlutterJNI, mock(AssetManager.class));
    PlatformChannel platformChannel = new PlatformChannel(dartExecutor);

    MethodChannel.Result errorResult = mock(MethodChannel.Result.class);
    platformChannel.parsingMethodCallHandler.onMethodCall(
        new MethodCall("ContextMenu.showSystemContextMenu", new JSONObject()), errorResult);

    verify(errorResult).error(eq("error"), any(String.class), isNull());
  }

  @Test
  @SuppressWarnings("deprecation")
  // DartExecutor.send is deprecated.
  public void platformChannel_sendsDismissActionAndCustomActionEvents() throws JSONException {
    DartExecutor mockExecutor = mock(DartExecutor.class);
    PlatformChannel platformChannel = new PlatformChannel(mockExecutor);

    platformChannel.systemContextMenuDismissed();
    platformChannel.systemContextMenuActionPerformed("copy", null);
    platformChannel.systemContextMenuActionPerformed("paste", "hello");
    platformChannel.systemContextMenuCustomActionPerformed("42");

    ArgumentCaptor<ByteBuffer> payloadCaptor = ArgumentCaptor.forClass(ByteBuffer.class);
    verify(mockExecutor, org.mockito.Mockito.times(4))
        .send(eq("flutter/platform"), payloadCaptor.capture(), isNull());

    java.util.List<ByteBuffer> sent = payloadCaptor.getAllValues();
    for (ByteBuffer buf : sent) {
      if (buf.remaining() == 0) {
        buf.rewind();
      }
    }

    MethodCall dismissCall = JSONMethodCodec.INSTANCE.decodeMethodCall(sent.get(0));
    assertEquals("ContextMenu.onDismissSystemContextMenu", dismissCall.method);

    MethodCall copyCall = JSONMethodCodec.INSTANCE.decodeMethodCall(sent.get(1));
    assertEquals("ContextMenu.onPerformAction", copyCall.method);
    JSONObject copyArgs = (JSONObject) copyCall.arguments;
    assertEquals("copy", copyArgs.getString("type"));
    assertFalse(copyArgs.has("text"));

    MethodCall pasteCall = JSONMethodCodec.INSTANCE.decodeMethodCall(sent.get(2));
    assertEquals("ContextMenu.onPerformAction", pasteCall.method);
    JSONObject pasteArgs = (JSONObject) pasteCall.arguments;
    assertEquals("paste", pasteArgs.getString("type"));
    assertEquals("hello", pasteArgs.getString("text"));

    MethodCall customCall = JSONMethodCodec.INSTANCE.decodeMethodCall(sent.get(3));
    assertEquals("ContextMenu.onPerformCustomAction", customCall.method);
    JSONArray customArgs = (JSONArray) customCall.arguments;
    assertEquals(0, customArgs.getInt(0));
    assertEquals("42", customArgs.getString(1));
  }
}
