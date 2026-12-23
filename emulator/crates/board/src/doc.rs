//! DOC 子基板（ES5503 と波形 RAM 64 KiB）と、port 2 のアダプタ P2A、68000 から DOC のレジスタへの
//! ブリッジ。
//!
//! DR-011、DR-016、DR-019、DR-030、DR-031 (4)、DR-035、DR-050、仕様書 §05・§06（port 2）、
//! fabric.md §06・§08、台帳 ES5503.md §2・§3、HD68000.md §2.2、host-acrtc-interface.md §3〜§6。
//!
//! 模型：
//! - DOC のサイクルは E の 1 周期（CLK 8 クロック。8 MHz で 1 µs＝15120 単位）。E の立下りでサイクルが
//!   始まり、E Low の間に DOC がオシレータを 1 つ訪れて波形 RAM を読む（`tick`）。E High はホストの窓
//!   （台帳 §3.3）。E の立下りは `set_phase` で決める（既定は 0）。CLK を外部のクロックに替えるジャンパは
//!   `set_clock_period`（DR-035）。
//! - P2A（fabric.md §08、DR-050）：P2A はアクセスを 1 つ預かる。Fabric が port 2 のアクセスを始め、
//!   預かっているものがなければ、番地・データ・向きをラッチする（スロットの頭の 20 ns 後の、16 MHz の
//!   次の立上り）。回路では、番地の U48–U49（74LS377）は P2A が登録する LDQ でラッチの次の 16 MHz の縁に、
//!   書込みのデータの U50（74LS377）は答えを数えたスロットの LCLK に取る（fabric.md §08、DR-091）。どちらも
//!   OP がアクセスの間保つ値で、窓（E High）より前に入るので、模型は番地をラッチの時刻に、U50 を答えを
//!   数えるスロットの頭に取る。U50 は読出しの答えのスロットにも P2R で FD（U58 が出す読んだ値）を取る [P]
//!   （DR-177）。外部クロックで E を短くしたときに U50 が窓に間に合うかは [V]（OI-089 (3)）。書込みは
//!   ラッチしたらすぐ Fabric に終わり（OPDN）を返す。預かっているものがあれば、その窓が終わるまで Fabric を待たせる。
//! - E を 16 MHz の 2 段の FF で同期化し、預かったアクセスは、同期化した E の立下り（ラッチと同じ縁を
//!   含む）で次の E High の窓を取る。1 段目は 74ALS74、2 段目は P2A の登録（DR-088）。立下りは
//!   「2 段目が High で 1 段目が Low」で、それを使う登録は 3 つ（68000 への DTACK、預かりを空ける、窓を
//!   取る）。どれも P2A の判定点で 2 段目と 1 段目を取る（`sync`。メタステーブルで食い違うことがある）。
//!   ベンド点「同期化の段」（`set_sync`）で 1 段目を飛ばすと、E をそのまま取る。窓では CS̄ を出し、書込みはその窓で波形 RAM に書き、読出しは窓の
//!   終わり（E の立下り）の値を読出しのラッチ（U58 の 74LS374）に取る。同期化した E の次の立下りで
//!   預かりを空け、読出しならそこで Fabric に終わりを返す [P]。続けて書くと、窓の終わりの縁で次の
//!   書込みをラッチし、すぐ後の窓を取る。窓の前に番地を出しておくのは、台帳 §2 の注意 2（アドレスは
//!   直前の E Low の間に出す）による。
//! - 打ち切り（時間切れ、STOP）：待たせている間なら取り消す。預かった読出しは、窓を取る前なら取り消し、
//!   窓を取った後なら（E が上がる前でも）窓のアクセスは行い、答えだけを捨てる。P2A の式の「捨てる」段
//!   （DR-089、DR-110）[V]。預かった書込みは、打ち切りとは関係なく窓で書く。ただし答えを次のスロットに数える
//!   前に打ち切ると P2R が出ず、U50 は前の値のままなので、窓は前の U50 の値を書く（DR-177。回路の HDL の模型で
//!   見つけた）。
//! - 波形 RAM は 64 KiB。DOC の BS（番地の bit 16）はつながず、上下のバンクは同じ RAM（台帳 §2）。
//! - 68000 のブリッジ（段階 3。OI-055）：DOC の窓（0x210000〜0x2101FF）の reg n は 0x210000＋2n で、
//!   上位バイトレーン（UDS だけ）。ほかの幅と、子基板がないときは DTACK を返さず、バスの時間切れで
//!   バスエラー（仕様書 §05、DR-019）。ブリッジは CS を S4 の立上りで登録し（DR-016 の ACRTC と同じ形）、
//!   レジスタの番号・データ・向きを取り込む。P2A と同じ同期化した E を見て、取り込んだ後の同期化した E の
//!   立下り（取り込みと同じ縁は含まない。HACK の BW を経る。DR-172）で次の窓を取る。P2A と同じ縁で取り合う
//!   ときは 68000 が先 [P]。窓の終わり
//!   （E の立下り）で DOC のレジスタに書くか、読んだ値をラッチし、同期化した E の次の立下りで DTACK を
//!   出す。68000 はその後の最初のクロックの立下りで DTACK を認識する（S4 の終わりより前にはならない）。
//!   68000 の書込みは預からない（68000 は DTACK まで番地とデータを保つ）[P]。
//! - 68000 のクロック（8 MHz）は 16 MHz の 2 分周で、立上りは `PERIOD_8M` の倍数の時刻 [P]。
//! - DOC の出力段（段階 4）：CSTRB ごとに、CA3–CA0 のチャネルの S/H を 2 通りに更新する。デジタルの出力
//!   （`chan`、DR-054）は SIG の値をそのまま取る。アナログの S/H（`sh`、analog.rs）は SIG± の配線
//!   （`sig_wiring`、DR-011 のジャンパ）で電流を決め、RC の充電で `sh_alpha` だけ近づく。偶数・奇数の和の
//!   時間の積分を LINE OUT（`console` の `line`）が刻みごとに取り出す（`take_line`）。片側の配線の電流は、
//!   訪れたオシレータの音量のレジスタを使う [V]。
//! - 子基板のバス [P]：DOC の A0–A7（ピン 38–31）の線を「A のバス」、A8/D0–A15/D7（ピン 30–23）の線を
//!   「AD のバス」とする。E Low では DOC が A のバスに列の番地を、AD のバスに行の番地を出し（行のラッチが
//!   RAS̄ の前に取る）、続いて波形 RAM が AD のバスにデータを出す。E High では、68000 のブリッジが A の
//!   バスにレジスタの番号を出し（74LS244）、データは AD のバスを通る（74LS245）。P2A の窓では、U48 が
//!   A のバスに列の番地を出し、U50（書込み）・U58（読出し）のデータは AD のバスを通る。P2A の行の番地
//!   （U49）は AD のバスを通らず、波形 RAM の番地のマルチプレクサに直接入る。リフレッシュの行も AD の
//!   バスに出る。68000 は波形 RAM を直接読み書きしない（Fabric の port 2 だけ）。
//! - ベンド点「DOC波形RAMの線」（仕様書 §11、DR-034 (1)）：テストピンは A と AD のバスの 16 本にあり、
//!   GND・+5 V への固定、ほかの線との入替え、浮かせを、そのバスを通るすべての転送の受け手に効かせる
//!   （`DocLines`。文字 ROM の線 DR-063 と同じ数え方）[P]。
//! - 波形 RAM（4164×8）の保持（DR-072）：行は A8–A15、列は A0–A7。リフレッシュの 1 回で活性化される
//!   まとまりは、行の下位 7 bit（RA0–RA6）が同じ 2 行（512 byte）。DOC の読出し、リフレッシュのサイクル、
//!   P2A の読み書きが行を活性化する。追跡は Bend モードのときだけ（`set_bends`）。放電した値は、行の
//!   RA0（A8）が 0 の行で 0、1 の行で 1（真のセルと補のセル）[P][V]。
//! - 波形 RAM のアクセス時間（DR-083、`access`）：CLK を上げすぎると、DOC の E Low の読出しで、間に合わない
//!   チップの bit は、DOC が同じアクセスの頭に AD のバスに出した番地の上位 byte（A8–A15）の bit になる
//!   （NMOS の入力のピンに残る電荷）[P][V]。CAS̄↓ は取り込みの CLK 2 つ前、RAS̄↓ は 3 つ前、データの
//!   セットアップは 100 ns（台帳 §3.5）。P2A の窓（E High）の読み書きは入れない（取り込むラッチのセット
//!   アップが短く、DOC の読出しより後に崩れる）[P][V]。
//! - 試験の記録（`trace`。DR-177）：`Some` の間は、E の周期ごとに E Low の DOC のサイクルと続く E High の窓の
//!   使い道を、68000 のブリッジが DTACK を返したアクセスと一緒に残す（DOC 子基板の HDL の模型 tests/docboard_hdl が
//!   突き合わせに使う）。動きは変えない。

