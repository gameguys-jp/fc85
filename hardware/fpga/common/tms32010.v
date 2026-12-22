// SPDX-License-Identifier: CERN-OHL-P-2.0
// TI TMS32010（エミュレータ chips/src/tms32010.rs に合わせる。事実と出典は docs/parts/TMS32010.md）。DR-239。
//
// ce の 1 回を 1 マシンサイクル（CLKOUT の 1 周期）とし、エミュレータの tick の 1 回と同じことを、ce の周期に
// まとめて決めて書く（エミュレータの DSP は CLKOUT の時刻に一度に動くので、外から見える変化も 1 つの縁にそろえる）。
// そのために、ce の後の周期で次のサイクルの分を先に読んでおく（先読み）：
//   c＋1  PA に命令の番地（TBLR の 2 サイクル目なら表の番地）を出す。TBLW のデータ RAM の番地も出す
//   c＋3  命令の語を受け取り、オペランドの番地を決めてデータ RAM を読む。分岐なら次の語を読む
//   c＋5  オペランドと分岐の先の語が揃う
// ce の間は 7 周期以上あける（48 MHz で CLKOUT 5 MHz なら 8〜11 周期）。
// - ピン（RS・INT・BIO）と IN の値は ce の周期に見る。RS は Low に変わった ce でリセットし（PC＝0、INTM＝1、
//   INTF＝0、命令の途中を捨てる）、High に変わった ce は再開のサイクル。INT は前の ce から Low に変わったら INTF を
//   立てる（エミュレータの board 層の dsp.rs は、RS を変わったときだけ、INT を CLKOUT ごとに渡す）。
// - ce の周期に組合せで出す：den（IN。port と din）、wen（OUT。port と dout）、pwe（TBLW。pwa と pwd）。
//   外はその周期に din を返し、同じ縁で読み書きの結果を取る。
// - プログラムメモリは外にあり、pre の周期の PA を次の縁で読んで、その次の周期に pd に出す（2 周期の遅れ）。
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
    output wire        pwe,
    output wire [11:0] pwa,
    output wire [15:0] pwd,
    output wire [2:0]  port,
    output wire        den,
    input  wire [15:0] din,
    output wire        wen,
    output wire [15:0] dout,
    output wire [15:0] opcode,          // 先に読んだ命令の語（外のデータバスに残る値）
    output reg  [2:0]  kind = 3'd0      // 前の ce のサイクルの種類（K_*。記録と試験のため）
);
    localparam [2:0] K_RESET = 3'd0, K_RESTART = 3'd1, K_EXEC = 3'd2, K_BUSY = 3'd3, K_INT = 3'd4;

    // ---- レジスタ ----
    reg [31:0] acc = 32'd0, p = 32'd0;
    reg [15:0] t = 16'd0, ar0 = 16'd0, ar1 = 16'd0;
    reg        arp = 1'b0, dp = 1'b0;
    reg [11:0] pc = 12'd0, s0 = 12'd0, s1 = 12'd0, s2 = 12'd0, s3 = 12'd0;
    reg        ov = 1'b0, ovm = 1'b0, intm = 1'b1, intf = 1'b0;
    reg        rs_low = 1'b1, int_prev = 1'b1, int_block = 1'b0;
    reg [1:0]  busy = 2'd0;
    reg        pend = 1'b0, pend_w = 1'b0;
    reg [11:0] pend_a = 12'd0;
    reg [7:0]  pend_d = 8'd0;
    reg [15:0] illegal = 16'd0;         // 未定義の命令の数（エミュレータの illegal_count の下位）

    // ---- データ RAM（ra を次の縁で読む。書込みは rwe の次の縁） ----
    reg [15:0] ram [0:255] /* synthesis syn_ramstyle = "distributed_ram" */;      // 小さいので、ブロック RAM を使わない
    reg [7:0]  ra = 8'd0, rwa = 8'd0;
    reg        rwe = 1'b0;
    reg [15:0] rwd = 16'd0, rq = 16'd0;
    integer k;
    initial for (k = 0; k < 256; k = k + 1) ram[k] = 16'd0;
    always @(posedge clk) begin
        if (rwe && rwa < 8'd144) ram[rwa] <= rwd;
        rq <= ram[ra];
    end

    // ---- 先読み ----
    reg [2:0]  ps = 3'd0;                // 0 揃った、1〜5 先読みの途中
    reg [15:0] op = 16'd0, d = 16'd0, w2 = 16'd0, tbl = 16'd0;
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

    // ---- ce の周期の決め（組合せ） ----
    wire rs_now = !rs_n;
    wire reset_edge = rs_now && !rs_low;         // RS が Low に変わった
    wire restart = !rs_now && rs_low;            // RS が High に変わった
    wire intm_now = reset_edge ? 1'b1 : intm;
    wire intf_now = (reset_edge ? 1'b0 : intf) | (int_prev && !int_n);
    wire [1:0] busy_now = reset_edge ? 2'd0 : busy;
    wire pend_now = reset_edge ? 1'b0 : pend;
    wire ib_now = reset_edge ? 1'b0 : int_block;
    wire take_int = !rs_now && !restart && busy_now == 2'd0 && !ib_now && !intm_now && (intf_now || !int_n);
    wire exec = !rs_now && !restart && busy_now == 2'd0 && !take_int;
    wire table2 = !rs_now && !restart && busy_now == 2'd2 && pend_now;
    assign den = ce && exec && op[15:11] == 5'b01000;
    assign wen = ce && exec && op[15:11] == 5'b01001;
    assign port = op[10:8];
    assign dout = d;
    assign pwe = ce && table2 && pend_w;
    assign pwa = pend_a;
    assign pwd = tbl;
    assign opcode = op;
    wire [15:0] status = {ov, ovm, intm, 4'b1111, arp, 7'b1111111, dp};

    // 実行の途中の値
    reg [15:0] cur, v, a0n, a1n;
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
        pre <= 1'b0; rwe <= 1'b0;

        // 先読み（ce の後の周期）
        case (ps)
            3'd1: begin
                pa <= (busy != 2'd0 && pend && !pend_w) ? pend_a : pc;
                pre <= 1'b1;
                ra <= pend_d;
                ps <= 3'd2;
            end
            3'd2: ps <= 3'd3;
            3'd3: begin
                op <= pd;
                tbl <= (busy != 2'd0 && pend && !pend_w) ? pd : ((pend_d < 8'd144) ? rq : 16'd0);
                ea <= (pd[7] && mem_op(pd[15:8])) ? (arp ? ar1[7:0] : ar0[7:0]) :
                      (pd[15:8] == 8'h7C) ? {1'b1, pd[6:0]} : {dp, pd[6:0]};
                ra <= (pd[7] && mem_op(pd[15:8])) ? (arp ? ar1[7:0] : ar0[7:0]) :
                      (pd[15:8] == 8'h7C) ? {1'b1, pd[6:0]} : {dp, pd[6:0]};
                pa <= pc + 12'd1;
                pre <= br_op(pd[15:8]);
                ps <= 3'd4;
            end
            3'd4: ps <= 3'd5;
            3'd5: begin
                d <= (ea < 8'd144) ? rq : 16'd0;
                w2 <= pd;
                ps <= 3'd0;
            end
            default: ;
        endcase

        if (ce) begin
            ps <= 3'd1;
            rs_low <= rs_now;
            int_prev <= int_n;
            intf <= intf_now;
            if (reset_edge) begin
                pc <= 12'd0; intm <= 1'b1; busy <= 2'd0; pend <= 1'b0; int_block <= 1'b0;
            end
            if (rs_now) kind <= K_RESET;
            else if (restart) kind <= K_RESTART;
            else if (busy_now != 2'd0) begin
                kind <= K_BUSY;
                busy <= busy_now - 2'd1;
                if (table2) begin
                    // TBLR・TBLW の 2 サイクル目（TBLW は pwe で外に書く）
                    pend <= 1'b0;
                    if (!pend_w) begin
                        rwe <= 1'b1; rwa <= pend_d; rwd <= tbl;
                    end
                    pc <= s0;
                    {s0, s1, s2, s3} <= {s1, s2, s3, s3};
                end
            end else if (take_int) begin
                kind <= K_INT;
                {s0, s1, s2, s3} <= {pc, s0, s1, s2};
                pc <= 12'd2;
                intm <= 1'b1;
                intf <= 1'b0;
            end else begin
                kind <= K_EXEC;
                a0n = ar0; a1n = ar1; arpn = arp; dpn = dp; ovn = ov; ovmn = ovm; intmn = intm;
                accn = acc; pn = p; tn = t; pcn = pc + 12'd1; ib = 1'b0; pushv = 1'b0; popv = 1'b0;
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
                // pcn は命令の次の語。分岐は、その次（pc＋2）か分岐の先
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
                    we1 = 1'b1; wd1 = din; cyc = 2'd2;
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
                        pushv = 1'b1; pushw = pc + 12'd1; cyc = 2'd3;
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
                            pushv = 1'b1; pushw = pc + 12'd1; pcn = acc[11:0]; cyc = 2'd2;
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
                        pcn = (cur[8:0] != 9'd0) ? w2[11:0] : pc + 12'd2; cyc = 2'd2;
                    end
                    8'hF5: begin
                        pcn = ov ? w2[11:0] : pc + 12'd2; cyc = 2'd2;
                        if (ov) ovn = 1'b0;
                    end
                    8'hF6: begin
                        pcn = !bio_n ? w2[11:0] : pc + 12'd2; cyc = 2'd2;
                    end
                    8'hF8: begin
                        pushv = 1'b1; pushw = pc + 12'd2; pcn = w2[11:0]; cyc = 2'd2;
                    end
                    8'hF9: begin
                        pcn = w2[11:0]; cyc = 2'd2;
                    end
                    8'hFA: begin pcn = acc[31] ? w2[11:0] : pc + 12'd2; cyc = 2'd2; end
                    8'hFB: begin pcn = (acc[31] || acc == 32'd0) ? w2[11:0] : pc + 12'd2; cyc = 2'd2; end
                    8'hFC: begin pcn = (!acc[31] && acc != 32'd0) ? w2[11:0] : pc + 12'd2; cyc = 2'd2; end
                    8'hFD: begin pcn = !acc[31] ? w2[11:0] : pc + 12'd2; cyc = 2'd2; end
                    8'hFE: begin pcn = (acc != 32'd0) ? w2[11:0] : pc + 12'd2; cyc = 2'd2; end
                    8'hFF: begin pcn = (acc == 32'd0) ? w2[11:0] : pc + 12'd2; cyc = 2'd2; end
                    default: begin
                        if (hi >= 8'h80 && hi <= 8'h9F) begin
                            pn = mulf(t, {{3{op[12]}}, op[12:0]}); ib = 1'b1;
                        end else ilg = 1'b1;
                    end
                endcase
                if (hi == 8'h67 || hi == 8'h7D) begin
                    pend <= 1'b1; pend_w <= hi[4]; pend_a <= acc[11:0]; pend_d <= ea;
                end
                acc <= accn; p <= pn; t <= tn; ar0 <= a0n; ar1 <= a1n; arp <= arpn; dp <= dpn;
                ov <= ovn; ovm <= ovmn; intm <= intmn; pc <= pcn;
                int_block <= ib;
                if (ilg) illegal <= illegal + 16'd1;
                if (pushv) {s0, s1, s2, s3} <= {pushw, s0, s1, s2};
                else if (popv) {s0, s1, s2, s3} <= {s1, s2, s3, s3};
                busy <= cyc - 2'd1;
                rwe <= we1; rwa <= wa1; rwd <= wd1;
            end
        end
    end
endmodule

`default_nettype wire
