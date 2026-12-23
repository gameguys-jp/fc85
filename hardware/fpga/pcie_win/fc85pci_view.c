// SPDX-License-Identifier: MIT
// fc85pci_view: pictures, sound, cartridges, pads and MIDI of two fc85 units on the FPGA (hardware/fpga/common/pcie_app.v).
//   fc85pci_view check <seconds> [file.bmp]   count frames, recompute every frame's CRC, look for lost frames and sound
//   fc85pci_view regs                         registers of the design
//   fc85pci_view view [seconds]               both pictures in a window, with sound and keys (0 or nothing: until it is closed)
//   fc85pci_view cart <1.bin> <2.bin>         put cartridges in (- : none, = : leave that unit alone) and start those units
//                                             at the same moment
//   fc85pci_view reset [1|2]                  power-on reset of one unit, or of both at the same moment
//   fc85pci_view doc <0|1>                    DOC sub-board out of / in both units, then a power-on reset
//   fc85pci_view link <0|1|2>                 MIDI cables between the units off / both / unit 1 to 2
//   fc85pci_view midi <1|2> <hex bytes>       send bytes to a unit's MIDI IN, then print what both units send for one second
//   fc85pci_view file <block.bin> <file.bmp>  no board: decode a saved 1 MB block (sim.py --twin --pcie writes one)
// Keys of the window: arrows, Z X C and Enter are the pad (UP DOWN LEFT RIGHT A B C START) of unit 1; hold Shift for unit 2.
#include <windows.h>
#include <mmsystem.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fc85pci_unit.h"

static UNIT_FRAME fr[2];

static int Bad(int code)
{
    printf("%s\n", UnitError());
    return code;
}

static void SaveBmp(const char *name, const UNIT_FRAME *a, const UNIT_FRAME *b)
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