use crate::access::{AccessTime, Path};
use crate::acrtc::T_OUT;
use crate::analog::{ADC_IDLE_CODE, Hold, SigWiring, sh_alpha_q16};
use crate::bend::{BusLines, Wire};
use crate::dram::{Dram, DramEnv};
use crate::fabric::{Access, Dir, PortReply};
use crate::sync::{Family, Line, Reg, SETTLE, Span, SyncFf};
use fc85_chips::es5503::{self, Es5503, Slot, WaveBus};
use fc85_core::time::{Clock, PERIOD_8M, PERIOD_16M, PERIOD_DOC_E, SLOT, Time, UNITS_PER_SECOND};
use serde::{Deserialize, Serialize};

/// 波形 RAM の大きさ（HM4864A×8。DR-031 (4)）。
pub const WAVE_BYTES: usize = 0x10000;

/// 4164 のリフレッシュの単位の数（RA0–RA6）。
pub const WAVE_REFRESH_GROUPS: usize = 128;

/// DOC の CLK の最長の周期（外部クロックのジャンパ。1000 秒＝0.001 Hz）。これより遅い値は切り詰める。
/// 時刻の桁あふれを防ぐためで、回路の値ではない。
pub const DOC_CLK_MAX: Time = 1000 * UNITS_PER_SECOND;

/// 子基板のバスのテストピン（仕様書 §11 のベンド点「DOC波形RAMの線」、DR-034 (1)）。
///
/// A のバス（A0–A7）と AD のバス（A8/D0–A15/D7）の線 k ごとに、そのまま、GND・+5 V への固定、同じバスの
/// ほかの線との入替え、浮かせを選ぶ。どれも、その線を通る転送の受け手の側で数える：受け手の線 k に
/// `Wire::Line(n)` なら送り手の線 n の値が来る（DR-063 と同じ）[P]。浮かせた線は、通るたびに 16 bit の
/// LFSR で値を決める [P]。実機の値は不定 [V]。
#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocLines {
    /// A のバスの線 k（DOC のピン A k）に来るもの。
    pub a: [Wire; 8],
    /// AD のバスの線 k（DOC のピン A(8＋k)/D k）に来るもの。
    pub ad: [Wire; 8],
    /// 浮かせた線の値（16 bit の LFSR）。
    noise: u16,
}

impl Default for DocLines {
    fn default() -> Self {
        let line = |k: u8| Wire::Line(k);
        Self {
            a: std::array::from_fn(|k| line(k as u8)),
            ad: std::array::from_fn(|k| line(k as u8)),
            noise: 0xACE1,
        }
    }
}

impl DocLines {
    /// 手を加えていないか。
    pub fn is_normal(&self) -> bool {
        let same = |v: &[Wire; 8]| v.iter().enumerate().all(|(k, w)| *w == Wire::Line(k as u8));
        same(&self.a) && same(&self.ad)
    }

    fn noise_bit(&mut self) -> u8 {
        let b = (self.noise & 1) as u8;
        self.noise >>= 1;
        if b != 0 {
            self.noise ^= 0xB400;
        }
        b
    }

    fn route(&mut self, ad: bool, v: u8) -> u8 {
        let mut out = 0;
        for k in 0..8 {
            let w = if ad { self.ad[k] } else { self.a[k] };
            let b = match w {
                Wire::Line(n) => (v >> n) & 1,
                Wire::Low => 0,
                Wire::High => 1,
                Wire::Float => self.noise_bit(),
            };
            out |= b << k;
        }
        out
    }

    /// A のバスを通った値（受け手が見る値）。
    pub fn a(&mut self, v: u8) -> u8 {
        self.route(false, v)
    }

    /// AD のバスを通った値（受け手が見る値）。
    pub fn ad(&mut self, v: u8) -> u8 {
        self.route(true, v)
    }

    /// `A3=0,A4=A5,A5=A4,D7=1,A9=Z` の形を読む。左がピン、右が `0`（GND）・`1`（+5 V）・`Z`（浮かせ）か、
    /// 同じバスの線の名前。A0〜A7 が A のバス、A8〜A15 と D0〜D7 が AD のバス（A8 と D0 は同じピン）。
    /// `normal` は手を加えていない形に戻す。
    pub fn parse(&mut self, spec: &str) -> Result<(), String> {
        for item in spec.split(',').map(str::trim).filter(|s| !s.is_empty()) {
            if item.eq_ignore_ascii_case("normal") {
                *self = Self {
                    noise: self.noise,
                    ..Self::default()
                };
                continue;
            }
            let (pin, src) = item
                .split_once('=')
                .ok_or_else(|| format!("「ピン=つなぎ先」の形でない: {item}"))?;
            let (ad, k) = Self::pin(pin)?;
            let w = match src.trim().to_ascii_uppercase().as_str() {
                "0" => Wire::Low,
                "1" => Wire::High,
                "Z" => Wire::Float,
                s => {
                    let (ad2, m) = Self::pin(s)?;
                    if ad2 != ad {
                        return Err(format!("ほかのバスの線にはつなげない: {item}"));
                    }
                    Wire::Line(m)
                }
            };
            if ad {
                self.ad[usize::from(k)] = w;
            } else {
                self.a[usize::from(k)] = w;
            }
        }
        Ok(())
    }

    /// ピンの名前から（AD のバスか、線の番号）。
    fn pin(s: &str) -> Result<(bool, u8), String> {
        let s = s.trim().to_ascii_uppercase();
        let mut c = s.chars();
        let kind = c.next();
        let num = c.as_str().parse::<u8>().ok();
        match (kind, num) {
            (Some('A'), Some(n)) if n < 8 => Ok((false, n)),
            (Some('A'), Some(n)) if n < 16 => Ok((true, n - 8)),
            (Some('D'), Some(n)) if n < 8 => Ok((true, n)),
            _ => Err(format!("DOC のピンの名前でない（A0〜A15・D0〜D7）: {s}")),
        }
    }
}

/// P2A の番地の行（U49）と、A のバスを通った列から、波形 RAM の添字。
fn wave_index(addr: u16, col: u8) -> usize {
    usize::from(addr & 0xFF00) | usize::from(col)
}

/// 波形 RAM の行 `row` を活性化する（4164 の RAS̄）。崩れるセルがあれば、同じまとまり（RA0–RA6 が同じ
/// 2 行）の 512 byte を放電した値にする（DR-072）。
fn activate_row(wave: &mut [u8], dram: &mut Dram, row: u8, now: Time) {
    let g = usize::from(row & 0x7F);
    if let Some(p) = dram.activate(g, now) {
        let env = dram.env();
        for r in [g, g | 0x80] {
            // RA0 で真のセルと補のセル [P][V]
            let discharged = if r & 1 == 0 { 0x00 } else { 0xFF };
            let base = r << 8;
            for (i, w) in wave[base..base + 0x100].iter_mut().enumerate() {
                *w = env.decay_byte(*w, 0, (base + i) as u32, p, discharged);
            }
        }
    }
}

