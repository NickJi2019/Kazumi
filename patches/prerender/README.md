# Pre-rendering native patches

Apply the matching patch in each native source checkout. Build libplacebo first
and link mpv against it. Configure media_kit Native Assets with a local library
directory containing the resulting platform bundle. In `pubspec.yaml`, use
the native asset hook settings below for a local build.

```yaml
hooks:
  user_defines:
    media_kit:
      source: local
      library-directory: /absolute/path/to/platform-bundle
```

| Target | Source | Base commit | Patch |
| --- | --- | --- | --- |
| Android | mpv | `c3ac7f39514c7f45bc38a18e66887240539ee33c` | `mpv.patch` |
| Android | libplacebo | `1dd022687b9ac1dd996855b51433bf770ae76aab` | `libplacebo.patch` |
| Desktop | mpv | `2a106158fb0ff3a2080dbb489c681fa5c2af488b` | `mpv-desktop.patch` |
| Desktop | libplacebo | `3f80346842d3d7a8fb82a51a444efa2b652dbc10` | `libplacebo-desktop.patch` |

On Android the local bundle also needs the JNI helper for the matching ABI.
The playback controller enables lookahead when libmpv exposes its options.
The default upstream media_kit bundles do not provide these options.
