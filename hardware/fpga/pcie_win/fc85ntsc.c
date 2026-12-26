// SPDX-License-Identifier: MIT
// fc85ntsc: takes a program's finished picture (512x240) and has the FPGA board send it as an NTSC composite signal
// (design fc85_twin_ntsc_138k, hardware/fpga/common/ntsc_out.v). It is called through the C interface of CompositeSim's runtime
// (csrt_*, ABI 1; the functions a host needs), so a host that shows its picture through that library can load this one instead.
// Nothing is calculated here: the picture that comes back is the one that was given.
//
// csrt_chain_set_pixels copies the picture and returns. A thread of its own turns it into brightness and colour and writes it into
// the FPGA's memory, 96 rows at a time (IOCTL_FC85PCI_ROWS), beside the program that plays the two units (fc85hw.c) and has the
// board open too. There are three places for a picture; the one being shown is never written. A picture that has not changed is
// not sent again; the FPGA repeats the last one.
// Without the board, the driver (version 2) or that FPGA design, the pictures just come back; it looks for them every 2 seconds.
// csrt_chain_info tells what goes on.
//
// A design with a USB host (hardware/fpga/common/usb_fx.v) also passes eight effect amounts on to the board that receives the
// signal. They come here as UDP datagrams of 8 bytes to 127.0.0.1:9088 (the receiving board's own sender takes the same); a second
// without one, and they go to zero.
#include <winsock2.h>
#include <windows.h>
#include <initguid.h>
#include <winioctl.h>
#include <cfgmgr32.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fc85pci.h"

#define W 512
#define H 240
#define LINE 768u                               // bytes: 512 y, then u v for each 4 pixels
#define ROWS (LINE / 32 * H)
#define REG_VIDEO 0x5Cu
#define REG_FX 0x58u                            // three amounts at a time (common/pcie_ctl.v); reads as the USB host's state
#define FX_PORT 9088
#define BURST 6u                                // requests in a row before the driver is left to the others for a moment
#define PAUSE 5000                              // 0.5 ms, in 100 ns
#define GAIN 77u
#define TABLE (1u << 23)                       // writes one entry of the correction table (ntsc_out.v)
#define SHOW (1u << 17)
#define NONE 0
#define OLD 1
#define PLAIN 2
#define OK 3

typedef struct CsrtChain {
    CRITICAL_SECTION cs;                        // in, fresh, what
    uint32_t in[H][W];
    BOOL fresh;
    uint32_t back[H * 2][W];                    // for the host's thread only
    HANDLE thread, wake, pause;
    volatile LONG stop;
    // the thread's
    uint32_t work[H][W], sent[H][W];
    BOOL any;
    UCHAR line[H * LINE];
    HANDLE h;
    BOOL flip;
    int at;                                     // place shown now
    ULONG shown[3];                             // count of fields when the picture after this one was chosen
    ULONG ctl;                                  // gain, pulse rate and correction, as REG_VIDEO has them
    // counters
    int what;
    ULONG given, put, same, lost, busy, fields, late;
    double ms, ms_max;
    // the effects, a thread of their own
    HANDLE fx_thread;
    volatile LONG fx_in, fx_port;               // datagrams taken; 1 listening, 2 the port is taken by another program
    volatile ULONG fx_state;
} CsrtChain;

void csrt_chain_info(const CsrtChain *c, char *info, size_t n);

static double Seconds(void)
{
    LARGE_INTEGER t, f;
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&t);
    return (double)t.QuadPart / (double)f.QuadPart;
}

static int32_t Bad(char *err, size_t n, const char *s)
{
    if (err && n)
        strncpy_s(err, n, s, _TRUNCATE);
    return -1;
}

// ---------------------------------------------------------------- the board

static BOOL Read(CsrtChain *c, ULONG off, ULONG *v)
{
    FC85PCI_REG r = {0, off, 0};
    DWORD n;
    if (!DeviceIoControl(c->h, IOCTL_FC85PCI_READ32, &r, sizeof(r), &r, sizeof(r), &n, NULL))
        return FALSE;
    *v = c->flip ? _byteswap_ulong(r.Value) : r.Value;
    return TRUE;
}

static BOOL Write(CsrtChain *c, ULONG off, ULONG v)
{
    FC85PCI_REG r = {0, off, c->flip ? _byteswap_ulong(v) : v};
    DWORD n;
    return DeviceIoControl(c->h, IOCTL_FC85PCI_WRITE32, &r, sizeof(r), NULL, 0, &n, NULL);
}

