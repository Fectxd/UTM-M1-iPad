//
// Copyright © 2020 osy. All rights reserved.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//

import Logging
import TipKit
#if os(macOS)
import AppKit
#else
import UIKit
#endif

let logger = Logger(label: "com.utmapp.UTM") { label in
    var utmLogger = UTMLoggingSwift(label: label)
    var stdOutLogger = StreamLogHandler.standardOutput(label: label)
    #if DEBUG
    utmLogger.logLevel = .debug
    stdOutLogger.logLevel = .debug
    #endif
    return MultiplexLogHandler([
        utmLogger,
        stdOutLogger
    ])
}

@main
class Main {
    static var jitAvailable = true
    
    static func main() {
        #if DEBUG
        UTMTestSupport.applyLaunchArguments()
        #endif
        if isTestHost {
            UTMPatches.patchAll()
            #if os(iOS) || os(visionOS)
            registerDefaultsFromSettingsBundle()
            #endif
            runAsTestHost()
            return
        }
        #if (os(iOS) || os(visionOS)) && WITH_JIT
        // check if we have jailbreak
        if jb_spawn_ptrace_child(CommandLine.argc, CommandLine.unsafeArgv) {
            logger.info("JIT: ptrace() child spawn trick")
        } else if jb_has_jit_entitlement() {
            logger.info("JIT: found entitlement")
        } else if jb_has_cs_disabled() {
            logger.info("JIT: CS_KILL disabled")
        } else if jb_enable_ptrace_hack() {
            logger.info("JIT: ptrace() hack supported")
        } else {
            logger.info("JIT: ptrace() hack failed")
            jitAvailable = false
        }
        // raise memlimits on jailbroken devices
        if jb_increase_memlimit() {
            logger.info("MEM: successfully removed memory limits")
        }
        #endif
        // do patches
        UTMPatches.patchAll()
        #if os(iOS) || os(visionOS)
        // register defaults
        registerDefaultsFromSettingsBundle()
        // register tips
        if #available(iOS 17, macOS 14, *) {
            #if DEBUG
            // a tip's popover would cover the toolbar the UI tests drive
            if UTMTestSupport.isTestMode {
                Tips.hideAllTipsForTesting()
            }
            #endif
            try? Tips.configure()
        }
        #endif
        #if os(iOS)
        utmRaiseFileLimit()
        utmObserveAppStateForMemlimit()
        startMemoryMonitor()
        startFdMonitor()
        #endif
        UTMApp.main()
    }
    
    /// True when XCTest loaded this app as the host for a unit test bundle.
    ///
    /// An app launched by a UI test runs normally even if the runner's environment reaches it.
    static private var isTestHost: Bool {
        #if DEBUG
        if CommandLine.arguments.contains(UTMTestSupport.testModeArgument) {
            return false
        }
        #endif
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil || environment["XCTestSessionIdentifier"] != nil
    }

    /// Runs an empty, invisible application so the test bundle can be injected
    /// without the home window opening, the VM list being scanned, or release
    /// notes being fetched.
    static private func runAsTestHost() {
        #if os(macOS)
        NSApplication.shared.setActivationPolicy(.prohibited)
        NSApplication.shared.run()
        #else
        _ = UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, nil)
        #endif
    }

    // https://stackoverflow.com/a/44675628
    static private func registerDefaultsFromSettingsBundle() {
        let userDefaults = UserDefaults.standard

        if let settingsURL = Bundle.main.url(forResource: "Root", withExtension: "plist", subdirectory: "Settings.bundle"),
            let settings = NSDictionary(contentsOf: settingsURL),
            let preferences = settings["PreferenceSpecifiers"] as? [NSDictionary] {

            var defaultsToRegister = [String: AnyObject]()
            for prefSpecification in preferences {
                if let key = prefSpecification["Key"] as? String,
                    let value = prefSpecification["DefaultValue"] {

                    defaultsToRegister[key] = value as AnyObject
                    logger.debug("registerDefaultsFromSettingsBundle: (\(key), \(value)) \(type(of: value))")
                }
            }
            
            // register version numbers
            if let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] {
                userDefaults.set(version, forKey: "LastBootedVersion")
            }
            if let build = Bundle.main.infoDictionary?["CFBundleVersion"] {
                userDefaults.set(build, forKey: "LastBootedBuild")
            }

            userDefaults.register(defaults: defaultsToRegister)
        } else {
            logger.debug("registerDefaultsFromSettingsBundle: Could not find Settings.bundle")
        }
    }
}

