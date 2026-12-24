//! FPGA の板で動く fc85（hardware/fpga。DR-271、DR-272）のベンド点。
//!
//! 命令の読み方と答えはエミュレータのもの（`fc85_board::bend::Bends`）をそのまま使い、設定を 2 つに分ける：
//!
//! - 板の中の回路で効くもの（DOC と MSM5205 のクロック、DOC のバス・チャネル・SIG の線、MSM5205 の線、文字 ROM の
//!   線、`fifo dsp_in empty`）は、板の register の値（`Panel::regs`。hardware/fpga/common/bend_regs.v）にする。
//! - 絵の線（`vdata`・`rgb`・`amix`）と、テレビに行く信号（`clock video`・`clock sc`・`csync`）は、板から届いた画素に掛ける
//!   （`Panel::picture`。テレビの模型は `fc85_board::tv`）。`clock video` を変えても、板の中の ACRTC の速さは変わらない
//!   （エミュレータでは、描画とフレームの速さも変わる）。
//!
//! - 音の帰還（`fb`）と、映像を音に入れるケーブル（`vmix`、`cable`）は、板から届いた音を LINE OUT のアナログの段に通すときに
//!   掛ける（`Panel::sound`、`line`）。`vmix` は板の DOC の A/D には入らない。
//!
//! どちらでもできないものは断る（`cannot`）。C から使う口は `ffi`（hardware/fpga/pcie_win の DLL に組み込む）。

use fc85_board::analog::{LINE_FULL_SCALE, OUT_LOG_LEN, OutLog, SigWiring, TICK, TICKS_PER_SAMPLE};
use fc85_board::bend::{Bends, Clocks, CsyncPins, FifoPins, Mode, Pin, SyncStages, Wire};
use fc85_board::dram::DramEnv;
use fc85_board::tv::{RgbMix, Signal, Tv};
use fc85_board::video::{RASTER_H, RASTER_W, VideoBend};
use fc85_core::time::{PERIOD_21M, Time, UNITS_PER_SECOND};
use serde_json::{Value, json};
use std::collections::VecDeque;

pub mod cable;
pub mod ffi;
pub mod line;

/// 板の register の数（番地 0〜10）。
pub const REGS: usize = 11;
/// 板から来る絵の大きさと、画面の全体（`RASTER_W`×`RASTER_H`）の中の置き場。
pub const PIC_W: usize = 256;
pub const PIC_H: usize = 192;
const PIC_X: usize = 64;
const PIC_Y: usize = 43;
/// 1 ラインの記録の byte 数（画素 128 byte、パレット 32 byte、印。pcie_twin.v の並び）。
pub const LINE_BYTES: usize = 256;

/// DOC の E の半周期の下限（CLK で 12 MHz。es5503.v の順序が E High の 16 周期に入る）と上限。
const DOC_HALF: (Time, Time) = (5040, (1 << 24) - 1);
/// MSM5205 の発振の周期の範囲。
const ADPCM: (Time, Time) = (5040, (1 << 20) - 1);
/// `picture` が使う音の標本の数の上限（音の記録に入る分。2 フレームより長い）。
pub const SOUND: usize = OUT_LOG_LEN / TICKS_PER_SAMPLE as usize - 2;
/// DOC のクロックの上限（Hz）。
const DOC_MAX_HZ: u32 = 12_000_000;

/// 絵に効くのを待つ設定の数の上限。
const WAITING: usize = 512;

/// 1 台のベンド点。
#[derive(Default)]
pub struct Panel {
    /// 命令を受けたところまでの設定。
    now: Bends,
    /// 絵に効いている設定と、時刻が来たら効くもの。
    shown: Bends,
    later: VecDeque<(f64, Bends)>,
    lines: Option<Box<VideoBend>>,
    /// テレビに入る信号のフレームの始まり（`clock video` で変わる長さで進める）。
    frame_at: f64,
    frame: Vec<u16>,
    out: Vec<u32>,
    line: line::LineOut,
    /// `vmix` のケーブルと、それに入れた絵の番号・同期の線（設定が変わって入れ直すときは `None`）。
    cable: Box<cable::Cable>,
    wired: Option<(u64, CsyncPins)>,
}

