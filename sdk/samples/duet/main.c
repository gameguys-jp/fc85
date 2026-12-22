/* main.c：SAMPLE 13。2 台の本機を MIDI でつないで、1 つの曲を一緒に鳴らす（DR-258。README.md）。
 *
 * build.py がこの 1 つのソースから 2 つの像を組む：
 *   DUET_LEAD＝1  曲を進める側。低音と分散和音を自分で鳴らし、和音と旋律を MIDI OUT で相手に送る
 *   DUET_LEAD＝0  受ける側。MIDI IN のノートを鳴らす（ほかの MIDI の装置からでも弾ける）
 * 音はどちらも DSP（synth.dsp。6 声の波形の読出し）で作り、Data Fabric で本体 DAC へ運ぶ。DOC の子基板がない
 * 本機のためのサンプルで、子基板があると本体 DAC がないので鳴らさない。
 *
 * 時刻の決めごと：1 フレームの仕事は VBlank の後すぐに済ませ、送る側は画面のラスタ SEND_RASTER まで待ってから
 * 送る。受ける側が次の VBlank を待っている間に届くので、受信の割込みと、受ける側の音・画面の処理が重ならない。
 * 受ける側は次のフレームの頭で鳴らすので、送る側も自分の音を 1 フレーム遅らせてそろえる。
 */
#include <stdint.h>

#include "acrtc.h"
#include "bios.h"
#include "doc.h"
#include "dsp.h"
#include "fabric.h"
#include "fc85.h"
#include "midi.h"
#include "video.h"

#include "protocol.h"
#include "synth_dsp.h"

FC85_CART("SAMPLE 13       ");

#ifndef DUET_INTRO
#define DUET_INTRO 60
#endif

enum { COL_BG = 0, COL_RED = 3, COL_CYAN = 7, COL_DIM = 11, COL_TEXT = 15 };
enum { STAGE_OFF, STAGE_ATTACK, STAGE_DECAY, STAGE_RELEASE };
enum { CH_PAD, CH_MELODY, CH_BASS, CH_ARP, CHANS };
enum {
    AUDIO_N = 512,              /* 8 MHz ÷ 512 ＝ 15.625 kHz（model.py の AUDIO_N） */
    TRIES = 300,                /* 応答を待つ回数（1 回 約 3 µs） */
    INTRO = DUET_INTRO,         /* 起動から曲を始めるまでのフレーム（相手の用意を待つ） */
    STEP = 8,                   /* 16 分音符のフレーム数（約 112 BPM） */
    BAR = 16,
    STEPS = 4 * BAR,
    CHORD = 3,
    /* 送り始めるラスタ（表示は 43〜234）。受ける側の仕事は VBlank から長くて 109 ラスタなので、その後（127 ラスタ
       目）に始め、いちばん長い 24 byte（121 ラスタ）も次の VBlank の前に終わる。test_build.py が確かめる */
    SEND_RASTER = 100,
    VBLANK_RASTER = VIDEO_TOP_RASTER + 192,
    ROW_Y = 72, ROW_H = 16, BAR_X = 96, BAR_W = 128,
};

struct inst {
    uint8_t wave;
    uint8_t attack;             /* 1 フレームに上げる量 */
    uint8_t decay;
    uint8_t sustain;
    uint8_t release;
};

static const struct inst s_inst[CHANS] = {
    [CH_PAD] = {WAVE_SOFT, 12, 1, 150, 6},
    [CH_MELODY] = {WAVE_HOLLOW, 128, 3, 150, 16},
    [CH_BASS] = {WAVE_BRIGHT, 255, 4, 120, 40},
    [CH_ARP] = {WAVE_BRIGHT, 255, 12, 0, 40},
};
static const char *const s_names[12] = {"C ", "CS", "D ", "DS", "E ", "F ", "FS", "G ", "GS", "A ", "AS", "B "};

struct voice {
    uint8_t note, chan, vel, stage;
    uint8_t level;              /* 包絡 */
    uint8_t vol;                /* DSP に送った音量（0〜126） */
    uint8_t shown;              /* 画面に出した音（ノート＋1、0 は空き） */
    uint8_t bar;                /* 画面に出した棒の長さ */
    uint16_t age;
};

/* Main RAM（試験がラベルで読む） */
struct voice v_voices[VOICES];
uint32_t v_frame;
uint16_t v_dsp, v_doc, v_errors, v_step, v_msgs, v_run = 1;
uint16_t v_work;                /* VBlank から 1 フレームの仕事を終えるまでのラスタの数（いちばん長かったもの） */
static uint16_t s_age;

/* ------------------------------------------------------------------ DSP */