/// E の同期化の FF の番号（`sync` の擬似乱数と個体のばらつきの鍵）。
const ID_E1: u32 = 0x0D0C_0001;
const ID_E2: u32 = 0x0D0C_0002;
/// E の立下りを使う登録：68000 への DTACK、預かりを空ける、窓を取る（P2A と HACK。DR-089）。
const ID_USERS: [u32; 3] = [0x0D0C_0010, 0x0D0C_0011, 0x0D0C_0012];

/// E の同期化：1 段目は 74ALS74、2 段目は P2A の登録（DR-088）。
fn e_sync() -> [SyncFf; 2] {
    [
        SyncFf::new(Family::Als, ID_E1),
        SyncFf::new(Family::Pal, ID_E2),
    ]
}

fn e_users() -> [Reg; 3] {
    ID_USERS.map(|id| Reg::new(Family::Pal, id))
}

fn e_span() -> Span {
    sync_span(&e_sync(), &e_users())
}

fn sync_span(syn: &[SyncFf; 2], users: &[Reg; 3]) -> Span {
    Span::of(syn.iter().map(|s| &s.reg).chain(users))
}

/// `run_idle` で、落ち着いた同期化の 2 段から E が 1 度変わったときの 2 段の変わり方（DR-140）。時刻は E の縁
/// からの差。
#[derive(Clone, Copy)]
struct Settled {
    /// E の縁の 16 MHz の縁に対する位相。
    phase: Time,
    /// `calm_at` になった 16 MHz の縁。
    calm: Time,
    /// 2 段の出力が変わった時刻。
    d: [Time; 2],
}

/// `run_idle` が覚えた写し（向きごと。DR-140）。状態ではないので、保存せず、比べるときも数えない。
/// 判定点と段の飛ばしを変えたら（`set_sync`）捨てる。
#[derive(Clone, Copy, Default)]
struct Memo([Option<Settled>; 2]);

impl PartialEq for Memo {
    fn eq(&self, _: &Self) -> bool {
        true
    }
}

impl Eq for Memo {}

impl std::fmt::Debug for Memo {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("Memo")
    }
}

fn busy_default() -> Time {
    Time::MAX
}

/// 68000 の DOC の窓。
pub const HOST_BASE: u32 = 0x21_0000;
pub const HOST_LAST: u32 = 0x21_01FF;

/// 68000 の番地とデータストローブから、DOC のレジスタの番号を出す。上位バイトレーン（UDS だけ）の
/// 偶数番地でなければ `None`（DTACK を返さない。仕様書 §05、台帳 ES5503.md §2 の注意 4）。
pub fn host_register(addr: u32, uds: bool, lds: bool) -> Option<u8> {
    if !(HOST_BASE..=HOST_LAST).contains(&addr) || addr & 1 != 0 || !uds || lds {
        return None;
    }
    Some(((addr - HOST_BASE) >> 1) as u8)
}

/// P2A とブリッジの段。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
enum Stage {
    /// 預かっているアクセスがない。
    #[default]
    Idle,
    /// 預かった。同期化した E の立下りを待つ。
    Wait,
    /// 次の E High の窓を取った。
    Claimed,
}

/// P2A がラッチしたアクセス。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct Request {
    write: bool,
    addr: u16,
    data: u8,
    /// ラッチの時刻。
    at: Time,
}

/// ブリッジが取り込んだ 68000 のバスサイクル。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
struct HostReq {
    reg: u8,
    write: Option<u8>,
    /// S0 の立上り。
    s0: Time,
    /// S4 の立上り（CS の登録）。
    at: Time,
}

/// DTACK を返した 68000 の DOC のアクセス。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct HostDone {
    pub reg: u8,
    pub write: Option<u8>,
    /// 読んだ値（D15–D8）。
    pub read: Option<u8>,
    pub s0: Time,
    /// 使った窓の E の立上りと立下り。
    pub rise: Time,
    pub fall: Time,
    /// ブリッジが DTACK を出した時刻（16 MHz の立上り）。
    pub dtack: Time,
    /// 68000 が DTACK を認識したクロックの立下り。
    pub recognized: Time,
    /// 待ちの数（68000 のクロック）。バスサイクルは 4＋waits クロック。
    pub waits: u32,
}

/// 68000 が DTACK を認識する立下りと、待ちの数。DTACK はブリッジの FF から出るので、出た時刻と同じ
/// 立下りには間に合わない（FF の遅れと tASI 20 ns。HD68000.md §2.1 の #47）。
pub fn host_recognize(s0: Time, dtack: Time) -> (Time, u32) {
    let half = PERIOD_8M / 2;
    let s4_end = s0 + 2 * PERIOD_8M + half;
    let mut f = dtack / PERIOD_8M * PERIOD_8M + half;
    if f <= dtack {
        f += PERIOD_8M;
    }
    let f = f.max(s4_end);
    (f, ((f - s4_end) / PERIOD_8M) as u32)
}

/// 68000 のブリッジ。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Serialize, Deserialize)]
struct Bridge {
    /// 始まった、まだ S4 の来ていないサイクル。
    queued: Option<HostReq>,
    stage: Stage,
    req: Option<HostReq>,
    /// 取った窓に E が上がった。
    owned: bool,
    /// 窓が済んだ：読んだ値と E の立下りの時刻。
    op: Option<(Option<u8>, Time)>,
    /// バスエラーで終わったサイクルの窓。DTACK を出さない。
    discard: bool,
    done: Option<HostDone>,
}

/// DOC が訪れたオシレータの読出し（記録）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct OscRead {
    pub n: u8,
    pub addr: u32,
    pub wave: u8,
}

/// P2A が使った窓（記録）。
#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct Window {
    /// P2A がアクセスをラッチした時刻。
    pub latched: Time,
    /// E の立上りと立下りの時刻。
    pub rise: Time,
    pub fall: Time,
    pub write: bool,
    pub addr: u16,
    pub data: u8,
}

/// E High の窓の使い道（記録。DR-177）。読出しの値は窓の終わり（E の立下り）で入る。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum HighUse {
    /// 窓なし：CAS̄ を止め、RAS̄ だけで U49 の行を活性化する。
    Idle {
        row: u8,
    },
    /// P2A の書込み・読出し（読んだ値）。
    P2aWrite {
        addr: u16,
        data: u8,
    },
    P2aRead {
        addr: u16,
        data: u8,
    },
    /// 68000 のブリッジの書込み・読出し（DOC のレジスタの番号と値）。
    HostWrite {
        reg: u8,
        data: u8,
    },
    HostRead {
        reg: u8,
        data: u8,
    },
}

/// E の 1 周期の記録（DR-177）。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct DocCycle {
    /// E の立下り（E Low の頭）。
    pub fall: Time,
    /// E Low の DOC のサイクル。
    pub slot: Slot,
    /// リフレッシュの行（`Slot::Refresh` のとき。ほかは 0）。
    pub refresh_row: u8,
    /// 出力段のピン（CSTRB̄、CA3–CA0、SIG）。DR-264。
    pub strobe: bool,
    pub channel: u8,
    pub sig: i32,
    /// 続く E High の窓（E が上がる前は `None`）。
    pub high: Option<HighUse>,
}

/// 試験の記録（DR-177）。
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct DocTrace {
    pub cycles: Vec<DocCycle>,
    /// 68000 のブリッジが DTACK を返したアクセス（順に）。
    pub host: Vec<HostDone>,
}

