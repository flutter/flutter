# GTK4 rendering backlog

## Validate GtkGraphicsOffload across GTK4 presentation paths

GTK4 Vulkan requests offload by default on Wayland when DMA-BUF textures are
available and enabled. OpenGL can request it explicitly through the GTK
texture path. See [implementation and validation](testing/GRAPHICS_OFFLOAD.md).

- Confirm which DMA-BUF formats/modifiers, alpha/opacity, clipping, transforms,
  scales and compositor capabilities permit offload. Exercise both ordinary
  windows and fullscreen; direct scanout is a separate compositor decision.
- Preserve buffer ownership, release and synchronization across raster/GTK
  threads. Verify resize, monitor moves, fractional scaling, overlays, input,
  accessibility and fallback transitions without stale frames or flashes.
- Measure the existing framebuffer-to-export-snapshot GPU blit separately.
  DMA-BUF sharing does not prove zero-copy, and graphics offload does not remove
  that blit automatically. Explore rendering into exportable buffers as a
  separate optimization with independent lifetime/synchronization tests.
- Record **observed** offload using GTK diagnostics (`GDK_DEBUG=offload,dmabuf`)
  and compositor evidence. Distinguish requested mode, accepted GTK offload and
  actual direct scanout; never infer success from an environment variable.
- Benchmark enabled/disabled with equal pixel workloads: per-thread/process CPU,
  app and compositor GPU activity, copies/readbacks, fence waits, throughput,
  frame pacing and actual presentation timing where available. Include multiple
  real apps and supported GSK renderer modes; retain raw samples/provenance.

Demonstrate correctness and repeatable benefit across supported hardware,
including when GTK falls back to composition. See the [compute investigation](testing/COMPUTE.md)
for Vulkan compute support and backend requirements.

[GtkGraphicsOffload API](https://gnome.pages.gitlab.gnome.org/gtk/gtk4/class.GraphicsOffload.html),
[GTK graphics offload discussion](https://blogs.gnome.org/gtk/2024/04/17/graphics-offload-revisited/).
