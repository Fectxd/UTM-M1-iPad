//
// Copyright © 2022 osy. All rights reserved.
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

#import <glib.h>
#import "UTMSpiceIO.h"
#if TARGET_OS_IPHONE
#import <UIKit/UIKit.h>
#endif
#import "UTM-Swift.h"

// ---------------------------------------------------------------------------
// UTM fork: crash / exit breadcrumbs.
// iPadOS often leaves no crash report for UTM (exit() from QEMU is a normal
// exit, SIGKILL leaves only a jetsam record). Write our own: fatal signals and
// exit() append a backtrace plus the loaded image addresses to
// Documents/utm-crash.log (visible in the Files app).
#include <execinfo.h>
#include <pthread.h>
#include <fcntl.h>
#include <signal.h>
#include <string.h>
#include <unistd.h>
#include <time.h>
#include <mach-o/dyld.h>

static char gUTMCrashPath[1024];
static struct sigaction gUTMOldActions[32];
static const int gUTMSignals[] = { SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGABRT, SIGTRAP, SIGSYS };

static void UTMCrashWrite(int fd, const char *s) {
    if (s) { write(fd, s, strlen(s)); }
}

static void UTMCrashWriteNum(int fd, unsigned long long v, int base) {
    char buf[32]; int i = 31; buf[i] = 0;
    if (v == 0) { buf[--i] = '0'; }
    while (v && i > 0) { int d = (int)(v % base); buf[--i] = (char)(d < 10 ? '0' + d : 'a' + d - 10); v /= base; }
    UTMCrashWrite(fd, buf + i);
}

static void UTMCrashDump(const char *reason, int sig) {
    if (!gUTMCrashPath[0]) { return; }
    int fd = open(gUTMCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) { return; }
    UTMCrashWrite(fd, "\n==== UTM ");
    UTMCrashWrite(fd, reason);
    if (sig) { UTMCrashWrite(fd, " "); UTMCrashWriteNum(fd, (unsigned)sig, 10); }
    UTMCrashWrite(fd, " at unix time ");
    UTMCrashWriteNum(fd, (unsigned long long)time(NULL), 10);
    UTMCrashWrite(fd, " ====\n");
    void *frames[96];
    int n = backtrace(frames, 96);
    backtrace_symbols_fd(frames, n, fd);
    UTMCrashWrite(fd, "-- images --\n");
    uint32_t count = _dyld_image_count();
    for (uint32_t i = 0; i < count; i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || (!strstr(name, "UTM.app") && !strstr(name, "libsystem") && !strstr(name, "libdyld"))) { continue; }
        UTMCrashWrite(fd, "0x");
        UTMCrashWriteNum(fd, (unsigned long long)(uintptr_t)_dyld_get_image_header(i), 16);
        UTMCrashWrite(fd, " ");
        UTMCrashWrite(fd, name);
        UTMCrashWrite(fd, "\n");
    }
    close(fd);
}

#include <sys/ucontext.h>

/// Image name (basename) and offset for an address, by nearest load address.
static void UTMCrashWriteAddr(int fd, uintptr_t addr) {
    UTMCrashWrite(fd, "  0x");
    UTMCrashWriteNum(fd, addr, 16);
    uint32_t count = _dyld_image_count();
    uintptr_t bestBase = 0;
    const char *bestName = NULL;
    for (uint32_t i = 0; i < count; i++) {
        uintptr_t base = (uintptr_t)_dyld_get_image_header(i);
        if (base <= addr && base > bestBase) {
            bestBase = base;
            bestName = _dyld_get_image_name(i);
        }
    }
    if (bestName && addr - bestBase < 0x10000000) {
        const char *slash = strrchr(bestName, '/');
        UTMCrashWrite(fd, " ");
        UTMCrashWrite(fd, slash ? slash + 1 : bestName);
        UTMCrashWrite(fd, " +0x");
        UTMCrashWriteNum(fd, addr - bestBase, 16);
    }
    UTMCrashWrite(fd, "\n");
}

