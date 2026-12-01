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
    /// 待たない組み方のパイプラインの深さ（1 か 2。DR-145）。
    depth: u32,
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
            depth: 1,
        })
    }

    /// このフレームの画面（`Video::frame`）を鎖に渡し、鎖の表示を読む。待たない（既定）の深さ 1 では、渡して
    /// から、鎖の作業のスレッドが済ませた最新の表示を読む。渡すときに 1 つ前のフレームが済むのを待つので、いつも
    /// 1 フレーム前になる（読んでから渡すと、作業のスレッドが前のフレームを済ませていないときに 2 つ前を出し、
    /// 遅れが 1 と 2 フレームの間で揺れる。DR-145）。深さ 2 では、渡す前にちょうど 2 つ前のフレームを読む
    /// （済んでいなければ待つ）。待つ（`set_wait`）なら、渡したフレームを鎖が済ませるのを待って、それを読む。
    /// 読んだ表示が今の続き（`restart` の後に渡したフレーム）なら `picture` に写し、何フレーム遅れの画面か
    /// （0 ならこのフレーム）を返す。まだなければ None で、`picture` は前のまま。
    pub fn frame(&mut self, frame: &[u16]) -> Result<Option<u64>, String> {
        let now = self.next;
        if self.wait {
            self.submit(frame)?;
            self.chain.flush()?;
            self.read(now)
        } else if self.depth == 1 {
            self.submit(frame)?;
            self.read(now)
        } else {
            let lag = self.read(now)?;
            self.submit(frame)?;
            Ok(lag)
        }
    }

    /// 待たない組み方のパイプラインの深さ（1 か 2。DR-145）。
    pub fn depth(&self) -> u32 {
        self.depth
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

    /// パイプラインの深さ（1 か 2。2 にすると表示がもう 1 フレーム遅れ、鎖が 1 フレームより長くかかっても
    /// エミュレータが渡すときに待たない）。既定は 1（DR-145）。
    pub fn set_depth(&mut self, depth: u32) -> Result<(), String> {
        self.chain.set_depth(depth)?;
        self.depth = depth;
        Ok(())
    }
}
