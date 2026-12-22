// SPDX-License-Identifier: MIT
// fc85pci_view: receives the pictures and sound of two fc85 units from the FPGA (hardware/fpga/common/pcie_app.v).
//   fc85pci_view check <seconds> [file.bmp]   count frames, recompute every frame's CRC, look for lost frames and sound
//   fc85pci_view regs                         registers of the design
//   fc85pci_view view [seconds]               show both pictures in a window (0 or nothing: until it is closed)
//   fc85pci_view file <block.bin> <file.bmp>  no board: decode a saved 1 MB block (sim.py --twin --pcie writes one)
// The layout of the 1 MB block is written at the top of pcie_app.v.
#include <windows.h>
#include <initguid.h>
#include <winioctl.h>
#include <cfgmgr32.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fc85pci.h"

#define SLOT_BYTES 0xC030u                      // lines and record of one frame
#define SOUND_AT 0x80000u
#define SOUND_TICKS 8192u
#define COUNT_AT 0x90000u

static HANDLE h;
static ULONG block;                             // offset of the 1 MB block in the DMA buffer
static DWORD crc_table[256];

static UCHAR *saved;                            // "file": the block read from a file

static BOOL Get(ULONG off, void *to, ULONG n)
{
    DWORD got;
    ULONG at = block + off;
    if (saved) {
        memcpy(to, saved + off, n);
        return TRUE;
    }
    return DeviceIoControl(h, IOCTL_FC85PCI_READ_DMA, &at, sizeof(at), to, n, &got, NULL) && got == n;
}

static ULONG ReadReg(ULONG off)
{
    FC85PCI_REG r = {0, off, 0};
    DWORD n;
    if (!DeviceIoControl(h, IOCTL_FC85PCI_READ32, &r, sizeof(r), &r, sizeof(r), &n, NULL))
        return 0xFFFFFFFFu;
    return r.Value;
}

static BOOL Stream(ULONG mode)
{
    DWORD n;
    return DeviceIoControl(h, IOCTL_FC85PCI_STREAM, &mode, sizeof(mode), &block, sizeof(block), &n, NULL);
}

typedef struct {
    UCHAR raw[SLOT_BYTES];
    ULONG frame;                                // 16-bit count of finished frames
    USHORT rgb[192][256];                       // 0RGB
    BOOL whole;                                 // every line belongs to this frame
    BOOL crc_ok;
} FRAME;

static ULONG Rec(const FRAME *f, ULONG w)
{
    ULONG v;
    memcpy(&v, f->raw + 0xC000 + w * 4, 4);
    return v;
}

// Turns the raw slot into colours. The CRC is the one of common/frame_crc.v: polynomial 04C11DB7, top bit first.
static void Decode(FRAME *f)
{
    DWORD c = 0xFFFFFFFFu;
    f->whole = TRUE;
    for (int y = 0; y < 192; y++) {
        const UCHAR *l = f->raw + y * 256;
        const USHORT *pal = (const USHORT *)(l + 0x80);
        ULONG mark;
        memcpy(&mark, l + 0xA0, 4);
        if (mark != ((((f->frame - 1) & 0xFFFF) << 16) | (ULONG)y))
            f->whole = FALSE;
        for (int x = 0; x < 256; x++) {
            USHORT v = pal[(l[x >> 1] >> ((x & 1) * 4)) & 15] & 0xFFF;
            f->rgb[y][x] = v;
            c = (c << 8) ^ crc_table[(c >> 24) ^ (v >> 8)];
            c = (c << 8) ^ crc_table[(c >> 24) ^ (v & 255)];
        }
    }
    f->crc_ok = c == Rec(f, 2);
}

