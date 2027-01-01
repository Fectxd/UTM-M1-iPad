# virglrenderer next — dev/neptune-next + our patches (`virgl_next: true`)

Experimental Neptune host, built only when *iOS quick build* runs with
`virgl_next: true` (`VIRGL_NEXT=1` for `scripts/build_dependencies.sh`).
The normal build keeps `patches/virglrenderer` on the pin and is untouched.
IPAs from this series are named `*-vnext`.

Pin: `VIRGLRENDERER_NEXT_COMMIT` in `../sources`: utmapp/virglrenderer
`dev/neptune-next` `8cb12bb` (2026-12-24), 64 commits past the normal pin
`dd0652b`.  The branch continues the pin linearly.  Among the 64:
robustness of the ring/fence/object lifetime (a ring freed only once no
ring waits on it, objects released only once no call still uses them,
bounded waits for rings and virtqueue seqnos, the releases still watching
a ring run when a context goes), the fence-channel and socket fixes we had
borrowed, capset reporting of the D3D back ends, and ring submission.

| Patch | Origin | Notes |
|---|---|---|
| 0001-upstream-steamac-0029-release-pending-pipelines | fxgl/steamac `neptune-patches/0029` | applies unchanged |
| 0101-utm-release-straggler-objects | ours | unchanged |
| 0102-utm-update-subresource-pad | ours | rebased onto upstream's payload bound check (3c5bdb35) |
| 0103-utm-ring-qos-interactive | ours | unchanged; `NPT_RING_QOS=interactive` |

Dropped from `patches/virglrenderer`: 0002 (SteamAC 0031 = upstream
a1dad337), 0003-0006 (these very commits), 0007 (our adaptation of
e2507308, now upstream in its original form).

Guest side: Triton stays on utmapp/mesa `neptune` 68b837c (2026-11-17).
The host's new features are advertised in the capset, so an older guest
should not use them; if the VM does not render with this host, that is the
first suspect (utmapp/mesa `dev/neptune-next` carries the matching guest).

Checked: the series applied in order to a clean `8cb12bb` gives exactly the
rebased tree, and `../debug/virglrenderer-diagnostics.patch` still applies.