/// The faulting thread's own frames, from the signal context (the handler
/// runs on the alternate stack, so backtrace() cannot see them).
static void UTMCrashDumpContext(siginfo_t *info, void *context) {
    if (!gUTMCrashPath[0] || !context) { return; }
    int fd = open(gUTMCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) { return; }
    ucontext_t *uc = (ucontext_t *)context;
    UTMCrashWrite(fd, "-- fault address 0x");
    UTMCrashWriteNum(fd, info ? (uintptr_t)info->si_addr : 0, 16);
    char thread[64] = {0};
    pthread_getname_np(pthread_self(), thread, sizeof(thread));
    UTMCrashWrite(fd, ", thread '");
    UTMCrashWrite(fd, thread);
    UTMCrashWrite(fd, "' --\n");
#if defined(__arm64__)
    uintptr_t pc = (uintptr_t)uc->uc_mcontext->__ss.__pc;
    uintptr_t lr = (uintptr_t)uc->uc_mcontext->__ss.__lr;
    uintptr_t fp = (uintptr_t)uc->uc_mcontext->__ss.__fp;
    UTMCrashWrite(fd, "pc:\n");
    UTMCrashWriteAddr(fd, pc);
    UTMCrashWrite(fd, "lr:\n");
    UTMCrashWriteAddr(fd, lr);
    UTMCrashWrite(fd, "frames:\n");
    for (int i = 0; i < 64 && fp && (fp & 7) == 0; i++) {
        uintptr_t *frame = (uintptr_t *)fp;
        uintptr_t next = frame[0], ret = frame[1];
        if (!ret) { break; }
        UTMCrashWriteAddr(fd, ret);
        if (next <= fp) { break; }
        fp = next;
    }
#endif
    close(fd);
}

#include <mach/mach.h>

/// UTM fork: dump every thread's pc/lr/frame chain to utm-crash.log.  Used
/// when QEMU stops answering QMP (a hang, not a crash) to see where its main
/// loop is stuck.
void UTMDumpAllThreads(const char *reason) {
    if (!gUTMCrashPath[0]) { return; }
    int fd = open(gUTMCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd < 0) { return; }
    UTMCrashWrite(fd, "\n==== UTM hang dump (");
    UTMCrashWrite(fd, reason);
    UTMCrashWrite(fd, ") at unix time ");
    UTMCrashWriteNum(fd, (unsigned long long)time(NULL), 10);
    UTMCrashWrite(fd, " ====\n");
    thread_act_array_t threads = NULL;
    mach_msg_type_number_t count = 0;
    if (task_threads(mach_task_self(), &threads, &count) != KERN_SUCCESS) { close(fd); return; }
    thread_t me = mach_thread_self();
    for (mach_msg_type_number_t t = 0; t < count; t++) {
        thread_t th = threads[t];
        if (th == me) { continue; }
        char name[64] = {0};
        pthread_t pt = pthread_from_mach_thread_np(th);
        if (pt) { pthread_getname_np(pt, name, sizeof(name)); }
        UTMCrashWrite(fd, "-- thread ");
        UTMCrashWriteNum(fd, t, 10);
        UTMCrashWrite(fd, " '");
        UTMCrashWrite(fd, name);
        UTMCrashWrite(fd, "' --\n");
#if defined(__arm64__)
        if (thread_suspend(th) != KERN_SUCCESS) { continue; }
        arm_thread_state64_t st;
        mach_msg_type_number_t sc = ARM_THREAD_STATE64_COUNT;
        if (thread_get_state(th, ARM_THREAD_STATE64, (thread_state_t)&st, &sc) == KERN_SUCCESS) {
            uintptr_t pc = (uintptr_t)arm_thread_state64_get_pc(st);
            uintptr_t lr = (uintptr_t)arm_thread_state64_get_lr(st);
            uintptr_t fp = (uintptr_t)arm_thread_state64_get_fp(st);
            UTMCrashWriteAddr(fd, pc);
            UTMCrashWriteAddr(fd, lr);
            for (int i = 0; i < 24 && fp && (fp & 7) == 0; i++) {
                uintptr_t *frame = (uintptr_t *)fp;
                uintptr_t next = frame[0], ret = frame[1];
                if (!ret) { break; }
                UTMCrashWriteAddr(fd, ret & 0x0000000fffffffffULL);
                if (next <= fp) { break; }
                fp = next;
            }
        }
        thread_resume(th);
#endif
    }
    mach_port_deallocate(mach_task_self(), me);
    for (mach_msg_type_number_t t = 0; t < count; t++) { mach_port_deallocate(mach_task_self(), threads[t]); }
    vm_deallocate(mach_task_self(), (vm_address_t)threads, count * sizeof(thread_t));
    close(fd);
}

