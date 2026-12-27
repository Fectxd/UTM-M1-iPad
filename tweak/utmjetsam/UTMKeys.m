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
#include <ptrauth.h>
#include <notify.h>
#include <os/log.h>
#include <signal.h>
#include <string.h>
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

static os_log_t gLog;
/* SpringBoard may hold more than one BKSHIDEventDeliveryMIGService (its own
 * and UIKit's); each sends its own registrations / rules to backboardd, so
 * all of them must be withheld, not just the last one seen. */
static NSMapTable<id, NSMutableDictionary *> *gServices; // weak service -> state
static pid_t gCapturePid;           // UTM pid while capturing, else 0
static void (*orig_setRegs)(id, SEL, NSArray *);
static void (*orig_setRules)(id, SEL, NSArray *);
static void (*orig_setDeferring)(id, SEL, NSArray *);
static dispatch_source_t gExitWatch;
static void setCapture(pid_t pid);

static NSObject *gLock;

static NSMutableDictionary *stateFor(id service) {
    @synchronized(gLock) {
    if (!gServices) {
        gServices = [NSMapTable weakToStrongObjectsMapTable];
    }
    NSMutableDictionary *st = [gServices objectForKey:service];
    if (!st) {
        st = [NSMutableDictionary dictionary];
        [gServices setObject:st forKey:service];
        os_log(gLog, "UTMKeys: tracking HID delivery service %p (%lu total)", service, (unsigned long)gServices.count);
    }
    return st;
    }
}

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
    NSUInteger n = 0;
    NSMutableArray *services = [NSMutableArray array], *states = [NSMutableArray array];
    @synchronized(gLock) {
        for (id service in gServices) {
            [services addObject:service];
            [states addObject:[[gServices objectForKey:service] copy]];
        }
    }
    for (NSUInteger i = 0; i < services.count; i++) {
        id service = services[i];
        NSDictionary *st = states[i];
        NSArray *regs = st[@"regs"], *rules = st[@"rules"], *deferring = st[@"deferring"];
        if (gCapturePid) {
            /* debug 0.5.1: what this service had registered, to see whether Cmd-Space is in it */
            NSString *d = [NSString stringWithFormat:@"regs=%lu rules=%lu defer=%lu %@ | %@", (unsigned long)regs.count,
                                                     (unsigned long)rules.count, (unsigned long)deferring.count,
                                                     regs ?: @[], rules ?: @[]];
            for (NSUInteger o = 0; o < d.length && o < 6000; o += 900) {
                os_log(gLog, "UTMKeys[%{public}s] dump: %{public}@", getprogname(),
                       [d substringWithRange:NSMakeRange(o, MIN((NSUInteger)900, d.length - o))]);
            }
        }
        if (regs && orig_setRegs) {
            orig_setRegs(service, @selector(setKeyCommandsRegistrations:), gCapturePid ? @[] : regs);
        }
        if (deferring && orig_setDeferring) {
            orig_setDeferring(service, @selector(setDeferringRules:), filteredDeferring(deferring));
        }
        if (rules && orig_setRules) {
            orig_setRules(service, @selector(setKeyCommandsDispatchingRules:), gCapturePid ? @[] : rules);
        }
        n++;
    }
    os_log(gLog, "UTMKeys[%{public}s]: %{public}s on %lu service(s)", getprogname(),
           gCapturePid ? "capturing for UTM" : "restored", (unsigned long)n);
}

static void hooked_setRegs(id self, SEL _cmd, NSArray *regs) {
    NSMutableDictionary *st = stateFor(self);
    @synchronized(gLock) { st[@"regs"] = [regs copy] ?: @[]; }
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
    NSMutableDictionary *st = stateFor(self);
    @synchronized(gLock) { st[@"deferring"] = [rules copy] ?: @[]; }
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
    NSMutableDictionary *st = stateFor(self);
    @synchronized(gLock) { st[@"rules"] = [rules copy] ?: @[]; }
    orig_setRules(self, _cmd, gCapturePid ? @[] : rules);
}

/* SpringBoard decides (it sees keyboard focus) and broadcasts the decision
 * on com.utm.keys.state; the other processes that register system key
 * commands with backboardd (Spotlight claims Cmd-Space itself) follow it. */
static BOOL gIsDecider;
static int gStateToken = -1;

