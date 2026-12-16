// SPDX-License-Identifier: CERN-OHL-P-2.0
// TI TMS32010（エミュレータ chips/src/tms32010.rs に合わせる。事実と出典は docs/parts/TMS32010.md）。
//
// ce の 1 回を 1 マシンサイクル（CLKOUT の 1 周期）とし、エミュレータの tick の 1 回と同じことをする。ce の間は
// 6 周期以上あける（48 MHz で CLKOUT 5 MHz なら 9〜10 周期）。ce の周期を t0 として：
//   t0  RS・再開・複数サイクルの命令の途中・割込みの受付を決める。命令なら PA にその番地を出して読む（pre）
//   t2  命令の語を受け取り、オペランドの番地を決めてデータ RAM を読む。分岐なら次の語を読む。IN なら den
//   t4  実行（データ RAM の値、分岐の先の語、IN の値はここで揃う）。書込みは t5 にデータ RAM に入る
// TBLR・TBLW のプログラムメモリの読み書きは 2 サイクル目の t0〜t2（エミュレータと同じ）。
// プログラムメモリは外にあり、pre の周期の PA を次の縁で読んで、その次の周期に pd に出す（2 周期の遅れ）。
// 書込みは pwe の周期の PA と pwd。IN は den の周期に din を取り、OUT は wen の周期に dout を出す。
// RS・INT・BIO のピンは毎周期見る（INT の立下りで INTF を立てる）。ピンの変化は ce の 2 周期前までに済ませる。
// データ RAM は 144 語で、それより上の番地は読むと 0、書込みは捨てる（エミュレータと同じ）。
`default_nettype none

module tms32010 (
    input  wire        clk,
    input  wire        ce,
    input  wire        rs_n,
    input  wire        int_n,
    input  wire        bio_n,
    output reg  [11:0] pa = 12'd0,
    output reg         pre = 1'b0,
    input  wire [15:0] pd,
    output reg         pwe = 1'b0,
    output reg  [15:0] pwd = 16'd0,
    output reg  [2:0]  port = 3'd0,
    output reg         den = 1'b0,
    input  wire [15:0] din,
    output reg         wen = 1'b0,
    output reg  [15:0] dout = 16'd0,
    output reg  [2:0]  kind = 3'd0      // そのサイクルの種類（K_*。記録と試験のため）
);
    localparam [2:0] K_RESET = 3'd0, K_RESTART = 3'd1, K_EXEC = 3'd2, K_BUSY = 3'd3, K_INT = 3'd4;

    // ---- レジスタ ----
    reg [31:0] acc = 32'd0, p = 32'd0;
    reg [15:0] t = 16'd0, ar0 = 16'd0, ar1 = 16'd0;
    reg        arp = 1'b0, dp = 1'b0;
    reg [11:0] pc = 12'd0, s0 = 12'd0, s1 = 12'd0, s2 = 12'd0, s3 = 12'd0;
    reg        ov = 1'b0, ovm = 1'b0, intm = 1'b1, intf = 1'b0;
    reg        rs_low = 1'b1, restart = 1'b0, int_q = 1'b1, int_block = 1'b0;
    reg [1:0]  busy = 2'd0;
    reg        pend = 1'b0, pend_w = 1'b0;
    reg [11:0] pend_a = 12'd0;
    reg [7:0]  pend_d = 8'd0;
    reg [15:0] illegal = 16'd0;         // 未定義の命令の数（エミュレータの illegal_count の下位）

    // ---- データ RAM（ra を次の縁で読む。書込みは rwe の次の縁） ----
    reg [15:0] ram [0:255];
    reg [7:0]  ra = 8'd0, rwa = 8'd0;
    reg        rwe = 1'b0;
    reg [15:0] rwd = 16'd0, rq = 16'd0;
    integer k;
    initial for (k = 0; k < 256; k = k + 1) ram[k] = 16'd0;
    always @(posedge clk) begin
        if (rwe && rwa < 8'd144) ram[rwa] <= rwd;
        rq <= ram[ra];
    end

    // ---- 段 ----
    localparam [2:0] S_IDLE = 3'd0, S_T1 = 3'd1, S_T2 = 3'd2, S_T3 = 3'd3, S_T4 = 3'd4,
                     S_TB1 = 3'd5, S_TB2 = 3'd6;
    reg [2:0]  st = S_IDLE;
    reg [15:0] op = 16'd0, din_q = 16'd0;
    reg [7:0]  ea = 8'd0;
    wire [7:0] hi = op[15:8];

    // オペランドを使う命令（エミュレータで operand を呼ぶもの。MAR と SST は間接のときだけ AR を変える）
    function mem_op(input [7:0] h);
        mem_op = (h <= 8'h31) || h == 8'h38 || h == 8'h39 || (h >= 8'h40 && h <= 8'h50) ||
                 (h >= 8'h58 && h <= 8'h6D) || h == 8'h6F || (h >= 8'h78 && h <= 8'h7D);
    endfunction
    // 次の語（分岐の先）を読む命令
    function br_op(input [7:0] h);
        br_op = h == 8'hF4 || h == 8'hF5 || h == 8'hF6 || h >= 8'hF8;
    endfunction

    // 加算と減算（オーバーフローで OV、OVM なら飽和）。{オーバーフロー, 結果}
    function [32:0] addf(input [31:0] old, input [31:0] v, input sub, input m);
        reg [31:0] r;
        reg o;
        begin
            r = sub ? old - v : old + v;
            o = sub ? ((old[31] ^ v[31]) & (old[31] ^ r[31])) : (~(old[31] ^ v[31]) & (old[31] ^ r[31]));
            if (o && m) r = old[31] ? 32'h8000_0000 : 32'h7FFF_FFFF;
            addf = {o, r};
        end
    endfunction

    // 掛け算（0x8000 × 0x8000 は 0xC0000000。台帳 §4.3）
    function [31:0] mulf(input [15:0] a, input [15:0] b);
        reg signed [31:0] m;
        begin
            m = $signed(a) * $signed(b);    // 符号なしの値と混ぜない（混ぜると 0 で広げる）
            mulf = (a == 16'h8000 && b == 16'h8000) ? 32'hC000_0000 : m;
        end
    endfunction

    wire [15:0] status = {ov, ovm, intm, 4'b1111, arp, 7'b1111111, dp};

    // t4 の計算の途中の値
    reg [15:0] d, cur, v, a0n, a1n;
    reg        arpn, dpn, ovn, ovmn, intmn, ib, pushv, popv, ilg;
    reg [31:0] accn, pn, sh;
    reg [32:0] ar_;
    reg [15:0] tn;
    reg [11:0] pcn, pushw;
    reg [1:0]  cyc;
    reg        we1;
    reg [7:0]  wa1;
    reg [15:0] wd1;

    always @(posedge clk) begin
        pre <= 1'b0; pwe <= 1'b0; den <= 1'b0; wen <= 1'b0; rwe <= 1'b0;
        int_q <= int_n;

        if (ce) begin
            st <= S_IDLE;
            if (rs_low) kind <= K_RESET;
            else if (restart) begin
                restart <= 1'b0;
                kind <= K_RESTART;
            end else if (busy != 2'd0) begin
                kind <= K_BUSY;
                busy <= busy - 2'd1;
                if (busy == 2'd2 && pend) begin
                    pend <= 1'b0;
                    if (!pend_w) begin
                        pa <= pend_a; pre <= 1'b1; st <= S_TB1;
                    end else begin
                        ra <= pend_d; st <= S_TB1;
                    end
                end
            end else if (!int_block && !intm && (intf || !int_q)) begin
                kind <= K_INT;
                {s0, s1, s2, s3} <= {pc, s0, s1, s2};
                pc <= 12'd2;
                intm <= 1'b1;
                intf <= 1'b0;
            end else begin
                kind <= K_EXEC;
                int_block <= 1'b0;
                pa <= pc; pre <= 1'b1;
                pc <= pc + 12'd1;
                st <= S_T1;
            end
        end else begin
            case (st)
                S_T1: st <= S_T2;
                S_T2: begin
                    // 命令の語が来た。オペランドの番地（SST の直接はページ 1）
                    op <= pd;
                    if (pd[7] && mem_op(pd[15:8])) ea <= arp ? ar1[7:0] : ar0[7:0];
                    else if (pd[15:8] == 8'h7C) ea <= {1'b1, pd[6:0]};
                    else ea <= {dp, pd[6:0]};
                    if (pd[7] && mem_op(pd[15:8])) ra <= arp ? ar1[7:0] : ar0[7:0];
                    else if (pd[15:8] == 8'h7C) ra <= {1'b1, pd[6:0]};
                    else ra <= {dp, pd[6:0]};
                    if (br_op(pd[15:8])) begin
                        pa <= pc; pre <= 1'b1;
                    end
                    if (pd[15:11] == 5'b01000) begin
                        port <= pd[10:8]; den <= 1'b1;
                    end
                    st <= S_T3;
                end
                S_T3: begin
                    if (den) din_q <= din;
                    st <= S_T4;
                end
                S_T4: begin
                    st <= S_IDLE;
                    d = (ea < 8'd144) ? rq : 16'd0;
                    a0n = ar0; a1n = ar1; arpn = arp; dpn = dp; ovn = ov; ovmn = ovm; intmn = intm;
                    accn = acc; pn = p; tn = t; pcn = pc; ib = 1'b0; pushv = 1'b0; popv = 1'b0;
                    pushw = 12'd0; ilg = 1'b0; cyc = 2'd1; we1 = 1'b0; wa1 = ea; wd1 = 16'd0;
                    // 間接の後処理（AR の下位 9 bit の増減と次の ARP）
                    if (op[7] && mem_op(hi)) begin
                        cur = arp ? ar1 : ar0;
                        v = cur;
                        if (op[5]) v = v + 16'd1;
                        if (op[4]) v = v - 16'd1;
                        if (op[5] | op[4]) begin
                            if (arp) a1n = {cur[15:9], v[8:0]};
                            else a0n = {cur[15:9], v[8:0]};
                        end
                        if (!op[3]) arpn = op[0];
                    end
                    if (hi <= 8'h0F) begin
                        ar_ = addf(acc, {{16{d[15]}}, d} << hi[3:0], 1'b0, ovm);
                        accn = ar_[31:0]; ovn = ov | ar_[32];
                    end else if (hi <= 8'h1F) begin
                        ar_ = addf(acc, {{16{d[15]}}, d} << hi[3:0], 1'b1, ovm);
                        accn = ar_[31:0]; ovn = ov | ar_[32];
                    end else if (hi <= 8'h2F) begin
                        accn = {{16{d[15]}}, d} << hi[3:0];
                    end else if (hi == 8'h30 || hi == 8'h31) begin
                        we1 = 1'b1; wd1 = hi[0] ? a1n : a0n;
                    end else if (hi == 8'h38) a0n = d;
                    else if (hi == 8'h39) a1n = d;
                    else if (hi >= 8'h40 && hi <= 8'h47) begin
                        we1 = 1'b1; wd1 = din_q; cyc = 2'd2;
                    end else if (hi >= 8'h48 && hi <= 8'h4F) begin
                        cyc = 2'd2;
                    end else if (hi == 8'h50) begin
                        we1 = 1'b1; wd1 = acc[15:0];
                    end else if (hi >= 8'h58 && hi <= 8'h5F) begin
                        sh = acc << hi[2:0];
                        we1 = 1'b1; wd1 = sh[31:16];
                    end else case (hi)
                        8'h60, 8'h61, 8'h62, 8'h63: begin
                            ar_ = addf(acc, hi[0] ? {16'd0, d} : {d, 16'd0}, hi[1], ovm);
                            accn = ar_[31:0]; ovn = ov | ar_[32];
                        end
                        8'h64: begin
                            sh = acc - {1'b0, d, 15'd0};
                            accn = sh[31] ? acc << 1 : (sh << 1) + 32'd1;
                        end
                        8'h65: accn = {d, 16'd0};
                        8'h66: accn = {16'd0, d};
                        8'h67, 8'h7D: begin
                            pushv = 1'b1; pushw = pc; cyc = 2'd3;
                        end
                        8'h68: ;
                        8'h69: begin
                            we1 = ea != 8'hFF; wa1 = ea + 8'd1; wd1 = d;
                        end
                        8'h6A: tn = d;
                        8'h6B, 8'h6C: begin
                            tn = d;
                            ar_ = addf(acc, p, 1'b0, ovm);
                            accn = ar_[31:0]; ovn = ov | ar_[32];
                            if (hi == 8'h6B) begin      // LTD は DMOV も
                                we1 = ea != 8'hFF; wa1 = ea + 8'd1; wd1 = d;
                            end
                        end
                        8'h6D: begin
                            pn = mulf(t, d); ib = 1'b1;
                        end
                        8'h6E: dpn = op[0];
                        8'h6F: dpn = d[0];
                        8'h70: a0n = {8'd0, op[7:0]};
                        8'h71: a1n = {8'd0, op[7:0]};
                        8'h78: accn = acc ^ {16'd0, d};
                        8'h79: accn = acc & {16'd0, d};
                        8'h7A: accn = acc | {16'd0, d};
                        8'h7B: begin
                            ovn = d[15]; ovmn = d[14]; arpn = d[8]; dpn = d[0];
                        end
                        8'h7C: begin
                            we1 = 1'b1; wd1 = status;
                        end
                        8'h7E: accn = {24'd0, op[7:0]};
                        8'h7F: case (op[7:0])
                            8'h80: ;
                            8'h81: intmn = 1'b1;
                            8'h82: begin
                                intmn = 1'b0; ib = 1'b1;
                            end
                            8'h88: if (acc[31]) begin
                                accn = -acc;
                                if (ovm && accn == 32'h8000_0000) accn = 32'h7FFF_FFFF;
                            end
                            8'h89: accn = 32'd0;
                            8'h8A: ovmn = 1'b0;
                            8'h8B: ovmn = 1'b1;
                            8'h8C: begin
                                pushv = 1'b1; pushw = pc; pcn = acc[11:0]; cyc = 2'd2;
                            end
                            8'h8D: begin
                                popv = 1'b1; pcn = s0; cyc = 2'd2;
                            end
                            8'h8E: accn = p;
                            8'h8F, 8'h90: begin
                                ar_ = addf(acc, p, op[4], ovm);
                                accn = ar_[31:0]; ovn = ov | ar_[32];
                            end
                            8'h9C: begin
                                pushv = 1'b1; pushw = acc[11:0]; cyc = 2'd2;
                            end
                            8'h9D: begin
                                popv = 1'b1; accn = {20'd0, s0}; cyc = 2'd2;
                            end
                            default: ilg = 1'b1;
                        endcase
                        8'hF4: begin
                            cur = arp ? ar1 : ar0;
                            v = cur - 16'd1;
                            if (arp) a1n = {cur[15:9], v[8:0]};
                            else a0n = {cur[15:9], v[8:0]};
                            pcn = (cur[8:0] != 9'd0) ? pd[11:0] : pc + 12'd1; cyc = 2'd2;
                        end
                        8'hF5: begin
                            pcn = ov ? pd[11:0] : pc + 12'd1; cyc = 2'd2;
                            if (ov) ovn = 1'b0;
                        end
                        8'hF6: begin
                            pcn = !bio_n ? pd[11:0] : pc + 12'd1; cyc = 2'd2;
                        end
                        8'hF8: begin
                            pushv = 1'b1; pushw = pc + 12'd1; pcn = pd[11:0]; cyc = 2'd2;
                        end
                        8'hF9: begin
                            pcn = pd[11:0]; cyc = 2'd2;
                        end
                        8'hFA: begin pcn = acc[31] ? pd[11:0] : pc + 12'd1; cyc = 2'd2; end
                        8'hFB: begin pcn = (acc[31] || acc == 32'd0) ? pd[11:0] : pc + 12'd1; cyc = 2'd2; end
                        8'hFC: begin pcn = (!acc[31] && acc != 32'd0) ? pd[11:0] : pc + 12'd1; cyc = 2'd2; end
                        8'hFD: begin pcn = !acc[31] ? pd[11:0] : pc + 12'd1; cyc = 2'd2; end
                        8'hFE: begin pcn = (acc != 32'd0) ? pd[11:0] : pc + 12'd1; cyc = 2'd2; end
                        8'hFF: begin pcn = (acc == 32'd0) ? pd[11:0] : pc + 12'd1; cyc = 2'd2; end
                        default: begin
                            if (hi >= 8'h80 && hi <= 8'h9F) begin
                                pn = mulf(t, {{3{op[12]}}, op[12:0]}); ib = 1'b1;
                            end else ilg = 1'b1;
                        end
                    endcase
                    if (hi >= 8'h48 && hi <= 8'h4F) begin
                        port <= hi[2:0]; dout <= d; wen <= 1'b1;
                    end
                    if (hi == 8'h67 || hi == 8'h7D) begin
                        pend <= 1'b1; pend_w <= hi[4]; pend_a <= acc[11:0]; pend_d <= ea;
                    end
                    acc <= accn; p <= pn; t <= tn; ar0 <= a0n; ar1 <= a1n; arp <= arpn; dp <= dpn;
                    ov <= ovn; ovm <= ovmn; intm <= intmn; pc <= pcn;
                    if (ib) int_block <= 1'b1;
                    if (ilg) illegal <= illegal + 16'd1;
                    if (pushv) {s0, s1, s2, s3} <= {pushw, s0, s1, s2};
                    else if (popv) {s0, s1, s2, s3} <= {s1, s2, s3, s3};
                    busy <= cyc - 2'd1;
                    rwe <= we1; rwa <= wa1; rwd <= wd1;
                end
                // TBLR・TBLW の 2 サイクル目：TBLR は語を読んでデータ RAM へ、TBLW はデータ RAM を読んで書く
                S_TB1: st <= S_TB2;
                S_TB2: begin
                    st <= S_IDLE;
                    if (!pend_w) begin
                        rwe <= 1'b1; rwa <= pend_d; rwd <= pd;
                    end else begin
                        pa <= pend_a; pwd <= (pend_d < 8'd144) ? rq : 16'd0; pwe <= 1'b1;
                    end
                    pc <= s0;
                    {s0, s1, s2, s3} <= {s1, s2, s3, s3};
                end
                default: st <= S_IDLE;
            endcase
        end

        // RS（Low の間は PC＝0、INTM＝1、INTF＝0 で、命令の途中も捨てる）。INT の立下りはその後に効く
        if (!rs_n) begin
            rs_low <= 1'b1; restart <= 1'b0;
            pc <= 12'd0; intm <= 1'b1; intf <= 1'b0; busy <= 2'd0; pend <= 1'b0; int_block <= 1'b0;
            st <= S_IDLE;
        end else if (rs_low) begin
            rs_low <= 1'b0; restart <= 1'b1;
        end
        if (int_q && !int_n) intf <= 1'b1;
    end
endmodule

`default_nettype wire
