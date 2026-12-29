// UTM Pen: Apple Pencil -> Windows Ink bridge for UTM on iPad.
// Reads fixed 16-byte packets from the virtio-serial port com.utm.pen.0 and
// injects them as a synthetic pen (pressure, tilt) with InjectSyntheticPointerInput.
// No driver, no signing.
//
// Modes:
//   utmpen.exe            agent: read the port and inject (current session)
//   utmpen.exe --service  Windows service (LocalSystem, auto start): keeps one
//                         agent running as SYSTEM in the active console session,
//                         relaunching it on logon / logoff / user switch
//   utmpen.exe --agent    agent started by the service; follows the input
//                         desktop so the pen also works on the lock screen and UAC
#define WIN32_LEAN_AND_MEAN
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <share.h>
#include <wtsapi32.h>
#include <userenv.h>
#include <setupapi.h>
#include <initguid.h>
#include <batclass.h>
#include <winioctl.h>

#pragma pack(push, 1)
struct PenPacket {
    uint16_t magic;     // 'UP' = 0x5055
    uint8_t flags;      // bit0 contact, bit1 in range, bit2 barrel, bit3 eraser
    uint8_t version;    // 1
    uint16_t x, y;      // 0..65535 across the guest display
    uint16_t pressure;  // 0..1024
    int16_t tiltX, tiltY; // degrees, -90..90
    uint16_t rotation;  // degrees, 0..359
};
#pragma pack(pop)
static_assert(sizeof(PenPacket) == 16, "packet size");

static const uint16_t kMagic = 0x5055;
static FILE *gLog;

static void Log(const char *fmt, ...) {
    if (!gLog) return;
    va_list ap;
    va_start(ap, fmt);
    vfprintf(gLog, fmt, ap);
    va_end(ap);
    fputc('\n', gLog);
    fflush(gLog);
}

static HSYNTHETICPOINTERDEVICE gDevice;
static bool gContact;
static bool gInRange;

static bool gFollowDesktop;
static wchar_t gDesktopName[128];

/* The agent started by the service runs as SYSTEM and follows the input
 * desktop (Default / Winlogon for the lock screen and UAC prompts).  The
 * synthetic pointer device belongs to the thread's desktop, so recreate it
 * after a switch. */
