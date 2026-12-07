# Windows

mpv runs `gpu-next` on Direct3D 11 (`gpu-api=d3d11`, D3D11VA decode; there is no `gpu-context`, d3d11 has only one) and draws into a host window the plugin creates behind the Flutter window. There is no platform view, so `HdrVideo` is a transparent box and the `viewId` of `attach` is ignored. The plugin is eligible on every supported Windows; it answers `eligibility` without probing.

## The host window

- Borderless, black, unowned and `WS_EX_NOACTIVATE`, and it returns `HTTRANSPARENT` from `WM_NCHITTEST`, so input always reaches Flutter. It is unowned because Windows always keeps an owned window above its owner.
- The plugin re-places it directly behind the Flutter window on every `WM_WINDOWPOSCHANGED` (and `WM_SIZE`, `WM_MOVE`, `WM_DPICHANGED`, show, minimize) and mirrors the Flutter window's topmost state.
- The first `attach` creates it and a later one reuses it. A `detach` whose output cleared destroys it; one that timed out hides it and keeps it for the life of the app, no longer following the owner, since a hidden HWND is still a valid mpv target.
- While a player is attached the Flutter window is made see-through, so the video shows under Flutter's chrome and overlays. The plugin turns on DWM blur-behind with an empty region (`DwmEnableBlurBehindWindow` with `CreateRectRgn(0, 0, -1, -1)`) on the top-level window; `detach` turns it off again. `DwmExtendFrameIntoClientArea` does not work: since Windows 8 the extended frame shows the caption colour, not what is behind the window. The app's route and scaffold must clear to `Colors.transparent` themselves.

## Attach and detach

`attach` follows the Apple order: `wid` (the host HWND as a decimal integer), then the options, then `vid=auto` last. The first refused write stops the sequence and replies `attach-failed`, naming it, which is `refused` in Dart; a host window or transparency that could not be set up replies `host-failed`, which is `unavailable`. The host and the transparency stay after a failed attach: the Dart side always detaches, and that detach cleans up. `awaitVideoOutput` polls for 2 seconds with the Apple rules, and `detach` writes `vid=no` and waits up to 3 seconds for `current-vo` to clear before the host window goes away. There is no platform view to wait for, so an attach started while the window is minimized does not time out.

## Window messages

The plugin registers one top-level window-proc delegate (`RegisterTopLevelWindowProcDelegate`), which the stock runner template reaches through `HandleTopLevelWindowProc`. It never consumes a message. It keeps the host aligned, sends display events, and runs its shutdown on `WM_DESTROY`, before the runner's own teardown stops the engine. No app code is needed.

Because it is one delegate among others, it no longer sees top-level messages ahead of Flutter and every other plugin. A windowing plugin whose delegate runs first and consumes `WM_WINDOWPOSCHANGED`, `WM_SIZE` or `WM_MOVE` leaves the host misaligned. Plugin delegates run in registration order, which is alphabetical.

The template registers plugins before it parents the view under the top-level window, while the view still sits under `HWND_MESSAGE`. The plugin therefore resolves the top-level window lazily, from the first message its delegate receives or `GetAncestor(view, GA_ROOT)` at the first call, never at registration. Replies from the worker thread wake the platform thread through a message-only window the plugin owns, so they never depend on that resolution.

Every mpv call runs on one worker thread, in arrival order, because attach and the polls block on purpose. Method channel results, the host window, DWM and the event sink stay on the platform thread.

## Display events

`controller.display` reports `edrHeadroom`, `potentialHeadroom` and `screenName` for the monitor holding the window, sent on listen, on `WM_DISPLAYCHANGE` (which includes Windows HDR being toggled), on `WM_DPICHANGED`, and when a move lands the window on another monitor. Closing the window mid-playback detaches inside `WM_DESTROY`.

## The libmpv build

`media_kit_hdr_libs_windows` ships a current shinchiro/mpv-winbuild-cmake build (mpv 0.42) instead of media_kit's mpv 0.36, which is too old for `gpu-next` HDR output on d3d11. Its README covers the pin, the GPLv3 consequence of the statically linked FFmpeg, and bumping it.
