// SPDX-License-Identifier: CERN-OHL-P-2.0
// 1 つの SDRAM（sdram.v）を、68000 の側（CPU・メモリ部 fc85_host.v）ともう 1 つの使い手（ACRTC の VRAM など）で
// 分ける。68000 が先で、もう一方は、CPU・メモリ部が出す ok2（その周期に始めても 68000 の読出しが取込みに
// 間に合う）の周期にだけ始める（DR-231、LOG-89 の数え方）。68000 の側は busy を見て頼むので、ここでは止めない。
// もう一方の口：req を ack まで保つ。読出しは ack の周期に rdata が有効。
`default_nettype none

module mem_arb (
    input  wire        clk,
    // 68000 の側
    input  wire        c_req,
    input  wire        c_we,
    input  wire [21:0] c_addr,
    input  wire [15:0] c_wdata,
    input  wire [1:0]  c_wmask,
    input  wire        c_ok2,
    output wire        c_busy,
    output wire        c_ack,
    // もう一方
    input  wire        v_req,
    input  wire        v_we,
    input  wire [21:0] v_addr,
    input  wire [15:0] v_wdata,
    input  wire [1:0]  v_wmask,
    output wire        v_ack,
    // SDRAM
    output wire        s_req,
    output wire        s_we,
    output wire [21:0] s_addr,
    output wire [15:0] s_wdata,
    output wire [1:0]  s_wmask,
    input  wire        s_busy,
    input  wire        s_ack
);
    reg v_run = 1'b0;          // もう一方の頼みを SDRAM に渡して、ack を待っている
    wire v_go = v_req && !v_run && !s_busy && !c_req && c_ok2;
    assign s_req = c_req | v_go;
    assign s_we = c_req ? c_we : v_we;
    assign s_addr = c_req ? c_addr : v_addr;
    assign s_wdata = c_req ? c_wdata : v_wdata;
    assign s_wmask = c_req ? c_wmask : v_wmask;
    assign c_busy = s_busy;
    assign v_ack = v_run & s_ack;
    assign c_ack = ~v_run & s_ack;
    always @(posedge clk) begin
        if (v_go) v_run <= 1'b1;
        else if (s_ack) v_run <= 1'b0;
    end
endmodule

`default_nettype wire