static void FollowInputDesktop() {
    if (!gFollowDesktop) return;
    HDESK desk = OpenInputDesktop(0, FALSE, GENERIC_ALL);
    if (!desk) return;
    wchar_t name[128] = {};
    DWORD needed = 0;
    GetUserObjectInformationW(desk, UOI_NAME, name, sizeof(name), &needed);
    if (wcscmp(name, gDesktopName) == 0) {
        CloseDesktop(desk);
        return;
    }
    if (!SetThreadDesktop(desk)) {
        Log("SetThreadDesktop(%ls) failed: %lu", name, GetLastError());
        CloseDesktop(desk);
        return;
    }
    wcscpy_s(gDesktopName, name);
    if (gDevice) DestroySyntheticPointerDevice(gDevice);
    gDevice = CreateSyntheticPointerDevice(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
    gContact = gInRange = false;
    Log("input desktop: %ls (device %p)", name, gDevice);
}

static void Inject(const PenPacket &p) {
    FollowInputDesktop();
    if (!gDevice) return;
    bool contact = (p.flags & 1) != 0;
    bool inRange = contact || (p.flags & 2) != 0;

    POINTER_TYPE_INFO info = {};
    info.type = PT_PEN;
    POINTER_PEN_INFO &pen = info.penInfo;
    pen.pointerInfo.pointerType = PT_PEN;
    pen.pointerInfo.pointerId = 0;
    int w = GetSystemMetrics(SM_CXSCREEN), h = GetSystemMetrics(SM_CYSCREEN);
    pen.pointerInfo.ptPixelLocation.x = (LONG)((int64_t)p.x * (w - 1) / 65535);
    pen.pointerInfo.ptPixelLocation.y = (LONG)((int64_t)p.y * (h - 1) / 65535);

    POINTER_FLAGS flags = POINTER_FLAG_NONE;
    if (contact && !gContact) {
        flags = POINTER_FLAG_DOWN | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
    } else if (contact) {
        flags = POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE | POINTER_FLAG_INCONTACT;
    } else if (gContact) {
        flags = POINTER_FLAG_UP | (inRange ? POINTER_FLAG_INRANGE : POINTER_FLAG_NONE);
    } else if (inRange) {
        flags = POINTER_FLAG_UPDATE | POINTER_FLAG_INRANGE;
    } else if (gInRange) {
        flags = POINTER_FLAG_UPDATE; // leaving range
    } else {
        return;
    }
    if (p.flags & 4) pen.penFlags |= PEN_FLAG_BARREL;
    if (p.flags & 8) pen.penFlags |= PEN_FLAG_ERASER;
    pen.pointerInfo.pointerFlags = flags;
    pen.penMask = PEN_MASK_PRESSURE | PEN_MASK_ROTATION | PEN_MASK_TILT_X | PEN_MASK_TILT_Y;
    pen.pressure = contact ? (p.pressure ? (p.pressure > 1024 ? 1024 : p.pressure) : 1) : 0;
    pen.rotation = p.rotation % 360;
    pen.tiltX = p.tiltX < -90 ? -90 : (p.tiltX > 90 ? 90 : p.tiltX);
    pen.tiltY = p.tiltY < -90 ? -90 : (p.tiltY > 90 ? 90 : p.tiltY);

    if (!InjectSyntheticPointerInput(gDevice, &info, 1)) {
        Log("inject failed: %lu (flags 0x%x)", GetLastError(), flags);
    }
    // a lift that also leaves range needs a follow-up "out of range" frame
    if ((flags & POINTER_FLAG_UP) && !inRange) {
        pen.pointerInfo.pointerFlags = POINTER_FLAG_UPDATE;
        pen.pressure = 0;
        InjectSyntheticPointerInput(gDevice, &info, 1);
    }
    gContact = contact;
    gInRange = inRange;
}


static void OpenLog(const wchar_t *path) {
    if (path) {
        gLog = _wfsopen(path, L"a", _SH_DENYNO); // shared by the service and its agent
        return;
    }
    wchar_t logPath[MAX_PATH];
    DWORD n = GetTempPathW(MAX_PATH, logPath);
    if (n && n < MAX_PATH - 16) {
        wcscat_s(logPath, L"utmpen.log");
        _wfopen_s(&gLog, logPath, L"w");
    }
}

static int RunAgent() {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    if (!gFollowDesktop) {
        gDevice = CreateSyntheticPointerDevice(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
        if (!gDevice) {
            Log("CreateSyntheticPointerDevice failed: %lu", GetLastError());
            return 1;
        }
    } else {
        FollowInputDesktop();
    }
    Log("UTM Pen agent started");

    for (;;) {
        HANDLE port = CreateFileW(L"\\\\.\\Global\\com.utm.pen.0", GENERIC_READ, 0, nullptr, OPEN_EXISTING, 0, nullptr);
        if (port == INVALID_HANDLE_VALUE) {
            Sleep(2000);
            continue;
        }
        Log("port opened");
        uint8_t buf[4096];
        size_t have = 0;
        for (;;) {
            DWORD got = 0;
            if (!ReadFile(port, buf + have, (DWORD)(sizeof(buf) - have), &got, nullptr)) {
                Log("read failed: %lu", GetLastError());
                break;
            }
            if (got == 0) {
                Sleep(5);
                continue;
            }
            have += got;
            size_t i = 0;
            while (have - i >= sizeof(PenPacket)) {
                PenPacket pkt;
                memcpy(&pkt, buf + i, sizeof(pkt));
                if (pkt.magic != kMagic) { // resync
                    i++;
                    continue;
                }
                Inject(pkt);
                i += sizeof(PenPacket);
            }
            memmove(buf, buf + i, have - i);
            have -= i;
        }
        CloseHandle(port);
        gContact = gInRange = false;
        Sleep(1000);
    }
}

// ---------------------------------------------------------------- service
static const wchar_t *kServiceName = L"UTMPen";
static SERVICE_STATUS_HANDLE gStatusHandle;
static SERVICE_STATUS gStatus;
static HANDLE gStopEvent;

static void SetState(DWORD state) {
    gStatus.dwServiceType = SERVICE_WIN32_OWN_PROCESS;
    gStatus.dwCurrentState = state;
    gStatus.dwControlsAccepted = state == SERVICE_RUNNING ? SERVICE_ACCEPT_STOP | SERVICE_ACCEPT_SHUTDOWN : 0;
    SetServiceStatus(gStatusHandle, &gStatus);
}

static DWORD WINAPI ServiceCtrl(DWORD control, DWORD, LPVOID, LPVOID) {
    if (control == SERVICE_CONTROL_STOP || control == SERVICE_CONTROL_SHUTDOWN) {
        SetState(SERVICE_STOP_PENDING);
        SetEvent(gStopEvent);
    }
    return NO_ERROR;
}

/* Start "utmpen.exe --agent" as SYSTEM inside session `session`. */
static HANDLE LaunchAgent(DWORD session) {
    HANDLE self = nullptr, token = nullptr;
    if (!OpenProcessToken(GetCurrentProcess(), TOKEN_DUPLICATE | TOKEN_QUERY, &self)) return nullptr;
    BOOL ok = DuplicateTokenEx(self, MAXIMUM_ALLOWED, nullptr, SecurityImpersonation, TokenPrimary, &token);
    CloseHandle(self);
    if (!ok) return nullptr;
    if (!SetTokenInformation(token, TokenSessionId, &session, sizeof(session))) {
        Log("SetTokenInformation(session %lu) failed: %lu", session, GetLastError());
        CloseHandle(token);
        return nullptr;
    }
    wchar_t exe[MAX_PATH];
    GetModuleFileNameW(nullptr, exe, MAX_PATH);
    wchar_t cmd[MAX_PATH + 32];
    swprintf_s(cmd, L"\"%s\" --agent", exe);
    STARTUPINFOW si = {sizeof(si)};
    si.lpDesktop = const_cast<wchar_t *>(L"winsta0\\default");
    PROCESS_INFORMATION pi = {};
    void *env = nullptr;
    CreateEnvironmentBlock(&env, token, FALSE);
    ok = CreateProcessAsUserW(token, exe, cmd, nullptr, nullptr, FALSE,
                              CREATE_UNICODE_ENVIRONMENT | CREATE_NO_WINDOW, env, nullptr, &si, &pi);
    if (env) DestroyEnvironmentBlock(env);
    CloseHandle(token);
    if (!ok) {
        Log("CreateProcessAsUser(session %lu) failed: %lu", session, GetLastError());
        return nullptr;
    }
    CloseHandle(pi.hThread);
    Log("agent started in session %lu (pid %lu)", session, pi.dwProcessId);
    return pi.hProcess;
}

// ---------------------------------------------------------------- battery
// iPad battery -> Windows battery (simbatt test driver).  Blocking reads, no
// polling: the thread sleeps in ReadFile until UTM sends a packet (on change).
DEFINE_GUID(SIMBATT_DEVINTERFACE_GUID, 0xdad1f940, 0xcdd0, 0x461f, 0xb2, 0x3f, 0xc2, 0xc6, 0x63, 0xd6, 0xe9, 0xeb);
#define SIMBATT_IOCTL(i) CTL_CODE(FILE_DEVICE_BATTERY, i, METHOD_BUFFERED, FILE_WRITE_DATA)
#define IOCTL_SIMBATT_SET_STATUS SIMBATT_IOCTL(0x800)
#define IOCTL_SIMBATT_SET_INFORMATION SIMBATT_IOCTL(0x804)

#pragma pack(push, 1)
struct BatteryPacket {
    uint16_t magic;   // 'UB' = 0x4255
    uint8_t version;
    uint8_t state;    // 0 unknown, 1 on battery, 2 charging, 3 full
    uint8_t level;    // 0..100, 255 unknown
    uint8_t reserved[11];
};
#pragma pack(pop)
static_assert(sizeof(BatteryPacket) == 16, "battery packet size");

static HANDLE OpenSimBatt() {
    HDEVINFO set = SetupDiGetClassDevsW(&SIMBATT_DEVINTERFACE_GUID, nullptr, nullptr, DIGCF_PRESENT | DIGCF_DEVICEINTERFACE);
    if (set == INVALID_HANDLE_VALUE) return INVALID_HANDLE_VALUE;
    HANDLE h = INVALID_HANDLE_VALUE;
    SP_DEVICE_INTERFACE_DATA ifd = {sizeof(ifd)};
    if (SetupDiEnumDeviceInterfaces(set, nullptr, &SIMBATT_DEVINTERFACE_GUID, 0, &ifd)) {
        DWORD need = 0;
        SetupDiGetDeviceInterfaceDetailW(set, &ifd, nullptr, 0, &need, nullptr);
        auto *detail = (SP_DEVICE_INTERFACE_DETAIL_DATA_W *)calloc(1, need);
        if (detail) {
            detail->cbSize = sizeof(*detail);
            if (SetupDiGetDeviceInterfaceDetailW(set, &ifd, detail, need, nullptr, nullptr))
                h = CreateFileW(detail->DevicePath, GENERIC_READ | GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_WRITE,
                                nullptr, OPEN_EXISTING, 0, nullptr);
            free(detail);
        }
    }
    SetupDiDestroyDeviceInfoList(set);
    return h;
}

static void ApplyBattery(HANDLE batt, const BatteryPacket &p) {
    BATTERY_STATUS st = {};
    st.Voltage = BATTERY_UNKNOWN_VOLTAGE;
    st.Rate = BATTERY_UNKNOWN_RATE;
    st.Capacity = p.level <= 100 ? p.level : BATTERY_UNKNOWN_CAPACITY;
    switch (p.state) {
    case 1: st.PowerState = BATTERY_DISCHARGING; break;
    case 2: st.PowerState = BATTERY_POWER_ON_LINE | BATTERY_CHARGING; break;
    case 3: st.PowerState = BATTERY_POWER_ON_LINE; break;
    default: st.PowerState = BATTERY_POWER_ON_LINE; break;
    }
    DWORD got = 0;
    if (!DeviceIoControl(batt, IOCTL_SIMBATT_SET_STATUS, &st, sizeof(st), nullptr, 0, &got, nullptr))
        Log("battery: SET_STATUS failed: %lu", GetLastError());
}

static DWORD WINAPI BatteryThread(LPVOID) {
    for (;;) {
        HANDLE batt = OpenSimBatt();
        if (batt == INVALID_HANDLE_VALUE) {
            Sleep(30000); // driver not installed (yet): check rarely
            continue;
        }
        BATTERY_INFORMATION info = {};
        info.Capabilities = BATTERY_SYSTEM_BATTERY;
        info.Technology = 1; // rechargeable
        memcpy(info.Chemistry, "LION", 4);
        info.DesignedCapacity = 100;
        info.FullChargedCapacity = 100;
        info.DefaultAlert1 = 7;
        info.DefaultAlert2 = 4;
        DWORD got = 0;
        DeviceIoControl(batt, IOCTL_SIMBATT_SET_INFORMATION, &info, sizeof(info), nullptr, 0, &got, nullptr);

        HANDLE port = CreateFileW(L"\\\\.\\Global\\com.utm.battery.0", GENERIC_READ | GENERIC_WRITE, 0, nullptr,
                                  OPEN_EXISTING, 0, nullptr);
        if (port == INVALID_HANDLE_VALUE) {
            CloseHandle(batt);
            Sleep(10000);
            continue;
        }
        Log("battery: port opened");
        uint8_t ask = 'Q';
        DWORD wrote = 0;
        WriteFile(port, &ask, 1, &wrote, nullptr); // ask UTM for the current state
        uint8_t buf[256];
        size_t have = 0;
        for (;;) {
            DWORD n = 0;
            if (!ReadFile(port, buf + have, (DWORD)(sizeof(buf) - have), &n, nullptr)) break;
            if (n == 0) { Sleep(1000); continue; }
            have += n;
            size_t i = 0;
            while (have - i >= sizeof(BatteryPacket)) {
                BatteryPacket p;
                memcpy(&p, buf + i, sizeof(p));
                if (p.magic != 0x4255) { i++; continue; }
                ApplyBattery(batt, p);
                i += sizeof(p);
            }
            memmove(buf, buf + i, have - i);
            have -= i;
        }
        CloseHandle(port);
        CloseHandle(batt);
        Sleep(5000);
    }
}

static void WINAPI ServiceMain(DWORD, LPWSTR *) {
    gStatusHandle = RegisterServiceCtrlHandlerExW(kServiceName, ServiceCtrl, nullptr);
    if (!gStatusHandle) return;
    gStopEvent = CreateEventW(nullptr, TRUE, FALSE, nullptr);
    SetState(SERVICE_RUNNING);
    Log("service running");
    CreateThread(nullptr, 0, BatteryThread, nullptr, 0, nullptr);

    HANDLE agent = nullptr;
    DWORD agentSession = 0xFFFFFFFF;
    for (;;) {
        DWORD session = WTSGetActiveConsoleSessionId();
        bool alive = agent && WaitForSingleObject(agent, 0) == WAIT_TIMEOUT;
        if (alive && session != agentSession) {
            TerminateProcess(agent, 0);
            alive = false;
        }
        if (!alive) {
            if (agent) CloseHandle(agent);
            agent = nullptr;
            if (session != 0xFFFFFFFF) {
                agent = LaunchAgent(session);
                agentSession = session;
            }
        }
        if (WaitForSingleObject(gStopEvent, 2000) == WAIT_OBJECT_0) break;
    }
    if (agent) {
        TerminateProcess(agent, 0);
        CloseHandle(agent);
    }
    Log("service stopped");
    SetState(SERVICE_STOPPED);
}

static void ProgramDataLog(wchar_t *path, size_t count) {
    DWORD n = GetEnvironmentVariableW(L"ProgramData", path, (DWORD)count);
    if (!n || n > count - 32) {
        wcscpy_s(path, count, L"C:\\ProgramData");
    }
    wcscat_s(path, count, L"\\UTMPen");
    CreateDirectoryW(path, nullptr);
    wcscat_s(path, count, L"\\utmpen.log");
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR cmdline, int) {
    bool service = cmdline && wcsstr(cmdline, L"--service");
    bool agent = cmdline && wcsstr(cmdline, L"--agent");
    if (service || agent) {
        wchar_t path[MAX_PATH];
        ProgramDataLog(path, MAX_PATH);
        OpenLog(path);
    } else {
        OpenLog(nullptr);
    }
    if (service) {
        SERVICE_TABLE_ENTRYW table[] = {{const_cast<wchar_t *>(kServiceName), ServiceMain}, {nullptr, nullptr}};
        if (!StartServiceCtrlDispatcherW(table)) Log("StartServiceCtrlDispatcher failed: %lu", GetLastError());
        return 0;
    }
    HANDLE single = CreateMutexW(nullptr, TRUE, agent ? L"Global\\UTMPenAgent" : L"Local\\UTMPenBridge");
    if (GetLastError() == ERROR_ALREADY_EXISTS) return 0;
    (void)single;
    gFollowDesktop = agent;
    return RunAgent();
}
