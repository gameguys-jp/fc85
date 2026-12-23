// SPDX-License-Identifier: MIT
// fc85hw_test: fc85hw.c without a board. This file takes the place of fc85pci_unit.c: two pretended units whose clock is off by
// a given number of millionths, a sine wave as sound, pictures 59.92 times a second, and MIDI IN that comes back at MIDI OUT.
// The host side is a pretended sound card that takes 480 samples every 10 ms, like the host in the game.
//   fc85hw_test [seconds] [ppm]     10 s and +120 ppm if left out. Returns 0 when everything is within the limits.
#include <windows.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fc85emu.h"
#include "fc85pci_unit.h"

#define PI 3.14159265358979
#define TONE 997.0

static double t_open, ppm, cut_from = 1e9, cut_to = 1e9;
static LARGE_INTEGER freq;
static double born[2];                          // when the unit was released, in seconds
static BOOL held[2] = {TRUE, TRUE};
static struct { double at; UCHAR b; } wire[2][65536];
static LONG wire_n[2], wire_r[2];

static double Sec(void)
{
    LARGE_INTEGER t;
    QueryPerformanceCounter(&t);
    return (double)t.QuadPart / (double)freq.QuadPart;
}

static double Rate(void)
{
    return 48000 * (1 + ppm * 1e-6);
}

static double Units(void)                       // the board's clock in samples
{
    double t = Sec() - t_open;
    if (t > cut_from)
        t = t < cut_to ? cut_from : t - (cut_to - cut_from);
    return t * Rate();
}

const char *UnitError(void)
{
    return "pretended board";
}

BOOL UnitOpen(void)
{
    t_open = Sec();
    return TRUE;
}

void UnitClose(void)
{
}

BOOL UnitStart(void)
{
    return TRUE;
}

BOOL UnitLink(BOOL on)
{
    return !on;
}

BOOL UnitHold(ULONG u)
{
    for (int k = 0; k < 2; k++)
        if (u >> k & 1)
            held[k] = TRUE;
    return TRUE;
}

BOOL UnitRelease(ULONG u)
{
    for (int k = 0; k < 2; k++)
        if (u >> k & 1) {
            held[k] = FALSE;
            born[k] = Units();
        }
    return TRUE;
}

BOOL UnitDoc(ULONG u, BOOL on)
{
    (void)u;
    (void)on;
    return TRUE;
}

BOOL UnitCart(int unit, const UCHAR *image, ULONG n)
{
    (void)image;
    (void)n;
    Sleep(200);                                 // about what the real one may take
    return held[unit];
}

BOOL UnitPads(int unit, UCHAR a, UCHAR b)
{
    (void)unit;
    (void)a;
    (void)b;
    return TRUE;
}

BOOL UnitSoundCount(ULONG *count)
{
    *count = (ULONG)(LONGLONG)Units() + 0xFFFE0000u;    // passes 2^32 after 2.7 s
    return TRUE;
}

static int bad_reads;

BOOL UnitSound(int unit, ULONG from, ULONG n, SHORT *lr)
{
    ULONG now;
    UnitSoundCount(&now);
    if ((LONG)(now - (from + n)) < 0 || now - from > UNIT_SOUND_TICKS)
        bad_reads++;                            // not made yet, or gone
    for (ULONG k = 0; k < n; k++) {
        double t = (double)(LONG)(from + k + 0x20000u) / 48000;
        lr[k * 2] = (SHORT)lrint(20000 * sin(2 * PI * TONE * t));
        lr[k * 2 + 1] = (SHORT)(unit ? 1000 : -1000);
    }
    return TRUE;
}

int UnitNextFrame(int unit, ULONG last, UNIT_FRAME *f)
{
    double t = Units() - born[unit];
    ULONG n = (ULONG)(t / (48000 / 59.922743));
    if (held[unit] || !n || n == last)
        return 0;
    f->frame = last == 0xFFFFFFFFu || n - last > 3 ? n : last + 1;
    f->whole = f->crc_ok = TRUE;
    for (int k = 0; k < 192 * 256; k++)
        f->rgb[0][k] = (USHORT)(f->frame & 0xFFF);
    return 1;
}

int UnitMidiIn(int unit, const UCHAR *b, int n)
{
    for (int k = 0; k < n; k++) {               // 320 us per byte on the wire, twice (in and out)
        LONG i = wire_n[unit] & 65535;
        double at = Units() + 2 * 15.36;
        if (wire_n[unit] && at < wire[unit][(i - 1) & 65535].at + 15.36)
            at = wire[unit][(i - 1) & 65535].at + 15.36;
        wire[unit][i].at = at;
        wire[unit][i].b = b[k];
        wire_n[unit]++;
    }
    return n;
}

