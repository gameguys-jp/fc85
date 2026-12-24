// SPDX-License-Identifier: MIT
// See fc85pci_unit.h.
#include <windows.h>
#include <initguid.h>
#include <winioctl.h>
#include <cfgmgr32.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fc85pci.h"
#include "fc85pci_unit.h"

#define SOUND_AT 0x80000u
#define COUNT_AT 0x90000u
#define MIDI_AT 0xA0000u
#define MIDI_WORDS 2048u

static HANDLE h = INVALID_HANDLE_VALUE;
static BOOL flip;                               // registers read with their bytes reversed
static ULONG block;                             // offset of the 1 MB block in the DMA buffer
static UCHAR *saved;                            // UnitUseFile: the block
static DWORD crc_table[256];
static SRWLOCK regs = SRWLOCK_INIT;             // guards ctl and pads
static ULONG ctl;                               // what was written to register 40
static ULONG can;                               // the upper bits of register 40: bit 8 bends, 15-12 address bits of the Boot ROM
static ULONG bend_n[2];                         // bend registers written
static ULONG pads;
static __declspec(thread) char why[160];
static ULONG old_rec[2][4];                     // word 1 of the records a unit had left when it was held
static BOOL old_is[2][4];

const char *UnitError(void)
{
    return why;
}

static BOOL Fail(const char *f, ...)
{
    va_list a;
    va_start(a, f);
    vsnprintf(why, sizeof(why), f, a);
    va_end(a);
    return FALSE;
}

static BOOL Get(ULONG off, void *to, ULONG n)
{
    DWORD got;
    ULONG at = block + off;
    if (saved) {
        memcpy(to, saved + off, n);
        return TRUE;
    }
    if (DeviceIoControl(h, IOCTL_FC85PCI_READ_DMA, &at, sizeof(at), to, n, &got, NULL) && got == n)
        return TRUE;
    return Fail("reading the picture memory failed: %lu", GetLastError());
}

ULONG UnitRead(ULONG off)
{
    FC85PCI_REG r = {0, off, 0};
    DWORD n;
    if (!DeviceIoControl(h, IOCTL_FC85PCI_READ32, &r, sizeof(r), &r, sizeof(r), &n, NULL))
        return 0xFFFFFFFFu;
    return flip ? _byteswap_ulong(r.Value) : r.Value;
}

BOOL UnitWrite(ULONG off, ULONG v)
{
    FC85PCI_REG r = {0, off, flip ? _byteswap_ulong(v) : v};
    DWORD n;
    if (DeviceIoControl(h, IOCTL_FC85PCI_WRITE32, &r, sizeof(r), NULL, 0, &n, NULL))
        return TRUE;
    return Fail("writing register %02lX failed: %lu", off, GetLastError());
}

static void MakeTable(void)
{
    for (ULONG i = 0; i < 256; i++) {
        DWORD c = i << 24;
        for (int k = 0; k < 8; k++)
            c = (c << 1) ^ (c & 0x80000000u ? 0x04C11DB7u : 0);
        crc_table[i] = c;
    }
}

BOOL UnitOpen(void)
{
    WCHAR list[1024];
    ULONG id;
    MakeTable();
    if (CM_Get_Device_Interface_ListW((LPGUID)&GUID_DEVINTERFACE_FC85PCI, NULL, list, 1024,
                                      CM_GET_DEVICE_INTERFACE_LIST_PRESENT) != CR_SUCCESS || !list[0])
        return Fail("the board is not there (or the driver is not installed)");
    h = CreateFileW(list, GENERIC_READ | GENERIC_WRITE, 0, NULL, OPEN_EXISTING, 0, NULL);
    if (h == INVALID_HANDLE_VALUE)
        return Fail("opening the board failed: %lu%s", GetLastError(),
                    GetLastError() == ERROR_ACCESS_DENIED ? " (run as administrator)" : "");
    flip = FALSE;
    id = UnitRead(FC85_REG_ID);
    if (id != FC85_ID && _byteswap_ulong(id) == FC85_ID)
        flip = TRUE;
    else if (id != FC85_ID) {
        UnitClose();
        return Fail("the board does not hold the fc85 design (register 0 reads %08lX)", id);
    }
    ctl = UnitRead(0x40);
    can = ctl & 0xF100;
    ctl &= can ? 0xFF : 0x7F;
    pads = UnitRead(0x44);
    return TRUE;
}

