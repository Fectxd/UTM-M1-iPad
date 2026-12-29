# viogpu3d (Windows display driver) — patch series

Built by `.github/workflows/viogpu3d.yml`: fetch upstream at `UPSTREAM`'s
`COMMIT`, `git am` every `*.patch` here in name order, build with upstream's
MSBuild project (INF generated from source, catalog signed with the
`build/VirtIOTestCert` test certificate), package the user-mode drivers:
Triton built from `patches/triton` (input `umd: triton`, the default) or
the binaries of `UMD_PACKAGE` (input `umd: v0.6`). Venus Vulkan and the
WOW64 Direct3D DLL always come from `UMD_PACKAGE`.

| Patch | Origin | Drop when |
|---|---|---|
| 0001-upstream-pr25-honour-blob-alignment | [utmapp/viogpu-wddm#25](https://github.com/utmapp/viogpu-wddm/pull/25) | #25 is merged |
| 0002-upstream-pr23-msi-x | [utmapp/viogpu-wddm#23](https://github.com/utmapp/viogpu-wddm/pull/23) | #23 is merged |
| 0003/0004-upstream-pr30-* | [utmapp/viogpu-wddm#30](https://github.com/utmapp/viogpu-wddm/pull/30) | #30 is merged |
| 0005-0009-upstream-pr31-* | [utmapp/viogpu-wddm#31](https://github.com/utmapp/viogpu-wddm/pull/31) (hardware cursor; 0005/0008 adapted to #30) | #31 is merged |
| 0101-utm-vidmm-16k-placement | UTM M1 iPad fork | upstream aligns VidMm placements |
| 0102-utm-flip-fifo-queue-knob | UTM M1 iPad fork | — |
| 0103-utm-independent-flip | UTM M1 iPad fork | upstream reports these caps |
| 0104-utm-flip-on-arrival | UTM M1 iPad fork (idea: fxgl/steamac#157) | — |
| 0105-utm-hw-cursor-default-on | UTM M1 iPad fork | — |

Numbering: `00xx` = borrowed upstream PRs (unchanged), `01xx` = our own
changes, one feature per patch, each with what / why / how it was verified
in its commit message.

## Updating upstream

1. Set `COMMIT` to the new upstream commit.
2. Delete the `00xx` patches whose PR got merged.
3. Rebuild the series locally: extract upstream, `git am` the patches; fix
   only the patch that fails, then `git format-patch` it back here.
4. Run the workflow and test the package.

## Registry knobs

`HKLM\SYSTEM\CurrentControlSet\Services\VioGpu3D\Parameters\MaxQueuedFlips`
(DWORD 1..3, default 1) — the package ships `flip-queue-{1,2,3}.reg`.
`...\Parameters\FlipOnArrival` (DWORD, default 1) — `flip-on-arrival-off.reg`
restores the fixed vsync schedule.  `HWCursor` (adapter driver key, set to 1
by the INF) selects the host cursor.

Not taken yet: utmapp/viogpu-wddm#18 (display recovery after D3) conflicts
with #30's teardown changes.
Never change the INF `DriverVer` by hand: dxgkrnl fails AddDevice with
0xC0000182 (code 31) when it differs from the binaries' version resource.

## Installing a package

The artifact holds `viogpu3d\` (the package), `VirtIOTestCert.cer`,
`flip-queue-{1,2,3}.reg` and `PATCHES.txt` (the applied series). With test
signing on, import the certificate once into both `Root` and
`TrustedPublisher` (`certutil -addstore Root VirtIOTestCert.cer`, same for
`TrustedPublisher`), install the package, then reboot.
