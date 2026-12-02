//! Temporal RAM の模型（`ports::TemporalRam`）が、回路のスロットの規則（docs/spec/bports.md §04、DR-169。
//! tools/bports/bports_logic.py の `TemporalRef` と同じで、そちらは PAL の式と部品の模型と縁ごとに突き合わせた）と
//! 同じ値を見せるかを、乱数の筋書きで確かめる。模型はアクセスのスロットで進めと判定をまとめてするので、比べるのは
//! 68000 の読出し（W・R・印・CTRL）、Fabric の読出しの値、最後の状態と SRAM の中身。

use fc85_board::ports::TemporalRam;

struct Rng(u64);

impl Rng {
    fn next(&mut self) -> u32 {
        self.0 ^= self.0 << 13;
        self.0 ^= self.0 >> 7;
        self.0 ^= self.0 << 17;
        (self.0 >> 16) as u32
    }

    fn below(&mut self, n: u32) -> u32 {
        self.next() % n
    }
}

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Fab {
    Write(u8),
    Read,
}

/// 68000 の Temporal の窓の書込み（効くのは q1(K+2)）と読出し（取るのは q3(K+2)）、Fabric の PORT_RESET の書込み
/// （効くのは q1(K+4)。最後の消去。fabric.md の c＝K+2、c+2）。K は S0 のスロット。
#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum Cpu {
    Load(bool, u16),
    Ctrl(u16),
    Read,
    PortReset(bool, bool),
}

/// 読出しで見えるもの：W、R、OVERRUN、UNDERRUN、SYNC、RSYNC、HOLD。
type View = (u16, u16, bool, bool, bool, bool, bool);

/// 回路の規則（bports_logic.py の `TemporalRef`）。
struct Rule {
    mem: Vec<u8>,
    w: u16,
    r: u16,
    ovr: bool,
    und: bool,
    sync: bool,
    rsync: bool,
    hold: bool,
    pend: Option<bool>,
    check: (bool, bool),
    pclr_at: Option<u64>,
}

impl Rule {
    fn new(mem: Vec<u8>) -> Self {
        Self {
            mem,
            w: 0,
            r: 0,
            ovr: false,
            und: false,
            sync: false,
            rsync: false,
            hold: false,
            pend: None,
            check: (false, false),
            pclr_at: None,
        }
    }

    /// スロット `s`：q0 の判定、q1 の消去・CPU の書込み・進め、q2 のアクセス。返す値は（スロットの頭の読出しの値、
    /// Fabric の読出しの値）。
    fn slot(
        &mut self,
        s: u64,
        fab: Option<Fab>,
        op: Option<Cpu>,
        vb_edge: bool,
        port: (bool, bool),
    ) -> (View, Option<u8>) {
        if self.w == self.r {
            self.ovr |= self.check.0;
            self.und |= self.check.1;
        }
        let head = (
            self.w, self.r, self.ovr, self.und, self.sync, self.rsync, self.hold,
        );
        let (mut cw, mut cr) = (port.0, port.1);
        if self.pclr_at == Some(s) {
            self.pclr_at = None;
            cw = true;
            cr = true;
        }
        if vb_edge {
            cw |= self.sync;
            cr |= self.sync || self.rsync;
        }
        let inc_w = self.pend == Some(true);
        let inc_r = self.pend == Some(false);
        if cw {
            self.w = 0;
        } else if let Some(Cpu::Load(true, v)) = op {
            self.w = v;
        } else if inc_w {
            self.w = self.w.wrapping_add(1);
        }
        if cr {
            self.r = 0;
        } else if let Some(Cpu::Load(false, v)) = op {
            self.r = v;
        } else if inc_r {
            self.r = self.r.wrapping_add(1);
        }
        let cpu_clear = matches!(op, Some(Cpu::Ctrl(v)) if v & 1 != 0);
        let cancel = cw || cr || cpu_clear;
        let check = (inc_w && !cancel, inc_r && !cancel);
        if let Some(Cpu::Ctrl(v)) = op {
            if v & 1 != 0 {
                self.ovr = false;
                self.und = false;
                self.pclr_at = Some(s + 1);
            }
            if v & 0x100 != 0 {
                self.ovr = false;
            }
            if v & 0x200 != 0 {
                self.und = false;
            }
            self.sync = v & 2 != 0;
            self.rsync = v & 4 != 0;
            self.hold = v & 8 != 0;
        }
        let mut got = None;
        match fab {
            Some(Fab::Write(d)) if !self.hold => self.mem[self.w as usize] = d,
            Some(Fab::Read) => got = Some(self.mem[self.r as usize]),
            _ => {}
        }
        self.pend = fab.map(|f| matches!(f, Fab::Write(_)));
        self.check = check;
        (head, got)
    }
}

struct Scenario {
    fab: Vec<Option<Fab>>,
    /// S0 のスロット → 68000 のサイクル。
    cpu: Vec<Option<Cpu>>,
    /// VBlank が立ち上がったスロット。
    vblank: Vec<bool>,
}