static void UTMCrashSignalHandler(int sig, siginfo_t *info, void *context) {
    UTMCrashDump("signal", sig);
    UTMCrashDumpContext(info, context);
    if (sig > 0 && sig < 32) {
        struct sigaction *old = &gUTMOldActions[sig];
        if ((old->sa_flags & SA_SIGINFO) && old->sa_sigaction) {
            old->sa_sigaction(sig, info, context);
            return;
        }
        if (old->sa_handler != SIG_DFL && old->sa_handler != SIG_IGN && old->sa_handler) {
            old->sa_handler(sig);
            return;
        }
        if (old->sa_handler == SIG_IGN) {
            return;
        }
    }
    signal(sig, SIG_DFL);
    raise(sig);
}

static void UTMCrashAtExit(void) {
    UTMCrashDump("exit() called", 0);
}

__attribute__((constructor)) static void UTMCrashInstall(void) {
    @autoreleasepool {
        NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
        if (!docs) { return; }
        NSString *path = [docs stringByAppendingPathComponent:@"utm-crash.log"];
        strlcpy(gUTMCrashPath, path.fileSystemRepresentation, sizeof(gUTMCrashPath));
    }
    static char altstack[64 * 1024];
    stack_t ss = { .ss_sp = altstack, .ss_size = sizeof(altstack), .ss_flags = 0 };
    sigaltstack(&ss, NULL);
    for (size_t i = 0; i < sizeof(gUTMSignals) / sizeof(gUTMSignals[0]); i++) {
        int sig = gUTMSignals[i];
        struct sigaction sa;
        memset(&sa, 0, sizeof(sa));
        sa.sa_sigaction = UTMCrashSignalHandler;
        sa.sa_flags = SA_SIGINFO | SA_ONSTACK;
        sigemptyset(&sa.sa_mask);
        sigaction(sig, &sa, &gUTMOldActions[sig]);
    }
    atexit(UTMCrashAtExit);
    int fd = open(gUTMCrashPath, O_WRONLY | O_CREAT | O_APPEND, 0644);
    if (fd >= 0) {
        UTMCrashWrite(fd, "\n---- UTM process start at unix time ");
        UTMCrashWriteNum(fd, (unsigned long long)time(NULL), 10);
        UTMCrashWrite(fd, " ----\n");
        close(fd);
    }
}
// ---------------------------------------------------------------------------

NSString *const kUTMErrorDomain = @"com.utmapp.utm";

@interface UTMSpiceIO ()

@property (nonatomic, nullable) NSURL *socketUrl;
@property (nonatomic, nullable) NSString *host;
@property (nonatomic) NSInteger tlsPort;
@property (nonatomic, nullable) NSData *serverPublicKey;
@property (nonatomic, nullable) NSString *password;
@property (nonatomic) UTMSpiceIOOptions options;
@property (nonatomic, readwrite, nullable) CSDisplay *primaryDisplay;
@property (nonatomic) NSMutableArray<CSDisplay *> *mutableDisplays;
@property (nonatomic, readwrite, nullable) CSInput *primaryInput;
@property (nonatomic, readwrite, nullable) CSPort *primarySerial;
@property (nonatomic) NSMutableArray<CSPort *> *mutableSerials;
#if defined(WITH_USB)
@property (nonatomic, readwrite, nullable) CSUSBManager *primaryUsbManager;
#endif
@property (nonatomic, nullable) CSConnection *spiceConnection;
@property (nonatomic, nullable) CSMain *spice;
@property (nonatomic, nullable, copy) NSURL *sharedDirectory;
@property (nonatomic) BOOL dynamicResolutionSupported;
@property (nonatomic, readwrite) BOOL isConnected;

