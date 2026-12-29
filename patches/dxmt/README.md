# DXMT (Direct3D 11 → Metal) — patch series

Pin: `DXMT_REPO` / `DXMT_COMMIT` in `../sources` (utmapp/dxmt). Applied with
`git apply` in name order by `scripts/build_dependencies.sh` (`DXMT_ONLY`),
cached in `ios-quick.yml` by the hash of these files.

| Patch | Origin | Switch | Drop when |
|---|---|---|---|
| 0001-upstream-pr272-mask-mode-src-swizzle | 3Shain/dxmt#272 (closed; issue #273) | — | upstream fixes #273 |
| 0101-utm-ios-thread-qos | ours | — | — |
| 0102-utm-ios16-shader-atomic-gate | ours | — | iPadOS 16 support ends |
| 0103-utm-ios16-native-bc-report | ours | `UTM_NATIVE_BC_ACTIVE` (set by UTM) | iPadOS 16 support ends |
| 0104-utm-immutable-late-upload | ours | — | — |
| 0105-utm-device-teardown-wait | ours | — | upstream orders device teardown |
| 0106-utm-memory-headroom-guard | ours | — | — |
| 0107-utm-a8-render-via-r8 | ours | `UTM_A8_SOLID` (diagnostic) | upstream renders A8 on Apple GPUs |
| 0108-utm-mesh-pipeline-guard | ours | `UTM_MESH_MODE` (default 1) | M1 mesh pipelines are safe |
| 0109-utm-bc-compact-astc | ours | `UTM_BC_COMPACT`, `UTM_BC_ASTC` | — |
| 0110-utm-gpuerr-cpu-signal | ours | — | — |
| 0111-utm-elide-load | ours | `UTM_ELIDE_LOAD` (opt-in) | — |

The series was split from the former single `dxmt-a8-ios.patch`; applied in
order it gives the same tree, minus two leftover lines of an earlier
debug-counter removal (a stray `if` in `~DeviceTexture` and a blank line).