static int Check(double seconds, const char *bmp)
{
    LARGE_INTEGER q, a, e;
    ULONG last[2] = {0xFFFFFFFFu, 0xFFFFFFFFu}, n[2] = {0}, good[2] = {0}, part[2] = {0}, lost[2] = {0}, first[2] = {0};
    ULONG t0 = 0, t1 = 0, peak[2] = {0};
    BOOL sound = FALSE;
    double sec;
    QueryPerformanceFrequency(&q);
    QueryPerformanceCounter(&a);
    do {
        for (int u = 0; u < 2; u++) {
            int r = UnitNextFrame(u, last[u], &fr[u]);
            if (r < 0)
                return Bad(5);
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
        if (UnitSoundCount(&t) && t) {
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
    static SHORT ring[UNIT_SOUND_TICKS][2];
    for (int u = 0; u < 2; u++)
        if (UnitSound(u, 0, UNIT_SOUND_TICKS, ring[0]))
            for (ULONG k = 0; k < UNIT_SOUND_TICKS; k++)
                for (int c = 0; c < 2; c++)
                    if ((ULONG)abs(ring[k][c]) > peak[u])
                        peak[u] = (ULONG)abs(ring[k][c]);
    for (int u = 0; u < 2; u++)
        printf("unit %d: %lu frames in %.1f s (%.2f per second), CRC right %lu, with old lines %lu, lost %lu, last frame %lu, "
               "dropped by the FPGA %lu, loudest sample in the last 170 ms %lu\n", u + 1, n[u], sec, n[u] / sec, good[u], part[u],
               lost[u], last[u], UnitRecord(&fr[u], 1) & 0xFFFF, peak[u]);
    printf("sound: %lu samples (%.1f per second)\n", t1 - t0, (t1 - t0) / sec);
    if (bmp && n[0] && n[1])
        SaveBmp(bmp, &fr[0], &fr[1]);
    return n[0] && n[1] && good[0] == n[0] && good[1] == n[1] && !lost[0] && !lost[1] ? 0 : 1;
}

static int FromFile(const char *name, const char *bmp)
{
    int bad = 0;
    if (!UnitUseFile(name))
        return Bad(2);
    for (int u = 0; u < 2; u++) {
        ULONG last = 0xFFFFFFFFu, k = 0, good = 0;
        while (UnitNextFrame(u, last, &fr[u]) == 1) {   // the newest first, then nothing older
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

// ---------------------------------------------------------------- the window

// Sound: the sum of both units, in blocks of 10 ms, about 50 ms behind.
enum { BLOCK = 480, BLOCKS = 16, AHEAD = 5 };
static HWAVEOUT wo;
static WAVEHDR wh[BLOCKS];
static SHORT wb[BLOCKS][BLOCK][2];
static ULONG snd_at;
static int snd_next;

static void SoundStart(void)
{
    WAVEFORMATEX f = {WAVE_FORMAT_PCM, 2, UNIT_RATE, UNIT_RATE * 4, 4, 16, 0};
    if (waveOutOpen(&wo, WAVE_MAPPER, &f, 0, 0, CALLBACK_NULL) != MMSYSERR_NOERROR) {
        printf("no sound device\n");
        wo = NULL;
        return;
    }
    for (int k = 0; k < BLOCKS; k++) {
        wh[k].lpData = (LPSTR)wb[k];
        wh[k].dwBufferLength = sizeof(wb[k]);
        waveOutPrepareHeader(wo, &wh[k], sizeof(wh[k]));
        wh[k].dwFlags |= WHDR_DONE;
    }
    UnitSoundCount(&snd_at);
}

static void SoundMore(void)
{
    ULONG now;
    if (!wo || !UnitSoundCount(&now))
        return;
    if (now - snd_at > UNIT_SOUND_TICKS - 1024)     // the window was held up for too long
        snd_at = now;
    for (;;) {
        SHORT s[2][BLOCK][2];
        WAVEHDR *w = &wh[snd_next];
        int queued = 0;
        for (int k = 0; k < BLOCKS; k++)
            queued += !(wh[k].dwFlags & WHDR_DONE);
        // Nothing queued: let some come together first. Long queue: the sound card is the slower clock, leave a block out.
        if (now - snd_at < (queued ? 1u : (ULONG)AHEAD) * BLOCK || !(w->dwFlags & WHDR_DONE))
            return;
        if (queued > AHEAD + 3) {
            snd_at += BLOCK;
            continue;
        }
        if (!UnitSound(0, snd_at, BLOCK, s[0][0]) || !UnitSound(1, snd_at, BLOCK, s[1][0]))
            return;
        for (int k = 0; k < BLOCK; k++)
            for (int c = 0; c < 2; c++) {
                int v = s[0][k][c] + s[1][k][c];
                wb[snd_next][k][c] = (SHORT)(v > 32767 ? 32767 : v < -32768 ? -32768 : v);
            }
        waveOutWrite(wo, w, sizeof(*w));
        snd_at += BLOCK;
        snd_next = (snd_next + 1) % BLOCKS;
    }
}

static void Keys(HWND w)
{
    static const int key[8] = {VK_UP, VK_DOWN, VK_LEFT, VK_RIGHT, 'Z', 'X', 'C', VK_RETURN};
    static UCHAR was[2];
    UCHAR now[2] = {0, 0};
    int u = GetAsyncKeyState(VK_SHIFT) < 0;
    if (GetForegroundWindow() == w)
        for (int k = 0; k < 8; k++)
            if (GetAsyncKeyState(key[k]) < 0)
                now[u] |= (UCHAR)(1 << k);
    for (u = 0; u < 2; u++)
        if (now[u] != was[u]) {
            UnitPads(u, now[u], 0);
            was[u] = now[u];
        }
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
    SoundStart();
    for (;;) {
        while (PeekMessageW(&m, NULL, 0, 0, PM_REMOVE)) {
            if (m.message == WM_QUIT)
                return 0;
            DispatchMessageW(&m);
        }
        if (seconds > 0 && (double)(GetTickCount64() - t) > seconds * 1000)
            return 0;
        Keys(w);
        SoundMore();
        BOOL drew = FALSE;
        for (int u = 0; u < 2; u++) {
            int k = UnitNextFrame(u, last[u], &fr[u]);
            if (k < 0)
                return Bad(5);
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

// ---------------------------------------------------------------- cartridges and MIDI

static int Cart(char **name)
{
    static UCHAR image[2][UNIT_CART_BYTES + 1];
    ULONG units = 0;
    size_t n[2] = {0, 0};
    for (int u = 0; u < 2; u++) {
        FILE *f = NULL;
        if (!strcmp(name[u], "="))
            continue;
        units |= 1ul << u;
        if (!strcmp(name[u], "-"))
            continue;
        if (fopen_s(&f, name[u], "rb") || !f) {
            printf("cannot read %s\n", name[u]);
            return 2;
        }
        n[u] = fread(image[u], 1, sizeof(image[u]), f);
        fclose(f);
        if (!n[u] || n[u] > UNIT_CART_BYTES) {
            printf("%s: a cartridge is 1 byte to 1 MB\n", name[u]);
            return 2;
        }
    }
    if (!UnitHold(units))
        return Bad(5);
    for (int u = 0; u < 2; u++) {
        ULONGLONG t = GetTickCount64();
        if (!(units >> u & 1))
            continue;
        if (!UnitCart(u, image[u], (ULONG)n[u]))
            return Bad(5);
        if (n[u])
            printf("unit %d: %zu bytes written and read back in %llu ms\n", u + 1, n[u], GetTickCount64() - t);
        else
            printf("unit %d: no cartridge\n", u + 1);
    }
    return UnitRelease(units) ? 0 : Bad(5);
}

static int Midi(int unit, int argc, char **argv)
{
    UCHAR b[256];
    UNIT_MIDI got[256];
    ULONG pos[2];
    int n = 0, k = 0;
    ULONGLONG t;
    for (int i = 0; i < argc && n < 256; i++)
        b[n++] = (UCHAR)strtoul(argv[i], NULL, 16);
    if (!UnitStart() || !UnitSoundCount(&pos[0]))
        return Bad(5);
    pos[0] /= 4;
    pos[1] = pos[0];
    for (t = GetTickCount64(); GetTickCount64() - t < 1000; Sleep(5)) {
        if (k < n) {
            int r = UnitMidiIn(unit, b + k, n - k);
            if (r < 0)
                return Bad(5);
            k += r;
        }
        for (int u = 0; u < 2; u++) {
            int r = UnitMidiOut(u, &pos[u], got, 256);
            if (r < 0)
                return Bad(5);
            for (int i = 0; i < r; i++)
                printf("unit %d sent %02X at %.2f ms\n", u + 1, got[i].byte, got[i].tick * 1000.0 / UNIT_RATE);
        }
    }
    printf("%d of %d bytes sent to unit %d\n", k, n, unit + 1);
    return k != n;
}

int main(int argc, char **argv)
{
    const char *cmd = argc > 1 ? argv[1] : "check";
    int rc;
    if (!strcmp(cmd, "file"))
        return argc > 3 ? FromFile(argv[2], argv[3]) : 1;
    if (!UnitOpen())
        return Bad(3);
    if (!strcmp(cmd, "regs")) {
        for (ULONG k = 0; k < 128; k += 4)
            printf("%s%08lX%s", k % 32 ? " " : "", UnitRead(k), k % 32 == 28 ? "\n" : "");
        rc = 0;
    } else if (!strcmp(cmd, "cart") && argc > 3) {
        rc = Cart(argv + 2);
    } else if (!strcmp(cmd, "reset")) {
        ULONG u = argc > 2 ? 1ul << (atoi(argv[2]) == 2) : 3;
        rc = UnitHold(u) && (Sleep(2), UnitRelease(u)) ? 0 : Bad(5);
    } else if (!strcmp(cmd, "doc") && argc > 2) {
        rc = UnitHold(3) && UnitDoc(3, atoi(argv[2]) != 0) && UnitRelease(3) ? 0 : Bad(5);
    } else if (!strcmp(cmd, "link") && argc > 2) {
        rc = UnitLink(atoi(argv[2])) ? 0 : Bad(5);
    } else if (!strcmp(cmd, "midi") && argc > 3) {
        rc = Midi(atoi(argv[2]) == 2, argc - 3, argv + 3);
    } else if (!strcmp(cmd, "view") || !strcmp(cmd, "check")) {
        if (!UnitStart())
            rc = Bad(4);
        else if (cmd[0] == 'v')
            rc = View(argc > 2 ? atof(argv[2]) : 0);
        else
            rc = Check(argc > 2 ? atof(argv[2]) : 5, argc > 3 ? argv[3] : NULL);
    } else {
        printf("see the top of fc85pci_view.c\n");
        rc = 1;
    }
    UnitClose();
    return rc;
}