static void command(unsigned cmd, unsigned voice, unsigned arg)
{
    uint16_t r = RESP_ERROR;
    if (!dsp_command((uint16_t)(cmd << 12 | voice << 8 | arg), &r, TRIES) || r != arg)
        v_errors++;
}

/* DSP の出力 FIFO → 本体 DAC の FIFO。即時・LOOP で、DAC の FIFO が満杯の間は待つ。歩調は DAC の拍が決める */
static void audio_start(void)
{
    struct fab_xfer x = {.src = PORT_DSP_OUT, .dst = PORT_DOC, .count = 256, .format = FMT_16_16,
                         .trigger = TRG_NOW | TRG_LOOP};
    REG_FABRIC_AUDIO_N = AUDIO_N;
    REG_FABRIC_PORT_RESET = (1U << PORT_DOC) | (1U << PORT_DSP_OUT);
    fab_set(1, &x);
    fab_start(1);
    REG_DAC_CTRL = 0;                               /* DIRECT を下げる：拍で FIFO から読む */
}

/* ------------------------------------------------------------------ 声 */

static void note_on(unsigned chan, unsigned note, unsigned vel)
{
    /* 空き → 離した音のうち古いもの → いちばん古いもの */
    unsigned pick = 0;
    uint32_t best = 0;
    for (unsigned v = 0; v < VOICES; v++) {
        const struct voice *s = &v_voices[v];
        uint32_t score = s->stage == STAGE_OFF ? 0x30000U : s->stage == STAGE_RELEASE ? 0x20000U : 0x10000U;
        score += (uint16_t)(s_age - s->age);
        if (score > best) {
            best = score;
            pick = v;
        }
    }
    struct voice *s = &v_voices[pick];
    chan &= CHANS - 1U;
    s->note = (uint8_t)note;
    s->chan = (uint8_t)chan;
    s->vel = (uint8_t)vel;
    s->stage = STAGE_ATTACK;
    s->level = 0;
    s->age = ++s_age;
    command(CMD_WAVE, pick, s_inst[chan].wave);
    command(CMD_NOTE, pick, note);
}

static void note_off(unsigned chan, unsigned note)
{
    chan &= CHANS - 1U;
    for (unsigned v = 0; v < VOICES; v++) {
        struct voice *s = &v_voices[v];
        if (s->note == note && s->chan == chan && (s->stage == STAGE_ATTACK || s->stage == STAGE_DECAY))
            s->stage = STAGE_RELEASE;
    }
}

static void all_off(void)
{
    for (unsigned v = 0; v < VOICES; v++)
        if (v_voices[v].stage != STAGE_OFF)
            v_voices[v].stage = STAGE_RELEASE;
}

/* 1 フレーム：包絡を進め、変わった音量だけを DSP に送る */
static void voices_frame(void)
{
    for (unsigned v = 0; v < VOICES; v++) {
        struct voice *s = &v_voices[v];
        const struct inst *in = &s_inst[s->chan];
        switch (s->stage) {
        case STAGE_ATTACK:
            if (255 - s->level <= in->attack) {
                s->level = 255;
                s->stage = STAGE_DECAY;
            } else {
                s->level = (uint8_t)(s->level + in->attack);
            }
            break;
        case STAGE_DECAY:
            s->level = (uint8_t)(s->level > in->sustain + in->decay ? s->level - in->decay : in->sustain);
            break;
        case STAGE_RELEASE:
            if (s->level <= in->release) {
                s->level = 0;
                s->stage = STAGE_OFF;
            } else {
                s->level = (uint8_t)(s->level - in->release);
            }
            break;
        default:
            break;
        }
        uint8_t vol = (uint8_t)(((uint16_t)s->level * s->vel) >> 8);
        if (vol != s->vol) {
            s->vol = vol;
            command(CMD_VOL, v, vol);
        }
    }
}

/* ------------------------------------------------------------------ 曲（送る側） */

#if DUET_LEAD
enum { NONE = 0xFF, HOLD = 0, REST = 1 };

