# Triton next — utmapp/mesa dev/neptune-next (`triton_next: true`)

The Windows-side counterpart of `patches/virglrenderer-next`: Triton built
from utmapp/mesa `dev/neptune-next` (`UPSTREAM`), which carries the guest
half of the host's newer protocol (ring submission, reply cut at its window
with the cut-reply flag, D3D back ends and workaround bits taken from the
capset, one kernel connection and paging queue per device, blt presents
ordered with monitored fences).  Built only when *Windows GPU driver* runs
with `triton_next: true`; the default package keeps `patches/triton` on
`neptune`.  viogpu-wddm has not moved since our pin, so the kernel driver
series is the same.

No patches: utmapp/mesa#20 (our `patches/triton` 0001/0002, the adaptive
present gate) does not apply to the reworked present path upstream, and was
a performance change.  The build tooling (`patches/triton/tools/ecwrap.c`)
and `UMD_VERSION` are shared with `patches/triton`.

Does not build as of 2027-01-02 (run 53190223996): the branch's new
`src/virtio/virtio-gpu/virtio_wddm_uapi.h` (used by `src/virtio/wddm`, which
Triton now links) is generated for GCC/clang (`__attribute__((packed))`),
while this workflow builds with MSVC.  Its escape tags and PCI ids also look
like the interface of a newer kernel driver than viogpu-wddm's `neptune`
pin (see the `akre` branches of utmapp/viogpu-wddm and utmapp/mesa), so the
guest side likely has to move together with a new KMD.  Kept for when that
settles.
