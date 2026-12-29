# virglrenderer (Neptune host) — patch series

Pin: `VIRGLRENDERER_REPO` / `VIRGLRENDERER_COMMIT` in `../sources`
(utmapp/virglrenderer). Applied with `git apply` in name order by
`scripts/build_dependencies.sh` (`QEMU_ONLY`).

| Patch | Origin | Switch | Drop when |
|---|---|---|---|
| 0001-upstream-steamac-0029-release-pending-pipelines | fxgl/steamac `neptune-patches/0029` | — | in utmapp/virglrenderer |
| 0002-upstream-steamac-0031-render-server-keep-socket | fxgl/steamac `neptune-patches/0031` | — | in utmapp/virglrenderer |
| 0101-utm-release-straggler-objects | ours | — | — |
| 0102-utm-update-subresource-pad | ours | — | — |
| 0103-utm-ring-qos-interactive | ours | `NPT_RING_QOS=interactive` (Settings) | — |

SteamAC is Apache-2.0; its patches are taken as published, split per file
into the two patches above.
