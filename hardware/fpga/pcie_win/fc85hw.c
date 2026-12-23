// SPDX-License-Identifier: MIT
// fc85hw: the C interface of the emulator (emulator/crates/capi/include/fc85emu.h) with the two units on the FPGA behind it
// (design fc85_twin_pcie_138k, through fc85pci_unit.c). Built as fc85emu.dll, so a host made for the emulator can load it
// instead. A machine made with fc85_new is one unit; there are two.
//
// The FPGA runs in real time and does not wait for the host. The host's time (d: samples of 48 kHz handed out since power on)
// follows the FPGA's sound samples (h) a few milliseconds behind:
//   - fc85_run_us and fc85_run_frames wait until the FPGA has made that much.
//   - The clocks of the FPGA and of the sound card differ a little. The sound is resampled by up to 0.2 % so that the
//     distance stays small and the host never waits for long.
//   - fc85_midi_in is sent when the FPGA reaches that time plus a fixed distance, so a host that asks in bursts does not
//     bend the rhythm.
// If the board stops answering, time goes on with silence and the last picture, and the run functions return -1.
// Not possible on the FPGA (an error is returned): fc85_call (bends), states, reading and writing memory, Audio IN. The Boot ROM and
// the character ROM are the ones in the FPGA image; the images given to fc85_new are not used.
#include <windows.h>
#include <math.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "fc85emu.h"
#include "fc85pci_unit.h"

#define RATE 48000.0
#define TAPS 16
#define PHASES 256
#define IN_LEN 16384u                           // power of two
#define OUT_LEN 48000u
#define SPARE 96.0                              // samples that should be left when a run ends (2 ms)
#define START 480.0                             // distance at the start (10 ms)
#define TOO_FAR 4800.0                          // farther behind than this: jump
#define MAX_BEND 0.002
#define GONE 0.05                               // seconds without a new sample: the board does not answer
#define FRAME_SAMPLES 801u
#define PICS 6
#define MIDI_LEN 4096u

typedef struct {
    double at;
    UCHAR b;
} NOTE;

struct Fc85 {
    int unit;
    uint32_t flags;
    CRITICAL_SECTION cs;                        // pictures, MIDI queues, h and d as the service thread sees them
    // time
    ULONGLONG d;
    double want, h, r;
    double low;                                 // least distance left after a run
    double ahead;                               // about the greatest before one, moving slowly: when MIDI IN is sent
    ULONGLONG low_at;
    ULONGLONG frames, frame_d;
    // sound
    SHORT in[IN_LEN][2];
    ULONGLONG in_to;
    SHORT out[OUT_LEN][2];
    ULONG out_r, out_n;
    // pictures: pend[0..npend) wait, oldest first; cur is shown
    UNIT_FRAME *pic[PICS];
    double pic_at[PICS];
    int pend[PICS], npend, cur;
    ULONG last;
    // MIDI
    NOTE mi[MIDI_LEN], mo[MIDI_LEN];
    ULONG mi_r, mi_n, mo_r, mo_n, mo_pos;
    // counters
    ULONG waits, skips;
    ULONGLONG waited;
    BOOL live;                                  // the service thread may look at it
};

static __declspec(thread) char err[256];
static __declspec(thread) HANDLE timer;
static SRWLOCK made = SRWLOCK_INIT;             // which units are taken; loading a cartridge
static struct Fc85 *vm[2];
static HANDLE service;
static volatile LONG stop_service;
static float taps[PHASES + 1][TAPS];

static int Err(const char *f, ...)
{
    va_list a;
    va_start(a, f);
    vsnprintf(err, sizeof(err), f, a);
    va_end(a);
    return -1;
}

static double Seconds(void)
{
    static LARGE_INTEGER q;
    LARGE_INTEGER t;
    if (!q.QuadPart)
        QueryPerformanceFrequency(&q);
    QueryPerformanceCounter(&t);
    return (double)t.QuadPart / (double)q.QuadPart;
}