int UnitMidiOut(int unit, ULONG *pos, UNIT_MIDI *out, int cap)
{
    int n = 0;
    (void)pos;
    while (n < cap && wire_r[unit] < wire_n[unit] && wire[unit][wire_r[unit] & 65535].at <= Units()) {
        out[n].tick = (ULONG)(LONGLONG)wire[unit][wire_r[unit] & 65535].at + 0xFFFE0000u;
        out[n++].byte = wire[unit][wire_r[unit]++ & 65535].b;
    }
    return n;
}

// ---------------------------------------------------------------- the pretended host

typedef struct {
    fc85_t *m;
    LONGLONG made;
    int frames, neg;
    double gap;                                 // greatest distance between the middle of three samples and the sine
    SHORT hist[2];
    int nh;
    double jit_lo, jit_hi, jit_sum, jit_was, jit_step;  // MIDI: how late, and the greatest change from one byte to the next
    double sec_lo[64], sec_hi[64];              // the same for each second
    int ns, nr;
    double run_max;
} SEAT;

static int Step(SEAT *s, double seconds)        // one slice of 1 ms, as the host does
{
    static __declspec(thread) SHORT a[48000][2];
    UCHAR b[64];
    uint64_t tu[64];
    double t = Sec(), beat = 0.0208333;         // a MIDI clock every 20.8 ms
    int r, n;
    // clock bytes due in the coming 2 ms are put at their time
    while (s->ns < 4096 && s->ns * beat < s->made / 48000.0 + 0.002 && s->ns * beat < seconds - 0.3) {
        UCHAR f8 = 0xF8;
        double d = s->ns * beat - s->made / 48000.0;
        if (fc85_midi_in(s->m, &f8, 1, d > 0 ? (uint32_t)(d * 1e6 + 0.5) : 0) < 0)
            return -1;
        s->ns++;
    }
    r = fc85_run_us(s->m, 1000);
    if (r < 0)
        s->neg++;
    else
        s->frames += r;
    n = fc85_audio(s->m, a[0], 48000);
    if (Sec() - t > s->run_max)
        s->run_max = Sec() - t;
    for (int k = 0; k < n; k++) {
        // three samples of a sine: s[n-1] + s[n+1] = 2 cos(w) s[n]. A jump or a click breaks it.
        if (s->nh >= 2 && s->made > 48000) {
            double e = fabs(a[k][0] + s->hist[0] - 2 * cos(2 * PI * TONE / 48000) * s->hist[1]);
            if (e > s->gap)
                s->gap = e;
        }
        s->hist[0] = s->hist[1];
        s->hist[1] = a[k][0];
        s->nh++;
    }
    s->made += n;
    n = fc85_midi_out(s->m, b, tu, 64);
    for (int k = 0; k < n; k++, s->nr++)
        if (s->nr >= 48) {                      // after the first second
            double j = tu[k] * 1e-6 - s->nr * beat;
            if (j < s->jit_lo)
                s->jit_lo = j;
            if (j > s->jit_hi)
                s->jit_hi = j;
            s->jit_sum += j;
            if (s->nr > 48 && fabs(j - s->jit_was) > s->jit_step)
                s->jit_step = fabs(j - s->jit_was);
            s->jit_was = j;
            {
                int k1 = (int)(s->nr * beat) & 63;
                if (s->sec_lo[k1] == 0 || j < s->sec_lo[k1])
                    s->sec_lo[k1] = j;
                if (j > s->sec_hi[k1])
                    s->sec_hi[k1] = j;
            }
        }
    return 0;
}

static DWORD WINAPI Reload(void *m)             // changes the cartridge three times
{
    static const UCHAR cart[16] = {2};
    DWORD bad = 0;
    for (int k = 0; k < 3; k++)
        bad |= fc85_load_cart(m, cart, sizeof(cart)) < 0 || fc85_time_us(m) != 0 || fc85_frame(m) != 0 || fc85_run_us(m, 50000) < 0;
    return bad;
}