#if os(iOS)
import Darwin
import Metal

/// UTM fork: periodic memory breakdown for the 3D memory investigation.
/// footprint  = what jetsam compares against the per-process limit
/// graphics   = IOSurface/Metal memory charged to the app (ledger)
/// metal      = MTLDevice.currentAllocatedSize (all Metal heaps/resources)
/// internal   = anonymous memory (guest RAM, QEMU, DXMT CPU copies)
/// avail      = os_proc_available_memory(): headroom before the kill
private var memoryTimer: DispatchSourceTimer?

/// UTM fork: Neptune/DXMT keep one fd per shared surface; a long session
/// ran out of descriptors (shm_open errno 24 -> QEMU exits).  Raise the soft
/// limit to the hard limit and log how many are in use.
private func utmRaiseFileLimit() {
    var rl = rlimit()
    if getrlimit(RLIMIT_NOFILE, &rl) == 0 {
        let before = rl.rlim_cur
        // UTM fork: the kernel's per-process ceiling, not OPEN_MAX (10240),
        // bounds what setrlimit accepts; ask it and take as much as allowed.
        var maxFiles: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let kernelMax: rlim_t = sysctlbyname("kern.maxfilesperproc", &maxFiles, &size, nil, 0) == 0 && maxFiles > 0
            ? rlim_t(maxFiles) : rlim_t(OPEN_MAX)
        var applied = false
        for target in [min(rl.rlim_max, kernelMax), min(rl.rlim_max, rlim_t(OPEN_MAX)), min(rl.rlim_max, 4096)] where !applied {
            rl.rlim_cur = target
            applied = setrlimit(RLIMIT_NOFILE, &rl) == 0
        }
        var now = rlimit()
        _ = getrlimit(RLIMIT_NOFILE, &now)
        utmFdLimit = Int(now.rlim_cur)
        logger.info("FD: limit \(before) -> \(now.rlim_cur) (hard \(rl.rlim_max), kern.maxfilesperproc \(maxFiles))")
    }
}

// MARK: - fd census (UTM fork)
/// Running out of descriptors kills the Neptune proxy and blanks the guest's
/// display after hours of use.  Once a minute, count this process's
/// descriptors by kind with a single proc_pidinfo(PROC_PIDLISTFDS) call; log
/// when the total moved by 64 or more since the last line (and every 5
/// minutes), and every minute while above 75 % of the limit, so a long
/// session shows which kind grows.
private var utmFdLimit = 0
private var fdTimer: DispatchSourceTimer?
private var fdLastLogged = -1
private var fdLastLogTime: UInt64 = 0

@_silgen_name("proc_pidinfo")
private func utm_proc_pidinfo(_ pid: Int32, _ flavor: Int32, _ arg: UInt64,
                              _ buffer: UnsafeMutableRawPointer?, _ size: Int32) -> Int32

private func utmFdCensus() -> (total: Int, byType: [Int: Int])? {
    let PROC_PIDLISTFDS: Int32 = 1
    let entrySize = 8 // struct proc_fdinfo { int32_t proc_fd; uint32_t proc_fdtype; }
    let needed = utm_proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
    guard needed > 0 else { return nil }
    let capacity = Int(needed) + 64 * entrySize
    let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 4)
    defer { buffer.deallocate() }
    let got = utm_proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, buffer, Int32(capacity))
    guard got > 0 else { return nil }
    var byType: [Int: Int] = [:]
    let count = Int(got) / entrySize
    for i in 0..<count {
        let type = buffer.load(fromByteOffset: i * entrySize + 4, as: UInt32.self)
        byType[Int(type), default: 0] += 1
    }
    return (count, byType)
}

@_silgen_name("proc_pidfdinfo")
private func utm_proc_pidfdinfo(_ pid: Int32, _ fd: Int32, _ flavor: Int32,
                                _ buffer: UnsafeMutableRawPointer?, _ size: Int32) -> Int32