static void WaitUs(double us)
{
    LARGE_INTEGER t;
    if (!timer)
        timer = CreateWaitableTimerExW(NULL, NULL, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    t.QuadPart = -(LONGLONG)(us * 10);
    if (timer && SetWaitableTimer(timer, &t, 0, NULL, NULL, FALSE))
        WaitForSingleObject(timer, INFINITE);
    else
        Sleep(1);
}

// ---------------------------------------------------------------- the FPGA's clock: sound samples, as 64 bits

static SRWLOCK clk = SRWLOCK_INIT;
static ULONGLONG count, skew;                   // count - skew: the FPGA's own number (32 bits)
static double moved;                            // when the count last changed
static BOOL dead;

static ULONGLONG Now(BOOL *is_dead)
{
    ULONG c;
    ULONGLONG n;
    double t = Seconds();
    BOOL ok = UnitSoundCount(&c);
    AcquireSRWLockExclusive(&clk);
    if (ok) {
        LONG step = (LONG)(c - (ULONG)(count - skew));
        if (dead ? step != 0 && moved > 0 : step > 0) {
            if (dead)
                skew = count - c;               // it is back: go on from the time we made up
            else
                count += (ULONG)step;
            dead = FALSE;
            moved = t;
        }
    }
    if (t - moved > GONE) {
        if (!dead)
            dead = TRUE;
        count += (ULONGLONG)((t - moved) * RATE);
        moved += (double)(ULONGLONG)((t - moved) * RATE) / RATE;
        skew = count - (ok ? c : 0);
    }
    n = count;
    *is_dead = dead;
    ReleaseSRWLockExclusive(&clk);
    return n;
}

// While the board is dead every look at the clock advances it; the look above only does so after GONE without a step.
static ULONGLONG DeadNow(BOOL *is_dead)
{
    ULONGLONG n = Now(is_dead);
    if (*is_dead) {
        double t = Seconds();
        AcquireSRWLockExclusive(&clk);
        if (dead && t > moved) {
            ULONGLONG k = (ULONGLONG)((t - moved) * RATE);
            count += k;
            skew += k;
            moved += (double)k / RATE;
        }
        n = count;
        ReleaseSRWLockExclusive(&clk);
    }
    return n;
}

static ULONG Own(ULONGLONG n)                   // the FPGA's number of a sample
{
    ULONG v;
    AcquireSRWLockShared(&clk);
    v = (ULONG)(n - skew);
    ReleaseSRWLockShared(&clk);
    return v;
}

// ---------------------------------------------------------------- resampling (windowed sinc, 16 taps)

static double Bessel(double x)
{
    double s = 1, t = 1;
    for (int k = 1; k < 30; k++) {
        t *= (x / 2 / k) * (x / 2 / k);
        s += t;
    }
    return s;
}

static void MakeTaps(void)
{
    for (int p = 0; p <= PHASES; p++) {
        double sum = 0, v[TAPS];
        for (int k = 0; k < TAPS; k++) {
            double x = k - (TAPS / 2 - 1) - (double)p / PHASES, w = x / (TAPS / 2);
            w = fabs(w) >= 1 ? 0 : Bessel(8 * sqrt(1 - w * w)) / Bessel(8);
            v[k] = (fabs(x) < 1e-9 ? 1 : sin(3.14159265358979 * x) / (3.14159265358979 * x)) * w;
            sum += v[k];
        }
        for (int k = 0; k < TAPS; k++)
            taps[p][k] = (float)(v[k] / sum);
    }
}

static BOOL Produce(struct Fc85 *m, ULONG k, BOOL silent)
{
    ULONGLONG first = (ULONGLONG)m->h - (TAPS / 2 - 1), end = (ULONGLONG)(m->h + m->r * (k - 1)) + TAPS / 2 + 1;
    BOOL ok = TRUE;
    if (m->in_to < first || m->in_to > end + IN_LEN)
        m->in_to = first;
    while (m->in_to < end) {
        ULONG at = (ULONG)m->in_to & (IN_LEN - 1), n = (ULONG)(end - m->in_to);
        if (n > IN_LEN - at)
            n = IN_LEN - at;
        if (silent || !UnitSound(m->unit, Own(m->in_to), n, m->in[at])) {
            memset(m->in[at], 0, n * sizeof(m->in[0]));
            ok = silent;
        }
        m->in_to += n;
    }
    for (ULONG i = 0; i < k; i++) {
        double p = m->h + m->r * i, base = floor(p), f = (p - base) * PHASES;
        int ph = (int)f;
        float g = (float)(f - ph), l = 0, r = 0;
        ULONG at = (ULONG)(ULONGLONG)base - (TAPS / 2 - 1), w = (m->out_r + m->out_n) % OUT_LEN;
        for (int t = 0; t < TAPS; t++) {
            float c = taps[ph][t] + (taps[ph + 1][t] - taps[ph][t]) * g;
            const SHORT *s = m->in[(at + t) & (IN_LEN - 1)];
            l += c * s[0];
            r += c * s[1];
        }
        m->out[w][0] = (SHORT)(l > 32767 ? 32767 : l < -32768 ? -32768 : lrintf(l));
        m->out[w][1] = (SHORT)(r > 32767 ? 32767 : r < -32768 ? -32768 : lrintf(r));
        if (m->out_n < OUT_LEN)
            m->out_n++;
        else
            m->out_r = (m->out_r + 1) % OUT_LEN;
    }
    EnterCriticalSection(&m->cs);
    m->h += m->r * k;
    m->d += k;
    LeaveCriticalSection(&m->cs);
    return ok;
}

// ---------------------------------------------------------------- the service thread: pictures and MIDI

static void Pictures(struct Fc85 *m, ULONGLONG now)
{
    int s, busy, k;
    EnterCriticalSection(&m->cs);
    for (s = 0; s < PICS; s++) {
        busy = s == m->cur;
        for (k = 0; k < m->npend; k++)
            busy |= m->pend[k] == s;
        if (!busy)
            break;
    }
    LeaveCriticalSection(&m->cs);
    if (s == PICS || UnitNextFrame(m->unit, m->last, m->pic[s]) != 1)
        return;
    m->last = m->pic[s]->frame;
    EnterCriticalSection(&m->cs);
    if (m->npend == PICS - 2) {                 // nobody runs the machine: keep the newest
        memmove(m->pend, m->pend + 1, (PICS - 1) * sizeof(int));
        m->npend--;
    }
    m->pend[m->npend++] = s;
    m->pic_at[s] = (double)now;
    LeaveCriticalSection(&m->cs);
}

static void Midi(struct Fc85 *m, ULONGLONG now)
{
    UCHAR b[64];
    UNIT_MIDI got[64];
    int n = 0, k;
    EnterCriticalSection(&m->cs);
    while (n < 64 && (ULONG)n < m->mi_n && m->mi[(m->mi_r + n) % MIDI_LEN].at <= (double)now) {
        b[n] = m->mi[(m->mi_r + n) % MIDI_LEN].b;
        n++;
    }
    LeaveCriticalSection(&m->cs);
    if (n && (k = UnitMidiIn(m->unit, b, n)) > 0) {
        EnterCriticalSection(&m->cs);
        m->mi_r = (m->mi_r + k) % MIDI_LEN;
        m->mi_n -= k;
        LeaveCriticalSection(&m->cs);
    }
    while ((n = UnitMidiOut(m->unit, &m->mo_pos, got, 64)) > 0) {
        ULONG own = Own(now);
        EnterCriticalSection(&m->cs);
        for (k = 0; k < n && m->mo_n < MIDI_LEN; k++) {
            NOTE *o = &m->mo[(m->mo_r + m->mo_n++) % MIDI_LEN];
            o->at = (double)now + (LONG)(got[k].tick - own);
            o->b = got[k].byte;
        }
        LeaveCriticalSection(&m->cs);
        if (n < 64)
            break;
    }
}

static DWORD WINAPI Service(void *unused)
{
    (void)unused;
    SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL);
    while (!stop_service) {
        BOOL is_dead;
        ULONGLONG now = DeadNow(&is_dead);
        for (int u = 0; u < 2 && !is_dead; u++) {
            AcquireSRWLockShared(&made);
            if (vm[u] && vm[u]->live) {
                Midi(vm[u], now);
                Pictures(vm[u], now);
            }
            ReleaseSRWLockShared(&made);
        }
        WaitUs(700);
    }
    return 0;
}

