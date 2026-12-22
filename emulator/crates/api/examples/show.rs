//! 上演の重さ：カートリッジを差した 2 台を MIDI の輪でつなぎ、外の MIDI クロック（132 BPM）で回しながら、ベンド点を
//! 拍に合わせて動かし、進める時間（2 ms ずつの `run_us`）と画面の時間（テレビの模型）を分けて測る。画面・音・状態の
//! ハッシュも出すので、速さのための書き換えの前後で比べる（fingerprint と同じ使い方）。
//! `cargo run --release -p fc85-api --example show -- <boot.bin> <char.bin> <cart.bin> [小節数] [場面,…] [--hash]`
use std::time::Instant;

use fc85_api::{Area, Config, Machine};

const CLOCK_US: f64 = 60e6 / 132.0 / 24.0;
const BEAT_US: f64 = CLOCK_US * 24.0;

struct Fnv(u64);

impl Fnv {
    fn bytes(&mut self, b: &[u8]) {
        for &x in b {
            self.0 = (self.0 ^ u64::from(x)).wrapping_mul(0x100_0000_01b3);
        }
    }
}

/// 拍ごとに動くベンド：（拍, 命令）を長さ `len` 拍で繰り返す。
struct Scene {
    name: &'static str,
    view: u8,
    start: Vec<String>,
    len: f64,
    steps: Vec<(f64, String)>,
}

fn sine(v: &mut Vec<(f64, String)>, len: f64, n: u32, cmd: &str, mid: f64, amp: f64, turns: f64) {
    for i in 0..n {
        let f = f64::from(i) / f64::from(n - 1);
        if f < 1.0 {
            let x = mid + amp * (std::f64::consts::TAU * turns * f).sin();
            v.push((len * f, format!("{cmd} {}", x.round() as i64)));
        }
    }
}

fn scenes() -> Vec<Scene> {
    let s = |x: &[&str]| x.iter().map(|s| s.to_string()).collect::<Vec<_>>();
    let mut drift = Vec::new();
    sine(&mut drift, 8.0, 33, "clock video", 21.43e6, 0.04e6, 1.0);
    sine(&mut drift, 8.0, 33, "clock doc", 8e6, 0.22e6, 2.0);
    sine(&mut drift, 8.0, 17, "clock adpcm", 384000.0, 24000.0, 2.0);
    let doc = |b: f64, hz: i64| (b, format!("clock doc {hz}"));
    let vid = |b: f64, hz: i64| (b, format!("clock video {hz}"));
    let mut stutter = vec![
        vid(0.0, 21_100_000),
        (0.0, "char A10=1".into()),
        vid(1.0, 20_900_000),
        (1.0, "char normal".into()),
        (1.0, "docbus A12=1".into()),
        vid(2.0, 21_350_000),
        (2.0, "char A13=1,A12=1".into()),
        (2.0, "docbus normal".into()),
        vid(3.0, 21_700_000),
        (3.0, "char normal".into()),
        vid(3.5, 30_000_000),
        vid(3.625, 21_100_000),
    ];
    for (i, hz) in [
        8_000_000, 6_000_000, 8_000_000, 10_680_000, 8_000_000, 5_340_000, 12_000_000, 8_000_000,
        4_000_000, 8_000_000, 6_000_000, 9_000_000, 8_000_000, 12_000_000, 2_670_000, 8_000_000,
    ]
    .iter()
    .enumerate()
    {
        stutter.push(doc(i as f64 * 0.25, *hz));
    }
    let mut crash: Vec<(f64, String)> = vec![
        (0.0, "sig one".into()),
        (0.0, "docbus A0=1".into()),
        (2.0, "docbus normal".into()),
        (2.0, "docbus D5=1".into()),
        (0.0, "char normal,A14=1,A13=1,A12=1".into()),
        (2.0, "char normal,A14=1".into()),
        (0.0, "vdata normal,D3=D4,D4=D3,D9=D10,D10=D9".into()),
        (3.0, "vdata normal,D3=1,D7=1,D11=1,D15=1".into()),
        vid(3.55, 30_000_000),
    ];
    for i in 0..24 {
        let f = f64::from(i) / 23.0;
        crash.push(doc(3.75 * f, (8e6 * (1.5f64 / 8.0).powf(f)) as i64));
    }
    sine(&mut crash, 4.0, 25, "clock video", 21.4e6, 0.5e6, 2.0);
    let g = |x: &[&str]| {
        let mut v = s(&["factory"]);
        v.extend(s(x));
        v.extend(s(&["clock sc 3579545", "mode bend"]));
        v
    };
    let plain = |name, view, start: Vec<String>| Scene {
        name,
        view,
        start,
        len: 8.0,
        steps: Vec::new(),
    };
    let pat = |name, view, start, len, steps: &Vec<(f64, String)>| Scene {
        name,
        view,
        start,
        len,
        steps: steps.clone(),
    };
    let g1 = || g(&["rgb R3=B3,B3=R3"]);
    vec![
        plain("desk", 0, vec![]),
        plain("type", 6, vec![]),
        plain("road", 10, vec![]),
        plain("duel", 11, vec![]),
        plain("wire", 7, vec![]),
        plain("bend-duel", 11, g(&[])),
        plain(
            "howl-duel",
            11,
            s(&["fb doc 6000", "amix r=0.2 g=0 b=0.2", "mode bend"]),
        ),
        plain(
            "wave-duel",
            11,
            s(&["clock sc 3579545", "vco video 100000", "mode bend"]),
        ),
        plain("vmix-duel", 11, s(&["vmix 0.3", "mode bend"])),
        plain(
            "wave-max",
            11,
            s(&["clock sc 3579545", "vco video 1000000", "mode bend"]),
        ),
        pat(
            "drift-all",
            11,
            g(&[
                "rgb R3=B3,B3=R3",
                "fb doc 6000",
                "amix r=0.2 g=0 b=0.2",
                "vco video 100000",
            ]),
            8.0,
            &drift,
        ),
        pat("drift-desk", 0, g1(), 8.0, &drift),
        pat("drift-duel", 11, g1(), 8.0, &drift),
        pat("drift-wire", 7, g1(), 8.0, &drift),
        pat(
            "stutter-duel",
            11,
            g(&["rgb R3=B3,B3=R3,R2=B2,B2=R2", "docca CA0=1", "adpcm D3=0"]),
            4.0,
            &stutter,
        ),
        pat(
            "crash-duel",
            11,
            g(&["fifo dsp_in empty=1", "adpcm RESET=D0"]),
            4.0,
            &crash,
        ),
    ]
}