#[derive(Clone, Debug, PartialEq, Eq, Serialize, Deserialize)]
pub struct DocBoard {
    pub doc: Es5503,
    pub wave: Vec<u8>,
    /// E の立下り（DOC サイクルの頭）。
    fall: Clock,
    /// 今のサイクルの E の立上りがまだか。
    rise_pending: bool,
    e: Line,
    /// E の同期化の FF（16 MHz。74ALS74 と P2A の登録）。
    #[serde(default = "e_sync")]
    syn: [SyncFf; 2],
    /// 同期化した E の立下りを使う登録の判定点。
    #[serde(default = "e_users")]
    users: [Reg; 3],
    /// 1 段目（74ALS74）を飛ばす（ベンド点「同期化の段」。ソケットで D と Q をつなぐ）。
    #[serde(default)]
    skip_first: bool,
    /// 3 つの登録が E の立下りの見方で食い違った縁の数。
    #[serde(default)]
    pub sync_splits: u64,
    /// 判定点の範囲（`syn` と `users`）。
    #[serde(default = "e_span")]
    span: Span,
    /// `run_idle` が覚えた、E の縁の後の 2 段の変わり方（DR-140）。
    #[serde(skip)]
    memo: Memo,
    /// E が最後に変わってから `SETTLE` 後。これより後の縁では、どの段も E と同じ値で、立下りはない。
    #[serde(default = "busy_default")]
    busy_until: Time,
    stage: Stage,
    /// Fabric が始めた、まだラッチしていないアクセス（Fabric は待っている）。
    queued: Option<Request>,
    /// 預かっているアクセス。
    req: Option<Request>,
    /// 取った窓に E が上がった。
    owned: bool,
    /// 窓のアクセスが済んだ（読んだ値）。
    op_done: Option<u8>,
    /// U49（P2A の行の番地のラッチ）の値。P2A の窓のない E High にも、DOC の RAS̄ でこの行を活性化する
    /// （子基板は E High の窓の外で CAS̄ だけを止める。DR-172）。
    #[serde(default)]
    u49: u8,
    /// 打ち切った後で、答えを捨てる。
    discard: bool,
    reply: Option<u16>,
    /// このスロットで `reply` が来た 16 MHz の縁（0〜3 が q0〜q3）。q1〜q3 なら P2A が預かり、次のスロットに
    /// 数える（DR-091）。
    #[serde(default)]
    reply_edge: u8,
    /// U50（74LS377。LCLK、/EN ＝ P2R）の値。P2A の窓の書込みはこの値を書く（DR-177）。
    #[serde(default)]
    u50: u8,
    /// 次のスロットの P2R で U50 が取る値（答えが q1〜q3 の縁に来た。打ち切りで P2R が出なければ取らない）。
    #[serde(default)]
    u50_next: Option<u8>,
    /// IRQ̄ の今の値が見える時刻：最後に変わった E の立下りのあるスロットの終わり（DR-265）。
    #[serde(default)]
    irq_from: Time,
    /// DOC のサイクルの数。
    pub cycles: u64,
    /// 最後に訪れたオシレータの読出しと、最後の SIG±。
    pub last_osc: Option<OscRead>,
    pub last_sig: i32,
    /// 出力段のサンプルホールド（CA3–CA0 のチャネルごと。CSTRB で SIG を取る）と、DOC のサイクルごとの和
    /// （音声の出力が平均をとる）。DR-054。
    pub chan: [i32; 16],
    pub chan_sum: [i64; 16],
    pub chan_cycles: u32,
    /// P2A が最後に使った窓。
    pub last_window: Option<Window>,
    /// P2A が使った窓の数。
    pub windows: u64,
    bridge: Bridge,
    /// 68000 が使った窓の数。
    pub host_windows: u64,
    /// SIG± の配線（DR-011 のジャンパ。仕様書 §11 のベンド点「DOC 出力の片側」）。Bend の切り替えはここ。
    #[serde(default)]
    pub sig_wiring: SigWiring,
    /// アナログの S/H が 1 回の CSTRB で差を縮める割合（Q16）。CLK の周期で決まる（analog.rs）。
    #[serde(default = "default_sh_alpha")]
    sh_alpha: u32,
    /// アナログの S/H 16 個の値（SIG± の差の半分の単位×65536。analog.rs の `doc_volts_per_unit`）。
    #[serde(default)]
    sh: [i64; 16],
    /// S/H の偶数（L）・奇数（R）の和の、時間の積分（LINE OUT の入力）。
    #[serde(default)]
    sh_sum: [Hold; 2],
    /// 子基板のバスのテストピン（Bend モードで手を加えているときだけ。`set_bends`）。
    #[serde(default)]
    lines: Option<DocLines>,
    /// 波形 RAM の保持の追跡（Bend モードのときだけ。DR-072）。
    #[serde(default = "wave_dram")]
    dram: Dram,
    /// DOC の読出しの間に合わない bit（CLK の周期と、`dram` の個体と温度で決める。DR-083）。
    #[serde(default)]
    wave_time: AccessTime,
    /// 試験の記録（DR-177）。既定は `None`。
    #[serde(skip)]
    pub trace: Option<DocTrace>,
    /// DOC の CA0〜CA3（出力段のマルチプレクサの番地）の線のベンド（`docca`、DR-225）。手を加えていなければ
    /// `None`。
    #[serde(default)]
    ca_lines: Option<Box<BusLines>>,
}

/// ベンドした CA の線を通す（熱い道に入れない）。
#[cold]
#[inline(never)]
fn bent_channel(l: &mut BusLines, ca: u8) -> usize {
    (l.route(u32::from(ca & 15)) & 15) as usize
}

fn default_sh_alpha() -> u32 {
    sh_alpha_q16(PERIOD_8M)
}

fn wave_dram() -> Dram {
    Dram::new(WAVE_REFRESH_GROUPS)
}

impl Default for DocBoard {
    fn default() -> Self {
        Self::new()
    }
}

/// DOC が E Low に見る波形 RAM：A のバスの列の番地、AD のバスの行の番地とデータ、4164 の行の活性化、
/// アクセス時間（DR-083）。
struct WaveRam<'a> {
    wave: &'a mut [u8],
    lines: Option<&'a mut DocLines>,
    dram: &'a mut Dram,
    time: &'a mut AccessTime,
    now: Time,
}

impl WaveBus for WaveRam<'_> {
    #[inline]
    fn read_wave(&mut self, addr: u32) -> u8 {
        // BS（bit 16）はつながない
        let addr = addr as u16;
        // 間に合わない bit は、DOC が AD のバスに出した A8–A15 の電荷が残る（DR-083）[P][V]
        let high = || (addr >> 8) as u8;
        if self.lines.is_none() && !self.dram.tracking() {
            return self.time.read8(self.wave[usize::from(addr)], high);
        }
        let (row, col) = match self.lines.as_mut() {
            Some(l) => (l.ad((addr >> 8) as u8), l.a(addr as u8)),
            None => ((addr >> 8) as u8, addr as u8),
        };
        activate_row(self.wave, self.dram, row, self.now);
        let v = self.wave[(usize::from(row) << 8) | usize::from(col)];
        let v = self.time.read8(v, high);
        match self.lines.as_mut() {
            Some(l) => l.ad(v),
            None => v,
        }
    }

    fn refresh(&mut self, row: u8) {
        if !self.dram.tracking() {
            return;
        }
        let row = match self.lines.as_mut() {
            Some(l) => l.ad(row),
            None => row,
        };
        activate_row(self.wave, self.dram, row, self.now);
    }
}

impl DocBoard {
    /// 電源投入時。波形 RAM は 0 [V]。A/D の入力は、A/D の段の中央（Audio IN に何もないときの値。DR-129）。
    pub fn new() -> Self {
        let mut doc = Es5503::new();
        doc.set_ad_input(ADC_IDLE_CODE);
        Self {
            doc,
            wave: vec![0; WAVE_BYTES],
            fall: Clock::new(PERIOD_DOC_E, 0),
            rise_pending: false,
            e: Line::default(),
            syn: e_sync(),
            users: e_users(),
            skip_first: false,
            sync_splits: 0,
            span: e_span(),
            memo: Memo::default(),
            busy_until: 0,
            stage: Stage::Idle,
            queued: None,
            req: None,
            owned: false,
            op_done: None,
            u49: 0,
            discard: false,
            reply: None,
            reply_edge: 0,
            u50: 0,
            u50_next: None,
            irq_from: 0,
            cycles: 0,
            last_osc: None,
            last_sig: 0,
            chan: [0; 16],
            chan_sum: [0; 16],
            chan_cycles: 0,
            last_window: None,
            windows: 0,
            bridge: Bridge::default(),
            host_windows: 0,
            sig_wiring: SigWiring::Both,
            sh_alpha: default_sh_alpha(),
            sh: [0; 16],
            sh_sum: [Hold::default(); 2],
            lines: None,
            dram: wave_dram(),
            wave_time: AccessTime::default(),
            trace: None,
            ca_lines: None,
        }
    }

