/* main.c：SAMPLE 11。DSP（TMS32010）が波形の 1 周期を作り続け、DOC（ES5503）がそれを鳴らす（DR-135）。
 *
 * DSP（wave.dsp）は標本ごとに位相 0〜255 の値を作り、出力 FIFO（Data Fabric の port 4）へ書く。Fabric の
 * チャネル 1 が、音声クロックの拍ごとに 1 語ずつ、DOC の波形 RAM の頁 $10（256 byte）へ輪のように運ぶ。
 * DOC のオシレータ 6 つがその頁を、それぞれの音程で読む。DSP の掃引の値 p を 68000 が毎フレーム送るので、
 * 鳴っている波形そのものが、フィルタの遮断・パルスの幅・折り返しの深さに合わせて動く（ライブのウェーブテーブル）。
 * 頁は 1 秒に約 61 回書き替わる（15.625 kHz ÷ 256）。
 *
 * DOC の子基板がなければ、チャネル 1 は DSP の出力を Staging RAM の輪へ、チャネル 0 はそこから本体 DAC の FIFO
 * （port 2）へ運ぶ。音程は音声クロック（FABRIC_AUDIO_N）で決める（1 周期が 256 標本なので f＝8 MHz÷N÷256）。
 *
 * 画面：上に作り方・p・掃引、下半分に頁の波形（1 フレームに 64 列ずつ描き替える）。
 * A 作り方（FILTER・PWM・FOLD）、B 掃引を止める・動かす、C 鳴らす頁を のこぎり波 $11 と替える（DOC のとき）、
 * 上下 掃引の速さ、左右 止めた掃引の p を動かす。
 */

#include <stdint.h>

#include "acrtc.h"
#include "bios.h"
#include "doc.h"
#include "dsp.h"
#include "fabric.h"
#include "fc85.h"
#include "video.h"

#include "protocol.h"
#include "wave_dsp.h"

FC85_CART("SAMPLE 11       ");

enum { COL_BG = 0, COL_RED = 3, COL_CYAN = 7, COL_DIM = 11, COL_TEXT = 15 };
enum {
    PAGE_LIVE = 0x10,       /* DSP が書き続ける頁（波形 RAM $1000〜$10FF） */
    PAGE_SAW = 0x11,        /* 比べる のこぎり波（動かない） */
    STAGE_WAVE = 0x4000,    /* 頁を置く・写す Staging RAM の byte 番地 */
    STAGE_RING = 0x4200,    /* DOC がないとき：DSP の出力の輪（256 語） */
    AUDIO_N_DOC = 512,      /* 8 MHz ÷ 512 ＝ 15.625 kHz */
    CA_IDLE = 15,           /* 鳴らさないオシレータのチャンネル（bios-abi.md §06） */
    OSCS = 16,
    BASS_L = 0, BASS_R = 1, PAD0 = 2, PADS = 4,
    INTRO = 60,             /* 起動から掃引を始めるまでのフレーム（p＝0 の波形を見せる） */
    STEP = 15,              /* 8 分音符（120 BPM）のフレーム数 */
    STEPS = 8,              /* 和音 1 つの 8 分音符の数 */
    CHORDS = 4,
    SCOPE_TOP = 54, SCOPE_BOTTOM = 181, STRIP = 64,
    TRIES = 300,            /* 応答を待つ回数（1 回 約 3 µs） */
};
#define SIZE_256 0x00U      /* T＝0（256 byte）、R＝0 */

/* 音程 → FC。ノート 108〜119 の FC（8 MHz、走査 16、SR＝1 MHz÷18、T＝R＝0 で f＝SR×FC÷2^17）。
 * 下のオクターブは右へずらす。ノート 69（440 Hz）は 16609÷16＝1038 */
static const uint16_t s_fc_top[12] = {9876, 10463, 11085, 11745, 12443, 13183,
                                      13967, 14797, 15677, 16609, 17597, 18643};
