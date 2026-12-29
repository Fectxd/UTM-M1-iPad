# QEMU — patch series

Pin: `QEMU_SRC` in `../sources` (utmapp/qemu release tarball), after UTM's
own `../qemu-10.0.12-utm.patch`. Applied with `patch -p1` in name order by
`scripts/build_dependencies.sh` (`QEMU_ONLY`). All patches are ours; each
touches different files, so the order does not matter.

| Patch | Switch |
|---|---|
| 0101-utm-virtio-gpu-blob-alignment | — (pairs with `viogpu3d/0001`) |
| 0102-utm-hvf-16k-section-rounding | — |
| 0103-utm-balloon-free-reusable | — |
| 0104-utm-virtio-multitouch-windows | — |
| 0105-utm-spice-async-present | `UTM_SPICE_SYNC=1` restores the blocking path |
| 0106-utm-hvf-halt-poll | `UTM_HALT_POLL_US` (Settings, default 0) |
| 0107-utm-usbredir-uas-without-streams | — (USB 3 drives on the USB 3.0 controller) |
