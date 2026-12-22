# Releasing

The repository is a pub workspace of four published packages (`media_kit_hdr`, `media_kit_hdr_libs_macos`, `media_kit_hdr_libs_ios`, `media_kit_hdr_libs_windows`) and an unpublished `example/`. CI cannot exercise a GPU, an HDR display or a colour-managed Wayland compositor, so the device checks below are manual and gate every release.

## Bumping libmpv

### macOS and iOS

Both packages download the `video-hdr` xcframeworks from a release of https://github.com/getmydia/libmpv-darwin-build.

1. In the fork, rebase or change the patch (libplacebo, MoltenVK, the `wid` host patch), and build the `video-hdr` tarballs.
2. Run the Apple EDR smoke step (below) on the macOS tarball before tagging.
3. Tag and publish a release of the fork. Its tarballs are named `libmpv-xcframeworks_<tag>_<macos|ios>-universal-video-hdr.tar.gz`.
4. In `packages/media_kit_hdr_libs_macos/macos/Makefile` and `packages/media_kit_hdr_libs_ios/ios/Makefile`, set `MPV_XCFRAMEWORKS_VERSION` to the new tag (also in the trailing `# .../releases/tag/<tag>` comment on that line) and `MPV_XCFRAMEWORKS_SHA256SUM` to the tarball's `shasum -a 256`. The two packages may sit on different tags.
5. Delete the package's `.cache` and `Frameworks` directories, run `pod install` in the example's `macos/` or `ios/` (the podspec's `make` fetches the frameworks; an incremental build may skip it), rebuild, and run the device checks.

### Windows

`packages/media_kit_hdr_libs_windows/windows/CMakeLists.txt` pins a shinchiro/mpv-winbuild-cmake build, copied to a release of this repository, by URL, MD5 and SHA-256.

1. Pick a release of https://github.com/shinchiro/mpv-winbuild-cmake and its `mpv-dev-x86_64-<date>-git-<sha>.7z` asset (the plain `x86_64` build, not `-v3`, which needs AVX2).
2. Hash the download with `md5sum` and `sha256sum`.
3. Update `LIBMPV`, the date in `LIBMPV_URL`, `LIBMPV_MD5` and `LIBMPV_SHA256`. Both hashes must match or the build stops.
4. Upload the archive and its source as a `libmpv-source-<date>` release, as the package README's bump steps describe. The build downloads from there.
5. Delete `build/windows` in the example and rebuild. Check the licence note in the package README still holds (the statically linked FFmpeg decides it).

### Linux

Nothing to bump: the plugin uses the system libmpv. When an mpv release carries the gpu-next render parameter (client API 2.7), point the README's Linux requirement at it instead of a commit.

## The Apple EDR smoke step

The fork's CI runners have no usable Metal device, so this runs by hand on a Mac with an EDR display, unlocked and awake: `smoke/run.sh <tarball>` in the fork. It embeds the build in a window, plays a calibrated clip and must report `current-vo=gpu-next` and a PQ swapchain.

## Manual device checks

Run the example (`flutter run -d <device>`, then paste the path or URL of a PQ or HLG clip into the field) on each of these before the first publish and before any release that touches native code or a libmpv pin. Record the result in the release PR.

1. **EDR Mac.** The status bar shows headroom above 1.2 once a PQ clip plays (it should rise well past it on an XDR panel), and highlights go brighter than UI white. Drag the window to a second display and check the screen name and headroom update. Play an SDR clip and check it is not darker than in a texture-path player.
2. **iOS 16+ device.** HDR plays on the surface. The screen stays on past the auto-lock interval, locking pauses playback, and locking before the first frame plays no audio. On iOS 15 the example falls back to the texture (`osTooOld`).
3. **Windows HDR display.** With Windows HDR on, a PQ clip shows the headroom the display reports and the video moves and resizes with the window, minimizes and restores, and follows topmost. Closing the window mid-playback exits cleanly. With HDR output the screensaver does not start mid-playback.
4. **Colour-managed Wayland desktop in HDR mode.** The example reports `HDR surface` and the applied target `bt.2020 / pq, tagged`. Toggle HDR mid-playback: the surface is retagged without a fallback. Check an SDR output tonemaps without error, and that X11 (or a compositor without colour management) falls back to the texture with the matching ineligible reason. Run a debug build with `MEDIA_KIT_HDR_FORCE_ATTACH_FAIL=1` and check the example shows the texture fallback. CI runs the early-eligibility integration test under headless weston; on a desktop, `cd example && flutter test integration_test/linux_early_eligibility_test.dart -d linux` checks that `hdrSurfaceEligibility()` called before the first frame answers within 5 seconds.

Also confirm the duplicate-libmpv guard on a Mac and on Windows: `.github/scripts/duplicate_libmpv_guard.sh [macos|ios|windows]` builds a throwaway copy of the example with `media_kit_libs_video` added and expects the build to fail with the guard message.

## Publishing to pub.dev

Releases publish from CI only, never from a laptop. Each package publishes from its own tag, `<package>-v<version>`, for example `media_kit_hdr-v0.1.0` or `media_kit_hdr_libs_windows-v0.1.0`. Pushing one runs `.github/workflows/publish.yml`, which checks that the package's `pubspec.yaml` declares the tag's version and publishes it with an OIDC token from GitHub, in the `pub.dev` deployment environment. No pub.dev credential is stored in the repository.

Each package belongs to the project's verified pub.dev publisher, and its pub.dev admin page enables automated publishing from GitHub Actions with this repository (https://github.com/getmydia/media_kit_hdr), tag pattern `<package>-v{{version}}` and required environment `pub.dev`. A new package needs one manual publish first, because automated publishing can only be enabled on a package that exists; the four packages here were bootstrapped as `0.0.1-dev`.

For each release:

1. Set the package's `version`, bump each podspec's `s.version` to match, add its `CHANGELOG.md` entry, and raise the example's constraints if the release breaks them.
2. Run `flutter pub publish --dry-run` in each package, then the device checks above when the release touches native code or a libmpv pin.
3. Merge, then tag the merge commit and push the tag: `git tag media_kit_hdr-v0.1.0 && git push origin media_kit_hdr-v0.1.0`.
4. Publish the libs packages before `media_kit_hdr` when a release changes both, so its README's install instructions resolve.
5. Check the Publish run, and the version on `https://pub.dev/packages/<package>`.

## Releasing the media_kit_video fork

`forks/media_kit_video` is not published. Apps pin it by git tag, named `forks/media_kit_video/<upstream version>+<n>` (the first is `forks/media_kit_video/2.0.1+1`). Never name it `<package>-v<version>`: a tag of that shape triggers `publish.yml`.

Before tagging a change to the fork, on Linux under the Flutter version CI pins: run the example, play a clip that takes the texture path (`Video`), and check stdout for `H/W rendering with isolated EGL context.`. CI cannot check this; headless weston has no GPU EGL.

Drop the root override and `forks/` once an upstream release passes the checks in `PATCHES.md`'s "Retiring it".
