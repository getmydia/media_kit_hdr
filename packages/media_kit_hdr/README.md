# media_kit_hdr

HDR video output for [media_kit](https://pub.dev/packages/media_kit). `HdrVideo` renders mpv's `gpu-next` output on a native surface, so HDR content keeps its range on macOS, iOS, Windows and Linux (Wayland). Everywhere else, and on any machine that cannot host the surface, the app keeps media_kit_video's `Video`.

| Platform | Needs | Not eligible when |
| --- | --- | --- |
| macOS 12+ | `media_kit_hdr_libs_macos` | never |
| iOS 15+ | `media_kit_hdr_libs_ios` | below iOS 16 (`osTooOld`) |
| Windows 10+ | `media_kit_hdr_libs_windows` | never |
| Linux, Wayland | system libmpv with the gpu-next render API | X11 or XWayland (`notWayland`), no `wp_color_management_v1` (`noColorManagement`), no 10-bit EGL (`no10BitEgl`), older libmpv (`rendererUnavailable`) |
| Android, web | n/a | always (`unsupportedPlatform`) |

The package draws the picture only. Subtitles (other than mpv's own, with `libass: true`), controls and the fallback decision are the app's.

## Install

```yaml
dependencies:
  media_kit: ^1.2.6
  media_kit_video: ^2.0.1        # for the fallback `Video`
  media_kit_hdr: ^0.1.0

  # libmpv, one package per platform.
  media_kit_hdr_libs_macos: ^0.1.0
  media_kit_hdr_libs_ios: ^0.1.0
  media_kit_hdr_libs_windows: ^0.1.0
  media_kit_libs_android_video: ^1.3.8
  media_kit_libs_linux: ^1.2.1
```

Call `MediaKit.ensureInitialized()` in `main`, as for any media_kit app.

### One libmpv per platform

The `media_kit_hdr_libs_*` packages bundle the HDR builds of libmpv. They replace media_kit's own libs for that platform: depend on `media_kit_hdr_libs_<platform>` or on `media_kit_libs_<platform>_video`, never both. Both ship `Mpv.framework` or `libmpv-2.dll`, so the libs packages stop the build when they find the stock one. That includes the `media_kit_libs_video` umbrella, which pulls in all of them. The message is:

    media_kit_hdr_libs_<platform> and media_kit_libs_<platform>_video both ship libmpv; depend on only one (see the media_kit_hdr README).

Android keeps `media_kit_libs_android_video`. Linux has no libs package: `media_kit_libs_linux` links the system libmpv, and so does this plugin.

Each libs package carries its own license notices (GPLv3 on Windows, Apache-2.0 components on Apple). Read its README before shipping.

### Linux requirements

- libmpv client API 2.7 or newer (mpv master from `2a106158f` on), built with libplacebo. The surface needs the render API to accept `MPV_RENDER_PARAM_RENDERER` = gpu-next, which no mpv release has yet. With an older libmpv, `hdrSurfaceEligibility()` answers `rendererUnavailable`.
- A Wayland session whose compositor implements `wp_color_management_v1` with PQ and BT.2020, and 10-bit EGL.
- Build: `wayland-client`, `wayland-egl`, `egl`, `mpv` and `wayland-protocols` 1.41 or newer (Ubuntu 24.04 ships 1.45), plus `wayland-scanner`, found through pkg-config.

At runtime the plugin logs `[media_kit_hdr] eligibility surface=1 gpuNextRenderer=1 reason=none` once; that line is the quickest check of a packaged build.

## Use

```dart
final eligibility = await hdrSurfaceEligibility(); // never throws
if (!eligibility.eligible) { /* use media_kit_video's Video */ }

final player = Player();
final controller = HdrVideoController(player);
// Build HdrVideo(controller: controller) first: attach() waits for the
// platform view (macOS, iOS) or the widget's first rect (Linux).
final attach = await controller.attach();           // never throws
if (attach != HdrAttachResult.attached) { /* fall back */ }

await player.open(Media(path));
// ... wait for the source's tracks, then:
final start = await controller.awaitVideoOutput();   // polls up to 2 s
if (start != HdrOutputStart.started) { /* fall back */ }
controller.lost.then((_) { /* Linux: fall back */ });

// Teardown: detach first, dispose the player after.
await controller.detach();
await player.dispose();
```

[`example/`](https://github.com/getmydia/media_kit_hdr/tree/main/example) is a complete player that does this.

### Lifecycle rules

- **One controller per `Player`.** The widget keeps a global key owned by the controller, so moving `HdrVideo` between layouts does not recreate the native view.
- **Attach, then await, then decide.** `attach()` returns `attached`, `refused`, `unavailable`, `lost` or `cancelled`. `awaitVideoOutput()` returns `started`, `failed`, `timedOut` or `lost`; call it once the source's tracks are known (on Linux `started` also needs one presented frame). Fall back to `Video` on anything but `started`, and when `lost` completes.
- **Ignore results after dispose.** A slow `attach()` or `awaitVideoOutput()` can finish after the screen is gone. Compare against a session counter, as the example does.
- **Detach before disposing the Player.** `detach()` is idempotent, never throws and is bounded at 7 seconds. It takes the output out of the view while the host still exists; disposing the player first frees the mpv handle under it. On Linux with no live surface (never attached, or lost) it leaves mpv alone, so a texture fallback keeps its video.
- **Falling back keeps the player.** The same `Player` can move to a `VideoController` after `detach()`. Resume from `player.state.position` (`Media(path, start: position)`) when the output reloads.

### Errors and what to remember

Nothing throws, and the package persists nothing. `refused` means mpv or the compositor rejected an attach write, so this libmpv cannot run the surface as configured. On Windows and Linux the next attach is refused the same way, so an app may remember it for the running version; on macOS and iOS it costs this playback only. `unavailable` (no platform view in 5 seconds, no reply in 5 seconds, a missing plugin, `host-failed`, `window-gone`) and `timedOut` say nothing about the libmpv. `lost` (Linux: a failed swap or a lost EGL context after a good start) is not a refusal: nothing says the next surface would fail.

### Transparent route on Windows and Linux

On Windows mpv draws in a window behind Flutter's, and on Linux in a Wayland subsurface below Flutter's view. The video shows through wherever Flutter paints nothing, so the route, scaffold and every ancestor of `HdrVideo` must be transparent (`Colors.transparent`) while it shows, and nothing opaque may sit over the video rect. The plugin cannot do this for the app. macOS and iOS use a platform view and need nothing.

On Linux the plugin makes the `FlView` background transparent on the first HDR attach, and the view stays transparent afterwards.

On Windows the plugin is one top-level window-proc delegate among others, and needs the stock runner template, which forwards top-level messages to Flutter's plugin delegates. A windowing plugin whose delegate runs first and consumes `WM_WINDOWPOSCHANGED`, `WM_SIZE` or `WM_MOVE` leaves the video host misaligned.

### Options

`HdrVideoController(player, attachOptions: [...])` replaces `defaultHdrAttachOptions()`, which is what every attach writes after `wid` and before `vid=auto`. `setOption(name, value)` writes any other mpv property on the live surface, `setFit(HdrVideoFit.cover)` sets `panscan`, and `HdrVideo(fit: ...)` does the same from the widget.

The controller turns `target-colorspace-hint` on for PQ and HLG sources and off for SDR as the source's gamma becomes known. This is a correctness rule, not a preference: SDR renders too dark with it on. On Linux the plugin turns it into a colour target and a surface tag.

`controller.display` streams `HdrDisplayInfo`: EDR headroom and potential headroom on macOS, iOS and Windows; on Linux `hdr`, `transfer`, `primaries` and the output's luminances. On Linux `controller.appliedTarget()` returns the colour target the plugin last applied.

Debug builds on Linux accept `MEDIA_KIT_HDR_FORCE_ATTACH_FAIL=1` in the environment, which fails every attach before anything is created, to drive an app's fallback by hand. It is compiled out of release builds.

### Playback session rules

media_kit_video's `Video` keeps the screen awake while playing and pauses when the app goes to the background (`wakelock`, `pauseUponEnteringBackgroundMode`). `HdrVideo` replaces `Video`, so it carries the same two rules, with the same flags and defaults. Without them the screen auto-locks mid-video on iOS and the episode carries on as audio.

With either flag on, the widget owns a `PlaybackSessionPolicy` for its controller's player while it is mounted. The policy holds the screen wakelock while the player plays, and pauses on `paused` and `detached` (not `inactive` or `hidden`; desktop minimize reports `hidden`, so playback continues), and when playback starts while the app is already in the background. Nothing resumes on return. On iOS the GPU output also stops natively on backgrounding.

An app that keeps one player across several widgets or outputs should turn both flags off on `HdrVideo` and on `Video`, and own one `PlaybackSessionPolicy(player: ...)` per `Player` itself, so each rule has one implementation. `PlaybackSessionPolicy` takes `holdWakelock`, `pauseOnBackground`, and `deferPause` (return true to hold a background pause, for example during a source switch; it lands once the callback returns false). Dispose it with the player.

The wakelock is a process-wide count, `ScreenWakelockCounter.shared`, over `wakelock_plus`, so a superseded player releasing cannot turn the screen off under the one that replaced it. Every other wakelock user in the app should call `ScreenWakelockCounter.shared.acquire()` and `release()` rather than `wakelock_plus` directly, to share the count.

## How it works

- [macOS and iOS](doc/darwin.md)
- [Windows](doc/windows.md)
- [Linux](doc/linux.md)

## License

MIT. The libs packages bundle libmpv builds under their own licenses; see each package's README.

## Testing

`package:media_kit_hdr/testing.dart` exports `HdrSurfacePlatform`, the seam behind `HdrVideoController`. Implement it with a fake and pass it as `HdrVideoController(player, platform: fake)` in widget tests that run without the native plugin. It is for tests only.
