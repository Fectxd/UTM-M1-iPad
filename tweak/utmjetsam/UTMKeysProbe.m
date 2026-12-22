// UTMKeysProbe (step 1 of "pass all keyboard shortcuts to UTM"): loaded into
// SpringBoard, it only *reads*: after start-up it lists the classes and
// methods that look related to hardware-keyboard shortcuts (Cmd-Tab,
// Cmd-Space, Globe, key commands, HID event deferring) and writes them to
// /var/mobile/Library/Logs/utm-keys-dump.txt.  No hooks, no behaviour change.
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

static BOOL interesting(const char *name) {
    static const char *keys[] = {
        "KeyCommand", "KeyboardShortcut", "HardwareKey", "HardwareKeyboard", "KeyboardFocus",
        "Deferring", "HIDEvent", "Spotlight", "AppSwitcherKey", "CommandTab", "Globe", "KeyChord", NULL,
    };
    for (int i = 0; keys[i]; i++) {
        if (strstr(name, keys[i])) {
            return YES;
        }
    }
    return NO;
}

static void dumpMethods(NSMutableString *out, Class cls, BOOL meta) {
    unsigned int n = 0;
    Method *list = class_copyMethodList(meta ? object_getClass(cls) : cls, &n);
    for (unsigned int i = 0; i < n; i++) {
        [out appendFormat:@"    %c%s\n", meta ? '+' : '-', sel_getName(method_getName(list[i]))];
    }
    free(list);
}

__attribute__((constructor)) static void utm_keys_probe(void) {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC), dispatch_get_global_queue(QOS_CLASS_BACKGROUND, 0), ^{
        @autoreleasepool {
            NSMutableString *out = [NSMutableString stringWithFormat:@"UTMKeysProbe in %s pid %d\n",
                                                                     getprogname(), getpid()];
            unsigned int count = 0;
            Class *classes = objc_copyClassList(&count);
            for (unsigned int i = 0; i < count; i++) {
                const char *name = class_getName(classes[i]);
                if (!interesting(name)) {
                    continue;
                }
                Class sup = class_getSuperclass(classes[i]);
                [out appendFormat:@"%s : %s  [%s]\n", name, sup ? class_getName(sup) : "-",
                                  class_getImageName(classes[i]) ?: "?"];
                dumpMethods(out, classes[i], NO);
                dumpMethods(out, classes[i], YES);
            }
            free(classes);
            [out writeToFile:@"/var/mobile/Library/Logs/utm-keys-dump.txt" atomically:YES
                    encoding:NSUTF8StringEncoding error:nil];
        }
    });
}
