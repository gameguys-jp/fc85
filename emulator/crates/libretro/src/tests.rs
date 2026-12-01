//! libretro のコアの試験。フロントエンドの代わりの呼び返しを渡し、libretro の API の順に呼ぶ。コアは
//! 大域の状態なので、1 つの試験の中で順に確かめる。Boot ROM・文字 ROM がなければ飛ばす。

use std::ffi::{CStr, CString, c_char, c_int, c_uint, c_void};
use std::path::PathBuf;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, AtomicU16, AtomicUsize, Ordering};

use super::*;

#[derive(Default)]
struct Seen {
    /// 最後の映像：幅、高さ、pitch、中身の FNV-1a。
    video: Option<(c_uint, c_uint, usize, u64)>,
    /// 最後の映像の中身（pitch×高さ byte）。
    last: Vec<u8>,
    videos: usize,
    audio_frames: usize,
    /// 受けた音の L・R の絶対値の最大。
    audio_peak: i32,
    geometry: Option<(c_uint, c_uint)>,
    variables: usize,
    descriptors: usize,
    messages: Vec<String>,
}

static SEEN: Mutex<Seen> = Mutex::new(Seen {
    video: None,
    last: Vec::new(),
    videos: 0,
    audio_frames: 0,
    audio_peak: 0,
    geometry: None,
    variables: 0,
    descriptors: 0,
    messages: Vec::new(),
});
static SYSTEM_DIR: Mutex<Option<CString>> = Mutex::new(None);
static AREA: Mutex<&'static CStr> = Mutex::new(c"view");
/// 選択肢 fc85_composite の値（DR-141。機能 composite のときだけ聞かれる）。
static COMPOSITE: Mutex<&'static CStr> = Mutex::new(c"disabled");
static UPDATED: AtomicBool = AtomicBool::new(false);
static PAD: AtomicU16 = AtomicU16::new(0);
static POLLS: AtomicUsize = AtomicUsize::new(0);
/// 偽の MIDI の口：IN に来る byte、OUT に書かれた byte と delta_time、flush の数。
static MIDI_IN: Mutex<Vec<u8>> = Mutex::new(Vec::new());
static MIDI_OUT: Mutex<Vec<(u8, u32)>> = Mutex::new(Vec::new());
static MIDI_FLUSHES: AtomicUsize = AtomicUsize::new(0);
/// 偽のマイク（DR-130）：選択肢の値、開いた・閉じた数、頼まれた周波数、動いているか、読んだ標本の数。
static AUDIO_IN: Mutex<&'static CStr> = Mutex::new(c"disabled");
static MIC_OPENS: AtomicUsize = AtomicUsize::new(0);
static MIC_CLOSES: AtomicUsize = AtomicUsize::new(0);
static MIC_RATE: AtomicUsize = AtomicUsize::new(0);
static MIC_ON: AtomicBool = AtomicBool::new(false);
static MIC_READ: AtomicUsize = AtomicUsize::new(0);
static MIC_HANDLE: u8 = 0;

unsafe extern "C" fn mic_open(params: *const RetroMicrophoneParams) -> *mut c_void {
    MIC_OPENS.fetch_add(1, Ordering::SeqCst);
    // SAFETY: コアは読める params を渡す
    MIC_RATE.store(unsafe { (*params).rate } as usize, Ordering::SeqCst);
    (&raw const MIC_HANDLE).cast_mut().cast()
}

unsafe extern "C" fn mic_close(_mic: *mut c_void) {
    MIC_CLOSES.fetch_add(1, Ordering::SeqCst);
    MIC_ON.store(false, Ordering::SeqCst);
}

unsafe extern "C" fn mic_set(_mic: *mut c_void, state: bool) -> bool {
    MIC_ON.store(state, Ordering::SeqCst);
    true
}

/// 1 kHz ののこぎり波（±16000）を、続けて読んだ位置から。
unsafe extern "C" fn mic_read(_mic: *mut c_void, samples: *mut i16, n: usize) -> c_int {
    let at = MIC_READ.fetch_add(n, Ordering::SeqCst);
    for i in 0..n {
        let v = ((at + i) % 48) as i32 * 32000 / 47 - 16000;
        // SAFETY: コアは n 個書ける領域を渡す
        unsafe { *samples.add(i) = v as i16 };
    }
    n as c_int
}