// ---------------------------------------------------------------- running

// Until d reaches `to`, or (one) until the next picture. Returns the pictures finished, -1 when the board is dead.
static int Advance(struct Fc85 *m, ULONGLONG to, BOOL one)
{
    int done = 0;
    BOOL is_dead = FALSE, was_dead = FALSE, begun = FALSE;
    double left = 0, t0 = 0, waited = 0;
    while (one ? !done : m->d < to) {
        ULONGLONG now = DeadNow(&is_dead), k;
        double fat = -1;
        was_dead |= is_dead;
        left = (double)now - (TAPS / 2 + 1) - m->h;
        if (!begun) {
            begun = TRUE;
            if (left > TOO_FAR || left < -TOO_FAR) {
                EnterCriticalSection(&m->cs);
                m->h = (double)now - (TAPS / 2 + 1) - START;
                left = START;
                m->skips++;
                m->low = 1e9;
                while (m->npend > 1 && m->pic_at[m->pend[1]] <= m->h) {
                    memmove(m->pend, m->pend + 1, (PICS - 1) * sizeof(int));
                    m->npend--;
                }
                LeaveCriticalSection(&m->cs);
            }
            EnterCriticalSection(&m->cs);
            m->ahead += left > m->ahead ? (left - m->ahead) * 0.1 : -0.02;
            LeaveCriticalSection(&m->cs);
        }
        EnterCriticalSection(&m->cs);
        if (m->npend) {
            int s = m->pend[0];
            fat = m->pic_at[s];
            if (fat <= m->h) {
                memmove(m->pend, m->pend + 1, (PICS - 1) * sizeof(int));
                m->npend--;
                m->cur = s;
                m->frames++;
                m->frame_d = m->d;
                done++;
                LeaveCriticalSection(&m->cs);
                continue;
            }
        }
        LeaveCriticalSection(&m->cs);
        if (fat < 0 && m->d - m->frame_d >= 2 * FRAME_SAMPLES + FRAME_SAMPLES / 2) {
            m->frames++;                        // the unit shows nothing (held, or its display is off): time goes on
            m->frame_d += FRAME_SAMPLES;
            done++;
            continue;
        }
        k = one ? FRAME_SAMPLES : to - m->d;
        if (fat >= 0) {
            ULONGLONG f = (ULONGLONG)ceil((fat - m->h) / m->r);
            if (f < 1)
                f = 1;
            if (k > f)
                k = f;
        } else if (one && k > 48) {
            k = 48;                             // a picture may turn up any moment
        }
        if (left < m->r) {
            double w = ((double)(k < 48 ? k : 48) - left) / RATE * 1e6;
            if (!t0)
                t0 = Seconds();
            WaitUs(w < 100 ? 100 : w);
            continue;
        }
        if ((double)k > left / m->r)
            k = (ULONGLONG)(left / m->r);
        if (k > 1024)
            k = 1024;
        if (t0) {
            waited += (Seconds() - t0) * RATE;
            t0 = 0;
        }
        Produce(m, (ULONG)k, is_dead);
        left -= (double)k * m->r;
    }
    // The distance: less than SPARE left (or a wait) stretches the sound, more shortens it. One look a second.
    if (waited > 0) {
        m->waits++;
        m->waited += (ULONGLONG)waited;
        left = -waited;
    }
    if (left < m->low)
        m->low = left;
    if (m->d - m->low_at >= 48000 || m->d < m->low_at) {
        double e = (m->low - SPARE) / (4 * RATE);
        if (m->low < 1e8)
            m->r = 1 + (e > MAX_BEND ? MAX_BEND : e < -MAX_BEND ? -MAX_BEND : e);
        m->low = 1e9;
        m->low_at = m->d;
    }
    if (was_dead)
        return Err("the FPGA board does not answer (PCI Express link lost?)");
    return done;
}

