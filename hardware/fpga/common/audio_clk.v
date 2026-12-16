// SPDX-License-Identifier: CERN-OHL-P-2.0
// 本体の音声クロック（TRIGGER 3、DSP の拍。エミュレータ board/src/audio.rs の AudioClock に合わせる。DR-018、
// DR-035）：8 MHz を N で割る 12 bit の分周器。N は AUDIO_N（$250102）の値で、0 は 4096。
// - 入力の 8 MHz の立上りは CPU の立上りと同じ縁（どちらも時刻 0 が立上り）。時刻 0（t0 の縁）から数える。
// - 拍は、分周器が一回りした立上り。beat はその縁で終わる周期に High。出力（level）は入力の 2 クロック High。
// - AUDIO_N の書込みは、エミュレータ（fabric.rs の host_begin）と同じく、S0 のクロック at から決まるスロット
//   c＝(at＋4)÷2 の 2 つ後のスロットの頭から効く：S4 の立上りから、S0 が q0 なら 6 つ、q2 なら 5 つ後の CPU の
//   立上り。その縁で一回りしたら新しい N を取る。分周器は一回りしたときに N を読み込む [P]。
`default_nettype none

module audio_clk (
    input  wire        clk,         // 48 MHz
    input  wire        t0,          // この周期の終わりが時刻 0
    input  wire        run,
    input  wire        cpu_rise,
    input  wire        q0,
    input  wire [23:1] a,
    input  wire        asn,
    input  wire        udsn,
    input  wire        ldsn,
    input  wire        rw,
    input  wire [15:0] din,
    input  wire        sel_fab,     // Data Fabric の窓（$250000〜）
    output wire        beat,
    output wire        level
);
    reg [11:0] n = 12'd0, n_next = 12'd0, count = 12'd0;
    reg [1:0] high = 2'd0;
    wire rise = cpu_rise && (run || t0);

    // AUDIO_N の書込み
    reg seen = 1'b0, pend = 1'b0, chk = 1'b0;
    reg [2:0] left = 3'd0;
    reg [11:0] wv = 12'd0;
    wire hit = sel_fab && a[15:1] == 15'h0081 && !rw;
    wire take = rise && pend && left == 3'd1;
    wire [11:0] n_now = take ? wv : n_next;

    wire [12:0] div = (n == 12'd0) ? 13'd4096 : {1'b0, n};
    assign beat = rise && ({1'b0, count} + 13'd1 >= div);
    assign level = high != 2'd0;

    always @(posedge clk) begin
        if (rise) begin
            if (beat) begin
                count <= 12'd0;
                n <= n_now;
                high <= 2'd2;
            end else begin
                count <= count + 12'd1;
                if (high != 2'd0) high <= high - 2'd1;
            end
        end
        if (cpu_rise) begin
            // S4 で窓と番地を見て、次の立上りで語かどうかと値を取る
            chk <= 1'b0;
            if (asn) seen <= 1'b0;
            else if (!seen) begin
                seen <= 1'b1;
                if (hit) begin
                    pend <= 1'b1;
                    chk <= 1'b1;
                    left <= q0 ? 3'd6 : 3'd5;
                end
            end
            if (pend) begin
                left <= left - 3'd1;
                if (chk) begin
                    // 語でない書込みはバスエラー（効かない）
                    if (udsn || ldsn) pend <= 1'b0;
                    wv <= din[11:0];
                end
                if (take) begin
                    pend <= 1'b0;
                    n_next <= wv;
                end
            end
        end
    end
endmodule

`default_nettype wire