// Looks for a frame newer than `last` of one unit. Returns 1 and fills f, 0 if there is none, -1 if a read failed.
static int NextFrame(int unit, ULONG last, FRAME *f)
{
    ULONG best = 0, slot = 0, r[12];
    BOOL found = FALSE;
    for (ULONG s = 0; s < 4; s++) {
        if (!Get(unit * 0x40000u + s * 0x10000u + 0xC000u, r, sizeof(r)))
            return -1;
        ULONG n = r[1] >> 16;
        if (r[0] != FC85_ID || r[11] != ((n << 16) | (~n & 0xFFFF)) || ((n - 1) & 3) != s)
            continue;
        // Oldest unseen first; more than 3 behind means it was overwritten.
        ULONG ahead = (n - last) & 0xFFFF;
        if (last != 0xFFFFFFFFu && (ahead == 0 || ahead > 0x8000))
            continue;
        if (!found || (last == 0xFFFFFFFFu ? ((n - best) & 0xFFFF) < 0x8000 : ahead < ((best - last) & 0xFFFF))) {
            best = n;
            slot = s;
            found = TRUE;
        }
    }
    if (!found)
        return 0;
    if (!Get(unit * 0x40000u + slot * 0x10000u, f->raw, SLOT_BYTES))
        return -1;
    f->frame = best;
    if ((Rec(f, 1) >> 16) != best)
        return 0;                               // overwritten while it was copied; the next call finds a newer one
    Decode(f);
    return 1;
}

static void SaveBmp(const char *name, const FRAME *a, const FRAME *b)
{
    enum { W = 512, H = 192 };
    static UCHAR px[W * H * 3];
    BITMAPFILEHEADER fh = {0x4D42, sizeof(fh) + sizeof(BITMAPINFOHEADER) + sizeof(px), 0, 0,
                           sizeof(fh) + sizeof(BITMAPINFOHEADER)};
    BITMAPINFOHEADER ih = {sizeof(ih), W, -H, 1, 24, BI_RGB, sizeof(px), 0, 0, 0, 0};
    FILE *f = NULL;
    for (int y = 0; y < H; y++)
        for (int x = 0; x < W; x++) {
            USHORT v = x < 256 ? a->rgb[y][x] : b->rgb[y][x - 256];
            UCHAR *p = px + (y * W + x) * 3;
            p[0] = (UCHAR)((v & 15) * 17);
            p[1] = (UCHAR)(((v >> 4) & 15) * 17);
            p[2] = (UCHAR)(((v >> 8) & 15) * 17);
        }
    if (fopen_s(&f, name, "wb") || !f) {
        printf("cannot write %s\n", name);
        return;
    }
    fwrite(&fh, sizeof(fh), 1, f);
    fwrite(&ih, sizeof(ih), 1, f);
    fwrite(px, sizeof(px), 1, f);
    fclose(f);
}

static FRAME fr[2];

static int Check(double seconds, const char *bmp)
{
    LARGE_INTEGER q, a, e;
    ULONG last[2] = {0xFFFFFFFFu, 0xFFFFFFFFu}, n[2] = {0}, good[2] = {0}, part[2] = {0}, lost[2] = {0}, first[2] = {0};
    ULONG t0 = 0, t1 = 0, peak = 0;
    BOOL sound = FALSE;
    double sec;
    QueryPerformanceFrequency(&q);
    QueryPerformanceCounter(&a);
    do {
        for (int u = 0; u < 2; u++) {
            int r = NextFrame(u, last[u], &fr[u]);
            if (r < 0) {
                printf("read failed: %lu\n", GetLastError());
                return 5;
            }
            if (!r)
                continue;
            if (last[u] == 0xFFFFFFFFu)
                first[u] = fr[u].frame;
            else
                lost[u] += ((fr[u].frame - last[u]) & 0xFFFF) - 1;
            last[u] = fr[u].frame;
            n[u]++;
            good[u] += fr[u].crc_ok;
            part[u] += !fr[u].whole;
        }
        ULONG t = 0;
        if (Get(COUNT_AT, &t, 4) && t) {
            if (!sound) {
                sound = TRUE;
                t0 = t;
            }
            t1 = t;
        }
        Sleep(2);
        QueryPerformanceCounter(&e);
        sec = (double)(e.QuadPart - a.QuadPart) / (double)q.QuadPart;
    } while (sec < seconds);
    static SHORT ring[SOUND_TICKS][4];
    if (Get(SOUND_AT, ring, sizeof(ring)))
        for (ULONG k = 0; k < SOUND_TICKS; k++)
            for (int c = 0; c < 4; c++)
                if ((ULONG)abs(ring[k][c]) > peak)
                    peak = (ULONG)abs(ring[k][c]);
    for (int u = 0; u < 2; u++)
        printf("unit %d: %lu frames in %.1f s (%.2f per second), CRC right %lu, with old lines %lu, lost %lu, last frame %lu, "
               "dropped by the FPGA %lu\n", u + 1, n[u], sec, n[u] / sec, good[u], part[u], lost[u], last[u], Rec(&fr[u], 1) & 0xFFFF);
    printf("sound: %lu samples (%.1f per second), largest value in the last 170 ms %lu\n", t1 - t0, (t1 - t0) / sec, peak);
    if (bmp && n[0] && n[1])
        SaveBmp(bmp, &fr[0], &fr[1]);
    return n[0] && n[1] && good[0] == n[0] && good[1] == n[1] && !lost[0] && !lost[1] ? 0 : 1;
}

