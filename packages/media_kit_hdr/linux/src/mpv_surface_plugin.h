// The Linux side of lib/src/surface_platform.dart: puts an mpv player's
// video on a colour-managed Wayland subsurface below the Flutter view (one
// MpvWaylandSurface per player handle), and reports the output it is on.
// The Darwin counterpart is darwin/.../MpvSurfacePlugin.swift.
//
// Method channel `media_kit_hdr/surface` (standard codec):
// - `eligibility() -> {eligible, reason?}`: probed once and cached.
//   `reason` is `notWayland`, `noColorManagement`, `no10BitEgl`, or
//   `rendererUnavailable` when libmpv's render API does not take the
//   gpu-next renderer (client API below 2.7, or a throwaway player failed to
//   create a render context with it).
// - `attach({handle, viewId, options, rect, devicePixelRatio}) -> null`:
//   writes each `[name, value]` option in order, builds the surface, then
//   sets `vid=auto`. `viewId` is ignored: there is no platform view.
//   `attach-failed` names the step that failed; whatever was built is torn
//   down. A refused option is only logged. `window-gone` when the window was
//   already destroyed, which says nothing about the surface. The first frame
//   presented is opaque black, so nothing shows through before mpv's first
//   video frame.
// - `setRect({handle, rect, devicePixelRatio}) -> null`: `rect` is
//   `[x, y, w, h]` in Flutter logical pixels, global to the view.
// - `setOption({handle, name, value}) -> null`: `target-colorspace-hint` is
//   the plugin's (it picks the colour target, below); anything else goes to
//   mpv. With no live attachment it replies at once and leaves mpv alone.
// - `awaitVideoOutput({handle}) -> {started, failed}`: polls up to 2 s, as on
//   Darwin; `started` also needs one video frame presented. With no live
//   attachment it answers `{started: false, failed: true}` without reading
//   mpv.
// - `appliedTarget({handle}) -> {primaries, transfer, peak, tagged}`: the
//   mpv target options and surface tag in force. The render API has no
//   `video-target-params`, so this is what stats and tests read.
// - `detach({handle}) -> null`: `vid=no`, up to 2 s for the output to go,
//   then the teardown. Replies within 3 s. With no live attachment it
//   replies at once and leaves mpv alone, so a texture fallback keeps its
//   video.
// Once the window is destroyed, every call but `eligibility` answers an
// error: `window-gone` for `attach`, `no-window` for the others.
//
// Event channel `media_kit_hdr/surface/events`: `{screenName, hdr,
// primaries, transfer, maxLuminance, referenceLuminance}` for the output the
// video is on, once the compositor says which (and on listen when known),
// with no handle: one output stands for the window; and
// `{event: 'surfaceLost', handle}` when a surface's render thread failed and
// the plugin detached it.
//
// The window: Flutter's template registers plugins once the FlView is
// realized, but the plugin does not rely on it. The toplevel GtkWindow (from
// gtk_widget_get_toplevel), its wl_surface, the display probe and the CSS
// are resolved on the first `eligibility` or `attach`; until the toplevel is
// realized those calls wait for its `realize`, and every call after them
// waits behind them, in order. If that toplevel is destroyed first, the
// waiting calls answer `window-gone` (attach) or `no-window`. Every live
// attachment is torn down on the toplevel's `destroy`.
//
// While any surface is alive, the toplevel carries the `media-kit-hdr-video`
// style class, which the plugin's own GtkCssProvider (above
// GTK_STYLE_PROVIDER_PRIORITY_APPLICATION) makes transparent, and the first
// attach sets the FlView's background colour to transparent: the subsurface
// sits below the toplevel's wl_surface, so an opaque window or view
// background would hide it. When the last surface goes the class is removed,
// so the window's own background covers what Flutter leaves unpainted, but
// the view stays transparent: FlView has no getter, so the plugin cannot
// restore an app's colour, and an app may keep the view transparent for its
// own reasons.
#ifndef MEDIA_KIT_HDR_MPV_SURFACE_PLUGIN_H_
#define MEDIA_KIT_HDR_MPV_SURFACE_PLUGIN_H_

#include <flutter_linux/flutter_linux.h>
#include <gtk/gtk.h>

namespace media_kit_hdr {

class MpvSurfacePlugin;

// Registers both channels on `messenger`, for the surface under `view`.
// Free with MpvSurfacePluginFree, at the latest when `view` goes.
MpvSurfacePlugin* MpvSurfacePluginCreate(FlBinaryMessenger* messenger,
                                         FlView* view);
void MpvSurfacePluginFree(MpvSurfacePlugin* plugin);

}  // namespace media_kit_hdr

#endif  // MEDIA_KIT_HDR_MPV_SURFACE_PLUGIN_H_