// ---------------------------------------------------------------- the interface

static BOOL Check(const struct Fc85 *m)
{
    if (!m)
        Err("the machine is NULL");
    return m != NULL;
}

uint32_t fc85_abi_version(void)
{
    return FC85_ABI_VERSION;
}

const char *fc85_version(void)
{
    static char v[32];
    if (!v[0])
        sprintf_s(v, sizeof(v), "FPGA");
    return v;
}

uint32_t fc85_audio_rate(void)
{
    return 48000;
}

double fc85_frame_rate(void)
{
    return 21477270.0 / 4 / (342 * 262.0);      // 2CLK, dots and lines (docs/spec/hardware.md)
}

static BOOL Area(int32_t area, int *x, int *y, int *w, int *h)
{
    static const int t[3][4] = {{0, 0, 256, 192}, {42, 24, 320, 240}, {64, 43, 342, 262}};
    if (area < 0 || area > 2)
        return Err("area is 0, 1 or 2"), FALSE;
    *x = t[area][0];
    *y = t[area][1];
    *w = t[area][2];
    *h = t[area][3];
    return TRUE;
}

uint32_t fc85_screen_width(int32_t area)
{
    int x, y, w, h;
    return Area(area, &x, &y, &w, &h) ? (uint32_t)w : 0;
}