/// Which POSIX shm objects the shm descriptors refer to: distinct objects and
/// how many descriptors hold each (a shared texture is held by its exporter,
/// the virtio-gpu resource table, the render-server proxy and each importer,
/// about 7 in all, so a leak shows up as objects left with fewer holders),
/// with the bytes in each group and the size spread.  One proc_pidfdinfo(PROC_PIDFDPSHMINFO)
/// per shm descriptor, only when a census line is logged.
private func utmShmCensus() -> String? {
    let PROC_PIDLISTFDS: Int32 = 1
    let PROC_PIDFDPSHMINFO: Int32 = 5
    let entrySize = 8
    let needed = utm_proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, nil, 0)
    guard needed > 0 else { return nil }
    let capacity = Int(needed) + 64 * entrySize
    let list = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 4)
    defer { list.deallocate() }
    let got = utm_proc_pidinfo(getpid(), PROC_PIDLISTFDS, 0, list, Int32(capacity))
    guard got > 0 else { return nil }
    // struct pshm_fdinfo: proc_fileinfo (24) + pshm_info { vinfo_stat (136),
    // uint64 pshm_mappaddr, char pshm_name[MAXPATHLEN] }
    let infoSize = 24 + 136 + 8 + 1024
    let info = UnsafeMutableRawPointer.allocate(byteCount: infoSize, alignment: 8)
    defer { info.deallocate() }
    // Keyed by the object's name: unique per object (the creator appends a
    // nonce) and what the kernel reports for every descriptor of it.
    var holders: [String: Int] = [:]
    var sizes: [String: Int64] = [:]
    var fds = 0
    for i in 0..<(Int(got) / entrySize) {
        guard list.load(fromByteOffset: i * entrySize + 4, as: UInt32.self) == 3 else { continue }
        let fd = list.load(fromByteOffset: i * entrySize, as: Int32.self)
        guard utm_proc_pidfdinfo(getpid(), fd, PROC_PIDFDPSHMINFO, info, Int32(infoSize)) >= Int32(infoSize - 1024) else {
            continue
        }
        fds += 1
        let name = String(cString: info.advanced(by: 24 + 136 + 8).assumingMemoryBound(to: CChar.self))
        let key = name.isEmpty ? "fd\(fd)" : name
        holders[key, default: 0] += 1
        sizes[key] = info.load(fromByteOffset: 24 + 88, as: Int64.self)
    }
    var byHolders = [Int](repeating: 0, count: 9) // objects held by 1...8, 9+ descriptors
    var bySize = [0, 0, 0, 0]    // < 64 KiB, < 1 MiB, < 8 MiB, >= 8 MiB
    var totalBytes: Int64 = 0
    var sizeByHolders = [Int64](repeating: 0, count: 9)
    for (key, n) in holders {
        byHolders[min(n, 9) - 1] += 1
        let size = sizes[key] ?? 0
        totalBytes += size
        sizeByHolders[min(n, 9) - 1] += size
        bySize[size < 65536 ? 0 : size < 1 << 20 ? 1 : size < 8 << 20 ? 2 : 3] += 1
    }
    let holderList = (0..<9).filter { byHolders[$0] > 0 }
        .map { "\($0 == 8 ? "9+" : String($0 + 1))x:\(byHolders[$0]) (\(sizeByHolders[$0] >> 20) MiB)" }
        .joined(separator: " ")
    return "FD shm: \(fds) fds -> \(holders.count) objects; objects by fds holding each: \(holderList); " +
        "<64K/<1M/<8M/>=8M: \(bySize[0])/\(bySize[1])/\(bySize[2])/\(bySize[3]); \(totalBytes >> 20) MiB"
}

private func startFdMonitor() {
    // PROX_FDTYPE_*: 1 vnode (files), 2 socket, 3 POSIX shm, 4 POSIX sem,
    // 5 kqueue, 6 pipe
    let names: [Int: String] = [1: "file", 2: "socket", 3: "shm", 4: "sem", 5: "kqueue", 6: "pipe"]
    fdLastLogTime = DispatchTime.now().uptimeNanoseconds
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    timer.schedule(deadline: .now() + 60, repeating: 60, leeway: .seconds(10))
    timer.setEventHandler {
        guard let census = utmFdCensus() else { return }
        let now = DispatchTime.now().uptimeNanoseconds
        let high = utmFdLimit > 0 && census.total * 4 > utmFdLimit * 3
        guard high || fdLastLogged < 0 || abs(census.total - fdLastLogged) >= 64 ||
              now &- fdLastLogTime >= 300_000_000_000 else { return }
        fdLastLogged = census.total
        fdLastLogTime = now
        let parts = census.byType.sorted { $0.value > $1.value }
            .map { "\(names[$0.key] ?? "type\($0.key)") \($0.value)" }.joined(separator: ", ")
        let line = "FD: \(census.total) open of \(utmFdLimit) (\(parts))"
        if high {
            logger.error("\(line) -- above 75 % of the limit")
        } else {
            logger.info("\(line)")
        }
        if let shm = utmShmCensus() {
            logger.info("\(shm)")
        }
    }
    timer.resume()
    fdTimer = timer
}