/* 小節ごとの和音（Dm・B♭・C・Am）と低音の根音 */
static const uint8_t s_chord[4][CHORD] = {{57, 62, 65}, {58, 62, 65}, {55, 60, 64}, {57, 60, 64}};
static const uint8_t s_root[4] = {38, 34, 36, 33};
/* 低音：根音からの半音＋2。HOLD はのばす、REST は止める */
static const uint8_t s_bass[BAR] = {2, HOLD, REST, 2, HOLD, REST, 14, REST, 2, HOLD, REST, 2, HOLD, REST, 14, 9};
/* 分散和音：和音の何番目か（1 オクターブ上）。NONE は休み */
static const uint8_t s_arp[BAR] = {0, NONE, 1, NONE, 2, NONE, 1, NONE, 0, NONE, 2, NONE, 1, 2, 1, NONE};
/* 旋律：ノート。HOLD はのばす、REST は止める */
static const uint8_t s_melody[STEPS] = {
    74, HOLD, HOLD, HOLD, HOLD, HOLD, 72, HOLD, 69, HOLD, HOLD, HOLD, HOLD, HOLD, HOLD, REST,
    70, HOLD, HOLD, HOLD, HOLD, HOLD, 69, HOLD, 65, HOLD, HOLD, HOLD, HOLD, HOLD, HOLD, REST,
    67, HOLD, HOLD, HOLD, 69, HOLD, HOLD, HOLD, 72, HOLD, HOLD, HOLD, 67, HOLD, HOLD, REST,
    69, HOLD, HOLD, HOLD, HOLD, HOLD, HOLD, HOLD, HOLD, REST, 65, HOLD, 67, HOLD, 69, 72,
};

static uint8_t s_mono[CHANS] = {NONE, NONE, NONE, NONE};        /* チャンネルごとに鳴らしている音 */
static uint8_t s_sent_chord = NONE;                             /* 相手に鳴らせている和音 */
static uint8_t s_due = NONE;                                    /* 次のフレームで自分が鳴らす段 */
static uint8_t s_tick;

static void send(uint8_t status, unsigned d1, unsigned d2)
{
    midi_msg_t m = {.status = status, .d1 = (uint8_t)d1, .d2 = (uint8_t)d2, .len = 2};
    midi_send_msg(&m);
    v_msgs++;
}

/* 相手の 1 段：和音は小節の頭、旋律は表のとおり */
static void send_step(unsigned step)
{
    unsigned bar = step / BAR;
    if (step % BAR == 0) {
        if (s_sent_chord != NONE)
            for (unsigned k = 0; k < CHORD; k++)
                send(MIDI_NOTE_OFF | CH_PAD, s_chord[s_sent_chord][k], 64);
        for (unsigned k = 0; k < CHORD; k++)
            send(MIDI_NOTE_ON | CH_PAD, s_chord[bar][k], 72);
        s_sent_chord = (uint8_t)bar;
    }
    uint8_t n = s_melody[step];
    if (n == HOLD)
        return;
    if (s_mono[CH_MELODY] != NONE)
        send(MIDI_NOTE_OFF | CH_MELODY, s_mono[CH_MELODY], 64);
    s_mono[CH_MELODY] = NONE;
    if (n != REST) {
        send(MIDI_NOTE_ON | CH_MELODY, n, 112);
        s_mono[CH_MELODY] = n;
    }
}

static void mono(unsigned chan, uint8_t note, unsigned vel)
{
    if (s_mono[chan] != NONE)
        note_off(chan, s_mono[chan]);
    s_mono[chan] = note;
    if (note != NONE)
        note_on(chan, note, vel);
}

static void play_step(unsigned step)
{
    unsigned bar = step / BAR, i = step % BAR;
    uint8_t b = s_bass[i], a = s_arp[i];
    if (b != HOLD)
        mono(CH_BASS, b == REST ? NONE : (uint8_t)(s_root[bar] + b - 2U), 120);
    mono(CH_ARP, a == NONE ? NONE : (uint8_t)(s_chord[bar][a] + 12U), 88);
}

static void stop_song(void)
{
    all_off();
    send(MIDI_CC | CH_PAD, 123, 0);
    for (unsigned c = 0; c < CHANS; c++)
        s_mono[c] = NONE;
    s_sent_chord = s_due = NONE;
    v_step = 0;
    s_tick = 0;
}

static void unit_receive(void)
{
    uint16_t pressed = 0;                           /* BIOS は新しく押したボタンがないと書かない */
    bios_read_pad(&pressed);
    if (pressed & PAD_A) {
        v_run ^= 1;
        if (!v_run)
            stop_song();
    }
    if (s_due != NONE) {
        play_step(s_due);
        s_due = NONE;
    }
}

static void unit_send(void)
{
    if (!v_run || v_frame < INTRO)
        return;
    if (s_tick == 0) {
        while (video_line() != SEND_RASTER) {
        }
        send_step(v_step);
        s_due = (uint8_t)v_step;
        v_step = (uint16_t)((v_step + 1U) % STEPS);
    }
    if (++s_tick == STEP)
        s_tick = 0;
}

#else
/* ------------------------------------------------------------------ 受ける側 */

static midi_parser_t s_parser;