struct Seat {
    m: Machine,
    pic: Vec<u32>,
    run: Vec<f64>,
    show: Vec<f64>,
    h: [Fnv; 3],
    frames: u64,
}

fn main() {
    let mut a: Vec<String> = std::env::args().skip(1).collect();
    let hash = a.iter().any(|x| x == "--hash");
    a.retain(|x| x != "--hash");
    if a.len() < 3 {
        eprintln!("使い方：show <boot.bin> <char.bin> <cart.bin> [小節数] [場面,…] [--hash]");
        std::process::exit(2);
    }
    let read = |p: &str| std::fs::read(p).unwrap_or_else(|e| panic!("{p}：{e}"));
    let config = Config {
        boot: Some(read(&a[0])),
        chars: Some(read(&a[1])),
        cart: Some(read(&a[2])),
        doc: true,
        bends: Vec::new(),
        line: true,
    };
    let bars: f64 = a.get(3).and_then(|s| s.parse().ok()).unwrap_or(4.0);
    let pick: Vec<String> = a
        .get(4)
        .map(|s| s.split(',').map(str::to_string).collect())
        .unwrap_or_default();
    let list: Vec<Scene> = scenes()
        .into_iter()
        .filter(|s| pick.is_empty() || pick.iter().any(|p| s.name == p))
        .collect();
    println!(
        "場面          進める 平均 p95 最大 | 画面 平均 最大 | 合計 平均 p95 最大（ms/フレーム）"
    );
    if hash {
        // ハッシュだけを見るときは、場面ごとに並べて回す（時間は当てにならない）
        let out: Vec<String> = std::thread::scope(|t| {
            let v: Vec<_> = list
                .iter()
                .map(|s| t.spawn(|| run(&config, s, bars, true)))
                .collect();
            v.into_iter().map(|h| h.join().unwrap()).collect()
        });
        out.iter().for_each(|l| println!("{l}"));
    } else {
        for s in &list {
            println!("{}", run(&config, s, bars, false));
        }
    }
}

