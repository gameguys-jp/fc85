//! 仮想の配線（loopMIDI などの仮想の MIDI の口、仮想のオーディオの装置、WASAPI のループバック）で、ホストの
//! MIDI と音声の出入りを確かめるための録音と信号の道具（手動の試験。docs/impl/emulator.md §04）。
//!
//! `cargo run --release -p fc85-host --example loopcheck -- list`
//! `cargo run --release -p fc85-host --example loopcheck -- run --secs S --out PREFIX [--rec DEV]
//!  [--loopback DEV] [--play DEV --tone HZ:AMP:START:LEN] [--midi-out PORT --notes T:NOTE:VEL:LEN,..]
//!  [--midi-in PORT]`
//!
//! - `--rec` は録音の装置、`--loopback` は音を出す装置の音をそのまま録る（Windows の WASAPI のループバック）。
//! - `--play` の装置に、START 秒から LEN 秒、HZ・振幅 AMP（1 が最大）の正弦波を出す。
//! - `--midi-out` の口に、T 秒にノートオン、T＋LEN 秒にノートオフを送る（チャンネル 1）。
//! - `--midi-in` の口で受けたメッセージを時刻と記録する。
//!
//! 装置は番号か名前の一部（大文字と小文字を区別しない）。時刻はすべて道具を起動してからの秒。
//! PREFIX.wav に録った音（装置の周波数、16 bit、ステレオ）、PREFIX.txt に出来事を書く：
//! `cb 秒 フレーム数`（録音の呼出しが返った時刻と、それまでに録ったフレームの数）、`tone 秒 on|off`（正弦波を
//! 書き始めた・やめた呼出しの時刻）、`midi_out 秒 16進`、`midi_in 秒 16進`、`rate 周波数`。解析は
//! `loopcheck.py`（同じフォルダ）。

use std::io::Write;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use cpal::traits::{DeviceTrait, HostTrait, StreamTrait};
use midir::{MidiInput, MidiOutput};

fn choose(names: &[String], sel: &str) -> Option<usize> {
    if let Ok(n) = sel.parse::<usize>() {
        return (n < names.len()).then_some(n);
    }
    let want = sel.to_lowercase();
    names.iter().position(|n| n.to_lowercase().contains(&want))
}

fn device(input: bool, sel: &str) -> cpal::Device {
    let host = cpal::default_host();
    let devs: Vec<cpal::Device> = if input {
        host.input_devices().expect("録音の装置").collect()
    } else {
        host.output_devices().expect("音を出す装置").collect()
    };
    let names: Vec<String> = devs.iter().map(|d| d.name().unwrap_or_default()).collect();
    let n = choose(&names, sel).unwrap_or_else(|| panic!("装置 {sel} がない"));
    eprintln!("{}：{}", if input { "録音" } else { "出力" }, names[n]);
    devs.into_iter().nth(n).unwrap()
}

fn list() {
    let host = cpal::default_host();
    for (i, d) in host.input_devices().unwrap().enumerate() {
        println!("AUDIO IN  {i}: {}", d.name().unwrap_or_default());
    }
    for (i, d) in host.output_devices().unwrap().enumerate() {
        println!("AUDIO OUT {i}: {}", d.name().unwrap_or_default());
    }
    let mi = MidiInput::new("loopcheck").unwrap();
    for (i, p) in mi.ports().iter().enumerate() {
        println!("MIDI IN  {i}: {}", mi.port_name(p).unwrap_or_default());
    }
    let mo = MidiOutput::new("loopcheck").unwrap();
    for (i, p) in mo.ports().iter().enumerate() {
        println!("MIDI OUT {i}: {}", mo.port_name(p).unwrap_or_default());
    }
}

type Log = Arc<Mutex<Vec<String>>>;

/// 1 行を足す：`種類 秒 中身`。
fn log(l: &Log, t0: Instant, kind: &str, what: &str) {
    l.lock()
        .unwrap()
        .push(format!("{kind} {:.6} {what}", t0.elapsed().as_secs_f64()));
}

