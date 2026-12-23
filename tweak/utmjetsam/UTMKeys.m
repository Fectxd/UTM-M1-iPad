// UTMKeys: while UTM is the foreground app, give it every hardware-keyboard
// shortcut (Cmd-Space, Cmd-Tab, Cmd-H, Globe, ...) so the Windows key works
// inside the VM.
//
// SpringBoard claims system shortcuts by registering key commands with
// backboardd (BKSHIDEventDeliveryMIGService -setKeyCommandsRegistrations:);
// registered chords are routed to SpringBoard instead of the focused app.
// This dylib (SpringBoard only) remembers the latest registrations and, while
// UTM says it is capturing, hands backboardd an empty list instead.  UTM posts
// the Darwin notification "com.utm.keys.capture" with its pid as state (0 =
// release).  If UTM dies while capturing, a kernel process-exit event
// (DISPATCH_SOURCE_TYPE_PROC) restores the shortcuts; nothing is polled.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

@interface NSObject (UTMKeysPrivate)
- (id)keyboardFocusTarget;
@end
#include <dlfcn.h>
#include <notify.h>
#include <os/log.h>
#include <signal.h>
#include <string.h>
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

static os_log_t gLog;
static id gService;                 // BKSHIDEventDeliveryMIGService instance
static NSArray *gRegistrations;     // what SpringBoard last asked for
static pid_t gCapturePid;           // UTM pid while capturing, else 0
static void (*orig_setRegs)(id, SEL, NSArray *);
static void (*orig_setRules)(id, SEL, NSArray *);
static NSArray *gRules;             // key command dispatching rules
static void (*orig_setDeferring)(id, SEL, NSArray *);
static NSArray *gDeferring;         // HID event deferring rules (all of them)
static dispatch_source_t gExitWatch;
static void setCapture(pid_t pid);

/* While capturing, drop only the deferring rules that send keyboard events
 * to SpringBoard's system key command overlay (where Cmd-Space / Cmd-Tab are
 * recognised); everything else keeps routing keys normally. */
static BOOL isOverlayRule(id rule) {
    NSString *d = [rule description];
    return [d rangeOfString:@"systemKeyCommandOverlay" options:NSCaseInsensitiveSearch].location != NSNotFound ||
           [d rangeOfString:@"KeyCommandOverlay" options:NSCaseInsensitiveSearch].location != NSNotFound;
}

static NSArray *filteredDeferring(NSArray *rules) {
    if (!gCapturePid) {
        return rules;
    }
    NSMutableArray *kept = [NSMutableArray array];
    for (id r in rules) {
        if (!isOverlayRule(r)) {
            [kept addObject:r];
        }
    }
    return kept;
}

static void apply(void) {
    if (!gService || !orig_setRegs) {
        return;
    }
    NSArray *regs = gCapturePid ? @[] : (gRegistrations ?: @[]);
    orig_setRegs(gService, @selector(setKeyCommandsRegistrations:), regs);
    if (orig_setDeferring && gDeferring) {
        NSArray *use = filteredDeferring(gDeferring);
        orig_setDeferring(gService, @selector(setDeferringRules:), use);
        os_log(gLog, "UTMKeys: deferring rules %lu -> %lu", (unsigned long)gDeferring.count, (unsigned long)use.count);
    }
    if (orig_setRules && gRules) {
        orig_setRules(gService, @selector(setKeyCommandsDispatchingRules:), gCapturePid ? @[] : gRules);
    }
    os_log(gLog, "UTMKeys: %{public}s (%lu registrations, %lu dispatching rules held)",
           gCapturePid ? "capturing for UTM" : "restored", (unsigned long)gRegistrations.count,
           (unsigned long)gRules.count);
}

static void hooked_setRegs(id self, SEL _cmd, NSArray *regs) {
    gService = self;
    gRegistrations = [regs copy];
    orig_setRegs(self, _cmd, gCapturePid ? @[] : regs);
}


static void watchExit(pid_t pid) {
    if (gExitWatch) {
        dispatch_source_cancel(gExitWatch);
        gExitWatch = nil;
    }
    if (!pid) {
        return;
    }
    gExitWatch = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT,
                                        dispatch_get_main_queue());
    dispatch_source_set_event_handler(gExitWatch, ^{
        os_log(gLog, "UTMKeys: UTM pid %d exited while capturing", pid);
        setCapture(0);
    });
    dispatch_resume(gExitWatch);
}

/* The deferring rules are rewritten on every keyboard focus change, whatever
 * path caused it (tap into a Stage Manager window, app switcher, ...), and
 * the rule for the focused scene names it.  Use that as a second, more
 * reliable focus signal. */
static pid_t utmPidInRules(NSArray *rules) {
    for (id r in rules) {
        NSString *d = [r description];
        NSRange u = [d rangeOfString:@"com.utmapp.UTM"];
        if (u.location == NSNotFound || isOverlayRule(r)) {
            continue;
        }
        NSRange p = [d rangeOfString:@"pid=" options:NSBackwardsSearch range:NSMakeRange(0, u.location)];
        if (p.location == NSNotFound) {
            p = [d rangeOfString:@"pid="];
        }
        if (p.location != NSNotFound) {
            pid_t pid = (pid_t)[[d substringFromIndex:NSMaxRange(p)] intValue];
            if (pid > 0) {
                return pid;
            }
        }
    }
    return 0;
}