@end

// UTM fork: iPad battery -> guest (com.utm.battery.0).  Event driven: one
// 16-byte packet when the port opens and on every iOS battery level / state
// notification, nothing in between.
static CSPort *gUTMBatteryPort;

#if TARGET_OS_IPHONE
#pragma pack(push, 1)
typedef struct {
    uint16_t magic;   // 'UB' = 0x4255
    uint8_t version;  // 1
    uint8_t state;    // 0 unknown, 1 on battery, 2 charging, 3 full (on charger)
    uint8_t level;    // 0..100, 255 unknown
    uint8_t reserved[11];
} UTMBatteryPacket;
#pragma pack(pop)

static void UTMBatterySend(void) {
    CSPort *port = gUTMBatteryPort;
    if (!port || !port.isOpen) {
        return;
    }
    UIDevice *device = UIDevice.currentDevice;
    UTMBatteryPacket pkt = {0};
    pkt.magic = 0x4255;
    pkt.version = 1;
    switch (device.batteryState) {
        case UIDeviceBatteryStateUnplugged: pkt.state = 1; break;
        case UIDeviceBatteryStateCharging: pkt.state = 2; break;
        case UIDeviceBatteryStateFull: pkt.state = 3; break;
        default: pkt.state = 0; break;
    }
    float level = device.batteryLevel;
    pkt.level = level < 0 ? 255 : (uint8_t)lroundf(level * 100.0f);
    [port writeData:[NSData dataWithBytes:&pkt length:sizeof(pkt)]];
}

/// The guest service writes one byte when it opens the port ("send me the
/// current state"); otherwise a VM on the charger at 100 % would never hear
/// anything, since iOS only notifies on changes.
@interface UTMBatteryPortDelegate : NSObject <CSPortDelegate>
@end
@implementation UTMBatteryPortDelegate
- (void)port:(CSPort *)port didRecieveData:(NSData *)data {
    dispatch_async(dispatch_get_main_queue(), ^{
        UTMBatterySend();
    });
}
- (void)portDidDisconect:(CSPort *)port {
}
- (void)port:(CSPort *)port didError:(NSString *)error {
}
@end
static UTMBatteryPortDelegate *gUTMBatteryDelegate;

static void UTMBatteryStartObserving(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        UIDevice.currentDevice.batteryMonitoringEnabled = YES;
        NSNotificationCenter *center = NSNotificationCenter.defaultCenter;
        for (NSNotificationName name in @[UIDeviceBatteryLevelDidChangeNotification,
                                          UIDeviceBatteryStateDidChangeNotification]) {
            [center addObserverForName:name object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                UTMBatterySend();
            }];
        }
    });
}
#endif


@implementation UTMSpiceIO

@synthesize connectDelegate;

- (NSArray<CSDisplay *> *)displays {
    return self.mutableDisplays;
}

- (NSArray<CSPort *> *)serials {
    return self.mutableSerials;
}

- (LogHandler_t)logHandler {
    return CSMain.sharedInstance.logHandler;
}

- (void)setLogHandler:(LogHandler_t)logHandler {
    CSMain.sharedInstance.logHandler = logHandler;
}

- (instancetype)initWithSocketUrl:(NSURL *)socketUrl options:(UTMSpiceIOOptions)options {
    if (self = [super init]) {
        self.socketUrl = socketUrl;
        self.options = options;
        self.mutableDisplays = [NSMutableArray array];
        self.mutableSerials = [NSMutableArray array];
    }
    
    return self;
}

- (instancetype)initWithHost:(NSString *)host tlsPort:(NSInteger)tlsPort serverPublicKey:(NSData *)serverPublicKey password:(NSString *)password options:(UTMSpiceIOOptions)options {
    if (self = [super init]) {
        self.host = host;
        self.tlsPort = tlsPort;
        self.serverPublicKey = serverPublicKey;
        self.password = password;
        self.options = options;
        self.mutableDisplays = [NSMutableArray array];
        self.mutableSerials = [NSMutableArray array];
    }

    return self;
}

