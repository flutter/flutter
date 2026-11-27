# GTK4 Runtime API Compatibility

The Linux GTK4 embedder can build against GTK 4.8 headers while using selected
newer APIs on the machine running the application. This document describes
that internal compatibility layer and the requirements for extending it.
It does not describe runtime selection between GTK3 and GTK4: each engine
library links one GTK major.

For package versions and the capabilities available on Ubuntu, RHEL, Fedora,
and Debian releases, see the
[distribution compatibility matrix](linux-gtk4-distribution-compatibility.md).
Its entries describe API prerequisites, not a distribution support commitment.

## Compatibility Boundary

Build-time headers determine which declarations the compiler can use.
The loaded GTK library determines which optional functions and interfaces the
application can use. A compile-time `GTK_CHECK_VERSION` check alone cannot
establish runtime availability.

The compatibility layer resolves newer functions without creating direct
linker imports for those functions. It does not lower the glibc or other
dependency requirements of the finished binary. Building against a newer
sysroot and enabling runtime lookup is not equivalent to building against
the older compatibility baseline.

APIs already available in the baseline, such as the value-based accessible
state/property/relation updates, remain ordinary direct calls.

## Implementation

### Host diagnostics

Run `flutter doctor -v` to inspect the **GTK4 host capabilities** section.
It reports the development package version from `pkg-config` separately from
the GTK4 runtime loaded by a short-lived helper process. The helper uses the
bundled Dart SDK and does not initialize GTK or open a display. It checks both
the runtime version and the symbols needed for native accessibility traversal,
accessible text, announcements, and DMA-BUF textures.

These are host API prerequisites, not guarantees of engine feature enablement
or screen-reader parity. In particular, GTK 4.8 can run the embedder but lacks
the native traversal APIs used to export Flutter's semantic tree. DMA-BUF API
availability does not establish GPU, compositor, buffer-format, or modifier
compatibility; those checks still happen while the application runs.

GTK3 remains the default Linux build-dependency check. With
`flutter config --linux-gtk-default=gtk4`, doctor checks GTK4 development
dependencies and warns when the GTK4 runtime is missing or too old. Missing
optional APIs remain informational. Doctor uses this configured default, not a
project's GTK selection or a previous `flutter run --linux-gtk` argument.

The probe uses the current process environment's library search paths. An app
in a container, sandbox, or bundle may load different libraries. Cross-build
`pkg-config` metadata may also describe a sysroot rather than the host runtime.
A probe failure is reported as unknown capability, not API absence.

[fl_gtk4_runtime_api.h](../../../engine/src/flutter/shell/platform/linux/fl_gtk4_runtime_api.h)
declares the internal function table, wrappers, opaque types, and private
interface layouts.
[fl_gtk4_runtime_api.cc](../../../engine/src/flutter/shell/platform/linux/fl_gtk4_runtime_api.cc)
owns lookup and capability checks.

`fl_gtk_runtime_api_get()` initializes a function-local static table once,
using `gtk_check_version()` and `dlsym(RTLD_DEFAULT, ...)`. Subsequent calls
reuse that table. Normal wrapper calls perform capability checks and indirect
calls, not repeated symbol lookup. This does not remove the cost of the GTK
operation itself or of rendering synchronization.

In compatibility mode, capability checks require both the version threshold
and the complete symbol set used by that capability:

| Capability | Runtime threshold | Behavior when unavailable |
| --- | --- | --- |
| Fractional surface scale | GTK 4.12 | Integer surface scale fallback |
| Fractional monitor scale | GTK 4.14 | Integer monitor scale fallback |
| Native accessible tree | GTK 4.10 | View exports the widget-backed render surface instead of the native semantics tree |
| Accessible text queries and notifications | GTK 4.14 | No native text interface; the native hierarchy alone does not provide text access |
| Accessible text extents/offsets | GTK 4.16 interface slots | Not implemented by this backend, even when the slots exist; layout data is still required |
| Announcements | GTK 4.14 | Announcement wrapper does nothing |
| Platform-state notifications | GTK 4.18 | Native nodes retain queryable focus state but do not emit these notifications |
| Caret and selection commands | GTK 4.22 interface tail | Native text remains queryable without the newer command callbacks |
| DMA-BUF texture APIs | GTK 4.14 | Compositor cannot select the DMA-BUF texture route |
| Graphics offload wrapper | GTK 4.14 and `gtk_graphics_offload_get_type` | Original render widget is parented directly; no wrapper is created |
| Frame-cycle outcome telemetry | GTK 4.24 and `gdk_frame_timings_get_result` | Debug/profile collector reports unknown outcome (`-1`), retaining available timing fields |