/* DOC がないとき：ノート 24〜45 の音声クロックの N（8 MHz÷N÷256 Hz） */
static const uint16_t s_audio_n[22] = {956, 902, 851, 804, 758, 716, 676, 638, 602, 568, 536,
                                       506, 478, 451, 426, 402, 379, 358, 338, 319, 301, 284};
enum { AUDIO_N_LOW = 24 };

/* 和音（Am・F・C・G）：低音の根音と、パッドの 4 音 */
static const uint8_t s_root[CHORDS] = {45, 41, 36, 43};
static const uint8_t s_pad[CHORDS][PADS] = {{57, 60, 64, 69}, {57, 60, 65, 69}, {55, 60, 64, 67}, {55, 59, 62, 67}};
static const uint8_t s_bass_step[STEPS] = {0, 0, 12, 0, 7, 0, 12, 7};
static const char *const s_mode_names[MODE_COUNT] = {"FILTER", "PWM   ", "FOLD  "};

/* Main RAM（試験がラベルで読む） */
uint32_t v_frame, v_count;
uint16_t v_doc, v_dsp, v_mode, v_param, v_sweep = 1, v_speed = 2, v_compare, v_magic, v_errors, v_audio_n;
uint16_t v_note;
uint8_t v_wave[256];

static uint16_t s_phase;            /* 掃引の三角波（0〜509） */
static uint8_t s_bass_vol;
static uint8_t s_y[256];            /* 描いた波形の y */
static uint8_t s_strip;

/* ------------------------------------------------------------------ DSP との受け渡し */

static uint16_t command(unsigned cmd, unsigned arg)
{
    uint16_t r = RESP_ERROR;
    if (!dsp_command((uint16_t)((cmd << 8) | (arg & 0xFFU)), &r, TRIES))
        v_errors++;
    return r;
}

static void set_param(unsigned p)
{
    if (command(CMD_PARAM, p) != p)
        v_errors++;
    v_param = (uint16_t)p;
}

static void read_count(void)
{
    uint16_t hi = command(CMD_READ, RD_COUNT_HI);
    uint16_t lo = command(CMD_READ, RD_COUNT_LO);
    v_count = ((uint32_t)hi << 16) | lo;
}

/* ------------------------------------------------------------------ 音 */

static uint16_t fc_of_note(unsigned n)
{
    unsigned o = n / 12U, sh = 9U - o;
    uint16_t b = s_fc_top[n % 12U];
    return sh ? (uint16_t)((b + (1U << (sh - 1U))) >> sh) : b;
}

static void osc_idle(unsigned osc)
{
    REG_DOC_CONTROL(osc) = (uint8_t)(DOC_CTL_HALT | (CA_IDLE << DOC_CTL_CA_SH));
}

static void voice_on(unsigned osc, unsigned ca)
{
    struct doc_osc o = {.freq = 0, .volume = 0, .pointer = PAGE_LIVE, .size = SIZE_256,
                        .control = (uint8_t)(DOC_CTL_FREE | (ca << DOC_CTL_CA_SH))};
    doc_set(osc, &o);
}

static void set_page(unsigned page)
{
    for (unsigned o = 0; o < PAD0 + PADS; o++)
        REG_DOC_POINTER(o) = (uint8_t)page;
}

static void fabric_doc(void)
{
    /* 頁 $10 を 0 でない値（無音の 128）で埋め、比べる のこぎり波を頁 $11 に置く */
    for (unsigned i = 0; i < 256; i++)
        v_wave[i] = 0x80;
    fab_to_staging(STAGE_WAVE, v_wave, 256);
    doc_load_wave(0, PAGE_LIVE << 8, STAGE_WAVE, 256);
    for (unsigned i = 0; i < 256; i++)
        v_wave[i] = (uint8_t)(1U + ((i * 254U) >> 8));
    fab_to_staging(STAGE_WAVE, v_wave, 256);
    doc_load_wave(0, PAGE_SAW << 8, STAGE_WAVE, 256);
    REG_FABRIC_AUDIO_N = AUDIO_N_DOC;
    v_audio_n = AUDIO_N_DOC;
    /* チャネル 1：DSP の出力 → 頁 $10。拍ごとに 1 語、上位の byte を、256 個で番地を戻して続ける */
    struct fab_xfer x = {.src = PORT_DSP_OUT, .dst = PORT_DOC, .dst_addr = PAGE_LIVE << 8, .count = 256,
                         .dst_step = 1, .format = FMT_16_8_HI, .trigger = TRG_AUDIO | TRG_EACH | TRG_LOOP};
    fab_set(1, &x);
    fab_start(1);
    for (unsigned o = 0; o < OSCS; o++)
        osc_idle(o);
    voice_on(BASS_L, 0);
    voice_on(BASS_R, 1);
    for (unsigned k = 0; k < PADS; k++)
        voice_on(PAD0 + k, k & 1U);
}