- (void)initializeSpiceIfNeeded {
    if (!self.spiceConnection) {
        if (self.socketUrl) {
            NSURL *relativeSocketFile = [NSURL fileURLWithPath:self.socketUrl.lastPathComponent];
            self.spiceConnection = [[CSConnection alloc] initWithUnixSocketFile:relativeSocketFile];
        } else {
            self.spiceConnection = [[CSConnection alloc] initWithHost:self.host tlsPort:[@(self.tlsPort) stringValue] serverPublicKey:self.serverPublicKey];
            self.spiceConnection.password = self.password;
        }
        self.spiceConnection.delegate = self;
        self.spiceConnection.audioEnabled = (self.options & UTMSpiceIOOptionsHasAudio) == UTMSpiceIOOptionsHasAudio;
        self.spiceConnection.session.shareClipboard = (self.options & UTMSpiceIOOptionsHasClipboardSharing) == UTMSpiceIOOptionsHasClipboardSharing;
        self.spiceConnection.session.pasteboardDelegate = [UTMPasteboard generalPasteboard];
    }
}

#pragma mark - Actions

- (BOOL)startWithError:(NSError * _Nullable *)error {
    if (!self.spice) {
        self.spice = [CSMain sharedInstance];
    }
    if ((self.options & UTMSpiceIOOptionsHasDebugLog) == UTMSpiceIOOptionsHasDebugLog) {
        [self.spice spiceSetDebug:YES];
    }
    // do not need to encode/decode audio locally
    g_setenv("SPICE_DISABLE_OPUS", "1", YES);
    if (![self.spice spiceStart]) {
        if (error) {
            *error = [NSError errorWithDomain:kUTMErrorDomain code:-1 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Failed to start SPICE client.", "UTMSpiceIO")}];
        }
        return NO;
    }
    [self initializeSpiceIfNeeded];
    
    return YES;
}

- (BOOL)connectWithError:(NSError * _Nullable *)error {
    if (self.socketUrl) {
        // need to chdir to workaround AF_UNIX sun_len limitations
        // this is done at connect time because on macOS, the socket directory is in the
        // helper's container which does not exist until the helper launches the first time
        NSString *curdir = self.socketUrl.URLByDeletingLastPathComponent.path;
        if (!curdir || ![NSFileManager.defaultManager changeCurrentDirectoryPath:curdir]) {
            if (error) {
                *error = [NSError errorWithDomain:kUTMErrorDomain code:-1 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Failed to change current directory.", "UTMSpiceIO")}];
            }
            return NO;
        }
    }
    if (![self.spiceConnection connect]) {
        if (error) {
            *error = [NSError errorWithDomain:kUTMErrorDomain code:-1 userInfo:@{NSLocalizedDescriptionKey: NSLocalizedString(@"Internal error trying to connect to SPICE server.", "UTMSpiceIO")}];
        }
        return NO;
    } else {
        return YES;
    }
}

- (void)disconnect {
    [self endSharingDirectory];
    [self.spiceConnection disconnect];
    self.spiceConnection.delegate = nil;
    self.spiceConnection = nil;
    self.spice = nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        self.primaryDisplay = nil;
        [self.mutableDisplays removeAllObjects];
        self.primaryInput = nil;
        self.primarySerial = nil;
        [self.mutableSerials removeAllObjects];
#if defined(WITH_USB)
        self.primaryUsbManager = nil;
#endif
    });
}

- (void)screenshotWithCompletion:(screenshotCallback_t)completion {
    CSDisplay *primaryDisplay = self.primaryDisplay;
    if (primaryDisplay) {
        [self.primaryDisplay screenshotWithCompletion:completion];
    } else {
        completion(nil);
    }
}

#pragma mark - CSConnectionDelegate

- (void)spiceConnected:(CSConnection *)connection {
    NSAssert(connection == self.spiceConnection, @"Unknown connection");
    self.isConnected = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
#if defined(WITH_USB)
        self.primaryUsbManager = connection.usbManager;
        [self.delegate spiceDidChangeUsbManager:connection.usbManager];
#endif
#if defined(WITH_REMOTE)
        [self.connectDelegate remoteInterfaceDidConnect:self];
#endif
    });
}