uint32_t fc85_screen_height(int32_t area)
{
    int x, y, w, h;
    return Area(area, &x, &y, &w, &h) ? (uint32_t)h : 0;
}

const char *fc85_last_error(void)
{
    return err;
}

static void Delete(struct Fc85 *m)
{
    for (int k = 0; k < PICS; k++)
        free(m->pic[k]);
    DeleteCriticalSection(&m->cs);
    free(m);
}

// From here on the machine's time is 0 and what the unit did before is forgotten.
static void Begin(struct Fc85 *m)
{
    BOOL is_dead;
    ULONGLONG now = DeadNow(&is_dead);
    EnterCriticalSection(&m->cs);
    m->d = 0;
    m->want = 0;
    m->h = (double)now - (TAPS / 2 + 1) - START;
    m->r = 1;
    m->low = 1e9;
    m->low_at = 0;
    m->ahead = START + SPARE;
    m->frames = m->frame_d = 0;
    m->in_to = 0;
    m->out_n = m->mi_n = m->mo_n = 0;
    m->npend = 0;
    m->last = 0xFFFFFFFFu;
    m->mo_pos = Own(now) / 4;
    memset(m->pic[m->cur]->rgb, 0, sizeof(m->pic[m->cur]->rgb));
    LeaveCriticalSection(&m->cs);
}

// Power off, cartridge (n = 0: none), power on. Another unit goes on meanwhile.
static int Power(struct Fc85 *m, const uint8_t *cart, size_t n, BOOL change)
{
    ULONG u = 1ul << m->unit;
    int rc = 0;
    AcquireSRWLockExclusive(&made);
    m->live = FALSE;
    ReleaseSRWLockExclusive(&made);
    static SRWLOCK loading = SRWLOCK_INIT;      // one cartridge at a time: the FPGA has one line register
    AcquireSRWLockExclusive(&loading);
    if (!UnitHold(u) || (Sleep(2), FALSE) || (change && !UnitCart(m->unit, cart, (ULONG)n)) ||
        (change && !UnitDoc(u, !(m->flags & FC85_NO_DOC))) || !UnitRelease(u))
        rc = Err("%s", UnitError());
    ReleaseSRWLockExclusive(&loading);
    Begin(m);
    AcquireSRWLockExclusive(&made);
    m->live = TRUE;
    ReleaseSRWLockExclusive(&made);
    return rc;
}

fc85_t *fc85_new(const uint8_t *boot, size_t boot_len, const uint8_t *chars, size_t chars_len, uint32_t flags)
{
    struct Fc85 *m;
    int u;
    (void)boot;
    (void)boot_len;
    (void)chars;
    (void)chars_len;
    AcquireSRWLockExclusive(&made);
    u = !vm[0] ? 0 : !vm[1] ? 1 : 2;
    if (u == 2) {
        ReleaseSRWLockExclusive(&made);
        Err("both units of the FPGA are in use");
        return NULL;
    }
    if (!vm[0] && !vm[1]) {
        MakeTaps();
        // The host carries the MIDI between the machines, so the cable inside the FPGA is taken out
        if (!UnitOpen() || !UnitStart() || !UnitLink(FALSE)) {
            Err("%s", UnitError());
            UnitClose();
            ReleaseSRWLockExclusive(&made);
            return NULL;
        }
        moved = Seconds();
        dead = FALSE;
        count = skew = 0;
        stop_service = 0;
        service = CreateThread(NULL, 0, Service, NULL, 0, NULL);
    }
    m = calloc(1, sizeof(*m));
    if (m) {
        InitializeCriticalSection(&m->cs);
        m->unit = u;
        m->flags = flags;
        m->r = 1;
        for (int k = 0; k < PICS; k++)
            if ((m->pic[k] = calloc(1, sizeof(UNIT_FRAME))) == NULL) {
                Delete(m);
                m = NULL;
                break;
            }
    }
    vm[u] = m;
    ReleaseSRWLockExclusive(&made);
    if (!m) {
        Err("no memory");
        return NULL;
    }
    if (Power(m, NULL, 0, TRUE) < 0) {
        char keep[sizeof(err)];
        memcpy(keep, err, sizeof(keep));
        fc85_free(m);
        memcpy(err, keep, sizeof(keep));
        return NULL;
    }
    return m;
}