BOOL UnitUseFile(const char *name)
{
    FILE *f = NULL;
    MakeTable();
    saved = malloc(FC85_BLOCK_BYTES);
    if (!saved || fopen_s(&f, name, "rb") || !f)
        return Fail("cannot read %s", name);
    if (fread(saved, 1, FC85_BLOCK_BYTES, f) != FC85_BLOCK_BYTES) {
        fclose(f);
        return Fail("%s is shorter than 1 MB", name);
    }
    fclose(f);
    return TRUE;
}

static BOOL Stream(ULONG mode)
{
    DWORD n;
    if (DeviceIoControl(h, IOCTL_FC85PCI_STREAM, &mode, sizeof(mode), &block, sizeof(block), &n, NULL))
        return TRUE;
    return Fail("starting the pictures failed: %lu", GetLastError());
}

void UnitClose(void)
{
    if (h == INVALID_HANDLE_VALUE)
        return;
    Stream(FC85PCI_STREAM_OFF);
    CloseHandle(h);
    h = INVALID_HANDLE_VALUE;
}

// The byte order of the data on the FPGA's PCIe block is not in its manual: start, look at the number of sound samples, and
// turn it round if it comes out backwards. It counts up from 0 by 4 even while both units are held, which is how a program
// that ended leaves them, so the pictures are not waited for.
BOOL UnitStart(void)
{
    ULONG mode = FC85PCI_STREAM_ON;
    for (int turn = 0; turn < 2; turn++) {
        DWORD n;
        ULONG zero = 0, w = 0;
        if (!Stream(FC85PCI_STREAM_OFF))
            return FALSE;
        Sleep(2);                                   // what is on the way arrives before the memory is cleared
        DeviceIoControl(h, IOCTL_FC85PCI_CLEAR_DMA, &zero, sizeof(zero), NULL, 0, &n, NULL);
        if (!Stream(mode))
            return FALSE;
        for (int t = 0; t < 100 && !w; t++) {
            Sleep(5);
            if (!Get(COUNT_AT, &w, 4))
                return FALSE;
        }
        if (w && w < 0x10000u)
            return TRUE;                            // 1.3 s of samples; turned round, the low half is 0
        if (!w || _byteswap_ulong(w) >= 0x10000u)
            return Fail("nothing arrives from the board (sample count %08lX, state %08lX, writes sent %lu)", w,
                        UnitRead(FC85_REG_STATE), UnitRead(0x1C));
        mode |= FC85PCI_STREAM_SWAP;
    }
    return Fail("the byte order of the pictures cannot be found");
}

// ---------------------------------------------------------------- pictures

ULONG UnitRecord(const UNIT_FRAME *f, ULONG w)
{
    ULONG v;
    memcpy(&v, f->raw + 0xC000 + w * 4, 4);
    return v;
}

// Turns the raw slot into colours. The CRC is the one of common/frame_crc.v: polynomial 04C11DB7, top bit first.
static void Decode(UNIT_FRAME *f)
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
    f->crc_ok = c == UnitRecord(f, 2);
}