    /// DOC の CA0〜CA3 の線（DR-225。`None` は何もつながない）。出力段のマルチプレクサが受ける番地だけが
    /// 変わり、DOC のレジスタの CA は変わらない。
    pub fn set_ca_lines(&mut self, lines: Option<BusLines>) {
        self.ca_lines = lines.map(Box::new);
    }

    /// CA の線をベンドしたときのストローブ（熱い道に入れない）。
    #[cold]
    #[inline(never)]
    fn bent_strobe(&mut self, t: Time, tick: &fc85_chips::es5503::Tick) {
        let Some(l) = self.ca_lines.as_deref_mut() else {
            return;
        };
        let c = bent_channel(l, tick.channel);
        self.chan[c] = tick.sig;
        if let Slot::Osc { n, .. } = tick.slot {
            self.sample_hold(t, c, tick.sig, n);
        }
    }

    /// Bend モードの設定を入れる（`System::apply_bends`）。`bend` が `None` なら工場出荷：テストピンに
    /// 何もつながず、波形 RAM の追跡をやめ、DOC のレジスタの保持は個体 0・25 °C。`Some` なら、テストピン
    /// （`DocLines`）と、DRAM の個体と温度（`dram`。DOC のレジスタの保持にも同じ値を使う [P]）を入れ、
    /// 波形 RAM の追跡を始める（`now` にどの行もリフレッシュしたとみなす）。
    pub fn set_bends(&mut self, bend: Option<(&DocLines, DramEnv)>, now: Time) {
        let env = bend.map_or(DramEnv::default(), |b| b.1);
        self.lines = bend.and_then(|(l, _)| (!l.is_normal()).then(|| l.clone()));
        self.dram.set_env(env);
        if bend.is_some() {
            self.dram.start(now);
        } else {
            self.dram.stop();
        }
        self.doc.set_retention(env.unit, env.temp_c);
        self.wave_time.set(Path::Wave, self.fall.period() / 8, env);
    }

    /// 波形 RAM の読出しの間に合わなさ（DR-083）。
    pub fn wave_time(&self) -> &AccessTime {
        &self.wave_time
    }

    /// 子基板のバスのテストピン（手を加えていなければ `None`）。
    pub fn lines(&self) -> Option<&DocLines> {
        self.lines.as_ref()
    }

    /// 波形 RAM の保持を追跡しているか（Bend モード）。
    pub fn tracking(&self) -> bool {
        self.dram.tracking()
    }

    /// 68000 のバスサイクルを始める（`host_register` で番号を出した後）。`s0` は S0 の立上りで、次に
    /// 進めるスロットの頭より前にしない。書込みは `write` に D15–D8。
    pub fn host_begin(&mut self, s0: Time, reg: u8, write: Option<u8>) {
        debug_assert!(s0.is_multiple_of(PERIOD_8M));
        debug_assert!(self.bridge.queued.is_none() && self.bridge.stage == Stage::Idle);
        self.bridge.queued = Some(HostReq {
            reg,
            write,
            s0,
            at: s0 + 2 * PERIOD_8M,
        });
    }

    /// DTACK を返したアクセス。
    pub fn host_poll(&mut self) -> Option<HostDone> {
        self.bridge.done.take()
    }

    /// ブリッジの窓の時間切れ（DR-079。DTACK で終わる）でサイクルが終わった。窓を取る前なら取り消す。E が
    /// 上がった後なら、書込みは DOC に届き、読んだ値は捨てる（0xE0・0xE2 の読出しの副作用は起きる）[V]。
    /// 回路（HACK）は窓を取った後なら E の前でも窓を使い、窓の番号とデータは 68000 のバスをそのまま通す。
    /// その差は OI-104。
    pub fn host_abort(&mut self) {
        let b = &mut self.bridge;
        b.queued = None;
        b.done = None;
        if b.owned || b.op.is_some() {
            b.discard = true;
        } else {
            b.stage = Stage::Idle;
            b.req = None;
        }
    }

    /// ブリッジがサイクルを持っているか。
    pub fn host_busy(&self) -> bool {
        self.bridge.queued.is_some() || self.bridge.stage != Stage::Idle
    }

    /// E の立下りの位相（既定は 0）。`now` は次に進めるスロットの頭。
    pub fn set_phase(&mut self, now: Time, units: Time) {
        let p = self.fall.period();
        self.fall.set_next(now + units % p);
        self.settle(now);
    }

    /// 次の E の立下りから、`now` の E のレベルと同期化の FF を決める（位相を決めた直後に、偽の縁を
    /// 見ず、本当の縁を落とさないため）。
    fn settle(&mut self, now: Time) {
        let high = self.fall.next() - now <= self.fall.period() / 2;
        self.e = Line::steady(high, now);
        self.rise_pending = !high;
        for s in &mut self.syn {
            s.settle(high, now);
        }
        self.busy_until = now + SETTLE;
    }

    /// E の同期化の FF の個体と温度（DR-072 の `dram unit`・`dram temp`）と、1 段目を飛ばすか（ベンド点
    /// 「同期化の段」）。通常モードは個体 0・25 °C、2 段（DR-088）。
    pub fn set_sync(&mut self, env: DramEnv, skip_first: bool) {
        for s in &mut self.syn {
            s.reg.set_env(env);
        }
        for r in &mut self.users {
            r.set_env(env);
        }
        self.skip_first = skip_first;
        self.span = sync_span(&self.syn, &self.users);
        self.memo = Memo::default();
    }

    /// E の同期化の FF が普通の遅れより長くかかった回数（[1 段目, 2 段目]）。
    pub fn sync_meta(&self) -> [u64; 2] {
        [self.syn[0].meta, self.syn[1].meta]
    }

    /// DOC の CLK の周期（既定は 8 MHz。外部クロックのジャンパ。DR-035）。E の周期はその 8 倍。
    /// 次の E の立下りは変えない。`DOC_CLK_MAX` より長い周期は切り詰める。波形 RAM の読出しの間に合わない
    /// bit も決め直す（DR-083）。
    pub fn set_clock_period(&mut self, clk: Time) {
        let clk = clk.clamp(1, DOC_CLK_MAX);
        self.fall.set_period(8 * clk);
        self.doc.set_cycle_time(8 * clk);
        self.sh_alpha = sh_alpha_q16(clk);
        self.wave_time.set(Path::Wave, clk, self.dram.env());
    }

    /// Fabric への答え。
    pub fn port_reply(&mut self) -> PortReply {
        match self.reply.take() {
            Some(v) => PortReply::Done(v),
            None => PortReply::Wait,
        }
    }

    /// このスロットの答えが来た 16 MHz の縁（0〜3 が q0〜q3。答えがなければ 0）。
    pub fn reply_edge(&self) -> u8 {
        self.reply_edge
    }

    /// 打ち切り（時間切れ、STOP）。
    pub fn abort(&mut self) {
        self.reply = None;
        // 次のスロットに数える答え：打ち切り（q3 の ABQ）で P2R が出ないので、U50 は取らない。預かった書込みは
        // 窓で前の U50 の値を書く（DR-177）
        self.u50_next = None;
        // 待たせているアクセス：取り消す。預かっているもの（前の書込み）はそのまま
        if self.queued.take().is_some() {
            return;
        }
        // 預かった読出し：窓を取っていれば、E が上がる前でも捨てる段に入り、窓を使ってから空く（P2A の式。
        // P2A は E の立上りを知らない。DR-110）
        if self.req.is_some_and(|r| !r.write) {
            if self.stage == Stage::Claimed {
                self.discard = true;
            } else {
                self.stage = Stage::Idle;
                self.req = None;
            }
        }
    }