static int FromFile(const char *name, const char *bmp)
{
    FILE *f = NULL;
    int bad = 0;
    saved = malloc(FC85_BLOCK_BYTES);
    if (!saved || fopen_s(&f, name, "rb") || !f || fread(saved, 1, FC85_BLOCK_BYTES, f) != FC85_BLOCK_BYTES) {
        printf("cannot read %s\n", name);
        return 2;
    }
    fclose(f);
    for (int u = 0; u < 2; u++) {
        ULONG last = 0xFFFFFFFFu, k = 0, good = 0;
        while (NextFrame(u, last, &fr[u]) == 1) {   // the newest first, then nothing older
            last = fr[u].frame;
            k++;
            good += fr[u].crc_ok && fr[u].whole;
        }
        printf("unit %d: newest frame %lu, %lu of %lu right\n", u + 1, last, good, k);
        bad += !k || good != k;
    }
    if (!bad)
        SaveBmp(bmp, &fr[0], &fr[1]);
    return bad;
}

static LRESULT CALLBACK Proc(HWND w, UINT m, WPARAM a, LPARAM b)
{
    if (m == WM_DESTROY) {
        PostQuitMessage(0);
        return 0;
    }
    return DefWindowProcW(w, m, a, b);
}

static int View(double seconds)
{
    static ULONG pic[192][520];
    WNDCLASSW c = {0};
    BITMAPINFO bi = {{sizeof(BITMAPINFOHEADER), 520, -192, 1, 32, BI_RGB, 0, 0, 0, 0, 0}, {{0}}};
    ULONG last[2] = {0xFFFFFFFFu, 0xFFFFFFFFu};
    ULONGLONG t = GetTickCount64();
    MSG m;
    c.lpfnWndProc = Proc;
    c.hInstance = GetModuleHandleW(NULL);
    c.hCursor = LoadCursorW(NULL, (LPCWSTR)IDC_ARROW);
    c.lpszClassName = L"fc85pci_view";
    RegisterClassW(&c);
    RECT r = {0, 0, 1040, 384};
    AdjustWindowRect(&r, WS_OVERLAPPEDWINDOW, FALSE);
    HWND w = CreateWindowW(c.lpszClassName, L"fc85 x2 (PCI Express)", WS_OVERLAPPEDWINDOW | WS_VISIBLE, CW_USEDEFAULT, CW_USEDEFAULT,
                           r.right - r.left, r.bottom - r.top, NULL, NULL, c.hInstance, NULL);
    if (!w)
        return 6;
    for (;;) {
        while (PeekMessageW(&m, NULL, 0, 0, PM_REMOVE)) {
            if (m.message == WM_QUIT)
                return 0;
            DispatchMessageW(&m);
        }
        if (seconds > 0 && (double)(GetTickCount64() - t) > seconds * 1000)
            return 0;
        BOOL drew = FALSE;
        for (int u = 0; u < 2; u++) {
            int k = NextFrame(u, last[u], &fr[u]);
            if (k < 0)
                return 5;
            if (!k)
                continue;
            last[u] = fr[u].frame;
            for (int y = 0; y < 192; y++)
                for (int x = 0; x < 256; x++) {
                    ULONG v = fr[u].rgb[y][x];
                    pic[y][u * 264 + x] = ((v >> 8) & 15) * 0x110000 | ((v >> 4) & 15) * 0x1100 | (v & 15) * 0x11;
                }
            drew = TRUE;
        }
        if (drew) {
            HDC d = GetDC(w);
            GetClientRect(w, &r);
            SetStretchBltMode(d, COLORONCOLOR);
            StretchDIBits(d, 0, 0, r.right, r.bottom, 0, 0, 520, 192, pic, &bi, DIB_RGB_COLORS, SRCCOPY);
            ReleaseDC(w, d);
        } else {
            Sleep(1);
        }
    }
}

