// SPDX-License-Identifier: MIT
// fc85ntsc_test [seconds] [pictures a second]: sends a moving test picture through fc85ntsc.c and tells once a second how it goes.
// It ends with 0 when pictures were sent and none was late or lost. "still" for the second number: one picture only.
#include <windows.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct CsrtChain CsrtChain;
CsrtChain *csrt_chain_new(const char *, const char *, char *, size_t);
void csrt_chain_free(CsrtChain *);
int32_t csrt_chain_set_pixels(CsrtChain *, const void *, size_t, uint32_t, uint32_t, uint32_t, size_t, char *, size_t);
int32_t csrt_chain_submit(CsrtChain *, const float *, size_t, char *, size_t);
int32_t csrt_chain_map_rgba(const CsrtChain *, const uint32_t **, char *, size_t);
void csrt_chain_info(const CsrtChain *, char *, size_t);

static uint32_t pic[240][512];

static uint32_t Rgb(int r, int g, int b)
{
    return (uint32_t)r | (uint32_t)g << 8 | (uint32_t)b << 16 | 0xFF000000u;
}

// 75 % bars, a grey ramp, a frame of one pixel at the edges, and a white box that moves 4 pixels a picture
static void Draw(int t)
{
    for (int y = 0; y < 240; y++)
        for (int x = 0; x < 512; x++) {
            int k = 7 - x / 64;
            uint32_t c = y < 150 ? Rgb(k & 2 ? 191 : 0, k & 4 ? 191 : 0, k & 1 ? 191 : 0)
                         : y < 190 ? Rgb(x / 2, x / 2, x / 2) : Rgb(0, 0, 0);
            int bx = t * 4 % 480;
            if (y >= 196 && y < 228 && x >= bx && x < bx + 32)
                c = Rgb(255, 255, 255);
            if (x == 0 || x == 511 || y == 0 || y == 239)
                c = Rgb(255, 255, 0);
            pic[y][x] = c;
        }
}

int main(int argc, char **argv)
{
    int seconds = argc > 1 ? atoi(argv[1]) : 10;
    BOOL still = argc > 2 && !strcmp(argv[2], "still");
    double rate = argc > 2 && !still ? atof(argv[2]) : 60;
    char err[256] = "", info[512];
    const uint32_t *back;
    LARGE_INTEGER f, t0, t;
    HANDLE timer = CreateWaitableTimerExW(NULL, NULL, CREATE_WAITABLE_TIMER_HIGH_RESOLUTION, TIMER_ALL_ACCESS);
    CsrtChain *c = csrt_chain_new("", "", err, sizeof(err));
    int n = 0, said = 0;
    double call = 0;
    if (!c || !timer) {
        printf("failed: %s\n", err);
        return 1;
    }
    Sleep(300);                                 // it looks for the board
    QueryPerformanceFrequency(&f);
    QueryPerformanceCounter(&t0);
    for (;;) {
        double s, wait;
        LARGE_INTEGER due;
        LONGLONG a, b;
        QueryPerformanceCounter(&t);
        s = (double)(t.QuadPart - t0.QuadPart) / (double)f.QuadPart;
        if (s >= seconds)
            break;
        Draw(still ? 0 : n);
        QueryPerformanceCounter(&t);
        a = t.QuadPart;
        if (csrt_chain_set_pixels(c, pic, sizeof(pic), 0, 512, 240, 2048, err, sizeof(err)) ||
            csrt_chain_submit(c, NULL, 0, err, sizeof(err)) || csrt_chain_map_rgba(c, &back, err, sizeof(err)) ||
            memcmp(back + 2 * 100 * 512, pic[100], 2048)) {
            printf("failed: %s\n", err);
            return 1;
        }
        QueryPerformanceCounter(&t);
        b = t.QuadPart;
        call = max(call, (double)(b - a) * 1000 / (double)f.QuadPart);
        n++;
        if ((int)s != said) {
            said = (int)s;
            csrt_chain_info(c, info, sizeof(info));
            printf("%3d s: %s, longest call %.2f ms\n", said, info, call);
            fflush(stdout);
        }
        wait = n / rate - (double)(b - t0.QuadPart) / (double)f.QuadPart;
        due.QuadPart = -(LONGLONG)(wait * 1e7);
        if (wait > 0 && SetWaitableTimer(timer, &due, 0, NULL, NULL, FALSE))
            WaitForSingleObject(timer, INFINITE);
    }
    csrt_chain_info(c, info, sizeof(info));
    printf("end: %s\n", info);
    csrt_chain_free(c);
    return strstr(info, "\"board\":\"ok\"") && strstr(info, "\"lost\":0,") && strstr(info, "\"late\":0,") ? 0 : 3;
}
