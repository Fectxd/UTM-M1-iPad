/*
 * ecwrap: run as lib.exe / link.exe ahead of the real MSVC tools on PATH
 * while building the ARM64EC view of the Triton UMD.
 *
 * Meson targets "aarch64" with the ARM64-hosted cl.exe and passes
 * /MACHINE:ARM64 to lib and link; ARM64EC objects need /MACHINE:ARM64EC
 * (otherwise LNK1392).  Meson only treats a static linker as MSVC lib when
 * the program is called lib(.exe), so a .cmd wrapper does not work.  This
 * forwards the command line (and any @response files, rewritten in place) to
 * the real tool, with every /MACHINE:ARM64 turned into /MACHINE:ARM64EC.
 * Built twice, as lib.exe and link.exe; the real tool's path comes from
 * ECWRAP_LIB or ECWRAP_LINK, chosen by this program's own file name.
 */
#include <windows.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <wchar.h>

static const char PAT[] = "MACHINE:ARM64";

/* Replace /MACHINE:ARM64 (not ...EC / ...X) in a byte buffer. */
static size_t fix_bytes(const char *in, size_t n, char *out)
{
    size_t pl = sizeof(PAT) - 1, i = 0, o = 0;
    while (i < n) {
        if ((in[i] == '/' || in[i] == '-') && i + 1 + pl <= n &&
            _strnicmp(in + i + 1, PAT, pl) == 0) {
            char c = i + 1 + pl < n ? in[i + 1 + pl] : ' ';
            if (c != 'E' && c != 'e' && c != 'X' && c != 'x') {
                memcpy(out + o, "/MACHINE:ARM64EC", 16);
                o += 16;
                i += 1 + pl;
                continue;
            }
        }
        out[o++] = in[i++];
    }
    return o;
}

static void fix_rsp(const wchar_t *path)
{
    FILE *f = _wfopen(path, L"rb");
    if (!f) return;
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    char *in = malloc(n + 1), *out = malloc(n * 2 + 16);
    size_t got = fread(in, 1, n, f);
    fclose(f);
    size_t m = fix_bytes(in, got, out);
    if (m != got || memcmp(in, out, m)) {
        f = _wfopen(path, L"wb");
        if (f) { fwrite(out, 1, m, f); fclose(f); }
    }
    free(in);
    free(out);
}

int wmain(void)
{
    wchar_t self[MAX_PATH];
    GetModuleFileNameW(NULL, self, MAX_PATH);
    const wchar_t *base = wcsrchr(self, L'\\') ? wcsrchr(self, L'\\') + 1 : self;
    const wchar_t *var = _wcsicmp(base, L"lib.exe") == 0 ? L"ECWRAP_LIB" : L"ECWRAP_LINK";
    const wchar_t *real = _wgetenv(var);
    if (!real || !*real) {
        fwprintf(stderr, L"ecwrap: %ls is not set\n", var);
        return 9009;
    }
    const wchar_t *p = GetCommandLineW();
    if (*p == L'"') { p++; while (*p && *p != L'"') p++; if (*p) p++; }
    else { while (*p && *p != L' ' && *p != L'\t') p++; }

    size_t n = wcslen(p), rl = wcslen(real);
    wchar_t *cmd = malloc((n * 2 + rl + 8) * sizeof(wchar_t)), *o = cmd;
    *o++ = L'"'; wmemcpy(o, real, rl); o += rl; *o++ = L'"';
    size_t pl = sizeof(PAT) - 1;
    while (*p) {
        if ((*p == L'/' || *p == L'-')) {
            size_t k = 0;
            while (k < pl && p[1 + k] && towupper(p[1 + k]) == (wchar_t)PAT[k]) k++;
            wchar_t c = k == pl ? towupper(p[1 + pl]) : 0;
            if (k == pl && c != L'E' && c != L'X') {
                wmemcpy(o, L"/MACHINE:ARM64EC", 16);
                o += 16; p += 1 + pl;
                continue;
            }
        }
        if (*p == L'@' && (p[-1] == L' ' || p[-1] == L'\t' || p[-1] == L'"')) {
            /* @file or "@file" */
            const wchar_t *s = p + 1, *e = s;
            wchar_t end = p[-1] == L'"' ? L'"' : L' ';
            while (*e && *e != end && *e != L'\t') e++;
            wchar_t path[MAX_PATH * 2];
            size_t len = (size_t)(e - s) < MAX_PATH * 2 - 1 ? (size_t)(e - s) : MAX_PATH * 2 - 1;
            wmemcpy(path, s, len); path[len] = 0;
            fix_rsp(path);
        }
        *o++ = *p++;
    }
    *o = 0;

    STARTUPINFOW si = { sizeof si };
    PROCESS_INFORMATION pi;
    if (!CreateProcessW(NULL, cmd, NULL, NULL, TRUE, 0, NULL, NULL, &si, &pi)) {
        fwprintf(stderr, L"ecwrap: cannot run %ls (%lu)\n", real, GetLastError());
        return 9009;
    }
    WaitForSingleObject(pi.hProcess, INFINITE);
    DWORD rc = 1;
    GetExitCodeProcess(pi.hProcess, &rc);
    return (int)rc;
}