int main(int argc, char **argv)
{
    WCHAR list[1024];
    const char *cmd = argc > 1 ? argv[1] : "check";
    ULONG mode = FC85PCI_STREAM_ON;
    int rc;
    for (ULONG i = 0; i < 256; i++) {
        DWORD c = i << 24;
        for (int k = 0; k < 8; k++)
            c = (c << 1) ^ (c & 0x80000000u ? 0x04C11DB7u : 0);
        crc_table[i] = c;
    }
    if (!strcmp(cmd, "file"))
        return argc > 3 ? FromFile(argv[2], argv[3]) : 1;
    if (CM_Get_Device_Interface_ListW((LPGUID)&GUID_DEVINTERFACE_FC85PCI, NULL, list, 1024,
                                      CM_GET_DEVICE_INTERFACE_LIST_PRESENT) != CR_SUCCESS || !list[0]) {
        printf("no device\n");
        return 2;
    }
    h = CreateFileW(list, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE) {
        printf("open failed: %lu\n", GetLastError());
        return 3;
    }
    ULONG id = ReadReg(FC85_REG_ID);
    if (id != FC85_ID)
        printf("id register reads %08lX%s\n", id, _byteswap_ulong(id) == FC85_ID ? " (bytes reversed)" : ": not the fc85 design");
    if (!strcmp(cmd, "regs")) {
        for (ULONG k = 0; k < 64; k += 4)
            printf("%s%08lX%s", k % 32 ? " " : "", ReadReg(k), k % 32 == 28 ? "\n" : "");
        return 0;
    }
    // The byte order of the data on the FPGA's PCIe block is not in its manual: start, look at the first record, and turn it
    // round if the letters come out backwards.
    for (int turn = 0; turn < 2; turn++) {
        DWORD n;
        ULONG zero = 0, w = 0;
        DeviceIoControl(h, IOCTL_FC85PCI_CLEAR_DMA, &zero, sizeof(zero), NULL, 0, &n, NULL);
        if (!Stream(mode)) {
            printf("start failed: %lu\n", GetLastError());
            return 4;
        }
        for (int t = 0; t < 100 && !w; t++) {
            Sleep(5);
            for (ULONG s = 0; s < 4 && !w; s++)
                Get(s * 0x10000u + 0xC000u, &w, 4);
        }
        if (w == FC85_ID)
            break;
        printf("first word of the record: %08lX\n", w);
        if (_byteswap_ulong(w) != FC85_ID) {
            printf("no picture arrives; state %08lX, writes sent %lu\n", ReadReg(FC85_REG_STATE), ReadReg(0x1C));
            return 4;
        }
        mode |= FC85PCI_STREAM_SWAP;
    }
    rc = !strcmp(cmd, "view") ? View(argc > 2 ? atof(argv[2]) : 0) : Check(argc > 2 ? atof(argv[2]) : 5, argc > 3 ? argv[3] : NULL);
    mode = FC85PCI_STREAM_OFF;
    Stream(mode);
    CloseHandle(h);
    return rc;
}
