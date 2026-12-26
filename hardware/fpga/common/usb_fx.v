// SPDX-License-Identifier: CERN-OHL-P-2.0
// USB のホスト（フルスピード 12 Mbit/s）：USB-A の口に挿した、FT2232 と同じ形の USB シリアルを開き、2 番目の口（B、115200 8N1）へ
// 8 つの値を送り続ける。相手は、画のコンポジットを受ける板（Tang Nano 20K。書込み器の BL616 が FT2232 の形で見える）。
//
//   送る 10 byte：C5、値 8 つ、その 9 byte の和の下 8 bit。値が替わるか 16 ms たつごとに 1 組
//   1 秒、値の知らせ（fx_t の反転）が来なければ、値を 0 にして送る
//   相手の送ってくる文字も読み続ける（読まないと、相手の橋の溜めが詰まるおそれがある。LOG-146）。行の中の「u=1/HH」（受けた値の
//   排他的論理和）を st に写す
//
// 線は FPGA のピンに直につながる（板に 15 kΩ の引下げ、間は 0 Ω）。1 bit は 4 周期で、受ける側は変わり目に位相を合わせる。
// 時計は 48 MHz ちょうどを別の PLL で作る（USB の許しは ±0.25 %）。
//   st：2-0 今の段（1 挿さるのを待つ、2 リセット、3 立ち上がり待ち、4 設定、5 動いている）、3 相手が値を受けている、
//       7-4 リセットした回数、15-8 相手の知らせた排他的論理和、23-16 相手が受け取った組の数、31-24 読んだ文字の数
`default_nettype none

module usb_fx #(
    parameter integer MS = 48000            // 1 ms の周期の数（模擬で縮める）
) (
    input  wire        clk,                 // 48 MHz
    input  wire        rst,
    input  wire [63:0] fx,                  // 1 番の値が 7-0。fx_t の反転の前後で動かない
    input  wire        fx_t,
    input  wire        dp_i,
    input  wire        dn_i,
    output reg         dp_o = 1'b1,
    output reg         dn_o = 1'b0,
    output reg         oe = 1'b0,
    output wire [31:0] st,
    output wire [31:0] dbg                  // 確かめ用。下の終わりを見る
);
    localparam [7:0] P_OUT = 8'hE1, P_IN = 8'h69, P_SOF = 8'hA5, P_SETUP = 8'h2D,
                     P_D0 = 8'hC3, P_D1 = 8'h4B, P_ACK = 8'hD2, P_NAK = 8'h5A, P_STALL = 8'h1E;

    function [4:0] crc5(input [10:0] d);
        integer i;
        reg [4:0] c;
        begin
            c = 5'h1F;
            for (i = 0; i < 11; i = i + 1) c = {1'b0, c[4:1]} ^ ((c[0] ^ d[i]) ? 5'h14 : 5'h00);
            crc5 = ~c;
        end
    endfunction
    function [15:0] crc16(input [15:0] c, input b);
        crc16 = {1'b0, c[15:1]} ^ ((c[0] ^ b) ? 16'hA001 : 16'h0000);
    endfunction

    // ---------------------------------------------------------------- 線を受ける
    reg [2:0] ps = 3'b000, ns = 3'b000;
    reg dq = 1'b0;
    always @(posedge clk) begin
        ps <= {ps[1:0], dp_i};
        ns <= {ns[1:0], dn_i};
        dq <= ps[2];
    end
    wire dp = ps[2], dn = ns[2];
    wire se0 = !dp && !dn;
    reg [1:0] rph = 2'd0;
    always @(posedge clk) rph <= (dp != dq) ? 2'd1 : rph + 2'd1;
    wire rs = rph == 2'd2;                  // bit の真ん中

    reg r_on = 1'b0, r_syn = 1'b0;          // 聞いている、始まりの印を見た
    reg r_lv = 1'b1;
    reg [2:0] r_one = 3'd0, r_n = 3'd0;
    reg [1:0] r_z = 2'd0;
    reg [7:0] r_sh = 8'd0, r_pid = 8'd0;
    reg [9:0] r_cnt = 10'd0;                // PID の後の byte の数
    reg [15:0] r_crc = 16'd0;
    reg r_byte = 1'b0, r_end = 1'b0;
    reg listen = 1'b0;
    wire rb = dp == r_lv;                   // 変わらなければ 1
    wire [7:0] r_nx = {rb, r_sh[7:1]};
    always @(posedge clk) begin
        r_byte <= 1'b0;
        r_end <= 1'b0;
        if (!listen) begin
            r_on <= 1'b0;
            r_syn <= 1'b0;
            r_lv <= 1'b1;
            r_z <= 2'd0;
            r_cnt <= 10'd0;
        end else if (rs) begin
            if (se0) begin
                if (r_syn) r_end <= 1'b1;
                r_syn <= 1'b0;
                r_z <= 2'd0;
                r_lv <= 1'b1;
            end else begin
                r_lv <= dp;
                if (!r_syn) begin
                    r_z <= rb ? 2'd0 : (r_z == 2'd3) ? 2'd3 : r_z + 2'd1;
                    if (rb && r_z == 2'd3) begin
                        r_syn <= 1'b1;
                        r_on <= 1'b1;
                        r_one <= 3'd1;
                        r_n <= 3'd0;
                        r_cnt <= 10'd0;
                        r_pid <= 8'd0;
                        r_crc <= 16'hFFFF;
                    end
                end else if (r_one == 3'd6) begin
                    r_one <= 3'd0;          // 挟まれた 0
                end else begin
                    r_one <= rb ? r_one + 3'd1 : 3'd0;
                    r_sh <= r_nx;
                    r_n <= r_n + 3'd1;
                    if (r_pid != 8'd0) r_crc <= crc16(r_crc, rb);
                    if (r_n == 3'd7) begin
                        if (r_pid == 8'd0) r_pid <= r_nx;
                        else begin
                            r_byte <= 1'b1;
                            if (r_cnt != 10'h3FF) r_cnt <= r_cnt + 10'd1;
                        end
                    end
                end
            end
        end
    end
    wire r_data = (r_pid == P_D0 || r_pid == P_D1) && r_crc == 16'hB001;

    // ---------------------------------------------------------------- 線に出す（1 つの包み）
    reg t_go = 1'b0, t_on = 1'b0;
    reg [1:0] tph = 2'd0;
    reg [1:0] t_k = 2'd0;                   // 0 印、1 中身、2 検査、3 終わり
    reg [3:0] t_len = 4'd0, t_i = 4'd0;     // 中身の byte の数（PID を含む）
    reg [2:0] t_b = 3'd0, t_one = 3'd0;
    reg t_crc = 1'b0;                       // 後ろに検査を付ける
    reg [15:0] t_c = 16'd0;
    reg [7:0] t_byte;
    wire t_bit = (t_k == 2'd0) ? (t_b == 3'd7) : (t_k == 2'd1) ? t_byte[t_b] : ~t_c[0];
    wire t_stuff = t_one == 3'd6;
    wire tick = tph == 2'd3;
    reg bus_rst = 1'b0;
    always @(posedge clk) begin
        tph <= tph + 2'd1;
        if (bus_rst) begin
            {dp_o, dn_o, oe} <= 3'b001;
            t_on <= 1'b0;
        end else if (!t_on) begin
            {dp_o, dn_o, oe} <= 3'b100;
            tph <= 2'd0;
            if (t_go) begin
                t_on <= 1'b1;
                t_k <= 2'd0;
                t_b <= 3'd0;
                t_i <= 4'd0;
                t_one <= 3'd0;
                t_c <= 16'hFFFF;
                oe <= 1'b1;
            end
        end else if (tick) begin
            if (t_k == 2'd3) begin
                t_b <= t_b + 3'd1;
                if (t_b < 3'd2) {dp_o, dn_o} <= 2'b00;
                else if (t_b == 3'd2) {dp_o, dn_o} <= 2'b10;
                else t_on <= 1'b0;
            end else if (t_stuff) begin
                {dp_o, dn_o} <= {dn_o, dp_o};
                t_one <= 3'd0;
                if (t_k == 2'd1 && t_i == t_len) t_k <= 2'd3;
            end else begin
                if (!t_bit) {dp_o, dn_o} <= {dn_o, dp_o};
                t_one <= t_bit ? t_one + 3'd1 : 3'd0;
                t_b <= t_b + 3'd1;
                if (t_k == 2'd1 && t_i != 4'd0) t_c <= crc16(t_c, t_bit);
                if (t_k == 2'd2) t_c <= {1'b1, t_c[15:1]};
                if (t_b == 3'd7) begin
                    if (t_k == 2'd0) t_k <= 2'd1;
                    else begin
                        t_i <= t_i + 4'd1;
                        if (t_k == 2'd1 && t_i + 4'd1 == t_len) begin
                            if (t_crc) begin
                                t_k <= 2'd2;
                                t_i <= 4'd0;
                            end else if (!(t_bit && t_one == 3'd5)) t_k <= 2'd3;
                        end
                        if (t_k == 2'd2 && t_i == 4'd1) begin
                            if (t_bit && t_one == 3'd5) begin
                                t_k <= 2'd1;            // 最後に 0 を 1 つ挟んでから終わる
                                t_i <= t_len;
                            end else t_k <= 2'd3;
                        end
                    end
                end
            end
        end
    end

    // ---------------------------------------------------------------- 送る中身
    localparam [2:0] S_WAIT = 3'd1, S_RST = 3'd2, S_REC = 3'd3, S_CTL = 3'd4, S_RUN = 3'd5;
    localparam [3:0] N_CTL = 4'd10;
    reg [2:0] s = S_WAIT;
    reg [3:0] seq = 4'd0;
    function [63:0] ctl(input [3:0] q);     // 8 byte。先に送る方が下
        case (q)
            4'd0: ctl = 64'h00_00_00_00_00_01_05_00;    // 番地を 1 に
            4'd1: ctl = 64'h00_00_00_00_00_01_09_00;    // 構成 1
            4'd2: ctl = 64'h00_00_00_02_00_00_00_40;    // B の口：初めに戻す
            4'd3: ctl = 64'h00_00_00_02_00_01_00_40;    // 溜まった文字を捨てる（相手から来る方）
            4'd4: ctl = 64'h00_00_00_02_00_02_00_40;    // 同じく（相手へ行く方）
            4'd5: ctl = 64'h00_00_00_02_00_10_09_40;    // 16 ms たったら、溜まった分だけ返す
            4'd6: ctl = 64'h00_00_00_02_00_1A_03_40;    // 3 MHz ÷ 26 ＝ 115,385
            4'd7: ctl = 64'h00_00_00_02_00_08_04_40;    // 8N1
            4'd8: ctl = 64'h00_00_00_02_00_00_02_40;    // 流れの手順なし
            default: ctl = 64'h00_00_00_02_03_03_01_40; // DTR と RTS を立てる
        endcase
    endfunction
    reg [7:0] pid = 8'd0;
    reg [6:0] adr = 7'd0;
    reg [3:0] ep = 4'd0;
    reg [10:0] fr = 11'd0;
    reg [63:0] pay = 64'd0;
    reg [7:0] sum = 8'd0;
    wire [10:0] tok = (pid == P_SOF) ? fr : {ep, adr};
    wire is_tok = pid == P_SOF || pid == P_OUT || pid == P_IN || pid == P_SETUP;
    reg is_out = 1'b0;                      // 中身は値の 10 byte（そうでなければ設定の 8 byte）
    wire [3:0] pi = is_out ? t_i - 4'd2 : t_i - 4'd1;
    always @* begin
        if (t_i == 4'd0) t_byte = pid;
        else if (is_tok) t_byte = (t_i == 4'd1) ? tok[7:0] : {crc5(tok), tok[10:8]};
        else if (is_out && t_i == 4'd1) t_byte = 8'hC5;
        else if (is_out && t_i == 4'd10) t_byte = sum;
        else t_byte = pay[8 * pi[2:0] +: 8];
    end

    // ---------------------------------------------------------------- 値
    reg [2:0] fs = 3'b000;
    reg [63:0] val = 64'd0;
    reg [9:0] idle = 10'd0;                 // 知らせのない時間（ms）
    reg fresh = 1'b0;
    // ---------------------------------------------------------------- 進め方
    localparam [2:0] X_IDLE = 3'd0, X_SEND = 3'd1, X_GAP = 3'd2, X_HEAR = 3'd3, X_ACK = 3'd4;
    reg [2:0] x = X_IDLE;
    reg [1:0] step = 2'd0;                  // 0 フレームの頭、1 相手への札、2 中身
    reg [15:0] msc = 16'd0;
    reg [6:0] dly = 7'd0;
    reg [8:0] w = 9'd0;
    reg [7:0] bad = 8'd0, n_ok = 8'd0, n_rx = 8'd0, seen = 8'd0;
    reg [3:0] n_rst = 4'd0;
    reg [4:0] since = 5'd0;
    reg stat = 1'b0, otg = 1'b0, turn = 1'b0, alive = 1'b0, a_new = 1'b0;
    reg sent = 1'b0;
    reg [15:0] low = 16'd0;
    wire msk = msc == MS - 1;
    reg ok, miss, nak;
    // 相手の文字
    reg [47:0] ch = 48'd0;
    reg [7:0] d1 = 8'd0, d2 = 8'd0;
    function [4:0] hex(input [7:0] c);
        if (c >= "0" && c <= "9") hex = {1'b1, c[3:0]};
        else if (c >= "A" && c <= "F") hex = {1'b1, c[3:0] + 4'd9};
        else hex = 5'd0;
    endfunction
    wire [4:0] h1 = hex(ch[15:8]), h0 = hex(ch[7:0]);
    wire in_run = s == S_RUN;
    always @(posedge clk) begin
        t_go <= 1'b0;
        msc <= msk ? 16'd0 : msc + 16'd1;
        if (msk) fr <= fr + 11'd1;
        low <= (!se0 || oe) ? 16'd0 : (low == MS / 2) ? low : low + 16'd1;     // フレームの頭は毎 ms 出すので、その間に見る

        fs <= {fs[1:0], fx_t};
        if (fs[2] != fs[1]) begin
            val <= fx;
            fresh <= 1'b1;
            idle <= 10'd0;
        end else if (msk) begin
            if (idle == 10'd1000) val <= 64'd0;
            else idle <= idle + 10'd1;
        end
        if (msk && since != 5'd31) since <= since + 5'd1;

        if (r_byte) {d2, d1} <= {d1, r_sh};
        if (r_byte && in_run && !is_out && r_cnt > 10'd4) begin     // 頭の 2 byte（状態）と終わりの 2 byte（検査）を除く
            ch <= {ch[39:0], d2};
            n_rx <= n_rx + 8'd1;
            a_new <= 1'b1;
        end else a_new <= 1'b0;
        if (a_new && ch[47:32] == "u=" && ch[23:16] == "/" && h1[4] && h0[4]) begin
            alive <= ch[31:24] == "1";
            seen <= {h1[3:0], h0[3:0]};
        end

        ok = 1'b0;
        miss = 1'b0;
        nak = 1'b0;
        case (x)
            X_SEND: if (!t_on && !t_go) begin
                if (sent) begin
                    w <= 9'd0;
                    sent <= 1'b0;
                    if (step == 2'd0) begin
                        if (s == S_REC || dly != 7'd0) x <= X_IDLE;
                        else begin
                            step <= 2'd1;
                            x <= X_GAP;
                        end
                    end else if (step == 2'd1 && pid != P_IN) begin
                        step <= 2'd2;
                        x <= X_GAP;
                    end else begin
                        listen <= 1'b1;
                        x <= X_HEAR;
                    end
                end else begin
                    t_go <= 1'b1;
                    sent <= 1'b1;
                end
            end
            X_GAP: begin                    // 次の包みまで 3 bit あける
                w <= w + 9'd1;
                if (w == 9'd12) begin
                    x <= X_SEND;
                    if (step == 2'd1) begin
                        t_len <= 4'd3;
                        t_crc <= 1'b0;
                        is_out <= 1'b0;
                        if (s == S_CTL) begin
                            pid <= stat ? P_IN : P_SETUP;
                            ep <= 4'd0;
                        end else if (turn && (fresh || since >= 5'd16)) begin
                            pid <= P_OUT;
                            ep <= 4'd4;
                            fresh <= 1'b0;
                            pay <= val;
                            sum <= 8'hC5 + val[7:0] + val[15:8] + val[23:16] + val[31:24] + val[39:32] + val[47:40] + val[55:48] + val[63:56];
                        end else begin
                            pid <= P_IN;
                            ep <= 4'd3;
                        end
                    end else begin
                        t_crc <= 1'b1;
                        if (s == S_CTL) begin
                            pid <= P_D0;
                            t_len <= 4'd9;
                            pay <= ctl(seq);
                        end else begin
                            pid <= otg ? P_D1 : P_D0;
                            t_len <= 4'd11;
                            is_out <= 1'b1;
                        end
                    end
                end
            end
            X_HEAR: begin
                if (r_end) begin
                    listen <= 1'b0;
                    w <= 9'd0;
                    if (step == 2'd1) begin                 // 読んだ
                        if (r_data) x <= X_ACK;
                        else begin
                            x <= X_IDLE;
                            nak = r_pid == P_NAK;
                            ok = r_pid == P_STALL && s == S_CTL;     // 受けない頼みは飛ばす
                            miss = !nak && !ok;
                        end
                    end else begin
                        x <= X_IDLE;
                        ok = r_pid == P_ACK;
                        nak = r_pid == P_NAK;
                        miss = !ok && !nak;
                    end
                end else if (!r_on) begin
                    w <= w + 9'd1;
                    if (w == 9'd400) begin
                        listen <= 1'b0;
                        x <= X_IDLE;
                        miss = 1'b1;
                    end
                end else if (msc > MS - 2000) begin         // 終わりの印が来ない
                    listen <= 1'b0;
                    x <= X_IDLE;
                    miss = 1'b1;
                end
            end
            X_ACK: begin
                w <= w + 9'd1;
                if (w == 9'd14) begin
                    pid <= P_ACK;
                    t_len <= 4'd1;
                    t_crc <= 1'b0;
                    t_go <= 1'b1;
                end
                if (w > 9'd16 && !t_on) begin
                    x <= X_IDLE;
                    ok = 1'b1;
                end
            end
            default: ;
        endcase

        if (ok || nak) bad <= 8'd0;
        if (miss) bad <= bad + 8'd1;
        if (ok && s == S_CTL) begin
            dly <= 7'd10;
            stat <= !stat;
            if (stat) begin
                if (seq == 4'd0) adr <= 7'd1;
                seq <= seq + 4'd1;
                if (seq == N_CTL - 4'd1) begin
                    s <= S_RUN;
                    otg <= 1'b0;
                end
            end
        end
        if (in_run && is_out) begin
            if (ok) begin
                otg <= !otg;
                n_ok <= n_ok + 8'd1;
                since <= 5'd0;
            end else if (nak || miss) fresh <= 1'b1;        // もう一度送る
        end

        if (msk) begin
            if (dly != 7'd0) dly <= dly - 7'd1;
            turn <= !turn;
            case (s)
                S_WAIT: begin
                    alive <= 1'b0;
                    if (!(dp && !dn)) dly <= 7'd100;
                    else if (dly == 7'd0) begin
                        s <= S_RST;
                        dly <= 7'd50;
                        bus_rst <= 1'b1;
                        n_rst <= n_rst + 4'd1;
                    end
                end
                S_RST: if (dly == 7'd0) begin
                    bus_rst <= 1'b0;
                    s <= S_REC;
                    dly <= 7'd50;
                end
                default: begin
                    if (s == S_REC && dly == 7'd0) begin
                        s <= S_CTL;
                        seq <= 4'd0;
                        stat <= 1'b0;
                        adr <= 7'd0;
                        bad <= 8'd0;
                    end
                    if (x == X_IDLE) begin
                        x <= X_SEND;
                        step <= 2'd0;
                        pid <= P_SOF;
                        t_len <= 4'd3;
                        t_crc <= 1'b0;
                        is_out <= 1'b0;
                        sent <= 1'b0;
                    end
                end
            endcase
        end
        if (rst || (s >= S_REC && (low == MS / 2 || bad == 8'd200))) begin
            s <= S_WAIT;
            dly <= 7'd100;
            bus_rst <= 1'b0;
            x <= X_IDLE;
            listen <= 1'b0;
            bad <= 8'd0;
        end
    end
    assign st = {n_rx, n_ok, seen, n_rst, alive, s};

    // 確かめ用：最後に聞いた PID、返事のなかった数（計）、設定の何番目か・読む方か、包みの段、線の今の値
    reg [7:0] l_pid = 8'd0, l_miss = 8'd0;
    always @(posedge clk) begin
        if (r_end) l_pid <= r_pid;
        if (miss) l_miss <= l_miss + 8'd1;
    end
    assign dbg = {l_pid, l_miss, seq, 3'd0, stat, 1'b0, x, 2'b00, dp, dn};
endmodule

`default_nettype wire