static void Close(CsrtChain *c, int what)
{
    // Closing a handle of the old driver would stop the pictures and the sound of the two units: it stays open
    if (c->h != INVALID_HANDLE_VALUE && c->what != OLD)
        CloseHandle(c->h);
    c->h = INVALID_HANDLE_VALUE;
    c->what = what;
}

// A file beside this DLL
static FILE *Beside(const char *name, const char *mode)
{
    char path[MAX_PATH], *e;
    HMODULE m;
    FILE *f;
    DWORD len;
    if (!GetModuleHandleExA(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_UNCHANGED_REFCOUNT,
                            (LPCSTR)Beside, &m))
        return NULL;
    len = GetModuleFileNameA(m, path, MAX_PATH);
    if (!len || len >= MAX_PATH)
        return NULL;
    e = strrchr(path, '\\');
    if (!e || (size_t)(e + 1 - path) + strlen(name) >= MAX_PATH)
        return NULL;
    strcpy_s(e + 1, (size_t)(path + MAX_PATH - e - 1), name);
    return fopen_s(&f, path, mode) ? NULL : f;
}

// How the pin is driven, from fc85ntsc.txt: the gain (0-255), the pulse rate (0-3), then nothing or the 128 numbers of the
// correction table (-2048 to 2047). Without the file: 77 0.
static BOOL Setup(CsrtChain *c)
{
    FILE *f = Beside("fc85ntsc.txt", "r");
    int v[130], n = 0;
    c->ctl = GAIN << 24;
    if (!f)
        return TRUE;
    while (n < 130 && fscanf_s(f, "%d", &v[n]) == 1)
        n++;
    fclose(f);
    if ((n != 2 && n != 130) || v[0] < 0 || v[0] > 255 || v[1] < 0 || v[1] > 3)
        return TRUE;
    for (int k = 2; k < n; k++) {
        ULONG x;
        // The read keeps the writes apart: the FPGA takes a value that stays for a few clocks
        if (!Write(c, REG_VIDEO, TABLE | (ULONG)(k - 2) << 16 | ((ULONG)v[k] & 0xFFF)) || !Read(c, REG_VIDEO, &x))
            return FALSE;
    }
    c->ctl = (ULONG)v[0] << 24 | (ULONG)v[1] << 18 | (n == 130 ? 1u << 20 : 0);
    return TRUE;
}