static void fabric_dac(void)
{
    for (unsigned i = 0; i < 256; i++)
        v_wave[i] = 0x80;
    fab_to_staging(STAGE_RING, v_wave, 256);
    fab_to_staging(STAGE_RING + 256, v_wave, 256);
    v_audio_n = s_audio_n[s_root[0] - 12 - AUDIO_N_LOW];
    REG_FABRIC_AUDIO_N = v_audio_n;
    /* チャネル 1：DSP の出力 → Staging RAM の輪。チャネル 0：輪 → 本体 DAC。同じ拍で 1 語ずつ */
    struct fab_xfer in = {.src = PORT_DSP_OUT, .dst = PORT_STAGING, .dst_addr = STAGE_RING, .count = 256,
                          .dst_step = 2, .format = FMT_16_16, .trigger = TRG_AUDIO | TRG_EACH | TRG_LOOP};
    struct fab_xfer out = {.src = PORT_STAGING, .src_addr = STAGE_RING, .dst = PORT_DOC, .count = 256,
                           .src_step = 2, .format = FMT_16_16, .trigger = TRG_AUDIO | TRG_EACH | TRG_LOOP};
    fab_set(1, &in);
    fab_start(1);
    /* 輪の読み出しは、書き込みより 30 本ほど（約 2 ms。拍の数で 18〜66）遅らせる */
    for (unsigned n = 0; n < 32; n++) {
        unsigned l = video_line();
        while (video_line() == l) {
        }
    }
    REG_DAC_CTRL = 0;                               /* DIRECT を下げる：拍で FIFO から読む（BIOS は DIRECT にする） */
    fab_set(0, &out);
    fab_start(0);
}

static void sequence(void)
{
    unsigned t = (unsigned)(v_frame % (STEP * STEPS * CHORDS));
    unsigned chord = t / (STEP * STEPS), step = (t / STEP) % STEPS;
    if (t % STEP == 0) {
        unsigned note = s_root[chord] + s_bass_step[step];
        v_note = (uint16_t)note;
        if (v_doc) {
            uint16_t fc = fc_of_note(note);
            doc_freq(BASS_L, fc);
            doc_freq(BASS_R, (uint16_t)(fc + 1U));     /* わずかにずらして左右を揺らす */
            s_bass_vol = 0xB0;
            if (step == 0)
                for (unsigned k = 0; k < PADS; k++) {
                    doc_freq(PAD0 + k, fc_of_note(s_pad[chord][k]));
                    doc_volume(PAD0 + k, 0x38);
                }
        } else {
            v_audio_n = s_audio_n[note - 12 - AUDIO_N_LOW];
            REG_FABRIC_AUDIO_N = v_audio_n;
        }
    }
    if (v_doc) {
        doc_volume(BASS_L, s_bass_vol);
        doc_volume(BASS_R, s_bass_vol);
        s_bass_vol = (uint8_t)(s_bass_vol - (s_bass_vol >> 3));
    }
}

/* ------------------------------------------------------------------ 画面 */