/// 録音の流れ。`loopback` なら音を出す装置のループバック。
fn record(
    sel: &str,
    loopback: bool,
    t0: Instant,
    pcm: Arc<Mutex<Vec<(f32, f32)>>>,
    l: Log,
) -> (cpal::Stream, u32) {
    let dev = device(!loopback, sel);
    let cfg = if loopback {
        dev.default_output_config()
    } else {
        dev.default_input_config()
    }
    .expect("形式");
    let ch = usize::from(cfg.channels());
    let rate = cfg.sample_rate().0;
    let config: cpal::StreamConfig = cfg.clone().into();
    let take = move |frames: Vec<(f32, f32)>| {
        let mut p = pcm.lock().unwrap();
        p.extend(frames);
        let n = p.len();
        drop(p);
        l.lock()
            .unwrap()
            .push(format!("cb {:.6} {n}", t0.elapsed().as_secs_f64()));
    };
    let pair = move |f: &[f32]| (f[0], if f.len() > 1 { f[1] } else { f[0] });
    let err = |e| eprintln!("録音: {e}");
    let s = match cfg.sample_format() {
        cpal::SampleFormat::F32 => dev.build_input_stream(
            &config,
            move |d: &[f32], _| take(d.chunks(ch).map(pair).collect()),
            err,
            None,
        ),
        cpal::SampleFormat::I16 => dev.build_input_stream(
            &config,
            move |d: &[i16], _| {
                take(
                    d.chunks(ch)
                        .map(|f| {
                            let v: Vec<f32> = f.iter().map(|&s| f32::from(s) / 32768.0).collect();
                            pair(&v)
                        })
                        .collect(),
                )
            },
            err,
            None,
        ),
        f => panic!("扱えない形式 {f:?}"),
    }
    .expect("録音の流れ");
    s.play().unwrap();
    (s, rate)
}

/// 正弦波を出す流れ（F32 の装置だけ）。
fn play(sel: &str, tone: (f64, f32, f64, f64), t0: Instant, l: Log) -> cpal::Stream {
    let dev = device(false, sel);
    let cfg = dev.default_output_config().expect("形式");
    let ch = usize::from(cfg.channels());
    let rate = f64::from(cfg.sample_rate().0);
    let config: cpal::StreamConfig = cfg.clone().into();
    let (hz, amp, start, len) = tone;
    let mut phase = 0.0f64;
    let mut on = false;
    let s = match cfg.sample_format() {
        cpal::SampleFormat::F32 => dev.build_output_stream(
            &config,
            move |d: &mut [f32], _| {
                let t = t0.elapsed().as_secs_f64();
                let now = t >= start && t < start + len;
                if now != on {
                    on = now;
                    log(&l, t0, "tone", if on { "on" } else { "off" });
                }
                for f in d.chunks_mut(ch) {
                    let v = if on {
                        phase += hz / rate;
                        amp * (phase.fract() * std::f64::consts::TAU).sin() as f32
                    } else {
                        0.0
                    };
                    f.fill(v);
                }
            },
            |e| eprintln!("出力: {e}"),
            None,
        ),
        f => panic!("扱えない形式 {f:?}"),
    }
    .expect("出力の流れ");
    s.play().unwrap();
    s
}

fn write_wav(path: &str, rate: u32, pcm: &[(f32, f32)]) {
    let to16 = |v: f32| (v * 32768.0).round().clamp(-32768.0, 32767.0) as i16;
    let bytes = (pcm.len() * 4) as u32;
    let mut d = Vec::with_capacity(44 + bytes as usize);
    d.extend_from_slice(b"RIFF");
    d.extend_from_slice(&(36 + bytes).to_le_bytes());
    d.extend_from_slice(b"WAVEfmt ");
    d.extend_from_slice(&16u32.to_le_bytes());
    d.extend_from_slice(&1u16.to_le_bytes());
    d.extend_from_slice(&2u16.to_le_bytes());
    d.extend_from_slice(&rate.to_le_bytes());
    d.extend_from_slice(&(rate * 4).to_le_bytes());
    d.extend_from_slice(&4u16.to_le_bytes());
    d.extend_from_slice(&16u16.to_le_bytes());
    d.extend_from_slice(b"data");
    d.extend_from_slice(&bytes.to_le_bytes());
    for &(l, r) in pcm {
        d.extend_from_slice(&to16(l).to_le_bytes());
        d.extend_from_slice(&to16(r).to_le_bytes());
    }
    std::fs::write(path, d).expect("WAV");
}

