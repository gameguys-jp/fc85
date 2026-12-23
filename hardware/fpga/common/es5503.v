// SPDX-License-Identifier: CERN-OHL-P-2.0
// Ensoniq ES5503 DOC（エミュレータ chips/src/es5503.rs に合わせる。事実と出典は docs/parts/ES5503.md）。DR-264。
//
// エミュレータは E の立下りに、その前の E High の窓のホストのアクセスを済ませ、次の DOC サイクル（オシレータを 1 つ
// 訪れるか、リフレッシュ）を一度に進める。ここでは同じことを、E の立上り（rise）の後の 23 周期の中で順に行い、外から
// 見えるもの（ca・stb・sig・irq）を E の立下り（fall）の縁で一度に変える。波形 RAM は、E の立上りの P2A の書込みが
// 済んだ中身を読む。
//
// rise の次の周期を 1 として（E High は 48 MHz で 24 周期。fall は 24）：
//   1 ホストのアクセス（h_*）    2 走査（どのオシレータか）    3 組の相手の制御    4 次の番号の停止ビット
//   5 訪れるオシレータの全部    6〜8 波形の番地    9 アキュムレータの和    12 波形の値を取る（w_need）
//   13 掛け算    14 次の値    16 書き戻し    17 相手への書込み    16〜18 次の訪問で読む番地の見込み（n_*）
// fall は 16 より前に来ない（E High は 48 MHz で 16 周期まで縮められる。CLK で 12 MHz。クロックのベンド）。17・18 は
// E Low に掛かってもよい。
// 番地のピンの値は a_pin に出し、その先の線を通った番地を a_bus に受けて w_adr・n_adr に置く（線のベンド。素通しなら
// 同じ値をつなぐ）。a_nx が 1 の周期の値は見込みの番地、0 なら訪れたオシレータ a_osc の番地。
//
// オシレータのレジスタは LUT の RAM に置く（読む口 1 つ、書く口 1 つ）。電源投入（por）の間に全部を 1 にする。
// 違うところ：レジスタの崩れ（訪れない間に 1 になる）は入れていない [V]。リフレッシュの行も出さない（波形 RAM は
// 崩れない）。E High の途中で RES が Low になると、その窓で始めた訪問は途中でやめる。
`default_nettype none

module es5503 (
    input  wire               clk,
    input  wire               por,          // 電源投入のリセットの間（32 周期以上）
    input  wire               rstn,         // RES
    input  wire               rise,         // この周期の終わりの縁で E が上がる
    input  wire               fall,         // この周期の終わりの縁で E が下がる
    // ホスト：h_sel はこの E High の窓で CS̄ が出ている。rise の次の周期から fall まで変わらない
    input  wire               h_sel,
    input  wire               h_rw,         // 1 読出し
    input  wire [7:0]         h_reg,
    input  wire [7:0]         h_wd,
    output reg  [7:0]         h_rd = 8'hFF, // fall の周期には決まっている
    // 波形：w_need の周期の終わりの縁で、番地 w_adr（オシレータ w_osc）の値 w_q を取る。番地は 3 周期前から出す
    // （w_v の間）
    output reg                w_v = 1'b0,
    output reg  [4:0]         w_osc = 5'd0,
    output reg  [15:0]        w_adr = 16'd0,
    output reg                w_need = 1'b0,
    input  wire [7:0]         w_q,
    // 見込み：オシレータ w_osc が次に訪れるときに読む番地（n_v の周期）
    output reg                n_v = 1'b0,
    output reg  [15:0]        n_adr = 16'd0,
    output wire [15:0]        a_pin,
    output wire [4:0]         a_osc,
    output wire               a_nx,
    input  wire [15:0]        a_bus,
    // ピン
    output reg  [3:0]         ca = 4'hF,
    output reg                stb = 1'b0,   // CSTRB̄ が Low
    output reg  signed [15:0] sig = 16'sd0,
    output reg                irq = 1'b0,   // IRQ̄ が Low
    output wire               irq_n,        // 次の fall で irq が取る値（fall の周期には決まっている）
    output reg signed [7:0]   o_wav = 8'sd0, // その波形の値（符号つき。鳴っていなければ 0）
    output reg  [7:0]         o_vol = 8'd0, // sig を出したオシレータの音量のレジスタ
    input  wire [7:0]         ad_in
);
    // ---------------------------------------------------------------- 順序
    reg [4:0] s = 5'd0;                     // 0 は何もしない
    always @(posedge clk)
        if (!rstn) s <= 5'd0;
        else if (rise) s <= 5'd1;
        else if (s != 5'd0 && s != 5'd31) s <= s + 5'd1;

    // ---------------------------------------------------------------- オシレータのレジスタ
    reg [7:0]  m_fl [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [7:0]  m_fh [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [7:0]  m_vol [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [7:0]  m_dat [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [7:0]  m_ptr [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [7:0]  m_ctl [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [6:0]  m_siz [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [23:0] m_acc [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg        m_ph [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;     // 前の訪問の停止ビット
    reg        m_pd [0:31] /* synthesis syn_ramstyle = "distributed_ram" */;     // 割込みの要求
    // 書く口（1 段の register から）
    reg [4:0]  wa = 5'd0;
    reg [7:0]  wd = 8'hFF, wdat = 8'hFF;
    reg [23:0] wacc = 24'hFFFFFF;
    reg        wph = 1'b1, wpd = 1'b1;
    reg        we_fl = 1'b0, we_fh = 1'b0, we_vol = 1'b0, we_dat = 1'b0, we_ptr = 1'b0, we_ctl = 1'b0,
               we_siz = 1'b0, we_acc = 1'b0, we_ph = 1'b0, we_pd = 1'b0;
    always @(posedge clk) begin
        if (we_fl) m_fl[wa] <= wd;
        if (we_fh) m_fh[wa] <= wd;
        if (we_vol) m_vol[wa] <= wd;
        if (we_dat) m_dat[wa] <= wdat;
        if (we_ptr) m_ptr[wa] <= wd;
        if (we_ctl) m_ctl[wa] <= wd;
        if (we_siz) m_siz[wa] <= wd[6:0];
        if (we_acc) m_acc[wa] <= wacc;
        if (we_ph) m_ph[wa] <= wph;
        if (we_pd) m_pd[wa] <= wpd;
    end
    // 読む口
    reg  [4:0] n = 5'd0;                    // 訪れるオシレータ
    wire [4:0] ra = (s == 5'd1) ? h_reg[4:0] : (s == 5'd3) ? (n ^ 5'd1) : (s == 5'd4) ? (n + 5'd1) : n;
    wire [7:0] r_ctl = m_ctl[ra];
    wire [7:0] r_vol = m_vol[ra];
    wire [7:0] r_dat = m_dat[ra];
    wire [6:0] r_siz = m_siz[ra];
    wire [7:0] r_ptr = m_ptr[ra];
    wire [15:0] r_fr = {m_fh[ra], m_fl[ra]};

    // ---------------------------------------------------------------- 全体のレジスタ
    localparam [4:0] IDLE_SCAN = 5'd21;
    reg [4:0]  osc_last = 5'd0;             // 有効なオシレータの数 − 1（名前を n1 にすると、Gowin の合成が自動で付ける名前とぶつかって止まる）
    reg [4:0]  scan = IDLE_SCAN;
    reg [1:0]  idle = 2'd1;
    reg        off = 1'b1;                  // 0xE1 に書くまで走査しない
    reg [4:0]  oir = 5'd0;                  // 最後に提示したオシレータ
    reg        ia = 1'b0;                   // 提示している
    reg        fresh = 1'b0;                // 前の DOC サイクルで提示したばかり（読んでも消えない）
    reg [7:0]  adc = 8'd0;
    reg [4:0]  adc_n = 5'd0;
    localparam [4:0] ADC_CYCLES = 5'd30;

    // ---------------------------------------------------------------- 訪問の途中の値
    reg        vis = 1'b0;                  // このサイクルはオシレータを訪れる
    reg        stp = 1'b1;                  // 走査していない
    reg [7:0]  pc = 8'd0;                   // 組の相手の制御
    reg        nh = 1'b0;                   // 次の番号が止まっている
    reg [15:0] fr = 16'd0;
    reg [7:0]  vol = 8'd0, ptr = 8'd0, ctl = 8'd0;
    reg [6:0]  siz = 7'd0;
    reg [23:0] acc = 24'd0;
    reg        pd = 1'b0;
    reg [4:0]  sh = 5'd0;                   // 9＋R−T
    reg [15:0] ofs = 16'd0;
    reg [24:0] sum = 25'd0;
    reg [7:0]  wv = 8'd0;
    reg signed [15:0] sig_n = 16'sd0;
    reg        ho = 1'b0;                   // 止まっていた（書き戻しの後も使う）
    reg        p_ctl = 1'b0, p_acc = 1'b0, p_vol = 1'b0;    // 相手・次の番号への書込み

    wire [2:0] rr = siz[2:0];
    wire [2:0] tt = siz[5:3];
    wire       halted = ctl[0];
    wire [1:0] mode = ctl[2:1];
    wire       even = !n[0];
    wire       pswap = pc[0] && pc[2:1] == 2'd3;            // 組の相手がスワップで止まっている
    // R の値ごとの、アキュムレータの上のマスク（2^(17＋R)−1 の bit 23〜17）と桁上げ
    wire [6:0] amask = 7'h7F >> (3'd7 - rr);
    // テーブルの大きさのマスク（2^(8＋T)−1 の bit 15〜8）
    wire [7:0] tmask = 8'hFF >> (4'd8 - {1'b0, tt});
    wire [7:0] ov = sum[24:17];
    wire       carry = ov[rr];
    wire       wz = wv == 8'd0;
    wire [23:0] sumw = {sum[23:17] & amask, sum[16:0]};
    // 番地のピン（8 と 17 の周期に使う）
    assign a_pin = {(ptr & ~tmask) | (ofs[15:8] & tmask), ofs[7:0]};
    assign a_osc = n;
    assign a_nx = s == 5'd17;
    assign irq_n = ia;
    // 次の値（14 の周期）
    reg [7:0]  ctl_x;
    reg [23:0] acc_x;
    reg        end_x;
    always @* begin
        ctl_x = ctl;
        acc_x = acc;
        end_x = 1'b0;
        if (!halted) begin
            acc_x = sum[23:0];
            if (wz) begin
                ctl_x[0] = 1'b1;
                end_x = 1'b1;
            end else if (carry) begin
                end_x = 1'b1;
                acc_x = (mode == 2'd2 && even) ? 24'd0 : sumw;
                if ((mode == 2'd1 && (!even || !pswap)) || mode == 2'd3) ctl_x[0] = 1'b1;
            end
        end else begin
            end_x = wz;
            if (even && pswap && !wz) ctl_x[0] = 1'b0;
        end
    end
    wire pd_x = pd || (end_x && ctl[3]);
    wire signed [7:0] wsg = {~wv[7], wv[6:0]};
    wire signed [16:0] prod = wsg * $signed({1'b0, vol});
    wire mute = stp || (vis && (halted || wz || (mode == 2'd2 && !even)));
    reg signed [7:0] wav_n = 8'sd0;

    // ホストの読出し
    reg [7:0] h_x;
    always @* begin
        case (h_reg[7:5])
            3'd0: h_x = r_fr[7:0];
            3'd1: h_x = r_fr[15:8];
            3'd2: h_x = r_vol;
            3'd3: h_x = r_dat;
            3'd4: h_x = r_ptr;
            3'd5: h_x = r_ctl;
            3'd6: h_x = {1'b1, r_siz};
            default: h_x = h_reg[4:0] == 5'd0 ? {!ia, 1'b1, oir, 1'b1}
                         : h_reg[4:0] == 5'd1 ? {2'b11, osc_last, 1'b1} : h_reg[4:0] == 5'd2 ? adc : 8'hFF;
        endcase
    end

    reg [4:0] sw = 5'd0;                    // por の間に回る番地
    wire h_w = s == 5'd1 && h_sel && !h_rw;
    wire h_r = s == 5'd1 && h_sel && h_rw;
    always @(posedge clk) begin
        we_fl <= 1'b0; we_fh <= 1'b0; we_vol <= 1'b0; we_dat <= 1'b0; we_ptr <= 1'b0; we_ctl <= 1'b0;
        we_siz <= 1'b0; we_acc <= 1'b0; we_ph <= 1'b0; we_pd <= 1'b0;
        n_v <= 1'b0;
        w_need <= 1'b0;

        // ホスト
        if (h_r) begin
            h_rd <= h_x;
            if (h_reg == 8'hE0 && ia && !fresh) begin
                ia <= 1'b0;
                wa <= oir; wpd <= 1'b0; we_pd <= 1'b1;
            end
            if (h_reg == 8'hE2) adc_n <= ADC_CYCLES;
        end
        if (h_w) begin
            wa <= h_reg[4:0];
            wd <= h_wd;
            wpd <= 1'b0;
            case (h_reg[7:5])
                3'd0: we_fl <= 1'b1;
                3'd1: we_fh <= 1'b1;
                3'd2: we_vol <= 1'b1;
                3'd3: ;                                     // 波形データは読むだけ
                3'd4: we_ptr <= 1'b1;
                3'd5: begin we_ctl <= 1'b1; we_pd <= 1'b1; end
                3'd6: we_siz <= 1'b1;
                default: if (h_reg[4:0] == 5'd1) begin
                    osc_last <= h_wd[5:1];
                    idle <= 2'd0;
                    off <= 1'b0;
                end
            endcase
        end

        case (s)
            5'd2: begin
                fresh <= 1'b0;
                if (adc_n != 5'd0) begin
                    adc_n <= adc_n - 5'd1;
                    if (adc_n == 5'd1) adc <= ad_in;
                end
                stp <= off;
                vis <= 1'b0;
                if (off) begin
                    // 走査しない
                end else if (idle == 2'd1) begin
                    idle <= 2'd2;
                    scan <= IDLE_SCAN + 5'd1;
                end else if (idle == 2'd0 && scan == osc_last) begin
                    idle <= 2'd1;
                    scan <= IDLE_SCAN;
                end else begin
                    vis <= 1'b1;
                    idle <= 2'd0;
                    n <= idle == 2'd2 ? 5'd0 : scan + 5'd1;
                    scan <= idle == 2'd2 ? 5'd0 : scan + 5'd1;
                end
            end
            5'd3: pc <= r_ctl;
            5'd4: nh <= r_ctl[0];
            5'd5: begin
                fr <= r_fr;
                vol <= r_vol;
                ptr <= r_ptr;
                ctl <= r_ctl;
                siz <= r_siz;
                acc <= (m_ph[ra] && r_ctl[1]) ? 24'd0 : m_acc[ra];
                pd <= m_pd[ra];
            end
            5'd6: sh <= 5'd9 + {2'b00, rr} - {2'b00, tt};
            5'd7: ofs <= acc >> sh;
            5'd8: if (vis) begin
                w_osc <= n;
                w_adr <= a_bus;
                w_v <= 1'b1;
            end
            5'd9: sum <= {1'b0, acc[23:17] & amask, acc[16:0]} + {9'd0, fr};
            5'd11: w_need <= vis;
            5'd12: begin
                wv <= w_q;
                w_v <= 1'b0;
            end
            5'd13: begin
                sig_n <= mute ? 16'sd0 : vis ? prod[15:0] : sig_n;
                wav_n <= mute ? 8'sd0 : vis ? wsg : wav_n;
            end
            5'd14: if (vis) begin
                ho <= halted;
                ctl <= ctl_x;
                acc <= acc_x;
                wa <= n;
                wd <= ctl_x;
                wdat <= wv;
                wacc <= acc_x;
                wph <= halted;
                wpd <= pd_x;
                we_ctl <= 1'b1;
                we_acc <= 1'b1;
                we_ph <= 1'b1;
                we_pd <= 1'b1;
                we_dat <= !wz;
                if (pd_x && !ia) begin
                    ia <= 1'b1;
                    fresh <= 1'b1;
                    oir <= n;
                end
                p_ctl <= end_x && even && mode == 2'd3 && ctl_x[0];
                p_acc <= !halted && !wz && carry && mode == 2'd2 && even;
                p_vol <= !halted && !wz && mode == 2'd2 && !even && n != 5'd31 && !nh;
            end
            5'd15: if (vis) begin
                wa <= p_vol ? n + 5'd1 : n ^ 5'd1;
                wd <= p_vol ? wv : {pc[7:1], 1'b0};
                wacc <= 24'd0;
                we_ctl <= p_ctl;
                we_acc <= p_acc;
                we_vol <= p_vol;
                if (ho && ctl[1]) acc <= 24'd0;             // 次の訪問の頭で 0 に戻る
            end
            5'd16: ofs <= acc >> sh;
            5'd17: if (vis) begin
                n_adr <= a_bus;
                n_v <= 1'b1;
            end
            default: ;
        endcase

        if (fall) begin
            ca <= vis ? ctl[7:4] : 4'hF;
            stb <= vis;
            sig <= sig_n;
            o_wav <= wav_n;
            irq <= ia;
            o_vol <= vol;
        end

        if (!rstn || por) begin
            osc_last <= 5'd0;
            scan <= IDLE_SCAN;
            idle <= 2'd1;
            off <= 1'b1;
            ia <= 1'b0;
            irq <= 1'b0;
            fresh <= 1'b0;
            sig <= 16'sd0;
            sig_n <= 16'sd0;
            adc_n <= 5'd0;
            vis <= 1'b0;
            stp <= 1'b1;
            stb <= 1'b0;
            ca <= 4'hF;
            w_v <= 1'b0;
            w_need <= 1'b0;
            we_fl <= 1'b0; we_fh <= 1'b0; we_vol <= 1'b0; we_dat <= 1'b0; we_ptr <= 1'b0; we_ctl <= 1'b0;
            we_siz <= 1'b0; we_acc <= 1'b0; we_ph <= 1'b0; we_pd <= 1'b0;
        end
        if (por) begin
            sw <= sw + 5'd1;
            wa <= sw;
            wd <= 8'hFF; wdat <= 8'hFF; wacc <= 24'hFFFFFF; wph <= 1'b1; wpd <= 1'b1;
            we_fl <= 1'b1; we_fh <= 1'b1; we_vol <= 1'b1; we_dat <= 1'b1; we_ptr <= 1'b1; we_ctl <= 1'b1;
            we_siz <= 1'b1; we_acc <= 1'b1; we_ph <= 1'b1; we_pd <= 1'b1;
            oir <= 5'd0;
            adc <= 8'd0;
        end
    end
endmodule

`default_nettype wire