static void draw_labels(void)
{
    bios_puts(8, 8, "SAMPLE 11  DSP WAVETABLE", COL_TEXT, COL_BG);
    bios_puts(8, 24, "MODE", COL_DIM, COL_BG);
    bios_puts(112, 24, "P", COL_DIM, COL_BG);
    bios_puts(160, 24, "SWEEP", COL_DIM, COL_BG);
    bios_puts(8, 40, "DOC", COL_DIM, COL_BG);
    bios_puts(88, 40, "WAVE", COL_DIM, COL_BG);
    bios_puts(176, 40, "SPD", COL_DIM, COL_BG);
    bios_puts(8, 184, "A MODE B SWEEP C SAW UD SPD", COL_DIM, COL_BG);
    acrtc_color(COL_DIM);
    acrtc_line(0, SCOPE_TOP - 2, 256, SCOPE_TOP - 2, ACRTC_OPM_REP);
    acrtc_line(0, SCOPE_BOTTOM + 1, 256, SCOPE_BOTTOM + 1, ACRTC_OPM_REP);
}

/* 変わった欄だけを書く（文字を書くのは遅いので、1 フレームに書く欄を減らす） */
static void draw_state(void)
{
    static uint16_t mode = 0xFFFF, param = 0xFFFF, sweep = 0xFFFF, compare = 0xFFFF, speed = 0xFFFF;
    if (v_frame % 64U == 32U) {
        read_count();
        bios_put_hex(208, 8, v_count, 6, COL_DIM, COL_BG);
        return;
    }
    if (v_frame & 1U) {                             /* p は奇数のフレーム、ほかの欄は偶数のフレームに書く */
        if (param != v_param) {
            param = v_param;
            bios_put_hex(128, 24, v_param, 2, COL_TEXT, COL_BG);
        }
        return;
    }
    if (mode != v_mode) {
        mode = v_mode;
        bios_puts(48, 24, s_mode_names[v_mode], COL_TEXT, COL_BG);
    }
    if (sweep != v_sweep) {
        sweep = v_sweep;
        bios_puts(208, 24, v_sweep ? "ON " : "OFF", COL_TEXT, COL_BG);
    }
    if (compare != v_compare) {
        compare = v_compare;
        bios_puts(40, 40, v_doc ? "OK  " : "NONE", COL_TEXT, COL_BG);
        bios_puts(128, 40, !v_doc ? "DSP " : v_compare ? "SAW " : "LIVE", COL_TEXT, COL_BG);
    }
    if (speed != v_speed) {
        speed = v_speed;
        bios_put_hex(208, 40, v_speed, 1, COL_TEXT, COL_BG);
    }
}

/* 列 from から列 to までの折れ線（各列の点 (i, s_y[i]) を結ぶ）を描く。AMOVE を 1 回送り、あとは ALINE を
 * 続ける（ALINE は描いた後、今の点を終わりの点に動かす）。終わりの点は描かないので、列 255 は点を足す */
static void polyline(unsigned from, unsigned to)
{
    uint16_t w[3 * (STRIP + 4) + 4];
    unsigned n = 0;
    w[n++] = ACRTC_AMOVE;
    w[n++] = (uint16_t)from;
    w[n++] = (uint16_t)-(int)s_y[from];
    for (unsigned i = from + 1; i <= to; i++) {
        w[n++] = (uint16_t)(ACRTC_ALINE | ACRTC_OPM_REP);
        w[n++] = (uint16_t)i;
        w[n++] = (uint16_t)-(int)s_y[i];
    }
    if (to == 255)
        w[n++] = (uint16_t)(ACRTC_DOT | ACRTC_OPM_REP);
    acrtc_send(w, n);
}

/* 頁の 64 列（c0〜c0＋63）を読み、その列にかかる線（列 c0−1〜c0＋64 の折れ線）を背景の色で引き直して消し、
 * 新しい線を描く。消すと隣の線の点も欠けるので、描くほうは 1 列ずつ広くとる。帯を塗りつぶすより速い */