fn scenario(rng: &mut Rng, n: usize) -> Scenario {
    let mut fab = vec![None; n];
    for f in fab.iter_mut().take(n - 8) {
        *f = match rng.below(10) {
            0..=3 => Some(Fab::Write(rng.next() as u8)),
            4..=7 => Some(Fab::Read),
            _ => None,
        };
    }
    let mut cpu = vec![None; n];
    let mut k = 2;
    while k < n - 12 {
        // 小さい値を書いて、W と R をよく一致させる
        cpu[k] = Some(match rng.below(16) {
            0..=2 => Cpu::Load(true, rng.below(6) as u16),
            3..=5 => Cpu::Load(false, rng.below(6) as u16),
            6..=9 => {
                let masks = [0x30F, 0x30E, 0x300, 0x00E, 0x001, 0x10E, 0x20E, 0x006];
                Cpu::Ctrl(rng.next() as u16 & masks[rng.below(8) as usize])
            }
            10 => Cpu::PortReset(rng.below(2) == 0, rng.below(2) == 0),
            _ => Cpu::Read,
        });
        k += 3 + rng.below(3) as usize;
    }
    let mut vblank = vec![false; n];
    let mut j = 5;
    while j < n - 12 {
        vblank[j] = true;
        j += 3 + rng.below(40) as usize;
    }
    Scenario { fab, cpu, vblank }
}

fn port_reset_at(sc: &Scenario, s: u64) -> (bool, bool) {
    match s
        .checked_sub(4)
        .and_then(|k| sc.cpu.get(k as usize).copied().flatten())
    {
        Some(Cpu::PortReset(w, r)) => (w, r),
        _ => (false, false),
    }
}

/// 模型をエミュレータの順に動かす：スロットの頭の PORT_RESET、アクセス、スロットの終わりの VBlank と消去、
/// 68000 の書込み（q1(K+2) のものはスロット K+1 の終わりの後）、68000 の読出し（スロット K の終わりの後）。
fn run_model(sc: &Scenario, mem: &[u8]) -> (Vec<View>, Vec<u8>, TemporalRam) {
    let mut t = TemporalRam::new();
    t.mem = mem.to_vec();
    let (mut sync, mut rsync) = (false, false);
    let mut views = Vec::new();
    let mut reads = Vec::new();
    for s in 0..sc.fab.len() as u64 {
        let (pw, pr) = port_reset_at(sc, s);
        t.clear_pointers(s, pw, pr);
        match sc.fab[s as usize] {
            Some(Fab::Write(d)) => t.write_at(d, s),
            Some(Fab::Read) => reads.push(t.read_at(s)),
            None => {}
        }
        if sc.vblank[s as usize] {
            t.vblank_rose(s);
        }
        if t.pending() {
            t.boundary(s + 1, sync, rsync);
        }
        let m = s + 1;
        if let Some(op) = m.checked_sub(2).and_then(|k| sc.cpu[k as usize]) {
            match op {
                Cpu::Load(w, v) => t.cpu_load(m, w, v),
                Cpu::Ctrl(v) => {
                    t.cpu_ctrl(m, v);
                    sync = v & 2 != 0;
                    rsync = v & 4 != 0;
                }
                _ => {}
            }
        }
        if sc.cpu[s as usize] == Some(Cpu::Read) {
            let (w, r, o, u) = t.view(s + 1, port_reset_at(sc, s + 1));
            views.push((w, r, o, u, sync, rsync, t.hold));
        }
    }
    (views, reads, t)
}

fn run_rule(sc: &Scenario, mem: &[u8]) -> (Vec<View>, Vec<u8>, Rule) {
    let mut rule = Rule::new(mem.to_vec());
    let mut views = Vec::new();
    let mut reads = Vec::new();
    for s in 0..sc.fab.len() as u64 {
        let op = s
            .checked_sub(2)
            .and_then(|k| sc.cpu[k as usize])
            .filter(|c| matches!(c, Cpu::Load(..) | Cpu::Ctrl(_)));
        let vb = s >= 2 && sc.vblank[s as usize - 2];
        let (head, got) = rule.slot(s, sc.fab[s as usize], op, vb, port_reset_at(sc, s));
        if s >= 2 && sc.cpu[s as usize - 2] == Some(Cpu::Read) {
            views.push(head);
        }
        reads.extend(got);
    }
    // 最後のアクセスの判定（q0 の縁）を済ませる
    rule.slot(sc.fab.len() as u64, None, None, false, (false, false));
    (views, reads, rule)
}

#[test]
fn the_model_shows_what_the_slot_rules_show() {
    let mut rng = Rng(0x1985_0602);
    let (mut views, mut flags) = (0, 0);
    for _ in 0..20 {
        let sc = scenario(&mut rng, 3000);
        let mem: Vec<u8> = (0..0x10000).map(|_| rng.next() as u8).collect();
        let (mv, mr, t) = run_model(&sc, &mem);
        let (rv, rr, rule) = run_rule(&sc, &mem);
        assert_eq!(mv.len(), rv.len());
        for (i, (a, b)) in mv.iter().zip(&rv).enumerate() {
            assert_eq!(a, b, "68000 の読出し {i}");
        }
        assert_eq!(mr, rr, "Fabric の読出し");
        assert_eq!(
            (t.wptr, t.rptr, t.overrun, t.underrun, t.hold),
            (rule.w, rule.r, rule.ovr, rule.und, rule.hold)
        );
        assert!(t.mem == rule.mem, "SRAM の中身");
        views += mv.len();
        flags += mv.iter().filter(|v| v.2 || v.3).count();
    }
    // 筋書きが印を立てる場合を十分に含む
    assert!(views > 3000, "{views}");
    assert!(flags > 500, "{flags}");
}
