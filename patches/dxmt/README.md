# DXMT (Direct3D 11 → Metal) — patch series

Pin: `DXMT_REPO` / `DXMT_COMMIT` in `../sources` (utmapp/dxmt main
`0df22f6`, 2026-12-17; UTM's fork stays on 3Shain `73d42c5`, July 2026). Applied with
`git apply` in name order by `scripts/build_dependencies.sh` (`DXMT_ONLY`),
cached in `ios-quick.yml` by the hash of these files.

| Patch | Origin | Switch | Drop when |
|---|---|---|---|
| 0001-upstream-3shain-4cab557-identity-swizzle | 3Shain/dxmt 4cab557 (fix for issue #273; replaces the #272 patch) | — | utmapp/dxmt takes it |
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

## 3Shain/dxmt upstream

utmapp/dxmt is based on 3Shain `73d42c5`; 3Shain main is 347 commits
further (2026-12), mostly D3D12/DXIL and correctness fixes.  A trial merge
conflicts in 16 files (airconv, dxmt_context, winemetal thunks).  Worth
taking first, as borrowed patches: the tessellation fixes in airconv (quad
domain workload count, mesh workgroup count, packed payload) -- relevant
to the M1 mesh-pipeline guard (0108).