int main(int argc, char **argv)
{
    static SEAT s[2];
    static uint32_t px[320 * 240];
    double seconds = argc > 1 ? atof(argv[1]) : 10, t0, held_low = 1e9;
    LONGLONG taken = 0;
    int short_n = 0, bad = 0;
    UCHAR cart[16] = {1};
    QueryPerformanceFrequency(&freq);
    timeBeginPeriod(1);
    ppm = argc > 2 ? atof(argv[2]) : 120;
    for (int u = 0; u < 2; u++) {
        s[u].m = fc85_new(NULL, 0, NULL, 0, 0);
        s[u].jit_lo = 1;
        s[u].jit_hi = -1;
        if (!s[u].m || fc85_load_cart(s[u].m, cart, sizeof(cart)) < 0) {
            printf("%s\n", fc85_last_error());
            return 1;
        }
    }
    if (fc85_new(NULL, 0, NULL, 0, 0)) {
        printf("a third machine was made\n");
        bad++;
    }
    // The card: 480 samples every 10 ms by the PC's clock. The host keeps 480 + 192 samples (4 ms spare) in hand.
    t0 = Sec();
    while (taken < seconds * 48000) {
        LONGLONG due = (LONGLONG)((Sec() - t0) * 100) * 480;
        while (taken < due) {
            if (taken > 48000 && s[0].made - taken < 480)
                short_n++;
            if (taken > 48000 && s[0].made - taken < held_low)
                held_low = (double)(s[0].made - taken);
            taken += 480;
        }
        if (s[0].made - taken < 480 + 192) {
            for (int u = 0; u < 2; u++)
                if (Step(&s[u], seconds) < 0) {
                    printf("%s\n", fc85_last_error());
                    return 1;
                }
        } else {
            Sleep(1);
        }
    }
    for (int u = 0; u < 2; u++) {
        char *c = fc85_call(s[u].m, "{\"method\":\"fpga\"}");
        double want = s[u].made / 48000.0 * 59.922743;
        printf("unit %d: %lld samples, frames %d (expected %.1f), largest click %.1f of 32767, clock bytes %d of %d, "
               "their time %.2f to %.2f ms late (mean %.2f, from one to the next up to %.2f), longest slice %.1f ms\n  %s\n", u + 1, s[u].made, s[u].frames, want,
               s[u].gap, s[u].nr, s[u].ns, s[u].jit_lo * 1000, s[u].jit_hi * 1000, s[u].jit_sum / (s[u].nr - 48) * 1000, s[u].jit_step * 1000,
               s[u].run_max * 1000, c);
        fc85_free_string(c);
        printf("  late, by the second (ms):");
        for (int k = 1; k < 64 && s[u].sec_hi[k] > 0; k++) {
            printf(" %.1f-%.1f", s[u].sec_lo[k] * 1000, s[u].sec_hi[k] * 1000);
            bad += s[u].sec_hi[k] - s[u].sec_lo[k] > 0.0035;    // the rhythm; the slow drift of the first ten seconds is allowed
        }
        printf("\n");
        bad += fabs(s[u].frames - want) > 2.5 || s[u].gap > 40 || s[u].nr != s[u].ns || s[u].jit_hi - s[u].jit_lo > 0.008 || s[u].jit_step > 0.0025 || s[u].neg;
        if (fc85_screen(s[u].m, FC85_AREA_VIEW, px, 320 * 240) != 320 * 240 || px[0] || !px[24 * 320 + 42])
            bad++, printf("  the picture is wrong\n");
    }
    printf("card: %d times too little, least in hand %.0f samples; reads outside the ring %d\n", short_n, held_low, bad_reads);
    bad += short_n > 0 || bad_reads;
    // Unit 1 gets another cartridge while unit 2 plays: unit 2 must not notice
    {
        HANDLE th = CreateThread(NULL, 0, Reload, s[0].m, 0, NULL);
        DWORD rc = 1;
        double t = Sec(), worst = 0;
        int neg = 0, n = 0;
        s[1].gap = 0;
        while (WaitForSingleObject(th, 0) == WAIT_TIMEOUT) {
            static SHORT a[48000][2];
            double t1 = Sec();
            neg += fc85_run_us(s[1].m, 1000) < 0;
            if (Sec() - t1 > worst)
                worst = Sec() - t1;
            for (int k = 0, c = fc85_audio(s[1].m, a[0], 48000); k < c; k++, n++) {
                double e = fabs(a[k][0] + s[1].hist[0] - 2 * cos(2 * PI * TONE / 48000) * s[1].hist[1]);
                if (e > s[1].gap)
                    s[1].gap = e;
                s[1].hist[0] = s[1].hist[1];
                s[1].hist[1] = a[k][0];
            }
        }
        GetExitCodeThread(th, &rc);
        CloseHandle(th);
        t = Sec() - t;
        {
            static SHORT rest[48000][2];
            fc85_audio(s[0].m, rest[0], 48000);     // what Reload left
        }
        printf("cartridge of unit 1 changed three times in %.2f s: unit 2 made %.2f s of sound, longest slice %.1f ms, "
               "largest click %.1f\n", t, n / 48000.0, worst * 1000, s[1].gap);
        bad += rc || neg || s[1].gap > 40 || worst > 0.008 || fabs(n / 48000.0 - t) > 0.03;
    }
    // The board goes away for a second: time must go on, with an error, and come back
    {
        double t = Sec();
        LONGLONG n = 0;
        int neg = 0, k;
        cut_from = Sec() - t_open;
        cut_to = cut_from + 1;
        for (k = 0; k < 2000; k++) {
            static SHORT a[48000][2];
            neg += fc85_run_us(s[0].m, 1000) < 0;
            n += fc85_audio(s[0].m, a[0], 48000);
        }
        t = Sec() - t;
        printf("board away for 1 s: 2000 slices of 1 ms took %.2f s, %lld samples, %d slices with an error\n", t, n, neg);
        bad += fabs(t - 2) > 0.1 || n != 96000 || neg < 800 || neg > 1050;
    }
    fc85_free(s[0].m);
    fc85_free(s[1].m);
    printf(bad ? "WRONG\n" : "OK\n");
    return bad != 0;
}