    /// P2A の段の 2 bit（S1・S0。DR-089、fabric_logic.py の spec_p2a と同じ）：0b00 空き、0b01 窓を待つ、
    /// 0b11 窓を取った、0b10 取った読出しを捨てる。
    pub fn p2a_state(&self) -> u8 {
        match self.stage {
            Stage::Idle => 0b00,
            Stage::Wait => 0b01,
            Stage::Claimed if self.discard => 0b10,
            Stage::Claimed => 0b11,
        }
    }

    /// IRQ̄ の今の値が、時刻 `t` にはまだ見えないか（DR-265）。
    pub fn irq_later_than(&self, t: Time) -> bool {
        self.irq_from > t
    }

    /// 預かっているアクセスがあるか（書込みの窓がまだ）。
    pub fn busy(&self) -> bool {
        self.stage != Stage::Idle
    }

    /// `t0` から 1 スロット進める。`starting` は、このスロットで始まる port 2 のアクセス。
    pub fn run_slot(&mut self, t0: Time, starting: Option<&Access>) {
        let end = t0 + SLOT;
        // 子基板を後から挿した（試験の設定）：位相を保って今のスロットまで飛ばす
        let p = self.fall.period();
        if self.fall.next() + p < t0 {
            let skip = (t0 - self.fall.next()) / p * p;
            self.fall.set_next(self.fall.next() + skip);
            self.settle(t0);
        }
        if let Some(a) = starting {
            self.queued = Some(Request {
                write: a.dir == Dir::Write,
                addr: a.addr,
                data: a.data as u8,
                at: t0 + T_OUT,
            });
        }
        self.reply_edge = 0;
        // 前のスロットの q1〜q3 の縁で来た答え：このスロットの P2R で、U50 が LCLK に FD を取る
        if let Some(v) = self.u50_next.take() {
            self.u50 = v;
        }
        // 16 MHz の 4 つの縁と E の縁を時刻の順に。同じ時刻なら E の縁を先にする（FF はセットアップの分だけ
        // 前の値を取る）。次の E の縁は E の縁でだけ変わる
        let mut e = self.next_e_edge();
        // P2A もブリッジも何も持っていなければ、16 MHz の縁で変わるのは同期化の FF だけ（E の縁でも持つものは
        // できない）。FF が E に追いついた後の縁は何もしないので呼ばない。E の縁のないスロットは丸ごと飛ばす
        let idle = self.idle();
        if idle && e.0 >= end && self.calm_at(t0) {
            return;
        }
        for q in 0..4 {
            let f = t0 + q * PERIOD_16M;
            while e.0 <= f {
                self.e_edge(e.0, e.1);
                e = self.next_e_edge();
            }
            if idle && self.quiet_at(f) {
                continue;
            }
            let had = self.reply.is_some();
            self.ff_edge(f);
            if let (false, Some(v)) = (had, self.reply) {
                self.reply_edge = q as u8;
                // 答えのスロットの FD：この縁でラッチした書込みなら Fabric が出したデータ、ほかは読出しの答えで
                // U58 が出した値
                let fd = match self.req {
                    Some(r) if r.write && r.at == f => r.data,
                    _ => v as u8,
                };
                // U50 が FD を取るのは P2R の出たスロットの LCLK（q2）。窓の E の立上りはそれより後（fabric.md
                // §08）なので、q0 の縁の答えはここで、q1〜q3 は次のスロットの頭で入れる
                if q == 0 {
                    self.u50 = fd;
                } else {
                    self.u50_next = Some(fd);
                }
            }
        }
        while e.0 < end {
            self.e_edge(e.0, e.1);
            e = self.next_e_edge();
        }
    }

    /// 後でまとめて進めてよいか（DR-134）：P2A もブリッジも何も持たず、Fabric への答えも残っていない。この間、
    /// `starting` のないスロットの `run_slot` は外の何も見ず、外から見えるものも変えない（DOC の割込みと
    /// 出力の段を除く。それは見る側が先に進める）。
    #[inline]
    pub fn can_defer(&self) -> bool {
        self.idle() && self.reply.is_none()
    }

    /// `can_defer` の間の、`from` から `to` の前までのスロット（頭が SLOT の倍数ずつ）を、`starting` なしの
    /// `run_slot` と同じに進める。スロットに分けず、16 MHz の縁と E の縁を時刻の順に見る：E の縁は、それより
    /// 後の最初の 16 MHz の縁の前に処理する（`run_slot` がスロットの終わりに処理するものも、次の縁の前）。
    /// 何も持っていないので、16 MHz の縁で変わるのは同期化の FF だけで、FF が E に追いついた後は次の E の縁の
    /// 後まで飛ばす。
    pub fn run_idle(&mut self, from: Time, to: Time) {
        debug_assert!(self.can_defer());
        if from >= to {
            return;
        }
        // 1 つ目のスロットはそのまま（子基板を後から挿したときの飛ばし）。その後は E の縁がスロットの頭より
        // 前に残らない
        self.run_slot(from, None);
        let mut f = from + SLOT;
        let mut e = self.next_e_edge();
        // 落ち着いた 2 段から E が変わったときの 2 段の変わり方は、16 MHz の縁に対する E の縁の位相と向きで
        // 決まる（どの縁でも `Span::clean` の道を通るとき）。向きごとに 1 度確かめて覚え、同じ位相の後の
        // 縁では 16 MHz の縁を見ずに写す（DR-140）。`rec` は確かめている縁
        let mut rec: Option<(Time, bool)> = None;
        while f < to {
            if self.calm_at(f) {
                if let Some((te, rising)) = rec.take()
                    && let Some(s) = self.settled_after(te, rising, f)
                {
                    self.memo.0[usize::from(rising)] = Some(s);
                }
                // 次の E の縁までの 16 MHz の縁はどれも何もしない
                if e.0 >= to {
                    break;
                }
                f = f.max(e.0.div_ceil(PERIOD_16M) * PERIOD_16M);
                if f >= to {
                    break;
                }
                let (te, rising) = e;
                if self.e.level != rising && self.settled(te) {
                    // 確かめた区間（`te` から `calm` まで）が `to` の前に収まり、その間に次の E の縁がなければ写す
                    let m = self.memo.0[usize::from(rising)]
                        .filter(|m| te % PERIOD_16M == m.phase && te + m.calm <= to);
                    self.e_edge(te, rising);
                    e = self.next_e_edge();
                    match m {
                        Some(m) if e.0 >= te + m.calm => {
                            self.syn[0].set_q(rising, te + m.d[0]);
                            self.syn[1].set_q(rising, te + m.d[1]);
                            f = e.0.div_ceil(PERIOD_16M) * PERIOD_16M;
                            continue;
                        }
                        _ => rec = Some((te, rising)),
                    }
                }
            }
            while e.0 <= f {
                if rec.is_some_and(|r| r.0 != e.0) {
                    // 落ち着く前に次の E の縁が来た
                    rec = None;
                }
                self.e_edge(e.0, e.1);
                e = self.next_e_edge();
            }
            // P2A もブリッジも何も持っていないので、`ff_edge` の残り（立下りで動く段）は何もしない
            if !self.quiet_at(f) {
                if rec.is_some() && !self.clean_at(f) {
                    rec = None;
                }
                self.sync_step(f);
            }
            f += PERIOD_16M;
        }
        while e.0 < to {
            self.e_edge(e.0, e.1);
            e = self.next_e_edge();
        }
    }

    /// `run_idle` で確かめた E の縁（時刻 `te`、立上りか）の後、16 MHz の縁 `calm` で `calm_at` になった
    /// とき、2 段がどちらも 1 度だけ E の値に変わっていれば、その写し（DR-140）。
    fn settled_after(&self, te: Time, rising: bool, calm: Time) -> Option<Settled> {
        let (q0, q1) = (self.syn[0].q(), self.syn[1].q());
        let once = |q: Line| q.level == rising && q.prev != rising && q.from == q.at && q.at > te;
        (once(q0) && once(q1)).then(|| Settled {
            phase: te % PERIOD_16M,
            calm: calm - te,
            d: [q0.at - te, q1.at - te],
        })
    }