static void hooked_setDeferring(id self, SEL _cmd, NSArray *rules) {
    gService = self;
    gDeferring = [rules copy];
    pid_t utm = utmPidInRules(rules);
    if (utm > 0 && utm != gCapturePid) {
        /* only ever turns capture on: release stays with the focus policy
         * hook and the process-exit watch */
        os_log(gLog, "UTMKeys: deferring rules say UTM has focus (pid %d)", utm);
        setCapture(utm);
    }
    NSArray *use = filteredDeferring(rules);
    if (use.count != rules.count) {
        os_log(gLog, "UTMKeys: withheld %lu overlay deferring rule(s)", (unsigned long)(rules.count - use.count));
    }
    orig_setDeferring(self, _cmd, use);
}

static void hooked_setRules(id self, SEL _cmd, NSArray *rules) {
    gService = self;
    gRules = [rules copy];
    orig_setRules(self, _cmd, gCapturePid ? @[] : rules);
}

static void setCapture(pid_t pid) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (pid == gCapturePid) {
            return;
        }
        gCapturePid = pid;
        watchExit(pid);
        apply();
    });
}

/* Keyboard focus follows the foreground app, so SpringBoard's own focus
 * policy changes tell us when UTM gains / loses the keyboard; no UTM-side
 * support needed.  Read-only: the original setter always runs first. */
static void (*orig_setPolicy)(id, SEL, id);

static pid_t pidOfFocusTarget(id policy) {
    id target = [policy respondsToSelector:@selector(keyboardFocusTarget)] ? [policy keyboardFocusTarget] : nil;
    if (!target) {
        return 0;
    }
    @try {
        id pid = [target valueForKey:@"pid"];
        if ([pid respondsToSelector:@selector(intValue)]) {
            return (pid_t)[pid intValue];
        }
    } @catch (NSException *e) {
    }
    return 0;
}

static BOOL isUTM(pid_t pid) {
    char path[4096];
    return pid > 0 && proc_pidpath(pid, path, sizeof(path)) > 0 && strstr(path, "/UTM.app/") != NULL;
}

static void hooked_setPolicy(id self, SEL _cmd, id policy) {
    orig_setPolicy(self, _cmd, policy);
    pid_t pid = pidOfFocusTarget(policy);
    static pid_t last = -1;
    if (pid != last) {
        last = pid;
        id target = [policy respondsToSelector:@selector(keyboardFocusTarget)] ? [policy keyboardFocusTarget] : nil;
        os_log(gLog, "UTMKeys: keyboard focus -> pid %d (%{public}@)", pid, [target description] ?: @"nil");
    }
    setCapture(isUTM(pid) ? pid : 0);
}

__attribute__((constructor)) static void utm_keys_init(void) {
    gLog = os_log_create("com.utm.keys", "tweak");
    Class cls = objc_getClass("BKSHIDEventDeliveryMIGService");
    if (!cls) {
        os_log_error(gLog, "UTMKeys: BKSHIDEventDeliveryMIGService not found");
        return;
    }
    static const char *substrates[] = {
        "/var/jb/usr/lib/libellekit.dylib", "/var/jb/usr/lib/libsubstrate.dylib", "/usr/lib/libsubstrate.dylib",
    };
    void (*hookMsg)(Class, SEL, IMP, IMP *) = NULL;
    for (unsigned i = 0; i < 3 && !hookMsg; i++) {
        void *h = dlopen(substrates[i], RTLD_NOW);
        if (h) {
            hookMsg = (void (*)(Class, SEL, IMP, IMP *))dlsym(h, "MSHookMessageEx");
        }
    }
    if (!hookMsg) {
        os_log_error(gLog, "UTMKeys: MSHookMessageEx not available");
        return;
    }
    hookMsg(cls, @selector(setKeyCommandsRegistrations:), (IMP)hooked_setRegs, (IMP *)&orig_setRegs);
    if (class_getInstanceMethod(cls, @selector(setDeferringRules:))) {
        hookMsg(cls, @selector(setDeferringRules:), (IMP)hooked_setDeferring, (IMP *)&orig_setDeferring);
    }
    if (class_getInstanceMethod(cls, @selector(setKeyCommandsDispatchingRules:))) {
        hookMsg(cls, @selector(setKeyCommandsDispatchingRules:), (IMP)hooked_setRules, (IMP *)&orig_setRules);
    }
    Class focus = objc_getClass("SBWorkspaceKeyboardFocusController");
    if (focus && class_getInstanceMethod(focus, @selector(_setKeyboardFocusPolicy:))) {
        hookMsg(focus, @selector(_setKeyboardFocusPolicy:), (IMP)hooked_setPolicy, (IMP *)&orig_setPolicy);
        os_log(gLog, "UTMKeys: following SpringBoard keyboard focus");
    }

    int token = 0;
    notify_register_dispatch("com.utm.keys.capture", &token, dispatch_get_main_queue(), ^(int t) {
        uint64_t state = 0;
        notify_get_state(t, &state);
        setCapture((pid_t)state);
    });
    os_log(gLog, "UTMKeys: hooked setKeyCommandsRegistrations: in SpringBoard pid %d", getpid());
}
