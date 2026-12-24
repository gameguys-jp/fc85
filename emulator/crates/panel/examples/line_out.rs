//! デジタルの音の WAV（48 kHz、16 bit、2 チャネル、頭 44 byte）を、板の DLL と同じ LINE OUT の段に通す。
//! `cargo run --release -p fc85-panel --example line_out -- <in.wav> <out.wav> [ベンドの命令…]`

use fc85panel::Panel;

fn main() -> Result<(), Box<dyn std::error::Error>> {
    let a: Vec<String> = std::env::args().skip(1).collect();
    let mut wav = std::fs::read(&a[0])?;
    let mut p = Panel::new();
    for c in &a[2..] {
        println!("{}", p.command(c, 0.0)?);
    }
    let mut s: Vec<[i16; 2]> = wav[44..]
        .chunks_exact(4)
        .map(|b| {
            [
                i16::from_le_bytes([b[0], b[1]]),
                i16::from_le_bytes([b[2], b[3]]),
            ]
        })
        .collect();
    let t = std::time::Instant::now();
    p.sound(0.0, &mut s, None);
    println!(
        "{} 標本（{:.1} 秒）を {:.1} ms",
        s.len(),
        s.len() as f64 / 48_000.0,
        t.elapsed().as_secs_f64() * 1000.0
    );
    for (b, v) in wav[44..].chunks_exact_mut(4).zip(&s) {
        b[..2].copy_from_slice(&v[0].to_le_bytes());
        b[2..].copy_from_slice(&v[1].to_le_bytes());
    }
    std::fs::write(&a[1], wav)?;
    Ok(())
}
