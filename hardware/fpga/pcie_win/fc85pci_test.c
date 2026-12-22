// SPDX-License-Identifier: MIT
// fc85pci_test: opens the driver and runs small checks.
//   fc85pci_test info            link and BARs
//   fc85pci_test dump <bar> <n>  first n 32-bit words of a BAR
//   fc85pci_test ram <bar>       write and read back 256 words, then restore them
//   fc85pci_test config, time, wdma, loop, bench: see README.md
#include <windows.h>
#include <initguid.h>
#include <winioctl.h>
#include <cfgmgr32.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fc85pci.h"

static HANDLE h;

static BOOL Reg(DWORD code, ULONG bar, ULONG off, ULONG *val)
{
    FC85PCI_REG r = {bar, off, *val};
    DWORD n;
    BOOL ok = DeviceIoControl(h, code, &r, sizeof(r), &r, code == IOCTL_FC85PCI_READ32 ? sizeof(r) : 0, &n, NULL);
    if (!ok)
        printf("ioctl failed: %lu\n", GetLastError());
    *val = r.Value;
    return ok;
}

int main(int argc, char **argv)
{
    WCHAR list[1024];
    FC85PCI_INFO i;
    DWORD n;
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
    if (!DeviceIoControl(h, IOCTL_FC85PCI_INFO, NULL, 0, &i, sizeof(i), &n, NULL)) {
        printf("info failed: %lu\n", GetLastError());
        return 4;
    }
    if (argc < 2 || !strcmp(argv[1], "info")) {
        printf("device %04X:%04X  link gen%u x%u (device can do gen%u x%u)\n", i.VendorId, i.DeviceId,
               i.LinkStatus & 15u, (i.LinkStatus >> 4) & 63u, i.LinkCapsLow & 15u, (i.LinkCapsLow >> 4) & 63u);
        for (ULONG b = 0; b < i.BarCount; b++)
            printf("bar %lu: %llu KB\n", b, i.BarBytes[b] / 1024);
        printf("dma buffer %lu KB\n", i.DmaBytes / 1024);
        return 0;
    }
    if (!strcmp(argv[1], "config")) {
        static ULONG c[64];
        if (!DeviceIoControl(h, IOCTL_FC85PCI_CONFIG, NULL, 0, c, sizeof(c), &n, NULL)) {
            printf("config failed: %lu\n", GetLastError());
            return 4;
        }
        for (ULONG k = 0; k < n / 4; k++)
            printf("%s%08lX%s", k % 8 ? " " : "", c[k], k % 8 == 7 ? "\n" : "");
        return 0;
    }
    ULONG bar = argc > 2 ? strtoul(argv[2], NULL, 0) : 0;
    if (!strcmp(argv[1], "dump")) {
        ULONG cnt = argc > 3 ? strtoul(argv[3], NULL, 0) : 16;
        for (ULONG k = 0; k < cnt; k++) {
            ULONG v = 0;
            if (!Reg(IOCTL_FC85PCI_READ32, bar, k * 4, &v))
                return 5;
            printf("%s%08lX%s", k % 8 ? " " : "", v, k % 8 == 7 || k + 1 == cnt ? "\n" : "");
        }
        return 0;
    }
    if (!strcmp(argv[1], "ram")) {
        static ULONG save[256];
        ULONG bad = 0;
        for (ULONG k = 0; k < 256; k++)
            if (!Reg(IOCTL_FC85PCI_READ32, bar, k * 4, &save[k]))
                return 5;
        for (ULONG k = 0; k < 256; k++) {
            ULONG v = 0x85000000u ^ (k * 0x01010101u);
            Reg(IOCTL_FC85PCI_WRITE32, bar, k * 4, &v);
        }
        for (ULONG k = 0; k < 256; k++) {
            ULONG v = 0;
            Reg(IOCTL_FC85PCI_READ32, bar, k * 4, &v);
            if (v != (0x85000000u ^ (k * 0x01010101u))) {
                if (bad++ < 4)
                    printf("word %lu: read %08lX\n", k, v);
            }
        }
        for (ULONG k = 0; k < 256; k++)
            Reg(IOCTL_FC85PCI_WRITE32, bar, k * 4, &save[k]);
        printf("bar %lu: 256 words, %lu wrong\n", bar, bad);
        return bad ? 1 : 0;
    }
    if (!strcmp(argv[1], "wdma")) {
        // Ask the FPGA to write n words into the driver's own buffer, then look at the buffer. Nothing else is written.
        static ULONG b[4096];
        ULONG cnt = argc > 3 ? strtoul(argv[3], NULL, 0) : 32, off = 0, fill = 0xEE, v, changed = 0, t;
        if (cnt == 0 || cnt > 1024)
            return 1;
        DeviceIoControl(h, IOCTL_FC85PCI_CLEAR_DMA, &fill, sizeof(fill), NULL, 0, &n, NULL);
        v = 0x2117; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x20, &v);          // the endpoint's Device Control: payload 128 bytes
        v = 0; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x08, &v);               // no interrupts
        v = 0x10001; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x04, &v);         // channel 0, both directions
        v = 1; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x00, &v);               // enable
        v = 16; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x210, &v);
        v = (ULONG)i.DmaLogical; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x200, &v);
        v = (ULONG)(i.DmaLogical >> 32); Reg(IOCTL_FC85PCI_WRITE32, bar, 0x204, &v);
        v = cnt; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x208, &v);
        v = 16; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x20C, &v);
        for (t = 0; t < 20 && !changed; t++) {
            Sleep(10);
            if (!DeviceIoControl(h, IOCTL_FC85PCI_READ_DMA, &off, sizeof(off), b, sizeof(b), &n, NULL)) {
                printf("read buffer failed: %lu\n", GetLastError());
                return 5;
            }
            for (ULONG k = 0; k < 4096; k++)
                changed += b[k] != 0xEEEEEEEEu;
        }
        printf("bar %lu: asked for %lu words, %lu words of the buffer changed (%s address)\n", bar, cnt, changed,
               i.DmaLogical >> 32 ? "64-bit" : "32-bit");
        if (changed)
            for (ULONG k = 0; k < 16; k++)
                printf("%s%08lX%s", k % 8 ? " " : "", b[k], k % 8 == 7 ? "\n" : "");
        return changed ? 0 : 1;
    }
    if (!strcmp(argv[1], "time")) {
        LARGE_INTEGER q, a, b;
        ULONG cnt = argc > 3 ? strtoul(argv[3], NULL, 0) : 20, v = 0;
        QueryPerformanceFrequency(&q);
        QueryPerformanceCounter(&a);
        for (ULONG k = 0; k < cnt; k++)
            DeviceIoControl(h, IOCTL_FC85PCI_INFO, NULL, 0, &i, sizeof(i), &n, NULL);
        QueryPerformanceCounter(&b);
        double base = (double)(b.QuadPart - a.QuadPart) * 1e6 / (double)q.QuadPart / cnt;
        QueryPerformanceCounter(&a);
        for (ULONG k = 0; k < cnt; k++)
            Reg(IOCTL_FC85PCI_READ32, bar, k * 4, &v);
        QueryPerformanceCounter(&b);
        printf("bar %lu: %.1f us per read (%.1f us of it is the call itself), last value %08lX\n", bar,
               (double)(b.QuadPart - a.QuadPart) * 1e6 / (double)q.QuadPart / cnt, base, v);
        return 0;
    }
    if (!strcmp(argv[1], "loop") || !strcmp(argv[1], "bench")) {
        // loop:  the FPGA reads n words of the buffer and writes them back inverted 2 MB further on.
        // bench: the FPGA writes blocks of n words over the last 2 MB of the buffer for about m ms.
        static ULONG b[4096];
        BOOL loop = argv[1][0] == 'l';
        ULONG cnt = argc > 3 ? strtoul(argv[3], NULL, 0) : 32, ms = argc > 4 ? strtoul(argv[4], NULL, 0) : 1000;
        ULONG fill = 0x5A, v, off = 0x200000, good = 0, other = 0, t;
        ULONGLONG src = i.DmaLogical, dst = i.DmaLogical + 0x200000, sent = 0;
        LARGE_INTEGER q, a, e;
        if (cnt == 0 || cnt > 1024)
            return 1;
        DeviceIoControl(h, IOCTL_FC85PCI_CLEAR_DMA, &fill, sizeof(fill), NULL, 0, &n, NULL);
        v = 0; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x08, &v);
        v = 0x2117; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x20, &v);
        v = 0x10001; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x04, &v);
        v = 1; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x00, &v);
        if (loop) {
            v = (ULONG)src; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x100, &v);
            v = (ULONG)(src >> 32); Reg(IOCTL_FC85PCI_WRITE32, bar, 0x104, &v);
            v = cnt; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x108, &v);
            v = 16; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x10C, &v);
            for (t = 0, v = 0; t < 50 && (v & 0xC00000FFu) != 0xC0000000u; t++) {
                Sleep(2);
                Reg(IOCTL_FC85PCI_READ32, bar, 0x114, &v);
            }
            printf("FPGA read %lu words: status %08lX\n", cnt, v);
        }
        QueryPerformanceFrequency(&q);
        QueryPerformanceCounter(&a);
        ULONG tag = 16, slot = 0;
        do {
            for (ULONG k = 0; k < (loop ? 1u : 16u); k++) {
                ULONGLONG d = dst + (ULONGLONG)slot * 4096;
                v = (ULONG)d; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x200, &v);
                v = (ULONG)(d >> 32); Reg(IOCTL_FC85PCI_WRITE32, bar, 0x204, &v);
                v = cnt; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x208, &v);
                v = tag; Reg(IOCTL_FC85PCI_WRITE32, bar, 0x20C, &v);
                tag = tag == 31 ? 16 : tag + 1;
                slot = (slot + 1) & 511;
                sent += cnt * 4;
            }
            for (t = 0; t < 200000; t++) {                       // keep the queue short, and notice a stop
                Reg(IOCTL_FC85PCI_READ32, bar, 0x214, &v);
                if (v == 0xFFFFFFFFu || (v & 0xFF) < (loop ? 1u : 32u))
                    break;
            }
            QueryPerformanceCounter(&e);
            if (v == 0xFFFFFFFFu || t == 200000) {
                printf("stopped answering, status %08lX after %llu bytes\n", v, sent);
                return 1;
            }
        } while (!loop && (ULONGLONG)(e.QuadPart - a.QuadPart) * 1000 / (ULONGLONG)q.QuadPart < ms);
        for (t = 0; t < 1000 && (v & 0xC00000FFu) != 0xC0000000u; t++)
            Reg(IOCTL_FC85PCI_READ32, bar, 0x214, &v);
        QueryPerformanceCounter(&e);
        double sec = (double)(e.QuadPart - a.QuadPart) / (double)q.QuadPart;
        Sleep(5);
        DeviceIoControl(h, IOCTL_FC85PCI_READ_DMA, &off, sizeof(off), b, sizeof(b), &n, NULL);
        for (ULONG k = 0; k < cnt; k++) {
            good += b[k] == 0xA5A5A5A5u;
            other += b[k] != 0xA5A5A5A5u && b[k] != 0x5A5A5A5Au;
        }
        printf("status %08lX, %lu words: %lu inverted, %lu other, %lu untouched; word after the end %08lX\n", v, cnt, good,
               other, cnt - good - other, cnt < 1024 ? b[cnt] : 0);
        if (!loop)
            printf("%llu MB in %.2f s: %.0f MB/s\n", sent >> 20, sec, (double)sent / sec / 1e6);
        return 0;
    }
    printf("unknown command\n");
    return 1;
}