static void draw_strip(unsigned c0)
{
    if (v_doc) {
        struct fab_xfer x = {.src = PORT_DOC, .src_addr = (PAGE_LIVE << 8) + c0, .dst = PORT_STAGING,
                             .dst_addr = STAGE_WAVE + c0, .count = STRIP, .src_step = 1, .dst_step = 1,
                             .format = FMT_8_8, .trigger = TRG_NOW};
        fab_run(0, &x);
    }
    const volatile uint8_t *src = (const volatile uint8_t *)(STAGING + (v_doc ? STAGE_WAVE : STAGE_RING));
    unsigned step = v_doc ? 1U : 2U;
    uint8_t y[STRIP];
    for (unsigned i = 0; i < STRIP; i++) {
        uint8_t u = src[(c0 + i) * step];
        v_wave[c0 + i] = u;
        y[i] = (uint8_t)(SCOPE_BOTTOM - (u >> 1));
    }
    unsigned first = c0 ? c0 - 1U : 0U, last = c0 + STRIP < 256 ? c0 + STRIP : 255U;
    acrtc_color(COL_BG);
    polyline(first, last);
    for (unsigned i = 0; i < STRIP; i++)
        s_y[c0 + i] = y[i];
    acrtc_color(COL_CYAN);
    polyline(first > 0 ? first - 1U : 0U, last < 255 ? last + 1U : 255U);
}

/* ------------------------------------------------------------------ 入力 */

static void handle_pad(uint16_t now, uint16_t pressed)
{
    if (pressed & PAD_A) {
        unsigned m = (v_mode + 1U) % MODE_COUNT;
        if (command(CMD_MODE, m) != m)
            v_errors++;
        v_mode = (uint16_t)m;
    }
    if (pressed & PAD_B)
        v_sweep ^= 1U;
    if ((pressed & PAD_C) && v_doc) {
        v_compare ^= 1U;
        set_page(v_compare ? PAGE_SAW : PAGE_LIVE);
    }
    if ((pressed & PAD_UP) && v_speed < 8)
        v_speed++;
    if ((pressed & PAD_DOWN) && v_speed > 1)
        v_speed--;
    if (!v_sweep && (now & (PAD_LEFT | PAD_RIGHT))) {
        int p = (int)v_param + ((now & PAD_RIGHT) ? 2 : -2);
        set_param(p < 0 ? 0U : p > 255 ? 255U : (unsigned)p);
    }
}

static void sweep(void)
{
    if (!v_sweep || v_frame < INTRO)
        return;
    s_phase = (uint16_t)((s_phase + v_speed) % 510U);
    unsigned p = s_phase < 256 ? s_phase : 509U - s_phase;
    if (p != v_param)
        set_param(p);
}

/* ------------------------------------------------------------------ 起動 */

int main(void)
{
    bios_cls(COL_BG);
    draw_labels();
    for (unsigned i = 0; i < 256; i++)
        s_y[i] = SCOPE_BOTTOM - 64;                 /* まだ描いていない線は中央（消しても背景のまま） */
    /* DSP：プログラムを書き、BIO＝出力 FIFO に空き で動かす。動いていれば RD_MAGIC が返る */
    v_dsp = (uint16_t)(dsp_load(wave_dsp, wave_dsp_WORDS, 1) == 0);
    if (!v_dsp) {
        bios_puts(8, 104, "NO DSP", COL_RED, COL_BG);
        for (;;)
            bios_wait_vbl();
    }
    dsp_start(DSP_CTRL_BIO_SPACE);
    v_magic = command(CMD_READ, RD_MAGIC);
    v_doc = (uint16_t)doc_present();
    if (v_doc)
        fabric_doc();
    else
        fabric_dac();
    for (;;) {
        bios_wait_vbl();
        uint16_t pressed = 0;                       /* BIOS は新しく押したボタンがないと書かない */
        uint16_t now = bios_read_pad(&pressed);
        handle_pad(now, pressed);
        sweep();
        sequence();
        draw_strip((unsigned)s_strip * STRIP);
        s_strip = (uint8_t)((s_strip + 1U) & 3U);
        draw_state();
        v_frame++;
    }
}