int UnitNextFrame(int unit, ULONG last, UNIT_FRAME *f)
{
    ULONG best = 0, slot = 0, r[12];
    BOOL found = FALSE;
    for (ULONG s = 0; s < 4; s++) {
        if (!Get(unit * 0x40000u + s * 0x10000u + 0xC000u, r, sizeof(r)))
            return -1;
        ULONG n = r[1] >> 16;
        if (old_is[unit][s] && r[1] == old_rec[unit][s])
            continue;                           // from before the last power-on
        old_is[unit][s] = FALSE;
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
    if (!Get(unit * 0x40000u + slot * 0x10000u, f->raw, UNIT_SLOT_BYTES))
        return -1;
    f->frame = best;
    if ((UnitRecord(f, 1) >> 16) != best)
        return 0;                               // overwritten while it was copied; the next call finds a newer one
    Decode(f);
    return 1;
}

// ---------------------------------------------------------------- sound

BOOL UnitSoundCount(ULONG *count)
{
    return Get(COUNT_AT, count, 4);
}

BOOL UnitSound(int unit, ULONG from, ULONG n, SHORT *lr)
{
    SHORT part[1024][4];
    while (n) {
        ULONG at = from % UNIT_SOUND_TICKS, k = UNIT_SOUND_TICKS - at;
        if (k > n)
            k = n;
        if (k > 1024)
            k = 1024;
        if (!Get(SOUND_AT + at * 8, part, k * 8))
            return FALSE;
        for (ULONG i = 0; i < k; i++) {
            *lr++ = part[i][unit * 2];
            *lr++ = part[i][unit * 2 + 1];
        }
        from += k;
        n -= k;
    }
    return TRUE;
}

// ---------------------------------------------------------------- the units

static BOOL Ctl(ULONG clear, ULONG set)
{
    BOOL ok;
    AcquireSRWLockExclusive(&regs);
    ctl = (ctl & ~clear) | set;
    ok = UnitWrite(0x40, ctl);
    ReleaseSRWLockExclusive(&regs);
    return ok;
}

BOOL UnitHold(ULONG units)
{
    return Ctl(0, units & 3);
}

// The pictures from before stay in the memory until new ones cover them, with higher numbers: remember them, to pass them over.
BOOL UnitRelease(ULONG units)
{
    for (ULONG u = 0; u < 2; u++)
        for (ULONG s = 0; s < 4 && (units & ctl) >> u & 1; s++)
            old_is[u][s] = Get(u * 0x40000u + s * 0x10000u + 0xC004u, &old_rec[u][s], 4);
    return Ctl(units & 3, 0);
}

BOOL UnitLink(int how)
{
    if (how == UNIT_LINK_DOWN && !UnitBends())
        return Fail("this FPGA image cannot link MIDI in one direction only");
    return Ctl(can ? 0x90 : 0x10, how == UNIT_LINK_DOWN ? 0x90 : how ? 0x10 : 0);
}

// ---------------------------------------------------------------- bends and ROMs (common/bend_regs.v)

BOOL UnitBends(void)
{
    return (can & 0x100) != 0;
}

// The words go through a queue of 16 in the FPGA. A read waits until the writes before it have arrived.
BOOL UnitBend(int unit, ULONG reg, ULONG v)
{
    if (!UnitBends())
        return Fail("this FPGA image has no bends");
    if (++bend_n[unit] % 8 == 0)
        UnitRead(0x40);
    return UnitWrite(0x80 + unit * 0x40 + reg * 4, v);
}

BOOL UnitRom(BOOL chars, const UCHAR *image, ULONG n)
{
    ULONG room = chars ? 0x8000u : 2ul << (can >> 12);
    if (!UnitBends())
        return Fail("the ROMs of this FPGA image cannot be written");
    if ((ctl & 3) != 3)
        return Fail("both units must be held while a ROM is written");
    for (ULONG k = room; k < n; k++)
        if (image[k] != 0xFF)
            return Fail("the FPGA has %lu bytes for this ROM", room);
    for (ULONG k = 0; k < room; k += chars ? 1 : 2) {
        ULONG v = k < n ? image[k] : 0xFF;
        v = chars ? 0x80000000u | k << 16 | v : k << 15 | v << 8 | (k + 1 < n ? image[k + 1] : 0xFF);
        if (!UnitBend(0, 15, v))
            return FALSE;
    }
    UnitRead(0x40);
    return TRUE;
}

BOOL UnitPads(int unit, UCHAR a, UCHAR b)
{
    BOOL ok;
    AcquireSRWLockExclusive(&regs);
    pads = (pads & ~(0xFFFFul << (unit * 16))) | (((ULONG)b << 8 | a) << (unit * 16));
    ok = UnitWrite(0x44, pads);
    ReleaseSRWLockExclusive(&regs);
    return ok;
}

// Zeros the wave RAM of the DOC sub-board (64 KB of DDR3, 2,048 lines from line 2000): it starts as it does at power on.
static BOOL ClearWave(int unit)
{
    if (!UnitWrite(0x4C, (ULONG)unit << 16 | 0x2000))
        return FALSE;
    for (ULONG k = 0; k < 2048 * 8; k++)
        if (!UnitWrite(0x50, 0))
            return FALSE;
    if (UnitRead(0x54) & 2)
        return Fail("the FPGA dropped lines of the wave RAM");
    return TRUE;
}

BOOL UnitDoc(ULONG units, BOOL on)
{
    units &= 3;
    if ((ctl & units) != units)
        return Fail("a unit must be held while its DOC board is put in or taken out");
    Sleep(1);
    for (int u = 0; u < 2; u++)
        if (units >> u & 1 && !ClearWave(u))
            return FALSE;
    if (!Ctl(units << 5, on ? units << 5 : 0))
        return FALSE;
    if ((UnitRead(0x40) ^ ctl) & units << 5)
        return Fail("this FPGA image has no DOC board");
    return TRUE;
}

// Writes the megabyte (FF after the image) as 32,768 lines of 32 bytes, lets the FPGA read them back, and compares the
// check value: rotate left by one, XOR with the line. A word holds the 68000's words 2k (low half) and 2k + 1.
BOOL UnitCart(int unit, const UCHAR *image, ULONG n)
{
    ULONG acc[8] = {0}, v;
    if (!(ctl & (1ul << unit)))
        return Fail("the unit must be held while its cartridge changes");
    if (n > UNIT_CART_BYTES)
        return Fail("the cartridge is larger than 1 MB");
    if (!Ctl(4ul << unit, 0))
        return FALSE;
    Sleep(1);                                   // the unit's writes must have gone (100 us)
    if (!ClearWave(unit))
        return FALSE;
    if (!n)
        return TRUE;
    if (!UnitWrite(0x4C, (ULONG)unit << 16 | 0x8000))
        return FALSE;
    for (ULONG at = 0; at < UNIT_CART_BYTES; at += 32) {
        ULONG top = acc[7] >> 31;
        for (int k = 7; k > 0; k--)
            acc[k] = acc[k] << 1 | acc[k - 1] >> 31;
        acc[0] = acc[0] << 1 | top;
        for (ULONG k = 0; k < 8; k++) {
            ULONG w = 0;
            for (ULONG b = 0; b < 4; b++) {
                UCHAR c = at + k * 4 + b < n ? image[at + k * 4 + b] : 0xFF;
                w |= (ULONG)c << (8 * (b ^ 1));
            }
            acc[k] ^= w;
            if (!UnitWrite(0x50, w))
                return FALSE;
        }
    }
    v = UnitRead(0x54);
    if (v & 2)
        return Fail("the FPGA dropped lines of the cartridge (status %08lX)", v);
    if (!UnitWrite(0x4C, (ULONG)unit << 16 | 0x8000) || !UnitWrite(0x54, UNIT_CART_BYTES / 32))
        return FALSE;
    for (int t = 0; (v = UnitRead(0x54)) & 1; t++) {
        if (t > 1000)
            return Fail("reading the cartridge back does not end (status %08lX)", v);
        Sleep(1);
    }
    for (ULONG k = 0; k < 8; k++)
        if (UnitRead(0x60 + k * 4) != acc[k])
            return Fail("the cartridge reads back differently");
    return Ctl(0, 4ul << unit);
}

int UnitMidiIn(int unit, const UCHAR *b, int n)
{
    int k = 0;
    while (k < n) {
        // Empty: room for 64 without looking again. Otherwise look before each byte.
        ULONG s = UnitRead(0x48);
        int room = s & (4ul << unit) ? 64 : s & (1ul << unit) ? 0 : 1;
        if (!room)
            break;
        for (; room && k < n; room--, k++)
            if (!UnitWrite(0x48, (ULONG)unit << 8 | b[k]))
                return -1;
    }
    return k;
}

int UnitMidiOut(int unit, ULONG *pos, UNIT_MIDI *out, int cap)
{
    ULONG w[256], now, n;
    int k = 0;
    if (!UnitSoundCount(&now))
        return -1;
    now /= 4;
    n = (now - *pos) & 0x3FFFFFFF;
    if (n > 0x20000000)                         // the stream was started again
        n = 0, *pos = now;
    if (n > MIDI_WORDS - 64) {                  // too late: the oldest are gone
        *pos = now - (MIDI_WORDS - 64);
        n = MIDI_WORDS - 64;
    }
    while (n && k < cap) {
        ULONG at = *pos % MIDI_WORDS, m = MIDI_WORDS - at;
        if (m > n)
            m = n;
        if (m > 256)
            m = 256;
        if (m > (ULONG)(cap - k))
            m = (ULONG)(cap - k);
        if (!Get(MIDI_AT + at * 4, w, m * 4))
            return -1;
        for (ULONG i = 0; i < m; i++)
            if (w[i] & (0x10000ul << unit)) {
                out[k].byte = (UCHAR)(w[i] >> (8 * unit));
                out[k++].tick = (*pos + i + 1) * 4;
            }
        *pos = (*pos + m) & 0x3FFFFFFF;
        n -= m;
    }
    return k;
}