fn hex(b: &[u8]) -> String {
    b.iter().map(|x| format!("{x:02X}")).collect()
}

fn main() {
    let args: Vec<String> = std::env::args().skip(1).collect();
    if args.first().map(String::as_str) != Some("run") {
        list();
        return;
    }
    let get = |k: &str| {
        args.iter()
            .position(|a| a == k)
            .and_then(|i| args.get(i + 1).cloned())
    };
    let secs: f64 = get("--secs").and_then(|v| v.parse().ok()).unwrap_or(5.0);
    let out = get("--out").expect("--out PREFIX");
    let t0 = Instant::now();
    let l: Log = Arc::new(Mutex::new(Vec::new()));
    let pcm = Arc::new(Mutex::new(Vec::new()));

    let mut streams = Vec::new();
    let mut rate = 0;
    if let Some(d) = get("--rec") {
        let (s, r) = record(&d, false, t0, pcm.clone(), l.clone());
        streams.push(s);
        rate = r;
    } else if let Some(d) = get("--loopback") {
        let (s, r) = record(&d, true, t0, pcm.clone(), l.clone());
        streams.push(s);
        rate = r;
    }
    if let (Some(d), Some(t)) = (get("--play"), get("--tone")) {
        let v: Vec<f64> = t.split(':').map(|x| x.parse().unwrap()).collect();
        streams.push(play(&d, (v[0], v[1] as f32, v[2], v[3]), t0, l.clone()));
    }
    let _input = get("--midi-in").map(|sel| {
        let m = MidiInput::new("loopcheck in").unwrap();
        let ports = m.ports();
        let names: Vec<String> = ports
            .iter()
            .map(|p| m.port_name(p).unwrap_or_default())
            .collect();
        let n = choose(&names, &sel).expect("MIDI IN");
        eprintln!("MIDI IN：{}", names[n]);
        let l = l.clone();
        m.connect(
            &ports[n],
            "loopcheck-in",
            move |_, msg, _| log(&l, t0, "midi_in", &hex(msg)),
            (),
        )
        .expect("MIDI IN を開く")
    });
    let sender = get("--midi-out").map(|sel| {
        let m = MidiOutput::new("loopcheck out").unwrap();
        let ports = m.ports();
        let names: Vec<String> = ports
            .iter()
            .map(|p| m.port_name(p).unwrap_or_default())
            .collect();
        let n = choose(&names, &sel).expect("MIDI OUT");
        eprintln!("MIDI OUT：{}", names[n]);
        let mut conn = m
            .connect(&ports[n], "loopcheck-out")
            .expect("MIDI OUT を開く");
        // (時刻, メッセージ) を時刻の順に
        let mut ev: Vec<(f64, Vec<u8>)> = Vec::new();
        for n in get("--notes")
            .unwrap_or_default()
            .split(',')
            .filter(|s| !s.is_empty())
        {
            let v: Vec<f64> = n.split(':').map(|x| x.parse().unwrap()).collect();
            let (note, vel) = (v[1] as u8, v[2] as u8);
            ev.push((v[0], vec![0x90, note, vel]));
            ev.push((v[0] + v[3], vec![0x80, note, 0]));
        }
        ev.sort_by(|a, b| a.0.total_cmp(&b.0));
        let l = l.clone();
        std::thread::spawn(move || {
            for (t, msg) in ev {
                let at = t0 + Duration::from_secs_f64(t);
                let now = Instant::now();
                if at > now {
                    std::thread::sleep(at - now);
                }
                conn.send(&msg).expect("送る");
                log(&l, t0, "midi_out", &hex(&msg));
            }
            conn.close();
        })
    });
    std::thread::sleep(Duration::from_secs_f64(secs));
    drop(streams);
    if let Some(h) = sender {
        let _ = h.join();
    }
    let pcm = pcm.lock().unwrap();
    if rate > 0 {
        write_wav(&format!("{out}.wav"), rate, &pcm);
    }
    let mut f = std::fs::File::create(format!("{out}.txt")).expect("txt");
    writeln!(f, "rate {rate}").unwrap();
    for line in l.lock().unwrap().iter() {
        writeln!(f, "{line}").unwrap();
    }
    eprintln!("{} フレーム録った → {out}.wav、{out}.txt", pcm.len());
}