/// 線のつなぎ方の 4 bit の符号：0〜7 は線、8 は GND、9 は +5 V、10 は浮かせ（bend_regs.v の pin_map）。
fn code(w: Wire) -> u32 {
    match w {
        Wire::Line(n) => u32::from(n),
        Wire::Low => 8,
        Wire::High => 9,
        Wire::Float => 10,
    }
}

fn pack(w: &[Wire], n: usize) -> u32 {
    (0..n).fold(0, |v, k| {
        v | w.get(k).map_or(k as u32, |w| code(*w)) << (4 * k)
    })
}

/// 板でも絵でもできない設定があれば、その名前。
fn cannot(b: &Bends) -> Option<&'static str> {
    let c = &b.clocks;
    let d = Clocks::default();
    let f = &b.fifos;
    let none = FifoPins::default();
    [
        (c.dsp != d.dsp, "clock dsp"),
        (c.audio != d.audio, "clock audio"),
        (
            f[0] != none || f[2] != none || f[3] != none || f[1].full != Pin::Open,
            "fifo（dsp_in empty のほか）",
        ),
        (b.dram != DramEnv::default() || b.refresh_hsync_only, "dram"),
        (b.sync != SyncStages::default(), "sync"),
        (!b.acrtc_db.is_normal(), "acrtcbus"),
        (!b.dac.is_normal(), "dac"),
        (b.vco.sc != 0 || b.vco.video != 0, "vco"),
    ]
    .into_iter()
    .find_map(|(bad, name)| bad.then_some(name))
}

impl Panel {
    pub fn new() -> Self {
        Self::default()
    }

    /// 命令を 1 行。絵のものは時刻 `at`（`picture` の `t` と同じ単位）から効く。答えは今の設定の要約。
    pub fn command(&mut self, line: &str, at: f64) -> Result<String, String> {
        let mut b = self.now.clone();
        b.command(line)?;
        if let Some(name) = cannot(&b) {
            return Err(format!("FPGA の板ではできない（{name}）: {line}"));
        }
        self.now = b.clone();
        self.later.push_back((at, b));
        if self.later.len() > WAITING {
            // 絵を取りに来ない：古いものから効かせる
            let t = self.later[0].0;
            self.advance(t);
        }
        let mut s = self.now.summary();
        let hz = |p: Time| UNITS_PER_SECOND as f64 / p as f64;
        if self
            .now
            .clocks
            .doc
            .is_some_and(|p| hz(p) > f64::from(DOC_MAX_HZ) + 0.5)
        {
            s += &format!("（板の DOC は {DOC_MAX_HZ} Hz で頭打ち）");
        }
        Ok(s)
    }

