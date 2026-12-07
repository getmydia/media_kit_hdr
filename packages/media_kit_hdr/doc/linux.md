# Linux (Wayland)

mpv's `wid` does not work on Wayland, so Linux is the one platform on the render API: `vo=libmpv`, with `MPV_RENDER_PARAM_RENDERER` set to `gpu-next`, drawing into a 10-bit EGL window the plugin owns. The plugin links the system libmpv through pkg-config (`mpv`), the one `media_kit_libs_linux` already uses, and probes the render API at runtime.

## Eligibility

`hdrSurfaceEligibility()` asks the plugin, which probes once and caches:

1. The session is Wayland (`notWayland` on X11 or XWayland).
2. The compositor offers `wp_color_management_v1` with PQ and BT.2020 (`noColorManagement`).
3. EGL can create a 10-bit RGBA1010102 surface (`no10BitEgl`).
4. `mpv_client_api_version()` is at least 2.7, then a throwaway player and a `gpu-next` render context on a 1x1 pbuffer, created on its own thread, both work (`rendererUnavailable`).

The plugin answers `eligibility` even before the first frame, while the toplevel may not be realized yet.

## The subsurface

Each player handle gets one `wl_subsurface` placed below the toplevel and desynced from it, with a 10-bit RGBA1010102 EGL window surface. mpv's render API draws into it on its own thread. Flutter's content is a sibling subsurface above it, so chrome and subtitles composite over the video through the transparent pixels Flutter leaves where the video goes. The subsurface has an empty input region, so pointer and touch events land on Flutter, and an opaque region covering the video rect. As soon as the render context is up the surface presents one frame cleared to opaque black, so the box is black rather than see-through while the file opens; that frame does not count as a video frame for `awaitVideoOutput`.

While a video is attached the plugin adds the `media-kit-hdr-video` style class to the window, which makes the window background transparent. That rule is load-bearing twice: without it GTK paints the window background over the video, and GTK derives the toplevel's opaque region from it, so the compositor would skip drawing what is below. The plugin installs its own `GtkCssProvider` for it on the screen, at a priority above `GTK_STYLE_PROVIDER_PRIORITY_APPLICATION`, so an app's own window CSS does not override it and needs no rule for it. The first attach also makes the `FlView` background transparent, and it stays transparent afterwards (the class is removed, so the window background covers unpainted areas). There is no getter for the `FlView` background, so the plugin does not try to restore one, and an app that keeps the view transparent for its own reasons is not affected. The Flutter route and scaffold above the video must be transparent too.

## Colour

`target-colorspace-hint=yes` (sent by Dart for PQ and HLG sources) is handled by the plugin itself: it picks the target from the output's description rather than passing the hint to mpv, which has no Wayland window of its own here to tag.

| Output | Surface tag | mpv options |
| --- | --- | --- |
| HDR mode, HDR source | bt2020, st2084_pq, luminances 0 / 10000 / 203 | `target-prim=bt.2020`, `target-trc=pq`, `target-peak=<peak>` |
| SDR mode, or an SDR source | untagged | `target-prim`, `target-trc`, `target-peak` all `auto` |

The HDR tag is always min 0, max 10000, reference 203, which is what mpv puts on its own Wayland window. The peak is the output's peak on libplacebo's 203-nit reference scale:

    peak = (max - min) * (203 - min) / (ref - min) + min

where `max` is the description's target max luminance when non-zero and its max luminance otherwise. `target-peak` is an integer option, so the value is rounded and clamped to 10..10000. An output that reports max 10000 and reference 406 (a Mutter session with the HDR brightness raised) gets 5000; one with reference 203 gets 10000. When the output switches between HDR and SDR mode mid-playback the plugin retags the surface and resets the options, without a fallback.

Display events carry no handle: the newest attachment's output stands for the window. Only `surfaceLost` names a handle. `controller.appliedTarget()` returns the options in mpv's spelling (`bt.2020`, `pq`, an integer peak, `tagged: true`), or `auto` / `auto`, a null peak and `tagged: false` while mpv picks the target itself. The render API has no `video-target-params`, so this is the output side of any colour readout.

## Geometry

`HdrVideo` is a transparent box that reports its global rect (Flutter logical pixels) and device pixel ratio after each frame that laid it out or painted it, as one report per frame. The controller sends it to the plugin as `setRect` only when it changed. The plugin adds the `FlView`'s origin inside the toplevel surface (the client-side-decoration shadow margin, which changes on maximize and fullscreen), re-read on every call rather than cached, and scales by the device pixel ratio over GDK's window scale factor, rounding each edge rather than the size so adjacent rects meet. The view's `size-allocate` signal re-places every attached surface, because a maximize or unmaximize moves the `FlView` without Flutter sending a new rect. A move that only changes an ancestor layer's offset (a route transition) repaints neither the box nor its layout, so the subsurface keeps its last rect until the box next lays out or paints.

## Attach, detach and loss

The order matches the other platforms: attach writes the options, builds the surface, then sets `vid=auto`; `awaitVideoOutput` waits up to 2 seconds for the output and one presented frame. Detach sets `vid=no`, waits up to 2 seconds for the output to go, tears down, and replies within 3 seconds. A source switch detaches the old handle before the new one attaches.

- `attach-failed`: `refused`. The plugin names the failed step and tears down whatever it built.
- `window-gone` (an attach after the window was destroyed): `unavailable`.
- `awaitVideoOutput` answering `failed`: the video track was deselected. The render context was built, so this is almost always the file; an app should fall back for that playback only.
- `surfaceLost` (the render thread failed after a good start, such as a failed swap or a lost EGL context): the plugin has already torn the surface down and left mpv alone, `controller.lost` completes, and `awaitVideoOutput` reads `lost`. The player keeps its video, so a texture fallback can take over.

## Registration

The plugin takes the `FlView` from `fl_plugin_registrar_get_view` and finds the `GtkWindow` with `gtk_widget_get_toplevel`, but defers anything that needs the realized toplevel's `wl_surface` until the first `eligibility` or `attach`, so an app that registers earlier still works. It tears its attachments down on the window's `destroy` signal and frees itself through a weak reference on the `FlView`, since the generated registrant releases the registrar as soon as registration returns. A headless engine with no `FlView` leaves the plugin off, which Dart reads as not eligible.

## Building

The plugin's `CMakeLists.txt` takes the pkg-config dependencies (`wayland-client`, `wayland-egl`, `egl`, `mpv`, `wayland-protocols>=1.41`), generates the color-management-v1 client code with `wayland-scanner` into the build tree, and builds with C++17. Its three unit tests (`color_target_test`, `output_description_test`, `call_queue_test`) run standalone:

    cmake -S packages/media_kit_hdr/linux -B build/ctest -DBUILD_TESTING=ON
    cmake --build build/ctest && ctest --test-dir build/ctest

The build links whatever libmpv is installed; an older one builds fine and answers `rendererUnavailable` at runtime. On Ubuntu 22.04 (wayland-protocols 1.25) install a newer wayland-protocols from source; 24.04's package is enough.

Two traps on NixOS or other hosts without the system libraries: Flutter's Dart build hooks run `pkg-config` with a cleaned environment that drops `PKG_CONFIG_PATH`, so put a `pkg-config` wrapper that exports the path first on `PATH`; and at run time `LD_LIBRARY_PATH` must name the libmpv you built against, or the app loads whatever libmpv the system has and reports `rendererUnavailable`.
