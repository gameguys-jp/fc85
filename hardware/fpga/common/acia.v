// SPDX-License-Identifier: CERN-OHL-P-2.0
// HD6850 ACIA（MIDI。input.md §07、台帳 docs/parts/MC6850.md）。エミュレータ（chips の hd6850.rs と board の
// console.rs）と同じ時刻で動くように書く。模型の約束（受信の時刻、FE・PE を作らないこと、CTS̅・DCD̅ は Low）は
// エミュレータの側が正。
//
// - 送受信のクロックは CPU の 16 クロック（500 kHz）。エミュレータでは時刻 0（fc85_host の t0）から 16 クロック
//   ごとに縁が来て、68000 のアクセスは S0 の時刻に効く（その時刻までの縁を先に進める）。ここでは書く値と UDS が
//   S4 まで来ないので、送受信の部を、エミュレータの縁より SH 周期（48 MHz）遅れた縁で進め、アクセスは S0 から
//   13 周期後（S4 の立上りの次の周期）に効かせる。どちらも同じだけ遅れるので、縁とアクセスの前後はエミュレータと
//   同じになる（S0 が 16 の倍数のクロックなら縁が先）。
// - IRQ̅（レベル 5）は遅らせない：エミュレータの縁から遅れた縁までの間は、次の縁の後の値（先読み）を出す。
//   irq_s0 は、いまのバスサイクルの S0 の時点の IRQ̅（INPUT_IRQ_STATUS の MIDI のビット）。
// - 送信：TDR を書いたとき送信が空いていれば、次の縁からスタートビットを出し、1 文字の縁の数（CR の語の形と
//   分周。÷1 は ÷16 と同じ）の縁で送り終える。送り終えた縁で TDR が埋まっていれば、続けて送る。
// - 受信：線を縁ごとに見て、Low を見た縁を 1 つ目と数える。半ビットの縁で High なら始めからやり直す（偽の
//   スタート）。データはビットの中央の縁で取り、1 文字の縁の数の縁で RDR に入れる（RDRF のままなら捨てて
//   OVRN）。エミュレータでは、線に来た byte はその時刻の後の最初の縁から 1 文字の縁の数で RDR に入るので、Low を
//   見た縁の 1 つ前の縁に線に来たのと同じになる。パリティとストップのビットは見ない（FE・PE は 0）。
//   次のスタートは、最後のビットの中央が High だったら、その次の縁から探す（ew・eb・en。DR-278）。送る側の時計の方が
//   速いと、間を空けない次の文字は、1 文字の縁を数え終わる前に始まる。数え終わるまで待つと、続く文字のたびに読む
//   位置が遅れ、やがて隣のビットを読む。時計が同じなら、次の文字は数え終わった次の縁に始まり、どちらでも同じになる。
// - 受信の途中でマスタリセットを書かれた文字と、マスタリセットの間に始まった文字は、終わりまで数えるだけにして
//   捨てる（sk。エミュレータと同じ。DR-277）。資料の部品は、リセットが解けた時に線が Low なら、そこをスタートと
//   見る見込みで、MIDI のクロック F8 を FC（ストップ）と読み違えうる [V]。
// - 電源投入の後は、マスタリセット（CR1:0＝11）を書くまで動かない（状態は 0、IRQ̅ は出さない）。RESET の
//   端子はない（RESET 命令では戻らない）。
`default_nettype none

module acia #(
    parameter integer SH = 10,
    parameter [9:0] LINE = 10'd160     // マスタリセットの間に始まった文字の縁の数（MIDI の線は 8N1、÷16）
) (
    input  wire       clk,         // 1 台の時計（48 MHz）
    input  wire       por,         // 電源投入のリセットの間（マスタリセットを待つ状態に戻す）
    input  wire       t0,          // 時刻 0 の周期（fc85_host）
    input  wire       cpu_rise,    // この周期の終わりが CPU の立上り
    input  wire       asn,
    input  wire       rw,
    input  wire       udsn,
    input  wire       sel,         // ACIA の番地（AS が Low の間）
    input  wire       rs,          // A1
    input  wire [7:0] din,         // CPU の D15–D8
    output reg  [7:0] q = 8'hFF,   // 読んだ値（アクセスの周期から次のアクセスまで保つ）
    output wire       irq,         // IRQ̅ が Low（レベル 5）
    output reg        irq_s0 = 1'b0,
    input  wire       rxd,         // MIDI IN の線（High が休み）
    output reg        txd = 1'b1,  // MIDI OUT の線
    // 観察（模擬）
    output wire       tick,        // この周期の終わりで送受信の部が進む（エミュレータの縁の SH 周期後）
    output wire       rx_start,    // この縁でスタートを見た
    output wire       rx_done,     // この縁で 1 文字を受け終えた（線の値は rx_byte。OVRN やマスタリセットで捨てるものも）
    output wire [7:0] rx_byte,
    output wire       tx_done,     // この縁で 1 文字を送り終えた（値は tx_byte）
    output wire [7:0] tx_byte
);
    // ---------------------------------------------------------------- 縁
    // ph は時刻 0 からの周期の数を 96（CPU の 16 クロック）で割った余り。エミュレータの縁は ph＝0 の周期の終わり
    reg [6:0] ph = 0;
    always @(posedge clk) ph <= t0 ? 7'd1 : (ph == 7'd95) ? 7'd0 : ph + 7'd1;
    wire tk = ph == SH;
    wire ahead = ph != 7'd0 && ph <= SH;     // エミュレータの縁は過ぎたが、ここではまだ進めていない
    assign tick = tk;

    // ---------------------------------------------------------------- 状態
    reg [7:0] cr = 8'h00;
    reg mr = 1'b1;                   // マスタリセットの中
    reg [7:0] rdr = 0, tdr = 0, tsr = 0, rsh = 0;
    reg rdrf = 1'b0, ovrn = 1'b0, tdf = 1'b0;
    reg tb = 1'b0, t64 = 1'b0, rb = 1'b0, r64 = 1'b0, sk = 1'b0;
    reg ew = 1'b0, eb = 1'b0, es = 1'b0;     // 最後のビットの中央を過ぎた、次の文字が始まった、それを捨てる
    reg [5:0] en = 0;                       // 次の文字が始まってからの縁の数
    reg [9:0] te = 0, tf = 0, re = 0, rf = 0;
    reg [2:0] tws = 0;
    reg [1:0] rsync = 2'b11;
    always @(posedge clk) rsync <= {rsync[0], rxd};
    wire rxs = rsync[1];

    // 1 文字の縁の数（スタート、データ、パリティ、ストップ。hd6850.rs の frame_bits×分周）
    function [9:0] fclk(input [2:0] ws, input d64);
        reg [3:0] nb;
        begin
            nb = (ws == 3'd2 || ws == 3'd3 || ws == 3'd5) ? 4'd10 : 4'd11;
            fclk = d64 ? {nb, 6'd0} : {2'b00, nb, 4'd0};
        end
    endfunction
    function [7:0] dmask(input [2:0] ws);
        dmask = ws[2] ? 8'hFF : 8'h7F;
    endfunction
    // 送信の線のビット（0 がスタート）
    function txbit(input [3:0] b, input [7:0] d, input [2:0] ws);
        reg [3:0] nd;
        begin
            nd = ws[2] ? 4'd8 : 4'd7;
            if (b == 4'd0) txbit = 1'b0;
            else if (b <= nd) txbit = d[b - 4'd1];
            else if (b == nd + 4'd1 && ws != 3'd4 && ws != 3'd5) txbit = (^(d & dmask(ws))) ^ ws[0];
            else txbit = 1'b1;
        end
    endfunction

    function irq_of(input m, input [7:0] c, input rf_, input ov, input td);
        irq_of = !m && ((c[7] && (rf_ || ov)) || (c[6:5] == 2'b01 && !td));
    endfunction

    // ---------------------------------------------------------------- アクセス
    // AS が落ちた後の最初の CPU の立上り（S4）の次の周期で効かせる（S0 から 13 周期）。奇数番地のバイトの読出しは
    // VPA を返さない（バスエラー）ので、効かせない
    reg as_d = 1'b1, pend = 1'b0, acc = 1'b0, irq_r = 1'b0;
    always @(posedge clk) begin
        as_d <= asn;
        if (cpu_rise) irq_r <= irq;
        if (as_d && !asn) irq_s0 <= irq_r;
        acc <= 1'b0;
        if (asn) pend <= 1'b0;
        else if (as_d) pend <= sel;
        else if (pend && cpu_rise) begin
            pend <= 1'b0;
            acc <= sel && (!rw || !udsn);
        end
    end

    // ---------------------------------------------------------------- 次の状態（縁、続けてアクセス）
    reg [7:0] n_cr, n_rdr, n_tdr, n_tsr, n_rsh, n_q;
    reg n_mr, n_rdrf, n_ovrn, n_tdf, n_tb, n_t64, n_rb, n_r64, n_sk, n_ew, n_eb, n_es;
    reg [5:0] n_en;
    reg [9:0] n_te, n_tf, n_re, n_rf;
    reg [2:0] n_tws;
    reg [9:0] e1;
    reg [3:0] bi;
    reg done_t, start_r;
    always @* begin
        n_cr = cr; n_mr = mr; n_rdr = rdr; n_tdr = tdr; n_tsr = tsr; n_rsh = rsh; n_q = q;
        n_rdrf = rdrf; n_ovrn = ovrn; n_tdf = tdf; n_tb = tb; n_t64 = t64; n_rb = rb; n_r64 = r64; n_sk = sk;
        n_ew = ew; n_eb = eb; n_es = es; n_en = en;
        n_te = te; n_tf = tf; n_re = re; n_rf = rf; n_tws = tws;
        done_t = 1'b0; start_r = 1'b0;
        e1 = 10'd0; bi = 4'd0;
        if (tk) begin
            // 送信
            if (tb && !mr) begin
                if (te + 10'd1 == tf) begin
                    done_t = 1'b1;
                    n_te = 10'd0;
                    if (tdf) begin
                        n_tsr = tdr & dmask(cr[4:2]);
                        n_tdf = 1'b0;
                        n_tf = fclk(cr[4:2], cr[1:0] == 2'b10);
                        n_tws = cr[4:2];
                        n_t64 = cr[1:0] == 2'b10;
                    end else begin
                        n_tb = 1'b0;
                    end
                end else begin
                    n_te = te + 10'd1;
                end
            end
            // 受信
            if (rb) begin
                e1 = re + 10'd1;
                n_re = e1;
                if (r64 ? e1[5:0] == 6'd32 : e1[3:0] == 4'd8) begin
                    bi = r64 ? e1[9:6] : e1[7:4];
                    if (bi == 4'd0) begin
                        if (rxs) n_rb = 1'b0;                    // 偽のスタート
                    end else if (bi <= 4'd8) begin
                        n_rsh[bi - 4'd1] = rxs;
                    end
                    if (bi == (r64 ? rf[9:6] : rf[7:4]) - 4'd1) n_ew = rxs;
                end
                if (eb) n_en = en + 6'd1;
                else if (ew && !rxs) begin
                    start_r = 1'b1;
                    n_eb = 1'b1;
                    n_en = 6'd1;
                    n_es = mr;
                end
                if (e1 == rf) begin
                    n_rb = n_eb;                                 // 次の文字がもう始まっていれば、その続きを数える
                    n_re = {4'd0, n_en};
                    n_rf = mr ? LINE : fclk(cr[4:2], cr[1:0] == 2'b10);
                    n_r64 = !mr && cr[1:0] == 2'b10;
                    n_sk = n_es;
                    n_ew = 1'b0;
                    n_eb = 1'b0;
                    if (sk) ;                                    // 捨てる
                    else if (rdrf) n_ovrn = 1'b1;
                    else begin
                        n_rdr = rsh & dmask(cr[4:2]);
                        n_rdrf = 1'b1;
                    end
                end
            end else if (!rxs) begin
                start_r = 1'b1;
                n_rb = 1'b1;
                n_re = 10'd1;
                n_rf = mr ? LINE : fclk(cr[4:2], cr[1:0] == 2'b10);
                n_r64 = !mr && cr[1:0] == 2'b10;
                n_sk = mr;
            end
        end
        if (acc) begin
            if (rw) begin
                if (!rs) n_q = n_mr ? 8'h00 : {irq_of(n_mr, n_cr, n_rdrf, n_ovrn, n_tdf), 1'b0, n_ovrn, 4'b0000,
                                              n_rdrf} | {6'd0, !n_tdf, 1'b0};
                else begin
                    n_q = n_rdr;
                    n_rdrf = 1'b0;
                    n_ovrn = 1'b0;
                end
            end else if (!rs) begin
                n_cr = din;
                if (din[1:0] == 2'b11) begin
                    n_mr = 1'b1;
                    n_rdrf = 1'b0; n_ovrn = 1'b0; n_tdf = 1'b0;
                    n_tb = 1'b0; n_te = 10'd0; n_sk = 1'b1; n_es = 1'b1;
                end else begin
                    n_mr = 1'b0;
                end
            end else if (!n_mr) begin
                n_tdr = din;
                n_tdf = 1'b1;
                if (!n_tb) begin
                    n_tsr = din & dmask(n_cr[4:2]);
                    n_tdf = 1'b0;
                    n_tb = 1'b1;
                    n_te = 10'd0;
                    n_tf = fclk(n_cr[4:2], n_cr[1:0] == 2'b10);
                    n_tws = n_cr[4:2];
                    n_t64 = n_cr[1:0] == 2'b10;
                end
            end
        end
    end

    always @(posedge clk) begin
        cr <= n_cr; mr <= n_mr; rdr <= n_rdr; tdr <= n_tdr; tsr <= n_tsr; rsh <= n_rsh; q <= n_q;
        rdrf <= n_rdrf; ovrn <= n_ovrn; tdf <= n_tdf; tb <= n_tb; t64 <= n_t64; rb <= n_rb; r64 <= n_r64; sk <= n_sk;
        ew <= n_ew; eb <= n_eb; es <= n_es; en <= n_en;
        te <= n_te; tf <= n_tf; re <= n_re; rf <= n_rf; tws <= n_tws;
        txd <= (!n_tb || n_te == 10'd0) ? 1'b1 :
               txbit(n_t64 ? (n_te - 10'd1) >> 6 : (n_te - 10'd1) >> 4, n_tsr, n_tws);
        if (por) begin
            cr <= 8'h00; mr <= 1'b1; rdrf <= 1'b0; ovrn <= 1'b0; tdf <= 1'b0; tb <= 1'b0; rb <= 1'b0;
            ew <= 1'b0; eb <= 1'b0;
            txd <= 1'b1;
        end
    end

    // ---------------------------------------------------------------- IRQ̅
    // 次の縁の後の値：受信が RDR に入れるか、送信が送り終えて TDR を移すか
    wire rx_end = rb && re + 10'd1 == rf;
    wire rx_fin = rx_end && !mr && !sk;
    wire tx_fin = !mr && tb && te + 10'd1 == tf;
    wire irq_now = irq_of(mr, cr, rdrf, ovrn, tdf);
    wire irq_next = irq_of(mr, cr, rdrf | rx_fin, ovrn | (rx_fin & rdrf), tdf & !tx_fin);
    assign irq = ahead ? irq_next : irq_now;

    assign rx_start = start_r;
    assign rx_done = tk && rx_end;
    assign rx_byte = rsh;
    assign tx_done = done_t;
    assign tx_byte = tsr;
endmodule

`default_nettype wire
