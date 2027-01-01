# patches/ — pinned upstream + patch series

Every component we change is built as **pinned upstream + a series of
patches**, so upstream updates can be taken by bumping the pin and fixing
only the patch that no longer applies.

| Directory | Upstream (pin) | Applied by |
|---|---|---|
| `dxmt/` | 3Shain/dxmt `DXMT_COMMIT` in `sources` (UTM's iOS port is patches 0001–0031) | `scripts/build_dependencies.sh` (`patch_dxmt`, both build paths) |
| `qemu/` | `QEMU_SRC` tarball in `sources` (after UTM's `qemu-10.0.12-utm.patch`) | `scripts/build_dependencies.sh` (`QEMU_ONLY`) |
| `virglrenderer/` | utmapp/virglrenderer `VIRGLRENDERER_COMMIT` in `sources` | `scripts/build_dependencies.sh` (`QEMU_ONLY`) |
| `virglrenderer-next/` | utmapp/virglrenderer `dev/neptune-next`, `VIRGLRENDERER_NEXT_COMMIT` in `sources` | same, only with `VIRGL_NEXT=1` (ios-quick `virgl_next`) |
| `viogpu3d/` | utmapp/viogpu-wddm, `viogpu3d/UPSTREAM` | `.github/workflows/viogpu3d.yml` |
| `triton/` | utmapp/mesa `neptune`, `triton/UPSTREAM` | `.github/workflows/viogpu3d.yml` |

A maintenance guide in Chinese (building, switches, logs, open issues) is
`docs/维护手册.md`.

`debug/` holds diagnostics (extra logs) that only a debug build applies
(*iOS quick build* with `debug: true`); see `debug/README.md`.

The flat `*.patch` files next to this README (`qemu-10.0.12-utm.patch`,
`glib-*.patch`, …) are UTM upstream's own and stay as they are.

## Rules

- Patches apply in file-name order. `00xx` = borrowed, unchanged, from an
  upstream pull request or another project (the header names the source and
  when to drop it); `01xx` = our own changes, **one feature per patch**.
- Each patch starts with a header: what it changes, why, and since when it
  is in the build (or how it was verified).
- A failing patch stops the build; the git-cloned sources (DXMT,
  virglrenderer) are reset to the pin before patching.
- New change: add the next `01xx` patch. Fix to an existing feature: amend
  that feature's patch.
- Upstream update: bump the pin, delete `00xx` patches that got merged,
  re-apply the series on the new pin, fix only what fails.

## The app and its Swift packages

The UTM app itself is this repository: `ios-atomic` is upstream UTM
(v5.0.9-2) plus one commit per feature. The two Swift packages UTM pulls
are kept the same way, as fork branches pinned in `Package.resolved`:

| Package | Fork branch | Upstream base | Our commits |
|---|---|---|---|
| CocoaSpice | Fectxd/CocoaSpice `utm-ios` | utmapp/CocoaSpice `e239fab` | direct scanout present; display upscalers |
| QEMUKit | Fectxd/QEMUKit `main` | utmapp/QEMUKit `0a62428` | qmpExecute for raw QMP commands |

To take an upstream update, rebase the branch onto the new upstream commit
(one feature per commit), then update the revision in `Package.resolved`.
The histories before this layout are kept as `archive/*-2026-12-29` tags.
