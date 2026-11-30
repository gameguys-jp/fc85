//! ネイティブの速さ：`emulator/embed/speed.mjs` と同じ手順（毎フレーム音と画面（テレビの模型、320×240）を
//! 取り出す）を、ネイティブで測る。Boot ROM（とカートリッジ）で何フレームか進め、3 回走らせた中の最短の
//! 1 フレームあたりの時間を出す。Android などほかの機械でも動かせるよう、ROM の道は引数で渡す。
//! `cargo run --release -p fc85-api --example speed -- <boot.bin> <char.bin> [cart.bin か -] [フレーム数]`
use fc85_api::{Area, Config, FRAME_RATE, Machine};

fn main() {
    let a: Vec<String> = std::env::args().skip(1).collect();
    if a.len() < 2 {
        eprintln!("使い方：speed <boot.bin> <char.bin> [cart.bin か -] [フレーム数]");
        std::process::exit(2);
    }
    let read = |p: &str| std::fs::read(p).unwrap_or_else(|e| panic!("{p}：{e}"));
    let config = Config {
        boot: Some(read(&a[0])),
        chars: Some(read(&a[1])),
        cart: a.get(2).filter(|p| p.as_str() != "-").map(|p| read(p)),
        doc: true,
        bends: Vec::new(),
        line: true,
    };
    let frames: u32 = a.get(3).and_then(|s| s.parse().ok()).unwrap_or(240);
    let mut best = f64::MAX;
    let mut pic = Vec::new();
    for _ in 0..3 {
        let mut m = Machine::new(config.clone()).expect("組立て");
        let t = std::time::Instant::now();
        for _ in 0..frames {
            m.run_frames(1);
            std::hint::black_box(m.take_audio(false));
            m.screen_xrgb(Area::View, &mut pic);
            std::hint::black_box(&pic);
        }
        best = best.min(t.elapsed().as_secs_f64() * 1000.0 / f64::from(frames));
    }
    println!(
        "{best:.2} ms/フレーム（実時間は {:.2} ms）",
        1000.0 / FRAME_RATE
    );
}
