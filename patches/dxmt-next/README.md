# DXMT next — 3Shain/dxmt main + UTM's iOS port + ours (`dxmt_next: true`)

Experimental DXMT series, built only when *iOS quick build* runs with
`dxmt_next: true` (`DXMT_NEXT=1` for `scripts/build_dependencies.sh`).
The normal build still uses `patches/dxmt` on utmapp/dxmt and is untouched.
IPAs from this series are named `*-next`.

Pin: `DXMT_NEXT_REPO` / `DXMT_NEXT_COMMIT` in `../sources`: 3Shain/dxmt main
`f9bff57` (2026-12-14), 347 commits past the July base (`73d42c5`) that
utmapp/dxmt is still on.  Applied with `git apply` in name order.

Why: upstream's work (D3D12/DXIL, tessellation fixes 5be53a7 / 583210c /
8377538 and the identity-swizzle fix 4cab557, which replaces our old 0001)
arrives here without waiting for utmapp/dxmt to rebase.  UTM's iOS port is
carried as borrowed patches instead.

| Patches | Origin | Notes |
|---|---|---|
| `0001-native-build-all-d3d-modules-into-a-single-libdxmt-n` | utmapp/dxmt 6fee0a6 |  |
| `0002-native-cross-process-shared-textures-and-win32-style` | utmapp/dxmt 8edbec6 | winemetal: call appended as 146 |
| `0003-dxmt-skip-nil-pipeline-draws-at-command-build-time` | utmapp/dxmt c719d4c | kept upstream's PreDraw(SkipResourceBinding) |
| `0004-d3d11-retry-failed-pso-with-integer-attachment-write` | utmapp/dxmt b2252bb |  |
| `0005-winemetal-retain-out-errors-crossing-the-boundary` | utmapp/dxmt cc080d0 | upstream already retains the error |
| `0006-native-typed-shader-output-variants-for-integer-rtvs` | utmapp/dxmt a2eff1b | kept with upstream's pixel_formats (D3D12 only); masks moved into `PixelShader` reflection |
| `0007-d3d11-name-shm-objects-for-app-sandbox` | utmapp/dxmt 2a2eca8 |  |
| `0008-build-key-dxmt-crossbuild-off-the-target-system` | utmapp/dxmt accc881 |  |
| `0009-build-lower-the-deployment-target-floor-to-macos-13-` | utmapp/dxmt be80e14 | also converts upstream's later std::format sites |
| `0010-airconv-target-metal-3-0-where-nothing-newer-is-need` | utmapp/dxmt 8a2d534 |  |
| `0011-native-target-ios-tvos-and-visionos` | utmapp/dxmt b601860 | iOS display description releases its profile; the iOS early return in `_WMTQueryDisplaySettingForLayer` sits outside upstream's `@autoreleasepool` |
| `0012-tests-add-a-native-offscreen-d3d11-smoke-suite` | utmapp/dxmt 20d9679 |  |
| `0013-dxmt-emulate-bc-textures-on-devices-without-hardware` | utmapp/dxmt 6b28417 | `Flag` is uint16_t upstream |
| `0014-airconv-emit-air-that-pre-metal-3-1-agx-compilers-ac` | utmapp/dxmt 64a284c |  |
| `0015-native-shared-texture-handle-version-2-with-a-placem` | utmapp/dxmt fb031fa |  |
| `0016-native-build-without-metal-spi-on-every-platform-but` | utmapp/dxmt 78e1a99 |  |
| `0017-dxmt-complete-an-occlusion-query-that-ends-in-a-draw` | utmapp/dxmt 4edefc3 |  |
| `0018-native-let-an-embedder-s-shared-memory-back-dynamic-` | utmapp/dxmt b75ff41 |  |
| `0019-d3d11-updatesubresource-into-staging-buffers-and-tex` | utmapp/dxmt b5e9e58 |  |
| `0020-native-take-the-embedder-contract-events-and-shm-fro` | utmapp/dxmt 44e865c | `Signal` keeps one device lock (upstream added its own); `cancelWin32Events` renumbered 139 → 147 |
| `0021-native-drop-the-private-symbols-on-macos-too` | utmapp/dxmt b94a87f |  |
| `0022-native-gate-logic-ops-on-their-own-dxmt-no-logic-op-` | utmapp/dxmt 0d765e7 |  |
| `0023-native-use-the-microsoft-x64-calling-convention-on-x` | utmapp/dxmt 014a322 |  |
| `0024-d3d11-track-all-32-vertex-buffer-slots` | utmapp/dxmt 6fa6ab8 |  |
| `0025-dxmt-add-a-stretch-blit-pass` | utmapp/dxmt b605df0 | only the stretch-blit context; upstream moved the clear helpers |
| `0026-subprojects-take-directx-native-with-the-context-bli` | utmapp/dxmt a1373e4 |  |
| `0027-native-export-d3d11-context-blt` | utmapp/dxmt ecbd028 |  |
| `0028-d3d11-report-a-typed-uav-store-for-b8g8r8a8-unorm` | utmapp/dxmt ab0f39d |  |
| `0029-d3d11-report-no-typed-uav-load-for-b8g8r8a8-unorm` | utmapp/dxmt dd6af89 |  |
| `0030-native-export-d3d11-fence-signal` | utmapp/dxmt b1b945d |  |
| `0031-d3d11-make-a-buffer-view-shader-writable-only-in-a-f` | utmapp/dxmt 0df22f6 |  |
| `0100-winemetal-ios-fixes-for-call-sites-upstream-added-af` | ours | call sites upstream added after the port's base: `out_handle()` in newLibraryWithSource, iOS 17 guards (mesh descriptor `supportIndirectCommandBuffers`, ICB `supportDynamicAttributeStride` and bind counts; `MTLLanguageVersion3_1`) |
| `0101`–`0111` | ours, same as `patches/dxmt` | see `../dxmt/README.md`; 0107 ported to `IOHelper` / `ClearRTV`, 0108 rebased onto `d3d11.maxTessFactor` |

Skipped: utmapp/dxmt `92850a6` (R32Sint caps on Mac2) is already upstream.
`0001-upstream-3shain-4cab557` of `patches/dxmt` is not needed (upstream).

Checks done while rebasing: every winemetal `UNIX_CALL(n)` (all 135, found
by their enclosing function) names the function in slot n of both unix call
tables (148 entries) -- a port call that merged cleanly still carries UTM's
number, and a wrong slot runs another call's code (first test build: the
fence release sent a device selector to an event and UTM aborted); the series applied in order to a
clean `f9bff57` gives exactly the rebased tree.

Tessellation: Settings > UTM > Tessellation sets `UTM_MESH_MODE=4`
(factor <= 8); off leaves 0108's default (mode 1, tessellation draws
skipped).  The switch works with either series, but only this one carries
upstream's mesh-pipeline tessellation fixes.

Refresh: rebase `next` (UTM port, `git cherry-pick -x`) and `next-ours` onto a
newer 3Shain main, then regenerate with `git format-patch --zero-commit`.
