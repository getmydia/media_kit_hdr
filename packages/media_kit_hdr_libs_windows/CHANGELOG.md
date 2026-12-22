# Changelog

## 0.1.1

- Downloads libmpv from a copy in this repository's releases. Upstream deletes all but its newest 30 releases, after which clean builds of 0.1.0 fail. The library is the same file, checked against the same hashes.
- The source of the GPLv3 `libmpv-2.dll` is published next to it.

## 0.1.0

- Initial release: bundles the Windows HDR build of libmpv (mpv 0.42, gpu-next and d3d11) from shinchiro/mpv-winbuild-cmake, for use with `media_kit_hdr`. Downloaded at build time and checked against a pinned hash.
