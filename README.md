# UTM for M1 iPad — Windows on ARM with D3D11 GPU acceleration

**[English](#english) · [中文](#中文)**

---

<a id="english"></a>

## English

A fork of [UTM](https://github.com/utmapp/UTM) tuned for running **Windows 11 ARM64 with Direct3D 11
acceleration** on an **Apple M1 iPad** under **iPadOS 16** with Hypervisor.framework (UTM-HV).

Upstream UTM's 3D stack (QEMU virtio-gpu + virglrenderer **Neptune** + **DXMT** + the `viogpu3d`
Windows driver) is developed and tested on macOS. On an M1 iPad running iPadOS 16.3 it rendered
garbage, asserted inside Metal and **panicked the whole iPad**. This fork fixes those problems one
layer at a time and adds what daily use on an iPad needs (memory, battery, pen, keyboard).

> Reference device: iPad Air 5 (M1, 8 GB), iPadOS 16.3, Dopamine jailbreak, UTM-HV (`-accel hvf`),
> guest: Windows 11 ARM64 with UTM guest tools.

### Download

[**Releases**](https://github.com/Fectxd/UTM-M1-iPad/releases): the latest stable build is
`m1ipad-2026.12.25-5ddf239`. Each release contains:

| File | What it is |
| --- | --- |
| `UTM-HV-*.ipa` | UTM (Hypervisor build). Install with TrollStore or a jailbreak. |
| `viogpu3d-arm64-blobalign2-testsigned.zip` | Display driver: virtio-gpu 3D / D3D11 (Neptune), 16 KB-aligned, test-signed |
| `utmpen-arm64.zip` | Apple Pencil service (UTMPen) + battery driver (simbatt), run `install.bat` |
| `vioinput-arm64-testsigned.zip` | virtio input driver for native multi-touch, test-signed |

Builds newer than the latest release come from GitHub Actions and are experimental.

### Status at a glance

| Area | State |
| --- | --- |
| Desktop / Office / Edge with D3D11 acceleration | ✅ works |
| iPad kernel panics (`GFX DATA ABORT … agx_background`) | ✅ stopped (tessellation mesh pipelines skipped) |
| Text and UI rendering (A8Unorm) | ✅ fixed |
| 16 KB host pages (no private 4 KB IPA granule) | ✅ works with the blob-aligned driver |
| UTM killed at the 8 GB per-process memory limit | ✅ fixed by the UTMJetsam tweak (jailbreak) |
| Start menu stops opening after hours (shared-surface leak) | ✅ fixed |
| Battery level and charging state in Windows | ✅ works (`utmpen-arm64.zip`) |
| Apple Pencil / native multi-touch | ✅ works, still being refined |
| Resume after background, clock sync on return | ✅ fixed |
| Tessellation | ⚠️ skipped → missing geometry in some games and benchmarks |
| Cmd/Win+Space and other system shortcuts reaching Windows | 🧪 tweak in progress (Spotlight still wins) |
| Performance work (see below) | 🧪 experimental builds |
| Stage Manager multi-window: frozen frame + lost double-tap | ❌ iPadOS 16.3 system bug |

### What has been done

#### Rendering on iPadOS 16 Metal
- **A8Unorm render targets** rendered through an R8Unorm view (iPadOS 16.3 Metal refuses A8 as a
  render or blend target). Fixes missing / garbled text across the Windows UI.
- **Texture atomics** (`MTLTextureUsageShaderAtomic`, iOS 17 API) gated on Apple9.
- **Native BC textures** on iPadOS 14–16.3.x: UTM adds the BC format records Apple only shipped in
  iPadOS 16.4 to the M1 GPU driver at run time (needs a jailbreak's ElleKit; ported from
  [Virtual Mac on iPad](https://github.com/nfzerox/VirtualMacOniPad), MIT). Without it, BC textures
  are transcoded to ASTC on the CPU. An over-read in Neptune's upload path is fixed.

#### The iPad kernel panics
- Every panic was the same GPU-firmware fault: `GFX DATA ABORT … agx_background`.
- Root cause: DXMT emulates D3D11 **tessellation** with Metal **mesh pipelines**, which crash the AGX
  firmware on M1 + iPadOS 16.3. Those draws are skipped on pre-Apple9 GPUs; geometry shaders run.

#### 16 KB pages instead of the private 4 KB IPA granule
- QEMU maps blobs with a 16 KB granule and advertises `VIRTIO_GPU_F_BLOB_ALIGNMENT`; the `viogpu3d`
  driver ([Fectxd/viogpu-wddm `blobalign`](https://github.com/Fectxd/viogpu-wddm/tree/blobalign))
  aligns its placements. *Vulkan Driver* can be *Disabled* and D3D11 still works.

#### Stability and memory
- **UTMJetsam tweak** (`tweak/utmjetsam`, rootless deb): stops RunningBoard from re-applying the
  fatal 8 GB per-process limit to UTM.
- **Leaks:** Neptune now releases the objects a guest process leaves behind when it exits (the cause
  of "Start menu stops opening after hours" and of running out of file descriptors).
- **Crashes:** DXMT device-teardown use-after-free, BC decompress over-read.
- Crash breadcrumbs and a thread dump in `utm-crash.log` when QEMU hangs.
- Adaptive memory balloon (being retuned so it no longer squeezes Windows while iOS has plenty).

#### Daily use
- **Battery:** iPad battery level and charging state are passed to Windows over virtio-serial and
  shown through Microsoft's simulated battery driver, so Windows power plans and the tray icon work.
- **Apple Pencil and touch:** native touchscreen mode (`virtio-multitouch-pci`), Pencil service.
- **Keyboard:** hardware-keyboard shortcuts forwarded to Windows; a SpringBoard tweak for the ones
  iPadOS keeps (Cmd+Space, Cmd+Tab) is in progress.
- Resume after background, clock sync when UTM returns to the foreground, power-saving redraw.

### Performance work (experimental builds)
- **Asynchronous present:** Windows no longer waits for UTM's display on every frame.
- **One full-screen copy less per frame:** the display presents the shared surface directly
  (fork of [CocoaSpice](https://github.com/Fectxd/CocoaSpice), branch `utm-ios`).
- **MetalFX upscaling:** with *Retina Mode* off, render Windows at a lower resolution and upscale with
  MetalFX (display settings).
- **Measurements:** per-second frame timing (`utm-ft`), Neptune's host profiler, zero-copy buffer
  counters (`utm-zc`) in `debug.log`.

### To do
- **Tessellation without panics:** Metal's native tessellation pipeline instead of mesh pipelines.
- Use the measurements to cut CPU and VM overhead per D3D call.
- Cmd+Space / Cmd+Tab to Windows.
- Report findings upstream (utmapp/UTM, Neptune, DXMT, viogpu-wddm).

### Known limitations
- **Stage Manager with several windows** (iPadOS 16.3): windows may freeze and swallow the second tap
  of a double-tap. System bug; use full screen or keep UTM alone on stage.
- No GPU work while UTM is in the background (iOS rule).
- Skipped tessellation draws mean missing geometry in some games and benchmarks.

### Using this fork
1. Install `UTM-HV-*.ipa` from [Releases](https://github.com/Fectxd/UTM-M1-iPad/releases)
   (TrollStore / jailbreak). On a jailbreak, also install the UTMJetsam tweak.
2. Windows guest: install UTM guest tools, then enable test signing
   (`bcdedit /set testsigning on`, reboot) and install the drivers from the release:
   `viogpu3d` (display), `vioinput` (touch), and run `install.bat` from `utmpen-arm64.zip`
   (Pencil + battery).
3. For the 16 KB path set *Settings → UTM → Vulkan Driver* to *Disabled* (needs the blob-aligned
   display driver).
4. Optional, faster disk: switch the system disk's interface from NVMe to **VirtIO**; UTM then gives it
   its own I/O thread, off QEMU's main loop. Windows needs the VirtIO storage driver first: add a small
   extra VirtIO disk, boot once so Windows installs it, then change the system disk and remove the extra one.
5. Back up your `.utm` before testing new builds.

### Contributing — bring your own AI pair programmer
Almost everything here was found and fixed by **one iPad owner without a Mac, working with an AI
coding assistant**: reading panic logs and Metal assertions, testing one hypothesis at a time,
writing the patches and letting GitHub Actions build.

- Pick an item from *To do*, a crash you hit, or an idea above.
- Give your assistant (Claude Code, Codex, Cursor, …) this repo, the upstream projects
  (utmapp/dxmt, utmapp/virglrenderer, utmapp/qemu, utmapp/viogpu-wddm) and your `debug.log`,
  panic `.ips` or `oslog` capture.
- No Mac needed: fork, push, and the `ios-quick` workflow builds the IPA (DXMT and QEMU are cached).
- Send a pull request against `ios-atomic` or open an issue with logs. Changes to DXMT, QEMU,
  virglrenderer and the Windows GPU driver are patch series on pinned upstream sources
  (`patches/<component>/`, see `patches/README.md`): one feature per patch. Say what you tested
  on which device and iPadOS version.

Reports from other M1/M2 iPads and other iPadOS versions are especially welcome.

Upstream README and license: [utmapp/UTM](https://github.com/utmapp/UTM). This fork keeps the
original Apache-2.0 license.

---

<a id="中文"></a>

## 中文

这是 [UTM](https://github.com/utmapp/UTM) 的一个分支，目标是在 **iPadOS 16** 的 **M1 iPad** 上，用
Hypervisor.framework（UTM-HV）运行**带 Direct3D 11 硬件加速的 Windows 11 ARM64**。

UTM 原版的 3D 方案（QEMU virtio-gpu + virglrenderer **Neptune** + **DXMT** + Windows 端的 `viogpu3d`
驱动）是在 macOS 上开发和测试的。放到 iPadOS 16.3 的 M1 iPad 上，会出现画面错乱、Metal 断言失败，
甚至**整台 iPad 内核崩溃重启**。这个分支逐层修好了这些问题，并补上了在 iPad 上日常使用需要的东西：
内存、电池、手写笔、键盘。

> 参考设备：iPad Air 5（M1，8 GB），iPadOS 16.3，Dopamine 越狱，UTM-HV（`-accel hvf`），
> 客户机：Windows 11 ARM64 + UTM guest tools。

### 下载

[**Releases**](https://github.com/Fectxd/UTM-M1-iPad/releases)：目前最新的稳定版是
`m1ipad-2026.12.25-5ddf239`。每个 release 包含：

| 文件 | 内容 |
| --- | --- |
| `UTM-HV-*.ipa` | UTM（Hypervisor 版），用 TrollStore 或越狱环境安装 |
| `viogpu3d-arm64-blobalign2-testsigned.zip` | 显示驱动：virtio-gpu 3D / D3D11（Neptune），16 KB 对齐，测试签名 |
| `utmpen-arm64.zip` | 手写笔服务（UTMPen）+ 电池驱动（simbatt），运行 `install.bat` 安装 |
| `vioinput-arm64-testsigned.zip` | virtio 输入驱动（原生多点触控），测试签名 |

比最新 release 更新的版本来自 GitHub Actions，属于实验版。

### 当前状态

| 方面 | 状态 |
| --- | --- |
| 桌面 / Office / Edge 的 D3D11 加速 | ✅ 可用 |
| iPad 内核崩溃（`GFX DATA ABORT … agx_background`） | ✅ 已解决（跳过曲面细分的 mesh 管线） |
| 文字和界面渲染（A8Unorm） | ✅ 已修复 |
| 16 KB 主机页（不依赖私有的 4 KB IPA 粒度） | ✅ 配合对齐版显示驱动可用 |
| UTM 在 8 GB 进程内存上限被系统杀掉 | ✅ UTMJetsam 插件解决（需越狱） |
| 用几个小时后开始菜单打不开（共享画面泄漏） | ✅ 已修复 |
| Windows 显示 iPad 电量和充电状态 | ✅ 可用（`utmpen-arm64.zip`） |
| Apple Pencil / 原生多点触控 | ✅ 可用，仍在完善 |
| 从后台回来恢复画面、回到前台同步时间 | ✅ 已修复 |
| 曲面细分 | ⚠️ 被跳过，部分游戏和跑分会缺少画面内容 |
| Cmd/Win+空格等系统快捷键传给 Windows | 🧪 插件开发中（目前仍会被 Spotlight 抢走） |
| 性能优化（见下文） | 🧪 实验版 |
| 台前调度多窗口：画面冻结、双击丢第二下 | ❌ iPadOS 16.3 系统问题 |

### 已经做了什么

#### iPadOS 16 Metal 上的渲染
- **A8Unorm 渲染目标**改用 R8Unorm 视图渲染（iPadOS 16.3 的 Metal 不接受 A8 作为渲染或混合目标），
  修好了 Windows 界面里文字缺失、错乱的问题。
- **纹理原子操作**（`MTLTextureUsageShaderAtomic`，iOS 17 才有的接口）只在 Apple9 GPU 上启用。
- **原生 BC 纹理**（iPadOS 14～16.3.x）：UTM 运行时给 M1 的 GPU 驱动补上 Apple 在 16.4 才加入的
  BC 格式记录（需要越狱环境里的 ElleKit；移植自
  [Virtual Mac on iPad](https://github.com/nfzerox/VirtualMacOniPad)，MIT 许可证）。条件不满足时，
  BC 纹理仍在 CPU 上转码成 ASTC。另外修好了 Neptune 上传数据时越界读取的问题。

#### iPad 内核崩溃
- 每次崩溃都是同一个 GPU 固件错误：`GFX DATA ABORT … agx_background`。
- 根本原因：DXMT 用 Metal 的 **mesh 管线**模拟 D3D11 的**曲面细分**，在 M1 + iPadOS 16.3 上会让
  AGX 固件崩溃。现在在 Apple9 之前的 GPU 上跳过这类绘制；几何着色器照常运行。

#### 用 16 KB 页代替私有的 4 KB IPA 粒度
- QEMU 以 16 KB 粒度映射 blob 并声明 `VIRTIO_GPU_F_BLOB_ALIGNMENT`；`viogpu3d` 驱动
  （[Fectxd/viogpu-wddm `blobalign`](https://github.com/Fectxd/viogpu-wddm/tree/blobalign)）
  按此对齐。*Vulkan 驱动*可以设为*停用*，D3D11 照样可用。

#### 稳定性和内存
- **UTMJetsam 插件**（`tweak/utmjetsam`，无根越狱 deb）：阻止 RunningBoard 重新给 UTM 套上
  8 GB 的进程内存上限。
- **泄漏**：Windows 里的程序退出时，Neptune 现在会释放它留下的对象。这正是“用几个小时后开始菜单
  打不开”和文件描述符耗尽的原因。
- **崩溃**：修复了 DXMT 设备销毁时的释放后使用，以及 BC 解压越界读取。
- QEMU 卡死时，在 `utm-crash.log` 里记录崩溃现场和所有线程的调用栈。
- 自动内存气球（正在调整，避免 iPad 内存充足时还从 Windows 手里抢内存）。

#### 日常使用
- **电池**：iPad 的电量和充电状态通过 virtio-serial 传给 Windows，再由微软的模拟电池驱动显示出来，
  Windows 的电源计划和任务栏电池图标都能正常工作。
- **Apple Pencil 和触控**：原生触屏模式（`virtio-multitouch-pci`），以及手写笔服务。
- **键盘**：硬件键盘快捷键转发给 Windows；被 iPadOS 占用的快捷键（Cmd+空格、Cmd+Tab）
  正在用 SpringBoard 插件解决。
- 从后台回来恢复画面，回到前台时同步时间，省电的按需重绘。

### 性能优化（实验版）
- **异步显示**：Windows 不再每帧都等 UTM 显示完。
- **每帧少一次全屏拷贝**：直接显示共享画面
  （[CocoaSpice](https://github.com/Fectxd/CocoaSpice) 分支 `utm-ios`）。
- **MetalFX 放大**：关掉 *Retina 模式*后，Windows 用较低分辨率渲染，再用 MetalFX 放大（显示设置里）。
- **测量工具**：`debug.log` 里有每秒的帧时间统计（`utm-ft`）、Neptune 宿主分析器、
  零拷贝缓冲区计数（`utm-zc`）。

### 待办
- **不崩溃的曲面细分**：用 Metal 原生的曲面细分管线代替 mesh 管线。
- 根据测量数据，降低每个 D3D 调用在 CPU 和虚拟机边界上的开销。
- 让 Cmd+空格 / Cmd+Tab 传给 Windows。
- 把发现反馈给上游（utmapp/UTM、Neptune、DXMT、viogpu-wddm）。

### 已知限制
- **台前调度多窗口**（iPadOS 16.3）：窗口可能冻结，双击会丢掉第二下。这是系统问题，
  请用全屏，或者让 UTM 单独在台前。
- UTM 在后台时不能使用 GPU（iOS 的规定）。
- 曲面细分绘制被跳过，部分游戏和跑分会缺少画面内容。

### 使用方法
1. 从 [Releases](https://github.com/Fectxd/UTM-M1-iPad/releases) 安装 `UTM-HV-*.ipa`
   （TrollStore / 越狱）。越狱环境下建议同时安装 UTMJetsam 插件。
2. Windows 客户机：先装 UTM guest tools，再打开测试签名模式
   （`bcdedit /set testsigning on` 后重启），然后安装 release 里的驱动：
   `viogpu3d`（显示）、`vioinput`（触控），以及运行 `utmpen-arm64.zip` 里的 `install.bat`
   （手写笔 + 电池）。
3. 想用 16 KB 页时，把*设置 → UTM → Vulkan 驱动*设为*停用*（需要对齐版显示驱动）。
4. 可选，硬盘更快：把系统盘的接口从 NVMe 改成 **VirtIO**，UTM 会给它配独立的 I/O 线程，
   不再挤占 QEMU 的主循环。Windows 要先装好 VirtIO 硬盘驱动：先额外加一块小的 VirtIO 硬盘，
   启动一次让 Windows 装上驱动，再改系统盘的接口，最后删掉那块小盘。
5. 测试新版本前，先备份你的 `.utm`。

### 参与贡献：带上你自己的 AI 编程助手
这个分支里几乎所有问题，都是**一位没有 Mac 的 iPad 用户和 AI 编程助手一起**找出来、修好的：
读崩溃日志和 Metal 断言，一次只验证一个假设，写补丁，交给 GitHub Actions 编译。

- 从*待办*里挑一项，或者从你遇到的崩溃、上面的想法开始。
- 把这个仓库、上游项目（utmapp/dxmt、utmapp/virglrenderer、utmapp/qemu、utmapp/viogpu-wddm）
  和你的 `debug.log`、崩溃 `.ips` 或 `oslog` 记录交给你的助手（Claude Code、Codex、Cursor 等）。
- 不需要 Mac：fork 之后推送，`ios-quick` 工作流会帮你编出 IPA（DXMT 和 QEMU 有缓存）。
- 向 `ios-atomic` 分支提 PR，或者带上日志开 issue。DXMT、QEMU、virglrenderer 和 Windows 显卡驱动的
  改动都是「固定版本的上游源码 + 补丁序列」，放在 `patches/<组件>/`（见 `patches/README.md`），
  一个功能一个补丁。请说明你在哪台设备、哪个 iPadOS 版本上测过什么。

特别欢迎其他 M1/M2 iPad 和其他 iPadOS 版本的测试报告。

UTM 原版的 README 和许可证见 [utmapp/UTM](https://github.com/utmapp/UTM)。本分支沿用原来的
Apache-2.0 许可证。
