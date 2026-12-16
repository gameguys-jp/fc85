//! 命令ごとに割込みを決める所を、fx68k（ダイから起こした 68000 の HDL）で測った値と突き合わせる（OI-146）。
//! 測った値は `tests/fx68k_irq/decide.tsv`（`py tests/fx68k_irq/run.py --tsv` で作る）。ブロックごとに同じ
//! プログラムを流し、IPL をレベル 1 にする時刻を動かして、どの命令の後で受け付けたかを見る。決める所は、
//! 受け付ける最後の時刻から求め、その命令の最後のプリフェッチ（np）の AS からの半クロックの数で比べる。
//! 時刻は半クロック単位（CPU クロック c の立上りが 2c）。AS は S0 の 1 クロック後に下がるとする。

use std::collections::BTreeMap;

use fc85_chips::hd68000::{Bus, BusReply, Hd68000, IackReply, Size};

/// 割込みの行き先と、ほかの例外の行き先（どちらも BRA.S *。run.py と同じ）。
const HALT: u32 = 0xF00;
const TRAPPED: u32 = 0xE00;

struct Row {
    block: usize,
    addr: u32,
    words: Vec<u16>,
    /// 決める所（最後の np の AS からの半クロック）。測らない行は `None`。
    off: Option<i64>,
    name: String,
}