static void unit_receive(void)
{
    midi_msg_t m;
    while (midi_read(&s_parser, &m)) {
        v_msgs++;
        unsigned chan = m.status & 0x0FU;
        if (midi_is_note_on(&m))
            note_on(chan, m.d1, m.d2);
        else if (midi_is_note_off(&m))
            note_off(chan, m.d1);
        else if ((m.status & 0xF0U) == MIDI_CC && (m.d1 == 120 || m.d1 == 123))
            all_off();
    }
}

static void unit_send(void)
{
}
#endif

/* ------------------------------------------------------------------ 画面 */

static void draw_labels(void)
{
    bios_puts(8, 8, DUET_LEAD ? "SAMPLE 13  DUET LEAD" : "SAMPLE 13  DUET FOLLOW", COL_TEXT, COL_BG);
    bios_puts(8, 32, DUET_LEAD ? "OUT" : "IN", COL_DIM, COL_BG);
    bios_puts(88, 32, DUET_LEAD ? "STEP" : "LOST", COL_DIM, COL_BG);
    bios_puts(176, 32, "ERR", COL_DIM, COL_BG);
    for (unsigned v = 0; v < VOICES; v++)
        bios_put_hex(8, (int)(ROW_Y + ROW_H * v), v, 1, COL_DIM, COL_BG);
    if (DUET_LEAD)
        bios_puts(8, 184, "A PLAY STOP", COL_DIM, COL_BG);
}

/* 声 v の行：音の名前と、音量の棒 */
static void draw_voice(unsigned v)
{
    struct voice *s = &v_voices[v];
    int y = (int)(ROW_Y + ROW_H * v);
    uint8_t mark = s->stage == STAGE_OFF ? 0 : (uint8_t)(s->note + 1U);
    if (mark != s->shown) {
        s->shown = mark;
        if (!mark) {
            bios_puts(32, y, "    ", COL_TEXT, COL_BG);
        } else {
            unsigned n = s->note, o = 0;
            while (n >= 12) {
                n -= 12;
                o++;
            }
            bios_puts(32, y, s_names[n], COL_TEXT, COL_BG);
            bios_put_hex(56, y, o, 1, COL_DIM, COL_BG);
        }
    }
    if (s->vol == s->bar)
        return;
    if (s->vol > s->bar) {
        acrtc_color(s->chan == CH_MELODY || s->chan == CH_BASS ? COL_RED : COL_CYAN);
        acrtc_fill(BAR_X, y, BAR_X + s->vol - 1, y + 6, 0);
    } else {
        acrtc_color(COL_BG);
        acrtc_fill(BAR_X + s->vol, y, BAR_X + BAR_W - 1, y + 6, 0);
    }
    s->bar = s->vol;
}

/* 1 フレームに 1 つの欄だけを書く（文字を書くのは遅い） */
static void draw(void)
{
    unsigned k = (unsigned)v_frame & 7U;
    if (k < VOICES) {
        draw_voice(k);
    } else if (k == VOICES) {
        bios_put_hex(40, 32, v_msgs, 4, COL_TEXT, COL_BG);
    } else {
        bios_put_hex(128, 32, DUET_LEAD ? v_step : midi_lost(), DUET_LEAD ? 2 : 4, COL_TEXT, COL_BG);
        bios_put_hex(208, 32, v_errors, 4, COL_TEXT, COL_BG);
    }
}

/* ------------------------------------------------------------------ 起動 */

int main(void)
{
    bios_cls(COL_BG);
    draw_labels();
    v_doc = (uint16_t)doc_present();
    v_dsp = (uint16_t)(dsp_load(synth_dsp, synth_dsp_WORDS, 1) == 0);
    if (v_doc || !v_dsp) {
        bios_puts(8, 48, v_doc ? "REMOVE THE DOC BOARD" : "NO DSP", COL_RED, COL_BG);
        for (;;)
            bios_wait_vbl();
    }
    audio_start();
    dsp_start(DSP_CTRL_BIO_SPACE);
    uint16_t magic = 0;
    if (!dsp_command(CMD_MAGIC << 12, &magic, TRIES) || magic != DSP_MAGIC)
        v_errors++;
#if !DUET_LEAD
    midi_parser_init(&s_parser);
    while (midi_getc() >= 0) {                      /* 起動の前に来た byte は捨てる */
    }
#endif
    for (;;) {
        bios_wait_vbl();
        unit_receive();
        voices_frame();
        draw();
        v_frame++;
        uint16_t n = (uint16_t)(video_line() + VIDEO_RASTERS - VBLANK_RASTER);
        if (n >= VIDEO_RASTERS)
            n = (uint16_t)(n - VIDEO_RASTERS);
        if (n > v_work)
            v_work = n;
        unit_send();
    }
}
