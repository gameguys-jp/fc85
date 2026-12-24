// SPDX-License-Identifier: MIT
// The bend points of a unit on the FPGA (emulator/crates/panel, a static library in Rust): the commands and answers of the
// emulator, the values for the registers on the board (common/bend_regs.v), and the bends of the picture and of the television,
// which are done here on the pictures that arrive. A PANEL belongs to one thread at a time.
#pragma once
#include <stddef.h>
#include <stdint.h>

#define PANEL_REGS 11
#define PANEL_W 342
#define PANEL_H 262

typedef struct PANEL PANEL;

PANEL *panel_new(void);
void panel_free(PANEL *p);
void panel_regs(PANEL *p, uint32_t *regs);
// {"method":"bend","params":{"cmd":"..."}}: the answer (free it with panel_free_string) and the registers. NULL if the request is
// something else. What changes the picture does so for pictures asked for with t >= at.
char *panel_call(PANEL *p, const char *request, double at, uint32_t *regs);
void panel_free_string(char *s);
// The board's sound (48 kHz, left and right) becomes that of LINE OUT, with the settings of the time t. Called for all of it in turn.
// raw: the picture of now (as for panel_picture, or NULL) and key: its number, for the picture's signal in the sound (vmix).
void panel_sound(PANEL *p, double t, int16_t (*s)[2], size_t n, const uint8_t *raw, uint64_t key);
// raw: 192 lines of 256 bytes as the board sends them. t: the time, rate: its units per second. out: PANEL_W x PANEL_H, 0RGB.
// sound: n samples (left, 48 kHz) up to the end of the picture's last line, for the sound mixed into the picture (n may be 0).
// 0 and nothing written: no bend of the picture, show the board's own.
int32_t panel_picture(PANEL *p, const uint8_t *raw, double t, double rate, const int16_t *sound, size_t n, uint32_t *out);