unsafe extern "C" fn midi_enabled() -> bool {
    true
}

unsafe extern "C" fn midi_read(byte: *mut u8) -> bool {
    let mut q = lock(&MIDI_IN);
    if q.is_empty() {
        return false;
    }
    // SAFETY: コアは書ける b を渡す
    unsafe { *byte = q.remove(0) };
    true
}

unsafe extern "C" fn midi_write(byte: u8, delta_time: u32) -> bool {
    lock(&MIDI_OUT).push((byte, delta_time));
    true
}

unsafe extern "C" fn midi_flush() -> bool {
    MIDI_FLUSHES.fetch_add(1, Ordering::SeqCst);
    true
}

fn seen() -> MutexGuard<'static, Seen> {
    lock(&SEEN)
}

fn fnv(data: &[u8]) -> u64 {
    data.iter().fold(0xcbf2_9ce4_8422_2325, |h, &b| {
        (h ^ u64::from(b)).wrapping_mul(0x100_0000_01b3)
    })
}

unsafe extern "C" fn environment(cmd: c_uint, data: *mut c_void) -> bool {
    // SAFETY: data は cmd の約束の形（このコアが渡す）
    unsafe {
        match cmd {
            RETRO_ENVIRONMENT_GET_SYSTEM_DIRECTORY => {
                let dir = lock(&SYSTEM_DIR);
                *data.cast::<*const c_char>() =
                    dir.as_ref().map_or(std::ptr::null(), |d| d.as_ptr());
                true
            }
            RETRO_ENVIRONMENT_SET_PIXEL_FORMAT => {
                *data.cast::<c_uint>() == RETRO_PIXEL_FORMAT_XRGB8888
            }
            RETRO_ENVIRONMENT_SET_SUPPORT_NO_GAME => true,
            RETRO_ENVIRONMENT_SET_VARIABLES => {
                let mut v = data.cast::<RetroVariable>();
                while !(*v).key.is_null() {
                    seen().variables += 1;
                    v = v.add(1);
                }
                true
            }
            RETRO_ENVIRONMENT_SET_INPUT_DESCRIPTORS => {
                let mut d = data.cast::<RetroInputDescriptor>();
                while !(*d).description.is_null() {
                    seen().descriptors += 1;
                    d = d.add(1);
                }
                true
            }
            RETRO_ENVIRONMENT_GET_VARIABLE => {
                let v = &mut *data.cast::<RetroVariable>();
                let key = CStr::from_ptr(v.key);
                if key == c"fc85_area" {
                    v.value = lock(&AREA).as_ptr();
                    true
                } else if key == c"fc85_audio_in" {
                    v.value = lock(&AUDIO_IN).as_ptr();
                    true
                } else if key == c"fc85_composite" {
                    v.value = lock(&COMPOSITE).as_ptr();
                    true
                } else {
                    false
                }
            }
            RETRO_ENVIRONMENT_GET_MICROPHONE_INTERFACE => {
                let m = &mut *data.cast::<RetroMicrophoneInterface>();
                assert_eq!(m.interface_version, RETRO_MICROPHONE_INTERFACE_VERSION);
                m.open_mic = Some(mic_open);
                m.close_mic = Some(mic_close);
                m.set_mic_state = Some(mic_set);
                m.read_mic = Some(mic_read);
                true
            }
            RETRO_ENVIRONMENT_GET_VARIABLE_UPDATE => {
                *data.cast::<bool>() = UPDATED.swap(false, Ordering::SeqCst);
                true
            }
            RETRO_ENVIRONMENT_SET_GEOMETRY => {
                let g = &*data.cast::<RetroGameGeometry>();
                seen().geometry = Some((g.base_width, g.base_height));
                true
            }
            RETRO_ENVIRONMENT_SET_MESSAGE => {
                let m = &*data.cast::<RetroMessage>();
                seen()
                    .messages
                    .push(CStr::from_ptr(m.msg).to_string_lossy().into_owned());
                true
            }
            RETRO_ENVIRONMENT_GET_MIDI_INTERFACE => {
                *data.cast::<RetroMidiInterface>() = RetroMidiInterface {
                    input_enabled: Some(midi_enabled),
                    output_enabled: Some(midi_enabled),
                    read: Some(midi_read),
                    write: Some(midi_write),
                    flush: Some(midi_flush),
                };
                true
            }
            _ => false,
        }
    }
}

