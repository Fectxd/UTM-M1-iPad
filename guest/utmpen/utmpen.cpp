// UTM Pen: Apple Pencil -> Windows Ink bridge for UTM on iPad.
// Reads fixed 16-byte packets from the virtio-serial port com.utm.pen.0 and
// injects them as a synthetic pen (pressure, tilt) with InjectSyntheticPointerInput.
// No driver, no signing.  Run in the interactive session (see install.bat).
#define WIN32_LEAN_AND_MEAN
#ifndef _WIN32_WINNT
#define _WIN32_WINNT 0x0A00
#endif
#include <windows.h>
#include <stdint.h>
#include <stdio.h>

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

static void Inject(const PenPacket &p) {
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

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    HANDLE single = CreateMutexW(nullptr, TRUE, L"Local\\UTMPenBridge");
    if (GetLastError() == ERROR_ALREADY_EXISTS) return 0;
    (void)single;
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);

    wchar_t logPath[MAX_PATH];
    DWORD n = GetTempPathW(MAX_PATH, logPath);
    if (n && n < MAX_PATH - 16) {
        wcscat_s(logPath, L"utmpen.log");
        _wfopen_s(&gLog, logPath, L"w");
    }

    gDevice = CreateSyntheticPointerDevice(PT_PEN, 1, POINTER_FEEDBACK_DEFAULT);
    if (!gDevice) {
        Log("CreateSyntheticPointerDevice failed: %lu", GetLastError());
        return 1;
    }
    Log("UTM Pen started");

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