- (void)spiceInputAvailable:(CSConnection *)connection input:(CSInput *)input {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.primaryInput == nil) {
            self.primaryInput = input;
            [self.delegate spiceDidCreateInput:input];
        }
    });
}

- (void)spiceInputUnavailable:(CSConnection *)connection input:(CSInput *)input {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (self.primaryInput == input) {
            self.primaryInput = nil;
            [self.delegate spiceDidDestroyInput:input];
        }
    });
}

- (void)spiceDisconnected:(CSConnection *)connection {
    self.isConnected = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([self.delegate respondsToSelector:@selector(spiceDidDisconnect)]) {
            [self.delegate spiceDidDisconnect];
        }
    });
}

- (void)spiceError:(CSConnection *)connection code:(CSConnectionError)code message:(nullable NSString *)message {
    self.isConnected = NO;
    dispatch_async(dispatch_get_main_queue(), ^{
#if defined(WITH_REMOTE)
        [self.connectDelegate remoteInterface:self didErrorWithMessage:message];
#else
        [self.connectDelegate qemuInterface:self didErrorWithMessage:message];
#endif
    });
}

- (void)spiceDisplayCreated:(CSConnection *)connection display:(CSDisplay *)display {
    NSAssert(connection == self.spiceConnection, @"Unknown connection");
    dispatch_async(dispatch_get_main_queue(), ^{
        if (display.isPrimaryDisplay) {
            self.primaryDisplay = display;
        }
        [self.mutableDisplays addObject:display];
        [self.delegate spiceDidCreateDisplay:display];
    });
}

- (void)spiceDisplayUpdated:(CSConnection *)connection display:(CSDisplay *)display {
    NSAssert(connection == self.spiceConnection, @"Unknown connection");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.delegate spiceDidUpdateDisplay:display];
    });
}

- (void)spiceDisplayDestroyed:(CSConnection *)connection display:(CSDisplay *)display {
    NSAssert(connection == self.spiceConnection, @"Unknown connection");
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.mutableDisplays removeObject:display];
        if (self.primaryDisplay == display) {
            self.primaryDisplay = nil;
        }
        [self.delegate spiceDidDestroyDisplay:display];
    });
}

- (void)spiceAgentConnected:(CSConnection *)connection supportingFeatures:(CSConnectionAgentFeature)features {
    self.dynamicResolutionSupported = (features & kCSConnectionAgentFeatureMonitorsConfig) != kCSConnectionAgentFeatureNone;
}

- (void)spiceAgentDisconnected:(CSConnection *)connection {
    self.dynamicResolutionSupported = NO;
}

// UTM fork: the Apple Pencil bridge port (com.utm.pen.0)
static CSPort *gUTMPenPort;

void UTMPenSendPacket(const void *bytes, size_t length) {
    CSPort *port = gUTMPenPort;
    if (port && port.isOpen) {
        [port writeData:[NSData dataWithBytes:bytes length:length]];
    }
}

- (void)spiceForwardedPortOpened:(CSConnection *)connection port:(CSPort *)port {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([port.name isEqualToString:@"org.qemu.monitor.qmp.0"]) {
#if !defined(WITH_REMOTE)
            UTMQemuPort *qemuPort = [[UTMQemuPort alloc] initFrom:port];
            [self.connectDelegate qemuInterface:self didCreateMonitorPort:qemuPort];
#endif
        }
        if ([port.name isEqualToString:@"org.qemu.guest_agent.0"]) {
#if !defined(WITH_REMOTE)
            UTMQemuPort *qemuPort = [[UTMQemuPort alloc] initFrom:port];
            [self.connectDelegate qemuInterface:self didCreateGuestAgentPort:qemuPort];
#endif
        }
        if ([port.name isEqualToString:@"com.utm.pen.0"]) {
            gUTMPenPort = port;
        }
        if ([port.name isEqualToString:@"com.utm.battery.0"]) {
            gUTMBatteryPort = port;
#if TARGET_OS_IPHONE
            if (!gUTMBatteryDelegate) {
                gUTMBatteryDelegate = [UTMBatteryPortDelegate new];
            }
            port.delegate = gUTMBatteryDelegate;
            UTMBatteryStartObserving();
            UTMBatterySend();
#endif
        }
        if ([port.name isEqualToString:@"com.utmapp.terminal.0"]) {
            self.primarySerial = port;
        }
        if ([port.name hasPrefix:@"com.utmapp.terminal."]) {
            [self.mutableSerials addObject:port];
            [self.delegate spiceDidCreateSerial:port];
        }
    });
}

