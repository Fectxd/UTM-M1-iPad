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

Guest side: does NOT work with the Triton we ship (utmapp/mesa `neptune`
68b837c).  Tested 2027-01-02: every Neptune context fails at once with
`failed to suballocate <huge> bytes from the temp pool` / `dispatch error
for cmd_type=0x02000000` -- the wire changed incompatibly.  Usable only with
a Triton from utmapp/mesa `dev/neptune-next` (see `../triton-next`, which does
not build with our MSVC workflow yet).

Checked: the series applied in order to a clean `8cb12bb` gives exactly the
rebased tree, and `../debug/virglrenderer-diagnostics.patch` still applies.