fn load() -> Vec<Row> {
    let path = concat!(
        env!("CARGO_MANIFEST_DIR"),
        "/../../../tests/fx68k_irq/decide.tsv"
    );
    let text = std::fs::read_to_string(path).expect("decide.tsv");
    text.lines()
        .filter(|l| !l.starts_with('#') && !l.trim().is_empty())
        .map(|l| {
            let f: Vec<&str> = l.split('\t').collect();
            Row {
                block: f[0].parse().unwrap(),
                addr: u32::from_str_radix(f[1], 16).unwrap(),
                words: f[2]
                    .split(' ')
                    .map(|w| u16::from_str_radix(w, 16).unwrap())
                    .collect(),
                off: f[3].parse().ok(),
                name: f[4].to_string(),
            }
        })
        .collect()
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Kind {
    Prog,
    Data,
}

/// 試験台と同じ板：64 KiB（番地は下位 16 bit）、0x2000 から上は書ける、待ちは 0。
struct Board {
    m: Vec<u16>,
    /// IPL は、この縁の後にレベル 1 になる（その次の縁から見える）。
    irq_after: i64,
    /// バスサイクルの S0 と種類。
    log: Vec<(u64, Kind)>,
}

impl Bus for Board {
    fn read(&mut self, at: u64, addr: u32, fc: u8, size: Size) -> BusReply {
        let k = if fc == 2 || fc == 6 {
            Kind::Prog
        } else {
            Kind::Data
        };
        self.log.push((at, k));
        let w = self.m[((addr & 0xFFFF) >> 1) as usize];
        let data = match size {
            Size::Word => w,
            Size::Byte if addr & 1 == 0 => w >> 8,
            Size::Byte => w & 0xFF,
        };
        BusReply::Ok { data, waits: 0 }
    }

    fn write(&mut self, at: u64, addr: u32, _fc: u8, size: Size, value: u16) -> BusReply {
        self.log.push((at, Kind::Data));
        let a = addr & 0xFFFF;
        if a >= 0x2000 {
            let w = &mut self.m[(a >> 1) as usize];
            *w = match size {
                Size::Word => value,
                Size::Byte if a & 1 == 0 => (*w & 0x00FF) | (value << 8),
                Size::Byte => (*w & 0xFF00) | (value & 0xFF),
            };
        }
        BusReply::Ok { data: 0, waits: 0 }
    }

    fn iack(&mut self, _at: u64, _level: u8) -> IackReply {
        IackReply::Autovector { waits: 0 }
    }

    fn ipl(&mut self, at: u64) -> u8 {
        // S0 の 1.5 クロック前の立下り（半クロックで 2at−3）で取り込む
        u8::from(2 * at as i64 - 3 > self.irq_after)
    }
}

/// ブロックのメモリ（ベクタは run.py の `program` と同じ）。
fn memory(rows: &[&Row]) -> Vec<u16> {
    let mut m = vec![0u16; 0x8000];
    m[0..4].copy_from_slice(&[0x0000, 0x8000, 0x0000, 0x0100]);
    for v in 2..64 {
        m[v * 2 + 1] = if (25..=31).contains(&v) {
            HALT as u16
        } else {
            TRAPPED as u16
        };
    }
    for r in rows {
        for (i, &w) in r.words.iter().enumerate() {
            m[(r.addr / 2) as usize + i] = w;
        }
    }
    m[(HALT / 2) as usize] = 0x60FE;
    m[(TRAPPED / 2) as usize] = 0x60FE;
    m
}

struct Run {
    /// 命令の境目ごとの (番地, それまでのバスサイクルの数)。
    bounds: Vec<(u32, usize)>,
    /// 割込みを受け付けた所（次に実行するはずだった命令の番地）。
    taken: Option<u32>,
    log: Vec<(u64, Kind)>,
}

/// 走らせる。`stop` に来たら止める（割込みがなければ）。
fn run(mem: &[u16], irq_after: i64, stop: u32) -> Run {
    let mut b = Board {
        m: mem.to_vec(),
        irq_after,
        log: Vec::new(),
    };
    let mut cpu = Hd68000::new();
    cpu.reset(&mut b);
    let mut bounds = Vec::new();
    for _ in 0..4000 {
        let pc = cpu.pc;
        assert_ne!(pc, TRAPPED, "例外に入った");
        bounds.push((pc, b.log.len()));
        cpu.step(&mut b);
        if cpu.sr & 0x0700 == 0x0100 {
            return Run {
                bounds,
                taken: Some(pc),
                log: b.log,
            };
        }
        if pc == stop && irq_after == i64::MAX {
            break;
        }
    }
    Run {
        bounds,
        taken: None,
        log: b.log,
    }
}

#[test]
fn decides_where_fx68k_does() {
    let rows = load();
    let mut blocks: BTreeMap<usize, Vec<&Row>> = BTreeMap::new();
    for r in &rows {
        blocks.entry(r.block).or_default().push(r);
    }
    let (mut checked, mut bad) = (0, Vec::new());
    for brows in blocks.values() {
        let mem = memory(brows);
        // 命令（測る行と番人）と止まる所。前置きと、例外の行き先を向け直したベクタは除く
        let insns: Vec<&Row> = brows
            .iter()
            .copied()
            .filter(|r| r.name != "（前置き）" && r.name != "（ベクタ）")
            .collect();
        let stop = insns.last().unwrap().addr;
        let starts: Vec<u32> = insns.iter().map(|r| r.addr).collect();
        let index = |pc: u32| -> i64 {
            match starts.iter().position(|&a| a == pc) {
                Some(i) => i as i64,
                None if pc < starts[0] => -1,
                None => starts.len() as i64 - 1,
            }
        };
        let Run {
            bounds, log: base, ..
        } = run(&mem, i64::MAX, stop);
        let seg = |pc: u32| -> &[(u64, Kind)] {
            let k = bounds.iter().position(|&(a, _)| a == pc).unwrap();
            &base[bounds[k].1..bounds[k + 1].1]
        };
        let f = |h: i64| -> i64 { index(run(&mem, h, stop).taken.unwrap_or(stop)) };
        let lo = 2 * seg(starts[0])[0].0 as i64 - 64;
        let hi = 2 * base[bounds.last().unwrap().1 - 1].0 as i64 + 64;
        // f は時刻について単調。粗い格子から二分探索で、f が v 以上になる最初の時刻を探す
        let mut first: BTreeMap<i64, i64> = BTreeMap::new();
        let grid: Vec<(i64, i64)> = (lo..hi).step_by(32).map(|h| (h, f(h))).collect();
        for w in grid.windows(2) {
            let mut stack = vec![(w[0], w[1])];
            while let Some(((ta, fa), (tb, fb))) = stack.pop() {
                if fa == fb {
                    continue;
                }
                if tb - ta == 1 {
                    for v in fa + 1..=fb {
                        first.insert(v, tb);
                    }
                    continue;
                }
                let m = (ta + tb) / 2;
                let fm = f(m);
                stack.push(((ta, fa), (m, fm)));
                stack.push(((m, fm), (tb, fb)));
            }
        }
        for (i, r) in insns.iter().enumerate() {
            let Some(want) = r.off else { continue };
            let tmax = first[&(i as i64 + 2)] - 1;
            let np = seg(r.addr)
                .iter()
                .rev()
                .find(|c| c.1 == Kind::Prog)
                .expect("np");
            let got = tmax + 6 - (2 * np.0 as i64 + 2);
            checked += 1;
            if got != want {
                bad.push(format!(
                    "{}（{:04x}）：fx68k {want}、コア {got}",
                    r.name, r.addr
                ));
            }
        }
    }
    assert!(checked > 900, "突き合わせた命令 {checked}");
    assert!(
        bad.is_empty(),
        "{} 命令で決める所が違う：\n{}",
        bad.len(),
        bad[..bad.len().min(30)].join("\n")
    );
}
