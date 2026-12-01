//! CompositeSim の本番のランタイム（`compositesim_rt`）で鎖を回す。

use std::path::Path;

use compositesim_rt::chain::Chain;
use compositesim_rt::ref1::PIX_CODE16;
use fc85_board::video::RASTER_W;

use crate::{PIXEL_SIZE, codes, xrgb};

/// 鎖と、受け渡しの配列。
pub struct Composite {
    chain: Chain,
    bytes: Vec<u8>,
    rgba: Vec<u32>,
    /// 表示（0RGB、`w`×`h`。フィールドの行）。
    pic: Vec<u32>,
    w: usize,
    h: usize,
    /// 次に渡すフレームのブロックの番号（最初が 0）と、今の続きの最初のブロック（`restart`）。
    next: u64,
    since: u64,
    /// 渡したフレームを鎖が済ませるのを待って読む（`set_wait`。DR-142）。
    wait: bool,
    /// 待たない組み方で、遅れが 1 と 2 フレームの間で揺れたら深さを 2 にする（DR-143）。
    pace: Pace,
}

/// 待たない組み方の深さの決め方（DR-143）。深さ 1 では、鎖が済ませた最新の表示を出すので、鎖の 1 ブロックが
/// 1 フレームより長くかかることがある機械では、遅れが 1 と 2 フレームの間で揺れ、同じフレームを 2 回出したり
/// 1 枚飛ばしたりする。開いてから `WARM` フレームの後、`SPAN` フレームの間に 2 フレーム以上遅れたフレームが
/// `LATE` 枚に達したら深さを 2 にし（表示はいつもちょうど 2 フレーム前）、戻さない。
#[derive(Debug, Default)]
struct Pace {
    depth: u32,
    frames: u64,
    span: u32,
    late: u32,
}

impl Pace {
    const WARM: u64 = 120;
    const SPAN: u32 = 600;
    const LATE: u32 = 6;

    fn new() -> Self {
        Self {
            depth: 1,
            ..Self::default()
        }
    }

    /// 待たない組み方で出したフレームの遅れを数え、深さを 2 にするときに true を返す。
    fn note(&mut self, lag: u64) -> bool {
        self.frames += 1;
        if self.depth != 1 || self.frames <= Self::WARM {
            return false;
        }
        self.span += 1;
        if lag >= 2 {
            self.late += 1;
        }
        if self.late >= Self::LATE {
            self.depth = 2;
            return true;
        }
        if self.span >= Self::SPAN {
            (self.span, self.late) = (0, 0);
        }
        false
    }
}

impl Composite {
    /// バンドルのフォルダから鎖を作る。GPU は既定の順（Vulkan、なければ Metal・DX12）。
    pub fn open(dir: &Path) -> Result<Self, String> {
        let chain = Chain::load(dir, "", false)?;
        let ps = chain.pixel_size().map_err(|_| {
            "バンドルに映像チップの出力の入口がない（生成回路のない鎖）".to_string()
        })?;
        if ps != PIXEL_SIZE {
            return Err(format!(
                "バンドルの映像チップの出力 {}×{}・{} bit が fc85（{}×{}・{} bit）と違う",
                ps.0, ps.1, ps.2, PIXEL_SIZE.0, PIXEL_SIZE.1, PIXEL_SIZE.2
            ));
        }
        if chain.lines() != PIXEL_SIZE.1 {
            return Err(format!(
                "バンドルの 1 フレームが {} ライン（fc85 は {}）",
                chain.lines(),
                PIXEL_SIZE.1
            ));
        }
        let w = chain.shape().1 as usize;
        let h = chain.rgba_rows(0, 2) as usize;
        Ok(Self {
            chain,
            bytes: Vec::new(),
            rgba: vec![0; w * h],
            pic: vec![0; w * h],
            w,
            h,
            next: 0,
            since: 0,
            wait: false,
            pace: Pace::new(),
        })
    }

    /// このフレームの画面（`Video::frame`）を鎖に渡し、鎖の表示を読む。待たない（既定）なら、渡す前に、
    /// 鎖の作業のスレッドが済ませた表示を読む。深さ 1 では最新のもの（ふつうは 1 つ前のフレーム。待たないので、
    /// GPU が遅れればもっと前）、深さ 2 ではちょうど 2 つ前のフレーム（済んでいなければ待つ。DR-143）。
    /// 待つ（`set_wait`）なら、渡したフレームを鎖が済ませるのを待って、それを読む。
    /// 読んだ表示が今の続き（`restart` の後に渡したフレーム）なら `picture` に写し、何フレーム遅れの画面か
    /// （0 ならこのフレーム）を返す。まだなければ None で、`picture` は前のまま。
    pub fn frame(&mut self, frame: &[u16]) -> Result<Option<u64>, String> {
        let now = self.next;
        if self.wait {
            self.submit(frame)?;
            self.chain.flush()?;
            self.read(now)
        } else {
            let lag = self.read(now)?;
            if let Some(l) = lag
                && self.pace.note(l)
            {
                self.chain.set_depth(self.pace.depth)?;
            }
            self.submit(frame)?;
            Ok(lag)
        }
    }

