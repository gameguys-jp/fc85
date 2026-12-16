// FPGA 版の Data Fabric（hardware/fpga/common/fabric_fpga.v）を、試験台 tb_fabric.v で回すための包み
// （`py tests/fabric_hdl/run.py --fpga`）。名前と口は fabric.v と同じ（試験台が使う分だけ）にし、試験台が覗く
// 内部の線も同じ名前で見せる。
//
// 48 MHz（16 MHz の縁の間に 3 周期）を c16 から作る：c16 の立上り T に 1 つ目の縁（en16 の縁）を置き、T＋3.333 と
// T＋6.667 に残りの縁を置く。試験台が入力を変える T＋1・2・4・6 ns と、縁は重ならない。最初の c16 の立上り
// （e ＝ −1、TIM のリセットの縁）も en16 の縁にする。

`timescale 1ns / 1ps
`default_nettype none

module fabric (
    input  wire        c16,
    input  wire        resn,
    input  wire [11:1] cpu_a,
    input  wire        cpu_rw,
    input  wire        cpu_fcsn,
    input  wire        cpu_udsn,
    input  wire        cpu_ldsn,
    input  wire [15:0] cpu_d,
    output wire [15:0] cpu_q,
    output wire        dtackn,
    output wire        irq3n,
    inout  wire [15:0] fd,
    output wire [15:0] pa,
    input  wire        docpresn,
    input  wire [15:8] presn,
    input  wire        rdy1,
    input  wire        rdy2,
    input  wire        ir3,
    input  wire        or4,
    input  wire        ir5,
    input  wire        or10,
    input  wire        xrdy,
    input  wire [5:1]  trig,
    input  wire        p1rn,
    input  wire        p2rn,
    input  wire        p1mn,
    output wire        abqn,
    output wire [15:0] id,
    output wire        waudn,
    output wire [15:0] rstn,
    input  wire        syn1,
    input  wire        syn2n,
    input  wire        dcsn
);
    reg clk = 1'b0, en16 = 1'b1, en16p = 1'b0;
    always @(posedge c16) begin
        clk = 1'b1;
        #0.5 clk = 1'b0;
        en16 = 1'b0;
        #2.833 clk = 1'b1;
        #0.5 clk = 1'b0;
        en16p = 1'b1;
        #2.834 clk = 1'b1;
        #0.5 clk = 1'b0;
        en16p = 1'b0;
        en16 = 1'b1;
    end

    wire [15:0] q, fd_out;
    wire rden, fd_wen;
    fabric_fpga core (
        .clk(clk), .en16(en16), .en16p(en16p), .resn(resn), .cpu_a(cpu_a), .cpu_rw(cpu_rw), .cpu_fcsn(cpu_fcsn),
        .cpu_udsn(cpu_udsn), .cpu_ldsn(cpu_ldsn), .cpu_d(cpu_d), .cpu_q(q), .cpu_rden(rden), .dtackn(dtackn),
        .irq3n(irq3n), .fd_in(fd), .fd_out(fd_out), .fd_wen(fd_wen), .fd(), .pa(pa), .docpresn(docpresn), .doc(),
        .presn(presn), .rdy1(rdy1), .rdy2(rdy2), .ir3(ir3), .or4(or4), .ir5(ir5), .or10(or10), .xrdy(xrdy),
        .trig(trig), .vtrig(2'b00), .p1rn(p1rn), .p2rn(p2rn), .p1mn(p1mn), .abqn(abqn), .id(id), .waudn(waudn), .rstn(rstn),
        .port_rst(), .slot_end(), .sclk(), .lclk(), .wphn(), .ph1(), .ph0(), .opldn(), .opvd(), .nxlg(), .nxp0(),
        .nxw(), .opp(), .rq0n(), .rq9n(), .abhn(), .abln(), .absn(), .t67n(), .xsn(), .opw(), .sid(), .si3(),
        .si5(), .so4(), .oe4n(), .t6wn(), .t7rn(), .oe2n(), .syn1(syn1), .syn2n(syn2n), .dcsn(dcsn), .bwn(),
        .bcn(), .b374oen(), .brgn(), .opword()
    );
    assign fd = fd_wen ? fd_out : 16'bz;
    assign cpu_q = rden ? q : 16'bz;

    // 試験台が覗く線
    wire op_v = core.op_v;
    wire op_lg = core.op_lg;
    wire op_ch = core.op_ch;
    wire [3:0] op_port = core.op_port;
    wire op_w = core.op_w;
    wire op_w16 = core.op_w16;
    wire op_two = core.op_two;
    wire ODN = core.ODN;
    wire TOR = core.TOR;
    wire STPQ0 = core.STPQ0;
    wire STPQ1 = core.STPQ1;
    wire OPLDN = core.OPLDN;
    wire OPVD = core.OPVD;
    wire LAN = core.LAN;
    wire DBCHN = core.DBCHN;
    wire AOP2N = core.AOP2N;
    wire AOP1N = core.AOP1N;
    wire AOP0N = core.AOP0N;
    wire ACCRN = core.ACCRN;
    wire ACCWN = core.ACCWN;
    wire ACHN = core.ACHN;
    wire INFN = core.INFN;
    wire Q1N = core.Q1N;
    wire WPRSTN = core.WPRSTN;
    wire WAITN0 = core.WAITN0, MISSN0 = core.MISSN0, ERRN0 = core.ERRN0, STALN0 = core.STALN0, DONEN0 = core.DONEN0;
    wire WAITN1 = core.WAITN1, MISSN1 = core.MISSN1, ERRN1 = core.ERRN1, STALN1 = core.STALN1, DONEN1 = core.DONEN1;
    wire P2N0 = core.P2N0, P1N0 = core.P1N0, P0N0 = core.P0N0;
    wire P2N1 = core.P2N1, P1N1 = core.P1N1, P0N1 = core.P0N1;
    fabric_tim_view u_tim (.SX(core.SX));
endmodule

// 試験台の dut.u_tim.SX のための入れ物
module fabric_tim_view (
    input wire SX
);
endmodule

`default_nettype wire
