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
        rl.rlim_cur = min(rl.rlim_max, rlim_t(OPEN_MAX))
        if setrlimit(RLIMIT_NOFILE, &rl) != 0 {
            rl.rlim_cur = min(rl.rlim_max, 4096)
            _ = setrlimit(RLIMIT_NOFILE, &rl)
        }
        var now = rlimit()
        _ = getrlimit(RLIMIT_NOFILE, &now)
        logger.info("FD: limit \(before) -> \(now.rlim_cur) (hard \(rl.rlim_max))")
    }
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
private let memoryDevice = MTLCreateSystemDefaultDevice()

private func logMemory() {
    // UTM fork: RunningBoard re-applies a *fatal* 8192 MB "Hard Active" limit
    // whenever the app changes state, silently undoing the non-fatal 1 TB
    // limit Main sets at launch.  Re-assert it on every tick so crossing 8 GB
    // is no longer an instant per-process jetsam kill (Virtual Mac avoids the
    // same reset by running its VMM as a launchd daemon).
    let limit = utmReassertMemlimit(reason: "tick")
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
    let kr = withUnsafeMutablePointer(to: &info) {
        $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
        }
    }
    let mb: (UInt64) -> UInt64 = { $0 / 1_048_576 }
    let metal = mb(UInt64(memoryDevice?.currentAllocatedSize ?? 0))
    let avail = mb(UInt64(max(0, utmEffectiveHeadroom())))
    if kr != KERN_SUCCESS {
        logger.error("MEM: task_info failed kr=\(kr) count=\(count); metal \(metal) MB avail \(avail) MB")
        return
    }
    utmUpdateLimitGuard(footprintMB: mb(info.phys_footprint))
    logger.info("MEM: fds \(utmOpenFileCount()) | limit \(limit) MB | footprint \(mb(info.phys_footprint)) MB peak \(mb(UInt64(bitPattern: info.ledger_phys_footprint_peak))) | graphics \(mb(UInt64(bitPattern: info.ledger_tag_graphics_footprint))) | metal \(metal) | internal \(mb(info.internal)) | compressed \(mb(info.compressed)) | avail \(avail) MB")
}

/// Walk the address space and sum resident+compressed pages by VM user tag
/// and share mode, so "internal" can be split into guest RAM, malloc,
/// shared memory blobs, IOKit/Metal, etc.  Logged every 30 s, top 8 groups.
private var regionTick = 0
private func logRegions() {
    var totals: [String: UInt64] = [:]
    var address: vm_address_t = 0
    var depth: natural_t = 0
    while true {
        var size: vm_size_t = 0
        var info = vm_region_submap_info_data_64_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_region_submap_info_data_64_t>.stride / MemoryLayout<natural_t>.stride)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                vm_region_recurse_64(mach_task_self_, &address, &size, &depth, $0, &count)
            }
        }
        if kr != KERN_SUCCESS { break }
        if info.is_submap != 0 {
            depth += 1
            continue
        }
        let pages = UInt64(info.pages_resident) + UInt64(info.pages_swapped_out)
        if pages > 0 {
            let key = "tag\(info.user_tag)/sm\(info.share_mode)"
            totals[key, default: 0] += pages * UInt64(vm_page_size)
        }
        address += size
    }
    let top = totals.sorted { $0.value > $1.value }.prefix(8)
        .map { "\($0.key)=\($0.value / 1_048_576)" }.joined(separator: " ")
    logger.info("MEM regions (MB): \(top)")
}

private func startMemoryMonitor() {
    let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
    // UTM fork (power): 10 s is needed to keep re-asserting the memory limit;
    // allow the system to coalesce the wake-up, and walk the VM regions only
    // every 5 minutes (it touches every mapping).
    timer.schedule(deadline: .now() + 10, repeating: 10, leeway: .seconds(3))
    timer.setEventHandler {
        logMemory()
        regionTick += 1
        if regionTick % 30 == 0 {
            logRegions()
        }
    }
    timer.resume()
    memoryTimer = timer
}
#endif