void fc85_free(fc85_t *m)
{
    BOOL last;
    if (!m)
        return;
    AcquireSRWLockExclusive(&made);
    UnitHold(1ul << m->unit);
    UnitPads(m->unit, 0, 0);
    vm[m->unit] = NULL;
    last = !vm[0] && !vm[1];
    ReleaseSRWLockExclusive(&made);
    if (last) {
        stop_service = 1;
        if (service) {
            WaitForSingleObject(service, INFINITE);
            CloseHandle(service);
            service = NULL;
        }
        UnitClose();
    }
    Delete(m);
}

int32_t fc85_load_cart(fc85_t *m, const uint8_t *cart, size_t len)
{
    if (!Check(m))
        return -1;
    if (len > UNIT_CART_BYTES || (len && !cart))
        return Err("a cartridge is at most 1 MB");
    return Power(m, cart, len, TRUE);
}

int32_t fc85_reset(fc85_t *m)
{
    return Check(m) ? Power(m, NULL, 0, FALSE) : -1;
}

int32_t fc85_set_input(fc85_t *m, uint16_t port_a, uint16_t port_b)
{
    if (!Check(m))
        return -1;
    if (!UnitPads(m->unit, (UCHAR)port_a, (UCHAR)port_b))
        return Err("%s", UnitError());
    return 0;
}

int32_t fc85_run_frames(fc85_t *m, uint32_t n)
{
    int rc = 0;
    if (!Check(m))
        return -1;
    for (uint32_t k = 0; k < n && rc >= 0; k++)
        rc = Advance(m, 0, TRUE);
    m->want = (double)m->d;
    return rc < 0 ? -1 : 0;
}

int32_t fc85_run_us(fc85_t *m, uint32_t us)
{
    if (!Check(m))
        return -1;
    m->want += us * (RATE / 1e6);
    return Advance(m, (ULONGLONG)m->want, FALSE);
}

uint64_t fc85_frame(fc85_t *m)
{
    return Check(m) ? m->frames : 0;
}

uint64_t fc85_time_us(fc85_t *m)
{
    return Check(m) ? (uint64_t)((double)m->d * (1e6 / RATE) + 0.5) : 0;
}

int32_t fc85_midi_in(fc85_t *m, const uint8_t *data, size_t len, uint32_t delay_us)
{
    double at;
    if (!Check(m))
        return -1;
    if (len && !data)
        return Err("data is NULL");
    EnterCriticalSection(&m->cs);
    at = m->h + delay_us * (RATE / 1e6) * m->r + m->ahead + TAPS / 2 + 48;
    if (m->mi_n) {
        double was = m->mi[(m->mi_r + m->mi_n - 1) % MIDI_LEN].at;
        if (at < was)
            at = was;                           // the wire keeps the order
    }
    if (len > MIDI_LEN - m->mi_n) {
        LeaveCriticalSection(&m->cs);
        return Err("too many bytes are waiting for MIDI IN");
    }
    for (size_t k = 0; k < len; k++) {
        NOTE *o = &m->mi[(m->mi_r + m->mi_n++) % MIDI_LEN];
        o->at = at;
        o->b = data[k];
    }
    LeaveCriticalSection(&m->cs);
    return 0;
}

int32_t fc85_midi_out(fc85_t *m, uint8_t *out, uint64_t *time_us, size_t cap)
{
    int n = 0;
    if (!Check(m))
        return -1;
    if (cap && !out)
        return Err("out is NULL");
    EnterCriticalSection(&m->cs);
    while ((size_t)n < cap && m->mo_n && m->mo[m->mo_r].at <= m->h) {
        double t = (double)m->d - (m->h - m->mo[m->mo_r].at) / m->r;
        out[n] = m->mo[m->mo_r].b;
        if (time_us)
            time_us[n] = t > 0 ? (uint64_t)(t * (1e6 / RATE)) : 0;
        n++;
        m->mo_r = (m->mo_r + 1) % MIDI_LEN;
        m->mo_n--;
    }
    LeaveCriticalSection(&m->cs);
    return n;
}