Frame outcome collection is enabled with `FLUTTER_LINUX_FRAME_TIMINGS=1` and
GTK pacing in debug/profile builds. Release and JIT-release builds contain no
collector, environment check, optional timing symbol lookup, or history storage.
This symbol is resolved separately in `fl_vsync_timing.cc`, so the standalone
pacer tests do not depend on the renderer/accessibility binding table. See
[frame timing collection and interpretation](../../../engine/src/flutter/shell/platform/linux/testing/FRAME_PACING.md#presentation-feedback-for-benchmarks)
for tracing, confirmed outcomes, unknown/pending frames, and coverage limits.

Accessibility bounds apply Flutter’s affine and projective transform to the
rectangle corners. Singular projective points are clamped to a finite fallback;
full coordinate-space conversion across nested views remains outside this
backend’s current scope and is not implied by the GTK version gate.

These are the implementation's capability groups, not a claim of complete
accessibility support at each version. GTK 4.22 caret/selection callbacks dispatch
Flutter's `SetSelection` action when advertised by the node; subsequent semantics
updates determine the resulting state. Named widget actions also dispatch
supported Flutter semantics operations. Neither mechanism implies complete
AT-SPI EditableText support, per-character geometry, or point-to-offset mapping.

The separate `GtkEditable` adapter is experimental and requires
`FLUTTER_GTK4_ENABLE_EDITABLE_TEXT=1`, native text support, a non-obscured field,
and its `SetText` action. It is disabled by default because of an asynchronous
paste lifetime concern recorded during investigation. The switch is not the
caret/selection capability gate or a general accessibility enablement flag.
See [GTK4 accessibility](linux-gtk4-accessibility.md) for ownership, privacy,
validation, and remaining behavior gaps.

DMA-BUF API availability is only one prerequisite: display formats, EGL support,
synchronization, and buffer ownership are checked by the rendering code.

GTK4 Vulkan views on Wayland request graphics offload by default when runtime
DMA-BUF support is available and enabled. The table resolves the type getter
after checking GTK 4.14, and `fl_graphics_offload_gtk4` constructs the wrapper
through `g_object_new`, without requiring newer GTK declarations. This lookup
is retained in both compatibility and direct-call builds: enabling offload
does not add a hard import of the optional getter. The validator rejects such
an import and includes the offload tests in its runtime filter.

API presence permits construction; it does not establish that GTK accepted a
frame for offload. GTK retains its ordinary-composition fallback. The request
also enables OpenGL DMA-BUF export when explicitly requested with the flag.
DMA-BUF import keeps its own capability checks. See [rendering paths](linux-gtk-rendering.md#gtk-graphics-offload).

Explicit and automatic Vulkan selection use the same runtime loader. `fl_vulkan_manager` loads `libvulkan.so.1` on demand
and resolves Vulkan entry points through the loader, keeping Vulkan out of the
mandatory dynamic imports. It owns its device independently of GTK. The Vulkan
snapshot helper uses the existing GTK 4.14 DMA-BUF wrappers after negotiating
Vulkan external-memory FD, DMA-BUF and foreign-queue support and exportable buffer
properties. A failed import uses a baseline `GdkMemoryTexture` from the same
immutable snapshot. Older GTK and unsupported devices retain readback rendering.
No new optional GTK symbols are required. Pixel-buffer plugin uploads and the
[GL texture migration bridge](linux-gtk-rendering.md#plugin-texture-migration)
work independently of GTK's presentation APIs. A loader or device initialization
failure stops an explicit Vulkan request. Automatic selection logs the error and
uses OpenGL. See [Vulkan validation](../../../engine/src/flutter/shell/platform/linux/testing/VULKAN.md).

Callers should use the wrappers and feature predicates rather than adding
ad-hoc lookups or testing a single pointer from a multi-function group.
Unavailable operations have explicit null, invalid-type, or no-op results.
Rendering callers must still handle operational failures after a capability
check succeeds.

## Build Modes

The GN arguments are declared in
[the Linux BUILD.gn](../../../engine/src/flutter/shell/platform/linux/BUILD.gn).
They affect the GTK4 engine build, not an application's Dart defines.

The default compatibility configuration is:

```gn
gtk4_runtime_api_compat = true
gtk4_native_accessibility_tree = true
```

Set `gtk4_native_accessibility_tree=false` to omit the native backend.
`gtk4_runtime_api_compat` controls how the backend resolves GTK APIs.
For existing output directories, remove `gtk4_native_accessibility_tree_compat` and set
`gtk4_native_accessibility_tree=true` if either old argument was enabled, or
`false` if both were disabled. The old compatibility tree argument defaulted
to true.

For a direct-call reference build, use suitable newer headers and libraries
(GTK 4.14 or newer for text and DMA-BUF paths, GTK 4.18 for platform-state
notifications):

```gn
gtk4_runtime_api_compat = false
gtk4_native_accessibility_tree = true
```

Keep reference builds in a separate engine output directory. Direct-call
branches introduce ordinary GTK imports and are not intended to run with
libraries missing those symbols. Disabling compatibility is not a guarantee
that no lookup code exists in the binary: the table remains available, and
some wrappers retain lookup branches when newer declarations are absent.

## Interface Layouts

Function lookup does not provide C struct layouts, macros, or inline
implementations. Opaque pointer declarations suffice only when the caller
does not access the pointed-to layout.

Native accessibility is a deliberate exception to opaque-only handling.
The layer maintains private GTK 4.10 accessible and GTK 4.14 text interface
mirrors. The text interface has additional GTK 4.16 slots for extents and
offset mapping; those slots must not be installed unless their exact ABI and
capability gate are validated. GTK 4.22 adds caret and selection setters, but
those are interface methods rather than independently resolvable symbols.
The implementation uses a separate 4.22 interface tail and writes it only after
checking the loaded GTK version. Commands require the current Flutter
`SetSelection` action and convert character offsets to UTF-16. Subsequent
Flutter semantics updates remain authoritative for the resulting state.
The accessibility implementation installs callbacks only after its runtime
capability gate succeeds. With suitable newer headers, compile-time
size and offset assertions check parts of those layouts against GTK.

These mirrors are handwritten ABI contracts, not generated replacements for
GTK headers. A new field needs an exact signature, offset/size review, runtime
gate, and tests against both the baseline and newer libraries. Existing layout
assertions do not prove every member or every runtime is compatible. Never
write newer interface fields merely because the application compiled.

## Loader and Security Assumptions

`RTLD_DEFAULT` searches the process's existing symbol scope; this layer does
not open another GTK library by filename. It therefore avoids introducing a
second library search/load operation, but does not authenticate symbol origin
or prevent `LD_PRELOAD` interposition. The application trusts its loader
environment and already-loaded native code.

Keep lookup centralized, names fixed, and C signatures exact. Version checks
do not replace null checks. A partially resolved group must remain unavailable.
Do not load GTK3 into a GTK4 process as a fallback.

## Extending and Testing

When adding an optional API:

1. Confirm that it is absent from the build baseline and that a fallback is
   useful. Keep baseline APIs direct.
2. Add the exact declaration, lookup, wrapper, and capability-group check.
   Review ownership, callback lifetime, and error behavior as well as types.
3. Test unsupported versions, missing symbols, partial groups, and successful
   calls. Installed-runtime smoke tests alone do not exercise missing-symbol
   behavior on a newer host.
4. Build with baseline and newer headers. Run the same compatibility binary
   with old and new runtime library closures; test the direct-call build
   separately.
5. Inspect undefined symbols and dependencies in the resulting library.
   Optional newer APIs must not become direct imports in compatibility mode,
   and a process must not acquire both GTK majors.

[Runtime API tests](../../../engine/src/flutter/shell/platform/linux/fl_gtk4_runtime_api_test.cc)
cover installed-runtime capabilities and conditional fallbacks.
[The compatibility validation helper](../../../engine/src/flutter/shell/platform/linux/testing/validate_gtk4_runtime_compat.py)
supports build and runtime checks; use its `--help` for invocation options.
Its optional-symbol audit currently covers only part of the table, so extend
the audit alongside new bindings rather than treating it as exhaustive.

## Related Documentation

- [Linux GTK Variant Selection](linux-gtk-variant.md)
- [Linux GTK Rendering Paths](linux-gtk-rendering.md)