static void setCapture(pid_t pid) {
    dispatch_async(dispatch_get_main_queue(), ^{
        if (pid == gCapturePid) {
            return;
        }
        gCapturePid = pid;
        watchExit(pid);
        apply();
        if (gIsDecider) {
            if (gStateToken < 0) {
                notify_register_check("com.utm.keys.state", &gStateToken);
            }
            notify_set_state(gStateToken, (uint64_t)pid);
            notify_post("com.utm.keys.state");
        }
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

/* debug 0.5.2: name the Objective-C method a return address falls in.  The
 * shared cache strips C symbols but the runtime still knows every method's
 * IMP, so take the closest IMP at or below the address in the same image. */
static NSString *symbolicate(uintptr_t addr) {
    Dl_info info;
    if (!dladdr((const void *)addr, &info) || !info.dli_fname) {
        return [NSString stringWithFormat:@"0x%lx ?", (unsigned long)addr];
    }
    const char *base = strrchr(info.dli_fname, '/');
    base = base ? base + 1 : info.dli_fname;
    uintptr_t best = 0;
    NSString *bestName = nil;
    unsigned int nclasses = 0;
    const char **names = objc_copyClassNamesForImage(info.dli_fname, &nclasses);
    for (unsigned int i = 0; i < nclasses; i++) {
        Class cls = objc_getClass(names[i]);
        for (int meta = 0; meta < 2 && cls; meta++) {
            Class c = meta ? object_getClass((id)cls) : cls;
            unsigned int nm = 0;
            Method *methods = class_copyMethodList(c, &nm);
            for (unsigned int m = 0; m < nm; m++) {
                uintptr_t imp = (uintptr_t)ptrauth_strip((void *)method_getImplementation(methods[m]),
                                                         ptrauth_key_function_pointer);
                if (imp <= addr && imp > best) {
                    best = imp;
                    bestName = [NSString stringWithFormat:@"%c[%s %s]", meta ? '+' : '-', names[i],
                                                         sel_getName(method_getName(methods[m]))];
                }
            }
            free(methods);
        }
    }
    free(names);
    if (bestName && addr - best < 0x10000) {
        return [NSString stringWithFormat:@"%s %@ +0x%lx", base, bestName, (unsigned long)(addr - best)];
    }
    if (info.dli_sname) {
        return [NSString stringWithFormat:@"%s %s +0x%lx", base, info.dli_sname,
                                          (unsigned long)(addr - (uintptr_t)info.dli_saddr)];
    }
    return [NSString stringWithFormat:@"%s +0x%lx", base, (unsigned long)(addr - (uintptr_t)info.dli_fbase)];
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
    static int stolenLogged;
    if (pid > 0 && gCapturePid && !isUTM(pid) && stolenLogged < 3) {
        /* debug 0.5.2: who moved focus away from UTM while we were capturing
         * (Spotlight): one line per frame, Objective-C methods named */
        stolenLogged++;
        NSArray<NSNumber *> *frames = [NSThread callStackReturnAddresses];
        NSUInteger n = MIN((NSUInteger)48, frames.count);
        for (NSUInteger i = 0; i < n; i++) {
            os_log(gLog, "UTMKeys: steal#%d #%02lu %{public}@", stolenLogged, (unsigned long)i,
                   symbolicate((uintptr_t)ptrauth_strip((void *)(uintptr_t)frames[i].unsignedLongLongValue, ptrauth_key_return_address)));
        }
    }
    if (pid <= 0) {
        return; /* transient "no target" while focus moves: keep the state */
    }
    setCapture(isUTM(pid) ? pid : 0);
}

__attribute__((constructor)) static void utm_keys_init(void) {
    gLog = os_log_create("com.utm.keys", "tweak");
    gLock = [NSObject new];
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
    gIsDecider = objc_getClass("SBWorkspaceKeyboardFocusController") != Nil;
    if (!gIsDecider) {
        int stateToken = 0;
        notify_register_dispatch("com.utm.keys.state", &stateToken, dispatch_get_main_queue(), ^(int t) {
            uint64_t state = 0;
            notify_get_state(t, &state);
            setCapture((pid_t)state);
        });
        /* pick up the current decision when this process starts mid-capture */
        uint64_t now = 0;
        notify_get_state(stateToken, &now);
        if (now) {
            setCapture((pid_t)now);
        }
    }
    notify_register_dispatch("com.utm.keys.capture", &token, dispatch_get_main_queue(), ^(int t) {
        uint64_t state = 0;
        notify_get_state(t, &state);
        setCapture((pid_t)state);
    });
    os_log(gLog, "UTMKeys: hooked setKeyCommandsRegistrations: in %{public}s pid %d", getprogname(), getpid());
}
