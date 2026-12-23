// SPDX-License-Identifier: MIT
// fc85pci_unit: two fc85 units on the FPGA (design fc85_twin_pcie_138k) seen from a user program, through fc85pci.sys.
// The layout of the block and the registers are written at the top of common/pcie_app.v and common/pcie_ctl.v.
// Threads may call it at the same time, except UnitOpen, UnitStart and UnitClose, and except that one unit's pictures, MIDI IN and
// MIDI OUT belong to one thread each and only one cartridge is written at a time. Every function that can fail returns FALSE or a
// negative number; the reason is in UnitError() (of the same thread).
#pragma once
#include <windows.h>

#define UNIT_SLOT_BYTES 0xC030u                 // lines and record of one frame
#define UNIT_SOUND_TICKS 8192u                  // length of the sound ring
#define UNIT_RATE 48000u
#define UNIT_CART_BYTES 0x100000u

typedef struct {
    UCHAR raw[UNIT_SLOT_BYTES];
    ULONG frame;                                // 16-bit count of finished frames
    USHORT rgb[192][256];                       // 0RGB
    BOOL whole;                                 // every line belongs to this frame
    BOOL crc_ok;
} UNIT_FRAME;

typedef struct {
    UCHAR byte;
    ULONG tick;                                 // sound samples since the start of the stream, when the byte had arrived (within 4)
} UNIT_MIDI;

const char *UnitError(void);
BOOL UnitOpen(void);                            // finds and opens the board
void UnitClose(void);                           // stops the stream and closes
BOOL UnitUseFile(const char *name);             // no board: a saved 1 MB block (sim.py --twin --pcie)
ULONG UnitRead(ULONG off);                      // BAR 0
BOOL UnitWrite(ULONG off, ULONG v);
BOOL UnitStart(void);                           // pictures and sound start to arrive

// Pictures. NextFrame looks for a frame newer than `last` (0xFFFFFFFF: the newest one): 1 and fills f, 0 none, -1 error
int UnitNextFrame(int unit, ULONG last, UNIT_FRAME *f);
ULONG UnitRecord(const UNIT_FRAME *f, ULONG word);

// Sound: count of samples written so far, and samples [from, from + n) as {L, R} of one unit
BOOL UnitSoundCount(ULONG *count);
BOOL UnitSound(int unit, ULONG from, ULONG n, SHORT *lr);

// The units: bit 0 is unit 1, bit 1 is unit 2
BOOL UnitHold(ULONG units);                     // stop them (power-on reset). Their pictures stop
BOOL UnitRelease(ULONG units);                  // start them, all at the same clock
#define UNIT_LINK_OFF 0
#define UNIT_LINK_BOTH 1                        // MIDI OUT of each unit to MIDI IN of the other
#define UNIT_LINK_DOWN 2                        // only unit 1 to unit 2
BOOL UnitLink(int how);
BOOL UnitDoc(ULONG units, BOOL on);             // DOC sub-board in or out. The units must be held
BOOL UnitCart(int unit, const UCHAR *image, ULONG n);   // the unit must be held. n = 0: no cartridge
BOOL UnitPads(int unit, UCHAR a, UCHAR b);      // 1 = pressed
// Bends (common/bend_regs.v). An FPGA image made before them has none: UnitBends is FALSE
BOOL UnitBends(void);
BOOL UnitBend(int unit, ULONG reg, ULONG v);
// The Boot ROM and the character ROM, one copy for both units. Both must be held. Bytes that the FPGA has no room for must be FF
BOOL UnitRom(BOOL chars, const UCHAR *image, ULONG n);
int UnitMidiIn(int unit, const UCHAR *b, int n);        // bytes taken (the FPGA queues 64)
// Bytes sent by the unit since *pos (in units of 4 samples; start with UnitSoundCount / 4). Returns how many, -1 error
int UnitMidiOut(int unit, ULONG *pos, UNIT_MIDI *out, int cap);
