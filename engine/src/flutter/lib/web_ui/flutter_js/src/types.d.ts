// Copyright 2013 The Flutter Authors. All rights reserved.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

type JSCompileTarget = "dart2js" | "dartdevc";
type WasmCompileTarget = "dart2wasm";

export type CompileTarget = JSCompileTarget | WasmCompileTarget;
export type WebRenderer = "canvaskit" | "skwasm";
export type BrowserEngine = "blink" | "gecko" | "webkit" | "unknown";

interface ApplicationBuildBase {
  renderer: WebRenderer;
}

export interface JSApplicationBuild extends ApplicationBuildBase {
  compileTarget: JSCompileTarget;
  mainJsPath: string;
}

export interface WasmApplicationBuild extends ApplicationBuildBase {
  compileTarget: WasmCompileTarget;
  mainWasmPath: string;
  jsSupportRuntimePath: string;
}

export type ApplicationBuild = JSApplicationBuild | WasmApplicationBuild;

export interface BuildConfig {
  engineRevision: string;
  useLocalCanvasKit?: boolean;
  builds: ApplicationBuild[];
  wasmHashes?: { [key: string]: string };
}

export interface BrowserEnvironment {
  browserEngine: BrowserEngine;
  hasImageCodecs: boolean;
  hasChromiumBreakIterators: boolean;
  supportsDart2Wasm: boolean;
  crossOriginIsolated: boolean;
  webGLVersion: number;
  isChromeExtension: boolean;
}

type CanvasKitVariant =
  "auto" |
  "full" |
  "chromium";

type WasmAllowList = {
  [k in BrowserEngine]?: boolean;
}

export type DeferredWasmModuleLoadedCallback =
  (moduleName: string, module: Response | Promise<Response> | ArrayBuffer) => Promise<void>;

export type DeferredWasmModulesLoader =
  (moduleNames: string[], onModuleLoaded: DeferredWasmModuleLoadedCallback) => Promise<void>;

export interface FlutterConfiguration {
  assetBase?: string;
  canvasKitBaseUrl?: string;
  canvasKitVariant?: CanvasKitVariant;
  renderer?: WebRenderer;
  preferWebParagraph?: boolean;
  enableWimp?: boolean;
  hostElement?: HTMLElement;
  fontFallbackBaseUrl?: string;
  /** @deprecated use `entrypointBaseUrl` instead*/
  entryPointBaseUrl?: string;
  entrypointBaseUrl?: string;
  forceSingleThreadedSkwasm?: boolean;
  /** Enables direct canvas presentation for eligible single-canvas Skwasm
   *  scenes. Defaults to false. */
  skwasmUseHybridRasterizer?: boolean;
  /** When true, silences the console warning emitted by skwasm when the
   *  hosting page is not cross-origin isolated. Use this if you are aware
   *  of the multi-threading constraints and cannot enable cross-origin
   *  isolation (e.g. in a browser extension or embedded environment). */
  suppressMultithreadingWarning?: boolean;
  /** Overrides which browser engines are allowed to run WebAssembly builds.
   *  By default, `blink`, `gecko`, and `webkit` are enabled (subject to runtime
   *  WebAssembly feature detection), and `unknown` is disabled. Set an engine
   *  to `false` to opt out and fall back to the JavaScript build on that
   *  engine. */
  wasmAllowList?: WasmAllowList;
  /** When true, the Flutter Web loader prints a separate `console.warn`
   *  line for every candidate build it skipped — including cases where a
   *  compatible build was eventually found. Useful when debugging why
   *  the loader keeps falling back to a different build than expected.
   *  When false (default), per-build skip details are not printed; the
   *  fatal "no compatible build found" warning is always printed. */
  verboseBuildSelection?: boolean;
  /**
   * The loader for deferred Wasm modules. The loader is called with a list
   * of module names, and a callback for each module. The callback takes
   * the module name, and a loaded module in a format supported by
   * `WebAssembly.compile` or `WebAssembly.compileStreaming`
   * (e.g. Promise<Response> as returned from the 'fetch' API). The callback
   * returns a Promise that resolves when the module is instantiated. The loader
   * should return a Promise that resolves when all callback promises resolve.
   */
  wasmDeferredModulesLoader?: DeferredWasmModulesLoader;
}

export interface AppRunner {
  runApp: () => void;
}

export interface EngineInitializer {
  initializeEngine: () => Promise<AppRunner>;
}

export type OnEntrypointLoadedCallback =
  (initializer: EngineInitializer) => void;
