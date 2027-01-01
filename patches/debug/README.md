# patches/debug — diagnostics, off in normal builds

Instrumentation we used while hunting problems, kept here so it can be
switched back on instead of being rewritten. Normal builds never apply it
(several hooks cost CPU on hot paths).

**Debug build:** run *iOS quick build* with `debug: true`. The workflow then
sets `UTM_DEBUG_PATCHES=1` (`scripts/build_dependencies.sh` applies the
component files below after each series) and applies
`utm-app-diagnostics.patch` to the app. The IPAs are named `*-debug`.

| File | Applies after | What it logs |
|---|---|---|
| `dxmt-diagnostics.patch` | `patches/dxmt` | utm-ft, utm-gpu, utm-pass (`UTM_PASS_DUMP=1`), utm-pace (`UTM_FPS_LIMIT`), utm-live, utm-shm, utm-tess, utm-gsdraw, utm-a8up |
| `dxmt-next-diagnostics.patch` | `patches/dxmt-next` (`dxmt_next: true`) | the same as `dxmt-diagnostics.patch`, re-derived on the next series |
| `qemu-diagnostics.patch` | `patches/qemu` | utm-vgpu virtio-gpu stats |
| `virglrenderer-diagnostics.patch` | `patches/virglrenderer` | utm-zc, utm-qos |
| `utm-app-diagnostics.patch` | app sources | Neptune profiler (`NPT_DEBUG=profile`), MEM / MEM regions |

Each file's header describes the logs. When a series patch changes code a
diagnostic hooks into, refresh the diagnostic (re-derive it on top of the
series) so it keeps applying; the build stops if it does not.

Diagnostics that are cheap and once-only stay in the series itself
(utm-tess once, utm-a8 configurations, utm-gs PSO creation, utm-mem
every 64 MB, utm-gpuerr, utm-elide counts).