int32_t fc85_screen(fc85_t *m, int32_t area, uint32_t *out, size_t out_len)
{
    int x0, y0, w, h;
    if (!Check(m) || !Area(area, &x0, &y0, &w, &h))
        return -1;
    if (!out || out_len < (size_t)w * h)
        return Err("the picture needs %d pixels", w * h);
    memset(out, 0, (size_t)w * h * 4);          // outside the display: black
    for (int y = 0; y < 192; y++)
        for (int x = 0; x < 256; x++) {
            uint32_t v = m->pic[m->cur]->rgb[y][x];
            out[(y + y0) * w + x + x0] = (v >> 8 & 15) * 0x110000 | (v >> 4 & 15) * 0x1100 | (v & 15) * 0x11;
        }
    return w * h;
}

int32_t fc85_screen_rgba(fc85_t *m, int32_t area, uint8_t *out, size_t out_len)
{
    int32_t n = fc85_screen(m, area, (uint32_t *)out, out_len / 4);
    for (int32_t k = 0; k < n; k++) {
        uint32_t v = ((uint32_t *)out)[k];
        ((uint32_t *)out)[k] = 0xFF000000u | (v & 0xFF) << 16 | (v & 0xFF00) | (v >> 16 & 0xFF);
    }
    return n < 0 ? n : n * 4;
}

int32_t fc85_audio(fc85_t *m, int16_t *out, size_t max_frames)
{
    int n = 0;
    if (!Check(m))
        return -1;
    if (max_frames && !out)
        return Err("out is NULL");
    for (; (size_t)n < max_frames && m->out_n; n++) {
        out[n * 2] = m->out[m->out_r][0];
        out[n * 2 + 1] = m->out[m->out_r][1];
        m->out_r = (m->out_r + 1) % OUT_LEN;
        m->out_n--;
    }
    return n;
}

static int No(const char *what)
{
    return Err("%s: not possible on the FPGA", what);
}

int32_t fc85_audio_in(fc85_t *m, const int16_t *lr, size_t frames)
{
    (void)m;
    (void)lr;
    (void)frames;
    return No("Audio IN");
}

uint8_t *fc85_save_state(fc85_t *m, size_t *len)
{
    (void)m;
    (void)len;
    No("saving the state");
    return NULL;
}

int32_t fc85_load_state(fc85_t *m, const uint8_t *data, size_t len)
{
    (void)m;
    (void)data;
    (void)len;
    return No("loading a state");
}

int32_t fc85_peek(fc85_t *m, int32_t space, uint32_t addr, uint8_t *out, size_t len)
{
    (void)m;
    (void)space;
    (void)addr;
    (void)out;
    (void)len;
    return No("reading memory");
}

int32_t fc85_poke(fc85_t *m, int32_t space, uint32_t addr, const uint8_t *data, size_t len)
{
    (void)m;
    (void)space;
    (void)addr;
    (void)data;
    (void)len;
    return No("writing memory");
}

// One request is known: {"method":"fpga"} answers with the counters of this file.
char *fc85_call(fc85_t *m, const char *request)
{
    char *s = malloc(320);
    if (!s)
        return NULL;
    if (m && request && strstr(request, "\"fpga\""))
        sprintf_s(s, 320, "{\"jsonrpc\":\"2.0\",\"id\":1,\"result\":{\"unit\":%d,\"ratio\":%.6f,\"distance_ms\":%.2f,\"waits\":%lu,"
                  "\"waited_ms\":%.1f,\"skips\":%lu,\"frames\":%llu}}", m->unit + 1, m->r,
                  m->ahead * 1000 / RATE, m->waits, (double)m->waited * 1000 / RATE,
                  m->skips, m->frames);
    else
        strcpy_s(s, 320, "{\"jsonrpc\":\"2.0\",\"id\":1,\"error\":{\"code\":-32000,\"message\":\"not possible on the FPGA\"}}");
    return s;
}

void fc85_free_string(char *s)
{
    free(s);
}

void fc85_free_bytes(uint8_t *p, size_t len)
{
    (void)len;
    free(p);
}

uint8_t *fc85_alloc(size_t n)
{
    return malloc(n ? n : 1);
}

void fc85_dealloc(uint8_t *p, size_t n)
{
    (void)n;
    free(p);
}
