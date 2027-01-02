# virglrenderer (Neptune host) — patch series

Pin: `VIRGLRENDERER_REPO` / `VIRGLRENDERER_COMMIT` in `../sources`
(utmapp/virglrenderer). Applied with `git apply` in name order by
`scripts/build_dependencies.sh` (`QEMU_ONLY`).

| Patch | Origin | Switch | Drop when |
|---|---|---|---|
| 0001-upstream-steamac-0029-release-pending-pipelines | fxgl/steamac `neptune-patches/0029` | — | in utmapp/virglrenderer |
| 0002-upstream-steamac-0031-render-server-keep-socket | fxgl/steamac `neptune-patches/0031` | — | in utmapp/virglrenderer |
| 0003-upstream-2fd61401-fence-attach-double-close | utmapp/virglrenderer `dev/neptune-next` 2fd61401 | — | pin includes it |
| 0004-upstream-08ab2102-keep-fence-channel-end | utmapp/virglrenderer `dev/neptune-next` 08ab2102 | — | pin includes it |
| 0005-upstream-14f3bbb2-retired-fence-free | utmapp/virglrenderer `dev/neptune-next` 14f3bbb2 | — | pin includes it |
| 0006-upstream-8cb12bbf-bad-fence-record | utmapp/virglrenderer `dev/neptune-next` 8cb12bbf | — | pin includes it |
| 0007-upstream-e2507308-settle-watches-at-teardown | utmapp/virglrenderer `dev/neptune-next` e2507308 (adapted to the pin's teardown) | — | pin includes it |
| 0101-utm-release-straggler-objects | ours | — | — |
| 0102-utm-update-subresource-pad | ours | — | — |
| 0103-utm-ring-qos-interactive | ours | `NPT_RING_QOS=interactive` (Settings) | — |
| 0104-utm-shared-open-tracking | ours (diagnostics, logs `utm-shared:`) | — | the opened-surface fd leak is fixed |

SteamAC is Apache-2.0; its patches are taken as published, split per file
into the two patches above.

0003-0007 come from UTM's unreleased Neptune branch (`dev/neptune-next`,
64 commits past the pin as of 2026-12-31): fence-channel descriptor
lifetime fixes and running deferred COM releases at context teardown,
taken while hunting an fd exhaustion after hours of use.  When the pin
moves to a commit of that branch, drop them.

0104 (2027-01-02) follows each texture a context opens from another
process's shared surface: the FD shm census showed every surface dwm opened
from another process still held by one fd after its exporter and virtio
resource were gone.  Its log says whether the guest ever released the
opened texture, and DXMT 0113 counts the opened textures still alive.