unsafe extern "C" fn video(data: *const c_void, w: c_uint, h: c_uint, pitch: usize) {
    // SAFETY: コアは pitch×h byte を渡す
    let bytes = unsafe { std::slice::from_raw_parts(data.cast::<u8>(), pitch * h as usize) };
    let mut s = seen();
    s.video = Some((w, h, pitch, fnv(bytes)));
    s.last.clear();
    s.last.extend_from_slice(bytes);
    s.videos += 1;
}

unsafe extern "C" fn audio_batch(data: *const i16, frames: usize) -> usize {
    // 一度に 500 組まで受ける（コアは残りを繰り返して渡す）
    let n = frames.min(500);
    // SAFETY: コアは frames 組（2×frames 個）を渡す
    let pcm = unsafe { std::slice::from_raw_parts(data, 2 * n) };
    let peak = pcm.iter().map(|&v| i32::from(v).abs()).max().unwrap_or(0);
    let mut s = seen();
    s.audio_frames += n;
    s.audio_peak = s.audio_peak.max(peak);
    n
}

unsafe extern "C" fn input_poll() {
    POLLS.fetch_add(1, Ordering::SeqCst);
}

unsafe extern "C" fn input_state(port: c_uint, device: c_uint, _index: c_uint, id: c_uint) -> i16 {
    if port != 0 || device != RETRO_DEVICE_JOYPAD {
        return 0;
    }
    let bit = BUTTONS.iter().find(|b| b.0 == id).map_or(0, |b| b.1);
    i16::from(PAD.load(Ordering::SeqCst) & bit != 0)
}

fn repo(rel: &str) -> PathBuf {
    PathBuf::from(env!("CARGO_MANIFEST_DIR"))
        .join("../../..")
        .join(rel)
}

fn run(n: usize) {
    for _ in 0..n {
        retro_run();
    }
}

fn last_video() -> (c_uint, c_uint, usize, u64) {
    seen().video.expect("映像が来ない")
}

fn pc() -> u32 {
    lock(&CORE).as_ref().expect("ゲーム").m.console.cpu.pc
}