private func utmOpenFileCount() -> Int {
    var rl = rlimit()
    guard getrlimit(RLIMIT_NOFILE, &rl) == 0 else { return -1 }
    let top = Int32(min(rl.rlim_cur, 65536))
    var n = 0
    for fd in 0..<top where fcntl(fd, F_GETFD) != -1 {
        n += 1
    }
    return n
}

/// UTM fork: RunningBoard can re-apply the fatal 8192 MB limit at any state
/// change; a guest touching all of its RAM at boot (5 GB guest: UTM goes from
/// 5.4 to 8.1 GB within ~30 s) then gets killed before the 10 s tick.  So:
/// log the limit, re-assert immediately on app state changes, and run a 1 s
/// guard while the footprint is above 6 GB.
/// Once the UTMJetsam tweak is known to hold RunningBoard off (several app
/// state changes in a row without the limit being reset), stop re-asserting.
private var utmLimitHeldByTweak = false
private var utmCleanStateChanges = 0

@discardableResult
private func utmReassertMemlimit(reason: String) -> Int32 {
    if utmLimitHeldByTweak {
        return jb_get_memlimit_mb(nil)
    }
    var fatal = false
    let before = jb_get_memlimit_mb(&fatal)
    let wasReset = before >= 0 && (fatal || before < 1024 * 1024)
    if wasReset {
        _ = jb_increase_memlimit()
        utmCleanStateChanges = 0
        logger.info("MEM: limit was \(before) MB\(fatal ? " (fatal)" : ""), re-asserted (\(reason))")
    } else if reason.hasPrefix("UIApplication") {
        // RunningBoard resets the limit on app state changes; three in a row
        // that kept 1 TB mean the tweak is active
        utmCleanStateChanges += 1
        if utmCleanStateChanges >= 3 {
            utmLimitHeldByTweak = true
            limitGuardTimer?.cancel()
            limitGuardTimer = nil
            logger.info("MEM: limit stays at \(before) MB across app state changes (UTMJetsam active), re-assert disabled")
        }
    }
    return jb_get_memlimit_mb(nil)
}

private var limitGuardTimer: DispatchSourceTimer?
private func utmUpdateLimitGuard(footprintMB: UInt64) {
    if utmLimitHeldByTweak {
        return
    }
    if footprintMB > 6000 && limitGuardTimer == nil {
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 1, repeating: 1)
        timer.setEventHandler { utmReassertMemlimit(reason: "guard") }
        timer.resume()
        limitGuardTimer = timer
    } else if footprintMB < 5500, let timer = limitGuardTimer {
        timer.cancel()
        limitGuardTimer = nil
    }
}

private func utmObserveAppStateForMemlimit() {
    let names: [Notification.Name] = [
        UIApplication.didBecomeActiveNotification, UIApplication.willResignActiveNotification,
        UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification,
    ]
    for name in names {
        NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { _ in
            utmReassertMemlimit(reason: name.rawValue)
        }
    }
}

private func logMemory() {
    // UTM fork: RunningBoard re-applies a *fatal* 8192 MB "Hard Active" limit
    // whenever the app changes state, silently undoing the non-fatal 1 TB
    // limit Main sets at launch.  Re-assert it on every tick so crossing 8 GB
    // is no longer an instant per-process jetsam kill (Virtual Mac avoids the
    // same reset by running its VMM as a launchd daemon).
    _ = utmReassertMemlimit(reason: "tick")
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    let mb: (UInt64) -> UInt64 = { $0 / 1_048_576 }
    if kr != KERN_SUCCESS {
        logger.error("MEM: task_info failed kr=\(kr) count=\(count)")
        return
    }
    utmUpdateLimitGuard(footprintMB: mb(info.phys_footprint))
}

private func startMemoryMonitor() {
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    // UTM fork (power): 10 s is needed to keep re-asserting the memory limit;
    // allow the system to coalesce the wake-up, and walk the VM regions only
    // every 5 minutes (it touches every mapping).
    timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(3))
    timer.setEventHandler {
        logMemory()
    }
    timer.resume()
    memoryTimer = timer
}
#endif
