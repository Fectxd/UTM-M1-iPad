# Triton (Neptune Direct3D UMD, Mesa) — patch series

Built by the `triton` job of `.github/workflows/viogpu3d.yml` (input
`umd: triton`) on a `windows-11-arm` runner: fetch upstream at `UPSTREAM`'s
`COMMIT`, `git am` every `*.patch` here in name order, build
`neptune_umd.dll` twice with meson (arm64 and arm64ec), stitch them behind
the ARM64X forwarder with upstream's `tools/make-arm64x.bat`. The
`viogpu3d` job then packages the three files instead of the v0.6 ones (the
WOW64 `neptune_umd_x86.dll` stays v0.6).

| Patch | Origin | Drop when |
|---|---|---|
| 0001-upstream-pr20-present-gate-killswitch | [utmapp/mesa#20](https://github.com/utmapp/mesa/pull/20) commit 1 | #20 is merged |
| 0002-upstream-pr20-adaptive-present-gate | [utmapp/mesa#20](https://github.com/utmapp/mesa/pull/20) commit 2 | #20 is merged |

Numbering as in `patches/viogpu3d`: `00xx` borrowed upstream PRs
(unchanged), `01xx` our own changes, one feature per patch.

PR #20 gates windowed D3D11 presents adaptively instead of waiting for the
fence every frame; `NPT_PERF=no_adaptive_present_gate` (see `npt_env.c`)
turns it off for A/B tests.

## Build notes

- `UMD_VERSION` must equal the viogpu3d INF `DriverVer`; the workflow fails
  otherwise (a mismatch makes dxgkrnl fail AddDevice, code 31).
- `tools/ecwrap.c` is ours: meson passes `/MACHINE:ARM64` to lib and link,
  ARM64EC objects need `/MACHINE:ARM64EC` (LNK1392), and meson only accepts
  an MSVC static linker named `lib.exe`, so a compiled stand-in is put first
  on `PATH` for the EC build only.
- The product version reads `100.6.101.58000 (git-<upstream pin>)`; the INF
  header and `PATCHES.txt` in the package list the applied patches.

## Updating upstream

1. Set `COMMIT` to the new `neptune` commit; keep `UMD_VERSION` in step with
   upstream viogpu-wddm `build/Driver.RHEL.props`.
2. Delete the `00xx` patches whose PR got merged.
3. Fix only the patch that fails to apply (`git am`, resolve,
   `git format-patch` it back here), then run the workflow.