static void Open(CsrtChain *c)
{
    WCHAR list[1024];
    FC85PCI_INFO i;
    ULONG id, a = 0, b = 0;
    DWORD n;
    if (c->what == OLD)
        return;
    c->what = NONE;
    if (CM_Get_Device_Interface_ListW((LPGUID)&GUID_DEVINTERFACE_FC85PCI, NULL, list, 1024,
                                      CM_GET_DEVICE_INTERFACE_LIST_PRESENT) != CR_SUCCESS || !list[0])
        return;
    c->h = CreateFileW(list, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
    if (c->h == INVALID_HANDLE_VALUE)
        return;
    if (!DeviceIoControl(c->h, IOCTL_FC85PCI_INFO, NULL, 0, &i, sizeof(i), &n, NULL) || i.Version < 2) {
        c->what = OLD;
        return;
    }
    c->flip = FALSE;
    if (!Read(c, FC85_REG_ID, &id)) {
        Close(c, NONE);
        return;
    }
    c->flip = id != FC85_ID;
    if (id != FC85_ID && _byteswap_ulong(id) != FC85_ID) {
        Close(c, PLAIN);
        return;
    }
    // Fields are counted only where there is an NTSC output
    if (!Read(c, REG_VIDEO, &a) || (Sleep(50), !Read(c, REG_VIDEO, &b)) || (USHORT)a == (USHORT)b) {
        Close(c, PLAIN);
        return;
    }
    if (!Setup(c)) {
        Close(c, NONE);
        return;
    }
    c->at = 0;
    for (int k = 0; k < 3; k++)
        c->shown[k] = b - 8;
    c->any = FALSE;
    c->what = OK;
}

static ULONG Place(int k)
{
    return FC85PCI_ROW_FIRST + (ULONG)k * ROWS;
}

static void Pack(CsrtChain *c)
{
    for (int y = 0; y < H; y++) {
        const uint32_t *p = c->work[y];
        UCHAR *o = c->line + (size_t)y * LINE, *q = o + W;
        for (int x = 0; x < W; x += 4) {
            int sr = 0, sb = 0, sy = 0;
            for (int k = 0; k < 4; k++) {
                int r = p[x + k] & 255, g = p[x + k] >> 8 & 255, b = p[x + k] >> 16 & 255;
                int l = 19595 * r + 38470 * g + 7471 * b;
                o[x + k] = (UCHAR)((l + 32768) >> 16);
                sr += r;
                sb += b;
                sy += l >> 8;
            }
            // u = 204 * 0.492 (B - Y), v = 204 * 0.877 (R - Y), as signed bytes
            *q++ = (UCHAR)(signed char)(((sb * 256 - sy) * 403 + (1 << 19)) >> 20);
            *q++ = (UCHAR)(signed char)(((sr * 256 - sy) * 718 + (1 << 19)) >> 20);
        }
    }
}

// Writes the picture to the next place and has it shown. FALSE: the board does not answer.
static BOOL Send(CsrtChain *c)
{
    static const ULONG step = FC85PCI_ROWS_MAX;
    union {
        FC85PCI_ROWS r;
        UCHAR b[sizeof(FC85PCI_ROWS) + FC85PCI_ROWS_MAX * 32];
    } m;
    int to = (c->at + 1) % 3;
    double t = Seconds();
    ULONG v;
    DWORD n;
    // The next place was shown until the field after the one that followed it was chosen
    for (int k = 0;; k++) {
        if (!Read(c, REG_VIDEO, &v))
            return FALSE;
        if ((USHORT)(v - c->shown[to]) != 0)
            break;
        if (k == 60)
            return FALSE;                       // no field in a tenth of a second
        Sleep(1);
    }
    for (ULONG at = 0; at < ROWS; at += step) {
        m.r.First = Place(to) + at;
        m.r.Count = min(step, ROWS - at);
        memcpy(m.b + sizeof(m.r), c->line + at * 32, m.r.Count * 32);
        for (int k = 0; !DeviceIoControl(c->h, IOCTL_FC85PCI_ROWS, &m, sizeof(m.r) + m.r.Count * 32, NULL, 0, &n, NULL); k++) {
            DWORD e = GetLastError();
            if (e != ERROR_BUSY && e != ERROR_IO_DEVICE)
                return FALSE;
            c->busy++;
            if (k == 100 || c->stop) {
                c->lost++;                      // the picture before stays
                return TRUE;
            }
            Sleep(1);
        }
        // The driver takes one request at a time. All 60 in one go made the notes of the first unit up to 3 ms late
        if ((at / step + 1) % BURST == 0 && c->pause) {
            LARGE_INTEGER due;
            due.QuadPart = -PAUSE;
            if (SetWaitableTimer(c->pause, &due, 0, NULL, NULL, FALSE))
                WaitForSingleObject(c->pause, 10);
        }
    }
    if (!Write(c, REG_VIDEO, c->ctl | SHOW | Place(to)) || !Read(c, FC85_REG_ROWS, &v) || !Read(c, REG_VIDEO, &v))
        return FALSE;
    c->shown[c->at] = v;
    c->at = to;
    c->fields = v & 0xFFFF;
    c->late = v >> 16 & 0xFF;
    c->put++;
    t = (Seconds() - t) * 1000;
    c->ms += (t - c->ms) / 32;
    c->ms_max = max(c->ms_max, t);
    return TRUE;
}

// ---------------------------------------------------------------- the effects

static BOOL Pass(HANDLE h, BOOL flip, const UCHAR v[8], volatile ULONG *state)
{
    const ULONG w[3] = {v[0] | v[1] << 8 | v[2] << 16, 1u << 24 | v[3] | v[4] << 8 | v[5] << 16, 2u << 24 | v[6] | v[7] << 8};
    FC85PCI_REG r;
    DWORD n;
    for (int k = 0; k < 3; k++) {
        r.Bar = 0;
        r.Offset = REG_FX;
        r.Value = flip ? _byteswap_ulong(w[k]) : w[k];
        if (!DeviceIoControl(h, IOCTL_FC85PCI_WRITE32, &r, sizeof(r), NULL, 0, &n, NULL))
            return FALSE;
    }
    r.Bar = 0;
    r.Offset = REG_FX;
    r.Value = 0;
    if (!DeviceIoControl(h, IOCTL_FC85PCI_READ32, &r, sizeof(r), &r, sizeof(r), &n, NULL))
        return FALSE;
    *state = flip ? _byteswap_ulong(r.Value) : r.Value;
    return TRUE;
}

static DWORD WINAPI Effects(void *arg)
{
    CsrtChain *c = arg;
    WSADATA w;
    struct sockaddr_in a = {0};
    SOCKET s;
    DWORD wait = 100;
    HANDLE h = INVALID_HANDLE_VALUE;
    UCHAR v[8] = {0}, was[8] = {0};
    BOOL live = FALSE, due = FALSE;
    double last = 0, wrote = 0;
    if (WSAStartup(MAKEWORD(2, 2), &w))
        return 0;
    s = socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP);
    a.sin_family = AF_INET;
    a.sin_port = htons(FX_PORT);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (s == INVALID_SOCKET || bind(s, (struct sockaddr *)&a, sizeof(a)) ||
        setsockopt(s, SOL_SOCKET, SO_RCVTIMEO, (const char *)&wait, sizeof(wait))) {
        c->fx_port = 2;
    } else {
        c->fx_port = 1;
        while (!c->stop) {
            UCHAR b[64];
            double t0 = Seconds(), t;
            int n = recv(s, (char *)b, sizeof(b), 0);
            t = Seconds();
            if (n == 8) {
                memcpy(v, b, 8);
                last = t;
                live = TRUE;
                c->fx_in++;
            } else if (n < 0 && t - t0 < 0.01)
                Sleep(10);                      // an error that comes back at once
            if (live && t - last > 1) {
                memset(v, 0, 8);
                live = FALSE;
                due = TRUE;
            }
            if (c->what != OK) {
                if (h != INVALID_HANDLE_VALUE)
                    CloseHandle(h);
                h = INVALID_HANDLE_VALUE;
                continue;
            }
            // The FPGA goes to zero by itself a second after the last write
            if (!due && !(live && (memcmp(v, was, 8) || t - wrote > 0.2)))
                continue;
            if (h == INVALID_HANDLE_VALUE) {
                WCHAR list[1024];
                if (CM_Get_Device_Interface_ListW((LPGUID)&GUID_DEVINTERFACE_FC85PCI, NULL, list, 1024,
                                                  CM_GET_DEVICE_INTERFACE_LIST_PRESENT) != CR_SUCCESS || !list[0])
                    continue;
                h = CreateFileW(list, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
                if (h == INVALID_HANDLE_VALUE)
                    continue;
            }
            if (Pass(h, c->flip, v, &c->fx_state)) {
                memcpy(was, v, 8);
                wrote = t;
                due = FALSE;
            } else {
                CloseHandle(h);
                h = INVALID_HANDLE_VALUE;
            }
        }
        if (h != INVALID_HANDLE_VALUE) {
            memset(v, 0, 8);
            Pass(h, c->flip, v, &c->fx_state);
            CloseHandle(h);
        }
    }
    if (s != INVALID_SOCKET)
        closesocket(s);
    WSACleanup();
    return 0;
}

// What csrt_chain_info says, every 15 seconds and at the end, at the end of fc85ntsc.log
static void Log(CsrtChain *c)
{
    char info[512];
    SYSTEMTIME t;
    FILE *f = Beside("fc85ntsc.log", "a");
    if (!f)
        return;
    csrt_chain_info(c, info, sizeof(info));
    GetLocalTime(&t);
    fprintf(f, "%02d-%02d %02d:%02d:%02d %s\n", t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond, info);
    fclose(f);
}

static DWORD WINAPI Sender(void *arg)
{
    CsrtChain *c = arg;
    double next = 0, log = Seconds() + 15;
    while (!c->stop) {
        BOOL fresh;
        if (c->what != OK && Seconds() >= next) {
            Open(c);
            next = Seconds() + 2;
        }
        if (Seconds() >= log) {
            Log(c);
            log = Seconds() + 15;
        }
        WaitForSingleObject(c->wake, 500);
        EnterCriticalSection(&c->cs);
        fresh = c->fresh;
        c->fresh = FALSE;
        if (fresh)
            memcpy(c->work, c->in, sizeof(c->work));
        LeaveCriticalSection(&c->cs);
        if (!fresh || c->what != OK)
            continue;
        if (c->any && !memcmp(c->work, c->sent, sizeof(c->work))) {
            c->same++;
            continue;
        }
        Pack(c);
        if (Send(c)) {
            memcpy(c->sent, c->work, sizeof(c->sent));
            c->any = TRUE;
        } else
            Close(c, NONE);
    }
    Log(c);
    return 0;
}

// ---------------------------------------------------------------- the interface

uint32_t csrt_abi_version(void)
{
    return 1;
}

CsrtChain *csrt_chain_new(const char *bundle, const char *backend, char *err, size_t n)
{
    CsrtChain *c = calloc(1, sizeof(*c));
    (void)bundle;
    (void)backend;
    if (!c) {
        Bad(err, n, "no memory");
        return NULL;
    }
    InitializeCriticalSection(&c->cs);
    c->h = INVALID_HANDLE_VALUE;
    c->wake = CreateEventW(NULL, FALSE, FALSE, NULL);
    c->pause = CreateWaitableTimerExW(NULL, NULL, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    c->thread = CreateThread(NULL, 0, Sender, c, 0, NULL);
    c->fx_thread = CreateThread(NULL, 0, Effects, c, 0, NULL);
    return c;
}

void csrt_chain_free(CsrtChain *c)
{
    if (!c)
        return;
    c->stop = 1;
    SetEvent(c->wake);
    if (c->fx_thread) {
        WaitForSingleObject(c->fx_thread, INFINITE);
        CloseHandle(c->fx_thread);
    }
    if (c->thread) {
        WaitForSingleObject(c->thread, INFINITE);
        CloseHandle(c->thread);
    }
    Close(c, c->what);
    CloseHandle(c->wake);
    if (c->pause)
        CloseHandle(c->pause);
    DeleteCriticalSection(&c->cs);
    free(c);
}

void csrt_chain_size(const CsrtChain *c, uint32_t out[4])
{
    (void)c;
    out[0] = 0;
    out[1] = H * 2;
    out[2] = W;
    out[3] = 0;
}

int32_t csrt_chain_pixel_size(const CsrtChain *c, uint32_t out[3])
{
    (void)c;
    out[0] = W;
    out[1] = H;
    out[2] = 8;
    return 0;
}

int32_t csrt_chain_set_pixels(CsrtChain *c, const void *data, size_t bytes, uint32_t format, uint32_t width, uint32_t height,
                              size_t stride, char *err, size_t n)
{
    if (!c || !data || format != 0 || width != W || height != H || stride < W * 4 || bytes < stride * (H - 1) + W * 4)
        return Bad(err, n, "the picture must be 512x240 RGBA8");
    for (int y = 0; y < H; y++) {
        memcpy(c->back[y * 2], (const char *)data + stride * (size_t)y, W * 4);
        memcpy(c->back[y * 2 + 1], c->back[y * 2], W * 4);
    }
    EnterCriticalSection(&c->cs);
    for (int y = 0; y < H; y++)
        memcpy(c->in[y], c->back[y * 2], W * 4);
    LeaveCriticalSection(&c->cs);
    return 0;
}

int32_t csrt_chain_submit(CsrtChain *c, const float *input, size_t n_in, char *err, size_t n)
{
    (void)input;
    (void)n_in;
    if (!c)
        return Bad(err, n, "no chain");
    EnterCriticalSection(&c->cs);
    c->fresh = TRUE;
    c->given++;
    LeaveCriticalSection(&c->cs);
    SetEvent(c->wake);
    return 0;
}

int32_t csrt_chain_map_rgba(const CsrtChain *c, const uint32_t **pix, char *err, size_t n)
{
    if (!c || !pix)
        return Bad(err, n, "no chain");
    *pix = &c->back[0][0];
    return 0;
}

// The effects are made by the machine that receives the signal
int32_t csrt_chain_set_param(CsrtChain *c, const char *name, double value, char *err, size_t n)
{
    (void)c;
    (void)name;
    (void)value;
    (void)err;
    (void)n;
    return 0;
}

void csrt_chain_info(const CsrtChain *c, char *info, size_t n)
{
    static const char *const what[4] = {"no board", "the driver is too old", "no NTSC output in the FPGA", "ok"};
    if (info && n)
        _snprintf_s(info, n, _TRUNCATE,
                    "{\"board\":\"%s\",\"frames\":%lu,\"sent\":%lu,\"same\":%lu,\"lost\":%lu,\"busy\":%lu,\"fields\":%lu,\"late\":%lu,"
                    "\"send_ms\":%.2f,\"send_ms_max\":%.2f,\"fx_port\":\"%s\",\"fx_in\":%ld,\"usb\":%lu,\"usb_reset\":%lu,\"usb_sent\":%lu,"
                    "\"usb_seen\":\"%lu/%02lX\"}",
                    what[c->what], c->given, c->put, c->same, c->lost, c->busy, c->fields, c->late, c->ms, c->ms_max,
                    c->fx_port == 1 ? "open" : c->fx_port == 2 ? "taken" : "none", c->fx_in, c->fx_state & 7, c->fx_state >> 4 & 15,
                    c->fx_state >> 16 & 255, c->fx_state >> 3 & 1, c->fx_state >> 8 & 255);
}
