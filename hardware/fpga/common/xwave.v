// SPDX-License-Identifier: CERN-OHL-P-2.0
// 1 台の DOC の波形 RAM（64 KB）を外の記憶に置く（DR-264）。オシレータ 32 個と、P2A（Data Fabric の port 2）の読出しに、
// 1 つずつ 32 byte の行を持つ（中身は 1 つのブロック RAM、番地の札は flip-flop）。
// - オシレータを訪れたら（w_v の間）、番地の行が札と合うかを見て、合わなければその行を頼む。値を取る周期（w_need）に
//   行がなければ、1 台の時計を止める（stop）。訪れた後に、次に読む番地の見込み（n_v・n_adr。es5503.v）の行を先に
//   頼んでおくので、続けて読む間はふつう止まらない。
// - P2A の書込みは列に入れて外に流し、同じ行を持つものを読み直す（中身を書き換えない）。読出しは窓を取ってから
//   （p_rd の間）行を頼む。
// - 外から読んだ行は、返る前に札が変わるか、その行に書込みがあれば捨てて、読み直す。読みは 1 つずつしか出さない。
// 番地は 1 台の時計の側（uclk）の register から来る。手順は止めない時計（clk）で進む。外の記憶の口（c_*・r_*）の約束は
// xmem.v と同じで、語の番地は 20000 から（15 bit）。偶数の番地の byte が語の下位。
`default_nettype none

module xwave (
    input  wire         clk,
    input  wire         uclk,
    input  wire         inv,
    // DOC（doc_fpga.v）
    input  wire         w_v,            // オシレータを訪れている（w_osc・w_adr は変わらない）
    input  wire         w_need,         // この周期の終わりの縁で q を取る
    input  wire [4:0]   w_osc,
    input  wire [15:0]  w_adr,
    input  wire         n_v,            // オシレータ w_osc が次に読む番地の見込み
    input  wire [15:0]  n_adr,
    input  wire         p_rd,           // P2A が読出しの窓を取った（p_adr は変わらない）
    input  wire         p_need,         // この周期の終わりの縁で q を取る
    input  wire         p_we,           // この周期の終わりの縁で p_adr に p_wd を書く
    input  wire [15:0]  p_adr,
    input  wire [7:0]   p_wd,
    output wire [7:0]   q,              // w_v の間はオシレータ、ほかは P2A の値
    output wire         stop,
    // 外の記憶
    output reg          c_v = 1'b0,
    output reg          c_w = 1'b0,
    output reg  [19:0]  c_ca = 20'd0,
    output reg  [15:0]  c_cd = 16'd0,
    output reg  [1:0]   c_cm = 2'b00,
    input  wire         c_r,            // この周期の縁で頼みを取る
    input  wire         r_v,            // 読んだ行（取るまで変わらない）
    input  wire [255:0] r_d,
    output wire         r_r
);
    // ------------------------------------------------------------ 1 台の側の値を、間の立下りで受けたもの
    // 1 台の時計（uclk）と clk は届く時刻が 0.4 ns ほど違い、間の論理が 1 段以下の道は保持が足りない（合成と配置の後の
    // 報告で −0.12 ns）。短い道は、間の立下りで受けた値を使う（値と周期は同じで、保持の余裕が半周期。fc85_unit.v の
    // DAC と同じ形）。論理の深い道（act_p・stop など）は元の値のまま
    reg        h_v = 1'b0, h_act = 1'b0, h_pwe = 1'b0;
    reg [4:0]  h_osc = 5'd0;
    reg [10:0] h_line = 11'd0;
    reg [3:0]  h_word = 4'd0;
    reg [15:1] h_p = 15'd0;
    always @(negedge clk) begin
        h_v <= w_v;
        h_act <= w_v || n_v;
        h_osc <= w_osc;
        h_line <= w_v ? w_adr[15:5] : n_adr[15:5];
        h_word <= w_adr[4:1];
        h_pwe <= p_we;
        h_p <= p_adr[15:1];
    end

    // ------------------------------------------------------------ 行の札（0〜31 オシレータ、32 P2A の読出し）
    reg [10:0] tag [0:32] /* synthesis syn_ramstyle = "registers" */;
    reg [32:0] val = 33'd0;             // 中身がある
    reg [32:0] want = 33'd0;            // 読んでほしい
    integer i;
    initial for (i = 0; i < 33; i = i + 1) tag[i] = 11'd0;
    // 外に頼んである行
    reg        f_act = 1'b0, f_stale = 1'b0;
    reg [5:0]  f_e = 6'd0;
    reg [3:0]  k = 4'd0;

    // オシレータの行を見る：1 段目で札を読み、2 段目で比べる。行の頼みを替えた次の周期の 1 段目は古いので使わない
    reg        r_act = 1'b0, r_w = 1'b0, r_val = 1'b0, r_busy = 1'b0, acted = 1'b0, ok = 1'b0;
    reg [4:0]  r_e = 5'd0;
    reg [10:0] r_tag = 11'd0, r_line = 11'd0;
    wire       same = r_tag == r_line;
    wire       act = r_act && !acted && !(same && (r_val || r_busy));
    // P2A の行
    wire       p_same = tag[32] == p_adr[15:5];
    wire       act_p = p_rd && !(p_same && (val[32] || want[32] || (f_act && f_e == 6'd32)));
    reg        p_ok = 1'b0;

    // ------------------------------------------------------------ 書込みの列（4 つ）
    reg [23:0] wq [0:3] /* synthesis syn_ramstyle = "distributed_ram" */;
    reg [2:0]  wwp = 3'd0, wrp = 3'd0;
    wire       w_empty = wwp == wrp;
    wire       w_full = (wwp - wrp) == 3'd4;
    wire [23:0] wh = wq[wrp[1:0]];
    always @(posedge uclk) if (p_we) begin
        wq[wwp[1:0]] <= {p_adr, p_wd};
        wwp <= wwp + 3'd1;
    end
    reg        s_v = 1'b0;              // 書いた行（1 周期の後）
    reg [10:0] s_line = 11'd0;
    wire [32:0] hit;
    genvar g;
    generate
        for (g = 0; g < 33; g = g + 1) begin : g_hit
            assign hit[g] = s_v && tag[g] == s_line;
        end
    endgenerate

    assign stop = (w_need && !ok) || (p_need && !p_ok) || (p_we && w_full);

    // ------------------------------------------------------------ 次に読む行を選ぶ
    reg [5:0]  enc;
    always @* begin
        enc = 6'd32;
        for (i = 31; i >= 0; i = i - 1) if (want[i]) enc = i[5:0];
    end
    reg        pk_v = 1'b0;
    reg [5:0]  pk_e = 6'd0;
    wire       c_free = !c_v || c_r;
    wire       issue_w = c_free && !w_empty;
    wire       issue_r = c_free && w_empty && !p_we && !s_v && !act && !act_p && !f_act && pk_v && want[pk_e];

    // ------------------------------------------------------------ 中身
    reg [15:0] mem [0:1023] /* synthesis syn_ramstyle = "block_ram" */;
    reg [15:0] mq = 16'd0;
    wire [9:0] ra = h_v ? {1'b0, h_osc, h_word} : {6'd32, h_p[4:1]};
    wire       fill = r_v && f_act;
    always @(posedge clk) begin
        if (fill) mem[{f_e, k}] <= r_d[16 * k +: 16];
        mq <= mem[ra];
    end
    assign q = (w_v ? w_adr[0] : p_adr[0]) ? mq[15:8] : mq[7:0];
    wire       done = fill && k == 4'd15;
    assign r_r = done;
    wire       stale = f_stale || hit[f_e] || (act && {1'b0, r_e} == f_e) || (act_p && f_e == 6'd32);

    always @(posedge clk) begin
        r_act <= h_act;
        r_w <= h_v;
        r_e <= h_osc;
        r_tag <= tag[h_osc];
        r_val <= val[h_osc];
        r_busy <= want[h_osc] || (f_act && f_e == {1'b0, h_osc});
        r_line <= h_line;
        acted <= act;
        ok <= r_act && r_w && r_val && same;
        p_ok <= p_rd && p_same && val[32];
        s_v <= h_pwe;
        s_line <= h_p[15:5];

        pk_v <= want != 33'd0 && !f_act;
        pk_e <= (h_v && want[h_osc]) ? {1'b0, h_osc} : want[32] ? 6'd32 : enc;

        if (c_r) c_v <= 1'b0;
        if (issue_w) begin
            c_v <= 1'b1;
            c_w <= 1'b1;
            c_ca <= {5'b00100, wh[23:9]};
            c_cd <= {wh[7:0], wh[7:0]};
            c_cm <= wh[8] ? 2'b10 : 2'b01;
            wrp <= wrp + 3'd1;
        end else if (issue_r) begin
            c_v <= 1'b1;
            c_w <= 1'b0;
            c_ca <= {5'b00100, tag[pk_e], 4'd0};
            f_act <= 1'b1;
            f_stale <= 1'b0;
            f_e <= pk_e;
            want[pk_e] <= 1'b0;
        end

        if (fill) k <= k + 4'd1;
        if (f_act) f_stale <= stale;
        if (done) begin
            f_act <= 1'b0;
            if (stale) want[f_e] <= 1'b1;
            else val[f_e] <= 1'b1;
        end
        if (act) begin
            tag[r_e] <= r_line;
            val[r_e] <= 1'b0;
            want[r_e] <= 1'b1;
        end
        if (act_p) begin
            tag[32] <= h_p[15:5];
            val[32] <= 1'b0;
            want[32] <= 1'b1;
        end
        for (i = 0; i < 33; i = i + 1) if (hit[i]) begin
            val[i] <= 1'b0;
            if (val[i]) want[i] <= 1'b1;
        end
        if (inv) begin
            val <= 33'd0;
            want <= 33'd0;
        end
    end
endmodule

`default_nettype wire