- (void)spiceForwardedPortClosed:(CSConnection *)connection port:(CSPort *)port {
    dispatch_async(dispatch_get_main_queue(), ^{
        if ([port.name isEqualToString:@"org.qemu.monitor.qmp.0"]) {
        }
        if ([port.name isEqualToString:@"org.qemu.guest_agent.0"]) {
        }
        if (gUTMPenPort == port) {
            gUTMPenPort = nil;
        }
        if (gUTMBatteryPort == port) {
            gUTMBatteryPort = nil;
        }
        if ([port.name hasPrefix:@"com.utmapp.terminal."]) {
            [self.mutableSerials removeObject:port];
            if (self.primarySerial == port) {
                self.primarySerial = nil;
            }
            [self.delegate spiceDidDestroySerial:port];
        }
    });
}

#pragma mark - Shared Directory

- (void)changeSharedDirectory:(NSURL *)url {
    if (self.sharedDirectory) {
        [self endSharingDirectory];
    }
    self.sharedDirectory = url;
    [self startSharingDirectory];
}

- (void)startSharingDirectory {
    if (self.sharedDirectory) {
        UTMLog(@"setting share directory to %@", self.sharedDirectory.path);
        [self.sharedDirectory startAccessingSecurityScopedResource];
        [self.spiceConnection.session setSharedDirectory:self.sharedDirectory.path readOnly:(self.options & UTMSpiceIOOptionsIsShareReadOnly) == UTMSpiceIOOptionsIsShareReadOnly];
    }
}

- (void)endSharingDirectory {
    if (self.sharedDirectory) {
        [self.sharedDirectory stopAccessingSecurityScopedResource];
        self.sharedDirectory = nil;
        UTMLog(@"ended share directory sharing");
    }
}

#pragma mark - Properties

- (void)setDelegate:(id<UTMSpiceIODelegate>)delegate {
    _delegate = delegate;
    dispatch_async(dispatch_get_main_queue(), ^{
        // make sure to send initial data
        if (self.primaryInput) {
            [self.delegate spiceDidCreateInput:self.primaryInput];
        }
        if (self.primaryDisplay) {
            [self.delegate spiceDidCreateDisplay:self.primaryDisplay];
        }
        if (self.primarySerial) {
            [self.delegate spiceDidCreateSerial:self.primarySerial];
        }
#if defined(WITH_USB)
        if (self.primaryUsbManager) {
            [self.delegate spiceDidChangeUsbManager:self.primaryUsbManager];
        }
#endif
        if ([self.delegate respondsToSelector:@selector(spiceDynamicResolutionSupportDidChange:)]) {
            [self.delegate spiceDynamicResolutionSupportDidChange:self.dynamicResolutionSupported];
        }
        for (CSDisplay *display in self.mutableDisplays) {
            if (display != self.primaryDisplay) {
                [self.delegate spiceDidCreateDisplay:display];
            }
        }
        for (CSPort *port in self.mutableSerials) {
            if (port != self.primarySerial) {
                [self.delegate spiceDidCreateSerial:port];
            }
        }
    });
}

- (void)setDynamicResolutionSupported:(BOOL)dynamicResolutionSupported {
    if (_dynamicResolutionSupported != dynamicResolutionSupported) {
        if ([self.delegate respondsToSelector:@selector(spiceDynamicResolutionSupportDidChange:)]) {
            [self.delegate spiceDynamicResolutionSupportDidChange:dynamicResolutionSupported];
        }
    }
    _dynamicResolutionSupported = dynamicResolutionSupported;
}

@end