#[test]
fn a_frontend_session() {
    let (Ok(boot), Ok(chars)) = (
        std::fs::read(repo("firmware/boot/build/boot.bin")),
        std::fs::read(repo("firmware/charrom/build/char.bin")),
    ) else {
        eprintln!("Boot ROM か文字 ROM がない（firmware を組む）。飛ばす");
        return;
    };
    let dir = std::env::temp_dir().join(format!("fc85-libretro-test-{}", std::process::id()));
    std::fs::create_dir_all(&dir).unwrap();
    std::fs::write(dir.join(BOOT_FILE), &boot).unwrap();
    std::fs::write(dir.join(CHAR_FILE), &chars).unwrap();
    *lock(&SYSTEM_DIR) = Some(CString::new(dir.to_string_lossy().as_bytes()).unwrap());

    assert_eq!(retro_api_version(), 1);
    retro_set_environment(Some(environment));
    // 機能 composite で組むと fc85_composite（DR-141）が足される
    let variables = if cfg!(feature = "composite") { 5 } else { 4 };
    assert_eq!(seen().variables, variables, "選択肢");
    retro_set_video_refresh(Some(video));
    retro_set_audio_sample_batch(Some(audio_batch));
    retro_set_input_poll(Some(input_poll));
    retro_set_input_state(Some(input_state));
    retro_init();

    // ゲームなし：Boot ROM だけ
    // SAFETY: NULL はゲームなし
    assert!(unsafe { retro_load_game(std::ptr::null()) });
    assert_eq!(seen().descriptors, 16);
    let mut av = RetroSystemAvInfo {
        geometry: geometry(Area::Active),
        timing: RetroSystemTiming {
            fps: 0.0,
            sample_rate: 0.0,
        },
    };
    // SAFETY: 書ける
    unsafe { retro_get_system_av_info(&mut av) };
    assert_eq!(
        (av.geometry.base_width, av.geometry.base_height),
        (320, 240)
    );
    // 機能 composite では、鎖の表示（640×240）も入る大きさ
    let max = if cfg!(feature = "composite") {
        (640, 262)
    } else {
        (342, 262)
    };
    assert_eq!((av.geometry.max_width, av.geometry.max_height), max);
    assert!((f64::from(av.geometry.aspect_ratio) - 320.0 * 8.0 / 7.0 / 240.0).abs() < 1e-4);
    assert!((av.timing.fps - FRAME_RATE).abs() < 1e-9 && av.timing.sample_rate == 48_000.0);
    run(60);
    let (w, h, pitch, _) = last_video();
    assert_eq!((w, h, pitch), (320, 240, 1280));
    assert_eq!(seen().videos, 60);
    assert_eq!(POLLS.load(Ordering::SeqCst), 60);
    let per = seen().audio_frames as f64 / 60.0;
    assert!(
        (per - 48_000.0 / FRAME_RATE).abs() < 2.0,
        "音 {per} 組／フレーム"
    );
    retro_unload_game();

    // カートリッジ（中身で渡す）
    let Ok(cart) = std::fs::read(repo("sdk/samples/game/build/game.bin")) else {
        eprintln!("game.bin がない（py sdk/samples/game/build.py）。ここまで");
        return;
    };
    let info = RetroGameInfo {
        path: std::ptr::null(),
        data: cart.as_ptr().cast(),
        size: cart.len(),
        meta: std::ptr::null(),
    };
    // SAFETY: 中身は cart
    assert!(unsafe { retro_load_game(&info) });
    let ram = retro_get_memory_data(RETRO_MEMORY_SYSTEM_RAM);
    assert!(!ram.is_null());
    assert_eq!(retro_get_memory_size(RETRO_MEMORY_SYSTEM_RAM), 0x2_0000);
    let size = retro_serialize_size();
    assert!(size > 4 && size < 8 << 20, "{size}");
    run(120);

    // 状態：保存して、入力を変えて進め、戻して同じ入力で進めると同じ画面
    let mut st = vec![0u8; size];
    // SAFETY: size byte
    assert!(unsafe { retro_serialize(st.as_mut_ptr().cast(), st.len()) });
    PAD.store(0x08, Ordering::SeqCst); // 右
    run(30);
    let a = (last_video(), pc());
    // SAFETY: size byte
    assert!(unsafe { retro_unserialize(st.as_ptr().cast(), st.len()) });
    assert_eq!(
        retro_get_memory_data(RETRO_MEMORY_SYSTEM_RAM),
        ram,
        "Main RAM の番地が動いた"
    );
    run(30);
    assert_eq!((last_video(), pc()), a, "戻して同じ入力で進めた結果が違う");
    PAD.store(0, Ordering::SeqCst);
    // 短すぎる領域・壊れた状態は誤り（ゲームは続く）
    // SAFETY: 長さどおり
    assert!(!unsafe { retro_serialize(st.as_mut_ptr().cast(), 10) });
    // SAFETY: 長さどおり
    assert!(!unsafe { retro_unserialize(b"\x10\0\0\0garbage".as_ptr().cast(), 11) });
    // 大きさの上限は変わらない
    assert_eq!(retro_serialize_size(), size);

    // 範囲を変える：形を知らせ、次のフレームからその大きさ
    *lock(&AREA) = c"active";
    UPDATED.store(true, Ordering::SeqCst);
    run(1);
    assert_eq!(seen().geometry, Some((256, 192)));
    let (w, h, pitch, _) = last_video();
    assert_eq!((w, h, pitch), (256, 192, 1024));

    // リセットしても Main RAM の番地は同じ
    retro_reset();
    assert_eq!(retro_get_memory_data(RETRO_MEMORY_SYSTEM_RAM), ram);
    run(2);
    retro_unload_game();
    assert!(retro_get_memory_data(RETRO_MEMORY_SYSTEM_RAM).is_null());

    // ファイルの場所で渡し、横の .bends を読む
    let game = dir.join("game.bin");
    std::fs::write(&game, &cart).unwrap();
    std::fs::write(
        dir.join("game.bends"),
        "# DOC のクロックを上げる\nclock doc 9000000  # 試し\n\n",
    )
    .unwrap();
    let path = CString::new(game.to_string_lossy().as_bytes()).unwrap();
    let info = RetroGameInfo {
        path: path.as_ptr(),
        data: std::ptr::null(),
        size: 0,
        meta: std::ptr::null(),
    };
    // SAFETY: path は 0 で終わる
    assert!(unsafe { retro_load_game(&info) });
    {
        let core = lock(&CORE);
        let m = &core.as_ref().unwrap().m;
        assert_eq!(m.config.bends, ["clock doc 9000000"]);
        assert_eq!(m.mode(), "bend", "工場出荷と違うベンド点は Bend モード");
    }
    run(5);
    std::fs::write(dir.join("game.bends"), "clock nothing 1\n").unwrap();
    // SAFETY: path は 0 で終わる
    assert!(!unsafe { retro_load_game(&info) }, "読めないベンド点は誤り");

    #[cfg(feature = "composite")]
    composite_session(&dir, &cart);

    // MIDI（DR-126）：来た byte を送り返す Boot ROM に替える。MIDI IN の byte はフレームの頭に線に来て、
    // ACIA が送り返した byte は前の byte からの µs を付けて書かれる
    retro_unload_game();
    let mut echo = vec![0xFFu8; 0x10000];
    let code: [u16; 25] = [
        0x13FC, 0x0003, 0x0026, 0x0014, 0x13FC, 0x0015, 0x0026, 0x0014, // ACIA：$03、$15
        0x0839, 0x0000, 0x0026, 0x0014, 0x67F6, // RDRF を待つ
        0x1039, 0x0026, 0x0016, // MOVE.B MIDI_DATA,D0
        0x0839, 0x0001, 0x0026, 0x0014, 0x67F6, // TDRE を待つ
        0x13C0, 0x0026, 0x0016, // MOVE.B D0,MIDI_DATA
        0x60DE,
    ];
    echo[..8].copy_from_slice(&[0x00, 0x12, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00]);
    for (i, w) in code.iter().enumerate() {
        echo[0x100 + 2 * i..0x102 + 2 * i].copy_from_slice(&w.to_be_bytes());
    }
    std::fs::write(dir.join(BOOT_FILE), &echo).unwrap();
    // SAFETY: NULL はゲームなし
    assert!(unsafe { retro_load_game(std::ptr::null()) });
    run(1);
    lock(&MIDI_IN).extend([0x90, 60, 100]);
    let flushes = MIDI_FLUSHES.load(Ordering::SeqCst);
    run(1);
    assert!(lock(&MIDI_IN).is_empty());
    let out = std::mem::take(&mut *lock(&MIDI_OUT));
    assert_eq!(out.iter().map(|o| o.0).collect::<Vec<_>>(), [0x90, 60, 100]);
    assert_eq!(out[0].1, 0, "最初の byte は前がない");
    assert!(
        out[1..].iter().all(|o| (320..330).contains(&o.1)),
        "{out:?}"
    );
    assert_eq!(MIDI_FLUSHES.load(Ordering::SeqCst), flushes + 1);
    // 次のフレームで来た byte の delta_time は、前の byte からの時間（約 1 フレーム）
    lock(&MIDI_IN).push(0xF8);
    run(1);
    let out = std::mem::take(&mut *lock(&MIDI_OUT));
    assert_eq!(out.len(), 1);
    assert!((15_000..18_000).contains(&out[0].1), "{out:?}");
    // 何も送らないフレームでは flush しない
    let flushes = MIDI_FLUSHES.load(Ordering::SeqCst);
    run(2);
    assert_eq!(MIDI_FLUSHES.load(Ordering::SeqCst), flushes);

    // Audio IN（DR-130）：選択肢を入れるとマイクを 48 kHz で開いて動かし、1 フレームに約 801 標本を読んで
    // L・R に入れる（送り返す ROM は音を出さないので、LINE OUT はマイクの音だけ）。切ると閉じる
    assert_eq!(
        MIC_OPENS.load(Ordering::SeqCst),
        0,
        "選択肢を入れるまで開かない"
    );
    *lock(&AUDIO_IN) = c"enabled";
    UPDATED.store(true, Ordering::SeqCst);
    seen().audio_peak = 0;
    run(4);
    assert_eq!(MIC_OPENS.load(Ordering::SeqCst), 1);
    assert_eq!(MIC_RATE.load(Ordering::SeqCst), 48_000);
    assert!(MIC_ON.load(Ordering::SeqCst));
    let read = MIC_READ.load(Ordering::SeqCst);
    assert!((4 * 800..=4 * 802).contains(&read), "{read}");
    let peak = seen().audio_peak;
    // のこぎり波 ±16000（±0.49 V）が利得 1 で LINE OUT に（±2 V が ±32768。出力の分圧で 0.99 倍）
    assert!((7000..=8500).contains(&peak), "{peak}");
    *lock(&AUDIO_IN) = c"disabled";
    UPDATED.store(true, Ordering::SeqCst);
    run(1);
    assert_eq!(MIC_CLOSES.load(Ordering::SeqCst), 1);
    assert_eq!(MIC_READ.load(Ordering::SeqCst), read, "閉じたら読まない");
    // 入れ直してゲームを閉じると、マイクも閉じる
    *lock(&AUDIO_IN) = c"enabled";
    UPDATED.store(true, Ordering::SeqCst);
    run(1);
    retro_unload_game();
    assert_eq!(MIC_OPENS.load(Ordering::SeqCst), 2);
    assert_eq!(MIC_CLOSES.load(Ordering::SeqCst), 2);
    *lock(&AUDIO_IN) = c"disabled";

    // Boot ROM がない：読み込みに失敗し、画面に知らせる
    std::fs::remove_file(dir.join(BOOT_FILE)).unwrap();
    // SAFETY: NULL はゲームなし
    assert!(!unsafe { retro_load_game(std::ptr::null()) });
    assert!(
        seen().messages.iter().any(|m| m.contains(BOOT_FILE)),
        "{:?}",
        seen().messages
    );
    retro_run(); // ゲームがなくても止まらない
    retro_deinit();
    let _ = std::fs::remove_dir_all(&dir);
}