fn run(config: &Config, scene: &Scene, bars: f64, hash: bool) -> String {
    const OFF: u64 = 0xcbf2_9ce4_8422_2325;
    let mut seats: Vec<Seat> = (0..2)
        .map(|_| Seat {
            m: Machine::new(config.clone()).expect("組立て"),
            pic: Vec::new(),
            run: Vec::new(),
            show: Vec::new(),
            h: [Fnv(OFF), Fnv(OFF), Fnv(OFF)],
            frames: 0,
        })
        .collect();
    for s in &mut seats {
        s.m.run_frames(150);
        s.m.take_audio(false);
        s.m.take_midi_out();
    }
    // 席を数え、台数を決め、頭から。型は 1 小節目の頭の前に頼む
    seats[0].m.midi_in(
        0,
        &[0xBF, 102, 0, 0xBF, 103, 2, 0xBF, 109, scene.view, 0xFA],
    );
    let t0 = seats[0].m.time_us() as f64 + 4000.0;
    // 3 小節あたためてからベンドを掛け、`bars` 小節測る
    let begin = t0 + 12.0 * BEAT_US;
    let end = begin + bars * 4.0 * BEAT_US;
    let mut clock = 0u64;
    let mut steps: Vec<(f64, &str)> = scene.start.iter().map(|c| (begin, c.as_str())).collect();
    let mut rep = 0.0;
    while rep * scene.len < bars * 4.0 && !scene.steps.is_empty() {
        for (b, c) in &scene.steps {
            steps.push((begin + (rep * scene.len + b) * BEAT_US, c));
        }
        rep += 1.0;
    }
    steps.sort_by(|a, b| a.0.total_cmp(&b.0));
    let mut next = 0;
    let mut spent = [0.0f64; 2];
    let mut t = seats[0].m.time_us() as f64;
    while t < end {
        while clock as f64 * CLOCK_US + t0 < t + 2500.0 {
            let d = clock as f64 * CLOCK_US + t0 - seats[0].m.time_us() as f64;
            seats[0].m.midi_in(d.max(0.0) as u32, &[0xF8]);
            clock += 1;
        }
        while next < steps.len() && steps[next].0 <= t {
            for s in &mut seats {
                s.m.bend(steps[next].1)
                    .unwrap_or_else(|e| panic!("{}：{e}", steps[next].1));
            }
            next += 1;
        }
        let measure = t >= begin;
        for (i, s) in seats.iter_mut().enumerate() {
            let c = Instant::now();
            let done = s.m.run_us(2000);
            spent[i] += c.elapsed().as_secs_f64() * 1000.0;
            let audio = s.m.take_audio(false);
            if hash {
                for (l, r) in &audio {
                    s.h[1].bytes(&l.to_le_bytes());
                    s.h[1].bytes(&r.to_le_bytes());
                }
            }
            if done > 0 {
                let c = Instant::now();
                s.m.screen_xrgb(Area::View, &mut s.pic);
                let p = c.elapsed().as_secs_f64() * 1000.0;
                if measure {
                    s.run.push(spent[i]);
                    s.show.push(p);
                }
                spent[i] = 0.0;
                s.frames += 1;
                if hash && s.frames % 3 == 0 {
                    for p in &s.pic {
                        s.h[0].bytes(&p.to_le_bytes());
                    }
                }
                if hash && s.frames % 60 == 59 {
                    let st = s.m.save_state().expect("状態");
                    s.h[2].bytes(&st);
                }
            }
        }
        // 輪：席 0 → 席 1 → 席 0
        for i in 0..2 {
            let out = seats[i].m.take_midi_out();
            let j = 1 - i;
            let now = seats[j].m.time_us();
            for b in out {
                // 一周したクロックは戻さない（橋渡しは自分の便りをカートリッジが捨てる）
                seats[j]
                    .m
                    .midi_in(b.us.saturating_sub(now) as u32, &[b.byte]);
            }
        }
        t = seats[0].m.time_us() as f64;
    }
    let mut run: Vec<f64> = seats.iter().flat_map(|s| s.run.iter().copied()).collect();
    let mut show: Vec<f64> = seats.iter().flat_map(|s| s.show.iter().copied()).collect();
    let mut sum: Vec<f64> = run.iter().zip(&show).map(|(a, b)| a + b).collect();
    let st = |v: &mut Vec<f64>| {
        let mean = v.iter().sum::<f64>() / v.len().max(1) as f64;
        v.sort_by(f64::total_cmp);
        (
            mean,
            v[(v.len() * 95 / 100).min(v.len() - 1)],
            v[v.len() - 1],
        )
    };
    let (r, p, a) = (st(&mut run), st(&mut show), st(&mut sum));
    let mut line = format!(
        "{:13} {:6.2} {:6.2} {:6.2} | {:5.2} {:5.2} | {:6.2} {:6.2} {:6.2}",
        scene.name, r.0, r.1, r.2, p.0, p.2, a.0, a.1, a.2
    );
    if hash {
        let mut all = Fnv(OFF);
        for s in &seats {
            for h in &s.h {
                all.bytes(&h.0.to_le_bytes());
            }
        }
        line = format!(
            "{:13} {:016x} （席 0 画面 {:016x} 音 {:016x} 状態 {:016x}）",
            scene.name, all.0, seats[0].h[0].0, seats[0].h[1].0, seats[0].h[2].0
        );
    }
    line
}