    pub fn mode(&self) -> &'static str {
        match self.now.mode {
            Mode::Normal => "normal",
            Mode::Bend => "bend",
        }
    }

    /// 板の register の値。通常モードは工場出荷の値。
    pub fn regs(&self) -> [u32; REGS] {
        let fresh = Bends::default();
        let b = if self.now.mode == Mode::Bend {
            &self.now
        } else {
            &fresh
        };
        let [doc, _, adpcm, _] = b.clocks.periods();
        let half = doc.saturating_mul(4).clamp(DOC_HALF.0, DOC_HALF.1);
        let empty = match b.fifos[1].empty {
            Pin::Open => 0,
            Pin::Low => 2,
            Pin::High => 4,
        };
        let one = u32::from(b.sig == SigWiring::One);
        // 番地の 15 本は 5 bit ずつ：0〜14 は線、16 は GND、17 は +5 V、18 は浮かせ
        let addr = (0..15).fold(0u128, |v, k| {
            let c = match b.char_lines.addr.get(k) {
                Some(Wire::Line(n)) => u32::from(*n),
                Some(w) => code(*w) + 8,
                None => k as u32,
            };
            v | u128::from(c) << (5 * k)
        });
        let part = |k: u32| (addr >> (30 * k)) as u32 & 0x3FFF_FFFF;
        [
            half as u32,
            adpcm.clamp(ADPCM.0, ADPCM.1) as u32,
            one | empty,
            pack(&b.doc_ca.wires, 4),
            pack(&b.adpcm.wires, 5),
            pack(&b.doc_lines.a, 8),
            pack(&b.doc_lines.ad, 8),
            part(0),
            part(1),
            part(2),
            pack(&b.char_lines.data, 8),
        ]
    }

    /// 時刻 `t` までの設定を、絵に効かせる。
    fn advance(&mut self, t: f64) {
        let mut moved = false;
        while self.later.front().is_some_and(|(at, _)| *at <= t) {
            if let Some((_, b)) = self.later.pop_front() {
                moved |= b.mode != self.shown.mode
                    || b.vdata != self.shown.vdata
                    || b.rgb != self.shown.rgb;
                self.shown = b;
            }
        }
        if moved {
            self.wired = None;
            self.lines = if self.shown.mode == Mode::Bend {
                VideoBend::new(self.shown.vdata.active(), self.shown.rgb.active(), None)
            } else {
                None
            };
        }
    }

    /// 板の音（48 kHz、L・R）を、時刻 `t` の設定で LINE OUT の音に置き換える。続けて呼ぶ。`pic` は今の絵の記録
    /// （`picture` の `raw`）とその番号で、`vmix` だけが使う（番号が変わったら読む）。
    pub fn sound(&mut self, t: f64, s: &mut [[i16; 2]], pic: Option<(&[u8], u64)>) {
        self.advance(t);
        let on = self.shown.mode == Mode::Bend;
        let fb = self.shown.fb.filter(|_| on);
        let (gain, pins) = (self.shown.vmix, self.shown.csync);
        let mut cable = None;
        if let Some((raw, key)) = pic.filter(|_| on && gain != 0) {
            if self.wired != Some((key, pins)) {
                self.wired = Some((key, pins));
                self.raster(raw);
                self.cable.load(&self.frame, pins);
            }
            self.cable.set(gain, self.shown.clocks.video_period());
            cable = Some(&mut *self.cable);
        }
        self.line.run(fb, cable, s);
    }

    /// 板の絵の記録に線のベンドを掛けて、画面の全体（0RGB の 12 bit）を `frame` に作る。
    fn raster(&mut self, raw: &[u8]) {
        self.frame.clear();
        self.frame.resize(RASTER_W * RASTER_H, 0);
        for (y, l) in raw.chunks_exact(LINE_BYTES).take(PIC_H).enumerate() {
            let row = &mut self.frame[(y + PIC_Y) * RASTER_W + PIC_X..][..PIC_W];
            for (x4, px) in row.chunks_exact_mut(4).enumerate() {
                // VRAM の語：左の画素が下の 4 bit
                let mut w = u16::from_le_bytes([l[x4 * 2], l[x4 * 2 + 1]]);
                if let Some(b) = &mut self.lines {
                    w = b.word(w);
                }
                for (k, p) in px.iter_mut().enumerate() {
                    let i = usize::from(w >> (4 * k) & 15);
                    let c = u16::from_le_bytes([l[128 + 2 * i], l[129 + 2 * i]]) & 0x0FFF;
                    *p = match &mut self.lines {
                        Some(b) => b.color(c),
                        None => c,
                    };
                }
            }
        }
    }

    /// 時刻 `t` の設定で、板の絵がそのまま映るか（`picture` を呼ばなくてよい）。
    pub fn plain(&mut self, t: f64) -> bool {
        self.advance(t);
        self.shown.mode == Mode::Normal
            || (self.lines.is_none()
                && self.shown.clocks.video.is_none()
                && self.shown.clocks.sc.is_none()
                && self.shown.amix == [0; 3]
                && self.shown.csync == Default::default())
    }

    /// 板の絵の記録 `raw`（`LINE_BYTES`×`PIC_H`）に、時刻 `t`（秒なら `rate`＝1）の設定を掛けた、テレビの絵
    /// （`RASTER_W`×`RASTER_H`、0RGB）。`sound` は、板の音の L（48 kHz）で、最後が絵の下の端のライン（191）の
    /// 終わりの時刻（`amix` だけが使う。`SOUND` より前は見ない）。
    pub fn picture(&mut self, raw: &[u8], t: f64, rate: f64, sound: &[i16]) -> &[u32] {
        self.advance(t);
        self.raster(raw);
        let b = &self.shown;
        let on = b.mode == Mode::Bend;
        let p21 = if on {
            b.clocks.video_period()
        } else {
            PERIOD_21M
        };
        let f21 = match b.clocks.video {
            Some(m) if on => m as f64 / 1000.0,
            _ => UNITS_PER_SECOND as f64 / PERIOD_21M as f64,
        };
        let sc_hz = match b.clocks.sc {
            Some(m) if on => m as f64 / 1000.0,
            _ => f21 / 6.0,
        };
        // 信号のフレームは、替えたクロックの長さで続く（テレビの自走との位相が、流れる速さになる）
        let now = t / rate * UNITS_PER_SECOND as f64;
        let len = (RASTER_W * RASTER_H) as f64 * 4.0 * p21 as f64;
        if len > 0.0 {
            if !(0.0..=1000.0).contains(&((now - self.frame_at) / len)) {
                self.frame_at = now;
            }
            self.frame_at += ((now - self.frame_at) / len).floor() * len;
        }
        let gains = b.amix.map(|g| f64::from(g) / 1000.0);
        let mixed = on && gains != [0.0; 3] && !sound.is_empty();
        let mut log = OutLog::new();
        let mut line_t = Vec::new();
        if mixed {
            // 音を 192 kHz の刻みの記録にし（間は直線）、終わりから数えてラインの始まりを置く
            let s = &sound[sound.len().saturating_sub(SOUND)..];
            let n = Time::from(TICKS_PER_SAMPLE);
            let volt = |v: i16| f64::from(v) * LINE_FULL_SCALE / 32768.0;
            let mut v0 = volt(s[0]);
            for (k, &v) in s.iter().enumerate() {
                let v1 = volt(v);
                for j in 1..=n {
                    log.put(k as Time * n + j, v0 + (v1 - v0) * j as f64 / n as f64);
                }
                v0 = v1;
            }
            let end = s.len() as Time * n * TICK;
            let line = RASTER_W as Time * 4 * p21;
            line_t.extend(
                (0..RASTER_H).map(|r| {
                    (end + r as Time * line).saturating_sub((PIC_Y + PIC_H) as Time * line)
                }),
            );
        }
        let sig = Signal {
            frame: &self.frame,
            running: true,
            beam: (0, 0),
            dots: RASTER_W as u16,
            rasters: RASTER_H as u16,
            hsync: HSYNC_DOTS,
            p21,
            f21,
            sc_hz,
            pins: if on { b.csync } else { Default::default() },
            now: now.max(0.0) as Time,
            frame_at: self.frame_at.max(0.0) as Time,
            mix: mixed.then(|| RgbMix::from_log(gains, &line_t, &log, p21, HSYNC_DOTS)),
        };
        Tv::default().picture_of(&sig, &mut self.out);
        &self.out
    }

    /// `{"method":"bend","params":{"cmd":"…"}}` を処理する。答えはエミュレータの窓口（`crates/api`）と同じ形。
    /// ほかの手順なら `None`。
    pub fn call(&mut self, request: &str, at: f64) -> Option<String> {
        let r: Value = serde_json::from_str(request).ok()?;
        if r.get("method")?.as_str()? != "bend" {
            return None;
        }
        let id = r.get("id").cloned().unwrap_or(Value::Null);
        let done = r
            .pointer("/params/cmd")
            .and_then(Value::as_str)
            .ok_or_else(|| "cmd がない".to_string())
            .and_then(|c| self.command(c, at));
        Some(
            match done {
                Ok(s) => json!({"jsonrpc": "2.0", "id": id,
                    "result": {"summary": s, "mode": self.mode()}}),
                Err(e) => json!({"jsonrpc": "2.0", "id": id,
                    "error": {"code": -32000, "message": e}}),
            }
            .to_string(),
        )
    }
}

/// HSYNC の幅（ドット。BIOS の設定。テレビの模型では、混ぜた音のクランプの時刻に使う）。
const HSYNC_DOTS: u16 = 26;