/// XRGB8888 の絵の輝度（(2R + 5G + B) / 8）を、横 `step` 画素ずつ平均して並べる。
#[cfg(feature = "composite")]
fn luma(bytes: &[u8], step: usize) -> Vec<f64> {
    bytes
        .chunks_exact(4 * step)
        .map(|px| {
            px.chunks_exact(4)
                .map(|p| (2.0 * f64::from(p[2]) + 5.0 * f64::from(p[1]) + f64::from(p[0])) / 8.0)
                .sum::<f64>()
                / step as f64
        })
        .collect()
}

/// 2 つの並びの相関係数。
#[cfg(feature = "composite")]
fn correlation(a: &[f64], b: &[f64]) -> f64 {
    let n = a.len() as f64;
    let (ma, mb) = (a.iter().sum::<f64>() / n, b.iter().sum::<f64>() / n);
    let (mut ab, mut aa, mut bb) = (0.0, 0.0, 0.0);
    for (x, y) in a.iter().zip(b) {
        ab += (x - ma) * (y - mb);
        aa += (x - ma) * (x - ma);
        bb += (y - mb) * (y - mb);
    }
    ab / (aa * bb).sqrt()
}

/// コンポジットの鎖（DR-141）。バンドルがなければ画面に知らせてテレビの模型のまま、選択肢を入れ直すまで
/// 開かない。手元に `emulator/embed/build/composite/fc85-K0-C`（`py emulator/embed/build.py --composite`）が
/// あれば system のフォルダに写して鎖を開き、渡し始めのフレームはテレビの模型の 320×240、次のフレームから
/// 前のフレームの鎖の表示（640×240）を出す。鎖の絵は、同じフレームのテレビの模型の絵と輝度が似ている。
/// enabled (no delay) なら、鎖の表示はそのフレーム（DR-142）。
#[cfg(feature = "composite")]
fn composite_session(dir: &std::path::Path, game: &[u8]) {
    let set = |v: &'static CStr| {
        *lock(&COMPOSITE) = v;
        UPDATED.store(true, Ordering::SeqCst);
    };
    let opened = || lock(&CORE).as_ref().unwrap().comp.is_some();
    // 明るい絵の SAMPLE 6（なければ渡されたゲーム）
    let cart = std::fs::read(repo("sdk/samples/showcase/build/showcase.bin"))
        .unwrap_or_else(|_| game.to_vec());
    let info = RetroGameInfo {
        path: std::ptr::null(),
        data: cart.as_ptr().cast(),
        size: cart.len(),
        meta: std::ptr::null(),
    };
    *lock(&AREA) = c"view";
    // SAFETY: 中身は cart
    assert!(unsafe { retro_load_game(&info) });
    run(60);
    set(c"enabled");
    run(1);
    assert!(!opened());
    assert!(
        seen().messages.iter().any(|m| m.contains(COMPOSITE_DIR)),
        "{:?}",
        seen().messages
    );
    assert_eq!(last_video().0, 320, "開けなければテレビの模型");
    let bundle = repo("emulator/embed/build/composite/fc85-K0-C");
    if !bundle.join("manifest.json").is_file() {
        eprintln!(
            "コンポジットのバンドルがない（py emulator/embed/build.py --composite）。鎖は飛ばす"
        );
        set(c"disabled");
        retro_unload_game();
        return;
    }
    let to = dir.join(COMPOSITE_DIR);
    std::fs::create_dir_all(&to).unwrap();
    for f in ["manifest.json", "data.bin"] {
        std::fs::copy(bundle.join(f), to.join(f)).unwrap();
    }
    run(1);
    assert!(!opened(), "選択肢を入れ直すまで開き直さない");
    set(c"disabled");
    run(1);
    set(c"enabled");
    let t = std::time::Instant::now();
    run(1);
    eprintln!("鎖を開いて 1 フレーム：{:?}", t.elapsed());
    assert!(opened(), "{:?}", seen().messages);
    let (w, h, pitch, _) = last_video();
    assert_eq!(
        (w, h, pitch),
        (320, 240, 1280),
        "渡し始めは鎖の表示がないのでテレビの模型"
    );
    let mean = |v: &[f64]| v.iter().sum::<f64>() / v.len() as f64;
    let tv_now = || {
        let mut pic = Vec::new();
        lock(&CORE)
            .as_mut()
            .unwrap()
            .m
            .screen_xrgb(Area::View, &mut pic);
        luma(
            &pic.iter().flat_map(|p| p.to_le_bytes()).collect::<Vec<_>>(),
            1,
        )
    };
    // 鎖の表示は、渡した後に読む作業のスレッドが済ませた最新のブロックで、1 つ前のフレーム（渡すときに 1 つ前が
    // 済むのを待つ。DR-145）。直前の 3 フレームのテレビの模型の絵のどれかと似る（SAMPLE 6 で輝度の相関は約
    // 0.84〜0.89、平均の差は 1 % ほど。輝度の縁が約 1.6 ドット右にずれ、にじむので 1 にはならない）
    let lag = || lock(&CORE).as_ref().unwrap().stats.last;
    let mut history = std::collections::VecDeque::from([tv_now()]);
    let mut shown = 0;
    for _ in 0..10 {
        run(1);
        let (w, h, pitch, _) = last_video();
        if w == 640 {
            assert_eq!((h, pitch), (240, 2560), "鎖の表示");
            assert!(
                lag().is_some_and(|l| l <= 1),
                "enabled は 2 フレーム以上遅れない（{:?}）",
                lag()
            );
            let comp = luma(&seen().last, 2);
            let (r, a) = history
                .iter()
                .map(|tv| (correlation(tv, &comp), mean(tv)))
                .max_by(|x, y| x.0.total_cmp(&y.0))
                .unwrap();
            let b = mean(&comp);
            eprintln!("輝度の相関 {r:.3}、平均 テレビ {a:.1}・鎖 {b:.1}");
            assert!(r > 0.8, "鎖の絵がテレビの模型の絵と似ない（相関 {r:.3}）");
            assert!(
                (a - b).abs() < 0.1 * a,
                "平均の輝度 テレビ {a:.1}・鎖 {b:.1}"
            );
            shown += 1;
        } else {
            assert_eq!(
                (w, h, pitch),
                (320, 240, 1280),
                "鎖の表示がなければテレビの模型"
            );
        }
        history.push_front(tv_now());
        history.truncate(3);
    }
    assert!(shown >= 9, "鎖の表示が 10 フレームのうち {shown}");
    let t = std::time::Instant::now();
    run(60);
    eprintln!("鎖を通して 60 フレーム：{:?}", t.elapsed());
    assert_eq!(last_video().0, 640);
    assert_eq!(lag(), Some(1), "enabled は 1 フレーム遅れる");
    assert_eq!(lock(&CORE).as_ref().unwrap().stats.depth, 1);
    // enabled (no delay)：このフレームを鎖が済ませるのを待って出す（DR-142）。鎖の絵は、前のフレームより
    // このフレームのテレビの模型の絵に似る
    set(c"enabled (no delay)");
    let (mut prev, mut same, mut before) = (tv_now(), 0.0, 0.0);
    for _ in 0..10 {
        run(1);
        assert_eq!(lag(), Some(0), "待てばこのフレーム");
        assert_eq!(last_video().0, 640);
        let comp = luma(&seen().last, 2);
        let now = tv_now();
        let (r0, r1) = (correlation(&now, &comp), correlation(&prev, &comp));
        eprintln!("待つ：輝度の相関 このフレーム {r0:.3}・前のフレーム {r1:.3}");
        assert!(r0 > 0.8, "鎖の絵がこのフレームと似ない（相関 {r0:.3}）");
        (same, before) = (same + r0, before + r1);
        prev = now;
    }
    assert!(
        same > before,
        "相関の和 このフレーム {same:.3}・前のフレーム {before:.3}"
    );
    let t = std::time::Instant::now();
    run(60);
    eprintln!("待って 60 フレーム：{:?}", t.elapsed());
    assert_eq!(lag(), Some(0));
    // 範囲が view でなければ通さない。切れば閉じる
    *lock(&AREA) = c"active";
    UPDATED.store(true, Ordering::SeqCst);
    run(1);
    assert_eq!(last_video().0, 256);
    set(c"disabled");
    run(1);
    assert!(!opened());
    retro_unload_game();
}

