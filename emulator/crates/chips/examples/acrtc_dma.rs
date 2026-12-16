//! HD63484 のデータの DMA（DWT・DMOD・DRD）を、DMA の相手をしながら回し、tick ごとのピンと受け渡した語と
//! VRAM への書込みを出す。FPGA 版の HDL（hardware/fpga/common/acrtc.v）の試験台 `acrtc_dma_tb.v` と同じ手順で、
//! 同じ形の行を書く（突き合わせは hardware/fpga/test_build.py）。
//!
//! `cargo run --release -p fc85-chips --example acrtc_dma -- <仕事の列> <出力>`
//!
//! - 仕事の列：16 進の語を 1 行に 1 つ（`//` から後は注釈。試験台の `$readmemh` と同じ）。仕事ごとに、語の数 n、
//!   CCR の値、n 語。CCR を書き、語を書込み FIFO に
//!   書き（tick ごとに、その前に、WFR なら 1 つ）、コマンドが済み（`idle`）、DMA のサイクルがなく、読出し FIFO が
//!   空になるまで回す。CCR の DDM が 1 なら、DRD の語は DMA の相手が読み、DWT・DMOD の語は DMA の相手が書く。
//! - レジスタは BIOS の acrtc_init と同じに設定し、VRAM は番地から決まる値で埋めておく（acrtc_writes と同じ）。
//! - DMA の相手（tick の後のピンを見て、次の tick の DACK を決める）：
//!   1. DACK を出していて DTACK を見たら、語を記録し（読出しはそのときの読出しの語）、DACK を戻す（次の tick が
//!      Tn）。この回はここまで。
//!   2. DACK を戻した次の回は、待ちに戻る。
//!   3. 待ちで DREQ を見たら、擬似乱数で 0〜3 回待ってから DACK を出す（書込みの語も擬似乱数）。
//! - 行：`P tick DREQ DTACK DONE`（ピンが変わった tick の後）、`D tick 向き 語 DONE`（向き R は ACRTC から読む）、
//!   `W tick 番地 値`（描画の書込み）、仕事ごとの `J 番号 終わりの tick`、最後に `END tick`。
use fc85_chips::hd63484::{Hd63484, SR_WFR, Vram};
use std::io::Write;

struct Mem {
    m: Vec<u16>,
    log: Vec<String>,
    now: u64,
}

impl Vram for Mem {
    fn read(&mut self, addr: u32) -> u16 {
        self.m[(addr & 0xFFFF) as usize]
    }
    fn write(&mut self, addr: u32, data: u16) {
        self.log
            .push(format!("W {} {:04x} {:04x}", self.now, addr & 0xFFFF, data));
        self.m[(addr & 0xFFFF) as usize] = data;
    }
}

/// 擬似乱数（試験台と同じ式）。
struct Lcg(u32);

impl Lcg {
    fn next(&mut self) -> u32 {
        self.0 = self.0.wrapping_mul(1_103_515_245).wrapping_add(12_345);
        self.0 >> 16
    }
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    if args.len() != 3 {
        eprintln!("使い方：acrtc_dma <仕事の列> <出力>");
        std::process::exit(2);
    }
    let flat: Vec<u16> = std::fs::read_to_string(&args[1])
        .expect("仕事の列を読めない")
        .lines()
        .filter_map(|l| l.split("//").next().unwrap().split_whitespace().next())
        .map(|w| u16::from_str_radix(w, 16).expect("16 進でない語"))
        .collect();
    let mut jobs: Vec<Vec<u16>> = vec![];
    let mut i = 0;
    while i < flat.len() {
        let n = usize::from(flat[i]);
        jobs.push(flat[i + 1..i + 2 + n].to_vec());
        i += 2 + n;
    }
    let mut a = Hd63484::new();
    let mut m = Mem {
        m: (0..65536u32)
            .map(|i| (i.wrapping_mul(0x9E37) >> 3) as u16)
            .collect(),
        log: vec![],
        now: 0,
    };
    let reg = |a: &mut Hd63484, ar: u16, v: u16| {
        a.write(false, ar);
        a.write(true, v);
    };
    // BIOS の acrtc_init と同じ
    reg(&mut a, 0x02, 0x8200);
    for (ar, v) in [
        (0x82, 0xAA0D),
        (0x84, 0x127F),
        (0x86, 0x0106),
        (0x88, 0x2703),
        (0x8A, 0x00C0),
    ] {
        reg(&mut a, ar, v);
    }
    for (ar, v) in [(0xCA, 0x0040), (0xCC, 0x0000), (0xCE, 0x0000)] {
        reg(&mut a, ar, v);
    }
    reg(&mut a, 0x06, 0x4000);
    reg(&mut a, 0x02, 0x0200);
    reg(&mut a, 0x04, 0xC008);
    let mut rng = Lcg(0x1985);
    let mut pins = (false, false, false);
    // DMA の相手：0 待ち、1 数えて待つ、2 DACK を出している、3 戻した直後
    let (mut st, mut cnt, mut dack, mut wdata) = (0u8, 0u32, false, 0u16);
    let mut t = 0u64;
    for (n, job) in jobs.iter().enumerate() {
        let (ccr, words) = (job[0], &job[1..]);
        reg(&mut a, 0x02, ccr);
        a.write(false, 0);
        let to_acrtc = words.first().is_some_and(|&w| w >> 10 != 0x09);
        let mut k = 0;
        loop {
            if k < words.len() && a.status() & SR_WFR != 0 {
                a.write(true, words[k]);
                k += 1;
            }
            a.set_dack(dack, to_acrtc, wdata);
            m.now = t;
            a.tick(&mut m);
            let p = (a.dreq(), a.dma_dtack(), a.done());
            if p != pins {
                pins = p;
                m.log.push(format!(
                    "P {t} {} {} {}",
                    u8::from(p.0),
                    u8::from(p.1),
                    u8::from(p.2)
                ));
            }
            let mut next = true;
            if st == 2 && p.1 {
                let (dir, d) = if to_acrtc {
                    ('W', wdata)
                } else {
                    ('R', a.dma_data())
                };
                m.log.push(format!("D {t} {dir} {d:04x} {}", u8::from(p.2)));
                dack = false;
                st = 3;
                next = false;
            } else if st == 3 {
                st = 0;
            }
            if next && st == 0 && p.0 {
                cnt = rng.next() % 4;
                st = 1;
            }
            if next && st == 1 {
                if cnt == 0 {
                    dack = true;
                    wdata = rng.next() as u16 ^ 0xA5C3;
                    st = 2;
                } else {
                    cnt -= 1;
                }
            }
            t += 1;
            let rf_empty = a.status() & 0x04 == 0;
            if k == words.len() && a.idle() && rf_empty && st == 0 && !dack && !p.1 {
                break;
            }
            assert!(t < 4_000_000, "仕事 {n} が終わらない");
        }
        m.log.push(format!("J {n} {t}"));
    }
    let mut o = std::io::BufWriter::new(std::fs::File::create(&args[2]).expect("出力を作れない"));
    for l in &m.log {
        writeln!(o, "{l}").unwrap();
    }
    writeln!(o, "END {t}").unwrap();
    let (cnt, tot) = a.dma_progress();
    println!("行 {}、終わり {t}、最後の DMA {cnt}/{tot}", m.log.len());
}