    /// 縁 `t` で `sync_step` が `Span::clean` の道を通るか。
    #[inline]
    fn clean_at(&self, t: Time) -> bool {
        let sp = self.span;
        sp.clean(t, &self.e).is_some()
            && sp.clean(t, &self.syn[0].q()).is_some()
            && sp.clean(t, &self.syn[1].q()).is_some()
    }

    /// P2A もブリッジも、持っているアクセスも待たせているアクセスもない（窓を取っていなければ `owned` もない）。
    #[inline]
    fn idle(&self) -> bool {
        self.stage == Stage::Idle
            && self.queued.is_none()
            && self.bridge.stage == Stage::Idle
            && self.bridge.queued.is_none()
    }

    /// 16 MHz の縁 `t` で、同期化の FF がどれも値を変えず、立下りもない。
    #[inline]
    fn quiet_at(&self, t: Time) -> bool {
        self.calm_at(t) || self.unseen(t)
    }

    /// `quiet_at` のうち、次の E の縁までの後の縁でも成り立つもの。
    #[inline]
    fn calm_at(&self, t: Time) -> bool {
        t >= self.busy_until || self.settled(t)
    }

    /// 次の E の縁の時刻と、立上りか（立上りは、待っていれば次の立下りの半周期前）。
    #[inline]
    fn next_e_edge(&self) -> (Time, bool) {
        let fall = self.fall.next();
        if self.rise_pending {
            (fall.saturating_sub(self.fall.period() / 2), true)
        } else {
            (fall, false)
        }
    }

    /// E の縁。
    fn e_edge(&mut self, t: Time, rising: bool) {
        if rising {
            self.rise_pending = false;
            self.e.set(true, t);
            self.busy_until = t + SETTLE;
            if self.bridge.stage == Stage::Claimed {
                self.bridge.owned = true;
            }
            if self.stage == Stage::Claimed {
                self.owned = true;
                if let Some(r) = self.req.filter(|r| r.write) {
                    // 列の番地（U48）は A のバス、データ（U50）は AD のバスを通る。行（U49）は通らない
                    let (i, v) = match self.lines.as_mut() {
                        Some(l) => (wave_index(r.addr, l.a(r.addr as u8)), l.ad(self.u50)),
                        None => (usize::from(r.addr), self.u50),
                    };
                    activate_row(&mut self.wave, &mut self.dram, (r.addr >> 8) as u8, t);
                    self.wave[i] = v;
                }
            } else {
                // P2A の窓でない E High：CAS̄ は止まり、RAS̄ だけで U49 の行を活性化する（DR-172）
                activate_row(&mut self.wave, &mut self.dram, self.u49, t);
            }
            if self.trace.is_some() {
                self.trace_rise();
            }
            return;
        }
        let t = self.fall.take_before(Time::MAX).unwrap_or(t);
        let irq = self.doc.irq();
        // 窓の終わり：読出しの値を取る
        if self.owned {
            self.owned = false;
            if let Some(r) = self.req {
                let v = if r.write {
                    0
                } else {
                    // 列の番地は A のバス、読んだ値（U58 へ）は AD のバスを通る
                    let col = match self.lines.as_mut() {
                        Some(l) => l.a(r.addr as u8),
                        None => r.addr as u8,
                    };
                    activate_row(&mut self.wave, &mut self.dram, (r.addr >> 8) as u8, t);
                    let v = self.wave[wave_index(r.addr, col)];
                    match self.lines.as_mut() {
                        Some(l) => l.ad(v),
                        None => v,
                    }
                };
                if !r.write {
                    self.trace_read(v);
                }
                self.op_done = Some(v);
                self.last_window = Some(Window {
                    latched: r.at,
                    rise: t - self.fall.period() / 2,
                    fall: t,
                    write: r.write,
                    addr: r.addr,
                    data: if r.write { self.u50 } else { v },
                });
                self.windows += 1;
            }
        }
        // 68000 の窓の終わり：レジスタに書くか、読んだ値をラッチする
        if self.bridge.owned {
            self.bridge.owned = false;
            if let Some(r) = self.bridge.req {
                // レジスタの番号（74LS244 から）は A のバス、データ（74LS245 と）は AD のバスを通る
                let reg = match self.lines.as_mut() {
                    Some(l) => l.a(r.reg),
                    None => r.reg,
                };
                let read = match r.write {
                    Some(v) => {
                        let v = match self.lines.as_mut() {
                            Some(l) => l.ad(v),
                            None => v,
                        };
                        self.doc.write(reg, v);
                        None
                    }
                    None => {
                        let v = self.doc.read(reg);
                        let v = match self.lines.as_mut() {
                            Some(l) => l.ad(v),
                            None => v,
                        };
                        self.trace_read(v);
                        Some(v)
                    }
                };
                self.bridge.op = Some((read, t));
                self.host_windows += 1;
            }
        }
        self.e.set(false, t);
        self.busy_until = t + SETTLE;
        self.rise_pending = true;
        // DOC のサイクル：E Low で波形 RAM を読む
        self.cycles += 1;
        let refresh_row = self.doc.refresh_row();
        let tick = self.doc.tick(&mut WaveRam {
            wave: &mut self.wave,
            lines: self.lines.as_mut(),
            dram: &mut self.dram,
            time: &mut self.wave_time,
            now: t,
        });
        if self.doc.irq() != irq {
            self.irq_from = (t / SLOT + 1) * SLOT;
        }
        if let Some(tr) = self.trace.as_mut() {
            tr.cycles.push(DocCycle {
                fall: t,
                slot: tick.slot,
                refresh_row: if tick.slot == Slot::Refresh {
                    refresh_row
                } else {
                    0
                },
                strobe: tick.strobe,
                channel: tick.channel,
                sig: tick.sig,
                high: None,
            });
        }
        if let Slot::Osc { n, addr, wave } = tick.slot {
            self.last_osc = Some(OscRead { n, addr, wave });
        }
        self.last_sig = tick.sig;
        if tick.strobe {
            if self.ca_lines.is_none() {
                let c = usize::from(tick.channel & 15);
                self.chan[c] = tick.sig;
                if let Slot::Osc { n, .. } = tick.slot {
                    self.sample_hold(t, c, tick.sig, n);
                }
            } else {
                self.bent_strobe(t, &tick);
            }
        }
        for (s, &c) in self.chan_sum.iter_mut().zip(&self.chan) {
            *s += i64::from(c);
        }
        self.chan_cycles += 1;
    }

    /// アナログの S/H（CSTRB の Low の間に、チャネル `c` の保持容量を SIG の電圧へ充電する）。
    /// 電流は I± ＝ I_FS×(L/255)×(1/2 ± s/256)。L は音量の特性（`es5503::volume_level`。測った非線形、
    /// 台帳 §4.5）で、s は符号付きの波形の値。両側は差 2×s×L、片側は SIG+ だけで (s＋128)×L
    /// （単位は差の半分）[P][V]。
    fn sample_hold(&mut self, t: Time, c: usize, sig: i32, n: u8) {
        let vol = self.doc.volume(usize::from(n));
        // コアの SIG は波形×音量の単純な掛け算なので、割って波形の値に戻す
        let s = if vol == 0 {
            0
        } else {
            i64::from(sig / i32::from(vol))
        };
        let level = es5503::volume_level(vol);
        let x = match self.sig_wiring {
            SigWiring::Both => 2 * s * level,
            SigWiring::One => (s + 128) * level,
        };
        let d = ((x - self.sh[c]) * i64::from(self.sh_alpha)) >> 16;
        if d != 0 {
            self.sh[c] += d;
            let side = &mut self.sh_sum[c & 1];
            let v = side.value() + d;
            side.set(t, v);
        }
    }

    /// アナログの S/H 16 個の値（analog.rs の単位）。
    pub fn sample_holds(&self) -> &[i64; 16] {
        &self.sh
    }

    /// S/H の割合（Q16）。
    pub fn sh_alpha(&self) -> u32 {
        self.sh_alpha
    }

