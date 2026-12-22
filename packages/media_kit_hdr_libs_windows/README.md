# media_kit_hdr_libs_windows

Windows libmpv for [media_kit_hdr](https://github.com/getmydia/media_kit_hdr):
a current shinchiro/mpv-winbuild-cmake build (mpv 0.42) with gpu-next and
d3d11. It takes the place of media_kit's `media_kit_libs_windows_video`, whose
build ships mpv 0.36 (2023-09-24), too old for `gpu-next` HDR output on d3d11.
It bundles the same file names (`libmpv-2.dll` and the ANGLE DLLs) and sets
the same `MEDIA_KIT_LIBS_AVAILABLE` option, so media_kit and media_kit_video
find it as they find the stock package.

## Do not combine with media_kit's libs package

`media_kit_libs_windows_video` (directly, or through the
`media_kit_libs_video` umbrella) bundles its own `libmpv-2.dll`, and two copies
cannot coexist in one app. The CMake file stops the configure when that plugin
is in the app's `FLUTTER_PLUGIN_LIST`, with:

    media_kit_hdr_libs_windows and media_kit_libs_windows_video both ship libmpv; depend on only one (see the media_kit_hdr README).

On the other platforms keep media_kit's own libs packages
(`media_kit_libs_android_video`, `media_kit_libs_linux`).

## Where the library comes from

`windows/CMakeLists.txt` downloads `mpv-dev-x86_64-<date>-git-<sha>.7z` at
configure time, verifies its MD5 and SHA-256, and unpacks it into the build
directory. The file is built by https://github.com/shinchiro/mpv-winbuild-cmake
and downloaded from an unmodified copy in this repository's
`libmpv-source-<date>` release, because upstream deletes old releases. The
current pin is release `20261204`, mpv v0.42.0-248-g97f1d5071 (client API
2.7), the plain `x86_64` build (not `-v3`, which needs AVX2).

The archive layout matches the one media_kit's package used: `include/mpv/*.h`
and `libmpv-2.dll`, so the extract and include-flattening steps are unchanged.
The ANGLE archive (used by media_kit_video's GL path) is media_kit's.

## Bumping the version

1. Pick a release of shinchiro/mpv-winbuild-cmake and its
   `mpv-dev-x86_64-<date>-git-<sha>.7z` asset.
2. Download the asset and hash it: `md5sum` and `sha256sum`.
3. In `windows/CMakeLists.txt` update `LIBMPV`, the date in `LIBMPV_URL`,
   `LIBMPV_MD5` and `LIBMPV_SHA256`. Both hashes must match or the build stops.
4. Host the archive and the source of its DLL, which is GPLv3 (see NOTICE), from
   a checkout of this repository. Do it with the bump: the script reads the
   exact revisions from upstream's build logs, which GitHub deletes after 90
   days. The logs never name curl's, so first add it for the new date to
   `REVISIONS` in `tool/libmpv_source.py`; the comment there says how to find
   it. After a failed run, start again with a new empty directory.

       nix shell nixpkgs#{cmake,ninja,meson,gcc,pkg-config,cargo,git,xz,gh} \
         -c python3 tool/libmpv_source.py --work /some/empty/dir
       gh release create libmpv-source-<date> --latest=false \
         --title "libmpv source <date>" \
         --notes "Windows libmpv <date> and its corresponding source." \
         mpv-dev-x86_64-<date>-git-<sha>.7z \
         /some/empty/dir/libmpv-source-<date>.tar.xz

   Never delete one of these releases while an app that ships its DLL can still
   be downloaded.
5. Delete the app's Windows build directory (`build/windows`) and rebuild; the
   old archive is kept in the build directory until a hash stops matching.

## License

The package's own files are MIT (see `LICENSE`; `windows/CMakeLists.txt` and
the plugin stub derive from media_kit's MIT-licensed libs package).

## NOTICE

The downloaded `libmpv-2.dll` is GPL, not LGPL. shinchiro's `ffmpeg.cmake`
configures FFmpeg with `--enable-gpl --enable-version3`, so the combined
`libmpv-2.dll` is distributed under the GPL (version 3). mpv itself is built
without `-Dgpl=true`, but the statically linked FFmpeg decides the effective
license. Distributing an app with this library must follow GPLv3 terms for it,
which include offering the complete corresponding source. The build recipe is
not enough: it follows the branch heads of most packages. The source of each
pinned build is the `libmpv-source-<date>` release of
https://github.com/getmydia/media_kit_hdr/releases, for example
https://github.com/getmydia/media_kit_hdr/releases/tag/libmpv-source-20261204.
The macOS and iOS builds are separate.
