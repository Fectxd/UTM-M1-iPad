// UTMJetsam: keep RunningBoard from putting a fatal jetsam limit on UTM.
//
// runningboardd sets every app's memory limit through memorystatus_control().
// On state changes it re-applies a fatal "Hard Active" limit (8192 MB on an
// 8 GB M1 iPad), which UTM running a multi-GB VM keeps crossing.  This dylib is
// loaded into runningboardd only (see UTMJetsam.plist).  It hooks
// memorystatus_control and, when the target process is UTM (its executable
// lives in a UTM.app bundle), turns limit-setting calls into a non-fatal 1 TB
// limit.  Every other process and every other command is passed through
// untouched.
#include <dlfcn.h>
#include <os/log.h>
#include <stdbool.h>
#include <stdint.h>
#include <string.h>
#include <unistd.h>

#define MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK 5
#define MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT 6
#define MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES 7
#define UTM_LIMIT_MB (1024 * 1024)
#define PROC_PIDPATHINFO_MAXSIZE 4096
/* libproc.h is not in the iOS SDK; the function is in libsystem */
extern int proc_pidpath(int pid, void *buffer, uint32_t buffersize);

typedef struct {
    int32_t memlimit_active;
    uint32_t memlimit_active_attr;
    int32_t memlimit_inactive;
    uint32_t memlimit_inactive_attr;
} utm_memlimit_properties_t;

typedef int (*memorystatus_control_t)(uint32_t, int32_t, uint32_t, void *, size_t);
static memorystatus_control_t orig_memorystatus_control;
static os_log_t utm_log;

static bool is_utm(int32_t pid) {
    if (pid <= 0) {
        return false;
    }
    char path[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, path, sizeof(path)) <= 0) {
        return false;
    }
    return strstr(path, "/UTM.app/") != NULL;
}

static int hooked_memorystatus_control(uint32_t command, int32_t pid, uint32_t flags, void *buffer, size_t size) {
    if ((command == MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES ||
         command == MEMORYSTATUS_CMD_SET_JETSAM_TASK_LIMIT ||
         command == MEMORYSTATUS_CMD_SET_JETSAM_HIGH_WATER_MARK) && is_utm(pid)) {
        utm_memlimit_properties_t prop = {UTM_LIMIT_MB, 0, UTM_LIMIT_MB, 0};
        int ret = orig_memorystatus_control(MEMORYSTATUS_CMD_SET_MEMLIMIT_PROPERTIES, pid, 0, &prop, sizeof(prop));
        os_log(utm_log, "UTMJetsam: pid %d cmd %u flags %u -> non-fatal %d MB (ret %d)", pid, command, flags,
               UTM_LIMIT_MB, ret);
        return 0;
    }
    return orig_memorystatus_control(command, pid, flags, buffer, size);
}

__attribute__((constructor)) static void utm_jetsam_init(void) {
    utm_log = os_log_create("com.utm.jetsam", "tweak");
    void *target = dlsym(RTLD_DEFAULT, "memorystatus_control");
    if (!target) {
        os_log_error(utm_log, "UTMJetsam: memorystatus_control not found");
        return;
    }
    static const char *substrates[] = {
        "/var/jb/usr/lib/libellekit.dylib",
        "/var/jb/usr/lib/libsubstrate.dylib",
        "/usr/lib/libsubstrate.dylib",
    };
    void (*hook)(void *, void *, void **) = NULL;
    for (unsigned i = 0; i < sizeof(substrates) / sizeof(substrates[0]) && !hook; i++) {
        void *h = dlopen(substrates[i], RTLD_NOW);
        if (h) {
            hook = (void (*)(void *, void *, void **))dlsym(h, "MSHookFunction");
        }
    }
    if (!hook) {
        os_log_error(utm_log, "UTMJetsam: MSHookFunction not available");
        return;
    }
    hook(target, (void *)hooked_memorystatus_control, (void **)&orig_memorystatus_control);
    os_log(utm_log, "UTMJetsam: hooked memorystatus_control in pid %d", getpid());
}
