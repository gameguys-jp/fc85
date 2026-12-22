// SPDX-License-Identifier: CERN-OHL-P-2.0
// MMI 67401（64×4）を幅の方向に並べた FIFO（エミュレータ board/src/fifo.rs に合わせる）。
// 深さ 64 語。満杯の Shift In と空の Shift Out は無視し、空の出力は最後に出した語（MR の後は 0）。
// Shift In・Shift Out・MR は、その周期の縁で効く。満杯・空はその縁の前の値で決める（同じ縁に両方が来ないように
// 使う側が時刻を分ける）。
`default_nettype none

module fifo64 #(
    parameter integer W = 16
) (
    input  wire         clk,
    input  wire         mr,          // MR（High の周期に中身を捨てる）
    input  wire         si,
    input  wire [W-1:0] d,
    input  wire         so,
    output wire [W-1:0] q,           // 出力（先頭の語。空なら最後に出した語）
    output wire         ir,          // 空きがある
    output wire         or_          // 語がある
);
    reg [W-1:0] mem [0:63] /* synthesis syn_ramstyle = "distributed_ram" */;      // 小さいので、ブロック RAM を使わない
    reg [5:0] rd = 6'd0, wr = 6'd0;
    reg [6:0] n = 7'd0;
    reg [W-1:0] last = {W{1'b0}};
    assign or_ = n != 7'd0;
    assign ir = n != 7'd64;
    assign q = or_ ? mem[rd] : last;
    wire do_so = so && or_;
    wire do_si = si && ir;
    always @(posedge clk) begin
        if (mr) begin
            rd <= 6'd0; wr <= 6'd0; n <= 7'd0; last <= {W{1'b0}};
        end else begin
            if (do_so) begin
                last <= mem[rd];
                rd <= rd + 6'd1;
            end
            if (do_si) begin
                mem[wr] <= d;
                wr <= wr + 6'd1;
            end
            n <= n + {6'd0, do_si} - {6'd0, do_so};
        end
    end
endmodule

`default_nettype wire
