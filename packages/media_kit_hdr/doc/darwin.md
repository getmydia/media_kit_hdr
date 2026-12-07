# macOS and iOS

On both platforms every file plays through mpv's `gpu-next` in a platform view, not through media_kit's texture. libplacebo renders over Vulkan (MoltenVK) into a Metal layer that the system composites with EDR, so HDR highlights go brighter than UI white on a screen with headroom, and libplacebo tonemaps to SDR on one without. `HdrVideo` is an `AppKitView` (macOS) or `UiKitView` (iOS) for the `media_kit_hdr/surface-view` platform view type, on a black `ColoredBox`.

The native side is one Swift source for both, in `darwin/media_kit_hdr/` (both a podspec and a `Package.swift`; the libs packages are CocoaPods-only). `MediaKitHdrPlugin` is the class the generated registrant calls and keeps itself alive as the platform view factory. `MpvSurfacePlugin` talks to libmpv through the player's handle (symbols resolved at runtime through `dlsym`, so the plugin never links a libmpv). `MpvHostView` is the layer-backed view mpv embeds its own view into; its `+iOS` and `+macOS` files hold what UIKit and AppKit do differently, with whole-file `#if os()` guards so SwiftPM can compile every file for both.

## Attach and detach

- `attach` writes `wid` (the host view's pointer), then the options (`defaultHdrAttachOptions()`), then `vid=auto` last, because mpv creates the output when `vid` turns on and reads everything else at that moment. The list restores mpv's own defaults for the quality options media_kit lowers for its texture (`hdr-compute-peak=no` degrades HDR tone mapping). mpv refusing `wid` or `vid` fails the attach (`attach-failed`, `refused` in Dart); a refused option is only logged. No reply in 5 seconds is `unavailable`.
- `awaitVideoOutput` runs once the source's tracks are known and polls for up to 2 seconds. Once `track-list` lists a video track it answers `started` when `current-vo` is set, and `failed` once mpv deselects the video track (`vid` reads `no`, or no video entry is selected, which is how mpv gives up on an output that failed to initialize). A list with tracks but no video (audio only) answers `started` at once. Neither answer by the deadline, including a track list still empty, is `timedOut`.
- `detach` sets `vid=no` and waits for `current-vo` to clear, so the output is gone while the host view still exists. The plugin gives up after 3 seconds; if the output is still there it keeps the host views alive for good, since mpv may still reach them. The Dart side waits for the reply for at most 7 seconds: the plugin's serial queue may hold an `awaitVideoOutput` (2 seconds) ahead of the detach's own wait (3 seconds), and giving up sooner would free the mpv handle while the queue still reads it. A host view leaving its window without a detach (hot restart, an error path) detaches from `viewWillMove(toWindow: nil)`.
- Every mpv call runs on one serial background queue, in arrival order, and replies hop back to the main thread, so a blocking mpv never stalls the UI.

## Colour

`target-colorspace-hint` starts off, and the controller turns it on once `videoParams` reports a PQ or HLG source, so only HDR gets the PQ or HLG swapchain that the system composites with EDR. SDR must keep it off: with it on, libplacebo picks MoltenVK's BT.709 swapchain, which tags the layer `kCGColorSpaceITUR_709`, and ColorSync decodes that with a pure 2.4 power. Mid grey comes out 11% and shadows 60% darker than on the sRGB swapchain mpv uses with the hint off. The switch reconfigures the output while the first frame is still paused.

## The EDR commit tick

MoltenVK sets the layer's PQ colorspace, EDR metadata and `wantsExtendedDynamicRangeContent` on mpv's VO thread, which has no run loop, so Core Animation does not reliably send them to the window server: the layer reads back as EDR in-process while the system never raises the screen's headroom, and PQ highlights clip at SDR white. The plugin's once-a-second tick calls `MpvHostView.commitEdrState`, which turns the flag off and on again from the main thread whenever a layer's EDR state changed (setting the same value again does nothing; Core Animation only sends a change). Without it the headroom stayed at 1.2 in three runs out of three on an M2 Pro XDR panel; with it, it rose past 5.

## Input and focus

mpv's embedded view overrides `mouseDown` and accepts first responder, so `MpvHostView.hitTest` returns nil: every click over the video goes to Flutter, which owns the player's gestures. A host view leaving its window while it or mpv's view holds focus hands focus back to the Flutter view. mpv also sets the Dock icon to its own each time its mac output configures, unless `MPVBUNDLE=true`; an app that cares sets its icon before any player exists.

## Display events

`controller.display` reports the window's screen and its `edrHeadroom` and `potentialHeadroom`, sent on listen, on the platform's screen notifications (macOS: the host view's `viewDidMoveToWindow` and `didChangeScreenNotification`), and, while any host view is attached, whenever the once-a-second re-read finds a change larger than 0.01.

## iOS backgrounding

`BackgroundSuspension` subscribes to the `UIApplication` lifecycle notifications itself and stops the GPU output natively on backgrounding, since `didEnterBackground` can arrive before Dart sees `paused`. The Dart-side `PlaybackSessionPolicy` pauses playback; it does not replace this.

## The libmpv build

Stock libmpv cannot embed `gpu-next` on macOS: its mac output ignores `wid` and opens a window of its own. `media_kit_hdr_libs_macos` and `media_kit_hdr_libs_ios` therefore ship the `video-hdr` build from https://github.com/getmydia/libmpv-darwin-build: mpv 0.42 with FFmpeg 8, libplacebo with static shaderc, MoltenVK linked directly (no Vulkan loader), and a patch that makes `wid` an `NSView` host (on iOS, `gpu-context=moltenvk` rendering into a `CAMetalLayer`). The `video-hdr` frameworks add about 28 MB to a macOS app over media_kit's stock build (73.5 MB of macOS slices against 44.8 MB). The libs READMEs list the Apache-2.0 notices an app must show. See `RELEASING.md` at the repository root for bumping it.