    /// 待たない組み方のパイプラインの深さ（1 か 2。DR-143）。
    pub fn depth(&self) -> u32 {
        self.pace.depth
    }

    fn submit(&mut self, frame: &[u16]) -> Result<(), String> {
        codes(frame, &mut self.bytes);
        self.chain.set_pixels(
            &self.bytes,
            PIX_CODE16,
            PIXEL_SIZE.0,
            PIXEL_SIZE.1,
            RASTER_W * 2,
        )?;
        self.chain.submit(None)?;
        self.next += 1;
        Ok(())
    }

    /// 鎖の表示を読み、今の続きなら `picture` に写して、ブロック `now` から何フレーム遅れかを返す。
    fn read(&mut self, now: u64) -> Result<Option<u64>, String> {
        self.chain.read_rgba(&mut self.rgba, 0, 2)?;
        let lag = self
            .chain
            .shown()
            .filter(|&s| s >= self.since)
            .map(|s| now - s);
        if lag.is_some() {
            for (o, &p) in self.pic.iter_mut().zip(&self.rgba) {
                *o = xrgb(p);
            }
        }
        Ok(lag)
    }

    /// 渡したフレームを鎖が済ませるのを待って表示するか（DR-142）。待てば画面は遅れないが、エミュレートと鎖を
    /// 1 フレームの間に続けて済ませるので、間に合わなければフレームを落とす。待たなければ、鎖はエミュレータの次の
    /// フレームと並んで動き、画面は 1 フレーム遅れる。
    pub fn set_wait(&mut self, wait: bool) {
        self.wait = wait;
    }

    /// 次に渡すフレームから続きを始める（鎖を通さなかったフレームの後。それより前に渡したフレームの表示は
    /// `frame` が返さない）。
    pub fn restart(&mut self) {
        self.since = self.next;
    }

    /// 表示（0RGB）と、その横・縦の画素数。
    pub fn picture(&self) -> (&[u32], usize, usize) {
        (&self.pic, self.w, self.h)
    }

    /// パイプラインの深さ（1 か 2。重い機械では 2 にすると、表示がもう 1 フレーム遅れる代わりに落ちにくい）。
    /// 決めた後は、遅れを見て変えない（DR-143）。
    pub fn set_depth(&mut self, depth: u32) -> Result<(), String> {
        self.chain.set_depth(depth)?;
        self.pace.depth = depth;
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::Pace;

    /// 遅れの列を渡し、深さを 2 にしたフレーム（1 から数える）を返す。
    fn switch_at(lags: impl IntoIterator<Item = u64>) -> Option<usize> {
        let mut p = Pace::new();
        lags.into_iter().position(|l| p.note(l)).map(|i| i + 1)
    }

    #[test]
    fn a_steady_one_frame_lag_keeps_depth_one() {
        assert_eq!(switch_at(std::iter::repeat_n(1, 5000)), None);
    }

    #[test]
    fn late_frames_while_warming_up_are_ignored() {
        assert_eq!(switch_at(std::iter::repeat_n(2, Pace::WARM as usize)), None);
    }

    #[test]
    fn six_late_frames_in_a_span_switch_to_depth_two() {
        let warm = std::iter::repeat_n(1, Pace::WARM as usize);
        // 5 枚では変えず、6 枚目で変える
        let lags = warm.clone().chain([1, 2, 1, 2, 2, 1, 2, 2, 1, 1, 2]);
        assert_eq!(switch_at(lags), Some(Pace::WARM as usize + 11));
        let five = warm
            .chain([2, 2, 2, 2, 2])
            .chain(std::iter::repeat_n(1, 2000));
        assert_eq!(switch_at(five), None);
    }

    #[test]
    fn late_frames_spread_over_spans_do_not_switch() {
        // 600 フレームごとに 5 枚
        let span = std::iter::repeat_n(1, Pace::SPAN as usize - 5).chain([2; 5]);
        let lags = std::iter::repeat_n(1, Pace::WARM as usize)
            .chain(std::iter::repeat_n(span, 10).flatten());
        assert_eq!(switch_at(lags), None);
    }
}