    /// LINE OUT：前に取り出してから `to` までの、S/H の偶数（L）・奇数（R）の和の積分（値×時刻の単位）。
    pub fn take_line(&mut self, to: Time) -> [i64; 2] {
        [self.sh_sum[0].take(to), self.sh_sum[1].take(to)]
    }

    /// 前に呼んでからのチャネルごとの平均を返し、和を 0 にする。DOC のサイクルがなければ今の値。
    pub fn take_channel_average(&mut self) -> [i32; 16] {
        let n = i64::from(self.chan_cycles);
        let mut out = self.chan;
        if n > 0 {
            for (o, s) in out.iter_mut().zip(&self.chan_sum) {
                *o = (*s / n) as i32;
            }
        }
        self.chan_sum = [0; 16];
        self.chan_cycles = 0;
        out
    }

    /// E の立上りで、この E High の窓の使い道を記録する（DR-177）。
    fn trace_rise(&mut self) {
        let host = self.bridge.req.filter(|_| self.bridge.owned);
        let p2a = self.req.filter(|_| self.owned);
        let high = match (host, p2a) {
            (Some(r), _) => match r.write {
                Some(data) => HighUse::HostWrite { reg: r.reg, data },
                None => HighUse::HostRead {
                    reg: r.reg,
                    data: 0,
                },
            },
            (None, Some(r)) if r.write => HighUse::P2aWrite {
                addr: r.addr,
                data: self.u50,
            },
            (None, Some(r)) => HighUse::P2aRead {
                addr: r.addr,
                data: 0,
            },
            (None, None) => HighUse::Idle { row: self.u49 },
        };
        if let Some(c) = self.trace.as_mut().and_then(|tr| tr.cycles.last_mut()) {
            c.high = Some(high);
        }
    }

    /// 窓の終わり（E の立下り）で、読んだ値を記録に入れる（DR-177）。
    fn trace_read(&mut self, v: u8) {
        if let Some(HighUse::P2aRead { data, .. } | HighUse::HostRead { data, .. }) = self
            .trace
            .as_mut()
            .and_then(|tr| tr.cycles.last_mut())
            .and_then(|c| c.high.as_mut())
        {
            *data = v;
        }
    }

    /// E の同期化の縁：E の立下りを使う 3 つの登録が見た立下り。
    fn sync_edge(&mut self, t: Time) -> [bool; 3] {
        // 立下り＝2 段目が High で 1 段目が Low（この縁の前の出力）。使う登録ごとに判定点で取る
        let s1 = if self.skip_first {
            self.e
        } else {
            self.syn[0].q()
        };
        let s2 = self.syn[1].q();
        let fell = self
            .users
            .map(|r| r.sample(t, &s2).0 && !r.sample(t, &s1).0);
        if fell[0] != fell[1] || fell[1] != fell[2] {
            self.sync_splits += 1;
        }
        let e = self.e;
        self.syn[1].clock(t, &s1);
        self.syn[0].clock(t, &e);
        fell
    }

    /// E と同期化の 2 段が同じ値に落ち着いていて、縁 `t` のどの判定点からも変わり目が離れている。このとき
    /// `Span::clean` の道と同じく、どの段も値を変えず（同じ値を取る）、立下りはない。`busy_until` より前の
    /// 縁の大半（E の縁の後、2 段が追いついてから）をここで省く。
    #[inline]
    fn settled(&self, t: Time) -> bool {
        let (e, q0, q1) = (self.e, self.syn[0].q(), self.syn[1].q());
        e.level == q0.level
            && q0.level == q1.level
            && e.at.max(q0.at).max(q1.at) + self.span.hi + 1 < t
    }

    /// E が変わり始めたばかりで、縁 `t` のどの判定点も前の値を見る（`Span::clean` が前の値を返す）。2 段は
    /// その前の値に落ち着いている。このときも、どの段も値を変えず、立下りはない。E の縁と同じ時刻の
    /// 16 MHz の縁がこれにあたる。時刻が進むと成り立たなくなる（後の縁には言えない）。
    #[inline]
    fn unseen(&self, t: Time) -> bool {
        let (e, q0, q1) = (self.e, self.syn[0].q(), self.syn[1].q());
        let sp = self.span;
        e.prev == q0.level
            && q0.level == q1.level
            && e.from + sp.lo > t + 1
            && q0.at.max(q1.at) + sp.hi + 1 < t
    }

    /// 16 MHz の立上りの E の同期化（`quiet_at` でないとき）：どの線の変わり目も判定点から離れていれば、どの
    /// 登録も同じ値を取る。そうでなければ FF を 1 つずつ見る。使う登録ごとに見た立下りを返す。
    #[inline]
    fn sync_step(&mut self, t: Time) -> [bool; 3] {
        let sp = self.span;
        let (e, q0, q1) = (self.e, self.syn[0].q(), self.syn[1].q());
        match (sp.clean(t, &e), sp.clean(t, &q0), sp.clean(t, &q1)) {
            (Some(ev), Some(v0), Some(v1)) => {
                let s1 = if self.skip_first { ev } else { v0 };
                self.syn[1].take(t, s1);
                self.syn[0].take(t, ev);
                [v1 && !s1; 3]
            }
            _ => self.sync_edge(t),
        }
    }

    /// 16 MHz の立上り：E の同期化と、P2A・ブリッジの段。
    fn ff_edge(&mut self, t: Time) {
        // E が変わってから `SETTLE` の後は、どの段も E と同じ値で、立下りはない
        let fell = if self.quiet_at(t) {
            [false; 3]
        } else {
            self.sync_step(t)
        };
        // 68000 の窓が終わった：DTACK を出す
        let b = &mut self.bridge;
        if fell[0]
            && b.stage == Stage::Claimed
            && let Some((read, fall)) = b.op.take()
        {
            if let Some(r) = b.req.filter(|_| !b.discard) {
                let (recognized, waits) = host_recognize(r.s0, t);
                let d = HostDone {
                    reg: r.reg,
                    write: r.write,
                    read,
                    s0: r.s0,
                    rise: fall - self.fall.period() / 2,
                    fall,
                    dtack: t,
                    recognized,
                    waits,
                };
                b.done = Some(d);
                if let Some(tr) = self.trace.as_mut() {
                    tr.host.push(d);
                }
            }
            b.discard = false;
            b.stage = Stage::Idle;
            b.req = None;
        }
        // 窓が終わった：預かりを空ける。読出しはここで答える
        if fell[1]
            && self.stage == Stage::Claimed
            && let Some(v) = self.op_done.take()
        {
            if self.req.is_some_and(|r| !r.write) && !self.discard {
                self.reply = Some(u16::from(v));
            }
            self.discard = false;
            self.stage = Stage::Idle;
            self.req = None;
        }
        // ラッチ：Fabric の出力が来ていて、預かっているものがなければ。書込みはすぐ答える
        if self.stage == Stage::Idle
            && let Some(r) = self.queued.filter(|r| r.at <= t)
        {
            self.queued = None;
            self.req = Some(Request { at: t, ..r });
            self.u49 = (r.addr >> 8) as u8;
            self.stage = Stage::Wait;
            if r.write {
                self.reply = Some(0);
            }
        }
        // 同期化した E の立下りで次の窓を取る（P2A は同じ縁でラッチしたものも。番地から E の立上りまで
        // 365 ns 以上ある）。68000 と P2A が同じ縁で待っていれば 68000 が先 [P]（OI-055）
        if fell[2] {
            if self.bridge.stage == Stage::Wait {
                self.bridge.stage = Stage::Claimed;
            } else if self.stage == Stage::Wait {
                self.stage = Stage::Claimed;
            }
        }
        // S4 の立上りで CS を登録する。登録した縁では窓を取らない（HACK の BW を経る。P2A は BW しか見ないので、
        // 同じ縁で取ると 2 つが同じ窓を取る。DR-172）
        let b = &mut self.bridge;
        if b.stage == Stage::Idle
            && let Some(r) = b.queued.filter(|r| r.at <= t)
        {
            b.queued = None;
            b.req = Some(r);
            b.stage = Stage::Wait;
        }
    }
}
