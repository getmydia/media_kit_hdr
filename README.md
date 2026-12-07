# media_kit_hdr

HDR video output for [media_kit](https://pub.dev/packages/media_kit). It renders mpv's gpu-next output on a native surface so HDR content keeps its range on macOS, iOS, Windows and Linux (Wayland). Any media_kit app can use it, and falls back to media_kit_video's `Video` where the surface cannot run. It was extracted from a production media player.

| Package | What it is |
| --- | --- |
| [`media_kit_hdr`](packages/media_kit_hdr) | The Dart API (`HdrVideo`, `HdrVideoController`, `hdrSurfaceEligibility`) and the native plugin for all four platforms. Start with its README. |
| [`media_kit_hdr_libs_macos`](packages/media_kit_hdr_libs_macos) | HDR-capable libmpv for macOS (replaces `media_kit_libs_macos_video`). |
| [`media_kit_hdr_libs_ios`](packages/media_kit_hdr_libs_ios) | The same for iOS. |
| [`media_kit_hdr_libs_windows`](packages/media_kit_hdr_libs_windows) | HDR-capable libmpv for Windows. |
| [`example/`](example) | A minimal player: `HdrVideo` where eligible, `Video` otherwise. |

Linux has no libs package: it uses the system libmpv, which needs the gpu-next render API (client API 2.7).

Docs: [package README](packages/media_kit_hdr/README.md), [macOS and iOS](packages/media_kit_hdr/doc/darwin.md), [Windows](packages/media_kit_hdr/doc/windows.md), [Linux](packages/media_kit_hdr/doc/linux.md), [releasing](RELEASING.md).

## Patched media_kit_video

`forks/media_kit_video` is `media_kit_video` 2.0.1 with local patches. On macOS and iOS its podspecs recognise the `media_kit_hdr_libs_*` packages, so the real plugin is built rather than a stub that leaves every texture `Video` black. On Linux it renders on the GPU under Flutter 3.50 and later (upstream finds no current EGL context there and falls back to CPU rendering on the UI thread), it no longer frees a video output while a software redraw is still queued for it, and it reports the rendering path it chose in the mpv property `user-data/media-kit/render`. The workspace uses it through the root `dependency_overrides`, so the example's `Video` fallback gets the fix. It is not published. An app takes it with a git override, pinned to the latest `forks/media_kit_video/*` tag:

```yaml
dependency_overrides:
  media_kit_video:
    git:
      url: https://github.com/getmydia/media_kit_hdr
      path: forks/media_kit_video
      ref: forks/media_kit_video/2.0.1+2
```

What each patch does, and when to drop the fork, is in [PATCHES.md](forks/media_kit_video/PATCHES.md).

## Development

The repository is a pub workspace: `flutter pub get` at the root resolves everything. `flutter test` in `packages/media_kit_hdr` runs the Dart tests; the native tests run through the example's `RunnerTests` (Apple), the Windows GoogleTest suite and the Linux ctests (see [Linux](packages/media_kit_hdr/doc/linux.md#building)).

## License

MIT. The libs packages download libmpv builds under their own licenses; see each package's README.