/// `fc85_libretro.info`（フロントエンドがコアを読まずに見る説明）が、コアの名乗りと ROM の名前に合う。
#[test]
fn the_info_file_matches_the_core() {
    let text = include_str!("../fc85_libretro.info");
    let get = |key: &str| {
        text.lines()
            .filter(|l| !l.trim_start().starts_with('#'))
            .find_map(|l| {
                let (k, v) = l.split_once('=')?;
                (k.trim() == key).then(|| v.trim().trim_matches('"'))
            })
            .unwrap_or_else(|| panic!("{key} がない"))
    };
    let mut info = RetroSystemInfo {
        library_name: std::ptr::null(),
        library_version: std::ptr::null(),
        valid_extensions: std::ptr::null(),
        need_fullpath: true,
        block_extract: true,
    };
    // SAFETY: 書ける retro_system_info
    unsafe { retro_get_system_info(&raw mut info) };
    // SAFETY: コアが静的な NUL 終わりの文字列を置く
    let s = |p: *const c_char| unsafe { CStr::from_ptr(p) }.to_str().unwrap();
    assert_eq!(get("corename"), s(info.library_name));
    assert_eq!(get("display_version"), s(info.library_version));
    assert_eq!(get("supported_extensions"), s(info.valid_extensions));
    assert_eq!(get("firmware_count"), "2");
    assert_eq!(get("firmware0_path"), BOOT_FILE);
    assert_eq!(get("firmware0_opt"), "false");
    assert_eq!(get("firmware1_path"), CHAR_FILE);
    assert_eq!(get("firmware1_opt"), "true");
    assert_eq!(get("supports_no_game"), "true");
    assert_eq!(get("savestate"), "true");
}
